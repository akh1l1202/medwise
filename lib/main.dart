import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app.dart';
import 'features/cabinet/data/repositories/cabinet_repository.dart';
import 'features/notifications/services/notification_alarm_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final container = ProviderContainer();
  final service = container.read(notificationAlarmServiceProvider);
  final repo = container.read(cabinetRepositoryProvider);
  Future<void> handle(NotificationResponse response) async {
    try {
      final message = await service.handleAction(response, repo);
      if(message != null) {
        container.invalidate(cabinetNotifierProvider);
        container.invalidate(cabinetSchedulesProvider);
        container.invalidate(todayDoseLogsProvider);
        appMessages.currentState?.showSnackBar(SnackBar(content: Text(message)));
      }
    } catch(e) {
      appMessages.currentState?.showSnackBar(const SnackBar(content:Text('Could not complete the reminder action. Check Adherence.')));
      debugPrint('Reminder action: $e');
    }
  }
  runApp(UncontrolledProviderScope(container:container, child:const MedWiseApp()));
  try {
    await service.initialize(onAction: handle);
    final launch = await service.launchAction();
    if(launch != null) await handle(launch);
    await service.syncRepository(repo);
  } catch(e) {
    debugPrint('Reminder initialization: $e');
  }
}
