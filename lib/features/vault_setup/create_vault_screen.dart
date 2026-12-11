import 'package:flutter/material.dart';
import '../../core/services/current_user.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../../shared/widgets/anchor_logo_header.dart';
import '../../core/services/group_service.dart';
import '../../shared/widgets/anchor_nav_shell.dart';
import 'add_family_members_screen.dart';

class CreateVaultScreen extends StatefulWidget {
  const CreateVaultScreen({super.key});

  @override
  State<CreateVaultScreen> createState() => _CreateVaultScreenState();
}

class _CreateVaultScreenState extends State<CreateVaultScreen> {
  final TextEditingController _vaultNameController = TextEditingController(text: CurrentUser.defaultVaultName);
  final List<String> _suggestions = [CurrentUser.defaultVaultName, 'My Family', 'Parents', 'Our Home', 'Siblings'];

  @override
  void dispose() {
    _vaultNameController.dispose();
    super.dispose();
  }

  bool _creating = false;
  String? _error;

  Future<void> _submitVault() async {
    final name = _vaultNameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a name for your family group.');
      return;
    }
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final id = await GroupService().createGroup(name);
      GroupService().selectSpace(id);
      if (!mounted) return;
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => AddFamilyMembersScreen(groupId: id)));
    } catch (e) {
      debugPrint('Create group notice: $e');
      if (mounted) setState(() => _error = "Couldn't create the group. Check your connection and try again.");
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  void _skip() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AnchorNavShell()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28.0, vertical: 16.0),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight - 32,
                ),
                child: IntrinsicHeight(
                  child: Column(
                    children: [
                      const AnchorLogoHeader(size: 85.0),
                      const SizedBox(height: 24),

                      Text('Create Your Family Group', style: AnchorTypography.displayMedium, textAlign: TextAlign.center),
                      const SizedBox(height: 8),
                      Text(
                        'A group has its own encryption key for the documents and passwords you share. You are its Owner. '
                        'Your Personal space always stays private.',
                        textAlign: TextAlign.center,
                        style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.textSecondary),
                      ),
                      const SizedBox(height: 28),

                      // Vault Name Input
                      TextField(
                        controller: _vaultNameController,
                        style: AnchorTypography.titleLarge,
                        decoration: const InputDecoration(
                          labelText: 'Vault Name',
                          hintText: 'e.g. My Family',
                          prefixIcon: Icon(Icons.shield_outlined, color: AnchorColors.primaryNavy),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // Suggestion Chips
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Suggested Names', style: AnchorTypography.labelMedium),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _suggestions.map((s) {
                          return ActionChip(
                            backgroundColor: AnchorColors.creamBox,
                            side: const BorderSide(color: AnchorColors.borderSand),
                            label: Text(s, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.primaryNavy)),
                            onPressed: () {
                              setState(() {
                                _vaultNameController.text = s;
                              });
                            },
                          );
                        }).toList(),
                      ),

                      const Spacer(),
                      const SizedBox(height: 24),

                      // Create Vault Button
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: ElevatedButton(
                          onPressed: _creating ? null : _submitVault,
                          child: _creating
                              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                              : Text('Create Group & Add Members', style: AnchorTypography.buttonText),
                        ),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(_error!, textAlign: TextAlign.center, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
                      ],
                      TextButton(
                        onPressed: _creating ? null : _skip,
                        child: Text(
                          'Skip for now, use my Personal vault',
                          style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.ceruleanTeal, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
