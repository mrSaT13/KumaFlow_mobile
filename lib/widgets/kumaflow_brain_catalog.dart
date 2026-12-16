import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/player_provider.dart';
import '../services/kumaflow_brain/kumaflow_brain_bridge.dart';
import '../services/kumaflow_brain/kumaflow_brain_card_cache.dart';
import '../services/kumaflow_brain/kumaflow_brain_catalog.dart';
import '../services/kumaflow_brain/kumaflow_brain_wave_resolver.dart';
import '../services/subsonic_service.dart';
import '../services/wave_identity.dart';

Color _parseHsl(String raw, {required double fallbackHue}) {
  try {
    final m = RegExp(r'hsl\(\s*([\d.]+)\s*,\s*([\d.]+)%\s*,\s*([\d.]+)%\s*\)')
        .firstMatch(raw.trim().toLowerCase());
    if (m != null) {
      final h = double.parse(m.group(1)!) % 360;
      final s = (double.parse(m.group(2)!) / 100).clamp(0.0, 1.0);
      final l = (double.parse(m.group(3)!) / 100).clamp(0.0, 1.0);
      return HSLColor.fromAHSL(1, h, s, l).toColor();
    }
    final hex = raw.trim().replaceFirst('#', '');
    if (hex.length == 6) {
      return Color(int.parse('FF$hex', radix: 16));
    }
  } catch (_) {}
  return HSLColor.fromAHSL(1, fallbackHue, 0.55, 0.45).toColor();
}

/// Запуск волны из карточки каталога: запоминаем карточку (для докруток
/// Auto-DJ), просим мозг, резолвим треки и играем. true — очередь запущена.
Future<bool> launchBrainCatalogCard(
    BuildContext context, BrainCatalogCard card) async {
  debugPrint(
      '[Cards] tap "${card.title}" id=${card.id} ready=${card.ready} '
      'cardId=${card.cardId} decade=${card.decade} '
      'playlist=${card.playlistName} seed=${card.baseSeed} '
      'settings=${card.settings}');
  if (!card.ready) return false;
  final bridge = Provider.of<KumaFlowBrainBridge>(context, listen: false);
  final subsonic = Provider.of<SubsonicService>(context, listen: false);
  final player = Provider.of<PlayerProvider>(context, listen: false);
  final queueName = '${card.playlistName} · Моя волна';
  // Кеш: повторный тап играет мгновенно (и офлайн), без запроса к мозгу.
  if (card.id.isNotEmpty) {
    final cached = await BrainCardCache.instance.read(card.id);
    if (cached != null && cached.songs.length >= 5) {
      final ageMin =
          (DateTime.now().millisecondsSinceEpoch - cached.atMs) ~/ 60000;
      debugPrint('[Cards] cache hit "${card.title}" '
          'age=${ageMin}min n=${cached.songs.length}');
      await clearWaveSeed();
      await saveWaveContext(
          cached.songs.map((s) => s.id).toList(), card.title, 'brain');
      player.playSong(
        cached.songs.first,
        playlist: cached.songs,
        startIndex: 0,
        playlistName: queueName,
        isWave: true,
      );
      return true;
    }
  }
  try {
    await bridge.setActiveCatalogCard(card);
    final tracks = await bridge.waveContinue(
      queue: const [],
      count: 20,
      rebuildReason: 'settings_change',
      changeReason: 'catalog_card',
      cardId: card.cardId,
      decade: card.decade,
      playlistName: card.playlistName,
      baseSeed: card.baseSeed,
    );
    debugPrint('[Cards] waveContinue "${card.title}" -> ${tracks.length} tracks');
    if (tracks.isEmpty) {
      await bridge.clearActiveCatalogCard();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Не удалось запустить «${card.title}»')));
      }
      return false;
    }
    final resolved =
        await KumaFlowBrainWaveResolver(subsonic).resolve(tracks, maxTracks: 30);
    debugPrint('[Cards] resolve "${card.title}" -> found=${resolved.found.length} '
        'missing=${resolved.missing.length}');
    if (resolved.missing.isNotEmpty) {
      bridge.noteMissing(resolved.missing.map((t) =>
          (t.externalId != null && t.externalId!.isNotEmpty)
              ? t.externalId!
              : t.trackId));
    }
    final songs = resolved.found.map((r) => r.song).toList();
    if (songs.isEmpty) {
      await bridge.clearActiveCatalogCard();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('«${card.title}»: треки не найдены в библиотеке')));
      }
      return false;
    }
    await clearWaveSeed();
    await saveWaveContext(songs.map((s) => s.id).toList(), card.title, 'brain');
    if (card.id.isNotEmpty && songs.length >= 5) {
      await BrainCardCache.instance.write(card.id, songs);
    }
    // Имя очереди с «Моя волна», чтобы hero и мини-плеер опознавали
    // капсульную волну (кнопка паузы, индикатор волны).
    player.playSong(
      songs.first,
      playlist: songs,
      startIndex: 0,
      playlistName: queueName,
      isWave: true,
    );
    debugPrint('[Cards] playing "${card.title}" queue="$queueName" n=${songs.length}');
    return true;
  } catch (e, st) {
    debugPrint('[Cards] launch "${card.title}" FAILED: $e');
    debugPrint('$st');
    await bridge.clearActiveCatalogCard();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка запуска «${card.title}»')));
    }
    return false;
  }
}

