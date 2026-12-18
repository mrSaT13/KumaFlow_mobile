import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/book.dart';
import 'kumaflow_brain/kumaflow_brain_bridge.dart';
import 'kumaflow_brain/kumaflow_brain_client.dart';

class AudiobookshelfService {
  static const _kEnabled = 'abs_enabled';
  static const _kUrl = 'abs_url';
  static const _kToken = 'abs_token';

  static final AudiobookshelfService _instance =
      AudiobookshelfService._internal();
  factory AudiobookshelfService() => _instance;
  AudiobookshelfService._internal();

  final ValueNotifier<bool> enabledNotifier = ValueNotifier(false);

  /// Доступны ли книги: локальный ABS включён И настроен, либо интеграция
  /// активна на KumaFlow Brain. На него подписан виджет на главной.
  final ValueNotifier<bool> availableNotifier = ValueNotifier(false);
  SharedPreferences? _prefs;

  KumaFlowBrainBridge? _brain;
  bool _brainListenerAttached = false;
  bool _brainAvailable = false;
  bool _brainProbing = false;
  bool _brainWasActive = false;
  DateTime _lastBrainProbe = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _brainRetryTimer;

  bool get enabled => enabledNotifier.value;
  bool get _hasLocalConfig =>
      enabled && getUrl().isNotEmpty && getToken().isNotEmpty;

  /// Режим «через мозг»: локальный ABS не настроен, но мозг отдаёт книги.
  /// Приоритет у локальной настройки — существующие пользователи не ломаются.
  bool get isBrainMode => !_hasLocalConfig && _brainAvailable;
  bool get brainAvailable => _brainAvailable;

  Future<void> initialize() async {
    _prefs ??= await SharedPreferences.getInstance();
    enabledNotifier.value = _prefs!.getBool(_kEnabled) ?? false;
    _notifyAvailability();
    if (_brain?.isActive == true) {
      unawaited(refreshBrainAvailability());
    }
  }

  Future<void> setEnabled(bool v) async {
    await initialize();
    await _prefs!.setBool(_kEnabled, v);
    enabledNotifier.value = v;
    _notifyAvailability();
  }

  Future<void> setUrl(String url) async {
    await initialize();
    await _prefs!.setString(_kUrl, url);
    _notifyAvailability();
  }

  String getUrl() => _prefs?.getString(_kUrl) ?? '';

  Future<void> setToken(String t) async {
    await initialize();
    await _prefs!.setString(_kToken, t);
    _notifyAvailability();
  }

  String getToken() => _prefs?.getString(_kToken) ?? '';

  /// Настроен локальный ABS ИЛИ активна интеграция на мозге.
  bool get isConfigured => _hasLocalConfig || _brainAvailable;

  void _notifyAvailability() {
    final v = isConfigured;
    if (availableNotifier.value != v) availableNotifier.value = v;
  }

  /// Привязать мозг (вызывается один раз при старте приложения).
  void attachBrain(KumaFlowBrainBridge? bridge) {
    _brain = bridge;
    if (bridge == null) {
      _brainAvailable = false;
      _notifyAvailability();
      return;
    }
    if (!_brainListenerAttached) {
      _brainListenerAttached = true;
      bridge.addListener(_onBrainChanged);
      _brainWasActive = bridge.isActive;
      if (bridge.isActive) {
        unawaited(refreshBrainAvailability(force: true));
        _ensureBrainRetry();
      }
    }
  }

