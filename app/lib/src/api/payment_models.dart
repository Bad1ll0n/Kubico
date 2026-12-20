import '../l10n/strings.dart';
import 'models.dart' show apiDate;

/// Os tipos de pagamento, com o nome que a API usa.
enum PaymentCategory {
  housing('Housing', 'Casa e renda'),
  energy('Energy', 'Luz e gás'),
  water('Water', 'Água'),
  telecom('Telecom', 'Internet e telemóvel'),
  streaming('Streaming', 'Streaming e apps'),
  health('Health', 'Saúde e desporto'),
  insurance('Insurance', 'Seguros'),
  education('Education', 'Escola'),
  transport('Transport', 'Transportes'),
  loan('Loan', 'Prestações'),
  other('Other', 'Outros');

  const PaymentCategory(this.apiValue, this._label);

  final String apiValue;
  final String _label;

  String get label => _label.tr;

  static PaymentCategory fromApi(Object? value) =>
      values.firstWhere((c) => c.apiValue == value, orElse: () => PaymentCategory.other);
}

/// Como se paga. Só um rótulo: o Kubico lembra, não paga.
enum PaymentMethod {
  directDebit('DirectDebit', 'Débito direto'),
  card('Card', 'Cartão (automático)'),
  multibanco('Multibanco', 'Multibanco'),
  mbWay('MbWay', 'MB Way'),
  transfer('Transfer', 'Transferência'),
  cash('Cash', 'Dinheiro vivo'),
  other('Other', 'Outra');

  const PaymentMethod(this.apiValue, this._label);

  final String apiValue;
  final String _label;

  String get label => _label.tr;

  /// Sai sozinho da conta: confere-se, não se paga.
  bool get isAutomatic => this == directDebit || this == card;

  static PaymentMethod fromApi(Object? value) =>
      values.firstWhere((m) => m.apiValue == value, orElse: () => PaymentMethod.other);
}

enum PaymentUnit {
  week('Week'),
  month('Month'),
  year('Year');

  const PaymentUnit(this.apiValue);

  final String apiValue;

  static PaymentUnit fromApi(Object? value) =>
      values.firstWhere((u) => u.apiValue == value, orElse: () => PaymentUnit.month);
}

/// Em que dia do mês vence.
enum DueRule {
  fixedDay('FixedDay', 'No mesmo dia do mês'),
  lastDay('LastDay', 'No último dia do mês'),
  firstWorkday('FirstWorkday', 'No primeiro dia útil do mês');

  const DueRule(this.apiValue, this._label);

  final String apiValue;
  final String _label;

  String get label => _label.tr;

  static DueRule fromApi(Object? value) =>
      values.firstWhere((r) => r.apiValue == value, orElse: () => DueRule.fixedDay);
}

/// De quanto em quanto tempo se paga: "Todos os meses", "De 3 em 3 meses".
String describeRhythm(PaymentUnit unit, int interval) => switch (unit) {
  PaymentUnit.week => interval == 1 ? 'Todas as semanas'.tr : 'De $interval em $interval semanas'.tr,
  PaymentUnit.month => interval == 1 ? 'Todos os meses'.tr : 'De $interval em $interval meses'.tr,
  PaymentUnit.year => interval == 1 ? 'Todos os anos'.tr : 'De $interval em $interval anos'.tr,
};

/// Como está um vencimento.
enum DueState {
  upcoming('Upcoming'),
  overdue('Overdue'),

  /// Devia ter saído sozinho da conta: falta conferir.
  toConfirm('ToConfirm'),
  paid('Paid');

  const DueState(this.apiValue);

  final String apiValue;

  static DueState fromApi(Object? value) =>
      values.firstWhere((s) => s.apiValue == value, orElse: () => DueState.upcoming);
}

/// Um vencimento: o que há a pagar, quando e quanto (fase 5E).
class DuePayment {
  const DuePayment({
    required this.paymentId,
    required this.name,
    required this.category,
    required this.dueDate,
    required this.amountCents,
    required this.isEstimate,
    required this.state,
    required this.isAutomatic,
    required this.isPersonal,
    required this.responsibleUserId,
    required this.hasReference,
    required this.canPay,
  });

  final String paymentId;
  final String name;
  final PaymentCategory category;
  final DateTime dueDate;
  final int? amountCents;

