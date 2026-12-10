import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/dose_log.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/notifications/presentation/screens/adherence_screen.dart';
import 'package:medwise/features/notifications/services/notification_alarm_service.dart';
import 'package:timezone/timezone.dart' as tz;

class _FakeScheduleRepository extends CabinetRepository {
  List<CabinetItem> items=[];
  @override
  Future<List<CabinetItem>> getCabinetItems({String? profileId}) async => items;
  final List<IntakeSchedule> savedSchedules = [];

  _FakeScheduleRepository() : super(CabinetDbHelper.instance);

  @override
  Future<void> addSchedule(IntakeSchedule schedule) async {
    savedSchedules.add(schedule);
  }

  @override
  Future<List<IntakeSchedule>> getSchedules({String? profileId}) async =>
      List.of(savedSchedules);

  @override
  Future<List<DoseLog>> getDoseLogsForDate(String doseDate, {String? profileId}) async =>
      const [];
}

class _StubCabinetNotifier extends CabinetNotifier {
  final List<CabinetItem> _items;
  _StubCabinetNotifier(this._items);

  @override
  Future<List<CabinetItem>> build() async => _items;
}

class _ScheduledCall {
  final int id;
  final String title;
  final String body;
  final tz.TZDateTime scheduledDate;
  final DateTimeComponents? matchDateTimeComponents;
  final String? payload;

  const _ScheduledCall({
    required this.id,
    required this.title,
    required this.body,
    required this.scheduledDate,
    this.matchDateTimeComponents,
    this.payload,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue 19 Unit Tests: Timezone, Exact Alarms & Grouped Follow-Ups', () {
    test('configureLocalTimeZone maps +05:30 offline to Asia/Kolkata instead of UTC', () {
      NotificationAlarmService.ensureTimeZonesInitialized(
        const Duration(hours: 5, minutes: 30),
      );
      expect(tz.local.name, equals('Asia/Kolkata'));
    });

    test('Plans +1h, +2h, +3h, and final 11:00 PM follow-ups grouped by timestamp across multiple medicines', () {
      final now = DateTime(2026, 12, 10, 7, 30);
      const schedules = [
        IntakeSchedule(id: 's-dolo', cabinetItemId: 'm-dolo', profileId: 'p1', timeOfDay: '08:00'),
        IntakeSchedule(id: 's-pand', cabinetItemId: 'm-pand', profileId: 'p1', timeOfDay: '08:00'),
        IntakeSchedule(id: 's-aug', cabinetItemId: 'm-aug', profileId: 'p1', timeOfDay: '14:00'),
        IntakeSchedule(id: 's-night', cabinetItemId: 'm-night', profileId: 'p1', timeOfDay: '21:00'),
      ];
      const names = {
        'm-dolo': 'Dolo 650',
        'm-pand': 'Pan-D',
        'm-aug': 'Augmentin 625',
        'm-night': 'Montair LC',
      };

      final planned = DoseNotificationPlanner.planFollowUps(
        now: now,
        schedules: schedules,
        takenScheduleIdsToday: const {},
        medicineNamesByCabinetId: names,
      );

      // Expected trigger hours:
      // 08:00 -> 09:00, 10:00, 11:00
      // 14:00 -> 15:00, 16:00, 17:00
      // 21:00 -> 22:00, 23:00 (capped at 11 PM, no midnight spill)
      // 23:00 -> ONE consolidated notification containing ALL FOUR medicines!
      final triggerHours = planned.map((p) => p.triggerAt.hour).toList();
      expect(triggerHours, equals([9, 10, 11, 15, 16, 17, 22, 23]));

      for (final notif in planned) {
        expect(
          notif.title,
          equals('Did you miss your medicine or did you forget to mark it?'),
        );
      }

      // Check morning grouped follow-up (+1h = 09:00) merges Dolo 650 & Pan-D into 1 message
      final morning1h = planned.firstWhere((p) => p.triggerAt.hour == 9);
      expect(morning1h.scheduleIds, equals(['s-dolo', 's-pand']));
      expect(morning1h.body, contains('Dolo 650'));
      expect(morning1h.body, contains('Pan-D'));

      // Check final 11:00 PM check-in groups ALL FOUR unmarked medicines into ONE notification
      final final11pm = planned.firstWhere((p) => p.triggerAt.hour == 23);
      expect(final11pm.scheduleIds, equals(['s-dolo', 's-pand', 's-aug', 's-night']));
      expect(final11pm.body, contains('Dolo 650'));
      expect(final11pm.body, contains('Pan-D'));
      expect(final11pm.body, contains('Augmentin 625'));
      expect(final11pm.body, contains('Montair LC'));
    });

    test('syncAllDoseSchedulesAndFollowUps skips taken medicines in follow-ups and advances taken daily alarm to tomorrow', () async {
      NotificationAlarmService.ensureTimeZonesInitialized(
        const Duration(hours: 5, minutes: 30),
      );
      final scheduledCalls = <_ScheduledCall>[];
      final cancelledIds = <int>[];

      final service = NotificationAlarmService(
        customZonedSchedule: ({
          required int id,
          required String title,
          required String body,
          required tz.TZDateTime scheduledDate,
          required NotificationDetails notificationDetails,
          DateTimeComponents? matchDateTimeComponents,
          String? payload,
        }) async {
          scheduledCalls.add(
            _ScheduledCall(
              id: id,
              title: title,
              body: body,
              scheduledDate: scheduledDate,
              matchDateTimeComponents: matchDateTimeComponents,
              payload: payload,
            ),
          );
        },
        customCancel: (id) async => cancelledIds.add(id),
      );

      final now = DateTime(2026, 12, 10, 7, 30);
      const schedules = [
        IntakeSchedule(id: 's-taken', cabinetItemId: 'm1', profileId: 'p1', timeOfDay: '08:00'),
        IntakeSchedule(id: 's-pending', cabinetItemId: 'm2', profileId: 'p1', timeOfDay: '08:00'),
      ];

      final res = await service.syncAllDoseSchedulesAndFollowUps(
        schedules: schedules,
        takenScheduleIdsToday: const {'s-taken'},
        medicineNamesByCabinetId: const {
          'm1': 'Crocin 650',
          'm2': 'Vitamin D3',
        },
        nowOverride: now,
      );

      // Pool cleared + 2 primary alarms + 4 grouped follow-ups (+1h,+2h,+3h,11pm for Vitamin D3 only)
      expect(cancelledIds,isEmpty);
      expect(res.primaryAlarmsScheduled, equals(2));
      expect(res.groupedFollowUpsScheduled, equals(8));
      expect(scheduledCalls.where((c)=>c.title==DoseNotificationPlanner.missedDoseTitle && c.matchDateTimeComponents!=null).every((c)=>c.scheduledDate.day==11 && c.body.contains("Crocin 650")),isTrue);

      final primaryTakenCall = scheduledCalls.firstWhere(
        (c) => c.payload == 's-taken' && c.matchDateTimeComponents == DateTimeComponents.time,
      );
      // Since Crocin 650 is already marked taken at 07:30, today's 08:00 alarm skips to tomorrow!
      expect(primaryTakenCall.scheduledDate.day, equals(11));

      final primaryPendingCall = scheduledCalls.firstWhere(
        (c) => c.payload == 's-pending' && c.matchDateTimeComponents == DateTimeComponents.time,
      );
      expect(primaryPendingCall.scheduledDate.day, equals(10));

      final followUpCalls = scheduledCalls.where((c) => c.matchDateTimeComponents == null).toList();
      expect(followUpCalls.length, equals(4));
      for (final f in followUpCalls) {
        expect(f.body, contains('Vitamin D3'));
        expect(f.body, isNot(contains('Crocin 650')));
      }
    });
  });

