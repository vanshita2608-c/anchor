import 'dart:convert';

import 'package:anchor/core/security/crypto_engine.dart';
import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

void main() {
  final manager = KeyHierarchyManager();
  const storage = FlutterSecureStorage();
  late FakeSupabaseServer server;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
  });

  test('new vaults derive the master key with Argon2id', () async {
    await manager.setupNewVault('argon-master-1');
    expect(server.table('user_keys').single['kdf_algorithm'], 'ARGON2ID:m=65536,t=3,p=4');
    expect(await manager.currentKdfParams(), CryptoEngine.currentKdf);
    manager.lockVault();
    expect(await manager.unlockVault('wrong'), isFalse);
    expect(await manager.unlockVault('argon-master-1'), isTrue);
  });

  test('Argon2id and PBKDF2 give different keys, and parameters matter', () async {
    final salt = CryptoEngine.generateSalt();
    final argon = await (await CryptoEngine.deriveMasterKey('pw', salt, CryptoEngine.currentKdf)).extractBytes();
    final pbkdf2 = await (await CryptoEngine.deriveMasterKey('pw', salt, CryptoEngine.legacyKdf)).extractBytes();
    final weaker = await (await CryptoEngine.deriveMasterKey('pw', salt, 'ARGON2ID:m=8192,t=1,p=1')).extractBytes();
    expect(argon, hasLength(32));
    expect(argon, isNot(pbkdf2));
    expect(argon, isNot(weaker));
  });

  test('an old PBKDF2 vault opens and is upgraded to Argon2id on unlock', () async {
    // Re-create the vault the way builds before Argon2id did.
    final vek = manager.activeVek!;
    final vekBytes = await vek.extractBytes();
    final salt = CryptoEngine.generateSalt();
    final kek = await CryptoEngine.deriveKeyFromPassword('legacy-pass-1', salt);
    final box = await CryptoEngine.encryptString(plaintext: base64Url.encode(vekBytes), secretKey: kek);
    final uid = atharva.id;
    await storage.write(key: 'anchor_kdf_salt_$uid', value: salt);
    await storage.write(key: 'anchor_wrapped_vek_$uid', value: box['ciphertext']);
    await storage.write(key: 'anchor_vek_nonce_$uid', value: box['nonce']);
    await storage.write(key: 'anchor_vek_mac_$uid', value: box['mac']);
    await storage.delete(key: 'anchor_kdf_params_$uid'); // old builds stored no parameters
    server.table('user_keys').single
      ..['kdf_algorithm'] = 'PBKDF2-SHA256'
      ..['kdf_salt'] = salt;

    manager.lockVault();
    expect(await manager.unlockVault('legacy-pass-1'), isTrue);
    expect(await manager.activeVek!.extractBytes(), vekBytes, reason: 'same vault key, nothing re-encrypted');

    expect(server.table('user_keys').single['kdf_algorithm'], CryptoEngine.currentKdf);
    expect(server.table('user_keys').single['kdf_salt'], isNot(salt), reason: 'fresh salt on upgrade');
    expect(await manager.currentKdfParams(), CryptoEngine.currentKdf);

    manager.lockVault();
    expect(await manager.unlockVault('legacy-pass-1'), isTrue, reason: 'same password works after the upgrade');
    expect(await manager.activeVek!.extractBytes(), vekBytes);
  });
}
