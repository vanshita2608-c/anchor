// End-to-end walk through the whole app on a device or simulator:
//
//   flutter drive -d <simulator id> \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/app_e2e_test.dart
//
// The app runs for real (widgets, iOS Keychain, AES-256-GCM, PBKDF2), but
// Supabase is replaced by the in-memory FakeSupabaseServer, so no real
// account, email or data is created. Screenshots go to build/e2e_screenshots.
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/breach_check_service.dart';
import 'package:anchor/core/services/screenshot_guard.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:anchor/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../test/helpers/fake_session.dart';
import '../test/helpers/fake_supabase_server.dart';
import 'package:anchor/core/services/activity_service.dart';
import 'package:anchor/core/services/sos_service.dart';

class _MemoryLocalStorage extends LocalStorage {
  String? _session;
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => _session != null;
  @override
  Future<String?> accessToken() async => _session;
  @override
  Future<void> persistSession(String s) async => _session = s;
  @override
  Future<void> removePersistedSession() async => _session = null;
}

class _MemoryAsyncStorage extends GotrueAsyncStorage {
  final _items = <String, String>{};
  @override
  Future<String?> getItem({required String key}) async => _items[key];
  @override
  Future<void> setItem({required String key, required String value}) async => _items[key] = value;
  @override
  Future<void> removeItem({required String key}) async => _items.remove(key);
}

/// A fresh user id every run, so the simulator Keychain never holds a vault for it.
String _randomUuid() {
  final r = Random.secure();
  String hex(int n) => List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
  return '${hex(8)}-${hex(4)}-4${hex(3)}-a${hex(3)}-${hex(12)}';
}

