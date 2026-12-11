import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/emergency_contact.dart';
import '../security/crypto_engine.dart';
import '../security/key_hierarchy_manager.dart';
import 'activity_service.dart';
import 'current_user.dart';
import 'group_service.dart';
import 'medical_id_service.dart';

/// A point on the map, from the phone's GPS.
class SosLocation {
  final double lat;
  final double lng;
  final double accuracy;
  final DateTime at;
  const SosLocation({required this.lat, required this.lng, required this.accuracy, required this.at});

  /// Opens in Google Maps on Android and in the browser/Maps app on iPhone.
  String get mapsUrl => 'https://maps.google.com/?q=${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}';

  Map<String, dynamic> toJson() => {'lat': lat, 'lng': lng, 'acc': accuracy, 'at': at.toUtc().toIso8601String()};

  static SosLocation? fromJson(Object? j) {
    if (j is! Map) return null;
    return SosLocation(
      lat: (j['lat'] as num).toDouble(),
      lng: (j['lng'] as num).toDouble(),
      accuracy: (j['acc'] as num? ?? 0).toDouble(),
      at: DateTime.tryParse('${j['at']}') ?? DateTime.now(),
    );
  }
}

/// Someone else's SOS, as their family sees it.
class SosAlert {
  final String senderId;
  final String senderName;
  final String groupId;
  final String groupName;
  final DateTime startedAt;
  SosLocation? location;
  MedicalId? medical;
  String? phone;
  DateTime? resolvedAt;

  SosAlert({
    required this.senderId,
    required this.senderName,
    required this.groupId,
    required this.groupName,
    required this.startedAt,
    this.location,
    this.medical,
    this.phone,
  });

  String get key => '$senderId|$groupId';
  bool get isResolved => resolvedAt != null;
}

/// Emergency SOS.
///
/// The sender's phone, without needing the vault unlocked: finds its location,
/// prepares a text to the Medical ID emergency contacts (who don't need
/// Anchor), offers a call to 112, and shows the Medical ID for bystanders.
/// Once unlocked it also alerts every family group it holds a key for,
/// through the encrypted group activity stream, then keeps sending location
/// updates until the user marks themself safe.
///
/// The family's phones: receive the alert live (Realtime), show it full
/// screen with a map link, a call button and the medical details.
class SosService extends ChangeNotifier {
  static final SosService _instance = SosService._internal();
  factory SosService() => _instance;
  SosService._internal();

