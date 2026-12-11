-- Run with database/tests/run.sh. Each block acts as one user and checks what they can and cannot do.
\set ON_ERROR_STOP 1
\set QUIET 1
-- Four people: owner, member, viewer, outsider.
INSERT INTO auth.users VALUES
 ('00000000-0000-0000-0000-00000000000a','owner@x.com'),
 ('00000000-0000-0000-0000-00000000000b','member@x.com'),
 ('00000000-0000-0000-0000-00000000000c','viewer@x.com'),
 ('00000000-0000-0000-0000-00000000000d','outsider@x.com');
INSERT INTO profiles (id, email, full_name) SELECT id, email, split_part(email,'@',1) FROM auth.users;
INSERT INTO storage.buckets VALUES ('vault-documents','vault-documents',false,null,null) ON CONFLICT DO NOTHING;

CREATE FUNCTION pg_temp.as_user(u text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    json_build_object('sub', '00000000-0000-0000-0000-00000000000' || CASE u WHEN 'owner' THEN 'a' WHEN 'member' THEN 'b' WHEN 'viewer' THEN 'c' ELSE 'd' END,
                      'email', u || '@x.com', 'role','authenticated')::text, false);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.as_user(text) TO authenticated;

-- ------------------------------------------------------------ owner sets up
SET ROLE authenticated;
SELECT pg_temp.as_user('owner');
INSERT INTO families (id, owner_id, name) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'Mehta Family');
INSERT INTO families (id, owner_id, name) VALUES ('f0000000-0000-0000-0000-000000000002', auth.uid(), 'Second Group');
INSERT INTO family_members (family_id, user_id, role) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'OWNER');
INSERT INTO family_invitations (family_id, inviter_id, invitee_email, role, invitation_code, expires_at, family_name)
VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'member@x.com', 'MEMBER', 'c1', now() + interval '1 day', 'Mehta Family'),
       ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'viewer@x.com', 'VIEWER', 'c2', now() + interval '1 day', 'Mehta Family');
INSERT INTO password_items (owner_id, family_id, website_title, username, encrypted_password, password_nonce)
VALUES (auth.uid(), 'f0000000-0000-0000-0000-000000000001', 'enc1:group', 'enc1:u', 'ct', 'n'),
       (auth.uid(), NULL, 'enc1:personal', 'enc1:u', 'ct', 'n');
INSERT INTO storage.objects (bucket_id, name) VALUES ('vault-documents', 'family/f0000000-0000-0000-0000-000000000001/doc1');
DO $$ BEGIN ASSERT (SELECT count(*) FROM families) = 2, 'owner sees both own groups (multi-group)'; END $$;
\echo PASS owner can create several groups, invite, add group and personal items

-- -------------------------------------------------------- outsider is blocked
SELECT pg_temp.as_user('outsider');
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM families) = 0, 'outsider sees no groups';
  ASSERT (SELECT count(*) FROM password_items) = 0, 'outsider sees no items';
  ASSERT (SELECT count(*) FROM family_invitations) = 0, 'outsider sees no invitations';
  ASSERT (SELECT count(*) FROM storage.objects) = 0, 'outsider sees no group files';
END $$;
DO $$ BEGIN
  PERFORM accept_invitation((SELECT id FROM family_invitations LIMIT 1));
  RAISE EXCEPTION 'FAIL outsider accepted an invitation';
EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
END $$;
DO $$ BEGIN
  INSERT INTO family_members (family_id, user_id, role) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'ADMIN');
  RAISE EXCEPTION 'FAIL outsider joined directly';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ BEGIN
  INSERT INTO password_items (owner_id, family_id, website_title, username, encrypted_password, password_nonce)
  VALUES (auth.uid(), 'f0000000-0000-0000-0000-000000000001', 'x', 'x', 'x', 'x');
  RAISE EXCEPTION 'FAIL outsider wrote into the group';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
\echo PASS outsider cannot see, join, accept or write into the group

-- ------------------------------------------------- member accepts invitation
SELECT pg_temp.as_user('member');
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM family_invitations) = 1, 'invitee sees only their own invitation';
  ASSERT (SELECT count(*) FROM password_items) = 0, 'not a member yet';
END $$;
SELECT accept_invitation((SELECT id FROM family_invitations WHERE invitee_email = 'member@x.com')) IS NOT NULL AS accepted \gset
DO $$ BEGIN
  ASSERT (SELECT role FROM family_members WHERE user_id = auth.uid()) = 'MEMBER', 'joined with the invited role, not a chosen one';
  ASSERT (SELECT count(*) FROM password_items) = 1, 'member sees the group item but not the owner''s personal item';
  ASSERT (SELECT count(*) FROM storage.objects) = 1, 'member reads group files';
  ASSERT (SELECT count(*) FROM families) = 1, 'member sees only the group they joined';
