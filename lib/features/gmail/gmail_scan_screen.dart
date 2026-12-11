import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/services/gmail_scan_service.dart';
import '../../core/services/group_service.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// Scans Gmail (read-only, metadata only) for renewals, bills and warranties.
class GmailScanScreen extends StatefulWidget {
  const GmailScanScreen({super.key});

  @override
  State<GmailScanScreen> createState() => _GmailScanScreenState();
}

class _GmailScanScreenState extends State<GmailScanScreen> {
  List<EmailReminder>? _results;
  bool _scanning = false;
  String? _error;
  final Set<String> _added = {};

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _error = null;
    });
    try {
      final found = await GmailScanService.instance.scan();
      if (mounted) setState(() => _results = found);
    } catch (e) {
      debugPrint('Gmail scan notice: $e');
      if (mounted) {
        setState(() => _error = e is StateError
            ? e.message
            : "Couldn't scan Gmail. Check your connection, or that Gmail access is set up for this app.");
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _add(EmailReminder r) async {
    try {
      await VaultRepository().addDocument(
        title: r.suggestedTitle,
        category: r.category,
        expiryDate: r.dueDate,
        spaceId: null, // into Personal; can be moved to a group afterwards
        currentSpace: false,
      );
      setState(() => _added.add(r.messageId));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r.dueDate == null ? 'Added to your vault' : 'Added. You\'ll be reminded before ${DateFormat('d MMM').format(r.dueDate!)}.'),
          backgroundColor: AnchorColors.creamBox,
        ));
      }
    } catch (e) {
      debugPrint('Add from Gmail notice: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Gmail Reminders', style: AnchorTypography.headlineLarge),
        actions: [
          if (results != null)
            TextButton(
              onPressed: () async {
                await GmailScanService.instance.disconnect();
                if (mounted) setState(() => _results = null);
              },
              child: Text('Disconnect', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AnchorColors.statusMint.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Icon(Icons.privacy_tip_outlined, color: AnchorColors.statusMint),
                  const SizedBox(width: 8),
                  Text('How this stays private', style: AnchorTypography.titleSmall),
                ]),
                const SizedBox(height: 8),
                for (final line in const [
                  'Read-only access, asked for only when you tap Scan.',
                  'Only subject lines, senders and Gmail\'s short preview are read, never full emails or attachments.',
                  'Everything is worked out on this phone. Nothing is stored unless you tap Add, and then it\'s encrypted.',
                ])
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('•  $line', style: AnchorTypography.bodySmall),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 50,
            child: ElevatedButton.icon(
              onPressed: _scanning ? null : _scan,
              icon: _scanning
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                  : const Icon(Icons.mark_email_read_outlined, color: AnchorColors.onPrimary),
              label: Text(results == null ? 'Connect Gmail & Scan' : 'Scan Again', style: AnchorTypography.buttonText),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
          ],
          if (results != null) ...[
            const SizedBox(height: 20),
            Text(results.isEmpty ? 'Nothing found in the last 4 months.' : 'Found ${results.length}', style: AnchorTypography.titleMedium),
            const SizedBox(height: 10),
            for (final r in results) _tile(r),
          ],
          if (GroupService().currentGroup != null) ...[
            const SizedBox(height: 12),
            Text('Items are added to your Personal space. Move them to a group from the item\'s Edit screen.',
                style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textMuted)),
          ],
        ],
      ),
    );
  }

  Widget _tile(EmailReminder r) {
    final added = _added.contains(r.messageId);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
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
              Expanded(child: Text(r.suggestedTitle, style: AnchorTypography.titleSmall)),
              if (r.dueDate != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: AnchorColors.alertCoral.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
                  child: Text('Due ${DateFormat('d MMM yyyy').format(r.dueDate!)}',
                      style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral, fontWeight: FontWeight.bold)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(r.subject, maxLines: 2, overflow: TextOverflow.ellipsis, style: AnchorTypography.bodySmall),
          Text(r.from, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textMuted)),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: added ? null : () => _add(r),
              icon: Icon(added ? Icons.check : Icons.add, size: 18),
              label: Text(added ? 'Added' : 'Add to Vault'),
            ),
          ),
        ],
      ),
    );
  }
}
