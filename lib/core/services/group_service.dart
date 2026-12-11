import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../security/crypto_engine.dart';
import '../security/key_hierarchy_manager.dart';
import 'activity_service.dart';
import 'current_user.dart';
import 'profile_service.dart';
import 'vault_repository.dart';

/// Thrown when a group's items can't be read yet because no one has granted
/// this device the group key.
class GroupKeyUnavailableException implements Exception {
  final String groupName;
  const GroupKeyUnavailableException(this.groupName);
  @override
  String toString() => 'Waiting for access to $groupName.';
}

enum MemberStatus { active, needsAccess, invited }

class GroupMember {
  final String? userId;
  final String? invitationId;
  final String name;
  final String email;
  final String role;
  final String relation;
  final MemberStatus status;

  const GroupMember({
    this.userId,
    this.invitationId,
    required this.name,
    required this.email,
    required this.role,
    this.relation = '',
    required this.status,
  });
}

class VaultGroup {
  final String id;
  final String name;
  final String ownerId;
  final String myRole;
  final bool hasKey;
  final List<GroupMember> members;

  /// Version of the group key that new items are encrypted with.
  final int keyVersion;

  /// Someone left or was removed; the group key should be replaced.
  final bool needsRotation;

  /// Lowest key version that nobody who left could know.
  final int minKeyVersion;

  const VaultGroup({
    required this.id,
    required this.name,
    required this.ownerId,
    required this.myRole,
    required this.hasKey,
    required this.members,
    this.keyVersion = 1,
    this.needsRotation = false,
    this.minKeyVersion = 1,
  });

  bool get isOwner => ownerId == CurrentUser.id;
  bool get canManage => myRole == 'Owner' || myRole == 'Admin';
  bool get canEdit => hasKey && myRole != 'Viewer' && myRole != 'Emergency Contact';
  int get activeCount => members.where((m) => m.status != MemberStatus.invited).length;
  int get invitedCount => members.where((m) => m.status == MemberStatus.invited).length;
}

class GroupInvite {
  final String id;
  final String groupId;
  final String groupName;
  final String inviterName;
  final String role;
  const GroupInvite({required this.id, required this.groupId, required this.groupName, required this.inviterName, required this.role});
}

/// A scan-to-join invitation shown as a QR code. Single-use, short-lived.
/// Only a hash of [code] is stored on the server.
class QrInvite {
  final String id;
  final String groupId;
  final String groupName;
  final String role;
  final String code;
  final DateTime expiresAt;
  const QrInvite(
      {required this.id, required this.groupId, required this.groupName, required this.role, required this.code, required this.expiresAt});

  static const String prefix = 'ANCHOR-JOIN:';

  /// What the QR code encodes.
  String get payload => '$prefix$code';

  /// The code in groups of four, for typing in by hand.
  String get displayCode => QrInvite.formatCode(code);

  static String formatCode(String code) => [for (var i = 0; i < code.length; i += 4) code.substring(i, min(i + 4, code.length))].join('-');

  /// Accepts a scanned payload or a typed code (any case, with or without
  /// dashes and spaces). Returns null if it can't be an Anchor invite code.
  static String? parse(String raw) {
    var text = raw.trim().toUpperCase();
    if (text.startsWith(prefix)) text = text.substring(prefix.length);
    final code = text.replaceAll(RegExp(r'[\s-]'), '');
    return RegExp(r'^[A-Z2-7]{20}$').hasMatch(code) ? code : null;
  }

  /// How the server stores a code: never the code itself.
  static String hashOf(String code) => 'sha256:${crypto.sha256.convert(utf8.encode(code.toUpperCase()))}';
}

/// Groups (families) the user owns or belongs to, the Personal space, and the
/// group keys that encrypt shared items.
///
/// Every group has a random AES-256 group key. It is stored once per member in
/// `family_key_shares`, wrapped with X25519 + HKDF to that member's public key.
/// A new member can't read anything until an owner or admin grants access,
/// which wraps the key for them after the two compare safety codes.
class GroupService extends ChangeNotifier {
  static final GroupService _instance = GroupService._internal();
  factory GroupService() => _instance;
  GroupService._internal();

  SupabaseClient get _db => Supabase.instance.client;
  String get _uid => CurrentUser.id ?? (throw StateError('Not signed in.'));

  List<VaultGroup> _groups = [];
  List<GroupInvite> _invites = [];

