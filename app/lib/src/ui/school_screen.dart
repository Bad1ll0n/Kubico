import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../session/session_controller.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'dates_pt.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'theme.dart';

class _SchoolData {
  _SchoolData(this.details, this.students);

  final HouseholdDetails details;
  final List<Student> students;
}

/// A escola: o que há para fazer (trabalhos, testes, coisas a levar), o horário e os contactos. Os adultos veem e
/// mudam a das crianças; cada um vê a sua; as crianças juntam trabalhos e marcam o que fizeram.
class SchoolScreen extends StatefulWidget {
  const SchoolScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<SchoolScreen> createState() => _SchoolScreenState();
}

class _SchoolScreenState extends State<SchoolScreen> {
  late final LiveLoader<_SchoolData> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is SchoolChanged || event is MembersChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final (details, students) = await (api.getHousehold(_id), api.getSchool(_id)).wait;
      return _SchoolData(details, students);
    },
  );

  /// Um adulto sem nada na escola só vê a sua se pedir ("Também estudo").
  bool _showMine = false;

  ApiClient get _api => context.read<ApiClient>();

  String get _id => widget.household.id;

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// O próximo dia de escola: de segunda a sexta, e ao sábado só com aulas (à sexta, "amanhã" não servia).
  static DateTime _nextSchoolDay(Student student, DateTime today) {
    final days = {1, 2, 3, 4, 5, for (final l in student.lessons) l.weekday};
    return [for (var n = 1; n <= 7; n++) DateTime(today.year, today.month, today.day + n)]
        .firstWhere((d) => days.contains(d.weekday));
  }

  Future<void> _editWork(Student student, SchoolWork? work, DateTime today) async {
    final result = await showModalBottomSheet<_WorkResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WorkSheet(
        work: work,
        today: today,
        firstDue: _nextSchoolDay(student, today),
        subjects: {for (final l in student.lessons) l.subject}.toList()..sort(),
      ),
    );
    switch (result) {
      case null:
        return;
      case _DeleteWork():
        await _run(() => _api.deleteSchoolWork(_id, work!.id));
      case _SaveWork():
        await _run(
          () => _api.saveSchoolWork(
            _id,
            student.userId,
            id: work?.id ?? newItemId(),
            isNew: work == null,
            kind: result.kind,
            title: result.title,
            subject: result.subject,
            dueDate: result.dueDate,
            notes: result.notes,
            result: result.result,
          ),
        );
    }
  }

  Future<void> _editCard(Student student, String name) async {
    final card = await showModalBottomSheet<SchoolCard>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _CardSheet(name: name, card: student.card ?? const SchoolCard()),
    );
    if (card != null) await _run(() => _api.saveSchoolCard(_id, student.userId, card));
  }

  Future<void> _editTimetable(Student student, String name) async {
    final lessons = await Navigator.of(context).push<List<SchoolLesson>>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => TimetableEditor(name: name, lessons: student.lessons),
      ),
    );
    if (lessons != null) await _run(() => _api.saveTimetable(_id, student.userId, lessons));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Escola'.tr)),
    body: LiveLoaderView(loader: _loader, builder: _content),
  );

  Widget _content(BuildContext context, _SchoolData data) {
    final me = context.read<SessionController>().user?.id;
    final isChild = widget.household.role == HouseholdRole.child;
    final today = data.details.todayAt(clock.now());
    final mine = data.students.where((s) => s.userId == me && (isChild || _showMine || !s.isEmpty)).toList();
    final others = data.students.where((s) => s.userId != me).toList();
    return ListView(
      padding: readablePadding(context, bottom: 24),
      children: [
        if (mine.isEmpty && others.isEmpty)
          StateView(
            icon: Icons.school_rounded,
            title: 'Ninguém na escola, por agora.'.tr,
            message: 'Junta o perfil de uma criança em "Membros e convites" e a escola dela aparece aqui.'.tr,
            inList: true,
          ),
        // As crianças primeiro: é para elas que um adulto vem cá.
        for (final s in [...others, ...mine]) _student(data, s, me, today),
        if (mine.isEmpty && !isChild)
          TextButton.icon(
            onPressed: () => setState(() => _showMine = true),
            icon: const Icon(Icons.school_rounded),
            label: Text('Também estudo'.tr),
          ),
      ],
    );
  }

  Widget _student(_SchoolData data, Student student, String? me, DateTime today) {
    final theme = Theme.of(context);
    final member = data.details.member(student.userId);
    final isMe = student.userId == me;
    final name = member?.displayName ?? '';
    final card = student.card;
    final pending = student.work.where((w) => w.isPending(today)).toList();
    final past = student.work.where((w) => !w.isPending(today)).toList().reversed.toList();
    final paused = card?.pausedUntil != null && !card!.pausedUntil!.isBefore(today);
    final where = [?card?.school, ?card?.className].join(' · ');
    return Card(
      key: ValueKey('student-${student.userId}'),
      margin: const EdgeInsets.only(bottom: KubicoSpace.s16),
      child: Padding(
        padding: const EdgeInsets.all(KubicoSpace.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (member != null)
                  MemberAvatar(
                    name: member.displayName,
                    color: member.color,
                    emoji: member.avatar,
                    photo: member.photo,
                    size: 40,
                  ),
                const SizedBox(width: KubicoSpace.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(isMe ? 'A minha escola'.tr : name, style: theme.textTheme.titleLarge),
                      if (where.isNotEmpty)
                        Text(
                          where,
                          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: KubicoSpace.s12),
            Text('Para fazer'.tr, style: theme.textTheme.titleMedium),
            if (pending.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s4),
                child: Text('Nada por fazer.'.tr, style: theme.textTheme.bodyMedium),
              ),
            for (final w in pending) _work(student, w, me, today),
            TextButton.icon(
              onPressed: () => _editWork(student, null, today),
              icon: const Icon(Icons.add_rounded),
              label: Text('Juntar trabalho ou teste'.tr),
            ),
            if (past.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                shape: const Border(),
                title: Text('Feito e testes passados'.tr, style: theme.textTheme.titleMedium),
                children: [for (final w in past) _work(student, w, me, today)],
              ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              expandedAlignment: Alignment.centerLeft,
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              title: Text('Horário'.tr, style: theme.textTheme.titleMedium),
              subtitle: paused ? Text('De férias até ${formatDayMonth(card.pausedUntil!)}'.tr) : null,
              children: [
                if (student.lessons.isEmpty) Text('Ainda sem horário.'.tr, style: theme.textTheme.bodyMedium),
                for (var day = 1; day <= 7; day++)
                  if (student.lessons.where((l) => l.weekday == day).toList() case final lessons
                      when lessons.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: KubicoSpace.s8),
                      child: Text(capitalize(weekdayName(day)), style: theme.textTheme.titleSmall),
                    ),
                    for (final l in lessons) _LessonLine(l),
                  ],
                if (student.canEdit)
                  TextButton.icon(
                    onPressed: () => _editTimetable(student, name),
                    icon: const Icon(Icons.edit_calendar_rounded),
                    label: Text('Mudar o horário'.tr),
                  ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              expandedAlignment: Alignment.centerLeft,
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              title: Text('Contactos da escola'.tr, style: theme.textTheme.titleMedium),
              children: [
                if (card?.teacher case final v?) _Fact('Professor ou diretor de turma'.tr, v),
                if (card?.teacherContact case final v?) ...[_Fact('Contacto'.tr, v), CallButton(v)],
                if (card?.schoolPhone case final v?) ...[_Fact('Telefone da escola'.tr, v), CallButton(v)],
                if (card?.notes case final v?) _Fact('Notas'.tr, v),
                if (card?.teacher == null &&
                    card?.teacherContact == null &&
                    card?.schoolPhone == null &&
                    card?.notes == null)
                  Text('Ainda sem contactos.'.tr, style: theme.textTheme.bodyMedium),
                if (student.canEdit)
                  TextButton.icon(
                    onPressed: () => _editCard(student, name),
                    icon: const Icon(Icons.edit_rounded),
                    label: Text('Mudar escola e contactos'.tr),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _work(Student student, SchoolWork w, String? me, DateTime today) {
    final canChange = student.canEdit || w.createdByUserId == me;
    final late = w.dueDate.isBefore(today) && w.isPending(today);
    return WindowCheckTheme(
      child: CheckboxListTile(
        checkboxScaleFactor: WindowCheckTheme.scale,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: w.done,
        title: Text(w.label),
        subtitle: Text(
          [
            w.kind.label,
            describeSchoolDue(w.dueDate, today),
            if (w.result case final result?) 'nota: $result'.tr,
            ?w.notes,
          ].join(' · '),
          style: late ? TextStyle(color: context.kubico.warning) : null,
        ),
        secondary: canChange
            ? IconButton(
                tooltip: 'Mudar «${w.title}»'.tr,
                icon: const Icon(Icons.edit_rounded),
                onPressed: () => _editWork(student, w, today),
              )
            : null,
        onChanged: (done) => _run(() => _api.markSchoolWork(_id, w.id, done: done ?? false)),
      ),
    );
  }
}

class _LessonLine extends StatelessWidget {
  const _LessonLine(this.lesson);

  final SchoolLesson lesson;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s4),
    child: Text(['${lesson.start} – ${lesson.end}', lesson.subject, ?lesson.room].join(' · ')),
  );
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          // Para copiar o email ou o telefone.
          SelectableText(value, style: theme.textTheme.bodyLarge),
        ],
      ),
    );
  }
}

