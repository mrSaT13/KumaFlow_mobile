import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/song.dart';
import '../providers/library_provider.dart';
import '../providers/player_provider.dart';
import '../services/kumaflow_brain/kumaflow_brain_bridge.dart';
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
  bool? _likedOverride;
  String? _likedSongId;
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
    Future.microtask(() async {
      final text = await WaveAiCommentService.instance.getComment(
        trackId: id,
        title: song.title,
        artist: song.artist ?? '',
        genre: genre,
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
    final height = MediaQuery.of(context).size.height;
    final cardHeight = (height * 0.52).clamp(360.0, 470.0);

    return Consumer<PlayerProvider>(
      builder: (context, player, _) {
        final cur = player.currentSong;
        final waveSongs = widget.songs;
        final inWave = cur != null && waveSongs.any((s) => s.id == cur.id);
        final commentSong = (inWave ? cur : null) ??
            (waveSongs.isNotEmpty ? waveSongs.first : null);
        _maybeLoadComment(commentSong);
        if (commentSong != null && _likedSongId != commentSong.id) {
          _likedSongId = commentSong.id;
          _likedOverride = null;
        }
        if (commentSong != null) _loadBeat(commentSong.id);
        final likedNow = commentSong == null
            ? false
            : (_likedOverride ?? (commentSong.starred == true));
        final isThisWavePlaying = isWavePlayingNow(
          isPlaying: player.isPlaying,
          currentSongId: cur?.id,
          heroIds: [for (final s in waveSongs) s.id],
          queueName: player.currentQueueName,
        );

        return Container(
          margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          height: cardHeight,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            color: const Color(0xFF0B0B12),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: 0.35),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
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
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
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
                    if (waveSongs.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.38),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                              color: Colors.white.withValues(alpha: 0.12)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    commentSong?.title ?? 'Моя волна',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if ((commentSong?.artist ?? '').isNotEmpty)
                                    Text(
                                      commentSong!.artist!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color:
                                            Colors.white.withValues(alpha: 0.65),
                                        fontSize: 12,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: commentSong == null
                                  ? null
                                  : () async {
                                      // Лайк — через LibraryProvider (он же шлёт
                                      // оценку в мозг и обновляет избранное).
                                      final lib = Provider.of<LibraryProvider>(
                                          context,
                                          listen: false);
                                      if (likedNow) {
                                        await lib.unstar(songId: commentSong.id);
                                      } else {
                                        await lib.star(songId: commentSong.id);
                                      }
                                      if (!mounted) return;
                                      setState(() =>
                                          _likedOverride = !likedNow);
                                    },
                              icon: Icon(
                                likedNow
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                color: likedNow
                                    ? const Color(0xFFFF4D6D)
                                    : Colors.white70,
                                size: 22,
                              ),
                            ),
                          ],
                        ),
                      ),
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
                    if (_cards.isNotEmpty)
                      SizedBox(
                        height: 76,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _cards.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 8),
                          itemBuilder: (_, i) {
                            final card = _cards[i];
                            final busy = _busyCard == card.id;
                            return GestureDetector(
                              onTap: () => _playCard(card),
                              child: Container(
                                width: 128,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      _hsl(card.paletteFrom, 220),
                                      _hsl(card.paletteTo, 260),
                                    ],
                                  ),
                                  borderRadius: const BorderRadius.only(
                                    topLeft: Radius.circular(38),
                                    topRight: Radius.circular(26),
                                    bottomLeft: Radius.circular(26),
                                    bottomRight: Radius.circular(38),
                                  ),
                                  border: Border.all(
                                      color:
                                          Colors.white.withValues(alpha: 0.14)),
                                ),
                                child: Stack(
                                  children: [
                                    Align(
                                      alignment: Alignment.bottomLeft,
                                      child: Text(
                                        card.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          height: 1.15,
                                        ),
                                      ),
                                    ),
                                    if (busy)
                                      const Align(
                                        alignment: Alignment.topRight,
                                        child: SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: Colors.white)),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    if (!isDark) const SizedBox.shrink(),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static Color _hsl(String raw, double fallbackHue) {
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
}