  /// Group id -> key version -> key. Several versions are held while a
  /// rotation is in progress, so items not yet re-encrypted stay readable.
  final Map<String, Map<int, SecretKey>> _groupKeys = {};
  String? _currentSpaceId;
  String? _loadedFor;
  bool _loaded = false;

  List<VaultGroup> get groups => List.unmodifiable(_groups);
  List<GroupInvite> get incomingInvites => List.unmodifiable(_invites);
  bool get isLoaded => _loaded;

  /// Null means the Personal space.
  String? get currentSpaceId => _currentSpaceId;
  VaultGroup? get currentGroup => groupById(_currentSpaceId);
  String get currentSpaceName => currentGroup?.name ?? 'Personal';

  VaultGroup? groupById(String? id) {
    if (id == null) return null;
    for (final g in _groups) {
      if (g.id == id) return g;
    }
    return null;
  }

  /// Whether the user can add items to the current space.
  bool get canAddToCurrentSpace => canEditSpace(_currentSpaceId);

  bool canEditSpace(String? spaceId) => spaceId == null || (groupById(spaceId)?.canEdit ?? false);

  /// Spaces the user can add or move items into.
  List<VaultGroup> get writableGroups => _groups.where((g) => g.canEdit).toList();

  void selectSpace(String? groupId) {
    if (groupId == _currentSpaceId) return;
    _currentSpaceId = groupId;
    notifyListeners();
  }

  /// The key that encrypts items in [spaceId]: the vault key for Personal,
  /// otherwise that group's key.
  SecretKey keyForSpace(String? spaceId) => keyForItem(spaceId, currentKeyVersion(spaceId));

  /// The key that encrypted an item saved with [version] of its space's key.
  SecretKey keyForItem(String? spaceId, int? version) {
    if (spaceId == null) {
      return KeyHierarchyManager().activeVek ?? (throw StateError('Vault is locked. Unlock it with your master password.'));
    }
    final key = _groupKeys[spaceId]?[version ?? 1];
    if (key == null) throw GroupKeyUnavailableException(groupById(spaceId)?.name ?? 'this group');
    return key;
  }

  /// The key version new items in [spaceId] are saved with (always 1 for Personal).
  int currentKeyVersion(String? spaceId) => spaceId == null ? 1 : (groupById(spaceId)?.keyVersion ?? 1);

  bool hasKeyFor(String? spaceId) => spaceId == null || (_groupKeys[spaceId]?.containsKey(currentKeyVersion(spaceId)) ?? false);

  /// Called when the vault locks: group keys leave memory with the vault key.
  /// They're unwrapped again by [load] after the next unlock.
  void forgetKeys() {
    _groupKeys.clear();
    _loaded = false;
  }

  void reset({bool notify = true}) {
    _groups = [];
    _invites = [];
    _groupKeys.clear();
    _currentSpaceId = null;
    _loadedFor = null;
    _loaded = false;
    if (notify) notifyListeners();
  }

  // ------------------------------------------------------------------ Loading

  /// Loads groups, members, invitations and group keys from Supabase.
  Future<void> load() async {
    // Group keys can only be unwrapped with the vault open; the next unlock reloads.
    if (!KeyHierarchyManager().isVaultUnlocked) return;
    final uid = _uid;
    if (_loadedFor != uid) reset(notify: false);
    _loadedFor = uid;

    // Groups created before multi-group support have no owner membership row.
    final owned = await _db.from('families').select('id').eq('owner_id', uid);
    final memberships = await _db.from('family_members').select('family_id, role').eq('user_id', uid);
    final memberOf = {for (final m in memberships) m['family_id'] as String: m['role'] as String};
    for (final f in owned) {
      final id = f['id'] as String;
      if (!memberOf.containsKey(id)) {
        await _db.from('family_members').insert({
          'family_id': id,
          'user_id': uid,
          'role': 'OWNER',
          'display_name': CurrentUser.displayName,
          'email': CurrentUser.email,
        });
        memberOf[id] = 'OWNER';
      }
    }

    final groups = <VaultGroup>[];
    if (memberOf.isNotEmpty) {
      final families = await _db
          .from('families')
          .select('id, name, owner_id, key_version, needs_key_rotation, min_key_version')
          .inFilter('id', memberOf.keys.toList())
          .order('created_at');
      for (final f in families) {
        groups.add(await _loadGroup(f, roleLabel(memberOf[f['id']]!)));
      }
    }
    _groups = groups;
    if (_currentSpaceId != null && groupById(_currentSpaceId) == null) _currentSpaceId = null;

    final invites = await _db
        .from('family_invitations')
        .select('id, family_id, family_name, inviter_name, role, expires_at')
        .eq('invitee_email', CurrentUser.email.toLowerCase())
        .eq('status', 'PENDING');
    _invites = [
      for (final i in invites)
        if (!memberOf.containsKey(i['family_id']) && DateTime.parse(i['expires_at'] as String).isAfter(DateTime.now()))
          GroupInvite(
            id: i['id'] as String,
            groupId: i['family_id'] as String,
            groupName: i['family_name'] as String? ?? 'A family group',
            inviterName: i['inviter_name'] as String? ?? 'Someone',
            role: roleLabel(i['role'] as String),
          ),
    ];
    _loaded = true;
    notifyListeners();
  }

