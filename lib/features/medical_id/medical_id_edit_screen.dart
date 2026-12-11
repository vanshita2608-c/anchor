import 'package:flutter/material.dart';

import '../../core/security/key_hierarchy_manager.dart';
import '../../core/services/current_user.dart';
import '../../core/services/medical_id_service.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

const List<String> kBloodGroups = ['', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'];

/// Creates or edits the Medical ID. Pops `true` when saved.
class MedicalIdEditScreen extends StatefulWidget {
  final MedicalId? initial;
  const MedicalIdEditScreen({super.key, this.initial});

  @override
  State<MedicalIdEditScreen> createState() => _MedicalIdEditScreenState();
}

class _MedicalIdEditScreenState extends State<MedicalIdEditScreen> {
  late final _name = TextEditingController(text: widget.initial?.fullName ?? CurrentUser.displayName);
  late final _dob = TextEditingController(text: widget.initial?.dateOfBirth);
  late final _allergies = TextEditingController(text: widget.initial?.allergies);
  late final _conditions = TextEditingController(text: widget.initial?.conditions);
  late final _medications = TextEditingController(text: widget.initial?.medications);
  late final _notes = TextEditingController(text: widget.initial?.notes);
  late String _blood = widget.initial?.bloodGroup ?? '';
  late bool _donor = widget.initial?.organDonor ?? false;
  late final List<({TextEditingController name, TextEditingController relation, TextEditingController phone})> _contacts = [
    for (final c in widget.initial?.contacts ?? const <({String name, String relation, String phone})>[])
      (name: TextEditingController(text: c.name), relation: TextEditingController(text: c.relation), phone: TextEditingController(text: c.phone)),
  ];

  void _addContact([String name = '', String relation = '', String phone = '']) {
    setState(() => _contacts.add((
          name: TextEditingController(text: name),
          relation: TextEditingController(text: relation),
          phone: TextEditingController(text: phone),
        )));
  }

  /// Copies the (encrypted) vault's emergency contacts in, with the user's consent.
  Future<void> _importContacts() async {
    if (!KeyHierarchyManager().isVaultUnlocked) return;
    try {
      final contacts = await VaultRepository().fetchEmergencyContacts();
      for (final c in contacts) {
        if (_contacts.any((x) => x.phone.text == c.phone)) continue;
        _addContact(c.name, c.relationship, c.phone);
      }
      if (contacts.isEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No emergency contacts in your vault yet.')));
      }
    } catch (e) {
      debugPrint('Import contacts notice: $e');
    }
  }

  Future<void> _save() async {
    final id = MedicalId(
      fullName: _name.text.trim(),
      dateOfBirth: _dob.text.trim(),
      bloodGroup: _blood,
      allergies: _allergies.text.trim(),
      conditions: _conditions.text.trim(),
      medications: _medications.text.trim(),
      organDonor: _donor,
      notes: _notes.text.trim(),
      contacts: [
        for (final c in _contacts)
          if (c.name.text.trim().isNotEmpty || c.phone.text.trim().isNotEmpty)
            (name: c.name.text.trim(), relation: c.relation.text.trim(), phone: c.phone.text.trim()),
      ],
    );
    await MedicalIdService.instance.save(id);
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _delete() async {
    await MedicalIdService.instance.delete();
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration deco(String label, [String? hint]) => InputDecoration(labelText: label, hintText: hint);
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Edit Medical ID', style: AnchorTypography.headlineLarge),
        actions: [TextButton(onPressed: _save, child: Text('Save', style: AnchorTypography.labelLarge.copyWith(color: AnchorColors.primaryNavy)))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            'Visible from the lock screen without your master password. Only add what you\'d want a paramedic to know.',
            style: AnchorTypography.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(controller: _name, decoration: deco('Full Name')),
          const SizedBox(height: 12),
          TextField(controller: _dob, decoration: deco('Date of Birth', 'e.g. 14 Feb 1998')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: const ValueKey('medical-blood-field'),
            initialValue: _blood,
            decoration: deco('Blood Group'),
            items: [for (final b in kBloodGroups) DropdownMenuItem(value: b, child: Text(b.isEmpty ? 'Not set' : b))],
            onChanged: (v) => setState(() => _blood = v ?? ''),
          ),
          const SizedBox(height: 12),
          TextField(controller: _allergies, decoration: deco('Allergies', 'e.g. Penicillin, peanuts')),
          const SizedBox(height: 12),
          TextField(controller: _conditions, decoration: deco('Medical Conditions', 'e.g. Asthma, Type 1 diabetes')),
          const SizedBox(height: 12),
          TextField(controller: _medications, decoration: deco('Medications', 'e.g. Insulin 10u twice daily')),
          const SizedBox(height: 12),
          TextField(controller: _notes, maxLines: 2, decoration: deco('Notes', 'Anything else responders should know')),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            activeThumbColor: AnchorColors.ceruleanLight,
            activeTrackColor: AnchorColors.primaryNavy,
            title: Text('Organ Donor', style: AnchorTypography.titleSmall),
            value: _donor,
            onChanged: (v) => setState(() => _donor = v),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Emergency Contacts', style: AnchorTypography.titleMedium),
              Row(
                children: [
                  if (KeyHierarchyManager().isVaultUnlocked)
                    TextButton(onPressed: _importContacts, child: Text('From Vault', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.ceruleanTeal))),
                  IconButton(onPressed: _addContact, icon: const Icon(Icons.add_circle_outline, color: AnchorColors.primaryNavy)),
                ],
              ),
            ],
          ),
          for (final (i, c) in _contacts.indexed)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AnchorColors.borderSand),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(child: TextField(controller: c.name, decoration: deco('Name'))),
                      IconButton(
                        onPressed: () => setState(() => _contacts.removeAt(i)),
                        icon: const Icon(Icons.close, color: AnchorColors.textMuted),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: c.relation, decoration: deco('Relation')),
                  const SizedBox(height: 8),
                  TextField(controller: c.phone, keyboardType: TextInputType.phone, decoration: deco('Phone')),
                ],
              ),
            ),
          const SizedBox(height: 16),
          ElevatedButton(onPressed: _save, child: Text('Save Medical ID', style: AnchorTypography.buttonText)),
          if (widget.initial != null) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: _delete,
              child: Text('Remove Medical ID from this phone', style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.alertCoral)),
            ),
          ],
        ],
      ),
    );
  }
}
