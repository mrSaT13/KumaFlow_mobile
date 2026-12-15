import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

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
import 'vibe_wave_background.dart';
import 'wave/wave_mood.dart' show waveGenreColor;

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

  const KumaYandexWaveHero({
    super.key,
    required this.songs,
    required this.onPlay,
    this.onShuffle,
    this.onCustomize,
    this.isGenerating = false,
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

  @override
  void initState() {
    super.initState();
    _loadCatalog();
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
    if (!bridge.isActive || bridge.isOfflineNow) return;
    try {
      final cat = await bridge.fetchCatalog();
      if (!mounted || cat == null) return;
      final cards = <BrainCatalogCard>[];
      for (final s in cat.sections) {
        for (final c in s.cards) {
          if (c.ready) cards.add(c);
          if (cards.length >= 16) break;
        }
        if (cards.length >= 16) break;
      }
      setState(() => _cards = cards);
    } catch (_) {}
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
        : (size.height * 0.64).clamp(430.0, 680.0);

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
                    return VibeWaveBackground(
                      accent: accent,
                      genre: commentSong?.genre,
                      energy: _energy,
                      bpm: _bpm,
                      isPlaying: player.isPlaying,
                      dark: true,
                      fallback: DecoratedBox(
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
                      ),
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
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 160),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Моя волна',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 28,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.8,
                            ),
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
              // Круговой «полукруг» типов волны (как в Yandex Music): пузыри
              // стоят дугой у нижнего края, крайние мягко уходят за экран.
              if (_cards.isNotEmpty)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 190,
                  child: _WaveArcCards(
                    cards: _cards,
                    busyId: _busyCard,
                    onTap: _playCard,
                  ),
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

/// Пузыри типов волны дугой у нижнего края hero.
/// Центральный крупнее, крайние ниже и мягко уходят за границы экрана —
/// визуально «полукруг», как в музыкальных приложениях.
class _WaveArcCards extends StatelessWidget {
  final List<BrainCatalogCard> cards;
  final String? busyId;
  final void Function(BrainCatalogCard) onTap;
  const _WaveArcCards({
    required this.cards,
    required this.onTap,
    this.busyId,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final w = constraints.maxWidth;
        final list = cards.take(6).toList();
        final n = list.length;
        if (n == 0) return const SizedBox.shrink();
        const base = 124.0;
        const gap = 10.0;
        final sizes = <double>[
          for (var i = 0; i < n; i++)
            (base - (i - (n - 1) / 2).abs() * 13).clamp(76.0, base),
        ];
        var total = gap * (n - 1);
        for (final s in sizes) {
          total += s;
        }
        var x = (w - total) / 2;
        final children = <Widget>[];
        for (var i = 0; i < n; i++) {
          final s = sizes[i];
          final rel = i - (n - 1) / 2;
          // Парабола: центр выше, края ниже — читается как полукруг.
          final dy = rel.abs() * rel.abs() * 5.5;
          final card = list[i];
          final busy = busyId == card.id;
          final c1 = _hslColor(card.paletteFrom, 220);
          final c2 = _hslColor(card.paletteTo, 260);
          children.add(Positioned(
            left: x,
            bottom: 6 - dy,
            width: s,
            height: s * 1.14,
            child: GestureDetector(
              onTap: () => onTap(card),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [c1, c2],
                  ),
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(s * 0.36),
                    topRight: Radius.circular(s * 0.24),
                    bottomLeft: Radius.circular(s * 0.24),
                    bottomRight: Radius.circular(s * 0.36),
                  ),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: c1.withValues(alpha: 0.35),
                      blurRadius: 18,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Stack(
                  children: [
                    Align(
                      alignment: Alignment.bottomLeft,
                      child: Text(
                        card.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          height: 1.12,
                        ),
                      ),
                    ),
                    if (busy)
                      const Align(
                        alignment: Alignment.topRight,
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
            ),
          ));
          x += s + gap;
        }
        return Stack(clipBehavior: Clip.none, children: children);
      },
    );
  }
}
