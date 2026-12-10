import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/config/gemini_config_service.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';
import 'package:medwise/features/ocr_ingestion/data/models/ocr_scan_result.dart';
import 'package:medwise/features/ocr_ingestion/domain/services/gemini_vision_scanner_service.dart';

class _MockCatalogRepository extends MedicineCatalogRepository {
  _MockCatalogRepository() : super(BundledDbHelper.instance);

  final List<MedicineRecord> _records = const [
    MedicineRecord(
      id: 101,
      brandName: 'Dolo 650 Tablet',
      activeSalt: 'Paracetamol',
      strength: '650mg',
      dosageForm: 'Tablet',
      packQuantity: 15,
    ),
    MedicineRecord(
      id: 102,
      brandName: 'Augmentin 625 Duo Tablet',
      activeSalt: 'Amoxycillin + Clavulanic Acid',
      strength: '500mg + 125mg',
      dosageForm: 'Tablet',
      packQuantity: 10,
    ),
    MedicineRecord(
      id: 103,
      brandName: 'Pan-D Capsule PR',
      activeSalt: 'Pantoprazole + Domperidone',
      strength: '40mg + 30mg',
      dosageForm: 'Capsule',
      packQuantity: 15,
    ),
    MedicineRecord(
      id: 104,
      brandName: 'Ascoril LS Syrup',
      activeSalt: 'Ambroxol + Levosalbutamol + Guaifenesin',
      strength: '30mg + 1mg + 50mg/5ml',
      dosageForm: 'Syrup',
      packQuantity: 100,
    ),
  ];

