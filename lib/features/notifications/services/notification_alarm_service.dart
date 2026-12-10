import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import '../../cabinet/data/models/intake_schedule.dart';

final notificationAlarmServiceProvider = Provider<NotificationAlarmService>((ref) {
  return NotificationAlarmService();
});

class PlannedFollowUpNotification {
  final int id;
  final DateTime triggerAt;
  final String title;
  final String body;
  final List<String> scheduleIds;

  const PlannedFollowUpNotification({
    required this.id,
    required this.triggerAt,
    required this.title,
    required this.body,
    required this.scheduleIds,
  });
}

class DoseNotificationSyncResult {
  final int primaryAlarmsScheduled;
  final int groupedFollowUpsScheduled;

  const DoseNotificationSyncResult({
    required this.primaryAlarmsScheduled,
    required this.groupedFollowUpsScheduled,
  });
}

typedef CustomZonedScheduleCallback = Future<void> Function({
  required int id,
  required String title,
  required String body,
  required tz.TZDateTime scheduledDate,
  required NotificationDetails notificationDetails,
  DateTimeComponents? matchDateTimeComponents,
  String? payload,
});

typedef CustomCancelCallback = Future<void> Function(int id);

class DoseNotificationPlanner {
  const DoseNotificationPlanner._();

  static const int followUpPoolStartId = 900000;
  static const int followUpPoolMaxCount = 100;
  static const String missedDoseTitle =
      'Did you miss your medicine or did you forget to mark it?';

  static int primaryAlarmIdForSchedule(String scheduleId) {
    // Deterministic FNV-1a 32-bit hash in [10000 .. 799999]
    var hash = 0x811c9dc5;
    for (final unit in scheduleId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return 10000 + (hash % 700000);
  }

  static (int hour, int minute) parseTimeOfDay(String timeOfDay) {
    final parts = timeOfDay.trim().split(':');
    final hour = (parts.isNotEmpty ? int.tryParse(parts[0]) : null) ?? 8;
    final minute = (parts.length > 1 ? int.tryParse(parts[1]) : null) ?? 0;
    return (hour.clamp(0, 23), minute.clamp(0, 59));
  }

  static String formatDisplayTime(int hour, int minute) {
    final period = hour >= 12 ? 'PM' : 'AM';
    final hour12 = hour % 12 == 0 ? 12 : hour % 12;
    final minStr = minute.toString().padLeft(2, '0');
    return '$hour12:$minStr $period';
  }

  /// Plans grouped escalating missed-dose follow-up notifications (+1h, +2h,
  /// +3h, and a final 11:00 PM check-in) for all untaken schedules today.
  /// Medicines sharing a trigger timestamp are merged into ONE notification.
  static List<PlannedFollowUpNotification> planFollowUps({
    required DateTime now,
    required List<IntakeSchedule> schedules,
    required Set<String> takenScheduleIdsToday,
    required Map<String, String> medicineNamesByCabinetId,
  }) {
    final pendingSchedules = schedules
        .where((s) => !takenScheduleIdsToday.contains(s.id))
        .toList();
    if (pendingSchedules.isEmpty) return const [];

    final elevenPm = DateTime(now.year, now.month, now.day, 23, 0);
    final groupedByTime = SplayTreeMap<DateTime, List<IntakeSchedule>>();

    for (final sched in pendingSchedules) {
      final (hour, minute) = parseTimeOfDay(sched.timeOfDay);
      final scheduledToday = DateTime(now.year, now.month, now.day, hour, minute);

      final candidates = <DateTime>[
        scheduledToday.add(const Duration(hours: 1)),
        scheduledToday.add(const Duration(hours: 2)),
        scheduledToday.add(const Duration(hours: 3)),
        if (scheduledToday.isBefore(elevenPm)) elevenPm,
      ];

      for (final triggerAt in candidates) {
        if (!triggerAt.isAfter(now)) continue;
        if (triggerAt.isAfter(elevenPm)) continue;

        final bucket = groupedByTime.putIfAbsent(triggerAt, () => []);
        if (!bucket.any((s) => s.id == sched.id)) {
          bucket.add(sched);
        }
      }
    }

    final planned = <PlannedFollowUpNotification>[];
    var poolOffset = 0;

    for (final entry in groupedByTime.entries) {
      if (poolOffset >= followUpPoolMaxCount) break;
      final triggerAt = entry.key;
      final groupSchedules = entry.value;

      final medSummaries = groupSchedules.map((s) {
        final name = medicineNamesByCabinetId[s.cabinetItemId] ?? 'Medicine';
        final (h, m) = parseTimeOfDay(s.timeOfDay);
        return '$name (${formatDisplayTime(h, m)})';
      }).toList();

      final isElevenPm = triggerAt.hour == 23 && triggerAt.minute == 0;
      final String body;
      if (medSummaries.length == 1) {
        body = '${medSummaries.first} is still unmarked. Open MedWise to mark Taken.';
      } else {
        final prefix = isElevenPm ? 'Final check for today' : 'Pending doses';
        body = '$prefix (${medSummaries.length}): ${medSummaries.join(', ')}.';
      }

      planned.add(
        PlannedFollowUpNotification(
          id: followUpPoolStartId + poolOffset,
          triggerAt: triggerAt,
          title: missedDoseTitle,
          body: body,
          scheduleIds: groupSchedules.map((s) => s.id).toList(),
        ),
      );
      poolOffset++;
    }

    return planned;
  }
}

class NotificationAlarmService {
  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();
  final CustomZonedScheduleCallback? customZonedSchedule;
  final CustomCancelCallback? customCancel;
  bool _initialized = false;