  Future<VaultGroup> _loadGroup(Map<String, dynamic> family, String myRole) async {
    final id = family['id'] as String;
    final ownerId = family['owner_id'] as String;
    final keyVersion = family['key_version'] as int? ?? 1;
    final memberRows = await _db.from('family_members').select('user_id, role, display_name, email').eq('family_id', id).order('joined_at');
    final shareRows =
        await _db.from('family_key_shares').select('user_id, key_version, wrapped_group_key, sender_public_key').eq('family_id', id);
    final inviteRows = await _db
        .from('family_invitations')
        .select('id, invitee_name, invitee_email, relation, role, status')
        .eq('family_id', id)
        .eq('status', 'PENDING');

    // A member "has access" once they hold the current key version.
    final withKey = {
      for (final s in shareRows)
        if ((s['key_version'] as int? ?? 1) == keyVersion) s['user_id'] as String,
    };
    final myShares = shareRows.where((s) => s['user_id'] == _uid).toList();
    final keys = _groupKeys.putIfAbsent(id, () => {});
    for (final share in myShares) {
      final version = share['key_version'] as int? ?? 1;
      if (keys.containsKey(version)) continue;
      try {
        keys[version] = await CryptoEngine.unwrapKeyFrom(
          wrapped: share['wrapped_group_key'] as String,
          recipient: await KeyHierarchyManager().ensureIdentity(),
          senderPublicKey: base64Url.decode(share['sender_public_key'] as String),
          // Version 1 keys were bound to the bare group id.
          context: _keyContext(id, version),
        );
      } catch (e) {
        debugPrint('Group key unwrap notice: $e');
      }
    }
    if (myShares.isEmpty && shareRows.isEmpty && ownerId == _uid) {
      // A brand-new (or pre-sharing) group: the owner creates its key.
      await _createGroupKey(id, keyVersion);
      withKey.add(_uid);
    }

    final members = <GroupMember>[
      for (final m in memberRows)
        GroupMember(
          userId: m['user_id'] as String,
          name: (m['display_name'] as String?)?.isNotEmpty == true ? m['display_name'] as String : (m['email'] as String? ?? 'Member'),
          email: m['email'] as String? ?? '',
          role: roleLabel(m['role'] as String),
          // Only owners/admins can see other members' key shares.
          status: withKey.contains(m['user_id']) || (m['user_id'] != _uid && !_canManage(myRole))
              ? MemberStatus.active
              : MemberStatus.needsAccess,
        ),
      for (final i in inviteRows)
        // QR invitations have no invitee until used; the QR sheet shows those.
        if (i['invitee_email'] != null)
          GroupMember(
            invitationId: i['id'] as String,
            name: i['invitee_name'] as String? ?? '',
            email: i['invitee_email'] as String,
            role: roleLabel(i['role'] as String),
            relation: i['relation'] as String? ?? '',
            status: MemberStatus.invited,
          ),
    ];

    return VaultGroup(
      id: id,
      name: family['name'] as String,
      ownerId: ownerId,
      myRole: myRole,
      hasKey: _groupKeys[id]?.containsKey(keyVersion) ?? false,
      members: members,
      keyVersion: keyVersion,
      needsRotation: family['needs_key_rotation'] as bool? ?? false,
      minKeyVersion: family['min_key_version'] as int? ?? 1,
    );
  }

  static bool _canManage(String role) => role == 'Owner' || role == 'Admin';

  /// The HKDF context a wrapped key is bound to: its group, and its version.
  static String _keyContext(String groupId, int version) => version == 1 ? groupId : '$groupId:v$version';

