BEGIN;

DO $$
DECLARE
    expected_role record;
    existing_role record;
BEGIN
    IF to_regclass('public.llmwiki_runtime_role_manifest') IS NOT NULL THEN
        RAISE EXCEPTION 'runtime role manifest already exists';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_roles
        WHERE rolname LIKE 'llmwiki\_%' ESCAPE '\'
          AND rolname NOT IN (
              'llmwiki_owner', 'llmwiki_migrator', 'llmwiki_backend', 'llmwiki_worker',
              'llmwiki_index_admin', 'llmwiki_mcp', 'llmwiki_audit_exporter', 'llmwiki_retention'
          )
    ) THEN
        RAISE EXCEPTION 'unexpected LLMWiki role present';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_auth_members AS membership
        JOIN pg_roles AS member_role ON member_role.oid = membership.member
        JOIN pg_roles AS granted_role ON granted_role.oid = membership.roleid
        WHERE member_role.rolname::text = ANY(ARRAY[
            'llmwiki_owner', 'llmwiki_migrator', 'llmwiki_backend', 'llmwiki_worker',
            'llmwiki_index_admin', 'llmwiki_mcp', 'llmwiki_audit_exporter', 'llmwiki_retention'
        ])
           OR granted_role.rolname::text = ANY(ARRAY[
            'llmwiki_owner', 'llmwiki_migrator', 'llmwiki_backend', 'llmwiki_worker',
            'llmwiki_index_admin', 'llmwiki_mcp', 'llmwiki_audit_exporter', 'llmwiki_retention'
        ])
    ) THEN
        RAISE EXCEPTION 'LLMWiki role graph contains membership edges';
    END IF;

    FOR expected_role IN
        SELECT * FROM (VALUES
            ('llmwiki_owner', false), ('llmwiki_migrator', true), ('llmwiki_backend', true),
            ('llmwiki_worker', true), ('llmwiki_index_admin', true), ('llmwiki_mcp', true),
            ('llmwiki_audit_exporter', true), ('llmwiki_retention', true)
        ) AS manifest(rolname, can_login)
    LOOP
        SELECT * INTO existing_role FROM pg_roles WHERE rolname = expected_role.rolname;
        IF FOUND AND (
            existing_role.rolcanlogin IS DISTINCT FROM expected_role.can_login
            OR existing_role.rolsuper OR existing_role.rolcreatedb OR existing_role.rolcreaterole
            OR existing_role.rolinherit OR existing_role.rolbypassrls OR existing_role.rolreplication
        ) THEN
            RAISE EXCEPTION 'LLMWiki role manifest does not match required privileges';
        END IF;
    END LOOP;
END
$$;

CREATE EXTENSION IF NOT EXISTS vector WITH VERSION '0.8.0';

DO $$
DECLARE
    expected_role record;
BEGIN
    IF (SELECT extversion FROM pg_extension WHERE extname = 'vector') IS DISTINCT FROM '0.8.0' THEN
        RAISE EXCEPTION 'pgvector extension version is not 0.8.0';
    END IF;

    FOR expected_role IN
        SELECT * FROM (VALUES
            ('llmwiki_owner', false), ('llmwiki_migrator', true), ('llmwiki_backend', true),
            ('llmwiki_worker', true), ('llmwiki_index_admin', true), ('llmwiki_mcp', true),
            ('llmwiki_audit_exporter', true), ('llmwiki_retention', true)
        ) AS manifest(rolname, can_login)
    LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = expected_role.rolname) THEN
            IF expected_role.can_login THEN
                EXECUTE format(
                    'CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION PASSWORD NULL',
                    expected_role.rolname
                );
            ELSE
                EXECUTE format(
                    'CREATE ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS NOREPLICATION',
                    expected_role.rolname
                );
            END IF;
        END IF;
    END LOOP;
END
$$;

CREATE TABLE public.llmwiki_runtime_role_manifest (
    role_name text PRIMARY KEY
);
ALTER TABLE public.llmwiki_runtime_role_manifest OWNER TO llmwiki_owner;

INSERT INTO public.llmwiki_runtime_role_manifest (role_name)
VALUES
    ('llmwiki_owner'), ('llmwiki_migrator'), ('llmwiki_backend'), ('llmwiki_worker'),
    ('llmwiki_index_admin'), ('llmwiki_mcp'), ('llmwiki_audit_exporter'), ('llmwiki_retention');

GRANT USAGE ON SCHEMA public TO
    llmwiki_migrator, llmwiki_backend, llmwiki_worker, llmwiki_index_admin,
    llmwiki_mcp, llmwiki_audit_exporter, llmwiki_retention;
GRANT SELECT ON public.llmwiki_runtime_role_manifest TO
    llmwiki_migrator, llmwiki_backend, llmwiki_worker, llmwiki_index_admin,
    llmwiki_mcp, llmwiki_audit_exporter, llmwiki_retention;

COMMIT;
