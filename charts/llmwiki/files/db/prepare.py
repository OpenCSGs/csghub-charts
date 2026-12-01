"""Provision one dedicated PRD112 database on PostgreSQL 15."""

import hashlib
import os
from pathlib import Path
import re
from urllib.parse import parse_qs, unquote, urlsplit

import psycopg
from psycopg import sql


CA = "/var/run/secrets/llmwiki-db/ca.crt"
BOOTSTRAP_SHA256 = "1441ed9c7031eb711527c057134ce28ee3a14738229e8a48edbac0e1a8169c16"
RUNTIME = {
    "API_DSN": "llmwiki_backend",
    "PROVISIONER_DSN": "llmwiki_backend",
    "MCP_DSN": "llmwiki_mcp",
    "WORKER_DSN": "llmwiki_worker",
    "INDEX_ADMIN_DSN": "llmwiki_index_admin",
}
IDENTIFIER = re.compile(r"[a-z_][a-z0-9_]{0,62}")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def credentials(key):
    url = urlsplit(os.environ[key])
    query = parse_qs(url.query, keep_blank_values=True, strict_parsing=True)
    require(
        url.scheme in {"postgresql", "postgres"} and url.hostname and "," not in url.hostname
        and not url.fragment and url.username and url.password and url.path.startswith("/")
        and query == {"sslmode": ["verify-full"], "sslrootcert": [CA]},
        f"{key} must be a single PostgreSQL URI with credentials, verify-full and the mounted CA",
    )
    return dict(host=url.hostname, port=url.port or 5432, user=unquote(url.username),
                password=unquote(url.password), dbname=unquote(url.path[1:]),
                sslmode="verify-full", sslrootcert=CA, connect_timeout=10,
                options="-csearch_path=pg_catalog,public")


def set_new_password(conn, role, password):
    # Only called in the transaction that creates the role. Send a SCRAM verifier
    # as a bound parameter and keep it out of PostgreSQL statement/parameter logs.
    verifier = conn.pgconn.encrypt_password(password.encode(), role.encode(), b"scram-sha-256")
    conn.execute("SET LOCAL log_parameter_max_length = 0")
    conn.execute("SET LOCAL log_parameter_max_length_on_error = 0")
    conn.execute("SELECT set_config('llmwiki.new_role', %s, true), "
                 "set_config('llmwiki.scram', %s, true)", (role, verifier.decode("ascii")))
    conn.execute("""
        DO $ddl$
        BEGIN
            EXECUTE format('ALTER ROLE %I PASSWORD %L', current_setting('llmwiki.new_role'),
                           current_setting('llmwiki.scram'));
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'Could not initialize the new LLMWiki role password';
        END
        $ddl$
        """)