sealed class _WorkResult {
  const _WorkResult();
}

class _DeleteWork extends _WorkResult {
  const _DeleteWork();
}

class _SaveWork extends _WorkResult {
  const _SaveWork(this.kind, this.title, this.subject, this.dueDate, this.notes, this.result);

  final SchoolWorkKind kind;
  final String title;
  final String? subject;
  final DateTime dueDate;
  final String? notes;
  final String? result;
}

String? _textOf(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

/// Juntar ou mudar um trabalho, um teste ou algo a levar.
class _WorkSheet extends StatefulWidget {
  const _WorkSheet({required this.work, required this.today, required this.firstDue, required this.subjects});

  final SchoolWork? work;
  final DateTime today;

  /// O dia que um trabalho novo propõe.
  final DateTime firstDue;

  /// As disciplinas do horário, para escolher com um toque.
  final List<String> subjects;

  @override
  State<_WorkSheet> createState() => _WorkSheetState();
}

class _WorkSheetState extends State<_WorkSheet> {
  late SchoolWorkKind _kind = widget.work?.kind ?? SchoolWorkKind.homework;
  late final _title = TextEditingController(text: widget.work?.title ?? '');
  late final _subject = TextEditingController(text: widget.work?.subject ?? '');
  late final _notes = TextEditingController(text: widget.work?.notes ?? '');
  late final _result = TextEditingController(text: widget.work?.result ?? '');
  late DateTime _due = widget.work?.dueDate ?? widget.firstDue;
  String? _error;

  @override
  void dispose() {
    for (final c in [_title, _subject, _notes, _result]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDue() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _due,
      firstDate: DateTime(widget.today.year - 1, widget.today.month),
      lastDate: DateTime(widget.today.year + 2),
    );
    if (picked != null) setState(() => _due = picked);
  }

  void _save() {
    final title = _textOf(_title);
    if (title == null) {
      setState(() => _error = 'Diz o que é para fazer.'.tr);
      return;
    }
    Navigator.pop(
      context,
      _SaveWork(
        _kind,
        title,
        _textOf(_subject),
        _due,
        _textOf(_notes),
        _kind == SchoolWorkKind.test ? _textOf(_result) : null,
      ),
    );
  }

  Future<void> _delete() async {
    final sure = await confirmAction(
      context,
      'Apagar «${widget.work!.title}»?'.tr,
      'Isto não se pode desfazer.'.tr,
      'Apagar'.tr,
    );
    if (sure && mounted) Navigator.pop(context, const _DeleteWork());
  }

  @override
  Widget build(BuildContext context) => _SheetBody(
    title: widget.work == null ? 'Juntar trabalho ou teste'.tr : 'Mudar'.tr,
    onSave: _save,
    onDelete: widget.work == null ? null : _delete,
    children: [
      Wrap(
        spacing: KubicoSpace.s8,
        runSpacing: KubicoSpace.s8,
        children: [
          for (final k in SchoolWorkKind.values)
            ChoiceChip(
              avatar: Icon(k.icon),
              label: Text(k.label),
              selected: _kind == k,
              showCheckmark: false,
              onSelected: (_) => setState(() => _kind = k),
            ),
        ],
      ),
      const SizedBox(height: KubicoSpace.s12),
      TextField(
        controller: _title,
        maxLength: 200,
        buildCounter: quietCounter,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          labelText: 'O quê?'.tr,
          hintText: switch (_kind) {
            SchoolWorkKind.homework => 'Ficha 3, página 42…'.tr,
            SchoolWorkKind.test => 'Frações, verbos…'.tr,
            SchoolWorkKind.bring => 'Autorização assinada, cartolina…'.tr,
          },
          errorText: _error,
        ),
      ),
      TextField(
        controller: _subject,
        maxLength: 60,
        buildCounter: quietCounter,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: 'Disciplina (opcional)'.tr),
      ),
      if (widget.subjects.isNotEmpty)
        Wrap(
          spacing: KubicoSpace.s8,
          runSpacing: KubicoSpace.s8,
          children: [
            for (final s in widget.subjects)
              ActionChip(label: Text(s), onPressed: () => setState(() => _subject.text = s)),
          ],
        ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.event_rounded),
        title: Text(capitalize(describeSchoolDue(_due, widget.today))),
        trailing: const Icon(Icons.edit_rounded),
        onTap: _pickDue,
      ),
      if (_kind == SchoolWorkKind.test)
        TextField(
          controller: _result,
          maxLength: 20,
          buildCounter: quietCounter,
          decoration: InputDecoration(labelText: 'Nota (quando a souberes)'.tr),
        ),
      TextField(
        controller: _notes,
        maxLength: 1000,
        buildCounter: quietCounter,
        minLines: 1,
        maxLines: 4,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: 'Notas'.tr),
      ),
    ],
  );
}

