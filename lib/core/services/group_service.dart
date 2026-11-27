import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../security/crypto_engine.dart';
import '../security/key_hierarchy_manager.dart';
import 'current_user.dart';
import 'profile_service.dart';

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

  const VaultGroup({
    required this.id,
    required this.name,
    required this.ownerId,
    required this.myRole,
    required this.hasKey,
    required this.members,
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
  final Map<String, SecretKey> _groupKeys = {};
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
  SecretKey keyForSpace(String? spaceId) {
    if (spaceId == null) {
      return KeyHierarchyManager().activeVek ?? (throw StateError('Vault is locked. Unlock it with your master password.'));
    }
    final key = _groupKeys[spaceId];
    if (key == null) throw GroupKeyUnavailableException(groupById(spaceId)?.name ?? 'this group');
    return key;
  }

  bool hasKeyFor(String? spaceId) => spaceId == null || _groupKeys.containsKey(spaceId);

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
      final families = await _db.from('families').select('id, name, owner_id').inFilter('id', memberOf.keys.toList()).order('created_at');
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
    final memberRows = await _db.from('family_members').select('user_id, role, display_name, email').eq('family_id', id).order('joined_at');
    final shareRows = await _db.from('family_key_shares').select('user_id, wrapped_group_key, sender_public_key').eq('family_id', id);
    final inviteRows = await _db
        .from('family_invitations')
        .select('id, invitee_name, invitee_email, relation, role, status')
        .eq('family_id', id)
        .eq('status', 'PENDING');

    final withKey = {for (final s in shareRows) s['user_id'] as String};
    Map<String, dynamic>? myShare;
    for (final s in shareRows) {
      if (s['user_id'] == _uid) myShare = s;
    }

    if (myShare != null && !_groupKeys.containsKey(id)) {
      try {
        _groupKeys[id] = await CryptoEngine.unwrapKeyFrom(
          wrapped: myShare['wrapped_group_key'] as String,
          recipient: await KeyHierarchyManager().ensureIdentity(),
          senderPublicKey: base64Url.decode(myShare['sender_public_key'] as String),
          context: id,
        );
      } catch (e) {
        debugPrint('Group key unwrap notice: $e');
      }
    } else if (myShare == null && shareRows.isEmpty && ownerId == _uid) {
      // A brand-new (or pre-sharing) group: the owner creates its key.
      await _createGroupKey(id);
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
      hasKey: _groupKeys.containsKey(id),
      members: members,
    );
  }

  static bool _canManage(String role) => role == 'Owner' || role == 'Admin';

  Future<void> _createGroupKey(String groupId) async {
    final key = await AesGcm.with256bits().newSecretKey();
    await _shareKey(groupId, key, _uid, KeyHierarchyManager().identityPublicKey ?? await _ensuredPublicKey());
    _groupKeys[groupId] = key;
  }

  Future<List<int>> _ensuredPublicKey() async {
    await KeyHierarchyManager().ensureIdentity();
    return KeyHierarchyManager().identityPublicKey!;
  }

  Future<void> _shareKey(String groupId, SecretKey key, String userId, List<int> recipientPublicKey) async {
    final sender = await KeyHierarchyManager().ensureIdentity();
    await _db.from('family_key_shares').insert({
      'family_id': groupId,
      'user_id': userId,
      'wrapped_group_key': await CryptoEngine.wrapKeyFor(
        key: key,
        sender: sender,
        recipientPublicKey: recipientPublicKey,
        context: groupId,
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

  Future<void> invite(VaultGroup group, {required String name, required String email, required String relation, required String role}) async {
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

  Future<void> revokeInvite(GroupMember member) async {
    if (member.invitationId == null) return;
    await _db.from('family_invitations').update({'status': 'REVOKED'}).eq('id', member.invitationId!);
    await load();
  }

  /// Joins the group. Its items stay locked until an owner or admin grants access.
  Future<void> acceptInvite(GroupInvite invite) async {
    await KeyHierarchyManager().ensureIdentity(); // publish a public key to be granted to
    await _db.rpc('accept_invitation', params: {'invitation_id': invite.id});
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
    final key = _groupKeys[group.id] ?? (throw GroupKeyUnavailableException(group.name));
    final publicKey = await _publicKeyOf(member.userId!);
    if (publicKey == null) throw StateError('${member.name} needs to open Anchor once before you can grant access.');
    await _shareKey(group.id, key, member.userId!, publicKey);
    await load();
  }

  /// Removes a member (or the user themself, to leave) and their copy of the group key.
  Future<void> removeMember(VaultGroup group, GroupMember member) async {
    if (member.userId == null) return revokeInvite(member);
    await _db.from('family_key_shares').delete().eq('family_id', group.id).eq('user_id', member.userId!);
    await _db.from('family_members').delete().eq('family_id', group.id).eq('user_id', member.userId!);
    if (member.userId == _uid) {
      _groupKeys.remove(group.id);
      if (_currentSpaceId == group.id) _currentSpaceId = null;
    }
    await load();
  }

  Future<void> leaveGroup(VaultGroup group) async {
    final me = group.members.firstWhere((m) => m.userId == _uid);
    await removeMember(group, me);
  }

  // ------------------------------------------------------------------ Helpers

  static String roleCode(String label) => label.toUpperCase().replaceAll(' ', '_');

  static String roleLabel(String code) =>
      code.split('_').map((w) => w.isEmpty ? w : w[0] + w.substring(1).toLowerCase()).join(' ');

  static String _randomCode() {
    final rnd = Random.secure();
    return base64Url.encode(List<int>.generate(12, (_) => rnd.nextInt(256))).replaceAll('=', '');
  }
}
