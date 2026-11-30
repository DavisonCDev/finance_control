import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../models/account.dart';
import '../models/category.dart';
import '../models/card.dart' as models;
import '../models/transaction.dart';
import '../services/api_service.dart';
import '../services/notification_service.dart';
import '../utils/icon_map.dart';
import '../utils/money_parser.dart';
import '../utils/formatters.dart';

class NewTransactionScreen extends StatefulWidget {
  final Transaction? transactionToEdit;
  final String? initialType;
  const NewTransactionScreen({super.key, this.transactionToEdit, this.initialType});

  @override
  State<NewTransactionScreen> createState() => _NewTransactionScreenState();
}

class _NewTransactionScreenState extends State<NewTransactionScreen> {
  List<Account> accounts = [];
  List<Category> categories = [];
  Map<int, Category> _catById = {};

  // Selecao em dois niveis: categoria (pai) e, se houver, subcategoria.
  List<Category> get _parents {
    final list = categories.where((c) => c.parentId == null).toList();
    list.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return list;
  }

  List<Category> _subsOf(int parentId) {
    final list =
        categories.where((c) => c.parentId == parentId).toList();
    list.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return list;
  }

  // Categoria efetiva salva: a subcategoria quando escolhida.
  int? get selectedCategoryId => selectedSubId ?? selectedParentId;
  List<models.CardModel> cards = [];
  String type = 'expense';
  int? selectedAccountId;
  int? selectedTransferAccountId;
  int? selectedParentId;
  int? selectedSubId;
  int? _initialCategoryId;
  int? selectedCardId;
  final amountController = TextEditingController();
  final descriptionController = TextEditingController();
  final installmentsController = TextEditingController(text: '1');
  DateTime date = DateTime.now();
  TimeOfDay time = TimeOfDay.now();
  DateTime? reminderAt;
  // Sem marcacao: captura data/hora do momento do salvamento.
  bool manualDateTime = false;
  // Recorrencia exige data escolhida manualmente.
  bool datePicked = false;
  bool isRecurring = false;
  String frequency = 'monthly';
  DateTime? endDate;
  bool payWithCard = false;
  bool payInstallments = false;
  bool isPaid = true;
  bool loading = true;
  bool saving = false;

  bool get isEditing => widget.transactionToEdit != null;

  @override
  void initState() {
    super.initState();
    final t = widget.transactionToEdit;
    type = widget.initialType ?? t?.type ?? 'expense';
    if (t != null) {
      selectedAccountId = t.accountId;
      selectedTransferAccountId = t.transferAccountId;
      _initialCategoryId = t.categoryId;
      selectedCardId = t.cardId;
      payWithCard = t.cardId != null;
      payInstallments = (t.installmentId != null);
      amountController.text = fmtMoney(t.amount);
      descriptionController.text = t.description ?? '';
      date = t.date;
      if (t.timeOfDay != null) time = t.timeOfDay!;
      reminderAt = t.reminderAt;
      isPaid = t.isPaid;
    }
    _load();
  }

  Future<void> _load() async {
    final [aRes, cardRes] = await Future.wait([
      ApiService.get('/accounts'),
      ApiService.get('/cards'),
    ]);
    List<Category> loadedCategories = [];
    if (type != 'transfer') {
      final cRes = await ApiService.get('/categories?type=$type&flat=true');
      loadedCategories = (ApiService.decode(cRes) as List)
          .map((e) => Category.fromJson(e))
          .toList();
      _catById = {for (final c in loadedCategories) c.id: c};
      // Ao editar: se a categoria salva e subcategoria, preenche pai + filho.
      if (_initialCategoryId != null) {
        final cat = _catById[_initialCategoryId];
        if (cat != null && cat.parentId != null) {
          selectedParentId = cat.parentId;
          selectedSubId = cat.id;
        } else {
          selectedParentId = cat?.id ?? _initialCategoryId;
        }
      }
    }
    setState(() {
      accounts = (ApiService.decode(aRes) as List)
          .map((e) => Account.fromJson(e))
          .toList();
      cards = (ApiService.decode(cardRes) as List)
          .map((e) => models.CardModel.fromJson(e))
          .toList();
      categories = loadedCategories;
      if (accounts.isNotEmpty && selectedAccountId == null) {
        selectedAccountId = accounts.first.id;
      }
      if (type == 'transfer' &&
          accounts.length > 1 &&
          selectedTransferAccountId == null) {
        selectedTransferAccountId =
            accounts.firstWhere((a) => a.id != selectedAccountId,
                orElse: () => accounts.first).id;
      }
      loading = false;
    });
  }

