import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../l10n/strings.dart';
import 'design/tokens.dart';

export 'design/tokens.dart';

/// O tema do Kubico: as cores do design system (`design/tokens.dart`), Bricolage Grotesque nos títulos e números e Atkinson
/// Hyperlegible Next no texto (feita para baixa visão: distingue I, l e 1), densidade normal em todas as plataformas
/// (no Windows a "adaptativa" encolhia os alvos de toque para ~40 dp num tablet de cozinha).
ThemeData buildTheme(Brightness brightness) {
  final scheme = brightness == Brightness.dark ? KubicoPalette.dark : KubicoPalette.light;
  final colors = brightness == Brightness.dark ? KubicoColors.dark : KubicoColors.light;
  final text = _textTheme(scheme);
  final fieldShape = FieldBorder(
    borderRadius: BorderRadius.circular(KubicoRadius.field),
    borderSide: BorderSide(color: scheme.outline),
  );
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: kubicoTextFont,
    textTheme: text,
    extensions: [colors],
    scaffoldBackgroundColor: scheme.surface,
    visualDensity: VisualDensity.standard,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainer,
      border: fieldShape,
      enabledBorder: fieldShape.copyWith(borderSide: BorderSide(color: scheme.outlineVariant)),
      focusedBorder: fieldShape.copyWith(borderSide: BorderSide(color: scheme.primary, width: 2)),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.md)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.lg)),
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.lg)),
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: text.labelLarge,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.lg)),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.lg)),
      ),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant),
    tabBarTheme: TabBarThemeData(
      labelStyle: text.labelLarge,
      unselectedLabelStyle: text.labelLarge,
      labelColor: scheme.onSurface,
      unselectedLabelColor: scheme.onSurfaceVariant,
      indicatorColor: scheme.secondary,
      indicatorSize: TabBarIndicatorSize.tab,
      dividerColor: scheme.outlineVariant,
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.xl)),
      extendedTextStyle: text.labelLarge,
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.sm)),
      labelStyle: text.labelMedium,
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 72,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      // O símbolo aberto está aceso (AreaSymbol): não precisa de uma pílula à volta.
      indicatorColor: Colors.transparent,
      backgroundColor: scheme.brightness == Brightness.dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow,
      // 5 destinos num telemóvel de 360 dp: "Recompensas" tem de caber numa linha.
      labelTextStyle: WidgetStatePropertyAll(text.labelSmall?.copyWith(fontSize: 11, letterSpacing: -0.2)),
    ),
    navigationRailTheme: NavigationRailThemeData(
      indicatorColor: Colors.transparent,
      backgroundColor: scheme.brightness == Brightness.dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow,
      selectedLabelTextStyle: text.labelSmall?.copyWith(color: scheme.onSurface),
      unselectedLabelTextStyle: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
    ),
    listTileTheme: ListTileThemeData(
      minVerticalPadding: 12,
      titleTextStyle: text.titleMedium?.copyWith(color: scheme.onSurface),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.field)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.lg)),
      titleTextStyle: text.headlineSmall?.copyWith(color: scheme.onSurface),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(KubicoRadius.lg))),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(linearTrackColor: scheme.surfaceContainerHighest),
  );
}

/// A família dos títulos, botões e números.
const kubicoDisplayFont = 'BricolageGrotesque';

/// A família do texto corrido.
const kubicoTextFont = 'AtkinsonHyperlegibleNext';

TextTheme _textTheme(ColorScheme scheme) {
  TextStyle display(double size, double height, FontWeight weight) => TextStyle(
    fontFamily: kubicoDisplayFont,
    fontSize: size,
    height: height / size,
    fontWeight: weight,
    letterSpacing: size >= 22 ? -0.4 : 0.1,
    // O desenho da letra para este tamanho (mais aberto nos pequenos), que o Flutter não escolhe sozinho.
    fontVariations: [FontVariation.opticalSize(size.clamp(12, 96).toDouble())],
  );
  TextStyle body(double size, double height) =>
      TextStyle(fontFamily: kubicoTextFont, fontSize: size, height: height / size, fontWeight: FontWeight.w400);
  return TextTheme(
    displayLarge: display(57, 64, FontWeight.w800),
    displayMedium: display(45, 52, FontWeight.w800),
    displaySmall: display(36, 44, FontWeight.w700),
    headlineLarge: display(32, 40, FontWeight.w700),
    headlineMedium: display(28, 36, FontWeight.w700),
    headlineSmall: display(24, 32, FontWeight.w700),
    titleLarge: display(22, 28, FontWeight.w700),
    titleMedium: display(17, 24, FontWeight.w700),
    titleSmall: display(14, 20, FontWeight.w700),
    bodyLarge: body(17, 26),
    bodyMedium: body(15, 22),
    bodySmall: body(13, 18),
    labelLarge: display(15, 20, FontWeight.w700),
    labelMedium: display(13, 16, FontWeight.w700),
    labelSmall: display(12, 16, FontWeight.w700),
  ).apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);
}

