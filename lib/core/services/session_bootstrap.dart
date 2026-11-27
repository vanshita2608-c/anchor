import 'package:flutter/foundation.dart';
import '../security/key_hierarchy_manager.dart';
import 'expiry_reminder_service.dart';
import 'group_service.dart';
import 'vault_repository.dart';

/// Work done once each time the vault is unlocked. Every step is best-effort:
/// a failure (e.g. offline) is logged and the app still opens.
class SessionBootstrap {
  SessionBootstrap._();

  static Future<void> run() async {
    Future<void> step(String name, Future<void> Function() action) async {
      try {
        await action();
      } catch (e) {
        debugPrint('Session $name notice: $e');
      }
    }

    // Publishes this user's public key so group admins can grant them access.
    await step('identity', () => KeyHierarchyManager().ensureIdentity());
    await step('groups', () => GroupService().load());
    // If someone left a group this user manages, replace its key now.
    await step('key rotation', () => GroupService().rotatePendingKeys());
    await step('legacy encryption', () => VaultRepository().encryptLegacyFields());
    await step('reminders', () async {
      await ExpiryReminderService.instance.reschedule(await VaultRepository().fetchAllExpiryDates());
    });
    VaultRepository().refresh();
  }
}