  // ---------------------------------------------------- replaceable in tests
  static Future<SosLocation?> Function() locate = _deviceLocation;
  static Stream<SosLocation> Function() track = _deviceTrack;
  static Future<bool> Function(Uri uri) open = (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

  /// Shows an incoming alert full screen. Set by the app shell.
  static void Function(SosAlert alert)? onIncomingAlert;

  /// Minimum gap between location updates sent to the family.
  static Duration updateEvery = const Duration(seconds: 20);

  SupabaseClient get _db => Supabase.instance.client;

  // ------------------------------------------------------------ my own SOS
  bool _active = false;
  DateTime? _startedAt;
  SosLocation? _lastLocation;
  final List<String> _alertedGroupIds = [];
  StreamSubscription<SosLocation>? _tracking;
  DateTime? _lastSentUpdate;

  bool get isActive => _active;
  DateTime? get startedAt => _startedAt;
  SosLocation? get lastLocation => _lastLocation;
  List<String> get alertedGroupIds => List.unmodifiable(_alertedGroupIds);
  bool get familyAlerted => _alertedGroupIds.isNotEmpty;

  /// Starts an SOS on this phone: location first, then live tracking.
  Future<SosLocation?> start() async {
    _active = true;
    _startedAt ??= DateTime.now();
    notifyListeners();
    try {
      _lastLocation = await locate() ?? _lastLocation;
    } catch (e) {
      debugPrint('SOS location notice: $e');
    }
    notifyListeners();
    _tracking ??= track().listen(_onMove, onError: (Object e) => debugPrint('SOS tracking notice: $e'));
    return _lastLocation;
  }

  void _onMove(SosLocation loc) {
    _lastLocation = loc;
    notifyListeners();
    final last = _lastSentUpdate;
    if (familyAlerted && (last == null || DateTime.now().difference(last) >= updateEvery)) {
      _lastSentUpdate = DateTime.now();
      _sendToFamily('SOS_UPDATE', {'location': loc.toJson()});
    }
  }

  /// Alerts every family group this phone holds a key for. Needs the vault
  /// unlocked (the alert is encrypted with each group's key). Returns the
  /// names of the groups alerted.
  Future<List<String>> alertFamily() async {
    if (!KeyHierarchyManager().isVaultUnlocked) throw StateError('Unlock Anchor to alert your family.');
    final groups = GroupService();
    if (!groups.isLoaded) await groups.load();
    final targets = groups.groups.where((g) => g.hasKey && !_alertedGroupIds.contains(g.id)).toList();
    final medical = await MedicalIdService.instance.load();
    final payload = {
      'location': _lastLocation?.toJson(),
      'medical': medical?.toJson(),
      'phone': CurrentUser.mobile.isEmpty ? null : CurrentUser.mobile,
    };
    for (final g in targets) {
      await ActivityService().record(g.id, 'SOS_ALERT', itemType: 'SOS', title: jsonEncode(payload));
      _alertedGroupIds.add(g.id);
    }
    _lastSentUpdate = DateTime.now();
    notifyListeners();
    return [for (final id in _alertedGroupIds) groups.groupById(id)?.name ?? 'a group'];
  }

  Future<void> _sendToFamily(String action, Map<String, dynamic> payload) async {
    for (final id in List.of(_alertedGroupIds)) {
      await ActivityService().record(id, action, itemType: 'SOS', title: jsonEncode(payload));
    }
  }

  /// Ends the SOS: stops tracking and tells the family "I'm safe".
  Future<void> resolve() async {
    await _tracking?.cancel();
    _tracking = null;
    if (familyAlerted && KeyHierarchyManager().isVaultUnlocked) {
      await _sendToFamily('SOS_RESOLVED', {'location': _lastLocation?.toJson()});
    }
    _active = false;
    _startedAt = null;
    _alertedGroupIds.clear();
    _lastSentUpdate = null;
    notifyListeners();
  }

  // ---------------------------------------------------- texts, calls, links

  /// The SMS / share text: short enough for one or two SMS.
  static String messageText({required String name, SosLocation? location, MedicalId? medical}) {
    final who = name.trim().isEmpty ? 'me' : name.trim();
    final parts = <String>[
      'SOS from $who: I need help.',
      if (location != null)
        'My location: ${location.mapsUrl} (±${location.accuracy.round()} m)'
      else
        'My location is unavailable.',
      if (medical != null && medical.bloodGroup.isNotEmpty) 'Blood group: ${medical.bloodGroup}.',
      if (medical != null && medical.allergies.isNotEmpty) 'Allergies: ${medical.allergies}.',
      if (medical != null && medical.conditions.isNotEmpty) 'Conditions: ${medical.conditions}.',
      'Sent with Anchor.',
    ];
    return parts.join(' ');
  }

  /// Phone numbers from the Medical ID and the vault's emergency contacts,
  /// without duplicates (compared by digits).
  static List<String> contactPhones(MedicalId? medical, [List<EmergencyContact> vault = const []]) {
    final seen = <String>{};
    final phones = <String>[];
    for (final raw in [...?medical?.contacts.map((c) => c.phone), ...vault.map((c) => c.phone)]) {
      final phone = raw.replaceAll(RegExp(r'[^0-9+]'), '');
      final digits = phone.replaceAll('+', '');
      if (digits.length < 6) continue;
      final tail = digits.length > 10 ? digits.substring(digits.length - 10) : digits;
      if (seen.add(tail)) phones.add(phone);
    }
    return phones;
  }

  /// A message composer addressed to [phones] with [body] filled in.
  static Uri smsUri(List<String> phones, String body, {bool? ios}) {
    final isIos = ios ?? (!kIsWeb && Platform.isIOS);
    final text = Uri.encodeComponent(body);
    if (isIos) {
      // iOS needs this form for several recipients.
      return Uri.parse('sms:/open?addresses=${phones.join(',')}&body=$text');
    }
    return Uri.parse('sms:${phones.join(';')}?body=$text');
  }

  static Uri callUri(String phone) => Uri(scheme: 'tel', path: phone.replaceAll(RegExp(r'[^0-9+]'), ''));

  /// India's single emergency number.
  static const String emergencyNumber = '112';

  // --------------------------------------------------------- incoming alerts

  final Map<String, SosAlert> _incoming = {};

  /// Alerts from the last 24 hours that haven't been resolved, newest first.
  List<SosAlert> get activeAlerts {
    final cutoff = DateTime.now().subtract(const Duration(hours: 24));
    return _incoming.values.where((a) => !a.isResolved && a.startedAt.isAfter(cutoff)).toList()
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  }

  SosAlert? alertByKey(String key) => _incoming[key];

  /// Applies one SOS row from someone else. Returns the alert it belongs to.
  Future<SosAlert?> handleRow(Map<String, dynamic> row) async {
    final action = row['action'] as String?;
    final groupId = row['family_id'] as String?;
    final senderId = row['actor_id'] as String?;
    if (action == null || groupId == null || senderId == null || !action.startsWith('SOS_')) return null;
    if (senderId == CurrentUser.id) return null;

    Map<String, dynamic> payload = const {};
    final detail = row['detail'] as String?;
    if (detail != null) {
      try {
        final clear = await CryptoEngine.openField(detail, GroupService().keyForItem(groupId, row['key_version'] as int?));
        payload = Map<String, dynamic>.from(jsonDecode(clear) as Map);
      } catch (e) {
        debugPrint('SOS decrypt notice: $e');
      }
    }
    final at = DateTime.tryParse('${row['created_at']}') ?? DateTime.now();
    final key = '$senderId|$groupId';
    var alert = _incoming[key];
    if (action == 'SOS_ALERT' || alert == null) {
      final group = GroupService().groupById(groupId);
      var name = row['actor_name'] as String?;
      if (name == null || name.isEmpty) {
        for (final m in group?.members ?? const <GroupMember>[]) {
          if (m.userId == senderId) name = m.name;
        }
      }
      alert = SosAlert(
        senderId: senderId,
        senderName: name?.isNotEmpty == true ? name! : 'A family member',
        groupId: groupId,
        groupName: group?.name ?? 'your group',
        startedAt: at,
      );
      _incoming[key] = alert;
    }
    final loc = SosLocation.fromJson(payload['location']);
    if (loc != null) alert.location = loc;
    if (payload['medical'] is Map) alert.medical = MedicalId.fromJson(Map<String, dynamic>.from(payload['medical'] as Map));
    if (payload['phone'] is String) alert.phone = payload['phone'] as String;
    if (action == 'SOS_RESOLVED') alert.resolvedAt = at;
    if (action == 'SOS_ALERT') alert.resolvedAt = null;
    notifyListeners();
    return alert;
  }

  /// Rebuilds alerts from the last 24 hours, e.g. after unlocking.
  Future<void> loadRecent() async {
    final uid = CurrentUser.id;
    if (uid == null) return;
    final since = DateTime.now().toUtc().subtract(const Duration(hours: 24)).toIso8601String();
    final rows = await _db
        .from('group_activity')
        .select()
        .inFilter('action', ['SOS_ALERT', 'SOS_UPDATE', 'SOS_RESOLVED'])
        .gt('created_at', since)
        .neq('actor_id', uid)
        .order('created_at', ascending: true);
    for (final row in rows) {
      await handleRow(row);
    }
  }

  /// Clears per-user state, e.g. on sign-out.
  Future<void> reset() async {
    await _tracking?.cancel();
    _tracking = null;
    _active = false;
    _startedAt = null;
    _lastLocation = null;
    _alertedGroupIds.clear();
    _incoming.clear();
    notifyListeners();
  }

  // ----------------------------------------------------------- device GPS

  static Future<bool> _locationAllowed() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) permission = await Geolocator.requestPermission();
    return permission == LocationPermission.whileInUse || permission == LocationPermission.always;
  }

  static SosLocation _fromPosition(Position p) =>
      SosLocation(lat: p.latitude, lng: p.longitude, accuracy: p.accuracy, at: p.timestamp.toUtc());

  static Future<SosLocation?> _deviceLocation() async {
    if (!await _locationAllowed()) return null;
    try {
      final p = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 10));
      return _fromPosition(p);
    } catch (_) {
      final last = await Geolocator.getLastKnownPosition();
      return last == null ? null : _fromPosition(last);
    }
  }

  static Stream<SosLocation> _deviceTrack() async* {
    if (!await _locationAllowed()) return;
    yield* Geolocator.getPositionStream(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 15),
    ).map(_fromPosition);
  }
}
