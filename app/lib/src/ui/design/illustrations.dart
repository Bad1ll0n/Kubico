import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'house.dart';

/// As ilustrações dos estados vazios: a divisão da área, apagada (não há lá nada à espera de ninguém). Sem ligação, uma
/// nuvem a dormir. São decorativas: não vão para os leitores de ecrã.
enum KubicoIllustration {
  basket(HouseRoomKind.shopping),
  chores(HouseRoomKind.chores),
  calendar(HouseRoomKind.calendar),
  gift(HouseRoomKind.rewards),
  offline(null),
  house(HouseRoomKind.wall);

  const KubicoIllustration(this.room);

  final HouseRoomKind? room;
}

class IllustrationView extends StatelessWidget {
  const IllustrationView(this.illustration, {required this.color, this.size = 140, super.key});

  final KubicoIllustration illustration;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (illustration.room case final room?) return QuietRoom(room, width: size);
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size.square(size),
        painter: _IllustrationPainter(
          strong: color,
          soft: Color.alphaBlend(color.withValues(alpha: 0.22), scheme.surface),
          // No escuro o papel é a superfície mais clara, para se destacar do fundo.
          paper: scheme.brightness == Brightness.dark ? scheme.surfaceContainerHighest : scheme.surfaceContainerLowest,
          line: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _IllustrationPainter extends CustomPainter {
  _IllustrationPainter({required this.strong, required this.soft, required this.paper, required this.line});

  final Color strong;
  final Color soft;
  final Color paper;
  final Color line;

  Paint _fill(Color c) => Paint()..color = c;
  Paint _stroke(Color c, double w) => Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  @override
  void paint(Canvas canvas, Size size) {
    // Desenha-se numa grelha de 120 × 120.
    canvas.scale(size.width / 120, size.height / 120);
    // O fundo: uma mancha suave, como papel recortado.
    canvas.drawCircle(const Offset(60, 64), 50, _fill(soft));
    _offline(canvas);
  }

  void _offline(Canvas canvas) {
    // Uma nuvem a dormir.
    // A união das partes, para o contorno ser só o de fora.
    final cloud = [
      Path()..addOval(const Rect.fromLTRB(38, 36, 82, 80)),
      Path()..addOval(const Rect.fromLTRB(64, 52, 98, 86)),
      Path()..addRRect(RRect.fromLTRBR(36, 66, 86, 92, const Radius.circular(13))),
    ].fold(Path()..addOval(const Rect.fromLTRB(22, 56, 58, 92)), (a, b) => Path.combine(PathOperation.union, a, b));
    canvas.drawPath(cloud, _fill(paper));
    canvas.drawPath(cloud, _stroke(strong, 3));
    // Olhos fechados.
    canvas.drawArc(const Rect.fromLTWH(46, 66, 10, 8), 0, math.pi, false, _stroke(line, 2.5));
    canvas.drawArc(const Rect.fromLTWH(66, 66, 10, 8), 0, math.pi, false, _stroke(line, 2.5));
    // "z z"
    final z = _stroke(strong, 3);
    for (final (o, s) in [(const Offset(86, 26), 10.0), (const Offset(98, 14), 7.0)]) {
      canvas.drawPath(
        Path()
          ..moveTo(o.dx, o.dy)
          ..lineTo(o.dx + s, o.dy)
          ..lineTo(o.dx, o.dy + s)
          ..lineTo(o.dx + s, o.dy + s),
        z,
      );
    }
  }

  @override
  bool shouldRepaint(_IllustrationPainter old) => old.strong != strong || old.soft != soft || old.paper != paper;
}
