import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'dart:async';

import '../models/song.dart';
import '../providers/library_provider.dart';
import '../providers/player_provider.dart';
import '../services/kumaflow_brain/kumaflow_brain_bridge.dart';
import '../services/kumaflow_brain/kumaflow_brain_client.dart';
import '../services/kumaflow_brain/kumaflow_brain_catalog.dart';
import '../services/ml/audio_features_cache.dart';
import '../services/player_ui_settings_service.dart';
import '../services/wave_ai_comment.dart';
import '../services/wave_identity.dart';
import 'kumaflow_brain_catalog.dart';
import 'wave/kuma_wave_background.dart';
import 'wave/wave_mood.dart'
    show waveGenreColor, waveMoodForGenre, buildWaveTrio, defaultWaveTrio;

/// «Моя волна» в стиле Яндекс Музыки: большой blob-фон, крупная надпись,
/// капсула текущего трека, круглая play-кнопка, строка AI-комментария
/// (кешируется) и свайп-карусель капсул каталога KFB внизу.
///
/// Выключается в продвинутых настройках → «Волна как в Яндекс Музыке»:
/// тогда главная рисует прежний hero (KumaWave V1/V2/ПК).
class KumaYandexWaveHero extends StatefulWidget {
  final List<Song> songs;
  final VoidCallback onPlay;
  final VoidCallback? onShuffle;
  final VoidCallback? onCustomize;
  final bool isGenerating;
  /// Высота экрана под шапкой (от экрана главной): hero занимает её целиком,
  /// чтобы на первом экране не было видно «обреза» следующей секции.
  final double? viewportHeight;

  const KumaYandexWaveHero({
    super.key,
    required this.songs,
    required this.onPlay,
    this.onShuffle,
    this.onCustomize,
    this.isGenerating = false,
    this.viewportHeight,
  });

  @override
  State<KumaYandexWaveHero> createState() => _KumaYandexWaveHeroState();
}

