import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/flutter_localizations_pt_en.dart';
import '../l10n/strings.dart';
import '../session/session_controller.dart';
import 'auth_screen.dart';
import 'design/app_theme.dart';
import 'design/reading_mode.dart';
import 'home_screen.dart';
import 'onboarding_screen.dart';
import 'theme.dart';

/// A app fala português de Portugal (ou inglês, se a pessoa o escolher): datas, horas (24 h) e semanas a começar à
/// segunda-feira.
const kubicoLocale = Locale('pt', 'PT');

class KubicoApp extends StatelessWidget {
  const KubicoApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Mudar de língua desenha a app toda outra vez, a começar no ecrã inicial (os textos traduzem-se ao desenhar).
    // O tema escolhido muda as cores sem recriar a app.
    return ListenableBuilder(
      listenable: Listenable.merge([AppLanguage.current, AppThemeChoice.current]),
      builder: (context, _) => MaterialApp(
        key: ValueKey(AppLanguage.code),
        title: 'Kubico',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: AppThemeChoice.current.value.mode,
        locale: AppLanguage.locale,
        supportedLocales: const [kubicoLocale, Locale('en', 'GB')],
        // Só pt e en (o Material traz ~80 línguas): menos ~300 KB no main.dart.js da web (P8).
        localizationsDelegates: kubicoLocalizationsDelegates,
        // O modo de leitura (normal ou conforto) aplica-se a todos os ecrãs, sem recriar a app.
        builder: (context, child) => ValueListenableBuilder<ReadingMode>(
          valueListenable: ReadingMode.current,
          builder: (context, mode, _) => mode.apply(context, child!),
        ),
        home: const _Root(),
      ),
    );
  }
}

/// Decide o ecrã inicial a partir do estado da sessão. Quando a sessão acaba, ou a pessoa deixa de estar na casa que
/// tinha aberta, fecha os ecrãs e as janelas que estavam por cima: num tablet partilhado, ninguém fica a ver dados que
/// já não são seus.
class _Root extends StatefulWidget {
  const _Root();

  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  late final SessionController _session = context.read<SessionController>();
  var _wasSignedIn = false;
  String? _householdId;

  @override
  void initState() {
    super.initState();
    _remember();
    _session.addListener(_closeWhatIsOver);
  }

  @override
  void dispose() {
    _session.removeListener(_closeWhatIsOver);
    super.dispose();
  }

  void _remember() {
    _wasSignedIn = _session.status == SessionStatus.signedIn;
    _householdId = _session.currentHousehold?.id;
  }

  void _closeWhatIsOver() {
    final ended = _wasSignedIn && _session.status != SessionStatus.signedIn;
    final lostHousehold = _householdId != null && !_session.households.any((h) => h.id == _householdId);
    _remember();
    if (ended || lostHousehold) Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    return switch (session.status) {
      SessionStatus.loading => const Scaffold(body: Center(child: CircularProgressIndicator())),
      SessionStatus.signedOut => const AuthScreen(),
      SessionStatus.signedIn when session.households.isEmpty => const OnboardingScreen(),
      SessionStatus.signedIn => const HomeScreen(),
    };
  }
}
