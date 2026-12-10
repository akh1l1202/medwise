import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/utils/confidence_badge_utils.dart';
import '../../../../core/utils/formatters.dart';
import '../../../medicine_catalog/data/models/medicine_record.dart';
import '../../../medicine_catalog/data/repositories/medicine_catalog_repository.dart';
import '../../../ocr_ingestion/data/models/ocr_scan_result.dart';
import '../../../ocr_ingestion/data/models/prescription_item_candidate.dart';
import '../../../ocr_ingestion/domain/services/gemini_vision_scanner_service.dart';
import '../../../ocr_ingestion/presentation/screens/prescription_crop_screen.dart';
import '../../data/models/chemist_cart_item.dart';
import '../controllers/chemist_counter_controller.dart';

class PrescriptionScanModal extends ConsumerStatefulWidget {
  const PrescriptionScanModal({super.key});

  @override
  ConsumerState<PrescriptionScanModal> createState() => _PrescriptionScanModalState();
}

class _PrescriptionScanModalState extends ConsumerState<PrescriptionScanModal> {
  final ImagePicker _picker = ImagePicker();
  String? _imagePath;
  String? _rawCapturedImagePath;
  bool _isProcessing = false;
  List<PrescriptionItemCandidate> _candidates = [];
  DocumentType _documentType = DocumentType.medicalPrescription;
  String? _rejectionReason;
  String? _errorMessage;
  bool _showManualSearchField = false;

  final TextEditingController _manualSearchController = TextEditingController();
  List<MedicineRecord> _manualSearchResults = [];
  bool _isSearchingCatalog = false;

  @override
  void dispose() {
    _manualSearchController.dispose();
    super.dispose();
  }

  Future<void> _onManualSearchChanged(String query) async {
    final clean = query.trim();
    if (clean.length < 2) {
      setState(() => _manualSearchResults = []);
      return;
    }
    setState(() => _isSearchingCatalog = true);
    final repo = ref.read(medicineCatalogRepositoryProvider);
    final results = await repo.searchMedicines(clean, limit: 5);
    if (mounted) {
      setState(() {
        _manualSearchResults = results;
        _isSearchingCatalog = false;
      });
    }
  }

