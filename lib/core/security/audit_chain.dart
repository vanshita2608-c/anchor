import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// One audit entry as stored in `audit_logs`.
class ChainedEntry {
  final int? seq;
  final String action;
  final String? targetType;
  final String? targetId;
  final String? occurredAt;
  final String? prevHash;
  final String? entryHash;

  const ChainedEntry({
    required this.seq,
    required this.action,
    this.targetType,
    this.targetId,
    this.occurredAt,
    this.prevHash,
    this.entryHash,
  });

  factory ChainedEntry.fromRow(Map<String, dynamic> row) => ChainedEntry(
        seq: row['seq'] as int?,
        action: row['action'] as String,
        targetType: row['target_type'] as String?,
        targetId: row['target_id'] as String?,
        occurredAt: row['occurred_at'] as String?,
        prevHash: row['prev_hash'] as String?,
        entryHash: row['entry_hash'] as String?,
      );
}

/// Outcome of checking a user's audit chain.
class AuditIntegrity {
  final int verified;
  final int legacy;
  final String? problem;
  final int? brokenAtSeq;

  const AuditIntegrity({required this.verified, required this.legacy, this.problem, this.brokenAtSeq});

  bool get intact => problem == null;
}

/// Tamper-evident audit log: every entry carries an HMAC-SHA256 over its
/// contents and the previous entry's hash, keyed with a key derived from the
/// user's vault key. Without that key (which never leaves the device), nobody,
/// including the database operator, can edit, reorder, insert or delete entries
/// without the chain failing verification.
class AuditChain {
  AuditChain._();

  static const String genesis = 'GENESIS';
  static final _hmac = Hmac.sha256();

  /// HKDF-SHA256(vault key, "anchor-audit-chain-v1"): a key used only for this.
  static Future<SecretKey> chainKey(SecretKey vaultKey) =>
      Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
        secretKey: vaultKey,
        nonce: utf8.encode('anchor-audit'),
        info: utf8.encode('anchor-audit-chain-v1'),
      );

  static Future<String> hash({
    required SecretKey key,
    required int seq,
    required String occurredAt,
    required String action,
    required String? targetType,
    required String? targetId,
    required String prevHash,
  }) async {
    final message = [seq, occurredAt, action, targetType ?? '', targetId ?? '', prevHash].join('|');
    final mac = await _hmac.calculateMac(utf8.encode(message), secretKey: key);
    return base64Url.encode(mac.bytes);
  }

  /// Checks [entries] (any order). [lastSeenSeq] is the newest position this
  /// device has written or verified; a chain shorter than that was truncated.
  static Future<AuditIntegrity> verify(List<ChainedEntry> entries, SecretKey key, {int? lastSeenSeq}) async {
    final legacy = entries.where((e) => e.seq == null || e.entryHash == null).length;
    final chained = entries.where((e) => e.seq != null && e.entryHash != null).toList()
      ..sort((a, b) => a.seq!.compareTo(b.seq!));

    var expectedPrev = genesis;
    var expectedSeq = chained.isEmpty ? 1 : chained.first.seq!;
    if (chained.isNotEmpty && chained.first.seq != 1) {
      return AuditIntegrity(verified: 0, legacy: legacy, problem: 'The first ${chained.first.seq! - 1} entries are missing.', brokenAtSeq: 1);
    }
    var verified = 0;
    for (final e in chained) {
      if (e.seq != expectedSeq) {
        return AuditIntegrity(
          verified: verified,
          legacy: legacy,
          problem: e.seq! < expectedSeq ? 'Entry #${e.seq} appears twice.' : 'Entries #$expectedSeq to #${e.seq! - 1} were deleted.',
          brokenAtSeq: expectedSeq,
        );
      }
      if (e.prevHash != expectedPrev) {
        return AuditIntegrity(verified: verified, legacy: legacy, problem: 'Entry #${e.seq} is not linked to the one before it.', brokenAtSeq: e.seq);
      }
      final recomputed = await hash(
        key: key,
        seq: e.seq!,
        occurredAt: e.occurredAt ?? '',
        action: e.action,
        targetType: e.targetType,
        targetId: e.targetId,
        prevHash: e.prevHash!,
      );
      if (recomputed != e.entryHash) {
        return AuditIntegrity(verified: verified, legacy: legacy, problem: 'Entry #${e.seq} was altered.', brokenAtSeq: e.seq);
      }
      expectedPrev = e.entryHash!;
      expectedSeq++;
      verified++;
    }
    if (lastSeenSeq != null && expectedSeq - 1 < lastSeenSeq) {
      return AuditIntegrity(
        verified: verified,
        legacy: legacy,
        problem: 'The newest ${lastSeenSeq - (expectedSeq - 1)} entries were deleted.',
        brokenAtSeq: expectedSeq,
      );
    }
    return AuditIntegrity(verified: verified, legacy: legacy);
  }
}
