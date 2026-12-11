import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/services/current_user.dart';
import 'package:flutter/material.dart';
import '../../core/models/emergency_contact.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../medical_id/medical_id_screen.dart';
import '../sos/sos_widgets.dart';

class EmergencyScreen extends StatefulWidget {
  const EmergencyScreen({Key? key}) : super(key: key);

  @override
  State<EmergencyScreen> createState() => _EmergencyScreenState();
}

class _EmergencyScreenState extends State<EmergencyScreen> {
  bool _shareInsuranceInEmergency = true;
  bool _sharePropertyDocsInEmergency = true;
  bool _shareFamilyOttPasswords = true;
  bool _sharePersonalBankAccounts = false;

  final VaultRepository _repo = VaultRepository();
  List<EmergencyContact> _emergencyContacts = [];
  bool _isLoading = true;
  String? _loadError;

  static const _storage = FlutterSecureStorage();
  String get _prefsKey => 'anchor_legacy_prefs_${CurrentUser.id}';

  @override
  void initState() {
    super.initState();
    _loadContacts();
    _loadLegacyPrefs();
  }

  Future<void> _loadLegacyPrefs() async {
    final raw = await _storage.read(key: _prefsKey);
    if (raw == null || !mounted) return;
    final prefs = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    setState(() {
      _shareInsuranceInEmergency = prefs['insurance'] as bool? ?? _shareInsuranceInEmergency;
      _sharePropertyDocsInEmergency = prefs['property'] as bool? ?? _sharePropertyDocsInEmergency;
      _shareFamilyOttPasswords = prefs['ott'] as bool? ?? _shareFamilyOttPasswords;
      _sharePersonalBankAccounts = prefs['bank'] as bool? ?? _sharePersonalBankAccounts;
    });
  }

  void _setPref(VoidCallback change) {
    setState(change);
    _storage.write(
      key: _prefsKey,
      value: jsonEncode({
        'insurance': _shareInsuranceInEmergency,
        'property': _sharePropertyDocsInEmergency,
        'ott': _shareFamilyOttPasswords,
        'bank': _sharePersonalBankAccounts,
      }),
    );
  }

