import 'dart:convert';

import 'package:anchor/core/services/gmail_scan_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> _msg(String id, String subject, String from, String snippet) => {
      'id': id,
      'snippet': snippet,
      'payload': {
        'headers': [
          {'name': 'Subject', 'value': subject},
          {'name': 'From', 'value': from},
          {'name': 'Date', 'value': 'Mon, 1 Nov 2026 10:00:00 +0530'},
        ],
      },
    };

void main() {
  final messages = {
    'm1': _msg('m1', 'Your car insurance policy expires on 14/12/2026', '"Acko" <no-reply@acko.com>',
        'Renew before 14/12/2026 to keep your no-claim bonus.'),
    'm2': _msg('m2', 'Electricity bill: payment due date 05 Dec 2026', 'Tata Power <bills@tatapower.com>',
        'Amount Rs 2,340. Pay by 05 Dec 2026 to avoid late fees.'),
    'm3': _msg('m3', 'Your Netflix subscription', 'Netflix <info@netflix.com>', 'Thanks for being a member &amp; enjoy.'),
  };
  final requests = <http.Request>[];
  final service = GmailScanService(
    client: MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path.endsWith('/messages')) {
        return http.Response(jsonEncode({'messages': [for (final id in messages.keys) {'id': id}]}), 200);
      }
      return http.Response(jsonEncode(messages[path.split('/').last]), 200);
    }),
  );

  test('finds renewals and bills with due dates, soonest first', () async {
    final found = await service.scanWith(() async => {'Authorization': 'Bearer test'});
    expect(found, hasLength(3));
    expect(found[0].dueDate, DateTime(2026, 12, 5));
    expect(found[0].category, 'Household');
    expect(found[0].suggestedTitle, 'Utility Bill - Tata Power');
    expect(found[1].dueDate, DateTime(2026, 12, 14));
    expect(found[1].category, 'Financial & Legal');
    expect(found[1].suggestedTitle, 'Insurance Policy - Acko');
    expect(found[2].dueDate, isNull, reason: 'no date mentioned');
    expect(found[2].snippet, contains('member & enjoy'), reason: 'HTML entities decoded');
  });

  test('only metadata is requested: never message bodies or attachments', () async {
    final details = requests.where((r) => r.url.pathSegments.length > 5).toList();
    expect(details, isNotEmpty);
    for (final r in details) {
      expect(r.url.queryParameters['format'], 'metadata');
      expect(r.url.queryParametersAll['metadataHeaders'], ['Subject', 'From', 'Date']);
    }
    expect(requests.every((r) => r.method == 'GET'), isTrue, reason: 'read-only');
    expect(requests.first.url.queryParameters['q'], contains('newer_than:120d'));
  });

  test('refused access explains what to check', () async {
    final denied = GmailScanService(client: MockClient((_) async => http.Response('{}', 403)));
    await expectLater(denied.scanWith(() async => {}), throwsA(isA<StateError>()));
  });
}
