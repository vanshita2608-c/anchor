import 'package:flutter/material.dart';
import '../../core/services/group_service.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// Shows the current space (Personal or a group) and lets the user switch.
class SpaceSwitcher extends StatelessWidget {
  final bool compact;
  const SpaceSwitcher({super.key, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final groups = GroupService();
    return ListenableBuilder(
      listenable: groups,
      builder: (context, _) {
        final group = groups.currentGroup;
        final label = group == null
            ? 'Personal • only you'
            : '${group.name} • ${group.activeCount} member${group.activeCount == 1 ? '' : 's'}';
        return InkWell(
          key: const ValueKey('space-switcher'),
          borderRadius: BorderRadius.circular(20),
          onTap: () => showSpacePicker(context),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: compact ? 2 : 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(group == null ? Icons.lock_person_outlined : Icons.groups_2_outlined, size: 15, color: AnchorColors.ceruleanTeal),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AnchorTypography.bodySmall.copyWith(fontWeight: FontWeight.w600, color: AnchorColors.primaryNavy),
                  ),
                ),
                const Icon(Icons.expand_more, size: 18, color: AnchorColors.primaryNavy),
              ],
            ),
          ),
        );
      },
    );
  }
}

Future<void> showSpacePicker(BuildContext context) {
  final groups = GroupService();
  return showModalBottomSheet(
    context: context,
    backgroundColor: AnchorColors.cardCreamElevated,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) {
      Widget tile({required String? id, required String title, required String subtitle, required IconData icon, bool enabled = true}) {
        final selected = groups.currentSpaceId == id;
        return ListTile(
          enabled: enabled,
          leading: CircleAvatar(
            backgroundColor: selected ? AnchorColors.primaryNavy : AnchorColors.creamBox,
            child: Icon(icon, color: selected ? AnchorColors.onPrimary : AnchorColors.primaryNavy, size: 20),
          ),
          title: Text(title, style: AnchorTypography.titleSmall),
          subtitle: Text(subtitle, style: AnchorTypography.bodySmall),
          trailing: selected ? const Icon(Icons.check, color: AnchorColors.primaryNavy) : null,
          onTap: () {
            groups.selectSpace(id);
            VaultRepository().refresh();
            Navigator.pop(ctx);
          },
        );
      }

      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text('Switch Space', style: AnchorTypography.headlineMedium),
              ),
              const SizedBox(height: 8),
              tile(id: null, title: 'Personal', subtitle: 'Private to you. No group can see it.', icon: Icons.lock_person_outlined),
              for (final g in groups.groups)
                tile(
                  id: g.id,
                  title: g.name,
                  subtitle: g.hasKey
                      ? '${g.myRole} • ${g.activeCount} member${g.activeCount == 1 ? '' : 's'}'
                      : 'Waiting for an admin to grant you access',
                  icon: g.hasKey ? Icons.groups_2_outlined : Icons.hourglass_top,
                  enabled: g.hasKey,
                ),
              const Divider(color: AnchorColors.borderSand),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AnchorColors.creamBox,
                  child: Icon(Icons.add, color: AnchorColors.ceruleanTeal),
                ),
                title: Text('Create a group', style: AnchorTypography.titleSmall.copyWith(color: AnchorColors.ceruleanTeal)),
                onTap: () async {
                  Navigator.pop(ctx);
                  final id = await showCreateGroupDialog(context);
                  if (id != null) {
                    groups.selectSpace(id);
                    VaultRepository().refresh();
                  }
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Asks for a name and creates a group. Returns its id, or null if cancelled.
Future<String?> showCreateGroupDialog(BuildContext context) async {
  final ctrl = TextEditingController();
  String? error;
  bool working = false;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Create a Group', style: AnchorTypography.headlineMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'A group has its own encryption key. Everyone you grant access can see its documents and passwords.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Group Name', hintText: 'e.g. Mehta Family'),
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(
            onPressed: working
                ? null
                : () async {
                    if (ctrl.text.trim().isEmpty) {
                      setD(() => error = 'Enter a name.');
                      return;
                    }
                    setD(() {
                      working = true;
                      error = null;
                    });
                    try {
                      final id = await GroupService().createGroup(ctrl.text);
                      if (ctx.mounted) Navigator.pop(ctx, id);
                    } catch (e) {
                      debugPrint('Create group notice: $e');
                      setD(() {
                        working = false;
                        error = "Couldn't create the group. Check your connection.";
                      });
                    }
                  },
            child: Text('Create', style: AnchorTypography.buttonText),
          ),
        ],
      ),
    ),
  );
}
