import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/domain/services/dose_depletion_service.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue 24: Atomic dose logging, expiry/shortage blocking & shared antibiotic calendar', () {
    late _TestDbHelper helper;
    late CabinetRepository repo;
    late DoseDepletionService service;

    final validPack = CabinetItem(
      id: 'cab-1',
      brandName: 'Augmentin 625',
      activeSalt: 'Amoxycillin + Clavulanic Acid',
      strength: '500mg + 125mg',
      form: 'Tablet',
      quantityRemaining: 10,
      packQuantity: 10,
      printedExpiry: '12/2099',
      profileId: 'profile-primary-self',
      createdAt: DateTime(2026),
    );
    const slotAm = IntakeSchedule(
      id: 'slot-am',
      cabinetItemId: 'cab-1',
      profileId: 'profile-primary-self',
      timeOfDay: '08:00',
      doseAmount: 2,
      isAntibiotic: true,
      courseTotalDays: 5,
    );
    const slotPm = IntakeSchedule(
      id: 'slot-pm',
      cabinetItemId: 'cab-1',
      profileId: 'profile-primary-self',
      timeOfDay: '20:00',
      doseAmount: 2,
      isAntibiotic: true,
      courseTotalDays: 5,
    );

    setUp(() async {
      sqfliteFfiInit();
      final db = await CabinetDbHelper.instance.openAt(
        databaseFactoryFfi,
        inMemoryDatabasePath,
      );
      helper = _TestDbHelper(db);
      repo = CabinetRepository(helper);
      service = DoseDepletionService(repo);
      await repo.addCabinetItem(validPack);
      await repo.addSchedule(slotAm);
      await repo.addSchedule(slotPm);
    });

    tearDown(() => helper.close());

    test('Rolls back dose_logs cleanly if stock deduction fails mid-transaction', () async {
      await helper.db.execute(
        "CREATE TRIGGER fail_stock BEFORE UPDATE ON cabinet_items BEGIN SELECT RAISE(ABORT, 'disk error'); END",
      );

      await expectLater(
        service.markDoseTaken(
          schedule: slotAm,
          item: validPack,
          now: DateTime(2026, 12, 10, 8, 5),
        ),
        throwsA(isA<DatabaseException>()),
      );

      // Transaction rolled back: no orphaned dose log, stock unchanged at 10
      expect(await repo.getDoseLogsForDate('2026-12-10'), isEmpty);
      expect((await repo.getCabinetItemById(validPack.id))!.quantityRemaining, equals(10));
    });

    test('Blocks expired packs and short stock (< doseAmount) without consuming daily slot', () async {
      await repo.updateCabinetItem(validPack.copyWith(printedExpiry: '01/2000'));
      final expiredRes = await service.markDoseTaken(
        schedule: slotAm,
        item: validPack,
        now: DateTime(2026, 12, 10, 8, 5),
      );
      expect(expiredRes.wasBlocked, isTrue);

      await repo.updateCabinetItem(validPack.copyWith(printedExpiry: '12/2099', quantityRemaining: 1));
      final shortRes = await service.markDoseTaken(
        schedule: slotAm,
        item: validPack,
        now: DateTime(2026, 12, 10, 8, 6),
      );
      expect(shortRes.wasBlocked, isTrue);

      expect(await repo.getDoseLogsForDate('2026-12-10'), isEmpty);
      expect((await repo.getCabinetItemById(validPack.id))!.quantityRemaining, equals(1));
    });

    test('Shares antibiotic course_start across AM/PM slots and ends after final day', () async {
      final loadedAm = (await repo.getSchedule(slotAm.id))!;
      final loadedPm = (await repo.getSchedule(slotPm.id))!;

      expect(loadedAm.courseStart, isNotNull);
      expect(loadedAm.courseStart, equals(loadedPm.courseStart));

      final startDate = DateTime.parse(loadedAm.courseStart!);
      expect(loadedAm.dayOn(startDate), equals(1));
      expect(loadedPm.dayOn(startDate), equals(1));
      expect(loadedAm.dayOn(startDate.add(const Duration(days: 4))), equals(5));
      expect(loadedAm.isActiveOn(startDate.add(const Duration(days: 4))), isTrue);
      expect(loadedAm.isActiveOn(startDate.add(const Duration(days: 5))), isFalse);
      expect(loadedPm.isActiveOn(startDate.add(const Duration(days: 5))), isFalse);
    });
  });
}
