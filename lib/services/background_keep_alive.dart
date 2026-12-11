import 'dart:io';

import 'package:flutter/services.dart';

/// Держит Android-процесс живым во время долгих задач (синк/скачивание),
/// чтобы при сворачивании приложения Dart-загрузки не вставали.
///
/// Это не сам загрузчик: foreground-service только не даёт системе убить
/// процесс. Весь I/O по-прежнему выполняет Flutter-изолят.
class BackgroundKeepAlive {
  static const MethodChannel _channel =
      MethodChannel('com.kumaflow/keepalive');

  static int _refs = 0;

  static Future<void> acquire() async {
    if (!Platform.isAndroid) return;
    _refs++;
    if (_refs != 1) return;
    try {
      await _channel.invokeMethod('start');
    } catch (_) {}
  }

  static Future<void> release() async {
    if (!Platform.isAndroid) return;
    if (_refs > 0) _refs--;
    if (_refs != 0) return;
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
  }
}
