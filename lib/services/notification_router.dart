import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../main.dart' show navigatorKey;
import '../screens/arrivals_screen.dart';
import '../screens/remote_control_screen.dart';
import '../screens/wrapped_screen.dart';

/// Единая точка обработки тапов по системным уведомлениям.
///
/// Payload — JSON: `{"route":"wrapped","year":2026}` или короткая строка
/// `year:2026`. Для пульта поддерживается legacy `remote`.
class NotificationRouter {
  static final NotificationRouter instance = NotificationRouter._();
  NotificationRouter._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _ready = false;

  Future<void> _init() async {
    if (_ready) return;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@drawable/ic_stat_sync'),
          iOS: DarwinInitializationSettings(),
          macOS: DarwinInitializationSettings(),
        ),
        onDidReceiveNotificationResponse: (resp) {
          handlePayload(resp.payload);
        },
      );
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          'kumaflow_push',
          'Push-уведомления',
          importance: Importance.high,
        ),
      );
      _ready = true;
    } catch (_) {}
  }

  /// Вызывать один раз после [runApp]: обрабатывает тап, которым приложение
  /// было запущено с закрытого состояния.
  static Future<void> handleAppLaunch() async {
    final router = instance;
    await router._init();
    try {
      final details =
          await router._plugin.getNotificationAppLaunchDetails();
      final payload = details?.notificationResponse?.payload;
      if (payload != null && payload.isNotEmpty) {
        handlePayload(payload);
      }
    } catch (_) {}
  }

  static void handlePayload(String? payload) {
    if (payload == null || payload.isEmpty) return;
    if (payload == 'remote') {
      _openWhenReady(const RemoteControlScreen());
      return;
    }

    int? year;
    String? route;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        route = '${decoded['route'] ?? ''}';
        year = int.tryParse('${decoded['year'] ?? ''}');
      }
    } catch (_) {
      // Не JSON — пробуем короткие формы.
    }

    final lower = payload.toLowerCase();
    if (route == null && lower.startsWith('year:')) {
      route = 'wrapped';
      year = int.tryParse(payload.substring(5));
    }
    if (route == null && lower.contains('/year')) {
      route = 'wrapped';
      final m = RegExp(r'year=(\d{4})').firstMatch(payload);
      year = m == null ? null : int.tryParse(m.group(1)!);
    }

    if (route == 'wrapped' || route == 'year') {
      _openWhenReady(WrappedScreen(year: year));
      return;
    }
    if (route == 'notifications') {
      _openWhenReady(const ArrivalsScreen());
      return;
    }
    if (route == 'playlists') {
      _openWhenReady(const ArrivalsScreen());
    }
  }

  /// Показ foreground-push (FCM не рисует его сам, когда приложение открыто).
  static Future<void> showPush({
    required String title,
    required String body,
    required Map<String, String> data,
  }) async {
    final router = instance;
    await router._init();
    if (!router._ready) return;
    try {
      final payload = jsonEncode(data);
      final id = 3000 + (payload.hashCode.abs() % 1000);
      await router._plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'kumaflow_push',
            'Push-уведомления',
            importance: Importance.high,
            priority: Priority.high,
            autoCancel: true,
            icon: 'ic_stat_sync',
            largeIcon: DrawableResourceAndroidBitmap('ic_notif_large'),
            color: Color(0xFF7C4DFF),
          ),
        ),
        payload: payload,
      );
    } catch (_) {}
  }

  /// Навигатор может быть ещё не готов на холодном старте — ждём контекст.
  static void _openWhenReady(Widget page) {
    var attempts = 0;
    void tryOpen() {
      final ctx = navigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        try {
          Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => page));
          return;
        } catch (_) {}
      }
      if (attempts++ < 40) {
        Timer(const Duration(milliseconds: 250), tryOpen);
      }
    }

    tryOpen();
  }
}
