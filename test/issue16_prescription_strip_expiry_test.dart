import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/config/gemini_config_service.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/core/utils/formatters.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/domain/services/expiry_calculator_service.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/cabinet/presentation/screens/add_medicine_screen.dart';
import 'package:medwise/features/cabinet/presentation/widgets/medicine_card.dart';
import 'package:medwise/features/chemist_counter/data/models/chemist_cart_item.dart';
import 'package:medwise/features/chemist_counter/presentation/controllers/chemist_counter_controller.dart';
import 'package:medwise/features/chemist_counter/presentation/screens/chemist_counter_screen.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';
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

class _RecordingCabinetNotifier extends CabinetNotifier {
  final List<CabinetItem> items = [];

  @override
  Future<List<CabinetItem>> build() async => List.of(items);

  @override
  Future<void> addItems(List<CabinetItem> batch) async { items.addAll(batch); state=AsyncValue.data(List.of(items)); }

  @override
  Future<void> addItem(CabinetItem item) async {
    items.add(item);
    state = AsyncValue.data(List.of(items));
  }

  @override
  Future<void> updateItem(CabinetItem item) async {
    final idx = items.indexWhere((e) => e.id == item.id);
    if (idx != -1) {
      items[idx] = item;
    } else {
      items.add(item);
    }
    state = AsyncValue.data(List.of(items));
  }
}

