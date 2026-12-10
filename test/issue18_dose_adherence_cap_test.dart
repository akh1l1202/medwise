import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/dose_log.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/domain/services/dose_depletion_service.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/notifications/presentation/screens/adherence_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemoryCabinetRepository extends CabinetRepository {
  final Map<String, CabinetItem> items = {};
  final Map<String, IntakeSchedule> schedules = {};
  final List<DoseLog> logs = [];

  _InMemoryCabinetRepository() : super(CabinetDbHelper.instance);

  @override
  Future<CabinetItem?> getCabinetItemById(String id) async => items[id];

  @override
  Future<void> updateCabinetItem(CabinetItem item) async {
    items[item.id] = item;
  }

  @override
  Future<double> decrementStock(String id, double amount) async {
    final item = items[id];
    if (item == null) return 0.0;
    final nextQty = (item.quantityRemaining - amount).clamp(0.0, double.infinity);
    items[id] = item.copyWith(quantityRemaining: nextQty);
    return nextQty;
  }

  @override
  Future<bool> hasTakenScheduleOnDate(String scheduleId, String doseDate) async {
    return logs.any((l) => l.scheduleId == scheduleId && l.doseDate == doseDate);
  }

  @override
  Future<bool> hasTakenItemOnDate(String cabinetItemId, String doseDate) async {
    return logs.any((l) => l.cabinetItemId == cabinetItemId && l.doseDate == doseDate);
  }

  @override
  Future<void> recordDoseLog(DoseLog log) async {
    final duplicate = logs.any(
      (l) => l.scheduleId == log.scheduleId && l.doseDate == log.doseDate,
    );
    if (duplicate) {
      throw Exception('UNIQUE constraint failed: dose_logs.schedule_id, dose_logs.dose_date');
    }
    logs.add(log);
  }

  @override
  Future<List<DoseLog>> getDoseLogsForDate(String doseDate, {String? profileId}) async {
    return logs.where((l) {
      final matchesDate = l.doseDate == doseDate;
      if (profileId != null && profileId.isNotEmpty) {
        return matchesDate && l.profileId == profileId;
      }
      return matchesDate;
    }).toList();
  }

  @override
  Future<void> advanceAntibioticDay(String scheduleId) async {
    final sched = schedules[scheduleId];
    if (sched == null || !sched.isAntibiotic) return;
    final curr = sched.courseCurrentDay ?? 1;
    final total = sched.courseTotalDays ?? curr;
    if (curr < total) {
      schedules[scheduleId] = sched.copyWith(courseCurrentDay: curr + 1);
    }
  }
}

class _FakeAdherenceCabinetNotifier extends CabinetNotifier {
  final _InMemoryCabinetRepository repo;
  _FakeAdherenceCabinetNotifier(this.repo);

  @override
  Future<List<CabinetItem>> build() async => repo.items.values.toList();

  @override
  Future<void> refresh() async {
    state = AsyncValue.data(repo.items.values.toList());
  }

