import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/security/biometric_service.dart';
import '../../core/security/key_hierarchy_manager.dart';
import '../../core/security/shamir.dart';
import '../../core/services/current_user.dart';
import '../../core/services/vault_repository.dart';
import '../../core/services/google_auth_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../../shared/widgets/anchor_logo_header.dart';
import '../medical_id/medical_id_screen.dart';
import '../../shared/widgets/anchor_nav_shell.dart';
import '../../shared/widgets/recovery_key_dialog.dart';
import '../onboarding/welcome_screen.dart';
import 'auth_screen.dart';
import '../sos/sos_launcher.dart';
import '../sos/sos_widgets.dart';

class MasterPasswordScreen extends StatefulWidget {
  final String? vaultName;

  const MasterPasswordScreen({
    Key? key,
    this.vaultName,
  }) : super(key: key);

  @override
  State<MasterPasswordScreen> createState() => _MasterPasswordScreenState();
}

class _MasterPasswordScreenState extends State<MasterPasswordScreen> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

  bool _isFirstTime = true;
  bool _isLoading = true;
  bool _loadFailed = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    SosLauncher.markReady();
    _checkVaultState();
  }

  void _checkVaultState() async {
    final bool exists;
    try {
      exists = await KeyHierarchyManager().hasExistingVault();
    } catch (e) {
      debugPrint('Vault state check notice: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadFailed = true;
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _isFirstTime = !exists;
        _isLoading = false;
      });
      if (exists) {
        _attemptBiometricUnlock();
      }
    }
  }

  Future<void> _attemptBiometricUnlock() async {
    // After auto-lock this screen is built while the app is in the background,
    // where Face ID can't be shown. Wait until the user comes back.
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      });
      await resumed.future;
      listener.dispose();
      if (!mounted) return;
    }
    // SOS asks for Face ID itself; two prompts at once would clash.
    if (SosLauncher.busy) return;
    final enabled = await BiometricService().isBiometricsEnabled();
    if (!enabled) return;

    final available = await BiometricService().isBiometricsAvailable();
    if (!available) return;

    // With a Secure Enclave key, the hardware itself shows Face ID while
    // decrypting; asking first as well would prompt twice.
    final hardware = await KeyHierarchyManager().hasHardwareBoundBiometricKey();
    final authenticated = hardware ||
        await BiometricService().authenticate(
          localizedReason: 'Unlock Anchor Vault using biometrics',
        );

    if (authenticated) {
      final success = await KeyHierarchyManager().unlockWithSavedBiometrics(reason: 'Unlock your Anchor vault');
      if (success) VaultRepository().logEvent('VAULT_UNLOCKED_BIOMETRIC');
      if (success && mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => const AnchorNavShell(),
          ),
        );
      }
    }
  }

  void _handleSubmit() async {
    final pwd = _passwordController.text;

    if (pwd.isEmpty) {
      setState(() => _errorMessage = 'Please enter a Master Password.');
      return;
    }

    if (_isFirstTime) {
      final confirm = _confirmController.text;
      if (pwd.length < 8) {
        setState(() => _errorMessage = 'Master Password should be at least 8 characters.');
        return;
      }
      if (pwd != confirm) {
        setState(() => _errorMessage = 'Passwords do not match.');
        return;
      }
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      if (_isFirstTime) {
        final recoveryKey = await KeyHierarchyManager().setupNewVault(pwd);
        if (!mounted) return;
        setState(() => _isLoading = false);

        if (recoveryKey != null) {
          await showRecoveryKeyDialog(context, recoveryKey);
        }
      } else {
        final success = await KeyHierarchyManager().unlockVault(pwd);
        if (!success) {
          if (mounted) {
            setState(() {
              _isLoading = false;
              _errorMessage = 'Incorrect Master Password. Please try again.';
            });
          }
          return;
        }
        VaultRepository().logEvent('VAULT_UNLOCKED');
      }

      if (!mounted) return;

      if (_isFirstTime) {
        final userName = CurrentUser.displayName;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => WelcomeScreen(userName: userName),
          ),
        );
      } else {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => const AnchorNavShell(),
          ),
        );
      }
    } on VaultAlreadyExistsException {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isFirstTime = false;
          _errorMessage = 'This account already has a vault. Enter your existing Master Password to unlock it.';
        });
      }
    } catch (e) {
      debugPrint('Master Password error: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'Error processing Master Password. Please try again.';
        });
      }
    }
  }

  /// Forgotten master password: the recovery key unwraps the vault key and a new password is set.
  Future<void> _showRecoverySheet() async {
    final keyCtrl = TextEditingController();
    final pwdCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    final sharesCtrl = TextEditingController();
    String? error;
    bool working = false;
    bool useShares = false;

    final recovered = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AnchorColors.cardCreamElevated,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Future<void> submit() async {
            final pwd = pwdCtrl.text;
            var recoveryKey = keyCtrl.text;
            if (useShares) {
              try {
                recoveryKey = Shamir.bytesToRecoveryKey(Shamir.combine(Shamir.decodeAll(sharesCtrl.text)));
              } on ShareException catch (e) {
                setSheet(() => error = e.message);
                return;
              }
            } else if (keyCtrl.text.trim().isEmpty) {
              setSheet(() => error = 'Enter your recovery key.');
              return;
            }
            if (pwd.length < 8) {
              setSheet(() => error = 'The new master password must be at least 8 characters.');
              return;
            }
            if (pwd != confirmCtrl.text) {
              setSheet(() => error = 'Passwords do not match.');
              return;
            }
            setSheet(() {
              working = true;
              error = null;
            });
            try {
              final ok = await KeyHierarchyManager().recoverWithKey(recoveryKey, pwd);
              if (ok) {
                if (ctx.mounted) Navigator.pop(ctx, true);
                return;
              }
              setSheet(() {
                working = false;
                error = useShares
                    ? "Those shares rebuild a key that doesn't match this account (maybe an older split)."
                    : "That recovery key doesn't match this account.";
              });
            } catch (e) {
              debugPrint('Recovery notice: $e');
              setSheet(() {
                working = false;
                error = "Couldn't reach Anchor servers. Check your connection and try again.";
              });
            }
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(24, 24, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Recover Your Vault', style: AnchorTypography.headlineMedium),
                  const SizedBox(height: 6),
                  Text(
                    'Enter the recovery key you saved when you created your vault, then choose a new master password.',
                    style: AnchorTypography.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, label: Text('Recovery key')),
                      ButtonSegment(value: true, label: Text('Family shares')),
                    ],
                    selected: {useShares},
                    onSelectionChanged: (v) => setSheet(() {
                      useShares = v.first;
                      error = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  if (useShares)
                    TextField(
                      key: const ValueKey('recovery-shares-field'),
                      controller: sharesCtrl,
                      minLines: 3,
                      maxLines: 6,
                      autocorrect: false,
                      style: AnchorTypography.bodySmall.copyWith(fontFamily: 'Courier'),
                      decoration: const InputDecoration(
                        labelText: 'Paste the shares your family sent',
                        hintText: 'ANCHOR-SHARE-...\nANCHOR-SHARE-...',
                        alignLabelWithHint: true,
                      ),
                    )
                  else
                    TextField(
                      key: const ValueKey('recovery-key-field'),
                      controller: keyCtrl,
                      textCapitalization: TextCapitalization.characters,
                      autocorrect: false,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(labelText: 'Recovery Key', prefixIcon: Icon(Icons.vpn_key_outlined)),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: pwdCtrl,
                    obscureText: true,
                    style: AnchorTypography.bodyLarge,
                    decoration: const InputDecoration(labelText: 'New Master Password', prefixIcon: Icon(Icons.lock_outline)),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: confirmCtrl,
                    obscureText: true,
                    style: AnchorTypography.bodyLarge,
                    decoration: const InputDecoration(labelText: 'Confirm New Password', prefixIcon: Icon(Icons.lock_reset_outlined)),
                  ),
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
                          : Text('Recover & Unlock', style: AnchorTypography.buttonText),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (recovered == true) VaultRepository().logEvent('VAULT_RECOVERED');
    if (recovered == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vault recovered. Your new master password is set.'), backgroundColor: AnchorColors.creamBox),
      );
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const AnchorNavShell()));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        backgroundColor: AnchorColors.bgWarmCream,
        body: Center(
          child: CircularProgressIndicator(color: AnchorColors.primaryNavy),
        ),
      );
    }

    if (_loadFailed) {
      return Scaffold(
        backgroundColor: AnchorColors.bgWarmCream,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.cloud_off_outlined, size: 54, color: AnchorColors.textMuted),
                  const SizedBox(height: 12),
                  Text("Couldn't reach Anchor servers", style: AnchorTypography.titleMedium),
                  const SizedBox(height: 6),
                  Text(
                    'Check your internet connection and try again.',
                    textAlign: TextAlign.center,
                    style: AnchorTypography.bodySmall,
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton(
                    onPressed: () {
                      setState(() {
                        _loadFailed = false;
                        _isLoading = true;
                      });
                      _checkVaultState();
                    },
                    child: Text('Retry', style: AnchorTypography.buttonText),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const AnchorLogoHeader(size: 85.0),
                const SizedBox(height: 28),

                Text(
                  _isFirstTime ? 'Set Master Password' : 'Unlock Family Vault',
                  style: AnchorTypography.displayMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  _isFirstTime
                      ? 'Google Sign-In verifies your identity. Your Anchor Master Password protects the encrypted contents of your ${widget.vaultName ?? CurrentUser.defaultVaultName} vault.'
                      : 'Enter your Master Password to decrypt your zero-knowledge family vault.',
                  textAlign: TextAlign.center,
                  style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.textSecondary),
                ),
                const SizedBox(height: 28),

                // Password Field
                TextField(
                  controller: _passwordController,
                  obscureText: true,
                  style: AnchorTypography.bodyLarge,
                  decoration: InputDecoration(
                    labelText: _isFirstTime ? 'Set Master Password' : 'Master Password',
                    prefixIcon: const Icon(Icons.lock_outline, color: AnchorColors.primaryNavy),
                  ),
                ),

                if (_isFirstTime) ...[
                  const SizedBox(height: 14),
                  TextField(
                    controller: _confirmController,
                    obscureText: true,
                    style: AnchorTypography.bodyLarge,
                    decoration: const InputDecoration(
                      labelText: 'Confirm Master Password',
                      prefixIcon: Icon(Icons.lock_reset_outlined, color: AnchorColors.primaryNavy),
                    ),
                  ),
                ],

                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorMessage!,
                    style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral),
                  ),
                ],

                const SizedBox(height: 24),

                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _handleSubmit,
                    child: Text(
                      _isFirstTime ? 'Encrypt Vault & Continue' : 'Unlock Vault',
                      style: AnchorTypography.buttonText,
                    ),
                  ),
                ),

                if (!_isFirstTime) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AnchorColors.primaryNavy, width: 1.5),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _attemptBiometricUnlock,
                      icon: const Icon(Icons.fingerprint, color: AnchorColors.primaryNavy),
                      label: Text(
                        'Unlock with Face ID / Fingerprint',
                        style: AnchorTypography.buttonText.copyWith(color: AnchorColors.primaryNavy),
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 16),

                if (!_isFirstTime)
                  TextButton(
                    onPressed: _showRecoverySheet,
                    child: Text(
                      'Forgot master password? Use recovery key',
                      style: AnchorTypography.bodyMedium.copyWith(
                        color: AnchorColors.ceruleanTeal,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),

                const SizedBox(height: 16),

                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.shield_outlined, size: 16, color: AnchorColors.statusMint),
                    const SizedBox(width: 6),
                    Text(
                      'AES-256-GCM Zero-Knowledge Encryption',
                      style: AnchorTypography.bodySmall.copyWith(
                        color: AnchorColors.statusMint,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 20),

                if (!_isFirstTime) ...[
                  const HoldToSosButton(compact: true),
                  const SizedBox(height: 8),
                ],
                if (!_isFirstTime)
                  TextButton.icon(
                    key: const ValueKey('lock-medical-id'),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const MedicalIdScreen(fromLockScreen: true)),
                    ),
                    icon: const Icon(Icons.emergency, size: 18, color: Color(0xFFD63B3B)),
                    label: Text(
                      'Emergency Medical ID',
                      style: AnchorTypography.bodyMedium.copyWith(color: const Color(0xFFD63B3B), fontWeight: FontWeight.w600),
                    ),
                  ),

                TextButton.icon(
                  onPressed: () async {
                    await GoogleAuthService().signOut();
                    if (!mounted) return;
                    Navigator.of(context).pushReplacement(
                      MaterialPageRoute(
                        builder: (_) => const AuthScreen(autoForwardIfAuthenticated: false),
                      ),
                    );
                  },
                  icon: const Icon(Icons.logout, size: 18, color: AnchorColors.textSecondary),
                  label: Text(
                    'Sign Out / Switch Account',
                    style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

