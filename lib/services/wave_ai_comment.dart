import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'kumaflow_brain/kumaflow_brain_client.dart';

/// Короткий AI-комментарий для hero «Моей волны» (как строка «AI …» у Яндекса).
///
/// Кеш на диске (SharedPreferences) + в памяти: один и тот же трек/контекст
/// не дёргает LLM повторно. TTL 7 дней, не больше 200 записей. Если ИИ
/// выключен/не ответил — детерминированный локальный текст (без сети).
class WaveAiCommentService {
  WaveAiCommentService._();
  static final WaveAiCommentService instance = WaveAiCommentService._();

  static const String _prefsKey = 'wave_ai_comments_v1';
  static const Duration _ttl = Duration(days: 7);
  static const int _cap = 200;
  static final Map<String, String> _mem = {};

  String _cleanComment(String raw) {
    var t = raw
        .trim()
        .replaceAll(RegExp(r'^["\x27«]+|["\x27»]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .split('\n')
        .first
        .trim();
    if (t.length > 120) t = '${t.substring(0, 117).trim()}…';
    return t;
  }

  /// Генеративные шаблоны на случай, когда нет ни LLM мозга, ни локального AI.
  /// Подставляем трек/исполнителя/жанр, выбираем вариант по хешу — подпись
  /// не пустая и не одинаковая для всех треков.
  String _templateComment({
    required bool isRu,
    required String title,
    required String artist,
    String? genre,
    String? mood,
  }) {
    final g = (genre ?? '').trim();
    final m = (mood ?? '').trim();
    final a = artist.trim().isEmpty ? (isRu ? 'артист' : 'artist') : artist.trim();
    final t = title.trim().isEmpty ? (isRu ? 'этот трек' : 'this track') : title.trim();
    final seeds = <String>[
      if (isRu) ...[
        '«$t» хорошо заходит в эту волну',
        '$a — ровно под настроение',
        if (g.isNotEmpty) '$g для нужного момента',
        if (m.isNotEmpty) 'Здесь $m звучит правильно',
        'Поймали волну: $a — «$t»',
        'Держим ритм вместе с $a',
        'Трек для фона: «$t»',
        'Волна собрала это специально для тебя',
      ] else ...[
        '"$t" fits this wave',
        '$a — right for the mood',
        if (g.isNotEmpty) '$g for the moment',
        if (m.isNotEmpty) '$m sounds right here',
        'Caught the wave: $a — "$t"',
        'Keeping the rhythm with $a',
        'Background pick: "$t"',
        'This wave was made for you',
      ],
    ];
    if (seeds.isEmpty) return isRu ? 'Подобрано под твой вкус' : 'Picked for you';
    final i = (t + a + g + m).hashCode.abs() % seeds.length;
    var out = seeds[i];
    if (out.length > 90) out = '${out.substring(0, 87).trim()}…';
    return out;
  }

  Future<String> getComment({
    required String trackId,
    required String title,
    required String artist,
    String? genre,
    String? mood,
    String locale = 'ru',
    KumaFlowBrainClient? brain,
  }) async {
    final isRu = locale.toLowerCase().startsWith('ru');
    final idPart = trackId.trim().isNotEmpty
        ? trackId.trim()
        : '${artist.trim()}|${title.trim()}';
    final key = '$idPart|$locale|${genre ?? ''}|${mood ?? ''}'.toLowerCase();
    if (_mem.containsKey(key)) return _mem[key]!;

    final now = DateTime.now().millisecondsSinceEpoch;
    Map<String, dynamic> cache = {};
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final j = json.decode(raw);
        if (j is Map) cache = Map<String, dynamic>.from(j);
      }
      final entry = cache[key];
      if (entry is Map) {
        final ts = entry['ts'];
        final text = (entry['text'] ?? '').toString();
        if (ts is num &&
            text.isNotEmpty &&
            now - ts.toInt() < _ttl.inMilliseconds) {
          _mem[key] = text;
          return text;
        }
      }
    } catch (_) {}

    final prompt = isRu
        ? 'Ты музыкальный критик в приложении. Напиши один короткий '
            'дружелюбный комментарий (до 90 символов, без кавычек и эмодзи) '
            'о треке «$title» исполнителя $artist'
            '${(genre ?? '').isNotEmpty ? ', жанр $genre' : ''}'
            '${(mood ?? '').isNotEmpty ? ', настроение $mood' : ''}. '
            'Стиль: тёплый, наблюдательный, как подпись «AI» в музыкальном '
            'приложении. Только текст комментария, одной строкой.'
        : 'You are a music critic in a player app. Write one short friendly '
            'comment (max 90 chars, no quotes/emoji) about "$title" by '
            '$artist${(genre ?? '').isNotEmpty ? ', genre $genre' : ''}'
            '${(mood ?? '').isNotEmpty ? ', mood $mood' : ''}. '
            'Warm and observant, like an AI caption in a music app. '
            'Only the comment text, one line.';

    var text = '';
    // 1) LLM KumaFlow Brain (если подключён): один запрос, дальше кэш.
    if (brain != null) {
      try {
        final res = await brain
            .chatText(prompt, maxTokens: 120, temperature: 0.8)
            .timeout(const Duration(seconds: 12));
        text = _cleanComment(res ?? '');
      } catch (_) {}
    }
    // 2) Локальный AI (свои ключи/Ollama) — только если мозг не ответил.
    if (text.isEmpty) {
      try {
        final ai = AiService();
        if (ai.isConfigured) {
          final res = await ai
              .generateText(prompt,
                  maxTokens: 70,
                  temperature: 0.8,
                  timeout: const Duration(seconds: 12))
              .timeout(const Duration(seconds: 14));
          text = _cleanComment(res);
        }
      } catch (_) {
        text = '';
      }
    }

    if (text.isEmpty) {
      text = _templateComment(
        isRu: isRu,
        title: title,
        artist: artist,
        genre: genre,
        mood: mood,
      );
    }

    _mem[key] = text;
    if (_mem.length > _cap) _mem.remove(_mem.keys.first);
    try {
      cache[key] = {'ts': now, 'text': text};
      if (cache.length > _cap) {
        final keys = cache.keys.toList()
          ..sort((a, b) {
            final ta = (cache[a] is Map ? cache[a]['ts'] : 0) as num? ?? 0;
            final tb = (cache[b] is Map ? cache[b]['ts'] : 0) as num? ?? 0;
            return ta.compareTo(tb);
          });
        for (final k in keys.take(cache.length - _cap)) {
          cache.remove(k);
        }
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, json.encode(cache));
    } catch (_) {}
    return text;
  }
}
