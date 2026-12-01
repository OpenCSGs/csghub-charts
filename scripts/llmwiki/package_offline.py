#!/usr/bin/env python3
"""Package the LLMWiki image selected by a CSGHub Helm release for offline use."""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

import yaml


OCI_MANIFEST = "application/vnd.oci.image.manifest.v1+json"
DOCKER_MANIFEST = "application/vnd.docker.distribution.manifest.v2+json"
OCI_INDEX = "application/vnd.oci.image.index.v1+json"
SHA256 = re.compile(r"sha256:[0-9a-f]{64}")
METADATA_LIMIT = 16 * 1024 * 1024


def require(condition, message):
    if not condition:
        raise ValueError(message)


def chart_image(chart, values):
    metadata = yaml.safe_load(subprocess.check_output(["helm", "show", "chart", str(chart)]))
    version = str(metadata["version"])
    require(metadata["name"] == "csghub" and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)*", version),
            "Expected a packaged csghub chart with a valid release version")
    command = ["helm", "template", "csghub", str(chart), "--namespace", "csghub"]
    for source in values:
        command.extend(["-f", str(source)])
    command.extend(["--set", "llmwiki.enabled=true"])
    manifests = subprocess.check_output(command)
    images = set()
    workloads = set()
    dynamic = 0
    for doc in yaml.safe_load_all(manifests):
        if not doc:
            continue
        labels = doc.get("metadata", {}).get("labels", {})
        if labels.get("app.kubernetes.io/name") != "llmwiki":
            continue
        kind = doc["kind"]
        if kind in {"Deployment", "Job"}:
            workloads.add((kind, labels["app.kubernetes.io/component"]))
            pod = doc["spec"]["template"]["spec"]
            for container in pod["containers"] + pod.get("initContainers", []):
                images.add(container["image"])
        elif kind == "ConfigMap" and "spec.json" in doc.get("data", {}):
            spec = json.loads(doc["data"]["spec.json"])
            images.update([spec["image"], spec["content_runtime"]["image"]])
            dynamic += 1
    required = {("Deployment", "api"), ("Deployment", "provisioner"), ("Job", "database-migration")}
    require(required <= workloads and dynamic == 1,
            "Could not find the rendered LLMWiki API, provisioner, migration Job and dynamic workload specification")
    require(len(images) == 1, "Static and per-KB workloads must reference the same LLMWiki image")
    ref = images.pop()
    repository, separator, digest = ref.rpartition("@")
    require(separator and repository and re.match(r"^[A-Za-z0-9]", repository) and "/" in repository
            and SHA256.fullmatch(digest), "Expected a fully qualified LLMWiki image reference pinned by SHA256")
    return version, ref


def docker_save(ref, destination):
    lookup = subprocess.run(["docker", "image", "inspect", "--format", "{{json .RepoDigests}}", ref],
                            capture_output=True, text=True)
    if lookup.returncode or ref not in (json.loads(lookup.stdout) or []):
        subprocess.run(["docker", "pull", "--platform", "linux/amd64", ref], check=True)
    subprocess.run(["docker", "image", "save", "--output", str(destination), ref], check=True)


def add_bytes(archive, name, data):
    header = tarfile.TarInfo(name)
    header.size = len(data)
    archive.addfile(header, io.BytesIO(data))


def blob_path(digest):
    require(isinstance(digest, str) and SHA256.fullmatch(digest), "Unsupported or invalid blob digest")
    return "blobs/sha256/" + digest.split(":", 1)[1]


def read_metadata(archive, files, digest, expected_size=None):
    member = files.get(blob_path(digest))
    require(member is not None and member.isfile(),
            f"Docker export lacks original blob {digest}; use Docker's containerd image store with OCI export support")
    require(member.size <= METADATA_LIMIT and (expected_size is None or member.size == expected_size),
            f"Invalid size for metadata blob {digest}")
    with archive.extractfile(member) as stream:
        data = stream.read()
    require("sha256:" + hashlib.sha256(data).hexdigest() == digest, f"Metadata digest mismatch: {digest}")
    return data


class HashingReader:
    def __init__(self, stream):
        self.stream = stream
        self.hash = hashlib.sha256()

    def read(self, size):
        chunk = self.stream.read(size)
        self.hash.update(chunk)
        return chunk