  Future<void> _call(EmergencyContact c) async {
    final number = c.phone.replaceAll(RegExp(r'[^0-9+]'), '');
    final uri = Uri(scheme: 'tel', path: number);
    if (number.isEmpty || !await launchUrl(uri)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(number.isEmpty ? 'No phone number saved for ${c.name}.' : "This device can't make phone calls."),
          backgroundColor: AnchorColors.alertCoral,
        ),
      );
    }
  }

  Future<void> _removeContact(EmergencyContact c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Remove ${c.name}?', style: AnchorTypography.headlineMedium),
        content: Text('They will no longer be one of your emergency contacts.', style: AnchorTypography.bodySmall),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AnchorColors.alertCoral, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Remove', style: AnchorTypography.buttonText),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _repo.deleteEmergencyContact(c);
      await _loadContacts();
    } catch (e) {
      debugPrint('Remove contact notice: $e');
    }
  }

  Future<void> _loadContacts() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final contacts = await _repo.fetchEmergencyContacts();
      if (mounted) setState(() => _emergencyContacts = contacts);
    } catch (e) {
      debugPrint('Load emergency contacts notice: $e');
      if (mounted) setState(() => _loadError = "Couldn't load your emergency contacts.");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showAddContactDialog({EmergencyContact? existing}) {
    final nameCtrl = TextEditingController(text: existing?.name);
    final relCtrl = TextEditingController(text: existing?.relationship);
    final phoneCtrl = TextEditingController(text: existing?.phone);
    bool saving = false;
    String? formError;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            backgroundColor: AnchorColors.cardCreamElevated,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: AnchorColors.borderSand)),
          title: Text(existing == null ? 'Add Emergency Contact' : 'Edit Contact', style: AnchorTypography.headlineMedium),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, style: AnchorTypography.bodyLarge, decoration: const InputDecoration(labelText: 'Full Name')),
              const SizedBox(height: 12),
              TextField(controller: relCtrl, style: AnchorTypography.bodyLarge, decoration: const InputDecoration(labelText: 'Relationship / Role')),
              const SizedBox(height: 12),
              TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, style: AnchorTypography.bodyLarge, decoration: const InputDecoration(labelText: 'Phone Number')),
              if (formError != null) ...[
                const SizedBox(height: 12),
                Text(formError!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (nameCtrl.text.trim().isEmpty) {
                        setDialogState(() => formError = 'Please enter a name.');
                        return;
                      }
                      setDialogState(() {
                        saving = true;
                        formError = null;
                      });
                      try {
                        final relationship = relCtrl.text.trim().isNotEmpty ? relCtrl.text.trim() : 'Emergency Contact';
                        if (existing == null) {
                          await _repo.addEmergencyContact(
                            name: nameCtrl.text.trim(),
                            relationship: relationship,
                            phone: phoneCtrl.text.trim(),
                          );
                        } else {
                          await _repo.updateEmergencyContact(
                            existing,
                            name: nameCtrl.text.trim(),
                            relationship: relationship,
                            phone: phoneCtrl.text.trim(),
                          );
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        await _loadContacts();
                      } catch (e) {
                        debugPrint('Save emergency contact notice: $e');
                        setDialogState(() {
                          saving = false;
                          formError = "Couldn't save the contact. Please try again.";
                        });
                      }
                    },
              child: saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                  : Text(existing == null ? 'Save Contact' : 'Save Changes', style: AnchorTypography.buttonText),
            ),
          ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Emergency & Digital Legacy', style: AnchorTypography.headlineLarge),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const HoldToSosButton(),
            const SizedBox(height: 6),
            Text('Shares your live location with your family in Anchor and texts your emergency contacts.',
                style: AnchorTypography.bodySmall),
            const SizedBox(height: 16),
            // Critical Banner
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AnchorColors.alertCoral.withOpacity(0.1),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AnchorColors.alertCoral.withOpacity(0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.shield_outlined, color: AnchorColors.alertCoral, size: 28),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Emergency Access Ready', style: AnchorTypography.titleMedium.copyWith(color: AnchorColors.alertCoral)),
                        const SizedBox(height: 2),
                        Text(
                          'Keep critical medical notes, blood group, and emergency access permissions ready when it matters most.',
                          style: AnchorTypography.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Material(
              color: AnchorColors.cardWhite,
              borderRadius: BorderRadius.circular(16),
              child: ListTile(
                key: const ValueKey('open-medical-id'),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Color(0xFFD63B3B), width: 1.5),
                ),
                leading: const Icon(Icons.medical_information_outlined, color: Color(0xFFD63B3B), size: 30),
                title: Text('Medical ID', style: AnchorTypography.titleSmall),
                subtitle: Text('Blood group, allergies, medications. Opens from the lock screen and as a QR code.',
                    style: AnchorTypography.bodySmall),
                trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const MedicalIdScreen())),
              ),
            ),
            const SizedBox(height: 12),
            const SosShortcutCard(),
            const SizedBox(height: 24),

            // Emergency Contacts Header
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Emergency Contacts', style: AnchorTypography.titleMedium),
                IconButton(icon: const Icon(Icons.add_circle_outline, color: AnchorColors.primaryNavy), onPressed: _showAddContactDialog),
              ],
            ),
            const SizedBox(height: 8),

            if (_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator(color: AnchorColors.primaryNavy)),
              )
            else if (_loadError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Expanded(child: Text(_loadError!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral))),
                    TextButton(onPressed: _loadContacts, child: Text('Retry', style: AnchorTypography.bodyMedium)),
                  ],
                ),
              )
            else if (_emergencyContacts.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  'No emergency contacts yet. Tap + to add someone you trust.',
                  style: AnchorTypography.bodySmall,
                ),
              ),

            ..._emergencyContacts.map((c) {
              return GestureDetector(
                key: ValueKey('contact-${c.id}'),
                onTap: () => _showAddContactDialog(existing: c),
                child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AnchorColors.cardCreamElevated,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AnchorColors.borderSand),
                  boxShadow: [
                    BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.02), blurRadius: 6, offset: const Offset(0, 2)),
                  ],
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: const BoxDecoration(
                        color: AnchorColors.creamBox,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.phone_in_talk_outlined, color: AnchorColors.primaryNavy, size: 18),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(c.name, style: AnchorTypography.titleSmall),
                          Text(
                            c.phone.isEmpty ? c.relationship : '${c.relationship} • ${c.phone}',
                            style: AnchorTypography.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Call ${c.name}',
                      icon: const Icon(Icons.call, color: AnchorColors.statusMint, size: 20),
                      onPressed: () => _call(c),
                    ),
                    IconButton(
                      tooltip: 'Remove',
                      icon: const Icon(Icons.close, color: AnchorColors.textMuted, size: 18),
                      onPressed: () => _removeContact(c),
                    ),
                  ],
                ),
              ));
            }).toList(),

            const SizedBox(height: 24),

            // Digital Legacy Preferences
            Text('Digital Legacy Controls', style: AnchorTypography.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Specify what items will be made accessible to designated emergency contacts in a verified legacy scenario.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 12),

            Container(
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AnchorColors.borderSand),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    SwitchListTile(
                      activeThumbColor: AnchorColors.ceruleanLight,
                      activeTrackColor: AnchorColors.primaryNavy,
                      title: Text('Share Health & Insurance Documents', style: AnchorTypography.titleSmall),
                      subtitle: Text('Allows emergency access to health policies & medical records', style: AnchorTypography.bodySmall),
                      value: _shareInsuranceInEmergency,
                      onChanged: (val) => _setPref(() => _shareInsuranceInEmergency = val),
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    SwitchListTile(
                      activeThumbColor: AnchorColors.ceruleanLight,
                      activeTrackColor: AnchorColors.primaryNavy,
                      title: Text('Share Property Deeds & Agreements', style: AnchorTypography.titleSmall),
                      subtitle: Text('Grants legacy access to legal real estate deeds', style: AnchorTypography.bodySmall),
                      value: _sharePropertyDocsInEmergency,
                      onChanged: (val) => _setPref(() => _sharePropertyDocsInEmergency = val),
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    SwitchListTile(
                      activeThumbColor: AnchorColors.ceruleanLight,
                      activeTrackColor: AnchorColors.primaryNavy,
                      title: Text('Share Family OTT & Utility Credentials', style: AnchorTypography.titleSmall),
                      subtitle: Text('Shares family logins (Netflix, Wi-Fi, Prime)', style: AnchorTypography.bodySmall),
                      value: _shareFamilyOttPasswords,
                      onChanged: (val) => _setPref(() => _shareFamilyOttPasswords = val),
                    ),
                    const Divider(color: AnchorColors.borderSand, height: 1),
                    SwitchListTile(
                      activeThumbColor: AnchorColors.ceruleanLight,
                      activeTrackColor: AnchorColors.primaryNavy,
                      title: Text('Share Personal Banking Credentials', style: AnchorTypography.titleSmall),
                      subtitle: Text('Strictly restricted unless verified by 2 legal admins', style: AnchorTypography.bodySmall),
                      value: _sharePersonalBankAccounts,
                      onChanged: (val) => _setPref(() => _sharePersonalBankAccounts = val),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
