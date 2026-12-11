import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'kumaflow_brain/kumaflow_brain_bridge.dart';
import 'kumaflow_brain/kumaflow_brain_settings.dart';
import 'notification_router.dart';

/// FCM на Android: получает токен, регистрирует его в мозге и
/// маршрутизирует тапы на нативные экраны.
///
/// ВАЖНО: Firebase инициализируется только на Android и только если в проект
/// положен `android/app/google-services.json`. На iOS/desktop сервис тихо
/// выключается — сборка не ломается.
class PushService {
  static final PushService instance = PushService._();
  PushService._();

  KumaFlowBrainSettings? _settings;
  KumaFlowBrainBridge? _bridge;
  String? _token;
  String? _lastRegistered;
  bool _started = false;
  bool _initializing = false;

  Future<void> attach(
    KumaFlowBrainSettings settings,
    KumaFlowBrainBridge bridge,
  ) async {
    if (_started) return;
    _started = true;
    _settings = settings;
    _bridge = bridge;
    settings.addListener(_onBrainSettingsChanged);
    unawaited(_initFirebase());
  }

  void _onBrainSettingsChanged() {
    unawaited(_registerIfPossible());
  }

  Future<void> _initFirebase() async {
    if (!Platform.isAndroid || _initializing) return;
    _initializing = true;
    try {
      await Firebase.initializeApp();
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      await messaging.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );
      _token = await messaging.getToken();
      messaging.onTokenRefresh.listen((token) {
        _token = token;
        _lastRegistered = null;
        unawaited(_registerIfPossible());
      });
      FirebaseMessaging.onMessage.listen(_onForegroundMessage);
      FirebaseMessaging.onMessageOpenedApp.listen(_onNotificationTap);
      final initial = await messaging.getInitialMessage();
      if (initial != null) _onNotificationTap(initial);
      await _registerIfPossible();
    } catch (e) {
      debugPrint('[Push] Firebase init skipped: $e');
    } finally {
      _initializing = false;
    }
  }

  Future<void> _registerIfPossible() async {
    final token = _token;
    final client = _bridge?.client;
    final uid = _settings?.userId ?? '';
    if (token == null || token.isEmpty || client == null || uid.isEmpty) {
      return;
    }
    final key = '${_settings?.normalizedBaseUrl}|$uid|$token';
    if (key == _lastRegistered) return;
    try {
      await client.registerPushToken(
        token: token,
        platform: 'android',
        device: Platform.operatingSystem,
        userId: uid,
      );
      _lastRegistered = key;
      debugPrint('[Push] token registered for $uid');
    } catch (e) {
      debugPrint('[Push] register failed: $e');
    }
  }

  void _onForegroundMessage(RemoteMessage message) {
    final data = message.data.map((k, v) => MapEntry(k, '$v'));
    final notification = message.notification;
    final title = notification?.title ?? data['title'] ?? 'KumaFlow';
    final body = notification?.body ?? data['body'] ?? '';
    NotificationRouter.showPush(
      title: title,
      body: body,
      data: data,
    );
  }

  void _onNotificationTap(RemoteMessage message) {
    final data = message.data.map((k, v) => MapEntry(k, '$v'));
    if (data.isEmpty) return;
    NotificationRouter.handlePayload(jsonEncode(data));
  }
}
