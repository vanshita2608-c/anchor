import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/current_user.dart';
import '../services/group_service.dart';
import '../services/profile_service.dart';
import 'crypto_engine.dart';
import 'secure_enclave.dart';

/// Thrown when creating a vault for an account that already has one in Supabase.
class VaultAlreadyExistsException implements Exception {
  @override
  String toString() => 'A vault already exists for this account.';
}

/// Manages Master Password KDF, VEK wrapping/unwrapping, and secure storage.
/// All stored keys are scoped to the signed-in user, so multiple accounts on
/// one device never see (or unlock) each other's vault.
///
/// The salt and the password-wrapped VEK are also kept in Supabase
/// (`user_keys`, `wrapped_vault_keys`) so the vault can be unlocked on a new
/// device. Only wrapped key material leaves the device, never the password.
class KeyHierarchyManager {
  static final KeyHierarchyManager _instance = KeyHierarchyManager._internal();
  factory KeyHierarchyManager() => _instance;
  KeyHierarchyManager._internal();

  final _secureStorage = const FlutterSecureStorage();
  SecretKey? _unwrappedVek;
  bool _legacyPurged = false;

  static const String _keySalt = 'anchor_kdf_salt';
  static const String _keyWrappedVek = 'anchor_wrapped_vek';
  static const String _keyVekNonce = 'anchor_vek_nonce';
  static const String _keyVekMac = 'anchor_vek_mac';
  static const String _keyRawVek = 'anchor_raw_vek';
  static const String _keyKdf = 'anchor_kdf_params';
  static const int _keyVersion = 1;

  // Older builds stored these without a user scope (and the master password in plaintext).
  static const List<String> _legacyKeys = [
    _keySalt,
    _keyWrappedVek,
    _keyVekNonce,
    _keyVekMac,
    _keyRawVek,
    'anchor_saved_pwd',
  ];

  /// The user whose keys are held in memory. Keys are never handed out for
  /// anyone else, even if a different account signs in without locking first.
  String? _keysOwner;
  bool get _keysAreMine => _keysOwner != null && _keysOwner == CurrentUser.id;

  bool get isVaultUnlocked => _unwrappedVek != null && _keysAreMine;

  SecretKey? get activeVek => _keysAreMine ? _unwrappedVek : null;

  void _holdVek(SecretKey vek) {
    if (_keysOwner != CurrentUser.id) {
      _identity = null;
      _identityPublicKey = null;
    }
    _unwrappedVek = vek;
    _keysOwner = CurrentUser.id;
  }

  /// Storage key for the signed-in user. Throws if nobody is signed in.
  String _scoped(String key) {
    final uid = CurrentUser.id;
    if (uid == null) {
      throw StateError('No signed-in user; vault keys are unavailable.');
    }
    return '${key}_$uid';
  }

  Future<void> _purgeLegacyKeys() async {
    if (_legacyPurged) return;
    for (final key in _legacyKeys) {
      await _secureStorage.delete(key: key);
    }
    _legacyPurged = true;
  }

  /// Checks if the signed-in user has a vault, on this device or in Supabase.
  /// A vault found only in Supabase is cached on the device.
  /// Throws if Supabase can't be reached and there is no local vault.
  Future<bool> hasExistingVault() async {
    await _purgeLegacyKeys();
    if (CurrentUser.id == null) return false;
    final salt = await _secureStorage.read(key: _scoped(_keySalt));
    final wrappedVek = await _secureStorage.read(key: _scoped(_keyWrappedVek));
    if (salt != null && wrappedVek != null) return true;

    final remote = await _fetchRemoteVault();
    if (remote == null) return false;
    await _writeLocal(remote);
    return true;
  }

  SupabaseClient get _db => Supabase.instance.client;

