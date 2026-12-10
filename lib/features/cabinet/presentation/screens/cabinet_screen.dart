import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_constants.dart';
import '../../data/models/cabinet_item.dart';
import '../controllers/cabinet_controller.dart';
import '../widgets/medicine_card.dart';
import '../widgets/medicine_detail_sheet.dart';
import 'add_medicine_screen.dart';
import '../../../drug_interactions/data/models/drug_interaction_rule.dart';
import '../../../drug_interactions/presentation/controllers/interaction_alert_controller.dart';

class CabinetScreen extends ConsumerStatefulWidget {
  const CabinetScreen({super.key});

  @override
  ConsumerState<CabinetScreen> createState() => _CabinetScreenState();
}

class _CabinetScreenState extends ConsumerState<CabinetScreen> {
  String _selectedCategory = 'All';

  final List<String> _categories = [
    'All',
    'Tablets',
    'Syrups & Drops',
    'Low Stock',
  ];

  List<CabinetItem> _filterItems(List<CabinetItem> items) {
    switch (_selectedCategory) {
      case 'Tablets':
        return items.where((i) => i.form.toLowerCase().contains('tab') || i.form.toLowerCase().contains('cap')).toList();
      case 'Syrups & Drops':
        return items.where((i) => i.isLiquidOrDrop).toList();
      case 'Low Stock':
        return items.where((i) => i.isLowStock).toList();
      case 'All':
      default:
        return items;
    }
  }