def write_oci(saved, destination, ref):
    digest = ref.rsplit("@", 1)[1]
    with tarfile.open(saved, "r:") as source, tarfile.open(destination, "w") as result:
        files = {}
        for member in source:
            name = member.name.removeprefix("./")
            if name.startswith("blobs/") or name == "oci-layout":
                require(name not in files, f"Duplicate member in Docker archive: {name}")
                files[name] = member
        layout = files.get("oci-layout")
        require(layout and layout.isfile() and layout.size <= METADATA_LIMIT,
                "Docker returned a legacy archive; enable its containerd image store to preserve registry digests")
        with source.extractfile(layout) as stream:
            require(json.load(stream).get("imageLayoutVersion") == "1.0.0", "Unsupported OCI layout version")

        raw = read_metadata(source, files, digest)
        manifest = json.loads(raw)
        require(manifest.get("schemaVersion") == 2 and "config" in manifest and "layers" in manifest
                and "manifests" not in manifest,
                "Use a platform-specific linux/amd64 image manifest digest, not a multi-platform index")
        cfg = manifest["config"]
        media_type = manifest.get("mediaType")
        if not media_type:
            media_type = OCI_MANIFEST if cfg["mediaType"].startswith("application/vnd.oci.") else DOCKER_MANIFEST
        require(media_type in (OCI_MANIFEST, DOCKER_MANIFEST), "Unsupported image manifest media type")
        require(type(cfg.get("size")) is int and cfg["size"] >= 0, "Invalid image config descriptor size")
        raw_config = read_metadata(source, files, cfg["digest"], cfg["size"])
        config = json.loads(raw_config)
        require((config.get("os"), config.get("architecture")) == ("linux", "amd64"),
                "The selected image must be linux/amd64")

        desc = {"mediaType": media_type, "digest": digest, "size": len(raw),
                "platform": {"os": "linux", "architecture": "amd64"},
                "annotations": {"io.containerd.image.name": ref, "org.opencontainers.image.ref.name": ref}}
        index = {"schemaVersion": 2, "mediaType": OCI_INDEX, "manifests": [desc]}
        add_bytes(result, "oci-layout", b'{"imageLayoutVersion":"1.0.0"}')
        add_bytes(result, "index.json", json.dumps(index).encode())
        add_bytes(result, blob_path(digest), raw)
        add_bytes(result, blob_path(cfg["digest"]), raw_config)
        written = {digest: len(raw), cfg["digest"]: len(raw_config)}
        for layer in manifest["layers"]:
            layer_digest, size = layer["digest"], layer["size"]
            name = blob_path(layer_digest)
            require(type(size) is int and size >= 0, f"Invalid layer size: {layer_digest}")
            if layer_digest in written:
                require(written[layer_digest] == size, f"Conflicting blob sizes: {layer_digest}")
                continue
            member = files.get(name)
            require(member and member.isfile() and member.size == size, f"Missing or truncated layer: {layer_digest}")
            header = tarfile.TarInfo(name)
            header.size = size
            with source.extractfile(member) as stream:
                reader = HashingReader(stream)
                result.addfile(header, reader)
            require("sha256:" + reader.hash.hexdigest() == layer_digest, f"Layer digest mismatch: {layer_digest}")
            written[layer_digest] = size


def package(args):
    output = args.output.absolute()
    require(output.suffix == ".tar", "Output must end in .tar")
    require(not os.path.lexists(output), f"Output already exists: {output}")
    guide = Path(__file__).with_name("OFFLINE.md")
    guide_bytes = guide.read_bytes()
    require(args.chart.is_file() and args.chart.name.endswith(".tgz"), "Provide a readable .tgz parent chart")
    with tempfile.TemporaryDirectory(prefix=".llmwiki-build-", dir=output.parent) as work:
        work = Path(work)
        chart = work / "csghub.tgz"
        shutil.copyfile(args.chart, chart)
        version, ref = chart_image(chart, args.values)
        saved = work / "docker.tar"
        image = work / "llmwiki-linux-amd64.oci.tar"
        print(f"Preparing {ref}", flush=True)
        docker_save(ref, saved)
        write_oci(saved, image, ref)
        saved.unlink()
        bundle = work / "bundle.tar"
        with tarfile.open(bundle, "w") as final:
            final.add(chart, arcname=f"csghub-{version}.tgz")
            final.add(image, arcname=image.name)
            add_bytes(final, "image-ref.txt", (ref + "\n").encode())
            add_bytes(final, "OFFLINE.md", guide_bytes)
        # Publish only the completed bundle. A concurrent writer keeps its own output.
        os.link(bundle, output)
    print(f"Created {output}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chart", required=True, type=Path, help="Packaged CSGHub parent chart")
    parser.add_argument("--output", required=True, type=Path, help="New output .tar file in an existing directory")
    parser.add_argument("-f", "--values", action="append", default=[], type=Path, help="Helm site values (repeatable)")
    try:
        package(parser.parse_args())
    except (OSError, ValueError, KeyError, TypeError, tarfile.TarError, subprocess.CalledProcessError, yaml.YAMLError) as exc:
        sys.exit(f"Packaging failed: {exc}")


if __name__ == "__main__":
    main()