  Future<Map<String, String>?> _fetchRemoteVault() async {
    final uid = CurrentUser.id!;
    final keys = await _db.from('user_keys').select('kdf_salt, kdf_algorithm').eq('user_id', uid).limit(1);
    final wrapped = await _db
        .from('wrapped_vault_keys')
        .select('wrapped_vek, vek_nonce, vek_mac')
        .eq('user_id', uid)
        .eq('key_version', _keyVersion)
        .limit(1);
    if (keys.isEmpty || wrapped.isEmpty || wrapped.first['vek_mac'] == null) return null;
    return {
      'salt': keys.first['kdf_salt'] as String,
      'kdf': keys.first['kdf_algorithm'] as String? ?? CryptoEngine.legacyKdf,
      'ciphertext': wrapped.first['wrapped_vek'] as String,
      'nonce': wrapped.first['vek_nonce'] as String,
      'mac': wrapped.first['vek_mac'] as String,
    };
  }

  Future<void> _uploadVault(Map<String, String> vault) async {
    final uid = CurrentUser.id!;
    await ProfileService.ensureProfile();
    await _db.from('user_keys').upsert({
      'user_id': uid,
      'kdf_algorithm': vault['kdf'] ?? CryptoEngine.legacyKdf,
      'kdf_iterations': (vault['kdf'] ?? '').startsWith('ARGON2ID') ? 3 : 100000,
      'kdf_salt': vault['salt'],
      'key_version': _keyVersion,
    }, onConflict: 'user_id');
    await _db.from('wrapped_vault_keys').upsert({
      'user_id': uid,
      'key_version': _keyVersion,
      'wrapped_vek': vault['ciphertext'],
      'vek_nonce': vault['nonce'],
      'vek_mac': vault['mac'],
    }, onConflict: 'user_id,key_version');
  }

  Future<void> _writeLocal(Map<String, String> vault) async {
    await _secureStorage.write(key: _scoped(_keySalt), value: vault['salt']);
    await _secureStorage.write(key: _scoped(_keyWrappedVek), value: vault['ciphertext']);
    await _secureStorage.write(key: _scoped(_keyVekNonce), value: vault['nonce']);
    await _secureStorage.write(key: _scoped(_keyVekMac), value: vault['mac']);
    await _secureStorage.write(key: _scoped(_keyKdf), value: vault['kdf'] ?? CryptoEngine.legacyKdf);
  }

  /// Vaults created before cloud sync existed only on the device; upload them once.
  Future<void> _uploadIfMissing(Map<String, String> vault) async {
    try {
      if (await _fetchRemoteVault() == null) await _uploadVault(vault);
    } catch (e) {
      debugPrint('Vault cloud sync notice: $e');
    }
  }

  static const String _keySeVek = 'anchor_se_vek';
  String get _seTag => 'anchor.vek.${CurrentUser.id}';

  /// Keeps a copy of the vault key for Face ID unlock. On iPhones it's
  /// encrypted to a Secure Enclave key that only a live Face ID match can use;
  /// elsewhere (simulator, Android) it's stored in the Keychain/Keystore.
  Future<void> _saveVekForBiometrics() async {
    if (_unwrappedVek == null) return;
    final vekBytes = Uint8List.fromList(await _unwrappedVek!.extractBytes());
    if (await SecureEnclave.isAvailable()) {
      try {
        final sealed = await SecureEnclave.wrap(_seTag, vekBytes);
        await _secureStorage.write(key: _scoped(_keySeVek), value: base64Url.encode(sealed));
        await _secureStorage.delete(key: _scoped(_keyRawVek)); // no plain copy left behind
        return;
      } catch (e) {
        debugPrint('Secure Enclave wrap notice: $e');
      }
    }
    await _secureStorage.write(key: _scoped(_keyRawVek), value: base64Url.encode(vekBytes));
  }

  /// Whether Face ID unlock is protected by the Secure Enclave on this device.
  Future<bool> hasHardwareBoundBiometricKey() async {
    if (CurrentUser.id == null) return false;
    return await _secureStorage.read(key: _scoped(_keySeVek)) != null;
  }

