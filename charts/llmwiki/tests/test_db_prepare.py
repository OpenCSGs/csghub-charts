"""Exercise bootstrap input validation before any PostgreSQL connection."""

import importlib.util
import os
from pathlib import Path
import unittest
from unittest.mock import patch


source = Path(__file__).resolve().parents[1] / "files/db/prepare.py"
spec = importlib.util.spec_from_file_location("prepare", source)
prepare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prepare)


def uri(role, database):
    return f"postgresql://{role}:test@db:5432/{database}?sslmode=verify-full&sslrootcert={prepare.CA}"


class BootstrapConfigurationTests(unittest.TestCase):
    def setUp(self):
        self.environment = {
            "EXPECTED_DATABASE": "CSGHub_Wiki",
            "INSTALLATION_SITE": "hub/csghub/wiki",
            "ADMIN_DSN": uri("postgres", "postgres"),
            "SCHEMA_DSN": uri("wiki_schema", "CSGHub_Wiki"),
            **{key: uri(role, "CSGHub_Wiki") for key, role in prepare.RUNTIME.items()},
        }

    def test_mixed_case_database_reaches_the_designated_server(self):
        with patch.dict(os.environ, self.environment, clear=True), patch.object(
            prepare.psycopg, "connect", side_effect=InterruptedError("connection boundary")
        ) as connect:
            with self.assertRaises(InterruptedError):
                prepare.main()
        self.assertEqual(connect.call_args.kwargs["dbname"], "postgres")
        self.assertEqual(connect.call_args.kwargs["host"], "db")

    def test_invalid_identity_or_transport_never_contacts_postgresql(self):
        cases = {
            "other host": {"API_DSN": self.environment["API_DSN"].replace("@db:", "@other:")},
            "other port": {"WORKER_DSN": self.environment["WORKER_DSN"].replace(":5432/", ":5444/")},
            "other database": {"INDEX_ADMIN_DSN": uri("llmwiki_index_admin", "OtherDB")},
            "wrong role": {"MCP_DSN": uri("llmwiki_backend", "CSGHub_Wiki")},
            "different backend passwords": {"PROVISIONER_DSN": self.environment["PROVISIONER_DSN"].replace(":test@", ":different@")},
            "disabled TLS verification": {"ADMIN_DSN": self.environment["ADMIN_DSN"].replace("verify-full", "require")},
            "unexpected connection override": {"ADMIN_DSN": self.environment["ADMIN_DSN"] + "&hostaddr=127.0.0.1"},
            "protected database": {"EXPECTED_DATABASE": "postgres", "SCHEMA_DSN": uri("wiki_schema", "postgres")},
            "reserved schema role": {"SCHEMA_DSN": uri("llmwiki_schema", "CSGHub_Wiki")},
            "missing site": {"INSTALLATION_SITE": ""},
        }
        for label, overrides in cases.items():
            with self.subTest(label), patch.dict(os.environ, self.environment | overrides, clear=True), patch.object(
                prepare.psycopg, "connect"
            ) as connect:
                with self.assertRaises(SystemExit):
                    prepare.main()
                connect.assert_not_called()
