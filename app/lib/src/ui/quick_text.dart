import '../api/models.dart';
import 'dates_pt.dart';

/// O que se percebeu de uma frase escrita à pressa ("dentista Rita terça 15h"), sem IA nem rede: o dia, as horas, quem,
/// o valor e se se repete saem do texto; o resto é o título. É só uma proposta: vê-se antes de abrir o editor.
class QuickText {
  const QuickText._({
    required this.raw,
    required this.title,
    this.date,
    this.start,
    this.end,
    this.people = const [],
    this.amountCents,
    this.recurrence,
  });

  final String raw;
  final String title;

  /// O dia dito ou, com horas mas sem dia, hoje (ou amanhã, se essa hora já passou).
  final DateTime? date;

  /// Minutos desde a meia-noite.
  final int? start;
  final int? end;
  final List<String> people;
  final int? amountCents;
  final Recurrence? recurrence;

  bool get hasWhen => date != null || start != null || recurrence != null;

  /// O texto dos artigos, se for para comprar (sem o "comprar").
  String get itemsText => _withoutBuy(raw);

  bool get saysBuy => _withoutBuy(raw) != raw.trim();

  /// Uma ação ("regar as plantas"): costuma ser uma tarefa, e não um artigo.
  bool get startsWithVerb =>
      RegExp(r'^\S{2,}(ar|er|ir|or)\s', caseSensitive: false).hasMatch(foldText(raw)) && !saysBuy;

  static String _withoutBuy(String raw) =>
      raw.trim().replaceFirst(RegExp(r'^(comprar|compra|buy)\s+', caseSensitive: false), '');

  static QuickText parse(
    String raw, {
    required DateTime now,
    required DateTime today,
    List<Member> members = const [],
  }) => _Reader(raw, now: now, today: today, members: members).read();
}

const _accents = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'é': 'e', 'ê': 'e', 'è': 'e', 'í': 'i', 'ó': 'o', 'ô': 'o', //
  'õ': 'o', 'ö': 'o', 'ú': 'u', 'ü': 'u', 'ç': 'c', 'ñ': 'n',
};

/// Sem maiúsculas nem acentos.
String foldText(String text) => text.toLowerCase().split('').map((c) => _accents[c] ?? c).join();

class _Word {
  _Word(this.raw) : folded = foldText(raw).replaceAll(RegExp(r'^[«"(]+|[,.;:!?»")]+$'), '');

  final String raw;
  final String folded;
  var used = false;
}

class _Reader {
  _Reader(this.raw, {required this.now, required this.today, required this.members})
    : words = [
        // "15h-16h30" são duas horas.
        for (final w
            in raw.replaceAllMapped(RegExp(r'(\d[h:]\d{0,2})-(\d)'), (m) => '${m[1]} - ${m[2]}').split(RegExp(r'\s+')))
          if (w.isNotEmpty) _Word(w),
      ];

  final String raw;
  final DateTime now;
  final DateTime today;
  final List<Member> members;
  final List<_Word> words;

  DateTime? date;
  int? start;
  int? end;
  int? cents;
  RecurrenceFrequency? frequency;
  final weekdays = <int>[];

  static const _weekdays = {
    'segunda': 1, 'terca': 2, 'quarta': 3, 'quinta': 4, 'sexta': 5, 'sabado': 6, 'domingo': 7, //
    'monday': 1, 'tuesday': 2, 'wednesday': 3, 'thursday': 4, 'friday': 5, 'saturday': 6, 'sunday': 7,
  };
  static const _frequencies = {
    'dia': RecurrenceFrequency.daily, 'dias': RecurrenceFrequency.daily, 'day': RecurrenceFrequency.daily, //
    'semana': RecurrenceFrequency.weekly, 'semanas': RecurrenceFrequency.weekly, 'week': RecurrenceFrequency.weekly,
    'mes': RecurrenceFrequency.monthly, 'meses': RecurrenceFrequency.monthly, 'month': RecurrenceFrequency.monthly,
    'ano': RecurrenceFrequency.yearly, 'anos': RecurrenceFrequency.yearly, 'year': RecurrenceFrequency.yearly,
  };
  static const _partsOfDay = {
    'manha': 9, 'tarde': 15, 'noite': 20, 'morning': 9, 'afternoon': 15, 'evening': 19, 'night': 20, //
  };

