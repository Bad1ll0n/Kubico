import 'models.dart';

/// Um calendário de fora que a casa segue (a escola, o clube): só para ver.
class OutsideCalendar {
  const OutsideCalendar({
    required this.id,
    required this.name,
    this.memberUserId,
    this.visibility = EventVisibility.household,
    this.canEdit = false,
    this.canHide = false,
    this.readAt,
    this.failingSince,
    this.unsupported = 0,
  });

  final String id;
  final String name;

  /// De quem são; null: da casa toda.
  final String? memberUserId;
  final EventVisibility visibility;
  final bool canEdit;

  /// Só quem o juntou o pode mostrar só como ocupado, ou a mais ninguém.
  final bool canHide;
  final DateTime? readAt;

  /// Desde quando não se consegue ler; null se está tudo bem.
  final DateTime? failingSince;

  /// Quantos eventos se repetem de uma forma que o Kubico não mostra (só aparece o primeiro dia).
  final int unsupported;

  factory OutsideCalendar.fromJson(Map<String, dynamic> json) => OutsideCalendar(
    id: json['id'] as String,
    name: json['name'] as String,
    memberUserId: json['memberUserId'] as String?,
    visibility: EventVisibility.values.firstWhere((v) => v.apiValue == json['visibility']),
    canEdit: json['canEdit'] as bool? ?? false,
    canHide: json['canHide'] as bool? ?? false,
    readAt: json['readAt'] == null ? null : DateTime.parse(json['readAt'] as String).toLocal(),
    failingSince: json['failingSince'] == null ? null : DateTime.parse(json['failingSince'] as String).toLocal(),
    unsupported: json['unsupported'] as int? ?? 0,
  );
}

/// O que há num dia num calendário de fora.
class OutsideEvent {
  const OutsideEvent({
    required this.title,
    this.location,
    this.startsAt,
    this.endsAt,
    this.startDate,
    this.endDate,
    this.userId,
    this.calendar,
    this.isBusy = false,
  });

  final String title;
  final String? location;
  final DateTime? startsAt;
  final DateTime? endsAt;

  /// Nos de dia inteiro.
  final DateTime? startDate;
  final DateTime? endDate;

  /// De quem é; null: da casa toda.
  final String? userId;

  /// O nome do calendário (null quando só se vê que está ocupado).
  final String? calendar;
  final bool isBusy;

  bool occursOn(DateTime day) {
    final (start, next) = (DateTime(day.year, day.month, day.day), DateTime(day.year, day.month, day.day + 1));
    if (startDate case final first?) return !first.isAfter(start) && !(endDate ?? first).isBefore(start);
    return startsAt!.isBefore(next) && (endsAt!.isAfter(start) || !startsAt!.isBefore(start));
  }

  factory OutsideEvent.fromJson(Map<String, dynamic> json) {
    DateTime? at(String key) => json[key] == null ? null : DateTime.parse(json[key] as String).toLocal();
    return OutsideEvent(
      title: json['title'] as String,
      location: json['location'] as String?,
      startsAt: at('startsAt'),
      endsAt: at('endsAt'),
      startDate: at('startDate'),
      endDate: at('endDate'),
      userId: json['userId'] as String?,
      calendar: json['calendar'] as String?,
      isBusy: json['isBusy'] as bool? ?? false,
    );
  }
}
