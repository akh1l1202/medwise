


import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app.dart';
import 'core/database/bundled_db_helper.dart';
import 'core/database/cabinet_db_helper.dart';
import 'features/cabinet/data/models/dose_log.dart';
import 'features/cabinet/data/repositories/cabinet_repository.dart';
import 'features/notifications/services/notification_alarm_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final notificationService = NotificationAlarmService();
  // Initialize Local Notifications and Alarms
  try {
    await notificationService.initialize();
  } catch (e) {
    debugPrint('Notification service initialization note: $e');
  }

  // Pre-initialize databases and sync active exact alarms + missed-dose follow-ups
  try {
    await BundledDbHelper.instance.database;
    await CabinetDbHelper.instance.database;

    final repo = CabinetRepository(CabinetDbHelper.instance);
    final schedules = await repo.getSchedules();
    final todayLogs = await repo.getDoseLogsForDate(DoseLog.formatDateKey(DateTime.now()));
    final items = await repo.getCabinetItems();
    await notificationService.syncAllDoseSchedulesAndFollowUps(
      schedules: schedules,
      takenScheduleIdsToday: {for (final l in todayLogs) l.scheduleId},
      medicineNamesByCabinetId: {for (final item in items) item.id: item.brandName},
    );
  } catch (e) {
    debugPrint('Database initialization note: $e');
  }

  runApp(
    const ProviderScope(
      child: MedWiseApp(),
    ),
  );
}
