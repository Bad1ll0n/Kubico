import '../api/models.dart';
import '../l10n/strings.dart';
import 'dates_pt.dart';

/// "sáb 14/11, 18:00 às 23:00", ou com os dois dias se passa para outro.
String describeStay(CareStay stay) {
  String day(DateTime d) => '${weekdayShortNames[d.weekday - 1]} ${formatDayMonthShort(d)}';
  final (a, b) = (stay.startsAt, stay.endsAt);
  final same = a.year == b.year && a.month == b.month && a.day == b.day;
  return same
      ? '${day(a)}, ${formatTime(a)} às ${formatTime(b)}'.tr
      : '${day(a)} às ${formatTime(a)} até ${day(b)} às ${formatTime(b)}'.tr;
}

/// Quando, onde e de que calendário é algo que vem de fora.
String describeOutside(OutsideEvent event, {String? who}) => [
  if (event.startsAt case final start?) '${formatTime(start)}–${formatTime(event.endsAt!)}' else 'Dia todo'.tr,
  ?who,
  ?event.location,
  ?event.calendar,
].join(' · ');

/// "Rita e Tomás", "Rita, Tomás e Ana".
String joinNames(List<String> names) =>
    names.length < 2 ? names.join() : '${names.take(names.length - 1).join(', ')} ${'e'.tr} ${names.last}';

/// O que se diz de um compromisso: quem leva e quem vai buscar primeiro, que é o que mais falta faz.
String describeCareEvent(CareEvent event, String? Function(String? userId) nameOf) => [
  if (event.userIds.isNotEmpty) joinNames([for (final u in event.userIds) ?nameOf(u)]),
  if (nameOf(event.dropOffUserId) case final who?) 'leva $who'.tr,
  if (nameOf(event.pickUpUserId) case final who?) 'vai buscar $who'.tr,
  ?event.location,
  ?event.notes,
].where((t) => t.isNotEmpty).join(' · ');

/// Sem nada na ficha de saúde não se sabe se há alergias.
String get noAllergiesNoted => 'Não está nada escrito. Na dúvida, pergunta aos pais.'.tr;

/// A folha em texto, para mandar a quem não tem conta (por mensagem) ou para imprimir.
String careSheetText(CareSheet sheet, String? Function(String? userId) nameOf) {
  final lines = <String>[];
  void title(String text) => lines.addAll(['', text.toUpperCase()]);
  void line(String label, String? value) {
    if (value != null && value.isNotEmpty) lines.add('$label: $value');
  }

  final names = joinNames([for (final c in sheet.children) c.name]);
  lines.add('${sheet.stay.caregiverName} fica com: $names'.tr);
  lines.add(describeStay(sheet.stay));
  if (sheet.stay.notes case final notes?) lines.addAll(['', notes]);

  title('Contactos'.tr);
  for (final c in [...sheet.info.contacts, ...emergencyNumbers]) {
    line(c.name, c.phone);
  }
  line('Morada'.tr, sheet.info.address);

  for (final child in sheet.children) {
    title(child.name);
    final health = child.health;
    line('Alergias'.tr, health?.allergies ?? noAllergiesNoted);
    line('Doenças e cuidados'.tr, health?.conditions);
    for (final m in child.medications) {
      line(
        'Medicamento'.tr,
        [m.dose == null ? m.name : '${m.name} (${m.dose})', m.times.join(', '), ?m.notes].join(' · '),
      );
    }
    line('Médico'.tr, [?health?.doctor, ?health?.doctorPhone].join(' · '));
    line('Contacto de emergência'.tr, [?health?.emergencyContact, ?health?.emergencyPhone].join(' · '));
    line('Número de utente'.tr, health?.healthNumber);
    line('Notas de saúde'.tr, health?.notes);
    line('É bom saber'.tr, child.notes);
    for (final r in child.routines) {
      line(r.title, [...r.steps, ?r.notes].join(', '));
      if (r.steps.isEmpty && r.notes == null) lines.add(r.title);
    }
    line('Escola'.tr, [?child.school, ?child.schoolPhone].join(' · '));
  }

  for (final day in sheet.days.where((d) => !d.isEmpty)) {
    title(formatLongDate(day.date));
    for (final s in day.school) {
      line('Escola'.tr, '${nameOf(s.userId) ?? ''} ${s.start}–${s.end}');
    }
    for (final e in day.events) {
      final time = e.startsAt == null ? 'Dia todo'.tr : '${formatTime(e.startsAt!)}–${formatTime(e.endsAt!)}';
      lines.add([time, e.title, describeCareEvent(e, nameOf)].where((t) => t.isNotEmpty).join(' · '));
    }
    for (final d in day.doses) {
      lines.add('${d.time} · ${nameOf(d.userId) ?? ''}: ${d.label}');
    }
    for (final m in day.meals) {
      line(m.slot.label, m.text);
    }
  }

  if (sheet.info.house case final house?) {
    title('A casa'.tr);
    lines.add(house);
  }
  return lines.join('\n');
}
