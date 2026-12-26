import '../l10n/strings.dart';
import 'models.dart';

/// Os assuntos da casa que alguém pode ter por inteiro; [other] são os que a família escreve.
enum ResponsibilityTopic {
  school('School', 'Escola', 'Horários, testes e o que é preciso levar'),
  health('Health', 'Saúde', 'Consultas, vacinas e medicamentos das crianças'),
  bills('Bills', 'Contas', 'Pagamentos, mesadas e IRS'),
  food('Food', 'Refeições e compras', 'Pensar no que se come e no que falta'),
  home('Home', 'Casa e documentos', 'Manutenções, garantias e papéis a renovar'),
  car('Car', 'Carro', 'Inspeção, IUC e revisões'),
  pets('Pets', 'Animais', 'Vacinas, veterinário e ração'),
  other('Other', 'Outro assunto', '');

  const ResponsibilityTopic(this.apiValue, this._label, this._about);

  final String apiValue;
  final String _label;
  final String _about;

  String get label => _label.tr;

  /// O que o assunto inclui.
  String get about => _about.isEmpty ? '' : _about.tr;

  /// Se uma criança ou um convidado também o pode ter.
  bool get anyone => this == pets || this == food || this == other;

  static ResponsibilityTopic? fromApi(Object? value) => values.where((t) => t.apiValue == value).firstOrNull;
}

class Responsibility {
  const Responsibility({
    required this.topic,
    this.id,
    this.title,
    this.userId,
    this.ownerGetsAlerts,
    this.isRelevant = true,
  });

  final ResponsibilityTopic topic;

  /// Só nos assuntos que a família escreveu.
  final String? id;
  final String? title;

  /// Quem trata dele; null se ainda não é de ninguém.
  final String? userId;

  /// Se os avisos vão só para quem trata dele; null nos assuntos sem avisos.
  final bool? ownerGetsAlerts;

  /// A casa ainda não tem nada disto (sem animais, sem carro).
  final bool isRelevant;

  String get name => title ?? topic.label;

  static Responsibility? fromJson(Map<String, dynamic> json) => switch (ResponsibilityTopic.fromApi(json['topic'])) {
    null => null,
    final topic => Responsibility(
      topic: topic,
      id: json['id'] as String?,
      title: json['title'] as String?,
      userId: json['userId'] as String?,
      ownerGetsAlerts: json['ownerGetsAlerts'] as bool?,
      isRelevant: json['isRelevant'] as bool? ?? true,
    ),
  };
}

/// O que uma pessoa leva: quantos assuntos e quantas tarefas fez nos últimos 30 dias (null para quem não as vê).
typedef FamilyLoad = ({String userId, int topics, int? choresDone});

class Responsibilities {
  const Responsibilities({required this.topics, required this.people});

  final List<Responsibility> topics;
  final List<FamilyLoad> people;

  factory Responsibilities.fromJson(Map<String, dynamic> json) => Responsibilities(
    topics: [for (final t in json['topics'] as List) ?Responsibility.fromJson(t as Map<String, dynamic>)],
    people: [
      for (final p in json['people'] as List)
        (userId: p['userId'] as String, topics: p['topics'] as int, choresDone: p['choresDone'] as int?),
    ],
  );
}

/// O que ficou de uma reunião da semana.
class MeetingRecord {
  const MeetingRecord({required this.weekOf, this.notes});

  final DateTime weekOf;
  final String? notes;

  static MeetingRecord? fromJson(Object? json) => json == null
      ? null
      : MeetingRecord(
          weekOf: DateTime.parse((json as Map<String, dynamic>)['weekOf'] as String),
          notes: json['notes'] as String?,
        );
}

/// O dia da semana (1 = segunda) e a hora do lembrete da reunião.
typedef MeetingReminder = ({int weekday, int hour, int minute});

/// Tudo o que se vê na reunião da semana, de [from] (hoje) a [to] (domingo). As áreas que a pessoa não vê vêm a null.
class WeeklyMeeting {
  const WeeklyMeeting({
    required this.weekOf,
    required this.from,
    required this.to,
    this.reminder,
    this.done,
    this.previous,
    this.choresDone,
    this.chores,
    this.calendar,
    this.meals,
    this.payments,
    this.responsibilities,
  });

  final DateTime weekOf;
  final DateTime from;
  final DateTime to;
  final MeetingReminder? reminder;

  /// Esta reunião, se já se fez, e a anterior.
  final MeetingRecord? done;
  final MeetingRecord? previous;

  /// Tarefas feitas pela casa nos últimos 7 dias.
  final int? choresDone;
  final List<Chore>? chores;
  final CalendarRange? calendar;
  final List<MealPlanEntry>? meals;
  final List<DuePayment>? payments;
  final Responsibilities? responsibilities;

  static const _days = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

  static String weekdayToApi(int weekday) => _days[weekday % 7];

  static MeetingReminder? _reminder(Object? day, Object? at) {
    final index = _days.indexOf('$day');
    if (index < 0 || at is! String) return null;
    final [hour, minute, ...] = at.split(':');
    return (weekday: index == 0 ? 7 : index, hour: int.parse(hour), minute: int.parse(minute));
  }

  factory WeeklyMeeting.fromJson(Map<String, dynamic> json) {
    List<T>? list<T>(String key, T Function(Map<String, dynamic>) read) => switch (json[key]) {
      final List<dynamic> items => [for (final i in items) read(i as Map<String, dynamic>)],
      _ => null,
    };
    return WeeklyMeeting(
      weekOf: DateTime.parse(json['weekOf'] as String),
      from: DateTime.parse(json['from'] as String),
      to: DateTime.parse(json['to'] as String),
      reminder: _reminder(json['remindOn'], json['remindAt']),
      done: MeetingRecord.fromJson(json['done']),
      previous: MeetingRecord.fromJson(json['previous']),
      choresDone: json['choresDone'] as int?,
      chores: list('chores', Chore.fromJson),
      calendar: switch (json['calendar']) {
        final Map<String, dynamic> c => CalendarRange.fromJson(c),
        _ => null,
      },
      meals: list('meals', MealPlanEntry.fromJson),
      payments: list('payments', DuePayment.fromJson),
      responsibilities: switch (json['responsibilities']) {
        final Map<String, dynamic> r => Responsibilities.fromJson(r),
        _ => null,
      },
    );
  }
}
