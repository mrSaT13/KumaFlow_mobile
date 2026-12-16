import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'wave/wave_mood.dart';

/// V3 «Моя волна» — порт десктопного WebGL-движка vibe (domain warping +
/// fbm-шум + лучи + неон) под Flutter FragmentShader.
///
/// Источник: `C:\kumaflow-pc-new\src\features\wave\vibe-worker.js` (rev 27),
/// настройки — `vibe-wave-background.tsx`: палитра крутится под акцент
/// обложки/жанра, лайк греет оттенок, дизлайк холодит, огонь — только
/// жёстким жанрам. Звука-анализатора как в браузере нет: пульс считается
/// от BPM трека (как в танцующих блобах), энергия — из кеша фич.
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
  double _energyShown = 0.5;
  late List<Color> _paletteShown;

  List<Color> _targetPalette() {
    final p = widget.palette;
    if (p != null && p.length >= 4) return p.take(4).toList();
    final base = widget.accent ?? const Color(0xFF7C3AED);
    final hsl = HSLColor.fromColor(base);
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
    _energyShown = widget.energy.clamp(0.0, 1.0);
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
    // (0.22×) — фон плавно «дышит», но не замирает.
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
    // Цель ~20fps как targetFps движка на ПК. Важно: _lastTick обновляем
    // только когда реально рисуем новый кадр. Раньше он обновлялся каждый
    // vsync, dt всегда был ~16мс < 42мс, и кадры почти не обновлялись —
    // анимация замирала и дёргалась рывками.
    final last = _lastTick;
    if (last == null) {
      _lastTick = elapsed;
      return;
    }
    final dt = (elapsed - last).inMicroseconds / 1e6;
    if (dt < 0.048) return;
    _lastTick = elapsed;
    final active = _visible && _appActive;
    final speed = (widget.isPlaying ? widget.speed : widget.speed * 0.22) * 2.5;
    _time += dt.clamp(0.0, 0.05) * speed;
    final target = !active
        ? 0.04
        : (widget.isPlaying ? widget.energy.clamp(0.0, 1.0) : 0.20);
    _energyShown += (target - _energyShown) * (dt * 3).clamp(0.0, 1.0);
    // Плавное перетекание 4-цветной палитры при смене трека.
    final targetPalette = _targetPalette();
    final k = (dt * 1.6).clamp(0.0, 1.0);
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
            final scale = (longest > maxSide && longest > 0)
                ? (maxSide / longest)
                : 1.0;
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
                      accent: widget.accent,
                      palette: List<Color>.from(_paletteShown),
                      genre: widget.genre,
                      energy: _energyShown.clamp(0.0, 1.0),
                      bpm: widget.bpm.clamp(60.0, 200.0),
                      playing: widget.isPlaying,
                      dark: widget.dark,
                      like: widget.like,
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
  final Color? accent;
  final List<Color> palette;
  final String? genre;
  final double energy;
  final double bpm;
  final bool playing;
  final bool dark;
  final bool? like;

  _VibePainter({
    required this.program,
    required this.fragTime,
    required this.accent,
    required this.palette,
    required this.genre,
    required this.energy,
    required this.bpm,
    required this.playing,
    required this.dark,
    required this.like,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final shader = program.fragmentShader();

    // --- палитра: акцент + лайк/дизлайк + тёмная обложка (1в1 с ПК) ---
    const paletteHue = 0.895;
    const baseNeon = 0.85;
    double hueOffset = 0;
    final deg = _hexToHueDeg(accent);
    if (deg != null) hueOffset = _wrap01(deg / 360 - paletteHue);
    final darkCover = _isDarkCover(accent);
    double hueShift = 0;
    double neonMul = 1;
    double intMul = 1;
    double scaleMul = 1;
    if (like == true) {
      hueShift = 0.055;
      neonMul = 1.12;
      intMul = 1.1;
      scaleMul = 1.03;
    } else if (like == false) {
      hueShift = -0.105;
      neonMul = 0.7;
      intMul = 0.7;
      scaleMul = 0.93;
    }

    final mood = waveMoodForGenre(genre);
    final shape = _vibeShapeForMood(mood);

    // --- пульс от BPM по wall-clock (как в танцующих блобах) ---
    double beat = 0;
    if (playing) {
      final t = DateTime.now().millisecondsSinceEpoch / 1000.0;
      final phase = (t * bpm / 60.0) % 1.0;
      final s = math.sin(math.pi * phase);
      beat = (s * s).clamp(0.0, 1.0) * (0.35 + 0.65 * energy);
    } else {
      // На паузе — мягкий «дыхательный» пульс, чтобы фон не казался неподвижным.
      beat = 0.14 + 0.10 * (0.5 + 0.5 * math.sin(fragTime * 1.4));
    }

    final bg = dark ? const Color(0xFF141A26) : const Color(0xFFF0F0F5);

    int i = 0;
    shader.setFloat(i++, size.width);
    shader.setFloat(i++, size.height);
    shader.setFloat(i++, fragTime);
    shader.setFloat(i++, _wrap01(hueOffset + hueShift));
    shader.setFloat(i++, bg.r);
    shader.setFloat(i++, bg.g);
    shader.setFloat(i++, bg.b);
    shader.setFloat(
        i++, (dark ? 0.9 : 1.0) * intMul * (darkCover ? 0.55 : 1.0));
    shader.setFloat(i++, shape.softness);
    shader.setFloat(i++, scaleMul);
    shader.setFloat(i++, shape.rays);
    shader.setFloat(
        i++, baseNeon * shape.neonMul * neonMul * (darkCover ? 0.6 : 1.0));
    shader.setFloat(i++, shape.bend);
    shader.setFloat(i++, energy);
    shader.setFloat(i++, beat);
    shader.setFloat(i++, 0.0); // uScream - источника скрима нет
    shader.setFloat(i++, mood == WaveMood.fire ? 0.85 : 0.0);
    // 4-цветная палитра (vec3 x4) — в конец, как объявлено в шейдере.
    for (var k = 0; k < 4; k++) {
      final c = k < palette.length
          ? palette[k]
          : HSLColor.fromColor(accent ?? const Color(0xFF7C3AED))
              .withHue((HSLColor.fromColor(accent ?? const Color(0xFF7C3AED))
                          .hue +
                      k * 28.0) %
                  360)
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
      accent != old.accent ||
      !listEquals(palette, old.palette) ||
      genre != old.genre ||
      energy != old.energy ||
      bpm != old.bpm ||
      playing != old.playing ||
      dark != old.dark ||
      like != old.like;
}
