import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../services/notification_service.dart';
import '../utils/formatters.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  List<dynamic> items = [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await ApiService.get('/notifications');
    if (!mounted) return;
    setState(() {
      final data = ApiService.decode(res) as Map<String, dynamic>;
      items = data['notifications'] as List? ?? [];
      loading = false;
    });
    NotificationService.refreshNow();
  }

  Future<void> _open(Map<String, dynamic> n) async {
    await _markRead(n);
    // Notificação ligada a uma transação abre a tela dela.
    if (n['entity'] == 'transaction' && n['entity_id'] != null) {
      await NotificationService.onPayload?.call('txn:${n['entity_id']}');
    }
  }

  Future<void> _markRead(Map<String, dynamic> n) async {
    if (n['read_at'] != null) return;
    await ApiService.put('/notifications/${n['id']}/read', {});
    if (!mounted) return;
    setState(() {
      items = [
        for (final it in items)
          it['id'] == n['id'] ? {...it, 'read_at': DateTime.now().toIso8601String()} : it,
      ];
    });
    NotificationService.refreshNow();
  }

  Future<void> _readAll() async {
    await ApiService.put('/notifications/read-all', {});
    if (!mounted) return;
    setState(() {
      items = [
        for (final it in items)
          {...it, 'read_at': it['read_at'] ?? DateTime.now().toIso8601String()},
      ];
    });
    NotificationService.refreshNow();
  }

  Future<void> _clearRead() async {
    await ApiService.delete('/notifications');
    if (!mounted) return;
    setState(() => items = [for (final it in items) if (it['read_at'] == null) it]);
  }

  IconData _iconFor(Map<String, dynamic> n) => switch ('${n['type']}') {
        'bill_due' => Icons.event_available_outlined,
        'card_due' => Icons.credit_card,
        'invoice_closed' => Icons.receipt_long,
        'budget_near' || 'budget_over' => Icons.flag_outlined,
        'low_balance' => Icons.trending_down,
        'installment_due' => Icons.view_week_outlined,
        'income_missing' => Icons.attach_money,
        'insight' => Icons.lightbulb_outline,
        'goal' => Icons.emoji_events_outlined,
        _ => Icons.notifications_outlined,
      };

  Color _colorFor(Map<String, dynamic> n, BuildContext context) =>
      switch ('${n['severity']}') {
        'critical' => Theme.of(context).colorScheme.error,
        'warning' => Colors.orange.shade700,
        _ => Theme.of(context).colorScheme.primary,
      };

  String _when(Map<String, dynamic> n) {
    final raw = '${n['created_at'] ?? ''}';
    if (raw.isEmpty) return '';
    try {
      final dt = DateTime.parse(raw).toLocal();
      return '${fmtDate(dt)} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return raw;
    }
  }

  @override
  Widget build(BuildContext context) {
    final unread = items.where((n) => n['read_at'] == null).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notificações'),
        actions: [
          if (unread > 0)
            IconButton(
              tooltip: 'Marcar todas como lidas',
              icon: const Icon(Icons.done_all),
              onPressed: _readAll,
            ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'clear') _clearRead();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'clear',
                child: Text('Limpar lidas'),
              ),
            ],
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.notifications_off_outlined,
                          size: 48, color: Colors.grey.shade500),
                      const SizedBox(height: 8),
                      Text('Nenhuma notificação.',
                          style: TextStyle(color: Colors.grey.shade600)),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final n = items[i] as Map<String, dynamic>;
                      final isRead = n['read_at'] != null;
                      final color = _colorFor(n, context);
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: color.withValues(alpha: 0.12),
                          child: Icon(_iconFor(n), color: color, size: 20),
                        ),
                        title: Text(
                          '${n['title']}',
                          style: TextStyle(
                            fontWeight:
                                isRead ? FontWeight.normal : FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          '${n['message'] ?? ''}\n${_when(n)}',
                          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                        ),
                        isThreeLine: true,
                        trailing: isRead
                            ? null
                            : Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: color,
                                  shape: BoxShape.circle,
                                ),
                              ),
                        onTap: () => _open(n),
                      );
                    },
                  ),
                ),
    );
  }
}
