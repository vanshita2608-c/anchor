import 'package:flutter/material.dart';
import '../../core/security/biometric_service.dart';
import '../../core/security/key_hierarchy_manager.dart';
import '../../core/services/activity_service.dart';
import '../../core/services/session_bootstrap.dart';
import '../../features/auth/master_password_screen.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../../features/dashboard/dashboard_screen.dart';
import '../../features/vault/vault_tab_screen.dart';
import '../../features/family/family_screen.dart';
import '../../features/security/security_screen.dart';
import '../../features/profile/profile_screen.dart';
import '../../core/services/sos_service.dart';
import '../../features/sos/sos_launcher.dart';

class AnchorNavShell extends StatefulWidget {
  const AnchorNavShell({Key? key}) : super(key: key);

  @override
  State<AnchorNavShell> createState() => _AnchorNavShellState();
}

class _AnchorNavShellState extends State<AnchorNavShell> with WidgetsBindingObserver {
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SosLauncher.markReady();
    SessionBootstrap.run();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Auto-lock: when the app goes to the background, the vault key is wiped
  /// from memory and the lock screen replaces everything (so the app-switcher
  /// snapshot doesn't show vault contents either).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused && state != AppLifecycleState.hidden) return;
    _lockIfEnabled();
  }

  Future<void> _lockIfEnabled() async {
    if (!KeyHierarchyManager().isVaultUnlocked) return;
    // During SOS the app leaves for Messages or Phone; locking would close SOS.
    if (SosLauncher.busy || SosService().isActive) return;
    if (!await BiometricService().isAutoLockEnabled()) return;
    KeyHierarchyManager().lockVault();
    ActivityService().stop();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const MasterPasswordScreen()),
      (_) => false,
    );
  }

  final List<Widget> _screens = const [
    DashboardScreen(),
    VaultTabScreen(),
    FamilyScreen(),
    SecurityScreen(),
    ProfileScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: _screens,
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AnchorColors.cardCream,
          border: Border(
            top: BorderSide(color: AnchorColors.borderSand, width: 1.0),
          ),
        ),
        child: BottomNavigationBar(
          currentIndex: _currentIndex,
          onTap: (index) => setState(() => _currentIndex = index),
          backgroundColor: AnchorColors.cardCream,
          elevation: 0,
          selectedItemColor: AnchorColors.primaryNavy,
          unselectedItemColor: AnchorColors.textSecondary,
          type: BottomNavigationBarType.fixed,
          selectedLabelStyle: AnchorTypography.labelMedium.copyWith(fontWeight: FontWeight.bold),
          unselectedLabelStyle: AnchorTypography.labelMedium,
          items: const [
            BottomNavigationBarView(icon: Icon(Icons.home_outlined), activeIcon: Icon(Icons.home), label: 'Home'),
            BottomNavigationBarView(icon: Icon(Icons.folder_special_outlined), activeIcon: Icon(Icons.folder_special), label: 'Vault'),
            BottomNavigationBarView(icon: Icon(Icons.group_outlined), activeIcon: Icon(Icons.group), label: 'Family'),
            BottomNavigationBarView(icon: Icon(Icons.shield_outlined), activeIcon: Icon(Icons.shield), label: 'Security'),
            BottomNavigationBarView(icon: Icon(Icons.person_outline), activeIcon: Icon(Icons.person), label: 'Profile'),
          ],
        ),
      ),
    );
  }
}

class BottomNavigationBarView extends BottomNavigationBarItem {
  const BottomNavigationBarView({
    required Widget icon,
    required Widget activeIcon,
    required String label,
  }) : super(icon: icon, activeIcon: activeIcon, label: label);
}
