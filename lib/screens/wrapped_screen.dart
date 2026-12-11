import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/models.dart';
import '../providers/library_provider.dart';
import '../services/subsonic_service.dart';
import '../services/kumaflow_brain/kumaflow_brain_bridge.dart';

class WrappedEntry {
  final String artist;
  final String? artistId;
  final int playCount;
  final String? coverArt;
  final List<String> topTracks;

  const WrappedEntry({
    required this.artist,
    this.artistId,
    required this.playCount,
    this.coverArt,
    this.topTracks = const [],
  });
}

class WrappedTrack {
  final Song song;
  final int playCount;

  const WrappedTrack(this.song, this.playCount);
}

class WrappedYearStats {
  final int year;
  final List<WrappedEntry> topArtists;
  final List<WrappedTrack> topTracks;
  final List<MapEntry<String, int>> topGenres;
  final int totalListeningSeconds;
  final int uniqueTrackCount;
  final int totalPlayCount;
  final String mostActiveDay;
  final String mostActiveMonth;
  final int minutes;
  final int activeDays;
  final int peakHour;
  final int discoveries;
  final List<MapEntry<String, int>> topMonths;
  final int newLikes;
  final int skips;
  final int replays;
  final int completes;
  final String story;
  final bool fromBrain;

  const WrappedYearStats({
    required this.year,
    required this.topArtists,
    required this.topTracks,
    required this.topGenres,
    required this.totalListeningSeconds,
    required this.uniqueTrackCount,
    required this.totalPlayCount,
    required this.mostActiveDay,
    required this.mostActiveMonth,
    this.minutes = 0,
    this.activeDays = 0,
    this.peakHour = -1,
    this.discoveries = 0,
    this.topMonths = const [],
    this.newLikes = 0,
    this.skips = 0,
    this.replays = 0,
    this.completes = 0,
    this.story = '',
    this.fromBrain = false,
  });

  int get displayMinutes =>
      minutes > 0 ? minutes : totalListeningSeconds ~/ 60;

  String get formattedListeningTime {
    final totalMinutes = displayMinutes;
    final hours = totalMinutes ~/ 60;
    final rest = totalMinutes % 60;
    if (hours > 0) return '$hours h $rest min';
    return '$rest min';
  }

  String get formattedListeningTimeDays {
    final totalMinutes = displayMinutes;
    final days = totalMinutes ~/ (60 * 24);
    final hours = (totalMinutes % (60 * 24)) ~/ 60;
    if (days > 0) return '$days d $hours h';
    return '$hours h';
  }
}

class WrappedScreen extends StatefulWidget {
  /// Год итогов. Приходит из уведомления/кнопки; null = текущий.
  final int? year;

  const WrappedScreen({super.key, this.year});

  @override
  State<WrappedScreen> createState() => _WrappedScreenState();
}

class _WrappedScreenState extends State<WrappedScreen> {
  bool _isLoading = true;
  WrappedYearStats? _stats;
  int _currentPage = 0;
  late final int _year = widget.year ?? DateTime.now().year;
  String _serverStatus = '';
  bool _serverDraft = false;
  bool _generating = false;
  final PageController _pageController = PageController();
  Color _dominantColor = const Color(0xFF1DB954);
  final Map<String, Color> _artistColors = {};

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _loadStats() async {
    setState(() => _isLoading = true);

    final library = context.read<LibraryProvider>();
    final subsonic = context.read<SubsonicService>();
    final bridge = context.read<KumaFlowBrainBridge>();

    // Сначала — итоги из мозга (реальные прослушивания + комментарий LLM).
    WrappedYearStats? brainStats;
    try {
      var client = bridge.client;
      // На холодном старте настройки мозга могут ещё грузиться.
      // Если мозг уже загружен и выключен — не ждём зря.
      final mayBecomeActive =
          !bridge.settings.loaded || bridge.settings.isActive;
      for (var i = 0; mayBecomeActive && i < 3 && client == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
        if (!mounted) return;
        client = bridge.client;
      }
      if (client != null) {
        final data = await client
            .getYearSummary(
              year: _year,
              userId: bridge.settings.userId,
            )
            .timeout(const Duration(seconds: 12));
        _serverStatus = '${data['status'] ?? ''}';
        _serverDraft = data['draft'] == true;
        brainStats = _statsFromBrain(data);
      }
    } catch (e) {
      debugPrint('[Wrapped] Brain year summary failed: $e');
    }

    if (brainStats != null && brainStats.totalPlayCount > 0) {
      if (!mounted) return;
      setState(() {
        _stats = brainStats;
        _isLoading = false;
      });
      return;
    }

    // Фолбэк: локальная библиотека (если мозг выключен или данных нет).
    try {
      final allSongs = library.randomSongs;

      if (allSongs.isEmpty) {
        setState(() {
          _isLoading = false;
          _stats = _emptyStats(_year);
        });
        return;
      }

      final stats = _computeStats(allSongs, subsonic);
      _stats = stats;

      if (stats.topArtists.isNotEmpty) {
        await _extractDominantColors(stats.topArtists, subsonic);
      }
    } catch (e) {
      debugPrint('[Wrapped] Error loading stats: $e');
      _stats = _emptyStats(_year);
    }
    if (mounted) setState(() => _isLoading = false);
  }

