import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/config/gemini_config_service.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/domain/services/cabinet_duplicate_matcher.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/presentation/screens/add_medicine_screen.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';
import 'package:medwise/features/ocr_ingestion/data/models/match_candidate.dart';
import 'package:medwise/features/ocr_ingestion/data/models/ocr_scan_result.dart';
import 'package:medwise/features/ocr_ingestion/domain/services/gemini_vision_scanner_service.dart';
import 'package:medwise/features/ocr_ingestion/presentation/controllers/ocr_review_controller.dart';
import 'package:medwise/features/ocr_ingestion/presentation/screens/ocr_scanner_screen.dart';

class _RecordingCabinetRepository extends CabinetRepository {
  final List<CabinetItem> items;
  int updateCalls = 0;

  _RecordingCabinetRepository(List<CabinetItem> initial) : items = List.of(initial),super(CabinetDbHelper.instance);
  @override
  Future<List<CabinetItem>> getCabinetItems({String? profileId}) async => List.of(items);
  @override
  Future<CabinetItem?> getCabinetItemById(String id) async => items.where((i)=>i.id==id).firstOrNull;
  @override
  Future<T> transaction<T>(Future<T> Function(CabinetRepository) action) => action(this);
  @override
  Future<void> updateCabinetItem(CabinetItem item) async {
    updateCalls++;
    items[items.indexWhere((e)=>e.id==item.id)] = item;
  }
  @override
  Future<void> addCabinetItem(CabinetItem item) async => items.add(item);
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
    tempDir = await Directory.systemTemp.createTemp('medwise_issue17_test_');
    dummyPngPath = '${tempDir.path}/strip.png';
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

  final activeDolo = CabinetItem(
    id: 'cab-dolo-650',
    brandName: 'Dolo 650 Tablet',
    activeSalt: 'Paracetamol',
    strength: '650mg',
    form: 'Tablet',
    quantityRemaining: 15,
    packQuantity: 15,
    printedExpiry: '12/2028',
    storageLocation: 'Living Room Drawer',
    profileId: 'p1',
    createdAt: DateTime.now(),
  );

  final expiredMedicine = CabinetItem(
    id: 'cab-old',
    brandName: 'Crocin 650 Tablet',
    activeSalt: 'Paracetamol',
    strength: '650mg',
    form: 'Tablet',
    quantityRemaining: 10,
    packQuantity: 15,
    printedExpiry: '01/2020',
    profileId: 'p1',
    createdAt: DateTime.now(),
  );

  group('Issue 17 Unit Tests: CabinetDuplicateMatcher', () {
    test('Matches exact brand name cleanly even without dosage suffix', () {
      final match = CabinetDuplicateMatcher.findBestMatch(
        brandName: 'Dolo 650',
        activeSalt: '',
        strength: '',
        cabinetItems: [activeDolo],
      );

      expect(match, isNotNull);
      expect(match!.existingItem.id, equals(activeDolo.id));
      expect(match.reason, equals(CabinetDuplicateMatchReason.exactBrand));
    });

    test('Matches salt equivalence when strength matches and skips different strengths', () {
      final saltMatch = CabinetDuplicateMatcher.findBestMatch(
        brandName: 'Calpol 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        cabinetItems: [activeDolo],
      );
      expect(saltMatch, isNotNull);
      expect(saltMatch!.existingItem.id, equals(activeDolo.id));
      expect(saltMatch.reason, equals(CabinetDuplicateMatchReason.sameActiveSalt));

      // Strength 500mg must not merge into 650mg stock
      final diffStrength = CabinetDuplicateMatcher.findBestMatch(
        brandName: 'Dolo 500 Tablet',
        activeSalt: 'Paracetamol',
        strength: '500mg',
        cabinetItems: [activeDolo],
      );
      expect(diffStrength, isNull);
    });

    test('Ignores expired cabinet stock', () {
      final match = CabinetDuplicateMatcher.findBestMatch(
        brandName: 'Crocin 650',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        cabinetItems: [expiredMedicine],
      );
      expect(match, isNull);
    });
  });

