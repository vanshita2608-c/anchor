import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';  

/// Anchor Zero-Knowledge Cryptography Engine
/// Implements AES-256-GCM encryption/decryption, Argon2id (and legacy PBKDF2) key derivation,
/// and cryptographically secure random nonces.
class CryptoEngine {
  CryptoEngine._();

  static final _aesGcm = AesGcm.with256bits();
  static final _pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 100000,
    bits: 256,
  );

  /// Generates a cryptographically secure random salt (32 bytes / 256 bits)
  static String generateSalt() {
    final random = Random.secure();
    final values = List<int>.generate(32, (i) => random.nextInt(256));
    return base64Url.encode(values);
  }

  /// Generates a cryptographically secure 96-bit (12-byte) AES-GCM nonce
  static List<int> generateNonce() {
    final random = Random.secure();
    return List<int>.generate(12, (i) => random.nextInt(256));
  }

  /// Key-derivation settings for new and upgraded vaults: Argon2id with
  /// RFC 9106's second recommended parameters (64 MiB, 3 passes, 4 lanes).
  /// Memory-hard, so GPU and ASIC guessing is far more expensive than PBKDF2.
  static const String currentKdf = 'ARGON2ID:m=65536,t=3,p=4';

  /// What vaults created before Argon2id used.
  static const String legacyKdf = 'PBKDF2-SHA256';

  static bool isCurrentKdf(String? params) => params == currentKdf;

  /// Derives the key-encryption key from the master password using the
  /// algorithm described by [params] (as stored in user_keys.kdf_algorithm).
  static Future<SecretKey> deriveMasterKey(String masterPassword, String saltBase64, String? params) async {
    final spec = params ?? legacyKdf;
    if (!spec.startsWith('ARGON2ID:')) return deriveKeyFromPassword(masterPassword, saltBase64);
    final values = {
      for (final part in spec.substring('ARGON2ID:'.length).split(','))
        part.split('=').first: int.parse(part.split('=').last),
    };
    final argon = Argon2id(
      memory: values['m']!,
      iterations: values['t']!,
      parallelism: values['p']!,
      hashLength: 32,
    );
    return argon.deriveKeyFromPassword(password: masterPassword, nonce: base64Url.decode(saltBase64));
  }

  /// Legacy PBKDF2-HMAC-SHA256 (100,000 iterations) derivation.
  static Future<SecretKey> deriveKeyFromPassword(String masterPassword, String saltBase64) async {
    final saltBytes = base64Url.decode(saltBase64);
    final secretKey = await _pbkdf2.deriveKeyFromPassword(
      password: masterPassword,
      nonce: saltBytes,
    );
    return secretKey;
  }

  /// Generates a random 256-bit Vault Encryption Key (VEK)
  static Future<SecretKey> generateVaultEncryptionKey() async {
    return await _aesGcm.newSecretKey();
  }

  /// Encrypts plaintext string using AES-256-GCM
  static Future<Map<String, String>> encryptString({
    required String plaintext,
    required SecretKey secretKey,
  }) async {
    final nonce = generateNonce();
    final secretBox = await _aesGcm.encrypt(
      utf8.encode(plaintext),
      secretKey: secretKey,
      nonce: nonce,
    );

    return {
      'ciphertext': base64Url.encode(secretBox.cipherText),
      'nonce': base64Url.encode(secretBox.nonce),
      'mac': base64Url.encode(secretBox.mac.bytes),
    };
  }

  /// Decrypts ciphertext string using AES-256-GCM
  static Future<String> decryptString({
    required String ciphertextBase64,
    required String nonceBase64,
    required String macBase64,
    required SecretKey secretKey,
  }) async {
    final cipherText = base64Url.decode(ciphertextBase64);
    final nonce = base64Url.decode(nonceBase64);
    final macBytes = base64Url.decode(macBase64);

    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final clearTextBytes = await _aesGcm.decrypt(
      secretBox,
      secretKey: secretKey,
    );

    return utf8.decode(clearTextBytes);
  }

  /// Encrypts a file with AES-256-GCM. Returns the nonce (base64) and the
  /// ciphertext with the 16-byte GCM tag appended.
  static Future<({String nonce, Uint8List sealed})> encryptBytes(List<int> clear, SecretKey secretKey) async {
    final box = await _aesGcm.encrypt(clear, secretKey: secretKey, nonce: generateNonce());
    final sealed = Uint8List(box.cipherText.length + box.mac.bytes.length)
      ..setAll(0, box.cipherText)
      ..setAll(box.cipherText.length, box.mac.bytes);
    return (nonce: base64Url.encode(box.nonce), sealed: sealed);
  }

  /// Reverses [encryptBytes]. Throws if the data was tampered with or the key is wrong.
  static Future<Uint8List> decryptBytes(Uint8List sealed, String nonceBase64, SecretKey secretKey) async {
    const tagLength = 16;
    if (sealed.length < tagLength) throw const FormatException('Encrypted file is truncated.');
    final split = sealed.length - tagLength;
    final box = SecretBox(
      sealed.sublist(0, split),
      nonce: base64Url.decode(nonceBase64),
      mac: Mac(sealed.sublist(split)),
    );
    return Uint8List.fromList(await _aesGcm.decrypt(box, secretKey: secretKey));
  }

  // ------------------------------------------------------------ Field sealing

  /// Prefix of an encrypted text column: `enc1:<nonce>.<ciphertext>.<mac>`.
  /// Columns without it are legacy plaintext from before field encryption.
  static const String fieldPrefix = 'enc1:';

  static bool isSealedField(String? value) => value != null && value.startsWith(fieldPrefix);

  /// Encrypts a short text value (a title, username, phone number...) for a text column.
  static Future<String> sealField(String plaintext, SecretKey key) async {
    final box = await encryptString(plaintext: plaintext, secretKey: key);
    return '$fieldPrefix${box['nonce']}.${box['ciphertext']}.${box['mac']}';
  }

  /// Reverses [sealField]. Legacy plaintext is returned unchanged.
  static Future<String> openField(String? stored, SecretKey key) async {
    if (stored == null) return '';
    if (!isSealedField(stored)) return stored;
    final parts = stored.substring(fieldPrefix.length).split('.');
    if (parts.length != 3) throw const FormatException('Malformed encrypted field.');
    return decryptString(nonceBase64: parts[0], ciphertextBase64: parts[1], macBase64: parts[2], secretKey: key);
  }

  // ------------------------------------------------------- Identity & sharing

  static final _x25519 = X25519();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  /// A new X25519 identity key pair used to receive group keys.
  static Future<SimpleKeyPair> newIdentityKeyPair() => _x25519.newKeyPair();

  static Future<SimpleKeyPair> identityFromPrivateKey(List<int> privateKey) => _x25519.newKeyPairFromSeed(privateKey);

  static Future<List<int>> publicKeyBytes(SimpleKeyPair pair) async => (await pair.extractPublicKey()).bytes;

  /// ECDH(X25519) + HKDF-SHA256, bound to [context] (the group id) so a
  /// wrapped key can't be replayed into another group.
  static Future<SecretKey> _pairwiseKey(SimpleKeyPair mine, List<int> theirPublicKey, String context) async {
    final shared = await _x25519.sharedSecretKey(
      keyPair: mine,
      remotePublicKey: SimplePublicKey(theirPublicKey, type: KeyPairType.x25519),
    );
    return _hkdf.deriveKey(secretKey: shared, nonce: utf8.encode(context), info: utf8.encode('anchor-group-key-v1'));
  }

  /// Encrypts [key] so only the holder of [recipientPublicKey] can open it.
  static Future<String> wrapKeyFor({
    required SecretKey key,
    required SimpleKeyPair sender,
    required List<int> recipientPublicKey,
    required String context,
  }) async {
    final pairwise = await _pairwiseKey(sender, recipientPublicKey, context);
    return sealField(base64Url.encode(await key.extractBytes()), pairwise);
  }

  /// Reverses [wrapKeyFor] on the recipient's device.
  static Future<SecretKey> unwrapKeyFrom({
    required String wrapped,
    required SimpleKeyPair recipient,
    required List<int> senderPublicKey,
    required String context,
  }) async {
    final pairwise = await _pairwiseKey(recipient, senderPublicKey, context);
    return SecretKey(base64Url.decode(await openField(wrapped, pairwise)));
  }

  /// A 20-digit safety code for a public key, compared out of band before
  /// granting access (the same idea as Signal's safety numbers).
  static Future<String> safetyCode(List<int> publicKey) async {
    final hash = (await Sha256().hash([...utf8.encode('anchor-safety-code-v1'), ...publicKey])).bytes;
    final groups = <String>[];
    for (var i = 0; i < 4; i++) {
      final n = (hash[i * 3] << 16 | hash[i * 3 + 1] << 8 | hash[i * 3 + 2]) % 100000;
      groups.add(n.toString().padLeft(5, '0'));
    }
    return groups.join(' ');
  }
}
