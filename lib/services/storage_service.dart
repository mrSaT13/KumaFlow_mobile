import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/server_config.dart';

class StorageService {
  static const String _serverConfigKey = 'server_config';
  static const String _serverProfilesKey = 'server_profiles';
  static const String _lastPlayedKey = 'last_played';
  static const String _queueKey = 'queue';
  static const String _queueIndexKey = 'queue_index';
  static const String _shuffleModeKey = 'shuffle_mode';
  static const String _repeatModeKey = 'repeat_mode';
  static const String _gaplessPlaybackKey = 'gapless_playback';
  static const String _crossfadeEnabledKey = 'crossfade_enabled';
  static const String _crossfadeSecondsKey = 'crossfade_seconds';
  static const String _lrcLibFallbackKey = 'lrclib_fallback';
  static const String _preferSyncedLyricsKey = 'prefer_synced_lyrics';
  static const String _volumeKey = 'volume';

  // Пароли серверов больше не лежат в SharedPreferences (обычный JSON,
  // доступный из бэкапа/adb). Ключ — системный Keystore/Keychain.
  // Если secure storage на платформе недоступен (например Linux без
  // libsecret), _secureWrite вернёт false, и вызывающий код оставит
  // пароль в старом JSON — приложение продолжит работать как раньше.
  static const FlutterSecureStorage _secure = FlutterSecureStorage();
  static const String _securePrefix = 'kf_server_';

  String _secretKey(ServerConfig c) {
    // Хвостовые слэши не должны менять ключ: профиль, сохранённый как
    // «https://host/», и активный «https://host» раньше жили под разными
    // ключами — пароль «терялся» при переключении профиля.
    var url = c.serverUrl.trim().toLowerCase();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    final norm = '$url|${c.username.trim()}';
    final hash = sha256.convert(utf8.encode(norm)).toString();
    return '$_securePrefix${hash.substring(0, 32)}';
  }

  /// Старый вариант ключа (без нормализации слэша) — читаем как fallback,
  /// чтобы не потерять уже сохранённые секреты после обновления.
  String _legacySecretKey(ServerConfig c) {
    final norm = '${c.serverUrl.trim().toLowerCase()}|${c.username.trim()}';
    final hash = sha256.convert(utf8.encode(norm)).toString();
    return '$_securePrefix${hash.substring(0, 32)}';
  }

  // false после любой ошибки secure storage. Нужен, чтобы временный сбой
  // чтения не приводил к удалению уже сохранённого секрета.
  static bool _secureHealthy = true;

  Future<bool> _secureWrite(String key, String? value) async {
    try {
      if (value == null || value.isEmpty) {
        // Пустое значение — «нечего писать», а НЕ «удалить секрет».
        // Раньше _sanitizedJson вызывался после _hydrate, и один неудачный
        // read (Keystore заблокирован/сбой после обновления) удалял
        // сохранённый пароль — потом «Wrong username or password» на ровном
        // месте. Удаление только явное: _forgetSecrets/_clearServerSecrets.
        return true;
      }
      await _secure.write(key: key, value: value);
      _secureHealthy = true;
      return true;
    } catch (_) {
      _secureHealthy = false;
      return false;
    }
  }

  Future<String?> _secureRead(String key) async {
    try {
      final v = await _secure.read(key: key);
      _secureHealthy = true;
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      _secureHealthy = false;
      return null;
    }
  }

  Future<void> _secureDelete(String key) async {
    try {
      await _secure.delete(key: key);
      _secureHealthy = true;
    } catch (_) {
      _secureHealthy = false;
    }
  }

  /// JSON для SharedPreferences: секреты сначала уходят в secure storage.
  /// Если он недоступен — секреты остаются в JSON (совместимость).
  Future<Map<String, dynamic>> _sanitizedJson(ServerConfig config) async {
    final key = _secretKey(config);
    final pwOk = await _secureWrite('${key}_pw', config.password);
    final certOk =
        await _secureWrite('${key}_cert', config.clientCertificatePassword);
    final tokenOk = await _secureWrite('${key}_api_token', config.apiToken);
    final apiKeyOk =
        await _secureWrite('${key}_subsonic_key', config.subsonicApiKey);
    final map = config.toJson();
    if (!pwOk && config.password.isNotEmpty) {
      map['password'] = config.password;
    }
    if (!certOk &&
        (config.clientCertificatePassword ?? '').isNotEmpty) {
      map['clientCertificatePassword'] = config.clientCertificatePassword;
    }
    if (!tokenOk && (config.apiToken ?? '').isNotEmpty) {
      map['apiToken'] = config.apiToken;
    }
    if (!apiKeyOk && (config.subsonicApiKey ?? '').isNotEmpty) {
      map['subsonicApiKey'] = config.subsonicApiKey;
    }
    return map;
  }

