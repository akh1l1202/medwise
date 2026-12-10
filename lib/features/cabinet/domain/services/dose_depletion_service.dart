import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/dose_log.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:uuid/uuid.dart';

final doseDepletionServiceProvider = Provider<DoseDepletionService>((ref) {
  final repository = ref.watch(cabinetRepositoryProvider);
  return DoseDepletionService(repository);
});

class DoseDepletionService {
  final CabinetRepository _repository;

  DoseDepletionService(this._repository);

  /// Decrements cabinet stock for a scheduled dose, strictly capped to once per
  /// scheduled slot per calendar day and guarded against empty stock.
  Future<DoseDepletionResult> markDoseTaken({
    required IntakeSchedule schedule,
    required CabinetItem item,
    DateTime? now,
  }) async {
    final timestamp = now ?? DateTime.now();
    final todayKey = DoseLog.formatDateKey(timestamp);

    return _repository.transaction((repo) async {
    final current = await repo.getCabinetItemById(item.id);
    final slot = await repo.getSchedule(schedule.id);
    final stock = current?.quantityRemaining ?? 0;
    String? reason;
    if (slot == null || current == null || slot.cabinetItemId != item.id || slot.profileId != current.profileId || !slot.isActiveOn(timestamp)) {
      reason = 'This dose schedule is no longer active.';
    } else if (await repo.hasTakenScheduleOnDate(slot.id,todayKey)) {
      reason = 'This dose is already taken today.';
    } else if (current.isExpired) {
      reason = 'This pack has expired.';
    } else if (!stock.isFinite || !slot.doseAmount.isFinite || slot.doseAmount <= 0 || stock < slot.doseAmount) {
      reason = 'Insufficient stock for a full dose.';
    }
    if (reason != null) {
      return DoseDepletionResult(cabinetItemId:item.id, brandName:item.brandName,
        previousQuantity:stock, remainingQuantity:stock,isLowStock:stock <= 2,
        wasAntibioticAdvanced:false,wasBlocked:true,blockReason:reason);
    }

    await repo.recordDoseLog(DoseLog(id: const Uuid().v4(), scheduleId:slot!.id,
      cabinetItemId:item.id,profileId:slot.profileId,doseDate:todayKey,dosesTaken:slot.doseAmount,takenAt:timestamp));
    final updatedQuantity=await repo.decrementStock(item.id,slot.doseAmount);
    final isLowStock=updatedQuantity<=2;
    return DoseDepletionResult(
      cabinetItemId: item.id,
      brandName: item.brandName,
      previousQuantity: stock,
      remainingQuantity: updatedQuantity,
      isLowStock: isLowStock,
      wasAntibioticAdvanced: false,
    );
    });
  }
}

class DoseDepletionResult {
  final String cabinetItemId;
  final String brandName;
  final double previousQuantity;
  final double remainingQuantity;
  final bool isLowStock;
  final bool wasAntibioticAdvanced;
  final bool wasBlocked;
  final String? blockReason;

  const DoseDepletionResult({
    required this.cabinetItemId,
    required this.brandName,
    required this.previousQuantity,
    required this.remainingQuantity,
    required this.isLowStock,
    required this.wasAntibioticAdvanced,
    this.wasBlocked = false,
    this.blockReason,
  });
}
