import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/services/medical_id_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import 'medical_id_edit_screen.dart';

const Color _medicalRed = Color(0xFFD63B3B);

/// Shows the Medical ID. Reachable from the lock screen without unlocking
/// ([fromLockScreen] hides editing).
class MedicalIdScreen extends StatefulWidget {
  final bool fromLockScreen;
  const MedicalIdScreen({super.key, this.fromLockScreen = false});

  @override
  State<MedicalIdScreen> createState() => _MedicalIdScreenState();
}

class _MedicalIdScreenState extends State<MedicalIdScreen> {
  MedicalId? _id;
  bool _loading = true;
  final _wallpaperKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final id = await MedicalIdService.instance.load();
    if (mounted) {
      setState(() {
        _id = id;
        _loading = false;
      });
    }
  }

  Future<void> _edit() async {
    final saved = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => MedicalIdEditScreen(initial: _id)));
    if (saved == true) _load();
  }

  /// Renders the lock-screen layout to a PNG and opens the share sheet,
  /// where "Save Image" puts it in Photos to set as the wallpaper.
  Future<void> _exportWallpaper() async {
    try {
      final boundary = _wallpaperKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1290 / boundary.size.width);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      final file = File('${(await getTemporaryDirectory()).path}/anchor-medical-id-lockscreen.png');
      await file.writeAsBytes(png, flush: true);
      await Share.shareXFiles([XFile(file.path, mimeType: 'image/png')], subject: 'Medical ID lock screen');
    } catch (e) {
      debugPrint('Medical ID export notice: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't create the image."), backgroundColor: AnchorColors.alertCoral),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = _id;
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Medical ID', style: AnchorTypography.headlineLarge.copyWith(color: _medicalRed)),
        actions: [
          if (!widget.fromLockScreen && id != null)
            TextButton(onPressed: _edit, child: Text('Edit', style: AnchorTypography.labelLarge.copyWith(color: AnchorColors.primaryNavy))),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _medicalRed))
          : id == null || id.isEmpty
              ? _empty()
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    MedicalIdCard(id: id),
                    const SizedBox(height: 16),
                    for (final c in id.contacts.where((c) => c.phone.isNotEmpty))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(backgroundColor: _medicalRed, foregroundColor: Colors.white),
                          onPressed: () => launchUrl(Uri(scheme: 'tel', path: c.phone.replaceAll(RegExp(r'[^0-9+]'), ''))),
                          icon: const Icon(Icons.call, color: Colors.white),
                          label: Text('Call ${c.name}', style: AnchorTypography.buttonText),
                        ),
                      ),
                    const SizedBox(height: 16),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                        child: QrImageView(
                          key: const ValueKey('medical-id-qr'),
                          data: id.toQrText(),
                          size: 200,
                          backgroundColor: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text('Any phone camera can read this. No app needed.',
                        textAlign: TextAlign.center, style: AnchorTypography.bodySmall),
                    if (!widget.fromLockScreen) ...[
                      const SizedBox(height: 24),
                      Text('Put it on your iPhone lock screen', style: AnchorTypography.titleMedium),
                      const SizedBox(height: 6),
                      Text(
                        'Apps can\'t place content on the lock screen, but a wallpaper can. Save this image, then in Photos tap Share → Use as Wallpaper.',
                        style: AnchorTypography.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      Center(
                        child: SizedBox(
                          width: 180,
                          child: AspectRatio(
                            aspectRatio: 1290 / 2796,
                            child: RepaintBoundary(key: _wallpaperKey, child: _LockScreenWallpaper(id: id)),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _exportWallpaper,
                        icon: const Icon(Icons.wallpaper, color: AnchorColors.primaryNavy),
                        label: Text('Save Lock-Screen Image', style: AnchorTypography.bodyMedium.copyWith(fontWeight: FontWeight.w600)),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      'Stored only on this phone and deliberately readable without your master password, so it can help in an emergency. '
                      'Don\'t put anything here you wouldn\'t want a stranger to read.',
                      style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textMuted),
                    ),
                  ],
                ),
    );
  }

  Widget _empty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.medical_information_outlined, size: 56, color: _medicalRed),
            const SizedBox(height: 12),
            Text(widget.fromLockScreen ? 'No Medical ID on this phone' : 'Set up your Medical ID',
                style: AnchorTypography.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Blood group, allergies, medications and who to call. Readable from the lock screen in an emergency.',
              textAlign: TextAlign.center,
              style: AnchorTypography.bodySmall,
            ),
            if (!widget.fromLockScreen) ...[
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _medicalRed, foregroundColor: Colors.white),
                onPressed: _edit,
                child: Text('Create Medical ID', style: AnchorTypography.buttonText),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The red card with the key facts.
class MedicalIdCard extends StatelessWidget {
  final MedicalId id;
  final bool compact;
  const MedicalIdCard({super.key, required this.id, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final scale = compact ? 0.62 : 1.0;
    Widget row(String label, String value) => value.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: EdgeInsets.only(top: 8 * scale),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label.toUpperCase(),
                    style: TextStyle(fontSize: 10 * scale, fontWeight: FontWeight.w700, color: _medicalRed, letterSpacing: 0.8)),
                Text(value, style: TextStyle(fontSize: 15 * scale, color: const Color(0xFF1B1B1B), height: 1.25)),
              ],
            ),
          );
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(16 * scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16 * scale),
        border: Border.all(color: _medicalRed, width: 2 * scale),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.emergency, color: _medicalRed, size: 22 * scale),
              SizedBox(width: 8 * scale),
              Text('MEDICAL ID', style: TextStyle(fontSize: 14 * scale, fontWeight: FontWeight.w800, color: _medicalRed, letterSpacing: 1.5)),
              const Spacer(),
              if (id.bloodGroup.isNotEmpty)
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 4 * scale),
                  decoration: BoxDecoration(color: _medicalRed, borderRadius: BorderRadius.circular(8 * scale)),
                  child: Text(id.bloodGroup,
                      key: const ValueKey('medical-blood-group'),
                      style: TextStyle(fontSize: 16 * scale, color: Colors.white, fontWeight: FontWeight.w800)),
                ),
            ],
          ),
          if (id.fullName.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: 10 * scale),
              child: Text(id.fullName, style: TextStyle(fontSize: 20 * scale, fontWeight: FontWeight.w700, color: const Color(0xFF1B1B1B))),
            ),
          row('Date of birth', id.dateOfBirth),
          row('Allergies', id.allergies),
          row('Medical conditions', id.conditions),
          row('Medications', id.medications),
          row('Organ donor', id.organDonor ? 'Yes' : ''),
          row('Notes', id.notes),
          for (final c in id.contacts)
            row('Emergency contact${c.relation.isEmpty ? '' : ' • ${c.relation}'}', '${c.name}  ${c.phone}'),
        ],
      ),
    );
  }
}

/// A portrait wallpaper with space at the top for the iOS clock.
class _LockScreenWallpaper extends StatelessWidget {
  final MedicalId id;
  const _LockScreenWallpaper({required this.id});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(colors: [AnchorColors.logoSlate, AnchorColors.cardWhite], begin: Alignment.topCenter, end: Alignment.bottomCenter),
        ),
        padding: EdgeInsets.fromLTRB(box.maxWidth * 0.07, box.maxHeight * 0.36, box.maxWidth * 0.07, box.maxHeight * 0.05),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.topCenter,
          child: SizedBox(width: 300, child: MedicalIdCard(id: id)),
        ),
      ),
    );
  }
}
