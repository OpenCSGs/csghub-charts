"""Regression checks for the digest-pinned LLMWiki offline image archive."""

import gzip
import hashlib
import importlib.util
import io
import json
import shutil
import tarfile
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


script = Path(__file__).resolve().parents[1] / "package_offline.py"
spec = importlib.util.spec_from_file_location("package_offline", script)
offline = importlib.util.module_from_spec(spec)
spec.loader.exec_module(offline)


def sha256(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def image_fixture(path, *, docker=False, architecture="amd64", damaged=None):
    """Create a one-layer OCI layout as emitted by a containerd-backed Docker save."""
    blobs = {}

    def descriptor(data, media_type):
        digest = sha256(data)
        blobs[digest] = data
        return {"digest": digest, "size": len(data), "mediaType": media_type}

    if docker:
        manifest_type = "application/vnd.docker.distribution.manifest.v2+json"
        config_type = "application/vnd.docker.container.image.v1+json"
        layer_type = "application/vnd.docker.image.rootfs.diff.tar.gzip"
    else:
        manifest_type = "application/vnd.oci.image.manifest.v1+json"
        config_type = "application/vnd.oci.image.config.v1+json"
        layer_type = "application/vnd.oci.image.layer.v1.tar+gzip"

    empty_tar = bytes(1024)
    layer = descriptor(gzip.compress(empty_tar, mtime=0), layer_type)
    config_data = {"os": "linux", "architecture": architecture,
                   "rootfs": {"type": "layers", "diff_ids": [sha256(empty_tar)]}}
    config = descriptor(json.dumps(config_data).encode(), config_type)
    manifest_data = {"schemaVersion": 2, "mediaType": manifest_type, "config": config, "layers": [layer]}
    manifest = descriptor(json.dumps(manifest_data).encode(), manifest_type)
    index_data = {"schemaVersion": 2, "mediaType": "application/vnd.oci.image.index.v1+json",
                  "manifests": [manifest]}

    if damaged == "missing-layer":
        del blobs[layer["digest"]]
    elif damaged:
        digest = {"layer-hash": layer, "config-hash": config}[damaged]["digest"]
        blobs[digest] = b"X" + blobs[digest][1:]

    members = {
        "index.json": json.dumps(index_data).encode(),
        "oci-layout": b'{"imageLayoutVersion":"1.0.0"}',
        **{"blobs/sha256/" + digest[7:]: data for digest, data in blobs.items()},
    }
    with tarfile.open(path, "w") as archive:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))
    return "registry.example.org/team_a/llmwiki@" + manifest["digest"], members


class PackageOfflineTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.saved = self.root / "docker.tar"
        self.chart = self.root / "parent.tgz"
        self.chart.write_bytes(b"test chart")

    def build(self, ref, output, chart_version="2.8.0-rc.2"):
        # The boundaries are Helm rendering and Docker export. Archive verification
        # and final publication use the real implementation in both paths.
        args = SimpleNamespace(chart=self.chart, values=[], output=output)
        with patch.object(offline, "chart_image", return_value=(chart_version, ref)), patch.object(
            offline, "docker_save", side_effect=lambda _, path: shutil.copyfile(self.saved, path)
        ):
            offline.package(args)

    def test_package_preserves_image_identity_and_all_blob_bytes(self):
        for docker, chart_version in [(False, "2.8.0-rc.2"), (True, "2.8.0")]:
            with self.subTest(docker=docker, chart_version=chart_version):
                ref, members = image_fixture(self.saved, docker=docker)
                output = self.root / f"offline-{docker}.tar"
                self.build(ref, output, chart_version)
                with tarfile.open(output) as bundle:
                    self.assertEqual(bundle.extractfile(f"csghub-{chart_version}.tgz").read(), self.chart.read_bytes())
                    self.assertEqual(bundle.extractfile("image-ref.txt").read().decode().strip(), ref)
                    with tarfile.open(fileobj=bundle.extractfile("llmwiki-linux-amd64.oci.tar")) as image:
                        root, = json.load(image.extractfile("index.json"))["manifests"]
                        self.assertEqual(root["digest"], ref.split("@")[1])
                        self.assertEqual(root["annotations"]["io.containerd.image.name"], ref)
                        self.assertEqual(root["platform"], {"os": "linux", "architecture": "amd64"})
                        for name, data in members.items():
                            if name.startswith("blobs/"):
                                self.assertEqual(image.extractfile(name).read(), data)

    def test_invalid_image_never_publishes_an_offline_package(self):
        cases = [
            ({"damaged": "missing-layer"}, "layer"),
            ({"damaged": "layer-hash"}, "digest"),
            ({"damaged": "config-hash"}, "digest"),
            ({"architecture": "arm64"}, "amd64"),
        ]
        for settings, expected in cases:
            with self.subTest(settings=settings):
                ref, _ = image_fixture(self.saved, **settings)
                output = self.root / "offline.tar"
                with self.assertRaisesRegex(ValueError, expected):
                    self.build(ref, output)
                self.assertFalse(output.exists())