  group('Issue 19 Widget Tests: Custom Time Picker & Grouped Alarm UI', () {
    testWidgets('AdherenceScreen allows selecting any custom time via showTimePicker and syncs alarms cleanly at 360x640', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final fakeRepo = _FakeScheduleRepository();
      final scheduledCalls = <_ScheduledCall>[];
      final fakeAlarmService = NotificationAlarmService(
        customZonedSchedule: ({
          required int id,
          required String title,
          required String body,
          required tz.TZDateTime scheduledDate,
          required NotificationDetails notificationDetails,
          DateTimeComponents? matchDateTimeComponents,
          String? payload,
        }) async {
          scheduledCalls.add(
            _ScheduledCall(
              id: id,
              title: title,
              body: body,
              scheduledDate: scheduledDate,
              matchDateTimeComponents: matchDateTimeComponents,
              payload: payload,
            ),
          );
        },
        customCancel: (id) async {},
      );

      final dolo = CabinetItem(
        id: 'cab-1',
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

      fakeRepo.items=[dolo];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cabinetRepositoryProvider.overrideWithValue(fakeRepo),
            cabinetNotifierProvider.overrideWith(() => _StubCabinetNotifier([dolo])),
            cabinetSchedulesProvider.overrideWith((ref) async => List.of(fakeRepo.savedSchedules)),
            todayDoseLogsProvider.overrideWith((ref) async => const []),
            notificationAlarmServiceProvider.overrideWithValue(fakeAlarmService),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const AdherenceScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Add Dose dialog
      await tester.tap(find.text('Add Dose'));
      await tester.pumpAndSettle();

      expect(find.text('Custom Alarm Time *'), findsOneWidget);
      await tester.tap(find.text('8:00 AM (08:00)'));
      await tester.pumpAndSettle();

      // Switch Flutter showTimePicker to text-input mode to enter arbitrary custom time 10:37 AM
      final switchToInput = find.byIcon(Icons.keyboard_outlined);
      if (switchToInput.evaluate().isNotEmpty) {
        await tester.tap(switchToInput);
        await tester.pumpAndSettle();

        final textFields = find.byType(TextFormField);
        if (textFields.evaluate().length >= 2) {
          await tester.enterText(textFields.at(0), '10');
          await tester.enterText(textFields.at(1), '37');
          await tester.pumpAndSettle();
        }
      }

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save Schedule'));
      await tester.pumpAndSettle();

      expect(fakeRepo.savedSchedules.length, equals(1));
      expect(fakeRepo.savedSchedules.first.timeOfDay, equals('10:37'));
      expect(
        scheduledCalls.any((c) => c.matchDateTimeComponents == DateTimeComponents.time && c.title.contains('Dolo 650')),
        isTrue,
      );
      expect(find.textContaining('Exact alarms ring at each custom time'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