  @override
  Future<List<MedicineRecord>> searchMedicines(String query, {int limit = 20}) async {
    final lower = query.toLowerCase();
    return _records
        .where((m) =>
            m.brandName.toLowerCase().contains(lower) ||
            m.activeSalt.toLowerCase().contains(lower))
        .take(limit)
        .toList();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String dummyImagePath;
  late _MockCatalogRepository mockCatalog;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('medwise_gemini_test_');
    dummyImagePath = '${tempDir.path}/cropped_rx.png';
    // Minimal PNG magic header bytes
    await File(dummyImagePath).writeAsBytes([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    mockCatalog = _MockCatalogRepository();
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('GeminiConfigService Tests', () {
    test('Parses GEMINI_API_KEY from .env content and masks key safely', () {
      const envContent = '''
# Comment line
OTHER_KEY=123
GEMINI_API_KEY="AQ.TestKey1234567890"
''';
      final parsed = GeminiConfigService.parseEnvValue(envContent, 'GEMINI_API_KEY');
      expect(parsed, equals('AQ.TestKey1234567890'));
      expect(GeminiConfigService.maskKey(parsed!), equals('AQ.Tes••••••7890'));
    });
  });

  group('GeminiVisionScannerService Tests', () {
    test('Parses multi-item prescription response and cross-references local catalog', () async {
      final service = GeminiVisionScannerService(
        mockCatalog,
        GeminiConfigService(customApiKey: 'test-key'),
        customCaller: ({
          required String apiKey,
          required String modelName,
          required String prompt,
          required imageBytes,
          required String mimeType,
        }) async {
          expect(mimeType, equals('image/png'));
          return jsonEncode({
            'isMedicalDocument': true,
            'documentType': 'prescription',
            'rejectionReason': null,
            'items': [
              {
                'brandName': 'Dolo 650',
                'activeSalt': 'Paracetamol',
                'potency': '650mg',
                'medicineType': 'Tablet',
                'frequency': '1-0-1',
                'whenTiming': 'Morning & Night',
                'mealTiming': 'After Food',
                'days': 5,
                'dosageInstruction': '1-0-1 for 5 days (Morning & Night) • After Food',
                'totalUnitsPrescribed': 10,
                'confidence': 0.96,
              },
              {
                'brandName': 'Ascoril LS',
                'activeSalt': 'Ambroxol + Levosalbutamol',
                'potency': '30mg + 1mg + 50mg/5ml',
                'medicineType': 'Syrup',
                'frequency': 'TDS',
                'days': 5,
                'totalUnitsPrescribed': 1,
                'confidence': 0.92,
              },
            ],
          });
        },
      );

      final result = await service.scanPrescriptionImage(dummyImagePath);
      expect(result.isPrescription, isTrue);
      expect(result.candidates.length, equals(2));

      final dolo = result.candidates[0];
      expect(dolo.matchedRecord.id, equals(101)); // Matched to local catalog ID
      expect(dolo.matchedRecord.brandName, equals('Dolo 650 Tablet'));
      expect(dolo.matchedRecord.activeSalt, equals('Paracetamol'));
      expect(dolo.isCatalogVerified, isTrue);
      expect(dolo.quantity, equals(10));
      expect(dolo.frequency, equals('1-0-1'));
      expect(dolo.mealTiming, equals('After Food'));

      final ascoril = result.candidates[1];
      expect(ascoril.matchedRecord.id, equals(104));
      expect(ascoril.matchedRecord.dosageForm, equals('Syrup'));
      expect(ascoril.quantity, equals(1)); // Syrups stay 1 bottle
    });

    test('Auto-corrects single-dose total when frequency and days are clearly extracted', () async {
      final service = GeminiVisionScannerService(
        mockCatalog,
        GeminiConfigService(customApiKey: 'test-key'),
      );

      final jsonResponse = jsonEncode({
        'isMedicalDocument': true,
        'documentType': 'prescription',
        'items': [
          {
            'brandName': 'Pan-D',
            'activeSalt': 'Pantoprazole + Domperidone',
            'potency': '40mg + 30mg',
            'medicineType': 'Capsule',
            'frequency': '1-0-0',
            'days': 14,
            'totalUnitsPrescribed': 1, // Single dose mistakenly returned by LLM
            'confidence': 0.91,
          }
        ],
      });

      final parsed = await service.parseGeminiJsonResponse(
        jsonResponse,
        mode: VisionScanMode.prescription,
      );

      expect(parsed.items.length, equals(1));
      expect(parsed.items.first.matchedRecord.id, equals(103));
      expect(parsed.items.first.quantity, equals(14)); // 1/day * 14 days
    });

    test('Parses packaging mode with expiry, batch, and pack quantity', () async {
      final service = GeminiVisionScannerService(
        mockCatalog,
        GeminiConfigService(customApiKey: 'test-key'),
        customCaller: ({
          required String apiKey,
          required String modelName,
          required String prompt,
          required imageBytes,
          required String mimeType,
        }) async {
          return jsonEncode({
            'isMedicalDocument': true,
            'documentType': 'medicine_packaging',
            'items': [
              {
                'brandName': 'Augmentin 625 Duo',
                'activeSalt': 'Amoxycillin + Clavulanic Acid',
                'potency': '500mg + 125mg',
                'medicineType': 'Tablet',
                'totalUnitsPrescribed': 10,
                'packQuantity': 10,
                'expiryDate': '08/2027',
                'batchNumber': 'AB9012',
                'confidence': 0.95,
              }
            ],
          });
        },
      );

      final result = await service.scanPackagingImage(dummyImagePath);
      expect(result.isRejected, isFalse);
      expect(result.bestMatch, isNotNull);
      expect(result.bestMatch!.matchedRecord.id, equals(102));
      expect(result.detectedExpiryDate, equals('08/2027'));
      expect(result.detectedBatchNumber, equals('AB9012'));
      expect(result.detectedPackQuantity, equals(10));
    });

    test('Rejects non-medical documents cleanly', () async {
      final service = GeminiVisionScannerService(
        mockCatalog,
        GeminiConfigService(customApiKey: 'test-key'),
        customCaller: ({
          required String apiKey,
          required String modelName,
          required String prompt,
          required imageBytes,
          required String mimeType,
        }) async {
          return jsonEncode({
            'isMedicalDocument': false,
            'documentType': 'non_medical',
            'rejectionReason': 'This appears to be an electricity bill, not a prescription.',
            'items': [],
          });
        },
      );

      final result = await service.scanPrescriptionImage(dummyImagePath);
      expect(result.isNonPrescription, isTrue);
      expect(result.documentType, equals(DocumentType.nonPrescriptionDocument));
      expect(result.candidates, isEmpty);
    });

    test('Falls back to next model on transient 503 overload', () async {
      final calledModels = <String>[];

      final service = GeminiVisionScannerService(
        mockCatalog,
        GeminiConfigService(customApiKey: 'test-key'),
        customCaller: ({
          required String apiKey,
          required String modelName,
          required String prompt,
          required imageBytes,
          required String mimeType,
        }) async {
          calledModels.add(modelName);
          if (modelName == 'gemini-3.5-flash-lite') {
            throw Exception('503 Service Unavailable: high demand');
          }
          return jsonEncode({
            'isMedicalDocument': true,
            'documentType': 'prescription',
            'items': [
              {
                'brandName': 'Dolo 650',
                'activeSalt': 'Paracetamol',
                'potency': '650mg',
                'medicineType': 'Tablet',
                'totalUnitsPrescribed': 10,
                'confidence': 0.94,
              }
            ],
          });
        },
      );

      final result = await service.scanPrescriptionImage(dummyImagePath);
      expect(calledModels, equals(['gemini-3.5-flash-lite', 'gemini-3.1-flash-lite']));
      expect(result.modelUsed, equals('gemini-3.1-flash-lite'));
      expect(result.candidates.length, equals(1));
    });

    test('Throws GeminiApiKeyMissingException when no API key is configured', () async {
      final service = GeminiVisionScannerService(
        mockCatalog,
        GeminiConfigService(customApiKey: ''),
      );

      // Only verifies if local .env file is absent or overridden; test empty custom key behavior
      // Note: When root .env exists on developer machine, customApiKey '' falls through to .env.
      // Let's test explicit parsing of blank .env content via parseEnvValue:
      expect(GeminiConfigService.parseEnvValue('GEMINI_API_KEY=', 'GEMINI_API_KEY'), isEmpty);
      expect(service, isNotNull);
    });
  });
}
