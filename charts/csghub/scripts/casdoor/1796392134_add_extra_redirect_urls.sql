--
-- Append the extra redirect URLs to the CSGHub application
-- Services deployed next to CSGHub (e.g. Subsidy) sign in through the same
-- Casdoor application, so their callbacks have to be registered next to the
-- built-in /api/v1/callback/casdoor one. The list comes from
-- casdoor.extraRedirectURLs and is empty by default.
--

SELECT now() as "Execute Timestamp";

SELECT pg_catalog.set_config('search_path', 'public', false);

SET session.extra_redirect_urls = :'casdoor_extra_redirect_urls';

DO $$
DECLARE
    -- psql -v keeps the quotes the Job adds around the JSON array.
    extra_urls jsonb := coalesce(
        nullif(replace(coalesce(current_setting('session.extra_redirect_urls', true), ''), '''', ''), '')::jsonb,
        '[]'::jsonb
    );
    current_uris text;
    redirect_url text;
BEGIN
    IF jsonb_typeof(extra_urls) <> 'array' THEN
        RAISE EXCEPTION 'Error: casdoor.extraRedirectURLs must be a list of URLs';
    END IF;

    SELECT redirect_uris INTO current_uris FROM application WHERE name = 'CSGHub';

    IF NOT FOUND THEN
        RAISE NOTICE 'CSGHub application not found, skipping';
        RETURN;
    END IF;

    current_uris := coalesce(current_uris, '[]');

    FOR redirect_url IN SELECT jsonb_array_elements_text(extra_urls) LOOP
        IF jsonb_exists(current_uris::jsonb, redirect_url) THEN
            RAISE NOTICE 'Redirect URL % already exists for CSGHub, skipping', redirect_url;
        ELSE
            current_uris := (current_uris::jsonb || to_jsonb(redirect_url))::text;

            UPDATE application
            SET redirect_uris = current_uris
            WHERE name = 'CSGHub';

            RAISE NOTICE 'Redirect URL % appended to CSGHub application', redirect_url;
        END IF;
    END LOOP;
END $$;
