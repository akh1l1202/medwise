import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/chemist_counter/data/models/chemist_cart_item.dart';
import 'package:medwise/features/chemist_counter/data/models/smart_buy_result.dart';

final saltEquivalenceServiceProvider = Provider<SaltEquivalenceService>((ref) {
  return const SaltEquivalenceService();
});

class SaltEquivalenceService {
  const SaltEquivalenceService();

  /// Evaluates a single prescribed item against the user's active home cabinet stock.
  SmartBuyResult evaluateItem({
    required ChemistCartItem cartItem,
    required List<CabinetItem> cabinetItems,
  }) {
    return evaluateCart(cartItems: [cartItem], cabinetItems: cabinetItems).single;
  }

  /// Evaluates every line in [cartItems] sequentially against shared unallocated
  /// home stock so no tablet is double-counted across cart lines and split packs
  /// of identical salt, known strength, and dosage form are summed.
  List<SmartBuyResult> evaluateCart({
    required List<ChemistCartItem> cartItems,
    required List<CabinetItem> cabinetItems,
  }) {
    final available = {for (final item in cabinetItems) item.id: item.quantityRemaining};
    final results = <SmartBuyResult>[];

    for (final line in cartItems) {
      final salt = _normalizeSalt(line.activeSalt);
      final strength = _normalize(line.prescribedStrength);
      final lineForm = _normalizeForm(line.dosageForm);

      final matches = cabinetItems
          .where(
            (item) =>
                !item.isExpired &&
                (available[item.id] ?? 0) > 0 &&
                _known(salt) &&
                _normalizeSalt(item.activeSalt) == salt,
          )
          .toList()
        ..sort((a, b) {
          // Consume opened packs first, then larger packs deterministically
          if (a.isOpened != b.isOpened) return a.isOpened ? -1 : 1;
          return (available[b.id] ?? 0).compareTo(available[a.id] ?? 0);
        });

      CabinetItem? first;
      CabinetItem? incompatible;
      var owned = 0.0;
      var needed = line.quantityPrescribed.clamp(0, 0x7fffffff).toDouble();

      for (final item in matches) {
        final itemStrength = _normalize(item.strength);
        final itemForm = _normalizeForm(item.form);
        final strengthOk = _known(strength) && _known(itemStrength) && strength == itemStrength;
        final formOk = lineForm.isNotEmpty && lineForm == itemForm;

        if (!strengthOk || !formOk) {
          incompatible ??= item;
          continue;
        }

        first ??= item;
        final stock = available[item.id] ?? 0.0;
        owned += stock;
        final allocated = needed.clamp(0.0, stock);
        available[item.id] = stock - allocated;
        needed -= allocated;
      }

      final mismatch = first == null && incompatible != null;
      final buyQty = needed.ceil();
      results.add(
        SmartBuyResult(
          cartItem: line,
          matchingCabinetItem: first ?? incompatible,
          quantityAlreadyOwned: mismatch ? (available[incompatible.id] ?? 0.0) : owned,
          recommendedBuyQuantity: buyQty,
          estimatedSavings: (line.quantityPrescribed - buyQty) * line.estimatedPricePerUnit,
          strengthMismatch: mismatch,
          strengthWarningMessage: mismatch
              ? 'Stock has a different strength or dosage form (${incompatible.strength} ${incompatible.form}), '
                  'or its strength is unverified against ${line.prescribedStrength} ${line.dosageForm}. Verify the prescription.'
              : null,
          storageLocation: (first ?? incompatible)?.storageLocation,
        ),
      );
    }

    return results;
  }

  bool _known(String s) =>
      !{'', 'na', 'n/a', 'unknown', 'unspecified', 'generalformulation', 'allopathicformulation'}
          .contains(s);

  String _normalize(String input) {
    return input.toLowerCase().replaceAll(RegExp(r'\s+'), '').trim();
  }

  String _normalizeSalt(String input) {
    return _normalize(input)
        .replaceAll('amoxycillin', 'amoxicillin')
        .replaceAll('acetaminophen', 'paracetamol');
  }

  String _normalizeForm(String input) {
    var clean = _normalize(input);
    if (clean.endsWith('s') && clean.length > 3) {
      clean = clean.substring(0, clean.length - 1);
    }
    return clean;
  }
}
