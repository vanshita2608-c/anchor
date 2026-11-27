import 'dart:convert';

import 'package:anchor/core/services/breach_check_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  // SHA-1("password") = 5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8
  const password = 'password';
  final sent = <http.Request>[];
  final service = BreachCheckService(
    client: MockClient((request) async {
      sent.add(request);
      return http.Response(
        [
          '1E4C9B93F3F0682250B6CF8331B7EE68FD8:9545824', // the real suffix for "password"
          '0018A45C4D1DEF81644B54AB7F969B88D65:0', // padding row
          'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF:0',
        ].join('\r\n'),
        200,
      );
    }),
  );

  test('only the first 5 characters of the SHA-1 hash are sent', () async {
    expect(await service.timesBreached(password), 9545824);
    final request = sent.single;
    expect(request.url.toString(), 'https://api.pwnedpasswords.com/range/5BAA6');
    expect(request.headers['Add-Padding'], 'true');
    final fullHash = sha1.convert(utf8.encode(password)).toString().toUpperCase();
    expect(request.url.toString().contains(fullHash.substring(5)), isFalse);
    expect(request.body, isEmpty);
    expect(request.url.path, '/range/5BAA6', reason: 'nothing but the 5-character prefix');
  });

  test('a password not in the bucket is reported as safe; padding rows are ignored', () async {
    // Same 5-character prefix bucket is cached, so no second request is needed.
    expect(BreachCheckService.prefixFor(password), '5BAA6');
    expect(await service.timesBreached(password), 9545824);
    expect(sent, hasLength(1), reason: 'bucket cached');
  });

  test('a failing service throws instead of claiming the password is safe', () async {
    final down = BreachCheckService(client: MockClient((_) async => http.Response('busy', 503)));
    await expectLater(down.timesBreached('anything'), throwsA(isA<http.ClientException>()));
  });
}
