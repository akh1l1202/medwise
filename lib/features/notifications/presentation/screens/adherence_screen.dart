import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/utils/formatters.dart';
import '../../../cabinet/data/models/cabinet_item.dart';
import '../../../cabinet/data/models/dose_log.dart';
import '../../../cabinet/data/models/intake_schedule.dart';
import '../../../cabinet/presentation/controllers/cabinet_controller.dart';
import '../../../cabinet/data/repositories/cabinet_repository.dart';
import '../../../profiles/presentation/controllers/profile_controller.dart';
import '../../services/notification_alarm_service.dart';

class AdherenceScreen extends ConsumerStatefulWidget {
  const AdherenceScreen({super.key});

  @override
  ConsumerState<AdherenceScreen> createState() => _AdherenceScreenState();
}

class _AdherenceScreenState extends ConsumerState<AdherenceScreen> {
  final Set<String> _processingScheduleIds = {};

  Future<void> _syncAlarmsAndFollowUps({
    List<IntakeSchedule>? schedulesOverride,
    Set<String>? takenScheduleIdsOverride,
    List<CabinetItem>? cabinetItemsOverride,
  }) async {
    final schedules = schedulesOverride ??
        (ref.read(cabinetSchedulesProvider).valueOrNull ?? const <IntakeSchedule>[]);
    final takenIds = takenScheduleIdsOverride ??
        {
          for (final log in ref.read(todayDoseLogsProvider).valueOrNull ?? const <DoseLog>[])
            log.scheduleId,
        };
    final items = cabinetItemsOverride ??
        (ref.read(cabinetNotifierProvider).valueOrNull ?? const <CabinetItem>[]);

    final medNames = <String, String>{
      for (final item in items) item.id: item.brandName,
    };

    try {
      await ref.read(notificationAlarmServiceProvider).syncAllDoseSchedulesAndFollowUps(
            schedules: schedules,
            takenScheduleIdsToday: takenIds,
            medicineNamesByCabinetId: medNames,
          );
    } catch (e) {
      debugPrint('Notification sync note: $e');
    }
  }