END $$;
INSERT INTO password_items (owner_id, family_id, website_title, username, encrypted_password, password_nonce)
VALUES (auth.uid(), 'f0000000-0000-0000-0000-000000000001', 'enc1:by-member', 'enc1:u', 'ct', 'n');
DO $$ BEGIN
  INSERT INTO family_key_shares (family_id, user_id, wrapped_group_key, sender_public_key)
  VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'x', 'x');
  RAISE EXCEPTION 'FAIL a member granted themselves the group key';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ DECLARE n int; BEGIN
  UPDATE family_members SET role = 'ADMIN' WHERE user_id = auth.uid();
  GET DIAGNOSTICS n = ROW_COUNT;
  ASSERT n = 0, 'member cannot promote themselves';
END $$;
DO $$ DECLARE n int; BEGIN
  DELETE FROM password_items WHERE website_title = 'enc1:group';
  GET DIAGNOSTICS n = ROW_COUNT;
  ASSERT n = 0, 'member cannot delete someone else''s group item';
END $$;
\echo PASS member joins via RPC with the invited role, reads and adds group items, cannot self-grant or escalate

-- -------------------------------------------------------- owner grants key
SELECT pg_temp.as_user('owner');
INSERT INTO family_key_shares (family_id, user_id, wrapped_group_key, sender_public_key)
VALUES ('f0000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000000b', 'wrapped', 'pk');
DO $$ BEGIN
  INSERT INTO family_key_shares (family_id, user_id, wrapped_group_key, sender_public_key)
  VALUES ('f0000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000000d', 'wrapped', 'pk');
  RAISE EXCEPTION 'FAIL key granted to a non-member';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ BEGIN ASSERT (SELECT count(*) FROM password_items) = 3, 'owner sees all items'; END $$;
\echo PASS owner grants the key to members only

-- ------------------------------------------------------------- viewer reads only
SELECT pg_temp.as_user('viewer');
SELECT accept_invitation((SELECT id FROM family_invitations WHERE invitee_email = 'viewer@x.com')) IS NOT NULL AS ok \gset
DO $$ BEGIN ASSERT (SELECT count(*) FROM password_items) = 2, 'viewer reads group items'; END $$;
DO $$ BEGIN
  INSERT INTO password_items (owner_id, family_id, website_title, username, encrypted_password, password_nonce)
  VALUES (auth.uid(), 'f0000000-0000-0000-0000-000000000001', 'x', 'x', 'x', 'x');
  RAISE EXCEPTION 'FAIL viewer added an item';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ DECLARE n int; BEGIN
  UPDATE password_items SET website_title = 'hacked';
  GET DIAGNOSTICS n = ROW_COUNT;
  ASSERT n = 0, 'viewer cannot edit';
END $$;
DO $$ BEGIN
  INSERT INTO storage.objects (bucket_id, name) VALUES ('vault-documents', 'family/f0000000-0000-0000-0000-000000000001/x');
  RAISE EXCEPTION 'FAIL viewer uploaded a group file';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ BEGIN ASSERT (SELECT count(*) FROM family_key_shares) = 0, 'viewer sees no one else''s key share'; END $$;
\echo PASS viewer can read but not add, edit or upload

-- --------------------------------------------------- member leaves the group
SELECT pg_temp.as_user('member');
DELETE FROM family_key_shares WHERE user_id = auth.uid();
DELETE FROM family_members WHERE user_id = auth.uid();
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM password_items WHERE family_id IS NOT NULL) = 0, 'after leaving, group items are gone';
  ASSERT (SELECT count(*) FROM storage.objects) = 0, 'after leaving, group files are gone';
END $$;
\echo PASS leaving a group removes access to its rows and files

-- ------------------------------------------------- 009: key rotation flag
SELECT pg_temp.as_user('owner');
DO $$ BEGIN
  ASSERT (SELECT needs_key_rotation FROM families WHERE id = 'f0000000-0000-0000-0000-000000000001'), 'leaving flags the group for key rotation';
  ASSERT (SELECT min_key_version FROM families WHERE id = 'f0000000-0000-0000-0000-000000000001') = 2, 'the old key version is marked unsafe';
END $$;
UPDATE families SET key_version = 2, needs_key_rotation = false WHERE id = 'f0000000-0000-0000-0000-000000000001';
DO $$ BEGIN ASSERT NOT (SELECT needs_key_rotation FROM families WHERE id = 'f0000000-0000-0000-0000-000000000001'), 'owner clears the flag after rotating'; END $$;
\echo PASS a member leaving flags the group and raises the minimum safe key version