  /// O valor varia e ainda não se sabe o desta vez.
  final bool isEstimate;
  final DueState state;
  final bool isAutomatic;
  final bool isPersonal;
  final String? responsibleUserId;
  final bool hasReference;
  final bool canPay;

  /// É comigo: é só meu, trato dele, ou não é de ninguém em especial.
  bool concerns(String? userId) => isPersonal || responsibleUserId == null || responsibleUserId == userId;

  factory DuePayment.fromJson(Map<String, dynamic> json) => DuePayment(
    paymentId: json['paymentId'] as String,
    name: json['name'] as String,
    category: PaymentCategory.fromApi(json['category']),
    dueDate: DateTime.parse(json['dueDate'] as String),
    amountCents: json['amountCents'] as int?,
    isEstimate: json['isEstimate'] as bool? ?? false,
    state: DueState.fromApi(json['state']),
    isAutomatic: json['isAutomatic'] as bool? ?? false,
    isPersonal: json['isPersonal'] as bool? ?? false,
    responsibleUserId: json['responsibleUserId'] as String?,
    hasReference: json['hasReference'] as bool? ?? false,
    canPay: json['canPay'] as bool? ?? false,
  );
}

/// Um pagamento que se repete (a renda, a luz, o streaming).
class RecurringPayment {
  const RecurringPayment({
    required this.id,
    required this.draft,
    required this.nextDue,
    required this.decideBy,
    required this.lastPaidCents,
    required this.previousPaidCents,
    required this.yearlyCents,
    required this.isEnded,
    required this.canEdit,
  });

  final String id;

  /// Os dados que se podem mudar.
  final PaymentDraft draft;

  /// O próximo por pagar; null se já acabou.
  final DateTime? nextDue;

  /// Até quando se decide se o contrato (ou a experiência) continua.
  final DateTime? decideBy;
  final int? lastPaidCents;
  final int? previousPaidCents;
  final int yearlyCents;
  final bool isEnded;
  final bool canEdit;

  String get name => draft.name;

  static DateTime? _day(Object? value) => value == null ? null : DateTime.parse(value as String);

  factory RecurringPayment.fromJson(Map<String, dynamic> json) {
    final next = _day(json['nextDue']);
    return RecurringPayment(
      id: json['id'] as String,
      draft: PaymentDraft(
        name: json['name'] as String,
        category: PaymentCategory.fromApi(json['category']),
        amountCents: json['amountCents'] as int?,
        isVariable: json['isVariable'] as bool? ?? false,
        method: PaymentMethod.fromApi(json['method']),
        unit: PaymentUnit.fromApi(json['unit']),
        interval: json['interval'] as int? ?? 1,
        rule: DueRule.fromApi(json['rule']),
        nextDue: next,
        endDate: _day(json['endDate']),
        responsibleUserId: json['responsibleUserId'] as String?,
        isPersonal: json['isPersonal'] as bool? ?? false,
        splitWith: [...(json['splitWith'] as List? ?? const []).cast<String>()],
        remindDaysBefore: json['remindDaysBefore'] as int?,
        contractEnd: _day(json['contractEnd']),
        noticeDays: json['noticeDays'] as int? ?? 0,
        isTrial: json['isTrial'] as bool? ?? false,
        notes: json['notes'] as String?,
      ),
      nextDue: next,
      decideBy: _day(json['decideBy']),
      lastPaidCents: json['lastPaidCents'] as int?,
      previousPaidCents: json['previousPaidCents'] as int?,
      yearlyCents: json['yearlyCents'] as int? ?? 0,
      isEnded: json['isEnded'] as bool? ?? false,
      canEdit: json['canEdit'] as bool? ?? false,
    );
  }
}

/// Os dados de um pagamento, para o criar ou mudar.
class PaymentDraft {
  const PaymentDraft({
    required this.name,
    this.category = PaymentCategory.other,
    this.amountCents,
    this.isVariable = false,
    this.method = PaymentMethod.other,
    this.unit = PaymentUnit.month,
    this.interval = 1,
    this.rule = DueRule.fixedDay,
    this.nextDue,
    this.endDate,
    this.responsibleUserId,
    this.isPersonal = false,
    this.splitWith = const [],
    this.remindDaysBefore = 3,
    this.contractEnd,
    this.noticeDays = 0,
    this.isTrial = false,
    this.notes,
  });

