import 'package:flutter/material.dart';

/// As cores do símbolo: o azul-ardósia da marca, o creme, o coral e o azul-céu (as mesmas da paleta, suaves para os
/// olhos).
abstract final class KubicoBrand {
  static const slate = Color(0xFF3D5A80);
  static const cream = Color(0xFFF6F4EF);
  static const coral = Color(0xFFE07A5F);
  static const sky = Color(0xFF98C1D9);
  static const night = Color(0xFF1B2430);
}

/// O símbolo do Kubico: uma casa em creme com um coração coral à porta, sobre o azul-ardósia. O mesmo desenho serve para o logótipo na app e para os ícones das plataformas
/// (`tool/brand_icons_test.dart`), por isso não depende de imagens.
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
  const KubicoMarkPainter({this.fullBleed = false, this.background = KubicoBrand.slate});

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

    // O desenho num quadrado de 1 × 1 (encolhido para a zona segura quando o fundo ocupa tudo).
    final scale = fullBleed ? side * 0.8 : side;
    final origin = fullBleed ? Offset(side * 0.1, side * 0.1) : Offset.zero;
    // A casa desenha-se à volta do centro (0,5; 0,53) e aumenta-se um pouco para se ler bem mesmo pequena.
    const grow = 1.18;
    Offset p(double x, double y) =>
        origin + Offset((0.5 + (x - 0.5) * grow) * scale, (0.53 + (y - 0.53) * grow) * scale);

    // A casa: telhado em bico e cantos de baixo arredondados (o traço da mesma cor arredonda o bico e os beirais).
    final house = Path()
      ..moveTo(p(0.25, 0.5).dx, p(0.25, 0.5).dy)
      ..lineTo(p(0.5, 0.285).dx, p(0.5, 0.285).dy)
      ..lineTo(p(0.75, 0.5).dx, p(0.75, 0.5).dy)
      ..lineTo(p(0.75, 0.73).dx, p(0.75, 0.73).dy)
      ..arcToPoint(p(0.714, 0.768), radius: Radius.circular(scale * 0.036 * grow))
      ..lineTo(p(0.286, 0.768).dx, p(0.286, 0.768).dy)
      ..arcToPoint(p(0.25, 0.73), radius: Radius.circular(scale * 0.036 * grow))
      ..close();
    canvas
      ..drawPath(house, Paint()..color = KubicoBrand.cream)
      ..drawPath(
        house,
        Paint()
          ..color = KubicoBrand.cream
          ..style = PaintingStyle.stroke
          ..strokeWidth = scale * 0.04 * grow
          ..strokeJoin = StrokeJoin.round,
      );

    // O coração: dois arcos e a ponta em baixo, ao centro da casa.
    final cx = 0.5;
    final heart = Path()
      ..moveTo(p(cx, 0.696).dx, p(cx, 0.696).dy)
      ..cubicTo(
        p(cx - 0.09, 0.634).dx,
        p(cx - 0.09, 0.634).dy,
        p(cx - 0.125, 0.59).dx,
        p(cx - 0.125, 0.59).dy,
        p(cx - 0.125, 0.545).dx,
        p(cx - 0.125, 0.545).dy,
      )
      ..arcToPoint(p(cx, 0.527), radius: Radius.circular(scale * 0.0625 * grow))
      ..arcToPoint(p(cx + 0.125, 0.545), radius: Radius.circular(scale * 0.0625 * grow))
      ..cubicTo(
        p(cx + 0.125, 0.59).dx,
        p(cx + 0.125, 0.59).dy,
        p(cx + 0.09, 0.634).dx,
        p(cx + 0.09, 0.634).dy,
        p(cx, 0.696).dx,
        p(cx, 0.696).dy,
      )
      ..close();
    canvas.drawPath(heart, Paint()..color = KubicoBrand.coral);
  }

  @override
  bool shouldRepaint(KubicoMarkPainter oldDelegate) =>
      oldDelegate.fullBleed != fullBleed || oldDelegate.background != background;
}
