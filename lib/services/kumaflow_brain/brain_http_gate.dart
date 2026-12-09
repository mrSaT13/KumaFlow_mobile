import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';

/// Запрос тихо пропущен: общий шлюз 429 ещё открыт.
/// Бридж ловит этот тип отдельно от сетевых ошибок и не считает failed sync.
class KumaFlowBrainSkipped implements Exception {
  const KumaFlowBrainSkipped();

  @override
  String toString() => 'KumaFlowBrainSkipped';
}

/// Общий на весь процесс шлюз после 429 от мозга (как PC noteBrain429).
/// Один экземпляр на все клиенты: 429 в любом запросе ставит на паузу
/// ВСЕ запросы к мозгу, а не только тот, что получил ответ.
/// Состояние (счётчик + время паузы) живёт здесь, а не в клиенте.
class BrainHttpGate {
  BrainHttpGate._();
  static final BrainHttpGate instance = BrainHttpGate._();

  static const Duration _base = Duration(seconds: 4);
  static const Duration _max = Duration(seconds: 60);
  static final Random _random = Random();

  DateTime _until = DateTime.fromMillisecondsSinceEpoch(0);
  int _consecutive = 0;

  /// Шлюз открыт до [_until]. Храним абсолютное время, чтобы пауза не
  /// зависела от того, какой клиент её вызвал.
  bool get isBlocked => DateTime.now().isBefore(_until);

  DateTime get until => _until;

  /// Вход в запрос. Пока пауза активна — просто пропускаем вызов,
  /// счётчик и время шлюза не трогаем.
  bool tryEnter() => !isBlocked;

  void note429(DioException e) {
    _consecutive++;
    // 4с * 2^(n-1), с 6-го шага и так выше капа — clamp exponent.
    var exponent = _consecutive - 1;
    if (exponent > 5) exponent = 5;
    var delayMs =
        min(_max.inMilliseconds, _base.inMilliseconds * (1 << exponent)).toInt();

    final serverDelay = _retryAfter(e);
    if (serverDelay != null) {
      // Как на ПК: Retry-After, если сервер его прислал, важнее экспоненты.
      delayMs = serverDelay.inMilliseconds;
    }
    delayMs = min(
            _max.inMilliseconds,
            delayMs + (_random.nextDouble() * 0.25 * delayMs).round())
        .toInt();

    final candidate = DateTime.now().add(Duration(milliseconds: delayMs));
    // Паузу только удлиняем: новый 429 не должен сократить уже активный шлюз.
    if (candidate.isAfter(_until)) _until = candidate;
  }

  /// Retry-After: целое число секунд или HTTP-date (RFC 7231).
  /// Headers.value() в Dio уже регистронезависим.
  Duration? _retryAfter(DioException e) {
    final raw = e.response?.headers.value('Retry-After');
    if (raw == null || raw.trim().isEmpty) return null;
    final value = raw.trim();
    final seconds = int.tryParse(value);
    if (seconds != null && seconds >= 0) return Duration(seconds: seconds);
    try {
      final at = HttpDate.parse(value);
      final delta = at.difference(DateTime.now());
      return delta.isNegative ? Duration.zero : delta;
    } catch (_) {
      return null;
    }
  }

  void noteSuccess() {
    // Счётчик сбрасываем только после паузы: один лёгкий успешный запрос
    // не доказывает, что волна освободилась (как PC noteBrainSuccess).
    if (!isBlocked) _consecutive = 0;
  }
}
