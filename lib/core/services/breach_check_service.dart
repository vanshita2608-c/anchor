import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Checks passwords against the Have I Been Pwned "Pwned Passwords" corpus
/// (billions of passwords from real breaches) using k-anonymity:
///
///  1. SHA-1 the password on the device.
///  2. Send only the first 5 hex characters of the hash (1 of ~1 million buckets).
///  3. The service returns every hash suffix in that bucket (~800), padded with
///     fake entries so even the response size reveals nothing.
///  4. Compare locally.
///
/// Neither the password nor its full hash ever leaves the phone.
class BreachCheckService {
  BreachCheckService({http.Client? client}) : _client = client ?? http.Client();

  /// Replaceable so tests can run without the network.
  static BreachCheckService instance = BreachCheckService();

  final http.Client _client;
  final Map<String, Map<String, int>> _cache = {};

  static const _endpoint = 'https://api.pwnedpasswords.com/range/';

  /// How many times this password appears in known breaches (0 = not found).
  /// Throws if the service can't be reached.
  Future<int> timesBreached(String password) async {
    final hash = sha1.convert(utf8.encode(password)).toString().toUpperCase();
    final prefix = hash.substring(0, 5);
    final suffix = hash.substring(5);
    final bucket = _cache[prefix] ?? await _fetch(prefix);
    return bucket[suffix] ?? 0;
  }

  Future<Map<String, int>> _fetch(String prefix) async {
    final response = await _client.get(
      Uri.parse('$_endpoint$prefix'),
      headers: {'Add-Padding': 'true', 'User-Agent': 'Anchor-Vault-Breach-Check'},
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw http.ClientException('Breach check failed (${response.statusCode})');
    }
    final bucket = <String, int>{};
    for (final line in const LineSplitter().convert(response.body)) {
      final parts = line.trim().split(':');
      if (parts.length != 2) continue;
      final count = int.tryParse(parts[1]) ?? 0;
      if (count > 0) bucket[parts[0]] = count; // padding rows have a count of 0
    }
    _cache[prefix] = bucket;
    return bucket;
  }

  /// The SHA-1 prefix that would be sent for [password] (for display and tests).
  @visibleForTesting
  static String prefixFor(String password) => sha1.convert(utf8.encode(password)).toString().toUpperCase().substring(0, 5);
}
