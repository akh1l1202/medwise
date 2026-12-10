import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/chemist_counter/data/models/chemist_cart_item.dart';
import 'package:medwise/features/chemist_counter/domain/services/salt_equivalence_service.dart';

void main() {
  const service = SaltEquivalenceService();

  CabinetItem makePack({
    String id = 'p1',
    String salt = 'Paracetamol',
    String strength = '650mg',
    String form = 'Tablet',
    double qty = 10,
    String expiry = '12/2099',
  }) {
    return CabinetItem(
      id: id,
      brandName: 'Pack $id',
      activeSalt: salt,
      strength: strength,
      form: form,
      quantityRemaining: qty,
      printedExpiry: expiry,
      profileId: 'p1',
      createdAt: DateTime(2026),
    );
  }

  group('Issue 22: Smart Buy allocation & equivalence guards', () {
    test('Does not double-count home stock across duplicate or same-salt cart lines', () {
      const line1 = ChemistCartItem(
        id: 'c1',
        brandName: 'Dolo 650',
        activeSalt: 'Paracetamol',
        prescribedStrength: '650mg',
        quantityPrescribed: 10,
      );
      const line2 = ChemistCartItem(
        id: 'c2',
        brandName: 'Crocin 650',
        activeSalt: 'Paracetamol',
        prescribedStrength: '650mg',
        quantityPrescribed: 10,
      );

      final res = service.evaluateCart(
        cartItems: const [line1, line2],
        cabinetItems: [makePack(qty: 10)],
      );

      expect(res[0].recommendedBuyQuantity, equals(0));
      expect(res[1].recommendedBuyQuantity, equals(10));
    });

    test('Aggregates multiple compatible home packs (6 + 4 = 10)', () {
      const line = ChemistCartItem(
        id: 'c1',
        brandName: 'Dolo 650',
        activeSalt: 'Paracetamol',
        prescribedStrength: '650mg',
        quantityPrescribed: 10,
      );

      final res = service.evaluateItem(
        cartItem: line,
        cabinetItems: [
          makePack(id: 'a', qty: 6),
          makePack(id: 'b', qty: 4),
        ],
      );

      expect(res.quantityAlreadyOwned, equals(10.0));
      expect(res.recommendedBuyQuantity, equals(0));
    });

    test('Blocks cross-form coverage and blank/unknown strength packs', () {
      const line = ChemistCartItem(
        id: 'c1',
        brandName: 'Pan 40 Tablet',
        activeSalt: 'Pantoprazole',
        prescribedStrength: '40mg',
        dosageForm: 'Tablet',
        quantityPrescribed: 10,
      );

      for (final invalid in [
        makePack(id: 'inj', salt: 'Pantoprazole', strength: '40mg', form: 'Injection'),
        makePack(id: 'blank', salt: 'Pantoprazole', strength: '', form: 'Tablet'),
        makePack(id: 'na', salt: 'Pantoprazole', strength: 'NA', form: 'Tablet'),
      ]) {
        final eval = service.evaluateItem(cartItem: line, cabinetItems: [invalid]);
        expect(eval.recommendedBuyQuantity, equals(10));
        expect(eval.strengthMismatch, isTrue);
      }
    });

    test('Matches spelling variants like Amoxycillin and Amoxicillin when strength & form match', () {
      const line = ChemistCartItem(
        id: 'c1',
        brandName: 'Mox 500',
        activeSalt: 'Amoxicillin',
        prescribedStrength: '500mg',
        dosageForm: 'Capsule',
        quantityPrescribed: 10,
      );

      final eval = service.evaluateItem(
        cartItem: line,
        cabinetItems: [
          makePack(
            id: 'amox',
            salt: 'Amoxycillin',
            strength: '500mg',
            form: 'Capsule',
            qty: 6,
          ),
        ],
      );

      expect(eval.strengthMismatch, isFalse);
      expect(eval.recommendedBuyQuantity, equals(4));
    });
  });
}