  NotificationAlarmService({
    this.customZonedSchedule,
    this.customCancel,
  });

  static const String channelId = 'medwise_intake_channel';
  static const String channelName = 'Medicine Intake Alarms';
  static const String channelDescription =
      'Exact alarms for daily medicine dosages and antibiotic adherence.';

  static const String followUpChannelId = 'medwise_followup_channel';
  static const String followUpChannelName = 'Missed Dose Follow-Ups';
  static const String followUpChannelDescription =
      'Consolidated +1h, +2h, +3h, and 11:00 PM check-ins for unmarked doses.';

  static void ensureTimeZonesInitialized([Duration? offsetOverride]) {
    tz.initializeTimeZones();
    configureLocalTimeZone(offsetOverride);
  }

  static void configureLocalTimeZone([Duration? offsetOverride]) {
    final targetOffsetMs = (offsetOverride ?? DateTime.now().timeZoneOffset).inMilliseconds;

    // Prioritize India Standard Time directly when matching +05:30 offline
    if (targetOffsetMs == const Duration(hours: 5, minutes: 30).inMilliseconds) {
      try {
        tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
        return;
      } catch (_) {}
    }

    for (final loc in tz.timeZoneDatabase.locations.values) {
      if (loc.currentTimeZone.offset == targetOffsetMs) {
        tz.setLocalLocation(loc);
        return;
      }
    }
  }

  Future<void> initialize() async {
    ensureTimeZonesInitialized();
    if (_initialized) return;

    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    const DarwinInitializationSettings iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    const InitializationSettings initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _notificationsPlugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationAction,
    );

    final androidImplementation = _notificationsPlugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

    if (androidImplementation != null) {
      await androidImplementation.requestNotificationsPermission();
      await androidImplementation.requestExactAlarmsPermission();

      await androidImplementation.createNotificationChannel(
        const AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDescription,
          importance: Importance.max,
          playSound: true,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
        ),
      );

      await androidImplementation.createNotificationChannel(
        const AndroidNotificationChannel(
          followUpChannelId,
          followUpChannelName,
          description: followUpChannelDescription,
          importance: Importance.high,
          playSound: true,
          enableVibration: true,
        ),
      );
    }

