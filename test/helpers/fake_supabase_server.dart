import 'dart:math';
import 'dart:convert';
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Minimal in-memory stand-in for Supabase's REST API (PostgREST), enough for
/// the queries VaultRepository and KeyHierarchyManager make. It does not
/// enforce row-level security; the app filters by user id itself.
///
/// By default every `/auth/v1/*` request fails like a wrong-password login.
/// Set [sessionForSignIn] to accept sign-ups and sign-ins (used by the
/// end-to-end test on the simulator).
class FakeSupabaseServer {
  final Map<String, List<Map<String, dynamic>>> tables = {};
  final List<http.Request> requests = [];

  /// Stored files by "bucket/path", holding exactly the bytes the app uploaded.
  final Map<String, List<int>> storage = {};

  /// When set, sign-up and password sign-in succeed: this builds the session
  /// JSON for the email, password and signup metadata given.
  Map<String, dynamic> Function(String email, Map<String, dynamic> metadata)? sessionForSignIn;
  final Map<String, ({String password, Map<String, dynamic> metadata})> _accounts = {};

  int _idCounter = 0;
  bool offline = false;

  List<Map<String, dynamic>> table(String name) => tables.putIfAbsent(name, () => []);

  late final http.Client client = MockClient(_handle);

  Future<http.Response> _handle(http.Request request) async {
    final response = await _route(request);
    // The postgrest client reads response.request, which MockClient leaves null.
    return http.Response.bytes(response.bodyBytes, response.statusCode, headers: response.headers, request: request);
  }

  Future<http.Response> _route(http.Request request) async {
    requests.add(request);
    if (offline) throw http.ClientException('Network unreachable (fake)');

    final segments = request.url.pathSegments;
    if (segments.length >= 2 && segments[0] == 'auth') {
      return _auth(request, segments.last);
    }
    if (segments.length >= 3 && segments[0] == 'storage') {
      return _storage(request, segments.sublist(2));
    }
    if (segments.length >= 4 && segments[0] == 'rest' && segments[2] == 'rpc') {
      return _rpc(request, segments[3]);
    }
    if (segments.length < 3 || segments[0] != 'rest') {
      return _json({'message': 'Not found'}, 404);
    }

    final name = segments[2];
    final params = request.url.queryParameters;
    final filters = Map.of(params)..removeWhere((k, _) => const {'select', 'order', 'limit', 'offset', 'on_conflict', 'columns'}.contains(k));

    switch (request.method) {
      case 'GET':
        var rows = table(name).where((r) => _matches(r, filters)).map(Map<String, dynamic>.of).toList();
        rows = _order(rows, params['order']);
        if (params['limit'] != null) rows = rows.take(int.parse(params['limit']!)).toList();
        if ((params['select'] ?? '').contains('document_metadata(')) {
          for (final r in rows) {
            r['document_metadata'] = table('document_metadata').where((m) => m['document_id'] == r['id']).toList();
          }
        }
        return _json(rows, 200);

      case 'POST':
        final body = jsonDecode(request.body);
        final incoming = (body is List ? body : [body]).cast<Map<String, dynamic>>();
        final prefer = request.headers['Prefer'] ?? request.headers['prefer'] ?? '';
        final conflictCols = params['on_conflict']?.split(',');
        final written = <Map<String, dynamic>>[];
        for (final row in incoming) {
          Map<String, dynamic>? existing;
          if (prefer.contains('merge-duplicates') && conflictCols != null) {
            existing = table(name).cast<Map<String, dynamic>?>().firstWhere(
                  (r) => conflictCols.every((c) => '${r![c]}' == '${row[c]}'),
                  orElse: () => null,
                );
          } else if (prefer.contains('merge-duplicates') && row['id'] != null) {
            existing = table(name).cast<Map<String, dynamic>?>().firstWhere((r) => r!['id'] == row['id'], orElse: () => null);
          }
          if (name == 'audit_logs' && row['seq'] != null &&
              table(name).any((r) => r['user_id'] == row['user_id'] && r['seq'] == row['seq'])) {
            return _json({'code': '23505', 'message': 'duplicate key value violates unique constraint "uq_audit_user_seq"'}, 409);
          }
          if (existing != null) {
            existing.addAll(row);
            written.add(existing);
          } else {
            final created = {
              'id': 'id-${++_idCounter}',
              'created_at': DateTime.utc(2026, 1, 1).add(Duration(seconds: _idCounter)).toIso8601String(),
              ...row,
            };
            table(name).add(created);
            written.add(created);
          }
        }
        if (prefer.contains('return=representation')) return _json(written, 201);
        return http.Response('', 201);

      case 'PATCH':
        final changes = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
        final updated = table(name).where((r) => _matches(r, filters)).toList();
        for (final r in updated) {
          r.addAll(changes);
        }
        final prefer = request.headers['Prefer'] ?? request.headers['prefer'] ?? '';
        if (prefer.contains('return=representation')) return _json(updated, 200);
        return http.Response('', 204);

      case 'DELETE':
        final removed = table(name).where((r) => _matches(r, filters)).toList();
        table(name).removeWhere((r) => _matches(r, filters));
        // Emulates trg_flag_key_rotation from migration 009.
        if (name == 'family_members') {
          for (final m in removed) {
            for (final f in table('families').where((f) => f['id'] == m['family_id'])) {
              f['needs_key_rotation'] = true;
              final next = (f['key_version'] as int? ?? 1) + 1;
              f['min_key_version'] = max(f['min_key_version'] as int? ?? 1, next);
            }
          }
        }
        return http.Response('', 204);

      default:
        return _json({'message': 'Unsupported ${request.method}'}, 405);
    }
  }

