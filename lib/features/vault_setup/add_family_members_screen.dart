import 'package:flutter/material.dart';
import '../../core/services/group_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../../shared/widgets/anchor_nav_shell.dart';
import '../family/invite_member_sheet.dart';

/// Last onboarding step: invite people to the group just created.
class AddFamilyMembersScreen extends StatelessWidget {
  final String groupId;

  const AddFamilyMembersScreen({super.key, required this.groupId});

  @override
  Widget build(BuildContext context) {
    final groups = GroupService();
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: groups,
          builder: (context, _) {
            final group = groups.groupById(groupId);
            final members = group?.members ?? const <GroupMember>[];
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 20),
                  Text('Build Your Family Vault', style: AnchorTypography.displayMedium),
                  const SizedBox(height: 6),
                  Text(
                    'Invite trusted family members to ${group?.name ?? 'your group'}. '
                    'Once they accept, you grant each of them access from the Family tab.',
                    style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.textSecondary),
                  ),
                  const SizedBox(height: 24),
                  Expanded(
                    child: ListView.separated(
                      itemCount: members.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final member = members[index];
                        final invited = member.status == MemberStatus.invited;
                        return Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: AnchorColors.cardCreamElevated,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AnchorColors.borderSand),
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                backgroundColor: AnchorColors.primaryNavy,
                                child: Text(
                                  member.name.isNotEmpty ? member.name[0].toUpperCase() : 'U',
                                  style: const TextStyle(color: AnchorColors.onPrimary, fontWeight: FontWeight.bold),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(member.name, style: AnchorTypography.titleMedium),
                                    Text(
                                      [member.email, if (member.relation.isNotEmpty) member.relation].join(' • '),
                                      style: AnchorTypography.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(color: AnchorColors.creamBox, borderRadius: BorderRadius.circular(8)),
                                child: Text(
                                  invited ? 'Invited' : member.role,
                                  style: AnchorTypography.labelMedium.copyWith(color: AnchorColors.ceruleanTeal, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: group == null ? null : () => showInviteMemberSheet(context, group),
                    icon: const Icon(Icons.add, color: AnchorColors.primaryNavy),
                    label: Text('Add Another Member', style: AnchorTypography.buttonText.copyWith(color: AnchorColors.primaryNavy)),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).pushAndRemoveUntil(
                          MaterialPageRoute(builder: (_) => const AnchorNavShell()),
                          (route) => false,
                        );
                      },
                      child: Text('Complete Setup & Open Dashboard', style: AnchorTypography.buttonText),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