  Future<void> _recordDose(
    IntakeSchedule schedule,
    CabinetItem item,
    List<IntakeSchedule> allSchedules,
    Set<String> existingTakenIds,
    List<CabinetItem> allItems,
  ) async {
    if (_processingScheduleIds.contains(schedule.id)) return;
    setState(() => _processingScheduleIds.add(schedule.id));

    try {
      final result = await ref.read(cabinetNotifierProvider.notifier).recordDoseTaken(
        schedule: schedule,
        item: item,
      );

      if (result != null && !result.wasBlocked) {
        await _syncAlarmsAndFollowUps(
          schedulesOverride: allSchedules,
          takenScheduleIdsOverride: {...existingTakenIds, schedule.id},
          cabinetItemsOverride: allItems,
        );
      }

      if (mounted && result != null) {
        if (result.wasBlocked) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                result.blockReason ?? 'Prescribed daily dose limit already reached today.',
              ),
              backgroundColor: AppColors.warning,
            ),
          );
        } else {
          final remainingText = Formatters.formatStripBreakdown(
            totalQuantity: result.remainingQuantity,
            packQuantity: item.packQuantity,
            dosageForm: item.form,
          );
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Marked taken! Remaining: $remainingText.${result.isLowStock ? ' ⚠️ Low stock refill alert!' : ''}',
              ),
              backgroundColor: result.isLowStock ? AppColors.warning : AppColors.safe,
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _processingScheduleIds.remove(schedule.id));
      }
    }
  }

  Future<void> _deleteSchedule(
    IntakeSchedule schedule,
    List<IntakeSchedule> allSchedules,
    Set<String> takenIds,
    List<CabinetItem> allItems,
  ) async {
    await ref.read(cabinetRepositoryProvider).deleteSchedule(schedule.id);
    await ref.read(notificationAlarmServiceProvider).cancelScheduleAlarm(schedule.id);
    ref.invalidate(cabinetSchedulesProvider);
    ref.invalidate(todayDoseLogsProvider);

    final remaining = allSchedules.where((s) => s.id != schedule.id).toList();
    await _syncAlarmsAndFollowUps(
      schedulesOverride: remaining,
      takenScheduleIdsOverride: takenIds,
      cabinetItemsOverride: allItems,
    );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Dose schedule & reminder removed.')),
      );
    }
  }

  void _showAddScheduleDialog(List<CabinetItem> cabinetItems) {
    if (cabinetItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please add medicines to your cabinet first!')),
      );
      return;
    }

    String selectedCabinetId = cabinetItems.first.id;
    TimeOfDay selectedTime = const TimeOfDay(hour: 8, minute: 0);
    String mealRelation = 'AFTER_FOOD';
    double doseAmount = 1.0;
    bool isAntibiotic = false;
    int courseTotalDays = 5;

    showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final formatted12h = DoseNotificationPlanner.formatDisplayTime(
              selectedTime.hour,
              selectedTime.minute,
            );
            final stored24h =
                '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}';

            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: const Text('Add Dose Reminder'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: selectedCabinetId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Medicine'),
                      items: cabinetItems.map((item) {
                        return DropdownMenuItem(
                          value: item.id,
                          child: Text(
                            item.brandName,
                            style: const TextStyle(fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        );
                      }).toList(),
                      onChanged: (val) => setDialogState(() => selectedCabinetId = val!),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<double>(
                      initialValue: doseAmount,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Prescribed Dose per Intake'),
                      items: const [0.5, 1.0, 1.5, 2.0, 3.0, 5.0, 10.0].map((amt) {
                        final label = amt.truncateToDouble() == amt
                            ? amt.toInt().toString()
                            : amt.toString();
                        return DropdownMenuItem(
                          value: amt,
                          child: Text('$label ${amt == 1.0 ? 'unit' : 'units'}'),
                        );
                      }).toList(),
                      onChanged: (val) => setDialogState(() => doseAmount = val ?? 1.0),
                    ),
                    const SizedBox(height: 12),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final picked = await showTimePicker(
                          context: dialogContext,
                          initialTime: selectedTime,
                        );
                        if (picked != null) {
                          setDialogState(() => selectedTime = picked);
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Custom Alarm Time *',
                          suffixIcon: Icon(Icons.access_time_rounded, color: AppColors.primary),
                        ),
                        child: Text(
                          '$formatted12h ($stored24h)',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: mealRelation,
                      decoration: const InputDecoration(labelText: 'Meal Relation'),
                      items: ['BEFORE_FOOD', 'AFTER_FOOD', 'WITH_FOOD'].map((rel) {
                        return DropdownMenuItem(value: rel, child: Text(rel.replaceAll('_', ' ')));
                      }).toList(),
                      onChanged: (val) => setDialogState(() => mealRelation = val!),
                    ),
                    const SizedBox(height: 12),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Is Antibiotic Course?'),
                      subtitle: const Text('Enables adherence day counter'),
                      value: isAntibiotic,
                      activeColor: AppColors.primary,
                      onChanged: (val) => setDialogState(() => isAntibiotic = val ?? false),
                    ),
                    if (isAntibiotic) ...[
                      const SizedBox(height: 6),
                      DropdownButtonFormField<int>(
                        initialValue: courseTotalDays,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Course Duration'),
                        items: const [3, 5, 7, 10, 14].map((d) {
                          return DropdownMenuItem(value: d, child: Text('$d Days'));
                        }).toList(),
                        onChanged: (val) => setDialogState(() => courseTotalDays = val ?? 5),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  child: const Text('Cancel'),
                  onPressed: () => Navigator.pop(dialogContext),
                ),
                ElevatedButton(
                  child: const Text('Save Schedule'),
                  onPressed: () async {
                    const uuid = Uuid();
                    final activeProfileId =
                        ref.read(selectedProfileIdProvider) ?? 'profile-primary-self';
                    final newSched = IntakeSchedule(
                      id: uuid.v4(),
                      cabinetItemId: selectedCabinetId,
                      profileId: activeProfileId,
                      timeOfDay: stored24h,
                      mealRelation: mealRelation,
                      doseAmount: doseAmount,
                      isAntibiotic: isAntibiotic,
                      courseTotalDays: isAntibiotic ? courseTotalDays : null,
                      courseCurrentDay: isAntibiotic ? 1 : null,
                    );
                    await ref.read(cabinetRepositoryProvider).addSchedule(newSched);

                    final existingScheds =
                        ref.read(cabinetSchedulesProvider).valueOrNull ?? const <IntakeSchedule>[];
                    final updatedSchedules = [...existingScheds, newSched];

                    ref.invalidate(cabinetSchedulesProvider);
                    ref.invalidate(todayDoseLogsProvider);

                    await _syncAlarmsAndFollowUps(
                      schedulesOverride: updatedSchedules,
                      cabinetItemsOverride: cabinetItems,
                    );

                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Alarm set for $formatted12h (+1h/+2h/+3h & 11 PM check-ins if unmarked).',
                          ),
                          backgroundColor: AppColors.safe,
                        ),
                      );
                    }
                  },
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final schedulesAsync = ref.watch(cabinetSchedulesProvider);
    final cabinetAsync = ref.watch(cabinetNotifierProvider);
    final todayLogs = ref.watch(todayDoseLogsProvider).valueOrNull ?? const <DoseLog>[];
    final takenScheduleIds = {for (final log in todayLogs) log.scheduleId};
    final cabinetItems = cabinetAsync.valueOrNull ?? [];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Dose Adherence & Reminders'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _showAddScheduleDialog(cabinetItems),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: AppColors.primarySurface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.primarySurfaceBorder),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.alarm_add_rounded, size: 16, color: AppColors.primary),
                      SizedBox(width: 4),
                      Text(
                        'Add Dose',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primaryDark,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: schedulesAsync.when(
        data: (schedules) {
          final antibioticSchedules = schedules.where((s) => s.isAntibiotic).toList();

          if (schedules.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 90,
                      height: 90,
                      decoration: const BoxDecoration(
                        color: AppColors.primarySurface,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.alarm, size: 44, color: AppColors.primary),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'No Active Dose Schedules',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Schedule intake reminders to track daily compliance and automatically decrement cabinet stock when marking doses taken.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 13, height: 1.4),
                    ),
                    const SizedBox(height: 24),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.alarm_add_rounded),
                      label: const Text('Add Dose Schedule'),
                      onPressed: () => _showAddScheduleDialog(cabinetItems),
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Antibiotic Adherence Master Banner
              if (antibioticSchedules.isNotEmpty) ...[
                ...antibioticSchedules.map((sched) {
                  final linkedItem = cabinetItems.firstWhere(
                    (i) => i.id == sched.cabinetItemId,
                    orElse: () => CabinetItem(
                      id: '',
                      brandName: 'Antibiotic',
                      activeSalt: '',
                      strength: '',
                      form: '',
                      quantityRemaining: 0,
                      printedExpiry: '',
                      profileId: '',
                      createdAt: DateTime.now(),
                    ),
                  );

                  return Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.primarySurface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppColors.primaryLight.withValues(alpha: 0.4), width: 1.5),
                      boxShadow: AppColors.subtleShadow,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.shield_outlined, color: AppColors.primary, size: 22),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'ANTIBIOTIC REGIMEN: ${sched.antibioticProgressLabel.toUpperCase()}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.primaryDark,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          linkedItem.brandName,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textPrimary),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          '⚠️ Do not stop early even if feeling better! Finish all prescribed days to prevent antibiotic resistance.',
                          style: TextStyle(fontSize: 12, color: AppColors.primaryDark, height: 1.35),
                        ),
                      ],
                    ),
                  );
                }),
              ],

              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.primarySurface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.primarySurfaceBorder),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.notifications_active_outlined, size: 18, color: AppColors.primaryDark),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Exact alarms ring at each custom time. Unmarked doses trigger grouped follow-ups at +1h, +2h, +3h & 11:00 PM.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.primaryDark,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  'Today\'s Scheduled Doses',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, letterSpacing: -0.2),
                ),
              ),
              const SizedBox(height: 6),
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            'Daily Dose Cap & Adherence',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${schedules.where((s) => takenScheduleIds.contains(s.id)).length} / ${schedules.length} taken',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: AppColors.primaryDark,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: schedules.isEmpty
                            ? 0
                            : schedules.where((s) => takenScheduleIds.contains(s.id)).length /
                                schedules.length,
                        minHeight: 6,
                        backgroundColor: AppColors.surfaceVariant,
                        color: AppColors.safe,
                      ),
                    ),
                  ],
                ),
              ),

              ...schedules.map((schedule) {
                final item = cabinetItems.firstWhere(
                  (i) => i.id == schedule.cabinetItemId,
                  orElse: () => CabinetItem(
                    id: '',
                    brandName: 'Medicine',
                    activeSalt: '',
                    strength: '',
                    form: 'Tablet',
                    quantityRemaining: 0,
                    printedExpiry: '',
                    profileId: '',
                    createdAt: DateTime.now(),
                  ),
                );
                final isTakenToday = takenScheduleIds.contains(schedule.id);
                final isOutOfStock = item.quantityRemaining <= 0;
                final isProcessing = _processingScheduleIds.contains(schedule.id);

                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isTakenToday ? AppColors.safeBorder : AppColors.border,
                    ),
                    boxShadow: AppColors.cardShadow,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                              decoration: BoxDecoration(
                                color: isTakenToday ? AppColors.safeSurface : AppColors.surfaceVariant,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    isTakenToday ? Icons.check_circle_rounded : Icons.alarm_rounded,
                                    color: isTakenToday ? AppColors.safe : AppColors.primary,
                                    size: 20,
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    DoseNotificationPlanner.formatDisplayTime(
                                      DoseNotificationPlanner.parseTimeOfDay(schedule.timeOfDay).$1,
                                      DoseNotificationPlanner.parseTimeOfDay(schedule.timeOfDay).$2,
                                    ),
                                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.brandName,
                                          style: const TextStyle(
                                            fontSize: 15.5,
                                            fontWeight: FontWeight.w800,
                                            color: AppColors.textPrimary,
                                            letterSpacing: -0.2,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Delete Schedule',
                                        constraints: const BoxConstraints(),
                                        padding: const EdgeInsets.all(4),
                                        icon: const Icon(
                                          Icons.delete_outline_rounded,
                                          size: 18,
                                          color: AppColors.textMuted,
                                        ),
                                        onPressed: () => _deleteSchedule(
                                          schedule,
                                          schedules,
                                          takenScheduleIds,
                                          cabinetItems,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '${schedule.formattedDoseAmount} unit • ${schedule.mealRelation.replaceAll('_', ' ')}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textSecondary,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: isTakenToday
                                              ? AppColors.safe
                                              : (item.isLowStock ? AppColors.danger : AppColors.safe),
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          isTakenToday
                                              ? 'Taken today • ${item.quantityRemaining.toStringAsFixed(0)} left in cabinet'
                                              : '${item.quantityRemaining.toStringAsFixed(0)} left in cabinet',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: isTakenToday
                                                ? AppColors.safe
                                                : (item.isLowStock ? AppColors.danger : AppColors.textSecondary),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (isTakenToday)
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              foregroundColor: AppColors.safe,
                              disabledForegroundColor: AppColors.safe,
                              side: const BorderSide(color: AppColors.safeBorder),
                              backgroundColor: AppColors.safeSurface,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: null,
                            icon: const Icon(Icons.verified_rounded, size: 16),
                            label: const Text(
                              'Taken Today',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          )
                        else if (isOutOfStock)
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              foregroundColor: AppColors.danger,
                              disabledForegroundColor: AppColors.danger,
                              side: const BorderSide(color: AppColors.dangerBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: null,
                            child: const Text(
                              'Out of Stock',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          )
                        else
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              backgroundColor: AppColors.primary,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: isProcessing
                                ? null
                                : () => _recordDose(
                                      schedule,
                                      item,
                                      schedules,
                                      takenScheduleIds,
                                      cabinetItems,
                                    ),
                            icon: const Icon(Icons.check_rounded, size: 16),
                            label: const Text(
                              'Taken',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error: $err')),
      ),
    );
  }
}
