import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'api_service.dart';

/// Notificações do sistema: toasts imediatos, lembretes agendados e
/// varredura periódica de notificações não lidas vindas do servidor.
class NotificationService {
  static final _plugin = FlutterLocalNotificationsPlugin();

  /// Contador de não lidas para o badge do sino.
  static final unreadCount = ValueNotifier<int>(0);

  /// Chamado quando o usuário toca numa notificação do sistema.
  /// Recebe o payload (`txn:<id>` ou outro) — configurado pelo main.
  static Future<void> Function(String? payload)? onPayload;

  static Timer? _pollTimer;
  static int _lastUnread = -1;
  static bool _initialized = false;
  static bool _tzReady = false;

  static Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    try {
      tz_data.initializeTimeZones();
      _tzReady = true;
    } catch (_) {}

    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const windows = WindowsInitializationSettings(
      appName: 'Finance Control',
      appUserModelId: 'com.example.finance_control',
      guid: '7a8c6e41-0f4d-4b92-9d1a-financectrl01',
    );
    const linux = LinuxInitializationSettings(
      defaultActionName: 'Abrir',
    );
    const settings = InitializationSettings(
      android: android,
      windows: windows,
      linux: linux,
    );

    try {
      await _plugin.initialize(
        settings: settings,
        onDidReceiveNotificationResponse: (res) => onPayload?.call(res.payload),
      );
      // Android 13+: permissão em tempo de execução.
      await _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      // Windows: detecta se o app foi aberto por uma notificação. Também
      // evita o crash de AOT "illegal cid" do plugin (issue #2615), que
      // ocorre quando esse método nunca é chamado.
      await _plugin
          .resolvePlatformSpecificImplementation<
              FlutterLocalNotificationsWindows>()
          ?.getNotificationAppLaunchDetails();
      // App aberto pelo toque numa notificação (estado terminado).
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.notificationResponse != null) {
        onPayload?.call(launch!.notificationResponse!.payload);
      }
    } catch (_) {
      // Plataforma sem suporte: apenas o badge/in-app funcionam.
    }

    _startPolling();
  }

  static void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) => _poll(),
    );
    _poll();
  }

  static Future<void> refreshNow() => _poll();

  static Future<void> _poll() async {
    try {
      if (await ApiService.getToken() == null) return;
      final res = await ApiService.get('/notifications/unread-count');
      if (res.statusCode != 200) return;
      final data = ApiService.decode(res);
      final count = data is Map ? (data['unread_count'] as int? ?? 0) : 0;

      if (_lastUnread >= 0 && count > _lastUnread) {
        await _showNewest(count - _lastUnread);
      }
      _lastUnread = count;
      unreadCount.value = count;
    } catch (_) {
      // Rede/API indisponível: tenta de novo no próximo ciclo.
    }
  }

  /// Dispara toast para as notificações mais recentes ainda não lidas.
  static Future<void> _showNewest(int delta) async {
    try {
      final res = await ApiService.get(
        '/notifications?unread=true&limit=${delta.clamp(1, 3)}',
      );
      if (res.statusCode != 200) return;
      final data = ApiService.decode(res);
      final list = data is Map ? (data['notifications'] as List? ?? []) : [];
      for (final n in list) {
        final payload = n['entity'] == 'transaction' && n['entity_id'] != null
            ? 'txn:${n['entity_id']}'
            : 'notif:${n['id']}';
        await showNow(
          '${n['title'] ?? 'Notificação'}',
          '${n['message'] ?? ''}',
          payload: payload,
        );
      }
    } catch (_) {}
  }

  static Future<void> showNow(
    String title,
    String body, {
    String? payload,
  }) async {
    try {
      await _plugin.show(
        id: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        title: title,
        body: body,
        payload: payload,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'finance_events',
            'Finance Control',
            channelDescription: 'Alertas e confirmações do Finance Control',
            importance: Importance.high,
            priority: Priority.high,
          ),
          windows: WindowsNotificationDetails(),
          linux: LinuxNotificationDetails(),
        ),
      );
    } catch (_) {}
  }

  /// Agenda lembrete local no horário escolhido (Android/iOS; em plataformas
  /// sem suporte o lembrete chega via varredura do servidor).
  static Future<void> scheduleReminder({
    required int transactionId,
    required String title,
    required String body,
    required DateTime when,
  }) async {
    if (!_tzReady || when.isBefore(DateTime.now())) return;
    try {
      await _plugin.zonedSchedule(
        id: _reminderId(transactionId),
        title: title,
        body: body,
        payload: 'txn:$transactionId',
        scheduledDate: tz.TZDateTime.from(when, tz.local),
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'finance_reminders',
            'Lembretes',
            channelDescription: 'Lembretes agendados de lançamentos',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );
    } catch (_) {}
  }

  static Future<void> cancelReminder(int transactionId) async {
    try {
      await _plugin.cancel(id: _reminderId(transactionId));
    } catch (_) {}
  }

  static int _reminderId(int transactionId) => 500000 + transactionId;
}
