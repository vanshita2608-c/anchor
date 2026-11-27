import 'dart:io';

import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:anchor/features/auth/auth_screen.dart';
import 'package:anchor/features/auth/master_password_screen.dart';
import 'package:anchor/features/dashboard/dashboard_screen.dart';
import 'package:anchor/features/documents/documents_screen.dart';
import 'package:anchor/features/emergency/emergency_screen.dart';
import 'package:anchor/features/passwords/passwords_screen.dart';
import 'package:anchor/features/profile/profile_screen.dart';
import 'package:anchor/features/security/security_screen.dart';
import 'package:anchor/shared/widgets/anchor_nav_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

/// Strings from the old hardcoded sample data that must never reach a new user.
const _foreignData = [
  'Vanshita',
  'vanshita',
  'Shah',
  'J82930192',
  'Rajesh',
  'Malhotra',
  'Bandra',
  'Netflix (Family Plan)',
  '24 Items',
  '18 Saved',
  '24 Documents',
  '18 Passwords',
  '92% Health',
];

List<String> _allVisibleText(WidgetTester tester) {
  return tester
      .widgetList<Text>(find.byType(Text, skipOffstage: false))
      .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
      .toList();
}

void _expectNoForeignData(WidgetTester tester) {
  for (final text in _allVisibleText(tester)) {
    for (final bad in _foreignData) {
      expect(text.contains(bad), isFalse, reason: 'Found "$bad" in "$text"');
    }
  }
}

Future<void> _pump(WidgetTester tester, Widget screen) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: screen));
  await tester.pump();
}

void main() {
  late FakeSupabaseServer server;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
    // Every screen here is only reachable with an unlocked vault.
    await KeyHierarchyManager().setupNewVault('atharva-master-123');
  });

  test('signed-in user is the fake Atharva account', () {
    expect(Supabase.instance.client.auth.currentUser?.email, atharva.email);
  });

  testWidgets('dashboard greets the signed-in user, not Vanshita', (tester) async {
    await _pump(tester, const DashboardScreen());
    expect(find.textContaining('Atharva'), findsWidgets);
    expect(find.textContaining('Personal • only you'), findsOneWidget);
    expect(find.text('Create one'), findsOneWidget, reason: 'no family groups yet');
    expect(find.text('No activity yet'), findsOneWidget);
    _expectNoForeignData(tester);
  });

  testWidgets('documents screen starts empty', (tester) async {
    await _pump(tester, const DocumentsScreen());
    expect(find.text('No documents in All'), findsOneWidget);
    _expectNoForeignData(tester);
  });

  testWidgets('passwords screen starts empty', (tester) async {
    await _pump(tester, const PasswordsScreen());
    expect(find.text('No passwords saved yet'), findsOneWidget);
    _expectNoForeignData(tester);
  });

  testWidgets('emergency screen starts with no contacts', (tester) async {
    await _pump(tester, const EmergencyScreen());
    expect(find.textContaining('No emergency contacts yet'), findsOneWidget);
    _expectNoForeignData(tester);
  });

  testWidgets('profile shows the signed-in user details', (tester) async {
    await _pump(tester, const ProfileScreen());
    expect(find.text('Atharva Shewale'), findsOneWidget);
    expect(find.text(atharva.email), findsOneWidget);
    expect(find.text('@atharva_s • +91 90000 11111'), findsOneWidget);
    _expectNoForeignData(tester);
  });

  testWidgets('security audit trail shows only this user\'s real events', (tester) async {
    server.table('audit_logs').addAll([
      {'id': 'a1', 'user_id': atharva.id, 'action': 'VAULT_UNLOCKED', 'created_at': DateTime.now().toUtc().toIso8601String()},
      {'id': 'a2', 'user_id': otherUser.id, 'action': 'PASSWORD_COPIED', 'created_at': DateTime.now().toUtc().toIso8601String()},
    ]);
    addTearDown(() => server.table('audit_logs').clear());
    await tester.runAsync(() async {
      await _pump(tester, const SecurityScreen());
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    expect(find.text('Vault Unlocked'), findsOneWidget);
    expect(find.text('Password Copied'), findsNothing);
    _expectNoForeignData(tester);
  });

  testWidgets('no tab of the main app shows Vanshita data', (tester) async {
    await _pump(tester, const AnchorNavShell());
    for (final label in ['Vault', 'Family', 'Security', 'Profile', 'Home']) {
      await tester.tap(find.text(label).last);
      await tester.pump();
      _expectNoForeignData(tester);
    }
  });

  testWidgets('failed sign-in stays on the login screen', (tester) async {
    await _pump(tester, const AuthScreen());
    await tester.enterText(find.widgetWithText(TextField, 'Email Address'), 'atharva@example.com');
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'wrong-password');

    // The test HTTP client answers every request with 400, i.e. a failed login.
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(ElevatedButton, 'Sign In'));
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump();

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(find.byType(MasterPasswordScreen), findsNothing);
  });

  test('(setup) create a vault and save a document expiring in 10 days', () async {
    await VaultRepository().addDocument(
      title: 'Car Insurance',
      category: 'Financial & Legal',
      idNumber: 'POL-777',
      expiryDate: DateTime.now().add(const Duration(days: 10)),
    );
    await VaultRepository().addPassword(
      websiteTitle: 'Test Service',
      username: 'test@example.com',
      password: 'Str0ng!Passw0rd',
      category: 'Accounts',
    );
    await VaultRepository().addEmergencyContact(name: 'Test Contact', relationship: 'Sibling', phone: '100');
  });

  testWidgets('saved documents appear on the dashboard and in the vault', (tester) async {
    await _pump(tester, const DashboardScreen());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(find.text('1 Item'), findsOneWidget);
    expect(find.text('1 Document'), findsOneWidget);
    expect(find.text('1 Password'), findsOneWidget);
    expect(find.text('1 Saved'), findsOneWidget);
    expect(find.text('1 Contact'), findsOneWidget);
    expect(find.text('100% Health'), findsOneWidget);
    expect(find.text('Expiring Soon (1)'), findsOneWidget);
    expect(find.text('Car Insurance'), findsOneWidget);
    expect(find.text('Document Added'), findsOneWidget);

    await _pump(tester, const DocumentsScreen());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(find.text('Car Insurance'), findsOneWidget);
    expect(find.textContaining('POL-777'), findsOneWidget);
    expect(find.text('Alert'), findsOneWidget);
  });

  testWidgets('the four Home boxes are the same size at phone width in the real font', (tester) async {
    await tester.runAsync(() async {
      final loader = FontLoader('Plus Jakarta Sans');
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
        final bytes = File('assets/fonts/PlusJakartaSans-$weight.ttf').readAsBytesSync();
        loader.addFont(Future.value(ByteData.view(bytes.buffer)));
      }
      await loader.load();
    });
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();

    Size sizeOf(String title) => tester.getSize(find.byKey(ValueKey('metric-$title'), skipOffstage: false));
    final expected = sizeOf('Documents');
    for (final title in ['Passwords', 'Family Groups', 'Emergency']) {
      expect(sizeOf(title), expected, reason: title);
    }
    expect(tester.takeException(), isNull);
  });
}
