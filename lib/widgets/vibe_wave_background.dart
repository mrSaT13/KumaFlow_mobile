import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../services/audio_visualizer_service.dart';
import 'wave/wave_mood.dart';

/// V3 «Моя волна» — порт десктопного WebGL-движка vibe (domain warping +
/// fbm-шум + лучи + неон) под Flutter FragmentShader.
///
/// Источник: `C:\kumaflow-pc-new\src\features\wave\vibe-worker.js` (rev 27),
/// настройки — `vibe-wave-background.tsx`: палитра крутится под акцент
/// обложки/жанра, лайк греет оттенок, дизлайк холодит, огонь — только
/// жёстким жанрам.
///
/// На Android звук читается через нативный AudioVisualizerPlugin (FFT с
/// аудиосессии плеера) — аналог AnalyserNode на ПК: bass/mid/scream идут в
/// шейдер с теми же атакой/спадом, что в `vibe.ts`. Если визуализатор
/// недоступен — спокойное медленное дыхание без вспышек и метронома.
///
/// Тик повторяет `tick()` из `vibe.ts`: время идёт с той же скоростью, что
/// на ПК (без множителя 2.5), форма/яркость/оттенок сглаживаются, на паузе
/// всё затухает к базе.
///
/// Для слабых телефонов есть V1/V2 (Canvas) — V3 включается в настройках
/// оформления. При ошибке компиляции шейдера рисуется [fallback].
class VibeWaveBackground extends StatefulWidget {
  /// Акцент — доминанта обложки (как WaveTrio[0] на ПК) или жанровый цвет.
  final Color? accent;

  /// 4-цветная палитра волны (обложка/жанр/рандом/сосед акцента).
  /// Плавно перетекает при смене трека.
  final List<Color>? palette;

  /// Жанр текущего трека — выбирает пресет bend/rays/neon.
  final String? genre;

  /// 0..1 — энергия трека (AudioFeaturesCache).
  final double energy;

  /// BPM текущего трека (60..200).
  final double bpm;

  /// false = медленный дрейф и спад энергии (как пауза на ПК),
  /// тикер стоит только вне экрана / в фоне.
  final bool isPlaying;

  /// Тёмная карточка или светлая.
  final bool dark;

  /// Реакция на оценку: true/false/null (нет оценки).
  final bool? like;

  /// Скорость течения (на ПК ховер даёт 1.4).
  final double speed;

  /// Что показать, если шейдер не скомпилировался.
  final Widget? fallback;

  const VibeWaveBackground({
    super.key,
    this.accent,
    this.palette,
    this.genre,
    this.energy = 0.5,
    this.bpm = 120,
    this.isPlaying = true,
    this.dark = true,
    this.like,
    this.speed = 1.0,
    this.fallback,
  });

  @override
  State<VibeWaveBackground> createState() => _VibeWaveBackgroundState();
}

/// Пресеты формы шейдера по настроению жанра — 1в1 VIBE_MOOD_SHAPE с ПК.
({double bend, double rays, double neonMul, double softness}) _vibeShapeForMood(
    WaveMood mood) {
  switch (mood) {
    case WaveMood.fire:
      return (bend: 0.9, rays: 0.32, neonMul: 1.1, softness: 0.74);
    case WaveMood.warp:
      return (bend: 1.0, rays: 0.34, neonMul: 1.25, softness: 0.75);
    case WaveMood.bounce:
      return (bend: 0.85, rays: 0.32, neonMul: 1.1, softness: 0.8);
    case WaveMood.sparkle:
    case WaveMood.sun:
      return (bend: 0.9, rays: 0.3, neonMul: 1.1, softness: 0.85);
    case WaveMood.smoke:
    case WaveMood.breath:
    case WaveMood.dust:
    case WaveMood.mist:
    case WaveMood.fireflies:
      return (bend: 0.9, rays: 0.2, neonMul: 0.85, softness: 0.9);
    case WaveMood.none:
      return (bend: 1.0, rays: 0.4, neonMul: 1.0, softness: 0.88);
  }
}

