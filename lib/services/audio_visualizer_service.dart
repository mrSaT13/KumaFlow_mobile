import 'dart:io';

import 'package:flutter/services.dart';

/// Снимок live-спектра играющего трека для V3-шейдера «Моей волны».
class AudioBands {
  final double bass;
  final double mid;
  final double scream;
  final double level;

  const AudioBands({
    required this.bass,
    required this.mid,
    required this.scream,
    required this.level,
  });
}

/// Мост к нативному Android Visualizer (FFT с аудиосессии ExoPlayer).
/// Аналог Web Audio AnalyserNode на ПК: даёт bass/mid/scream в 0..1.
class AudioVisualizerService {
  static const MethodChannel _channel =
      MethodChannel('com.kumaflow.app/audio_visualizer');

  static final AudioVisualizerService instance = AudioVisualizerService._();

  AudioVisualizerService._();

  /// ID аудиосессии just_audio/ExoPlayer (берётся из
  /// `AudioPlayer.androidAudioSessionId` — без reflection в release).
  int _sessionId = 0;

  void setSessionId(int? id) {
    _sessionId = id ?? 0;
  }

  bool get _supported {
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  Future<AudioBands?> sample() async {
    if (!_supported || _sessionId <= 0) return null;
    try {
      final m = await _channel.invokeMethod<Map>(
        'sample',
        {'sessionId': _sessionId},
      );
      if (m == null || m['ok'] != true) return null;
      double read(String k) =>
          ((m[k] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0).toDouble();
      final bass = read('bass');
      final mid = read('mid');
      final scream = read('scream');
      final wave = read('wave');
      // FFT молчит (некоторые Samsung/сессии), но waveform RMS есть —
      // используем его как общий уровень/удар.
      if (bass <= 0.001 && mid <= 0.001 && scream <= 0.001 && wave > 0.001) {
        final lvl = (wave * 2.2).clamp(0.0, 1.0).toDouble();
        return AudioBands(bass: lvl, mid: lvl, scream: 0.0, level: lvl);
      }
      return AudioBands(
        bass: bass,
        mid: mid,
        scream: scream,
        level: (bass * 0.55 + mid * 0.45).clamp(0.0, 1.0).toDouble(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> release() async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod('release');
    } catch (_) {}
  }
}
