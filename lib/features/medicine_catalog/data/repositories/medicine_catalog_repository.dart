import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite/sqflite.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';

final medicineCatalogRepositoryProvider = Provider<MedicineCatalogRepository>((ref) {
  return MedicineCatalogRepository(BundledDbHelper.instance);
});

class MedicineCatalogRepository {
  final BundledDbHelper _dbHelper;
  final Future<Database> Function()? dbProvider;

  MedicineCatalogRepository(
    this._dbHelper, {
    this.dbProvider,
  });

  Future<Database> get _database =>
      dbProvider != null ? dbProvider!() : _dbHelper.database;

  /// Relevance ranking expression prioritizing exact and prefix brand matches
  /// ahead of inner-word or mid-string substring matches (e.g. Dolo before Aeldolo).
  static const String _rankOrderSql = '''
    CASE
      WHEN LOWER(m.brand_name) = ? OR REPLACE(LOWER(m.brand_name), '-', ' ') = ? THEN 0
      WHEN REPLACE(LOWER(m.brand_name), '-', ' ') LIKE ? THEN 1
      WHEN LOWER(m.brand_name) LIKE ? THEN 2
      WHEN REPLACE(LOWER(m.brand_name), '-', ' ') LIKE ? THEN 3
      WHEN LOWER(m.brand_name) LIKE ? THEN 4
      WHEN LOWER(m.active_salt) = ? OR LOWER(m.active_salt) LIKE ? THEN 5
      ELSE 6
    END ASC,
    LENGTH(m.brand_name) ASC,
    m.brand_name ASC
  ''';

  /// Autocomplete search across 246k medicines with exact/prefix brand ranking.
  /// Uses FTS5 when available and falls back to ranked tokenized LIKE on Android
  /// SQLite builds lacking FTS5 or for mid-word/strength queries.
  Future<List<MedicineRecord>> searchMedicines(String query, {int limit = 20}) async {
    final rawClean = query.trim();
    if (rawClean.isEmpty) return [];

    final db = await _database;
    final tokens = rawClean
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();

    final normQuery = tokens.isNotEmpty ? tokens.join(' ') : rawClean.toLowerCase();
    final firstToken = tokens.isNotEmpty ? tokens.first : normQuery;
    final hasSignificantToken = tokens.any((t) => t.length >= 2);
    final fetchLimit = limit * 2;

    final rankArgs = <Object>[
      rawClean.toLowerCase(),
      normQuery,
      '$normQuery %',
      '$normQuery%',
      '% $normQuery%',
      '$firstToken%',
      normQuery,
      '$normQuery%',
    ];

    if (hasSignificantToken) {
      try {
        final ftsQuery = tokens.map((t) => '"$t"*').join(' ');
        final results = await db.rawQuery('''
          SELECT m.*
          FROM medicines m
          JOIN medicines_fts fts ON m.id = fts.rowid
          WHERE medicines_fts MATCH ?
          ORDER BY $_rankOrderSql
          LIMIT ?
        ''', [ftsQuery, ...rankArgs, fetchLimit]);

        if (results.isNotEmpty) {
          return _deduplicateAndLimit(results, limit);
        }
      } catch (_) {
        // Fallback to ranked LIKE query if FTS5 is unavailable on device
      }
    }

    final searchTokens = tokens.isNotEmpty ? tokens : [rawClean.toLowerCase()];
    final whereClauses = List.filled(
      searchTokens.length,
      '(m.brand_name LIKE ? OR m.active_salt LIKE ? OR m.strength LIKE ?)',
    ).join(' AND ');

    final whereArgs = <Object>[];
    for (final token in searchTokens) {
      final pattern = '%$token%';
      whereArgs.addAll([pattern, pattern, pattern]);
    }

    final results = await db.rawQuery('''
      SELECT m.*
      FROM medicines m
      WHERE $whereClauses
      ORDER BY $_rankOrderSql
      LIMIT ?
    ''', [...whereArgs, ...rankArgs, fetchLimit]);

    return _deduplicateAndLimit(results, limit);
  }

  List<MedicineRecord> _deduplicateAndLimit(
    List<Map<String, Object?>> rows,
    int limit,
  ) {
    final seenKeys = <String>{};
    final List<MedicineRecord> records = [];

    for (final map in rows) {
      final record = MedicineRecord.fromMap(map);
      final key =
          '${record.brandName.toLowerCase()}|${record.activeSalt.toLowerCase()}|${record.strength.toLowerCase()}|${record.dosageForm.toLowerCase()}';
      if (seenKeys.add(key)) {
        records.add(record);
        if (records.length >= limit) break;
      }
    }
    return records;
  }

  /// Retrieve all brand equivalents sharing the specified active salt.
  Future<List<MedicineRecord>> findByActiveSalt(String activeSalt) async {
    final cleanSalt = activeSalt.trim();
    if (cleanSalt.isEmpty) return [];

    final db = await _database;
    final results = await db.rawQuery('''
      SELECT * FROM medicines
      WHERE LOWER(active_salt) = LOWER(?)
      ORDER BY brand_name ASC
    ''', [cleanSalt]);

    return results.map((map) => MedicineRecord.fromMap(map)).toList();
  }

  /// Retrieve all medicines in catalog
  Future<List<MedicineRecord>> getAllMedicines({int limit = 100}) async {
    final db = await _database;
    final results = await db.query(
      'medicines',
      orderBy: 'brand_name ASC',
      limit: limit,
    );
    return results.map((map) => MedicineRecord.fromMap(map)).toList();
  }
}
