-- 007: Per-user storage isolation, recovery-key upserts, and self-service account deletion.
-- Run this in the Supabase SQL editor after 001-006.

-- ---------------------------------------------------------------------------
-- 1. Storage: every user may only touch files under their own "<user id>/" folder.
--    The policies from 005 let ANY signed-in user read or upload ANY object in
--    the bucket. Files are encrypted on the device, but ciphertext should still
--    not be readable by other accounts.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Authenticated Users upload vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated Users access own vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Users read own vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Users upload own vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Users update own vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Users delete own vault objects" ON storage.objects;

CREATE POLICY "Users read own vault objects" ON storage.objects FOR SELECT
    USING (bucket_id = 'vault-documents' AND (storage.foldername(name))[1] = auth.uid()::text);
CREATE POLICY "Users upload own vault objects" ON storage.objects FOR INSERT
    WITH CHECK (bucket_id = 'vault-documents' AND (storage.foldername(name))[1] = auth.uid()::text);
CREATE POLICY "Users update own vault objects" ON storage.objects FOR UPDATE
    USING (bucket_id = 'vault-documents' AND (storage.foldername(name))[1] = auth.uid()::text);
CREATE POLICY "Users delete own vault objects" ON storage.objects FOR DELETE
    USING (bucket_id = 'vault-documents' AND (storage.foldername(name))[1] = auth.uid()::text);

-- ---------------------------------------------------------------------------
-- 2. Recovery key: the app upserts one row per user (on_conflict=user_id).
--    recovery_metadata.user_id is already UNIQUE from 004, so nothing else is needed.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- 3. "Delete Account & Clear Vault": lets a signed-in user delete their own
--    auth account. The app deletes vault rows and files first; deleting the
--    auth user then cascades to profiles, audit_logs and anything left over.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_my_account()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    uid UUID := auth.uid();
BEGIN
    IF uid IS NULL THEN
        RAISE EXCEPTION 'Not signed in';
    END IF;
    -- families.owner_id is ON DELETE RESTRICT, so remove the user's families first.
    DELETE FROM public.families WHERE owner_id = uid;
    DELETE FROM auth.users WHERE id = uid;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;