Future<Uint8List> _samplePng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(600, 380);
  canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(24)), Paint()..color = const Color(0xFF0E2A47));
  canvas.drawCircle(const Offset(110, 190), 60, Paint()..color = const Color(0xFF2BB5A0));
  for (var i = 0; i < 4; i++) {
    canvas.drawRect(Rect.fromLTWH(210, 120.0 + i * 40, 320 - i * 50, 16), Paint()..color = Colors.white70);
  }
  final image = await recorder.endRecording().toImage(size.width.toInt(), size.height.toInt());
  return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late FakeSupabaseServer server;
  final userIds = <String, String>{};

  const email = 'riya.mehta@example.com';
  const loginPassword = 'Riya-login-2026';
  const masterPassword = 'Correct-Horse-42';
  const changedMasterPassword = 'Battery-Staple-77';
  const recoveredMasterPassword = 'Recovered-Pass-11';

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 400));
    await binding.takeScreenshot(name);
    // Also render Flutter's own frame to Documents/e2e_shots, as the platform
    // screenshot can come back blank on some simulators.
    try {
      final view = tester.binding.renderViews.first;
      final layer = view.debugLayer! as OffsetLayer;
      // The root layer is already in physical pixels.
      final image = await layer.toImage(Offset.zero & (view.size * view.flutterView.devicePixelRatio));
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/e2e_shots')..createSync(recursive: true);
      File('${dir.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    } catch (e) {
      debugPrint('E2E frame capture notice: $e');
    }
  }

  /// Pumps frames until [finder] matches (the app has spinners, so pumpAndSettle never settles).
  Future<void> waitFor(WidgetTester tester, Finder finder, {Duration timeout = const Duration(seconds: 40)}) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().isNotEmpty) return;
    }
    final visible = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? t.textSpan?.toPlainText()).join(' | ');
    debugPrint('E2E-VISIBLE: $visible');
    await binding.takeScreenshot('zz_timeout');
    throw TestFailure('Timed out waiting for $finder. Visible: $visible');
  }

  Future<void> waitGone(WidgetTester tester, Finder finder) async {
    final end = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().isEmpty) return;
    }
    throw TestFailure('Still showing $finder');
  }

  Future<void> settle(WidgetTester tester, [int ms = 600]) async {
    for (var i = 0; i < ms ~/ 50; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> tapWidget(WidgetTester tester, Finder f) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(tester, 300);
    await tester.ensureVisible(f);
    await settle(tester, 300);
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> tapText(WidgetTester tester, String text, {bool last = false}) async {
    await tapWidget(tester, last ? find.text(text).last : find.text(text));
  }

  Future<void> enter(WidgetTester tester, String label, String value) async {
    final f = find.widgetWithText(TextField, label).last;
    await tester.ensureVisible(f);
    await tester.tap(f, warnIfMissed: false);
    await settle(tester, 200);
    await tester.enterText(f, value);
    await settle(tester, 200);
    final field = tester.widget<TextField>(f);
    if (field.controller != null && field.controller!.text != value) {
      throw TestFailure('Typing into "$label" did not stick');
    }
  }

  Future<void> tapNav(WidgetTester tester, String label) async {
    await tester.tap(find.descendant(of: find.byType(BottomNavigationBar), matching: find.text(label)));
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.pageBack();
    await settle(tester);
  }

  Future<void> closeSheet(WidgetTester tester) async {
    await tester.tapAt(const Offset(200, 80));
    await settle(tester);
  }

  setUpAll(() async {
    ScreenshotGuard.install();
    // Breach checks answered locally, so the test never touches the network:
    // "1234" is reported as leaked, everything else as clean.
    final leaked = sha1.convert(utf8.encode('1234')).toString().toUpperCase();
    BreachCheckService.instance = BreachCheckService(
      client: MockClient((request) async => http.Response(
            request.url.path.endsWith(leaked.substring(0, 5)) ? '${leaked.substring(5)}:2345678' : '',
            200,
          )),
    );
    dotenv.loadFromString(envString: 'SUPABASE_URL=https://e2e-fake.supabase.co\nSUPABASE_ANON_KEY=fake-anon-key\nGEMINI_API_KEY=');
    server = FakeSupabaseServer()
      ..sessionForSignIn = (mail, metadata) {
        final id = userIds.putIfAbsent(mail, _randomUuid);
        final user = FakeUser(
          id: id,
          email: mail,
          fullName: metadata['full_name'] as String? ?? 'User',
          extraMetadata: {...metadata}..remove('full_name'),
        );
        return Map<String, dynamic>.from(jsonDecode(sessionJsonFor(user)) as Map);
      };
    ActivityService.realtimeEnabled = false; // the fake backend has no Realtime socket
    await Supabase.initialize(
      url: 'https://e2e-fake.supabase.co',
      anonKey: 'fake-anon-key',
      httpClient: server.client,
      authOptions: FlutterAuthClientOptions(
        localStorage: _MemoryLocalStorage(),
        pkceAsyncStorage: _MemoryAsyncStorage(),
        autoRefreshToken: false,
        detectSessionInUri: false,
      ),
    );
  });

  testWidgets('full journey: sign-up to account deletion', (tester) async {
    tester.testTextInput.register();
    await tester.pumpWidget(const ProviderScope(child: AnchorApp()));

    // ------------------------------------------------------------- Login
    await waitFor(tester, find.text('Welcome Back'));
    await shot(tester, '01_login');

    await enter(tester, 'Email Address', email);
    await enter(tester, 'Password', 'wrong-password');
    await tapWidget(tester, find.widgetWithText(ElevatedButton, 'Sign In'));
    await waitFor(tester, find.text('Invalid login credentials'));
    await shot(tester, '02_login_wrong_password');

    // ------------------------------------------------------------- Sign up
    await tapText(tester, "Don't have an account? Create Account");
    await enter(tester, 'Full Name', 'Riya Mehta');
    await enter(tester, 'Username (e.g. john_doe)', 'riya_m');
    await enter(tester, 'Phone Number', '+91 98200 12345');
    await enter(tester, 'Email Address', email);
    await enter(tester, 'Password', loginPassword);
    await tester.tap(find.byIcon(Icons.family_restroom));
    await shot(tester, '03_signup_form');
    await tapWidget(tester, find.widgetWithText(ElevatedButton, 'Create Account'));

    // ------------------------------------------------------ Master password
    await waitFor(tester, find.text('Encrypt Vault & Continue'));
    expect(find.textContaining('Use recovery key'), findsNothing, reason: 'no recovery link before a vault exists');
    await enter(tester, 'Set Master Password', 'short');
    await enter(tester, 'Confirm Master Password', 'short');
    await tapText(tester, 'Encrypt Vault & Continue');
    expect(find.text('Master Password should be at least 8 characters.'), findsOneWidget);
    await enter(tester, 'Set Master Password', masterPassword);
    await enter(tester, 'Confirm Master Password', 'Different-Pass-1');
    await tapText(tester, 'Encrypt Vault & Continue');
    expect(find.text('Passwords do not match.'), findsOneWidget);
    await enter(tester, 'Confirm Master Password', masterPassword);
    await shot(tester, '04_set_master_password');
    await tapText(tester, 'Encrypt Vault & Continue');

    await waitFor(tester, find.text('Your Recovery Key'));
    final recoveryKey = tester.widget<SelectableText>(find.byKey(const ValueKey('recovery-key-text'))).data!;
    expect(RegExp(r'^([A-Z2-7]{4}-){7}[A-Z2-7]{4}$').hasMatch(recoveryKey), isTrue);
    await shot(tester, '05_recovery_key');
    await tapText(tester, 'I Have Saved It');

    // ------------------------------------------------------------ Onboarding
    await waitFor(tester, find.text("Let's Set Up Anchor"));
    await shot(tester, '06_welcome');
    await tapText(tester, "Let's Set Up Anchor");
    await waitFor(tester, find.text('Skip'));
    await shot(tester, '07_feature_tour');
    await tapText(tester, 'Skip');
    await waitFor(tester, find.text('Create Your Family Group'));
    await enter(tester, 'Vault Name', 'Mehta Family');
    await shot(tester, '08_create_vault');
    await tapText(tester, 'Create Group & Add Members');

    await waitFor(tester, find.text('Build Your Family Vault'));
    await tapText(tester, 'Add Another Member');
    await enter(tester, 'Name', 'Arjun Mehta');
    await enter(tester, 'Email Address', 'not-an-email');
    await tapText(tester, 'Send Invitation');
    expect(find.text('Enter a name and a valid email address.'), findsOneWidget, reason: 'error shown inside the sheet');
    expect(server.table('family_invitations'), isEmpty, reason: 'invalid email must not be saved');
    await enter(tester, 'Email Address', 'arjun@example.com');
    await tapText(tester, 'Send Invitation');
    await waitFor(tester, find.textContaining('arjun@example.com •'));
    await shot(tester, '09_family_members');
    await tapText(tester, 'Complete Setup & Open Dashboard');

    // ------------------------------------------------------------- Dashboard
    await waitFor(tester, find.text('Quick Add & Scan'));
    await waitFor(tester, find.textContaining('Mehta Family • 1 member'));
    expect(find.textContaining('Riya'), findsWidgets);
    await shot(tester, '10_dashboard_empty');

    // ------------------------------------------------------------- Passwords
    await tapText(tester, 'Password');
    await waitFor(tester, find.text('Password Vault'));
    Future<void> addPassword(String service, String user, String? password, String category, {bool leaked = false}) async {
      await tapText(tester, 'Add Password', last: true);
      await waitFor(tester, find.text('Save Password to Vault'));
      await enter(tester, 'Service Name (e.g. Netflix, Wi-Fi)', service);
      await enter(tester, 'Username / Email', user);
      if (password == null) {
        await tapText(tester, 'Generate Secure');
      } else {
        await enter(tester, 'Password', password);
      }
      await tester.tap(find.descendant(of: find.byType(DropdownButtonFormField<String>).first, matching: find.text('OTT & Entertainment')));
      await settle(tester);
      await tester.tap(find.text(category).last);
      await settle(tester);
      if (service == 'Home Wi-Fi') {
        expect(find.byKey(const ValueKey('crack-time')), findsOneWidget, reason: 'live strength meter');
        await shot(tester, '11_add_password_form');
      }
      await tapText(tester, 'Save Password to Vault');
      if (leaked) {
        await waitFor(tester, find.text('This password has been leaked'));
        await shot(tester, '11b_leaked_password_warning');
        await tapText(tester, 'Save Anyway');
      }
      await waitFor(tester, find.text(service));
    }

    await addPassword('Home Wi-Fi', 'MehtaHome_5G', null, 'Wi-Fi');
    await addPassword('Netflix', 'riya@example.com', '1234', 'OTT & Entertainment', leaked: true);
    expect(find.text('Weak'), findsOneWidget);
    expect(find.text('Strong'), findsOneWidget);
    await shot(tester, '12_password_list');

    // Stored encrypted: the weak password never appears in Supabase.
    expect(jsonEncode(server.table('password_items')).contains('"1234"'), isFalse);

    await tapText(tester, 'Netflix');
    await waitFor(tester, find.byKey(const ValueKey('password-value')));
    await tester.tap(find.byTooltip('Reveal'));
    await waitFor(tester, find.text('1234'));
    await shot(tester, '13_password_revealed');
    await tapWidget(tester, find.byKey(const ValueKey('server-view-password')));
    await waitFor(tester, find.text('What the Server Sees'));
    await waitFor(tester, find.textContaining('enc1:'));
    await shot(tester, '13b_server_view');
    await closeSheet(tester);
    await tapText(tester, 'Delete Password');
    await tapText(tester, 'Delete', last: true);
    await waitGone(tester, find.text('Netflix'));
    await back(tester);

    // ------------------------------------------------------------- Documents
    await tapText(tester, 'Document');
    await waitFor(tester, find.text('Document Vault'));
    await tester.tap(find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.add)).last);
    await settle(tester);
    await shot(tester, '14_add_document_options');
    await tapText(tester, 'Enter Document Details Manually');
    await enter(tester, 'Document Title (e.g. Passport)', 'Passport');
    await enter(tester, 'ID / Reference Number', 'P1234567');
    await tapText(tester, 'Expiry Date (Optional)');
    await tapText(tester, 'OK');
    await shot(tester, '15_add_document_form');
    await tapText(tester, 'Save to Vault');
    await waitFor(tester, find.text('Passport'));
    expect(find.text('Alert'), findsOneWidget, reason: 'expires today, so it is flagged');
    expect(jsonEncode(server.table('document_metadata')).contains('P1234567'), isFalse, reason: 'ID number is encrypted');

    // A scanned document with its original file (the image picker is native UI,
    // so the file is added through the same repository call the scan flow uses).
    final png = await _samplePng();
    await tester.runAsync(() => VaultRepository().addDocument(
          title: 'Health Insurance Card',
          category: 'Medical',
          holderName: 'Riya Mehta',
          idNumber: 'HIC-99812',
          fileBytes: png,
          mimeType: 'image/png',
        ));
    await waitFor(tester, find.text('Health Insurance Card'));
    final storedFile = server.storage.values.single;
    expect(storedFile.length, png.length + 16);
    expect(storedFile.sublist(1, 4), isNot(utf8.encode('PNG')), reason: 'storage holds ciphertext, not the image');
    await shot(tester, '16_document_list');

    await tapText(tester, 'Health Insurance Card');
    await waitFor(tester, find.text('Decrypt File'));
    await shot(tester, '17_document_details');
    await tapWidget(tester, find.byKey(const ValueKey('server-view-document')));
    await waitFor(tester, find.text('What the Server Sees'));
    await waitFor(tester, find.textContaining('enc1:'));
    await shot(tester, '17b_server_view_document');
    await closeSheet(tester);
    await tapText(tester, 'Decrypt File');
    await waitFor(tester, find.byType(InteractiveViewer));
    await shot(tester, '18_decrypted_image');
    await back(tester);

    await tapText(tester, 'Passport');
    await tapText(tester, 'Delete Document');
    await tapText(tester, 'Delete', last: true);
    await waitGone(tester, find.text('Passport'));
    await back(tester);

    // --------------------------------------------------- Alerts and search
    await waitFor(tester, find.text('1 Document'));
    await shot(tester, '19_dashboard_with_items');

    // Family activity: our own group changes, with decrypted titles.
    await tapWidget(tester, find.byKey(const ValueKey('open-activity')));
    await waitFor(tester, find.textContaining('You added the password'));
    await shot(tester, '19a_family_activity');
    await back(tester);
    // iOS reports a screenshot -> warning + audit entry.
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'anchor/screen_events',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('screenshot')),
      (_) {},
    );
    await waitFor(tester, find.byKey(const ValueKey('screenshot-warning')));
    await shot(tester, '19b_screenshot_detected');
    await settle(tester, 300);
    await tapWidget(tester, find.byKey(const ValueKey('open-alerts')));
    expect(find.text('Expiry Alerts'), findsOneWidget);
    await closeSheet(tester);

    await tapWidget(tester, find.byKey(const ValueKey('open-search')));
    await waitFor(tester, find.text('Search Vault'));
    await tester.enterText(find.byType(TextField), 'wi-fi');
    await settle(tester);
    expect(find.text('Home Wi-Fi'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'insurance riya');
    await settle(tester);
    expect(find.text('Health Insurance Card'), findsOneWidget);
    await shot(tester, '20_search');
    await back(tester);

    // ------------------------------------------------------------- Emergency
    await tapWidget(tester, find.text('Emergency').first);
    await waitFor(tester, find.text('Emergency Contacts'));
    await tapWidget(tester, find.byIcon(Icons.add_circle_outline));
    await enter(tester, 'Full Name', 'Dr. Kavita Rao');
    await enter(tester, 'Relationship / Role', 'Family Doctor');
    await enter(tester, 'Phone Number', '+91 98111 22233');
    await tapText(tester, 'Save Contact');
    await waitFor(tester, find.text('Dr. Kavita Rao'));
    await tapWidget(tester, find.text('Share Personal Banking Credentials'));
    await shot(tester, '21_emergency');
    await tapWidget(tester, find.byTooltip('Remove'));
    await tapText(tester, 'Remove', last: true);
    await waitGone(tester, find.text('Dr. Kavita Rao'));

    // Medical ID
    await tapWidget(tester, find.byKey(const ValueKey('open-medical-id')));
    await tapText(tester, 'Create Medical ID');
    await waitFor(tester, find.text('Edit Medical ID'));
    await tapWidget(tester, find.descendant(of: find.byKey(const ValueKey('medical-blood-field')), matching: find.text('Not set')));
    await tapWidget(tester, find.text('O+').last);
    await enter(tester, 'Allergies', 'Penicillin');
    await enter(tester, 'Medications', 'Salbutamol inhaler');
    await tapText(tester, 'Save Medical ID');
    await waitFor(tester, find.byKey(const ValueKey('medical-blood-group')));
    expect(find.byKey(const ValueKey('medical-id-qr')), findsOneWidget);
    await shot(tester, '21b_medical_id');
    await back(tester);

    // ------------------------------------------------------------- SOS
    // Fake GPS and link opening: the simulator would stop at a permission prompt.
    final opened = <Uri>[];
    SosService.locate = () async => SosLocation(lat: 19.0761, lng: 72.8775, accuracy: 9, at: DateTime.now().toUtc());
    SosService.track = () => const Stream.empty();
    SosService.open = (uri) async {
      opened.add(uri);
      return true;
    };
    await tester.ensureVisible(find.byKey(const ValueKey('hold-sos')));
    await settle(tester);
    await shot(tester, '21c_emergency_sos');
    await tapWidget(tester, find.byKey(const ValueKey('sos-shortcut-setup')));
    await waitFor(tester, find.byKey(const ValueKey('sos-test')));
    await shot(tester, '21d_back_tap_setup');
    await tapWidget(tester, find.byKey(const ValueKey('sos-test')));
    await waitFor(tester, find.byKey(const ValueKey('sos-countdown')));
    await shot(tester, '21e_sos_countdown');
    await tapWidget(tester, find.byKey(const ValueKey('sos-cancel')));
    await waitGone(tester, find.byKey(const ValueKey('sos-countdown')));
    expect(SosService().isActive, isFalse, reason: 'cancelled before anything was sent');

    await tester.ensureVisible(find.byKey(const ValueKey('hold-sos')));
    final hold = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('hold-sos'))));
    await settle(tester, 2600);
    await hold.up();
    await waitFor(tester, find.byKey(const ValueKey('sos-active')));
    await waitFor(tester, find.textContaining('Alerted Mehta Family'));
    expect(server.table('group_activity').where((r) => r['action'] == 'SOS_ALERT'), hasLength(1));
    await shot(tester, '21f_sos_active');
    await tapWidget(tester, find.byKey(const ValueKey('sos-call')));
    expect(opened.last.toString(), 'tel:112');
    await tester.dragUntilVisible(find.byKey(const ValueKey('sos-safe')), find.byType(ListView).last, const Offset(0, -300));
    await tapWidget(tester, find.byKey(const ValueKey('sos-safe')));
    await tapText(tester, "I'm Safe", last: true);
    await waitGone(tester, find.byKey(const ValueKey('sos-active')));
    expect(server.table('group_activity').last['action'], 'SOS_RESOLVED');
    await back(tester);

    // ------------------------------------------------------------- Tabs
    await tapNav(tester, 'Vault');
    await tapText(tester, 'Passwords', last: true);
    await waitFor(tester, find.text('Home Wi-Fi'));
    await shot(tester, '22_vault_tab_passwords');

    await tapNav(tester, 'Family');
    await waitFor(tester, find.textContaining('1 invited'));
    await shot(tester, '23_family_tab');
    await tapText(tester, 'Mehta Family');
    await waitFor(tester, find.text('Invited'));
    await shot(tester, '23b_group_detail');

    // QR invite: the admin shows a code; typing our own group's code is refused.
    await tapWidget(tester, find.byKey(const ValueKey('qr-invite-button')));
    await waitFor(tester, find.byKey(const ValueKey('create-qr')));
    await shot(tester, '23c_qr_invite_setup');
    await tapWidget(tester, find.byKey(const ValueKey('create-qr')));
    await waitFor(tester, find.byKey(const ValueKey('group-invite-qr')));
    final qrCode = tester.widget<SelectableText>(find.byKey(const ValueKey('qr-invite-code'))).data!;
    expect(qrCode, matches(RegExp(r'^[A-Z2-7]{4}(-[A-Z2-7]{4}){4}$')));
    await shot(tester, '23d_qr_invite_code');
    await back(tester);
    await back(tester);

    await waitFor(tester, find.byKey(const ValueKey('join-qr-button')));
    await tapWidget(tester, find.byKey(const ValueKey('join-qr-button')));
    await waitFor(tester, find.byKey(const ValueKey('join-code-field')));
    await tester.enterText(find.byKey(const ValueKey('join-code-field')), 'not-a-code');
    await tapWidget(tester, find.byKey(const ValueKey('join-button')));
    await waitFor(tester, find.textContaining("isn't an Anchor invitation code"));
    await shot(tester, '23e_join_with_qr');
    await back(tester);

    await tapNav(tester, 'Security');
    await waitFor(tester, find.text('Password Saved'));
    await shot(tester, '24_security_tab');

    await tapWidget(tester, find.byKey(const ValueKey('verify-audit')));
    await waitFor(tester, find.text('Audit Log Intact'));
    await shot(tester, '24b_audit_verified');
    await tapText(tester, 'Done');

    await tapWidget(tester, find.byKey(const ValueKey('split-recovery')));
    await tapText(tester, 'Create Shares');
    await waitFor(tester, find.text('Family Recovery Shares'));
    final shares = [
      for (var i = 0; i < 3; i++) tester.widget<SelectableText>(find.byKey(ValueKey('share-$i'), skipOffstage: false)).data!,
    ];
    expect(shares.every((s) => s.startsWith('ANCHOR-SHARE-')), isTrue);
    await shot(tester, '24c_family_shares');
    await tester.dragUntilVisible(find.text("I've Handed Them Out"), find.byType(ListView).last, const Offset(0, -300));
    await tapText(tester, "I've Handed Them Out");

    await tapText(tester, 'Change Master Password');
    await enter(tester, 'Current Master Password', 'wrong-one');
    await enter(tester, 'New Master Password', changedMasterPassword);
    await enter(tester, 'Confirm New Password', changedMasterPassword);
    await tapText(tester, 'Change Password', last: true);
    await waitFor(tester, find.text('Your current master password is incorrect.'));
    await enter(tester, 'Current Master Password', masterPassword);
    await tapText(tester, 'Change Password', last: true);
    await waitFor(tester, find.text('Master password changed'));

    // ------------------------------------------------------------- Auto-lock
    // Frames stop while the app is paused, so go background -> foreground
    // before pumping again (the same thing a user switching apps does).
    void backgroundAndReturn() {
      for (final st in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused,
          AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(st);
      }
    }

    backgroundAndReturn();
    await waitFor(tester, find.text('Unlock Family Vault'));
    expect(KeyHierarchyManager().isVaultUnlocked, isFalse, reason: 'vault key wiped from memory');
    await settle(tester, 1500);
    await shot(tester, '25_auto_locked');
    // The Medical ID opens from the lock screen without the master password.
    await tapWidget(tester, find.byKey(const ValueKey('lock-medical-id')));
    await waitFor(tester, find.byKey(const ValueKey('medical-blood-group')));
    expect(find.text('Penicillin'), findsOneWidget);
    expect(KeyHierarchyManager().isVaultUnlocked, isFalse);
    await shot(tester, '25b_lock_screen_medical_id');
    await back(tester);
    await enter(tester, 'Master Password', masterPassword);
    await tapText(tester, 'Unlock Vault');
    await waitFor(tester, find.text('Incorrect Master Password. Please try again.'));
    await enter(tester, 'Master Password', changedMasterPassword);
    await tapText(tester, 'Unlock Vault');
    await waitFor(tester, find.text('Quick Add & Scan'));

    // ------------------------------------------------------------- Recovery
    backgroundAndReturn();
    await waitFor(tester, find.text('Unlock Family Vault'));
    await settle(tester, 1500);
    await tapText(tester, 'Forgot master password? Use recovery key');
    await enter(tester, 'Recovery Key', 'AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH');
    await enter(tester, 'New Master Password', recoveredMasterPassword);
    await enter(tester, 'Confirm New Password', recoveredMasterPassword);
    await tapText(tester, 'Recover & Unlock');
    await waitFor(tester, find.text("That recovery key doesn't match this account."));
    // Splitting created a new recovery key, so the original one no longer works...
    await enter(tester, 'Recovery Key', recoveryKey.toLowerCase());
    await tapText(tester, 'Recover & Unlock');
    await waitFor(tester, find.text("That recovery key doesn't match this account."));
    // ...but any 3 of the 5 family shares do.
    await tapText(tester, 'Family shares');
    await enter(tester, 'Paste the shares your family sent', '${shares[2]}\n${shares[0]}');
    await tapText(tester, 'Recover & Unlock');
    await waitFor(tester, find.textContaining('3 different shares are needed'));
    await enter(tester, 'Paste the shares your family sent', shares.join('\n'));
    await shot(tester, '26_recovery_with_family_shares');
    await tapText(tester, 'Recover & Unlock');
    await waitFor(tester, find.text('Quick Add & Scan'));
    // Data encrypted before the recovery still decrypts.
    await tapNav(tester, 'Vault');
    await tapText(tester, 'Documents', last: true);
    await waitFor(tester, find.text('Riya Mehta'));

    // ------------------------------------------- Sign out, sign back in
    await tapNav(tester, 'Profile');
    await waitFor(tester, find.text('Profile & Settings'));
    expect(find.text('Gmail Auto-Reminders'), findsOneWidget);
    await shot(tester, '27_profile');
    await tapWidget(tester, find.byKey(const ValueKey('open-gmail-scan')));
    await waitFor(tester, find.text('How this stays private'));
    await shot(tester, '27b_gmail_scan');
    await back(tester);
    await tapText(tester, 'Replay Anchor Feature Tour');
    await tapText(tester, 'Skip');
    await waitFor(tester, find.text('Profile & Settings'));
    expect(find.text('Create Your Family Group'), findsNothing, reason: 'replaying the tour must not restart vault setup');

    await tapText(tester, 'Sign Out');
    await waitFor(tester, find.text('Welcome Back'));
    await enter(tester, 'Email Address', email);
    await enter(tester, 'Password', loginPassword);
    await tapWidget(tester, find.widgetWithText(ElevatedButton, 'Sign In'));
    await waitFor(tester, find.text('Unlock Family Vault'));
    await settle(tester, 1500);
    await enter(tester, 'Master Password', recoveredMasterPassword);
    await tapText(tester, 'Unlock Vault');
    await waitFor(tester, find.text('Quick Add & Scan'));
    // A fresh sign-in starts in Personal; the group's items are one switch away.
    await waitFor(tester, find.textContaining('Personal • only you'));
    Future<void> switchTo(String space) async {
      await tapWidget(tester, find.byKey(const ValueKey('space-switcher')).first);
      await waitFor(tester, find.text('Switch Space'));
      await tapWidget(tester, find.descendant(of: find.byType(ListTile), matching: find.text(space)).last);
    }

    await switchTo('Mehta Family');
    await waitFor(tester, find.text('1 Document'));

    Future<void> signOut() async {
      await tapNav(tester, 'Profile');
      await tapText(tester, 'Sign Out');
      await waitFor(tester, find.text('Welcome Back'));
    }

    Future<void> signIn(String mail, String login, String master) async {
      await enter(tester, 'Email Address', mail);
      await enter(tester, 'Password', login);
      await tapWidget(tester, find.widgetWithText(ElevatedButton, 'Sign In'));
      await waitFor(tester, find.text('Unlock Family Vault'));
      await settle(tester, 1500);
      await enter(tester, 'Master Password', master);
      await tapText(tester, 'Unlock Vault');
      await waitFor(tester, find.text('Quick Add & Scan'));
    }

    // ------------------------------------- Sharing with a second person (Arjun)
    await signOut();
    await tapText(tester, "Don't have an account? Create Account");
    await enter(tester, 'Full Name', 'Arjun Mehta');
    await enter(tester, 'Email Address', 'arjun@example.com');
    await enter(tester, 'Password', 'Arjun-login-2026');
    await tapWidget(tester, find.widgetWithText(ElevatedButton, 'Create Account'));
    await waitFor(tester, find.text('Encrypt Vault & Continue'));
    await enter(tester, 'Set Master Password', 'Arjun-Master-99');
    await enter(tester, 'Confirm Master Password', 'Arjun-Master-99');
    await tapText(tester, 'Encrypt Vault & Continue');
    await waitFor(tester, find.text('I Have Saved It'));
    await tapText(tester, 'I Have Saved It');
    await waitFor(tester, find.text('Skip Tour & Create Vault'));
    await tapText(tester, 'Skip Tour & Create Vault');
    await waitFor(tester, find.text('Skip for now, use my Personal vault'));
    await tapText(tester, 'Skip for now, use my Personal vault');

    await waitFor(tester, find.textContaining('invited you to Mehta Family'));
    await shot(tester, '30_invitation_received');
    await tapText(tester, 'Accept');
    await waitFor(tester, find.textContaining('You joined Mehta Family'));
    await tapNav(tester, 'Family');
    await waitFor(tester, find.textContaining('waiting for access'));
    await shot(tester, '31_waiting_for_access');

    await tapNav(tester, 'Security');
    await tapText(tester, 'My Safety Code');
    await waitFor(tester, find.byKey(const ValueKey('my-safety-code')));
    final arjunCode = tester.widget<Text>(find.byKey(const ValueKey('my-safety-code'))).data!;
    expect(RegExp(r'^\d{5} \d{5} \d{5} \d{5}$').hasMatch(arjunCode), isTrue);
    await tapText(tester, 'Done');

    // Riya compares codes and grants access.
    await signOut();
    await signIn(email, loginPassword, recoveredMasterPassword);
    await tapNav(tester, 'Family');
    await waitFor(tester, find.textContaining('1 needs access'));
    await tapText(tester, 'Mehta Family');
    await waitFor(tester, find.text('Grant Access'));
    await shot(tester, '32_needs_access');
    await tapText(tester, 'Grant Access');
    await waitFor(tester, find.byKey(const ValueKey('member-safety-code')));
    expect(tester.widget<Text>(find.byKey(const ValueKey('member-safety-code'))).data, arjunCode,
        reason: "Riya's screen shows the same code as Arjun's phone");
    await shot(tester, '33_compare_safety_codes');
    await tapText(tester, 'Codes Match, Grant');
    await waitFor(tester, find.textContaining('Arjun Mehta can now open Mehta Family'));
    await back(tester);

    // Arjun can now decrypt the shared Wi-Fi password.
    await signOut();
    await signIn('arjun@example.com', 'Arjun-login-2026', 'Arjun-Master-99');
    await switchTo('Mehta Family');
    await tapNav(tester, 'Vault');
    await tapText(tester, 'Passwords', last: true);
    await waitFor(tester, find.text('Home Wi-Fi'));
    await tapText(tester, 'Home Wi-Fi');
    await waitFor(tester, find.byKey(const ValueKey('password-value')));
    await tester.tap(find.byTooltip('Reveal'));
    await settle(tester, 1000);
    final revealed = tester.widget<Text>(find.byKey(const ValueKey('password-value'))).data!;
    expect(revealed.length, 20, reason: 'the generated 20-character password, decrypted with the group key');
    expect(revealed.contains('•'), isFalse);
    await shot(tester, '34_member_reads_shared_password');
    await closeSheet(tester);

    await signOut();
    await signIn(email, loginPassword, recoveredMasterPassword);

    // ------------------------------------------------------- Delete account
    await tapNav(tester, 'Profile');
    await tapText(tester, 'Delete Account & Clear Vault');
    await tester.enterText(find.widgetWithText(TextField, 'Type DELETE'), 'DELETE');
    await settle(tester);
    await shot(tester, '28_delete_account');
    await tapText(tester, 'Delete Forever');
    await waitFor(tester, find.text('Welcome Back'));
    await shot(tester, '29_after_delete');

    for (final table in ['documents', 'password_items', 'emergency_contacts', 'family_invitations', 'families', 'family_members', 'family_key_shares']) {
      expect(server.table(table), isEmpty, reason: '$table should be empty after account deletion');
    }
    final riyaId = userIds[email]!;
    for (final table in ['user_keys', 'wrapped_vault_keys', 'recovery_metadata', 'user_public_keys']) {
      expect(server.table(table).where((r) => r['user_id'] == riyaId), isEmpty, reason: "Riya's $table rows should be gone");
      expect(server.table(table).where((r) => r['user_id'] == userIds['arjun@example.com']), isNotEmpty,
          reason: "Arjun's own account is untouched");
    }
    expect(server.storage, isEmpty);
    expect(server.requests.any((r) => r.url.path.endsWith('/rpc/delete_my_account')), isTrue);
  });
}
