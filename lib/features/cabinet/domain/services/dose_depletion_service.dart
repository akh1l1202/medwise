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

    final alreadyTakenToday = await _repository.hasTakenScheduleOnDate(
      schedule.id,
      todayKey,
    );
    if (alreadyTakenToday) {
      return DoseDepletionResult(
        cabinetItemId: item.id,
        brandName: item.brandName,
        previousQuantity: item.quantityRemaining,
        remainingQuantity: item.quantityRemaining,
        isLowStock: item.quantityRemaining <= 2.0,
        wasAntibioticAdvanced: false,
        wasBlocked: true,
        blockReason:
            'Daily prescribed dose (${schedule.timeOfDay}) is already taken today. Next dose tomorrow.',
      );
    }

    if (item.quantityRemaining <= 0) {
      return DoseDepletionResult(
        cabinetItemId: item.id,
        brandName: item.brandName,
        previousQuantity: item.quantityRemaining,
        remainingQuantity: item.quantityRemaining,
        isLowStock: true,
        wasAntibioticAdvanced: false,
        wasBlocked: true,
        blockReason: 'No remaining ${item.brandName} stock in cabinet. Restock first.',
      );
    }

    final actualDeducted = schedule.doseAmount > item.quantityRemaining
        ? item.quantityRemaining
        : schedule.doseAmount;

    // Check if another slot of this antibiotic already advanced the course day today
    final antibioticLoggedToday = schedule.isAntibiotic
        ? await _repository.hasTakenItemOnDate(item.id, todayKey)
        : false;

    const uuid = Uuid();
    await _repository.recordDoseLog(
      DoseLog(
        id: uuid.v4(),
        scheduleId: schedule.id,
        cabinetItemId: item.id,
        profileId: schedule.profileId,
        doseDate: todayKey,
        dosesTaken: actualDeducted,
        takenAt: timestamp,
      ),
    );

    final updatedQuantity = await _repository.decrementStock(
      item.id,
      actualDeducted,
    );

    final shouldAdvanceAntibiotic = schedule.isAntibiotic && !antibioticLoggedToday;
    if (shouldAdvanceAntibiotic) {
      await _repository.advanceAntibioticDay(schedule.id);
    }

    final isLowStock = updatedQuantity <= 2.0;
    return DoseDepletionResult(
      cabinetItemId: item.id,
      brandName: item.brandName,
      previousQuantity: item.quantityRemaining,
      remainingQuantity: updatedQuantity,
      isLowStock: isLowStock,
      wasAntibioticAdvanced: shouldAdvanceAntibiotic,
    );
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