  /// A palavra nesta posição, se ainda não serviu para nada ("" se não houver).
  String at(int i) => i >= 0 && i < words.length && !words[i].used ? words[i].folded : '';

  void use(int from, int to) {
    for (var i = from; i <= to; i++) {
      words[i].used = true;
    }
  }

  /// As palavras de ligação antes do que se percebeu ("na próxima", "às") também saem do título.
  void useBefore(int i, Set<String> connecting) {
    for (var j = i - 1; connecting.contains(at(j)); j--) {
      words[j].used = true;
    }
  }

  int? weekday(int i) {
    final word = at(i).replaceFirst(RegExp(r'-feiras?$'), '');
    return _weekdays[word] ?? (word.endsWith('s') ? _weekdays[word.substring(0, word.length - 1)] : null);
  }

  /// Onde acaba o nome do dia ("terça feira" são duas palavras).
  int weekdayEnd(int i) => const {'feira', 'feiras'}.contains(at(i + 1)) ? i + 1 : i;

  int? month(int i) {
    final word = at(i);
    if (word.length < 3) return null;
    for (var m = 1; m <= 12; m++) {
      if (_monthNames[m - 1].any((name) => name == word)) return m;
    }
    return null;
  }

  static const _monthNames = [
    ['janeiro', 'january', 'jan'], ['fevereiro', 'february', 'fev', 'feb'], ['marco', 'march', 'mar'], //
    ['abril', 'april', 'abr', 'apr'], ['maio', 'may'], ['junho', 'june', 'jun'], ['julho', 'july', 'jul'],
    ['agosto', 'august', 'ago', 'aug'], ['setembro', 'september', 'set', 'sep'], ['outubro', 'october', 'out', 'oct'],
    ['novembro', 'november', 'nov'], ['dezembro', 'december', 'dez', 'dec'],
  ];

  QuickText read() {
    _readAmount();
    _readRecurrence();
    _readDate();
    _readTime();
    final people = _readPeople();
    final title = [
      for (final w in words)
        if (!w.used) w.raw,
    ].join(' ').replaceAll(RegExp(r'^[\s,;:\-]+|[\s,;:\-]+$'), '');

    if (date == null && weekdays.isNotEmpty) date = _nextOf(weekdays, includeToday: true);
    if (date == null && frequency != null) date = today;
    if (date == null && start != null) {
      final passed = start! <= now.hour * 60 + now.minute;
      date = passed ? DateTime(today.year, today.month, today.day + 1) : today;
    }
    return QuickText._(
      raw: raw,
      title: capitalize(title.isEmpty ? raw.trim() : title),
      date: date,
      start: start,
      end: end,
      people: people,
      amountCents: cents,
      recurrence: frequency == null ? null : Recurrence(frequency!, weekdays: weekdays),
    );
  }

  void _readAmount() {
    for (var i = 0; i < words.length; i++) {
      final m = RegExp(r'^(€)?(\d{1,6})(?:[.,](\d{1,2}))?(€|eur|euros?)?$').firstMatch(at(i));
      if (m == null) continue;
      final unitAfter = const {'€', 'eur', 'euro', 'euros'}.contains(at(i + 1));
      if (m[1] == null && m[4] == null && !unitAfter) continue;
      cents = int.parse(m[2]!) * 100 + int.parse((m[3] ?? '').padRight(2, '0'));
      useBefore(i, const {'por', 'de', 'for'});
      use(i, m[4] == null && unitAfter ? i + 1 : i);
      return;
    }
  }

  void _readRecurrence() {
    for (var i = 0; i < words.length; i++) {
      final all = const {'todos', 'todas'}.contains(at(i)) && const {'os', 'as'}.contains(at(i + 1));
      final every = const {'every', 'cada'}.contains(at(i));
      // "às terças", "aos sábados": no plural, é todas as semanas.
      final plural = const {'as', 'aos', 'on'}.contains(at(i)) && RegExp(r's(-feiras)?$|-feiras$').hasMatch(at(i + 1));
      if (!all && !every && !plural) continue;
      var j = i + (all ? 2 : 1);
      if (weekday(j) case final first?) {
        frequency = RecurrenceFrequency.weekly;
        weekdays.add(first);
        var last = weekdayEnd(j);
        // "terças e quintas", "segundas, quartas e sextas"
        while (true) {
          j = const {'e', 'and'}.contains(at(last + 1)) ? last + 2 : last + 1;
          final next = weekday(j);
          if (next == null) break;
          if (!weekdays.contains(next)) weekdays.add(next);
          last = weekdayEnd(j);
        }
        use(i, last);
        return;
      }
      if (plural) continue;
      if (_frequencies[at(j)] case final found?) {
        frequency = found;
        useBefore(i, const {'de'});
        use(i, j);
        return;
      }
    }
  }