-- ------------------------------------------------- 009: append-only audit chain
INSERT INTO audit_logs (user_id, action, seq, occurred_at, prev_hash, entry_hash) VALUES (auth.uid(), 'VAULT_UNLOCKED', 1, 't', 'GENESIS', 'h1');
DO $$ BEGIN
  INSERT INTO audit_logs (user_id, action, seq, occurred_at, prev_hash, entry_hash) VALUES (auth.uid(), 'FORK', 1, 't', 'GENESIS', 'h2');
  RAISE EXCEPTION 'FAIL two entries share one position';
EXCEPTION WHEN unique_violation THEN NULL; END $$;
DO $$ BEGIN
  UPDATE audit_logs SET action = 'NOTHING' WHERE user_id = auth.uid();
  RAISE EXCEPTION 'FAIL an audit entry was edited';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ BEGIN
  DELETE FROM audit_logs WHERE user_id = auth.uid();
  RAISE EXCEPTION 'FAIL an audit entry was deleted';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
\echo PASS audit entries are append-only and each position is unique

-- ----------------------------------------------------- personal file isolation
SELECT pg_temp.as_user('owner');
INSERT INTO storage.objects (bucket_id, name) VALUES ('vault-documents', '00000000-0000-0000-0000-00000000000a/mydoc');
SELECT pg_temp.as_user('viewer');
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM storage.objects WHERE name LIKE '00000000-0000-0000-0000-00000000000a/%') = 0, 'others cannot read my personal files (007)';
END $$;
DO $$ BEGIN
  INSERT INTO storage.objects (bucket_id, name) VALUES ('vault-documents', '00000000-0000-0000-0000-00000000000a/planted');
  RAISE EXCEPTION 'FAIL wrote into someone else''s folder';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
\echo PASS personal files are isolated per user

-- ------------------------------------------------------- QR invites (010)
SELECT pg_temp.as_user('owner');
INSERT INTO family_invitations (family_id, inviter_id, invitee_email, role, invitation_code, expires_at, family_name)
VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), NULL, 'VIEWER',
        'sha256:' || encode(sha256(convert_to('QRTESTCODEQRTESTCODE', 'UTF8')), 'hex'), now() + interval '15 minutes', 'Mehta Family'),
       ('f0000000-0000-0000-0000-000000000001', auth.uid(), NULL, 'ADMIN',
        'sha256:' || encode(sha256(convert_to('EXPIREDCODEEXPIREDCD', 'UTF8')), 'hex'), now() - interval '1 minute', 'Mehta Family');
SELECT pg_temp.as_user('viewer');
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM family_invitations WHERE invitee_email IS NULL) = 2, 'members see the pending QR rows';
  ASSERT (SELECT count(*) FROM family_invitations WHERE invitation_code LIKE '%QRTESTCODE%') = 0, 'but only a hash of the code';
END $$;
DO $$ BEGIN
  INSERT INTO family_invitations (family_id, inviter_id, invitee_email, role, invitation_code, expires_at)
  VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), NULL, 'ADMIN', 'sha256:x', now() + interval '1 day');
  RAISE EXCEPTION 'FAIL a viewer created a QR invite';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
SELECT pg_temp.as_user('outsider');
DO $$ BEGIN
  PERFORM accept_invitation_code('WRONGCODEWRONGCODEWR');
  RAISE EXCEPTION 'FAIL a wrong QR code was accepted';
EXCEPTION WHEN raise_exception THEN IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF; END $$;
DO $$ BEGIN
  PERFORM accept_invitation_code('EXPIREDCODEEXPIREDCD');
  RAISE EXCEPTION 'FAIL an expired QR code was accepted';
EXCEPTION WHEN raise_exception THEN IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF; END $$;
DO $$ BEGIN
  PERFORM accept_invitation((SELECT id FROM family_invitations WHERE invitee_email IS NULL LIMIT 1));
  RAISE EXCEPTION 'FAIL a QR row was accepted through the email path';
EXCEPTION WHEN raise_exception THEN IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF; END $$;
SELECT accept_invitation_code('qrtestcodeqrtestcode') IS NOT NULL AS qr_ok \gset
DO $$ BEGIN
  ASSERT (SELECT role FROM family_members WHERE user_id = auth.uid()) = 'VIEWER', 'joined with the role the admin chose';
  ASSERT (SELECT count(*) FROM family_key_shares WHERE user_id = auth.uid()) = 0, 'joining gives no key';
  ASSERT (SELECT invitee_email FROM family_invitations WHERE status = 'ACCEPTED' AND invitation_code LIKE 'sha256:%'
          AND invitee_email = 'outsider@x.com') IS NOT NULL, 'the row records who used it';
END $$;
DO $$ BEGIN
  PERFORM accept_invitation_code('QRTESTCODEQRTESTCODE');
  RAISE EXCEPTION 'FAIL a QR code was used twice';