  void _ensureBrainRetry() {
    _brainRetryTimer?.cancel();
    _brainRetryTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      final active = _brain?.isActive ?? false;
      if (!active) {
        _brainRetryTimer?.cancel();
        _brainRetryTimer = null;
        return;
      }
      if (_brainAvailable || _brainProbing) return;
      unawaited(refreshBrainAvailability(force: true));
    });
  }

  void _onBrainChanged() {
    final active = _brain?.isActive ?? false;
    if (active && !_brainWasActive) {
      _brainWasActive = true;
      unawaited(refreshBrainAvailability(force: true));
      _ensureBrainRetry();
    } else if (!active && _brainWasActive) {
      _brainWasActive = false;
      _brainRetryTimer?.cancel();
      _brainRetryTimer = null;
      _setBrainAvailable(false);
    } else if (active) {
      unawaited(refreshBrainAvailability());
    }
  }

  void _setBrainAvailable(bool v) {
    debugPrint('[ABS] brainAvailable=$v (configured=${isConfigured})');
    if (_brainAvailable == v) return;
    _brainAvailable = v;
    _notifyAvailability();
  }

  /// Проверить у мозга наличие включённой интеграции Audiobookshelf.
  /// Ошибки сети не сбрасывают прошлое состояние (избегаем мигания виджета).
  Future<void> refreshBrainAvailability({bool force = false}) async {
    final client = _brain?.client;
    if (client == null) {
      _setBrainAvailable(false);
      return;
    }
    final now = DateTime.now();
    if (_brainProbing) return;
    if (!force && now.difference(_lastBrainProbe).inSeconds < 30) return;
    _brainProbing = true;
    _lastBrainProbe = now;
    try {
      debugPrint('[ABS] probing ${client.activeBaseUrl}/api/audiobooks/home');
      final res = await client
          .audiobooksHome(limit: 1)
          .timeout(const Duration(seconds: 10));
      debugPrint('[ABS] probe response: ok=${res['ok']} '
          'available=${res['available']} keys=${res.keys.take(8).toList()}');
      _setBrainAvailable(res['available'] == true);
    } catch (e) {
      debugPrint('[ABS] probe failed: $e');
      // Мозг недоступен/таймаут — оставляем прежний статус.
    } finally {
      _brainProbing = false;
    }
  }

  KumaFlowBrainClient? get _brainClient => _brain?.client;

  Map<String, dynamic> _brainProgressToAbs(Map<String, dynamic> p) => {
        'currentTime': (p['current_sec'] as num?)?.toDouble() ?? 0,
        'duration': (p['duration_sec'] as num?)?.toDouble() ?? 0,
        'progress': (p['fraction'] as num?)?.toDouble() ?? 0,
        'isFinished': p['is_finished'] == true,
        'lastUpdate': p['last_update'] ?? 0,
      };

  static double _asDouble(dynamic v, [double fallback = 0]) {
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? ''}') ?? fallback;
  }

  static String _personName(dynamic v) {
    if (v is Map) {
      return '${v['name'] ?? v['author'] ?? v['title'] ?? ''}'.trim();
    }
    return '${v ?? ''}'.trim();
  }

  static String _joinPeople(dynamic v) {
    if (v is List) {
      return v.map(_personName).where((e) => e.isNotEmpty).join(', ');
    }
    if (v is String) return v.trim();
    return _personName(v);
  }

  static List<String> _stringList(dynamic v) {
    if (v is List) {
      return v.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
    }
    if (v is String && v.trim().isNotEmpty) return [v.trim()];
    return const [];
  }

  /// Нормализованная книга мозга -> прежняя ABS-форма, чтобы экраны книг
  /// (главная, список, детали, загрузка) работали без переписывания.
  /// Понимает и нормализованный ответ мозга, и вложенный ответ ABS
  /// (`libraryItem.media.metadata`, `mediaProgress`) — иначе на главной
  /// получались карточки «Unknown» без обложек.
  Map<String, dynamic> _brainBookToAbs(Map<String, dynamic> raw,
      {bool detail = false}) {
    final liRaw = raw['libraryItem'];
    final li = liRaw is Map ? Map<String, dynamic>.from(liRaw) : raw;
    final mediaRaw = li['media'] ?? raw['media'];
    final mediaIn = mediaRaw is Map
        ? Map<String, dynamic>.from(mediaRaw)
        : <String, dynamic>{};
    final metaRaw = mediaIn['metadata'] ?? raw['metadata'] ?? li['metadata'];
    final meta = metaRaw is Map
        ? Map<String, dynamic>.from(metaRaw)
        : <String, dynamic>{};

    var id = (raw['id'] ??
            raw['libraryItemId'] ??
            li['id'] ??
            mediaIn['libraryItemId'] ??
            '')
        .toString();
    final rawTitle =
        '${raw['title'] ?? meta['title'] ?? li['title'] ?? ''}'.trim();
    final title = rawTitle.isEmpty ? 'Unknown' : rawTitle;

    final author = _joinPeople(raw['author']).isNotEmpty
        ? _joinPeople(raw['author'])
        : (_joinPeople(meta['authorName']).isNotEmpty
            ? _joinPeople(meta['authorName'])
            : (_joinPeople(meta['authors']).isNotEmpty
                ? _joinPeople(meta['authors'])
                : _joinPeople(meta['author'] ?? li['author'])));
    final narrator = _joinPeople(raw['narrator']).isNotEmpty
        ? _joinPeople(raw['narrator'])
        : (_joinPeople(meta['narratorName']).isNotEmpty
            ? _joinPeople(meta['narratorName'])
            : _joinPeople(meta['narrators']));

    final seriesList = _stringList(raw['series']).isNotEmpty
        ? _stringList(raw['series'])
        : _stringList(meta['series'] ?? meta['seriesName']);
    final genresList = _stringList(raw['genres']).isNotEmpty
        ? _stringList(raw['genres'])
        : _stringList(meta['genres'] ?? meta['genre']);

    final prog = <String, dynamic>{};
    for (final cand in [
      raw['progress'],
      raw['mediaProgress'],
      raw['userMediaProgress'],
      li['mediaProgress'],
      li['userMediaProgress'],
      mediaIn['mediaProgress'],
    ]) {
      if (cand is Map) prog.addAll(Map<String, dynamic>.from(cand));
    }
    if (id.isEmpty) {
      id = '${prog['libraryItemId'] ?? prog['itemId'] ?? ''}';
    }

    var dur = _asDouble(
        raw['duration_sec'] ?? raw['duration'] ?? mediaIn['duration'], 0);
    if (dur <= 0) {
      dur = _asDouble(prog['duration_sec'] ?? prog['duration'], 0);
    }
    final cur = _asDouble(
      prog['current_sec'] ??
          prog['currentTime'] ??
          prog['current_time'] ??
          raw['current_sec'] ??
          raw['currentTime'],
      0,
    );
    var frac = _asDouble(
      prog['fraction'] ??
          prog['progress'] ??
          raw['fraction'] ??
          raw['progress'],
      0,
    );
    if (frac > 1 && dur > 0) frac = frac / dur;
    if (frac <= 0 && dur > 0 && cur > 0) frac = cur / dur;
    final fin = prog['is_finished'] == true ||
        prog['isFinished'] == true ||
        raw['is_finished'] == true ||
        raw['isFinished'] == true;
    final lastUpdate = (prog['last_update'] ??
            prog['lastUpdate'] ??
            raw['last_update'] ??
            raw['lastUpdate'] ??
            0)
        .toString();

    final authorsOut = author.isEmpty
        ? const <Map<String, String>>[]
        : author
            .split(', ')
            .where((e) => e.isNotEmpty)
            .map((n) => {'name': n})
            .toList();
    final metadata = <String, dynamic>{
      'title': title,
      'authorName': author,
      'author': author,
      'authors': authorsOut,
      'narratorName': narrator,
      'narrators': narrator.isEmpty ? const [] : [narrator],
      'description': '${raw['description'] ?? meta['description'] ?? ''}',
      'publisher': '${raw['publisher'] ?? meta['publisher'] ?? ''}',
      'publishedYear': raw['year'] ?? meta['publishedYear'] ?? meta['year'],
      'language': '${raw['language'] ?? meta['language'] ?? ''}',
      'genres': genresList,
      'series': seriesList,
    };
    final partsRaw = raw['parts'];
    final parts = partsRaw is List
        ? partsRaw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : <Map<String, dynamic>>[];
    final media = <String, dynamic>{
      'metadata': metadata,
      'duration': dur,
    };
    if (detail) {
      final rawFiles = raw['audio_files'] ?? mediaIn['audioFiles'];
      final files = rawFiles is List ? rawFiles : const [];
      media['audioFiles'] = files
          .whereType<Map>()
          .map((f) => <String, dynamic>{
                'ino': (f['id'] ?? f['ino'])?.toString() ?? '',
                'duration': _asDouble(f['duration_sec'] ?? f['duration'], 0),
                'metadata': {
                  'filename':
                      '${f['filename'] ?? f['metadata']?['filename'] ?? ''}'
                },
              })
          .toList();
      if (parts.isNotEmpty) {
        // Для плеера «главы» = parts: каждая глава/кусок уже размаплены на файл.
        media['chapters'] = [
          for (int i = 0; i < parts.length; i++)
            {
              'id': '${parts[i]['index'] ?? i}',
              'title': parts[i]['title']?.toString() ?? 'Глава ${i + 1}',
              'start': _asDouble(parts[i]['start'], 0),
              'end': _asDouble(parts[i]['end'], 0),
              'duration': _asDouble(parts[i]['duration'], 0),
            }
        ];
      }
    }
    return {
      'id': id,
      'libraryItemId': id,
      'title': title,
      'media': media,
      'duration': dur,
      'addedAt': raw['added_at'] ?? raw['addedAt'] ?? li['addedAt'] ?? 0,
      'updatedAt':
          raw['updated_at'] ?? raw['updatedAt'] ?? li['updatedAt'] ?? 0,
      if (detail && parts.isNotEmpty) 'brain_parts': parts,
      'userMediaProgress': {
        'currentTime': cur,
        'duration': dur,
        'progress': frac.clamp(0.0, 1.0),
        'isFinished': fin,
        'lastUpdate': int.tryParse(lastUpdate) ?? _asDouble(lastUpdate, 0),
      },
      'brain': raw,
    };
  }

  String getCoverUrl(String itemId, {int width = 400}) {
    if (itemId.isEmpty) return '';
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return '';
      return c.audiobookCoverUrl(itemId, width: width);
    }
    if (!_hasLocalConfig) return '';
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final token = getToken();
    // Support both header and token query for CachedNetworkImage
    return '$base/api/items/$itemId/cover?width=$width&token=$token';
  }

  /// URL для скачивания файла книги (локально — ABS напрямую, через мозг —
  /// brain-стрим с токеном в query).
  String getFileDownloadUrl(String itemId, String fileId) {
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return '';
      return c.audiobookStreamUrl(itemId, fileId: fileId);
    }
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final token = getToken();
    return '$base/api/items/$itemId/file/$fileId?token=$token';
  }

  // Direct cover URL with auth header (for CachedNetworkImage httpHeaders)
  Map<String, String> get authHeaders {
    if (isBrainMode) {
      final token = _brain?.client?.authToken ?? '';
      return token.isEmpty ? const {} : {'Authorization': 'Bearer $token'};
    }
    return {'Authorization': 'Bearer ${getToken()}'};
  }

  /// Extract chapters from expanded item: media.chapters or media.audioFiles[].chapters (lissen fallback)
  List<Map<String, dynamic>> extractChapters(Map<String, dynamic> item) {
    return extractBookChapters(item).map((c) => c.toJson()).toList();
  }

  /// Typed version — returns BookChapter list (Lissen PlayingChapter)
  List<BookChapter> extractBookChapters(Map<String, dynamic> item) {
    final media = item['media'] as Map<String, dynamic>?;
    if (media == null) return [];
    // Prefer media.chapters (top-level)
    final chapters = media['chapters'] as List?;
    if (chapters != null && chapters.isNotEmpty) {
      return chapters
          .map((e) => BookChapter.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
    }
    // Fallback: audioFiles -> chapters (demo Pi case: audioFiles[0].chapters)
    final audioFiles = media['audioFiles'] as List?;
    if (audioFiles != null && audioFiles.isNotEmpty) {
      final all = <Map<String, dynamic>>[];
      for (final f in audioFiles) {
        final fm = f as Map<String, dynamic>;
        final fChaps = fm['chapters'] as List?;
        if (fChaps != null && fChaps.isNotEmpty) {
          all.addAll(fChaps.cast<Map<String, dynamic>>());
        }
      }
      if (all.isNotEmpty)
        return all.map((e) => BookChapter.fromJson(e)).toList();
      // If no embedded chapters, treat each file as a chapter (BookResponseConverter.filesAsChapters)
      if (audioFiles.length > 1) {
        double acc = 0;
        final filesAsChaps = <BookChapter>[];
        for (final f in audioFiles) {
          final fm = f as Map<String, dynamic>;
          final dur = (fm['duration'] as num?)?.toDouble() ?? 0;
          final fname = fm['metadata']?['filename'] as String? ??
              fm['ino']?.toString() ??
              'Track';
          filesAsChaps.add(BookChapter(
              id: fm['ino']?.toString() ?? acc.toString(),
              title: fname,
              start: acc,
              end: acc + dur,
              duration: dur));
          acc += dur;
        }
        return filesAsChaps;
      }
    }
    return [];
  }

  /// Get audioFiles raw list
  List<Map<String, dynamic>> getAudioFiles(Map<String, dynamic> item) {
    final media = item['media'] as Map<String, dynamic>?;
    if (media == null) return [];
    final af = media['audioFiles'] as List?;
    if (af == null) return [];
    return af.cast<Map<String, dynamic>>();
  }

  /// Build MediaProgress from item + progress data (Lissen mergeLocalItemProgress)
  MediaProgress? extractMediaProgress(Map<String, dynamic> item,
      {double? totalDuration}) {
    final dur = totalDuration ?? extractTotalDuration(item);
    // Try embedded userMediaProgress first
    final embedded = item['userMediaProgress'] as Map<String, dynamic>?;
    if (embedded != null) {
      return MediaProgress.fromJson(embedded, totalDuration: dur);
    }
    final prog = item['progress'] as Map<String, dynamic>?;
    if (prog != null) return MediaProgress.fromJson(prog, totalDuration: dur);
    return null;
  }

  double extractTotalDuration(Map<String, dynamic> item) {
    final media = item['media'] as Map<String, dynamic>?;
    if (media == null) return 0;
    return (media['duration'] as num?)?.toDouble() ?? 0;
  }

  Future<Map<String, dynamic>?> fetchBookDetail(String itemId) async {
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return null;
      try {
        final res = await c
            .audiobookDetail(itemId)
            .timeout(const Duration(seconds: 15));
        return _brainBookToAbs(res, detail: true);
      } catch (_) {
        return null;
      }
    }
    if (!_hasLocalConfig) return null;
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final url =
        Uri.parse('$base/api/items/$itemId?expanded=1&include=progress');
    final resp = await http
        .get(url, headers: authHeaders)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return null;
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  Future<List<Map<String, dynamic>>> fetchContinueListening() async {
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return [];
      try {
        final res = await c
            .audiobooksHome(limit: 12)
            .timeout(const Duration(seconds: 10));
        final cont = res['continue'];
        final recent = res['recent'];
        final src = (cont is List && cont.isNotEmpty)
            ? cont
            : (recent is List ? recent : const []);
        if (src.isNotEmpty) {
          final first = src.whereType<Map>().isEmpty
              ? null
              : Map<String, dynamic>.from(src.whereType<Map>().first);
          debugPrint('[ABS] home raw=${first?.keys.take(10).toList()} '
              'title=${first?['title']} nested=${first?['libraryItem'] != null}');
        }
        return src
            .whereType<Map>()
            .map((b) => _brainBookToAbs(Map<String, dynamic>.from(b)))
            .toList();
      } catch (e) {
        debugPrint('[ABS] continue brain failed: $e');
        return [];
      }
    }
    if (!_hasLocalConfig) return [];
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final url = Uri.parse('$base/api/me/items-in-progress');
    final resp = await http
        .get(url, headers: authHeaders)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return [];
    final decoded = jsonDecode(resp.body);
    final data = decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{'items': decoded};
    final items = (data['items'] ??
        data['libraryItems'] ??
        data['results'] ??
        const []) as List;
    final list = items
        .whereType<Map>()
        .map((b) => _brainBookToAbs(Map<String, dynamic>.from(b)))
        .toList();
    if (list.isNotEmpty) return list;
    // Fallback: some ABS versions nest under 'data'
    if (data['data'] is List) {
      return (data['data'] as List)
          .whereType<Map>()
          .map((b) => _brainBookToAbs(Map<String, dynamic>.from(b)))
          .toList();
    }
    return list;
  }

  /// Fallback for Continue Listening: if items-in-progress empty, filter library items by progress locally
  Future<List<Map<String, dynamic>>>
      fetchContinueListeningWithFallback() async {
    final primary = await fetchContinueListening();
    if (primary.isNotEmpty) return primary;
    if (isBrainMode) return primary; // мозг уже отдаёт recent как фолбэк
    // Fallback: fetch library books and filter by not finished & started
    try {
      final books = await fetchBooks();
      final filtered = <Map<String, dynamic>>[];
      for (final b in books) {
        final mp =
            extractMediaProgress(b, totalDuration: extractTotalDuration(b));
        double prog = mp?.progress ??
            (b['userMediaProgress']?['progress'] as num?)?.toDouble() ??
            0;
        bool isFin = mp?.isFinished ??
            (b['userMediaProgress']?['isFinished'] as bool? ?? prog >= 0.99);
        if (prog > 0 && !isFin) filtered.add(b);
      }
      // Sort by lastUpdate desc
      filtered.sort((a, b) {
        final la =
            (a['userMediaProgress']?['lastUpdate'] as num?)?.toInt() ?? 0;
        final lb =
            (b['userMediaProgress']?['lastUpdate'] as num?)?.toInt() ?? 0;
        return lb.compareTo(la);
      });
      return filtered.take(20).toList();
    } catch (_) {
      return primary;
    }
  }

  Future<Map<String, dynamic>?> fetchProgressRaw(String itemId) async {
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return null;
      try {
        final res = await c
            .audiobookProgress(itemId)
            .timeout(const Duration(seconds: 10));
        final p = res['progress'];
        if (p is Map) {
          return _brainProgressToAbs(Map<String, dynamic>.from(p));
        }
      } catch (_) {}
      return null;
    }
    if (!_hasLocalConfig) return null;
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final url = Uri.parse('$base/api/me/progress/$itemId');
    final resp = await http
        .get(url, headers: authHeaders)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return null;
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  Future<double> fetchProgress(String itemId) async {
    final data = await fetchProgressRaw(itemId);
    if (data == null) return 0;
    // lissen MediaProgressResponse: currentTime / progress
    if (data.containsKey('currentTime'))
      return (data['currentTime'] as num?)?.toDouble() ?? 0;
    if (data.containsKey('progress')) {
      final p = (data['progress'] as num).toDouble();
      // if progress is 0-1, need duration to convert; return normalized 0-1 for now, caller can handle
      if (p <= 1.0) return p; // normalized — caller should multiply by duration
      return p;
    }
    return 0;
  }

  /// Typed progress fetch — returns MediaProgress with isFinished (Lissen logic)
  Future<MediaProgress?> fetchMediaProgress(String itemId,
      {double totalDuration = 0}) async {
    final raw = await fetchProgressRaw(itemId);
    if (raw == null) return null;
    // raw may be {currentTime, progress, isFinished, duration, lastUpdate}
    return MediaProgress.fromJson(raw, totalDuration: totalDuration);
  }

  /// Sync progress — lissen uses POST api/session/{itemId}/sync with {currentTime, timeListened}
  /// ABS also accepts PATCH api/me/progress/{itemId} via library sync. Try both.
  /// Also sends isFinished like ABS does (progress>=0.99)
  Future<void> syncProgress(String itemId, double currentTime, double duration,
      {double timeListened = 15}) async {
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return;
      try {
        final isFinished =
            MediaProgress.computeIsFinished(currentTime, duration);
        await c
            .audiobookSaveProgress(
              itemId,
              currentSec: currentTime,
              durationSec: duration,
              isFinished: isFinished,
            )
            .timeout(const Duration(seconds: 6));
      } catch (_) {}
      return;
    }
    if (!_hasLocalConfig) return;
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final isFinished = MediaProgress.computeIsFinished(currentTime, duration);
    // Try session sync first (lissen path)
    try {
      final url = Uri.parse('$base/api/session/$itemId/sync');
      final resp = await http
          .post(url,
              headers: {...authHeaders, 'Content-Type': 'application/json'},
              body: jsonEncode({
                'currentTime': currentTime,
                'timeListened': timeListened,
                'duration': duration
              }))
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode < 400) return;
    } catch (_) {}
    // Fallback: PATCH /api/me/progress/{itemId} — include isFinished for ABS filtering
    try {
      final url = Uri.parse('$base/api/me/progress/$itemId');
      await http
          .patch(url,
              headers: {...authHeaders, 'Content-Type': 'application/json'},
              body: jsonEncode({
                'currentTime': currentTime,
                'duration': duration,
                'progress': duration > 0 ? currentTime / duration : 0,
                'isFinished': isFinished,
                'lastUpdate': DateTime.now().millisecondsSinceEpoch,
              }))
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
    // Also try POST for newer ABS
    try {
      final url = Uri.parse('$base/api/me/progress/$itemId');
      await http
          .post(url,
              headers: {...authHeaders, 'Content-Type': 'application/json'},
              body: jsonEncode({
                'currentTime': currentTime,
                'duration': duration,
                'progress': duration > 0 ? currentTime / duration : 0,
                'isFinished': isFinished,
              }))
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> startPlaybackSession(String itemId,
      {double currentTime = 0}) async {
    if (!isConfigured) return null;
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final url = Uri.parse('$base/api/items/$itemId/play');
    try {
      final resp = await http
          .post(url,
              headers: {...authHeaders, 'Content-Type': 'application/json'},
              body: jsonEncode({
                'deviceInfo': {
                  'clientName': 'KumaFlow',
                  'deviceId': 'kumaflow',
                  'deviceName': 'KumaFlow'
                },
                'supportedMimeTypes': [
                  'audio/mpeg',
                  'audio/mp4',
                  'audio/ogg',
                  'audio/flac'
                ],
                'mediaPlayer': 'KumaFlow',
                'forceTranscode': false,
                'forceDirectPlay': false,
              }))
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200)
        return jsonDecode(resp.body) as Map<String, dynamic>;
    } catch (_) {}
    return null;
  }

  Future<List<Map<String, dynamic>>> searchBooks(String query,
      {String libraryId = ''}) async {
    if (query.trim().isEmpty) return [];
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return [];
      var books = <Map<String, dynamic>>[];
      try {
        final res = await c
            .audiobooksBooks(libraryId: libraryId, q: query.trim(), limit: 20)
            .timeout(const Duration(seconds: 12));
        final items = res['items'];
        if (items is List) {
          books = items
              .whereType<Map>()
              .map((b) => _brainBookToAbs(Map<String, dynamic>.from(b)))
              .toList();
        }
      } catch (e) {
        debugPrint('[ABS] search "$query" api failed: $e');
      }
      if (books.isEmpty) {
        // Fallback: серверный поиск ABS иногда не находит по q (или его
        // эндпоинт недоступен) — фильтруем локально по уже загруженному
        // списку книг (он же используется на странице «Книги»).
        try {
          final all = await fetchBooks(limit: 500);
          final n = query.toLowerCase().trim();
          books = all
              .where((b) {
                final md = b['media'] is Map ? b['media']['metadata'] : null;
                final title = '${md?['title'] ?? ''}'.toLowerCase();
                final author =
                    '${md?['authorName'] ?? md?['author'] ?? ''}'.toLowerCase();
                final series = '${md?['seriesName'] ?? ''}'.toLowerCase();
                return title.contains(n) ||
                    author.contains(n) ||
                    series.contains(n);
              })
              .take(20)
              .toList();
        } catch (e) {
          debugPrint('[ABS] search "$query" local fallback failed: $e');
        }
      }
      debugPrint('[ABS] search "$query" -> ${books.length} books');
      return books;
    }
    if (!_hasLocalConfig) return [];
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    String lid = libraryId;
    if (lid.isEmpty) {
      final libs = await fetchLibraries();
      if (libs.isNotEmpty) lid = libs.first['id'] as String? ?? '';
    }
    if (lid.isEmpty) return [];
    final url = Uri.parse(
        '$base/api/libraries/$lid/search?q=${Uri.encodeComponent(query)}&limit=20');
    final resp = await http
        .get(url, headers: authHeaders)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return [];
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final books =
        (data['book'] ?? data['results'] ?? data['items'] ?? []) as List;
    return books.cast<Map<String, dynamic>>();
  }

  String getStreamUrl(String itemId, {String? fileId}) {
    if (itemId.isEmpty) return '';
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return '';
      return c.audiobookStreamUrl(itemId, fileId: fileId);
    }
    if (!_hasLocalConfig) return '';
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    final token = getToken();
    // Direct stream with token query — just_audio can fetch without header
    if (fileId != null && fileId.isNotEmpty) {
      return '$base/api/items/$itemId/file/$fileId?token=$token';
    }
    return '$base/api/items/$itemId/play?token=$token';
  }

  Future<List<Map<String, dynamic>>> fetchLibraries() async {
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return [];
      final res =
          await c.audiobooksLibraries().timeout(const Duration(seconds: 10));
      final libs = res['libraries'];
      if (libs is List) {
        return libs
            .whereType<Map>()
            .map((l) => <String, dynamic>{
                  'id': l['id']?.toString() ?? '',
                  'name': l['name']?.toString() ?? 'Библиотека',
                  'mediaType': l['media_type']?.toString() ?? '',
                })
            .where((l) => (l['id'] as String).isNotEmpty)
            .toList();
      }
      return [];
    }
    if (!_hasLocalConfig) return [];
    final url =
        Uri.parse('${getUrl().replaceAll(RegExp(r'/+$'), '')}/api/libraries');
    final resp = await http.get(url, headers: {
      'Authorization': 'Bearer ${getToken()}'
    }).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) throw Exception('ABS ${resp.statusCode}');
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['libraries'] as List?)?.cast<Map<String, dynamic>>() ?? [];
  }

  Future<List<Map<String, dynamic>>> fetchBooks(
      {String libraryId = '', int limit = 200}) async {
    if (isBrainMode) {
      final c = _brainClient;
      if (c == null) return [];
      final out = <Map<String, dynamic>>[];
      var page = 0;
      final cap = limit <= 0 ? 100 : limit;
      try {
        while (out.length < cap && page < 10) {
          final chunk = (cap - out.length).clamp(1, 100);
          final res = await c
              .audiobooksBooks(libraryId: libraryId, page: page, limit: chunk)
              .timeout(const Duration(seconds: 15));
          final items = res['items'];
          if (items is! List || items.isEmpty) break;
          for (final b in items.whereType<Map>()) {
            out.add(_brainBookToAbs(Map<String, dynamic>.from(b)));
          }
          if (res['has_more'] != true) break;
          page++;
        }
      } catch (_) {}
      return out;
    }
    if (!_hasLocalConfig) return [];
    final base = getUrl().replaceAll(RegExp(r'/+$'), '');
    // If no libraryId, fetch from all libraries (merge) — previous impl hit /api/libraries which returns libs, not books
    if (libraryId.isEmpty) {
      try {
        final libs = await fetchLibraries();
        final all = <Map<String, dynamic>>[];
        for (final lib in libs) {
          final id = lib['id'] as String? ?? '';
          if (id.isEmpty) continue;
          final chunk = await fetchBooks(libraryId: id, limit: limit);
          all.addAll(chunk);
          if (all.length >= limit) break;
        }
        return all.take(limit).toList();
      } catch (_) {
        return [];
      }
    }
    final path = '/api/libraries/$libraryId/items';
    // expanded=1 ensures userMediaProgress is included (ABS needs it for progress/isFinished)
    final url =
        Uri.parse('$base$path?limit=$limit&expanded=1&include=progress,media');
    final resp = await http.get(url, headers: {
      'Authorization': 'Bearer ${getToken()}'
    }).timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) return [];
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final items = (data['results'] ??
        data['items'] ??
        data['libraries'] ??
        data['books'] ??
        []) as List;
    return items.cast<Map<String, dynamic>>();
  }
}
