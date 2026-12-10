import 'match_candidate.dart';
import 'prescription_item_candidate.dart';

enum DocumentType {
  medicalPrescription,
  medicinePackaging,
  nonPrescriptionDocument,
  unrecognizedDocument,
}

class OcrScanResult {
  final List<String> rawExtractedLines;
  final String? detectedExpiryDate;
  final String? detectedBatchNumber;
  final int? detectedPackQuantity;
  final String? detectedDosageInstruction;
  final MatchCandidate? bestMatch;
  final List<MatchCandidate> allCandidates;
  final List<PrescriptionItemCandidate> extractedItems;
  final DocumentType documentType;
  final String? rejectionReason;
  final String? verificationWarning;
  final String? modelUsed;

  const OcrScanResult({
    this.rawExtractedLines = const [],
    this.detectedExpiryDate,
    this.detectedBatchNumber,
    this.detectedPackQuantity,
    this.detectedDosageInstruction,
    this.bestMatch,
    this.allCandidates = const [],
    this.extractedItems = const [],
    this.documentType = DocumentType.medicinePackaging,
    this.rejectionReason,
    this.verificationWarning,
    this.modelUsed,
  });

  bool get hasMatch => bestMatch != null;
  bool get hasNoExtractedText => extractedItems.isEmpty && bestMatch == null && rawExtractedLines.isEmpty;
  bool get isRejected =>
      documentType == DocumentType.nonPrescriptionDocument ||
      documentType == DocumentType.unrecognizedDocument;
}

class PrescriptionScanResult {
  final List<PrescriptionItemCandidate> candidates;
  final List<String> rawExtractedLines;
  final DocumentType documentType;
  final String? rejectionReason;
  final String? modelUsed;

  const PrescriptionScanResult({
    required this.candidates,
    this.rawExtractedLines = const [],
    this.documentType = DocumentType.medicalPrescription,
    this.rejectionReason,
    this.modelUsed,
  });

  bool get isPrescription =>
      documentType == DocumentType.medicalPrescription ||
      documentType == DocumentType.medicinePackaging;

  bool get isNonPrescription =>
      documentType == DocumentType.nonPrescriptionDocument ||
      documentType == DocumentType.unrecognizedDocument;

  bool get requiresManualInput => candidates.isEmpty;
}
