import 'package:flutter/material.dart';
import '../../core/services/group_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// An invitation to join someone's group, with Accept / Decline.
class InviteCard extends StatefulWidget {
  final GroupInvite invite;
  const InviteCard({super.key, required this.invite});

  @override
  State<InviteCard> createState() => _InviteCardState();
}

class _InviteCardState extends State<InviteCard> {
  bool _working = false;

  Future<void> _respond(bool accept) async {
    setState(() => _working = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (accept) {
        await GroupService().acceptInvite(widget.invite);
        messenger.showSnackBar(SnackBar(
          content: Text("You joined ${widget.invite.groupName}. Its items unlock once ${widget.invite.inviterName} grants you access."),
          backgroundColor: AnchorColors.primaryNavy,
        ));
      } else {
        await GroupService().declineInvite(widget.invite);
      }
    } catch (e) {
      debugPrint('Invite response notice: $e');
      if (mounted) setState(() => _working = false);
      messenger.showSnackBar(const SnackBar(
        content: Text("Couldn't respond to the invitation. Check your connection."),
        backgroundColor: AnchorColors.alertCoral,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final invite = widget.invite;
    return Container(
      key: ValueKey('invite-${invite.id}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AnchorColors.ceruleanTeal.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AnchorColors.ceruleanTeal.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.mail_outline, color: AnchorColors.ceruleanTeal),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${invite.inviterName} invited you to ${invite.groupName}',
                  style: AnchorTypography.titleSmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text('Role: ${invite.role}', style: AnchorTypography.bodySmall),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _working ? null : () => _respond(false),
                child: Text('Decline', style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.textSecondary)),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: _working ? null : () => _respond(true),
                child: _working
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text('Accept', style: AnchorTypography.buttonText),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
