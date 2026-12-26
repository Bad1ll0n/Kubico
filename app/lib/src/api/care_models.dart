import '../l10n/strings.dart';
import 'models.dart';

/// Alguém a quem ligar primeiro (os pais, a vizinha).
class CareContact {
  const CareContact(this.name, this.phone);

  final String name;
  final String phone;

  factory CareContact.fromJson(Map<String, dynamic> json) =>
      CareContact(json['name'] as String, json['phone'] as String);

  Map<String, String> toJson() => {'name': name, 'phone': phone};
}

/// O que é preciso saber da casa e das crianças e não está noutro sítio.
class CareInfo {
  const CareInfo({this.address, this.house, this.contacts = const [], this.children = const {}});

  final String? address;
  final String? house;
  final List<CareContact> contacts;

  /// Por criança: a que horas se deita, o que come, o que a acalma.
  final Map<String, String> children;

  bool get isEmpty => address == null && house == null && contacts.isEmpty && children.isEmpty;

  factory CareInfo.fromJson(Map<String, dynamic> json) => CareInfo(
    address: json['address'] as String?,
    house: json['house'] as String?,
    contacts: [for (final c in json['contacts'] as List? ?? const []) CareContact.fromJson(c as Map<String, dynamic>)],
    children: {
      for (final c in json['children'] as List? ?? const [])
        (c as Map<String, dynamic>)['userId'] as String: c['text'] as String? ?? '',
    },
  );

  Map<String, Object?> toJson() => {
    'address': address,
    'house': house,
    'contacts': [for (final c in contacts) c.toJson()],
    'children': [
      for (final c in children.entries) {'userId': c.key, 'text': c.value},
    ],
  };
}

/// Quem fica com as crianças, de quando a quando.
class CareStay {
  const CareStay({
    required this.id,
    required this.caregiverName,
    required this.startsAt,
    required this.endsAt,
    required this.childIds,
    this.caregiverUserId,
    this.notes,
    this.isOpen = false,
  });

  final String id;

  /// Null se quem fica não está na casa.
  final String? caregiverUserId;
  final String caregiverName;
  final DateTime startsAt;
  final DateTime endsAt;
  final List<String> childIds;
  final String? notes;

  /// Se a folha já se abre (quem fica vê-a desde a véspera).
  final bool isOpen;

  factory CareStay.fromJson(Map<String, dynamic> json) => CareStay(
    id: json['id'] as String,
    caregiverUserId: json['caregiverUserId'] as String?,
    caregiverName: json['caregiverName'] as String,
    startsAt: DateTime.parse(json['startsAt'] as String).toLocal(),
    endsAt: DateTime.parse(json['endsAt'] as String).toLocal(),
    childIds: [for (final c in json['childIds'] as List) c as String],
    notes: json['notes'] as String?,
    isOpen: json['isOpen'] as bool? ?? false,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'caregiverUserId': caregiverUserId,
    'caregiverName': caregiverUserId == null ? caregiverName : null,
    'startsAt': startsAt.toUtc().toIso8601String(),
    'endsAt': endsAt.toUtc().toIso8601String(),
    'childIds': childIds,
    'notes': notes,
  };
}

/// As marcações que esta pessoa vê; [info] só para os adultos.
class Care {
  const Care({required this.stays, this.info});

  final List<CareStay> stays;
  final CareInfo? info;

  factory Care.fromJson(Map<String, dynamic> json) => Care(
    info: json['info'] == null ? null : CareInfo.fromJson(json['info'] as Map<String, dynamic>),
    stays: [for (final s in json['stays'] as List) CareStay.fromJson(s as Map<String, dynamic>)],
  );
}

class CareRoutine {
  const CareRoutine({required this.title, required this.timeOfDay, this.steps = const [], this.notes});

  final String title;
  final ChoreTimeOfDay timeOfDay;
  final List<String> steps;
  final String? notes;

  factory CareRoutine.fromJson(Map<String, dynamic> json) => CareRoutine(
    title: json['title'] as String,
    timeOfDay: ChoreTimeOfDay.fromApi(json['timeOfDay']),
    steps: [for (final s in json['steps'] as List? ?? const []) s as String],
    notes: json['notes'] as String?,
  );
}

class CareChild {
  const CareChild({
    required this.userId,
    required this.name,
    this.notes,
    this.health,
    this.medications = const [],
    this.school,
    this.schoolPhone,
    this.routines = const [],
  });