  Future<void> _deleteMedicine(String id) async {
    try {
      await ref.read(cabinetNotifierProvider.notifier).deleteItem(id);
    } catch (_) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Could not finish removing the medicine and its reminders. Check the cabinet.')));
    }
  }

  void _showDetailSheet(CabinetItem item) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return MedicineDetailSheet(
          item: item,
          onUpdate: (updated) {
            ref.read(cabinetNotifierProvider.notifier).updateItem(updated);
          },
          onDelete: () {
            _deleteMedicine(item.id);
          },
          onMarkOpenedToday: () {
            ref.read(cabinetNotifierProvider.notifier).markOpenedToday(item.id);
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cabinetAsync = ref.watch(cabinetNotifierProvider);
    final interactionsAsync = ref.watch(cabinetInteractionsProvider);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                gradient: AppColors.primaryGradient,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.25),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: const Icon(Icons.medication_rounded, color: Colors.white, size: 22),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  AppConstants.appName,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.4,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: AppColors.safe,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      '100% Offline Safe',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.safe,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
      body: cabinetAsync.when(
        data: (items) {
          if (items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 100,
                      height: 100,
                      decoration: const BoxDecoration(
                        color: AppColors.primarySurface,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.inventory_2_outlined, size: 48, color: AppColors.primary),
                    ),
                    const SizedBox(height: 24),
                    const Text(
                      'Your Home Cabinet is Empty',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Digitize your home medicine drawer to prevent duplicate chemist purchases.',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Add Your First Medicine'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (context) => const AddMedicineScreen()),
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          }

          final filteredItems = _filterItems(items);
          final expiredCount = items.where((i) => i.isExpired).length;
          final lowStockCount = items.where((i) => i.isLowStock).length;

          return RefreshIndicator(
            onRefresh: () => ref.read(cabinetNotifierProvider.notifier).refresh(),
            child: ListView(
              padding: const EdgeInsets.only(bottom: 80),
              children: [
                // Urgency Alerts Banner
                if (expiredCount > 0)
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.dangerSurface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.dangerBorder),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.warning_amber_rounded, color: AppColors.danger),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '$expiredCount medicine(s) expired or sterility breached! Dispose safely.',
                            style: const TextStyle(color: AppColors.danger, fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),

                // Clinical Drug Interactions Alert (Pairwise check across cabinet)
                interactionsAsync.maybeWhen(
                  data: (interactions) {
                    if (interactions.isEmpty) return const SizedBox.shrink();
                    return Column(
                      children: [
                        for (final interaction in interactions)
                          Container(
                            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: interaction.severity == InteractionSeverity.critical
                                  ? AppColors.dangerSurface
                                  : AppColors.warningSurface,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: interaction.severity == InteractionSeverity.critical
                                    ? AppColors.danger
                                    : AppColors.warning,
                                width: 1.5,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.health_and_safety,
                                      color: interaction.severity == InteractionSeverity.critical
                                          ? AppColors.danger
                                          : AppColors.warning,
                                      size: 22,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'CLINICAL ALERT: ${interaction.severity.displayName.toUpperCase()}',
                                        style: TextStyle(
                                          color: interaction.severity == InteractionSeverity.critical
                                              ? AppColors.danger
                                              : AppColors.warning,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '${interaction.medicineA} (${interaction.saltA}) + ${interaction.medicineB} (${interaction.saltB})',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.textPrimary,
                                    fontSize: 14,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  interaction.effect,
                                  style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                  error: (_, _) => const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Text(
                      'Interaction checks unavailable.',
                      style: TextStyle(color: AppColors.danger, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                  orElse: () => const SizedBox.shrink(),
                ),

                // Modern Integrated Micro-Dashboard
                _buildMicroDashboard(
                  total: items.length,
                  lowStock: lowStockCount,
                  expired: expiredCount,
                ),

                // Modern Category Filter Tabs
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: Row(
                    children: _categories.map((cat) {
                      final isSelected = _selectedCategory == cat;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(20),
                            onTap: () => setState(() => _selectedCategory = cat),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              decoration: BoxDecoration(
                                color: isSelected ? AppColors.primary : AppColors.surface,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: isSelected ? AppColors.primary : AppColors.border,
                                  width: 1,
                                ),
                                boxShadow: isSelected
                                    ? [
                                        BoxShadow(
                                          color: AppColors.primary.withValues(alpha: 0.25),
                                          blurRadius: 8,
                                          offset: const Offset(0, 3),
                                        ),
                                      ]
                                    : null,
                              ),
                              child: Text(
                                cat,
                                style: TextStyle(
                                  color: isSelected ? Colors.white : AppColors.textSecondary,
                                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 6),

                // Medicine Cards List
                if (filteredItems.isEmpty)
                  Container(
                    margin: const EdgeInsets.all(24),
                    padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppColors.borderLight),
                    ),
                    child: Column(
                      children: [
                        Icon(Icons.inventory_2_outlined, size: 40, color: AppColors.textMuted),
                        const SizedBox(height: 10),
                        Text(
                          'No medicines found in "$_selectedCategory"',
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            color: AppColors.textSecondary,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  ...filteredItems.map(
                    (item) => MedicineCard(
                      item: item,
                      onTap: () => _showDetailSheet(item),
                      onDelete: () => _deleteMedicine(item.id),
                    ),
                  ),
              ],
            ),
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => Center(child: Text('Error: $err')),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 3,
        icon: const Icon(Icons.add_rounded),
        label: const Text(
          'Add Medicine',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (context) => const AddMedicineScreen()),
          );
        },
      ),
    );
  }

  Widget _buildMicroDashboard({required int total, required int lowStock, required int expired}) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Flexible(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.inventory_rounded, size: 16, color: AppColors.primary),
                    SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Cabinet Overview',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.surfaceVariant,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'Live Drawer',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _buildMetricTile(
                title: 'Total Items',
                count: '$total',
                color: AppColors.primary,
                icon: Icons.medication_rounded,
                bgColor: AppColors.primarySurface,
              ),
              Container(width: 1, height: 36, color: AppColors.border),
              _buildMetricTile(
                title: 'Low Stock',
                count: '$lowStock',
                color: lowStock > 0 ? AppColors.warning : AppColors.textMuted,
                icon: Icons.warning_amber_rounded,
                bgColor: lowStock > 0 ? AppColors.warningSurface : AppColors.surfaceVariant,
              ),
              Container(width: 1, height: 36, color: AppColors.border),
              _buildMetricTile(
                title: 'Expired / Alert',
                count: '$expired',
                color: expired > 0 ? AppColors.danger : AppColors.textMuted,
                icon: Icons.event_busy_rounded,
                bgColor: expired > 0 ? AppColors.dangerSurface : AppColors.surfaceVariant,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMetricTile({
    required String title,
    required String count,
    required Color color,
    required IconData icon,
    required Color bgColor,
  }) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 15, color: color),
                ),
                const SizedBox(width: 6),
                Text(
                  count,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: color,
                    height: 1.1,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
