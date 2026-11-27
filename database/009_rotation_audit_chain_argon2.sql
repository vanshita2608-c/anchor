-- 009: Group key rotation and a tamper-evident audit log (plus notes on Argon2id).
-- Run after 001-008 in the Supabase SQL editor. Safe to run more than once.

-- ---------------------------------------------------------------------------
-- 1. Group key rotation
--    Every group item records which version of the group key encrypted it.
--    When someone leaves or is removed, the group is flagged; the next owner or
--    admin to open Anchor generates a new key, re-encrypts every item, shares
--    the new key with the remaining members and deletes the old shares.
-- ---------------------------------------------------------------------------
ALTER TABLE public.documents ADD COLUMN IF NOT EXISTS key_version INT NOT NULL DEFAULT 1;
ALTER TABLE public.password_items ADD COLUMN IF NOT EXISTS key_version INT NOT NULL DEFAULT 1;
ALTER TABLE public.families ADD COLUMN IF NOT EXISTS key_version INT NOT NULL DEFAULT 1;
ALTER TABLE public.families ADD COLUMN IF NOT EXISTS needs_key_rotation BOOLEAN NOT NULL DEFAULT FALSE;
-- The lowest key version nobody who has left could know. Rotation must move
-- every item to at least this version.
ALTER TABLE public.families ADD COLUMN IF NOT EXISTS min_key_version INT NOT NULL DEFAULT 1;

-- Flags the group whenever a membership ends, however it ends (leave, removal).
CREATE OR REPLACE FUNCTION public.flag_family_key_rotation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
    UPDATE families
       SET needs_key_rotation = TRUE,
           min_key_version = GREATEST(min_key_version, key_version + 1)
     WHERE id = OLD.family_id;
    RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS trg_flag_key_rotation ON public.family_members;
CREATE TRIGGER trg_flag_key_rotation
    AFTER DELETE ON public.family_members
    FOR EACH ROW EXECUTE FUNCTION public.flag_family_key_rotation();

-- ---------------------------------------------------------------------------
-- 2. Tamper-evident audit log
--    Each entry stores a sequence number and an HMAC-SHA256 that chains it to
--    the previous entry, keyed with a key derived from the user's vault key.
--    The server can't forge or silently edit entries without breaking the chain.
-- ---------------------------------------------------------------------------
ALTER TABLE public.audit_logs ADD COLUMN IF NOT EXISTS seq BIGINT;
ALTER TABLE public.audit_logs ADD COLUMN IF NOT EXISTS occurred_at TEXT;
ALTER TABLE public.audit_logs ADD COLUMN IF NOT EXISTS prev_hash TEXT;
ALTER TABLE public.audit_logs ADD COLUMN IF NOT EXISTS entry_hash TEXT;
-- One entry per position in each user's chain (two devices racing for the
-- same number makes the second retry with the new tail).
CREATE UNIQUE INDEX IF NOT EXISTS uq_audit_user_seq ON public.audit_logs(user_id, seq) WHERE seq IS NOT NULL;

-- Audit entries can be added but never changed or removed through the API
-- (no UPDATE or DELETE policy exists). This just makes the intent explicit.
REVOKE UPDATE, DELETE ON public.audit_logs FROM anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Argon2id master-password key derivation needs no schema change: the full
--    parameters are stored in user_keys.kdf_algorithm, e.g.
--    'ARGON2ID:m=65536,t=3,p=4'. Rows still saying 'PBKDF2-SHA256' are
--    upgraded by the app the next time that user unlocks.
-- ---------------------------------------------------------------------------
