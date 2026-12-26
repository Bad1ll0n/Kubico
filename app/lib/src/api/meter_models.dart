import '../l10n/strings.dart';

/// O que o contador conta; decide a unidade.
enum MeterKind {
  electricity('Electricity', 'Luz', 'kWh'),
  water('Water', 'Água', 'm³'),
  gas('Gas', 'Gás', 'm³'),
  other('Other', 'Outro', 'kWh');

  const MeterKind(this.wire, this._label, this.unit);

  final String wire;
  final String _label;
  final String unit;

  String get label => _label.tr;

  static MeterKind parse(Object? wire) => values.firstWhere((k) => k.wire == wire, orElse: () => other);
}

/// Os números que o contador marcava num dia (na luz podem ser dois ou três, conforme a tarifa).
class MeterReading {
  const MeterReading({
    required this.id,
    required this.date,
    required this.values,
    this.isNewMeter = false,
    this.createdByUserId,
  });

  final String id;
  final DateTime date;
  final List<int> values;

  /// O contador foi trocado: começou a contar de novo.
  final bool isNewMeter;
  final String? createdByUserId;

  factory MeterReading.fromJson(Map<String, dynamic> json) => MeterReading(
    id: json['id'] as String,
    date: DateTime.parse(json['date'] as String),
    values: [for (final v in json['values'] as List) v as int],
    isNewMeter: json['isNewMeter'] as bool? ?? false,
    createdByUserId: json['createdByUserId'] as String?,
  );
}

/// O que se gastou num mês, repartido pelos dias entre as leituras.
class MeterMonth {
  const MeterMonth({required this.month, required this.amount, required this.days, this.costCents});

  final DateTime month;
  final double amount;

  /// Os dias do mês que as leituras cobrem.
  final int days;

  /// Uma estimativa, sem taxas nem partes fixas (null sem preço).
  final int? costCents;

  bool get isWhole => days >= DateTime(month.year, month.month + 1, 0).day;

  factory MeterMonth.fromJson(Map<String, dynamic> json) => MeterMonth(
    month: DateTime.parse(json['month'] as String),
    amount: (json['amount'] as num).toDouble(),
    days: json['days'] as int,
    costCents: json['costCents'] as int?,
  );
}

/// Um contador da casa: água, luz ou gás.
class Meter {
  const Meter({
    required this.id,
    required this.name,
    required this.kind,
    this.registers = 1,
    this.unitPrice,
    this.reference,
    this.phone,
    this.notes,
    this.nextDue,
    this.everyMonths = 1,
    this.readings = const [],
    this.months = const [],
    this.unusualPercent,
  });

  final String id;
  final String name;
  final MeterKind kind;

  /// Quantos números tem (2 ou 3 na luz bi-horária ou tri-horária).
  final int registers;

  /// O preço de uma unidade, em décimas de milésimo de euro (0,1585 € = 1585).
  final int? unitPrice;
  final String? reference;
  final String? phone;
  final String? notes;

  /// A próxima leitura por fazer (pode já ter passado); null sem lembrete.
  final DateTime? nextDue;
  final int everyMonths;

  /// Da mais recente para trás.
  final List<MeterReading> readings;

  /// Do mais antigo ao mais recente.
  final List<MeterMonth> months;

  /// Quanto a última leitura está acima do habitual, em %; null se está normal.
  final int? unusualPercent;

  factory Meter.fromJson(Map<String, dynamic> json) => Meter(
    id: json['id'] as String,
    name: json['name'] as String,
    kind: MeterKind.parse(json['kind']),
    registers: json['registers'] as int? ?? 1,
    unitPrice: json['unitPrice'] as int?,
    reference: json['reference'] as String?,
    phone: json['phone'] as String?,
    notes: json['notes'] as String?,
    nextDue: json['nextDue'] == null ? null : DateTime.parse(json['nextDue'] as String),
    everyMonths: json['everyMonths'] as int? ?? 1,
    readings: [for (final r in json['readings'] as List) MeterReading.fromJson(r as Map<String, dynamic>)],
    months: [for (final m in json['months'] as List) MeterMonth.fromJson(m as Map<String, dynamic>)],
    unusualPercent: json['unusualPercent'] as int?,
  );
}

/// Uma leitura que está na altura de fazer (no Hoje).
class MeterDue {
  const MeterDue({required this.id, required this.name, required this.kind, required this.due});

  final String id;
  final String name;
  final MeterKind kind;
  final DateTime due;

  factory MeterDue.fromJson(Map<String, dynamic> json) => MeterDue(
    id: json['id'] as String,
    name: json['name'] as String,
    kind: MeterKind.parse(json['kind']),
    due: DateTime.parse(json['due'] as String),
  );
}

/// "0,1585" ou "0.1585" → 1585; null se não for um preço (até 4 casas decimais, mais do que zero).
int? parseUnitPrice(String text) {
  final match = RegExp(r'^\s*€?\s*(\d{1,2})(?:[.,](\d{1,4}))?\s*€?\s*$').firstMatch(text);
  if (match == null) return null;
  final price = int.parse(match.group(1)!) * 10000 + int.parse((match.group(2) ?? '').padRight(4, '0'));
  return price == 0 ? null : price;
}

/// 1585 → "0,1585"; 15000 → "1,50".
String formatUnitPrice(int price) {
  var decimals = (price % 10000).toString().padLeft(4, '0');
  while (decimals.length > 2 && decimals.endsWith('0')) {
    decimals = decimals.substring(0, decimals.length - 1);
  }
  return '${price ~/ 10000}${AppLanguage.isEnglish ? '.' : ','}$decimals';
}

/// "12,5 m³", "310 kWh".
String formatConsumption(double amount, MeterKind kind) {
  final text = amount == amount.roundToDouble() ? '${amount.round()}' : amount.toStringAsFixed(1);
  return '${AppLanguage.isEnglish ? text : text.replaceAll('.', ',')} ${kind.unit}';
}
