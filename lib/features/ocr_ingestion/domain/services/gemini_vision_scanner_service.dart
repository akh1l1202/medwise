import 'dart:convert';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:string_similarity/string_similarity.dart';
import '../../../../core/config/gemini_config_service.dart';
import '../../../medicine_catalog/data/models/medicine_record.dart';
import '../../../medicine_catalog/data/repositories/medicine_catalog_repository.dart';
import '../../data/models/match_candidate.dart';
import '../../data/models/ocr_scan_result.dart';
import '../../data/models/prescription_item_candidate.dart';

final geminiVisionScannerServiceProvider = Provider<GeminiVisionScannerService>((ref) {
  final catalogRepo = ref.watch(medicineCatalogRepositoryProvider);
  final configService = ref.watch(geminiConfigServiceProvider);
  return GeminiVisionScannerService(catalogRepo, configService);
});

enum VisionScanMode {
  prescription,
  packaging,
}

class GeminiApiKeyMissingException implements Exception {
  final String message;
  const GeminiApiKeyMissingException([
    this.message = 'Scanning is unavailable.',
  ]);

  @override
  String toString() => message;
}

class GeminiVisionException implements Exception {
  final String message;
  const GeminiVisionException(this.message);

  @override
  String toString() => message;
}

typedef GeminiModelCaller = Future<String?> Function({
  required String apiKey,
  required String modelName,
  required String prompt,
  required Uint8List imageBytes,
  required String mimeType,
});

class GeminiVisionScannerService {
  final MedicineCatalogRepository _catalogRepository;
  final GeminiConfigService _configService;
  final GeminiModelCaller? customCaller;

  GeminiVisionScannerService(
    this._catalogRepository,
    this._configService, {
    this.customCaller,
  });

  static final Schema _responseSchema = Schema.object(
    properties: {
      'isMedicalDocument': Schema.boolean(
        description: 'True if image shows a medical prescription, doctor slip, medicine blister strip, bottle, box, or medicine label.',
      ),
      'documentType': Schema.enumString(
        enumValues: [
          'prescription',
          'medicine_packaging',
          'non_medical',
          'unrecognized',
        ],
        description: 'Classify the cropped image type.',
      ),
      'rejectionReason': Schema.string(
        nullable: true,
        description: 'Short explanation if isMedicalDocument is false.',
      ),
      'items': Schema.array(
        description: 'All medicines detected in the cropped image.',
        items: Schema.object(
          properties: {
            'brandName': Schema.string(
              description: 'Brand or product name as written/printed, e.g. "Dolo 650", "Augmentin 625 Duo", "Livogen Z".',
            ),
            'activeSalt': Schema.string(
              description: 'Active pharmaceutical ingredients / salts, e.g. "Paracetamol", "Amoxycillin + Clavulanic Acid".',
            ),
            'potency': Schema.string(
              description: 'Strength/potency, e.g. "650mg", "500mg + 125mg", "40mg", "100ml". Empty string if unknown.',
            ),
            'medicineType': Schema.enumString(
              enumValues: ['Tablet', 'Capsule', 'Syrup', 'Injection', 'Drops', 'Ointment', 'Inhaler'],
              description: 'Standardized dosage form.',
            ),
            'frequency': Schema.string(
              nullable: true,
              description: 'Short dosage schedule code such as "1-0-1", "1-1-1", "0-0-1", "OD", "BD", "TDS", "QID", "SOS".',
            ),
            'whenTiming': Schema.string(
              nullable: true,
              description: 'Readable timing like "Morning & Night", "Morning only", "Night only", "3 times daily".',
            ),
            'mealTiming': Schema.string(
              nullable: true,
              description: 'Meal relation like "After Food", "Before Food", "Empty Stomach", "At Bedtime".',
            ),
            'days': Schema.integer(
              nullable: true,
              description: 'Prescribed course duration in days, if specified.',
            ),
            'dosageInstruction': Schema.string(
              nullable: true,
              description: 'Concise clinical summary, e.g. "1-0-1 for 5 days (Morning & Night) • After Food".',
            ),
            'totalUnitsPrescribed': Schema.integer(
              description:
                  'For prescriptions: TOTAL number of tablets/capsules to buy/take across the whole course '
                  '(e.g. "1-0-1 x 5 days" = 2/day * 5 = 10; "1-1-1 x 3 days" = 9; "OD x 7 days" = 7). '
                  'For SOS / PRN / as-needed oral tablets/capsules without a fixed duration, use 1 full strip count (e.g. 10 or 15, NEVER 1 single tablet). '
                  'For syrups/drops/ointments/inhalers, use 1 unless multiple packs are explicitly prescribed. '
                  'For medicine packaging: use the strip/pack unit count (e.g. 10 or 15).',
            ),
            'packQuantity': Schema.integer(
              nullable: true,
              description: 'Number of tablets/capsules per strip or ml/g on packaging, if visible.',
            ),
            'expiryDate': Schema.string(
              nullable: true,
              description: 'Expiry date normalized strictly to MM/YYYY (e.g. "08/2027") ONLY if printed clearly. Null otherwise.',
            ),
            'batchNumber': Schema.string(
              nullable: true,
              description: 'Printed batch/lot number if clearly visible on packaging, else null.',
            ),
            'confidence': Schema.number(
              description: 'Extraction confidence between 0.0 and 1.0.',
            ),
          },
          requiredProperties: [
            'brandName',
            'activeSalt',
            'potency',
            'medicineType',
            'totalUnitsPrescribed',
            'confidence',
          ],
        ),
      ),
    },
    requiredProperties: ['isMedicalDocument', 'documentType', 'items'],
  );