class _KumaYandexWaveHeroState extends State<KumaYandexWaveHero> {
  List<BrainCatalogCard> _cards = const [];
  String? _busyCard;
  String? _commentForId;
  String _comment = '';
  bool _commentLoading = false;
  double _bpm = 120;
  double _energy = 0.55;
  String? _beatSongId;
  WaveSeed? _seed;
  Timer? _catalogRetry;
  int _catalogRetries = 0;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
    _loadSeed();
  }

  /// Сид волны («В стиле: артист» / «По треку: трек»): с сервера мозга,
  /// иначе локальный из prefs. Нужен для заголовка hero.
  Future<void> _loadSeed() async {
    WaveSeed? seed;
    try {
      final bridge = Provider.of<KumaFlowBrainBridge>(context, listen: false);
      if (bridge.isActive && !bridge.isOfflineNow) {
        seed = await bridge
            .fetchWaveSeed()
            .timeout(const Duration(seconds: 4));
      }
    } catch (_) {}
    seed ??= await readWaveSeed();
    if (!mounted) return;
    setState(() => _seed = seed);
  }

  String _heroTitle(PlayerProvider player) {
    final q = (player.currentQueueName ?? '').trim();
    String raw = '';
    if (q.startsWith('В стиле:') || q.startsWith('По треку:')) {
      raw = q;
    } else if (q.isEmpty || isWavePlaylistName(q)) {
      raw = seedLabel(_seed);
    }
    if (raw.isEmpty) return 'Моя волна';
    if (raw.startsWith('В стиле:')) {
      final name = raw.substring('В стиле:'.length).trim();
      return name.isEmpty ? 'Моя волна' : 'Моя волна по артисту: $name';
    }
    if (raw.startsWith('По треку:')) {
      final name = raw.substring('По треку:'.length).trim();
      return name.isEmpty ? 'Моя волна' : 'Моя волна по треку: $name';
    }
    return raw;
  }

  @override
  void didUpdateWidget(KumaYandexWaveHero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.songs.isEmpty && widget.songs.isNotEmpty) _loadCatalog();
  }

  Future<void> _loadCatalog() async {
    KumaFlowBrainBridge? bridge;
    try {
      bridge = Provider.of<KumaFlowBrainBridge>(context, listen: false);
    } catch (_) {
      return;
    }
    if (!bridge.isActive || bridge.isOfflineNow) {
      _scheduleCatalogRetry();
      return;
    }
    try {
      final cat = await bridge.fetchCatalog();
      if (!mounted) return;
      final cards = <BrainCatalogCard>[];
      if (cat != null) {
        for (final s in cat.sections) {
          for (final c in s.cards) {
            if (c.ready) cards.add(c);
            if (cards.length >= 16) break;
          }
          if (cards.length >= 16) break;
        }
      }
      if (cards.isNotEmpty) {
        setState(() => _cards = cards);
      } else {
        _scheduleCatalogRetry();
      }
    } catch (_) {
      _scheduleCatalogRetry();
    }
  }

  void _retryCatalogNow() {
    _catalogRetry?.cancel();
    _catalogRetries = 0;
    _loadCatalog();
  }

  /// Каталог KumaFlow Brain мог не ответить на старте (сеть/VPN/мозг ещё
  /// поднимается) — пробуем ещё пару раз, чтобы капсулы появились.
  void _scheduleCatalogRetry() {
    if (!mounted || _cards.isNotEmpty || _catalogRetries >= 3) return;
    _catalogRetries++;
    _catalogRetry?.cancel();
    _catalogRetry = Timer(const Duration(seconds: 20), () {
      if (mounted) _loadCatalog();
    });
  }

  @override
  void dispose() {
    _catalogRetry?.cancel();
    super.dispose();
  }

  void _maybeLoadComment(Song? song) {
    if (song == null) return;
    if (_commentForId == song.id) return;
    _commentForId = song.id;
    _comment = '';
    _commentLoading = true;
    final id = song.id;
    final genre = song.genre;
    // LLM берём у мозга, если он подключён (иначе локальный AI внутри сервиса).
    KumaFlowBrainClient? brain;
    try {
      brain = Provider.of<KumaFlowBrainBridge>(context, listen: false).client;
    } catch (_) {}
    Future.microtask(() async {
      final text = await WaveAiCommentService.instance.getComment(
        trackId: id,
        title: song.title,
        artist: song.artist ?? '',
        genre: genre,
        brain: brain,
      );
      if (!mounted || _commentForId != id) return;
      setState(() {
        _comment = text;
        _commentLoading = false;
      });
    });
  }

  void _loadBeat(String? songId) {
    if (songId == null || songId.isEmpty || songId == _beatSongId) return;
    _beatSongId = songId;
    AudioFeaturesCache().getCached(songId).then((f) {
      if (!mounted) return;
      setState(() {
        _bpm = (f?.bpm ?? 120).clamp(60.0, 200.0);
        _energy = (f?.energy ?? 0.55).clamp(0.0, 1.0);
      });
    });
  }

  Future<void> _playCard(BrainCatalogCard card) async {
    if (_busyCard != null) return;
    setState(() => _busyCard = card.id);
    try {
      await launchBrainCatalogCard(context, card);
    } finally {
      if (mounted) setState(() => _busyCard = null);
    }
  }

  Color _accentFor(List<Song> songs) {
    final genres = songs.map((s) => s.genre).whereType<String>();
    if (genres.isEmpty) return const Color(0xFF7C3AED);
    final freq = <String, int>{};
    for (final g in genres) {
      final k = g.toLowerCase();
      freq[k] = (freq[k] ?? 0) + 1;
    }
    final top = (freq.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value)))
        .first
        .key;
    return waveGenreColor(top);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = _accentFor(widget.songs);
    final size = MediaQuery.of(context).size;
    final isLandscape = size.width > size.height;
    // Полноэкранный hero: на всю ширину, высота — большая часть экрана.
    // Раньше была карточка с полями 12px и высотой 52% — теперь край в край,
    // а лучи/анимация получают всё пространство.
    final cardHeight = isLandscape
        ? (size.height * 0.9).clamp(260.0, 420.0)
        : (widget.viewportHeight != null && widget.viewportHeight! > 240
            ? widget.viewportHeight!
            : (size.height * 0.64).clamp(430.0, 680.0));

    return Consumer<PlayerProvider>(
      builder: (context, player, _) {
        final cur = player.currentSong;
        final waveSongs = widget.songs;
        final inWave = cur != null && waveSongs.any((s) => s.id == cur.id);
        final commentSong = (inWave ? cur : null) ??
            (waveSongs.isNotEmpty ? waveSongs.first : null);
        _maybeLoadComment(commentSong);
        if (commentSong != null) _loadBeat(commentSong.id);
        final isThisWavePlaying = isWavePlayingNow(
          isPlaying: player.isPlaying,
          currentSongId: cur?.id,
          heroIds: [for (final s in waveSongs) s.id],
          queueName: player.currentQueueName,
        );

        // Капсулы настроений: из каталога KumaFlow Brain, а если он
        // недоступен/пуст — встроенный набор, чтобы дуга была всегда.
        final arcBubbles = <_ArcBubble>[
          for (final c in _cards.take(5))
            _ArcBubble(
              title: c.title,
              c1: _hslColor(c.paletteFrom, 220),
              c2: _hslColor(c.paletteTo, 268),
              busy: _busyCard == c.id,
              onTap: () => _playCard(c),
            ),
        ];
        if (arcBubbles.isEmpty) {
          arcBubbles.addAll(<_ArcBubble>[
            _ArcBubble(
              title: 'Моя волна',
              c1: const Color(0xFF7C3AED),
              c2: const Color(0xFF2563EB),
              onTap: widget.onPlay,
            ),
            _ArcBubble(
              title: 'Счастливое',
              c1: const Color(0xFF22C55E),
              c2: const Color(0xFF0EA5E9),
              onTap: widget.onShuffle ?? widget.onPlay,
            ),
            _ArcBubble(
              title: 'Спокойное',
              c1: const Color(0xFF0EA5E9),
              c2: const Color(0xFF1E3A8A),
              onTap: widget.onCustomize ?? widget.onPlay,
            ),
            _ArcBubble(
              title: 'Грустное',
              c1: const Color(0xFF16A34A),
              c2: const Color(0xFF065F46),
              onTap: widget.onCustomize ?? widget.onPlay,
            ),
            _ArcBubble(
              title: 'Бодрое',
              c1: const Color(0xFFF97316),
              c2: const Color(0xFFDB2777),
              onTap: widget.onShuffle ?? widget.onPlay,
            ),
          ]);
        }

        return Container(
          margin: EdgeInsets.zero,
          height: cardHeight,
          clipBehavior: Clip.antiAlias,
          decoration: const BoxDecoration(color: Color(0xFF0B0B12)),
          child: Stack(
            children: [
              // Живой blob-фон (V3/шейдер), v1 — статичный градиент.
              Positioned.fill(
                child: ValueListenableBuilder<String>(
                  valueListenable:
                      PlayerUiSettingsService().homeMyWaveVariantNotifier,
                  builder: (_, variant, __) {
                    if (variant == 'v1') {
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            center: const Alignment(-0.2, -0.4),
                            radius: 1.2,
                            colors: [
                              accent.withValues(alpha: 0.95),
                              const Color(0xFF4C1D95),
                              const Color(0xFF05050A),
                            ],
                          ),
                        ),
                      );
                    }
                    // Не фрагментный шейдер: fbm-шейдер на средних GPU давал
                    // 3–5 fps («слайд-шоу»). Градиентные блобы (V2-пайплайн)
                    // аппаратно дешёвые и идут плавно.
                    return KumaWaveBackground(
                      alive: true,
                      playing: player.isPlaying,
                      dark: true,
                      trio: buildWaveTrio(accent, true) ?? defaultWaveTrio,
                      mood: waveMoodForGenre(commentSong?.genre),
                      enabledFx: PlayerUiSettingsService().getWaveFxEnabled(),
                    );
                  },
                ),
              ),
              // Затемнение сверху/снизу для читаемости текста.
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.45),
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.62),
                      ],
                      stops: const [0, 0.45, 1],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 190),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Builder(
                            builder: (_) {
                              final heroTitle = _heroTitle(player);
                              return Text(
                                heroTitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: heroTitle.length > 22 ? 21 : 28,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.8,
                                  height: 1.08,
                                ),
                              );
                            },
                          ),
                        ),
                        if (widget.onCustomize != null)
                          GestureDetector(
                            onTap: widget.onCustomize,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 7),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.tune_rounded,
                                      color: Colors.white, size: 15),
                                  SizedBox(width: 5),
                                  Text('Настроить',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 12)),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    const Spacer(),
                    const SizedBox(height: 12),
                    Center(
                      child: GestureDetector(
                        onTap: isThisWavePlaying
                            ? player.pause
                            : widget.onPlay,
                        child: Container(
                          width: 72,
                          height: 72,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 12,
                                  offset: Offset(0, 4)),
                            ],
                          ),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            child: widget.isGenerating
                                ? const SizedBox(
                                    key: ValueKey('gen'),
                                    width: 30,
                                    height: 30,
                                    child: Center(
                                      child: CircularProgressIndicator(
                                          strokeWidth: 3,
                                          color: Colors.black),
                                    ),
                                  )
                                : Icon(
                                    isThisWavePlaying
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    key: ValueKey(isThisWavePlaying),
                                    color: Colors.black,
                                    size: 40,
                                  ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.auto_awesome_rounded,
                              color: Colors.white, size: 14),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _commentLoading || _comment.isEmpty
                                ? 'AI подбирает комментарий…'
                                : _comment,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.82),
                              fontSize: 12,
                              height: 1.25,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (!isDark) const SizedBox.shrink(),
                  ],
                ),
              ),
              // Подпись источника: серверные капсулы (каталог KumaFlow Brain)
              // или встроенный локальный набор. Локальный можно обновить тапом.
              Positioned(
                left: 0,
                right: 0,
                bottom: 246,
                child: Center(
                  child: GestureDetector(
                    onTap: _cards.isEmpty ? _retryCatalogNow : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.10)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _cards.isEmpty
                                ? Icons.offline_bolt_rounded
                                : Icons.auto_awesome_rounded,
                            size: 11,
                            color: _cards.isEmpty
                                ? Colors.white54
                                : const Color(0xFF8BE9FD),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _cards.isEmpty
                                ? 'Локальный набор · обновить из KumaFlow Brain'
                                : 'Капсулы из KumaFlow Brain',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Круговой «полукруг» типов волны (как в Yandex Music): пузыри
              // стоят дугой у нижнего края, крайние мягко уходят за экран.
              if (arcBubbles.isNotEmpty)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 240,
                  child: _WaveArcCards(items: arcBubbles),
                ),
            ],
          ),
        );
      },
    );
  }

  static Color _hsl(String raw, double fallbackHue) =>
      _hslColor(raw, fallbackHue);
}

