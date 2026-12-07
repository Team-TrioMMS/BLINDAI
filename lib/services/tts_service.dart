import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

class TtsService {
  static const String english = 'en-US';
  static const String bangla = 'bn-BD';
  static const Duration _speakingTimeout = Duration(seconds: 12);

  final FlutterTts _tts = FlutterTts();
  String _language = english;
  bool _speaking = false;
  DateTime? _speakStartedAt;

  bool get isSpeaking {
    if (_speaking && _speakStartedAt != null) {
      if (DateTime.now().difference(_speakStartedAt!) > _speakingTimeout) {
        _speaking = false;
      }
    }
    return _speaking;
  }

  String get language => _language;

  Future<void> init({String language = english}) async {
    _language = language;
    _tts.setStartHandler(() {
      _speaking = true;
      _speakStartedAt = DateTime.now();
    });
    _tts.setCompletionHandler(() {
      _speaking = false;
      _speakStartedAt = null;
    });
    _tts.setCancelHandler(() {
      _speaking = false;
      _speakStartedAt = null;
    });
    _tts.setErrorHandler((dynamic _) {
      _speaking = false;
      _speakStartedAt = null;
    });

    await _applyBestLanguage(_language);
    await _tts.setSpeechRate(0.5);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);
  }

  Future<void> _applyBestLanguage(String preferred) async {
    final candidates = <String>[
      preferred,
      if (preferred == english) ...['en-GB', 'en'],
    ];
    for (final code in candidates) {
      try {
        final available = await _tts.isLanguageAvailable(code);
        if (available == true || available == 1) {
          _language = code;
          await _tts.setLanguage(code);
          return;
        }
      } catch (_) {}
    }
    try {
      await _tts.setLanguage(preferred);
    } catch (_) {}
  }

  Future<void> setLanguage(String languageCode) async {
    _language = languageCode;
    await _applyBestLanguage(languageCode);
  }

  Future<void> speak(String text) async {
    if (text.trim().isEmpty) {
      return;
    }
    if (isSpeaking) {
      await _tts.stop();
      _speaking = false;
      _speakStartedAt = null;
    }
    _speaking = true;
    _speakStartedAt = DateTime.now();
    if (!kIsWeb && Platform.isAndroid) {
      await _tts.speak(text, focus: true);
    } else {
      await _tts.speak(text);
    }
  }

  Future<void> stop() async {
    await _tts.stop();
    _speaking = false;
    _speakStartedAt = null;
  }

  Future<void> dispose() async {
    await _tts.stop();
  }
}