  DateTime _nextOf(Iterable<int> days, {bool includeToday = false}) {
    var day = includeToday ? today : DateTime(today.year, today.month, today.day + 1);
    while (!days.contains(day.weekday)) {
      day = DateTime(day.year, day.month, day.day + 1);
    }
    return day;
  }

  /// Sem ano, é a próxima vez que esse dia acontece; null se o dia não existe (31 de abril).
  DateTime? _dayOf(int day, int? month, [int? year]) {
    if (day < 1 || day > 31 || month != null && (month < 1 || month > 12)) return null;
    if (year != null) {
      final exact = DateTime(year < 100 ? 2000 + year : year, month!, day);
      return exact.day == day ? exact : null;
    }
    for (var ahead = 0; ahead <= 48; ahead++) {
      final found = DateTime(today.year, today.month + ahead, day);
      if (found.day == day && !found.isBefore(today) && (month == null || found.month == month)) return found;
    }
    return null;
  }

  void _readDate() {
    const before = {
      'na',
      'no',
      'a',
      'ao',
      'em',
      'proxima',
      'proximo',
      'esta',
      'este',
      'on',
      'next',
      'this',
      'the',
      'para',
      'dia',
      'by',
    };
    for (var i = 0; i < words.length; i++) {
      DateTime? found;
      var last = i;
      final word = at(i);
      if (word == 'depois' && at(i + 1) == 'de' && at(i + 2) == 'amanha') {
        found = DateTime(today.year, today.month, today.day + 2);
        last = i + 2;
      } else if (const {'hoje', 'today', 'tonight'}.contains(word)) {
        found = today;
        if (word == 'tonight') start = 20 * 60;
      } else if (const {'amanha', 'tomorrow'}.contains(word)) {
        found = DateTime(today.year, today.month, today.day + 1);
      } else if (weekday(i) case final day?) {
        found = _nextOf([day]);
        last = weekdayEnd(i);
      } else if (RegExp(r'^(\d{1,2})/(\d{1,2})(?:/(\d{2}|\d{4}))?$').firstMatch(word) case final m?) {
        found = _dayOf(int.parse(m[1]!), int.parse(m[2]!), int.tryParse(m[3] ?? ''));
      } else if (RegExp(r'^\d{1,2}$').hasMatch(word)) {
        final joined = at(i + 1) == 'de' ? i + 2 : i + 1;
        if (month(joined) case final m?) {
          found = _dayOf(int.parse(word), m);
          last = joined;
        } else if (at(i - 1) == 'dia') {
          found = _dayOf(int.parse(word), null);
        }
      } else if (month(i) case final m? when RegExp(r'^\d{1,2}$').hasMatch(at(i + 1))) {
        found = _dayOf(int.parse(at(i + 1)), m);
        last = i + 1;
      }
      if (found == null) continue;
      date = found;
      useBefore(i, before);
      use(i, last);
      return;
    }
  }