/// A escola, a turma, os contactos e as férias.
class _CardSheet extends StatefulWidget {
  const _CardSheet({required this.name, required this.card});

  final String name;
  final SchoolCard card;

  @override
  State<_CardSheet> createState() => _CardSheetState();
}

class _CardSheetState extends State<_CardSheet> {
  late final _school = TextEditingController(text: widget.card.school ?? '');
  late final _class = TextEditingController(text: widget.card.className ?? '');
  late final _teacher = TextEditingController(text: widget.card.teacher ?? '');
  late final _contact = TextEditingController(text: widget.card.teacherContact ?? '');
  late final _phone = TextEditingController(text: widget.card.schoolPhone ?? '');
  late final _notes = TextEditingController(text: widget.card.notes ?? '');
  late DateTime? _pausedUntil = widget.card.pausedUntil;

  @override
  void dispose() {
    for (final c in [_school, _class, _teacher, _contact, _phone, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickPause() async {
    final now = clock.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _pausedUntil ?? DateTime(now.year, now.month, now.day + 14),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 2),
    );
    if (picked != null) setState(() => _pausedUntil = picked);
  }

  Widget _field(TextEditingController controller, String label, int max, {TextInputType? keyboard, int lines = 1}) =>
      TextField(
        controller: controller,
        maxLength: max,
        buildCounter: quietCounter,
        minLines: 1,
        maxLines: lines,
        keyboardType: keyboard,
        textCapitalization: keyboard == null ? TextCapitalization.sentences : TextCapitalization.none,
        decoration: InputDecoration(labelText: label),
      );

  @override
  Widget build(BuildContext context) => _SheetBody(
    title: 'Escola de ${widget.name}'.tr,
    onSave: () => Navigator.pop(
      context,
      SchoolCard(
        school: _textOf(_school),
        className: _textOf(_class),
        teacher: _textOf(_teacher),
        teacherContact: _textOf(_contact),
        schoolPhone: _textOf(_phone),
        notes: _textOf(_notes),
        pausedUntil: _pausedUntil,
      ),
    ),
    children: [
      _field(_school, 'Escola'.tr, 100),
      _field(_class, 'Turma'.tr, 40),
      _field(_teacher, 'Professor ou diretor de turma'.tr, 100),
      _field(_contact, 'Email ou telefone do professor'.tr, 200, keyboard: TextInputType.emailAddress),
      _field(_phone, 'Telefone da escola'.tr, 40, keyboard: TextInputType.phone),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.beach_access_rounded),
        title: Text(_pausedUntil == null ? 'Férias'.tr : 'De férias até ${formatDayMonth(_pausedUntil!)}'.tr),
        subtitle: Text('Até lá, as aulas não aparecem no Hoje.'.tr),
        trailing: _pausedUntil == null
            ? null
            : IconButton(
                tooltip: 'Acabar as férias'.tr,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => setState(() => _pausedUntil = null),
              ),
        onTap: _pickPause,
      ),
      _field(_notes, 'Notas'.tr, 1000, lines: 4),
    ],
  );
}

