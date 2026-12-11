import 'package:flutter/material.dart';
import '../../core/services/group_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

const List<String> kRelations = ['Mother', 'Father', 'Sister', 'Brother', 'Spouse', 'Child', 'Grandparent', 'Friend', 'Other'];

/// Roles an owner can give. Owner itself isn't offered.
const List<String> kInviteRoles = ['Admin', 'Member', 'Viewer', 'Emergency Contact'];

const Map<String, String> kRoleHelp = {
  'Admin': 'Can add, edit and delete items, invite people and grant access.',
  'Member': 'Can add and edit items.',
  'Viewer': 'Can only view items.',
  'Emergency Contact': 'Can only view items.',
};

/// Bottom sheet that invites someone to [group] by email. Returns true if sent.
Future<bool> showInviteMemberSheet(BuildContext context, VaultGroup group) async {
  final nameCtrl = TextEditingController();
  final emailCtrl = TextEditingController();
  String relation = 'Mother';
  String role = 'Member';
  String? error;
  bool saving = false;

  final sent = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AnchorColors.cardCreamElevated,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        Future<void> submit() async {
          final name = nameCtrl.text.trim();
          final email = emailCtrl.text.trim();
          if (name.isEmpty || !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
            setSheet(() => error = 'Enter a name and a valid email address.');
            return;
          }
          setSheet(() {
            saving = true;
            error = null;
          });
          try {
            await GroupService().invite(group, name: name, email: email, relation: relation, role: role);
            if (ctx.mounted) Navigator.pop(ctx, true);
          } on ArgumentError catch (e) {
            setSheet(() {
              saving = false;
              error = e.message.toString();
            });
          } catch (e) {
            debugPrint('Invite notice: $e');
            setSheet(() {
              saving = false;
              error = "Couldn't send the invitation. Please try again.";
            });
          }
        }

        return Padding(
          padding: EdgeInsets.fromLTRB(24, 24, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Invite to ${group.name}', style: AnchorTypography.headlineMedium),
                const SizedBox(height: 6),
                Text(
                  'They accept by signing in to Anchor with this email. Then you grant them access after comparing safety codes.',
                  style: AnchorTypography.bodySmall,
                ),
                const SizedBox(height: 16),
                TextField(controller: nameCtrl, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Name')),
                const SizedBox(height: 12),
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Email Address'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: relation,
                  decoration: const InputDecoration(labelText: 'Relationship'),
                  items: kRelations.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                  onChanged: (v) => setSheet(() => relation = v!),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: InputDecoration(labelText: 'Role', helperText: kRoleHelp[role]),
                  items: kInviteRoles.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                  onChanged: (v) => setSheet(() => role = v!),
                ),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Text(error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
                ],
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton(
                    onPressed: saving ? null : submit,
                    child: saving
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                        : Text('Send Invitation', style: AnchorTypography.buttonText),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  return sent == true;
}
