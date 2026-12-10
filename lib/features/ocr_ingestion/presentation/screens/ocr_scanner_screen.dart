import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/utils/confidence_badge_utils.dart';
import '../../../../core/utils/formatters.dart';
import '../../../cabinet/data/models/cabinet_item.dart';
import '../../../cabinet/domain/services/cabinet_duplicate_matcher.dart';
import '../../../cabinet/presentation/controllers/cabinet_controller.dart';
import '../../../cabinet/presentation/widgets/existing_cabinet_match_card.dart';
import '../../../chemist_counter/presentation/widgets/prescription_scan_modal.dart';
import '../../data/models/match_candidate.dart';
import '../../data/models/ocr_scan_result.dart';
import '../controllers/ocr_review_controller.dart';
import 'prescription_crop_screen.dart';

class OcrScannerScreen extends ConsumerStatefulWidget {
  @visibleForTesting
  final String? initialImagePath;

  const OcrScannerScreen({super.key, this.initialImagePath});

  @override
  ConsumerState<OcrScannerScreen> createState() => _OcrScannerScreenState();
}

class _OcrScannerScreenState extends ConsumerState<OcrScannerScreen> {
  final ImagePicker _picker = ImagePicker();
  String? _imagePath;
  String? _rawCapturedImagePath;

  // Review Form Controllers
  final _brandController = TextEditingController();
  final _saltController = TextEditingController();
  final _strengthController = TextEditingController();
  final _expiryController = TextEditingController();
  final _batchController = TextEditingController();
  final _quantityController = TextEditingController(text: '10');

  static const List<String> _dosageForms = [
    'Tablet',
    'Capsule',
    'Syrup',
    'Injection',
    'Drops',
    'Ointment',
    'Inhaler',
  ];

  String _selectedForm = 'Tablet';
  String _selectedLocation = 'Living Room Drawer';
  int _selectedPackQuantity = 10;
  MatchCandidate? _selectedCandidate;

  @override
  void initState() {
    super.initState();
    _imagePath = widget.initialImagePath;
  }

  @override
  void dispose() {
    _brandController.dispose();
    _saltController.dispose();
    _strengthController.dispose();
    _expiryController.dispose();
    _batchController.dispose();
    _quantityController.dispose();
    super.dispose();
  }