  /// Разбирает ответ `/api/me/year` в обоих форматах:
  /// сохранённая запись `{numbers: {...}, story: ...}` и плоский fallback.
  WrappedYearStats? _statsFromBrain(Map<String, dynamic> data) {
    final rawNumbers = data['numbers'];
    final n = rawNumbers is Map
        ? Map<String, dynamic>.from(rawNumbers)
        : data;

    final artistsRaw = (n['top_artists'] as List?) ?? const [];
    final tracksRaw = (n['top_tracks'] as List?) ?? const [];
    final genresRaw = (n['top_genres'] as List?) ?? const [];
    final monthsRaw = (n['top_months'] as List?) ?? const [];

    final topArtists = <WrappedEntry>[];
    for (final raw in artistsRaw) {
      if (raw is! Map) continue;
      final name = '${raw['name'] ?? raw['artist_name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      topArtists.add(WrappedEntry(
        artist: name,
        playCount: _asInt(raw['plays']),
      ));
    }

    final topTracks = <WrappedTrack>[];
    for (final raw in tracksRaw) {
      if (raw is! Map) continue;
      final title = '${raw['title'] ?? raw['name'] ?? ''}'.trim();
      if (title.isEmpty) continue;
      final id = '${raw['track_id'] ?? raw['id'] ?? ''}';
      topTracks.add(WrappedTrack(
        Song(
          id: id.isEmpty ? title : id,
          title: title,
          artist: '${raw['artist_name'] ?? raw['artist'] ?? ''}',
        ),
        _asInt(raw['plays']),
      ));
    }

    final topGenres = <MapEntry<String, int>>[];
    for (final raw in genresRaw) {
      if (raw is! Map) continue;
      final name = '${raw['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      topGenres.add(MapEntry(name, _asInt(raw['plays'])));
    }

    final monthNames = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];
    final topMonths = <MapEntry<String, int>>[];
    for (final raw in monthsRaw) {
      if (raw is! Map) continue;
      final m = _asInt(raw['month']);
      if (m < 1 || m > 12) continue;
      topMonths.add(MapEntry(monthNames[m - 1], _asInt(raw['plays'])));
    }

    final plays = _asInt(n['plays']);
    final minutes = _asInt(n['minutes']);
    final story = '${data['story'] ?? ''}'.trim();