  /// Unlocks with the copy kept for Face ID. With a Secure Enclave key this
  /// shows the Face ID prompt itself; otherwise the caller must have checked
  /// biometrics first.
  Future<bool> unlockWithSavedBiometrics({String reason = 'Unlock your Anchor vault'}) async {
    try {
      final sealed = await _secureStorage.read(key: _scoped(_keySeVek));
      if (sealed != null) {
        final vek = await SecureEnclave.unwrap(_seTag, base64Url.decode(sealed), reason: reason);
        _holdVek(SecretKey(vek));
        return true;
      }
      final rawVekBase64 = await _secureStorage.read(key: _scoped(_keyRawVek));
      if (rawVekBase64 == null || rawVekBase64.isEmpty) return false;
      _holdVek(SecretKey(base64Url.decode(rawVekBase64)));
      return true;
    } catch (e) {
      debugPrint('Biometric unlock notice: $e');
      return false;
    }
  }

  static Future<Map<String, String>> _wrapVekWithPassword(SecretKey vek, String masterPassword) async {
    final salt = CryptoEngine.generateSalt();
    final kek = await CryptoEngine.deriveMasterKey(masterPassword, salt, CryptoEngine.currentKdf);
    final vekString = base64Url.encode(await vek.extractBytes());
    final box = await CryptoEngine.encryptString(plaintext: vekString, secretKey: kek);
    return {
      'salt': salt,
      'kdf': CryptoEngine.currentKdf,
      'ciphertext': box['ciphertext']!,
      'nonce': box['nonce']!,
      'mac': box['mac']!,
    };
  }

  /// Initializes a new master password vault key hierarchy and saves it to Supabase.
  /// Refuses to overwrite an existing cloud vault, since that would make
  /// everything already saved unreadable.
  ///
  /// Returns a freshly generated recovery key. The VEK is also wrapped with
  /// that key and stored in `recovery_metadata`, so the key really can unlock
  /// the vault if the master password is forgotten.
  /// Returns null if the vault was created but the recovery key couldn't be
  /// saved; the user can create one later from the Security tab.
  Future<String?> setupNewVault(String masterPassword) async {
    await _purgeLegacyKeys();
    if (await _fetchRemoteVault() != null) throw VaultAlreadyExistsException();
    final vek = await CryptoEngine.generateVaultEncryptionKey();
    final vault = await _wrapVekWithPassword(vek, masterPassword);
    await _uploadVault(vault);
    await _writeLocal(vault);

    _holdVek(vek);
    await _saveVekForBiometrics();
    try {
      return await createRecoveryKey();
    } catch (e) {
      debugPrint('Recovery key notice: $e');
      return null;
    }
  }

  // ------------------------------------------------------------ Recovery key

  /// Normalizes what the user typed: case, spaces and dashes don't matter.
  static String _normalizeRecoveryKey(String key) =>
      key.toUpperCase().replaceAll(RegExp(r'[^A-Z2-7]'), '');

  static Future<SecretKey> _recoveryWrappingKey(String normalized) async {
    // The recovery key carries 160 bits of entropy, so a slow KDF isn't needed.
    final hash = await Sha256().hash(utf8.encode('anchor-recovery-wrap:$normalized'));
    return SecretKey(hash.bytes);
  }

  static Future<String> _recoveryKeyHash(String normalized) async {
    final hash = await Sha256().hash(utf8.encode('anchor-recovery-id:$normalized'));
    return base64Url.encode(hash.bytes);
  }

  /// Whether this account has a working recovery key stored in Supabase.
  Future<bool> hasRecoveryKey() async {
    final rows = await _db.from('recovery_metadata').select('id').eq('user_id', CurrentUser.id!).limit(1);
    return rows.isNotEmpty;
  }

