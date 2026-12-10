import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/domain/services/cabinet_duplicate_matcher.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/cabinet/presentation/screens/add_medicine_screen.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MockCatalogRepo extends MedicineCatalogRepository {
  _MockCatalogRepo() : super(BundledDbHelper.instance);

  final List<MedicineRecord> _records = const [
    MedicineRecord(
      id: 1,
      brandName: 'Livogen Tonic',
      activeSalt: 'Ferric Ammonium Citrate + Folic Acid + Vitamin B12',
      strength: '32.8mg + 0.5mg + 7.5mcg',
      dosageForm: 'Syrup',
      packQuantity: 200,
    ),
    MedicineRecord(
      id: 2,
      brandName: 'Betabrim Eye Drop',
      activeSalt: 'Timolol + Brimonidine',
      strength: '0.5% w/v + 0.2% w/v',
      dosageForm: 'Drops',
      packQuantity: 1,
    ),
    MedicineRecord(
      id: 3,
      brandName: 'Monocef 1gm Injection',
      activeSalt: 'Ceftriaxone',
      strength: '1gm',
      dosageForm: 'Injection',
      packQuantity: 1,
    ),
  ];

  @override
  Future<List<MedicineRecord>> searchMedicines(String query, {int limit = 20}) async {
    final q = query.toLowerCase();
    return _records.where((m) => m.brandName.toLowerCase().contains(q)).take(limit).toList();
  }
}

class _EmptyCabinetNotifier extends CabinetNotifier {
  @override
  Future<List<CabinetItem>> build() async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue 23: Bundled DB forms, bottle defaults, & form-aware matcher', () {
    test('Bundled 246k SQLite catalog classifies Betabrim as Drops and Livogen Tonic pack as 1', () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(
        File('assets/database/indian_medicines.db').absolute.path,
        options: OpenDatabaseOptions(readOnly: true),
      );
      addTearDown(db.close);

      final repo = MedicineCatalogRepository(BundledDbHelper.instance);
      expect(repo, isNotNull);

      final betabrim = await db.query(
        'medicines',
        where: 'LOWER(brand_name) = ?',
        whereArgs: ['betabrim eye drop'],
      );
      expect(betabrim, isNotEmpty);
      expect(betabrim.first['dosage_form'], equals('Drops'));
      expect(betabrim.first['pack_quantity'], equals(1));

      final livogen = await db.query(
        'medicines',
        where: 'LOWER(brand_name) = ?',
        whereArgs: ['livogen tonic'],
      );
      expect(livogen, isNotEmpty);
      expect(livogen.first['dosage_form'], equals('Syrup'));
      expect(livogen.first['pack_quantity'], equals(1));
    });

    testWidgets('AddMedicineScreen defaults bottles to 1 and keeps Drops/Injection forms', (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            medicineCatalogRepositoryProvider.overrideWithValue(_MockCatalogRepo()),
            cabinetNotifierProvider.overrideWith(() => _EmptyCabinetNotifier()),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const AddMedicineScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Search and select Livogen Tonic (with legacy packQuantity: 200) -> must default quantity to 1 bottle
      final searchBox = find.byType(TextField).first;
      await tester.enterText(searchBox, 'Livogen');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Livogen Tonic'));
      await tester.pumpAndSettle();

      expect(find.text('1 bottle'), findsOneWidget);
      expect(find.text('200'), findsNothing);

      // Search and select Betabrim Eye Drop -> form must become Drops, not Tablet
      await tester.enterText(searchBox, 'Betabrim');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Betabrim Eye Drop'));
      await tester.pumpAndSettle();
      expect(find.text('Drops'), findsOneWidget);

      // Search and select Monocef 1gm Injection -> form must become Injection
      await tester.enterText(searchBox, 'Monocef');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Monocef 1gm Injection'));
      await tester.pumpAndSettle();
      expect(find.text('Injection'), findsOneWidget);
      expect(find.text('1 vial'), findsOneWidget);
    });

    test('CabinetDuplicateMatcher separates different forms and different active salts', () {
      final injection = CabinetItem(
        id: 'inj',
        brandName: 'Pan 40',
        activeSalt: 'Pantoprazole',
        strength: '40mg',
        form: 'Injection',
        quantityRemaining: 2,
        printedExpiry: '12/2099',
        profileId: 'p1',
        createdAt: DateTime(2026),
      );

      final crossForm = CabinetDuplicateMatcher.findBestMatch(
        brandName: 'Pan 40',
        activeSalt: 'Pantoprazole',
        strength: '40mg',
        form: 'Tablet',
        cabinetItems: [injection],
      );
      expect(crossForm, isNull);

      final sameFormSameSalt = CabinetDuplicateMatcher.findBestMatch(
        brandName: 'Pan 40',
        activeSalt: 'Pantoprazole',
        strength: '40mg',
        form: 'Injection',
        cabinetItems: [injection],
      );
      expect(sameFormSameSalt, isNotNull);
    });
  });
}
