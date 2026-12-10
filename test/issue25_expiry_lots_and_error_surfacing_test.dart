import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/chemist_counter/data/models/chemist_cart_item.dart';
import 'package:medwise/features/chemist_counter/presentation/controllers/chemist_counter_controller.dart';
import 'package:medwise/features/chemist_counter/presentation/screens/chemist_counter_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestDbHelper implements CabinetDbHelper {
  final Database db;
  _TestDbHelper(this.db);

  @override
  Future<Database> get database async => db;

  @override
  Future<Database> openAt(DatabaseFactory factory, String path) =>
      CabinetDbHelper.instance.openAt(factory, path);

  @override
  Future<void> close() => db.close();
}

class _FailingCabinetNotifier extends CabinetNotifier {
  @override
  Future<List<CabinetItem>> build() async => const [];

  @override
  Future<void> addItems(List<CabinetItem> items) async {
    throw StateError('Simulated SQLite write error');
  }
}

class _SeededCartNotifier extends ChemistCartNotifier {
  _SeededCartNotifier(List<ChemistCartItem> items) {
    state = List.of(items);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue 25: Separate expiry lots on top-up & checkout error surfacing', () {
    late _TestDbHelper helper;
    late CabinetRepository repo;

    setUp(() async {
      sqfliteFfiInit();
      final db = await CabinetDbHelper.instance.openAt(
        databaseFactoryFfi,
        inMemoryDatabasePath,
      );
      helper = _TestDbHelper(db);
      repo = CabinetRepository(helper);
    });

    tearDown(() => helper.close());

    test('Creates separate lot when new expiry differs or existing pack is opened, and increments when matching', () async {
      final existing = CabinetItem(
        id: 'pack-1',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 10,
        packQuantity: 15,
        printedExpiry: '04/2028',
        profileId: 'profile-primary-self',
        createdAt: DateTime(2026),
      );
      await repo.addCabinetItem(existing);

      final container = ProviderContainer(
        overrides: [cabinetRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);

      await container.read(cabinetNotifierProvider.future);
      final notifier = container.read(cabinetNotifierProvider.notifier);

      // Different later expiry must NOT overwrite existing pack's 04/2028 expiry
      final newLot = await notifier.topUpExistingItem(
        existingItem: existing,
        additionalQuantity: 15,
        enteredExpiryRaw: '09/2029',
      );
      expect(newLot.id, isNot(equals(existing.id)));
      expect(newLot.printedExpiry, equals('09/2029'));
      expect(newLot.quantityRemaining, equals(15.0));

      final originalAfter = await repo.getCabinetItemById(existing.id);
      expect(originalAfter!.printedExpiry, equals('04/2028'));
      expect(originalAfter.quantityRemaining, equals(10.0));

      // Matching expiry on unopened existing pack merges cleanly
      final merged = await notifier.topUpExistingItem(
        existingItem: existing,
        additionalQuantity: 5,
        enteredExpiryRaw: '04/2028',
      );
      expect(merged.id, equals(existing.id));
      expect(merged.quantityRemaining, equals(15.0));
    });

    test('addItems rolls back entire batch cleanly on DB failure and throws', () async {
      final valid = CabinetItem(
        id: 'batch-1',
        brandName: 'Pan-D',
        activeSalt: 'Pantoprazole + Domperidone',
        strength: '40mg + 30mg',
        form: 'Capsule',
        quantityRemaining: 15,
        packQuantity: 15,
        printedExpiry: '12/2028',
        profileId: 'profile-primary-self',
        createdAt: DateTime(2026),
      );
      final container = ProviderContainer(
        overrides: [cabinetRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);
      await container.read(cabinetNotifierProvider.future);

      final notifier = container.read(cabinetNotifierProvider.notifier);
      // Duplicate ID forces ConflictAlgorithm.abort on second insert
      await expectLater(
        notifier.addItems([valid, valid]),
        throwsA(isA<DatabaseException>()),
      );
      expect(await repo.getCabinetItemById(valid.id), isNull);
    });

    testWidgets('ChemistCounterScreen keeps cart intact and shows error SnackBar if cabinet save fails', (WidgetTester tester) async {
      final container = ProviderContainer(
        overrides: [
          cabinetNotifierProvider.overrideWith(() => _FailingCabinetNotifier()),
          chemistCartProvider.overrideWith(
            (ref) => _SeededCartNotifier(const [
              ChemistCartItem(
                id: 'rx-1',
                brandName: 'Dolo 650 Tablet',
                activeSalt: 'Paracetamol',
                prescribedStrength: '650mg',
                quantityPrescribed: 15,
                packQuantity: 15,
              ),
            ]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const ChemistCounterScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add Purchased to Cabinet'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip (Unmarked)'));
      await tester.pumpAndSettle();

      expect(container.read(chemistCartProvider).length, equals(1));
      expect(
        find.text('Could not save the purchase. Your cart is available to retry.'),
        findsOneWidget,
      );
    });
  });
}