  void _addMedicineFromCatalog(MedicineRecord med) {
    final defaultQty = Formatters.isOralSolidForm(med.dosageForm) ? med.packQuantity : 1;
    setState(() {
      _showManualSearchField = false;
      _errorMessage = null;
      _candidates.add(
        PrescriptionItemCandidate(
          rawLine: 'Manually Added: ${med.brandName}',
          matchedRecord: med,
          confidenceScore: 1.0,
          quantity: defaultQty,
          packQuantity: med.packQuantity,
          dosageInstruction: 'As directed by physician',
          isCatalogVerified: true,
          isSelected: true,
        ),
      );
      _manualSearchController.clear();
      _manualSearchResults = [];
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Added "${med.brandName}" to prescribed list!'),
          backgroundColor: AppColors.safe,
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  Future<String?> _openCropper(String imagePath) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (context) => PrescriptionCropScreen(
          imagePath: imagePath,
          title: 'Crop Prescription Slip',
          subtitle: 'Frame the prescribed medicines cleanly',
          tipText:
              'Drag all 4 corners to frame the medicine list on the prescription.',
          fullPageLabel: 'Full Slip',
          cropActionLabel: 'Analyze Crop',
        ),
      ),
    );
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final XFile? file = await _picker.pickImage(source: source);
      if (file == null) return;

      _rawCapturedImagePath = file.path;

      if (!mounted) return;
      final String? selectedImagePath = await _openCropper(file.path);

      if (selectedImagePath == null) return;
      await _processImage(selectedImagePath);
    } catch (e) {
      setState(() => _isProcessing = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to read prescription: $e')),
        );
      }
    }
  }

  Future<void> _reCropImage() async {
    final pathToCrop = _rawCapturedImagePath ?? _imagePath;
    if (pathToCrop == null) return;

    final String? selectedImagePath = await _openCropper(pathToCrop);

    if (selectedImagePath != null) {
      await _processImage(selectedImagePath);
    }
  }

  Future<void> _processImage(String path) async {
    setState(() {
      _imagePath = path;
      _isProcessing = true;
      _candidates = [];
      _documentType = DocumentType.medicalPrescription;
      _rejectionReason = null;
      _errorMessage = null;
      _manualSearchResults = [];
    });

    try {
      final scanner = ref.read(geminiVisionScannerServiceProvider);
      final result = await scanner.scanPrescriptionImage(path);

      if (mounted) {
        setState(() {
          _candidates = result.candidates;
          _documentType = result.documentType;
          _rejectionReason = result.rejectionReason;
          _isProcessing = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _errorMessage = e is GeminiApiKeyMissingException
              ? 'Scanning is unavailable. Enter the medicine manually.'
              : 'Check your connection and try again.';
        });
      }
    }
  }

  void _editCandidateDialog(PrescriptionItemCandidate candidate, int index) {
    final nameCtrl = TextEditingController(text: candidate.matchedRecord.brandName);
    final strengthCtrl = TextEditingController(text: candidate.matchedRecord.strength);
    final qtyCtrl = TextEditingController(text: candidate.quantity.toString());

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Prescribed Medicine', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Medicine / Brand Name', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: strengthCtrl,
              decoration: const InputDecoration(labelText: 'Potency / Strength', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: qtyCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Exact Quantity to Buy', isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              final newName = nameCtrl.text.trim();
              final newStrength = strengthCtrl.text.trim();
              final newQty = int.tryParse(qtyCtrl.text.trim()) ?? candidate.quantity;
              if (newName.isNotEmpty && newQty > 0) {
                setState(() {
                  _candidates[index] = candidate.copyWith(
                    matchedRecord: candidate.matchedRecord.copyWith(
                      activeSalt: newName == candidate.matchedRecord.brandName ? candidate.matchedRecord.activeSalt : "",
                      brandName: newName,
                      strength: newStrength,
                    ),
                    quantity: newQty,
                    isCatalogVerified: false,
                    verificationWarning: null,
                    confidenceScore: candidate.confidenceScore.clamp(0, 0.69),
                    isSelected: true,
                  );
                });
              }
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Widget _buildCatalogSearchBar({bool showEmptyHint = false}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: showEmptyHint ? AppColors.warningSurface : AppColors.surfaceVariant,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: showEmptyHint ? AppColors.warningBorder : AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showEmptyHint) ...[
            const Row(
              children: [
                Icon(Icons.search_off_rounded, color: AppColors.warning, size: 20),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'No Medicines Detected in Cropped Area',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.textPrimary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Try re-cropping tighter around the prescribed medicines, or search our 246,107-medicine database manually below.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _manualSearchController,
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Search 246k medicines (e.g. Dolo, Livogen, Sompraz)...',
              hintStyle: const TextStyle(fontSize: 12, color: AppColors.textMuted),
              prefixIcon: const Icon(Icons.search, size: 18, color: AppColors.primary),
              suffixIcon: _isSearchingCatalog
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: Padding(
                        padding: EdgeInsets.all(10),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : _manualSearchController.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 16),
                          onPressed: () {
                            _manualSearchController.clear();
                            setState(() => _manualSearchResults = []);
                          },
                        )
                      : null,
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: AppColors.border),
              ),
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
            onChanged: _onManualSearchChanged,
          ),
          if (_manualSearchResults.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 180),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
                boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2))],
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _manualSearchResults.length,
                separatorBuilder: (context, index) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final med = _manualSearchResults[index];
                  return ListTile(
                    dense: true,
                    title: Text(med.brandName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                    subtitle: Text(
                      '${med.activeSalt}${med.strength.isNotEmpty ? " • ${med.strength}" : ""}',
                      style: const TextStyle(fontSize: 11),
                    ),
                    trailing: const Icon(Icons.add_circle, color: AppColors.primary, size: 22),
                    onTap: () => _addMedicineFromCatalog(med),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _importSelectedToCart() {
    final selected = _candidates.where((c) => c.isSelected).toList();
    if (selected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one medicine to import.')),
      );
      return;
    }

    const uuid = Uuid();
    final cartNotifier = ref.read(chemistCartProvider.notifier);

    for (final item in selected) {
      cartNotifier.addItem(
        ChemistCartItem(
          id: uuid.v4(),
          brandName: item.matchedRecord.brandName,
          activeSalt: item.matchedRecord.activeSalt,
          prescribedStrength: item.matchedRecord.strength,
          quantityPrescribed: item.quantity,
          packQuantity: item.packQuantity ?? item.matchedRecord.packQuantity,
          dosageForm: item.matchedRecord.dosageForm,
          dosageInstruction: item.dosageInstruction,
        ),
      );
    }

    Navigator.pop(context);

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Imported ${selected.length} prescribed medicines into Chemist Cart!'),
        backgroundColor: AppColors.safe,
      ),
    );
  }

  Widget _buildDragHandle() {
    return Center(
      child: Container(
        width: 40,
        height: 4,
        decoration: BoxDecoration(
          color: AppColors.divider,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _buildModalHeader(BuildContext context) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppColors.primarySurface,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(Icons.receipt_long, color: AppColors.primary, size: 24),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Scan Prescription Slip',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              Text(
                'Reads handwritten and printed prescriptions',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        IconButton(
          icon: Icon(
            _showManualSearchField ? Icons.search_off_rounded : Icons.search_rounded,
            color: AppColors.primary,
          ),
          tooltip: 'Search Catalog Offline',
          onPressed: () => setState(() => _showManualSearchField = !_showManualSearchField),
        ),
        IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }

  Widget _buildInitialUploadPrompt() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.surfaceVariant,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: const BoxDecoration(
              color: AppColors.primarySurface,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.document_scanner_outlined, size: 32, color: AppColors.primary),
          ),
          const SizedBox(height: 12),
          const Text(
            'Snap a photo of your prescription',
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
          ),
          const SizedBox(height: 4),
          const Text(
            'Crop the medicine list to extract details, or tap Search above for the offline catalog.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12, height: 1.3),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.camera_alt_rounded, size: 18),
                  label: const Text('Camera', style: TextStyle(fontWeight: FontWeight.bold)),
                  onPressed: () => _pickImage(ImageSource.camera),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.photo_library_outlined, size: 18),
                  label: const Text('Gallery', style: TextStyle(fontWeight: FontWeight.bold)),
                  onPressed: () => _pickImage(ImageSource.gallery),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBody() {
    return Expanded(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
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
                'Could Not Scan Prescription',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                _errorMessage ?? 'Could not analyze the cropped prescription.',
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
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Retry'),
                    onPressed: () async {
                      if (_imagePath != null) {
                        await _processImage(_imagePath!);
                      }
                    },
                  ),
                  if (_rawCapturedImagePath != null)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.crop, size: 18),
                      label: const Text('Re-crop'),
                      onPressed: _reCropImage,
                    ),
                  TextButton(
                    onPressed: () => setState(() {
                      _imagePath = null;
                      _rawCapturedImagePath = null;
                      _errorMessage = null;
                    }),
                    child: const Text('New Photo'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedCount = _candidates.where((c) => c.isSelected).length;
    final isInitialState = _imagePath == null && _candidates.isEmpty;

    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        top: 16,
        left: 16,
        right: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      child: isInitialState
          ? SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildDragHandle(),
                  const SizedBox(height: 12),
                  _buildModalHeader(context),
                  const SizedBox(height: 14),
                  if (_showManualSearchField) _buildCatalogSearchBar(),
                  _buildInitialUploadPrompt(),
                ],
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildDragHandle(),
                const SizedBox(height: 12),
                _buildModalHeader(context),
                const SizedBox(height: 14),
                if (_isProcessing) ...[
                  const Expanded(
                    child: Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 16),
                          Text(
                            'Reading the prescription...',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          SizedBox(height: 6),
                          Text(
                            'Extracting medicines, potency, dosage & matching 246k catalog',
                            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else if (_errorMessage != null) ...[
                  _buildErrorBody(),
                ] else if (_documentType == DocumentType.nonPrescriptionDocument ||
                    _documentType == DocumentType.unrecognizedDocument) ...[
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24.0),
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
                              child: const Icon(
                                Icons.no_photography_outlined,
                                size: 48,
                                color: AppColors.danger,
                              ),
                            ),
                            const SizedBox(height: 20),
                            Text(
                              _documentType == DocumentType.unrecognizedDocument
                                  ? 'Unrecognized Document'
                                  : 'Non-Prescription Document Detected',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: AppColors.danger,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              _rejectionReason ??
                                  'The cropped photo does not appear to be a medical prescription or medicine label.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 14,
                                color: AppColors.textSecondary,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 24),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                if (_rawCapturedImagePath != null)
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    ),
                                    icon: const Icon(Icons.crop, size: 18),
                                    label: const Text('Re-crop Medicine Area', style: TextStyle(fontWeight: FontWeight.bold)),
                                    onPressed: _reCropImage,
                                  ),
                                ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.primary,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                  ),
                                  icon: const Icon(Icons.refresh),
                                  label: const Text('New Photo', style: TextStyle(fontWeight: FontWeight.bold)),
                                  onPressed: () => setState(() {
                                    _imagePath = null;
                                    _rawCapturedImagePath = null;
                                    _documentType = DocumentType.medicalPrescription;
                                    _rejectionReason = null;
                                  }),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ] else if (_candidates.isEmpty) ...[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildCatalogSearchBar(showEmptyHint: true),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (_rawCapturedImagePath != null) ...[
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                ),
                                icon: const Icon(Icons.crop, size: 15),
                                label: const Text('Re-crop', style: TextStyle(fontSize: 12)),
                                onPressed: _reCropImage,
                              ),
                              const SizedBox(width: 8),
                            ],
                            TextButton.icon(
                              icon: const Icon(Icons.refresh, size: 16),
                              label: const Text('New Photo', style: TextStyle(fontSize: 12)),
                              onPressed: () => setState(() {
                                _imagePath = null;
                                _rawCapturedImagePath = null;
                              }),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  if (_showManualSearchField) _buildCatalogSearchBar(),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Extracted Medicines (${_candidates.length})',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        ),
                        icon: Icon(_showManualSearchField ? Icons.close : Icons.add, size: 15),
                        label: Text(_showManualSearchField ? 'Close' : 'Add', style: const TextStyle(fontSize: 12)),
                        onPressed: () => setState(() => _showManualSearchField = !_showManualSearchField),
                      ),
                      const SizedBox(width: 4),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        ),
                        icon: const Icon(Icons.crop, size: 14),
                        label: const Text('Re-crop', style: TextStyle(fontSize: 12)),
                        onPressed: _reCropImage,
                      ),
                      const SizedBox(width: 4),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        ),
                        onPressed: () => setState(() {
                          _imagePath = null;
                          _rawCapturedImagePath = null;
                          _candidates = [];
                        }),
                        child: const Text('Retake', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.separated(
                      itemCount: _candidates.length,
                      separatorBuilder: (context, index) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final candidate = _candidates[index];
                        final med = candidate.matchedRecord;

                        return Card(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: candidate.isSelected ? AppColors.primary : AppColors.border,
                              width: candidate.isSelected ? 1.5 : 1,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Checkbox(
                                  value: candidate.isSelected,
                                  activeColor: AppColors.primary,
                                  onChanged: (val) {
                                    setState(() {
                                      candidate.isSelected = val ?? false;
                                    });
                                  },
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              med.brandName,
                                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                              softWrap: true,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          IconButton(
                                            visualDensity: VisualDensity.compact,
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                            icon: const Icon(Icons.edit_outlined, size: 16, color: AppColors.primary),
                                            tooltip: 'Edit name or quantity',
                                            onPressed: () => _editCandidateDialog(candidate, index),
                                          ),
                                          const SizedBox(width: 4),
                                          IconButton(
                                            visualDensity: VisualDensity.compact,
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                            icon: const Icon(Icons.close, size: 16, color: AppColors.textMuted),
                                            tooltip: 'Remove',
                                            onPressed: () => setState(() => _candidates.removeAt(index)),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${med.activeSalt}${med.strength.isNotEmpty ? " • ${med.strength}" : ""}',
                                        style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                      ),
                                      if (candidate.verificationWarning != null || !candidate.isCatalogVerified) ...[
                                        const SizedBox(height: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: AppColors.warningSurface,
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(color: AppColors.warningBorder),
                                          ),
                                          child: Row(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              const Icon(Icons.warning_amber_rounded,
                                                  size: 16, color: AppColors.warning),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: Text(
                                                  candidate.verificationWarning ??
                                                      'Unverified against catalog — confirm name and strength carefully.',
                                                  style: const TextStyle(
                                                    fontSize: 11.5,
                                                    color: AppColors.textPrimary,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 6),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          ConfidenceBadgeUtils.buildBadgeWidget(
                                            candidate.level,
                                            candidate.confidencePercentage,
                                            compact: true,
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: AppColors.surfaceVariant,
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border.all(color: AppColors.border),
                                            ),
                                            child: Text(
                                              med.dosageForm,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: AppColors.textSecondary,
                                              ),
                                            ),
                                          ),
                                          if (candidate.dosageInstruction != null)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: AppColors.primarySurface,
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(color: AppColors.primary.withValues(alpha: 0.2)),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  const Icon(Icons.schedule_rounded, size: 12, color: AppColors.primaryDark),
                                                  const SizedBox(width: 4),
                                                  Flexible(
                                                    child: Text(
                                                      candidate.dosageInstruction!,
                                                      style: const TextStyle(
                                                        fontSize: 11,
                                                        color: AppColors.primaryDark,
                                                        fontWeight: FontWeight.w600,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          const Text(
                                            'Quantity to buy:',
                                            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                          ),
                                          const SizedBox(width: 8),
                                          IconButton.filledTonal(
                                            visualDensity: VisualDensity.compact,
                                            icon: const Icon(Icons.remove, size: 16),
                                            onPressed: candidate.quantity > 1
                                                ? () => setState(() => candidate.quantity -= 1)
                                                : null,
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 8),
                                            child: Text(
                                              '${candidate.quantity}',
                                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                            ),
                                          ),
                                          IconButton.filledTonal(
                                            visualDensity: VisualDensity.compact,
                                            icon: const Icon(Icons.add, size: 16),
                                            onPressed: () => setState(() => candidate.quantity += 1),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        Formatters.formatStripBreakdown(
                                          totalQuantity: candidate.quantity.toDouble(),
                                          packQuantity: candidate.packQuantity ?? med.packQuantity,
                                          dosageForm: med.dosageForm,
                                        ),
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.primaryDark,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.add_shopping_cart),
                      label: Text(
                        'Import $selectedCount Medicine(s) to Chemist Cart',
                        style: const TextStyle(fontSize: 15),
                      ),
                      onPressed: selectedCount > 0 ? _importSelectedToCart : null,
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}
