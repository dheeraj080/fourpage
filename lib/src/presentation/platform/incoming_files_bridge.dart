/// Book files opened from another app or shared to Fourpage.
///
/// Kotlin copies each content URI into the app cache, then this bridge hands
/// the copies to the import pipeline. No-ops outside Android.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class IncomingFile {
  final String path;

  /// Original display name (with a usable extension), used for the title.
  final String name;

  const IncomingFile({required this.path, required this.name});
}

class IncomingFilesBridge {
  IncomingFilesBridge._();

  static const _channel = MethodChannel('fourpages/incoming');

  static bool get isSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Returns (and clears) files waiting in the native side.
  static Future<List<IncomingFile>> take() async {
    if (!isSupported) return const [];
    try {
      final raw = await _channel.invokeListMethod<Map<dynamic, dynamic>>('takeIncomingFiles');
      if (raw == null) return const [];
      return [
        for (final item in raw)
          if (item['path'] is String && item['name'] is String)
            IncomingFile(path: item['path'] as String, name: item['name'] as String),
      ];
    } catch (e) {
      debugPrint('IncomingFilesBridge.take failed: $e');
      return const [];
    }
  }

  /// Called when a new open/share intent arrives while the app is running.
  static void setHandler(Future<void> Function() onFiles) {
    if (!isSupported) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'incomingFiles') await onFiles();
    });
  }

  static void clearHandler() {
    if (!isSupported) return;
    _channel.setMethodCallHandler(null);
  }
}
