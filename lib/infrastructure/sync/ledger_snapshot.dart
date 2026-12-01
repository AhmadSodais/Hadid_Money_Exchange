import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../application/ledger_queries.dart';
import '../database/exchange_database.dart';

typedef SnapshotTables = Map<String, List<String>>;

/// A consistent copy of Hadid's business data. Locally, rows stay JSON
/// strings; on the cloud they are stored as native objects under each table.
abstract final class LedgerSnapshot {
  static const tables = {
    'currencies': 'code',
    'application_settings': 'key',
    'sequences': 'name',
    'customers': 'id',
    'cash_drawers': 'id',
    'accounts': 'id',
    'exchange_rates': 'id',
    'transactions': 'id',
    'journal_entries': 'id',
    'journal_lines': 'id',
    'opening_balances': 'id',
    'reconciliation_records': 'id',
    'transaction_corrections': 'id',
    'sqlite_sequence': 'name',
  };
  static const _settings = "key GLOB 'business.*' OR key GLOB 'posting.*'";
  static const _authors = {
    'exchange_rates': ['created_by'],
    'transactions': ['created_by'],
    'reconciliation_records': ['created_by', 'closed_by'],
    'transaction_corrections': ['created_by'],
  };

  static final _sequenceTables = tables.entries
      .where((e) => e.value == 'id')
      .map((e) => e.key)
      .toList();
  static String get _sequenceFilter =>
      'name IN (${List.filled(_sequenceTables.length, '?').join(',')})';

  static Future<SnapshotTables> capture(DatabaseExecutor db) async {
    final names = {
      for (final row in await db.query('users', columns: ['id', 'username']))
        row['id']: (row['username'] as String).toLowerCase(),
    };
    final result = <String, List<String>>{};
    for (final entry in tables.entries) {
      final sequence = entry.key == 'sqlite_sequence';
      final rows = await db.query(
        entry.key,
        orderBy: entry.value,
        where: sequence
            ? _sequenceFilter
            : entry.key == 'application_settings'
            ? _settings
            : null,
        whereArgs: sequence ? _sequenceTables : null,
      );
      result[entry.key] = [
        for (final row in rows)
          jsonEncode({
            for (final column in row.keys.toList()..sort())
              column:
                  (_authors[entry.key]?.contains(column) ?? false) &&
                      row[column] != null
                  ? names[row[column]] ??
                        (throw StateError('Missing ledger author'))
                  : row[column],
          }),
      ];
    }
    return result;
  }

