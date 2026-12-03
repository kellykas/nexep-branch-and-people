-- Storage audit: two buckets exist.
--
--   branding     public = true    logos, shown on the signed-out sign-in screen
--   staff-photos public = false   faces, personal data, private on purpose
--
-- staff-photos is correct as it stands: no policy for anon, and the public object
-- endpoint answers "Bucket not found" for it. Nothing to change.
--
-- branding is public because the logo must load for a visitor with no session.
-- That part is fine, and it does not depend on this policy: for a public bucket
-- the storage API serves /object/public/... without consulting RLS, which is the
-- URL getPublicUrl() returns. What the anon SELECT policy adds is nothing for
-- loading the logo and everything for enumerating the bucket: it lets an
-- anonymous caller use the object API and POST /object/list/branding to discover
-- every object name in it. The bucket is empty today, so the probe returned an
-- empty list, but that changes the moment a logo is uploaded.
--
-- Keeping SELECT for authenticated preserves the signed-in behaviour (settings
-- page preview, admin tooling). Anonymous downloads keep working through the
-- public bucket URL.

BEGIN;

DROP POLICY IF EXISTS branding_public_read ON storage.objects;

CREATE POLICY branding_public_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'branding');

COMMIT;
