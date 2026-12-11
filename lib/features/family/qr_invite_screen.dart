import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/services/group_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import 'invite_member_sheet.dart' show kInviteRoles, kRoleHelp;

/// Owner/admin side of a scan-to-join invite: pick a role, show a single-use
/// QR code that expires in 15 minutes, and see when someone joins with it.
/// Joining only gives membership. The admin still grants the group key after
/// comparing safety codes, so a leaked code can't unlock anything.
class QrInviteScreen extends StatefulWidget {
  final VaultGroup group;
  const QrInviteScreen({super.key, required this.group});

  @override
  State<QrInviteScreen> createState() => _QrInviteScreenState();
}

class _QrInviteScreenState extends State<QrInviteScreen> {
  final GroupService _groups = GroupService();
  String _role = 'Member';
  QrInvite? _invite;
  String? _joinedBy;
  String? _error;
  bool _creating = false;
  Timer? _tick;
  Timer? _poll;
  Duration _left = Duration.zero;

  bool get _expired => _invite != null && _joinedBy == null && _left <= Duration.zero;

  @override
  void dispose() {
    _tick?.cancel();
    _poll?.cancel();
    // An unused code shouldn't outlive the screen that showed it.
    final invite = _invite;
    if (invite != null && _joinedBy == null) {
      _groups.cancelQrInvite(invite).catchError((Object e) => debugPrint('QR cancel notice: $e'));
    }
    super.dispose();
  }

  Future<void> _create() async {
    final old = _invite;
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      if (old != null) await _groups.cancelQrInvite(old);
      final invite = await _groups.createQrInvite(widget.group, role: _role);
      if (!mounted) return;
      setState(() {
        _invite = invite;
        _left = invite.expiresAt.difference(DateTime.now().toUtc());
      });
      _tick?.cancel();
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _left = invite.expiresAt.difference(DateTime.now().toUtc()));
        if (_expired) _poll?.cancel();
      });
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _checkJoined(invite));
    } catch (e) {
      debugPrint('QR invite notice: $e');
      if (mounted) setState(() => _error = "Couldn't create the QR code. Check your connection and try again.");
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _checkJoined(QrInvite invite) async {
    try {
      final name = await _groups.qrInviteJoinedBy(invite);
      if (name == null || !mounted) return;
      _poll?.cancel();
      _tick?.cancel();
      setState(() => _joinedBy = name);
      await _groups.load(); // the new member now shows as "Needs access"
    } catch (e) {
      debugPrint('QR poll notice: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(title: Text('Invite with QR Code', style: AnchorTypography.headlineMedium)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (_invite == null) ..._setup() else if (_joinedBy != null) ..._joined() else ..._showing(),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _setup() => [
        Text('Invite someone who is with you', style: AnchorTypography.titleLarge),
        const SizedBox(height: 8),
        Text(
          'They scan the code from Anchor → Family → Join with QR. No email needed. '
          'The code works once and expires in ${GroupService.qrInviteLifetime.inMinutes} minutes.',
          style: AnchorTypography.bodySmall,
        ),
        const SizedBox(height: 20),
        DropdownButtonFormField<String>(
          key: const ValueKey('qr-role'),
          initialValue: _role,
          decoration: InputDecoration(labelText: 'Role in ${widget.group.name}', helperText: kRoleHelp[_role]),
          items: kInviteRoles.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
          onChanged: (v) => setState(() => _role = v!),
        ),
        const SizedBox(height: 24),
        SizedBox(
          height: 50,
          child: ElevatedButton.icon(
            key: const ValueKey('create-qr'),
            onPressed: _creating ? null : _create,
            icon: const Icon(Icons.qr_code_2, color: AnchorColors.onPrimary),
            label: _creating
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                : Text('Create QR Code', style: AnchorTypography.buttonText),
          ),
        ),
        const SizedBox(height: 20),
        _securityNote(),
      ];

  List<Widget> _showing() {
    final invite = _invite!;
    final mm = _left.inMinutes.clamp(0, 99).toString().padLeft(2, '0');
    final ss = (_left.inSeconds % 60).clamp(0, 59).toString().padLeft(2, '0');
    return [
      Text('Join ${invite.groupName} as ${invite.role}', textAlign: TextAlign.center, style: AnchorTypography.titleLarge),
      const SizedBox(height: 16),
      Center(
        child: Opacity(
          opacity: _expired ? 0.15 : 1,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AnchorColors.borderSand),
            ),
            child: QrImageView(
              key: const ValueKey('group-invite-qr'),
              data: invite.payload,
              size: 230,
              backgroundColor: Colors.white,
              eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: AnchorColors.primaryNavy),
              dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: AnchorColors.primaryNavy),
            ),
          ),
        ),
      ),
      const SizedBox(height: 14),
      Text('Or type this code', textAlign: TextAlign.center, style: AnchorTypography.bodySmall),
      const SizedBox(height: 4),
      SelectableText(
        invite.displayCode,
        key: const ValueKey('qr-invite-code'),
        textAlign: TextAlign.center,
        style: AnchorTypography.titleMedium.copyWith(fontFamily: 'Courier', letterSpacing: 1.5),
      ),
      const SizedBox(height: 14),
      if (_expired) ...[
        Text('This code expired.', textAlign: TextAlign.center, style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.alertCoral)),
        const SizedBox(height: 10),
        ElevatedButton.icon(
          onPressed: _creating ? null : _create,
          icon: const Icon(Icons.refresh, color: AnchorColors.onPrimary),
          label: Text('New Code', style: AnchorTypography.buttonText),
        ),
      ] else
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.ceruleanTeal)),
            const SizedBox(width: 10),
            Text('Waiting for a scan · expires in $mm:$ss', style: AnchorTypography.bodySmall),
          ],
        ),
      const SizedBox(height: 24),
      _securityNote(),
    ];
  }

  List<Widget> _joined() => [
        const SizedBox(height: 24),
        const Icon(Icons.check_circle, color: AnchorColors.statusMint, size: 72),
        const SizedBox(height: 12),
        Text('$_joinedBy joined ${widget.group.name}', key: const ValueKey('qr-joined'), textAlign: TextAlign.center, style: AnchorTypography.titleLarge),
        const SizedBox(height: 10),
        Text(
          'They can\'t see anything yet. Open the group, tap Grant Access next to their name, '
          'and check that the safety code matches the one on their phone.',
          textAlign: TextAlign.center,
          style: AnchorTypography.bodySmall,
        ),
        const SizedBox(height: 24),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), child: Text('Done', style: AnchorTypography.buttonText)),
      ];

  Widget _securityNote() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: AnchorColors.ceruleanTint, borderRadius: BorderRadius.circular(12)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.shield_outlined, color: AnchorColors.ceruleanTeal, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Scanning gives membership, not the key. Nothing in the group can be read until you grant access '
                'after comparing safety codes. The server stores only a hash of this code.',
                style: AnchorTypography.bodySmall,
              ),
            ),
          ],
        ),
      );
}
