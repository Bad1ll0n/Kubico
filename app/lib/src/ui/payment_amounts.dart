import 'package:flutter/foundation.dart';

import '../api/models.dart';
import '../storage/key_value_store.dart';

/// Esconder os valores dos pagamentos neste aparelho (quem abre a app ao pé de outras pessoas). Vale para os
/// Pagamentos, o Hoje e o calendário.
abstract final class PaymentAmounts {
  static const _key = 'kubico.payments.hideAmounts';

  static final hidden = ValueNotifier<bool>(false);
  static KeyValueStore? _store;

  static Future<void> restore(KeyValueStore store) async {
    _store = store;
    try {
      hidden.value = await store.read(_key) == 'true';
    } catch (_) {
      // Ficam à vista.
    }
  }

  static Future<void> toggle() async {
    hidden.value = !hidden.value;
    try {
      await _store?.write(_key, '${hidden.value}');
    } catch (_) {
      // Volta à anterior no próximo arranque.
    }
  }

  /// O valor como se mostra: "≈ 61,00 €" se é uma estimativa, "•••" se estão escondidos, vazio se não se sabe.
  static String text(int? cents, {bool estimate = false}) => cents == null
      ? ''
      : hidden.value
      ? '•••'
      : '${estimate ? '≈ ' : ''}${formatEuros(cents)}';
}
