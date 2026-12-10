import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('MedicineCatalogRepository Search Ranking (Issue 14)', () {
    Future<Database> createMockDb({required bool withFts}) async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await db.execute('''
        CREATE TABLE medicines (
          id INTEGER PRIMARY KEY,
          brand_name TEXT NOT NULL,
          active_salt TEXT NOT NULL,
          strength TEXT,
          dosage_form TEXT NOT NULL,
          pack_quantity INTEGER NOT NULL
        )
      ''');

      if (withFts) {
        await db.execute('''
          CREATE VIRTUAL TABLE medicines_fts USING fts5(
            brand_name,
            active_salt,
            content='medicines',
            content_rowid='id'
          )
        ''');
      }

      const seed = [
        (1, 'Adoloc 20mg Capsule', 'Omeprazole', '20mg', 'Capsule', 10),
        (2, 'Aeldolo 650mg Tablet', 'Paracetamol', '650mg', 'Tablet', 10),
        (3, 'Aldoloc 20 mg/50 mg Tablet', 'Furosemide + Spironolactone', '20mg + 50mg', 'Tablet', 10),
        (4, 'Aldolot N 5mg Tablet', 'Norethisterone', '5mg', 'Tablet', 10),
        (5, 'Andolon 50mg Injection', 'Nandrolone Decanoate', '50mg', 'Injection', 1),
        (6, 'Dolo 650 Tablet', 'Paracetamol', '650mg', 'Tablet', 15),
        (7, 'Dolo 500 Tablet', 'Paracetamol', '500mg', 'Tablet', 15),
        (8, 'Dolo 500 Tablet', 'Paracetamol', '500mg', 'Tablet', 10),
        (9, 'Pan-D Capsule PR', 'Domperidone + Pantoprazole', '30mg + 40mg', 'Capsule', 15),
        (10, 'Aspan-DSR Capsule', 'Domperidone + Pantoprazole', '30mg + 40mg', 'Capsule', 10),
        (11, 'Dolonex DT 20mg Tablet', 'Piroxicam', '20mg', 'Tablet', 10),
      ];

      for (final row in seed) {
        await db.insert('medicines', {
          'id': row.$1,
          'brand_name': row.$2,
          'active_salt': row.$3,
          'strength': row.$4,
          'dosage_form': row.$5,
          'pack_quantity': row.$6,
        });
      }

      if (withFts) {
        await db.execute('''
          INSERT INTO medicines_fts(rowid, brand_name, active_salt)
          SELECT id, brand_name, active_salt FROM medicines
        ''');
      }

      return db;
    }

    test('Ranks Dolo variants before Aeldolo/Aldoloc when FTS5 is active', () async {
      final db = await createMockDb(withFts: true);
      addTearDown(db.close);

      final repo = MedicineCatalogRepository(
        BundledDbHelper.instance,
        dbProvider: () async => db,
      );

      final doloResults = await repo.searchMedicines('dolo');
      expect(doloResults, isNotEmpty);
      expect(doloResults.first.brandName, startsWith('Dolo '));
      expect(doloResults.take(2).every((r) => r.brandName.startsWith('Dolo ')), isTrue);
      // Duplicate Dolo 500 Tablet entries should be deduplicated
      expect(doloResults.where((r) => r.brandName == 'Dolo 500 Tablet').length, equals(1));

      final panDResults = await repo.searchMedicines('pan d');
      expect(panDResults.first.brandName, equals('Pan-D Capsule PR'));
    });

    test('Ranks Dolo variants before Aeldolo/Aldoloc in non-FTS5 LIKE fallback (Android compatibility)', () async {
      final db = await createMockDb(withFts: false);
      addTearDown(db.close);

      final repo = MedicineCatalogRepository(
        BundledDbHelper.instance,
        dbProvider: () async => db,
      );

      final doloResults = await repo.searchMedicines('dolo');
      expect(doloResults, isNotEmpty);
      // Must rank Dolo ahead of Adoloc/Aeldolo/Aldoloc
      expect(doloResults[0].brandName, startsWith('Dolo '));
      expect(doloResults[1].brandName, startsWith('Dolo '));
      final aeldoloIdx = doloResults.indexWhere((m) => m.brandName.startsWith('Aeldolo'));
      final dolo650Idx = doloResults.indexWhere((m) => m.brandName == 'Dolo 650 Tablet');
      expect(dolo650Idx, lessThan(aeldoloIdx));

      final dolo650Results = await repo.searchMedicines('dolo 650');
      expect(dolo650Results.first.brandName, equals('Dolo 650 Tablet'));

      final panDResults = await repo.searchMedicines('pan d');
      expect(panDResults.first.brandName, equals('Pan-D Capsule PR'));
    });

    test('Real bundled 246k DB ranks Dolo, Dolo 650, Pan-D, and Livogen at #1', () async {
      final dbFile = File('assets/database/indian_medicines.db');
      if (!dbFile.existsSync()) return;

      final db = await databaseFactoryFfi.openDatabase(
        dbFile.absolute.path,
        options: OpenDatabaseOptions(readOnly: true),
      );
      addTearDown(db.close);

      final repo = MedicineCatalogRepository(
        BundledDbHelper.instance,
        dbProvider: () async => db,
      );

      final dolo = await repo.searchMedicines('dolo');
      expect(dolo.take(5).every((m) => m.brandName.toLowerCase().startsWith('dolo')), isTrue);
      expect(dolo.any((m) => m.brandName == 'Dolo 650 Tablet'), isTrue);

      final dolo650 = await repo.searchMedicines('dolo 650');
      expect(dolo650.first.brandName, equals('Dolo 650 Tablet'));

      final panD = await repo.searchMedicines('pan d');
      expect(panD.first.brandName, equals('Pan-D Capsule PR'));

      final livogen = await repo.searchMedicines('livogen');
      expect(livogen.first.brandName.toLowerCase(), startsWith('livogen'));
    });
  });
}
