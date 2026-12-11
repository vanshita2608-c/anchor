import 'package:flutter/material.dart';
import '../../core/services/current_user.dart';
import '../../core/services/group_service.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import 'activity_feed_screen.dart';
import 'invite_member_sheet.dart';
import 'qr_invite_screen.dart';

/// One group: its members, invitations and access controls.
class GroupDetailScreen extends StatefulWidget {
  final String groupId;
  const GroupDetailScreen({super.key, required this.groupId});

  @override
  State<GroupDetailScreen> createState() => _GroupDetailScreenState();
}

class _GroupDetailScreenState extends State<GroupDetailScreen> {
  final GroupService _groups = GroupService();
  bool _busy = false;

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: error ? AnchorColors.alertCoral : AnchorColors.creamBox),
    );
  }

  Future<void> _run(Future<void> Function() action, {String? done, required String failed}) async {
    setState(() => _busy = true);
    try {
      await action();
      if (done != null) _snack(done);
    } catch (e) {
      debugPrint('Group action notice: $e');
      _snack(e is StateError ? e.message : failed, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String body, String action, {bool destructive = true}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text(title, style: AnchorTypography.headlineMedium),
        content: Text(body, style: AnchorTypography.bodySmall),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(
            style: destructive ? ElevatedButton.styleFrom(backgroundColor: AnchorColors.alertCoral, foregroundColor: Colors.white) : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action, style: AnchorTypography.buttonText),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _grantAccess(VaultGroup group, GroupMember member) async {
    setState(() => _busy = true);
    String? code;
    try {
      code = await _groups.safetyCodeFor(member);
    } catch (e) {
      debugPrint('Safety code notice: $e');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (code == null) {
      _snack('${member.name} needs to open Anchor once before you can grant access.', error: true);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Grant access to ${member.name}?', style: AnchorTypography.headlineMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Ask ${member.name} to open Anchor → Security → My Safety Code. '
              'It must show exactly this code. If it doesn\'t, someone may be impersonating them. Don\'t grant access.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AnchorColors.creamBox,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AnchorColors.borderSand),
              ),
              child: Text(
                code!,
                key: const ValueKey('member-safety-code'),
                textAlign: TextAlign.center,
                style: AnchorTypography.titleMedium.copyWith(letterSpacing: 2, fontWeight: FontWeight.bold, color: AnchorColors.primaryNavy),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Codes Match, Grant', style: AnchorTypography.buttonText)),
        ],
      ),
    );
    if (ok != true) return;
    await _run(
      () async {
        await _groups.grantAccess(group, member);
        await VaultRepository().logEvent('GROUP_ACCESS_GRANTED');
      },
      done: '${member.name} can now open ${group.name}.',
      failed: "Couldn't grant access. Please try again.",
    );
  }

  Future<void> _rename(VaultGroup group) async {
    final ctrl = TextEditingController(text: group.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Rename Group', style: AnchorTypography.headlineMedium),
        content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(labelText: 'Group Name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: Text('Save', style: AnchorTypography.buttonText)),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    await _run(() => _groups.renameGroup(group, name), failed: "Couldn't rename the group.");
  }

  Widget _statusChip(GroupMember m) {
    final (text, color) = switch (m.status) {
      MemberStatus.active => (m.role, AnchorColors.ceruleanTeal),
      MemberStatus.needsAccess => ('Needs access', const Color(0xFFD9922E)),
      MemberStatus.invited => ('Invited', AnchorColors.textMuted),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: AnchorTypography.labelMedium.copyWith(color: color, fontWeight: FontWeight.bold)),
    );
  }

  Widget _memberTile(VaultGroup group, GroupMember m) {
    final isMe = m.userId == CurrentUser.id;
    final canManageThis = group.canManage && !isMe && m.userId != group.ownerId;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      decoration: BoxDecoration(
        color: AnchorColors.cardCreamElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AnchorColors.borderSand),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: m.status == MemberStatus.invited ? AnchorColors.creamBox : AnchorColors.primaryNavy,
                child: Text(
                  m.name.isEmpty ? '?' : m.name[0].toUpperCase(),
                  style: TextStyle(
                    color: m.status == MemberStatus.invited ? AnchorColors.primaryNavy : AnchorColors.onPrimary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(isMe ? '${m.name} (you)' : m.name, style: AnchorTypography.titleSmall),
                    Text(
                      [if (m.relation.isNotEmpty) m.relation, m.email].join(' • '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AnchorTypography.bodySmall,
                    ),
                  ],
                ),
              ),
              _statusChip(m),
              if (canManageThis)
                PopupMenuButton<String>(
                  tooltip: 'Member options',
                  icon: const Icon(Icons.more_vert, color: AnchorColors.textMuted),
                  onSelected: (choice) async {
                    if (choice == 'remove' &&
                        await _confirm(
                          m.status == MemberStatus.invited ? 'Cancel invitation?' : 'Remove ${m.name}?',
                          m.status == MemberStatus.invited
                              ? 'The invitation to ${m.email} stops working.'
                              : '${m.name} loses access to ${group.name} and its items.',
                          m.status == MemberStatus.invited ? 'Cancel Invite' : 'Remove',
                        )) {
                      await _run(() => _groups.removeMember(group, m), failed: "Couldn't remove ${m.name}.");
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'remove',
                      child: Text(m.status == MemberStatus.invited ? 'Cancel invitation' : 'Remove from group'),
                    ),
                  ],
                )
              else
                const SizedBox(width: 12),
            ],
          ),
          if (m.status == MemberStatus.needsAccess && group.canManage && !isMe) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: ValueKey('grant-${m.userId}'),
                  icon: const Icon(Icons.key_outlined, color: AnchorColors.primaryNavy, size: 18),
                  label: Text('Grant Access', style: AnchorTypography.bodyMedium.copyWith(fontWeight: FontWeight.w600)),
                  onPressed: _busy ? null : () => _grantAccess(group, m),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _groups,
      builder: (context, _) {
        final group = _groups.groupById(widget.groupId);
        if (group == null) {
          return Scaffold(
            backgroundColor: AnchorColors.bgWarmCream,
            appBar: AppBar(),
            body: Center(child: Text("You're no longer in this group.", style: AnchorTypography.bodyMedium)),
          );
        }
        final members = [...group.members]..sort((a, b) => a.status.index.compareTo(b.status.index));
        return Scaffold(
          backgroundColor: AnchorColors.bgWarmCream,
          appBar: AppBar(
            title: Text(group.name, style: AnchorTypography.headlineLarge),
            actions: [
              if (group.canManage)
                IconButton(tooltip: 'Rename group', icon: const Icon(Icons.edit_outlined, color: AnchorColors.primaryNavy), onPressed: () => _rename(group)),
            ],
          ),
          body: Stack(
            children: [
              ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: group.hasKey ? AnchorColors.statusMint.withValues(alpha: 0.1) : const Color(0xFFD9922E).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        Icon(group.hasKey ? Icons.verified_user_outlined : Icons.hourglass_top,
                            color: group.hasKey ? AnchorColors.statusMint : const Color(0xFFD9922E)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            group.hasKey
                                ? 'You hold this group\'s encryption key. Items here are end-to-end encrypted for members you grant access.'
                                : 'You joined this group. Its items unlock once an owner or admin grants you access.',
                            style: AnchorTypography.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Members (${group.activeCount})', style: AnchorTypography.titleMedium),
                      if (group.canManage)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton.icon(
                              key: const ValueKey('qr-invite-button'),
                              onPressed: _busy
                                  ? null
                                  : () => Navigator.push(context, MaterialPageRoute(builder: (_) => QrInviteScreen(group: group))),
                              icon: const Icon(Icons.qr_code_2, color: AnchorColors.ceruleanTeal, size: 20),
                              label: Text('QR', style: AnchorTypography.labelLarge.copyWith(color: AnchorColors.ceruleanTeal)),
                            ),
                            TextButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () async {
                                      if (await showInviteMemberSheet(context, group)) _snack('Invitation sent');
                                    },
                              icon: const Icon(Icons.person_add_alt_outlined, color: AnchorColors.ceruleanTeal, size: 20),
                              label: Text('Invite', style: AnchorTypography.labelLarge.copyWith(color: AnchorColors.ceruleanTeal)),
                            ),
                          ],
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final m in members) _memberTile(group, m),
                  const SizedBox(height: 16),
                  GroupActivityPreview(groupId: group.id, groupName: group.name),
                  const SizedBox(height: 16),
                  if (group.hasKey)
                    ElevatedButton.icon(
                      onPressed: () {
                        _groups.selectSpace(group.id);
                        VaultRepository().refresh();
                        _snack('Switched to ${group.name}. Open the Vault tab to see its items.');
                      },
                      icon: const Icon(Icons.folder_open_outlined, color: AnchorColors.onPrimary),
                      label: Text(_groups.currentSpaceId == group.id ? 'Currently Open' : 'Open This Group\'s Vault', style: AnchorTypography.buttonText),
                    ),
                  if (!group.isOwner) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () async {
                              if (await _confirm('Leave ${group.name}?', 'You lose access to its items. An admin can invite you again.', 'Leave')) {
                                await _run(() => _groups.leaveGroup(group), failed: "Couldn't leave the group.");
                                if (mounted) Navigator.of(this.context).pop();
                              }
                            },
                      icon: const Icon(Icons.logout, color: AnchorColors.alertCoral),
                      label: Text('Leave Group', style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.alertCoral)),
                    ),
                  ],
                ],
              ),
              if (_busy) const Center(child: CircularProgressIndicator(color: AnchorColors.primaryNavy)),
            ],
          ),
        );
      },
    );
  }
}