/// Цвет из `hsl(...)`/hex с запасным оттенком. Вынесено на верхний уровень,
/// чтобы пользоваться и в дуге пузырей.
Color _hslColor(String raw, double fallbackHue) {
  try {
    final m = RegExp(r'hsl\(\s*([\d.]+)\s*,\s*([\d.]+)%\s*,\s*([\d.]+)%')
        .firstMatch(raw.toLowerCase());
    if (m != null) {
      return HSLColor.fromAHSL(
        1,
        double.parse(m.group(1)!) % 360,
        (double.parse(m.group(2)!) / 100).clamp(0.0, 1.0),
        (double.parse(m.group(3)!) / 100).clamp(0.0, 1.0),
      ).toColor();
    }
    final hex = raw.replaceFirst('#', '').trim();
    if (hex.length == 6) return Color(int.parse('FF$hex', radix: 16));
  } catch (_) {}
  return HSLColor.fromAHSL(1, fallbackHue, 0.55, 0.45).toColor();
}

/// Пузыри типов волны дугой у нижнего края hero — ближе к референсу:
/// крупные перекрывающиеся круглые блобы, центральные больше, крайние ниже
/// и уходят за край экрана, сверху «вылезают» объёмные эмодзи-глифы.
class _ArcBubble {
  final String title;
  final Color c1;
  final Color c2;
  final VoidCallback onTap;
  final bool busy;
  const _ArcBubble({
    required this.title,
    required this.c1,
    required this.c2,
    required this.onTap,
    this.busy = false,
  });
}

