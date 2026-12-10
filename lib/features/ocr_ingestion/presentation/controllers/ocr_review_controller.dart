import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medwise/features/ocr_ingestion/data/models/ocr_scan_result.dart';
import 'package:medwise/features/ocr_ingestion/domain/services/gemini_vision_scanner_service.dart';

final ocrReviewStateProvider = StateNotifierProvider<OcrReviewController, AsyncValue<OcrScanResult?>>((ref) {
  final scanner = ref.watch(geminiVisionScannerServiceProvider);
  return OcrReviewController(scanner);
});

class OcrReviewController extends StateNotifier<AsyncValue<OcrScanResult?>> {
  final GeminiVisionScannerService _scannerService;

  OcrReviewController(this._scannerService) : super(const AsyncValue.data(null));

  Future<void> scanImage(String imagePath) async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() async {
      return await _scannerService.scanPackagingImage(imagePath);
    });
  }

  void reset() {
    state = const AsyncValue.data(null);
  }
}
