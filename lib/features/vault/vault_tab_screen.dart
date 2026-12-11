import 'package:flutter/material.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../../shared/widgets/space_switcher.dart';
import '../documents/documents_screen.dart';
import '../passwords/passwords_screen.dart';

/// The Vault tab: documents and passwords side by side.
class VaultTabScreen extends StatefulWidget {
  const VaultTabScreen({super.key});

  @override
  State<VaultTabScreen> createState() => _VaultTabScreenState();
}

class _VaultTabScreenState extends State<VaultTabScreen> {
  int _section = 0;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AnchorColors.bgWarmCream,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 6, 20, 0),
              child: Align(alignment: Alignment.centerLeft, child: SpaceSwitcher()),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    backgroundColor: AnchorColors.creamBox,
                    selectedBackgroundColor: AnchorColors.primaryNavy,
                    selectedForegroundColor: AnchorColors.onPrimary,
                    foregroundColor: AnchorColors.primaryNavy,
                    side: const BorderSide(color: AnchorColors.borderSand),
                    textStyle: AnchorTypography.labelLarge,
                  ),
                  segments: const [
                    ButtonSegment(value: 0, icon: Icon(Icons.description_outlined, size: 18), label: Text('Documents')),
                    ButtonSegment(value: 1, icon: Icon(Icons.key_outlined, size: 18), label: Text('Passwords')),
                  ],
                  selected: {_section},
                  onSelectionChanged: (s) => setState(() => _section = s.first),
                ),
              ),
            ),
            Expanded(
              // The inner screens have their own app bars; the safe area is already applied above.
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: IndexedStack(
                  index: _section,
                  children: const [DocumentsScreen(), PasswordsScreen()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
