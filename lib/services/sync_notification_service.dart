import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

import '../providers/library_provider.dart';
import 'background_keep_alive.dart';
import 'kumaflow_brain/kumaflow_brain_bridge.dart';
import 'offline_service.dart';

/// Android progress notifications for library sync and track downloads.
///
/// Shows determinate-progess ongoing notifications while work runs and a
/// final summary when it finishes. Desktop platforms are skipped (the app
/// already shows in-app banners there). Updates are throttled so the
/// notification tray is not spammed.
class SyncNotificationService {
  static final SyncNotificationService instance = SyncNotificationService._();
  SyncNotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _ready = false;
  bool _permChecked = false;
  bool _permGranted = false;

  static const String _syncChannelId = 'kumaflow_sync';
  static const String _downloadChannelId = 'kumaflow_download';
  static const String _brainChannelId = 'kumaflow_brain_sync';
  static const int _syncNotifId = 1001;
  static const int _downloadNotifId = 1002;
  static const int _singleNotifId = 1003;
  static const int _brainNotifId = 1004;

  DateTime _lastSyncPush = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastSyncPct = -1;
  int _lastSyncDone = -1;
  bool _syncVisible = false;

  DateTime _lastDownloadPush = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastDownloadPct = -1;
  int _lastDownloadDone = -1;
  bool _downloadVisible = false;
  bool _singleVisible = false;
  KumaFlowBrainBridge? _brain;
  VoidCallback? _brainListener;
  bool _brainVisible = false;
  DateTime _lastSinglePush = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastSinglePct = -1;
  int _lastSingleCount = -1;
  String _lastSingleTitle = '';
  VoidCallback? _singleListener;
  bool _attached = false;
  VoidCallback? _syncListener;
  VoidCallback? _downloadListener;
  LibraryProvider? _attachedLib;
  OfflineService? _attachedOffline;

  /// Акцент для иконки уведомления (монохромный drawable красится системой).
  static const Color _notifAccent = Color(0xFF7C4DFF);

