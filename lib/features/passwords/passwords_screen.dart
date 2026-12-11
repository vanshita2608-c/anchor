import 'dart:math';
import 'package:flutter/material.dart';
import '../../core/security/key_hierarchy_manager.dart';
import 'package:flutter/services.dart';
import '../../core/models/password_item.dart';
import '../../core/services/breach_check_service.dart';
import '../../core/services/group_service.dart';
import '../../shared/widgets/server_view_sheet.dart';
import '../../shared/widgets/strength_meter.dart';
import '../security/security_tools.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

class PasswordsScreen extends StatefulWidget {
  const PasswordsScreen({Key? key}) : super(key: key);

  @override
  State<PasswordsScreen> createState() => _PasswordsScreenState();
}

class _PasswordsScreenState extends State<PasswordsScreen> {
  final VaultRepository _repo = VaultRepository();
  String _selectedCategory = 'All';

  final List<String> _categories = [
    'All',
    'OTT & Entertainment',
    'Wi-Fi',
    'Banking',
    'PIN',
    'Shopping',
    'Utilities',
    'Accounts',
    'Other',
  ];

  List<PasswordItem> _passwords = [];
  bool _isLoading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadPasswords();
    // Lives in the Vault tab; refresh when passwords change elsewhere.
    _repo.addListener(_loadPasswords);
    GroupService().addListener(_loadPasswords);
  }

  @override
  void dispose() {
    _repo.removeListener(_loadPasswords);
    GroupService().removeListener(_loadPasswords);
    super.dispose();
  }

  Future<void> _loadPasswords() async {
    if (!mounted || !KeyHierarchyManager().isVaultUnlocked) return;
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final items = await _repo.fetchPasswords();
      if (mounted) setState(() => _passwords = items);
    } on GroupKeyUnavailableException catch (e) {
      if (mounted) {
        setState(() {
          _passwords = [];
          _loadError = '$e An owner or admin needs to grant it.';
        });
      }
    } catch (e) {
      debugPrint('Load passwords notice: $e');
      if (mounted) setState(() => _loadError = "Couldn't load your passwords.");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showSnack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: error ? AnchorColors.alertCoral : AnchorColors.creamBox),
    );
  }

  Future<void> _copyPassword(PasswordItem item) async {
    try {
      final plain = await _repo.revealPassword(item);
      await Clipboard.setData(ClipboardData(text: plain));
      _repo.logPasswordAccess(item, copied: true);
      _showSnack('Password for ${item.websiteTitle} copied. Clipboard clears in 30 seconds.');
      // Don't leave the secret on the clipboard indefinitely.
      Future.delayed(const Duration(seconds: 30), () async {
        final current = await Clipboard.getData(Clipboard.kTextPlain);
        if (current?.text == plain) await Clipboard.setData(const ClipboardData(text: ''));
      });
    } catch (e) {
      debugPrint('Reveal password notice: $e');
      _showSnack("Couldn't decrypt this password.", error: true);
    }
  }

  IconData _iconFor(String category) {
    switch (category) {
      case 'OTT & Entertainment':
        return Icons.tv_outlined;
      case 'Shopping':
        return Icons.shopping_bag_outlined;
      case 'Wi-Fi':
        return Icons.wifi;
      case 'Banking':
        return Icons.account_balance_outlined;
      case 'PIN':
        return Icons.pin_outlined;
      case 'Utilities':
        return Icons.bolt_outlined;
      case 'Accounts':
        return Icons.account_circle_outlined;
      default:
        return Icons.lock_outline;
    }
  }

  void _showAddPasswordSheet() => _showPasswordForm();

  /// Add (when [existing] is null) or edit a password. Editing can also move it to another space.
  Future<void> _showPasswordForm({PasswordItem? existing}) async {
    final groups = GroupService();
    if (existing == null && !groups.canAddToCurrentSpace) {
      _showSnack(groups.currentGroup?.hasKey == false
          ? 'Waiting for access to ${groups.currentSpaceName}.'
          : 'Your role in ${groups.currentSpaceName} can only view items.', error: true);
      return;
    }
    final serviceCtrl = TextEditingController(text: existing?.websiteTitle);
    final userCtrl = TextEditingController(text: existing?.username);
    final pwdCtrl = TextEditingController();
    String category = existing != null && _categories.contains(existing.category) ? existing.category : 'OTT & Entertainment';
    String? space = existing?.familyId ?? groups.currentSpaceId;
    bool saving = false;
    String? formError;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AnchorColors.cardCreamElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 24,
                bottom: MediaQuery.of(context).viewInsets.bottom + 24,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(existing == null ? 'Add Password' : 'Edit Password', style: AnchorTypography.headlineMedium),
                        TextButton.icon(
                          onPressed: () {
                            final gen = _generatePassword();
                            setModalState(() {
                              pwdCtrl.text = gen;
                            });
                          },
                          icon: const Icon(Icons.autorenew, size: 18, color: AnchorColors.ceruleanTeal),
                          label: Text('Generate Secure', style: AnchorTypography.labelMedium.copyWith(color: AnchorColors.ceruleanTeal)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: serviceCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(labelText: 'Service Name (e.g. Netflix, Wi-Fi)'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: userCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(labelText: 'Username / Email'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: pwdCtrl,
                      obscureText: false,
                      onChanged: (_) => setModalState(() {}),
                      style: AnchorTypography.bodyLarge,
                      decoration: InputDecoration(
                        labelText: existing == null ? 'Password' : 'New Password',
                        helperText: existing == null ? null : 'Leave empty to keep the current password',
                      ),
                    ),
                    StrengthMeter(password: pwdCtrl.text),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: category,
                      decoration: const InputDecoration(labelText: 'Category'),
                      items: _categories.where((c) => c != 'All').map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
                      onChanged: (val) => setModalState(() => category = val!),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      key: const ValueKey('password-space'),
                      initialValue: space,
                      decoration: const InputDecoration(
                        labelText: 'Space',
                        helperText: 'Personal is only you. A group is everyone you grant access.',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Personal (only me)')),
                        for (final g in groups.writableGroups) DropdownMenuItem<String?>(value: g.id, child: Text(g.name)),
                      ],
                      onChanged: (val) => setModalState(() => space = val),
                    ),
                    if (formError != null) ...[
                      const SizedBox(height: 12),
                      Text(formError!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
                    ],
                    const SizedBox(height: 20),
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: ElevatedButton(
                        onPressed: saving
                            ? null
                            : () async {
                                if (serviceCtrl.text.trim().isEmpty || (existing == null && pwdCtrl.text.isEmpty)) {
                                  setModalState(() => formError = 'Please enter a service name and password.');
                                  return;
                                }
                                setModalState(() {
                                  saving = true;
                                  formError = null;
                                });
                                if (pwdCtrl.text.isNotEmpty && !await _confirmIfBreached(pwdCtrl.text)) {
                                  setModalState(() => saving = false);
                                  return;
                                }
                                try {
                                  if (existing == null) {
                                    await _repo.addPassword(
                                      websiteTitle: serviceCtrl.text.trim(),
                                      username: userCtrl.text.trim(),
                                      password: pwdCtrl.text,
                                      category: category,
                                      spaceId: space,
                                      currentSpace: false,
                                    );
                                  } else {
                                    await _repo.updatePassword(
                                      existing,
                                      websiteTitle: serviceCtrl.text.trim(),
                                      username: userCtrl.text.trim(),
                                      newPassword: pwdCtrl.text,
                                      category: category,
                                      moveToSpace: space,
                                      move: true,
                                    );
                                  }
                                  if (ctx.mounted) Navigator.pop(ctx);
                                  await _loadPasswords();
                                  if (space != groups.currentSpaceId) {
                                    _showSnack('Saved to ${groups.groupById(space)?.name ?? 'Personal'}');
                                  }
                                } catch (e) {
                                  debugPrint('Save password notice: $e');
                                  setModalState(() {
                                    saving = false;
                                    formError = "Couldn't save the password. Please try again.";
                                  });
                                }
                              },
                        child: saving
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                            : Text(existing == null ? 'Save Password to Vault' : 'Save Changes', style: AnchorTypography.buttonText),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  static Color _strengthColor(PasswordItem p) {
    if (p.securityScore >= 80) return AnchorColors.statusMint;
    if (p.securityScore >= 50) return const Color(0xFFD9922E);
    return AnchorColors.alertCoral;
  }

  void _showPasswordDetails(PasswordItem item) {
    String? revealed;
    String? breachResult;
    bool checking = false;
    showModalBottomSheet(
      context: context,
      backgroundColor: AnchorColors.cardCreamElevated,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(_iconFor(item.category), color: AnchorColors.primaryNavy, size: 28),
                  const SizedBox(width: 12),
                  Expanded(child: Text(item.websiteTitle, style: AnchorTypography.headlineMedium)),
                ],
              ),
              const SizedBox(height: 4),
              Text('${item.category} • ${item.strengthLabel} (${item.securityScore}/100)',
                  style: AnchorTypography.bodySmall.copyWith(color: _strengthColor(item))),
              const SizedBox(height: 16),
              if (item.username.isNotEmpty) ...[
                Text('Username', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textMuted)),
                SelectableText(item.username, style: AnchorTypography.bodyLarge),
                const SizedBox(height: 12),
              ],
              Text('Password', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textMuted)),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      revealed ?? '••••••••••••',
                      key: const ValueKey('password-value'),
                      style: AnchorTypography.bodyLarge.copyWith(fontFamily: revealed == null ? null : 'Courier'),
                    ),
                  ),
                  IconButton(
                    tooltip: revealed == null ? 'Reveal' : 'Hide',
                    icon: Icon(revealed == null ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                        color: AnchorColors.primaryNavy),
                    onPressed: () async {
                      if (revealed != null) {
                        setSheet(() => revealed = null);
                        return;
                      }
                      try {
                        final plain = await _repo.revealPassword(item);
                        _repo.logPasswordAccess(item, copied: false);
                        setSheet(() => revealed = plain);
                      } catch (e) {
                        _showSnack("Couldn't decrypt this password.", error: true);
                      }
                    },
                  ),
                  IconButton(
                    tooltip: 'Copy password',
                    icon: const Icon(Icons.copy_outlined, color: AnchorColors.primaryNavy),
                    onPressed: () => _copyPassword(item),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text('Space: ${item.familyId == null ? 'Personal (only you)' : item.accessLevel}', style: AnchorTypography.bodySmall),
              const SizedBox(height: 4),
              if (breachResult != null)
                Text(breachResult!,
                    key: const ValueKey('breach-result'),
                    style: AnchorTypography.bodySmall.copyWith(
                      color: breachResult!.startsWith('Not found') ? AnchorColors.statusMint : AnchorColors.alertCoral,
                      fontWeight: FontWeight.w600,
                    ))
              else
                TextButton.icon(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: checking
                      ? null
                      : () async {
                          setSheet(() => checking = true);
                          try {
                            final summary = await breachSummary(await _repo.revealPassword(item));
                            setSheet(() => breachResult = summary);
                          } catch (e) {
                            setSheet(() {
                              checking = false;
                              breachResult = "Couldn't reach the breach database.";
                            });
                          }
                        },
                  icon: checking
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.travel_explore, size: 18, color: AnchorColors.ceruleanTeal),
                  label: Text('Check for breaches', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.ceruleanTeal)),
                ),
              const SizedBox(height: 16),
              TextButton.icon(
                key: const ValueKey('server-view-password'),
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => showServerViewSheet(context, () async {
                  final raw = await _repo.serverViewOfPassword(item);
                  final plain = await _repo.revealPassword(item);
                  return <ServerViewRow>[
                    (label: 'Service name', youSee: item.websiteTitle, serverStores: raw['website_title']!),
                    (label: 'Username', youSee: item.username, serverStores: raw['username']!),
                    (label: 'Password', youSee: plain, serverStores: raw['encrypted_password']!),
                    (label: 'Category', youSee: item.category, serverStores: raw['category']!),
                  ];
                }),
                icon: const Icon(Icons.dns_outlined, size: 18, color: AnchorColors.primaryNavy),
                label: Text('See what the server stores', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.primaryNavy)),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (GroupService().canEditSpace(item.familyId))
                    TextButton.icon(
                      icon: const Icon(Icons.edit_outlined, color: AnchorColors.primaryNavy),
                      label: Text('Edit', style: AnchorTypography.bodyMedium),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _showPasswordForm(existing: item);
                      },
                    ),
                ],
              ),
              Center(
                child: TextButton.icon(
                  icon: const Icon(Icons.delete_outline, color: AnchorColors.alertCoral),
                  label: Text('Delete Password', style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.alertCoral)),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _confirmDelete(item);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Warns before saving a password known from breaches. Offline: saves anyway.
  Future<bool> _confirmIfBreached(String password) async {
    int count;
    try {
      count = await BreachCheckService.instance.timesBreached(password);
    } catch (_) {
      return true;
    }
    if (count == 0 || !mounted) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('This password has been leaked', style: AnchorTypography.headlineMedium),
        content: Text(
          'It appears $count times in known data breaches, so attackers try it first. Use Generate Secure for a new one?',
          style: AnchorTypography.bodySmall,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Save Anyway', style: AnchorTypography.bodyMedium)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Change It', style: AnchorTypography.buttonText)),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _confirmDelete(PasswordItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Delete ${item.websiteTitle}?', style: AnchorTypography.headlineMedium),
        content: Text('This password is removed from your vault permanently.', style: AnchorTypography.bodySmall),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AnchorColors.alertCoral, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete', style: AnchorTypography.buttonText),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _repo.deletePassword(item);
      await _loadPasswords();
      _showSnack('${item.websiteTitle} deleted');
    } catch (e) {
      debugPrint('Delete password notice: $e');
      _showSnack("Couldn't delete this password.", error: true);
    }
  }

  String _generatePassword() {
    const chars = r'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%^&*()';
    final rnd = Random.secure();
    return List.generate(20, (_) => chars[rnd.nextInt(chars.length)]).join();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _selectedCategory == 'All'
        ? _passwords
        : _passwords.where((p) => p.category == _selectedCategory).toList();

    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Password Vault', style: AnchorTypography.headlineLarge),
        actions: [
          IconButton(
            icon: const Icon(Icons.add, color: AnchorColors.primaryNavy),
            onPressed: _showAddPasswordSheet,
          ),
        ],
      ),
      body: Column(
        children: [
          // Category Selector Filter Bar
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
            child: Row(
              children: _categories.map((cat) {
                final isSelected = _selectedCategory == cat;
                return Padding(
                  padding: const EdgeInsets.only(right: 8.0),
                  child: ChoiceChip(
                    label: Text(cat, style: AnchorTypography.bodySmall.copyWith(
                      color: isSelected ? AnchorColors.onPrimary : AnchorColors.primaryNavy,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    )),
                    selected: isSelected,
                    selectedColor: AnchorColors.primaryNavy,
                    backgroundColor: AnchorColors.creamBox,
                    side: BorderSide(color: isSelected ? AnchorColors.primaryNavy : AnchorColors.borderSand),
                    onSelected: (val) => setState(() => _selectedCategory = cat),
                  ),
                );
              }).toList(),
            ),
          ),

          // Passwords List
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator(color: AnchorColors.primaryNavy))
                : _loadError != null
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.cloud_off_outlined, size: 54, color: AnchorColors.textMuted),
                        const SizedBox(height: 12),
                        Text(_loadError!, style: AnchorTypography.titleMedium),
                        const SizedBox(height: 12),
                        ElevatedButton(onPressed: _loadPasswords, child: Text('Retry', style: AnchorTypography.buttonText)),
                      ],
                    ),
                  )
                : filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.key_off_outlined, size: 54, color: AnchorColors.textMuted),
                        const SizedBox(height: 12),
                        Text(_passwords.isEmpty ? 'No passwords saved yet' : 'No passwords in $_selectedCategory', style: AnchorTypography.titleMedium),
                        const SizedBox(height: 6),
                        Text('Tap Add Password to save your first one', style: AnchorTypography.bodySmall),
                      ],
                    ),
                  )
                : ListView.separated(
                  padding: const EdgeInsets.all(16.0),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final pwd = filtered[index];
                    return InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _showPasswordDetails(pwd),
                      child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AnchorColors.cardCreamElevated,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AnchorColors.borderSand),
                        boxShadow: [
                          BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.02), blurRadius: 6, offset: const Offset(0, 2)),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AnchorColors.bgWarmCream,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(_iconFor(pwd.category), color: AnchorColors.primaryNavy, size: 24),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(pwd.websiteTitle, style: AnchorTypography.titleSmall),
                                const SizedBox(height: 2),
                                Text(
                                  [if (pwd.username.isNotEmpty) pwd.username, pwd.familyId == null ? 'Only you' : pwd.accessLevel].join(' • '),
                                  style: AnchorTypography.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: _strengthColor(pwd).withOpacity(0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              pwd.strengthLabel,
                              style: AnchorTypography.bodySmall.copyWith(color: _strengthColor(pwd), fontWeight: FontWeight.bold),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Copy password',
                            icon: const Icon(Icons.copy_outlined, size: 20, color: AnchorColors.primaryNavy),
                            onPressed: () => _copyPassword(pwd),
                          ),
                        ],
                      ),
                    ));
                  },
                ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null, // both live in the Vault tab at once
        backgroundColor: AnchorColors.primaryNavy,
        onPressed: _showAddPasswordSheet,
        icon: const Icon(Icons.add, color: AnchorColors.onPrimary),
        label: Text('Add Password', style: AnchorTypography.buttonText),
      ),
    );
  }
}
