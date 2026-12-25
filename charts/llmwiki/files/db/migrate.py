"""Check the dedicated database and then run the PRD113 image's migration command."""

import hashlib
import os
from pathlib import Path
import sys
from urllib.parse import parse_qs, urlsplit

import psycopg

from backend.embedding.config import load_embedding_config
from backend.postgres.config import PostgresSettings
from backend.postgres.database import require_database_versions


APP = Path("/app")
# Must match the migration profile bundled in values.yaml image.digest (checked by tests/test_secret_contract.py).
PROFILE_SHA256 = "0b61265b7feeb28de225e463b0737e520cdd44ed1f951dadd7d396786a1b505e"
ROLES = {
    "llmwiki_owner", "llmwiki_backend", "llmwiki_worker", "llmwiki_index_admin",
    "llmwiki_mcp", "llmwiki_migrator", "llmwiki_audit_exporter", "llmwiki_retention",
}


def migrate():
    profile = APP / "backend/postgres/migration_profiles/prd.json"
    if hashlib.sha256(profile.read_bytes()).hexdigest() != PROFILE_SHA256:
        raise SystemExit("Image does not contain the expected PRD113 migration profile")
    # The release CLI treats an empty adapter SHA as "skip profile registration".
    load_embedding_config(APP).effective_adapter_sha(os.environ["LLM_WIKI_OPENCSG_ADAPTER_BUILD_SHA"])
    settings = PostgresSettings.from_environ(os.environ)
    database = os.environ["EXPECTED_DATABASE"]
    if settings.database != database or database in {"postgres", "template0", "template1"}:
        raise SystemExit("Schema Secret must name the configured dedicated LLMWiki database")
    transport = parse_qs(urlsplit(settings.database_url).query)
    if transport.get("sslmode") != ["verify-full"] or transport.get("sslrootcert") != [settings.ca_reference]:
        raise SystemExit("Schema Secret must use verify-full and the mounted database CA")

    with psycopg.connect(settings.database_url, connect_timeout=10) as conn:
        require_database_versions(conn)
        # This login is the database owner, with SET ROLE only to llmwiki_owner.
        # Reject cluster administrators, application logins and other role grants.
        login = conn.execute(
            """
            SELECT r.rolname, d.datname,
                   d.datdba = r.oid AND r.rolcanlogin AND NOT
                   (r.rolsuper OR r.rolcreatedb OR r.rolcreaterole OR r.rolinherit
                    OR r.rolreplication OR r.rolbypassrls)
            FROM pg_roles r JOIN pg_database d ON d.datname = current_database()
            WHERE r.rolname = current_user
            """
        ).fetchone()
        if login != (settings.role, database, True) or settings.role in ROLES:
            raise SystemExit("Migration requires a dedicated restricted schema login owning this database")
        memberships = conn.execute(
            """
            SELECT target.rolname, member.rolname, m.admin_option
            FROM pg_auth_members m
            JOIN pg_roles target ON target.oid = m.roleid
            JOIN pg_roles member ON member.oid = m.member
            WHERE target.rolname = ANY(%s) OR member.rolname = ANY(%s)
            """,
            (list(ROLES | {settings.role}), list(ROLES | {settings.role})),
        ).fetchall()
        if memberships != [("llmwiki_owner", settings.role, False)]:
            raise SystemExit("Unexpected membership in the LLMWiki role namespace")
        conn.execute("SET LOCAL ROLE llmwiki_owner")
        # bootstrap.sql creates this marker only in the dedicated, prepared DB.
        registered = conn.execute("SELECT role_name FROM public.llmwiki_runtime_role_manifest").fetchall()
        if {name for (name,) in registered} != ROLES:
            raise SystemExit("Incomplete PRD113 bootstrap in the configured database")
        roles = conn.execute(
            """
            SELECT rolname, rolcanlogin, rolsuper OR rolcreatedb OR rolcreaterole
                   OR rolinherit OR rolreplication OR rolbypassrls
            FROM pg_roles WHERE rolname = ANY(%s)
            """,
            (list(ROLES),),
        ).fetchall()
        if set(roles) != {(name, name != "llmwiki_owner", False) for name in ROLES}:
            raise SystemExit("Unexpected privileges for the LLMWiki database roles")

    command = [sys.executable, "scripts/postgres_migrate.py", "--mode", "schema-migration", "--lineage", "prd"]
    os.chdir(APP)
    os.execv(sys.executable, command)


if __name__ == "__main__":
    try:
        migrate()
    except psycopg.Error as exc:
        # Keep libpq connection details and provider error text out of Pod logs.
        raise SystemExit(f"LLMWiki database preflight failed ({type(exc).__name__}, SQLSTATE {exc.sqlstate})") from None
