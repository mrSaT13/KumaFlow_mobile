import 'dart:math';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../l10n/app_localizations.dart';
import '../models/models.dart';
import '../providers/library_provider.dart';
import '../providers/player_provider.dart';
import '../services/subsonic_service.dart';
import '../services/kumaflow_brain/kumaflow_brain_bridge.dart';
import '../services/wave_identity.dart';
import '../widgets/wrapped_banner.dart';
import '../widgets/wrapped_share_card.dart';

/// Виды слайдов итогов. Один список условий задаёт и страницы, и share-карточки.
enum _WrappedKind {
  intro,
  persona,
  artist,
  track,
  genre,
  months,
  discoveries,
  stats,
  story,
  summary,
}

class WrappedEntry {
  final String artist;
  final String? artistId;
  final int playCount;
  final String? coverArt;

  /// id трека в Brain: через него `/api/covers/track/{id}` отдаёт портрет
  /// артиста. Для локальной библиотеки null.
  final String? coverTrackId;
  final List<String> topTracks;

  const WrappedEntry({
    required this.artist,
    this.artistId,
    required this.playCount,
    this.coverArt,
    this.coverTrackId,
    this.topTracks = const [],
  });
}

class WrappedTrack {
  final Song song;
  final int playCount;

  /// id трека в Brain для обложки (uuid или внешний id Navidrome).
  final String? coverTrackId;

  const WrappedTrack(this.song, this.playCount, {this.coverTrackId});
}

/// Музыкальное альтер-эго года: прозвище, описание и палитра.
///
/// Приходит из Brain (`persona` в `/api/me/year`), где сначала пробуется LLM,
/// а без него включается детерминированный подбор по жанру. В локальном
/// режиме подбирается на клиенте.
class WrappedPersona {
  final String nickname;
  final String description;
  final String tagline;
  final String emoji;
  final List<Color> colors;
  final bool fromLlm;

  const WrappedPersona({
    required this.nickname,
    required this.description,
    required this.tagline,
    required this.emoji,
    required this.colors,
    this.fromLlm = false,
  });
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

  /// Альтер-эго года (может быть null в старых сохранённых итогах).
  final WrappedPersona? persona;

  /// true — текст написан LLM; false — собран сервером по цифрам.
  final bool storyFromLlm;

  /// «year» — точные даты за год; «all_time» — по счётчикам плееров.
  /// Нужен, чтобы честно подписать цифры и скрыть временные срезы.
  final String basis;

  /// Есть ли датированные данные для часов/месяцев/дней.
  final bool hasTimeData;

  /// Сколько треков библиотеки не включали ни разу (крючок возврата).
  final int unheardTracks;

  /// Сколько треков бросали (кандидаты на второй шанс).
  final int abandonedTracks;