def check_server(conn):
    require(conn.info.server_version // 10000 == 15, "PRD112 bootstrap requires PostgreSQL 15")
    require(conn.execute("SELECT EXISTS (SELECT FROM pg_available_extension_versions "
                         "WHERE name = 'vector' AND version = '0.8.0')").fetchone()[0],
            "Install the pgvector 0.8.0 extension files on the PostgreSQL server first")


def initialize(conn, database, schema, passwords, marker, bootstrap):
    # The role manifest, its passwords, database ACLs and completion marker all
    # commit together. Re-entering prepare after a crash can never re-key a role.
    with conn.transaction():
        require(not conn.execute("SELECT EXISTS (SELECT FROM pg_roles "
                                 "WHERE starts_with(rolname::text, 'llmwiki_'))").fetchone()[0],
                "Reserved LLMWiki roles exist on this instance; refusing to adopt them")
        require(not conn.execute("""
            SELECT EXISTS (SELECT FROM pg_namespace WHERE nspname NOT IN ('public', 'information_schema')
                           AND NOT starts_with(nspname::text, 'pg_'))
                OR EXISTS (SELECT FROM pg_class WHERE relnamespace = 'public'::regnamespace)
                OR EXISTS (SELECT FROM pg_proc WHERE pronamespace = 'public'::regnamespace)
                OR EXISTS (SELECT FROM pg_type WHERE typnamespace = 'public'::regnamespace)
                OR EXISTS (SELECT FROM pg_extension WHERE extname <> 'plpgsql')
            """).fetchone()[0],
                "Pending LLMWiki database is no longer empty")
        # Use the pinned SQL body in our transaction. Explicitly place vector in
        # public so its types are available to the application migrations.
        conn.execute("CREATE EXTENSION vector WITH SCHEMA public VERSION '0.8.0'")
        conn.execute(bootstrap)
        for role, password in passwords.items():
            set_new_password(conn, role, password)
        db = sql.Identifier(database)
        conn.execute(sql.SQL("REVOKE ALL ON DATABASE {} FROM PUBLIC").format(db))
        conn.execute(sql.SQL("GRANT CREATE, CONNECT ON DATABASE {} TO llmwiki_owner").format(db))
        conn.execute(sql.SQL("GRANT CONNECT ON DATABASE {} TO llmwiki_backend, llmwiki_mcp, "
                             "llmwiki_worker, llmwiki_index_admin, llmwiki_migrator, "
                             "llmwiki_retention, llmwiki_audit_exporter").format(db))
        conn.execute(sql.SQL("GRANT llmwiki_owner TO {}").format(sql.Identifier(schema["user"])))
        conn.execute(sql.SQL("COMMENT ON DATABASE {} IS {}").format(db, sql.Literal(marker)))
        conn.execute(sql.SQL("ALTER DATABASE {} CONNECTION LIMIT -1").format(db))


def provision(control, admin, schema, passwords, marker, bootstrap):
    database, login = schema["dbname"], schema["user"]
    # PostgreSQL advisory locks are scoped to the connected database. Every
    # install connects to postgres and uses the same lock for the fixed role names.
    control.execute("SELECT pg_advisory_lock(1783999061, 112)")
    check_server(control)
    db = control.execute("""
        SELECT pg_get_userbyid(datdba), shobj_description(oid, 'pg_database'), datconnlimit
        FROM pg_database WHERE datname = %s
        """, (database,)).fetchone()
    role = control.execute("""
        SELECT shobj_description(oid, 'pg_authid'), rolcanlogin AND NOT
               (rolsuper OR rolcreatedb OR rolcreaterole OR rolinherit OR rolreplication OR rolbypassrls)
        FROM pg_roles WHERE rolname = %s
        """, (login,)).fetchone()
    require(role is None or role == (marker, True),
            "Schema role already belongs to another installation or has unexpected privileges")
    require(db is None or (role and db[0] == login and
            (db[1] == marker or (db[1] is None and db[2] == 0))),
            "Target database already exists outside this installation")
    if db and db[1] == marker:
        return
    if role is not None:
        require(not control.execute("""
            SELECT EXISTS (SELECT FROM pg_auth_members m JOIN pg_roles r
                           ON r.oid IN (m.member, m.roleid) WHERE r.rolname = %s)
            """, (login,)).fetchone()[0], "Pending schema role has unexpected memberships")
    require(not control.execute("SELECT EXISTS (SELECT FROM pg_roles "
                                "WHERE starts_with(rolname::text, 'llmwiki_'))").fetchone()[0],
            "Reserved LLMWiki roles already exist on this instance; refusing to adopt them")
    if role is None:
        with control.transaction():
            control.execute(sql.SQL("CREATE ROLE {} LOGIN NOSUPERUSER NOCREATEDB "
                                    "NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS")
                            .format(sql.Identifier(login)))
            set_new_password(control, login, schema["password"])
            control.execute(sql.SQL("COMMENT ON ROLE {} IS {}").format(
                sql.Identifier(login), sql.Literal(marker)))
    if db is None:
        # CREATE DATABASE cannot share a transaction with the ownership marker.
        # The restricted, marked owner and connection limit identify a retry.
        control.execute(sql.SQL("CREATE DATABASE {} OWNER {} TEMPLATE template0 CONNECTION LIMIT 0")
                        .format(sql.Identifier(database), sql.Identifier(login)))
    with psycopg.connect(**{**admin, "dbname": database}, autocommit=True) as target:
        initialize(target, database, schema, passwords, marker, bootstrap)


def main():
    # No service files, secondary hosts, PGOPTIONS or password fallbacks supplied
    # by the container environment may redirect these privileged connections.
    for key in list(os.environ):
        if key.startswith("PG"):
            del os.environ[key]
    admin, schema = credentials("ADMIN_DSN"), credentials("SCHEMA_DSN")
    database, login = schema["dbname"], schema["user"]
    require(database == os.environ["EXPECTED_DATABASE"] and re.fullmatch(r"[A-Za-z][A-Za-z0-9_]{0,62}", database)
            and database not in {"postgres", "template0", "template1"},
            "Expected a dedicated application database")
    require(IDENTIFIER.fullmatch(login) and not login.startswith(("pg_", "llmwiki_"))
            and login != admin["user"] and admin["dbname"] == "postgres"
            and not admin["user"].startswith("llmwiki_"), "Invalid bootstrap administrator or schema identity")
    accounts = [schema]
    passwords = {}
    for key, role in RUNTIME.items():
        account = credentials(key)
        require(account["user"] == role and account["dbname"] == database,
                f"{key} has the wrong role or database")
        require(role not in passwords or passwords[role] == account["password"],
                "API and provisioner must use the same backend credentials")
        if role not in passwords:
            accounts.append(account)
        passwords[role] = account["password"]
    require(all((a["host"], a["port"]) == (admin["host"], admin["port"]) for a in accounts),
            "All role Secrets must target the administrator's PostgreSQL host and port")
    site = os.environ["INSTALLATION_SITE"]
    require(re.fullmatch(r"[a-z0-9.-]+(/[a-z0-9.-]+){2}", site), "Invalid Helm installation site")
    marker = f"llmwiki-bootstrap:v1/{site}/{database}/{login}"
    source = Path(__file__).with_name("bootstrap.sql").read_text().rstrip("\n") + "\n"
    require(hashlib.sha256(source.encode()).hexdigest() == BOOTSTRAP_SHA256,
            "Unexpected PRD112 bootstrap SQL")
    bootstrap = source.removeprefix("BEGIN;\n").removesuffix("COMMIT;\n")
    with psycopg.connect(**admin, autocommit=True) as control:
        provision(control, admin, schema, passwords, marker, bootstrap)
        for account in accounts:
            with psycopg.connect(**account) as conn:
                require(conn.execute("SELECT current_user, current_database()").fetchone()
                        == (account["user"], database), "LLMWiki login identity verification failed")


if __name__ == "__main__":
    try:
        main()
    except psycopg.Error as exc:
        raise SystemExit(f"LLMWiki database bootstrap failed ({type(exc).__name__}, SQLSTATE {exc.sqlstate})") from None
    except (KeyError, ValueError, UnicodeError, OSError):
        raise SystemExit("Invalid bootstrap configuration or unreadable bootstrap SQL") from None