  http.Response _auth(http.Request request, String endpoint) {
    final build = sessionForSignIn;
    if (build == null || endpoint == 'logout') {
      if (endpoint == 'logout') return http.Response('', 204);
      return _json({'code': 400, 'error_code': 'invalid_credentials', 'msg': 'Invalid login credentials'}, 400);
    }
    final body = request.body.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(request.body) as Map);
    final email = (body['email'] as String? ?? '').toLowerCase();
    final password = body['password'] as String? ?? '';
    if (endpoint == 'signup') {
      if (_accounts.containsKey(email)) {
        return _json({'code': 422, 'error_code': 'user_already_exists', 'msg': 'User already registered'}, 422);
      }
      final metadata = Map<String, dynamic>.from(body['data'] as Map? ?? {});
      _accounts[email] = (password: password, metadata: metadata);
      return _json(build(email, metadata), 200);
    }
    if (endpoint == 'token') {
      final account = _accounts[email];
      if (account == null || account.password != password) {
        return _json({'code': 400, 'error_code': 'invalid_credentials', 'msg': 'Invalid login credentials'}, 400);
      }
      return _json(build(email, account.metadata), 200);
    }
    return _json({'msg': 'Unsupported auth endpoint $endpoint'}, 404);
  }

  /// Supports upload (multipart POST), download (GET), list and remove.
  http.Response _storage(http.Request request, List<String> rest) {
    if (rest.first != 'object') return _json({'message': 'Not found'}, 404);
    var parts = rest.sublist(1);
    if (request.method == 'POST' && parts.first == 'list') {
      final bucket = parts[1];
      final prefix = (jsonDecode(request.body) as Map)['prefix'] as String? ?? '';
      final names = storage.keys
          .where((k) => k.startsWith('$bucket/$prefix/'))
          .map((k) => k.substring('$bucket/$prefix/'.length))
          .toList();
      return _json([for (final n in names) {'name': n, 'id': n}], 200);
    }
    if (request.method == 'DELETE') {
      final bucket = parts.first;
      final prefixes = ((jsonDecode(request.body) as Map)['prefixes'] as List).cast<String>();
      final removed = <Map<String, dynamic>>[];
      for (final p in prefixes) {
        if (storage.remove('$bucket/$p') != null) removed.add({'name': p});
      }
      return _json(removed, 200);
    }
    if (parts.first == 'authenticated' || parts.first == 'public') parts = parts.sublist(1);
    final key = parts.join('/');
    if (request.method == 'POST' || request.method == 'PUT') {
      storage[key] = _multipartFile(request);
      return _json({'Key': key}, 200);
    }
    if (request.method == 'GET') {
      final bytes = storage[key];
      if (bytes == null) return _json({'statusCode': '404', 'error': 'not_found', 'message': 'Object not found'}, 404);
      return http.Response.bytes(bytes, 200, headers: {'content-type': 'application/octet-stream'});
    }
    return _json({'message': 'Unsupported ${request.method}'}, 405);
  }

  /// Extracts the file bytes from a multipart/form-data upload.
  static List<int> _multipartFile(http.Request request) {
    final type = request.headers['content-type'] ?? request.headers['Content-Type'] ?? '';
    final boundary = RegExp(r'boundary=(.+)$').firstMatch(type)?.group(1);
    final body = request.bodyBytes;
    if (boundary == null) return body;
    final text = latin1.decode(body);
    for (final part in text.split('--$boundary')) {
      final headerEnd = part.indexOf('\r\n\r\n');
      if (headerEnd < 0 || !part.substring(0, headerEnd).contains('filename=')) continue;
      var content = part.substring(headerEnd + 4);
      if (content.endsWith('\r\n')) content = content.substring(0, content.length - 2);
      return latin1.encode(content);
    }
    return body;
  }

  static bool _matches(Map<String, dynamic> row, Map<String, String> filters) {
    return filters.entries.every((f) {
      final v = f.value;
      if (v.startsWith('eq.')) return '${row[f.key]}' == v.substring(3);
      if (v.startsWith('neq.')) return '${row[f.key]}' != v.substring(4);
      if (v.startsWith('gt.')) {
        final value = row[f.key];
        if (value == null) return false;
        final bound = v.substring(3);
        final n = num.tryParse(bound);
        if (n != null) return (num.tryParse('$value') ?? 0) > n;
        final a = DateTime.tryParse('$value'), b = DateTime.tryParse(bound);
        return a != null && b != null ? a.isAfter(b) : '$value'.compareTo(bound) > 0;
      }
      if (v.startsWith('lt.')) return (num.tryParse('${row[f.key] ?? 1}') ?? 0) < num.parse(v.substring(3));
      if (v == 'is.null') return row[f.key] == null;
      if (v.startsWith('in.(') && v.endsWith(')')) {
        final options = v.substring(4, v.length - 1).split(',').map((o) => o.replaceAll('"', ''));
        return options.contains('${row[f.key]}');
      }
      return true;
    });
  }

  /// The signed-in user's id and email, read from the request's JWT.
  static ({String? id, String? email}) _caller(http.Request request) {
    final auth = request.headers['Authorization'] ?? request.headers['authorization'] ?? '';
    final parts = auth.replaceFirst('Bearer ', '').split('.');
    if (parts.length != 3) return (id: null, email: null);
    try {
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map;
      return (id: claims['sub'] as String?, email: (claims['email'] as String?)?.toLowerCase());
    } catch (_) {
      return (id: null, email: null);
    }
  }

  /// Emulates the SQL functions from migration 008.
  http.Response _rpc(http.Request request, String name) {
    final caller = _caller(request);
    final params = request.body.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(request.body) as Map);
    switch (name) {
      case 'accept_invitation':
      case 'decline_invitation':
        final inv = table('family_invitations').cast<Map<String, dynamic>?>().firstWhere(
              (i) => i!['id'] == params['invitation_id'] &&
                  '${i['invitee_email']}'.toLowerCase() == caller.email &&
                  i['status'] == 'PENDING',
              orElse: () => null,
            );
        if (inv == null) return _json({'message': 'Invitation not found or no longer valid', 'code': 'P0001'}, 400);
        if (name == 'decline_invitation') {
          inv['status'] = 'DECLINED';
          return _json(null, 200);
        }
        final already = table('family_members').any((m) => m['family_id'] == inv['family_id'] && m['user_id'] == caller.id);
        if (!already) {
          table('family_members').add({
            'id': 'id-${++_idCounter}',
            'family_id': inv['family_id'],
            'user_id': caller.id,
            'role': inv['role'],
            'display_name': inv['invitee_name'],
            'email': caller.email,
            'joined_at': DateTime.now().toUtc().toIso8601String(),
          });
        }
        inv['status'] = 'ACCEPTED';
        return _json(inv['family_id'], 200);
      case 'accept_invitation_code': // migration 010
        final code = '${params['code'] ?? ''}'.toUpperCase();
        final hash = 'sha256:${crypto.sha256.convert(utf8.encode(code))}';
        final inv = table('family_invitations').cast<Map<String, dynamic>?>().firstWhere(
              (i) => i!['invitation_code'] == hash &&
                  i['invitee_email'] == null &&
                  i['status'] == 'PENDING' &&
                  DateTime.parse(i['expires_at'] as String).isAfter(DateTime.now()),
              orElse: () => null,
            );
        if (inv == null) return _json({'message': 'Invitation not found or no longer valid', 'code': 'P0001'}, 400);
        if (table('family_members').any((m) => m['family_id'] == inv['family_id'] && m['user_id'] == caller.id)) {
          return _json({'message': 'You are already in this group', 'code': 'P0001'}, 400);
        }
        table('family_members').add({
          'id': 'id-${++_idCounter}',
          'family_id': inv['family_id'],
          'user_id': caller.id,
          'role': inv['role'],
          'display_name': caller.email,
          'email': caller.email,
          'joined_at': DateTime.now().toUtc().toIso8601String(),
        });
        inv
          ..['status'] = 'ACCEPTED'
          ..['invitee_email'] = caller.email
          ..['invitee_name'] = caller.email;
        return _json(inv['family_id'], 200);
      default:
        return _json(null, 200);
    }
  }

  static List<Map<String, dynamic>> _order(List<Map<String, dynamic>> rows, String? order) {
    if (order == null) return rows;
    final parts = order.split('.');
    final col = parts.first;
    final desc = parts.contains('desc');
    rows.sort((a, b) {
      final x = a[col], y = b[col];
      final c = x is num && y is num ? x.compareTo(y) : '$x'.compareTo('$y');
      return desc ? -c : c;
    });
    return rows;
  }

  static http.Response _json(Object? body, int status) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
}