  final String name;
  final PaymentCategory category;
  final int? amountCents;
  final bool isVariable;
  final PaymentMethod method;
  final PaymentUnit unit;
  final int interval;
  final DueRule rule;
  final DateTime? nextDue;
  final DateTime? endDate;
  final String? responsibleUserId;
  final bool isPersonal;
  final List<String> splitWith;
  final int? remindDaysBefore;
  final DateTime? contractEnd;
  final int noticeDays;
  final bool isTrial;
  final String? notes;

  Map<String, dynamic> toJson() => {
    'name': name,
    'category': category.apiValue,
    'amountCents': amountCents,
    'isVariable': isVariable,
    'method': method.apiValue,
    'unit': unit.apiValue,
    'interval': interval,
    'rule': rule.apiValue,
    'nextDue': apiDate(nextDue!),
    'endDate': endDate == null ? null : apiDate(endDate!),
    'responsibleUserId': responsibleUserId,
    'isPersonal': isPersonal,
    'splitWith': splitWith,
    'remindDaysBefore': remindDaysBefore,
    'contractEnd': contractEnd == null ? null : apiDate(contractEnd!),
    'noticeDays': noticeDays,
    'isTrial': isTrial,
    'notes': notes,
  };
}

/// O que está por pagar, os pagamentos e quanto custam por mês em média (só com o que esta pessoa vê).
class PaymentsOverview {
  const PaymentsOverview({
    required this.today,
    required this.due,
    required this.payments,
    required this.monthlyCents,
    required this.yearlyCents,
    required this.hasEstimates,
    required this.byCategory,
  });

  final DateTime today;
  final List<DuePayment> due;
  final List<RecurringPayment> payments;
  final int monthlyCents;
  final int yearlyCents;
  final bool hasEstimates;
  final List<({PaymentCategory category, int monthlyCents})> byCategory;

  RecurringPayment? payment(String id) => payments.where((p) => p.id == id).firstOrNull;

  factory PaymentsOverview.fromJson(Map<String, dynamic> json) => PaymentsOverview(
    today: DateTime.parse(json['today'] as String),
    due: [for (final d in json['due'] as List) DuePayment.fromJson(d as Map<String, dynamic>)],
    payments: [for (final p in json['payments'] as List) RecurringPayment.fromJson(p as Map<String, dynamic>)],
    monthlyCents: json['monthlyCents'] as int,
    yearlyCents: json['yearlyCents'] as int,
    hasEstimates: json['hasEstimates'] as bool? ?? false,
    byCategory: [
      for (final c in json['byCategory'] as List)
        (category: PaymentCategory.fromApi((c as Map)['category']), monthlyCents: c['monthlyCents'] as int),
    ],
  );
}

/// O que ficou registado ao pagar: o valor, o da vez anterior e a parte de cada um, se criou uma despesa.
class PaidReceipt {
  const PaidReceipt({required this.amountCents, required this.previousCents, required this.shareCents});

  final int amountCents;
  final int? previousCents;
  final List<int>? shareCents;

  factory PaidReceipt.fromJson(Map<String, dynamic> json) => PaidReceipt(
    amountCents: json['amountCents'] as int,
    previousCents: json['previousCents'] as int?,
    shareCents: (json['shareCents'] as List?)?.cast<int>(),
  );
}

/// Um vencimento já resolvido: pago ou saltado.
class PaymentHistoryEntry {
  const PaymentHistoryEntry({
    required this.dueDate,
    required this.skipped,
    required this.amountCents,
    required this.paidOn,
    required this.paidByUserId,
  });

  final DateTime dueDate;
  final bool skipped;
  final int? amountCents;
  final DateTime? paidOn;
  final String? paidByUserId;

  factory PaymentHistoryEntry.fromJson(Map<String, dynamic> json) => PaymentHistoryEntry(
    dueDate: DateTime.parse(json['dueDate'] as String),
    skipped: json['status'] == 'Skipped',
    amountCents: json['amountCents'] as int?,
    paidOn: json['paidOn'] == null ? null : DateTime.parse(json['paidOn'] as String),
    paidByUserId: json['paidByUserId'] as String?,
  );
}
