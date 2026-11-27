import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'current_user.dart';

/// Emergency medical information a first responder may need.
class MedicalId {
  final String fullName;
  final String dateOfBirth;
  final String bloodGroup;
  final String allergies;
  final String conditions;
  final String medications;
  final bool organDonor;
  final String notes;
  final List<({String name, String relation, String phone})> contacts;

  const MedicalId({
    this.fullName = '',
    this.dateOfBirth = '',
    this.bloodGroup = '',
    this.allergies = '',
    this.conditions = '',
    this.medications = '',
    this.organDonor = false,
    this.notes = '',
    this.contacts = const [],
  });

  bool get isEmpty =>
      fullName.isEmpty && bloodGroup.isEmpty && allergies.isEmpty && conditions.isEmpty && medications.isEmpty && contacts.isEmpty;

  Map<String, dynamic> toJson() => {
        'fullName': fullName,
        'dateOfBirth': dateOfBirth,
        'bloodGroup': bloodGroup,
        'allergies': allergies,
        'conditions': conditions,
        'medications': medications,
        'organDonor': organDonor,
        'notes': notes,
        'contacts': [for (final c in contacts) {'name': c.name, 'relation': c.relation, 'phone': c.phone}],
      };

  factory MedicalId.fromJson(Map<String, dynamic> j) => MedicalId(
        fullName: j['fullName'] as String? ?? '',
        dateOfBirth: j['dateOfBirth'] as String? ?? '',
        bloodGroup: j['bloodGroup'] as String? ?? '',
        allergies: j['allergies'] as String? ?? '',
        conditions: j['conditions'] as String? ?? '',
        medications: j['medications'] as String? ?? '',
        organDonor: j['organDonor'] as bool? ?? false,
        notes: j['notes'] as String? ?? '',
        contacts: [
          for (final c in (j['contacts'] as List? ?? const []))
            (name: c['name'] as String? ?? '', relation: c['relation'] as String? ?? '', phone: c['phone'] as String? ?? ''),
        ],
      );

  /// Plain text for the QR code, readable by any phone camera without Anchor.
  String toQrText() {
    final lines = <String>[
      'EMERGENCY MEDICAL ID',
      if (fullName.isNotEmpty) 'Name: $fullName',
      if (dateOfBirth.isNotEmpty) 'DOB: $dateOfBirth',
      if (bloodGroup.isNotEmpty) 'Blood group: $bloodGroup',
      if (allergies.isNotEmpty) 'Allergies: $allergies',
      if (conditions.isNotEmpty) 'Conditions: $conditions',
      if (medications.isNotEmpty) 'Medications: $medications',
      if (organDonor) 'Organ donor: Yes',
      if (notes.isNotEmpty) 'Notes: $notes',
      for (final c in contacts) 'ICE: ${c.name}${c.relation.isEmpty ? '' : ' (${c.relation})'} ${c.phone}',
    ];
    return lines.join('\n');
  }
}

/// Stores the Medical ID on this device only, deliberately outside the
/// encrypted vault: it must be readable from the lock screen by a first
/// responder, without the master password. The user chooses what goes in it.
class MedicalIdService {
  MedicalIdService._();
  static final MedicalIdService instance = MedicalIdService._();

  static const _storage = FlutterSecureStorage();
  String? get _key => CurrentUser.id == null ? null : 'anchor_medical_id_${CurrentUser.id}';

  Future<MedicalId?> load() async {
    final key = _key;
    if (key == null) return null;
    final raw = await _storage.read(key: key);
    if (raw == null) return null;
    return MedicalId.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
  }

  Future<void> save(MedicalId id) async {
    final key = _key;
    if (key == null) return;
    await _storage.write(key: key, value: jsonEncode(id.toJson()));
  }

  Future<void> delete() async {
    final key = _key;
    if (key != null) await _storage.delete(key: key);
  }
}