  /// Из сырого JSON: подтянуть секреты из secure storage, а старую
  /// plaintext-запись мигрировать (если secure storage доступен).
  Future<ServerConfig> _hydrate(Map<String, dynamic> raw) async {
    var cfg = ServerConfig.fromJson(raw);
    final key = _secretKey(cfg);
    final legacyKey = _legacySecretKey(cfg);
    final jsonPw = (raw['password'] as String?) ?? '';
    final jsonCert = (raw['clientCertificatePassword'] as String?) ?? '';
    final jsonToken = (raw['apiToken'] as String?) ?? '';
    final jsonApiKey = (raw['subsonicApiKey'] as String?) ?? '';

    // Читаем под текущим ключом, а если нет — под старым (без нормализации
    // слэша) и переносим. Иначе после обновления пароль «исчезал».
    Future<String?> readSecret(String suffix) async {
      var v = await _secureRead('$key$suffix');
      if (v == null && legacyKey != key) {
        v = await _secureRead('$legacyKey$suffix');
        if (v != null && v.isNotEmpty) {
          final moved = await _secureWrite('$key$suffix', v);
          if (moved) {
            try {
              await _secure.delete(key: '$legacyKey$suffix');
            } catch (_) {}
          }
        }
      }
      return v;
    }

    var pw = await readSecret('_pw');
    var cert = await readSecret('_cert');
    var token = await readSecret('_api_token');
    var apiKey = await readSecret('_subsonic_key');

    if (pw == null && jsonPw.isNotEmpty) {
      if (await _secureWrite('${key}_pw', jsonPw)) pw = jsonPw;
    }
    if (cert == null && jsonCert.isNotEmpty) {
      if (await _secureWrite('${key}_cert', jsonCert)) cert = jsonCert;
    }
    if (token == null && jsonToken.isNotEmpty) {
      if (await _secureWrite('${key}_api_token', jsonToken)) token = jsonToken;
    }
    if (apiKey == null && jsonApiKey.isNotEmpty) {
      if (await _secureWrite('${key}_subsonic_key', jsonApiKey)) {
        apiKey = jsonApiKey;
      }
    }

    if (pw != null && pw.isNotEmpty) {
      cfg = cfg.copyWith(password: pw);
    }
    if (cert != null && cert.isNotEmpty) {
      cfg = cfg.copyWith(clientCertificatePassword: cert);
    }
    if (token != null && token.isNotEmpty) {
      cfg = cfg.copyWith(apiToken: token);
    }
    if (apiKey != null && apiKey.isNotEmpty) {
      cfg = cfg.copyWith(subsonicApiKey: apiKey);
    }
    return cfg;
  }

  Future<void> _persistProfiles(List<ServerConfig> profiles) async {
    final prefs = await _prefs;
    final encoded = <Map<String, dynamic>>[];
    for (final p in profiles) {
      encoded.add(await _sanitizedJson(p));
    }
    await prefs.setString(_serverProfilesKey, jsonEncode(encoded));
  }

  Future<void> _forgetSecrets(ServerConfig c) async {
    final key = _secretKey(c);
    final legacyKey = _legacySecretKey(c);
    for (final suf in const ['_pw', '_cert', '_api_token', '_subsonic_key']) {
      await _secureDelete('$key$suf');
      if (legacyKey != key) await _secureDelete('$legacyKey$suf');
    }
  }

  Future<void> _clearServerSecrets() async {
    try {
      final all = await _secure.readAll();
      for (final k in all.keys) {
        if (k.startsWith(_securePrefix)) {
          await _secure.delete(key: k);
        }
      }
    } catch (_) {
      // secure storage недоступен — чистить нечего
    }
  }

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  Future<void> saveServerConfig(ServerConfig config) async {
    final prefs = await _prefs;
    final map = await _sanitizedJson(config);
    await prefs.setString(_serverConfigKey, json.encode(map));
  }

  Future<ServerConfig?> getServerConfig() async {
    final prefs = await _prefs;
    final configJson = prefs.getString(_serverConfigKey);
    if (configJson == null) return null;
    final raw = json.decode(configJson) as Map<String, dynamic>;
    final cfg = await _hydrate(raw);
    // Затираем старый plaintext-пароль в JSON (если миграция удалась).
    // Если secure storage недоступен, _sanitizedJson вернёт его обратно.
    final clean = await _sanitizedJson(cfg);
    await prefs.setString(_serverConfigKey, json.encode(clean));
    return cfg;
  }