  @override
  Future<DoseDepletionResult?> recordDoseTaken({
    required IntakeSchedule schedule,
    required CabinetItem item,
  }) async {
    final service = DoseDepletionService(repo);
    final result = await service.markDoseTaken(schedule: schedule, item: item);
    await refresh();
    ref.invalidate(cabinetSchedulesProvider);
    ref.invalidate(todayDoseLogsProvider);
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue 18 Unit Tests: Daily Dose Cap & Logs', () {
    test('Blocks duplicate Taken taps on the same day and unlocks next calendar day', () async {
      final repo = _InMemoryCabinetRepository();
      final item = CabinetItem(
        id: 'med-1',
        brandName: 'Augmentin 625 Duo',
        activeSalt: 'Amoxycillin + Clavulanic Acid',
        strength: '500mg + 125mg',
        form: 'Tablet',
        quantityRemaining: 10,
        packQuantity: 10,
        printedExpiry: '12/2028',
        profileId: 'p1',
        createdAt: DateTime.now(),
      );
      const morning = IntakeSchedule(
        id: 'sched-am',
        cabinetItemId: 'med-1',
        profileId: 'p1',
        timeOfDay: '08:00',
        doseAmount: 1.0,
        isAntibiotic: true,
        courseTotalDays: 5,
        courseCurrentDay: 1,
      );
      repo.items[item.id] = item;
      repo.schedules[morning.id] = morning;

      final service = DoseDepletionService(repo);
      final day1 = DateTime(2026, 12, 10, 8, 5);

      // 1st intake on Day 1 succeeds: 10 -> 9 tabs, Day 1 -> Day 2
      final first = await service.markDoseTaken(
        schedule: morning,
        item: repo.items[item.id]!,
        now: day1,
      );
      expect(first.wasBlocked, isFalse);
      expect(first.remainingQuantity, equals(9.0));
      expect(first.wasAntibioticAdvanced, isTrue);
      expect(repo.schedules[morning.id]!.courseCurrentDay, equals(2));

      // Repeated tap 5 minutes later on Day 1 is blocked cleanly!
      final second = await service.markDoseTaken(
        schedule: repo.schedules[morning.id]!,
        item: repo.items[item.id]!,
        now: DateTime(2026, 12, 10, 8, 10),
      );
      expect(second.wasBlocked, isTrue);
      expect(second.remainingQuantity, equals(9.0)); // NOT decremented!
      expect(repo.schedules[morning.id]!.courseCurrentDay, equals(2)); // NOT advanced!
      expect(repo.logs.length, equals(1));

      // Next calendar day unlocks the scheduled dose again: 9 -> 8
      final day2 = await service.markDoseTaken(
        schedule: repo.schedules[morning.id]!,
        item: repo.items[item.id]!,
        now: DateTime(2026, 12, 11, 8, 2),
      );
      expect(day2.wasBlocked, isFalse);
      expect(day2.remainingQuantity, equals(8.0));
      expect(repo.logs.length, equals(2));
    });

    test('Does not double-advance antibiotic days when morning and night doses occur on same day', () async {
      final repo = _InMemoryCabinetRepository();
      final item = CabinetItem(
        id: 'med-abx',
        brandName: 'Azithral 500',
        activeSalt: 'Azithromycin',
        strength: '500mg',
        form: 'Tablet',
        quantityRemaining: 10,
        packQuantity: 5,
        printedExpiry: '12/2028',
        profileId: 'p1',
        createdAt: DateTime.now(),
      );
      const am = IntakeSchedule(
        id: 's1',
        cabinetItemId: 'med-abx',
        profileId: 'p1',
        timeOfDay: '08:00',
        doseAmount: 1.0,
        isAntibiotic: true,
        courseTotalDays: 5,
        courseCurrentDay: 1,
      );
      const pm = IntakeSchedule(
        id: 's2',
        cabinetItemId: 'med-abx',
        profileId: 'p1',
        timeOfDay: '20:00',
        doseAmount: 1.0,
        isAntibiotic: true,
        courseTotalDays: 5,
        courseCurrentDay: 1,
      );
      repo.items[item.id] = item;
      repo.schedules[am.id] = am;
      repo.schedules[pm.id] = pm;

      final service = DoseDepletionService(repo);
      final morningRes = await service.markDoseTaken(
        schedule: am,
        item: repo.items[item.id]!,
        now: DateTime(2026, 12, 10, 8, 0),
      );
      expect(morningRes.wasAntibioticAdvanced, isTrue);

      final nightRes = await service.markDoseTaken(
        schedule: pm,
        item: repo.items[item.id]!,
        now: DateTime(2026, 12, 10, 20, 0),
      );
      expect(nightRes.wasBlocked, isFalse);
      expect(nightRes.wasAntibioticAdvanced, isFalse); // Same day: already advanced once!
      expect(repo.items[item.id]!.quantityRemaining, equals(8.0));
    });

    test('Blocks Taken action when cabinet stock is zero', () async {
      final repo = _InMemoryCabinetRepository();
      final emptyItem = CabinetItem(
        id: 'med-empty',
        brandName: 'Dolo 650',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 0,
        packQuantity: 15,
        printedExpiry: '12/2028',
        profileId: 'p1',
        createdAt: DateTime.now(),
      );
      const sched = IntakeSchedule(
        id: 's-empty',
        cabinetItemId: 'med-empty',
        profileId: 'p1',
        timeOfDay: '08:00',
      );
      repo.items[emptyItem.id] = emptyItem;

      final service = DoseDepletionService(repo);
      final res = await service.markDoseTaken(schedule: sched, item: emptyItem);
      expect(res.wasBlocked, isTrue);
      expect(repo.logs, isEmpty);
    });

    test('SQLite dose_logs schema enforces UNIQUE(schedule_id, dose_date)', () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE dose_logs (
                id TEXT PRIMARY KEY,
                schedule_id TEXT NOT NULL,
                cabinet_item_id TEXT NOT NULL,
                profile_id TEXT NOT NULL,
                dose_date TEXT NOT NULL,
                doses_taken REAL NOT NULL,
                taken_at TEXT NOT NULL,
                UNIQUE(schedule_id, dose_date)
              );
            ''');
          },
        ),
      );

      final log1 = DoseLog(
        id: 'l1',
        scheduleId: 's1',
        cabinetItemId: 'm1',
        profileId: 'p1',
        doseDate: '2026-12-10',
        dosesTaken: 1,
        takenAt: DateTime(2026, 12, 10, 8, 0),
      );
      await db.insert('dose_logs', log1.toMap());

      final log2 = DoseLog(
        id: 'l2',
        scheduleId: 's1',
        cabinetItemId: 'm1',
        profileId: 'p1',
        doseDate: '2026-12-10',
        dosesTaken: 1,
        takenAt: DateTime(2026, 12, 10, 8, 5),
      );
      await expectLater(
        db.insert('dose_logs', log2.toMap(), conflictAlgorithm: ConflictAlgorithm.abort),
        throwsException,
      );
      await db.close();
    });
  });

  group('Issue 18 Widget Tests: AdherenceScreen Daily Cap UI', () {
    testWidgets('AdherenceScreen disables button as Taken Today after taking once on 360x640', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final repo = _InMemoryCabinetRepository();
      final dolo = CabinetItem(
        id: 'm-dolo',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 15,
        packQuantity: 15,
        printedExpiry: '12/2028',
        profileId: 'p1',
        createdAt: DateTime.now(),
      );
      const sched = IntakeSchedule(
        id: 'sch-1',
        cabinetItemId: 'm-dolo',
        profileId: 'p1',
        timeOfDay: '08:00',
        doseAmount: 1.0,
      );
      repo.items[dolo.id] = dolo;
      repo.schedules[sched.id] = sched;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cabinetNotifierProvider.overrideWith(() => _FakeAdherenceCabinetNotifier(repo)),
            cabinetSchedulesProvider.overrideWith((ref) async => repo.schedules.values.toList()),
            todayDoseLogsProvider.overrideWith(
              (ref) async => repo.getDoseLogsForDate(DoseLog.formatDateKey(DateTime.now())),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const AdherenceScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('0 / 1 taken'), findsOneWidget);
      expect(find.text('15 left in cabinet'), findsOneWidget);
      expect(find.text('Taken'), findsOneWidget);

      await tester.tap(find.text('Taken'));
      await tester.pumpAndSettle();

      // Stock decremented once (15 -> 14), button disabled with Taken Today
      expect(repo.items[dolo.id]!.quantityRemaining, equals(14.0));
      expect(find.text('1 / 1 taken'), findsOneWidget);
      expect(find.text('Taken Today'), findsOneWidget);
      expect(find.text('Taken'), findsNothing);

      // Tapping Taken Today does nothing
      await tester.tap(find.text('Taken Today'));
      await tester.pumpAndSettle();
      expect(repo.items[dolo.id]!.quantityRemaining, equals(14.0));
      expect(tester.takeException(), isNull);
    });
  });
}
