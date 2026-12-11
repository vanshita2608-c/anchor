-- 010: Scan-to-join QR invitations.
--
-- An owner/admin shows a QR code in person. It is single-use and expires in
-- 15 minutes. Whoever scans it joins the group with the role the admin chose,
-- but sees nothing until the admin compares safety codes and grants the group
-- key: joining gives membership, never the decryption key.
--
-- The code itself is never stored. invitation_code holds 'sha256:<hex>' of it,
-- so a member reading the invitations table can't lift a working code.
-- A QR invitation is a row with invitee_email NULL until someone uses it.

ALTER TABLE public.family_invitations ALTER COLUMN invitee_email DROP NOT NULL;

CREATE OR REPLACE FUNCTION public.accept_invitation_code(code TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    inv family_invitations%ROWTYPE;
    me UUID := auth.uid();
    my_name TEXT;
BEGIN
    IF me IS NULL THEN RAISE EXCEPTION 'Not signed in'; END IF;
    IF code IS NULL OR length(code) < 16 THEN RAISE EXCEPTION 'Invitation not found or no longer valid'; END IF;

    SELECT * INTO inv FROM family_invitations
     WHERE invitation_code = 'sha256:' || encode(sha256(convert_to(upper(code), 'UTF8')), 'hex')
       AND invitee_email IS NULL
       AND status = 'PENDING' AND expires_at > NOW()
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Invitation not found or no longer valid'; END IF;

    IF EXISTS (SELECT 1 FROM family_members WHERE family_id = inv.family_id AND user_id = me) THEN
        RAISE EXCEPTION 'You are already in this group';
    END IF;

    SELECT full_name INTO my_name FROM profiles WHERE id = me;
    INSERT INTO family_members (family_id, user_id, role, display_name, email)
    VALUES (inv.family_id, me, inv.role, coalesce(my_name, public.current_email()), public.current_email());

    -- Record who used it, so the admin's screen can say who joined.
    UPDATE family_invitations
       SET status = 'ACCEPTED', invitee_email = public.current_email(), invitee_name = coalesce(my_name, public.current_email())
     WHERE id = inv.id;
    RETURN inv.family_id;
END;
$$;
REVOKE ALL ON FUNCTION public.accept_invitation_code(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_invitation_code(TEXT) TO authenticated;

-- PostgREST caches the schema; make the new function callable right away.
NOTIFY pgrst, 'reload schema';
