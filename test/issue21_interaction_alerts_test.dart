import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/theme/app_theme.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/cabinet/presentation/screens/cabinet_screen.dart';
import 'package:medwise/features/drug_interactions/data/models/drug_interaction_rule.dart';
import 'package:medwise/features/drug_interactions/domain/services/interaction_checker_service.dart';
import 'package:medwise/features/drug_interactions/presentation/controllers/interaction_alert_controller.dart';

class _StubCabinetNotifier extends CabinetNotifier {
  final List<CabinetItem> _items;
  _StubCabinetNotifier(this._items);

  @override
  Future<List<CabinetItem>> build() async => _items;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue 21: Drug interaction matching & multi-alert display', () {
    test('Matches spelling variants and rejects substring false positives', () {
      final amoxRule = DrugInteractionRule.fromJson({
        'salt_a': 'amoxicillin',
        'salt_b': 'methotrexate',
        'severity': 'CRITICAL',
      });
      expect(amoxRule.matches('Amoxycillin + Clavulanic Acid', 'Methotrexate'), isTrue);

      final ironRule = DrugInteractionRule.fromJson({
        'salt_a': 'pantoprazole',
        'salt_b': 'iron',
        'severity': 'MILD',
      });
      expect(ironRule.matches('Pantoprazole', 'Spironolactone'), isFalse);
      expect(ironRule.matches('Pantoprazole', 'Iron + Folic Acid'), isTrue);
    });

    testWidgets('CabinetScreen renders multiple detected interactions without overflow on 360x640', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final items = [
        CabinetItem(
          id: '1',
          brandName: 'Ecosprin 75',
          activeSalt: 'Aspirin',
          strength: '75mg',
          form: 'Tablet',
          quantityRemaining: 14,
          printedExpiry: '12/2028',
          profileId: 'p1',
          createdAt: DateTime(2026),
        ),
        CabinetItem(
          id: '2',
          brandName: 'Brufen 400',
          activeSalt: 'Ibuprofen',
          strength: '400mg',
          form: 'Tablet',
          quantityRemaining: 10,
          printedExpiry: '12/2028',
          profileId: 'p1',
          createdAt: DateTime(2026),
        ),
        CabinetItem(
          id: '3',
          brandName: 'Dolo 650',
          activeSalt: 'Paracetamol',
          strength: '650mg',
          form: 'Tablet',
          quantityRemaining: 15,
          printedExpiry: '12/2028',
          profileId: 'p1',
          createdAt: DateTime(2026),
        ),
      ];

      final interactions = [
        DetectedInteraction(
          medicineA: 'Ecosprin 75',
          saltA: 'Aspirin',
          medicineB: 'Brufen 400',
          saltB: 'Ibuprofen',
          rule: DrugInteractionRule.fromJson({
            'salt_a': 'aspirin',
            'salt_b': 'ibuprofen',
            'severity': 'CRITICAL',
            'effect': 'Increased bleeding risk',
            'recommendation': 'Stagger doses',
          }),
        ),
        DetectedInteraction(
          medicineA: 'Brufen 400',
          saltA: 'Ibuprofen',
          medicineB: 'Dolo 650',
          saltB: 'Paracetamol',
          rule: DrugInteractionRule.fromJson({
            'salt_a': 'ibuprofen',
            'salt_b': 'paracetamol',
            'severity': 'MODERATE',
            'effect': 'Renal strain risk',
            'recommendation': 'Stagger by 3 hours',
          }),
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cabinetNotifierProvider.overrideWith(() => _StubCabinetNotifier(items)),
            cabinetInteractionsProvider.overrideWith((ref) async => interactions),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const CabinetScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Ecosprin 75 (Aspirin) + Brufen 400'), findsOneWidget);
      expect(find.textContaining('Brufen 400 (Ibuprofen) + Dolo 650'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