/// Каталог готовых волн KFB: разделы-чипсы + карточки-пресеты.
/// Тап по карточке: запоминаем её (для докруток) и запускаем волну через
/// `waveContinue` с `play.body`; треки резолвим в библиотеку как обычно.
/// Если KFB недоступен — виджет ничего не рисует (локальные миксы остаются).
class KumaFlowBrainCatalogBlock extends StatefulWidget {
  /// compact — горизонтальная лента (для главной), иначе сетка.
  final bool compact;

  const KumaFlowBrainCatalogBlock({super.key, this.compact = false});

  @override
  State<KumaFlowBrainCatalogBlock> createState() =>
      _KumaFlowBrainCatalogBlockState();
}

class _KumaFlowBrainCatalogBlockState
    extends State<KumaFlowBrainCatalogBlock> {
  BrainCatalog? _catalog;
  String _tab = '';
  String? _busyCard;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (_loading) return;
    KumaFlowBrainBridge? bridge;
    try {
      bridge = Provider.of<KumaFlowBrainBridge>(context, listen: false);
    } catch (_) {
      return;
    }
    if (!bridge.isActive || bridge.isOfflineNow) return;
    setState(() => _loading = true);
    try {
      final cat = await bridge.fetchCatalog();
      if (!mounted) return;
      if (cat != null && !cat.isEmpty) {
        setState(() {
          _catalog = cat;
          if (_tab.isEmpty ||
              !cat.sections.any((s) => s.id == _tab && s.cards.isNotEmpty)) {
            _tab = cat.sections
                .firstWhere((s) => s.cards.isNotEmpty,
                    orElse: () => cat.sections.first)
                .id;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _playCard(BrainCatalogCard card) async {
    if (_busyCard != null || !card.ready) return;
    setState(() => _busyCard = card.id);
    try {
      await launchBrainCatalogCard(context, card);
    } finally {
      if (mounted) setState(() => _busyCard = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cat = _catalog;
    if (cat == null) return const SizedBox.shrink();
    final section = cat.sections.firstWhere(
      (s) => s.id == _tab,
      orElse: () => cat.sections.first,
    );
    if (section.cards.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = Theme.of(context).colorScheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: Row(
            children: [
              Icon(Icons.waves_rounded, color: accent, size: 22),
              const SizedBox(width: 8),
              const Text('Волны',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
              const Spacer(),
              if (_loading)
                const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ),
        ),
        SizedBox(
          height: 36,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: cat.sections.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final s = cat.sections[i];
              final active = s.id == section.id;
              return ChoiceChip(
                label: Text(s.title),
                selected: active,
                onSelected: (_) => setState(() => _tab = s.id),
                selectedColor: accent.withValues(alpha: 0.22),
                backgroundColor: isDark
                    ? Colors.white.withValues(alpha: 0.06)
                    : Colors.black.withValues(alpha: 0.04),
                side: BorderSide.none,
                labelStyle: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.bold : FontWeight.normal,
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        if (widget.compact)
          SizedBox(
            height: 164,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: section.cards.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, i) => SizedBox(
                width: 148,
                child: _CardTile(
                  card: section.cards[i],
                  busy: _busyCard == section.cards[i].id,
                  onTap: () => _playCard(section.cards[i]),
                ),
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: section.cards.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.15,
              ),
              itemBuilder: (_, i) => _CardTile(
                card: section.cards[i],
                busy: _busyCard == section.cards[i].id,
                onTap: () => _playCard(section.cards[i]),
              ),
            ),
          ),
        const SizedBox(height: 10),
      ],
    );
  }
}

class _CardTile extends StatelessWidget {
  final BrainCatalogCard card;
  final bool busy;
  final VoidCallback onTap;

  const _CardTile({
    required this.card,
    required this.busy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final from = _parseHsl(card.paletteFrom, fallbackHue: 220);
    final to = _parseHsl(card.paletteTo, fallbackHue: 260);
    final disabled = !card.ready || busy;
    return Opacity(
      opacity: card.ready ? 1 : 0.55,
      child: Material(
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [from, to],
            ),
          ),
          child: InkWell(
            onTap: disabled ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Spacer(),
                      if (busy)
                        const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                      else
                        const Icon(Icons.play_circle_fill_rounded,
                            color: Colors.white70, size: 24),
                    ],
                  ),
                  const Spacer(),
                  Text(
                    card.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    card.subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      height: 1.2,
                    ),
                  ),
                  if (card.available != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '${card.available} треков',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 10),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