    _initialized = true;
  }

  void _onNotificationAction(NotificationResponse response) {
    debugPrint('Notification clicked / action selected: ${response.actionId}');
  }

  Future<void> _dispatchZonedSchedule({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required NotificationDetails notificationDetails,
    DateTimeComponents? matchDateTimeComponents,
    String? payload,
  }) async {
    if (customZonedSchedule != null) {
      await customZonedSchedule!(
        id: id,
        title: title,
        body: body,
        scheduledDate: scheduledDate,
        notificationDetails: notificationDetails,
        matchDateTimeComponents: matchDateTimeComponents,
        payload: payload,
      );
      return;
    }

    await _notificationsPlugin.zonedSchedule(
      id,
      title,
      body,
      scheduledDate,
      notificationDetails,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: matchDateTimeComponents,
      payload: payload,
    );
  }

  Future<void> _dispatchCancel(int id) async {
    if (customCancel != null) {
      await customCancel!(id);
      return;
    }
    await _notificationsPlugin.cancel(id);
  }

  /// Schedule a daily exact dose alarm for a specific time of day (e.g. "08:30").
  Future<void> scheduleDoseAlarm({
    required int id,
    required String medicineName,
    required String doseAmount,
    required String mealRelation,
    required int hour,
    required int minute,
    bool skipTodayIfTaken = false,
    DateTime? nowOverride,
    String? payload,
  }) async {
    ensureTimeZonesInitialized();
    final refNow = nowOverride != null
        ? tz.TZDateTime.from(nowOverride, tz.local)
        : tz.TZDateTime.now(tz.local);

    var scheduledDate = tz.TZDateTime(
      tz.local,
      refNow.year,
      refNow.month,
      refNow.day,
      hour,
      minute,
    );

    if (scheduledDate.isBefore(refNow) || skipTodayIfTaken) {
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }

    const AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      importance: Importance.max,
      priority: Priority.max,
      category: AndroidNotificationCategory.alarm,
      audioAttributesUsage: AudioAttributesUsage.alarm,
      playSound: true,
      enableVibration: true,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(
          'MARK_TAKEN',
          'Mark Taken',
          showsUserInterface: true,
        ),
        AndroidNotificationAction(
          'SNOOZE_15',
          'Snooze 15m',
        ),
      ],
    );

    const NotificationDetails platformDetails = NotificationDetails(
      android: androidDetails,
      iOS: DarwinNotificationDetails(presentSound: true),
    );

    await _dispatchZonedSchedule(
      id: id,
      title: 'Time for your dose: $medicineName',
      body: 'Take $doseAmount unit(s) • ${mealRelation.replaceAll('_', ' ')}',
      scheduledDate: scheduledDate,
      notificationDetails: platformDetails,
      matchDateTimeComponents: DateTimeComponents.time,
      payload: payload,
    );
  }

  /// Syncs every active schedule's repeating daily exact alarm AND rebuilds all
  /// grouped missed-dose follow-ups (+1h, +2h, +3h, 11:00 PM) for unmarked doses.
  Future<DoseNotificationSyncResult> syncAllDoseSchedulesAndFollowUps({
    required List<IntakeSchedule> schedules,
    required Set<String> takenScheduleIdsToday,
    required Map<String, String> medicineNamesByCabinetId,
    DateTime? nowOverride,
  }) async {
    ensureTimeZonesInitialized();
    final now = nowOverride ?? DateTime.now();

    // Clear all previous follow-up slots so taken or deleted meds don't linger
    for (int i = 0; i < DoseNotificationPlanner.followUpPoolMaxCount; i++) {
      try {
        await _dispatchCancel(DoseNotificationPlanner.followUpPoolStartId + i);
      } catch (_) {}
    }

    int primaryCount = 0;
    for (final sched in schedules) {
      final (hour, minute) = DoseNotificationPlanner.parseTimeOfDay(sched.timeOfDay);
      final medName = medicineNamesByCabinetId[sched.cabinetItemId] ?? 'Medicine';
      final isTakenToday = takenScheduleIdsToday.contains(sched.id);

      try {
        await scheduleDoseAlarm(
          id: DoseNotificationPlanner.primaryAlarmIdForSchedule(sched.id),
          medicineName: medName,
          doseAmount: sched.formattedDoseAmount,
          mealRelation: sched.mealRelation,
          hour: hour,
          minute: minute,
          skipTodayIfTaken: isTakenToday,
          nowOverride: now,
          payload: sched.id,
        );
        primaryCount++;
      } catch (e) {
        debugPrint('Dose alarm schedule skipped: $e');
      }
    }

    final followUps = DoseNotificationPlanner.planFollowUps(
      now: now,
      schedules: schedules,
      takenScheduleIdsToday: takenScheduleIdsToday,
      medicineNamesByCabinetId: medicineNamesByCabinetId,
    );

    const AndroidNotificationDetails followUpAndroidDetails = AndroidNotificationDetails(
      followUpChannelId,
      followUpChannelName,
      channelDescription: followUpChannelDescription,
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      styleInformation: BigTextStyleInformation(''),
    );
    const NotificationDetails followUpDetails = NotificationDetails(
      android: followUpAndroidDetails,
      iOS: DarwinNotificationDetails(presentSound: true),
    );

    int followUpCount = 0;
    for (final item in followUps) {
      try {
        await _dispatchZonedSchedule(
          id: item.id,
          title: item.title,
          body: item.body,
          scheduledDate: tz.TZDateTime.from(item.triggerAt, tz.local),
          notificationDetails: followUpDetails,
          payload: item.scheduleIds.join(','),
        );
        followUpCount++;
      } catch (e) {
        debugPrint('Follow-up schedule skipped: $e');
      }
    }

    return DoseNotificationSyncResult(
      primaryAlarmsScheduled: primaryCount,
      groupedFollowUpsScheduled: followUpCount,
    );
  }

  Future<void> cancelScheduleAlarm(String scheduleId) async {
    try {
      await _dispatchCancel(DoseNotificationPlanner.primaryAlarmIdForSchedule(scheduleId));
    } catch (_) {}
  }

  Future<void> cancelAlarm(int id) async {
    await _dispatchCancel(id);
  }

  Future<void> cancelAll() async {
    await _notificationsPlugin.cancelAll();
  }
}
