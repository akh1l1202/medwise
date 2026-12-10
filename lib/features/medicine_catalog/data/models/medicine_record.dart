class MedicineRecord {
  final int id;
  final String brandName;
  final String activeSalt;
  final String strength;
  final String dosageForm;
  final int packQuantity;
  final List<String> commonSymptoms;

  const MedicineRecord({
    required this.id,
    required this.brandName,
    required this.activeSalt,
    required this.strength,
    required this.dosageForm,
    this.packQuantity = 10,
    this.commonSymptoms = const [],
  });

  factory MedicineRecord.fromMap(Map<String, dynamic> map) {
    final symptomsRaw = map['common_symptoms'] as String? ?? '';
    final symptoms = symptomsRaw.isNotEmpty
        ? symptomsRaw
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : const <String>[];

    return MedicineRecord(
      id: map['id'] as int? ?? 0,
      brandName: map['brand_name'] as String? ?? '',
      activeSalt: map['active_salt'] as String? ?? '',
      strength: map['strength'] as String? ?? '',
      dosageForm: map['dosage_form'] as String? ?? 'Tablet',
      packQuantity: map['pack_quantity'] as int? ?? 10,
      commonSymptoms: symptoms,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'brand_name': brandName,
      'active_salt': activeSalt,
      'strength': strength,
      'dosage_form': dosageForm,
      'pack_quantity': packQuantity,
    };
  }

  MedicineRecord copyWith({
    int? id,
    String? brandName,
    String? activeSalt,
    String? strength,
    String? dosageForm,
    int? packQuantity,
    List<String>? commonSymptoms,
  }) {
    return MedicineRecord(
      id: id ?? this.id,
      brandName: brandName ?? this.brandName,
      activeSalt: activeSalt ?? this.activeSalt,
      strength: strength ?? this.strength,
      dosageForm: dosageForm ?? this.dosageForm,
      packQuantity: packQuantity ?? this.packQuantity,
      commonSymptoms: commonSymptoms ?? this.commonSymptoms,
    );
  }

  @override
  String toString() => '$brandName ($activeSalt - $strength)';
}