class _WaveArcCards extends StatelessWidget {
  final List<_ArcBubble> items;
  const _WaveArcCards({required this.items});

  static const Map<String, IconData> _icons = {
    'счаст': Icons.wb_sunny_rounded,
    'радост': Icons.celebration_rounded,
    'весн': Icons.local_florist_rounded,
    'груст': Icons.umbrella_rounded,
    'печал': Icons.water_drop_rounded,
    'дожд': Icons.umbrella_rounded,
    'спокой': Icons.nightlight_round,
    'тих': Icons.spa_rounded,
    'энерг': Icons.bolt_rounded,
    'бодр': Icons.local_fire_department_rounded,
    'танц': Icons.music_note_rounded,
    'любов': Icons.favorite_rounded,
    'дорог': Icons.directions_car_rounded,
    'путь': Icons.route_rounded,
    'русск': Icons.language_rounded,
    'вечер': Icons.wb_twilight_rounded,
    'ноч': Icons.dark_mode_rounded,
    'утр': Icons.wb_sunny_rounded,
    'зим': Icons.ac_unit_rounded,
    'лет': Icons.waves_rounded,
    'работ': Icons.center_focus_strong_rounded,
    'фокус': Icons.headphones_rounded,
    'волна': Icons.waves_rounded,
  };