  /// Canonical digest: null fields omitted so RTDB round-trips match.
  static String digest(SnapshotTables data) => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            for (final entry in data.entries)
              entry.key: [
                for (final row in entry.value) _canonicalRow(jsonDecode(row)),
              ],
          }),
        ),
      )
      .toString();

  /// Older cloud formats hashed the raw row-string lists.
  static String _legacyDigest(SnapshotTables data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();

  static Map<String, Object?> _canonicalRow(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('نسخه پشتیبان ابری ناقص است.');
    }
    return {
      for (final key in raw.keys.map((k) => '$k').toList()..sort())
        if (raw[key] != null) key: raw[key],
    };
  }

  /// Cloud layout matches the POS RTDB shape: `users/{uid}/{table}` as a
  /// real array of row objects (index `0` unused / null; rows from `1`…),
  /// same pattern as categories/customers in the other project.
  static const cloudFormat = 5;

  static const metaKeys = {
    'schema',
    'format',
    'digest',
    'revision',
    'uploadedAt',
  };

  static Map<String, Object?> encode(SnapshotTables data) {
    final out = <String, Object?>{
      'schema': ExchangeDatabase.latestVersion,
      'format': cloudFormat,
      'digest': digest(data),
    };
    for (final entry in data.entries) {
      final encoded = _encodeTable(entry.key, entry.value);
      if (encoded != null) out[entry.key] = encoded;
    }
    return out;
  }

  /// POS-style list: `[null, rowId1, rowId2, …]` for integer ids, or
  /// `[null, …rows]` for string-key tables. Empty tables are omitted.
  static List<Object?>? _encodeTable(String table, List<String> rows) {
    if (rows.isEmpty) return null;
    final pk = tables[table]!;
    if (pk == 'id') {
      final byId = <int, Map<String, Object?>>{};
      var maxId = 0;
      for (final encoded in rows) {
        final row = _canonicalRow(jsonDecode(encoded));
        final id = row['id'];
        final idInt = id is int ? id : int.parse('$id');
        byId[idInt] = row;
        if (idInt > maxId) maxId = idInt;
      }
      return [null, for (var i = 1; i <= maxId; i++) byId[i]];
    }
    return [null, for (final encoded in rows) _canonicalRow(jsonDecode(encoded))];
  }

  static SnapshotTables decode(Object? value) {
    final envelope = _unwrap(value);
    if (envelope['schema'] != ExchangeDatabase.latestVersion) {
      throw const FormatException('قالب نسخهٔ پشتیبان ابری سازگار نیست.');
    }
    final format = envelope['format'];
    final SnapshotTables result;
    switch (format) {
      case cloudFormat:
        result = _decodePosTables(envelope);
      case 4:
        result = _decodeRIndexedTables(envelope);
      case 3:
        result = _decodeStringTables(envelope);
      case 2:
        result = _decodeDataBlob(envelope['data']);
      case 1:
        result = _decodeLegacyNested(envelope['tables']);
      default:
        throw const FormatException('قالب نسخهٔ پشتیبان ابری سازگار نیست.');
    }
    final expected = format == cloudFormat || format == 4
        ? digest(result)
        : _legacyDigest(result);
    if (envelope['digest'] != expected) {
      throw const FormatException('صحت نسخه پشتیبان ابری تأیید نشد.');
    }
    return result;
  }

  /// Accepts either the flat `users/{uid}` map or a legacy `{ ledger: ... }` wrap.
  static Map _unwrap(Object? value) {
    if (value is! Map) {
      throw const FormatException('قالب نسخهٔ پشتیبان ابری سازگار نیست.');
    }
    final ledger = value['ledger'];
    if (ledger is Map && value['format'] == null) return ledger;
    return value;
  }

  static SnapshotTables _decodePosTables(Map envelope) {
    final result = <String, List<String>>{};
    for (final table in tables.keys) {
      result[table] = _rowsFromPosNode(table, envelope[table]);
    }
    return result;
  }

  static List<String> _rowsFromPosNode(String table, Object? raw) {
    if (raw == null) return const [];
    final pk = tables[table]!;
    final rows = <Map<String, Object?>>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) rows.add(_canonicalRow(item));
      }
    } else if (raw is Map) {
      // Firebase sometimes stores numeric keys as a map; also accepts id maps.
      if (raw['count'] == 0 && raw.length == 1) return const [];
      for (final item in raw.values) {
        if (item is Map) rows.add(_canonicalRow(item));
      }
    } else {
      throw const FormatException('نسخه پشتیبان ابری ناقص است.');
    }
    rows.sort((a, b) {
      final av = a[pk];
      final bv = b[pk];
      if (av is num && bv is num) return av.compareTo(bv);
      return '$av'.compareTo('$bv');
    });
    return [for (final row in rows) jsonEncode(row)];
  }

  static SnapshotTables _decodeRIndexedTables(Map envelope) {
    final result = <String, List<String>>{};
    for (final table in tables.keys) {
      final raw = envelope[table];
      if (raw == null) {
        result[table] = const [];
        continue;
      }
      if (raw is! Map) {
        throw const FormatException('نسخه پشتیبان ابری ناقص است.');
      }
      if (raw['count'] == 0 && raw.keys.length == 1) {
        result[table] = const [];
        continue;
      }
      final rows = <String>[];
      for (var i = 0; i < raw.length; i++) {
        final row = raw['r$i'];
        if (row is! Map) {
          throw const FormatException('نسخه پشتیبان ابری ناقص است.');
        }
        rows.add(jsonEncode(_canonicalRow(row)));
      }
      if (rows.length != raw.length) {
        throw const FormatException('نسخه پشتیبان ابری ناقص است.');
      }
      result[table] = rows;
    }
    return result;
  }

  static SnapshotTables _decodeStringTables(Map envelope) {
    final result = <String, List<String>>{};
    for (final table in tables.keys) {
      final raw = envelope[table];
      if (raw is! String) {
        throw const FormatException('نسخه پشتیبان ابری ناقص است.');
      }
      final rows = jsonDecode(raw);
      if (rows is! List || rows.any((row) => row is! String)) {
        throw const FormatException('نسخه پشتیبان ابری ناقص است.');
      }
      result[table] = rows.cast<String>();
    }
    return result;
  }

  static SnapshotTables _decodeDataBlob(Object? raw) {
    if (raw is! String) {
      throw const FormatException('نسخه پشتیبان ابری ناقص است.');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('نسخه پشتیبان ابری ناقص است.');
    }
    final result = <String, List<String>>{};
    for (final table in tables.keys) {
      final rows = decoded[table];
      if (rows is! List || rows.any((row) => row is! String)) {
        throw const FormatException('نسخه پشتیبان ابری ناقص است.');
      }
      result[table] = rows.cast<String>();
    }
    return result;
  }

  static SnapshotTables _decodeLegacyNested(Object? data) {
    if (data is! Map) {
      throw const FormatException('قالب نسخهٔ پشتیبان ابری سازگار نیست.');
    }
    final result = <String, List<String>>{};
    for (final table in tables.keys) {
      final rows = data[table];
      if (rows is! Map ||
          rows['count'] is! int ||
          rows['count'] != rows.length - 1) {
        throw const FormatException('نسخه پشتیبان ابری ناقص است.');
      }
      result[table] = [
        for (var i = 0; i < rows.length - 1; i++) rows['r$i'] as String,
      ];
    }
    return result;
  }

  /// The caller owns the transaction and has already made a safety backup.
  static Future<void> restore(Transaction txn, SnapshotTables data) async {
    await txn.execute('PRAGMA defer_foreign_keys = ON');
    final users = {
      for (final row in await txn.query('users', columns: ['id', 'username']))
        (row['username'] as String).toLowerCase(): row['id'],
    };
    // Staff accounts are local to each PC. A name used by the ledger but not
    // known here becomes a disabled, password-less placeholder so history
    // stays attributed and the restore is never blocked.
    final missing = <String>{
      for (final entry in _authors.entries)
        for (final encoded in data[entry.key] ?? const <String>[])
          for (final column in entry.value)
            if ((jsonDecode(encoded) as Map)[column] case final String name)
              name.toLowerCase(),
    }..removeAll(users.keys);
    if (missing.isNotEmpty) {
      final roleRows = await txn.query(
        'roles',
        columns: ['id'],
        orderBy: 'id DESC',
        limit: 1,
      );
      if (roleRows.isEmpty) {
        throw StateError('هیچ نقشی برای بازیابی کاربران وجود ندارد.');
      }
      final now = DateTime.now().toUtc().toIso8601String();
      for (final name in missing.toList()..sort()) {
        users[name] = await txn.insert('users', {
          'username': name,
          'display_name': name,
          'role_id': roleRows.first['id'],
          'is_active': 0,
          'created_at': now,
          'updated_at': now,
        });
      }
    }
    final guards =
        (await txn.query(
              'sqlite_master',
              columns: ['name', 'tbl_name', 'sql'],
              where: "type = 'trigger'",
            ))
            .where(
              (row) =>
                  tables.containsKey(row['tbl_name']) ||
                  row['name'] == 'trg_audit_no_delete',
            )
            .toList();
    for (final guard in guards) {
      final name = (guard['name'] as String).replaceAll('"', '""');
      await txn.execute('DROP TRIGGER "$name"');
    }

    // Entries referring to the overwritten ledger remain in the safety backup.
    await txn.delete('audit_logs', where: 'transaction_id IS NOT NULL');
    for (final table in tables.keys.toList().reversed) {
      if (table == 'sqlite_sequence') continue;
      await txn.delete(
        table,
        where: table == 'application_settings' ? _settings : null,
      );
    }
    for (final table in tables.keys) {
      // Inserts into AUTOINCREMENT tables regenerate these rows. Restore the
      // exact source high-water marks after the business rows are inserted.
      if (table == 'sqlite_sequence') {
        await txn.delete(
          table,
          where: _sequenceFilter,
          whereArgs: _sequenceTables,
        );
      }
      final batch = txn.batch();
      for (final encoded in data[table]!) {
        final row = (jsonDecode(encoded) as Map).cast<String, Object?>();
        for (final column in _authors[table] ?? const <String>[]) {
          final username = row[column] as String?;
          if (username == null) continue;
          final id = users[username.toLowerCase()];
          if (id == null)
            throw StateError('حساب محلی «$username» برای بازیابی لازم است.');
          row[column] = id;
        }
        if (table == 'application_settings' &&
            !RegExp(r'^(business|posting)\.').hasMatch(row['key'] as String)) {
          throw const FormatException('تنظیم محلی نامعتبر در نسخه پشتیبان.');
        }
        if (table == 'sqlite_sequence' &&
            !_sequenceTables.contains(row['name'])) {
          throw const FormatException('شمارندهٔ نامعتبر در نسخه پشتیبان.');
        }
        batch.insert(table, row);
      }
      await batch.commit(noResult: true);
    }
    for (final guard in guards) {
      await txn.execute(guard['sql'] as String);
    }
    final problems = await LedgerQueries(txn).integrityProblems();
    if (problems.isNotEmpty) throw StateError(problems.first);
    if (digest(await capture(txn)) != digest(data)) {
      throw StateError('داده‌های بازیابی‌شده با نسخهٔ ابری مطابقت ندارند.');
    }
  }
}