    return WrappedYearStats(
      year: _asInt(data['year']) == 0 ? _year : _asInt(data['year']),
      topArtists: topArtists.take(5).toList(),
      topTracks: topTracks.take(10).toList(),
      topGenres: topGenres.take(5).toList(),
      totalListeningSeconds: minutes * 60,
      uniqueTrackCount: _asInt(n['unique_tracks']),
      totalPlayCount: plays,
      mostActiveDay: _weekdayLabel(n['weekday']),
      mostActiveMonth: topMonths.isNotEmpty
          ? topMonths.first.key
          : _monthLabel(n['month']),
      minutes: minutes,
      activeDays: _asInt(n['active_days']),
      peakHour: n.containsKey('peak_hour') ? _asInt(n['peak_hour']) : -1,
      discoveries: _asInt(n['discoveries']),
      topMonths: topMonths,
      newLikes: _asInt(n['new_likes']),
      skips: _asInt(n['skips']),
      replays: _asInt(n['replays']),
      completes: _asInt(n['completes']),
      story: story,
      fromBrain: true,
    );
  }

  int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse('${value ?? ''}') ?? 0;
  }

  String _weekdayLabel(dynamic raw) {
    final i = _asInt(raw);
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    if (i < 0 || i > 6) return 'N/A';
    return names[i];
  }

  String _monthLabel(dynamic raw) {
    final i = _asInt(raw);
    const names = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];
    if (i < 1 || i > 12) return 'N/A';
    return names[i - 1];
  }

  Future<void> _generateStory() async {
    if (_generating) return;
    final bridge = context.read<KumaFlowBrainBridge>();
    final client = bridge.client;
    if (client == null) return;
    setState(() => _generating = true);
    try {
      final data = await client
          .generateYearSummary(
            year: _year,
            userId: bridge.settings.userId,
            force: true,
          )
          .timeout(const Duration(seconds: 40));
      if (!mounted) return;
      final stats = _statsFromBrain(data);
      if (stats != null) {
        setState(() {
          _stats = stats;
          _serverStatus = '${data['status'] ?? ''}';
          _serverDraft = data['draft'] == true;
        });
      }
    } catch (e) {
      debugPrint('[Wrapped] generate failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Не удалось получить комментарий. Попробуй позже.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  WrappedYearStats _emptyStats(int year) {
    return WrappedYearStats(
      year: year,
      topArtists: const [],
      topTracks: const [],
      topGenres: const [],
      totalListeningSeconds: 0,
      uniqueTrackCount: 0,
      totalPlayCount: 0,
      mostActiveDay: 'N/A',
      mostActiveMonth: 'N/A',
    );
  }

  WrappedYearStats _computeStats(List<Song> songs, SubsonicService subsonic) {
    final year = _year;
    final yearSongs = songs;

    // Top artists
    final artistCounts = <String, int>{};
    final artistTracks = <String, List<String>>{};
    final artistIds = <String, String?>{};
    final artistCovers = <String, String?>{};

    for (final song in yearSongs) {
      final artist = song.artist ?? 'Unknown';
      artistCounts[artist] = (artistCounts[artist] ?? 0) + 1;
      artistIds[artist] = song.artistId;
      artistCovers[artist] = song.coverArt;
      artistTracks.putIfAbsent(artist, () => []).add(song.title);
    }

    final sortedArtists = artistCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final topArtists = sortedArtists.take(5).map((e) {
      final tracks = artistTracks[e.key] ?? [];
      return WrappedEntry(
        artist: e.key,
        artistId: artistIds[e.key],
        playCount: e.value,
        coverArt: artistCovers[e.key],
        topTracks: tracks.take(3).toList(),
      );
    }).toList();

    // Top tracks
    final trackCounts = <String, MapEntry<Song, int>>{};
    for (final song in yearSongs) {
      final key = song.id;
      if (trackCounts.containsKey(key)) {
        final prev = trackCounts[key]!;
        trackCounts[key] = MapEntry(prev.key, prev.value + 1);
      } else {
        trackCounts[key] = MapEntry(song, 1);
      }
    }

    final sortedTracks = trackCounts.values.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final topTracks =
        sortedTracks.take(10).map((e) => WrappedTrack(e.key, e.value)).toList();

    // Top genres
    final genreCounts = <String, int>{};
    for (final song in yearSongs) {
      final genre = song.genre ?? 'Other';
      genreCounts[genre] = (genreCounts[genre] ?? 0) + 1;
    }
    final sortedGenres = genreCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topGenres = sortedGenres.take(5).toList();

    // Total listening time
    int totalSeconds = 0;
    for (final song in yearSongs) {
      totalSeconds += song.duration ?? 240;
    }
    final totalListening = totalSeconds;

    // Unique tracks
    final uniqueIds = <String>{};
    for (final song in yearSongs) {
      uniqueIds.add(song.id);
    }

    // Most active day/month (simulated from created dates)
    final dayCounts = <int, int>{};
    final monthCounts = <int, int>{};
    final weekdayNames = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday',
      'Friday', 'Saturday', 'Sunday'
    ];
    final monthNames = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];

    for (final song in yearSongs) {
      if (song.created != null) {
        final dt = song.created!;
        final weekday = dt.weekday - 1;
        dayCounts[weekday] = (dayCounts[weekday] ?? 0) + 1;
        final month = dt.month - 1;
        monthCounts[month] = (monthCounts[month] ?? 0) + 1;
      }
    }

    String mostActiveDay = 'N/A';
    String mostActiveMonth = 'N/A';

    if (dayCounts.isNotEmpty) {
      final topDay = dayCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      mostActiveDay = weekdayNames[topDay.first.key];
    }

    if (monthCounts.isNotEmpty) {
      final topMonth = monthCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      mostActiveMonth = monthNames[topMonth.first.key];
    }

    return WrappedYearStats(
      year: year,
      topArtists: topArtists,
      topTracks: topTracks,
      topGenres: topGenres,
      totalListeningSeconds: totalListening,
      uniqueTrackCount: uniqueIds.length,
      totalPlayCount: yearSongs.length,
      mostActiveDay: mostActiveDay,
      mostActiveMonth: mostActiveMonth,
      minutes: totalListening ~/ 60,
      activeDays: monthCounts.length,
    );
  }

  Future<void> _extractDominantColors(
    List<WrappedEntry> artists,
    SubsonicService subsonic,
  ) async {
    for (final artist in artists) {
      if (artist.coverArt != null) {
        final url = subsonic.getCoverArtUrl(artist.coverArt, size: 100);
        if (url.isNotEmpty) {
          try {
            final palette = await _extractColorFromNetwork(url);
            if (palette != null && mounted) {
              setState(() => _artistColors[artist.artist] = palette);
            }
          } catch (_) {}
        }
      }
    }
    if (mounted && _artistColors.isNotEmpty) {
      final firstColor = _artistColors.values.first;
      setState(() => _dominantColor = firstColor);
    }
  }

  Future<Color?> _extractColorFromNetwork(String url) async {
    try {
      final provider = CachedNetworkImageProvider(url);
      final imageStream = provider.resolve(const ImageConfiguration());
      final completer = <Color?>[null];

      imageStream.addListener(ImageStreamListener((info, _) {
        completer[0] = const Color(0xFF1DB954);
      }));

      await Future.delayed(const Duration(seconds: 2));
      return completer[0];
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(seconds: 2),
                builder: (context, value, child) {
                  return Opacity(
                    opacity: value,
                    child: Transform.scale(
                      scale: 0.8 + value * 0.2,
                      child: child,
                    ),
                  );
                },
                child: const Icon(Icons.equalizer_rounded,
                    size: 80, color: Color(0xFF1DB954)),
              ),
              const SizedBox(height: 24),
              Text(
                'KumaFlow',
                style: TextStyle(
                  color: Colors.white.withAlpha(200),
                  fontSize: 16,
                  letterSpacing: 4,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: 200,
                child: LinearProgressIndicator(
                  backgroundColor: Colors.white12,
                  valueColor:
                      const AlwaysStoppedAnimation<Color>(Color(0xFF1DB954)),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: _stats == null || (_stats!.totalPlayCount == 0)
          ? _buildEmptyState()
          : _buildWrappedBody(),
    );
  }

  Widget _buildEmptyState() {
    final preparing = _serverStatus.isNotEmpty || _serverDraft;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              preparing
                  ? Icons.hourglass_top_rounded
                  : Icons.music_off_rounded,
              size: 64,
              color: Colors.white.withAlpha(60),
            ),
            const SizedBox(height: 16),
            Text(
              preparing ? 'Итоги года ещё готовятся' : 'Пока нет прослушиваний',
              style: TextStyle(
                color: Colors.white.withAlpha(180),
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              _serverDraft
                  ? 'Черновик собран по текущей истории. Финальные итоги '
                      'появятся после 24 декабря — цифры обновятся сами.'
                  : 'Слушай музыку — статистика появится автоматически.',
              style: TextStyle(
                color: Colors.white.withAlpha(100),
                fontSize: 14,
                height: 1.4,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TextButton.icon(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.arrow_back_rounded),
              label: const Text('Назад'),
              style: TextButton.styleFrom(foregroundColor: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWrappedBody() {
    final pages = <Widget Function()>[
      () => _buildIntroPage(),
      () => _buildTopArtistsPage(),
      () => _buildTopTracksPage(),
      () => _buildGenresPage(),
      () => _buildStatsPage(),
      if ((_stats!.story).trim().isNotEmpty) () => _buildStoryPage(),
      () => _buildSummaryPage(),
    ];

    return Stack(
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 800),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                _dominantColor.withAlpha(40),
                Colors.black,
                _dominantColor.withAlpha(20),
              ],
            ),
          ),
        ),
        Column(
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.close_rounded,
                          color: Colors.white70),
                      onPressed: () => Navigator.pop(context),
                    ),
                    Text(
                      '${_stats!.year} Wrapped',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (_serverDraft)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white.withAlpha(18),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Text(
                          'Черновик',
                          style: TextStyle(
                            color: Colors.white.withAlpha(160),
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      )
                    else
                      const SizedBox(width: 48),
                  ],
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pageController,
                itemCount: pages.length,
                onPageChanged: (index) {
                  setState(() {
                    _currentPage = index;
                    if (_currentPage < pages.length &&
                        _stats!.topArtists.isNotEmpty) {
                      final artistIndex = min(_currentPage, _stats!.topArtists.length - 1);
                      final color = _artistColors[_stats!.topArtists[artistIndex].artist];
                      if (color != null) _dominantColor = color;
                    }
                  });
                },
                itemBuilder: (context, index) => pages[index](),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32)
                  .copyWith(bottom: 24),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  pages.length,
                  (i) => AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: i == _currentPage ? 24 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: i == _currentPage
                          ? Colors.white
                          : Colors.white.withAlpha(60),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // Page 0: Intro
  Widget _buildIntroPage() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 1200),
              builder: (context, value, child) {
                return Opacity(
                  opacity: value,
                  child: Transform.translate(
                    offset: Offset(0, 30 * (1 - value)),
                    child: child,
                  ),
                );
              },
              child: Text(
                '${_stats!.year}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 72,
                  fontWeight: FontWeight.w900,
                  height: 1,
                ),
              ),
            ),
            const SizedBox(height: 16),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 1200),
              builder: (context, value, child) {
                return Opacity(
                  opacity: value,
                  child: Transform.translate(
                    offset: Offset(0, 20 * (1 - value)),
                    child: child,
                  ),
                );
              },
              child: Text(
                'Your KumaFlow Wrapped',
                style: TextStyle(
                  color: Colors.white.withAlpha(200),
                  fontSize: 20,
                  fontWeight: FontWeight.w400,
                  letterSpacing: 2,
                ),
              ),
            ),
            if (_serverDraft) ...[
              const SizedBox(height: 12),
              Text(
                'Черновик · финальные итоги после 24 декабря',
                style: TextStyle(
                  color: Colors.white.withAlpha(90),
                  fontSize: 12,
                ),
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 48),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 1200),
              builder: (context, value, child) {
                return Opacity(
                  opacity: value,
                  child: child,
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 24, vertical: 12),
                decoration: BoxDecoration(
                  color: _dominantColor.withAlpha(30),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: _dominantColor.withAlpha(80),
                  ),
                ),
                child: Text(
                  '${_stats!.totalPlayCount} songs played',
                  style: TextStyle(
                    color: _dominantColor,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 48),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 1200),
              builder: (context, value, child) {
                return Opacity(
                  opacity: value.clamp(0.0, 1.0),
                  child: child,
                );
              },
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.arrow_upward_rounded,
                      color: Colors.white.withAlpha(80), size: 16),
                  const SizedBox(width: 8),
                  Text(
                    'Swipe up to explore',
                    style: TextStyle(
                      color: Colors.white.withAlpha(80),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Page 1: Top Artists
  Widget _buildTopArtistsPage() {
    final artists = _stats!.topArtists;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          const Text(
            'TOP ARTISTS',
            style: TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Your most played artists of ${_stats!.year}',
            style: TextStyle(
              color: Colors.white.withAlpha(140),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 24),
          Expanded(
            child: ListView.builder(
              itemCount: artists.length,
              itemBuilder: (context, index) {
                final artist = artists[index];
                final color = _artistColors[artist.artist] ?? _dominantColor;
                return TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: Duration(milliseconds: 600 + index * 150),
                  builder: (context, value, child) {
                    return Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, 30 * (1 - value)),
                        child: child,
                      ),
                    );
                  },
                  child: _buildArtistCard(artist, index + 1, color),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArtistCard(WrappedEntry artist, int rank, Color color) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(8),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: rank == 1 ? color.withAlpha(100) : Colors.white.withAlpha(15),
        ),
      ),
      child: Row(
        children: [
          Text(
            '$rank',
            style: TextStyle(
              color: rank == 1 ? color : Colors.white.withAlpha(120),
              fontSize: 24,
              fontWeight: FontWeight.w900,
            ),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              width: 56,
              height: 56,
              child: artist.coverArt != null
                  ? Builder(builder: (context) {
                      final url = context
                          .read<SubsonicService>()
                          .getCoverArtUrl(artist.coverArt, size: 120);
                      return url.isNotEmpty
                          ? CachedNetworkImage(
                              imageUrl: url,
                              fit: BoxFit.cover,
                              placeholder: (_, __) => Container(
                                color: Colors.white.withAlpha(15),
                                child: Icon(Icons.person,
                                    color: Colors.white.withAlpha(40)),
                              ),
                              errorWidget: (_, __, ___) => Container(
                                color: Colors.white.withAlpha(15),
                                child: Icon(Icons.person,
                                    color: Colors.white.withAlpha(40)),
                              ),
                            )
                          : Container(
                              color: Colors.white.withAlpha(15),
                              child: Icon(Icons.person,
                                  color: Colors.white.withAlpha(40)),
                            );
                    })
                  : Container(
                      color: Colors.white.withAlpha(15),
                      child: Icon(Icons.person,
                          color: Colors.white.withAlpha(40)),
                    ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  artist.artist,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  '${artist.playCount} plays',
                  style: TextStyle(
                    color: Colors.white.withAlpha(140),
                    fontSize: 13,
                  ),
                ),
                if (artist.topTracks.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${artist.topTracks.first}',
                    style: TextStyle(
                      color: color.withAlpha(180),
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          if (rank == 1)
            Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: color.withAlpha(30),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '★',
                style: TextStyle(color: color, fontSize: 14),
              ),
            ),
        ],
      ),
    );
  }

  // Page 2: Top Tracks
  Widget _buildTopTracksPage() {
    final tracks = _stats!.topTracks;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          const Text(
            'TOP TRACKS',
            style: TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Your most played tracks of ${_stats!.year}',
            style: TextStyle(
              color: Colors.white.withAlpha(140),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 20),
          Expanded(
            child: ListView.builder(
              itemCount: tracks.length,
              itemBuilder: (context, index) {
                final track = tracks[index];
                return TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: Duration(milliseconds: 500 + index * 100),
                  builder: (context, value, child) {
                    return Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, 20 * (1 - value)),
                        child: child,
                      ),
                    );
                  },
                  child: _buildTrackItem(track, index + 1),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackItem(WrappedTrack track, int rank) {
    final isTop3 = rank <= 3;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isTop3 ? _dominantColor.withAlpha(15) : Colors.white.withAlpha(5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Text(
              '$rank',
              style: TextStyle(
                color: isTop3
                    ? _dominantColor
                    : Colors.white.withAlpha(100),
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 44,
              height: 44,
              child: track.song.coverArt != null
                  ? Builder(builder: (context) {
                      final url = context
                          .read<SubsonicService>()
                          .getCoverArtUrl(track.song.coverArt, size: 96);
                      return url.isNotEmpty
                          ? CachedNetworkImage(
                              imageUrl: url,
                              fit: BoxFit.cover,
                              placeholder: (_, __) => _miniPlaceholder(),
                              errorWidget: (_, __, ___) => _miniPlaceholder(),
                            )
                          : _miniPlaceholder();
                    })
                  : _miniPlaceholder(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.song.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  track.song.artist ?? 'Unknown',
                  style: TextStyle(
                    color: Colors.white.withAlpha(120),
                    fontSize: 12,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Text(
            '${track.playCount}×',
            style: TextStyle(
              color: Colors.white.withAlpha(120),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniPlaceholder() {
    return Container(
      color: Colors.white.withAlpha(10),
      child: Icon(Icons.music_note,
          size: 18, color: Colors.white.withAlpha(30)),
    );
  }

  // Page 3: Genres
  Widget _buildGenresPage() {
    final genres = _stats!.topGenres;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          const Text(
            'TOP GENRES',
            style: TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'What you listened to most',
            style: TextStyle(
              color: Colors.white.withAlpha(140),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 32),
          Expanded(
            child: genres.isEmpty
                ? Center(
                    child: Text(
                      'No genre data available',
                      style: TextStyle(
                          color: Colors.white.withAlpha(100), fontSize: 14),
                    ),
                  )
                : Column(
                    children: [
                      for (int i = 0; i < genres.length; i++)
                        _buildGenreBar(genres[i], i, genres.first.value.toString()),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildGenreBar(
      MapEntry<String, int> genre, int index, String topGenre) {
    final maxCount = _stats!.topGenres.first.value;
    final fraction = maxCount > 0 ? genre.value / maxCount : 0.0;
    final colors = [
      _dominantColor,
      const Color(0xFFE91E63),
      const Color(0xFF9C27B0),
      const Color(0xFF2196F3),
      const Color(0xFFFF9800),
    ];
    final color = colors[index % colors.length];

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: fraction),
      duration: Duration(milliseconds: 800 + index * 200),
      builder: (context, value, child) {
        return Opacity(
          opacity: (value > 0 ? 1 : 0).toDouble(),
          child: child,
        );
      },
      child: Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  genre.key,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${genre.value} plays',
                  style: TextStyle(
                    color: Colors.white.withAlpha(140),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: Duration(milliseconds: 1000 + index * 200),
                builder: (context, animVal, child) {
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      return Stack(
                        children: [
                          Container(
                            width: constraints.maxWidth,
                            height: 10,
                            color: Colors.white.withAlpha(15),
                          ),
                          Container(
                            width: constraints.maxWidth * fraction * animVal,
                            height: 10,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  color.withAlpha(180),
                                  color,
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Page 4: Stats
  Widget _buildStatsPage() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          const Text(
            'YOUR STATS',
            style: TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'The full picture of your ${_stats!.year}',
            style: TextStyle(
              color: Colors.white.withAlpha(140),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 32),
          Expanded(
            child: GridView.count(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 1.2,
              children: [
                _buildStatCard(
                  icon: Icons.access_time_rounded,
                  label: 'Listening Time',
                  value: _stats!.formattedListeningTime,
                  color: const Color(0xFFE91E63),
                ),
                _buildStatCard(
                  icon: Icons.queue_music_rounded,
                  label: 'Songs Played',
                  value: '${_stats!.totalPlayCount}',
                  color: const Color(0xFF9C27B0),
                ),
                _buildStatCard(
                  icon: Icons.fiber_new_rounded,
                  label: 'Unique Tracks',
                  value: '${_stats!.uniqueTrackCount}',
                  color: const Color(0xFF2196F3),
                ),
                _buildStatCard(
                  icon: Icons.person_rounded,
                  label: 'Top Artists',
                  value: '${_stats!.topArtists.length}',
                  color: const Color(0xFFFF9800),
                ),
                _buildStatCard(
                  icon: Icons.calendar_today_rounded,
                  label: 'Most Active Day',
                  value: _stats!.mostActiveDay,
                  color: _dominantColor,
                ),
                _buildStatCard(
                  icon: Icons.date_range_rounded,
                  label: 'Most Active Month',
                  value: _stats!.mostActiveMonth,
                  color: const Color(0xFF00BCD4),
                ),
                if (_stats!.activeDays > 0)
                  _buildStatCard(
                    icon: Icons.event_available_rounded,
                    label: 'Active Days',
                    value: '${_stats!.activeDays}',
                    color: const Color(0xFF4CAF50),
                  ),
                if (_stats!.peakHour >= 0)
                  _buildStatCard(
                    icon: Icons.nightlight_round,
                    label: 'Peak Hour',
                    value:
                        '${_stats!.peakHour.toString().padLeft(2, '0')}:00',
                    color: const Color(0xFF673AB7),
                  ),
                if (_stats!.discoveries > 0)
                  _buildStatCard(
                    icon: Icons.explore_rounded,
                    label: 'Discoveries',
                    value: '${_stats!.discoveries}',
                    color: const Color(0xFF009688),
                  ),
                if (_stats!.newLikes > 0)
                  _buildStatCard(
                    icon: Icons.favorite_rounded,
                    label: 'New Likes',
                    value: '${_stats!.newLikes}',
                    color: const Color(0xFFE91E63),
                  ),
                if (_stats!.skips > 0)
                  _buildStatCard(
                    icon: Icons.skip_next_rounded,
                    label: 'Skips',
                    value: '${_stats!.skips}',
                    color: const Color(0xFFFF9800),
                  ),
                if (_stats!.replays > 0)
                  _buildStatCard(
                    icon: Icons.replay_rounded,
                    label: 'Replays',
                    value: '${_stats!.replays}',
                    color: const Color(0xFF2196F3),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatCard({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withAlpha(15),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withAlpha(40)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(height: 12),
          Text(
            value,
            style: TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              color: Colors.white.withAlpha(120),
              fontSize: 11,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // Page 5: Story (комментарий LLM из мозга)
  Widget _buildStoryPage() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          const Text(
            'YOUR YEAR IN WORDS',
            style: TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'KumaFlow Brain о твоём ${_stats!.year}',
            style: TextStyle(
              color: Colors.white.withAlpha(140),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 24),
          Expanded(
            child: SingleChildScrollView(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(8),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: _dominantColor.withAlpha(60)),
                ),
                child: Text(
                  _stats!.story,
                  style: TextStyle(
                    color: Colors.white.withAlpha(220),
                    fontSize: 16,
                    height: 1.55,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded,
                  size: 14, color: _dominantColor),
              const SizedBox(width: 6),
              Text(
                'Сгенерировано KumaFlow Brain',
                style: TextStyle(
                  color: Colors.white.withAlpha(90),
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // Page 6: Summary
  Widget _buildSummaryPage() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 1200),
              builder: (context, value, child) {
                return Opacity(
                  opacity: value,
                  child: Transform.scale(
                    scale: 0.8 + value * 0.2,
                    child: child,
                  ),
                );
              },
              child: Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      _dominantColor,
                      _dominantColor.withAlpha(150),
                    ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: _dominantColor.withAlpha(60),
                      blurRadius: 40,
                      spreadRadius: 5,
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.equalizer_rounded,
                  size: 56,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 32),
            const Text(
              'Your year in music',
              style: TextStyle(
                color: Colors.white,
                fontSize: 28,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${_stats!.year}',
              style: TextStyle(
                color: _dominantColor,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 32),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(8),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  _summaryStat(
                    '${_stats!.totalPlayCount}',
                    'songs played',
                  ),
                  const SizedBox(height: 12),
                  _summaryStat(
                    _stats!.formattedListeningTime,
                    'listening time',
                  ),
                  const SizedBox(height: 12),
                  _summaryStat(
                    '${_stats!.uniqueTrackCount}',
                    'unique tracks',
                  ),
                  if (_stats!.topArtists.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Divider(color: Colors.white.withAlpha(20)),
                    const SizedBox(height: 16),
                    Text(
                      'Your #1 artist',
                      style: TextStyle(
                        color: Colors.white.withAlpha(100),
                        fontSize: 12,
                        letterSpacing: 1,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _stats!.topArtists.first.artist,
                      style: TextStyle(
                        color: _dominantColor,
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_stats!.topArtists.first.playCount} plays',
                      style: TextStyle(
                        color: Colors.white.withAlpha(140),
                        fontSize: 13,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_stats!.fromBrain && _stats!.story.trim().isEmpty) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _generating ? null : _generateStory,
                icon: _generating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white70),
                      )
                    : const Icon(Icons.auto_awesome_rounded),
                label: Text(
                    _generating ? 'Генерируем…' : 'Получить комментарий LLM'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: _dominantColor.withAlpha(120)),
                ),
              ),
            ],
            const SizedBox(height: 32),
            Text(
              'Made with KumaFlow',
              style: TextStyle(
                color: Colors.white.withAlpha(60),
                fontSize: 12,
                letterSpacing: 2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryStat(String value, String label) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withAlpha(120),
            fontSize: 14,
          ),
        ),
      ],
    );
  }
}