  Future<void> _createGroupKey(String groupId, [int version = 1]) async {
    final key = await AesGcm.with256bits().newSecretKey();
    await _shareKey(groupId, key, _uid, KeyHierarchyManager().identityPublicKey ?? await _ensuredPublicKey(), version);
    _groupKeys.putIfAbsent(groupId, () => {})[version] = key;
  }

  Future<List<int>> _ensuredPublicKey() async {
    await KeyHierarchyManager().ensureIdentity();
    return KeyHierarchyManager().identityPublicKey!;
  }

  Future<void> _shareKey(String groupId, SecretKey key, String userId, List<int> recipientPublicKey, [int version = 1]) async {
    final sender = await KeyHierarchyManager().ensureIdentity();
    await _db.from('family_key_shares').insert({
      'family_id': groupId,
      'user_id': userId,
      'key_version': version,
      'wrapped_group_key': await CryptoEngine.wrapKeyFor(
        key: key,
        sender: sender,
        recipientPublicKey: recipientPublicKey,
        context: _keyContext(groupId, version),
      ),
      'sender_public_key': base64Url.encode(KeyHierarchyManager().identityPublicKey!),
      'created_by': _uid,
    });
  }

  // ------------------------------------------------------------------ Actions

  /// Creates a group with the user as owner and returns its id.
  Future<String> createGroup(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('Group name is empty.');
    await ProfileService.ensureProfile();
    await KeyHierarchyManager().ensureIdentity();
    final rows = await _db.from('families').insert({'owner_id': _uid, 'name': clean}).select('id');
    final id = rows.first['id'] as String;
    await _db.from('family_members').insert({
      'family_id': id,
      'user_id': _uid,
      'role': 'OWNER',
      'display_name': CurrentUser.displayName,
      'email': CurrentUser.email,
    });
    await _createGroupKey(id);
    await load();
    return id;
  }

  Future<void> renameGroup(VaultGroup group, String name) async {
    if (name.trim().isEmpty) return;
    await _db.from('families').update({'name': name.trim()}).eq('id', group.id);
    await load();
  }

  Future<void> invite(VaultGroup group,
      {required String name, required String email, required String relation, required String role}) async {
    final normalized = email.trim().toLowerCase();
    if (normalized == CurrentUser.email.toLowerCase()) throw ArgumentError("You're already in this group.");
    if (group.members.any((m) => m.email.toLowerCase() == normalized)) {
      throw ArgumentError('$normalized is already in this group.');
    }
    await _db.from('family_invitations').insert({
      'family_id': group.id,
      'inviter_id': _uid,
      'inviter_name': CurrentUser.displayName,
      'family_name': group.name,
      'invitee_name': name.trim(),
      'invitee_email': normalized,
      'relation': relation,
      'role': roleCode(role),
      'status': 'PENDING',
      'invitation_code': _randomCode(),
      'expires_at': DateTime.now().toUtc().add(const Duration(days: 30)).toIso8601String(),
    });
    await load();
  }

  static const Duration qrInviteLifetime = Duration(minutes: 15);

  /// Creates a single-use QR invitation to [group] for [role]. Whoever scans
  /// it joins, but stays locked out until an admin grants access.
  Future<QrInvite> createQrInvite(VaultGroup group, {required String role}) async {
    if (!group.canManage) throw ArgumentError('Only owners and admins can invite.');
    final code = _qrCode();
    final expiresAt = DateTime.now().toUtc().add(qrInviteLifetime);
    final id = const Uuid().v4();
    await _db.from('family_invitations').insert({
      'id': id,
      'family_id': group.id,
      'inviter_id': _uid,
      'inviter_name': CurrentUser.displayName,
      'family_name': group.name,
      'invitee_email': null,
      'relation': 'QR invite',
      'role': roleCode(role),
      'status': 'PENDING',
      'invitation_code': QrInvite.hashOf(code),
      'expires_at': expiresAt.toIso8601String(),
    });
    return QrInvite(id: id, groupId: group.id, groupName: group.name, role: role, code: code, expiresAt: expiresAt);
  }

  /// The name of whoever used [invite], or null if no one has yet.
  Future<String?> qrInviteJoinedBy(QrInvite invite) async {
    final rows = await _db.from('family_invitations').select('status, invitee_name, invitee_email').eq('id', invite.id);
    if (rows.isEmpty || rows.first['status'] != 'ACCEPTED') return null;
    final row = rows.first;
    final name = row['invitee_name'] as String?;
    return name?.isNotEmpty == true ? name : (row['invitee_email'] as String? ?? 'Someone');
  }

