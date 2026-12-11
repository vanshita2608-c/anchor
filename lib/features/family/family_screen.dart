import 'package:flutter/material.dart';
import '../../core/services/group_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../../shared/widgets/invite_card.dart';
import '../../shared/widgets/space_switcher.dart';
import 'group_detail_screen.dart';
import 'join_group_screen.dart';

/// Family tab: invitations for the user, the groups they're in, and creating new ones.
class FamilyScreen extends StatefulWidget {
  const FamilyScreen({super.key});

  @override
  State<FamilyScreen> createState() => _FamilyScreenState();
}

class _FamilyScreenState extends State<FamilyScreen> {
  final GroupService _groups = GroupService();
  String? _loadError;

  @override
  void initState() {
    super.initState();
    if (!_groups.isLoaded) _reload();
  }

  Future<void> _reload() async {
    try {
      await _groups.load();
      if (mounted) setState(() => _loadError = null);
    } catch (e) {
      debugPrint('Group load notice: $e');
      if (mounted) setState(() => _loadError = "Couldn't load your groups. Pull down to try again.");
    }
  }

  Future<void> _joinWithQr() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const JoinGroupScreen()));
  }

  Future<void> _createGroup() async {
    final id = await showCreateGroupDialog(context);
    if (id != null && mounted) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => GroupDetailScreen(groupId: id)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _groups,
      builder: (context, _) {
        final groups = _groups.groups;
        final invites = _groups.incomingInvites;
        return Scaffold(
          backgroundColor: AnchorColors.bgWarmCream,
          appBar: AppBar(
            title: Text('Family Groups', style: AnchorTypography.headlineLarge),
            actions: [
              IconButton(
                key: const ValueKey('join-qr-action'),
                tooltip: 'Join with QR code',
                icon: const Icon(Icons.qr_code_scanner, color: AnchorColors.primaryNavy),
                onPressed: _joinWithQr,
              ),
              IconButton(
                tooltip: 'Create a group',
                icon: const Icon(Icons.group_add_outlined, color: AnchorColors.primaryNavy),
                onPressed: _createGroup,
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _reload,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(20),
              children: [
                if (_loadError != null) ...[
                  Text(_loadError!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
                  const SizedBox(height: 12),
                ],
                if (invites.isNotEmpty) ...[
                  Text('Invitations for You', style: AnchorTypography.titleMedium),
                  const SizedBox(height: 10),
                  for (final invite in invites) ...[InviteCard(invite: invite), const SizedBox(height: 10)],
                  const SizedBox(height: 14),
                ],
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AnchorColors.cardCreamElevated,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AnchorColors.borderSand),
                  ),
                  child: Row(
                    children: [
                      const CircleAvatar(
                        backgroundColor: AnchorColors.creamBox,
                        child: Icon(Icons.lock_person_outlined, color: AnchorColors.primaryNavy),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Personal Space', style: AnchorTypography.titleSmall),
                            Text('Encrypted with your own key. No group can ever see it.', style: AnchorTypography.bodySmall),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Text('Your Groups', style: AnchorTypography.titleMedium),
                const SizedBox(height: 10),
                if (groups.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: AnchorColors.cardCreamElevated,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AnchorColors.borderSand),
                    ),
                    child: Column(
                      children: [
                        const Icon(Icons.groups_2_outlined, size: 40, color: AnchorColors.textMuted),
                        const SizedBox(height: 8),
                        Text('No groups yet', style: AnchorTypography.titleSmall),
                        const SizedBox(height: 4),
                        Text(
                          'Create a group to share documents and passwords with family. Each group has its own encryption key.',
                          textAlign: TextAlign.center,
                          style: AnchorTypography.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton(onPressed: _createGroup, child: Text('Create a Group', style: AnchorTypography.buttonText)),
                      ],
                    ),
                  )
                else
                  for (final g in groups) _groupTile(g),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const ValueKey('join-qr-button'),
                  onPressed: _joinWithQr,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    side: const BorderSide(color: AnchorColors.borderSand),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: const Icon(Icons.qr_code_scanner, color: AnchorColors.primaryNavy),
                  label: Text('Join a Group with a QR Code', style: AnchorTypography.labelLarge.copyWith(color: AnchorColors.primaryNavy)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _groupTile(VaultGroup g) {
    final needsAccess = g.members.where((m) => m.status == MemberStatus.needsAccess).length;
    final subtitle = [
      g.myRole,
      '${g.activeCount} member${g.activeCount == 1 ? '' : 's'}',
      if (g.invitedCount > 0) '${g.invitedCount} invited',
      if (!g.hasKey) 'waiting for access',
      if (g.canManage && needsAccess > 0) '$needsAccess need${needsAccess == 1 ? 's' : ''} access',
    ].join(' • ');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AnchorColors.cardCreamElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: g.canManage && needsAccess > 0 ? const Color(0xFFD9922E) : AnchorColors.borderSand,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          key: ValueKey('group-${g.id}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          leading: CircleAvatar(
            backgroundColor: g.hasKey ? AnchorColors.primaryNavy : AnchorColors.creamBox,
            child: Icon(g.hasKey ? Icons.groups_2 : Icons.hourglass_top, color: g.hasKey ? AnchorColors.onPrimary : AnchorColors.primaryNavy),
          ),
          title: Text(g.name, style: AnchorTypography.titleSmall),
          subtitle: Text(subtitle, style: AnchorTypography.bodySmall),
          trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => GroupDetailScreen(groupId: g.id))),
        ),
      ),
    );
  }
}
