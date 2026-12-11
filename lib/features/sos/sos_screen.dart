import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/models/emergency_contact.dart';
import '../../core/security/biometric_service.dart';
import '../../core/security/key_hierarchy_manager.dart';
import '../../core/services/current_user.dart';
import '../../core/services/group_service.dart';
import '../../core/services/medical_id_service.dart';
import '../../core/services/sos_service.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import 'sos_launcher.dart';

const Color _sosRed = Color(0xFFD63B3B);

/// The person in trouble's screen. Works from the lock screen: location,
/// a text to emergency contacts, a call to 112 and the Medical ID need no
/// unlock. Alerting the family in Anchor asks for Face ID (or the master
/// password) because the alert is encrypted with each group's key.
class SosScreen extends StatefulWidget {
  final int countdownSeconds;
  const SosScreen({super.key, this.countdownSeconds = 5});

  @override
  State<SosScreen> createState() => _SosScreenState();
}

class _SosScreenState extends State<SosScreen> {
  final SosService _sos = SosService();
  late int _left = widget.countdownSeconds;
  Timer? _timer;
  bool _started = false;
  MedicalId? _medical;
  List<EmergencyContact> _vaultContacts = const [];
  bool _locating = false;
  bool _alerting = false;
  String? _familyStatus;
  List<String> _alertedGroups = const [];
  bool _smsOpened = false;