  /// Дотянуть секреты (пароль/API-ключ) профиля из secure storage.
  /// Нужно при переключении профиля: если в объекте пароль пуст
  /// (сбой чтения/старый формат JSON), читаем ещё раз под текущим и
  /// старым ключом, прежде чем писать пустоту в активный конфиг.
  Future<ServerConfig> rehydrateSecrets(ServerConfig profile) async {
    if (profile.password.isNotEmpty ||
        (profile.subsonicApiKey ?? '').trim().isNotEmpty) {
      return profile;
    }
    try {
      return await _hydrate(profile.toJson());
    } catch (_) {
      return profile;
    }
  }

  Future<void> clearServerConfig() async {
    final prefs = await _prefs;
    // НЕ удаляем секреты из secure storage: они общие для активного конфига
    // и сохранённого профиля (один ключ URL|username). Раньше «сменить
    // сервер» (switchToServer) чистил их — и после выбора сохранённого
    // профиля пароль «терялся» → Wrong username or password. Секреты
    // удаляются только явно: deleteProfile (если это не активный) / clearAll.
    await prefs.remove(_serverConfigKey);
  }

  Future<List<ServerConfig>> getSavedProfiles() async {
    final prefs = await _prefs;
    final json = prefs.getString(_serverProfilesKey);
    if (json == null) return [];
    final list = jsonDecode(json) as List<dynamic>;
    final profiles = <ServerConfig>[];
    for (final e in list) {
      profiles.add(await _hydrate(e as Map<String, dynamic>));
    }
    // Переписываем профили уже без plaintext-паролей.
    await _persistProfiles(profiles);
    return profiles;
  }

  Future<void> saveProfile(ServerConfig config) async {
    final profiles = await getSavedProfiles();
    final idx = profiles.indexWhere(
      (p) => p.serverUrl == config.serverUrl && p.username == config.username,
    );
    if (idx >= 0) {
      profiles[idx] = config;
    } else {
      profiles.add(config);
    }
    await _persistProfiles(profiles);
  }

  Future<void> deleteProfile(ServerConfig config) async {
    final profiles = await getSavedProfiles();
    profiles.removeWhere(
      (p) => p.serverUrl == config.serverUrl && p.username == config.username,
    );
    await _persistProfiles(profiles);
    // Не трогаем секреты, если этот же URL|username сейчас активен —
    // иначе удаление копии профиля обнулит пароль активного сервера.
    try {
      final active = await getServerConfig();
      final sameActive = active != null &&
          active.serverUrl == config.serverUrl &&
          active.username == config.username;
      if (!sameActive) await _forgetSecrets(config);
    } catch (_) {
      // оставляем секреты как есть
    }
  }

  Future<void> saveLastPlayed(String songId) async {
    final prefs = await _prefs;
    await prefs.setString(_lastPlayedKey, songId);
  }

  Future<String?> getLastPlayed() async {
    final prefs = await _prefs;
    return prefs.getString(_lastPlayedKey);
  }

  Future<void> saveQueue(List<Map<String, dynamic>> queue) async {
    final prefs = await _prefs;
    await prefs.setString(_queueKey, json.encode(queue));
  }

  Future<List<Map<String, dynamic>>> getQueue() async {
    final prefs = await _prefs;
    final queueJson = prefs.getString(_queueKey);
    if (queueJson != null) {
      final list = json.decode(queueJson) as List;
      return list.cast<Map<String, dynamic>>();
    }
    return [];
  }

  Future<void> saveQueueIndex(int index) async {
    final prefs = await _prefs;
    await prefs.setInt(_queueIndexKey, index);
  }

  Future<int> getQueueIndex() async {
    final prefs = await _prefs;
    return prefs.getInt(_queueIndexKey) ?? 0;
  }

  Future<void> saveShuffleMode(bool enabled) async {
    final prefs = await _prefs;
    await prefs.setBool(_shuffleModeKey, enabled);
  }

  Future<bool> getShuffleMode() async {
    final prefs = await _prefs;
    return prefs.getBool(_shuffleModeKey) ?? false;
  }

  Future<void> saveRepeatMode(int mode) async {
    final prefs = await _prefs;
    await prefs.setInt(_repeatModeKey, mode);
  }

  Future<int> getRepeatMode() async {
    final prefs = await _prefs;
    return prefs.getInt(_repeatModeKey) ?? 0;
  }

  Future<void> saveGaplessPlayback(bool enabled) async {
    final prefs = await _prefs;
    await prefs.setBool(_gaplessPlaybackKey, enabled);
  }

  Future<bool> getGaplessPlayback() async {
    final prefs = await _prefs;
    return prefs.getBool(_gaplessPlaybackKey) ?? true;
  }