/// Algarismos todos da mesma largura (horas, pontos, quantidades alinham em coluna).
const tabularFigures = [FontFeature.tabularFigures()];

/// A cor de um membro (o hex que vem do servidor). Para avatares e chips usa-se o `MemberAvatar`, que escolhe também
/// a cor das iniciais.
Color memberColor(BuildContext context, String hex) => context.memberTones(hex).fill;

void showError(BuildContext context, Object error) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(errorText(error))));
}

/// Pergunta antes de apagar (ou de outra ação que não se desfaz). Devolve true se a pessoa confirmou.
Future<bool> confirmAction(BuildContext context, String title, String content, String action) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancelar'.tr)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    ) ==
    true;

/// O servidor recusou desfazer (ou não aceitar) uma tarefa cujos pontos já foram trocados: quem gere a área pode
/// continuar na mesma, e a pessoa fica a dever esses pontos. Devolve true se confirmou.
Future<bool> confirmPointsDebt(BuildContext context, ApiException error) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Os pontos já foram trocados'.tr),
        content: Text('${error.message} ${'Queres continuar mesmo assim?'.tr}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancelar'.tr)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text('Continuar mesmo assim'.tr)),
        ],
      ),
    ) ==
    true;

/// Um saldo de pontos: "12 pts", ou "deve 5 pts" quando ficou negativo (pontos trocados de uma tarefa que depois
/// não foi aceite).
String pointsText(int points) => switch (points) {
  -1 => 'deve 1 pt'.tr,
  < 0 => 'deve ${-points} pts'.tr,
  1 => '1 pt',
  _ => '$points pts',
};

/// O pedido falhou por falta de ligação (não por uma resposta do servidor).
bool isOffline(Object error) => error is ApiException && error.statusCode == 0;

/// A mensagem a mostrar para um erro: a do servidor (já traduzida), ou uma frase simples para os outros (uma
/// resposta que a app não percebe, por exemplo), em vez do texto técnico da exceção.
String errorText(Object error) {
  if (error is ApiException || error is TwoFactorRequired) return error.toString();
  debugPrint('Kubico: erro inesperado ($error)');
  return 'Ocorreu um erro inesperado. Tenta outra vez.'.tr;
}

/// A borda das caixas de texto e de escolha: um retângulo arredondado preenchido, com a etiqueta sempre dentro da
/// caixa. Com a `OutlineInputBorder` normal, a etiqueta subia para cima da linha do contorno e parecia desalinhada da
/// caixa (sobretudo nas caixas preenchidas e nas que têm ícone à esquerda).
class FieldBorder extends OutlineInputBorder {
  const FieldBorder({super.borderSide, super.borderRadius});

  /// Para o `InputDecorator`, não é um contorno: a etiqueta fica dentro e a linha não leva intervalo.
  @override
  bool get isOutline => false;

  @override
  FieldBorder copyWith({BorderSide? borderSide, BorderRadius? borderRadius, double? gapPadding}) =>
      FieldBorder(borderSide: borderSide ?? this.borderSide, borderRadius: borderRadius ?? this.borderRadius);

  @override
  FieldBorder scale(double t) => FieldBorder(borderSide: borderSide.scale(t), borderRadius: borderRadius * t);

  /// A linha é sempre inteira: a etiqueta está dentro da caixa e não a interrompe.
  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) => super.paint(canvas, rect, textDirection: textDirection);

  // Entre o campo parado e o escolhido também é uma FieldBorder (a de base passava pela que tem intervalo).
  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is FieldBorder ? _between(a, this, t) : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => b is FieldBorder ? _between(this, b, t) : super.lerpTo(b, t);

  static FieldBorder _between(FieldBorder a, FieldBorder b, double t) => FieldBorder(
    borderSide: BorderSide.lerp(a.borderSide, b.borderSide, t),
    borderRadius: BorderRadius.lerp(a.borderRadius, b.borderRadius, t)!,
  );
}