  /// Invalidates an unused QR invitation (e.g. when the admin closes it).
  Future<void> cancelQrInvite(QrInvite invite) async {
    await _db.from('family_invitations').update({'status': 'REVOKED'}).eq('id', invite.id).eq('status', 'PENDING');
  }

  /// Joins a group from a scanned or typed QR invitation. Returns the group's
  /// name. Its items stay locked until an owner or admin grants access.
  Future<String> joinWithQrCode(String raw) async {
    final code = QrInvite.parse(raw);
    if (code == null) throw ArgumentError("That isn't an Anchor invitation code.");
    await KeyHierarchyManager().ensureIdentity(); // publish a public key to be granted to
    final String groupId;
    try {
      groupId = await _db.rpc('accept_invitation_code', params: {'code': code}) as String;
    } on PostgrestException catch (e) {
      if (e.message.contains('already in this group')) throw ArgumentError("You're already in this group.");
      throw ArgumentError('This code is invalid, already used or expired. Ask for a new one.');
    }
    await ActivityService().record(groupId, 'MEMBER_JOINED', itemType: 'MEMBER', itemId: _uid);
    await load();
    return groupById(groupId)?.name ?? 'the group';
  }

  /// 20 base32 characters = 100 random bits. No 0/O or 1/I to confuse.
  static String _qrCode() {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    final rnd = Random.secure();
    return String.fromCharCodes(List.generate(20, (_) => alphabet.codeUnitAt(rnd.nextInt(32))));
  }

  Future<void> revokeInvite(GroupMember member) async {
    if (member.invitationId == null) return;
    await _db.from('family_invitations').update({'status': 'REVOKED'}).eq('id', member.invitationId!);
    await load();
  }

  /// Joins the group. Its items stay locked until an owner or admin grants access.
  Future<void> acceptInvite(GroupInvite invite) async {
    await KeyHierarchyManager().ensureIdentity(); // publish a public key to be granted to
    await _db.rpc('accept_invitation', params: {'invitation_id': invite.id});
    await ActivityService().record(invite.groupId, 'MEMBER_JOINED', itemType: 'MEMBER', itemId: _uid);
    await load();
  }

  Future<void> declineInvite(GroupInvite invite) async {
    await _db.rpc('decline_invitation', params: {'invitation_id': invite.id});
    await load();
  }

  /// The member's safety code, to compare with what their own app shows.
  /// Null if they haven't unlocked Anchor since joining (no public key yet).
  Future<String?> safetyCodeFor(GroupMember member) async {
    final key = await _publicKeyOf(member.userId!);
    return key == null ? null : CryptoEngine.safetyCode(key);
  }

  Future<String> mySafetyCode() async => CryptoEngine.safetyCode(await _ensuredPublicKey());

  Future<List<int>?> _publicKeyOf(String userId) async {
    final rows = await _db.from('user_public_keys').select('public_key').eq('user_id', userId).limit(1);
    return rows.isEmpty ? null : base64Url.decode(rows.first['public_key'] as String);
  }

  /// Wraps the group key for [member] so their device can decrypt the group's items.
  Future<void> grantAccess(VaultGroup group, GroupMember member) async {
    final keys = _groupKeys[group.id];
    if (keys == null || keys.isEmpty) throw GroupKeyUnavailableException(group.name);
    final publicKey = await _publicKeyOf(member.userId!);
    if (publicKey == null) throw StateError('${member.name} needs to open Anchor once before you can grant access.');
    // Every version held, so items not yet re-encrypted by a rotation stay readable.
    for (final entry in keys.entries) {
      await _shareKey(group.id, entry.value, member.userId!, publicKey, entry.key);
    }
    await ActivityService().record(group.id, 'ACCESS_GRANTED', itemType: 'MEMBER', itemId: member.userId, title: member.name);
    await load();
  }

  // ------------------------------------------------------------- Key rotation

