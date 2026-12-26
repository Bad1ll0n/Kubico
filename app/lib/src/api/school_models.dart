import 'package:flutter/material.dart' show IconData, Icons;

import '../l10n/strings.dart';
import 'models.dart' show apiDate;

/// Os dias da semana como a API os escreve, de segunda (1) a domingo (7).
const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// A escola, a turma e os contactos (todos os campos opcionais).
class SchoolCard {
  const SchoolCard({
    this.school,
    this.className,
    this.teacher,
    this.teacherContact,
    this.schoolPhone,
    this.notes,
    this.pausedUntil,
  });

  final String? school;
  final String? className;
  final String? teacher;
  final String? teacherContact;
  final String? schoolPhone;
  final String? notes;

  /// De férias até este dia (inclusive): as aulas não aparecem no Hoje.
  final DateTime? pausedUntil;

  factory SchoolCard.fromJson(Map<String, dynamic> json) => SchoolCard(
    school: json['school'] as String?,
    className: json['className'] as String?,
    teacher: json['teacher'] as String?,
    teacherContact: json['teacherContact'] as String?,
    schoolPhone: json['schoolPhone'] as String?,
    notes: json['notes'] as String?,
    pausedUntil: json['pausedUntil'] == null ? null : DateTime.parse(json['pausedUntil'] as String),
  );

  Map<String, String?> toJson() => {
    'school': school,
    'className': className,
    'teacher': teacher,
    'teacherContact': teacherContact,
    'schoolPhone': schoolPhone,
    'notes': notes,
    'pausedUntil': pausedUntil == null ? null : apiDate(pausedUntil!),
  };
}

/// Uma aula do horário: o dia da semana (1 = segunda) e as horas ("08:30").
class SchoolLesson {
  const SchoolLesson({required this.weekday, required this.start, required this.end, required this.subject, this.room});

  final int weekday;
  final String start;
  final String end;
  final String subject;
  final String? room;

  factory SchoolLesson.fromJson(Map<String, dynamic> json) => SchoolLesson(
    weekday: _weekdays.indexOf(json['day'] as String) + 1,
    start: json['start'] as String,
    end: json['end'] as String,
    subject: json['subject'] as String,
    room: json['room'] as String?,
  );

  Map<String, String?> toJson() => {
    'day': _weekdays[weekday - 1],
    'start': start,
    'end': end,
    'subject': subject,
    'room': room,
  };
}

enum SchoolWorkKind {
  homework('Homework', 'Trabalho de casa', Icons.menu_book_rounded),
  test('Test', 'Teste', Icons.edit_note_rounded),
  bring('Bring', 'Levar para a escola', Icons.backpack_rounded);

  const SchoolWorkKind(this.wire, this._label, this.icon);

  final String wire;
  final String _label;
  final IconData icon;

  String get label => _label.tr;

  static SchoolWorkKind of(String? wire) => values.firstWhere((k) => k.wire == wire, orElse: () => homework);
}

/// Um trabalho de casa, um teste ou algo a levar, com o dia para que é.
class SchoolWork {
  const SchoolWork({
    required this.id,
    required this.userId,
    required this.kind,
    required this.title,
    required this.dueDate,
    required this.createdByUserId,
    this.subject,
    this.notes,
    this.result,
    this.doneAt,
  });

  final String id;
  final String userId;
  final SchoolWorkKind kind;
  final String? subject;
  final String title;
  final DateTime dueDate;
  final String? notes;

  /// A nota, num teste.
  final String? result;
  final DateTime? doneAt;
  final String createdByUserId;

  bool get done => doneAt != null;

  /// "Matemática: ficha 3".
  String get label => subject == null ? title : '$subject: $title';

  /// Se ainda está por fazer em [today] (um teste que já passou deixa de estar).
  bool isPending(DateTime today) => !done && (kind != SchoolWorkKind.test || !dueDate.isBefore(today));

  factory SchoolWork.fromJson(Map<String, dynamic> json) => SchoolWork(
    id: json['id'] as String,
    userId: json['userId'] as String,
    kind: SchoolWorkKind.of(json['kind'] as String?),
    subject: json['subject'] as String?,
    title: json['title'] as String,
    dueDate: DateTime.parse(json['dueDate'] as String),
    notes: json['notes'] as String?,
    result: json['result'] as String?,
    doneAt: json['doneAt'] == null ? null : DateTime.parse(json['doneAt'] as String),
    createdByUserId: json['createdByUserId'] as String,
  );
}

/// A escola de uma pessoa, como a vê quem pede (no Hoje, só as aulas de hoje e o que falta fazer).
class Student {
  const Student({required this.userId, required this.lessons, required this.work, this.canEdit = false, this.card});

  final String userId;
  final bool canEdit;
  final SchoolCard? card;
  final List<SchoolLesson> lessons;
  final List<SchoolWork> work;

  bool get isEmpty => card == null && lessons.isEmpty && work.isEmpty;

  factory Student.fromJson(Map<String, dynamic> json) => Student(
    userId: json['userId'] as String,
    canEdit: json['canEdit'] as bool? ?? false,
    card: json['card'] == null ? null : SchoolCard.fromJson(json['card'] as Map<String, dynamic>),
    lessons: [for (final l in json['lessons'] as List) SchoolLesson.fromJson(l as Map<String, dynamic>)],
    work: [for (final w in json['work'] as List) SchoolWork.fromJson(w as Map<String, dynamic>)],
  );
}
