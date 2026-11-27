import 'dart:convert';
import 'dart:typed_data';

import 'package:anchor/core/security/crypto_engine.dart';
import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

const _password = 'first-master-pass';

void main() {
  final manager = KeyHierarchyManager();
  late FakeSupabaseServer server;
  late String recoveryKey;
  late List<int> originalVek;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
  });

  // Tests run in order and share one device keychain and one fake server.
  test('creating a vault returns a real 32-character recovery key stored in Supabase', () async {
    recoveryKey = (await manager.setupNewVault(_password))!;
    originalVek = await manager.activeVek!.extractBytes();

    expect(RegExp(r'^([A-Z2-7]{4}-){7}[A-Z2-7]{4}$').hasMatch(recoveryKey), isTrue);
    final row = server.table('recovery_metadata').single;
    expect(row['user_id'], atharva.id);
    // Neither the key nor the vault key is stored in the clear.
    final stored = jsonEncode(row);
    expect(stored.contains(recoveryKey.replaceAll('-', '')), isFalse);
    expect(stored.contains(base64Url.encode(originalVek)), isFalse);
    // Unlike the old fake key, it is not derived from the (public) salt.
    final salt = server.table('user_keys').single['kdf_salt'] as String;
    expect(recoveryKey.contains(salt.substring(0, 4).toUpperCase()), isFalse);
  });

  test('a wrong recovery key is rejected and changes nothing', () async {
    manager.lockVault();
    expect(await manager.recoverWithKey('AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH', 'new-password-1'), isFalse);
    expect(manager.isVaultUnlocked, isFalse);
    expect(await manager.unlockVault(_password), isTrue);
    manager.lockVault();
  });

  test('the recovery key recovers the same vault key and sets a new master password', () async {
    // Typed in lower case with spaces instead of dashes still works.
    final typed = recoveryKey.toLowerCase().replaceAll('-', ' ');
    expect(await manager.recoverWithKey(typed, 'recovered-pass-9'), isTrue);
    expect(await manager.activeVek!.extractBytes(), originalVek);

    manager.lockVault();
    expect(await manager.unlockVault(_password), isFalse, reason: 'old password must stop working');
    expect(await manager.unlockVault('recovered-pass-9'), isTrue);
    expect(await manager.activeVek!.extractBytes(), originalVek);
  });

  test('changing the master password needs the current one and keeps the vault key', () async {
    expect(await manager.changeMasterPassword('wrong-current', 'another-pass-7'), isFalse);
    expect(await manager.changeMasterPassword('recovered-pass-9', 'another-pass-7'), isTrue);
    manager.lockVault();
    expect(await manager.unlockVault('recovered-pass-9'), isFalse);
    expect(await manager.unlockVault('another-pass-7'), isTrue);
    expect(await manager.activeVek!.extractBytes(), originalVek);
  });

  test('the recovery key still works after a master password change', () async {
    manager.lockVault();
    expect(await manager.recoverWithKey(recoveryKey, 'final-pass-123'), isTrue);
    expect(await manager.activeVek!.extractBytes(), originalVek);
  });

  test('generating a new recovery key invalidates the old one', () async {
    final newKey = await manager.createRecoveryKey();
    expect(newKey, isNot(recoveryKey));
    expect(server.table('recovery_metadata'), hasLength(1));
    manager.lockVault();
    expect(await manager.recoverWithKey(recoveryKey, 'x-password-1'), isFalse);
    expect(await manager.recoverWithKey(newKey, 'x-password-1'), isTrue);
  });

  test('wiping local keys removes this user\'s keys from the device', () async {
    await manager.wipeLocalKeys();
    final all = await const FlutterSecureStorage().readAll();
    expect(all.keys.where((k) => k.endsWith(atharva.id)), isEmpty);
    expect(manager.isVaultUnlocked, isFalse);
  });

  test('keys held in memory are never handed to a different signed-in user', () async {
    expect(await manager.hasExistingVault(), isTrue, reason: 're-downloads the keys wiped from the device');
    expect(await manager.unlockVault('x-password-1'), isTrue);
    await manager.ensureIdentity();
    final atharvaPublic = manager.identityPublicKey;
    expect(manager.isVaultUnlocked, isTrue);

    await switchUserTo(otherUser); // a different account, without locking first
    expect(manager.isVaultUnlocked, isFalse);
    expect(manager.activeVek, isNull);
    expect(manager.identity, isNull);

    await manager.setupNewVault('other-user-pass');
    await manager.ensureIdentity();
    expect(manager.identityPublicKey, isNot(atharvaPublic), reason: 'the new user gets their own identity');
    await switchUserTo(atharva);
  });

  group('file encryption', () {
    test('round-trips and detects tampering', () async {
      final key = await CryptoEngine.generateVaultEncryptionKey();
      final clear = Uint8List.fromList(List.generate(5000, (i) => i % 251));
      final enc = await CryptoEngine.encryptBytes(clear, key);
      expect(enc.sealed.length, clear.length + 16);
      expect(await CryptoEngine.decryptBytes(enc.sealed, enc.nonce, key), clear);

      final tampered = Uint8List.fromList(enc.sealed)..[10] ^= 1;
      expect(() => CryptoEngine.decryptBytes(tampered, enc.nonce, key), throwsA(anything));

      final otherKey = await CryptoEngine.generateVaultEncryptionKey();
      expect(() => CryptoEngine.decryptBytes(enc.sealed, enc.nonce, otherKey), throwsA(anything));
    });
  });
}
