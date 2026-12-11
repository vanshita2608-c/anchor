import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/services/group_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// Joins a group by scanning an admin's QR invite, or typing its code.
/// Afterwards it shows this device's safety code for the admin to compare.
class JoinGroupScreen extends StatefulWidget {
  /// False skips the camera (tests, devices without one).
  final bool useCamera;
  const JoinGroupScreen({super.key, this.useCamera = true});

  @override
  State<JoinGroupScreen> createState() => _JoinGroupScreenState();
}

class _JoinGroupScreenState extends State<JoinGroupScreen> {
  final GroupService _groups = GroupService();
  final TextEditingController _codeCtrl = TextEditingController();
  MobileScannerController? _scanner;
  bool _joining = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.useCamera) {
      _scanner = MobileScannerController(formats: const [BarcodeFormat.qrCode], detectionSpeed: DetectionSpeed.noDuplicates);
    }
  }

  @override
  void dispose() {
    _scanner?.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_joining) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.toUpperCase().startsWith(QrInvite.prefix)) {
        _join(value);
        return;
      }
    }
  }

  Future<void> _join(String raw) async {
    if (_joining) return;
    if (QrInvite.parse(raw) == null) {
      setState(() => _error = "That isn't an Anchor invitation code. It has 20 letters and digits.");
      return;
    }
    setState(() {
      _joining = true;
      _error = null;
    });
    await _scanner?.stop();
    try {
      final groupName = await _groups.joinWithQrCode(raw);
      final safetyCode = await _groups.mySafetyCode();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: AnchorColors.cardCreamElevated,
          title: Text('You joined $groupName', key: const ValueKey('joined-dialog'), style: AnchorTypography.headlineMedium),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Its items unlock once the admin grants you access. Show them this safety code. '
                'It must match what their phone shows next to your name.',
                style: AnchorTypography.bodySmall,
              ),
              const SizedBox(height: 16),
              Center(
                child: SelectableText(safetyCode,
                    textAlign: TextAlign.center,
                    style: AnchorTypography.titleLarge.copyWith(fontFamily: 'Courier', letterSpacing: 2)),
              ),
            ],
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } on ArgumentError catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message.toString());
      await _scanner?.start();
    } catch (e) {
      debugPrint('Join notice: $e');
      if (!mounted) return;
      setState(() => _error = "Couldn't join. Check your connection and try again.");
      await _scanner?.start();
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(title: Text('Join with QR Code', style: AnchorTypography.headlineMedium)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text('Scan the code on the admin\'s phone', style: AnchorTypography.titleMedium),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AspectRatio(
                aspectRatio: 1,
                child: _scanner == null
                    ? _cameraUnavailable()
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          MobileScanner(
                            controller: _scanner,
                            onDetect: _onDetect,
                            errorBuilder: (context, error) => _cameraUnavailable(),
                          ),
                          IgnorePointer(
                            child: Center(
                              child: Container(
                                width: 200,
                                height: 200,
                                decoration: BoxDecoration(
                                  border: Border.all(color: Colors.white, width: 3),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                            ),
                          ),
                          if (_joining) const Center(child: CircularProgressIndicator(color: Colors.white)),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 20),
            Text('Or type the code', style: AnchorTypography.titleSmall),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('join-code-field'),
              controller: _codeCtrl,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(hintText: 'XXXX-XXXX-XXXX-XXXX-XXXX'),
              onSubmitted: _join,
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
            ],
            const SizedBox(height: 16),
            SizedBox(
              height: 50,
              child: ElevatedButton(
                key: const ValueKey('join-button'),
                onPressed: _joining ? null : () => _join(_codeCtrl.text),
                child: _joining
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                    : Text('Join Group', style: AnchorTypography.buttonText),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Joining doesn\'t unlock anything by itself. The admin grants you the group\'s key after you both check your safety code.',
              style: AnchorTypography.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _cameraUnavailable() => Container(
        color: AnchorColors.primaryNavy,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.no_photography_outlined, color: Colors.white70, size: 40),
            const SizedBox(height: 10),
            Text('Camera unavailable. Type the code below instead.',
                textAlign: TextAlign.center, style: AnchorTypography.bodySmall.copyWith(color: Colors.white70)),
          ],
        ),
      );
}
