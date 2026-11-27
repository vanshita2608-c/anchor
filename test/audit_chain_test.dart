import 'package:anchor/core/security/audit_chain.dart';
import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

void main() {
  final repo = VaultRepository();
  late FakeSupabaseServer server;
  List<Map<String, dynamic>> chain() =>
      server.table('audit_logs').where((r) => r['seq'] != null).toList()..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
    await KeyHierarchyManager().setupNewVault('audit-master-1');
  });

  test('entries are numbered and each one is linked to the one before', () async {
    server.table('audit_logs').add({'id': 'old', 'user_id': atharva.id, 'action': 'DOCUMENT_ADDED'}); // pre-chain entry
    await repo.addPassword(websiteTitle: 'A', username: 'a', password: 'p', category: 'Wi-Fi');
    await repo.logEvent('VAULT_UNLOCKED');
    await repo.addEmergencyContact(name: 'C', relationship: 'R', phone: '1');

    final rows = chain();
    expect(rows.map((r) => r['seq']), [1, 2, 3]);
    expect(rows.first['prev_hash'], AuditChain.genesis);
    expect(rows[1]['prev_hash'], rows[0]['entry_hash']);
    expect(rows[2]['prev_hash'], rows[1]['entry_hash']);

    final result = await repo.verifyAuditLog();
    expect(result.intact, isTrue);
    expect(result.verified, 3);
    expect(result.legacy, 1, reason: 'entries from before the chain are counted, not judged');
  });

  test('events logged at the same moment still get distinct positions', () async {
    await Future.wait([for (var i = 0; i < 5; i++) repo.logEvent('VAULT_UNLOCKED')]);
    expect(chain().map((r) => r['seq']), [1, 2, 3, 4, 5, 6, 7, 8]);
    expect((await repo.verifyAuditLog()).intact, isTrue);
  });

  test('editing an entry is detected', () async {
    final victim = chain()[2];
    final original = victim['action'];
    victim['action'] = 'NOTHING_HAPPENED';
    final result = await repo.verifyAuditLog();
    expect(result.intact, isFalse);
    expect(result.problem, 'Entry #3 was altered.');
    victim['action'] = original;
  });

  test('deleting an entry in the middle is detected', () async {
    final removed = chain()[3];
    server.table('audit_logs').remove(removed);
    expect((await repo.verifyAuditLog()).problem, 'Entries #4 to #4 were deleted.');
    server.table('audit_logs').add(removed);
  });

  test('deleting the newest entries is detected by this device', () async {
    final newest = chain().sublist(6);
    server.table('audit_logs').removeWhere(newest.contains);
    expect((await repo.verifyAuditLog()).problem, 'The newest 2 entries were deleted.');
    server.table('audit_logs').addAll(newest);
    expect((await repo.verifyAuditLog()).intact, isTrue);
  });

  test('someone without the vault key cannot forge a valid entry', () async {
    final tail = chain().last;
    final forgedKey = SecretKey(List.filled(32, 7));
    const occurredAt = '2026-11-27T10:00:00Z';
    server.table('audit_logs').add({
      'id': 'forged', 'user_id': atharva.id, 'action': 'VAULT_EXPORTED', 'seq': (tail['seq'] as int) + 1,
      'occurred_at': occurredAt, 'prev_hash': tail['entry_hash'],
      'entry_hash': await AuditChain.hash(
          key: forgedKey, seq: (tail['seq'] as int) + 1, occurredAt: occurredAt,
          action: 'VAULT_EXPORTED', targetType: 'VAULT', targetId: null, prevHash: tail['entry_hash'] as String),
    });
    expect((await repo.verifyAuditLog()).problem, 'Entry #9 was altered.');
    server.table('audit_logs').removeWhere((r) => r['id'] == 'forged');
  });

  test('a duplicated entry is detected', () async {
    final copy = Map<String, dynamic>.of(chain()[1])..['id'] = 'dup';
    server.table('audit_logs').add(copy);
    expect((await repo.verifyAuditLog()).problem, 'Entry #2 appears twice.');
    server.table('audit_logs').removeWhere((r) => r['id'] == 'dup');
  });
}
