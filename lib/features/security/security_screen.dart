import 'package:flutter/material.dart';
import '../../core/models/audit_entry.dart';
import '../../core/security/biometric_service.dart';
import '../../core/security/key_hierarchy_manager.dart';
import '../../core/services/expiry_reminder_service.dart';
import '../../core/services/group_service.dart';
import '../../core/services/on_device_scanner.dart';
import 'security_tools.dart';
import '../../shared/widgets/recovery_key_dialog.dart';
import '../../core/services/vault_health.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

class SecurityScreen extends StatefulWidget {
  const SecurityScreen({super.key});

  @override
  State<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends State<SecurityScreen> {
  bool _biometricsEnabled = true;
  bool _autoLockEnabled = true;
  final VaultRepository _repo = VaultRepository();
  int? _healthScore;
  List<AuditEntry> _audit = [];
  bool? _hasRecoveryKey;
  bool _remindersEnabled = true;
  bool _scanOnDevice = true;
  String _kdf = '';
  bool _hardwareFaceId = false;

  @override
  void initState() {
    super.initState();
    _loadSecuritySettings();
    _repo.addListener(_loadHealth);
    _loadHealth();
  }

  @override
  void dispose() {
    _repo.removeListener(_loadHealth);
    super.dispose();
  }

  Future<void> _loadHealth() async {
    try {
      final docs = await _repo.fetchDocuments();
      final passwords = await _repo.fetchPasswords();
      final audit = await _repo.fetchRecentActivity(limit: 15);
      final hasRecovery = await KeyHierarchyManager().hasRecoveryKey();
      if (!mounted) return;
      setState(() {
        _audit = audit;
        _hasRecoveryKey = hasRecovery;
        _healthScore = VaultHealth.score(
          passwordScores: passwords.map((p) => p.securityScore).toList(),
          documentCount: docs.length,
          expiredDocuments: docs.where((d) => d.isExpired).length,
        );
      });
    } catch (e) {
      debugPrint('Vault health notice: $e');
    }
  }

  void _loadSecuritySettings() async {
    final bioEnabled = await BiometricService().isBiometricsEnabled();
    final lockEnabled = await BiometricService().isAutoLockEnabled();
    final reminders = await ExpiryReminderService.instance.isEnabled();
    final onDevice = await OnDeviceScanner.instance.isPreferred();
    final kdf = await KeyHierarchyManager().currentKdfParams();
    final hardware = await KeyHierarchyManager().hasHardwareBoundBiometricKey();
    if (mounted) {
      setState(() {
        _biometricsEnabled = bioEnabled;
        _autoLockEnabled = lockEnabled;
        _remindersEnabled = reminders;
        _scanOnDevice = onDevice;
        _kdf = kdf;
        _hardwareFaceId = hardware;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Security Dashboard', style: AnchorTypography.headlineLarge),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Vault Security Score Card
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AnchorColors.borderSand),
                boxShadow: [
                  BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.03), blurRadius: 10, offset: const Offset(0, 4)),
                ],
              ),
              child: Row(
                children: [
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 76,
                        height: 76,
                        child: CircularProgressIndicator(
                          value: (_healthScore ?? 0) / 100,
                          strokeWidth: 8,
                          backgroundColor: AnchorColors.creamBox,
                          valueColor: const AlwaysStoppedAnimation<Color>(AnchorColors.statusMint),
                        ),
                      ),
                      Text(_healthScore?.toString() ?? '–', style: AnchorTypography.securityScore.copyWith(fontSize: 24)),
                    ],
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_healthScore == null ? 'Add items to see your vault health' : 'Vault Health: ${VaultHealth.label(_healthScore!)}', style: AnchorTypography.headlineMedium),
                        const SizedBox(height: 4),
                        Text('AES-256-GCM zero-knowledge encryption active.', style: AnchorTypography.bodySmall),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Security Controls
            Text('Security Controls', style: AnchorTypography.titleMedium),
            const SizedBox(height: 12),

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
                    SwitchListTile(
                      activeThumbColor: AnchorColors.ceruleanLight,
                      activeTrackColor: AnchorColors.primaryNavy,
                      title: Text('Face ID / Fingerprint Unlock', style: AnchorTypography.titleSmall),
                      subtitle: Text(
                          _hardwareFaceId
                              ? 'Key sealed in the Secure Enclave; only a live Face ID match can use it'
                              : 'Unlock Anchor securely without typing Master Password',
                          style: AnchorTypography.bodySmall),
                      value: _biometricsEnabled,
                      onChanged: (val) async {
                        setState(() => _biometricsEnabled = val);
                        await BiometricService().setBiometricsEnabled(val);
                      },
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    SwitchListTile(
                      activeThumbColor: AnchorColors.ceruleanLight,
                      activeTrackColor: AnchorColors.primaryNavy,
                      title: Text('Auto-Lock Vault on Background', style: AnchorTypography.titleSmall),
                      subtitle: Text('Immediately locks vault when leaving the app', style: AnchorTypography.bodySmall),
                      value: _autoLockEnabled,
                      onChanged: (val) async {
                        setState(() => _autoLockEnabled = val);
                        await BiometricService().setAutoLockEnabled(val);
                      },
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    SwitchListTile(
                      activeThumbColor: AnchorColors.ceruleanLight,
                      activeTrackColor: AnchorColors.primaryNavy,
                      title: Text('Expiry Reminders', style: AnchorTypography.titleSmall),
                      subtitle: Text('Notifies you 30, 7 and 1 days before a document expires, without naming it',
                          style: AnchorTypography.bodySmall),
                      value: _remindersEnabled,
                      onChanged: (val) async {
                        setState(() => _remindersEnabled = val);
                        await ExpiryReminderService.instance.setEnabled(val);
                        if (!val) return;
                        if (!await ExpiryReminderService.instance.requestPermission()) {
                          _snack('Allow notifications for Anchor in iPhone Settings to get reminders.', error: true);
                          return;
                        }
                        final count = await ExpiryReminderService.instance.reschedule(await _repo.fetchAllExpiryDates());
                        _snack(count == 0 ? 'Reminders on. Nothing is due yet.' : '$count reminder${count == 1 ? '' : 's'} scheduled.');
                      },
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: const BoxDecoration(color: AnchorColors.creamBox, shape: BoxShape.circle),
                        child: const Icon(Icons.verified_outlined, color: AnchorColors.primaryNavy, size: 18),
                      ),
                      title: Text('My Safety Code', style: AnchorTypography.titleSmall),
                      subtitle: Text('Read this to a group admin before they grant you access', style: AnchorTypography.bodySmall),
                      trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
                      onTap: _showSafetyCode,
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: const BoxDecoration(color: AnchorColors.creamBox, shape: BoxShape.circle),
                        child: const Icon(Icons.key, color: AnchorColors.primaryNavy, size: 18),
                      ),
                      title: Text('Change Master Password', style: AnchorTypography.titleSmall),
                      subtitle: Text(
                          _kdf.startsWith('ARGON2ID')
                              ? 'Argon2id • 64 MiB memory-hard • 3 passes'
                              : 'PBKDF2-HMAC-SHA256 • upgrades to Argon2id on next unlock',
                          style: AnchorTypography.bodySmall),
                      trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
                      onTap: _changeMasterPassword,
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: _hasRecoveryKey == false ? AnchorColors.alertCoral.withOpacity(0.12) : AnchorColors.creamBox,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(Icons.vpn_key_outlined,
                            color: _hasRecoveryKey == false ? AnchorColors.alertCoral : AnchorColors.primaryNavy, size: 18),
                      ),
                      title: Text(
                        _hasRecoveryKey == false ? 'Create a Recovery Key' : 'Generate New Recovery Key',
                        style: AnchorTypography.titleSmall,
                      ),
                      subtitle: Text(
                        _hasRecoveryKey == false
                            ? 'No recovery key yet. Without one, a forgotten master password means lost data.'
                            : 'Replaces your current key. The old one stops working.',
                        style: AnchorTypography.bodySmall,
                      ),
                      trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
                      onTap: _createRecoveryKey,
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    _toolTile(
                      key: 'split-recovery',
                      icon: Icons.diversity_3_outlined,
                      title: 'Split Recovery Key Among Family',
                      subtitle: 'Shamir\'s Secret Sharing: e.g. any 3 of 5 relatives can recover your vault',
                      onTap: () => showSplitRecoveryKeyFlow(context),
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    _toolTile(
                      key: 'breach-scan',
                      icon: Icons.travel_explore,
                      title: 'Check Passwords for Breaches',
                      subtitle: 'Have I Been Pwned with k-anonymity; passwords never leave the phone',
                      onTap: () => showBreachScan(context),
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    _toolTile(
                      key: 'verify-audit',
                      icon: Icons.fact_check_outlined,
                      title: 'Verify Audit Log Integrity',
                      subtitle: 'HMAC-SHA256 hash chain; detects edited or deleted entries',
                      onTap: () => showAuditVerification(context),
                    ),
                    if (OnDeviceScanner.instance.isSupported) ...[
                      const Divider(color: AnchorColors.borderSand, height: 1),
                      SwitchListTile(
                        activeThumbColor: AnchorColors.ceruleanLight,
                        activeTrackColor: AnchorColors.primaryNavy,
                        title: Text('Private Document Scanning', style: AnchorTypography.titleSmall),
                        subtitle: Text(
                            _scanOnDevice
                                ? 'Read on this iPhone with Apple Vision; photos never leave the device'
                                : 'Using Gemini AI in the cloud (more accurate, but the photo is uploaded)',
                            style: AnchorTypography.bodySmall),
                        value: _scanOnDevice,
                        onChanged: (val) async {
                          setState(() => _scanOnDevice = val);
                          await OnDeviceScanner.instance.setPreferred(val);
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),

            // Audit Logs
            Text('Security Audit Trail', style: AnchorTypography.titleMedium),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AnchorColors.borderSand),
              ),
              child: _audit.isEmpty
                  ? _buildAuditTile('No security events yet', 'Unlocks, copies and changes will be recorded here', Icons.history)
                  : Column(
                      children: [
                        for (final (i, e) in _audit.indexed) ...[
                          if (i > 0) const Divider(color: AnchorColors.borderSand, height: 1),
                          _buildAuditTile(e.label, AuditEntry.timeAgo(e.createdAt), _auditIcon(e.action)),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  static IconData _auditIcon(String action) {
    if (action.startsWith('VAULT_UNLOCKED')) return Icons.lock_open_outlined;
    if (action.startsWith('PASSWORD')) return Icons.key_outlined;
    if (action.startsWith('DOCUMENT')) return Icons.description_outlined;
    if (action.contains('RECOVER') || action.contains('MASTER')) return Icons.vpn_key_outlined;
    return Icons.history;
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: error ? AnchorColors.alertCoral : AnchorColors.creamBox),
    );
  }

  Widget _toolTile({required String key, required IconData icon, required String title, required String subtitle, required VoidCallback onTap}) {
    return ListTile(
      key: ValueKey(key),
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: const BoxDecoration(color: AnchorColors.creamBox, shape: BoxShape.circle),
        child: Icon(icon, color: AnchorColors.primaryNavy, size: 18),
      ),
      title: Text(title, style: AnchorTypography.titleSmall),
      subtitle: Text(subtitle, style: AnchorTypography.bodySmall),
      trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
      onTap: onTap,
    );
  }

  Future<void> _showSafetyCode() async {
    String code;
    try {
      code = await GroupService().mySafetyCode();
    } catch (e) {
      debugPrint('Safety code notice: $e');
      _snack("Couldn't load your safety code. Check your connection.", error: true);
      return;
    }
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('My Safety Code', style: AnchorTypography.headlineMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'When a group admin grants you access, their screen shows a code for you. '
              'It must match this one exactly. It\'s derived from your public key, so it isn\'t secret.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 14),
            Text(
              code,
              key: const ValueKey('my-safety-code'),
              style: AnchorTypography.titleMedium.copyWith(letterSpacing: 2, fontWeight: FontWeight.bold, color: AnchorColors.primaryNavy),
            ),
          ],
        ),
        actions: [ElevatedButton(onPressed: () => Navigator.pop(ctx), child: Text('Done', style: AnchorTypography.buttonText))],
      ),
    );
  }

  Future<void> _createRecoveryKey() async {
    if (_hasRecoveryKey == true) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AnchorColors.cardCreamElevated,
          title: Text('Replace recovery key?', style: AnchorTypography.headlineMedium),
          content: Text('Your current recovery key will stop working immediately.', style: AnchorTypography.bodySmall),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Replace', style: AnchorTypography.buttonText)),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      final key = await KeyHierarchyManager().createRecoveryKey();
      await _repo.logEvent('RECOVERY_KEY_CREATED');
      if (!mounted) return;
      await showRecoveryKeyDialog(context, key);
      _loadHealth();
    } catch (e) {
      debugPrint('Create recovery key notice: $e');
      _snack("Couldn't create a recovery key. Check your connection.", error: true);
    }
  }

  Future<void> _changeMasterPassword() async {
    final currentCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? error;
    bool working = false;

    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AnchorColors.cardCreamElevated,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Future<void> submit() async {
            if (newCtrl.text.length < 8) {
              setSheet(() => error = 'The new master password must be at least 8 characters.');
              return;
            }
            if (newCtrl.text != confirmCtrl.text) {
              setSheet(() => error = 'New passwords do not match.');
              return;
            }
            setSheet(() {
              working = true;
              error = null;
            });
            try {
              final ok = await KeyHierarchyManager().changeMasterPassword(currentCtrl.text, newCtrl.text);
              if (ok) {
                if (ctx.mounted) Navigator.pop(ctx, true);
                return;
              }
              setSheet(() {
                working = false;
                error = 'Your current master password is incorrect.';
              });
            } catch (e) {
              debugPrint('Change master password notice: $e');
              setSheet(() {
                working = false;
                error = "Couldn't save the new password. Check your connection.";
              });
            }
          }

          InputDecoration deco(String label) => InputDecoration(labelText: label, prefixIcon: const Icon(Icons.lock_outline));
          return Padding(
            padding: EdgeInsets.fromLTRB(24, 24, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Change Master Password', style: AnchorTypography.headlineMedium),
                  const SizedBox(height: 6),
                  Text('Your vault key is re-wrapped with the new password. Nothing is re-encrypted and your recovery key keeps working.',
                      style: AnchorTypography.bodySmall),
                  const SizedBox(height: 16),
                  TextField(controller: currentCtrl, obscureText: true, decoration: deco('Current Master Password')),
                  const SizedBox(height: 12),
                  TextField(controller: newCtrl, obscureText: true, decoration: deco('New Master Password')),
                  const SizedBox(height: 12),
                  TextField(controller: confirmCtrl, obscureText: true, decoration: deco('Confirm New Password')),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
                  ],
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: working ? null : submit,
                      child: working
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                          : Text('Change Password', style: AnchorTypography.buttonText),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (changed == true) {
      await _repo.logEvent('MASTER_PASSWORD_CHANGED');
      _snack('Master password changed');
      _loadHealth();
    }
  }

  Widget _buildAuditTile(String title, String subtitle, IconData icon) {
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: const BoxDecoration(
            color: AnchorColors.creamBox,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 18, color: AnchorColors.primaryNavy),
        ),
        title: Text(title, style: AnchorTypography.titleSmall),
        subtitle: Text(subtitle, style: AnchorTypography.bodySmall),
      ),
    );
  }
}
