import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
  static bool _initialized = false;
  static bool _tzReady = false;

  /// IDs de notificações já exibidas como toast neste aparelho.
  /// O read_at é por usuário (compartilhado entre aparelhos), então o
  /// controle de exibição precisa ser local para todos os dispositivos
  /// receberem as notificações.
  static const _shownKey = 'shown_notification_ids';
  static const _baselineKey = 'notif_baseline_done';
  static Set<int> _shownIds = {};
  static bool _shownLoaded = false;
  static bool _baselineDone = false;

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
      final res = await ApiService.get('/notifications?limit=10');
      if (res.statusCode != 200) return;
      final data = ApiService.decode(res);
      unreadCount.value =
          data is Map ? (data['unread_count'] as int? ?? 0) : 0;
      await _toastNew(data is Map ? (data['notifications'] as List? ?? []) : []);
    } catch (_) {
      // Rede/API indisponível: tenta de novo no próximo ciclo.
    }
  }

  static Future<void> _loadShown() async {
    if (_shownLoaded) return;
    _shownLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _shownIds = {
        for (final s in prefs.getStringList(_shownKey) ?? const <String>[])
          int.tryParse(s) ?? -1,
      }..remove(-1);
      _baselineDone = prefs.getBool(_baselineKey) ?? false;
    } catch (_) {}
  }

  static Future<void> _saveShown() async {
    try {
      // Mantém no máximo os 500 IDs mais recentes.
      final sorted = _shownIds.toList()..sort();
      final keep = sorted.length > 500
          ? sorted.sublist(sorted.length - 500)
          : sorted;
      _shownIds = keep.toSet();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _shownKey,
        keep.map((e) => e.toString()).toList(),
      );
      await prefs.setBool(_baselineKey, _baselineDone);
    } catch (_) {}
  }

  /// Dispara toast para notificações ainda não exibidas neste aparelho.
  /// Independe de read_at (que é compartilhado entre aparelhos).
  static Future<void> _toastNew(List<dynamic> list) async {
    await _loadShown();
    final fresh = [
      for (final n in list)
        if (n is Map && !_shownIds.contains(n['id'])) n,
    ];
    // Primeira consulta do aparelho: registra como base sem tostar o histórico.
    if (!_baselineDone) {
      _baselineDone = true;
      _shownIds.addAll(fresh.map((n) => n['id'] as int));
      await _saveShown();
      return;
    }
    if (fresh.isEmpty) return;
    // Vem DESC: exibe no máximo 3, da mais antiga para a mais nova.
    for (final n in fresh.take(3).toList().reversed) {
      final payload = n['entity'] == 'transaction' && n['entity_id'] != null
          ? 'txn:${n['entity_id']}'
          : 'notif:${n['id']}';
      await showNow(
        '${n['title'] ?? 'Notificação'}',
        '${n['message'] ?? ''}',
        payload: payload,
      );
    }
    _shownIds.addAll(fresh.map((n) => n['id'] as int));
    await _saveShown();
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
