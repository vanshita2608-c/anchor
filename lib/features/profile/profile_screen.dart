import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/security/key_hierarchy_manager.dart';
import '../../core/services/vault_repository.dart';
import 'package:flutter/material.dart';
import '../../core/services/current_user.dart';
import '../../core/services/google_auth_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../auth/auth_screen.dart';
import '../gmail/gmail_scan_screen.dart';
import '../onboarding/feature_tour_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({Key? key}) : super(key: key);

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _busy = false;

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: error ? AnchorColors.alertCoral : AnchorColors.creamBox),
    );
  }

  Future<void> _exportBackup() async {
    setState(() => _busy = true);
    try {
      final backup = await VaultRepository().exportEncryptedBackup();
      final dir = await getTemporaryDirectory();
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final file = File('${dir.path}/anchor-encrypted-backup-$stamp.json');
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(backup), flush: true);
      if (mounted) setState(() => _busy = false);
      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'application/json')],
        subject: 'Anchor encrypted vault backup',
      );
    } catch (e) {
      debugPrint('Export notice: $e');
      _snack("Couldn't export your vault. Check your connection.", error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteAccount() async {
    final confirmCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: AnchorColors.cardCreamElevated,
          title: Text('Delete account & vault?', style: AnchorTypography.headlineMedium),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Every document, file, password, contact and encryption key is deleted permanently. '
                'This cannot be undone. Type DELETE to confirm.',
                style: AnchorTypography.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(controller: confirmCtrl, onChanged: (_) => setD(() {}), decoration: const InputDecoration(labelText: 'Type DELETE')),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: AnchorColors.alertCoral, foregroundColor: Colors.white),
              onPressed: confirmCtrl.text.trim() == 'DELETE' ? () => Navigator.pop(ctx, true) : null,
              child: Text('Delete Forever', style: AnchorTypography.buttonText),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;

    setState(() => _busy = true);
    try {
      final accountDeleted = await VaultRepository().deleteAllVaultData();
      await KeyHierarchyManager().wipeLocalKeys();
      await GoogleAuthService().signOut();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AuthScreen()),
        (route) => false,
      );
      if (!accountDeleted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Your vault was erased. Your sign-in account itself could not be removed yet.'),
        ));
      }
    } catch (e) {
      debugPrint('Delete account notice: $e');
      if (mounted) setState(() => _busy = false);
      _snack("Couldn't delete everything. Check your connection and try again.", error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userName = CurrentUser.displayName;
    final userEmail = CurrentUser.email;
    final username = CurrentUser.username;
    final mobile = CurrentUser.mobile;
    final handleLine = [
      if (username.isNotEmpty) '@$username',
      if (mobile.isNotEmpty) mobile,
    ].join(' • ');

    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Profile & Settings', style: AnchorTypography.headlineLarge),
      ),
      body: _busy
          ? const Center(child: CircularProgressIndicator(color: AnchorColors.primaryNavy))
          : SingleChildScrollView(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            // User Header Card
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AnchorColors.borderSand),
                boxShadow: [
                  BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.02), blurRadius: 6, offset: const Offset(0, 2)),
                ],
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 30,
                    backgroundColor: AnchorColors.primaryNavy,
                    child: Text(
                      userName.isEmpty ? 'U' : userName[0].toUpperCase(),
                      style: AnchorTypography.displayLarge.copyWith(color: AnchorColors.onPrimary),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(userName, style: AnchorTypography.headlineMedium),
                        const SizedBox(height: 2),
                        Text(userEmail, style: AnchorTypography.bodySmall),
                        if (handleLine.isNotEmpty)
                          Text(handleLine, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.ceruleanTeal, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Connected Email Abstraction (Gmail OAuth)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AnchorColors.borderSand),
                boxShadow: [
                  BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.02), blurRadius: 6, offset: const Offset(0, 2)),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: const BoxDecoration(color: AnchorColors.creamBox, shape: BoxShape.circle),
                        child: const Icon(Icons.mark_email_read_outlined, color: AnchorColors.ceruleanTeal, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Gmail Auto-Reminders', style: AnchorTypography.titleSmall),
                            Text('Finds bills, warranties and renewals. Read-only, on device', style: AnchorTypography.bodySmall),
                          ],
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('open-gmail-scan'),
                        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const GmailScanScreen())),
                        child: Text('Scan', style: AnchorTypography.labelLarge.copyWith(color: AnchorColors.ceruleanTeal)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Settings List
            Container(
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AnchorColors.borderSand),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                children: [
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: const BoxDecoration(color: AnchorColors.creamBox, shape: BoxShape.circle),
                      child: const Icon(Icons.explore_outlined, color: AnchorColors.primaryNavy, size: 18),
                    ),
                    title: Text('Replay Anchor Feature Tour', style: AnchorTypography.titleSmall),
                    subtitle: Text('Review interactive product walkthrough', style: AnchorTypography.bodySmall),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
                    onTap: () {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => const FeatureTourScreen(isReplay: true)));
                    },
                  ),
                  const Divider(color: AnchorColors.borderSand, height: 1),
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: const BoxDecoration(color: AnchorColors.creamBox, shape: BoxShape.circle),
                      child: const Icon(Icons.download_outlined, color: AnchorColors.primaryNavy, size: 18),
                    ),
                    title: Text('Export Encrypted Vault Data', style: AnchorTypography.titleSmall),
                    subtitle: Text('Ciphertext only; restorable with your master password', style: AnchorTypography.bodySmall),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
                    onTap: _busy ? null : _exportBackup,
                  ),
                  const Divider(color: AnchorColors.borderSand, height: 1),
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: AnchorColors.alertCoral.withOpacity(0.12), shape: BoxShape.circle),
                      child: const Icon(Icons.delete_outline, color: AnchorColors.alertCoral, size: 18),
                    ),
                    title: Text('Delete Account & Clear Vault', style: AnchorTypography.titleSmall.copyWith(color: AnchorColors.alertCoral)),
                    subtitle: Text('Permanently wipes encryption keys and vault items', style: AnchorTypography.bodySmall),
                    onTap: _busy ? null : _deleteAccount,
                  ),
                ],
              ),
            ),
          ),
            const SizedBox(height: 32),

            // Sign Out Button
            SizedBox(
              width: double.infinity,
              height: 52,
              child: OutlinedButton.icon(
                onPressed: () async {
                  final navigator = Navigator.of(context);
                  await GoogleAuthService().signOut();
                  if (!mounted) return;
                  navigator.pushAndRemoveUntil(
                    MaterialPageRoute(builder: (_) => const AuthScreen()),
                    (route) => false,
                  );
                },
                icon: const Icon(Icons.logout, color: AnchorColors.alertCoral),
                label: Text('Sign Out', style: AnchorTypography.buttonText.copyWith(color: AnchorColors.alertCoral)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