/// O horário da semana: junta-se aula a aula e grava-se tudo de uma vez.
class TimetableEditor extends StatefulWidget {
  const TimetableEditor({super.key, required this.name, required this.lessons});

  final String name;
  final List<SchoolLesson> lessons;

  @override
  State<TimetableEditor> createState() => _TimetableEditorState();
}

class _TimetableEditorState extends State<TimetableEditor> {
  late final _lessons = [...widget.lessons];
  bool _changed = false;

  List<SchoolLesson> _on(int day) =>
      _lessons.where((l) => l.weekday == day).toList()..sort((a, b) => a.start.compareTo(b.start));

  Future<void> _edit(int day, SchoolLesson? lesson) async {
    final before = _on(day);
    final result = await showModalBottomSheet<List<SchoolLesson>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _LessonSheet(
        day: day,
        lesson: lesson,
        // A aula seguinte costuma começar quando acaba a última.
        startAt: before.isEmpty ? '08:30' : before.last.end,
        others: _lessons.where((l) => !identical(l, lesson)).toList(),
        subjects: {for (final l in _lessons) l.subject}.toList()..sort(),
      ),
    );
    if (result == null) return;
    setState(() {
      _changed = true;
      if (lesson != null) _lessons.remove(lesson);
      _lessons.addAll(result);
    });
  }

  Future<void> _close() async {
    final leave = await confirmAction(
      context,
      'Sair sem guardar?'.tr,
      'O que mudaste no horário perde-se.'.tr,
      'Sair'.tr,
    );
    if (leave && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_changed,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _close();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('Horário de ${widget.name}'.tr),
          actions: [
            TextButton(
              onPressed: () {
                setState(() => _changed = false);
                // Só depois de o PopScope saber que já se pode sair.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) Navigator.pop(context, _lessons);
                });
              },
              child: Text('Guardar'.tr),
            ),
          ],
        ),
        body: ListView(
          padding: readablePadding(context, bottom: 24),
          children: [
            for (var day = 1; day <= 6; day++) ...[
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s16),
                child: Text(capitalize(weekdayName(day)), style: theme.textTheme.titleMedium),
              ),
              for (final l in _on(day))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.subject),
                  subtitle: Text(['${l.start} – ${l.end}', ?l.room].join(' · ')),
                  trailing: const Icon(Icons.edit_rounded),
                  onTap: () => _edit(day, l),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('add-lesson-$day'),
                  onPressed: () => _edit(day, null),
                  icon: const Icon(Icons.add_rounded),
                  label: Text('Juntar aula'.tr),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Uma aula: disciplina, sala e horas. Devolve a aula (e as iguais noutros dias), ou nada para a tirar.
