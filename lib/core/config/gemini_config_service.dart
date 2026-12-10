import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final geminiConfigServiceProvider = Provider<GeminiConfigService>((ref) {
  return GeminiConfigService();
});

/// Loads the scanner key from build configuration or a local environment file.
class GeminiConfigService {
  static const String _envAssetPath = 'assets/config/.env';
  static const String _compileTimeKey = String.fromEnvironment('GEMINI_API_KEY');

  /// Primary and fallback Gemini model IDs ordered by Free Tier quota & reliability.
  static const List<String> modelFallbackChain = [
    'gemini-3.5-flash-lite',
    'gemini-3.1-flash-lite',
    'gemini-3.8-flash',
  ];

  final String? _customOverrideKey;

  GeminiConfigService({String? customApiKey})
      : _customOverrideKey = customApiKey;

  Future<String?> getApiKey() async {
    if (_customOverrideKey != null && _customOverrideKey.trim().isNotEmpty) {
      return _customOverrideKey.trim();
    }

    // 2. Compile-time --dart-define
    if (_compileTimeKey.trim().isNotEmpty) {
      return _compileTimeKey.trim();
    }

    // 3. Bundled local .env asset (gitignored)
    try {
      final content = await rootBundle.loadString(_envAssetPath);
      final parsed = parseEnvValue(content, 'GEMINI_API_KEY');
      if (parsed != null && parsed.isNotEmpty && parsed != 'your_gemini_api_key_here') {
        return parsed;
      }
    } catch (_) {}

    // 4. Desktop/CLI fallback to local .env file if present
    try {
      final envFile = File('.env');
      if (await envFile.exists()) {
        final content = await envFile.readAsString();
        final parsed = parseEnvValue(content, 'GEMINI_API_KEY');
        if (parsed != null && parsed.isNotEmpty && parsed != 'your_gemini_api_key_here') {
          return parsed;
        }
      }
    } catch (_) {}

    return null;
  }

  static String? parseEnvValue(String envContent, String targetKey) {
    for (final rawLine in envContent.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final eqIdx = line.indexOf('=');
      if (eqIdx <= 0) continue;
      final k = line.substring(0, eqIdx).trim();
      if (k == targetKey) {
        var v = line.substring(eqIdx + 1).trim();
        if ((v.startsWith('"') && v.endsWith('"')) ||
            (v.startsWith("'") && v.endsWith("'"))) {
          v = v.substring(1, v.length - 1);
        }
        return v.trim();
      }
    }
    return null;
  }

  static String maskKey(String key) {
    final clean = key.trim();
    if (clean.length <= 10) return '••••••••';
    return '${clean.substring(0, 6)}••••••${clean.substring(clean.length - 4)}';
  }
}