  /// Replaces the group key after someone left or was removed, so that a key
  /// they may have kept can't open anything saved from now on, nor any item
  /// re-encrypted here. Resumable: every step can be repeated safely.
  ///
  ///  1. Create key v(n+1) and share it with everyone who currently has access.
  ///  2. Make v(n+1) the group's current version (new items use it).
  ///  3. Re-encrypt every item still on an older version.
  ///  4. Clear the flag and delete the old key shares.
  Future<int> rotateGroupKey(VaultGroup group) async {
    if (!group.canManage) throw StateError('Only owners and admins can rotate the group key.');
    final held = _groupKeys[group.id] ?? {};
    // A key at or above this version was never seen by anyone who has left.
    final minSafe = max(group.minKeyVersion, group.needsRotation ? 1 : group.keyVersion + 1);

    final shares = await _db.from('family_key_shares').select('user_id, key_version').eq('family_id', group.id);
    final latestShared = shares.fold<int>(0, (m, s) => max(m, s['key_version'] as int? ?? 1));
    final int version;
    if (latestShared >= minSafe && held.containsKey(latestShared)) {
      // Resume: a safe key was already created and shared by an earlier attempt.
      version = latestShared;
    } else {
      version = max(latestShared + 1, minSafe);
      final newKey = await AesGcm.with256bits().newSecretKey();
      final keepers = {
        _uid,
        for (final s in shares)
          if ((s['key_version'] as int? ?? 1) == group.keyVersion) s['user_id'] as String,
      };
      final current = await _db.from('family_members').select('user_id').eq('family_id', group.id);
      final stillMembers = {for (final m in current) m['user_id'] as String};
      for (final userId in keepers.where(stillMembers.contains)) {
        final publicKey = userId == _uid ? await _ensuredPublicKey() : await _publicKeyOf(userId);
        if (publicKey != null) await _shareKey(group.id, newKey, userId, publicKey, version);
      }
      held[version] = newKey;
      _groupKeys[group.id] = held;
    }
    await _db.from('families').update({'key_version': version}).eq('id', group.id);
    await load();

    final reencrypted = await VaultRepository().reencryptGroupItems(group.id, version);

    await _db.from('families').update({'needs_key_rotation': false}).eq('id', group.id);
    await _db.from('family_key_shares').delete().eq('family_id', group.id).lt('key_version', version);
    _groupKeys[group.id]?.removeWhere((v, _) => v < version);
    await load();
    await ActivityService().record(group.id, 'KEY_ROTATED');
    debugPrint('Rotated ${group.name} to key v$version; re-encrypted $reencrypted items');
    return reencrypted;
  }

  /// Rotates every group this user manages that is flagged for rotation.
  Future<void> rotatePendingKeys() async {
    for (final g in _groups.where((g) => g.needsRotation && g.canManage && g.hasKey)) {
      try {
        await rotateGroupKey(g);
      } catch (e) {
        debugPrint('Key rotation notice for ${g.name}: $e');
      }
    }
  }

  /// Removes a member (or the user themself, to leave) and their copy of the group key.
  Future<void> removeMember(VaultGroup group, GroupMember member) async {
    if (member.userId == null) return revokeInvite(member);
    // Posted while still a member; the RLS policy requires it.
    if (member.userId == _uid) await ActivityService().record(group.id, 'MEMBER_LEFT', itemType: 'MEMBER', itemId: _uid);
    await _db.from('family_key_shares').delete().eq('family_id', group.id).eq('user_id', member.userId!);
    await _db.from('family_members').delete().eq('family_id', group.id).eq('user_id', member.userId!);
    if (member.userId == _uid) {
      _groupKeys.remove(group.id);
      if (_currentSpaceId == group.id) _currentSpaceId = null;
      await load();
      return;
    }
    // An admin removed someone: replace the key right away.
    await load();
    final updated = groupById(group.id);
    if (updated != null) await rotateGroupKey(updated);
    // After rotation, so the name is sealed under a key the removed member never had.
    await ActivityService().record(group.id, 'MEMBER_REMOVED', itemType: 'MEMBER', itemId: member.userId, title: member.name);
  }

  Future<void> leaveGroup(VaultGroup group) async {
    final me = group.members.firstWhere((m) => m.userId == _uid);
    await removeMember(group, me);
  }

  // ------------------------------------------------------------------ Helpers

  static String roleCode(String label) => label.toUpperCase().replaceAll(' ', '_');

  static String roleLabel(String code) => code.split('_').map((w) => w.isEmpty ? w : w[0] + w.substring(1).toLowerCase()).join(' ');

  static String _randomCode() {
    final rnd = Random.secure();
    return base64Url.encode(List<int>.generate(12, (_) => rnd.nextInt(256))).replaceAll('=', '');
  }
}