  final String userId;
  final String name;
  final String? notes;
  final HealthCard? health;
  final List<MedicationInfo> medications;
  final String? school;
  final String? schoolPhone;
  final List<CareRoutine> routines;

  factory CareChild.fromJson(Map<String, dynamic> json) => CareChild(
    userId: json['userId'] as String,
    name: json['name'] as String,
    notes: json['notes'] as String?,
    health: json['health'] == null ? null : HealthCard.fromJson(json['health'] as Map<String, dynamic>),
    medications: [
      for (final m in json['medications'] as List? ?? const []) MedicationInfo.fromJson(m as Map<String, dynamic>),
    ],
    school: json['school'] as String?,
    schoolPhone: json['schoolPhone'] as String?,
    routines: [for (final r in json['routines'] as List? ?? const []) CareRoutine.fromJson(r as Map<String, dynamic>)],
  );
}

class CareEvent {
  const CareEvent({
    required this.title,
    this.location,
    this.notes,
    this.startsAt,
    this.endsAt,
    this.userIds = const [],
    this.dropOffUserId,
    this.pickUpUserId,
  });

  final String title;
  final String? location;
  final String? notes;

  /// Null nos de dia inteiro.
  final DateTime? startsAt;
  final DateTime? endsAt;
  final List<String> userIds;
  final String? dropOffUserId;
  final String? pickUpUserId;

  factory CareEvent.fromJson(Map<String, dynamic> json) => CareEvent(
    title: json['title'] as String,
    location: json['location'] as String?,
    notes: json['notes'] as String?,
    startsAt: json['startsAt'] == null ? null : DateTime.parse(json['startsAt'] as String).toLocal(),
    endsAt: json['endsAt'] == null ? null : DateTime.parse(json['endsAt'] as String).toLocal(),
    userIds: [for (final u in json['userIds'] as List? ?? const []) u as String],
    dropOffUserId: json['dropOffUserId'] as String?,
    pickUpUserId: json['pickUpUserId'] as String?,
  );
}

/// Um dia da folha: a escola, os compromissos, as tomas e as refeições.
class CareDay {
  const CareDay({
    required this.date,
    this.events = const [],
    this.school = const [],
    this.doses = const [],
    this.meals = const [],
  });

  final DateTime date;
  final List<CareEvent> events;
  final List<({String userId, String start, String end})> school;
  final List<DoseInfo> doses;
  final List<({MealSlot slot, String text})> meals;

  bool get isEmpty => events.isEmpty && school.isEmpty && doses.isEmpty && meals.isEmpty;

  factory CareDay.fromJson(Map<String, dynamic> json) => CareDay(
    date: DateTime.parse(json['date'] as String),
    events: [for (final e in json['events'] as List? ?? const []) CareEvent.fromJson(e as Map<String, dynamic>)],
    school: [
      for (final s in json['school'] as List? ?? const [])
        (userId: (s as Map<String, dynamic>)['userId'] as String, start: s['start'] as String, end: s['end'] as String),
    ],
    doses: [for (final d in json['doses'] as List? ?? const []) DoseInfo.fromJson(d as Map<String, dynamic>)],
    meals: [
      for (final m in json['meals'] as List? ?? const [])
        (slot: MealSlot.fromApi((m as Map<String, dynamic>)['slot']), text: m['text'] as String),
    ],
  );
}

/// A folha: tudo o que quem fica com as crianças precisa de saber.
class CareSheet {
  const CareSheet({required this.stay, required this.info, required this.children, required this.days});

  final CareStay stay;
  final CareInfo info;
  final List<CareChild> children;
  final List<CareDay> days;

  factory CareSheet.fromJson(Map<String, dynamic> json) => CareSheet(
    stay: CareStay.fromJson(json['stay'] as Map<String, dynamic>),
    info: CareInfo.fromJson(json['info'] as Map<String, dynamic>),
    children: [for (final c in json['children'] as List) CareChild.fromJson(c as Map<String, dynamic>)],
    days: [for (final d in json['days'] as List) CareDay.fromJson(d as Map<String, dynamic>)],
  );
}

/// Os números que servem em qualquer casa (Portugal).
List<CareContact> get emergencyNumbers => [
  CareContact('Emergência'.tr, '112'),
  CareContact('SNS 24 (dúvidas de saúde)'.tr, '808 24 24 24'),
  CareContact('Intoxicações (CIAV)'.tr, '800 250 250'),
];