  /// Uma hora em [i]: os minutos, onde acaba e se é preciso adivinhar entre a manhã e a tarde ("às 3").
  ({int minutes, int last, bool vague})? _time(int i, {required bool bare}) {
    final word = at(i);
    if (const {'meio-dia', 'noon', 'midday'}.contains(word)) return (minutes: 720, last: i, vague: false);
    if (word == 'meio' && at(i + 1) == 'dia') return (minutes: 720, last: i + 1, vague: false);
    final m = RegExp(r'^(\d{1,2})(?:([h:])(\d{2})?)?(am|pm)?$').firstMatch(word);
    if (m == null) return null;
    var hour = int.parse(m[1]!);
    final minutes = int.parse(m[3] ?? '0');
    var last = i;
    var half = m[4];
    if (half == null && const {'am', 'pm'}.contains(at(i + 1))) half = at(last = i + 1);
    final unit = m[2] != null && (m[2] == 'h' || m[3] != null);
    if (!unit && half == null && const {'h', 'horas'}.contains(at(i + 1))) {
      last = i + 1;
    } else if (!unit && half == null && !bare) {
      return null;
    }
    if (hour > 23 || minutes > 59) return null;
    // "9 da noite", "3 in the afternoon"
    var part = '';
    final joined = at(last + 1) == 'in' && at(last + 2) == 'the' ? last + 3 : last + 2;
    if (const {'da', 'de', 'in', 'at'}.contains(at(last + 1)) && _partsOfDay.containsKey(at(joined))) {
      part = at(joined);
      last = joined;
    }
    final late = half == 'pm' || part.isNotEmpty && !const {'manha', 'morning'}.contains(part);
    if (late && hour < 12) hour += 12;
    if (half == 'am' && hour == 12) hour = 0;
    return (minutes: hour * 60 + minutes, last: last, vague: half == null && part.isEmpty && m[3] == null);
  }

  void _readTime() {
    const before = {'as', 'a', 'at', 'pelas', 'das', 'from', 'ao'};
    for (var i = 0; i < words.length; i++) {
      final found = _time(i, bare: const {'as', 'at', 'pelas', 'das', 'from'}.contains(at(i - 1)));
      if (found == null) continue;
      // "às 3" e "3h" são quase sempre da tarde; quem quer dizer de manhã escreve "3h da manhã" ou "03:00".
      start = found.vague && found.minutes >= 60 && found.minutes < 7 * 60 ? found.minutes + 720 : found.minutes;
      var last = found.last;
      if (const {'as', 'ate', 'a', '-', 'to', 'until'}.contains(at(last + 1))) {
        if (_time(last + 2, bare: true) case final until?) {
          final minutes = until.vague && until.minutes <= start! ? until.minutes + 720 : until.minutes;
          if (minutes > start! && minutes < 24 * 60) {
            end = minutes;
            last = until.last;
          }
        }
      }
      useBefore(i, before);
      use(i, last);
      return;
    }
    // Sem horas: "amanhã de manhã", "à tarde", "à noite".
    for (var i = 1; i < words.length && start == null; i++) {
      final hour = _partsOfDay[at(i)];
      if (hour == null || !const {'de', 'a', 'the'}.contains(at(i - 1))) continue;
      start = hour * 60;
      useBefore(i, const {'de', 'a', 'the', 'in'});
      use(i, i);
    }
  }

  /// Quem é: pelo primeiro nome, em qualquer sítio. O nome só sai do título no fim ("dentista Rita", "cinema com o Rui");
  /// em "festa da Rita" ou "levar a Rita ao dentista" faz parte dele.
  List<String> _readPeople() {
    final byName = <String, String?>{};
    for (final m in members) {
      final name = foldText(m.displayName.trim().split(RegExp(r'\s+')).first);
      // Dois com o mesmo nome: não se adivinha qual.
      byName[name] = byName.containsKey(name) ? null : m.userId;
    }
    String? person(int i) => byName[at(i).replaceFirst(RegExp(r"['’]s$"), '')];

    final people = [for (var i = 0; i < words.length; i++) ?person(i)];
    final left = [
      for (var i = 0; i < words.length; i++)
        if (!words[i].used) i,
    ];
    final cut = <int>[];
    var pending = <int>[];
    while (left.isNotEmpty && person(left.last) != null) {
      pending.add(left.removeLast());
      final article = left.isNotEmpty && const {'a', 'o'}.contains(at(left.last)) ? left.removeLast() : null;
      if (article != null) pending.add(article);
      final before = left.isEmpty ? '' : at(left.last);
      if (const {'com', 'with', 'para', 'for'}.contains(before)) {
        cut.addAll([...pending, left.last]);
        break;
      }
      if (const {'e', 'and'}.contains(before) && left.length > 1 && person(left[left.length - 2]) != null) {
        pending.add(left.removeLast());
        continue;
      }
      if (article != null || const {'da', 'do', 'de', 'of'}.contains(before)) break;
      cut.addAll(pending);
      pending = [];
    }
    // Só o nome não dá um título.
    if (cut.length < words.where((w) => !w.used).length) {
      for (final i in cut) {
        words[i].used = true;
      }
    }
    return {...people}.toList();
  }
}