  String get _title => switch (type) {
        'income' => isEditing ? 'Editar receita' : 'Nova receita',
        'transfer' => isEditing ? 'Editar transferência' : 'Nova transferência',
        _ => isEditing ? 'Editar despesa' : 'Nova despesa',
      };

  Future<void> _save() async {
    final amount = parseMoney(amountController.text);
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Informe um valor válido.')),
      );
      return;
    }
    if (selectedCardId == null && selectedAccountId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Selecione uma conta.')),
      );
      return;
    }
    if (type == 'transfer' &&
        selectedTransferAccountId == selectedAccountId) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Origem e destino devem ser diferentes.')),
      );
      return;
    }

    if (!isEditing && isRecurring && !datePicked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Escolha a data de início da recorrência.'),
        ),
      );
      return;
    }

    setState(() => saving = true);
    final now = DateTime.now();
    if (!isEditing && !isRecurring && !manualDateTime) {
      // Captura automatica: data/hora do momento em que tocou em Salvar.
      date = now;
      time = TimeOfDay.fromDateTime(now);
      isPaid = true;
    }
    final dateStr = date.toIso8601String().split('T').first;
    final timeStr =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:00';

    http.Response? res;
    if (isEditing) {
      final body = <String, dynamic>{
        'type': type,
        'amount': amount,
        'date': dateStr,
        'time': timeStr,
        'description': descriptionController.text,
        'category_id': selectedCategoryId,
        'is_paid': isPaid,
      };
      // Troca conta <-> cartao: o outro campo precisa ir null para o
      // backend limpar a referencia antiga (senao o lancamento ficaria
      // valendo nos dois lugares).
      if (selectedCardId != null) {
        body['card_id'] = selectedCardId;
        body['account_id'] = null;
      } else {
        body['account_id'] = selectedAccountId;
        body['card_id'] = null;
        if (type == 'transfer') {
          body['transfer_account_id'] = selectedTransferAccountId;
        }
      }
      // Compra parcelada ou recorrencia futura: pergunta o alcance da edicao.
      final tx = widget.transactionToEdit!;
      var cascadeDone = false;
      if (tx.recurringId != null && _isFutureDate(tx.date)) {
        final scope = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Editar recorrência'),
            content: const Text(
              'Este lançamento faz parte de uma recorrência. Aplicar a '
              'edição somente nesta ou nesta e em todas as futuras?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, 'future'),
                child: const Text('Esta e futuras'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, 'one'),
                child: const Text('Somente esta'),
              ),
            ],
          ),
        );
        if (scope == null) {
          if (mounted) setState(() => saving = false);
          return;
        }
        if (scope == 'future') {
          // A cascata no backend regera as ocorrencias pendentes com os
          // novos valores — inclusive a que esta sendo editada.
          res = await ApiService.put('/recurring/${tx.recurringId}', {
            'account_id': selectedCardId == null ? selectedAccountId : null,
            'card_id': selectedCardId,
            'category_id': selectedCategoryId,
            'type': type,
            'amount': amount,
            'description': descriptionController.text,
            'from_date': tx.date.toIso8601String().substring(0, 10),
          });
          cascadeDone = true;
        }
      }
      if (!cascadeDone && tx.installmentId != null) {
        if (!mounted) {
          setState(() => saving = false);
          return;
        }
        final scope = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Editar parcela'),
            content: const Text(
              'Esta compra é parcelada. Aplicar a edição somente '
              'nesta parcela ou em todas as parcelas?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, 'all'),
                child: const Text('Todas as parcelas'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, 'one'),
                child: const Text('Somente esta'),
              ),
            ],
          ),
        );
        if (scope == null) {
          if (mounted) setState(() => saving = false);
          return;
        }
        if (scope == 'all') body['apply_to_installment'] = true;
      }
      if (!cascadeDone) {
        body['reminder_at'] = _reminderIso();
        res = await ApiService.put(
            '/transactions/${widget.transactionToEdit!.id}', body);
      }
    } else if (isRecurring && type != 'transfer') {
      // Despesa/receita recorrente: o backend gera as transacoes e a previsao.
      res = await ApiService.post('/recurring', {
        'account_id': selectedCardId == null ? selectedAccountId : null,
        'card_id': selectedCardId,
        'category_id': selectedCategoryId,
        'type': type,
        'amount': amount,
        'description': descriptionController.text,
        'frequency': frequency,
        'start_date': dateStr,
        if (endDate != null)
          'end_date': endDate!.toIso8601String().split('T').first,
      });
    } else if (selectedCardId != null && type == 'expense') {
      res = await ApiService.post('/cards/$selectedCardId/purchases', {
        'amount': amount,
        'date': dateStr,
        'time': timeStr,
        'category_id': selectedCategoryId,
        'description': descriptionController.text,
        'installments':
            payInstallments ? (int.tryParse(installmentsController.text) ?? 1) : 1,
        if (reminderAt != null) 'reminder_at': _reminderIso(),
      });
    } else {
      res = await ApiService.post('/transactions', {
        'type': type,
        'account_id': selectedAccountId,
        if (type == 'transfer')
          'transfer_account_id': selectedTransferAccountId,
        'category_id': selectedCategoryId,
        'amount': amount,
        'date': dateStr,
        'time': timeStr,
        'description': descriptionController.text,
        'is_paid': isPaid,
        if (reminderAt != null) 'reminder_at': _reminderIso(),
      });
    }

    if (!mounted) return;
    setState(() => saving = false);
    if (res != null && (res.statusCode == 200 || res.statusCode == 201)) {
      // A notificacao do sistema chega pela criacao no servidor; o refresh
      // ja dispara o toast imediato e atualiza o badge.
      NotificationService.refreshNow();
      // Lembrete local: dispara mesmo com o app fechado (Android/iOS).
      final txId = isEditing
          ? widget.transactionToEdit!.id
          : _responseTxnId(res);
      if (txId != null) {
        if (reminderAt != null) {
          final verb = switch (type) {
            'income' => 'Receita',
            'transfer' => 'Transferência',
            _ => 'Despesa',
          };
          NotificationService.scheduleReminder(
            transactionId: txId,
            title:
                'Lembrete: ${descriptionController.text.isEmpty ? 'Lançamento' : descriptionController.text}',
            body: '$verb de ${fmtMoney(amount)} em $dateStr',
            when: reminderAt!,
          );
        } else {
          NotificationService.cancelReminder(txId);
        }
      }
      Navigator.pop(context, true);
    } else {
      final data = res == null ? null : ApiService.decode(res);
      final msg = data is Map ? (data['error'] ?? data['message'] ?? 'Erro') : 'Erro ao salvar';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$msg')));
    }
  }

  Future<void> _delete() async {
    final tx = widget.transactionToEdit!;
    // Recorrencia ou parcela: pergunta se apaga so esta ou a serie toda.
    final recurringId = tx.recurringId;
    final installmentId = tx.installmentId;
    final seriesLabel =
        recurringId != null ? 'recorrência' : 'parcelamento';
    final seriesButton =
        recurringId != null ? 'Todas da série' : 'Todas as parcelas';
    final singleButton =
        recurringId != null ? 'Somente esta' : 'Somente esta parcela';
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Excluir transação?'),
        content: Text(
          recurringId != null || installmentId != null
              ? 'Esta despesa faz parte de um $seriesLabel. '
                  'Deseja excluir $singleButton ou $seriesButton?'
              : 'O saldo e as previsões serão atualizados.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          if (recurringId != null || installmentId != null)
            TextButton(
              onPressed: () => Navigator.pop(context, 'all'),
              child: Text(seriesButton),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'one'),
            child: Text(
              recurringId != null || installmentId != null
                  ? singleButton
                  : 'Excluir',
            ),
          ),
        ],
      ),
    );
    if (choice == null) return;
    final res = switch (choice) {
      'all' when recurringId != null =>
        await ApiService.delete('/recurring/$recurringId'),
      'all' when installmentId != null =>
        await ApiService.delete('/cards/installments/$installmentId'),
      _ => await ApiService.delete('/transactions/${tx.id}'),
    };
    if (!mounted) return;
    if (res.statusCode == 200) {
      Navigator.pop(context, true);
    } else {
      final data = ApiService.decode(res);
      final msg = data is Map ? (data['error'] ?? 'Erro ao excluir') : 'Erro ao excluir';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$msg')));
    }
  }

  Widget _dateTile() => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(isRecurring && !isEditing ? 'Data de início' : 'Data'),
        subtitle: Text(fmtDate(date)),
        trailing: const Icon(Icons.calendar_today),
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: date,
            firstDate: DateTime(2020),
            lastDate: DateTime(2035),
          );
          if (picked != null) {
            setState(() {
              date = picked;
              datePicked = true;
              // Na criacao: data futura => a pagar; hoje/passado
              // => pago. Na edicao preserva o status atual —
              // marcar/desmarcar pago e feito na tela de Orcamento.
              if (!isEditing) {
                final today = DateTime.now();
                final todayOnly = DateTime(
                  today.year, today.month, today.day,
                );
                isPaid = !DateTime(
                  picked.year, picked.month, picked.day,
                ).isAfter(todayOnly);
              }
            });
          }
        },
      );

  bool _isFutureDate(DateTime d) {
    final now = DateTime.now();
    return DateTime(d.year, d.month, d.day)
        .isAfter(DateTime(now.year, now.month, now.day));
  }

  String? _reminderIso() =>
      reminderAt?.toIso8601String().substring(0, 16);

  int? _responseTxnId(http.Response res) {
    try {
      final data = ApiService.decode(res);
      if (data is Map) {
        if (data['id'] != null) return data['id'] as int;
        final tx = data['transaction'];
        if (tx is Map && tx['id'] != null) return tx['id'] as int;
      }
    } catch (_) {}
    return null;
  }

  bool get _showReminderTile {
    // Recorrencia em criacao nao aceita lembrete (a serie inteira geraria).
    if (!isEditing && isRecurring) return false;
    if (reminderAt != null) return true;
    return _isFutureDate(date);
  }

  Future<void> _pickReminder() async {
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: reminderAt ?? date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: reminderAt != null
          ? TimeOfDay.fromDateTime(reminderAt!)
          : const TimeOfDay(hour: 9, minute: 0),
    );
    if (pickedTime == null) return;
    setState(() {
      reminderAt = DateTime(
        pickedDate.year, pickedDate.month, pickedDate.day,
        pickedTime.hour, pickedTime.minute,
      );
    });
  }

  Widget _reminderTile() => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.notifications_active_outlined),
        title: const Text('Lembrete'),
        subtitle: Text(
          reminderAt == null
              ? 'Toque para ser notificado neste lançamento'
              : '${fmtDate(reminderAt!)} às ${reminderAt!.hour.toString().padLeft(2, '0')}:${reminderAt!.minute.toString().padLeft(2, '0')}',
        ),
        trailing: reminderAt == null
            ? const Icon(Icons.add_alert_outlined)
            : IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => reminderAt = null),
              ),
        onTap: _pickReminder,
      );

  Widget _timeTile() => ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Horário'),
        subtitle: Text(
          '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
        ),
        trailing: const Icon(Icons.access_time),
        onTap: () async {
          final picked = await showTimePicker(
            context: context,
            initialTime: time,
          );
          if (picked != null) setState(() => time = picked);
        },
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          if (isEditing)
            IconButton(
              icon: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
              onPressed: _delete,
            ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    TextField(
                      controller: descriptionController,
                      decoration: const InputDecoration(
                        labelText: 'Descrição',
                        hintText: 'Ex.: Mercado, salário, aluguel',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: amountController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [MoneyInputFormatter()],
                      decoration: const InputDecoration(
                        labelText: 'Valor',
                        prefixText: 'R\$ ',
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (type != 'transfer') ...[
                      DropdownButtonFormField<int>(
                        key: ValueKey('parent_$type'),
                        initialValue: selectedParentId,
                        isExpanded: true,
                        decoration:
                            const InputDecoration(labelText: 'Categoria'),
                        items: _parents
                            .map(
                              (c) => DropdownMenuItem(
                                value: c.id,
                                child: Row(
                                  children: [
                                    Icon(
                                      iconFromName(c.icon),
                                      color: c.getColor(),
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        c.name,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (v) => setState(() {
                          selectedParentId = v;
                          selectedSubId = null;
                        }),
                      ),
                      if (selectedParentId != null &&
                          _subsOf(selectedParentId!).isNotEmpty) ...[
                        const SizedBox(height: 8),
                        DropdownButtonFormField<int>(
                          key: ValueKey('sub_$selectedParentId'),
                          initialValue: selectedSubId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Subcategoria',
                            hintText: 'Opcional',
                          ),
                          items: _subsOf(selectedParentId!)
                              .map(
                                (c) => DropdownMenuItem(
                                  value: c.id,
                                  child: Row(
                                    children: [
                                      Icon(
                                        iconFromName(c.icon),
                                        color: c.getColor(),
                                        size: 20,
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          c.name,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (v) =>
                              setState(() => selectedSubId = v),
                        ),
                      ],
                    ],
                    if (type != 'transfer') const SizedBox(height: 8),
                    // Recorrencia (criacao): data manual obrigatoria, sem
                    // horario (00:00). Edicao: data e horario sempre editaveis.
                    // Criacao comum: captura automatica, ou manual via caixa.
                    if (isEditing || isRecurring) ...[
                      _dateTile(),
                      if (isEditing) _timeTile(),
                    ] else ...[
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: const Text('Definir data e horário manualmente'),
                        subtitle: manualDateTime
                            ? null
                            : const Text(
                                'Serão usadas a data e a hora atuais.'),
                        value: manualDateTime,
                        onChanged: (v) =>
                            setState(() => manualDateTime = v ?? false),
                      ),
                      if (manualDateTime) ...[
                        _dateTile(),
                        _timeTile(),
                      ],
                    ],
                    const SizedBox(height: 8),
                    if (_showReminderTile) _reminderTile(),
                    if (selectedCardId == null)
                      DropdownButtonFormField<int>(
                        initialValue: selectedAccountId,
                        decoration: InputDecoration(
                          labelText: type == 'transfer'
                              ? 'Conta de origem'
                              : 'Conta',
                        ),
                        items: accounts
                            .map(
                              (a) => DropdownMenuItem(
                                value: a.id,
                                child: Text(a.name),
                              ),
                            )
                            .toList(),
                        onChanged: (v) =>
                            setState(() => selectedAccountId = v),
                      ),
                    if (type == 'transfer')
                      DropdownButtonFormField<int>(
                        initialValue: selectedTransferAccountId,
                        decoration: const InputDecoration(
                          labelText: 'Conta de destino',
                        ),
                        items: accounts
                            .where((a) => a.id != selectedAccountId)
                            .map(
                              (a) => DropdownMenuItem(
                                value: a.id,
                                child: Text(a.name),
                              ),
                            )
                            .toList(),
                        onChanged: (v) =>
                            setState(() => selectedTransferAccountId = v),
                      ),
                    if (type == 'expense' && cards.isNotEmpty) ...[
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                            value: false,
                            label: Text('Débito / conta'),
                            icon: Icon(Icons.account_balance),
                          ),
                          ButtonSegment(
                            value: true,
                            label: Text('Cartão de crédito'),
                            icon: Icon(Icons.credit_card),
                          ),
                        ],
                        selected: {payWithCard},
                        onSelectionChanged: (s) => setState(() {
                          payWithCard = s.first;
                          selectedCardId =
                              payWithCard ? (selectedCardId ?? cards.first.id) : null;
                        }),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (payWithCard) ...[
                      DropdownButtonFormField<int>(
                        initialValue: selectedCardId,
                        decoration:
                            const InputDecoration(labelText: 'Cartão'),
                        items: cards
                            .map(
                              (c) => DropdownMenuItem(
                                value: c.id,
                                child: Text(c.name),
                              ),
                            )
                            .toList(),
                        onChanged: (v) => setState(() => selectedCardId = v),
                      ),
                      const SizedBox(height: 8),
                      if (!isEditing && !isRecurring) ...[
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(
                              value: false,
                              label: Text('À vista'),
                              icon: Icon(Icons.payments_outlined),
                            ),
                            ButtonSegment(
                              value: true,
                              label: Text('Parcelado'),
                              icon: Icon(Icons.view_week_outlined),
                            ),
                          ],
                          selected: {payInstallments},
                          onSelectionChanged: (s) =>
                              setState(() => payInstallments = s.first),
                        ),
                      ],
                      if (payInstallments && !isEditing && !isRecurring) ...[
                        const SizedBox(height: 8),
                        TextField(
                          controller: installmentsController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Número de parcelas',
                          ),
                        ),
                      ],
                    ],
                    // Recorrencia em cartao gera a compra dentro da fatura
                    // todo mes; em conta gera o lancamento + a previsao.
                    if (type != 'transfer' && !isEditing)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Repetir (recorrente)'),
                        subtitle: isRecurring
                            ? Text(
                                payWithCard
                                    ? 'Gera a compra na fatura todo mês'
                                    : 'Gera lançamentos e previsões futuras',
                              )
                            : null,
                        value: isRecurring,
                        onChanged: (v) => setState(() => isRecurring = v),
                      ),
                    if (isRecurring && type != 'transfer' && !isEditing) ...[
                      DropdownButtonFormField<String>(
                        initialValue: frequency,
                        decoration:
                            const InputDecoration(labelText: 'Frequência'),
                        items: const [
                          DropdownMenuItem(
                            value: 'monthly',
                            child: Text('Mensal (todo dia igual à data)'),
                          ),
                          DropdownMenuItem(
                            value: 'weekly',
                            child: Text('Semanal (mesmo dia da semana)'),
                          ),
                          DropdownMenuItem(
                            value: 'yearly',
                            child: Text('Anual'),
                          ),
                        ],
                        onChanged: (v) => setState(() => frequency = v!),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Repetir até (opcional)'),
                        subtitle: Text(
                          endDate == null
                              ? 'Sem data final'
                              : fmtDate(endDate!),
                        ),
                        trailing: const Icon(Icons.calendar_today),
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: endDate ?? date,
                            firstDate: date,
                            lastDate: DateTime(2035),
                          );
                          if (picked != null) {
                            setState(() => endDate = picked);
                          }
                        },
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: saving ? null : _save,
                      icon: const Icon(Icons.check),
                      label: Text(saving ? 'Salvando...' : 'Salvar'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