  IconData _iconFor(String title) {
    final t = title.toLowerCase();
    for (final e in _icons.entries) {
      if (t.contains(e.key)) return e.value;
    }
    return Icons.graphic_eq_rounded;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final w = constraints.maxWidth;
        final list = items.take(5).toList();
        final n = list.length;
        if (n == 0) return const SizedBox.shrink();
        // Крупные блобы: центральный ~45% ширины, крайние меньше.
        final base = (w * 0.42).clamp(120.0, 190.0);
        final sizes = <double>[
          for (var i = 0; i < n; i++)
            (base - (i - (n - 1) / 2).abs() * base * 0.16)
                .clamp(base * 0.58, base),
        ];
        final overlap = base * 0.22;
        var total = -overlap * (n - 1);
        for (final s in sizes) {
          total += s;
        }
        var x = (w - total) / 2;
        // Рисуем от краёв к центру, чтобы центральный блоб был сверху.
        final order = List<int>.generate(n, (i) => i)
          ..sort((a, b) => (b - (n - 1) / 2).abs().compareTo(
              (a - (n - 1) / 2).abs()));
        final positioned = <int, Widget>{};
        final xs = <double>[];
        for (var i = 0; i < n; i++) {
          xs.add(x);
          x += sizes[i] - overlap;
        }
        for (final i in order) {
          final s = sizes[i];
          final rel = i - (n - 1) / 2;
          // Центр выше, края ниже — дуга; крайние мягко уходят за экран.
          final dy = rel.abs() * rel.abs() * base * 0.10;
          final item = list[i];
          final busy = item.busy;
          final c1 = item.c1;
          final c2 = item.c2;
          positioned[i] = Positioned(
            left: xs[i],
            bottom: 2 - dy,
            width: s,
            height: s,
            child: GestureDetector(
              onTap: item.onTap,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Блоб: радиальный градиент + мягкое свечение.
                  Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        center: const Alignment(-0.25, -0.45),
                        radius: 1.05,
                        colors: [
                          c1,
                          Color.lerp(c1, c2, 0.55)!,
                          const Color(0xFF120018),
                        ],
                        stops: const [0.0, 0.55, 1.0],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: c1.withValues(alpha: 0.42),
                          blurRadius: 26,
                          spreadRadius: 1,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                  ),
                  // Объёмная иконка сверху, вылезает за пузырь (без эмодзи).
                  Positioned(
                    top: -s * 0.18,
                    left: s * 0.22,
                    right: s * 0.22,
                    child: Transform.rotate(
                      angle: (i - (n - 1) / 2) * 0.06,
                      child: Icon(
                        _iconFor(item.title),
                        size: s * 0.34,
                        color: Colors.white.withValues(alpha: 0.96),
                        shadows: const [
                          Shadow(
                            color: Colors.black54,
                            blurRadius: 14,
                            offset: Offset(0, 6),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Подпись внутри, у нижнего края блоба.
                  Positioned(
                    left: s * 0.12,
                    right: s * 0.12,
                    bottom: s * 0.13,
                    child: Text(
                      item.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: (s * 0.095).clamp(11.0, 14.0),
                        fontWeight: FontWeight.w800,
                        height: 1.12,
                        shadows: const [
                          Shadow(
                            color: Colors.black87,
                            blurRadius: 8,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (busy)
                    const Positioned(
                      top: 10,
                      right: 10,
                      child: SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        }
        return Stack(
          clipBehavior: Clip.none,
          children: [for (final i in order) positioned[i]!],
        );
      },
    );
  }
}
