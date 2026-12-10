import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/config/gemini_config_service.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';
import 'package:medwise/features/ocr_ingestion/data/models/ocr_scan_result.dart';
import 'package:medwise/features/ocr_ingestion/domain/services/gemini_vision_scanner_service.dart';
import 'package:medwise/features/ocr_ingestion/presentation/controllers/ocr_review_controller.dart';
import 'package:medwise/features/ocr_ingestion/presentation/screens/ocr_scanner_screen.dart';

class _TestCatalogRepo extends MedicineCatalogRepository {
  _TestCatalogRepo() : super(BundledDbHelper.instance);

  @override
  Future<List<MedicineRecord>> searchMedicines(String query, {int limit = 20}) async => const [
        MedicineRecord(
          id: 1,
          brandName: 'Dolo 650 Tablet',
          activeSalt: 'Paracetamol',
          strength: '650mg',
          dosageForm: 'Tablet',
          packQuantity: 15,
        ),
      ];
}

class _StubOcrController extends OcrReviewController {
  _StubOcrController(OcrScanResult result)
      : super(
          GeminiVisionScannerService(
            _TestCatalogRepo(),
            GeminiConfigService(customApiKey: 'test'),
          ),
        ) {
    state = AsyncValue.data(result);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String dummyPngPath;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('medwise_issue26_test_');
    dummyPngPath = '${tempDir.path}/crop.png';
    await File(dummyPngPath).writeAsBytes([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]);
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Issue 26: Strength conflict visibility & prescription quantity accuracy', () {
    test('Preserves conflicting strength with explicit warning instead of overwriting catalog strength', () async {
      final scanner = GeminiVisionScannerService(
        _TestCatalogRepo(),
        GeminiConfigService(customApiKey: 'test-key'),
      );

      final parsed = await scanner.parseGeminiJsonResponse(
        jsonEncode({
          'isMedicalDocument': true,
          'documentType': 'prescription',
          'items': [
            {
              'brandName': 'Dolo 650 Tablet',
              'activeSalt': 'Paracetamol',
              'potency': '500mg',
              'medicineType': 'Tablet',
              'frequency': '101',
              'days': 7,
              'totalUnitsPrescribed': 15, // LLM erroneously echoed strip size
              'confidence': 0.98,
            },
            {
              'brandName': 'Dolo 650 Tablet',
              'activeSalt': 'Paracetamol',
              'potency': '650mg',
              'medicineType': 'Tablet',
              'frequency': 'SOS',
              'totalUnitsPrescribed': 3, // Explicit SOS count must be respected
              'confidence': 0.95,
            },
          ],
        }),
        mode: VisionScanMode.prescription,
      );

      expect(parsed.items.length, equals(2));

      final conflictItem = parsed.items[0];
      expect(conflictItem.matchedRecord.strength, equals('500mg'));
      expect(conflictItem.isCatalogVerified, isFalse);
      expect(conflictItem.isSelected, isFalse);
      expect(conflictItem.confidenceScore, lessThan(0.70));
      expect(conflictItem.verificationWarning, contains('Strength conflict'));
      expect(conflictItem.verificationWarning, contains('650mg'));
      expect(conflictItem.quantity, equals(14)); // 101 * 7 days = 14 tabs

      final sosExplicit = parsed.items[1];
      expect(sosExplicit.isCatalogVerified, isTrue);
      expect(sosExplicit.verificationWarning, isNull);
      expect(sosExplicit.quantity, equals(3)); // Explicit 3 retained
    });

    test('Packaging scanner surfaces strength conflict explicitly without false match', () async {
      final conflictScanner = GeminiVisionScannerService(
        _TestCatalogRepo(),
        GeminiConfigService(customApiKey: 'test-key'),
        customCaller: ({
          required String apiKey,
          required String modelName,
          required String prompt,
          required List<int> imageBytes,
          required String mimeType,
        }) async =>
            jsonEncode({
          'isMedicalDocument': true,
          'documentType': 'medicine_packaging',
          'items': [
            {'brandName': 'Dolo 650 Tablet', 'potency': '500mg'},
          ],
        }),
      );

      final conflictScan = await conflictScanner.scanPackagingImage(dummyPngPath);
      expect(conflictScan.bestMatch, isNull);
      expect(conflictScan.verificationWarning, contains('Strength conflict'));

      final validScanner = GeminiVisionScannerService(
        _TestCatalogRepo(),
        GeminiConfigService(customApiKey: 'test-key'),
        customCaller: ({
          required String apiKey,
          required String modelName,
          required String prompt,
          required List<int> imageBytes,
          required String mimeType,
        }) async =>
            jsonEncode({
          'isMedicalDocument': true,
          'documentType': 'medicine_packaging',
          'items': [
            {
              'brandName': 'Dolo 650 Tablet',
              'potency': '650mg',
              'expiryDate': '08/2028',
            },
          ],
        }),
      );

      final validScan = await validScanner.scanPackagingImage(dummyPngPath);
      expect(validScan.bestMatch, isNotNull);
      expect(validScan.bestMatch!.matchedRecord.id, equals(1));
      expect(validScan.detectedExpiryDate, equals('08/2028'));
      expect(validScan.verificationWarning, isNull);
    });

    testWidgets('OcrScannerScreen renders explicit conflict warning banner when present', (WidgetTester tester) async {
      const scanResult = OcrScanResult(
        rawExtractedLines: ['Dolo 650 Tablet 500mg'],
        verificationWarning:
            'Strength conflict: scanned "500mg", while catalog lists Dolo 650 Tablet (650mg). Verify before saving.',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ocrReviewStateProvider.overrideWith((ref) => _StubOcrController(scanResult)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: OcrScannerScreen(initialImagePath: dummyPngPath),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Strength conflict: scanned "500mg"'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
