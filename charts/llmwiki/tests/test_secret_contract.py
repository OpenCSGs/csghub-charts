"""Check the installer's Secret checklist against the rendered migration Job."""

from pathlib import Path
import re
import subprocess
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1]


class MigrationSecretContractTests(unittest.TestCase):
    def test_required_migration_keys_are_listed_under_their_secret(self):
        manifest = subprocess.check_output(
            ["helm", "template", "llmwiki", str(CHART), "--show-only", "templates/db-job.yaml"],
            text=True,
        )
        containers = yaml.safe_load(manifest)["spec"]["template"]["spec"]["containers"]
        migrate = next(container for container in containers if container["name"] == "migrate")
        required = {}
        for env in migrate["env"]:
            ref = env.get("valueFrom", {}).get("secretKeyRef")
            if ref and not ref.get("optional", False):
                required[env["name"]] = (ref["name"], ref["key"])

        adapter_key = "LLM_WIKI_OPENCSG_ADAPTER_BUILD_SHA"
        self.assertEqual(required[adapter_key], ("llmwiki-api-env", adapter_key))

        readme = (CHART / "README.md").read_text(encoding="utf-8")
        rows = dict(re.findall(r"^\|\s*`([^`]+)`\s*\|([^|\n]+)\|\s*$", readme, re.MULTILINE))
        for secret, key in required.values():
            with self.subTest(secret=secret, key=key):
                self.assertIn(f"`{key}`", rows[secret])
