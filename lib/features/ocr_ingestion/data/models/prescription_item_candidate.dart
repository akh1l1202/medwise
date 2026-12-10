import 'match_candidate.dart';
import '../../../medicine_catalog/data/models/medicine_record.dart';

class PrescriptionItemCandidate {
  final String rawLine;
  final MedicineRecord matchedRecord;
  final double confidenceScore;
  int quantity;
  final String? dosageInstruction;
  final String? frequency; // e.g. "1-0-1", "1-1-1", "0-0-1", "OD", "BD", "TDS"
  final String? whenTiming; // e.g. "Morning & Night", "Breakfast & Dinner"
  final String? mealTiming; // e.g. "After Food", "Before Food", "At Bedtime"
  final int? days; // e.g. 5, 7, 10, 14, 30
  final String? expiryDate; // e.g. "08/2027" when visible on packaging
  final String? batchNumber;
  final int? packQuantity;
  final bool isCatalogVerified;
  final String? verificationWarning;
  final List<MatchCandidate> alternateMatches;
  bool isSelected;

  PrescriptionItemCandidate({
    required this.rawLine,
    required this.matchedRecord,
    required this.confidenceScore,
    this.quantity = 10,
    this.dosageInstruction,
    this.frequency,
    this.whenTiming,
    this.mealTiming,
    this.days,
    this.expiryDate,
    this.batchNumber,
    this.packQuantity,
    this.isCatalogVerified = false,
    this.verificationWarning,
    this.alternateMatches = const [],
    this.isSelected = true,
  });

  ConfidenceLevel get level => ConfidenceLevel.fromScore(confidenceScore);
  int get confidencePercentage => (confidenceScore * 100).round();

  PrescriptionItemCandidate copyWith({
    String? rawLine,
    MedicineRecord? matchedRecord,
    double? confidenceScore,
    int? quantity,
    String? dosageInstruction,
    String? frequency,
    String? whenTiming,
    String? mealTiming,
    int? days,
    String? expiryDate,
    String? batchNumber,
    int? packQuantity,
    bool? isCatalogVerified,
    String? verificationWarning,
    List<MatchCandidate>? alternateMatches,
    bool? isSelected,
  }) {
    return PrescriptionItemCandidate(
      rawLine: rawLine ?? this.rawLine,
      matchedRecord: matchedRecord ?? this.matchedRecord,
      confidenceScore: confidenceScore ?? this.confidenceScore,
      quantity: quantity ?? this.quantity,
      dosageInstruction: dosageInstruction ?? this.dosageInstruction,
      frequency: frequency ?? this.frequency,
      whenTiming: whenTiming ?? this.whenTiming,
      mealTiming: mealTiming ?? this.mealTiming,
      days: days ?? this.days,
      expiryDate: expiryDate ?? this.expiryDate,
      batchNumber: batchNumber ?? this.batchNumber,
      packQuantity: packQuantity ?? this.packQuantity,
      isCatalogVerified: isCatalogVerified ?? this.isCatalogVerified,
      verificationWarning: verificationWarning ?? this.verificationWarning,
      alternateMatches: alternateMatches ?? this.alternateMatches,
      isSelected: isSelected ?? this.isSelected,
    );
  }
}