  /// Generates a new recovery key for the unlocked vault and replaces any
  /// previous one. Returns it formatted as `XXXX-XXXX-...` (32 characters).
  Future<String> createRecoveryKey() async {
    final vek = activeVek;
    if (vek == null) throw StateError('Unlock the vault before creating a recovery key.');
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'; // base32: no 0/O or 1/I confusion
    final random = Random.secure();
    final normalized = List.generate(32, (_) => alphabet[random.nextInt(32)]).join();

    final wrapKey = await _recoveryWrappingKey(normalized);
    final box = await CryptoEngine.encryptString(
      plaintext: base64Url.encode(await vek.extractBytes()),
      secretKey: wrapKey,
    );
    await ProfileService.ensureProfile();
    await _db.from('recovery_metadata').upsert({
      'user_id': CurrentUser.id!,
      'recovery_key_hash': await _recoveryKeyHash(normalized),
      'wrapped_vek_recovery': jsonEncode({'ciphertext': box['ciphertext'], 'mac': box['mac']}),
      'recovery_nonce': box['nonce'],
    }, onConflict: 'user_id');

    return [for (var i = 0; i < 32; i += 4) normalized.substring(i, i + 4)].join('-');
  }

  /// Unlocks the vault with the recovery key and sets [newMasterPassword].
  /// Returns false if the key is wrong or the account has no recovery key.
  Future<bool> recoverWithKey(String recoveryKey, String newMasterPassword) async {
    final normalized = _normalizeRecoveryKey(recoveryKey);
    if (normalized.length != 32) return false;
    final rows = await _db
        .from('recovery_metadata')
        .select('recovery_key_hash, wrapped_vek_recovery, recovery_nonce')
        .eq('user_id', CurrentUser.id!)
        .limit(1);
    if (rows.isEmpty) return false;
    final row = rows.first;
    if (row['recovery_key_hash'] != await _recoveryKeyHash(normalized)) return false;

    final SecretKey vek;
    try {
      final wrapped = Map<String, dynamic>.from(jsonDecode(row['wrapped_vek_recovery'] as String) as Map);
      final vekBase64 = await CryptoEngine.decryptString(
        ciphertextBase64: wrapped['ciphertext'] as String,
        nonceBase64: row['recovery_nonce'] as String,
        macBase64: wrapped['mac'] as String,
        secretKey: await _recoveryWrappingKey(normalized),
      );
      vek = SecretKey(base64Url.decode(vekBase64));
    } catch (_) {
      return false;
    }
    await _rewrapWithPassword(vek, newMasterPassword);
    return true;
  }

  /// Changes the master password of the unlocked vault. The vault key stays
  /// the same, so no item needs re-encrypting and the recovery key keeps working.
  Future<bool> changeMasterPassword(String currentPassword, String newPassword) async {
    final vek = activeVek;
    if (vek == null) return false;
    if (!await _passwordOpensVault(currentPassword)) return false;
    await _rewrapWithPassword(vek, newPassword);
    return true;
  }