  Future<String?> _openCropper(String imagePath) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (context) => PrescriptionCropScreen(
          imagePath: imagePath,
          title: 'Crop Medicine Strip / Box',
          subtitle: 'Frame brand name, salt, strength & expiry',
          tipText:
              'Drag the 4 corners around the printed medicine name, composition, and expiry date.',
          fullPageLabel: 'Full Photo',
          cropActionLabel: 'Analyze Crop',
        ),
      ),
    );
  }

  Future<void> _captureImage(ImageSource source) async {
    try {
      final XFile? file = await _picker.pickImage(source: source);
      if (file == null) return;

      _rawCapturedImagePath = file.path;

      if (!mounted) return;
      final String? croppedPath = await _openCropper(file.path);

      if (croppedPath == null) return;
      await _analyzeCroppedImage(croppedPath);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to capture image: $e')),
        );
      }
    }
  }

  Future<void> _reCropImage() async {
    final sourcePath = _rawCapturedImagePath ?? _imagePath;
    if (sourcePath == null) return;

    final String? croppedPath = await _openCropper(sourcePath);

    if (croppedPath != null) {
      await _analyzeCroppedImage(croppedPath);
    }
  }

  Future<void> _analyzeCroppedImage(String croppedPath) async {
    setState(() {
      _imagePath = croppedPath;
    });

    await ref.read(ocrReviewStateProvider.notifier).scanImage(croppedPath);

    final state = ref.read(ocrReviewStateProvider);
    final result = state.valueOrNull;
    if (result != null && !result.isRejected) {
      _populateFieldsFromScan(result);
    }
  }

  void _populateFieldsFromScan(OcrScanResult result) {
    _selectedCandidate = null;
    _brandController.clear();
    _saltController.clear();
    _strengthController.clear();
    _quantityController.clear();
    _selectedPackQuantity = 1;
    if (result.bestMatch != null) {
      _applyCandidate(result.bestMatch!, packQtyOverride: result.detectedPackQuantity);
    } else if (result.extractedItems.isNotEmpty) {
      final item = result.extractedItems.first;
      setState(() {
        _brandController.text = item.matchedRecord.brandName;
        _saltController.text = item.matchedRecord.activeSalt;
        _strengthController.text = item.matchedRecord.strength;
        _selectedForm = _dosageForms.contains(item.matchedRecord.dosageForm)
            ? item.matchedRecord.dosageForm
            : 'Tablet';
        _quantityController.text = item.quantity.toString();
        _selectedPackQuantity = result.detectedPackQuantity ?? item.matchedRecord.packQuantity;
      });
    }

    if (result.detectedExpiryDate != null) {
      _expiryController.text = result.detectedExpiryDate!;
    } else {
      _expiryController.clear();
    }

    if (result.detectedBatchNumber != null) {
      _batchController.text = result.detectedBatchNumber!;
    } else {
      _batchController.clear();
    }
  }

  void _applyCandidate(MatchCandidate candidate, {int? packQtyOverride}) {
    final med = candidate.matchedRecord;
    final qty = packQtyOverride ?? med.packQuantity;
    setState(() {
      _selectedCandidate = candidate;
      _selectedPackQuantity = Formatters.isOralSolidForm(med.dosageForm) ? qty : 1;
      _brandController.text = med.brandName;
      _saltController.text = med.activeSalt;
      _strengthController.text = med.strength;
      _selectedForm = _dosageForms.contains(med.dosageForm) ? med.dosageForm : 'Tablet';
      _quantityController.text = Formatters.isOralSolidForm(med.dosageForm) ? qty.toString() : "1";
    });
  }

  Future<void> _commitToCabinet() async {
    if (_brandController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Brand name is required')),
      );
      return;
    }

    const uuid = Uuid();
    final item = CabinetItem(
      id: uuid.v4(),
      brandName: _brandController.text.trim(),
      activeSalt: _saltController.text.trim().isEmpty
          ? 'General Formulation'
          : _saltController.text.trim(),
      strength: _strengthController.text.trim(),
      form: _selectedForm,
      quantityRemaining: double.tryParse(_quantityController.text) ?? 10.0,
      packQuantity: _selectedPackQuantity,
      printedExpiry: Formatters.normalizeOptionalExpiry(_expiryController.text),
      storageLocation: _selectedLocation,
      profileId: 'profile-primary-self',
      createdAt: DateTime.now(),
    );

    try {
      await ref.read(cabinetNotifierProvider.notifier).addItem(item);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Could not save the medicine. Please retry.')));
      return;
    }

    _resetReviewState();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Verified and saved ${item.brandName} to your cabinet!'),
          backgroundColor: AppColors.safe,
        ),
      );
    }
  }

  void _resetReviewState() {
    ref.read(ocrReviewStateProvider.notifier).reset();
    setState(() {
      _imagePath = null;
      _rawCapturedImagePath = null;
      _selectedCandidate = null;
      _selectedPackQuantity = 10;
      _brandController.clear();
      _saltController.clear();
      _strengthController.clear();
      _expiryController.clear();
      _batchController.clear();
      _quantityController.text = '10';
    });
  }

  Future<void> _handleTopUpExisting(
    CabinetItem existingItem,
    double additionalQty,
    String? enteredExpiryRaw,
  ) async {
    final updated = await ref.read(cabinetNotifierProvider.notifier).topUpExistingItem(
          existingItem: existingItem,
          additionalQuantity: additionalQty,
          enteredExpiryRaw: enteredExpiryRaw,
        );

    _resetReviewState();

    if (mounted) {
      final summary = Formatters.formatStripBreakdown(
        totalQuantity: updated.quantityRemaining,
        packQuantity: updated.packQuantity,
        dosageForm: updated.form,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Updated ${updated.brandName} stock: $summary'),
          backgroundColor: AppColors.safe,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ocrState = ref.watch(ocrReviewStateProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Strip & Box Scanner'),
      ),
      body: ocrState.when(
        data: (result) {
          if (_imagePath == null || result == null) {
            return _buildScannerPrompt();
          }
          if (result.isRejected) {
            return _buildRejectedState(result);
          }
          return _buildReviewForm(result);
        },
        loading: () => const Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text(
                  'Reading the packaging...',
                  style: TextStyle(fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                SizedBox(height: 6),
                Text(
                  'Extracting brand, active salts, potency, expiry & cross-checking 246k catalog',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
        error: (err, _) => _buildErrorState(err),
      ),
    );
  }

  Widget _buildErrorState(Object err) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppColors.dangerSurface,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.dangerBorder),
              ),
              child: Icon(
                Icons.cloud_off_rounded,
                size: 40,
                color: AppColors.danger,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Could Not Scan Image',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Retake the packaging photo or enter the medicine in the cabinet.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: AppColors.textSecondary, height: 1.4),
            ),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                ElevatedButton.icon(
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                  onPressed: () async {
                    if (_imagePath != null) {
                      await _analyzeCroppedImage(_imagePath!);
                    }
                  },
                ),
                if (_rawCapturedImagePath != null)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.crop),
                    label: const Text('Re-crop'),
                    onPressed: _reCropImage,
                  ),
                TextButton(
                  onPressed: () {
                    ref.read(ocrReviewStateProvider.notifier).reset();
                    setState(() {
                      _imagePath = null;
                      _rawCapturedImagePath = null;
                    });
                  },
                  child: const Text('New Photo'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRejectedState(OcrScanResult result) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.dangerSurface,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.dangerBorder, width: 2),
              ),
              child: const Icon(Icons.no_photography_outlined, size: 44, color: AppColors.danger),
            ),
            const SizedBox(height: 18),
            const Text(
              'Non-Medical Image Detected',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.danger),
            ),
            const SizedBox(height: 8),
            Text(
              result.rejectionReason ??
                  'The cropped photo does not show medicine packaging or a prescription.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13.5, color: AppColors.textSecondary, height: 1.4),
            ),
            const SizedBox(height: 22),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                if (_rawCapturedImagePath != null)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.crop),
                    label: const Text('Re-crop Medicine Area'),
                    onPressed: _reCropImage,
                  ),
                ElevatedButton.icon(
                  icon: const Icon(Icons.refresh),
                  label: const Text('New Photo'),
                  onPressed: () {
                    ref.read(ocrReviewStateProvider.notifier).reset();
                    setState(() {
                      _imagePath = null;
                      _rawCapturedImagePath = null;
                    });
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScannerPrompt() {
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          children: [
            Container(
              width: 100,
              height: 100,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFF0FDFA), Color(0xFFCCFBF1)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.primarySurfaceBorder, width: 2),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.12),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: const Icon(Icons.document_scanner_rounded, size: 48, color: AppColors.primary),
            ),
            const SizedBox(height: 24),
            const Text(
              'Scan Medicine Strip or Box',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
                letterSpacing: -0.3,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'Crop the label or foil to read the medicine details. Review the result before adding it to your cabinet.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13, height: 1.4),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildTrustChip(Icons.crop_rounded, 'Crop First'),
                _buildTrustChip(Icons.verified_outlined, '246k Salt Verify'),
              ],
            ),
            const SizedBox(height: 28),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: const Icon(Icons.camera_alt_rounded, size: 20),
                    label: const Text('Camera', style: TextStyle(fontWeight: FontWeight.w700)),
                    onPressed: () => _captureImage(ImageSource.camera),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: const Icon(Icons.photo_library_rounded, size: 20),
                    label: const Text('Gallery', style: TextStyle(fontWeight: FontWeight.w700)),
                    onPressed: () => _captureImage(ImageSource.gallery),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Container(height: 1, color: AppColors.borderLight),
            const SizedBox(height: 20),
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (context) => const PrescriptionScanModal(),
                  );
                },
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.border),
                    boxShadow: AppColors.subtleShadow,
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.receipt_long_rounded, color: AppColors.primary, size: 26),
                      SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Scan Doctor Prescription Slip',
                              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, color: AppColors.textPrimary),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Read a handwritten or printed prescription',
                              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.arrow_forward_ios_rounded, size: 14, color: AppColors.textMuted),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrustChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surfaceVariant,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: AppColors.primary),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReviewForm(OcrScanResult result) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cropped Photo & Scan Summary Header
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.file(
                  File(_imagePath!),
                  width: 90,
                  height: 90,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Scan Result',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textSecondary),
                          ),
                        ),
                        if (_rawCapturedImagePath != null)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                            ),
                            icon: const Icon(Icons.crop, size: 14),
                            label: const Text('Re-crop', style: TextStyle(fontSize: 11.5)),
                            onPressed: _reCropImage,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    if (_selectedCandidate != null)
                      ConfidenceBadgeUtils.buildBadgeWidget(
                        _selectedCandidate!.level,
                        _selectedCandidate!.confidencePercentage,
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.warningSurface,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Text(
                          'Review manually',
                          style: TextStyle(color: AppColors.warning, fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                      ),
                    const SizedBox(height: 8),
                    if (result.detectedExpiryDate != null)
                      Text(
                        'Detected Expiry: ${result.detectedExpiryDate}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.safe),
                      )
                    else
                      const Text(
                        'Expiry not visible in crop (optional — leave blank for unmarked)',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.warning),
                      ),
                    if (result.detectedBatchNumber != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Detected Batch: ${result.detectedBatchNumber}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.primary),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          if (result.verificationWarning != null ||
              (result.bestMatch == null && result.rawExtractedLines.isNotEmpty)) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.warningSurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.warningBorder),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.warning_amber_rounded, color: AppColors.warning, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      result.verificationWarning ??
                          'Unverified scan (${result.rawExtractedLines.join(" ")}). Verify name and strength carefully before saving.',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (result.hasNoExtractedText) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.warningSurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.warningBorder),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.flip_to_back_rounded, color: AppColors.warning, size: 24),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'No Medicine Details Found in Crop',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Try re-cropping around the printed back foil of the strip, or fill in the details manually below.',
                          style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (result.allCandidates.length > 1) ...[
            const Text(
              'Matched Catalog Suggestions (Tap to apply):',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: result.allCandidates.take(4).map((candidate) {
                  final isSelected = _selectedCandidate?.matchedRecord.id == candidate.matchedRecord.id;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      label: Text('${candidate.matchedRecord.brandName} (${candidate.confidencePercentage}%)'),
                      backgroundColor: isSelected ? AppColors.primarySurface : AppColors.surfaceVariant,
                      onPressed: () => _applyCandidate(candidate),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 12),
          ],

          const Divider(),
          const SizedBox(height: 12),

          Builder(
            builder: (context) {
              final cabinetItems =
                  ref.watch(cabinetNotifierProvider).valueOrNull ?? const <CabinetItem>[];
              final existingMatch = CabinetDuplicateMatcher.findBestMatch(
        form: _selectedForm,
                brandName: _brandController.text,
                activeSalt: _saltController.text,
                strength: _strengthController.text,
                cabinetItems: cabinetItems,
              );
              if (existingMatch == null) return const SizedBox.shrink();
              return ExistingCabinetMatchCard(
                match: existingMatch,
                defaultAdditionalQuantity:
                    int.tryParse(_quantityController.text.trim()) ?? _selectedPackQuantity,
                enteredExpiryRaw: _expiryController.text,
                onTopUpExisting: _handleTopUpExisting,
              );
            },
          ),

          const Text(
            'Review Extracted Details (Edit before saving)',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _brandController,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Brand Name *'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _saltController,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Active Salt *'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _strengthController,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Potency / Strength'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _selectedForm,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Medicine Type'),
                  items: _dosageForms
                      .map(
                        (form) => DropdownMenuItem(
                          value: form,
                          child: Text(
                            form,
                            style: const TextStyle(fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() => _selectedForm = val!),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _expiryController,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Expiry (Optional)',
                    hintText: 'MM/YYYY or unmarked',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _batchController,
                  decoration: const InputDecoration(labelText: 'Batch Number (Optional)'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _quantityController,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Quantity in Pack'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _selectedLocation,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Location'),
                  items: ['Living Room Drawer', 'Kitchen Stash', 'Fridge Door', 'First Aid Box']
                      .map(
                        (loc) => DropdownMenuItem(
                          value: loc,
                          child: Text(
                            loc,
                            style: const TextStyle(fontSize: 12),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() => _selectedLocation = val!),
                ),
              ),
            ],
          ),
          if ((double.tryParse(_quantityController.text) ?? 0) > 0) ...[
            const SizedBox(height: 6),
            Text(
              Formatters.formatStripBreakdown(
                totalQuantity: double.tryParse(_quantityController.text) ?? 0,
                packQuantity: _selectedPackQuantity,
                dosageForm: _selectedForm,
              ),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.primaryDark,
              ),
            ),
          ],
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton.icon(
              icon: const Icon(Icons.check_circle_outline),
              label: const Text('Confirm & Save to Cabinet', style: TextStyle(fontSize: 16)),
              onPressed: _commitToCabinet,
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Scan Another Medicine'),
              onPressed: () {
                setState(() {
                  _imagePath = null;
                  _rawCapturedImagePath = null;
                  _selectedPackQuantity = 10;
                });
                ref.read(ocrReviewStateProvider.notifier).reset();
              },
            ),
          ),
        ],
      ),
    );
  }
}