  String _buildPrompt(VisionScanMode mode) {
    final modeContext = mode == VisionScanMode.prescription
        ? 'The user cropped a section of a medical prescription slip (possibly handwritten Indian doctor OPD slip or printed clinic prescription).'
        : 'The user cropped a section of medicine packaging (blister foil back, tablet strip, syrup bottle, carton box, or ointment tube).';

    return '''
You are an expert Indian clinical pharmacist and prescription/packaging reader.
$modeContext

Extract every medicine visible in the cropped image accurately into the required JSON schema.
Rules:
1. If the image is clearly NOT medical (for example an electricity/water/utility bill, restaurant receipt, unrelated photo, or blank paper), set "isMedicalDocument": false, classify "documentType", provide a brief "rejectionReason", and return an empty "items" list.
2. For each medicine found:
   - "brandName": Extract the clean medicine brand name (fix minor OCR noise, keep strength suffix if part of Indian brand like "Dolo 650" or "Augmentin 625 Duo").
   - "activeSalt": Identify the active pharmaceutical salt(s). If printed, transcribe accurately; if it is a well-known Indian brand (like Dolo -> Paracetamol, Augmentin -> Amoxycillin + Clavulanic Acid, Pan-D -> Pantoprazole + Domperidone), provide the accurate salt.
   - "potency": Extract exact strength/potency (e.g., "650mg", "500mg + 125mg", "40mg", "100ml").
   - "medicineType": Pick one of Tablet, Capsule, Syrup, Injection, Drops, Ointment, Inhaler.
   - "totalUnitsPrescribed": Compute the TOTAL tablets/capsules to take across the full course (e.g., 1-0-1 for 5 days = 10; 1-1-1 for 7 days = 21; OD for 10 days = 10). For SOS/PRN/as-needed tablets or capsules, use 1 full strip (10 or 15 tabs, never 1 single tablet). If syrup/drops/ointment/inhaler, default to 1. On packaging without a prescription, use the strip/pack unit count (default 10 if unseen).
   - "packQuantity": On packaging, extract units per strip/pack if printed (e.g., 10, 15, 20, 30).
   - "expiryDate": Normalize to MM/YYYY (e.g., "MAY 2027" -> "05/2027", "EXP 08/26" -> "08/2026"). Do NOT confuse MFG date with EXP date. Return null if not clearly visible.
   - "batchNumber": Extract B.No./Batch/Lot number if visible, else null.
   - "confidence": Honest confidence score from 0.0 to 1.0.
''';
  }

