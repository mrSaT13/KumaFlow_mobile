import 'dart:async';

/// Одна «полоса» волны на весь процесс: пока запрос continue в полёте,
/// новые вызовы не уходят в сеть, а заменяют друг друга в очереди.
/// Побеждает последний застрявший вызов — он и уйдёт следующим.
class BrainWaveLane {
  BrainWaveLane._();
  static final BrainWaveLane instance = BrainWaveLane._();

  bool _inFlight = false;
  Future<void> Function()? _latest;
  int _generation = 0;

  bool get isWaveInFlight => _inFlight;

  /// true — вызывающий владеет полосой и должен сам сделать exit() в finally.
  /// false — запрос не ушёл (результат пустой); его замыкание сохранено и
  /// будет запущено после текущего.
  bool enter(Future<void> Function() latestRun) {
    if (!_inFlight) {
      _inFlight = true;
      return true;
    }
    _latest = latestRun;
    return false;
  }

  void exit() {
    final next = _latest;
    _latest = null;
    if (next == null) {
      _inFlight = false;
      return;
    }
    // Пока ждущий запущен, полоса остаётся занятой.
    final gen = ++_generation;
    unawaited(() async {
      try {
        await next();
      } finally {
        // Замыкание могло само вызвать exit() и запустить следующего —
        // тогда повторный exit() сбросил бы флаг у ещё работающего запроса.
        if (_generation == gen) exit();
      }
    }());
  }
}