EXCEPTION WHEN raise_exception THEN IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF; END $$;
RESET ROLE;
DO $$ BEGIN
  ASSERT has_function_privilege('anon', 'public.accept_invitation_code(text)', 'EXECUTE') = false, 'anon cannot call it';
END $$;
SET ROLE authenticated;
\echo PASS QR invites: hashed, single-use, expire, admin-only, role fixed, no key on join

-- ---------------------------------------------------- group activity (011)
-- Members now: owner, viewer, outsider (joined by QR). member has left.
SELECT pg_temp.as_user('owner');
INSERT INTO group_activity (family_id, actor_id, actor_name, action, item_type, detail, created_at)
VALUES ('f0000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000000c', 'Someone Else',
        'ITEM_ADDED', 'DOCUMENT', 'enc1:ciphertext', '2000-01-01');
DO $$ BEGIN
  ASSERT (SELECT actor_id FROM group_activity) = auth.uid(), 'the server sets who did it';
  ASSERT (SELECT actor_name FROM group_activity) = 'owner', 'a name cannot be faked';
  ASSERT (SELECT created_at FROM group_activity) > now() - interval '1 minute', 'nor the time';
END $$;
DO $$ BEGIN
  INSERT INTO group_activity (family_id, actor_id, action) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'HACKED');
  RAISE EXCEPTION 'FAIL an unknown action was stored';
EXCEPTION WHEN check_violation THEN NULL; END $$;
SELECT pg_temp.as_user('viewer');
DO $$ DECLARE n int; BEGIN
  ASSERT (SELECT count(*) FROM group_activity) = 1, 'members read group activity';
  UPDATE group_activity SET detail = 'tampered';
  GET DIAGNOSTICS n = ROW_COUNT;
  ASSERT n = 0, 'activity cannot be edited';
  DELETE FROM group_activity;
  GET DIAGNOSTICS n = ROW_COUNT;
  ASSERT n = 0, 'activity cannot be deleted';
END $$;
INSERT INTO group_activity (family_id, actor_id, action) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'MEMBER_JOINED');
SELECT pg_temp.as_user('member');
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM group_activity) = 0, 'a member who left hears nothing';
END $$;
DO $$ BEGIN
  INSERT INTO group_activity (family_id, actor_id, action) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'ITEM_ADDED');
  RAISE EXCEPTION 'FAIL a non-member posted activity';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ BEGIN
  INSERT INTO group_activity (family_id, actor_id, action) VALUES ('f0000000-0000-0000-0000-000000000002', auth.uid(), 'ITEM_ADDED');
  RAISE EXCEPTION 'FAIL posted into a group they were never in';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
RESET ROLE;
DO $$ BEGIN
  ASSERT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'group_activity'),
    'group_activity is streamed by Realtime';
END $$;
SET ROLE authenticated;
\echo PASS group activity: members only, server-stamped author, append-only, streamed live

-- ------------------------------------------------------------ SOS (012)
SELECT pg_temp.as_user('viewer');
INSERT INTO group_activity (family_id, actor_id, action, item_type, detail)
VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'SOS_ALERT', 'SOS', 'enc1:location-and-medical'),
       ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'SOS_UPDATE', 'SOS', 'enc1:location'),
       ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'SOS_RESOLVED', 'SOS', NULL);
SELECT pg_temp.as_user('owner');
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM group_activity WHERE action LIKE 'SOS_%' AND actor_name = 'viewer') = 3, 'the family sees the SOS, stamped with who sent it';
END $$;
SELECT pg_temp.as_user('member');
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM group_activity WHERE action LIKE 'SOS_%') = 0, 'someone outside the group never sees an SOS';
END $$;
DO $$ BEGIN
  INSERT INTO group_activity (family_id, actor_id, action, item_type) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'SOS_ALERT', 'SOS');
  RAISE EXCEPTION 'FAIL a non-member sent an SOS into the group';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
SELECT pg_temp.as_user('viewer');
DO $$ BEGIN
  INSERT INTO group_activity (family_id, actor_id, action, item_type) VALUES ('f0000000-0000-0000-0000-000000000001', auth.uid(), 'ITEM_ADDED', 'WEAPON');
  RAISE EXCEPTION 'FAIL an unknown item type was stored';
EXCEPTION WHEN check_violation THEN NULL; END $$;
\echo PASS SOS alerts: any member can send, only the group sees them, the server stamps the sender

-- ----------------------------------------------------------- account deletion
SELECT pg_temp.as_user('owner');
SELECT delete_my_account();
RESET ROLE;
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM families) = 0, 'owned groups deleted';
  ASSERT (SELECT count(*) FROM password_items) = 0, 'group and personal items deleted';
  ASSERT (SELECT count(*) FROM auth.users WHERE email = 'owner@x.com') = 0, 'auth user deleted';
END $$;
\echo PASS delete_my_account removes the user, their groups and items