  Future<bool> _passwordOpensVault(String password) async {
    try {
      final salt = await _secureStorage.read(key: _scoped(_keySalt));
      final kdf = await _secureStorage.read(key: _scoped(_keyKdf));
      final kek = await CryptoEngine.deriveMasterKey(password, salt!, kdf);
      await CryptoEngine.decryptString(
        ciphertextBase64: (await _secureStorage.read(key: _scoped(_keyWrappedVek)))!,
        nonceBase64: (await _secureStorage.read(key: _scoped(_keyVekNonce)))!,
        macBase64: (await _secureStorage.read(key: _scoped(_keyVekMac)))!,
        secretKey: kek,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _rewrapWithPassword(SecretKey vek, String newPassword) async {
    final vault = await _wrapVekWithPassword(vek, newPassword);
    await _uploadVault(vault);
    await _writeLocal(vault);
    _holdVek(vek);
    await _saveVekForBiometrics();
  }

  /// Re-wraps a PBKDF2 vault with Argon2id. Best-effort: if offline, the next
  /// unlock tries again; the old wrapping keeps working meanwhile.
  Future<void> _upgradeKdf(SecretKey vek, String masterPassword) async {
    try {
      await _rewrapWithPassword(vek, masterPassword);
      debugPrint('Vault key derivation upgraded to ${CryptoEngine.currentKdf}');
    } catch (e) {
      debugPrint('KDF upgrade notice: $e');
    }
  }

  /// The key-derivation settings protecting this user's vault on this device.
  Future<String> currentKdfParams() async =>
      await _secureStorage.read(key: _scoped(_keyKdf)) ?? CryptoEngine.legacyKdf;

  /// Removes every vault key for the signed-in user from this device.
  Future<void> wipeLocalKeys() async {
    for (final key in [_keySalt, _keyWrappedVek, _keyVekNonce, _keyVekMac, _keyRawVek, _keyKdf, _keySeVek]) {
      await _secureStorage.delete(key: _scoped(key));
    }
    await SecureEnclave.delete(_seTag);
    lockVault();
  }

  /// Unlocks the vault using the Master Password
  Future<bool> unlockVault(String masterPassword) async {
    try {
      final salt = await _secureStorage.read(key: _scoped(_keySalt));
      final wrappedVek = await _secureStorage.read(key: _scoped(_keyWrappedVek));
      final nonce = await _secureStorage.read(key: _scoped(_keyVekNonce));
      final mac = await _secureStorage.read(key: _scoped(_keyVekMac));

      if (salt == null || wrappedVek == null || nonce == null || mac == null) {
        return false;
      }

      final kdf = await _secureStorage.read(key: _scoped(_keyKdf));
      final kek = await CryptoEngine.deriveMasterKey(masterPassword, salt, kdf);
      final vekBase64 = await CryptoEngine.decryptString(
        ciphertextBase64: wrappedVek,
        nonceBase64: nonce,
        macBase64: mac,
        secretKey: kek,
      );

      final vekBytes = base64Url.decode(vekBase64);
      _holdVek(SecretKey(vekBytes));
      await _saveVekForBiometrics();
      await _uploadIfMissing({'salt': salt, 'kdf': kdf ?? CryptoEngine.legacyKdf, 'ciphertext': wrappedVek, 'nonce': nonce, 'mac': mac});
      if (!CryptoEngine.isCurrentKdf(kdf)) await _upgradeKdf(SecretKey(vekBytes), masterPassword);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Locks the vault and clears sensitive unwrapped keys from memory
  void lockVault() {
    _unwrappedVek = null;
    _keysOwner = null;
    _identity = null;
    _identityPublicKey = null;
    GroupService().forgetKeys();
  }

  // ------------------------------------------------------- Identity key pair

  SimpleKeyPair? _identity;
  List<int>? _identityPublicKey;

  /// This user's X25519 identity, used to receive group keys. Null while locked.
  SimpleKeyPair? get identity => _keysAreMine ? _identity : null;
  List<int>? get identityPublicKey => _keysAreMine ? _identityPublicKey : null;

  /// Loads the identity key pair, creating and publishing one the first time.
  /// The private key is stored in Supabase encrypted with the vault key, so it
  /// survives new devices, master password changes and recovery.
  Future<SimpleKeyPair> ensureIdentity() async {
    if (_identity != null && _keysAreMine) return _identity!;
    final vek = activeVek;
    if (vek == null) throw StateError('Unlock the vault first.');
    final uid = CurrentUser.id!;
    final rows = await _db.from('user_public_keys').select('public_key, wrapped_private_key').eq('user_id', uid).limit(1);

    if (rows.isNotEmpty) {
      final seed = base64Url.decode(await CryptoEngine.openField(rows.first['wrapped_private_key'] as String, vek));
      _identity = await CryptoEngine.identityFromPrivateKey(seed);
      _identityPublicKey = base64Url.decode(rows.first['public_key'] as String);
      return _identity!;
    }

    final pair = await CryptoEngine.newIdentityKeyPair();
    final publicKey = await CryptoEngine.publicKeyBytes(pair);
    final privateKey = await pair.extractPrivateKeyBytes();
    await ProfileService.ensureProfile();
    await _db.from('user_public_keys').upsert({
      'user_id': uid,
      'public_key': base64Url.encode(publicKey),
      'wrapped_private_key': await CryptoEngine.sealField(base64Url.encode(privateKey), vek),
    }, onConflict: 'user_id');
    _identity = pair;
    _identityPublicKey = publicKey;
    return pair;
  }
}
