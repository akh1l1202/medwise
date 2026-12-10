import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/dose_log.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/notifications/services/notification_alarm_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/timezone.dart' as tz;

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

  group('Issue 27: Notification actions, deleted-medicine cleanup & finite antibiotic alarms', () {
    late _TestDbHelper helper;
    late CabinetRepository repo;
    final List<PendingNotificationRequest> fakePending = [];
    final List<int> cancelled = [];
    final List<({int id, tz.TZDateTime when, DateTimeComponents? repeat, String? payload})> scheduled = [];

    late NotificationAlarmService alarmService;

    setUp(() async {
      sqfliteFfiInit();
      final db = await CabinetDbHelper.instance.openAt(
        databaseFactoryFfi,
        inMemoryDatabasePath,
      );
      helper = _TestDbHelper(db);
      repo = CabinetRepository(helper);

      fakePending.clear();
      cancelled.clear();
      scheduled.clear();

      alarmService = NotificationAlarmService(
        readPending: () async => List.of(fakePending),
        customCancel: (id) async {
          cancelled.add(id);
          fakePending.removeWhere((p) => p.id == id);
        },
        customZonedSchedule: ({
          required int id,
          required String title,
          required String body,
          required tz.TZDateTime scheduledDate,
          required NotificationDetails notificationDetails,
          DateTimeComponents? matchDateTimeComponents,
          String? payload,
        }) async {
          fakePending.removeWhere((p) => p.id == id);
          fakePending.add(PendingNotificationRequest(id, title, body, payload));
          scheduled.add((
            id: id,
            when: scheduledDate,
            repeat: matchDateTimeComponents,
            payload: payload,
          ));
        },
      );
    });

    tearDown(() => helper.close());

    test('handleAction executes MARK_TAKEN transactionally and schedules SNOOZE_15 once', () async {
      final pack = CabinetItem(
        id: 'med-1',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 10,
        packQuantity: 15,
        printedExpiry: '12/2099',
        profileId: 'profile-primary-self',
        createdAt: DateTime(2026),
      );
      const slot = IntakeSchedule(
        id: 'sched-1',
        cabinetItemId: 'med-1',
        profileId: 'profile-primary-self',
        timeOfDay: '08:00',
        doseAmount: 1,
      );
      await repo.addCabinetItem(pack);
      await repo.addSchedule(slot);

      final todayStr = DoseLog.formatDateKey(DateTime.now());
      if (DateTime.now().hour < 23 || DateTime.now().minute < 44) {
        final snoozeMsg = await alarmService.handleAction(
          NotificationResponse(
            notificationResponseType: NotificationResponseType.selectedNotificationAction,
            actionId: 'SNOOZE_15',
            payload: '${slot.id}|$todayStr',
          ),
          repo,
        );
        expect(snoozeMsg, equals('Reminder snoozed for 15 minutes.'));
        expect(scheduled.any((s) => s.repeat == null && s.payload == '${slot.id}|$todayStr'), isTrue);
      }

      // Stale previous-day notification is ignored cleanly
      final staleMsg = await alarmService.handleAction(
        const NotificationResponse(
          notificationResponseType: NotificationResponseType.selectedNotificationAction,
          actionId: 'MARK_TAKEN',
          payload: 'sched-1|2020-01-01',
        ),
        repo,
      );
      expect(staleMsg, equals('This reminder was for a previous day.'));
      expect((await repo.getCabinetItemById(pack.id))!.quantityRemaining, equals(10));

      // Valid MARK_TAKEN deducts stock, logs intake, and updates alarms
      final takenMsg = await alarmService.handleAction(
        NotificationResponse(
          notificationResponseType: NotificationResponseType.selectedNotificationAction,
          actionId: 'MARK_TAKEN',
          payload: '${slot.id}|$todayStr',
        ),
        repo,
      );
      expect(takenMsg, equals('Dose recorded.'));
      expect((await repo.getCabinetItemById(pack.id))!.quantityRemaining, equals(9));
      expect((await repo.getDoseLogsForDate(todayStr)).length, equals(1));
    });

    test('Deleting a cabinet item removes its orphaned system alarms and schedules finite antibiotic end', () async {
      final dailyMed = CabinetItem(
        id: 'med-daily',
        brandName: 'Pan-D Capsule',
        activeSalt: 'Pantoprazole + Domperidone',
        strength: '40mg + 30mg',
        form: 'Capsule',
        quantityRemaining: 10,
        packQuantity: 15,
        printedExpiry: '12/2099',
        profileId: 'profile-primary-self',
        createdAt: DateTime(2026),
      );
      final abxMed = CabinetItem(
        id: 'med-abx',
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
      const dailySched = IntakeSchedule(
        id: 'sched-daily',
        cabinetItemId: 'med-daily',
        profileId: 'profile-primary-self',
        timeOfDay: '08:00',
      );
      final abxSched = IntakeSchedule(
        id: 'sched-abx',
        cabinetItemId: 'med-abx',
        profileId: 'profile-primary-self',
        timeOfDay: '09:00',
        isAntibiotic: true,
        courseTotalDays: 2,
        courseStart: DoseLog.formatDateKey(DateTime.now()),
      );

      await repo.addCabinetItem(dailyMed);
      await repo.addCabinetItem(abxMed);
      await repo.addSchedule(dailySched);
      await repo.addSchedule(abxSched);

      await alarmService.syncRepository(repo);
      final dailyPrimaryId = DoseNotificationPlanner.primaryAlarmIdForSchedule(dailySched.id);
      expect(fakePending.any((p) => p.id == dailyPrimaryId), isTrue);

      // Finite 2-day antibiotic uses dated one-shots (never an infinite daily repeating ID)
      expect(
        scheduled.where((s) => (s.payload ?? '').startsWith('${abxSched.id}|') && s.repeat == null),
        isNotEmpty,
      );

      final container = ProviderContainer(
        overrides: [
          cabinetRepositoryProvider.overrideWithValue(repo),
          notificationAlarmServiceProvider.overrideWithValue(alarmService),
        ],
      );
      addTearDown(container.dispose);
      await container.read(cabinetNotifierProvider.future);

      // Delete dailyMed -> cascading delete removes sched-daily AND syncRepository cancels dailyPrimaryId
      await container.read(cabinetNotifierProvider.notifier).deleteItem(dailyMed.id);
      expect(cancelled, contains(dailyPrimaryId));
      expect(fakePending.any((p) => p.id == dailyPrimaryId), isFalse);
    });
  });
}
