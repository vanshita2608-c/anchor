import 'package:flutter/material.dart';

import '../../core/services/sos_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../family/activity_feed_screen.dart' show ActivityTile;

const Color _sosRed = Color(0xFFD63B3B);

/// A family member's SOS, as the rest of the family sees it. Live: location
/// updates and "I'm safe" arrive while it's open.
class SosAlertScreen extends StatelessWidget {
  final String alertKey;
  const SosAlertScreen({super.key, required this.alertKey});

  @override
  Widget build(BuildContext context) {
    final sos = SosService();
    return ListenableBuilder(
      listenable: sos,
      builder: (context, _) {
        final alert = sos.alertByKey(alertKey);
        if (alert == null) {
          return Scaffold(appBar: AppBar(), body: const Center(child: Text('This alert is no longer available.')));
        }
        final safe = alert.isResolved;
        final loc = alert.location;
        final medical = alert.medical;
        final color = safe ? AnchorColors.statusMint : _sosRed;
        return Scaffold(
          backgroundColor: AnchorColors.bgWarmCream,
          appBar: AppBar(title: Text(safe ? 'SOS Ended' : 'SOS Alert', style: AnchorTypography.headlineMedium)),
          body: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(16)),
                child: Row(
                  children: [
                    Icon(safe ? Icons.health_and_safety : Icons.sos, color: Colors.white, size: 40),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(safe ? '${alert.senderName} is safe' : '${alert.senderName} needs help',
                              key: const ValueKey('sos-alert-title'), style: AnchorTypography.titleLarge.copyWith(color: Colors.white)),
                          const SizedBox(height: 2),
                          Text(
                            safe
                                ? 'They ended their SOS ${ActivityTile.when(alert.resolvedAt!)}.'
                                : 'SOS started ${ActivityTile.when(alert.startedAt)} · ${alert.groupName}',
                            style: AnchorTypography.bodySmall.copyWith(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _card(
                icon: Icons.location_on_outlined,
                title: loc == null ? 'Location not shared yet' : (safe ? 'Last known location' : 'Live location'),
                lines: [
                  if (loc != null) '${loc.lat.toStringAsFixed(5)}, ${loc.lng.toStringAsFixed(5)}  (±${loc.accuracy.round()} m)',
                  if (loc != null) 'Updated ${ActivityTile.when(loc.at)}',
                  if (loc == null) 'Their phone may still be finding a GPS fix.',
                ],
              ),
              if (loc != null)
                _button(
                  key: const ValueKey('sos-open-maps'),
                  icon: Icons.map_outlined,
                  label: 'Open in Maps',
                  color: AnchorColors.primaryNavy,
                  onTap: () => SosService.open(Uri.parse(loc.mapsUrl)),
                ),
              if (alert.phone != null && alert.phone!.isNotEmpty)
                _button(
                  icon: Icons.call,
                  label: 'Call ${alert.senderName.split(' ').first}',
                  color: AnchorColors.statusMint,
                  onTap: () => SosService.open(SosService.callUri(alert.phone!)),
                ),
              if (!safe)
                _button(
                  icon: Icons.local_hospital_outlined,
                  label: 'Call ${SosService.emergencyNumber} (Emergency)',
                  color: _sosRed,
                  onTap: () => SosService.open(SosService.callUri(SosService.emergencyNumber)),
                ),
              if (medical != null && !medical.isEmpty)
                _card(
                  icon: Icons.medical_information_outlined,
                  title: 'Medical ID',
                  lines: [
                    if (medical.fullName.isNotEmpty) 'Name: ${medical.fullName}',
                    if (medical.dateOfBirth.isNotEmpty) 'Date of birth: ${medical.dateOfBirth}',
                    if (medical.bloodGroup.isNotEmpty) 'Blood group: ${medical.bloodGroup}',
                    if (medical.allergies.isNotEmpty) 'Allergies: ${medical.allergies}',
                    if (medical.conditions.isNotEmpty) 'Conditions: ${medical.conditions}',
                    if (medical.medications.isNotEmpty) 'Medications: ${medical.medications}',
                    if (medical.notes.isNotEmpty) 'Notes: ${medical.notes}',
                  ],
                ),
              const SizedBox(height: 8),
              Text(
                'This alert was end-to-end encrypted with your group\'s key. The server never saw the location or medical details.',
                style: AnchorTypography.bodySmall,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _card({required IconData icon, required String title, required List<String> lines}) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AnchorColors.cardCreamElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AnchorColors.borderSand),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: AnchorColors.primaryNavy),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AnchorTypography.titleSmall),
                  for (final l in lines) ...[const SizedBox(height: 3), Text(l, style: AnchorTypography.bodyMedium)],
                ],
              ),
            ),
          ],
        ),
      );

  Widget _button({Key? key, required IconData icon, required String label, required Color color, required VoidCallback onTap}) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: SizedBox(
          height: 52,
          child: ElevatedButton.icon(
            key: key,
            style: ElevatedButton.styleFrom(backgroundColor: color, foregroundColor: AnchorColors.on(color)),
            onPressed: onTap,
            icon: Icon(icon, color: AnchorColors.on(color)),
            label: Text(label, style: AnchorTypography.buttonText),
          ),
        ),
      );
}
