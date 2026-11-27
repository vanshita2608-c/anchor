import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/security/audit_chain.dart';
import '../../core/security/key_hierarchy_manager.dart';
import '../../core/security/shamir.dart';
import '../../core/services/breach_check_service.dart';
import '../../core/services/group_service.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

void _snack(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(msg), backgroundColor: error ? AnchorColors.alertCoral : AnchorColors.primaryNavy),
  );
}

// ---------------------------------------------------------------- Shamir

/// Creates a new recovery key and splits it into family shares (k of n).
Future<void> showSplitRecoveryKeyFlow(BuildContext context) async {
  var total = 5;
  var needed = 3;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Split Recovery Key', style: AnchorTypography.headlineMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Give one share to each trusted person. Any $needed of them together can recover your vault; '
              'fewer reveal nothing at all (Shamir\'s Secret Sharing).\n\n'
              'This creates a new recovery key, so your current one stops working.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    key: const ValueKey('shares-total'),
                    initialValue: total,
                    decoration: const InputDecoration(labelText: 'Shares'),
                    items: [for (var i = 2; i <= 8; i++) DropdownMenuItem(value: i, child: Text('$i'))],
                    onChanged: (v) => setD(() {
                      total = v!;
                      if (needed > total) needed = total;
                    }),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<int>(
                    key: ValueKey('shares-needed-$total'),
                    initialValue: needed,
                    decoration: const InputDecoration(labelText: 'Needed'),
                    items: [for (var i = 2; i <= total; i++) DropdownMenuItem(value: i, child: Text('$i'))],
                    onChanged: (v) => setD(() => needed = v!),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Create Shares', style: AnchorTypography.buttonText)),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return;

  final List<String> shares;
  try {
    final key = await KeyHierarchyManager().createRecoveryKey();
    shares = Shamir.split(Shamir.recoveryKeyToBytes(key), threshold: needed, shares: total).map(Shamir.encode).toList();
    await VaultRepository().logEvent('RECOVERY_KEY_SPLIT');
  } catch (e) {
    debugPrint('Split recovery key notice: $e');
    if (context.mounted) _snack(context, "Couldn't create a new recovery key. Check your connection.", error: true);
    return;
  }
  if (!context.mounted) return;

  await Navigator.push(context, MaterialPageRoute(builder: (_) => _SharesScreen(shares: shares, needed: needed)));
}

class _SharesScreen extends StatelessWidget {
  final List<String> shares;
  final int needed;
  const _SharesScreen({required this.shares, required this.needed});

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AnchorColors.bgWarmCream,
        appBar: AppBar(automaticallyImplyLeading: false, title: Text('Family Recovery Shares', style: AnchorTypography.headlineLarge)),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              'Send each share to a different trusted person. Any $needed of the ${shares.length} rebuild your recovery key. '
              'Anchor does not keep a copy, so this is the only time they\'re shown.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 16),
            for (final (i, share) in shares.indexed)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AnchorColors.cardCreamElevated,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AnchorColors.borderSand),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Share ${i + 1} of ${shares.length}', style: AnchorTypography.titleSmall),
                    const SizedBox(height: 6),
                    SelectableText(share,
                        key: ValueKey('share-$i'),
                        style: AnchorTypography.bodySmall.copyWith(fontFamily: 'Courier', color: AnchorColors.primaryNavy)),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: share));
                            _snack(context, 'Share ${i + 1} copied');
                          },
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('Copy'),
                        ),
                        TextButton.icon(
                          onPressed: () => Share.share(
                            'This is your share of my Anchor vault recovery key. Keep it safe and private; '
                            'I\'ll ask for it only if I lose my master password.\n\n$share',
                            subject: 'Anchor recovery share',
                          ),
                          icon: const Icon(Icons.send_outlined, size: 16),
                          label: const Text('Send'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            ElevatedButton(onPressed: () => Navigator.pop(context), child: Text('I\'ve Handed Them Out', style: AnchorTypography.buttonText)),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------- Breach check

/// Checks every password the user can open against known breaches.
Future<void> showBreachScan(BuildContext context) async {
  await Navigator.push(context, MaterialPageRoute(builder: (_) => const _BreachScanScreen()));
}

class _BreachScanScreen extends StatefulWidget {
  const _BreachScanScreen();
  @override
  State<_BreachScanScreen> createState() => _BreachScanScreenState();
}

class _BreachScanScreenState extends State<_BreachScanScreen> {
  final List<(String title, String space, int count)> _results = [];
  int _checked = 0;
  int _total = 0;
  bool _done = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final repo = VaultRepository();
    final groups = GroupService();
    try {
      final spaces = <String?>[null, for (final g in groups.groups.where((g) => g.hasKey)) g.id];
      final items = [
        for (final space in spaces) ...await repo.fetchPasswords(spaceId: space, currentSpace: false),
      ];
      setState(() => _total = items.length);
      for (final item in items) {
        final count = await BreachCheckService.instance.timesBreached(await repo.revealPassword(item));
        if (!mounted) return;
        setState(() {
          _checked++;
          if (count > 0) _results.add((item.websiteTitle, groups.groupById(item.familyId)?.name ?? 'Personal', count));
        });
      }
      await repo.logEvent('BREACH_SCAN');
    } catch (e) {
      debugPrint('Breach scan notice: $e');
      if (mounted) setState(() => _error = "Couldn't reach the breach database. Check your connection.");
    } finally {
      if (mounted) setState(() => _done = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(title: Text('Breach Check', style: AnchorTypography.headlineLarge)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            'Each password is hashed on this phone and only the first 5 characters of the hash are sent to Have I Been Pwned '
            '(k-anonymity). Your passwords never leave the device.',
            style: AnchorTypography.bodySmall,
          ),
          const SizedBox(height: 16),
          if (!_done) ...[
            LinearProgressIndicator(value: _total == 0 ? null : _checked / _total, color: AnchorColors.primaryNavy),
            const SizedBox(height: 8),
            Text('Checked $_checked of $_total', style: AnchorTypography.bodySmall),
          ] else if (_error != null)
            Text(_error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral))
          else if (_results.isEmpty)
            Row(children: [
              const Icon(Icons.verified_user, color: AnchorColors.statusMint),
              const SizedBox(width: 8),
              Expanded(child: Text('None of your $_total passwords appear in known breaches.', style: AnchorTypography.titleSmall)),
            ])
          else ...[
            Text('${_results.length} of $_total passwords were found in breaches. Change them.',
                style: AnchorTypography.titleSmall.copyWith(color: AnchorColors.alertCoral)),
            const SizedBox(height: 10),
            for (final (title, space, count) in _results)
              Card(
                color: AnchorColors.cardCreamElevated,
                child: ListTile(
                  leading: const Icon(Icons.warning_amber_rounded, color: AnchorColors.alertCoral),
                  title: Text(title, style: AnchorTypography.titleSmall),
                  subtitle: Text('$space • seen ${_formatCount(count)} times in breaches', style: AnchorTypography.bodySmall),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

String _formatCount(int n) => n >= 1000000
    ? '${(n / 1000000).toStringAsFixed(1)} million'
    : n >= 1000
        ? '${(n / 1000).toStringAsFixed(1)}k'
        : '$n';

/// One-line result for a single password (used in its detail sheet).
Future<String> breachSummary(String password) async {
  final count = await BreachCheckService.instance.timesBreached(password);
  return count == 0 ? 'Not found in any known breach.' : 'Found in breaches ${_formatCount(count)} times. Change it.';
}

// ----------------------------------------------------- Audit verification

Future<void> showAuditVerification(BuildContext context) async {
  AuditIntegrity result;
  try {
    result = await VaultRepository().verifyAuditLog();
  } catch (e) {
    debugPrint('Audit verify notice: $e');
    if (context.mounted) _snack(context, "Couldn't load the audit log.", error: true);
    return;
  }
  if (!context.mounted) return;
  await showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AnchorColors.cardCreamElevated,
      title: Row(
        children: [
          Icon(result.intact ? Icons.verified : Icons.gpp_bad, color: result.intact ? AnchorColors.statusMint : AnchorColors.alertCoral),
          const SizedBox(width: 8),
          Expanded(child: Text(result.intact ? 'Audit Log Intact' : 'Tampering Detected', style: AnchorTypography.headlineMedium)),
        ],
      ),
      content: Text(
        result.intact
            ? 'All ${result.verified} entries were verified. Each is sealed with HMAC-SHA256 and linked to the one before it, '
                'using a key only your device has, so none were edited, removed or reordered.'
                '${result.legacy > 0 ? '\n\n${result.legacy} older entries were recorded before sealing existed.' : ''}'
            : '${result.problem}\n\n${result.verified} entries before that point verified correctly. Someone with access to the '
                'database changed your audit log after it was written.',
        key: const ValueKey('audit-verify-result'),
        style: AnchorTypography.bodySmall,
      ),
      actions: [ElevatedButton(onPressed: () => Navigator.pop(ctx), child: Text('Done', style: AnchorTypography.buttonText))],
    ),
  );
}
