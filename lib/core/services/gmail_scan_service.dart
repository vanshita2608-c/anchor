import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import '../config/app_config.dart';
import 'on_device_scanner.dart';

/// A renewal, bill or warranty found in Gmail, for the user to add if they want.
class EmailReminder {
  final String messageId;
  final String subject;
  final String from;
  final String snippet;
  final DateTime? dueDate;
  final String suggestedTitle;
  final String category;

  const EmailReminder({
    required this.messageId,
    required this.subject,
    required this.from,
    required this.snippet,
    required this.dueDate,
    required this.suggestedTitle,
    required this.category,
  });
}

/// Finds renewal, expiry, bill and warranty emails with the Gmail API.
///
/// Privacy:
///  * read-only scope, requested only when the user taps Scan;
///  * only the subject, sender and Gmail's short preview are fetched
///    (format=metadata), never message bodies or attachments;
///  * everything is parsed on the phone and nothing is stored or uploaded
///    unless the user adds a suggestion (which is then encrypted like any item).
class GmailScanService {
  GmailScanService({http.Client? client}) : _client = client ?? http.Client();
  static final GmailScanService instance = GmailScanService();

  final http.Client _client;
  static const scope = 'https://www.googleapis.com/auth/gmail.readonly';
  static const _api = 'https://gmail.googleapis.com/gmail/v1/users/me';

  /// Gmail search: the last ~4 months, subjects about renewals, expiry and dues.
  static const query = 'newer_than:120d -category:promotions -category:social '
      'subject:(renewal OR renew OR expiry OR expires OR expiring OR expired OR "due date" OR "payment due" '
      'OR premium OR warranty OR "policy" OR invoice OR bill OR subscription)';

  bool _initialized = false;

  Future<Map<String, String>> _authHeaders() async {
    final google = GoogleSignIn.instance;
    if (!_initialized) {
      await google.initialize(
        clientId: defaultTargetPlatform == TargetPlatform.iOS ? AppConfig.googleIosClientId : null,
        serverClientId: AppConfig.googleServerClientId,
      );
      _initialized = true;
    }
    final headers = await google.authorizationClient.authorizationHeaders([scope], promptIfNecessary: true);
    if (headers == null) throw StateError('Gmail access was not granted.');
    return headers;
  }

  /// Revokes Gmail access for this app.
  Future<void> disconnect() async {
    try {
      await GoogleSignIn.instance.disconnect();
    } catch (e) {
      debugPrint('Gmail disconnect notice: $e');
    }
  }

  /// Asks for read-only Gmail access if needed, then returns suggestions.
  Future<List<EmailReminder>> scan({int maxMessages = 25}) => scanWith(_authHeaders, maxMessages: maxMessages);

  /// [scan] with an injectable auth source (used by tests).
  @visibleForTesting
  Future<List<EmailReminder>> scanWith(Future<Map<String, String>> Function() auth, {int maxMessages = 25}) async {
    final headers = await auth();
    final list = await _get(Uri.parse('$_api/messages').replace(queryParameters: {'q': query, 'maxResults': '$maxMessages'}), headers);
    final ids = [for (final m in (list['messages'] as List? ?? const [])) m['id'] as String];

    final reminders = <EmailReminder>[];
    for (final id in ids) {
      final msg = await _get(
        Uri.parse('$_api/messages/$id').replace(queryParameters: {
          'format': 'metadata',
          'metadataHeaders': ['Subject', 'From', 'Date'],
        }),
        headers,
      );
      final reminder = toReminder(msg);
      if (reminder != null) reminders.add(reminder);
    }
    // Soonest due first; undated ones last.
    reminders.sort((a, b) => (a.dueDate ?? DateTime(9999)).compareTo(b.dueDate ?? DateTime(9999)));
    return reminders;
  }

  Future<Map<String, dynamic>> _get(Uri uri, Map<String, String> headers) async {
    final res = await _client.get(uri, headers: headers).timeout(const Duration(seconds: 15));
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw StateError('Gmail access was refused (${res.statusCode}). Is the Gmail API enabled for this app?');
    }
    if (res.statusCode != 200) throw http.ClientException('Gmail request failed (${res.statusCode})');
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  /// Turns one Gmail metadata message into a suggestion, or null if it has
  /// nothing worth tracking.
  @visibleForTesting
  static EmailReminder? toReminder(Map<String, dynamic> msg) {
    String header(String name) {
      for (final h in (msg['payload']?['headers'] as List? ?? const [])) {
        if ((h['name'] as String).toLowerCase() == name.toLowerCase()) return h['value'] as String;
      }
      return '';
    }

    final subject = header('Subject').trim();
    final from = header('From').replaceAll(RegExp(r'<[^>]*>'), '').replaceAll('"', '').trim();
    final snippet = _unescape(msg['snippet'] as String? ?? '');
    if (subject.isEmpty) return null;

    final text = '$subject\n$snippet';
    final due = DocumentFieldParser.dueDateIn([subject, snippet]);
    final type = DocumentFieldParser.typeOf(text);
    final lower = text.toLowerCase();
    final (title, category) = switch (type) {
      final t? => t,
      _ when lower.contains('subscription') => ('Subscription', 'Household'),
      _ when lower.contains('invoice') || lower.contains('bill') => ('Bill', 'Household'),
      _ => ('Renewal', 'Financial & Legal'),
    };
    final sender = from.split('@').first.trim();
    return EmailReminder(
      messageId: msg['id'] as String,
      subject: subject,
      from: from,
      snippet: snippet,
      dueDate: due,
      suggestedTitle: sender.isEmpty ? title : '$title - $sender',
      category: category,
    );
  }

  static String _unescape(String s) => s
      .replaceAll('&#39;', "'")
      .replaceAll('&quot;', '"')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}
