import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../application/ledger_queries.dart';
import '../database/exchange_database.dart';

typedef SnapshotTables = Map<String, List<String>>;

/// A consistent copy of Hadid's business data. Rows are encoded as strings
/// so RTDB preserves null columns and exact 64-bit SQLite integers.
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

  static String digest(SnapshotTables data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();

  static Map<String, Object?> encode(SnapshotTables data) => {
    'schema': ExchangeDatabase.latestVersion,
    'format': 1,
    'digest': digest(data),
    'tables': {
      for (final entry in data.entries)
        entry.key: {
          'count': entry.value.length,
          for (var i = 0; i < entry.value.length; i++) 'r$i': entry.value[i],
        },
    },
  };

  static SnapshotTables decode(Object? value) {
    if (value is! Map ||
        value['format'] != 1 ||
        value['schema'] != ExchangeDatabase.latestVersion ||
        value['tables'] is! Map) {
      throw const FormatException('قالب نسخهٔ پشتیبان ابری سازگار نیست.');
    }
    final data = value['tables'] as Map;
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
    if (value['digest'] != digest(result)) {
      throw const FormatException('صحت نسخه پشتیبان ابری تأیید نشد.');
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