  /// Примеры открытий года (для слайда с обложками).
  final List<WrappedTrack> discoveriesSample;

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
    this.persona,
    this.storyFromLlm = false,
    this.basis = 'year',
    this.hasTimeData = true,
    this.unheardTracks = 0,
    this.abandonedTracks = 0,
    this.discoveriesSample = const [],
  });

  int get displayMinutes => minutes > 0 ? minutes : totalListeningSeconds ~/ 60;

  /// «Это 11 суток в музыке» — считается из минут, не хардкод.
  int get fullDays => displayMinutes > 0 ? displayMinutes ~/ 1440 : 0;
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
  bool _sharing = false;
  bool _startingWave = false;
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
              lang: Localizations.localeOf(context).languageCode,
            )
            // Внутри клиента уже 90 с; обёртка не должна обрывать раньше,
            // иначе на экране оказывался сырой текст таймаута Dio.
            .timeout(const Duration(seconds: 95));
        _serverStatus = '${data['status'] ?? ''}';
        _serverDraft = data['draft'] == true;
        brainStats = _statsFromBrain(data);
      }
    } catch (e) {
      debugPrint('[Wrapped] Brain year summary failed: $e');
    }

    if (brainStats != null && brainStats.totalPlayCount > 0) {
      if (!mounted) return;
      _applyPersonaColor(brainStats);
      _cacheForBanner(brainStats);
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
      _applyPersonaColor(stats);
      _cacheForBanner(stats);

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
    final n = rawNumbers is Map ? Map<String, dynamic>.from(rawNumbers) : data;

    final artistsRaw = (n['top_artists'] as List?) ?? const [];
    final tracksRaw = (n['top_tracks'] as List?) ?? const [];
    final genresRaw = (n['top_genres'] as List?) ?? const [];
    final monthsRaw = (n['top_months'] as List?) ?? const [];

    final topArtists = <WrappedEntry>[];
    for (final raw in artistsRaw) {
      if (raw is! Map) continue;
      final name = '${raw['name'] ?? raw['artist_name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final topTrack = '${raw['top_track'] ?? ''}'.trim();
      topArtists.add(WrappedEntry(
        artist: name,
        artistId: _strOrNull(raw['artist_external_id']),
        playCount: _asInt(raw['plays']),
        coverTrackId: _strOrNull(raw['cover_track_id']),
        topTracks: topTrack.isEmpty ? const [] : [topTrack],
      ));
    }

    final topTracks = <WrappedTrack>[];
    for (final raw in tracksRaw) {
      if (raw is! Map) continue;
      final title = '${raw['title'] ?? raw['name'] ?? ''}'.trim();
      if (title.isEmpty) continue;
      final brainId = _strOrNull(raw['track_id'] ?? raw['id']);
      final externalId = _strOrNull(raw['external_id']);
      topTracks.add(WrappedTrack(
        Song(
          id: externalId ?? brainId ?? title,
          title: title,
          artist: _strOrNull(raw['artist_name'] ?? raw['artist']),
          album: _strOrNull(raw['album_name']),
        ),
        _asInt(raw['plays']),
        coverTrackId: brainId,
      ));
    }

    final topGenres = <MapEntry<String, int>>[];
    for (final raw in genresRaw) {
      if (raw is! Map) continue;
      final name = '${raw['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      topGenres.add(MapEntry(name, _asInt(raw['plays'])));
    }

    // Месяцы — по порядку календаря, а не по количеству прослушиваний.
    final months = <MapEntry<int, int>>[];
    for (final raw in monthsRaw) {
      if (raw is! Map) continue;
      final m = _asInt(raw['month']);
      if (m < 1 || m > 12) continue;
      months.add(MapEntry(m, _asInt(raw['plays'])));
    }
    months.sort((a, b) => a.key.compareTo(b.key));
    final topMonths =
        months.map((e) => MapEntry(_monthName(e.key), e.value)).toList();

    // Примеры открытий: мозг отдаёт title/artist_name/external_id, обложка
    // тянется по external_id через Subsonic.
    final discoveriesSample = <WrappedTrack>[];
    for (final raw in (n['discoveries_sample'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final title = '${raw['title'] ?? ''}'.trim();
      if (title.isEmpty) continue;
      final ext = _strOrNull(raw['external_id']);
      final brainId = _strOrNull(raw['track_id']);
      discoveriesSample.add(WrappedTrack(
        Song(
          id: ext ?? brainId ?? title,
          title: title,
          artist: _strOrNull(raw['artist_name']),
        ),
        0,
        coverTrackId: brainId,
      ));
    }

    final plays = _asInt(n['plays']);
    final minutes = _asInt(n['minutes']);
    final rawStory = _strOrNull(data['story']);
    final story = rawStory ?? _strOrNull(data['comment']) ?? '';
    final peakRaw = n['peak_hour'];
    final peakHour = peakRaw is num ? peakRaw.round() : -1;

    final lang = Localizations.localeOf(context).languageCode;
    final persona = _parsePersona(
      data['persona'] ?? n['persona_$lang'] ?? n['persona_ru'] ?? n['persona_en'],
    );

    return WrappedYearStats(
      year: _asInt(data['year']) == 0 ? _year : _asInt(data['year']),
      topArtists: topArtists.take(5).toList(),
      topTracks: topTracks.take(10).toList(),
      topGenres: topGenres.take(5).toList(),
      totalListeningSeconds: minutes * 60,
      uniqueTrackCount: _asInt(n['unique_tracks']),
      totalPlayCount: plays,
      mostActiveDay: _weekdayLabel(n['weekday']),
      mostActiveMonth:
          topMonths.isNotEmpty ? topMonths.first.key : _monthLabel(n['month']),
      minutes: minutes,
      activeDays: _asInt(n['active_days']),
      peakHour: peakHour,
      discoveries: _asInt(n['discoveries']),
      topMonths: topMonths,
      newLikes: _asInt(n['new_likes']),
      skips: _asInt(n['skips']),
      replays: _asInt(n['replays']),
      completes: _asInt(n['completes']),
      story: story,
      fromBrain: true,
      persona: persona,
      storyFromLlm: rawStory != null || data['comment_source'] == 'llm',
      basis: '${n['basis'] ?? 'year'}',
      hasTimeData: n['has_time_data'] != false,
      unheardTracks: _asInt(n['unheard_tracks']),
      abandonedTracks: _asInt(n['abandoned_tracks']),
      discoveriesSample: discoveriesSample.take(6).toList(),
    );
  }

  /// Разбирает `persona` из ответа Brain: прозвище, описание, эмодзи, палитра.
  WrappedPersona? _parsePersona(dynamic raw) {
    if (raw is! Map) return null;
    final nickname = _strOrNull(raw['nickname']);
    if (nickname == null) return null;
    final colors = <Color>[];
    final rawColors = raw['colors'];
    if (rawColors is List) {
      for (final c in rawColors.take(2)) {
        final parsed = _hexColor('$c');
        if (parsed != null) colors.add(parsed);
      }
    }
    return WrappedPersona(
      nickname: nickname,
      description: _strOrNull(raw['description']) ?? '',
      tagline: _strOrNull(raw['tagline']) ?? '',
      emoji: _strOrNull(raw['emoji']) ?? '🎵',
      colors: colors.isEmpty
          ? const [Color(0xFF1DB954), Color(0xFF0D47A1)]
          : colors,
      fromLlm: '${raw['source'] ?? ''}' == 'llm',
    );
  }

  Color? _hexColor(String raw) {
    var s = raw.trim().replaceFirst('#', '');
    if (s.length == 3) {
      s = s.split('').map((c) => '$c$c').join();
    }
    if (s.length != 6) return null;
    final value = int.tryParse(s, radix: 16);
    return value == null ? null : Color(0xFF000000 | value);
  }

  /// Локальный фолбэк, когда Brain выключен: подбор по главному жанру.
  WrappedPersona _localPersona(List<MapEntry<String, int>> genres) {
    final ru = Localizations.localeOf(context).languageCode == 'ru';
    final g = genres.isEmpty ? '' : genres.first.key.toLowerCase();
    const table = <String, List<String>>{
      'techno|house|electronic|edm|dance|trance|disco|synth|rave|electro': [
        'Зажигатель танцпола',
        'Dancefloor Igniter',
        'Твоя энергия превращает любой плейлист в вечеринку.',
        'Your energy turns any playlist into a party.',
        '🕺',
        '#FF6D00',
        '#FFD600',
      ],
      'rock|metal|punk|grunge|alternative|hardcore': [
        'Рок-бунтарь',
        'Rock Rebel',
        'Гитарный напор и никаких компромиссов.',
        'Guitar-driven and uncompromising.',
        '🎸',
        '#D32F2F',
        '#7B1FA2',
      ],
      'hip|rap|trap|drill|grime': [
        'Хип-хоп рассказчик',
        'Hip-Hop Storyteller',
        'Ритм, панчи и истории на повтор.',
        'Rhythm, punchlines and stories on repeat.',
        '🎤',
        '#6A1B9A',
        '#FFB300',
      ],
      'jazz|blues|soul|funk|r&b|rnb': [
        'Соул-романтик',
        'Soul Romantic',
        'Тёплый грув и бархатный вечер.',
        'Warm groove and a velvet evening.',
        '🎷',
        '#4E342E',
        '#FFB74D',
      ],
      'classical|orchestra|opera|piano|baroque': [
        'Классический эстет',
        'Classical Aesthete',
        'Большая форма, глубина и тишина между нотами.',
        'Big form, depth and silence between notes.',
        '🎻',
        '#263238',
        '#90A4AE',
      ],
      'indie|folk|acoustic|country': [
        'Инди-мечтатель',
        'Indie Dreamer',
        'Тёплые акустические истории и свой мир.',
        'Warm acoustic stories and a world of your own.',
        '🌿',
        '#1B5E20',
        '#81C784',
      ],
      'ambient|chill|lofi|lo-fi|sleep|downtempo': [
        'Ночной созерцатель',
        'Night Contemplator',
        'Тихие текстуры для мыслей и темноты.',
        'Quiet textures for thoughts and the dark.',
        '🌙',
        '#1A237E',
        '#7986CB',
      ],
      'reggae|ska|latin|salsa|afro': [
        'Солнечный волновод',
        'Sunny Wave Rider',
        'Ритм, который греет даже зимой.',
        'A rhythm that warms you even in winter.',
        '🌴',
        '#F57F17',
        '#00C853',
      ],
      'pop|k-pop|j-pop': [
        'Поп-звезда',
        'Pop Star',
        'Хиты, припевы и настроение на максимум.',
        'Hooks, choruses and maximum mood.',
        '✨',
        '#E91E63',
        '#FF80AB',
      ],
    };
    for (final entry in table.entries) {
      if (entry.key.split('|').any((k) => g.contains(k))) {
        final v = entry.value;
        return WrappedPersona(
          nickname: ru ? v[0] : v[1],
          description: ru ? v[2] : v[3],
          tagline: ru ? 'Ваше музыкальное альтер-эго' : 'Your musical alter ego',
          emoji: v[4],
          colors: [
            _hexColor(v[5]) ?? const Color(0xFF1DB954),
            _hexColor(v[6]) ?? const Color(0xFF0D47A1),
          ],
        );
      }
    }
    return WrappedPersona(
      nickname: ru ? 'Музыкальный путешественник' : 'Musical Wanderer',
      description: ru
          ? 'Жанры меняются, а вкус остаётся твоим.'
          : 'Genres change, your taste stays yours.',
      tagline: ru ? 'Ваше музыкальное альтер-эго' : 'Your musical alter ego',
      emoji: '🎵',
      colors: const [Color(0xFF1DB954), Color(0xFF0D47A1)],
    );
  }

  int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse('${value ?? ''}') ?? 0;
  }

  String? _strOrNull(dynamic value) {
    final s = '${value ?? ''}'.trim();
    return s.isEmpty ? null : s;
  }

  /// Локализованное название месяца. intl подтягивает данные локали вместе
  /// с GlobalMaterialLocalizations, поэтому DateFormat работает без ручной
  /// инициализации; при сбое — встроенный список.
  String _monthName(int month) {
    if (month < 1 || month > 12) return '—';
    final locale = Localizations.localeOf(context);
    try {
      final name = DateFormat.MMMM(locale.toLanguageTag())
          .format(DateTime(2000, month, 1));
      if (name.isNotEmpty) {
        return name[0].toUpperCase() + name.substring(1);
      }
    } catch (_) {}
    const ru = [
      'Январь',
      'Февраль',
      'Март',
      'Апрель',
      'Май',
      'Июнь',
      'Июль',
      'Август',
      'Сентябрь',
      'Октябрь',
      'Ноябрь',
      'Декабрь'
    ];
    const en = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December'
    ];
    final names = locale.languageCode == 'ru' ? ru : en;
    return names[month - 1];
  }

  String _weekdayLabel(dynamic raw) {
    if (raw == null || raw.toString().trim().isEmpty) return '—';
    final i = _asInt(raw);
    if (i < 0 || i > 6) return '—';
    final locale = Localizations.localeOf(context);
    try {
      final name = DateFormat.EEEE(locale.toLanguageTag())
          .format(DateTime(2024, 1, 1 + i)); // 2024-01-01 — понедельник
      if (name.isNotEmpty) {
        return name[0].toUpperCase() + name.substring(1);
      }
    } catch (_) {}
    const ru = [
      'Понедельник',
      'Вторник',
      'Среда',
      'Четверг',
      'Пятница',
      'Суббота',
      'Воскресенье'
    ];
    const en = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday'
    ];
    return (locale.languageCode == 'ru' ? ru : en)[i];
  }

  String _monthLabel(dynamic raw) => _monthName(_asInt(raw));

  String _formatListeningTime(int totalMinutes) {
    final l10n = AppLocalizations.of(context)!;
    final hours = totalMinutes ~/ 60;
    final rest = totalMinutes % 60;
    if (hours > 0) return l10n.wrappedHoursMinutes(hours, rest);
    return l10n.wrappedMinutesOnly(rest);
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
            lang: Localizations.localeOf(context).languageCode,
            force: true,
          )
          .timeout(const Duration(seconds: 40));
      if (!mounted) return;
      final stats = _statsFromBrain(data);
      if (stats != null) {
        _applyPersonaColor(stats);
        _cacheForBanner(stats);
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
          SnackBar(
            content: Text(AppLocalizations.of(context)!.wrappedStoryFailed),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  /// Собирает карточку для текущего слайда: «Поделиться» на каждом экране.
  _ShareSpec _shareSpecForCurrentPage() {
    final l10n = AppLocalizations.of(context)!;
    final s = _stats!;
    final topArtist = s.topArtists.isNotEmpty ? s.topArtists.first.artist : '';
    final text = l10n.wrappedShareText(s.year, s.totalPlayCount, topArtist);
    final subject = l10n.wrappedShareSubject(s.year);
    final baseColors = (s.persona?.colors.isNotEmpty ?? false)
        ? s.persona!.colors
        : <Color>[_dominantColor, const Color(0xFF0D47A1)];
    final footer = l10n.wrappedShareCardFooter(s.year);

    WrappedShareCard make({
      required String label,
      required String headline,
      String? subline,
      String? emoji,
      List<Color>? colors,
      String? imageUrl,
    }) {
      return WrappedShareCard(
        year: s.year,
        label: label,
        headline: headline,
        subline: subline,
        emoji: emoji ?? s.persona?.emoji ?? '🎵',
        colors: colors ?? baseColors,
        imageUrl: imageUrl,
        footer: footer,
      );
    }

    _ShareSpec wrap(WrappedShareCard c, {String? imageUrl}) =>
        _ShareSpec(card: c, text: text, subject: subject, imageUrl: imageUrl);

    // Вид текущей страницы берём из того же списка, что и PageView:
    // добавление/скрытие слайда не сдвигает share-карточки.
    final kinds = _pageKinds();
    final kind = (_currentPage >= 0 && _currentPage < kinds.length)
        ? kinds[_currentPage]
        : _WrappedKind.summary;

    switch (kind) {
      case _WrappedKind.intro:
      case _WrappedKind.persona:
        return wrap(_personaOrStatsCard(make));
      case _WrappedKind.artist:
        if (s.topArtists.isEmpty) return wrap(_statsCard(make));
        final a = s.topArtists.first;
        final url = _resolveCoverUrl(
            brainId: a.coverTrackId, coverArt: a.coverArt, size: 720);
        return wrap(
          make(
            label: l10n.wrappedOfTheYearArtist,
            headline: a.artist,
            subline: l10n.wrappedPlays(a.playCount),
            emoji: '🎤',
            imageUrl: url,
          ),
          imageUrl: url,
        );
      case _WrappedKind.track:
        if (s.topTracks.isEmpty) return wrap(_statsCard(make));
        final t = s.topTracks.first;
        final url = _resolveCoverUrl(
            brainId: t.coverTrackId, coverArt: t.song.coverArt, size: 720);
        final sub = [t.song.artist, t.song.album]
            .whereType<String>()
            .where((e) => e.trim().isNotEmpty)
            .join(' · ');
        return wrap(
          make(
            label: l10n.wrappedOfTheYearTrack,
            headline: t.song.title,
            subline: sub.isEmpty ? l10n.wrappedPlays(t.playCount) : sub,
            emoji: '🎧',
            imageUrl: url,
          ),
          imageUrl: url,
        );
      case _WrappedKind.genre:
        if (s.topGenres.isEmpty) return wrap(_statsCard(make));
        return wrap(
          make(
            label: l10n.wrappedOfTheYearGenre,
            headline: s.topGenres.first.key,
            subline: s.topGenres.take(3).map((e) => e.key).join(' · '),
            emoji: '🎼',
          ),
        );
      case _WrappedKind.months:
        final top = s.topMonths.reduce((a, b) => a.value >= b.value ? a : b);
        return wrap(
          make(
            label: l10n.wrappedTopMonths,
            headline: top.key,
            subline: '${l10n.wrappedPlays(top.value)} · '
                '${s.topMonths.take(3).map((e) => '${e.key} — ${e.value}').join(' · ')}',
            emoji: '📅',
          ),
        );
      case _WrappedKind.discoveries:
        return wrap(
          make(
            label: l10n.wrappedDiscoveriesTitle,
            headline: '${s.discoveries}',
            subline: [
              s.discoveriesSample.take(3).map((t) => t.song.title).join(' · '),
              if (s.unheardTracks > 0)
                l10n.wrappedDiscoveriesUnheard(s.unheardTracks),
            ].where((x) => x.trim().isNotEmpty).join('\n'),
            emoji: '✨',
          ),
        );
      case _WrappedKind.story:
        return wrap(
          make(
            label: l10n.wrappedStoryTitle,
            headline: l10n.wrappedSummaryTitle,
            subline: s.story,
            emoji: '💬',
          ),
        );
      case _WrappedKind.stats:
      case _WrappedKind.summary:
        return wrap(_statsCard(make));
    }
  }

  WrappedShareCard _personaOrStatsCard(_ShareCardBuilder make) {
    final l10n = AppLocalizations.of(context)!;
    final p = _stats!.persona;
    if (p != null) {
      return make(
        label: l10n.wrappedPersonaLabel,
        headline: p.nickname,
        subline: p.description,
        emoji: p.emoji,
        colors: p.colors,
      );
    }
    return _statsCard(make);
  }

  WrappedShareCard _statsCard(_ShareCardBuilder make) {
    final l10n = AppLocalizations.of(context)!;
    final s = _stats!;
    // «Это N суток»: N = минуты / 1440, не константа.
    final daysLine =
        s.fullDays >= 1 ? l10n.wrappedFullDaysInMusic(s.fullDays) : '';
    final sub = [
      daysLine.isEmpty ? _formatListeningTime(s.displayMinutes) : daysLine,
      l10n.wrappedPlays(s.totalPlayCount),
      if (s.topArtists.isNotEmpty) s.topArtists.first.artist,
    ].join(' · ');
    // Честная подпись: если точных дат мало, это счётчики плееров.
    final note =
        s.basis == 'all_time' ? l10n.wrappedFromCounters : '';
    return make(
      label: l10n.wrappedStatsTitle,
      headline: '${s.totalPlayCount}',
      subline: note.isEmpty ? sub : '$sub\n$note',
      emoji: '📊',
    );
  }

  Future<void> _shareCurrentPage() async {
    if (_sharing) return;
    final l10n = AppLocalizations.of(context)!;
    final spec = _shareSpecForCurrentPage();
    setState(() => _sharing = true);
    final ok = await WrappedShareService.share(
      context: context,
      card: spec.card,
      text: spec.text,
      subject: spec.subject,
      precacheUrl: spec.imageUrl,
    );
    if (!mounted) return;
    setState(() => _sharing = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.wrappedShareFailed)),
      );
    }
  }

  /// Красит фон экрана в цвет альтер-эго — как карточки в сервисах музыки.
  void _applyPersonaColor(WrappedYearStats? stats) {
    final colors = stats?.persona?.colors;
    if (colors != null && colors.isNotEmpty) {
      _dominantColor = colors.first;
    }
  }

  /// Запоминает итоги для карточки в библиотеке (без повторных запросов).
  void _cacheForBanner(WrappedYearStats stats) {
    final p = stats.persona;
    WrappedBannerCache.update(
      year: stats.year,
      plays: stats.totalPlayCount,
      nickname: p?.nickname,
      description: p?.description,
      emoji: p?.emoji,
      colors: p?.colors,
    );
  }

  WrappedYearStats _emptyStats(int year) {    return WrappedYearStats(
      year: year,
      topArtists: const [],
      topTracks: const [],
      topGenres: const [],
      totalListeningSeconds: 0,
      uniqueTrackCount: 0,
      totalPlayCount: 0,
      mostActiveDay: '—',
      mostActiveMonth: '—',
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

    final unknownArtist = AppLocalizations.of(context)!.wrappedUnknownArtist;
    for (final song in yearSongs) {
      final artist = song.artist ?? unknownArtist;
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

    for (final song in yearSongs) {
      if (song.created != null) {
        final dt = song.created!;
        final weekday = dt.weekday - 1;
        dayCounts[weekday] = (dayCounts[weekday] ?? 0) + 1;
        final month = dt.month - 1;
        monthCounts[month] = (monthCounts[month] ?? 0) + 1;
      }
    }

    String mostActiveDay = '—';
    String mostActiveMonth = '—';

    if (dayCounts.isNotEmpty) {
      final topDay = dayCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      mostActiveDay = _weekdayLabel(topDay.first.key);
    }

    if (monthCounts.isNotEmpty) {
      final topMonth = monthCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      mostActiveMonth = _monthName(topMonth.first.key + 1);
    }

    final monthEntries = monthCounts.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final topMonths = monthEntries
        .map((e) => MapEntry(_monthName(e.key + 1), e.value))
        .toList();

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
      topMonths: topMonths,
      persona: _localPersona(topGenres),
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
    final l10n = AppLocalizations.of(context)!;
    final preparing = _serverStatus.isNotEmpty || _serverDraft;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              preparing ? Icons.hourglass_top_rounded : Icons.music_off_rounded,
              size: 64,
              color: Colors.white.withAlpha(60),
            ),
            const SizedBox(height: 16),
            Text(
              preparing ? l10n.wrappedPreparing : l10n.wrappedNoPlays,
              style: TextStyle(
                color: Colors.white.withAlpha(180),
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              _serverDraft ? l10n.wrappedDraftBody : l10n.wrappedNoPlaysBody,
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
              label: Text(l10n.wrappedBack),
              style: TextButton.styleFrom(foregroundColor: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }

  /// Порядок слайдов и их условное появление — единственный источник правды.
  List<_WrappedKind> _pageKinds() {
    final s = _stats!;
    return [
      _WrappedKind.intro,
      if (s.persona != null) _WrappedKind.persona,
      _WrappedKind.artist,
      _WrappedKind.track,
      _WrappedKind.genre,
      if (s.topMonths.isNotEmpty && s.hasTimeData) _WrappedKind.months,
      if (s.discoveries > 0 && s.discoveriesSample.isNotEmpty)
        _WrappedKind.discoveries,
      _WrappedKind.stats,
      if (s.story.trim().isNotEmpty) _WrappedKind.story,
      _WrappedKind.summary,
    ];
  }

  Widget Function() _builderFor(_WrappedKind kind) {
    switch (kind) {
      case _WrappedKind.intro:
        return () => _buildIntroPage();
      case _WrappedKind.persona:
        return () => _buildPersonaPage();
      case _WrappedKind.artist:
        return () => _buildTopArtistsPage();
      case _WrappedKind.track:
        return () => _buildTopTracksPage();
      case _WrappedKind.genre:
        return () => _buildGenresPage();
      case _WrappedKind.months:
        return () => _buildMonthsPage();
      case _WrappedKind.discoveries:
        return () => _buildDiscoveriesPage();
      case _WrappedKind.stats:
        return () => _buildStatsPage();
      case _WrappedKind.story:
        return () => _buildStoryPage();
      case _WrappedKind.summary:
        return () => _buildSummaryPage();
    }
  }

  Widget _buildWrappedBody() {
    final l10n = AppLocalizations.of(context)!;
    // Страницы и их «виды» строятся из ОДНОГО списка условий: иначе при
    // добавлении слайда разъезжается привязка «какая карточка для share».
    final kinds = _pageKinds();
    final pages = <Widget Function()>[
      for (final k in kinds) _builderFor(k),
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
                      l10n.wrappedTitle(_stats!.year),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.wrappedShare,
                      icon: const Icon(Icons.ios_share_rounded,
                          color: Colors.white),
                      onPressed: _sharing ? null : _shareCurrentPage,
                    ),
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
                      final artistIndex =
                          min(_currentPage, _stats!.topArtists.length - 1);
                      final color =
                          _artistColors[_stats!.topArtists[artistIndex].artist];
                      if (color != null) _dominantColor = color;
                    }
                  });
                },
                // Плавное появление каждой страницы: лёгкий подъём + фейд.
                // Каждая страница строится при пролистывании, поэтому это
                // «въезд» нового экрана, а не анимация всей ленты сразу.
                itemBuilder: (context, index) => _WrappedReveal(
                  key: ValueKey('wrapped-$index'),
                  child: pages[index](),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32)
                  .copyWith(bottom: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton.icon(
                    onPressed: _sharing ? null : _shareCurrentPage,
                    icon: _sharing
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white.withAlpha(180),
                            ),
                          )
                        : const Icon(Icons.ios_share_rounded, size: 16),
                    label: Text(l10n.wrappedShare),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: Colors.white.withAlpha(20),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 9),
                      textStyle: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(22),
                        side: BorderSide(color: Colors.white.withAlpha(50)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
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
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  // Page 0: Intro
  Widget _buildIntroPage() {
    final l10n = AppLocalizations.of(context)!;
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
                l10n.wrappedIntroTitle,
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
                l10n.wrappedDraftNotice,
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                decoration: BoxDecoration(
                  color: _dominantColor.withAlpha(30),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: _dominantColor.withAlpha(80),
                  ),
                ),
                child: Text(
                  l10n.wrappedSongsPlayed(_stats!.totalPlayCount),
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
                    l10n.wrappedSwipeUp,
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

  // Page: альтер-эго года («Музыкальный зажигатель танцпола»)
  Widget _buildPersonaPage() {
    final l10n = AppLocalizations.of(context)!;
    final p = _stats!.persona!;
    final c = p.colors.isNotEmpty ? p.colors.first : _dominantColor;
    final c2 = p.colors.length > 1 ? p.colors[1] : c;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              l10n.wrappedPersonaLabel,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withAlpha(150),
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 3,
              ),
            ),
            const SizedBox(height: 24),
            Container(
              width: 210,
              height: 210,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    c.withAlpha(90),
                    c2.withAlpha(24),
                  ],
                ),
                border: Border.all(color: Colors.white.withAlpha(60)),
                boxShadow: [
                  BoxShadow(
                    color: c.withAlpha(120),
                    blurRadius: 60,
                    spreadRadius: 8,
                  ),
                ],
              ),
              // Иконка вместо эмодзи — тот же набор, что на share-карточке.
              child: Icon(
                wrappedIconFor(p.emoji),
                size: 96,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 28),
            Text(
              p.nickname,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 34,
                fontWeight: FontWeight.w900,
                height: 1.15,
              ),
            ),
            if (p.description.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(
                p.description,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withAlpha(190),
                  fontSize: 16,
                  height: 1.45,
                ),
              ),
            ],
            const SizedBox(height: 28),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(18),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white.withAlpha(40)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    p.fromLlm
                        ? Icons.auto_awesome_rounded
                        : Icons.equalizer_rounded,
                    size: 14,
                    color: Colors.white.withAlpha(190),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    p.tagline.isEmpty ? l10n.wrappedPersonaLabel : p.tagline,
                    style: TextStyle(
                      color: Colors.white.withAlpha(190),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),
            Text(
              l10n.wrappedSwipeUp,
              style: TextStyle(
                color: Colors.white.withAlpha(70),
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Page 1: Top Artists
  Widget _buildTopArtistsPage() {
    final l10n = AppLocalizations.of(context)!;
    final artists = _stats!.topArtists;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          Text(
            l10n.wrappedTopArtists,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.wrappedTopArtistsSubtitle(_stats!.year),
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
    final l10n = AppLocalizations.of(context)!;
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
              child: _coverImage(
                brainId: artist.coverTrackId,
                coverArt: artist.coverArt,
                fallback: Icons.person,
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
                  l10n.wrappedPlays(artist.playCount),
                  style: TextStyle(
                    color: Colors.white.withAlpha(140),
                    fontSize: 13,
                  ),
                ),
                if (artist.topTracks.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    artist.topTracks.first,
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
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: color.withAlpha(30),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'в…',
                style: TextStyle(color: color, fontSize: 14),
              ),
            ),
        ],
      ),
    );
  }

  // Page 2: Top Tracks
  Widget _buildTopTracksPage() {
    final l10n = AppLocalizations.of(context)!;
    final tracks = _stats!.topTracks;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          Text(
            l10n.wrappedTopTracks,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.wrappedTopTracksSubtitle(_stats!.year),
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
    final l10n = AppLocalizations.of(context)!;
    final isTop3 = rank <= 3;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color:
            isTop3 ? _dominantColor.withAlpha(15) : Colors.white.withAlpha(5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Text(
              '$rank',
              style: TextStyle(
                color: isTop3 ? _dominantColor : Colors.white.withAlpha(100),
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
              child: _coverImage(
                brainId: track.coverTrackId,
                coverArt: track.song.coverArt,
                fallback: Icons.music_note,
                iconSize: 18,
              ),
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
                  track.song.artist ?? l10n.wrappedUnknownArtist,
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

  /// Обложка: сначала Brain (`/api/covers/track/{id}`), затем локальный
  /// Subsonic/Navidrome по coverArt. Иначе — иконка-плейсхолдер.
  Widget _coverImage({
    String? brainId,
    String? coverArt,
    IconData fallback = Icons.music_note,
    double iconSize = 22,
  }) {
    final placeholder = Container(
      color: Colors.white.withAlpha(15),
      child: Icon(fallback, size: iconSize, color: Colors.white.withAlpha(40)),
    );
    final url = _resolveCoverUrl(brainId: brainId, coverArt: coverArt);
    if (url == null) return placeholder;
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      placeholder: (_, __) => placeholder,
      errorWidget: (_, __, ___) => placeholder,
    );
  }

  String? _resolveCoverUrl({String? brainId, String? coverArt, int size = 240}) {
    if (brainId != null && brainId.isNotEmpty) {
      final client = context.read<KumaFlowBrainBridge>().client;
      final url = client?.coverUrl(brainId, size: size);
      if (url != null && url.isNotEmpty) return url;
    }
    if (coverArt != null && coverArt.isNotEmpty) {
      final url =
          context.read<SubsonicService>().getCoverArtUrl(coverArt, size: size);
      if (url.isNotEmpty) return url;
    }
    return null;
  }

  // Page 3: Genres
  Widget _buildGenresPage() {
    final l10n = AppLocalizations.of(context)!;
    final genres = _stats!.topGenres;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          Text(
            l10n.wrappedTopGenres,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.wrappedTopGenresSubtitle,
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
                      l10n.wrappedNoGenres,
                      style: TextStyle(
                          color: Colors.white.withAlpha(100), fontSize: 14),
                    ),
                  )
                : Column(
                    children: [
                      for (int i = 0; i < genres.length; i++)
                        _buildGenreBar(
                            genres[i], i, genres.first.value.toString()),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildGenreBar(
      MapEntry<String, int> genre, int index, String topGenre) {
    final l10n = AppLocalizations.of(context)!;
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
                  l10n.wrappedPlays(genre.value),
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

  // Page 4: Months
  static const _monthShortRu = [
    'янв', 'фев', 'мар', 'апр', 'май', 'июн',
    'июл', 'авг', 'сен', 'окт', 'ноя', 'дек',
  ];
  static const _monthShortEn = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  /// Карта года: все 12 месяцев столбиками. Рост столбиков анимируется,
  /// лучший месяц подсвечен и подписан «твой пик» — это читается мгновенно,
  /// в отличие от списка месяцев.
  Widget _buildMonthsPage() {
    final l10n = AppLocalizations.of(context)!;
    final ru = Localizations.localeOf(context).languageCode != 'en';
    final labels = ru ? _monthShortRu : _monthShortEn;
    // Приводим к 12 слотам: мозг отдаёт только месяцы с прослушиваниями,
    // а ключ в stats — уже отформатированное имя месяца («Март»).
    final values = List<int>.generate(12, (i) {
      final name = _monthName(i + 1);
      for (final m in _stats!.topMonths) {
        if (m.key == name) return m.value;
      }
      return 0;
    });
    final maxCount = values.fold<int>(0, (a, b) => b > a ? b : a);
    final peakIndex =
        maxCount > 0 ? values.indexOf(maxCount) : -1;
    final peakValue = maxCount;
    final total = values.fold<int>(0, (a, b) => a + b);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 20),
          Text(
            l10n.wrappedTopMonths,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.wrappedTopMonthsSubtitle,
            style: TextStyle(color: Colors.white.withAlpha(140), fontSize: 14),
          ),
          if (peakIndex >= 0) ...[
            const SizedBox(height: 14),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: _dominantColor.withAlpha(46),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _dominantColor.withAlpha(120)),
              ),
              child: Text(
                l10n.wrappedMonthPeak(
                    labels[peakIndex], l10n.wrappedPlays(peakValue)),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Место под число сверху и подпись месяца снизу.
                final maxBarHeight =
                    (constraints.maxHeight - 42).clamp(20.0, 400.0);
                return TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 900),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, _) => Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (var i = 0; i < 12; i++)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Text(
                                  values[i] == 0 ? '' : '${values[i]}',
                                  style: TextStyle(
                                    color: i == peakIndex
                                        ? Colors.white
                                        : Colors.white.withAlpha(110),
                                    fontSize: 9,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                // Высота = доля от максимума × прогресс анимации.
                                Container(
                                  height: (maxCount > 0
                                          ? values[i] / maxCount
                                          : 0) *
                                      maxBarHeight *
                                      t,
                                  width: double.infinity,
                                  constraints:
                                      const BoxConstraints(minHeight: 2),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: i == peakIndex
                                          ? [
                                              _dominantColor,
                                              _dominantColor.withAlpha(140),
                                            ]
                                          : [
                                              Colors.white.withAlpha(70),
                                              Colors.white.withAlpha(20),
                                            ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  labels[i],
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: i == peakIndex
                                        ? Colors.white
                                        : Colors.white.withAlpha(90),
                                    fontSize: 10,
                                    fontWeight: i == peakIndex
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          Text(
            l10n.wrappedYearTotal(l10n.wrappedPlays(total)),
            style: TextStyle(color: Colors.white.withAlpha(110), fontSize: 12),
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }



  // Page 5: Stats
  Widget _buildStatsPage() {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          Text(
            l10n.wrappedStatsTitle,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.wrappedStatsSubtitle(_stats!.year),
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
                  label: l10n.wrappedListeningTime,
                  value: _formatListeningTime(_stats!.displayMinutes),
                  color: const Color(0xFFE91E63),
                ),
                _buildStatCard(
                  icon: Icons.queue_music_rounded,
                  label: l10n.wrappedSongsPlayedLabel,
                  value: '${_stats!.totalPlayCount}',
                  color: const Color(0xFF9C27B0),
                ),
                _buildStatCard(
                  icon: Icons.fiber_new_rounded,
                  label: l10n.wrappedUniqueTracks,
                  value: '${_stats!.uniqueTrackCount}',
                  color: const Color(0xFF2196F3),
                ),
                _buildStatCard(
                  icon: Icons.person_rounded,
                  label: l10n.wrappedTopArtistsLabel,
                  value: '${_stats!.topArtists.length}',
                  color: const Color(0xFFFF9800),
                ),
                _buildStatCard(
                  icon: Icons.calendar_today_rounded,
                  label: l10n.wrappedMostActiveDay,
                  value: _stats!.mostActiveDay,
                  color: _dominantColor,
                ),
                _buildStatCard(
                  icon: Icons.date_range_rounded,
                  label: l10n.wrappedMostActiveMonth,
                  value: _stats!.mostActiveMonth,
                  color: const Color(0xFF00BCD4),
                ),
                if (_stats!.activeDays > 0)
                  _buildStatCard(
                    icon: Icons.event_available_rounded,
                    label: l10n.wrappedActiveDays,
                    value: '${_stats!.activeDays}',
                    color: const Color(0xFF4CAF50),
                  ),
                if (_stats!.peakHour >= 0)
                  _buildStatCard(
                    icon: Icons.nightlight_round,
                    label: l10n.wrappedPeakHour,
                    value: '${_stats!.peakHour.toString().padLeft(2, '0')}:00',
                    color: const Color(0xFF673AB7),
                  ),
                if (_stats!.discoveries > 0)
                  _buildStatCard(
                    icon: Icons.explore_rounded,
                    label: l10n.wrappedDiscoveries,
                    value: '${_stats!.discoveries}',
                    color: const Color(0xFF009688),
                  ),
                if (_stats!.newLikes > 0)
                  _buildStatCard(
                    icon: Icons.favorite_rounded,
                    label: l10n.wrappedNewLikes,
                    value: '${_stats!.newLikes}',
                    color: const Color(0xFFE91E63),
                  ),
                if (_stats!.skips > 0)
                  _buildStatCard(
                    icon: Icons.skip_next_rounded,
                    label: l10n.wrappedSkips,
                    value: '${_stats!.skips}',
                    color: const Color(0xFFFF9800),
                  ),
                if (_stats!.replays > 0)
                  _buildStatCard(
                    icon: Icons.replay_rounded,
                    label: l10n.wrappedReplays,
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

  // Page: Story (комментарий LLM из мозга или текст по цифрам)
  Widget _buildStoryPage() {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          Text(
            l10n.wrappedStoryTitle,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.wrappedStorySubtitle(_stats!.year),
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
              Icon(Icons.auto_awesome_rounded, size: 14, color: _dominantColor),
              const SizedBox(width: 6),
              Text(
                _stats!.storyFromLlm
                    ? l10n.wrappedStoryGeneratedBy
                    : l10n.wrappedStoryByNumbers,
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

  // Page: Summary
  /// Открытия года: три обложки + счётчик. Здесь работает обещание
  /// «сколько ещё не открыто» — и ведёт к кнопке «включить волну».
  Widget _buildDiscoveriesPage() {
    final l10n = AppLocalizations.of(context)!;
    final s = _stats!;
    final sample = s.discoveriesSample.take(3).toList();
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              l10n.wrappedDiscoveriesTitle,
              style: TextStyle(
                color: Colors.white.withAlpha(150),
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 3,
              ),
            ),
            const SizedBox(height: 20),
            TweenAnimationBuilder<int>(
              tween: IntTween(begin: 0, end: s.discoveries),
              duration: const Duration(milliseconds: 900),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) => Text(
                '$value',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 76,
                  fontWeight: FontWeight.w900,
                  height: 1,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.wrappedDiscoveriesNew,
              style: TextStyle(color: Colors.white.withAlpha(170), fontSize: 15),
            ),
            const SizedBox(height: 28),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < sample.length; i++)
                  Padding(
                    padding: EdgeInsets.only(left: i == 0 ? 0 : 10),
                    child: _discoveryCover(sample[i], size: 92),
                  ),
              ],
            ),
            if (sample.isNotEmpty) ...[
              const SizedBox(height: 18),
              Text(
                sample
                    .map((t) => t.song.title)
                    .where((x) => x.trim().isNotEmpty)
                    .join(' · '),
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white.withAlpha(140),
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ],
            const SizedBox(height: 28),
            if (s.unheardTracks > 0)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(10),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  l10n.wrappedDiscoveriesUnheard(s.unheardTracks),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withAlpha(190),
                    fontSize: 13,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _discoveryCover(WrappedTrack t, {required double size}) {
    final url = _resolveCoverUrl(
      brainId: t.coverTrackId,
      coverArt: t.song.coverArt,
      size: 360,
    );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: Colors.white.withAlpha(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(60),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: url == null
          ? const Icon(Icons.album_rounded, color: Colors.white38, size: 40)
          : CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              placeholder: (_, __) =>
                  const Icon(Icons.album_rounded, color: Colors.white38),
              errorWidget: (_, __, ___) =>
                  const Icon(Icons.album_rounded, color: Colors.white38),
            ),
    );
  }

  /// CTA: собрать волну и сразу включить — «итоги» превращаются в плеер.
  Future<void> _startWaveFromWrapped() async {
    if (_startingWave) return;
    setState(() => _startingWave = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final player = context.read<PlayerProvider>();
      final songs = await player.generateMyWavePlaylist(limit: 40);
      if (songs.isEmpty) {
        messenger.showSnackBar(const SnackBar(
            content: Text('Не удалось собрать волну — попробуй ещё раз')));
        return;
      }
      final idx =
          DateTime.now().millisecondsSinceEpoch % songs.length;
      // Обычная волна гасит радио-сид — как на главной.
      clearWaveSeed();
      saveWaveContext(songs.map((s) => s.id).toList(), '', 'local');
      await player.playSong(
        songs[idx],
        playlist: songs,
        startIndex: idx,
        playlistName: 'Моя волна',
        isWave: true,
      );
      if (mounted) navigator.pop();
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('Волна не запустилась')));
    } finally {
      if (mounted) setState(() => _startingWave = false);
    }
  }

  Widget _buildSummaryPage() {
    final l10n = AppLocalizations.of(context)!;
    // Прокрутка: с CTA-кнопкой блок стал выше, на маленьких экранах
    // без неё был бы overflow.
    return Center(
      child: SingleChildScrollView(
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
            Text(
              l10n.wrappedSummaryTitle,
              style: const TextStyle(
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
                    l10n.wrappedSummarySongs,
                  ),
                  const SizedBox(height: 12),
                  _summaryStat(
                    _formatListeningTime(_stats!.displayMinutes),
                    l10n.wrappedSummaryListening,
                  ),
                  const SizedBox(height: 12),
                  _summaryStat(
                    '${_stats!.uniqueTrackCount}',
                    l10n.wrappedSummaryUnique,
                  ),
                  if (_stats!.topArtists.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Divider(color: Colors.white.withAlpha(20)),
                    const SizedBox(height: 16),
                    Text(
                      l10n.wrappedSummaryTopArtist,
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
                      l10n.wrappedPlays(_stats!.topArtists.first.playCount),
                      style: TextStyle(
                        color: Colors.white.withAlpha(140),
                        fontSize: 13,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_stats!.fromBrain && !_stats!.storyFromLlm) ...[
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
                label: Text(_generating
                    ? l10n.wrappedStoryGenerating
                    : l10n.wrappedStoryGenerate),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: _dominantColor.withAlpha(120)),
                ),
              ),
            ],
            const SizedBox(height: 24),
            // Финальный крючок: не «до свидания», а «включи и слушай».
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _startingWave ? null : _startWaveFromWrapped,
                icon: _startingWave
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.black54),
                      )
                    : const Icon(Icons.play_arrow_rounded, size: 22),
                label: Text(
                  l10n.wrappedPlayMyWave,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: _dominantColor,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
              ),
            ),
            if (_stats!.unheardTracks > 0 || _stats!.abandonedTracks > 0) ...[
              const SizedBox(height: 10),
              Text(
                [
                  if (_stats!.unheardTracks > 0)
                    l10n.wrappedDiscoveriesUnheard(_stats!.unheardTracks),
                  if (_stats!.abandonedTracks > 0)
                    l10n.wrappedAbandonedSecondChance(
                        _stats!.abandonedTracks),
                ].join(' · '),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withAlpha(120),
                  fontSize: 11.5,
                ),
              ),
            ],
            const SizedBox(height: 28),
            Text(
              l10n.wrappedMadeWith,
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

/// Функция сборки карточки шаринга (чтобы не дублировать параметры).
typedef _ShareCardBuilder = WrappedShareCard Function({
  required String label,
  required String headline,
  String? subline,
  String? emoji,
  List<Color>? colors,
  String? imageUrl,
});

/// Готовый набор для share-sheet: картинка + текст + тема письма.
class _ShareSpec {
  final WrappedShareCard card;
  final String text;
  final String subject;
  final String? imageUrl;

  const _ShareSpec({
    required this.card,
    required this.text,
    required this.subject,
    this.imageUrl,
  });
}

/// Плавное появление страницы итогов: fade + лёгкий подъём.
///
/// Каждая страница PageView строится при пролистывании, поэтому анимация
/// срабатывает ровно в момент «въезда» — без ручного управления индексами
/// и без риска рассинхрона с PageController.
class _WrappedReveal extends StatefulWidget {
  final Widget child;
  const _WrappedReveal({super.key, required this.child});

  @override
  State<_WrappedReveal> createState() => _WrappedRevealState();
}

class _WrappedRevealState extends State<_WrappedReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  )..forward();
  late final Animation<double> _fade =
      CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0, 0.05),
    end: Offset.zero,
  ).animate(_fade);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}
