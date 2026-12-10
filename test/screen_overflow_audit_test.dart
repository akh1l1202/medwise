import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/cabinet/presentation/screens/add_medicine_screen.dart';
import 'package:medwise/features/cabinet/presentation/screens/cabinet_screen.dart';
import 'package:medwise/features/drug_interactions/data/models/drug_interaction_rule.dart';
import 'package:medwise/features/drug_interactions/domain/services/interaction_checker_service.dart';
import 'package:medwise/features/drug_interactions/presentation/controllers/interaction_alert_controller.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';
import 'package:medwise/features/ocr_ingestion/data/models/match_candidate.dart';
import 'package:medwise/features/ocr_ingestion/data/models/ocr_scan_result.dart';
import 'package:medwise/features/ocr_ingestion/domain/services/gemini_vision_scanner_service.dart';
import 'package:medwise/features/ocr_ingestion/presentation/controllers/ocr_review_controller.dart';
import 'package:medwise/features/ocr_ingestion/presentation/screens/ocr_scanner_screen.dart';
import 'package:medwise/core/config/gemini_config_service.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';

class _MockCabinetNotifier extends CabinetNotifier {
  final List<CabinetItem> _items;
  _MockCabinetNotifier(this._items);

  @override
  Future<List<CabinetItem>> build() async => _items;
}

class _MockOcrReviewController extends OcrReviewController {
  _MockOcrReviewController(OcrScanResult initialResult)
      : super(
          GeminiVisionScannerService(
            MedicineCatalogRepository(BundledDbHelper.instance),
            GeminiConfigService(customApiKey: 'test'),
          ),
        ) {
    state = AsyncValue.data(initialResult);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String dummyPngPath;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('medwise_overflow_test_');
    dummyPngPath = '${tempDir.path}/crop.png';
    // 1x1 valid transparent PNG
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

  testWidgets('CabinetScreen Overview displays full metric labels without truncation or overflow on 360x640', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final sampleItems = [
      CabinetItem(
        id: '1',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 10,
        printedExpiry: '12/2027',
        profileId: 'p1',
        createdAt: DateTime.now(),
      ),
      CabinetItem(
        id: '2',
        brandName: 'Brufen 400 Tablet',
        activeSalt: 'Ibuprofen',
        strength: '400mg',
        form: 'Tablet',
        quantityRemaining: 1,
        printedExpiry: '01/2020',
        profileId: 'p1',
        createdAt: DateTime.now(),
      ),
    ];

    const sampleInteraction = DetectedInteraction(
      medicineA: 'Dolo 650 Tablet',
      saltA: 'Paracetamol',
      medicineB: 'Brufen 400 Tablet',
      saltB: 'Ibuprofen',
      rule: DrugInteractionRule(
        saltA: 'paracetamol',
        saltB: 'ibuprofen',
        severity: InteractionSeverity.moderate,
        effect: 'Combined renal & gastric strain if used long term.',
        recommendation: 'Monitor and stagger doses.',
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          cabinetNotifierProvider.overrideWith(() => _MockCabinetNotifier(sampleItems)),
          cabinetInteractionsProvider.overrideWith((ref) async => [sampleInteraction]),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const CabinetScreen(),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Cabinet Overview'), findsOneWidget);
    expect(find.text('Total Items'), findsOneWidget);
    expect(find.text('Low Stock'), findsAtLeastNWidgets(1));
    expect(find.text('Expired / Alert'), findsOneWidget);

    // Ensure none of the 3 overview metric titles suffer ellipsis clipping (didExceedMaxLines == false)
    for (final label in ['Total Items', 'Low Stock', 'Expired / Alert']) {
      final textFinder = find.text(label).first;
      final RenderParagraph rp = tester.renderObject<RenderParagraph>(textFinder);
      expect(rp.didExceedMaxLines, isFalse,
          reason: '"$label" must display completely without clipping');
    }
  });

  testWidgets('AddMedicineScreen renders without 16px right overflow on compact screen including long forms', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const AddMedicineScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Select longest form option ('Ophthalmic Drop') which previously caused a 16px right overflow
    final dropdownFinder = find.byType(DropdownButtonFormField<String>);
    expect(dropdownFinder, findsOneWidget);
    await tester.ensureVisible(dropdownFinder);
    await tester.tap(dropdownFinder);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ophthalmic Drop').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Ophthalmic Drop'), findsOneWidget);
  });

  testWidgets('OcrScannerScreen prompt renders without pixel overflow on 360x640', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: OcrScannerScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('OcrScannerScreen review form renders without pixel overflow on 360x640', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    const mockRecord = MedicineRecord(
      id: 1,
      brandName: 'Dolo 650 Tablet',
      activeSalt: 'Paracetamol',
      strength: '650mg',
      dosageForm: 'Tablet',
      packQuantity: 15,
    );
    const mockResult = OcrScanResult(
      detectedExpiryDate: '08/2027',
      detectedBatchNumber: 'B9912A',
      detectedPackQuantity: 15,
      bestMatch: MatchCandidate(
        rawText: 'Dolo 650',
        matchedRecord: mockRecord,
        confidenceScore: 0.65,
      ),
      allCandidates: [
        MatchCandidate(rawText: 'Dolo 650', matchedRecord: mockRecord, confidenceScore: 0.65),
        MatchCandidate(
          rawText: 'Dolo 500',
          matchedRecord: MedicineRecord(
            id: 2,
            brandName: 'Dolo 500 Tablet',
            activeSalt: 'Paracetamol',
            strength: '500mg',
            dosageForm: 'Tablet',
            packQuantity: 15,
          ),
          confidenceScore: 0.60,
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ocrReviewStateProvider.overrideWith((ref) => _MockOcrReviewController(mockResult)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: OcrScannerScreen(initialImagePath: dummyPngPath),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
