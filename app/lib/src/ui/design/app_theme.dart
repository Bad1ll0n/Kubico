import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../storage/key_value_store.dart';

/// O tema da app neste aparelho: o do sistema (por omissão), sempre claro ou sempre escuro.
enum AppThemeChoice {
  system('Automático', ThemeMode.system),
  light('Claro', ThemeMode.light),
  dark('Escuro', ThemeMode.dark);

  const AppThemeChoice(this._label, this.mode);

  final String _label;
  final ThemeMode mode;

  String get label => _label.tr;

  static const _storageKey = 'kubico.theme';

  /// A escolha atual; a app ouve-a e muda de cores sem se recriar.
  static final current = ValueNotifier<AppThemeChoice>(AppThemeChoice.system);

  static KeyValueStore? _store;

  /// Lê a escolha guardada no dispositivo (a do sistema se nunca se escolheu).
  static Future<void> restore(KeyValueStore store) async {
    _store = store;
    try {
      final saved = await store.read(_storageKey);
      current.value = AppThemeChoice.values.where((c) => c.name == saved).firstOrNull ?? AppThemeChoice.system;
    } catch (_) {
      // Sem acesso ao armazenamento: fica a do sistema.
    }
  }

  static Future<void> set(AppThemeChoice choice) async {
    current.value = choice;
    try {
      await _store?.write(_storageKey, choice.name);
    } catch (_) {
      // Não ficou guardada: no próximo arranque volta à anterior.
    }
  }
}