  group('Issue 17 Widget Tests: AddMedicineScreen & OcrScannerScreen Top-Up', () {
    testWidgets('AddMedicineScreen shows Already Present banner, reveals stock on tap, and updates quantity on 360x640', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final recordingNotifier = _RecordingCabinetRepository([activeDolo]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cabinetRepositoryProvider.overrideWithValue(recordingNotifier),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const AddMedicineScreen()),
                    );
                  },
                  child: const Text('Open Add'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Add'));
      await tester.pumpAndSettle();

      // Type brand matching cabinet medicine
      final brandField = find.widgetWithText(TextFormField, 'Brand Trade Name *');
      await tester.enterText(brandField, 'Dolo 650');
      await tester.pumpAndSettle();

      // Banner appears
      final bannerFinder = find.text('Already Present in your Cabinet: Dolo 650 Tablet');
      expect(bannerFinder, findsOneWidget);

      // Tap banner -> expands to reveal existing stock breakdown & top-up controls
      await tester.ensureVisible(bannerFinder);
      await tester.tap(bannerFinder);
      await tester.pumpAndSettle();

      expect(find.text('Currently Available in Cabinet'), findsOneWidget);
      expect(find.text('15 tabs (in 1 strip) × 1 strip'), findsOneWidget);

      // Tap +15 (1 strip) quick chip -> increments add qty from 10 to 25 (or check exact new total)
      final stripChip = find.text('+15 (1 strip)');
      await tester.ensureVisible(stripChip);
      await tester.tap(stripChip);
      await tester.pumpAndSettle();

      // Update button updates existing cabinet item quantity cleanly (15 existing + 25 added = 40)
      final updateBtn = find.text('Update Existing Medicine Quantity');
      await tester.ensureVisible(updateBtn);
      await tester.tap(updateBtn);
      await tester.pumpAndSettle();

      expect(recordingNotifier.updateCalls, equals(1));
      expect(recordingNotifier.items.length, equals(1));
      expect(recordingNotifier.items.first.quantityRemaining, equals(40.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('OcrScannerScreen detects existing cabinet item on scanned match and supports top-up cleanly on 360x640', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final recordingNotifier = _RecordingCabinetRepository([activeDolo]);
      const mockRecord = MedicineRecord(
        id: 1,
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        dosageForm: 'Tablet',
        packQuantity: 15,
      );
      const mockResult = OcrScanResult(
        detectedPackQuantity: 15,
        bestMatch: MatchCandidate(
          rawText: 'Dolo 650',
          matchedRecord: mockRecord,
          confidenceScore: 0.95,
        ),
        allCandidates: [
          MatchCandidate(rawText: 'Dolo 650', matchedRecord: mockRecord, confidenceScore: 0.95),
          MatchCandidate(
            rawText: 'Crocin 650',
            matchedRecord: MedicineRecord(
              id: 2,
              brandName: 'Crocin 650 Tablet',
              activeSalt: 'Paracetamol',
              strength: '650mg',
              dosageForm: 'Tablet',
              packQuantity: 15,
            ),
            confidenceScore: 0.85,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cabinetRepositoryProvider.overrideWithValue(recordingNotifier),
            ocrReviewStateProvider.overrideWith((ref) => _MockOcrReviewController(mockResult)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: OcrScannerScreen(initialImagePath: dummyPngPath),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Apply candidate chip to populate review fields
      final chip = find.text('Dolo 650 Tablet (95%)');
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();

      final bannerFinder = find.text('Already Present in your Cabinet: Dolo 650 Tablet');
      expect(bannerFinder, findsOneWidget);

      await tester.ensureVisible(bannerFinder);
      await tester.tap(bannerFinder);
      await tester.pumpAndSettle();

      expect(find.text('Currently Available in Cabinet'), findsOneWidget);
      expect(find.text('15 tabs (in 1 strip) × 1 strip'), findsWidgets);

      final updateBtn = find.text('Update Existing Medicine Quantity');
      await tester.ensureVisible(updateBtn);
      await tester.tap(updateBtn);
      await tester.pumpAndSettle();

      expect(recordingNotifier.updateCalls, equals(1));
      expect(recordingNotifier.items.first.quantityRemaining, equals(30.0)); // 15 + 15
      expect(tester.takeException(), isNull);
    });
  });
}