class _LessonSheet extends StatefulWidget {
  const _LessonSheet({
    required this.day,
    required this.lesson,
    required this.startAt,
    required this.others,
    required this.subjects,
  });

  final int day;
  final SchoolLesson? lesson;
  final String startAt;

  /// As outras aulas da semana.
  final List<SchoolLesson> others;
  final List<String> subjects;

  @override
  State<_LessonSheet> createState() => _LessonSheetState();
}

class _LessonSheetState extends State<_LessonSheet> {
  late final _subject = TextEditingController(text: widget.lesson?.subject ?? '');
  late final _room = TextEditingController(text: widget.lesson?.room ?? '');
  late String _start = widget.lesson?.start ?? widget.startAt;
  late String _end = widget.lesson?.end ?? _plus(widget.startAt, 50);

  /// Os dias em que há esta aula: ao juntar, escolhem-se vários de uma vez (o horário tem umas 25 aulas).
  late final _days = {widget.day};
  String? _error;

  static String _format(int minutes) =>
      '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

  static int _minutes(String time) => int.parse(time.substring(0, 2)) * 60 + int.parse(time.substring(3));

  static String _plus(String time, int minutes) => _format((_minutes(time) + minutes).clamp(0, 23 * 60 + 59));

  @override
  void dispose() {
    _subject.dispose();
    _room.dispose();
    super.dispose();
  }