  /// Scan a cropped prescription image using Gemini Vision + local 246k DB verification.
  Future<PrescriptionScanResult> scanPrescriptionImage(String imagePath) async {
    final extracted = await _analyzeImage(imagePath, VisionScanMode.prescription);
    return PrescriptionScanResult(
      candidates: extracted.items,
      rawExtractedLines: extracted.items.map((e) => e.rawLine).toList(),
      documentType: extracted.documentType,
      rejectionReason: extracted.rejectionReason,
      modelUsed: extracted.modelUsed,
    );
  }

  /// Scan a cropped medicine blister/box image using vision extraction + 246k DB verification,
  /// with automatic offline ML Kit fallback when offline or unconfigured.
  Future<OcrScanResult> scanPackagingImage(String imagePath) async {
    try {
      final extracted = await _analyzeImage(imagePath, VisionScanMode.packaging);
      final items = extracted.items;

      final List<MatchCandidate> allMatches = [];
      for (final item in items) {
        if (item.isCatalogVerified) {
          allMatches.add(
            MatchCandidate(
              rawText: item.rawLine,
              matchedRecord: item.matchedRecord,
              confidenceScore: item.confidenceScore,
            ),
          );
        }
        for (final alt in item.alternateMatches) {
          if (!allMatches.any((m) => m.matchedRecord.id == alt.matchedRecord.id)) {
            allMatches.add(alt);
          }
        }
      }

      final primary = items.isNotEmpty ? items.first : null;
      final warning = items
          .map((i) => i.verificationWarning)
          .whereType<String>()
          .firstOrNull;

      return OcrScanResult(
        rawExtractedLines: items.map((e) => e.rawLine).toList(),
        detectedExpiryDate: primary?.expiryDate,
        detectedBatchNumber: primary?.batchNumber,
        detectedPackQuantity: primary?.packQuantity ?? primary?.matchedRecord.packQuantity,
        detectedDosageInstruction: primary?.dosageInstruction,
        bestMatch: allMatches.isNotEmpty ? allMatches.first : null,
        allCandidates: allMatches,
        extractedItems: items,
        documentType: extracted.documentType,
        rejectionReason: extracted.rejectionReason,
        verificationWarning: warning,
        modelUsed: extracted.modelUsed,
      );
    } on GeminiApiKeyMissingException {
      return await _runOfflinePackagingFallback(imagePath);
    } on SocketException {
      return await _runOfflinePackagingFallback(imagePath);
    } on GeminiVisionException {
      if (customCaller != null) rethrow;
      return await _runOfflinePackagingFallback(imagePath);
    }
  }

