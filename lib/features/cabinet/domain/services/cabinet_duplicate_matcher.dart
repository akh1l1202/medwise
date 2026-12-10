import 'package:string_similarity/string_similarity.dart';
import '../../data/models/cabinet_item.dart';

enum CabinetDuplicateMatchReason {
  exactBrand,
  sameActiveSalt,
  similarBrand,
}

class CabinetDuplicateMatch {
  final CabinetItem existingItem;
  final CabinetDuplicateMatchReason reason;
  final int score;

  const CabinetDuplicateMatch({
    required this.existingItem,
    required this.reason,
    required this.score,
  });

  String get reasonLabel {
    switch (reason) {
      case CabinetDuplicateMatchReason.exactBrand:
        return 'Already tracked in your cabinet';
      case CabinetDuplicateMatchReason.sameActiveSalt:
        return 'Same active salt & strength (${existingItem.activeSalt} ${existingItem.strength})';
      case CabinetDuplicateMatchReason.similarBrand:
        return 'Similar medicine in your cabinet';
    }
  }
}

class CabinetDuplicateMatcher {
  const CabinetDuplicateMatcher._();

  static final RegExp _dosageWordRegex = RegExp(
    r'\b(tablet|tablets|tab|tabs|capsule|capsules|cap|caps|syrup|suspension|solution|drop|drops|ointment|cream|gel|spray|inhaler|strip|bottle)\b',
    caseSensitive: false,
  );

  static CabinetDuplicateMatch? findBestMatch({
    required String brandName,
    required String activeSalt,
    required String strength,
    String? form,
    required List<CabinetItem> cabinetItems,
  }) {
    final cleanBrand = brandName.trim();
    final cleanSalt = activeSalt.trim();
    if (cleanBrand.length < 3 && cleanSalt.length < 3) {
      return null;
    }

    final inputBrandBase = _normalizeBrandBase(cleanBrand);
    final inputSaltNorm = _normalizeCompact(cleanSalt);
    final inputStrengthNorm = _normalizeCompact(strength);
    final inputBrandNumbers = _extractNumbers(cleanBrand);

    CabinetDuplicateMatch? bestMatch;

    for (final item in cabinetItems) {
      if (item.isExpired) continue;
      if (form != null && _normalizeForm(item.form) != _normalizeForm(form)) {
        continue;
      }
      if (cleanSalt.isNotEmpty &&
          item.activeSalt.isNotEmpty &&
          _normalizeSalt(cleanSalt) != _normalizeSalt(item.activeSalt)) {
        continue;
      }

      final itemStrengthNorm = _normalizeCompact(item.strength);
      final strengthCompatible = inputStrengthNorm.isEmpty ||
          itemStrengthNorm.isEmpty ||
          inputStrengthNorm == itemStrengthNorm;
      if (!strengthCompatible) continue;

      final itemBrandBase = _normalizeBrandBase(item.brandName);
      final itemSaltNorm = _normalizeCompact(item.activeSalt);
      final itemBrandNumbers = _extractNumbers(item.brandName);
      final hasConflictingNumbers = inputBrandNumbers.isNotEmpty &&
          itemBrandNumbers.isNotEmpty &&
          !_sameNumberLists(inputBrandNumbers, itemBrandNumbers);

      int score = 0;
      CabinetDuplicateMatchReason? reason;

      if (inputBrandBase.isNotEmpty && inputBrandBase == itemBrandBase && !hasConflictingNumbers) {
        score = 100;
        reason = CabinetDuplicateMatchReason.exactBrand;
      } else if (inputBrandBase.length >= 4 &&
          itemBrandBase.isNotEmpty &&
          !hasConflictingNumbers &&
          (itemBrandBase.startsWith(inputBrandBase) || inputBrandBase.startsWith(itemBrandBase))) {
        score = 90;
        reason = CabinetDuplicateMatchReason.similarBrand;
      } else if (inputSaltNorm.length >= 3 && itemSaltNorm == inputSaltNorm) {
        score = 80;
        reason = CabinetDuplicateMatchReason.sameActiveSalt;
      } else if (inputBrandBase.length >= 4 &&
          itemBrandBase.length >= 4 &&
          !hasConflictingNumbers &&
          inputBrandBase.similarityTo(itemBrandBase) >= 0.80) {
        score = 70;
        reason = CabinetDuplicateMatchReason.similarBrand;
      }

      if (score == 0 || reason == null) continue;

      if (bestMatch == null ||
          score > bestMatch.score ||
          (score == bestMatch.score &&
              item.quantityRemaining > bestMatch.existingItem.quantityRemaining)) {
        bestMatch = CabinetDuplicateMatch(
          existingItem: item,
          reason: reason,
          score: score,
        );
      }
    }

    return bestMatch;
  }

  static String _normalizeCompact(String input) {
    return input.toLowerCase().replaceAll(RegExp(r'\s+'), '').trim();
  }

  static String _normalizeSalt(String input) {
    return _normalizeCompact(input)
        .replaceAll('amoxycillin', 'amoxicillin')
        .replaceAll('acetaminophen', 'paracetamol');
  }

  static String _normalizeForm(String input) {
    var clean = _normalizeCompact(input);
    if (clean.endsWith('s') && clean.length > 3) {
      clean = clean.substring(0, clean.length - 1);
    }
    return clean;
  }

  static String _normalizeBrandBase(String input) {
    final strippedWords = input.toLowerCase().replaceAll(_dosageWordRegex, ' ');
    return strippedWords.replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  static List<String> _extractNumbers(String input) {
    return RegExp(r'\d+').allMatches(input).map((m) => m.group(0)!).toList();
  }

  static bool _sameNumberLists(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