  Future<void> saveCrossfadeEnabled(bool enabled) async {
    final prefs = await _prefs;
    await prefs.setBool(_crossfadeEnabledKey, enabled);
  }

  Future<bool> getCrossfadeEnabled() async {
    final prefs = await _prefs;
    return prefs.getBool(_crossfadeEnabledKey) ?? true;
  }

  Future<void> saveCrossfadeSeconds(int seconds) async {
    final prefs = await _prefs;
    await prefs.setInt(_crossfadeSecondsKey, seconds);
  }

  Future<int> getCrossfadeSeconds() async {
    final prefs = await _prefs;
    return prefs.getInt(_crossfadeSecondsKey) ?? 5;
  }

  Future<void> saveLrcLibFallback(bool enabled) async {
    final prefs = await _prefs;
    await prefs.setBool(_lrcLibFallbackKey, enabled);
  }

  Future<bool> getLrcLibFallback() async {
    final prefs = await _prefs;
    return prefs.getBool(_lrcLibFallbackKey) ?? true;
  }

  Future<void> savePreferSyncedLyrics(bool enabled) async {
    final prefs = await _prefs;
    await prefs.setBool(_preferSyncedLyricsKey, enabled);
  }

  Future<bool> getPreferSyncedLyrics() async {
    final prefs = await _prefs;
    return prefs.getBool(_preferSyncedLyricsKey) ?? true;
  }

  Future<void> saveVolume(double volume) async {
    final prefs = await _prefs;
    await prefs.setDouble(_volumeKey, volume);
  }

  Future<double> getVolume() async {
    final prefs = await _prefs;
    return prefs.getDouble(_volumeKey) ?? 1.0;
  }

  Future<void> saveDiscordRpcEnabled(bool enabled) async {
    final prefs = await _prefs;
    await prefs.setBool('discord_rpc_enabled', enabled);
  }

  Future<bool> getDiscordRpcEnabled() async {
    final prefs = await _prefs;
    return prefs.getBool('discord_rpc_enabled') ?? true; 
  }

  Future<void> saveDiscordRpcStateStyle(String style) async {
    final prefs = await _prefs;
    await prefs.setString('discord_rpc_state_style', style);
  }

  Future<String> getDiscordRpcStateStyle() async {
    final prefs = await _prefs;
    return prefs.getString('discord_rpc_state_style') ?? 'artist';
  }

  Future<void> clearAll() async {
    final prefs = await _prefs;
    await _clearServerSecrets();
    await prefs.clear();
  }

  // ── Dislike tracking ──

  static const String _dislikedSongsKey = 'disliked_songs';
  static const String _usernameKey = 'display_username';

  Future<void> saveUsername(String username) async {
    final prefs = await _prefs;
    await prefs.setString(_usernameKey, username);
  }

  Future<String?> getUsername() async {
    final prefs = await _prefs;
    return prefs.getString(_usernameKey);
  }

  Future<void> saveDislike(String songId, bool disliked) async {
    final prefs = await _prefs;
    final list = prefs.getStringList(_dislikedSongsKey) ?? [];
    if (disliked) {
      if (!list.contains(songId)) list.add(songId);
    } else {
      list.remove(songId);
    }
    await prefs.setStringList(_dislikedSongsKey, list);
  }

  Future<bool> isDisliked(String songId) async {
    final prefs = await _prefs;
    final disliked = prefs.getStringList(_dislikedSongsKey) ?? [];
    return disliked.contains(songId);
  }

  Future<List<String>> getDislikedSongIds() async {
    final prefs = await _prefs;
    return prefs.getStringList(_dislikedSongsKey) ?? [];
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Player Design Style
  // ──────────────────────────────────────────────────────────────────────────

  static const String _useYandexPlayerStyleKey = 'use_yandex_player_style';
  static const String _playerStyleKey = 'player_style';

  Future<bool> getUseYandexPlayerStyle() async {
    final prefs = await _prefs;
    return prefs.getBool(_useYandexPlayerStyleKey) ?? false;
  }

  Future<void> setUseYandexPlayerStyle(bool value) async {
    final prefs = await _prefs;
    await prefs.setBool(_useYandexPlayerStyleKey, value);
    if (value) await prefs.setString(_playerStyleKey, 'yandex');
  }

  Future<String> getPlayerStyle() async {
    final prefs = await _prefs;
    return prefs.getString(_playerStyleKey) ?? 'default';
  }

  Future<void> setPlayerStyle(String style) async {
    final prefs = await _prefs;
    await prefs.setString(_playerStyleKey, style);
    await prefs.setBool(_useYandexPlayerStyleKey, style == 'yandex');
  }
}