/// Оттенок hex в градусы. Серый/мусор — null (палитра не крутится).
double? _hexToHueDeg(Color? c) {
  if (c == null) return null;
  final r = c.r;
  final g = c.g;
  final b = c.b;
  final maxV = r > g ? (r > b ? r : b) : (g > b ? g : b);
  final minV = r < g ? (r < b ? r : b) : (g < b ? g : b);
  final d = maxV - minV;
  if (d < 0.06) return null;
  double h;
  if (maxV == r) {
    h = ((g - b) / d + (g < b ? 6 : 0)) * 60;
  } else if (maxV == g) {
    h = ((b - r) / d + 2) * 60;
  } else {
    h = ((r - g) / d + 4) * 60;
  }
  return h;
}

double _wrap01(double v) => ((v % 1) + 1) % 1;

bool _isDarkCover(Color? c) {
  if (c == null) return false;
  final lum = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
  return lum < 0.16;
}

class _VibeWaveBackgroundState extends State<VibeWaveBackground>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static ui.FragmentProgram? _program;
  static bool _failed = false;

  Ticker? _ticker;
  Timer? _stopTimer;
  final ValueNotifier<int> _frame = ValueNotifier(0);
  double _time = 0;
  late List<Color> _paletteShown;

  // Сглаженные параметры шейдера (аналог settings/base в vibe.ts).
  double _hue = 0;
  double _softness = 0.45;
  double _bend = 1;
  double _raysBase = 0.3;
  double _neonBase = 0.85;
  double _fxFire = 0;
  double _scaleBase = 1;
  double _intensityBase = 1;

  // Музыкальные огибающие (как bands/beatFast/screamFast в vibe.ts).
  double _bass = 0;
  double _mid = 0;
  double _level = 0;
  double _beat = 0;
  double _screamEnv = 0;
  double _beatClock = 0;
  double _slow = 1;
  double _fade = 1;
  double _impulse = 0;
  bool? _lastLike;

  // Последние значения live-спектра от нативного визуализатора.
  double _vizBass = 0;
  double _vizMid = 0;
  double _vizScream = 0;
  bool _vizOk = false;
  bool _vizInFlight = false;
  bool _vizReleased = true;

  void _pollViz() {
    if (_vizInFlight) return;
    _vizInFlight = true;
    unawaited(AudioVisualizerService.instance.sample().then((b) {
      _vizInFlight = false;
      if (!mounted) return;
      if (b != null) {
        _vizOk = true;
        _vizBass = b.bass;
        _vizMid = b.mid;
        _vizScream = b.scream;
      } else {
        _vizOk = false;
      }
    }).catchError((_) {
      _vizInFlight = false;
      _vizOk = false;
    }));
  }

  /// Цели формы/цвета под текущий трек — как пересчёт `vibe.set(...)` на ПК.
  ({
    double hue,
    double softness,
    double bend,
    double raysBase,
    double neonBase,
    double fxFire,
    double scaleBase,
    double intensityBase,
  }) _targets() {
    const paletteHue = 0.895;
    const baseNeon = 0.85;
    double hueOffset = 0;
    final deg = _hexToHueDeg(widget.accent);
    if (deg != null) hueOffset = _wrap01(deg / 360 - paletteHue);
    final darkCover = _isDarkCover(widget.accent);
    final accentSat =
        widget.accent == null ? 0.0 : HSLColor.fromColor(widget.accent!).saturation;
    // Затемняем интенсивность только для тёмных ЦВЕТНЫХ обложек; нейтральный
    // чёрный уже представлен графитовой палитрой и не должен гаснуть.
    final dimDark = darkCover && accentSat >= 0.15;
    double hueShift = 0;
    double neonMul = 1;
    double intMul = 1;
    double scaleMul = 1;
    if (widget.like == true) {
      hueShift = 0.055;
      neonMul = 1.12;
      intMul = 1.1;
      scaleMul = 1.03;
    } else if (widget.like == false) {
      hueShift = -0.105;
      neonMul = 0.7;
      intMul = 0.7;
      scaleMul = 0.93;
    }
    final mood = waveMoodForGenre(widget.genre);
    final shape = _vibeShapeForMood(mood);
    return (
      hue: _wrap01(hueOffset + hueShift),
      softness: shape.softness,
      bend: shape.bend,
      raysBase: shape.rays,
      neonBase: baseNeon * shape.neonMul * neonMul * (dimDark ? 0.6 : 1.0),
      fxFire: mood == WaveMood.fire ? 0.85 : 0.0,
      scaleBase: scaleMul,
      intensityBase:
          (widget.dark ? 0.9 : 1.0) * intMul * (dimDark ? 0.55 : 1.0),
    );
  }

  List<Color> _targetPalette() {
    final p = widget.palette;
    if (p != null && p.length >= 4) return p.take(4).toList();
    final base = widget.accent ?? const Color(0xFF7C3AED);
    final hsl = HSLColor.fromColor(base);
    if (hsl.saturation < 0.16) {
      // Чёрная/серая обложка: оставляем нейтральную графитовую гамму,
      // не превращая её в цветной оттенок.
      final l = hsl.lightness.clamp(0.06, 0.78).toDouble();
      const steps = [0.0, 0.18, 0.34, 0.52];
      return [
        for (final dl in steps)
          HSLColor.fromAHSL(
                  1, hsl.hue, 0.0, (l + dl).clamp(0.06, 0.94).toDouble())
              .toColor(),
      ];
    }
    Color sh(double dh, double ds, double dl) => hsl
        .withHue(((hsl.hue + dh) % 360 + 360) % 360)
        .withSaturation((hsl.saturation + ds).clamp(0.0, 1.0))
        .withLightness((hsl.lightness + dl).clamp(0.35, 0.7))
        .toColor();
    return [sh(0, 0, 0), sh(24, 0, -0.08), sh(-34, -0.05, 0.05), sh(52, 0, 0)];
  }

  Duration? _lastTick;
  bool _visible = true;
  bool _appActive = true;

  bool get _ready => _program != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final t = _targets();
    _hue = t.hue;
    _softness = t.softness;
    _bend = t.bend;
    _raysBase = t.raysBase;
    _neonBase = t.neonBase;
    _fxFire = t.fxFire;
    _scaleBase = t.scaleBase;
    _intensityBase = t.intensityBase;
    _lastLike = widget.like;
    _paletteShown = _targetPalette();
    _load();
    _applyTicker();
  }

  Future<void> _load() async {
    if (_program != null || _failed) {
      if (mounted) setState(() {});
      return;
    }
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/vibe_wave.frag');
      debugPrint('[Vibe] shader compiled — KumaWave V3 live');
    } catch (e) {
      debugPrint('[Vibe] shader load failed: $e');
      _failed = true;
    }
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant VibeWaveBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) _applyTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active != _appActive) {
      _appActive = active;
      _applyTicker();
    }
  }

  void _applyTicker() {
    // Тикер живёт, пока hero видим и приложение активно. На паузе он не
    // останавливается, а _onTick переводит анимацию в медленный дрейф
    // (0.4×) — фон плавно «дышит», но не замирает.
    final want = _visible && _appActive;
    _stopTimer?.cancel();
    if (want) {
      if (_ticker == null) _ticker = createTicker(_onTick)..start();
      return;
    }
    _stopTimer = Timer(const Duration(milliseconds: 350), () {
      if (_visible || _appActive || !mounted) return;
      _lastTick = null;
      _ticker?.stop();
      _ticker?.dispose();
      _ticker = null;
    });
  }

  void _onTick(Duration elapsed) {
    // Целимся в ~30 fps как targetFps движка на ПК (буфер 320px это тянет).
    // Важно: _lastTick обновляем только когда реально рисуем новый кадр.
    final last = _lastTick;
    if (last == null) {
      _lastTick = elapsed;
      return;
    }
    final dt = (elapsed - last).inMicroseconds / 1e6;
    if (dt < 0.030) return;
    _lastTick = elapsed;
    final step = dt.clamp(0.0, 0.05);
    final active = _visible && _appActive;
    final playing = widget.isPlaying && active;

    // Сглаживание формы/цвета — как shapeEase в tick() на ПК.
    final shapeEase = math.min(1.0, step * 2.2);
    final t = _targets();
    double hueDiff = t.hue - _hue;
    if (hueDiff > 0.5) hueDiff -= 1.0;
    if (hueDiff < -0.5) hueDiff += 1.0;
    _hue = _wrap01(_hue + hueDiff * math.min(1.0, step * 1.6));
    _softness += (t.softness - _softness) * shapeEase;
    _bend += (t.bend - _bend) * shapeEase;
    _fxFire += (t.fxFire - _fxFire) * shapeEase;
    _neonBase += (t.neonBase - _neonBase) * shapeEase;
    _raysBase += (t.raysBase - _raysBase) * shapeEase;
    _scaleBase += (t.scaleBase - _scaleBase) * shapeEase;
    _intensityBase += (t.intensityBase - _intensityBase) * shapeEase;

    final energy = widget.energy.clamp(0.0, 1.0);
    double targetBass = 0;
    double targetMid = 0;
    double targetScream = 0;
    double targetLevel = 0;
    if (playing) {
      _beatClock += step;
      _vizReleased = false;
      _pollViz();
      if (_vizOk) {
        // Живой спектр с плеера — как analyser на ПК.
        targetBass = _vizBass;
        targetMid = _vizMid;
        targetScream = _vizScream;
        targetLevel = (targetBass * 0.55 + targetMid * 0.45).clamp(0.0, 1.0);
      } else {
        // Визуализатор ещё не готов/недоступен: очень мягкое медленное
        // дыхание от жанровой энергии, без метрономных вспышек.
        final breath = 0.5 + 0.5 * math.sin(_beatClock * 1.1);
        targetBass = 0.05 + energy * 0.08;
        targetMid = 0.05 + energy * 0.10 + breath * 0.04;
        targetScream = 0.0;
        targetLevel = 0.08 + energy * 0.16 + breath * 0.05;
      }
    } else if (!_vizReleased) {
      _vizReleased = true;
      _vizOk = false;
      unawaited(AudioVisualizerService.instance.release());
    }

    // Те же огибающие, что в tick() на ПК: медленное сглаживание полос,
    // быстрая атака/плавный спад удара и скрима.
    final bandsLag = math.min(1.0, step * (playing ? 6.0 : 2.2));
    _bass += (targetBass - _bass) * bandsLag;
    _mid += (targetMid - _mid) * bandsLag;
    _level += (targetLevel - _level) * bandsLag;
    final beatLag = targetBass > _beat
        ? math.min(1.0, step * 18.0)
        : math.min(1.0, step * 3.5);
    _beat += (targetBass - _beat) * beatLag;
    final screamLag = targetScream > _screamEnv
        ? math.min(1.0, step * 14.0)
        : math.min(1.0, step * 3.0);
    _screamEnv += (targetScream - _screamEnv) * screamLag;

    // Замедление и притихание на паузе — как slow/fade в tick() на ПК.
    final pauseEase = math.min(1.0, step * 1.4);
    _slow += ((playing ? 1.0 : 0.4) - _slow) * pauseEase;
    _fade += ((playing ? 1.0 : 0.88) - _fade) * pauseEase;

    // Лайк/дизлайк: короткий импульс яркости (pulseReaction в vibe.ts).
    if (widget.like != null && widget.like != _lastLike) {
      _impulse = 0.7;
    }
    _lastLike = widget.like;
    _impulse *= math.exp(-step * 2.2);

    // Время идёт с той же скоростью, что на ПК: без множителя 2.5.
    _time += step *
        widget.speed *
        _slow *
        (1.0 + _level * 0.45 + _beat * 0.25 + _screamEnv * 0.15);

    // Плавное перетекание 4-цветной палитры при смене трека.
    final targetPalette = _targetPalette();
    final k = math.min(1.0, step * 1.6);
    for (var i = 0; i < _paletteShown.length; i++) {
      _paletteShown[i] = Color.lerp(_paletteShown[i], targetPalette[i], k)!;
    }
    _frame.value++;
  }

  bool _onScroll(ScrollNotification n) {
    try {
      final obj = context.findRenderObject();
      if (obj is RenderBox && obj.attached && obj.hasSize) {
        final dy = obj.localToGlobal(Offset.zero).dy;
        final h = MediaQuery.of(context).size.height;
        final vis = dy < h && dy + obj.size.height > -80;
        if (vis != _visible) {
          _visible = vis;
          _applyTicker();
        }
      }
    } catch (_) {}
    return false;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopTimer?.cancel();
    _ticker?.dispose();
    if (!_vizReleased) {
      _vizReleased = true;
      unawaited(AudioVisualizerService.instance.release());
    }
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return widget.fallback ?? const SizedBox.expand();
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            // Шейдер дорогой: рисуем его в уменьшенном буфере и растягиваем.
            // Полное разрешение 1080×1500 на 24 fps давало просадки и лаги
            // интерфейса на средних GPU; мягкому blob-фону хватает ~480 px
            // по большей стороне, визуально разницы почти нет.
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;
            const maxSide = 320.0;
            final longest = w > h ? w : h;
            final scale =
                (longest > maxSide && longest > 0) ? (maxSide / longest) : 1.0;
            final sw = w * scale;
            final sh = h * scale;
            return AnimatedBuilder(
              animation: _frame,
              builder: (ctx, _) {
                final paint = SizedBox(
                  width: sw,
                  height: sh,
                  child: CustomPaint(
                    painter: _VibePainter(
                      program: _program!,
                      fragTime: _time,
                      palette: List<Color>.from(_paletteShown),
                      dark: widget.dark,
                      hue: _hue,
                      intensity: _intensityBase *
                          (1.0 + _level * 0.25 + _impulse * 0.3) *
                          _fade,
                      softness: _softness,
                      scale:
                          _scaleBase * (1.0 + _bass * 0.05 + _beat * 0.04),
                      rays: _raysBase *
                          (1.0 +
                              _level * 0.30 +
                              _beat * 0.35 +
                              _screamEnv * 0.25),
                      neon: _neonBase *
                          (1.0 +
                              _level * 0.30 +
                              _beat * 0.20 +
                              _screamEnv * 0.20),
                      bend: _bend,
                      energy: _level.clamp(0.0, 1.0),
                      beat: _beat.clamp(0.0, 1.0),
                      scream: _screamEnv.clamp(0.0, 1.0),
                      fxFire: _fxFire,
                    ),
                    size: Size(sw, sh),
                  ),
                );
                if (scale >= 0.999) return paint;
                // FittedBox даёт ребёнку свободные ограничения → шейдер
                // действительно рисуется в sw×sh и растягивается на hero.
                return ClipRect(
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: paint,
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _VibePainter extends CustomPainter {
  final ui.FragmentProgram program;
  final double fragTime;
  final List<Color> palette;
  final bool dark;
  final double hue;
  final double intensity;
  final double softness;
  final double scale;
  final double rays;
  final double neon;
  final double bend;
  final double energy;
  final double beat;
  final double scream;
  final double fxFire;

  _VibePainter({
    required this.program,
    required this.fragTime,
    required this.palette,
    required this.dark,
    required this.hue,
    required this.intensity,
    required this.softness,
    required this.scale,
    required this.rays,
    required this.neon,
    required this.bend,
    required this.energy,
    required this.beat,
    required this.scream,
    required this.fxFire,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final shader = program.fragmentShader();
    final bg = dark ? const Color(0xFF141A26) : const Color(0xFFF0F0F5);

    int i = 0;
    shader.setFloat(i++, size.width);
    shader.setFloat(i++, size.height);
    shader.setFloat(i++, fragTime);
    shader.setFloat(i++, hue);
    shader.setFloat(i++, bg.r);
    shader.setFloat(i++, bg.g);
    shader.setFloat(i++, bg.b);
    shader.setFloat(i++, intensity);
    shader.setFloat(i++, softness);
    shader.setFloat(i++, scale);
    shader.setFloat(i++, rays);
    shader.setFloat(i++, neon);
    shader.setFloat(i++, bend);
    shader.setFloat(i++, energy);
    shader.setFloat(i++, beat);
    shader.setFloat(i++, scream);
    shader.setFloat(i++, fxFire);
    // 4-цветная палитра (vec3 x4) — в конец, как объявлено в шейдере.
    for (var k = 0; k < 4; k++) {
      final c = k < palette.length
          ? palette[k]
          : HSLColor.fromColor(const Color(0xFF7C3AED))
              .withHue((k * 28.0) % 360)
              .toColor();
      shader.setFloat(i++, c.r);
      shader.setFloat(i++, c.g);
      shader.setFloat(i++, c.b);
    }

    canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width, size.height), Paint()..shader = shader);
    // Каждый кадр создаёт новый FragmentShader — без dispose копится GPU-
    // память, отсюда OOM и зависания после нескольких минут анимации.
    shader.dispose();
  }

  @override
  bool shouldRepaint(covariant _VibePainter old) =>
      fragTime != old.fragTime ||
      !listEquals(palette, old.palette) ||
      dark != old.dark ||
      hue != old.hue ||
      intensity != old.intensity ||
      softness != old.softness ||
      scale != old.scale ||
      rays != old.rays ||
      neon != old.neon ||
      bend != old.bend ||
      energy != old.energy ||
      beat != old.beat ||
      scream != old.scream ||
      fxFire != old.fxFire;
}
