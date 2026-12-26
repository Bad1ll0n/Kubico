import 'dart:convert';

import '../storage/key_value_store.dart';

/// De quem é o calendário que se vê: de uma pessoa ([personId], que pode ser eu) ou da casa toda (null), e se o de
/// uma pessoa mostra também o que é da casa toda (os eventos sem participantes).
typedef CalendarPerson = ({String? personId, bool wholeHouse});

/// A última escolha "Eu · Casa · Pessoa" de cada pessoa neste aparelho (num tablet partilhado, cada uma tem a sua).
/// Sem escolha feita, o calendário abre em "Eu".
abstract final class CalendarPeople {
  static const _key = 'kubico.calendar.people';

  static Map<String, dynamic> _chosen = {};
  static KeyValueStore? _store;

  static Future<void> restore(KeyValueStore store) async {
    _store = store;
    _chosen = {};
    try {
      if (await store.read(_key) case final saved?) _chosen = jsonDecode(saved) as Map<String, dynamic>;
    } catch (_) {
      // Fica o "Eu".
    }
  }

  static CalendarPerson of(String? me) {
    if (_chosen[me] case {'person': final String? person, 'wholeHouse': final bool wholeHouse}) {
      return (personId: person, wholeHouse: wholeHouse);
    }
    return (personId: me, wholeHouse: true);
  }

  static Future<void> choose(String? me, CalendarPerson choice) async {
    if (me == null) return;
    _chosen[me] = {'person': choice.personId, 'wholeHouse': choice.wholeHouse};
    try {
      await _store?.write(_key, jsonEncode(_chosen));
    } catch (_) {
      // Volta à anterior no próximo arranque.
    }
  }
}
