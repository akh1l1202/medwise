import 'package:flutter/material.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/utils/formatters.dart';
import '../../data/models/cabinet_item.dart';
import '../../domain/services/cabinet_duplicate_matcher.dart';

class ExistingCabinetMatchCard extends StatefulWidget {
  final CabinetDuplicateMatch match;
  final int defaultAdditionalQuantity;
  final String? enteredExpiryRaw;
  final Future<void> Function(
    CabinetItem existingItem,
    double additionalQuantity,
    String? enteredExpiryRaw,
  ) onTopUpExisting;

  const ExistingCabinetMatchCard({
    super.key,
    required this.match,
    required this.defaultAdditionalQuantity,
    this.enteredExpiryRaw,
    required this.onTopUpExisting,
  });

  @override
  State<ExistingCabinetMatchCard> createState() => _ExistingCabinetMatchCardState();
}

class _ExistingCabinetMatchCardState extends State<ExistingCabinetMatchCard> {
  bool _isExpanded = false;
  bool _isUpdating = false;
  late TextEditingController _addQtyController;

  @override
  void initState() {
    super.initState();
    _addQtyController = TextEditingController(
      text: _initialAddQuantity().toString(),
    );
  }

  @override
  void didUpdateWidget(covariant ExistingCabinetMatchCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.match.existingItem.id != widget.match.existingItem.id) {
      _isExpanded = false;
      _isUpdating = false;
      _addQtyController.text = _initialAddQuantity().toString();
    } else if (!_isExpanded &&
        oldWidget.defaultAdditionalQuantity != widget.defaultAdditionalQuantity) {
      _addQtyController.text = _initialAddQuantity().toString();
    }
  }

  @override
  void dispose() {
    _addQtyController.dispose();
    super.dispose();
  }

  int _initialAddQuantity() {
    if (widget.defaultAdditionalQuantity > 0) {
      return widget.defaultAdditionalQuantity;
    }
    return widget.match.existingItem.packQuantity > 0
        ? widget.match.existingItem.packQuantity
        : 10;
  }

  double get _parsedAddQty {
    final parsed = double.tryParse(_addQtyController.text.trim()) ?? 0.0;
    return parsed > 0 ? parsed : 0.0;
  }

  void _stepQuantity(int delta) {
    final current = double.tryParse(_addQtyController.text.trim()) ?? 0.0;
    final next = (current + delta).clamp(1.0, 9999.0);
    setState(() {
      _addQtyController.text =
          next.truncateToDouble() == next ? next.toInt().toString() : next.toStringAsFixed(1);
    });
  }

  Future<void> _submitTopUp() async {
    final addQty = _parsedAddQty;
    if (addQty <= 0 || _isUpdating) return;

    setState(() => _isUpdating = true);
    try {
      await widget.onTopUpExisting(
        widget.match.existingItem,
        addQty,
        widget.enteredExpiryRaw,
      );
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not save this stock update.')));
    } finally {
      if (mounted) {
        setState(() => _isUpdating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.match.existingItem;
    final currentBreakdown = Formatters.formatStripBreakdown(
      totalQuantity: item.quantityRemaining,
      packQuantity: item.packQuantity,
      dosageForm: item.form,
    );
    final newTotal = item.quantityRemaining + _parsedAddQty;
    final newBreakdown = Formatters.formatStripBreakdown(
      totalQuantity: newTotal,
      packQuantity: item.packQuantity,
      dosageForm: item.form,
    );
    final isOralSolid = Formatters.isOralSolidForm(item.form);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: AppColors.warningSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.warningBorder, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => _isExpanded = !_isExpanded),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.warningBorder),
                    ),
                    child: const Icon(
                      Icons.inventory_2_outlined,
                      color: AppColors.warning,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Already Present in your Cabinet: ${item.brandName}',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${widget.match.reasonLabel} • Tap to view stock or add more',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    _isExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                    color: AppColors.warning,
                  ),
                ],
              ),
            ),
          ),
          if (_isExpanded) ...[
            const Divider(height: 1, color: AppColors.warningBorder),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(bottom: Radius.circular(13)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.primarySurface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.primarySurfaceBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Currently Available in Cabinet',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primaryDark,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          currentBreakdown,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.bold,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            Text(
                              item.storageLocation,
                              style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                            ),
                            Text(
                              'Exp: ${Formatters.displayExpiryLabel(item.printedExpiry)}',
                              style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Buy / Add More Units to Existing Stock:',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      IconButton.outlined(
                        onPressed: () => _stepQuantity(-1),
                        icon: const Icon(Icons.remove, size: 18),
                        tooltip: 'Decrease',
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _addQtyController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          textAlign: TextAlign.center,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Add Qty',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.outlined(
                        onPressed: () => _stepQuantity(1),
                        icon: const Icon(Icons.add, size: 18),
                        tooltip: 'Increase',
                      ),
                    ],
                  ),
                  if (isOralSolid && item.packQuantity > 1) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        ActionChip(
                          label: Text('+${item.packQuantity} (1 strip)'),
                          backgroundColor: AppColors.surfaceVariant,
                          onPressed: () => _stepQuantity(item.packQuantity),
                        ),
                      ],
                    ),
                  ],
                  if (_parsedAddQty > 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      'New Total: $newBreakdown',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.safe,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.add_circle_outline, size: 18),
                      label: Text(_isUpdating ? 'Updating...' : 'Update Existing Medicine Quantity'),
                      onPressed: _parsedAddQty > 0 && !_isUpdating ? _submitTopUp : null,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