  Future<void> _init() async {
    if (_ready) return;
    try {
      // Монохромная иконка для статус-бара (Android 8+ режет цветной launcher
      // в серый квадрат — поэтому отдельный drawable ic_stat_sync).
      const android = AndroidInitializationSettings('@drawable/ic_stat_sync');
      const darwin = DarwinInitializationSettings();
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: android,
          iOS: darwin,
          macOS: darwin,
        ),
      );
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _syncChannelId,
          'Синхронизация библиотеки',
          importance: Importance.low,
        ),
      );
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _downloadChannelId,
          'Скачивание музыки',
          importance: Importance.low,
        ),
      );
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _brainChannelId,
          'Синхронизация с мозгом',
          importance: Importance.low,
        ),
      );
      _ready = true;
    } catch (e) {
      debugPrint('[SyncNotif] init failed: $e');
    }
  }

  Future<bool> _ensurePermission() async {
    if (!Platform.isAndroid) return false;
    if (_permChecked) return _permGranted;
    try {
      var status = await Permission.notification.status;
      if (!status.isGranted && !status.isLimited && !status.isPermanentlyDenied) {
        status = await Permission.notification.request();
      }
      _permGranted = status.isGranted || status.isLimited;
    } catch (_) {
      _permGranted = false;
    }
    _permChecked = true;
    return _permGranted;
  }

  /// Subscribes to sync + download progress. Fire-and-forget from main().
  Future<void> attach(
    LibraryProvider lib,
    OfflineService offline, {
    KumaFlowBrainBridge? brain,
  }) async {
    if (!Platform.isAndroid) return;
    if (_attached) return;
    _attached = true;
    _attachedLib = lib;
    _attachedOffline = offline;
    await _init();
    _syncListener = () => _onSync(lib);
    _downloadListener = () => _onDownload(offline);
    lib.addListener(_syncListener!);
    offline.downloadState.addListener(_downloadListener!);
    // Одиночные треки (вне батча): прогресс по каждому чанку.
    _singleListener = () => _onSingle(offline);
    offline.addListener(_singleListener!);
    // Синхронизация с мозгом (ручная, из настроек).
    if (brain != null) {
      _brain = brain;
      _brainListener = () => _onBrain(brain);
      brain.addListener(_brainListener!);
    }
  }

  /// Отписка — чтобы не было дублей при повторном attach.
  void detach() {
    if (_syncListener != null && _attachedLib != null) {
      _attachedLib!.removeListener(_syncListener!);
    }
    if (_downloadListener != null && _attachedOffline != null) {
      try {
        _attachedOffline!.downloadState.removeListener(_downloadListener!);
      } catch (_) {}
    }
    if (_singleListener != null && _attachedOffline != null) {
      try {
        _attachedOffline!.removeListener(_singleListener!);
      } catch (_) {}
      _singleListener = null;
    }
    if (_brainListener != null && _brain != null) {
      try {
        _brain?.removeListener(_brainListener!);
      } catch (_) {}
    }
    _brainListener = null;
    _brain = null;
    _syncListener = null;
    _downloadListener = null;
    _attachedLib = null;
    _attachedOffline = null;
    _attached = false;
  }

  /// Публичная проверка/запрос разрешения на уведомления (Android 13+).
  /// Вызываем на старте, иначе прогресс синка/скачиваний может быть не виден.
  Future<bool> ensurePermission() => _ensurePermission();

  bool _throttleOk(
    DateTime last,
    int pct,
    int lastPct,
    int done,
    int lastDone,
  ) {
    // Раньше троттлинг шел только по процентам: при total=231200 один процент
    // это 2312 песен — уведомление висело на "0 / 231200", хотя в приложении
    // счётчик уже "1214 / 231200". Теперь смотрим на сам счётчик done:
    // любое изменение счётчика + не чаще раза в 500мс = живой прогресс.
    if (done == lastDone && pct == lastPct) return false;
    if (pct >= 100) return true;
    if (DateTime.now().difference(last).inMilliseconds < 500) return false;
    return true;
  }

  Future<void> _showProgress({
    required int id,
    required String channelId,
    required String channelName,
    required String title,
    required String body,
    required int done,
    required int total,
  }) async {
    if (!_ready) return;
    if (!await _ensurePermission()) return;
    AndroidNotificationDetails details({required bool large}) =>
        AndroidNotificationDetails(
          channelId,
          channelName,
          importance: Importance.low,
          priority: Priority.low,
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
          showProgress: true,
          maxProgress: total > 0 ? total : 1,
          progress: done.clamp(0, total > 0 ? total : 1),
          indeterminate: total <= 0,
          enableVibration: false,
          playSound: false,
          icon: 'ic_stat_sync',
          // Монохром в статус-бар, цветной лаунчер — крупной иконкой в шторке.
          largeIcon:
              large ? const DrawableResourceAndroidBitmap('ic_notif_large') : null,
          color: _notifAccent,
        );
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(android: details(large: true)),
      );
    } catch (e) {
      // invalid_large_icon на некоторых прошивках/плотностях не должен
      // гасить само уведомление — повторяем без крупной иконки.
      debugPrint('[SyncNotif] show failed: $e');
      try {
        await _plugin.show(
          id: id,
          title: title,
          body: body,
          notificationDetails: NotificationDetails(android: details(large: false)),
        );
      } catch (e2) {
        debugPrint('[SyncNotif] show (no large icon) failed: $e2');
      }
    }
  }

  Future<void> _showDone({
    required int id,
    required String channelId,
    required String channelName,
    required String title,
    required String body,
  }) async {
    if (!_ready) return;
    if (!await _ensurePermission()) return;
    AndroidNotificationDetails details({required bool large}) =>
        AndroidNotificationDetails(
          channelId,
          channelName,
          importance: Importance.low,
          priority: Priority.low,
          ongoing: false,
          autoCancel: true,
          onlyAlertOnce: true,
          enableVibration: false,
          playSound: false,
          icon: 'ic_stat_sync',
          largeIcon:
              large ? const DrawableResourceAndroidBitmap('ic_notif_large') : null,
          color: _notifAccent,
        );
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(android: details(large: true)),
      );
    } catch (e) {
      debugPrint('[SyncNotif] done failed: $e');
      try {
        await _plugin.show(
          id: id,
          title: title,
          body: body,
          notificationDetails: NotificationDetails(android: details(large: false)),
        );
      } catch (e2) {
        debugPrint('[SyncNotif] done (no large icon) failed: $e2');
      }
    }
  }

  Future<void> _cancel(int id) async {
    try {
      await _plugin.cancel(id: id);
    } catch (_) {}
  }

  final Set<String> _activeTasks = {};

  /// Держим foreground-service, пока есть хоть одна долгая задача.
  void _setTaskActive(String key, bool active) {
    if (active) {
      if (_activeTasks.add(key)) unawaited(BackgroundKeepAlive.acquire());
    } else {
      if (_activeTasks.remove(key)) unawaited(BackgroundKeepAlive.release());
    }
  }

  void _onBrain(KumaFlowBrainBridge bridge) {
    _setTaskActive('brain', bridge.isSyncing);
    if (bridge.isSyncing) {
      if (_brainVisible) return;
      _brainVisible = true;
      unawaited(_showProgress(
        id: _brainNotifId,
        channelId: _brainChannelId,
        channelName: 'Синхронизация с мозгом',
        title: 'Синхронизация с KumaFlow Brain',
        body: 'Обмен вкусом, историей и рейтингами…',
        done: 0,
        total: 0,
      ));
      return;
    }
    if (!_brainVisible) return;
    _brainVisible = false;
    unawaited(_showDone(
      id: _brainNotifId,
      channelId: _brainChannelId,
      channelName: 'Синхронизация с мозгом',
      title: 'KumaFlow Brain синхронизирован',
      body: 'Профиль вкуса обновлён',
    ));
    Future.delayed(const Duration(seconds: 4), () => _cancel(_brainNotifId));
  }

  void _onSync(LibraryProvider lib) {
    _setTaskActive('sync', lib.isSyncing);
    if (!lib.isSyncing) {
      if (!_syncVisible) return;
      _syncVisible = false;
      _lastSyncPct = -1;
      _lastSyncDone = -1;
      final phase = lib.syncPhase;
      if (phase == 'done') {
        final n = lib.syncedSongs;
        _showDone(
          id: _syncNotifId,
          channelId: _syncChannelId,
          channelName: 'Синхронизация библиотеки',
          title: 'Библиотека обновлена',
          body: n > 0 ? 'Синхронизировано треков: $n' : 'Все уже актуально',
        );
      } else {
        _cancel(_syncNotifId);
      }
      return;
    }
    final done = lib.syncedSongs;
    final total = lib.totalSongsEstimate;
    final pct = total > 0 ? ((done * 100) ~/ total).clamp(0, 100) : -1;
    if (!_throttleOk(_lastSyncPush, pct, _lastSyncPct, done, _lastSyncDone)) {
      return;
    }
    _lastSyncPush = DateTime.now();
    _lastSyncPct = pct;
    _lastSyncDone = done;
    _syncVisible = true;
    _showProgress(
      id: _syncNotifId,
      channelId: _syncChannelId,
      channelName: 'Синхронизация библиотеки',
      title: 'Синхронизация библиотеки',
      body: total > 0 ? '$done / $total' : 'Подготовка...',
      done: done,
      total: total,
    );
  }

  void _onDownload(OfflineService offline) {
    final st = offline.downloadState.value;
    _setTaskActive('download', st.isDownloading);
    if (!st.isDownloading) {
      if (!_downloadVisible) return;
      _downloadVisible = false;
      _lastDownloadPct = -1;
      _lastDownloadDone = -1;
      if (st.totalCount > 0) {
        _showDone(
          id: _downloadNotifId,
          channelId: _downloadChannelId,
          channelName: 'Скачивание музыки',
          title: 'Скачивание завершено',
          body: 'Файлов: ${st.currentProgress}',
        );
      } else {
        _cancel(_downloadNotifId);
      }
      return;
    }
    final done = st.currentProgress;
    final total = st.totalCount;
    final pct = total > 0 ? ((done * 100) ~/ total).clamp(0, 100) : -1;
    if (!_throttleOk(
      _lastDownloadPush,
      pct,
      _lastDownloadPct,
      done,
      _lastDownloadDone,
    )) {
      return;
    }
    _lastDownloadPush = DateTime.now();
    _lastDownloadPct = pct;
    _lastDownloadDone = done;
    _downloadVisible = true;
    _showProgress(
      id: _downloadNotifId,
      channelId: _downloadChannelId,
      channelName: 'Скачивание музыки',
      title: 'Скачивание музыки',
      body: total > 0 ? '$done / $total' : 'Подготовка...',
      done: done,
      total: total,
    );
  }

  /// Одиночные треки вне батча (тап «скачать» на треке/альбоме).
  /// Батч идёт — его нотификация главная, одиночную прячем.
  void _onSingle(OfflineService offline) {
    if (offline.downloadState.value.isDownloading) {
      _setTaskActive('single', false);
      if (_singleVisible) {
        _singleVisible = false;
        _lastSinglePct = -1;
        _lastSingleCount = -1;
        _lastSingleTitle = '';
        _cancel(_singleNotifId);
      }
      return;
    }
    String title = '';
    double sum = 0;
    int n = 0;
    try {
      offline.downloadProgress.forEach((id, p) {
        if (p.isComplete || p.isError || p.progress >= 1) return;
        n++;
        sum += p.progress.clamp(0.0, 1.0);
        if (title.isEmpty) title = offline.downloadTitles[id] ?? '';
      });
    } catch (_) {}
    _setTaskActive('single', n > 0);
    if (n == 0) {
      if (!_singleVisible) return;
      _singleVisible = false;
      _lastSinglePct = -1;
      _lastSingleCount = -1;
      _lastSingleTitle = '';
      _cancel(_singleNotifId);
      return;
    }
    final pct = ((sum / n) * 100).round().clamp(0, 100);
    final body = title.isNotEmpty
        ? (n > 1 ? '$title (+${n - 1})' : title)
        : 'Треков: $n';
    final titleChanged = title != _lastSingleTitle;
    if (!titleChanged &&
        !_throttleOk(
          _lastSinglePush,
          pct,
          _lastSinglePct,
          n,
          _lastSingleCount,
        )) {
      return;
    }
    _lastSinglePush = DateTime.now();
    _lastSinglePct = pct;
    _lastSingleCount = n;
    _lastSingleTitle = title;
    _singleVisible = true;
    _showProgress(
      id: _singleNotifId,
      channelId: _downloadChannelId,
      channelName: 'Скачивание музыки',
      title: 'Скачивание трека',
      body: body,
      done: pct,
      total: 100,
    );
  }
}