  Future<OcrScanResult> _runOfflinePackagingFallback(String imagePath) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final text = await recognizer.processImage(InputImage.fromFilePath(imagePath));
      return await matchPrintedPackaging(text.text);
    } finally {
      await recognizer.close();
    }
  }

  Future<OcrScanResult> matchPrintedPackaging(String text) async {
    final lines = text.split('\n').map((l)=>l.trim()).where((l)=>l.isNotEmpty).toList();
    final unit = RegExp(r'\d+(?:\.\d+)?\s*(?:mcg|mg|g|iu|%)(?:\s*/\s*(?:\d+(?:\.\d+)?)?\s*ml)?',caseSensitive:false);
    String strength(String value) => unit.allMatches(value).map((m)=>m[0]!.replaceAll(RegExp(r'\s+'),'').toLowerCase()).join('+');
    final seenStrengths = <String>{for(final line in lines) if(unit.hasMatch(line)) strength(line)};
    final candidates = <int, MatchCandidate>{};
    String? offlineConflict;
    for (final line in lines.take(40)) {
      if (RegExp(r'\b(exp|mfg|batch|lic|mrp|store|marketed|manufactured)\b', caseSensitive: false)
          .hasMatch(line)) {
        continue;
      }
      final words = RegExp(r'[a-z][a-z0-9-]{2,}', caseSensitive: false)
          .allMatches(line)
          .map((m) => m[0]!);
      if (words.isEmpty) continue;
      final pool = await _catalogRepository.searchMedicines(words.first, limit: 20);
      for (final med in pool) {
        final dose = strength(med.strength);
        final a = _normalize(line), b = _normalize(med.brandName);
        final score = a.similarityTo(b);
        if (seenStrengths.isNotEmpty && (seenStrengths.length != 1 || seenStrengths.single != dose)) {
          if (score >= 0.65 && dose.isNotEmpty) {
            offlineConflict ??=
                'Strength conflict: pack reads "${seenStrengths.join(' / ')}", while catalog lists ${med.brandName} (${med.strength}).';
          }
          continue;
        }
        if (score < 0.55 || (candidates[med.id]?.confidenceScore ?? 0) >= score) continue;
        candidates[med.id] = MatchCandidate(rawText: line, matchedRecord: med, confidenceScore: score);
      }
    }
    final ranked = candidates.values.toList()
      ..sort((a, b) => b.confidenceScore.compareTo(a.confidenceScore));
    final expiry = RegExp(r'\bexp(?:iry)?[.:\s-]*(\d{1,2}[/\-]\d{2,4})\b', caseSensitive: false)
        .firstMatch(text);
    final batch =
        RegExp(r'\bbatch(?:\s*no)?[.:\s-]+([a-z0-9-]+)', caseSensitive: false).firstMatch(text);
    final packs = RegExp(r'\b(\d+)\s*(?:tablets|capsules)\b', caseSensitive: false).firstMatch(text);
    return OcrScanResult(
      rawExtractedLines: lines,
      bestMatch: ranked.firstOrNull,
      allCandidates: ranked.take(5).toList(),
      detectedPackQuantity: int.tryParse(packs?[1] ?? ''),
      detectedExpiryDate: _normalizeExpiry(expiry?[1]),
      detectedBatchNumber: batch?[1],
      verificationWarning: ranked.isEmpty ? offlineConflict : null,
    );
  }

  Future<({
    List<PrescriptionItemCandidate> items,
    DocumentType documentType,
    String? rejectionReason,
    String? modelUsed,
  })> _analyzeImage(String imagePath, VisionScanMode mode) async {
    final apiKey = await _configService.getApiKey();
    if (apiKey == null || apiKey.trim().isEmpty) {
      throw const GeminiApiKeyMissingException();
    }

    final file = File(imagePath);
    if (!await file.exists()) {
      throw GeminiVisionException('Cropped image not found at $imagePath');
    }

    final bytes = await file.readAsBytes();
    final mimeType = _detectMimeType(imagePath, bytes);
    final prompt = _buildPrompt(mode);

    String? rawJson;
    String? usedModel;
    Object? lastError;

    for (final modelName in GeminiConfigService.modelFallbackChain) {
      try {
        debugPrint('[GeminiVision] Calling $modelName ($mode, ${bytes.length} bytes)...');
        rawJson = await _invokeModel(
          apiKey: apiKey,
          modelName: modelName,
          prompt: prompt,
          imageBytes: bytes,
          mimeType: mimeType,
        );
        if (rawJson != null && rawJson.trim().isNotEmpty) {
          usedModel = modelName;
          break;
        }
      } catch (e) {
        lastError = e;
        debugPrint('[GeminiVision] $modelName failed: $e');
        if (!_shouldFallbackOnError(e)) {
          rethrow;
        }
      }
    }

    if (rawJson == null || rawJson.trim().isEmpty) {
      throw GeminiVisionException(
        'Gemini Vision could not process the image. ${lastError ?? "Please try again."}',
      );
    }

    return await parseGeminiJsonResponse(rawJson, mode: mode, modelUsed: usedModel);
  }

  Future<String?> _invokeModel({
    required String apiKey,
    required String modelName,
    required String prompt,
    required Uint8List imageBytes,
    required String mimeType,
  }) async {
    if (customCaller != null) {
      return await customCaller!(
        apiKey: apiKey,
        modelName: modelName,
        prompt: prompt,
        imageBytes: imageBytes,
        mimeType: mimeType,
      );
    }

    final model = GenerativeModel(
      model: modelName,
      apiKey: apiKey,
      generationConfig: GenerationConfig(
        temperature: 0.1,
        responseMimeType: 'application/json',
        responseSchema: _responseSchema,
      ),
    );

    final response = await model.generateContent([
      Content.multi([
        TextPart(prompt),
        DataPart(mimeType, imageBytes),
      ]),
    ]);

    return response.text;
  }

  bool _shouldFallbackOnError(Object error) {
    final msg = error.toString().toLowerCase();
    // Do not retry other models if API key itself is invalid
    if (msg.contains('api key not valid') || msg.contains('api_key_invalid')) {
      return false;
    }
    // Retry next model in fallback chain on overload (503), rate limit (429), or transient failure
    return msg.contains('503') ||
        msg.contains('429') ||
        msg.contains('unavailable') ||
        msg.contains('high demand') ||
        msg.contains('quota') ||
        msg.contains('overloaded') ||
        msg.contains('timeout');
  }

  /// Parses raw JSON returned by Gemini Vision and enriches each medicine with
  /// verified active salts & pack sizes from the local 246k SQLite catalog.
  Future<({
    List<PrescriptionItemCandidate> items,
    DocumentType documentType,
    String? rejectionReason,
    String? modelUsed,
  })> parseGeminiJsonResponse(
    String rawJson, {
    required VisionScanMode mode,
    String? modelUsed,
  }) async {
    final cleaned = _stripMarkdownFences(rawJson);
    final dynamic decoded = jsonDecode(cleaned);
    if (decoded is! Map<String, dynamic>) {
      throw const GeminiVisionException('Unexpected response format from Gemini Vision.');
    }

    final isMedical = decoded['isMedicalDocument'] as bool? ?? true;
    final docTypeStr = (decoded['documentType'] as String? ?? '').toLowerCase();
    final rejectionReason = _nonEmptyOrNull(decoded['rejectionReason'] as String?);

    final docType = _mapDocumentType(isMedical, docTypeStr, mode);
    if (!isMedical ||
        docType == DocumentType.nonPrescriptionDocument ||
        docType == DocumentType.unrecognizedDocument) {
      return (
        items: <PrescriptionItemCandidate>[],
        documentType: docType,
        rejectionReason: rejectionReason ??
            'The cropped photo does not appear to be a valid prescription or medicine packaging.',
        modelUsed: modelUsed,
      );
    }

    final rawItems = decoded['items'];
    if (rawItems is! List) {
      return (
        items: <PrescriptionItemCandidate>[],
        documentType: docType,
        rejectionReason: null,
        modelUsed: modelUsed,
      );
    }

    final List<PrescriptionItemCandidate> resolvedItems = [];
    int fallbackId = -1;

    for (final entry in rawItems) {
      if (entry is! Map<String, dynamic>) continue;

      final brandName = (entry['brandName'] as String? ?? '').trim();
      if (brandName.isEmpty) continue;

      final aiSalt = (entry['activeSalt'] as String? ?? '').trim();
      final aiPotency = (entry['potency'] as String? ?? '').trim();
      final aiForm = _normalizeForm(entry['medicineType'] as String? ?? 'Tablet');
      final frequency = _nonEmptyOrNull(entry['frequency'] as String?);
      final whenTiming = _nonEmptyOrNull(entry['whenTiming'] as String?);
      final mealTiming = _nonEmptyOrNull(entry['mealTiming'] as String?);
      final days = _asInt(entry['days']);
      final rawInstruction = _nonEmptyOrNull(entry['dosageInstruction'] as String?);
      final totalUnits = _asInt(entry['totalUnitsPrescribed']);
      final packQty = _asInt(entry['packQuantity']);
      final expiry = _normalizeExpiry(_nonEmptyOrNull(entry['expiryDate'] as String?));
      final batchNo = _nonEmptyOrNull(entry['batchNumber'] as String?);
      final aiConfidence = (_asDouble(entry['confidence']) ?? 0.85).clamp(0.0, 1.0);

      // Cross-reference against local 246,107-medicine SQLite catalog
      final catalogMatch = await _matchWithLocalCatalog(
        brandName: brandName,
        activeSalt: aiSalt,
        potency: aiPotency,
        dosageForm: aiForm,
      );

      final bool catalogVerified = catalogMatch.best != null;
      final MedicineRecord finalRecord;
      final double finalConfidence;

      if (catalogMatch.best != null) {
        final dbMed = catalogMatch.best!.matchedRecord;
        // Keep DB verified ID, active salt, and pack quantity; preserve AI potency if DB strength is empty
        finalRecord = dbMed.copyWith(
          strength: dbMed.strength.isNotEmpty ? dbMed.strength : aiPotency,
          activeSalt: dbMed.activeSalt.isNotEmpty && dbMed.activeSalt != 'Allopathic Formulation'
              ? dbMed.activeSalt
              : (aiSalt.isNotEmpty ? aiSalt : dbMed.activeSalt),
        );
        // Blend Gemini's confidence and DB verification score
        finalConfidence = ((aiConfidence + catalogMatch.best!.confidenceScore) / 2).clamp(0.0, 1.0);
      } else {
        finalRecord = MedicineRecord(
          id: fallbackId--,
          brandName: brandName,
          activeSalt: aiSalt.isNotEmpty ? aiSalt : 'General Formulation',
          strength: aiPotency,
          dosageForm: aiForm,
          packQuantity: packQty ?? 10,
        );
        finalConfidence = aiConfidence.clamp(0.0, 0.69);
      }

      final int effectiveQty = _resolveQuantity(
        mode: mode,
        totalUnitsPrescribed: totalUnits,
        packQty: packQty,
        dbPackQty: finalRecord.packQuantity,
        frequency: frequency,
        rawInstruction: rawInstruction,
        days: days,
        dosageForm: finalRecord.dosageForm,
      );

      final String? formattedInstruction = _buildDosageInstruction(
        rawInstruction: rawInstruction,
        frequency: frequency,
        whenTiming: whenTiming,
        mealTiming: mealTiming,
        days: days,
      );

      resolvedItems.add(
        PrescriptionItemCandidate(
          rawLine: '$brandName${aiPotency.isNotEmpty ? " $aiPotency" : ""}',
          matchedRecord: finalRecord,
          confidenceScore: finalConfidence,
          quantity: effectiveQty,
          dosageInstruction: formattedInstruction,
          frequency: frequency,
          whenTiming: whenTiming,
          mealTiming: mealTiming,
          days: days,
          expiryDate: expiry,
          batchNumber: batchNo,
          packQuantity: packQty ?? finalRecord.packQuantity,
          isCatalogVerified: catalogVerified,
          verificationWarning: catalogVerified ? null : catalogMatch.conflictWarning,
          alternateMatches: catalogMatch.alternates,
          isSelected: catalogVerified,
        ),
      );
    }

    return (
      items: resolvedItems,
      documentType: docType,
      rejectionReason: null,
      modelUsed: modelUsed,
    );
  }

  Future<({MatchCandidate? best, List<MatchCandidate> alternates, String? conflictWarning})>
      _matchWithLocalCatalog({
    required String brandName,
    required String activeSalt,
    required String potency,
    required String dosageForm,
  }) async {
    final cleanBrand = brandName.replaceAll(RegExp(r'[®™]'), '').trim();
    final List<MedicineRecord> pool = [];

    // 1. Search by full extracted brand name
    if (cleanBrand.isNotEmpty) {
      pool.addAll(await _catalogRepository.searchMedicines(cleanBrand, limit: 12));
    }

    // 2. Fallback to first significant word (e.g. "Dolo" from "Dolo-650mg")
    if (pool.isEmpty) {
      final tokens = cleanBrand.split(RegExp(r'[\s\-]+')).where((t) => t.length >= 3).toList();
      if (tokens.isNotEmpty) {
        pool.addAll(await _catalogRepository.searchMedicines(tokens.first, limit: 12));
      }
    }

    // 3. Fallback to active salt search
    if (pool.isEmpty && activeSalt.isNotEmpty) {
      pool.addAll(await _catalogRepository.searchMedicines(activeSalt, limit: 8));
    }

    if (pool.isEmpty) {
      return (best: null, alternates: const <MatchCandidate>[], conflictWarning: null);
    }

    final queryNorm = _normalize('$cleanBrand $potency');
    final brandNorm = _normalize(cleanBrand);
    final potencyNorm = _normalizeStrength(potency);

    final List<MatchCandidate> scored = [];
    final seenIds = <int>{};
    String? conflictWarning;

    for (final med in pool) {
      if (!seenIds.add(med.id)) continue;

      final dbBrandNorm = _normalize(med.brandName);
      double score = brandNorm.similarityTo(dbBrandNorm);

      // Token containment bonus (e.g. "Dolo 650" in "Dolo 650 Tablet")
      if (dbBrandNorm == brandNorm) {
        score = 0.99;
      } else if (_allTokensMatch(brandNorm, dbBrandNorm) || _allTokensMatch(dbBrandNorm, brandNorm)) {
        score = (score + 0.94) / 2;
      } else {
        final fullSim = queryNorm.similarityTo(_normalize('${med.brandName} ${med.strength}'));
        if (fullSim > score) score = fullSim;
      }

      // Strength mismatch guard — surface explicit conflict rather than silently replacing scanned potency
      final dbStrengthNorm = _normalizeStrength(med.strength);
      if (potencyNorm != null && dbStrengthNorm != potencyNorm) {
        if (score >= 0.65 && dbStrengthNorm != null) {
          conflictWarning ??=
              'Strength conflict: scanned "$potency", while catalog lists ${med.brandName} (${med.strength}). Verify before saving.';
        }
        continue;
      }
      if (med.dosageForm.toLowerCase() != dosageForm.toLowerCase()) {
        if (score >= 0.65) {
          conflictWarning ??=
              'Form conflict: scanned "$dosageForm", while catalog lists ${med.brandName} (${med.dosageForm}). Verify before saving.';
        }
        continue;
      }

      if (potencyNorm != null && dbStrengthNorm == potencyNorm) {
        score = (score + 0.08).clamp(0.0, 1.0);
      }

      if (med.dosageForm.toLowerCase() == dosageForm.toLowerCase()) {
        score = (score + 0.04).clamp(0.0, 1.0);
      }

      if (score >= 0.58) {
        scored.add(
          MatchCandidate(
            rawText: brandName,
            matchedRecord: med,
            confidenceScore: score.clamp(0.0, 1.0),
          ),
        );
      }
    }

    scored.sort((a, b) => b.confidenceScore.compareTo(a.confidenceScore));
    if (scored.isEmpty) {
      return (best: null, alternates: const <MatchCandidate>[], conflictWarning: conflictWarning);
    }

    return (
      best: scored.first,
      alternates: scored.take(3).toList(),
      conflictWarning: null,
    );
  }

  int _resolveQuantity({
    required VisionScanMode mode,
    required int? totalUnitsPrescribed,
    required int? packQty,
    required int dbPackQty,
    required String? frequency,
    String? rawInstruction,
    required int? days,
    required String dosageForm,
  }) {
    final isLiquidOrTopical = const {'syrup', 'drops', 'ointment', 'inhaler', 'injection'}
        .contains(dosageForm.toLowerCase());
    final stripSize = (packQty != null && packQty > 0) ? packQty : dbPackQty;

    if (mode == VisionScanMode.packaging) {
      return isLiquidOrTopical ? 1 : stripSize;
    }

    if (isLiquidOrTopical) {
      return (totalUnitsPrescribed != null && totalUnitsPrescribed > 0) ? totalUnitsPrescribed : 1;
    }

    final freqDaily = _dailyDoseCountFromFrequency(frequency);
    if (freqDaily != null && days != null && days > 0) {
      return freqDaily * days;
    }

    // SOS / PRN oral medicines without a fixed duration: preserve explicit multi-tablet
    // counts (e.g. 3), but replace vague 0/1/null defaults with 1 full strip.
    if (_isSosPrescription(frequency, rawInstruction) && (days == null || days <= 0)) {
      if (totalUnitsPrescribed != null && totalUnitsPrescribed >= 2) {
        return totalUnitsPrescribed;
      }
      return stripSize;
    }

    return (totalUnitsPrescribed != null && totalUnitsPrescribed > 0)
        ? totalUnitsPrescribed
        : stripSize;
  }

  bool _isSosPrescription(String? frequency, String? rawInstruction) {
    final combined = '${frequency ?? ''} ${rawInstruction ?? ''}'.toLowerCase();
    return RegExp(r'\b(sos|prn|as\s*needed|when\s*needed|when\s*required|if\s*needed)\b')
        .hasMatch(combined);
  }

  int? _dailyDoseCountFromFrequency(String? frequency) {
    if (frequency == null || frequency.trim().isEmpty) return null;
    final clean = frequency.trim().toUpperCase();

    final patternMatch = RegExp(r'^(\d)\s*-?\s*(\d)\s*-?\s*(\d)$').firstMatch(clean);
    if (patternMatch != null) {
      final m = int.tryParse(patternMatch.group(1)!) ?? 0;
      final a = int.tryParse(patternMatch.group(2)!) ?? 0;
      final n = int.tryParse(patternMatch.group(3)!) ?? 0;
      return m + a + n;
    }

    if (clean == 'OD' || clean == 'HS' || clean == 'ONCE DAILY') return 1;
    if (clean == 'BD' || clean == 'BID' || clean == 'TWICE DAILY') return 2;
    if (clean == 'TDS' || clean == 'TID' || clean == 'THRICE DAILY') return 3;
    if (clean == 'QID' || clean == 'FOUR TIMES') return 4;
    return null;
  }

  String? _buildDosageInstruction({
    required String? rawInstruction,
    required String? frequency,
    required String? whenTiming,
    required String? mealTiming,
    required int? days,
  }) {
    if (rawInstruction != null && rawInstruction.isNotEmpty) {
      return rawInstruction;
    }
    final parts = <String>[];
    if (frequency != null) {
      parts.add(days != null ? '$frequency for $days days' : frequency);
    } else if (days != null) {
      parts.add('$days days');
    }
    if (whenTiming != null) parts.add('($whenTiming)');
    if (mealTiming != null) parts.add('• $mealTiming');
    return parts.isEmpty ? null : parts.join(' ');
  }

  DocumentType _mapDocumentType(bool isMedical, String typeStr, VisionScanMode mode) {
    if (!isMedical) {
      if (typeStr == 'unrecognized') return DocumentType.unrecognizedDocument;
      return DocumentType.nonPrescriptionDocument;
    }
    if (typeStr == 'prescription') return DocumentType.medicalPrescription;
    if (typeStr == 'medicine_packaging') return DocumentType.medicinePackaging;
    if (typeStr == 'non_medical') return DocumentType.nonPrescriptionDocument;
    if (typeStr == 'unrecognized') return DocumentType.unrecognizedDocument;
    return mode == VisionScanMode.prescription
        ? DocumentType.medicalPrescription
        : DocumentType.medicinePackaging;
  }

  String _detectMimeType(String path, Uint8List bytes) {
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  String _stripMarkdownFences(String raw) {
    var trimmed = raw.trim();
    if (trimmed.startsWith('```')) {
      trimmed = trimmed.replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '');
      trimmed = trimmed.replaceFirst(RegExp(r'\s*```$'), '');
    }
    return trimmed.trim();
  }

  String _normalizeForm(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.contains('cap')) return 'Capsule';
    if (lower.contains('syrup') || lower.contains('susp') || lower.contains('liquid')) return 'Syrup';
    if (lower.contains('inj') || lower.contains('vial')) return 'Injection';
    if (lower.contains('drop')) return 'Drops';
    if (lower.contains('cream') || lower.contains('gel') || lower.contains('oint')) return 'Ointment';
    if (lower.contains('inhal') || lower.contains('spray') || lower.contains('respule')) return 'Inhaler';
    return 'Tablet';
  }

  String? _normalizeExpiry(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim();
    if (clean.isEmpty || clean.toLowerCase() == 'null') return null;
    final numeric = RegExp(r'^(\d{1,2})[\/\-](\d{2,4})$').firstMatch(clean);
    if (numeric != null) {
      final month = numeric.group(1)!.padLeft(2, '0');
      var year = numeric.group(2)!;
      if (year.length == 2) year = '20$year';
      final mInt = int.tryParse(month) ?? 0;
      if (mInt >= 1 && mInt <= 12) return '$month/$year';
    }
    return clean;
  }

  String? _nonEmptyOrNull(String? val) {
    if (val == null) return null;
    final t = val.trim();
    if (t.isEmpty || t.toLowerCase() == 'null') return null;
    return t;
  }

  int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is double) return v.round();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  double? _asDouble(dynamic v) {
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  bool _allTokensMatch(String target, String source) {
    final tokens = target.split(' ').where((t) => t.length >= 2).toList();
    if (tokens.isEmpty) return false;
    return tokens.every((t) => source.contains(t));
  }

  String _normalize(String s) {
    return s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String? _normalizeStrength(String s) {
    final value = s.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    return value.isEmpty ? null : value;
  }
}
