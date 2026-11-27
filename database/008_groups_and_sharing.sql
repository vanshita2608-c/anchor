-- 008: Multiple family groups, end-to-end encrypted sharing, and invitations
-- that can actually be accepted. Run after 001-007 in the Supabase SQL editor.
--
-- Model:
--   * Every user publishes an X25519 public key (user_public_keys). The private
--     key is stored encrypted with their vault key; the server can't read it.
--   * Every group has a random AES-256 group key, stored once per member in
--     family_key_shares, wrapped to that member's public key.
--   * documents / password_items with family_id = NULL are Personal (vault key);
--     with a family_id they belong to that group (group key).
--   * Row-level security lets only group members read a group's rows and files.

-- ---------------------------------------------------------------------------
-- 1. Tables and columns
-- ---------------------------------------------------------------------------

-- One person may own many groups.
DROP INDEX IF EXISTS public.uq_families_owner;

CREATE TABLE IF NOT EXISTS public.user_public_keys (
    user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
    public_key TEXT NOT NULL,              -- base64url X25519 public key
    wrapped_private_key TEXT NOT NULL,     -- private key, AES-256-GCM under the user's vault key
    algorithm TEXT NOT NULL DEFAULT 'X25519',
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.family_key_shares (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    family_id UUID NOT NULL REFERENCES public.families(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    key_version INT NOT NULL DEFAULT 1,
    wrapped_group_key TEXT NOT NULL,       -- group key, X25519 + HKDF-SHA256 + AES-256-GCM
    sender_public_key TEXT NOT NULL,       -- public key of whoever wrapped it
    created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE (family_id, user_id, key_version)
);
CREATE INDEX IF NOT EXISTS idx_key_shares_user ON public.family_key_shares(user_id);

-- Members can't read each other's profiles, so names are kept on the membership.
ALTER TABLE public.family_members ADD COLUMN IF NOT EXISTS display_name TEXT;
ALTER TABLE public.family_members ADD COLUMN IF NOT EXISTS email TEXT;
CREATE INDEX IF NOT EXISTS idx_family_members_user ON public.family_members(user_id);

-- The invitee can't read the group before joining, so the invitation carries its name.
ALTER TABLE public.family_invitations ADD COLUMN IF NOT EXISTS family_name TEXT;
ALTER TABLE public.family_invitations ADD COLUMN IF NOT EXISTS inviter_name TEXT;
CREATE INDEX IF NOT EXISTS idx_invitations_email ON public.family_invitations(lower(invitee_email));

CREATE INDEX IF NOT EXISTS idx_documents_family ON public.documents(family_id);
CREATE INDEX IF NOT EXISTS idx_passwords_family ON public.password_items(family_id);

ALTER TABLE public.user_public_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.family_key_shares ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------------
-- 2. Helpers. SECURITY DEFINER so policies can check membership without
--    recursing into family_members' own policies.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.current_email()
RETURNS TEXT LANGUAGE sql STABLE AS $$
    SELECT lower(coalesce(auth.jwt() ->> 'email', ''));
$$;

CREATE OR REPLACE FUNCTION public.family_role_of(fid UUID)
RETURNS public.family_role LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    SELECT CASE
        WHEN EXISTS (SELECT 1 FROM families WHERE id = fid AND owner_id = auth.uid()) THEN 'OWNER'::family_role
        ELSE (SELECT role FROM family_members WHERE family_id = fid AND user_id = auth.uid())
    END;
$$;

CREATE OR REPLACE FUNCTION public.is_family_member(fid UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
    SELECT public.family_role_of(fid) IS NOT NULL;
$$;

CREATE OR REPLACE FUNCTION public.is_family_admin(fid UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
    SELECT coalesce(public.family_role_of(fid) IN ('OWNER', 'ADMIN'), false);
$$;

-- Owners, admins and members may add and edit items; viewers and emergency contacts only read.
CREATE OR REPLACE FUNCTION public.is_family_editor(fid UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
    SELECT coalesce(public.family_role_of(fid) IN ('OWNER', 'ADMIN', 'MEMBER'), false);
$$;

-- Storage object names are "family/<uuid>/<doc id>"; returns NULL for anything else.
CREATE OR REPLACE FUNCTION public.family_id_from_path(object_name TEXT)
RETURNS UUID LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE
        WHEN split_part(object_name, '/', 1) = 'family'
         AND split_part(object_name, '/', 2) ~ '^[0-9a-fA-F-]{36}$'
        THEN split_part(object_name, '/', 2)::uuid
    END;
$$;

-- ---------------------------------------------------------------------------
-- 3. Policies
-- ---------------------------------------------------------------------------

-- families
DROP POLICY IF EXISTS "Owners manage own family" ON public.families;
DROP POLICY IF EXISTS "Members read their families" ON public.families;
DROP POLICY IF EXISTS "Users create families they own" ON public.families;
DROP POLICY IF EXISTS "Admins rename families" ON public.families;
DROP POLICY IF EXISTS "Owners delete families" ON public.families;
CREATE POLICY "Members read their families" ON public.families FOR SELECT
    USING (owner_id = auth.uid() OR public.is_family_member(id));
CREATE POLICY "Users create families they own" ON public.families FOR INSERT
    WITH CHECK (owner_id = auth.uid());
CREATE POLICY "Admins rename families" ON public.families FOR UPDATE
    USING (public.is_family_admin(id)) WITH CHECK (public.is_family_admin(id));
CREATE POLICY "Owners delete families" ON public.families FOR DELETE
    USING (owner_id = auth.uid());

-- family_members (joining an invited group goes through accept_invitation below)
DROP POLICY IF EXISTS "Members read memberships" ON public.family_members;
DROP POLICY IF EXISTS "Owners add themselves" ON public.family_members;
DROP POLICY IF EXISTS "Admins change roles" ON public.family_members;
DROP POLICY IF EXISTS "Leave or remove members" ON public.family_members;
CREATE POLICY "Members read memberships" ON public.family_members FOR SELECT
    USING (public.is_family_member(family_id));
CREATE POLICY "Owners add themselves" ON public.family_members FOR INSERT
    WITH CHECK (user_id = auth.uid() AND role = 'OWNER'
                AND EXISTS (SELECT 1 FROM public.families f WHERE f.id = family_id AND f.owner_id = auth.uid()));
CREATE POLICY "Admins change roles" ON public.family_members FOR UPDATE
    USING (public.is_family_admin(family_id)) WITH CHECK (public.is_family_admin(family_id) AND role <> 'OWNER');
CREATE POLICY "Leave or remove members" ON public.family_members FOR DELETE
    USING ((user_id = auth.uid() AND role <> 'OWNER') OR (public.is_family_admin(family_id) AND role <> 'OWNER'));

-- family_invitations (the invitee reads theirs; accepting/declining is via RPC)
DROP POLICY IF EXISTS "Inviters manage own invitations" ON public.family_invitations;
DROP POLICY IF EXISTS "Read relevant invitations" ON public.family_invitations;
DROP POLICY IF EXISTS "Admins invite" ON public.family_invitations;
DROP POLICY IF EXISTS "Admins update invitations" ON public.family_invitations;
DROP POLICY IF EXISTS "Admins delete invitations" ON public.family_invitations;
CREATE POLICY "Read relevant invitations" ON public.family_invitations FOR SELECT
    USING (inviter_id = auth.uid() OR public.is_family_member(family_id) OR lower(invitee_email) = public.current_email());
CREATE POLICY "Admins invite" ON public.family_invitations FOR INSERT
    WITH CHECK (inviter_id = auth.uid() AND public.is_family_admin(family_id) AND role <> 'OWNER');
CREATE POLICY "Admins update invitations" ON public.family_invitations FOR UPDATE
    USING (public.is_family_admin(family_id)) WITH CHECK (public.is_family_admin(family_id) AND role <> 'OWNER');
CREATE POLICY "Admins delete invitations" ON public.family_invitations FOR DELETE
    USING (inviter_id = auth.uid() OR public.is_family_admin(family_id));

-- user_public_keys: public keys are public to signed-in users; only you write yours.
DROP POLICY IF EXISTS "Signed-in users read public keys" ON public.user_public_keys;
DROP POLICY IF EXISTS "Users manage own key pair" ON public.user_public_keys;
CREATE POLICY "Signed-in users read public keys" ON public.user_public_keys FOR SELECT
    USING (auth.role() = 'authenticated');
CREATE POLICY "Users manage own key pair" ON public.user_public_keys FOR ALL
    USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- family_key_shares: you read your own; admins read all of their group's (to see
-- who still needs access) and grant access only to actual members.
DROP POLICY IF EXISTS "Read own or managed key shares" ON public.family_key_shares;
DROP POLICY IF EXISTS "Admins grant group keys" ON public.family_key_shares;
DROP POLICY IF EXISTS "Remove key shares" ON public.family_key_shares;
CREATE POLICY "Read own or managed key shares" ON public.family_key_shares FOR SELECT
    USING (user_id = auth.uid() OR public.is_family_admin(family_id));
CREATE POLICY "Admins grant group keys" ON public.family_key_shares FOR INSERT
    WITH CHECK (public.is_family_admin(family_id)
                AND EXISTS (SELECT 1 FROM public.family_members m WHERE m.family_id = family_key_shares.family_id AND m.user_id = family_key_shares.user_id));
CREATE POLICY "Remove key shares" ON public.family_key_shares FOR DELETE
    USING (user_id = auth.uid() OR public.is_family_admin(family_id));

-- documents
DROP POLICY IF EXISTS "Users can select own documents" ON public.documents;
DROP POLICY IF EXISTS "Users can insert own documents" ON public.documents;
DROP POLICY IF EXISTS "Users can update own documents" ON public.documents;
DROP POLICY IF EXISTS "Users can delete own documents" ON public.documents;
CREATE POLICY "Users can select own documents" ON public.documents FOR SELECT USING (
    -- Group items are visible to current members only, even to whoever created them.
    (family_id IS NULL AND owner_id = auth.uid())
    OR (family_id IS NOT NULL AND public.is_family_member(family_id))
    OR id IN (SELECT item_id FROM public.shared_items WHERE recipient_id = auth.uid() AND revoked_at IS NULL AND item_type = 'DOCUMENT')
);
CREATE POLICY "Users can insert own documents" ON public.documents FOR INSERT WITH CHECK (
    owner_id = auth.uid() AND (family_id IS NULL OR public.is_family_editor(family_id))
);
CREATE POLICY "Users can update own documents" ON public.documents FOR UPDATE
    USING ((family_id IS NULL AND owner_id = auth.uid()) OR (family_id IS NOT NULL AND public.is_family_editor(family_id)))
    WITH CHECK ((family_id IS NULL AND owner_id = auth.uid()) OR (family_id IS NOT NULL AND public.is_family_editor(family_id)));
CREATE POLICY "Users can delete own documents" ON public.documents FOR DELETE USING (
    (family_id IS NULL AND owner_id = auth.uid())
    OR (family_id IS NOT NULL AND (public.is_family_admin(family_id)
                                   OR (owner_id = auth.uid() AND public.is_family_member(family_id))))
);

-- document_metadata follows its document (the subquery applies documents' policies).
DROP POLICY IF EXISTS "Users manage metadata of own documents" ON public.document_metadata;
CREATE POLICY "Users manage metadata of own documents" ON public.document_metadata FOR ALL
    USING (document_id IN (SELECT id FROM public.documents))
    WITH CHECK (document_id IN (SELECT id FROM public.documents d
                                WHERE (d.family_id IS NULL AND d.owner_id = auth.uid())
                                   OR (d.family_id IS NOT NULL AND public.is_family_editor(d.family_id))));

-- password_items
DROP POLICY IF EXISTS "Users can select own passwords" ON public.password_items;
DROP POLICY IF EXISTS "Users can insert own passwords" ON public.password_items;
DROP POLICY IF EXISTS "Users can update own passwords" ON public.password_items;
DROP POLICY IF EXISTS "Users can delete own passwords" ON public.password_items;
CREATE POLICY "Users can select own passwords" ON public.password_items FOR SELECT USING (
    -- Group items are visible to current members only, even to whoever created them.
    (family_id IS NULL AND owner_id = auth.uid())
    OR (family_id IS NOT NULL AND public.is_family_member(family_id))
    OR id IN (SELECT item_id FROM public.shared_items WHERE recipient_id = auth.uid() AND revoked_at IS NULL AND item_type = 'PASSWORD')
);
CREATE POLICY "Users can insert own passwords" ON public.password_items FOR INSERT WITH CHECK (
    owner_id = auth.uid() AND (family_id IS NULL OR public.is_family_editor(family_id))
);
CREATE POLICY "Users can update own passwords" ON public.password_items FOR UPDATE
    USING ((family_id IS NULL AND owner_id = auth.uid()) OR (family_id IS NOT NULL AND public.is_family_editor(family_id)))
    WITH CHECK ((family_id IS NULL AND owner_id = auth.uid()) OR (family_id IS NOT NULL AND public.is_family_editor(family_id)));
CREATE POLICY "Users can delete own passwords" ON public.password_items FOR DELETE USING (
    (family_id IS NULL AND owner_id = auth.uid())
    OR (family_id IS NOT NULL AND (public.is_family_admin(family_id)
                                   OR (owner_id = auth.uid() AND public.is_family_member(family_id))))
);

-- Storage: group files live under "family/<group id>/" (personal ones under "<user id>/", see 007).
DROP POLICY IF EXISTS "Members read group vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Editors upload group vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Editors update group vault objects" ON storage.objects;
DROP POLICY IF EXISTS "Editors delete group vault objects" ON storage.objects;
CREATE POLICY "Members read group vault objects" ON storage.objects FOR SELECT
    USING (bucket_id = 'vault-documents' AND public.is_family_member(public.family_id_from_path(name)));
CREATE POLICY "Editors upload group vault objects" ON storage.objects FOR INSERT
    WITH CHECK (bucket_id = 'vault-documents' AND public.is_family_editor(public.family_id_from_path(name)));
CREATE POLICY "Editors update group vault objects" ON storage.objects FOR UPDATE
    USING (bucket_id = 'vault-documents' AND public.is_family_editor(public.family_id_from_path(name)));
CREATE POLICY "Editors delete group vault objects" ON storage.objects FOR DELETE
    USING (bucket_id = 'vault-documents' AND public.is_family_editor(public.family_id_from_path(name)));

-- ---------------------------------------------------------------------------
-- 4. Accepting and declining invitations. Done server-side so an invitee can
--    never pick their own role or join a group they weren't invited to.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.accept_invitation(invitation_id UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    inv family_invitations%ROWTYPE;
    me UUID := auth.uid();
BEGIN
    IF me IS NULL THEN RAISE EXCEPTION 'Not signed in'; END IF;
    SELECT * INTO inv FROM family_invitations
     WHERE id = invitation_id AND lower(invitee_email) = public.current_email()
       AND status = 'PENDING' AND expires_at > NOW()
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Invitation not found or no longer valid'; END IF;

    INSERT INTO family_members (family_id, user_id, role, display_name, email)
    VALUES (inv.family_id, me, inv.role,
            coalesce((SELECT full_name FROM profiles WHERE id = me), inv.invitee_name),
            public.current_email())
    ON CONFLICT (family_id, user_id) DO NOTHING;

    UPDATE family_invitations SET status = 'ACCEPTED' WHERE id = inv.id;
    RETURN inv.family_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.decline_invitation(invitation_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
    UPDATE family_invitations SET status = 'DECLINED'
     WHERE id = invitation_id AND lower(invitee_email) = public.current_email() AND status = 'PENDING';
END;
$$;

REVOKE ALL ON FUNCTION public.accept_invitation(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.decline_invitation(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_invitation(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.decline_invitation(UUID) TO authenticated;

-- Account deletion (from 007) must also clear groups the user owns, including
-- other members' items in them, since families.owner_id is ON DELETE RESTRICT.
CREATE OR REPLACE FUNCTION public.delete_my_account()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    uid UUID := auth.uid();
BEGIN
    IF uid IS NULL THEN RAISE EXCEPTION 'Not signed in'; END IF;
    DELETE FROM documents WHERE family_id IN (SELECT id FROM families WHERE owner_id = uid);
    DELETE FROM password_items WHERE family_id IN (SELECT id FROM families WHERE owner_id = uid);
    DELETE FROM families WHERE owner_id = uid;
    DELETE FROM auth.users WHERE id = uid;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;
