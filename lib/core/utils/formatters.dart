import 'package:intl/intl.dart';

class Formatters {
  Formatters._();

  static final NumberFormat _rupeeFormat = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 0,
  );

  static String formatRupees(double amount) {
    return _rupeeFormat.format(amount);
  }

  static String formatExpiryDate(DateTime date) {
    final formatter = DateFormat('MM/yyyy');
    return formatter.format(date);
  }

  static String normalizeOptionalExpiry(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty ||
        clean.toLowerCase() == 'unspecified' ||
        clean.toLowerCase() == 'unmarked') {
      return 'Unspecified';
    }
    return clean;
  }

  static String displayExpiryLabel(String printedExpiry) {
    final clean = printedExpiry.trim();
    if (clean.isEmpty || clean.toLowerCase() == 'unspecified') {
      return 'Unmarked';
    }
    return clean;
  }

  static bool isOralSolidForm(String dosageForm) {
    final lower = dosageForm.toLowerCase();
    return !(lower.contains('syrup') ||
        lower.contains('suspension') ||
        lower.contains('liquid') ||
        lower.contains('drop') ||
        lower.contains('ointment') ||
        lower.contains('cream') ||
        lower.contains('gel') ||
        lower.contains('spray') ||
        lower.contains('inhaler') ||
        lower.contains('inj') ||
        lower.contains('vial'));
  }

  /// Formats quantity with explicit strip breakdown for oral tablets/capsules
  /// (e.g. "15 tabs (in 1 strip) × 2 strips") and form-accurate units for liquids/topicals.
  static String formatStripBreakdown({
    required double totalQuantity,
    required int packQuantity,
    required String dosageForm,
  }) {
    final lower = dosageForm.toLowerCase();
    final qtyText = totalQuantity.toStringAsFixed(
      totalQuantity.truncateToDouble() == totalQuantity ? 0 : 1,
    );

    if (lower.contains('syrup') ||
        lower.contains('suspension') ||
        lower.contains('liquid') ||
        lower.contains('drop')) {
      return '$qtyText ${totalQuantity == 1 ? 'bottle' : 'bottles'}';
    }
    if (lower.contains('ointment') || lower.contains('cream') || lower.contains('gel')) {
      return '$qtyText ${totalQuantity == 1 ? 'tube' : 'tubes'}';
    }
    if (lower.contains('spray') || lower.contains('inhaler')) {
      return '$qtyText ${totalQuantity == 1 ? 'unit' : 'units'}';
    }
    if (lower.contains('inj') || lower.contains('vial')) {
      return '$qtyText ${totalQuantity == 1 ? 'vial' : 'vials'}';
    }

    final shortUnit = lower.contains('cap') ? 'caps' : 'tabs';
    final safePack = packQuantity > 0 ? packQuantity : 10;

    if (safePack <= 1 || totalQuantity <= 0) {
      return '$qtyText $shortUnit';
    }

    final stripsExact = totalQuantity / safePack;
    if ((stripsExact - stripsExact.roundToDouble()).abs() < 0.001) {
      final strips = stripsExact.round();
      final stripWord = strips == 1 ? 'strip' : 'strips';
      return '$safePack $shortUnit (in 1 strip) × $strips $stripWord';
    }

    final fullStrips = totalQuantity ~/ safePack;
    if (fullStrips > 0) {
      final rem = totalQuantity - (fullStrips * safePack);
      final remText = rem.toStringAsFixed(rem.truncateToDouble() == rem ? 0 : 1);
      final stripWord = fullStrips == 1 ? 'strip' : 'strips';
      return '$safePack $shortUnit (in 1 strip) × $fullStrips $stripWord + $remText $shortUnit';
    }

    return '$qtyText $shortUnit ($safePack $shortUnit in 1 strip)';
  }
}
