import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../ui/design/components.dart';
import '../ui/theme.dart';
import 'coalesced_reload.dart';
import 'household_realtime.dart';

/// O que um ecrã lê do servidor e mantém atual: carrega ao abrir, volta a carregar com os eventos que lhe dizem
/// respeito (juntos, pelo [CoalescedReload]) e quando o tempo real volta a ligar. Só conta a resposta do pedido mais
/// recente, e uma falha não apaga o que já se vê: fica em [error], com os dados anteriores.
class LiveLoader<T extends Object> extends ChangeNotifier {
  LiveLoader({required this.fetch, required HouseholdRealtime realtime, required bool Function(HouseholdEvent) when}) {
    _events = realtime.events.listen((event) {
      if (when(event)) _reload.request();
    });
    _reconnected = realtime.reconnected.listen((_) => _reload.request());
    unawaited(load());
  }

  final Future<T> Function() fetch;
  late final _reload = CoalescedReload(load);
  late final StreamSubscription<HouseholdEvent> _events;
  late final StreamSubscription<void> _reconnected;
  var _request = 0;
  var _disposed = false;

  T? data;
  Object? error;

  Future<void> load() async {
    final request = ++_request;
    T? loaded;
    Object? failure;
    try {
      loaded = await fetch();
    } catch (e) {
      failure = e;
    }
    if (_disposed || request != _request) return;
    data = loaded ?? data;
    error = failure;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_events.cancel());
    unawaited(_reconnected.cancel());
    _reload.dispose();
    super.dispose();
  }
}

/// Mostra o que um [LiveLoader] tem: a carregar, o erro (se ainda não há nada) ou os dados. Se a última atualização
/// falhou, os dados ficam, com um aviso por cima.
class LiveLoaderView<T extends Object> extends StatelessWidget {
  const LiveLoaderView({required this.loader, required this.builder, super.key});

  final LiveLoader<T> loader;
  final Widget Function(BuildContext context, T data) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: loader,
    builder: (context, _) {
      final data = loader.data;
      final error = loader.error;
      if (data == null) {
        return error == null
            ? const Center(child: CircularProgressIndicator())
            : StateView.error(message: errorText(error), offline: isOffline(error), onRetry: loader.load);
      }
      return Column(
        children: [
          if (error != null)
            Semantics(
              liveRegion: true,
              child: Material(
                color: context.kubico.warningContainer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Não foi possível atualizar: o que vês pode não ser o mais recente.'.tr,
                          style: TextStyle(color: context.kubico.onWarningContainer),
                        ),
                      ),
                      TextButton(onPressed: loader.load, child: Text('Tentar de novo'.tr)),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(child: builder(context, data)),
        ],
      );
    },
  );
}
