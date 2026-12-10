import 'package:flutter/services.dart';
import 'package:medwise/features/notifications/services/notification_alarm_service.dart';
import 'dart:async';
import 'package:uuid/uuid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medwise/core/utils/formatters.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/dose_log.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/domain/services/dose_depletion_service.dart';
import 'package:medwise/features/profiles/presentation/controllers/profile_controller.dart';

final cabinetNotifierProvider = AsyncNotifierProvider<CabinetNotifier, List<CabinetItem>>(() {
  return CabinetNotifier();
});

final cabinetSchedulesProvider = FutureProvider<List<IntakeSchedule>>((ref) async {
  final repository = ref.watch(cabinetRepositoryProvider);
  final activeProfile = ref.watch(selectedProfileIdProvider);
  final date = ref.watch(cabinetDateProvider);
  return (await repository.getSchedules(profileId: activeProfile)).where((s)=>s.isActiveOn(date)).toList();
});

final cabinetDateProvider = Provider<DateTime>((ref) {
  final now = DateTime.now();
  final timer = Timer(DateTime(now.year, now.month, now.day + 1).difference(now), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return now;
});

final todayDoseLogsProvider = FutureProvider<List<DoseLog>>((ref) async {
  final repository = ref.watch(cabinetRepositoryProvider);
  final activeProfile = ref.watch(selectedProfileIdProvider);
  final todayKey = DoseLog.formatDateKey(ref.watch(cabinetDateProvider));
  return await repository.getDoseLogsForDate(todayKey, profileId: activeProfile);
});

class CabinetNotifier extends AsyncNotifier<List<CabinetItem>> {
  @override
  Future<List<CabinetItem>> build() async {
    final repository = ref.watch(cabinetRepositoryProvider);
    final activeProfile = ref.watch(selectedProfileIdProvider);
    return await repository.getCabinetItems(profileId: activeProfile);
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() async {
      final repository = ref.read(cabinetRepositoryProvider);
      final activeProfile = ref.read(selectedProfileIdProvider);
      return await repository.getCabinetItems(profileId: activeProfile);
    });
  }

  Future<void> addItem(CabinetItem item) async {
    await addItems([item]);
  }

  Future<void> addItems(List<CabinetItem> items) async {
    await ref.read(cabinetRepositoryProvider).transaction((repo) async {
      for (final item in items) { await repo.addCabinetItem(item); }
    });
    await refresh();
  }

  Future<void> updateItem(CabinetItem item) async {
    await ref.read(cabinetRepositoryProvider).updateCabinetItem(item);
    await refresh();
  }

  Future<CabinetItem> topUpExistingItem({
    required CabinetItem existingItem,
    required double additionalQuantity,
    String? enteredExpiryRaw,
  }) async {
    if (!additionalQuantity.isFinite || additionalQuantity <= 0) throw ArgumentError('Invalid quantity');
    final result = await ref.read(cabinetRepositoryProvider).transaction((repo) async {
      final existing = await repo.getCabinetItemById(existingItem.id);
      if(existing == null) throw StateError('The original pack was removed.');
      final expiry = (enteredExpiryRaw ?? '').trim().isEmpty ? existing.printedExpiry : Formatters.normalizeOptionalExpiry(enteredExpiryRaw!);
      if(existing.isOpened || expiry != existing.printedExpiry) {
        final pack = CabinetItem(id:const Uuid().v4(),brandName:existing.brandName,
          activeSalt:existing.activeSalt,strength:existing.strength,form:existing.form,
          quantityRemaining:additionalQuantity,printedExpiry:expiry,packQuantity:existing.packQuantity,
          profileId:existing.profileId,storageLocation:existing.storageLocation,symptomTags:existing.symptomTags,createdAt:DateTime.now());
        await repo.addCabinetItem(pack);
        return pack;
      }
      final updated=existing.copyWith(quantityRemaining:existing.quantityRemaining+additionalQuantity);
      await repo.updateCabinetItem(updated);
      return updated;
    });
    await refresh();
    return result;
  }

  Future<void> deleteItem(String id) async {
    final repo = ref.read(cabinetRepositoryProvider);
    await repo.deleteCabinetItem(id);
    ref.invalidate(cabinetSchedulesProvider);
    ref.invalidate(todayDoseLogsProvider);
    await refresh();
    try {
      await ref.read(notificationAlarmServiceProvider).syncRepository(repo);
    } on MissingPluginException {
      // Headless desktop/VM test runners without platform notification plugin channels
    }
  }

  Future<void> markOpenedToday(String id) async {
    await ref.read(cabinetRepositoryProvider).markOpenedToday(id);
    await refresh();
  }

  Future<DoseDepletionResult?> recordDoseTaken({
    required IntakeSchedule schedule,
    required CabinetItem item,
  }) async {
    final depletionService = ref.read(doseDepletionServiceProvider);
    final result = await depletionService.markDoseTaken(
      schedule: schedule,
      item: item,
    );
    await refresh();
    ref.invalidate(cabinetSchedulesProvider);
    ref.invalidate(todayDoseLogsProvider);
    return result;
  }
}