  @override
  void initState() {
    super.initState();
    _sos.addListener(_rebuild);
    MedicalIdService.instance.load().then((m) {
      if (mounted) setState(() => _medical = m);
    });
    if (_left <= 0) {
      // Not during the first build: starting notifies other widgets.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _go();
      });
    } else {
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return;
        setState(() => _left--);
        if (_left <= 0) {
          t.cancel();
          _go();
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sos.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _cancel() {
    _timer?.cancel();
    SosLauncher.close();
  }

  Future<void> _go() async {
    setState(() {
      _started = true;
      _locating = true;
    });
    await _sos.start();
    if (!mounted) return;
    setState(() => _locating = false);
    if (KeyHierarchyManager().isVaultUnlocked) {
      await _alertFamily();
    } else {
      await _unlockWithFaceId(); // goes on to alert the family if it works
    }
    if (mounted && !_smsOpened && _phones.isNotEmpty) await _textContacts();
  }

  // ------------------------------------------------------------- family

  Future<void> _unlockWithFaceId() async {
    try {
      if (!await BiometricService().isBiometricsEnabled() || !await BiometricService().isBiometricsAvailable()) {
        setState(() => _familyStatus = 'Unlock Anchor to alert your family groups.');
        return;
      }
      final hardware = await KeyHierarchyManager().hasHardwareBoundBiometricKey();
      final ok = hardware || await BiometricService().authenticate(localizedReason: 'Unlock Anchor to alert your family');
      if (ok && await KeyHierarchyManager().unlockWithSavedBiometrics(reason: 'Unlock Anchor to alert your family')) {
        await _alertFamily();
      } else if (mounted) {
        setState(() => _familyStatus = 'Not unlocked. Your family has not been alerted in Anchor yet.');
      }
    } catch (e) {
      debugPrint('SOS unlock notice: $e');
      if (mounted) setState(() => _familyStatus = 'Unlock Anchor to alert your family groups.');
    }
  }

  Future<void> _unlockWithPassword() async {
    final ctrl = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Master Password'),
        content: TextField(controller: ctrl, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: 'Master Password')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Unlock')),
        ],
      ),
    );
    if (password == null || password.isEmpty) return;
    if (await KeyHierarchyManager().unlockVault(password)) {
      await _alertFamily();
      if (mounted && !_smsOpened && _phones.isNotEmpty) await _textContacts();
    } else if (mounted) {
      setState(() => _familyStatus = 'That master password is incorrect.');
    }
  }

  Future<void> _alertFamily() async {
    if (_alerting) return;
    setState(() {
      _alerting = true;
      _familyStatus = 'Alerting your family…';
    });
    try {
      try {
        _vaultContacts = await VaultRepository().fetchEmergencyContacts();
      } catch (e) {
        debugPrint('SOS contacts notice: $e');
      }
      final groups = await _sos.alertFamily();
      if (!mounted) return;
      setState(() {
        _alertedGroups = groups;
        _familyStatus = groups.isEmpty
            ? 'You are not in any family group with access yet, so no one in Anchor was alerted.'
            : 'Alerted ${groups.join(', ')}. They see your live location while this screen is open.';
      });
    } catch (e) {
      debugPrint('SOS alert notice: $e');
      if (mounted) setState(() => _familyStatus = "Couldn't reach Anchor. Text or call instead.");
    } finally {
      if (mounted) setState(() => _alerting = false);
    }
  }

  // ------------------------------------------------------ text, call, share

  List<String> get _phones => SosService.contactPhones(_medical, _vaultContacts);

  String get _message => SosService.messageText(
        name: _medical?.fullName.isNotEmpty == true ? _medical!.fullName : CurrentUser.displayName,
        location: _sos.lastLocation,
        medical: _medical,
      );

  Future<void> _textContacts() async {
    _smsOpened = true;
    final phones = _phones;
    if (phones.isEmpty) return _share();
    try {
      await SosService.open(SosService.smsUri(phones, _message));
    } catch (e) {
      debugPrint('SOS SMS notice: $e');
      await _share();
    }
  }

  Future<void> _share() async {
    try {
      await Share.share(_message, subject: 'SOS');
    } catch (e) {
      debugPrint('SOS share notice: $e');
    }
  }

  Future<void> _call(String phone) async {
    try {
      await SosService.open(SosService.callUri(phone));
    } catch (e) {
      debugPrint('SOS call notice: $e');
    }
  }

  Future<void> _imSafe() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('End SOS?'),
        content: Text(_alertedGroups.isEmpty
            ? 'Location sharing stops.'
            : 'Your family is told you are safe, and location sharing stops.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep SOS On')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text("I'm Safe")),
        ],
      ),
    );
    if (sure != true) return;
    await _sos.resolve();
    SosLauncher.close();
  }

  // ------------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: _started ? AnchorColors.bgWarmCream : _sosRed,
        body: SafeArea(child: _started ? _active() : _countdown()),
      ),
    );
  }

  Widget _countdown() => Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          children: [
            const Spacer(),
            const Icon(Icons.sos, color: Colors.white, size: 64),
            const SizedBox(height: 16),
            Text('Sending SOS in', style: AnchorTypography.titleLarge.copyWith(color: Colors.white)),
            Text('$_left', key: const ValueKey('sos-countdown'), style: const TextStyle(color: Colors.white, fontSize: 120, fontWeight: FontWeight.w800)),
            Text('Your location goes to your family in Anchor and to your emergency contacts.',
                textAlign: TextAlign.center, style: AnchorTypography.bodyMedium.copyWith(color: Colors.white)),
            const Spacer(),
            SizedBox(
              width: double.infinity,
              height: 56,
              child: ElevatedButton(
                key: const ValueKey('sos-cancel'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.white, foregroundColor: _sosRed),
                onPressed: _cancel,
                child: Text('Cancel', style: AnchorTypography.buttonText.copyWith(color: _sosRed)),
              ),
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: () {
                _timer?.cancel();
                _go();
              },
              child: Text('Send Now', style: AnchorTypography.bodyMedium.copyWith(color: Colors.white, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      );

  Widget _active() {
    final loc = _sos.lastLocation;
    final unlocked = KeyHierarchyManager().isVaultUnlocked;
    final phones = _phones;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: _sosRed, borderRadius: BorderRadius.circular(16)),
          child: Row(
            children: [
              const Icon(Icons.sos, color: Colors.white, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('SOS is on', key: const ValueKey('sos-active'), style: AnchorTypography.titleLarge.copyWith(color: Colors.white)),
                    Text('Keep this screen open to keep sharing your live location.',
                        style: AnchorTypography.bodySmall.copyWith(color: Colors.white)),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _status(
          icon: loc != null ? Icons.my_location : (_locating ? Icons.location_searching : Icons.location_disabled),
          ok: loc != null,
          title: loc != null ? 'Location found (±${loc.accuracy.round()} m)' : (_locating ? 'Finding your location…' : 'Location unavailable'),
          subtitle: loc != null
              ? '${loc.lat.toStringAsFixed(5)}, ${loc.lng.toStringAsFixed(5)}'
              : (_locating ? null : 'Turn on Location Services for Anchor in Settings.'),
        ),
        _status(
          icon: Icons.groups_2_outlined,
          ok: _alertedGroups.isNotEmpty,
          title: 'Family in Anchor',
          subtitle: _familyStatus ?? (unlocked ? 'Alerting…' : 'Waiting for Face ID…'),
          action: !unlocked && !_alerting
              ? Wrap(spacing: 8, children: [
                  OutlinedButton.icon(
                    key: const ValueKey('sos-faceid'),
                    onPressed: _unlockWithFaceId,
                    icon: const Icon(Icons.face, size: 18),
                    label: const Text('Face ID'),
                  ),
                  OutlinedButton(onPressed: _unlockWithPassword, child: const Text('Master Password')),
                ])
              : null,
        ),
        const SizedBox(height: 8),
        _bigButton(
          key: const ValueKey('sos-text'),
          icon: Icons.sms_outlined,
          label: phones.isEmpty ? 'Send My Location' : 'Text Emergency Contacts (${phones.length})',
          color: AnchorColors.primaryNavy,
          onTap: _textContacts,
        ),
        _bigButton(
          key: const ValueKey('sos-call'),
          icon: Icons.call,
          label: 'Call ${SosService.emergencyNumber} (Emergency)',
          color: _sosRed,
          onTap: () => _call(SosService.emergencyNumber),
        ),
        _bigButton(
          icon: Icons.ios_share,
          label: 'Share Location (WhatsApp, etc.)',
          color: AnchorColors.ceruleanTeal,
          onTap: _share,
        ),
        if (phones.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('Tip: add emergency contacts to your Medical ID so this can text them directly.',
                style: AnchorTypography.bodySmall),
          ),
        if (_medical != null && !_medical!.isEmpty) ...[
          const SizedBox(height: 8),
          Text('For people helping you', style: AnchorTypography.titleMedium),
          const SizedBox(height: 4),
          Text('Show them this. Any phone camera reads your Medical ID.', style: AnchorTypography.bodySmall),
          const SizedBox(height: 10),
          Center(
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
              child: QrImageView(data: _medical!.toQrText(), size: 170, backgroundColor: Colors.white),
            ),
          ),
          if (_medical!.bloodGroup.isNotEmpty || _medical!.allergies.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              [
                if (_medical!.bloodGroup.isNotEmpty) 'Blood group ${_medical!.bloodGroup}',
                if (_medical!.allergies.isNotEmpty) 'Allergies: ${_medical!.allergies}',
              ].join(' · '),
              textAlign: TextAlign.center,
              style: AnchorTypography.bodyMedium.copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ],
        const SizedBox(height: 20),
        SizedBox(
          height: 56,
          child: ElevatedButton.icon(
            key: const ValueKey('sos-safe'),
            style: ElevatedButton.styleFrom(backgroundColor: AnchorColors.statusMint, foregroundColor: Colors.white),
            onPressed: _imSafe,
            icon: const Icon(Icons.health_and_safety_outlined, color: Colors.white),
            label: Text("I'm Safe. End SOS", style: AnchorTypography.buttonText),
          ),
        ),
        const SizedBox(height: 12),
        if (GroupService().groups.isEmpty && unlocked)
          Text('Create or join a family group so your family gets SOS alerts in Anchor.', style: AnchorTypography.bodySmall),
      ],
    );
  }

  Widget _status({required IconData icon, required bool ok, required String title, String? subtitle, Widget? action}) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AnchorColors.cardCreamElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: ok ? AnchorColors.statusMint : AnchorColors.borderSand),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(ok ? Icons.check_circle : icon, color: ok ? AnchorColors.statusMint : AnchorColors.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AnchorTypography.titleSmall),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle, style: AnchorTypography.bodySmall),
                  ],
                  if (action != null) ...[const SizedBox(height: 8), action],
                ],
              ),
            ),
          ],
        ),
      );

  Widget _bigButton({Key? key, required IconData icon, required String label, required Color color, required VoidCallback onTap}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: SizedBox(
          height: 54,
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
