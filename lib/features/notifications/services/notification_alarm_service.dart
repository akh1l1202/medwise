import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
// Native daily recurrence is required to preserve the first scheduled date on Android.
// ignore: implementation_imports
import 'package:flutter_local_notifications/src/platform_specifics/android/method_channel_mappers.dart';
import 'dart:collection';
import '../../cabinet/data/models/dose_log.dart';
import '../../cabinet/data/repositories/cabinet_repository.dart';
import '../../cabinet/domain/services/dose_depletion_service.dart';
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
  final Future<List<PendingNotificationRequest>> Function()? readPending;
  static String? _systemZone;
  static bool _zonesLoaded = false;
  bool _initialized = false;

  NotificationAlarmService({
    this.customZonedSchedule,
    this.customCancel,
    this.readPending,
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
    if(!_zonesLoaded){tz.initializeTimeZones();_zonesLoaded=true;}
    if(offsetOverride==null && _systemZone!=null){
      tz.setLocalLocation(tz.getLocation(_systemZone!));
      return;
    }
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

  Future<void> initialize({void Function(NotificationResponse)? onAction}) async {
    ensureTimeZonesInitialized();
    if (_initialized) return;
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final name = await const MethodChannel('com.medwise/timezone').invokeMethod<String>('zone');
        if (name != null) {
          tz.setLocalLocation(tz.getLocation(name));
          _systemZone = name;
        }
      } on MissingPluginException {
        // Older embedding uses offset lookup.
      } catch (_) {
        configureLocalTimeZone();
      }
    }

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
      onDidReceiveNotificationResponse: onAction,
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

  Future<NotificationResponse?> launchAction() async {
    final launch = await _notificationsPlugin.getNotificationAppLaunchDetails();
    return launch?.didNotificationLaunchApp == true ? launch?.notificationResponse : null;
  }

  Future<String?> handleAction(NotificationResponse response, CabinetRepository repo) async {
    if (!{'MARK_TAKEN','SNOOZE_15'}.contains(response.actionId)) return null;
    final payload = response.payload?.split('|');
    if (payload == null || payload.isEmpty) return null;
    final now = DateTime.now();
    if(payload.length>1 && payload.last != DoseLog.formatDateKey(now)) return 'This reminder was for a previous day.';
    final schedule = await repo.getSchedule(payload.first);
    if(schedule == null || !schedule.isActiveOn(now)) return 'This reminder has ended.';
    final item = await repo.getCabinetItemById(schedule.cabinetItemId);
    if(item == null) return 'This pack was removed.';
    if(response.actionId=='MARK_TAKEN'){
      final result=await DoseDepletionService(repo).markDoseTaken(schedule:schedule,item:item);
      await syncRepository(repo);
      return result.blockReason ?? 'Dose recorded.';
    }
    if(await repo.hasTakenScheduleOnDate(schedule.id,DoseLog.formatDateKey(now))) return 'Dose already recorded.';
    final later=now.add(const Duration(minutes:15));
    if(DoseLog.formatDateKey(later)!=DoseLog.formatDateKey(now)) return 'This reminder ends at midnight.';
    await scheduleDoseAlarm(id:_snoozeId(schedule.id),medicineName:item.brandName,doseAmount:schedule.formattedDoseAmount,
      mealRelation:schedule.mealRelation,hour:later.hour,minute:later.minute,onceAt:later,payload:'${schedule.id}|${DoseLog.formatDateKey(now)}');
    return 'Reminder snoozed for 15 minutes.';
  }

  static int _snoozeId(String id) => 2000000 + DoseNotificationPlanner.primaryAlarmIdForSchedule(id);

  Future<void> _syncQueue = Future.value();
  Future<void> syncRepository(CabinetRepository repo) {
    final next = _syncQueue.then((_) async {
      final now = DateTime.now();
      final schedules=await repo.getSchedules();
      final logs=await repo.getDoseLogsForDate(DoseLog.formatDateKey(now));
      final items=await repo.getCabinetItems();
      await syncAllDoseSchedulesAndFollowUps(schedules:schedules,takenScheduleIdsToday:{for(final log in logs)log.scheduleId},
        medicineNamesByCabinetId:{for(final item in items)item.id:item.brandName},nowOverride:now);
    });
    _syncQueue=next.catchError((Object _) {});
    return next;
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

    if (defaultTargetPlatform == TargetPlatform.android && matchDateTimeComponents == DateTimeComponents.time) {
      // The plugin's match-by-time API recalculates the first fire from today,
      // even if the specified start is tomorrow. Its Android daily recurrence
      // schedules the supplied date first and then advances by calendar days.
      const channel = MethodChannel('dexterous.com/flutter/local_notifications');
      final local = DateTime(scheduledDate.year,scheduledDate.month,scheduledDate.day,
          scheduledDate.hour,scheduledDate.minute,scheduledDate.second);
      await channel.invokeMethod<void>('zonedSchedule', {
        'id':id,'title':title,'body':body,'payload':payload ?? '',
        'timeZoneName':scheduledDate.location.name,'scheduledDateTime':local.toIso8601String(),
        'scheduledNotificationRepeatFrequency':0, // Android Daily enum in 17.2.4
        'platformSpecifics':{...notificationDetails.android!.toMap(),'scheduleMode':AndroidScheduleMode.exactAllowWhileIdle.name},
      });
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
    DateTime? onceAt,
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
          showsUserInterface: true,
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
      scheduledDate: onceAt == null ? scheduledDate : tz.TZDateTime.from(onceAt,tz.local),
      notificationDetails: platformDetails,
      matchDateTimeComponents: onceAt == null ? DateTimeComponents.time : null,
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

    final desired = <int>{};
    final registrations = <Future<void> Function()>[];
    final pending = readPending != null ? await readPending!() : customZonedSchedule == null ? await _notificationsPlugin.pendingNotificationRequests() : <PendingNotificationRequest>[];
    var primaryCount = 0;
    int lastCourseOffset = 0;
    for(final slot in schedules) {
      if (!slot.isActiveOn(now)) continue;
      final (h,m)=DoseNotificationPlanner.parseTimeOfDay(slot.timeOfDay);
      final primary=DoseNotificationPlanner.primaryAlarmIdForSchedule(slot.id);
      final taken=takenScheduleIdsToday.contains(slot.id);
      void schedule(int id, DateTime? once) {
        desired.add(id);
        registrations.add(()=>scheduleDoseAlarm(id:id,medicineName:medicineNamesByCabinetId[slot.cabinetItemId] ?? 'Medicine',
          doseAmount:slot.formattedDoseAmount,mealRelation:slot.mealRelation,hour:h,minute:m,skipTodayIfTaken:taken,
          nowOverride:now,onceAt:once,payload: once == null ? slot.id : '${slot.id}|${DoseLog.formatDateKey(once)}'));
        primaryCount++;
      }
      if(!taken) desired.add(_snoozeId(slot.id));
      if (!slot.isAntibiotic) {schedule(primary,null); continue;}
      final remaining=(slot.courseTotalDays ?? 1)-slot.dayOn(now);
      if(remaining>lastCourseOffset) lastCourseOffset=remaining;
      for(int day=0;day<=remaining;day++) {
        final at=DateTime(now.year,now.month,now.day+day,h,m);
        if(!at.isAfter(now) || day==0 && taken) continue;
        final id=100000000 + DoseNotificationPlanner.primaryAlarmIdForSchedule('${slot.id}|${DoseLog.formatDateKey(at)}');
        schedule(id,at);
      }
    }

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
    // Today's exceptions and finite courses get dated reminders. After the
    // last course day the remaining group repeats daily without opening the app.
    for(int day=0;day<=lastCourseOffset+1;day++) {
      final date=DateTime(now.year,now.month,now.day+day);
      final recurring=day==lastCourseOffset+1;
      final active=schedules.where((s)=>s.isActiveOn(now) && (s.isAntibiotic
          ? day <= (s.courseTotalDays ?? 1)-s.dayOn(now) : true)).toList();
      final plans=DoseNotificationPlanner.planFollowUps(now:day==0 ? now : date,
        schedules:active,takenScheduleIdsToday:day==0 ? takenScheduleIdsToday : {},
        medicineNamesByCabinetId:medicineNamesByCabinetId);
      for(final plan in plans) {
        final minute=plan.triggerAt.hour*60+plan.triggerAt.minute;
        final dayKey=DateTime.utc(date.year,date.month,date.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
        final id=recurring ? 3000000+minute : 4000000+dayKey*1440+minute;
        desired.add(id);
        registrations.add(()=>_dispatchZonedSchedule(id:id,title:plan.title,body:plan.body,
          scheduledDate:tz.TZDateTime.from(plan.triggerAt,tz.local),notificationDetails:followUpDetails,
          matchDateTimeComponents:recurring ? DateTimeComponents.time : null,payload:plan.scheduleIds.join(',')));
        followUpCount++;
      }
    }
    for(final request in pending) {
      if(!desired.contains(request.id)) await _dispatchCancel(request.id);
    }

    if (customZonedSchedule == null && schedules.any((s)=>s.isActiveOn(now))) {
      final android=_notificationsPlugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if(await android?.areNotificationsEnabled()==false) {
        throw StateError('Notification permission is disabled');
      }
    }
    for (final register in registrations) { await register(); }
    return DoseNotificationSyncResult(
      primaryAlarmsScheduled: primaryCount,
      groupedFollowUpsScheduled: followUpCount,
    );
  }

  Future<void> cancelScheduleAlarm(String scheduleId) async {
    await _dispatchCancel(DoseNotificationPlanner.primaryAlarmIdForSchedule(scheduleId));
  }

  Future<void> cancelAlarm(int id) async {
    await _dispatchCancel(id);
  }

  Future<void> cancelAll() async {
    await _notificationsPlugin.cancelAll();
  }
}
