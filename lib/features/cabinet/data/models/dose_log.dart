class DoseLog {
  final String id;
  final String scheduleId;
  final String cabinetItemId;
  final String profileId;
  final String doseDate; // YYYY-MM-DD (local calendar day)
  final double dosesTaken;
  final DateTime takenAt;

  const DoseLog({
    required this.id,
    required this.scheduleId,
    required this.cabinetItemId,
    required this.profileId,
    required this.doseDate,
    required this.dosesTaken,
    required this.takenAt,
  });

  static String formatDateKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  factory DoseLog.fromMap(Map<String, dynamic> map) {
    return DoseLog(
      id: map['id'] as String,
      scheduleId: map['schedule_id'] as String,
      cabinetItemId: map['cabinet_item_id'] as String,
      profileId: map['profile_id'] as String,
      doseDate: map['dose_date'] as String,
      dosesTaken: (map['doses_taken'] as num?)?.toDouble() ?? 1.0,
      takenAt: DateTime.tryParse(map['taken_at'] as String? ?? '') ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'schedule_id': scheduleId,
      'cabinet_item_id': cabinetItemId,
      'profile_id': profileId,
      'dose_date': doseDate,
      'doses_taken': dosesTaken,
      'taken_at': takenAt.toIso8601String(),
    };
  }
}
