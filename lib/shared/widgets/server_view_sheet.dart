import 'package:flutter/material.dart';

import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// One field: what the user sees vs. what the server stores.
typedef ServerViewRow = ({String label, String youSee, String serverStores});

/// "What the server sees": proves zero-knowledge by showing the raw stored
/// ciphertext next to the decrypted value.
Future<void> showServerViewSheet(BuildContext context, Future<List<ServerViewRow>> Function() load) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: AnchorColors.cardCreamElevated,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => FutureBuilder<List<ServerViewRow>>(
        future: load(),
        builder: (ctx, snap) {
          return ListView(
            key: const ValueKey('server-view'),
            controller: scroll,
            padding: const EdgeInsets.all(20),
            children: [
              Row(
                children: [
                  const Icon(Icons.dns_outlined, color: AnchorColors.primaryNavy),
                  const SizedBox(width: 8),
                  Expanded(child: Text('What the Server Sees', style: AnchorTypography.headlineMedium)),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'This is the exact row stored in Supabase, fetched just now. Everything sensitive is AES-256-GCM '
                'ciphertext that only your device can decrypt. That is zero-knowledge encryption.',
                style: AnchorTypography.bodySmall,
              ),
              const SizedBox(height: 16),
              if (snap.connectionState != ConnectionState.done)
                const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
              else if (snap.hasError)
                Text("Couldn't load the stored row.", style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral))
              else
                for (final row in snap.data!) _row(row),
            ],
          );
        },
      ),
    ),
  );
}

Widget _row(ServerViewRow row) {
  final encrypted = row.serverStores != row.youSee;
  return Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AnchorColors.cardWhite,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AnchorColors.borderSand),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(row.label.toUpperCase(),
                style: AnchorTypography.bodySmall.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.8, fontSize: 11)),
            const Spacer(),
            Icon(encrypted ? Icons.lock : Icons.lock_open, size: 14, color: encrypted ? AnchorColors.statusMint : AnchorColors.textMuted),
            const SizedBox(width: 4),
            Text(encrypted ? 'encrypted' : 'not secret',
                style: AnchorTypography.bodySmall.copyWith(fontSize: 11, color: encrypted ? AnchorColors.statusMint : AnchorColors.textMuted)),
          ],
        ),
        const SizedBox(height: 6),
        Text('You see', style: AnchorTypography.bodySmall.copyWith(fontSize: 11, color: AnchorColors.textMuted)),
        Text(row.youSee.isEmpty ? '(empty)' : row.youSee, style: AnchorTypography.bodyMedium),
        const SizedBox(height: 6),
        Text('Server stores', style: AnchorTypography.bodySmall.copyWith(fontSize: 11, color: AnchorColors.textMuted)),
        Text(
          row.serverStores.isEmpty ? '(empty)' : row.serverStores,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontFamily: 'Courier', fontSize: 12, color: Color(0xFFB4372F)),
        ),
      ],
    ),
  );
}