class _SeededCartNotifier extends ChemistCartNotifier {
  _SeededCartNotifier(List<ChemistCartItem> initial) {
    state = List.of(initial);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue 16 Unit Tests: Strip Breakdown & Optional Expiry', () {
    test('Formatters.formatStripBreakdown formats oral strip multiples and liquids cleanly', () {
      expect(
        Formatters.formatStripBreakdown(
          totalQuantity: 30,
          packQuantity: 15,
          dosageForm: 'Tablet',
        ),
        equals('15 tabs (in 1 strip) × 2 strips'),
      );
      expect(
        Formatters.formatStripBreakdown(
          totalQuantity: 15,
          packQuantity: 15,
          dosageForm: 'Tablet',
        ),
        equals('15 tabs (in 1 strip) × 1 strip'),
      );
      expect(
        Formatters.formatStripBreakdown(
          totalQuantity: 1,
          packQuantity: 100,
          dosageForm: 'Syrup',
        ),
        equals('1 bottle'),
      );
    });

    test('Optional expiry helpers normalize blanks to Unspecified and display Unmarked', () {
      expect(Formatters.normalizeOptionalExpiry(''), equals('Unspecified'));
      expect(Formatters.normalizeOptionalExpiry('   '), equals('Unspecified'));
      expect(Formatters.normalizeOptionalExpiry('unmarked'), equals('Unspecified'));
      expect(Formatters.normalizeOptionalExpiry('Unspecified'), equals('Unspecified'));
      expect(Formatters.normalizeOptionalExpiry('08/2028'), equals('08/2028'));

      expect(Formatters.displayExpiryLabel(''), equals('Unmarked'));
      expect(Formatters.displayExpiryLabel('Unspecified'), equals('Unmarked'));
      expect(Formatters.displayExpiryLabel('08/2028'), equals('08/2028'));

      final unmarkedItem = CabinetItem(
        id: 'u1',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 15,
        packQuantity: 15,
        printedExpiry: 'Unspecified',
        profileId: 'p1',
        createdAt: DateTime.now(),
      );
      expect(ExpiryCalculatorService().getExpiryBadgeLabel(unmarkedItem), equals('Exp: Unmarked'));
    });

    test('GeminiVisionScannerService defaults SOS / PRN oral medicines to 1 full strip', () async {
      final service = GeminiVisionScannerService(
        _MockCatalogRepository(),
        GeminiConfigService(customApiKey: 'test-key'),
      );

      final rawJson = jsonEncode({
        'isMedicalDocument': true,
        'documentType': 'medical_prescription',
        'items': [
          {
            'brandName': 'Dolo 650',
            'activeSalt': 'Paracetamol',
            'potency': '650mg',
            'medicineType': 'Tablet',
            'frequency': 'SOS',
            'days': 0,
            'totalUnitsPrescribed': null,
            'confidence': 0.94,
          },
          {
            'brandName': 'Ascoril LS Syrup',
            'activeSalt': 'Ambroxol + Levosalbutamol + Guaifenesin',
            'potency': '30mg + 1mg + 50mg/5ml',
            'medicineType': 'Syrup',
            'frequency': 'PRN as needed',
            'days': 0,
            'totalUnitsPrescribed': 1,
            'confidence': 0.90,
          },
        ],
      });

      final parsed = await service.parseGeminiJsonResponse(
        rawJson,
        mode: VisionScanMode.prescription,
      );

      expect(parsed.items.length, equals(2));
      expect(parsed.items[0].matchedRecord.brandName, equals('Dolo 650 Tablet'));
      expect(parsed.items[0].quantity, equals(15)); // 1 full strip, not 1 tab
      expect(parsed.items[1].matchedRecord.dosageForm, equals('Syrup'));
      expect(parsed.items[1].quantity, equals(1)); // Syrups stay 1 bottle
    });
  });

  group('Issue 16 Widget Tests: Prescription Import & Cabinet Cards', () {
    testWidgets('ChemistCounterScreen shows strip breakdown and saves Unspecified when skipped', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final recordingCabinet = _RecordingCabinetNotifier();
      const cartItem = ChemistCartItem(
        id: 'rx-1',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        prescribedStrength: '650mg',
        dosageForm: 'Tablet',
        quantityPrescribed: 30,
        packQuantity: 15,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cabinetNotifierProvider.overrideWith(() => recordingCabinet),
            chemistCartProvider.overrideWith((ref) => _SeededCartNotifier([cartItem])),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const ChemistCounterScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Strip breakdown visible in cart item
      expect(find.text('15 tabs (in 1 strip) × 2 strips'), findsOneWidget);

      // Tap Add Purchased to Cabinet -> opens optional expiry prompt
      await tester.tap(find.text('Add Purchased to Cabinet'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Skip (Unmarked)'), findsOneWidget);
      expect(find.text('15 tabs (in 1 strip) × 2 strips'), findsWidgets);

      // Skipping expiry must store 'Unspecified' instead of any hardcoded fake date
      await tester.tap(find.text('Skip (Unmarked)'));
      await tester.pumpAndSettle();

      expect(recordingCabinet.items.length, equals(1));
      expect(recordingCabinet.items.first.printedExpiry, equals('Unspecified'));
      expect(recordingCabinet.items.first.quantityRemaining, equals(30.0));
      expect(recordingCabinet.items.first.packQuantity, equals(15));
      expect(tester.takeException(), isNull);
    });

    testWidgets('ChemistCounterScreen saves user-entered expiry from optional dialog', (WidgetTester tester) async {
      final recordingCabinet = _RecordingCabinetNotifier();
      const cartItem = ChemistCartItem(
        id: 'rx-2',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        prescribedStrength: '650mg',
        dosageForm: 'Tablet',
        quantityPrescribed: 15,
        packQuantity: 15,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cabinetNotifierProvider.overrideWith(() => recordingCabinet),
            chemistCartProvider.overrideWith((ref) => _SeededCartNotifier([cartItem])),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const ChemistCounterScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add Purchased to Cabinet'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
        '10/2028',
      );
      await tester.tap(find.text('Add to Cabinet'));
      await tester.pumpAndSettle();

      expect(recordingCabinet.items.length, equals(1));
      expect(recordingCabinet.items.first.printedExpiry, equals('10/2028'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('AddMedicineScreen defaults expiry to unmarked and renders strip breakdown cleanly', (WidgetTester tester) async {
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

      expect(find.text('Expiry (Optional)'), findsOneWidget);
      expect(find.text('12/2026'), findsNothing);
      expect(find.text('10 tabs (in 1 strip) × 1 strip'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('MedicineCard displays Unmarked expiry and strip breakdown cleanly at 360px', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final item = CabinetItem(
        id: 'card-1',
        brandName: 'Dolo 650 Tablet',
        activeSalt: 'Paracetamol',
        strength: '650mg',
        form: 'Tablet',
        quantityRemaining: 30,
        packQuantity: 15,
        printedExpiry: 'Unspecified',
        profileId: 'p1',
        createdAt: DateTime.now(),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: MedicineCard(
                item: item,
                onTap: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('15 tabs (in 1 strip) × 2 strips'), findsOneWidget);
      expect(find.text('Exp: Unmarked'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