  Future<void> _pick({required bool start}) async {
    final minutes = _minutes(start ? _start : _end);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
    );
    if (picked == null) return;
    final time = _format(picked.hour * 60 + picked.minute);
    setState(() {
      _error = null;
      if (start) {
        // Mudar o início mantém a duração.
        final length = _minutes(_end) - _minutes(_start);
        _start = time;
        _end = _plus(time, length);
      } else {
        _end = time;
      }
    });
  }

  void _save() {
    final subject = _textOf(_subject);
    final error = subject == null
        ? 'Diz a disciplina.'.tr
        : _end.compareTo(_start) <= 0
        ? 'Uma aula acaba depois de começar.'.tr
        : widget.others.any(
            (l) => _days.contains(l.weekday) && l.start.compareTo(_end) < 0 && _start.compareTo(l.end) < 0,
          )
        ? 'Há duas aulas à mesma hora.'.tr
        : null;
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, [
      for (final day in _days)
        SchoolLesson(weekday: day, start: _start, end: _end, subject: subject!, room: _textOf(_room)),
    ]);
  }

  @override
  Widget build(BuildContext context) => _SheetBody(
    title: capitalize(weekdayName(widget.day)),
    onSave: _save,
    onDelete: widget.lesson == null ? null : () => Navigator.pop(context, const <SchoolLesson>[]),
    deleteLabel: 'Tirar'.tr,
    children: [
      TextField(
        controller: _subject,
        maxLength: 60,
        buildCounter: quietCounter,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: 'Disciplina'.tr),
      ),
      if (widget.subjects.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: KubicoSpace.s12),
          child: Wrap(
            spacing: KubicoSpace.s8,
            runSpacing: KubicoSpace.s8,
            children: [
              for (final s in widget.subjects)
                ActionChip(label: Text(s), onPressed: () => setState(() => _subject.text = s)),
            ],
          ),
        ),
      TextField(
        controller: _room,
        maxLength: 40,
        buildCounter: quietCounter,
        decoration: InputDecoration(labelText: 'Sala (opcional)'.tr),
      ),
      Wrap(
        spacing: KubicoSpace.s8,
        runSpacing: KubicoSpace.s8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _pick(start: true),
            icon: const Icon(Icons.schedule_rounded),
            label: Text('Começa às $_start'.tr),
          ),
          OutlinedButton.icon(
            onPressed: () => _pick(start: false),
            icon: const Icon(Icons.schedule_rounded),
            label: Text('Acaba às $_end'.tr),
          ),
        ],
      ),
      if (widget.lesson == null) ...[
        const SizedBox(height: KubicoSpace.s16),
        Text('Também noutros dias'.tr, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: KubicoSpace.s8),
        Wrap(
          spacing: KubicoSpace.s8,
          runSpacing: KubicoSpace.s8,
          children: [
            for (var day = 1; day <= 6; day++)
              if (day != widget.day)
                FilterChip(
                  label: Text(capitalize(weekdayName(day))),
                  selected: _days.contains(day),
                  onSelected: (on) => setState(() {
                    _error = null;
                    on ? _days.add(day) : _days.remove(day);
                  }),
                ),
          ],
        ),
      ],
      if (_error case final error?)
        Padding(
          padding: const EdgeInsets.only(top: KubicoSpace.s8),
          child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
    ],
  );
}

/// O corpo comum das folhas: título, campos e "Guardar" (e, a mudar, "Apagar").
class _SheetBody extends StatelessWidget {
  const _SheetBody({
    required this.title,
    required this.children,
    required this.onSave,
    this.onDelete,
    this.deleteLabel,
  });

  final String title;
  final List<Widget> children;
  final VoidCallback onSave;
  final VoidCallback? onDelete;
  final String? deleteLabel;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: KubicoSpace.s12),
          ...children,
          const SizedBox(height: KubicoSpace.s12),
          FilledButton(onPressed: onSave, child: Text('Guardar'.tr)),
          if (onDelete != null)
            TextButton(
              onPressed: onDelete,
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: Text(deleteLabel ?? 'Apagar'.tr),
            ),
        ],
      ),
    ),
  );
}
