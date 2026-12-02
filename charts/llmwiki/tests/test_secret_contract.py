"""Check the installer's Secret checklist against the rendered chart."""

import json
from pathlib import Path
import re
import subprocess
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1]


def render(template):
    manifest = subprocess.check_output(
        ["helm", "template", "llmwiki", str(CHART), "--show-only", f"templates/{template}"],
        text=True,
    )
    return yaml.safe_load(manifest)


class SecretContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        readme = (CHART / "README.md").read_text(encoding="utf-8")
        cls.rows = dict(re.findall(r"^\|\s*`([^`]+)`\s*\|([^|\n]+)\|\s*$", readme, re.MULTILINE))

    def test_required_migration_keys_are_listed_under_their_secret(self):
        containers = render("db-job.yaml")["spec"]["template"]["spec"]["containers"]
        migrate = next(container for container in containers if container["name"] == "migrate")
        required = {}
        for env in migrate["env"]:
            ref = env.get("valueFrom", {}).get("secretKeyRef")
            if ref and not ref.get("optional", False):
                required[env["name"]] = (ref["name"], ref["key"])

        adapter_key = "LLM_WIKI_OPENCSG_ADAPTER_BUILD_SHA"
        self.assertEqual(required[adapter_key], ("llmwiki-api-env", adapter_key))

        for secret, key in required.values():
            with self.subTest(secret=secret, key=key):
                self.assertIn(f"`{key}`", self.rows[secret])

    def test_prd112_model_keys_are_listed_for_each_runtime_secret(self):
        spec = json.loads(render("configmap.yaml")["data"]["spec.json"])
        secrets = yaml.safe_load((CHART / "values.yaml").read_text())["runtimeSecrets"]
        self.assertEqual(spec["content_runtime"]["worker_env_secret"], secrets["worker"])
        self.assertEqual(spec["env_secret"], secrets["mcp"])
        for secret in (secrets["worker"], secrets["mcp"]):
            for key in ("LLM_WIKI_API_KEY", "LLM_WIKI_OPENCSG_ADAPTER_BUILD_SHA", "LLM_WIKI_RERANK_PROTOCOL"):
                with self.subTest(secret=secret, key=key):
                    self.assertIn(f"`{key}`", self.rows[secret])
