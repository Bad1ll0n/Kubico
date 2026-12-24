import 'models.dart' show apiDate;

/// A ficha de saúde e o cartão de emergência de uma pessoa (todos os campos opcionais).
class HealthCard {
  const HealthCard({
    this.bloodType,
    this.allergies,
    this.conditions,
    this.doctor,
    this.doctorPhone,
    this.emergencyContact,
    this.emergencyPhone,
    this.healthNumber,
    this.notes,
  });

  final String? bloodType;
  final String? allergies;
  final String? conditions;
  final String? doctor;
  final String? doctorPhone;
  final String? emergencyContact;
  final String? emergencyPhone;
  final String? healthNumber;
  final String? notes;

  bool get isEmpty => toJson().values.every((v) => v == null);

  factory HealthCard.fromJson(Map<String, dynamic> json) => HealthCard(
    bloodType: json['bloodType'] as String?,
    allergies: json['allergies'] as String?,
    conditions: json['conditions'] as String?,
    doctor: json['doctor'] as String?,
    doctorPhone: json['doctorPhone'] as String?,
    emergencyContact: json['emergencyContact'] as String?,
    emergencyPhone: json['emergencyPhone'] as String?,
    healthNumber: json['healthNumber'] as String?,
    notes: json['notes'] as String?,
  );

  Map<String, String?> toJson() => {
    'bloodType': bloodType,
    'allergies': allergies,
    'conditions': conditions,
    'doctor': doctor,
    'doctorPhone': doctorPhone,
    'emergencyContact': emergencyContact,
    'emergencyPhone': emergencyPhone,
    'healthNumber': healthNumber,
    'notes': notes,
  };
}

/// Um medicamento, com as horas do dia ("08:00") entre duas datas.
class MedicationInfo {
  const MedicationInfo({
    required this.id,
    required this.userId,
    required this.name,
    required this.dose,
    required this.times,
    required this.startDate,
    required this.endDate,
    required this.notes,
  });

  final String id;
  final String userId;
  final String name;
  final String? dose;
  final List<String> times;
  final DateTime startDate;
  final DateTime? endDate;
  final String? notes;

  factory MedicationInfo.fromJson(Map<String, dynamic> json) => MedicationInfo(
    id: json['id'] as String,
    userId: json['userId'] as String,
    name: json['name'] as String,
    dose: json['dose'] as String?,
    times: [for (final t in json['times'] as List) t as String],
    startDate: DateTime.parse(json['startDate'] as String),
    endDate: json['endDate'] == null ? null : DateTime.parse(json['endDate'] as String),
    notes: json['notes'] as String?,
  );
}

/// Uma toma de um dia ("já tomou?").
class DoseInfo {
  const DoseInfo({
    required this.medicationId,
    required this.userId,
    required this.name,
    required this.dose,
    required this.date,
    required this.time,
    required this.takenAt,
    required this.takenByUserId,
  });

  final String medicationId;
  final String userId;
  final String name;
  final String? dose;
  final DateTime date;
  final String time;
  final DateTime? takenAt;
  final String? takenByUserId;

  bool get taken => takenAt != null;

  /// "Xarope (5 ml)".
  String get label => dose == null ? name : '$name ($dose)';

  factory DoseInfo.fromJson(Map<String, dynamic> json) => DoseInfo(
    medicationId: json['medicationId'] as String,
    userId: json['userId'] as String,
    name: json['name'] as String,
    dose: json['dose'] as String?,
    date: DateTime.parse(json['date'] as String),
    time: json['time'] as String,
    takenAt: json['takenAt'] == null ? null : DateTime.parse(json['takenAt'] as String),
    takenByUserId: json['takenByUserId'] as String?,
  );

  /// O caminho da toma ("…/doses/2026-11-10/08:00").
  String get path => '$medicationId/doses/${apiDate(date)}/$time';
}

/// A saúde de uma pessoa, como a vê quem pede.
class PersonHealth {
  const PersonHealth({
    required this.userId,
    required this.card,
    required this.sharedWithAdults,
    required this.canEdit,
    required this.medications,
    required this.today,
  });

  final String userId;
  final HealthCard? card;
  final bool sharedWithAdults;
  final bool canEdit;
  final List<MedicationInfo> medications;
  final List<DoseInfo> today;

  factory PersonHealth.fromJson(Map<String, dynamic> json) => PersonHealth(
    userId: json['userId'] as String,
    card: json['card'] == null ? null : HealthCard.fromJson(json['card'] as Map<String, dynamic>),
    sharedWithAdults: json['sharedWithAdults'] as bool? ?? false,
    canEdit: json['canEdit'] as bool? ?? false,
    medications: [for (final m in json['medications'] as List) MedicationInfo.fromJson(m as Map<String, dynamic>)],
    today: [for (final d in json['today'] as List) DoseInfo.fromJson(d as Map<String, dynamic>)],
  );
}
