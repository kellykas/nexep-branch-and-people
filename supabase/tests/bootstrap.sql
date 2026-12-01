-- Supabase-shaped shims for a vanilla Postgres cluster.
--
-- The tenant boundary lives in supabase/migrations/*.sql, and those migrations
-- are written against a real Supabase project: the auth schema, the storage
-- schema, the anon/authenticated/service_role roles and the realtime schema
-- all exist before migration one runs. This file recreates just enough of that
-- surface that the migrations apply unchanged to a throwaway database, which
-- is what makes the regression suite test the shipped schema rather than a
-- hand-written copy of it.
--
-- Keep this file small and boring. If a migration starts using a new Supabase
-- feature, add the smallest shim that lets it apply, never a stub that hides a
-- missing guarantee.

-- 1. Roles ----------------------------------------------------------------
-- Supabase connects as `authenticator` and switches into one of these. The
-- tests switch the same way, with `set local role`, so row level security and
-- every function grant behave exactly as they do in production.

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN NOINHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN NOINHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    CREATE ROLE service_role NOLOGIN NOINHERIT BYPASSRLS;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticator') THEN
    CREATE ROLE authenticator NOLOGIN;
  END IF;
END $$;

-- Local clusters can be reused between runs, so an earlier service_role may
-- exist without its production attribute. Set it explicitly: the platform
-- server functions write through this role and rely on it bypassing RLS.
ALTER ROLE service_role BYPASSRLS;

GRANT anon, authenticated, service_role TO authenticator;
GRANT anon, authenticated, service_role TO CURRENT_USER;

-- 2. auth -----------------------------------------------------------------
-- Only what the schema references: the user rows that profiles and postings
-- point at, and the three helpers the policies and security-definer functions
-- read their caller from.

CREATE SCHEMA IF NOT EXISTS auth;

CREATE TABLE IF NOT EXISTS auth.users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text,
  raw_user_meta_data jsonb NOT NULL DEFAULT '{}'::jsonb,
  email_confirmed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Supabase reads the caller from the JWT claims. Tests set those claims the
-- same way PostgREST does: `set_config('request.jwt.claim.sub', <uuid>, true)`.
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT NULLIF(
    COALESCE(
      NULLIF(current_setting('request.jwt.claim.sub', true), ''),
      NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'
    ),
    ''
  )::uuid
$$;

CREATE OR REPLACE FUNCTION auth.role()
RETURNS text LANGUAGE sql STABLE AS $$
  SELECT COALESCE(
    NULLIF(current_setting('request.jwt.claim.role', true), ''),
    NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'
  )
$$;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT COALESCE(NULLIF(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb)
$$;

GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
GRANT SELECT ON auth.users TO service_role;

-- 3. storage --------------------------------------------------------------
-- Branding and staff photos keep their objects here. The bucket rows and the
-- policies on storage.objects are part of the migrations, so the table shapes
-- have to match what those policies read.

CREATE SCHEMA IF NOT EXISTS storage;

CREATE TABLE IF NOT EXISTS storage.buckets (
  id text PRIMARY KEY,
  name text NOT NULL,
  public boolean NOT NULL DEFAULT false,
  file_size_limit bigint,
  allowed_mime_types text[],
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS storage.objects (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bucket_id text REFERENCES storage.buckets(id),
  name text NOT NULL,
  owner uuid,
  metadata jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

-- Supabase's own helper: the folder segments of an object path.
CREATE OR REPLACE FUNCTION storage.foldername(name text)
RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1]
$$;

GRANT USAGE ON SCHEMA storage TO anon, authenticated, service_role;
GRANT SELECT ON storage.buckets TO anon, authenticated, service_role;
GRANT ALL ON storage.objects TO anon, authenticated, service_role;

-- 4. realtime -------------------------------------------------------------
-- The service-request trigger publishes with realtime.send(). Nothing in the
-- test suite subscribes, so the shim only has to accept the call.

CREATE SCHEMA IF NOT EXISTS realtime;

CREATE OR REPLACE FUNCTION realtime.send(
  payload jsonb,
  event text,
  topic text,
  private boolean DEFAULT true
) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RETURN; END $$;

GRANT USAGE ON SCHEMA realtime TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION realtime.send(jsonb, text, text, boolean) TO anon, authenticated, service_role;

-- 5. Platform defaults ----------------------------------------------------
-- A real project grants the API roles access to everything in `public` and
-- relies on row level security to narrow it. Mirroring that is the point of
-- this suite: if a policy is missing or wrong, the grant lets the mistake
-- through, exactly as it would in production.

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
  GRANT ALL ON TABLES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  GRANT ALL ON SEQUENCES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  GRANT ALL ON FUNCTIONS TO anon, authenticated, service_role;

-- The `private` schema holds helpers that are not part of the API surface.
CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;
