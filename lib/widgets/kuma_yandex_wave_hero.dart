import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:palette_generator/palette_generator.dart';
import 'dart:async';

import '../models/song.dart';
import '../providers/library_provider.dart';
import '../providers/player_provider.dart';
import '../services/kumaflow_brain/kumaflow_brain_bridge.dart';
import '../services/kumaflow_brain/kumaflow_brain_card_cache.dart';
import '../services/kumaflow_brain/kumaflow_brain_client.dart';
import '../services/kumaflow_brain/kumaflow_brain_catalog.dart';
import '../services/kumaflow_brain/kumaflow_brain_mapper.dart';
import '../services/kumaflow_brain/kumaflow_brain_wave_resolver.dart';
import '../services/subsonic_service.dart';
import '../services/ml_service.dart';
import '../services/ml/audio_features_cache.dart';
import '../services/player_ui_settings_service.dart';
import '../services/wave_ai_comment.dart';
import '../services/wave_identity.dart';
import 'kumaflow_brain_catalog.dart';
import 'wave/kuma_wave_background.dart';
import 'vibe_wave_background.dart';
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

  /// V_K Vibe: альтернативная раскладка главной — большой Play-пилл, пилюли
  /// и карточки «Капсулы настроения» снизу (взаимоисключающе с обычной).
  final bool vibeLayout;

  const KumaYandexWaveHero({
    super.key,
    required this.songs,
    required this.onPlay,
    this.onShuffle,
    this.onCustomize,
    this.isGenerating = false,
    this.viewportHeight,
    this.vibeLayout = false,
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
  bool _prefetching = false;
  static final Map<String, List<Color>> _coverPaletteCache = {};
  static final Set<String> _paletteLoading = {};
  List<Color>? _coverPalette;
  String? _coverPaletteSongId;
  bool _preloadedWaveColors = false;
  Timer? _trackMetaDebounce;
  String? _trackMetaSongId;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
    _loadSeed();
    WidgetsBinding.instance.addPostFrameCallback((_) => _preloadWaveColors());
  }

  /// Сид волны («В стиле: артист» / «По треку: трек»): с сервера мозга,
  /// иначе локальный из prefs. Нужен для заголовка hero.
  Future<void> _loadSeed() async {
    WaveSeed? seed;
    try {
      final bridge = Provider.of<KumaFlowBrainBridge>(context, listen: false);
      if (bridge.isActive && !bridge.isOfflineNow) {
        seed = await bridge.fetchWaveSeed().timeout(const Duration(seconds: 4));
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

  /// Реальный цвет обложки без «вытягивания» в яркий случайный оттенок:
  /// чёрный/серый остаётся нейтральным, янтарный/неоново-красный — как есть.
  Color _normalizeCoverColor(Color c) {
    final hsl = HSLColor.fromColor(c);
    if (hsl.saturation < 0.16) {
      // Чёрный чуть приподнимаем до «чернильного», иначе на тёмном фоне
      // он полностью сливается с фоном.
      final l = hsl.lightness.clamp(0.06, 0.93).toDouble();
      return HSLColor.fromAHSL(1, hsl.hue, 0.0, l).toColor();
    }
    final s = hsl.saturation.clamp(0.22, 1.0).toDouble();
    final l = hsl.lightness.clamp(0.16, 0.84).toDouble();
    return hsl.withSaturation(s).withLightness(l).toColor();
  }

  bool _colorClose(Color a, Color b) {
    final ha = HSLColor.fromColor(a);
    final hb = HSLColor.fromColor(b);
    final dL = (ha.lightness - hb.lightness).abs();
    final aNeutral = ha.saturation < 0.16;
    final bNeutral = hb.saturation < 0.16;
    if (aNeutral && bNeutral) return dL < 0.12;
    if (aNeutral != bNeutral) return false;
    final rawDh = (ha.hue - hb.hue).abs() % 360;
    final dh = rawDh > 180 ? 360 - rawDh : rawDh;
    return dh < 20 && dL < 0.20 && (ha.saturation - hb.saturation).abs() < 0.35;
  }

  /// Собираем ровно 4 цвета для градиентной анимации: реальные цвета обложки
  /// (включая чёрный/тёмный и насыщенный янтарный/неоново-красный), а
  /// недостающие добираем соседними оттенками от базового цвета.
  List<Color> _completePalette(List<Color> raw, Color themeAccent) {
    final out = <Color>[];
    for (final c in raw) {
      final n = _normalizeCoverColor(c);
      if (!out.any((e) => _colorClose(e, n))) out.add(n);
      if (out.length >= 4) break;
    }
    if (out.isEmpty) out.add(_normalizeCoverColor(themeAccent));
    final seed = out.first;
    final hsl = HSLColor.fromColor(seed);
    final neutral = hsl.saturation < 0.16;
    const hueShifts = [24.0, -34.0, 52.0, 12.0, -20.0, 70.0, -60.0];
    int step = 0;
    while (out.length < 4 && step < 16) {
      Color c;
      if (neutral) {
        // Для чёрной/тёмно-серой обложки даём диапазон графита и серебра,
        // чтобы чёрный не растворялся в тёмном фоне шейдера.
        const darkSteps = [0.22, 0.38, 0.58];
        final l = hsl.lightness < 0.30
            ? darkSteps[step % darkSteps.length]
            : (hsl.lightness + 0.12 * (step + 1));
        c = HSLColor.fromAHSL(1, hsl.hue, 0.0, l.clamp(0.06, 0.94).toDouble())
            .toColor();
      } else {
        final shift = hueShifts[step % hueShifts.length];
        final lDelta = (step.isEven ? -0.06 : 0.08) * ((step ~/ 2) + 1);
        final l = (hsl.lightness + lDelta).clamp(0.22, 0.78).toDouble();
        c = _normalizeCoverColor(
            hsl.withHue((hsl.hue + shift) % 360).withLightness(l).toColor());
      }
      if (!out.any((e) => _colorClose(e, c))) out.add(c);
      step++;
    }
    while (out.length < 4) {
      out.add(out.last);
    }
    return out;
  }

  Future<List<Color>?> _ensureCoverPalette(
    String cover,
    Color themeAccent,
    SubsonicService subsonic,
  ) async {
    final cached = _coverPaletteCache[cover];
    if (cached != null) return cached;
    if (_paletteLoading.contains(cover)) return null;
    _paletteLoading.add(cover);
    try {
      final url = subsonic.getCoverArtUrl(cover, size: 200);
      if (url.isEmpty) return null;
      final pg = await PaletteGenerator.fromImageProvider(
        NetworkImage(url),
        size: const Size(48, 48),
        maximumColorCount: 8,
        filters: const [],
      ).timeout(const Duration(seconds: 6));
      final cands = <Color>[];
      void add(Color? c, {bool force = false}) {
        if (c == null) return;
        if (!force) {
          final hsl = HSLColor.fromColor(c);
          // Мягкий аналог полезного фильтра: не тащим в волну почти-белые
          // блики/фон (но доминанту обложки оставляем даже белую).
          if (hsl.lightness >= 0.94 && hsl.saturation < 0.12) return;
        }
        cands.add(c);
      }

      // Доминанта (в т.ч. чёрный фон) + фактические свотчи обложки по
      // населённости, затем категории: чёрный/янтарный/неоновый не теряются.
      add(pg.dominantColor?.color, force: true);
      for (final pc in pg.paletteColors.take(16)) {
        add(pc.color);
      }
      add(pg.vibrantColor?.color);
      add(pg.darkVibrantColor?.color);
      add(pg.lightVibrantColor?.color);
      add(pg.darkMutedColor?.color);
      add(pg.mutedColor?.color);
      add(pg.lightMutedColor?.color);

      if (cands.isEmpty) return null;
      final distinct = <Color>[];
      for (final c in cands) {
        final n = _normalizeCoverColor(c);
        if (!distinct.any((e) => _colorClose(e, n))) distinct.add(n);
        if (distinct.length >= 4) break;
      }
      if (distinct.isEmpty) return null;
      final palette = _completePalette(distinct, themeAccent);
      _coverPaletteCache[cover] = palette;
      if (_coverPaletteCache.length > 80) {
        _coverPaletteCache.remove(_coverPaletteCache.keys.first);
      }
      return palette;
    } catch (_) {
      return null;
    } finally {
      _paletteLoading.remove(cover);
    }
  }

  void _maybeLoadCoverPalette(Song? song, Color themeAccent) {
    if (song == null) return;
    if (_coverPaletteSongId == song.id) return;
    _coverPaletteSongId = song.id;
    _coverPalette = null;
    final cover = (song.coverArt ?? '').trim();
    if (cover.isEmpty) return;
    final cached = _coverPaletteCache[cover];
    if (cached != null) {
      if (mounted) {
        setState(() => _coverPalette = cached);
      } else {
        _coverPalette = cached;
      }
      return;
    }
    SubsonicService? subsonic;
    try {
      subsonic = Provider.of<SubsonicService>(context, listen: false);
    } catch (_) {
      return;
    }
    final songId = song.id;
    unawaited(_ensureCoverPalette(cover, themeAccent, subsonic).then((pal) {
      if (pal != null && mounted && _coverPaletteSongId == songId) {
        setState(() => _coverPalette = pal);
      }
    }));
  }

  /// Заранее грузим палитры обложек волны в фоне (по одной, с паузой), чтобы
  /// при переключении треков цвет менялся плавно и без задержки.
  void _preloadWaveColors() {
    if (_preloadedWaveColors || !mounted || widget.songs.isEmpty) return;
    _preloadedWaveColors = true;
    final theme = Theme.of(context).colorScheme.primary;
    SubsonicService subsonic;
    try {
      subsonic = Provider.of<SubsonicService>(context, listen: false);
    } catch (_) {
      return;
    }
    final covers = <String>[];
    for (final s in widget.songs) {
      final c = (s.coverArt ?? '').trim();
      if (c.isNotEmpty && !covers.contains(c)) covers.add(c);
      if (covers.length >= 10) break;
    }
    unawaited(() async {
      for (final cover in covers) {
        if (!mounted) return;
        if (_coverPaletteCache.containsKey(cover)) continue;
        await Future.delayed(const Duration(milliseconds: 600));
        await _ensureCoverPalette(cover, theme, subsonic);
      }
    }());
  }

  /// 4 цвета волны под текущий трек:
  /// 1) палитра обложки (PaletteGenerator, до 3 разных оттенков);
  /// 2) иначе цвет жанра из словаря волны;
  /// 3) иначе детерминированный «рандом» по id трека;
  /// 4) четвёртый цвет — похожий сосед, подтянутый к акценту темы.
  List<Color> _paletteForTrack(
      Song? cur, List<Song> fallback, Color themeAccent) {
    if (cur != null) {
      if (_coverPalette != null && _coverPaletteSongId == cur.id) {
        return _coverPalette!;
      }
      final cover = (cur.coverArt ?? '').trim();
      final cached = cover.isNotEmpty ? _coverPaletteCache[cover] : null;
      if (cached != null) return cached;
      final g = (cur.genre ?? '').trim();
      Color base;
      if (g.isNotEmpty) {
        base = waveGenreColor(g);
      } else {
        final h = (cur.id.hashCode.abs() % 360).toDouble();
        base = HSLColor.fromAHSL(1, h, 0.65, 0.52).toColor();
      }
      return _completePalette([base], themeAccent);
    }
    return _completePalette([_accentFor(fallback)], themeAccent);
  }

  @override
  void didUpdateWidget(KumaYandexWaveHero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.songs.isEmpty && widget.songs.isNotEmpty) {
      _loadCatalog();
      _preloadedWaveColors = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _preloadWaveColors());
    }
  }

  Future<void> _loadCatalog() async {
    KumaFlowBrainBridge? bridge;
    try {
      bridge = Provider.of<KumaFlowBrainBridge>(context, listen: false);
    } catch (_) {
      return;
    }
    if (!bridge.isActive) {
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
        unawaited(_prefetchCardsGradually());
      } else {
        _scheduleCatalogRetry();
      }
    } catch (_) {
      _scheduleCatalogRetry();
    }
  }

  /// Постепенная фоновая загрузка очередей капсул в кеш: по одной, с паузой,
  /// мимо общей полосы волны (не блокирует тап пользователя). Уже свежие
  /// (или закешированные на 24ч) пропускаем.
  Future<void> _prefetchCardsGradually() async {
    if (_prefetching || _cards.isEmpty) return;
    _prefetching = true;
    try {
      final cards = List<BrainCatalogCard>.from(_cards);
      for (final card in cards) {
        if (!mounted) return;
        if (await BrainCardCache.instance.isFresh(card.id)) continue;
        await Future.delayed(const Duration(seconds: 6));
        if (!mounted) return;
        KumaFlowBrainBridge? bridge;
        SubsonicService? subsonic;
        try {
          bridge = Provider.of<KumaFlowBrainBridge>(context, listen: false);
          subsonic = Provider.of<SubsonicService>(context, listen: false);
        } catch (_) {
          return;
        }
        final client = bridge.client;
        if (!bridge.isActive || bridge.isOfflineNow || client == null) {
          await Future.delayed(const Duration(seconds: 20));
          continue;
        }
        try {
          final res = await client
              .waveContinue(
                userId: bridge.settings.userId,
                queue: const [],
                count: 20,
                settings: card.settings,
                cardId: card.cardId,
                decade: card.decade,
                playlistName: card.playlistName,
                baseSeed: card.baseSeed,
                rebuildReason: 'settings_change',
                changeReason: 'catalog_prefetch',
                device: bridge.ownDeviceId,
              )
              .timeout(const Duration(seconds: 60));
          final tracks = KumaFlowBrainMapper.parseWaveTracks(res);
          if (tracks.isNotEmpty) {
            final resolved = await KumaFlowBrainWaveResolver(subsonic)
                .resolve(tracks, maxTracks: 30);
            final songs = resolved.found.map((r) => r.song).toList();
            if (songs.length >= 5) {
              await BrainCardCache.instance.write(card.id, songs);
              debugPrint(
                  '[Cards] prefetched "${card.title}" -> ${songs.length}');
            } else {
              debugPrint('[Cards] prefetch "${card.title}" -> '
                  '${songs.length} (too few, not cached)');
            }
          }
        } catch (e) {
          debugPrint('[Cards] prefetch "${card.title}" failed: $e');
        }
        await Future.delayed(const Duration(seconds: 8));
      }
    } finally {
      _prefetching = false;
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
    _trackMetaDebounce?.cancel();
    super.dispose();
  }

  /// Дебаунс метаданных трека: при быстром переключении не дёргаем LLM,
  /// BPM-кэш и PaletteGenerator для каждого пропущенного трека — грузим
  /// только тот, на котором пользователь остановился.
  void _scheduleTrackMeta(Song? song, Color themeAccent) {
    if (song == null) return;
    if (_trackMetaSongId == song.id) return;
    _trackMetaSongId = song.id;
    _trackMetaDebounce?.cancel();
    _trackMetaDebounce = Timer(const Duration(milliseconds: 240), () {
      if (!mounted) return;
      _loadBeat(song.id);
      _maybeLoadComment(song);
      _maybeLoadCoverPalette(song, themeAccent);
    });
  }

  void _maybeLoadComment(Song? song) {
    if (song == null) return;
    if (_commentForId == song.id) return;
    _commentForId = song.id;
    _comment = '';
    _commentLoading = true;
    if (mounted) {
      setState(() {});
    }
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
    if (_busyCard != null) {
      debugPrint('[Cards] ignored tap "${card.title}": busy=$_busyCard');
      return;
    }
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
    final themeAccent = Theme.of(context).colorScheme.primary;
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
    // Компактные капсулы волны: меньше и аккуратнее прежних крупных шаров.
    final arcByW = size.width * 0.31;
    final arcByH = cardHeight * 0.24;
    final arcMaxD = (arcByW < arcByH ? arcByW : arcByH).clamp(92.0, 132.0);
    final arcH = arcMaxD + 48;
    final bottomPad = arcMaxD + 40;

    // Selector вместо Consumer: PlayerProvider уведомляет каждые 500мс о
    // позиции трека; перестраиваем hero только при смене трека/play-pause/
    // имени очереди — иначе весь hero (и капсулы) перерисовывался дважды в
    // секунду и интерфейс периодически подтормаживал.
    return Selector<PlayerProvider, String>(
      selector: (_, p) =>
          '${p.currentSong?.id ?? ''}|${p.isPlaying ? '1' : '0'}|'
          '${p.currentQueueName ?? ''}',
      builder: (context, _, __) {
        final player = context.read<PlayerProvider>();
        final cur = player.currentSong;
        final waveSongs = widget.songs;
        final inWave = cur != null && waveSongs.any((s) => s.id == cur.id);
        // Комментарий/бит — под реально играющий трек, если это волна
        // (включая капсульную очередь с «Моя волна»), а не под первый трек hero.
        final inWaveQueue = isWavePlaylistName(player.currentQueueName);
        final commentSong = (cur != null && (inWave || inWaveQueue))
            ? cur
            : (cur ?? (waveSongs.isNotEmpty ? waveSongs.first : null));
        _scheduleTrackMeta(commentSong, themeAccent);
        final palette =
            _paletteForTrack(commentSong, widget.songs, themeAccent);
        final accent = palette.first;
        final isThisWavePlaying = isWavePlayingNow(
          isPlaying: player.isPlaying,
          currentSongId: cur?.id,
          heroIds: [for (final s in waveSongs) s.id],
          queueName: player.currentQueueName,
        );

        // Капсулы настроений: из каталога KumaFlow Brain, а если он
        // недоступен/пуст — встроенный набор, чтобы дуга была всегда.
        final arcBubbles = <_ArcBubble>[
          for (final c in _cards.take(16))
            _ArcBubble(
              title: c.title,
              subtitle: c.subtitle,
              iconCode: c.icon,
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
              subtitle: 'Персональный поток',
              iconCode: 'wave',
              c1: const Color(0xFF7C3AED),
              c2: const Color(0xFF2563EB),
              onTap: widget.onPlay,
            ),
            _ArcBubble(
              title: 'Счастливое',
              subtitle: 'Светлое и бодрое',
              iconCode: 'mood',
              c1: const Color(0xFF22C55E),
              c2: const Color(0xFF0EA5E9),
              onTap: widget.onShuffle ?? widget.onPlay,
            ),
            _ArcBubble(
              title: 'Спокойное',
              subtitle: 'Тихий ровный фон',
              iconCode: 'mood',
              c1: const Color(0xFF0EA5E9),
              c2: const Color(0xFF1E3A8A),
              onTap: widget.onCustomize ?? widget.onPlay,
            ),
            _ArcBubble(
              title: 'Грустное',
              subtitle: 'Побыть с собой',
              iconCode: 'mood',
              c1: const Color(0xFF16A34A),
              c2: const Color(0xFF065F46),
              onTap: widget.onCustomize ?? widget.onPlay,
            ),
            _ArcBubble(
              title: 'Бодрое',
              subtitle: 'Драйв и энергия',
              iconCode: 'mood',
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
          decoration: const BoxDecoration(color: Color(0xFF000000)),
          child: Stack(
            children: [
              // Живой blob-фон (V3/шейдер), v1 — статичный градиент.
              Positioned.fill(
                child: ValueListenableBuilder<String>(
                  valueListenable:
                      PlayerUiSettingsService().homeMyWaveVariantNotifier,
                  builder: (_, variant, __) {
                    final fallback = KumaWaveBackground(
                      alive: true,
                      playing: player.isPlaying,
                      dark: true,
                      trio: buildWaveTrio(accent, true) ?? defaultWaveTrio,
                      mood: waveMoodForGenre(commentSong?.genre),
                      enabledFx: PlayerUiSettingsService().getWaveFxEnabled(),
                    );
                    // Вид волны (V1/V2/V3) работает и в V_K Vibe:
                    // V3 — живой шейдер vibe, V2 — блобы, V1 — статичный градиент.
                    if (variant == 'v3') {
                      return Selector<MLService, bool?>(
                        selector: (_, ml) => commentSong == null
                            ? null
                            : ml.ratings[commentSong.id]?.like,
                        builder: (_, like, __) => VibeWaveBackground(
                          accent: accent,
                          palette: palette,
                          genre: commentSong?.genre,
                          energy: _energy,
                          bpm: _bpm,
                          isPlaying: player.isPlaying,
                          dark: true,
                          like: like,
                          fallback: fallback,
                        ),
                      );
                    }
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
                    return fallback;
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
              // Мягкий переход в чёрный фон страницы у нижней кромки —
              // дешёвый градиент вместо дорогого ShaderMask (он тормозил).
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 44,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xFF000000)],
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.vibeLayout) ...[
                Positioned.fill(
                  child: Column(
                    children: [
                      Expanded(
                        child: Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                GestureDetector(
                                  onTap: isThisWavePlaying
                                      ? player.pause
                                      : widget.onPlay,
                                  child: Container(
                                    width: 112,
                                    height: 58,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(29),
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          Colors.white.withValues(alpha: 0.36),
                                          Colors.white.withValues(alpha: 0.18),
                                        ],
                                      ),
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.52),
                                        width: 1.4,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black
                                              .withValues(alpha: 0.30),
                                          blurRadius: 18,
                                          offset: const Offset(0, 8),
                                        ),
                                        BoxShadow(
                                          color: Colors.white
                                              .withValues(alpha: 0.12),
                                          blurRadius: 12,
                                        ),
                                      ],
                                    ),
                                    child: Center(
                                      child: widget.isGenerating
                                          ? const SizedBox(
                                              width: 24,
                                              height: 24,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2.5,
                                                color: Colors.white,
                                              ),
                                            )
                                          : Icon(
                                              isThisWavePlaying
                                                  ? Icons.pause_rounded
                                                  : Icons.play_arrow_rounded,
                                              color: const Color(0xFF121218),
                                              size: 34,
                                            ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _heroTitle(player),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.4,
                                    height: 1.1,
                                    shadows: [
                                      Shadow(
                                        color: Colors.black54,
                                        blurRadius: 10,
                                        offset: Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _vibeGlassChip(
                                  icon: Icons.auto_awesome_rounded,
                                  text: _commentLoading || _comment.isEmpty
                                      ? 'плейлист для нужного момента'
                                      : _comment,
                                ),
                                const SizedBox(height: 8),
                                _vibeGlassChip(
                                  icon: _cards.isEmpty
                                      ? Icons.offline_bolt_rounded
                                      : Icons.auto_awesome_rounded,
                                  text: _cards.isEmpty
                                      ? 'Локальный набор · обновить из KumaFlow Brain'
                                      : 'Капсулы из KumaFlow Brain',
                                  onTap:
                                      _cards.isEmpty ? _retryCatalogNow : null,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 16, 8),
                        child: Row(
                          children: [
                            const Text(
                              'Капсулы настроения',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const Spacer(),
                            if (widget.onCustomize != null)
                              GestureDetector(
                                onTap: widget.onCustomize,
                                child: Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.12),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color:
                                          Colors.white.withValues(alpha: 0.16),
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.tune_rounded,
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      SizedBox(
                        height: 128,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          itemCount: arcBubbles.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 10),
                          itemBuilder: (_, i) =>
                              _VibeCapsuleCard(item: arcBubbles[i]),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                  ),
                ),
              ] else ...[
                Padding(
                  padding: EdgeInsets.fromLTRB(20, 18, 20, bottomPad),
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
                          onTap:
                              isThisWavePlaying ? player.pause : widget.onPlay,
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
                  bottom: arcMaxD + 4,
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
                    height: arcH,
                    child: ValueListenableBuilder<String>(
                      valueListenable: PlayerUiSettingsService()
                          .homeWaveCapsuleStyleNotifier,
                      builder: (_, style, __) {
                        if (style == 'scroll') {
                          return _WaveLinearCards(
                            items: arcBubbles,
                            height: arcH,
                          );
                        }
                        return _WaveArcCards(
                          items: arcBubbles,
                          maxDiameter: arcMaxD,
                          height: arcH,
                        );
                      },
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _vibeGlassChip({
    required IconData icon,
    required String text,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 300),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: Colors.white.withValues(alpha: 0.85)),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.9),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Color _hsl(String raw, double fallbackHue) =>
      _hslColor(raw, fallbackHue);
}

/// Карточка «Капсулы настроения» для V_K Vibe (как в референсе):
/// вертикальный градиентный прямоугольник, иконка в стеклянном квадрате,
/// название и подзаголовок снизу.
class _VibeCapsuleCard extends StatelessWidget {
  final _ArcBubble item;
  const _VibeCapsuleCard({required this.item});

  @override
  Widget build(BuildContext context) {
    final c1 = item.c1;
    final c2 = item.c2;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: item.onTap,
      child: Container(
        width: 108,
        height: 128,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.lerp(c1, Colors.white, 0.16)!,
              c1,
              Color.lerp(c2, Colors.black, 0.25)!,
            ],
            stops: const [0.0, 0.45, 1.0],
          ),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.14),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.30),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color: c1.withValues(alpha: 0.18),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white.withValues(alpha: 0.08),
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.22),
                    ],
                    stops: const [0.0, 0.45, 1.0],
                  ),
                ),
              ),
            ),
            Positioned(
              top: 10,
              left: 10,
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.20),
                  ),
                ),
                child: Center(
                  child: Icon(
                    _capsuleIconFor(item.title, iconCode: item.iconCode),
                    size: 18,
                    color: Colors.white.withValues(alpha: 0.92),
                  ),
                ),
              ),
            ),
            if (item.busy)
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
            Positioned(
              left: 10,
              right: 10,
              bottom: 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                      shadows: [
                        Shadow(
                          color: Colors.black54,
                          blurRadius: 5,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                  if (item.subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.72),
                        fontSize: 10,
                        height: 1.15,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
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

const Map<String, IconData> _capsuleIcons = {
  'счаст': Icons.wb_sunny_rounded,
  'радост': Icons.celebration_rounded,
  'праздн': Icons.celebration_rounded,
  'вечерин': Icons.celebration_rounded,
  'весн': Icons.local_florist_rounded,
  'груст': Icons.umbrella_rounded,
  'печал': Icons.water_drop_rounded,
  'меланхол': Icons.water_drop_rounded,
  'дожд': Icons.umbrella_rounded,
  'агресс': Icons.whatshot_rounded,
  'спокой': Icons.nightlight_round,
  'тих': Icons.spa_rounded,
  'медит': Icons.self_improvement_rounded,
  'сон': Icons.bedtime_rounded,
  'энерг': Icons.bolt_rounded,
  'бодр': Icons.local_fire_department_rounded,
  'танц': Icons.music_note_rounded,
  'тренир': Icons.fitness_center_rounded,
  'прогул': Icons.directions_walk_rounded,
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
  'instant': Icons.shuffle_rounded,
  'популяр': Icons.trending_up_rounded,
  'слушают': Icons.groups_rounded,
  'открыт': Icons.explore_rounded,
  'забыт': Icons.history_rounded,
};

const Map<String, IconData> _capsuleCodeIcons = {
  'wave': Icons.waves_rounded,
  'target': Icons.shuffle_rounded,
  'mood': Icons.mood_rounded,
  'activity': Icons.self_improvement_rounded,
  'trend': Icons.trending_up_rounded,
  'globe': Icons.public_rounded,
  'disc': Icons.album_rounded,
  'clock': Icons.history_rounded,
};

IconData _capsuleIconFor(String title, {String? iconCode}) {
  final t = title.toLowerCase();
  for (final e in _capsuleIcons.entries) {
    if (t.contains(e.key)) return e.value;
  }
  final code = (iconCode ?? '').trim().toLowerCase();
  if (code.isNotEmpty && _capsuleCodeIcons.containsKey(code)) {
    return _capsuleCodeIcons[code]!;
  }
  return Icons.graphic_eq_rounded;
}

/// Пузыри типов волны дугой у нижнего края hero — ближе к референсу:
/// компактные перекрывающиеся стеклянные капсулы, центральные больше,
/// крайние ниже и мягко уходят за край экрана.
class _ArcBubble {
  final String title;
  final String subtitle;
  final String? iconCode;
  final Color c1;
  final Color c2;
  final VoidCallback onTap;
  final bool busy;
  const _ArcBubble({
    required this.title,
    this.subtitle = '',
    this.iconCode,
    required this.c1,
    required this.c2,
    required this.onTap,
    this.busy = false,
  });
}

/// Горизонтальная лента-дуга: шары едут по дуге, в центре — крупный и
/// приподнятый, к краям уменьшаются, крайние мягко перекрываются. Лента
/// реально скроллится свайпом и доводится (snap) до ближайшего шара.
class _WaveArcCards extends StatefulWidget {
  final List<_ArcBubble> items;
  final double maxDiameter;
  final double height;
  const _WaveArcCards({
    required this.items,
    required this.maxDiameter,
    required this.height,
  });

  @override
  State<_WaveArcCards> createState() => _WaveArcCardsState();
}

class _WaveArcCardsState extends State<_WaveArcCards>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  double _offset = 0;
  double _fromOffset = 0;
  double _toOffset = 0;
  bool _initialized = false;
  double _slot = 0;
  int _lastCount = 0;

  IconData _iconFor(String title, {String? iconCode}) =>
      _capsuleIconFor(title, iconCode: iconCode);

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(() {
        final v = Curves.easeOutCubic.transform(_anim.value);
        setState(() => _offset = _fromOffset + (_toOffset - _fromOffset) * v);
      });
  }

  @override
  void didUpdateWidget(_WaveArcCards oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.items.length != widget.items.length ||
        (oldWidget.items.isNotEmpty &&
            widget.items.isNotEmpty &&
            oldWidget.items.first.title != widget.items.first.title);
    if (changed) {
      _initialized = false;
      _anim.stop();
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  double _maxOffset(int n) => (n > 1 ? (n - 1) * _slot : 0.0);

  void _animateTo(double target) {
    final max = _maxOffset(widget.items.length);
    _fromOffset = _offset;
    _toOffset = target.clamp(0.0, max).toDouble();
    if ((_toOffset - _fromOffset).abs() < 0.5) return;
    _anim.forward(from: 0);
  }

  void _onDragUpdate(DragUpdateDetails d) {
    _anim.stop();
    final max = _maxOffset(widget.items.length);
    final next = _offset - d.primaryDelta!;
    // Лёгкое сопротивление за краями ленты.
    if (next < 0) {
      _offset = next * 0.25;
    } else if (next > max) {
      _offset = max + (next - max) * 0.25;
    } else {
      _offset = next;
    }
    setState(() {});
  }

  void _onDragEnd(DragEndDetails d) {
    if (_slot <= 0) return;
    final v = d.primaryVelocity ?? 0;
    final projected = _offset - v * 0.12;
    final idx = (projected / _slot)
        .round()
        .clamp(0, widget.items.length > 0 ? widget.items.length - 1 : 0);
    _animateTo(idx * _slot);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final w = constraints.maxWidth;
        final n = widget.items.length;
        if (n == 0) return const SizedBox.shrink();
        // Капсулы стоят свободно, без наложения «круг на круге», но дугой:
        // центральная выше/крупнее, соседние чуть ниже/меньше.
        _slot = (widget.maxDiameter * 1.03).clamp(72.0, 112.0);
        if (!_initialized || _lastCount != n) {
          _initialized = true;
          _lastCount = n;
          // Стартовый вид как в референсе: в центре «Грустное», слева
          // «Счастливое», справа «Энергичное» (третья карточка каталога).
          _offset = (n > 2 ? 2 : 0) * _slot;
          _anim.stop();
        }

        final centerIdx = _offset / _slot;
        // Рисуем от дальних к центру, чтобы центральный шар был поверх.
        final order = List<int>.generate(n, (i) => i)
          ..sort(
              (a, b) => (b - centerIdx).abs().compareTo((a - centerIdx).abs()));
        final children = <Widget>[];
        for (final i in order) {
          final d = (i - centerIdx).abs();
          final t = (d / 2.0).clamp(0.0, 1.0);
          final diam = widget.maxDiameter * (1.0 - 0.12 * t);
          final item = widget.items[i];
          final left = w / 2 + (i * _slot - _offset) - diam / 2;
          final top = widget.height + 6 + 8 * t - diam;
          children.add(Positioned(
            left: left,
            top: top,
            width: diam,
            height: diam,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: item.onTap,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Стеклянная капсула: мягкий градиент, блик и тонкая грань.
                  // Positioned.fill — чтобы фон гарантированно растянулся на
                  // весь размер Stack (DecoratedBox без child схлопывается в 0).
                  // Ghost-капсула как в референсе: без круга/фона, только
                  // белая иконка сверху и подпись снизу (фон волны виден).
                  Positioned(
                    top: diam * 0.16,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Icon(
                        _iconFor(item.title, iconCode: item.iconCode),
                        size: diam * 0.27,
                        color: Colors.white.withValues(alpha: 0.94),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: diam * 0.16,
                    child: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.97),
                        fontSize: (diam * 0.115).clamp(11.0, 14.0),
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                      ),
                    ),
                  ),
                  if (item.busy)
                    Positioned(
                      top: diam * 0.14,
                      right: diam * 0.14,
                      child: const SizedBox(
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
          ));
        }

        return ClipRect(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragUpdate: _onDragUpdate,
            onHorizontalDragEnd: _onDragEnd,
            child: Stack(
              clipBehavior: Clip.none,
              children: children,
            ),
          ),
        );
      },
    );
  }
}

/// Прямой горизонтальный скролл капсул: ряд компактных градиентных карточек
/// со скруглением, стеклянной гранью, аккуратной иконкой и подписью снизу.
class _WaveLinearCards extends StatelessWidget {
  final List<_ArcBubble> items;
  final double height;
  const _WaveLinearCards({required this.items, required this.height});

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final cardH = (height * 0.58).clamp(76.0, 96.0);
    final cardW = (cardH * 1.55).clamp(128.0, 168.0);
    final topPad = (height - cardH - 10).clamp(4.0, 80.0);
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      physics: const ClampingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(20, topPad, 20, 10),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(width: 10),
      itemBuilder: (_, i) {
        final item = items[i];
        final c1 = item.c1;
        final c2 = item.c2;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: item.onTap,
          child: Container(
            width: cardW,
            height: cardH,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(26),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(c1, Colors.white, 0.16)!,
                  c1,
                  Color.lerp(c1, c2, 0.85)!,
                ],
                stops: const [0.0, 0.42, 1.0],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.16),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.28),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
                BoxShadow(
                  color: c1.withValues(alpha: 0.18),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Stack(
              children: [
                // Мягкий стеклянный блик сверху.
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(26),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.center,
                        colors: [
                          Colors.white.withValues(alpha: 0.18),
                          Colors.white.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
                if (item.busy)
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
                  )
                else
                  Positioned(
                    top: 10,
                    left: 10,
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.20),
                        ),
                      ),
                      child: Center(
                        child: Icon(
                          _capsuleIconFor(item.title, iconCode: item.iconCode),
                          size: 16,
                          color: Colors.white.withValues(alpha: 0.92),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: 13,
                  right: 10,
                  bottom: 11,
                  child: Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      height: 1.12,
                      shadows: [
                        Shadow(
                          color: Colors.black45,
                          blurRadius: 5,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
