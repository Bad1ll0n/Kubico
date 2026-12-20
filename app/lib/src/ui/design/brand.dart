import 'package:flutter/material.dart';

/// As cores do símbolo: o azul-ardósia da marca, o creme, o coral e o azul-céu (as mesmas da paleta, suaves para os
/// olhos).
abstract final class KubicoBrand {
  static const slate = Color(0xFF3D5A80);
  static const cream = Color(0xFFF6F4EF);
  static const coral = Color(0xFFE07A5F);
  static const sky = Color(0xFF98C1D9);
  static const night = Color(0xFF1B2430);

  /// O braço de cima do K, mais claro do que o creme (a face do papel virada para a luz).
  static const paper = Color(0xFFFCFAF6);

  /// A sombra da dobra, onde o braço passa por trás da haste.
  static const fold = Color(0xFFC25A42);

  /// A perna do K, de papel virado para o lado da sombra.
  static const blush = Color(0xFFF4D2C5);
}

/// O símbolo do Kubico: um K de papel dobrado sobre o coral, cujo braço de cima sobe como um telhado. O mesmo desenho
/// serve para o logótipo na app e para os ícones das plataformas (`tool/brand_icons_test.dart`), por isso não depende
/// de imagens.
class KubicoMark extends StatelessWidget {
  const KubicoMark({this.size = 72, super.key});

  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Kubico',
    image: true,
    child: CustomPaint(size: Size.square(size), painter: const KubicoMarkPainter()),
  );
}

/// Pinta o símbolo num quadrado. Com [fullBleed], o fundo ocupa tudo e o desenho fica na zona segura central (80 %),
/// como pedem os ícones "maskable" da web e os adaptativos do Android; sem ele, o fundo é um quadrado arredondado.
class KubicoMarkPainter extends CustomPainter {
  const KubicoMarkPainter({this.fullBleed = false, this.background = KubicoBrand.coral});

  final bool fullBleed;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    final tile = Paint()..color = background;
    if (fullBleed) {
      canvas.drawRect(Offset.zero & size, tile);
    } else {
      canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(side * 0.22)), tile);
    }

    // O desenho num quadrado de 120 × 120 (encolhido para a zona segura quando o fundo ocupa tudo).
    final scale = (fullBleed ? side * 0.8 : side) / 120;
    final origin = fullBleed ? Offset(side * 0.1, side * 0.1) : Offset.zero;
    Path shape(List<(double, double)> points) =>
        Path()..addPolygon([for (final (x, y) in points) origin + Offset(x * scale, y * scale)], true);
    Paint fill(Color color) => Paint()
      ..color = color
      ..isAntiAlias = true;

    // A haste, o braço (o telhado), a sombra da dobra por cima da haste e a perna.
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(origin.dx + 28 * scale, origin.dy + 26 * scale, 20 * scale, 70 * scale),
          Radius.circular(2.5 * scale),
        ),
        fill(KubicoBrand.cream),
      )
      ..drawPath(shape([(48, 58), (82, 26), (100, 26), (48, 76)]), fill(KubicoBrand.paper))
      ..drawPath(shape([(48, 58), (48, 76), (40, 70), (40, 64)]), fill(KubicoBrand.fold))
      ..drawPath(shape([(58, 68), (70, 57), (100, 96), (80, 96)]), fill(KubicoBrand.blush));
  }

  @override
  bool shouldRepaint(KubicoMarkPainter oldDelegate) =>
      oldDelegate.fullBleed != fullBleed || oldDelegate.background != background;
}
