import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/dose_log.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/profiles/data/models/family_profile.dart';
import 'package:medwise/features/profiles/data/repositories/profile_repository.dart';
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

  group('Issue 20: Profile save preserves child cabinet, schedule, and log rows', () {
    late _TestDbHelper helper;
    late ProfileRepository profileRepo;
    late CabinetRepository cabinetRepo;

    setUp(() async {
      sqfliteFfiInit();
      final db = await CabinetDbHelper.instance.openAt(
        databaseFactoryFfi,
        inMemoryDatabasePath,
      );
      helper = _TestDbHelper(db);
      profileRepo = ProfileRepository(helper);
      cabinetRepo = CabinetRepository(helper);
    });

    tearDown(() => helper.close());

    test('Editing existing profile updates in place without cascading deletes', () async {
      const profileId = 'profile-primary-self';
      final item = CabinetItem(
        id: 'item-1',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 10,
        packQuantity: 15,
        printedExpiry: '12/2028',
        profileId: profileId,
        createdAt: DateTime(2026, 12, 10),
      );
      const schedule = IntakeSchedule(
        id: 'sched-1',
        cabinetItemId: 'item-1',
        profileId: profileId,
        timeOfDay: '08:00',
        doseAmount: 1,
      );
      final log = DoseLog(
        id: 'log-1',
        scheduleId: 'sched-1',
        cabinetItemId: 'item-1',
        profileId: profileId,
        doseDate: '2026-12-10',
        dosesTaken: 1,
        takenAt: DateTime(2026, 12, 10, 8, 5),
      );

      await cabinetRepo.addCabinetItem(item);
      await cabinetRepo.addSchedule(schedule);
      await cabinetRepo.recordDoseLog(log);

      // Update the existing primary profile (name + allergies)
      await profileRepo.saveProfile(
        const FamilyProfile(
          id: profileId,
          name: 'Akhil Updated',
          relation: 'Self',
          allergies: ['Sulfa'],
          isPrimary: true,
        ),
      );

      final loadedProfile = await profileRepo.getProfileById(profileId);
      expect(loadedProfile?.name, equals('Akhil Updated'));
      expect(loadedProfile?.allergies, equals(['Sulfa']));

      expect((await cabinetRepo.getCabinetItems(profileId: profileId)).length, equals(1));
      expect((await cabinetRepo.getSchedules(profileId: profileId)).length, equals(1));
      expect(
        (await cabinetRepo.getDoseLogsForDate('2026-12-10', profileId: profileId)).length,
        equals(1),
      );
    });
  });
}
