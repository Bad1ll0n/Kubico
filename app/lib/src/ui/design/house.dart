import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// A linguagem visual do Kubico: a casa vista por dentro. Uma divisão acende quando precisa de alguém e apaga quando
/// está tudo feito; abrir uma área é entrar na divisão; o que falta fazer é uma janelinha acesa. Tudo se desenha aqui,
/// com as cores de [HouseColors] (sem imagens).
@immutable
class HouseColors {
  const HouseColors({
    required this.wall,
    required this.roof,
    required this.roofShade,
    required this.lit,
    required this.glow,
    required this.onLit,
    required this.off,
    required this.quiet,
    required this.wood,
    required this.blue,
    required this.grass,
    required this.bush,
    required this.done,
  });

  static const light = HouseColors(
    wall: Color(0xFFFBF6EA),
    roof: Color(0xFFB5573C),
    roofShade: Color(0xFF964530),
    lit: Color(0xFFF6D98A),
    glow: Color(0xFFFBE9B7),
    onLit: Color(0xFF4F3808),
    off: Color(0xFFDBE1D3),
    quiet: Color(0xFF53635B),
    wood: Color(0xFFA06D38),
    blue: Color(0xFF4B6F8F),
    grass: Color(0xFF7F9F79),
    bush: Color(0xFF5F8260),
    done: Color(0xFF3F6B45),
  );

  static const dark = HouseColors(
    wall: Color(0xFF2C3843),
    roof: Color(0xFF8B4F42),
    roofShade: Color(0xFF6D3C33),
    lit: Color(0xFFF0C566),
    glow: Color(0xFFF7D98F),
    onLit: Color(0xFF3A2A04),
    off: Color(0xFF202B35),
    quiet: Color(0xFFAAB5BB),
    wood: Color(0xFF8A5D30),
    blue: Color(0xFF4F7FA3),
    grass: Color(0xFF3C5A4B),
    bush: Color(0xFF2E473B),
    done: Color(0xFF9CC7A2),
  );

  static HouseColors of(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? dark : light;

  /// A parede da casa.
  final Color wall;
  final Color roof;
  final Color roofShade;

  /// Uma divisão (ou janela) acesa, a luz do candeeiro e o texto por cima.
  final Color lit;
  final Color glow;
  final Color onLit;

  /// Uma divisão apagada e o que lá está (também os símbolos fechados da barra).
  final Color off;
  final Color quiet;
  final Color wood;
  final Color blue;
  final Color grass;
  final Color bush;

  /// O visto do que está feito.
  final Color done;
}

/// As divisões, cada uma com a sua mobília.
enum HouseRoomKind { chores, wall, shopping, money, calendar, rewards }

/// Um traço de um desenho: o caminho (como num SVG), a cor e, se for uma linha, a espessura.
typedef _Shape = (String path, Color color, double stroke);

/// A mobília de cada divisão, numa grelha de 90 × 80 com o chão em baixo (y = 80).
List<_Shape> _furniture(HouseRoomKind kind, HouseColors c, {required bool lit}) {
  // Numa divisão apagada, a mobília é só uma silhueta.
  final shade = Color.alphaBlend(c.quiet.withValues(alpha: 0.5), c.off);
  Color on(Color color) => lit ? color : shade;
  return switch (kind) {
    HouseRoomKind.chores => [
      ('M74 18L64 58', on(c.wood), 3.5),
      ('M57 56l13 3l-1 21h-18z', on(c.roof), 0),
      ('M28 60h20l-3 20h-14z', on(c.blue), 0),
      ('M28 60a10 9 0 0 1 20 0', on(c.blue), 2),
    ],
    HouseRoomKind.wall => [
      ('M34 4h26v20h-26z', on(c.wood), 0),
      ('M36.500 6.500h21v15h-21z', c.wall, 0),
      ('M38 21.500l7 -9l5 5l3 -3l4 7z', on(c.bush), 0),
      ('M66 10h16v22h-16z', on(c.wood), 0),
      ('M68.500 12.500h11v17h-11z', c.wall, 0),
      ('M24 46h54v14h-54z', lit ? c.blue.withValues(alpha: 0.75) : shade.withValues(alpha: 0.7), 0),
      ('M20 56h62v16h-62z', on(c.blue), 0),
      ('M24 72h4v8h-4zM74 72h4v8h-4z', on(c.wood), 0),
    ],
    HouseRoomKind.shopping => [
      ('M20 30a7 7 0 1 1 14 0a7 7 0 1 1 -14 0z', on(c.roof), 0),
      ('M33 29a7 7 0 1 1 14 0a7 7 0 1 1 -14 0z', on(c.bush), 0),
      ('M17 35h34a17 9 0 0 1 -34 0z', on(c.blue), 0),
      ('M2 46h84v6h-84zM8 52h5v28h-5zM75 52h5v28h-5z', on(c.wood), 0),
    ],
    HouseRoomKind.money => [
      ('M40 43a11 8 0 1 1 22 0a11 8 0 1 1 -22 0z', on(c.roof), 0),
      ('M44 48h4v5h-4zM55 48h4v5h-4z', on(c.roof), 0),
      ('M61 40l4 -1v7l-4 1z', on(c.roof), 0),
      ('M48 38h7', lit ? c.roofShade : c.off, 2),
      ('M28 53h48v5h-48zM32 58h4v22h-4zM68 58h4v22h-4z', on(c.wood), 0),
    ],
    HouseRoomKind.calendar => [
      ('M34 20h42v44h-42z', on(c.wood), 0),
      ('M37 32h36v29h-36z', c.wall, 0),
      ('M37 23h36v9h-36z', on(c.roof), 0),
      (
        'M42 38h5v5h-5zM52 38h5v5h-5zM62 38h5v5h-5zM42 49h5v5h-5zM52 49h5v5h-5z',
        lit ? c.blue : shade.withValues(alpha: 0.7),
        0,
      ),
      ('M30 64h50v5h-50zM36 69h4v11h-4zM70 69h4v11h-4z', on(c.wood), 0),
    ],
    HouseRoomKind.rewards => [
      ('M36 28h26v18h-26z', on(c.blue), 0),
      ('M33 22h32v8h-32z', on(c.blue), 0),
      ('M46 22h6v24h-6z', on(c.roof), 0),
      ('M49 22c-10 -2 -10 -12 -4 -11c4 1 4 7 4 11c0 -4 0 -10 4 -11c6 -1 6 9 -4 11z', on(c.roof), 0),
      ('M26 46h48v5h-48zM30 51h4v29h-4zM66 51h4v29h-4z', on(c.wood), 0),
    ],
  };
}

/// Os símbolos da barra: objetos da casa em duas cores, numa grelha de 32 × 32.
List<_Shape> _symbol(KubicoArea area, Color a, Color b) => switch (area) {
  KubicoArea.today => [('M4 15L16 5l12 10v13h-24z', a, 0), ('M2 16L16 4l14 12', b, 3), ('M13 28v-8h6v8z', b, 0)],
  KubicoArea.calendar => [
    (
      'M7.500 7h17a2.500 2.500 0 0 1 2.500 2.500v16a2.500 2.500 0 0 1 -2.500 2.500h-17a2.500 2.500 0 0 1 -2.500 -2.500v-16a2.500 2.500 0 0 1 2.500 -2.500z',
      a,
      0,
    ),
    ('M5 9.500a2.500 2.500 0 0 1 2.500 -2.500h17a2.500 2.500 0 0 1 2.500 2.500v3.500h-22z', b, 0),
    ('M11 4v6M21 4v6', b, 3),
    ('M11 18v0.010M16 18v0.010M21 18v0.010M11 23.500v0.010M16 23.500v0.010', b, 3.4),
  ],
  KubicoArea.chores => [
    ('M25 4L16.500 15', b, 3),
    ('M12 13l8.500 6.500l-2.200 3l-8.500 -6.500z', b, 0),
    ('M9.800 16l8.500 6.500l-4.300 6.500c-4 -1 -8 -4 -10 -8z', a, 0),
    ('M8 23.500l3 -4M11.500 26l3 -4', b, 1.6),
  ],
  KubicoArea.shopping => [
    ('M5 12h22l-2.500 16h-17z', a, 0),
    ('M4 12h24', b, 3),
    ('M10 12L14 4M22 12L18 4', b, 2.6),
    ('M12 17l0.600 6.500M20 17l-0.600 6.500M16 17v6.500', b, 2),
  ],
  KubicoArea.money => [
    ('M8.500 21l-0.500 7h4l0.600 -3h6.800l0.600 3h4l-0.500 -7z', b, 0),
    ('M4.500 17a11 8.500 0 1 1 22 0a11 8.500 0 1 1 -22 0z', a, 0),
    ('M25 13l4 -1v8l-4 2z', a, 0),
    ('M20 9l5 -3v6z', b, 0),
    ('M11.500 11.500h6', b, 2.4),
    ('M22 15v0.010', b, 2.8),
  ],
  KubicoArea.rewards => [
    ('M6 15h20v13h-20z', a, 0),
    ('M4 10h24v6h-24z', b, 0),
    ('M16 16v12', b, 3),
    ('M16 10c-8 0 -9 -7 -5 -7c4 0 5 4 5 7c0 -3 1 -7 5 -7c4 0 3 7 -5 7', b, 2.4),
  ],
};

void _paintShapes(Canvas canvas, List<_Shape> shapes) {
  for (final (path, color, stroke) in shapes) {
    final paint = Paint()..color = color;
    if (stroke > 0) {
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
    }
    canvas.drawPath(_paths[path] ??= _parse(path), paint);
  }
}

final _paths = <String, Path>{};

/// Lê o essencial dos caminhos SVG (M, L, l, H, h, V, v, C, c, A, a, Z), que é o que os desenhos daqui usam.
Path _parse(String source) {
  final path = Path();
  var at = Offset.zero;
  for (final m in RegExp('([MLlHhVvCcAaZz])([^MLlHhVvCcAaZz]*)').allMatches(source)) {
    final command = m[1]!;
    final n = [for (final x in RegExp(r'-?\d+(\.\d+)?').allMatches(m[2]!)) double.parse(x[0]!)];
    final from = command == command.toLowerCase() ? at : Offset.zero;
    Offset p(int i) => from + Offset(n[i], n[i + 1]);
    switch (command) {
      case 'M':
        at = p(0);
        path.moveTo(at.dx, at.dy);
      case 'L' || 'l':
        at = p(0);
        path.lineTo(at.dx, at.dy);
      case 'H' || 'h':
        at = Offset(from.dx + n[0], at.dy);
        path.lineTo(at.dx, at.dy);
      case 'V' || 'v':
        at = Offset(at.dx, from.dy + n[0]);
        path.lineTo(at.dx, at.dy);
      case 'C' || 'c':
        final (a, b, c) = (p(0), p(2), p(4));
        path.cubicTo(a.dx, a.dy, b.dx, b.dy, c.dx, c.dy);
        at = c;
      case 'A' || 'a':
        at = p(5);
        path.arcToPoint(at, radius: Radius.elliptical(n[0], n[1]), largeArc: n[3] == 1, clockwise: n[4] == 1);
      default:
        path.close();
    }
  }
  return path;
}

/// O símbolo de uma área na barra de navegação: aceso quando está aberta.
class AreaSymbol extends StatelessWidget {
  const AreaSymbol(this.area, {this.selected = false, this.size = 32, super.key});

  final KubicoArea area;
  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = HouseColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    return CustomPaint(
      size: Size.square(size),
      painter: _ShapesPainter(
        selected
            ? _symbol(area, c.lit, scheme.secondary)
            : _symbol(area, Color.alphaBlend(c.quiet.withValues(alpha: 0.28), c.wall), c.quiet),
        32,
      ),
    );
  }
}

class _ShapesPainter extends CustomPainter {
  _ShapesPainter(this.shapes, this.grid);

  final List<_Shape> shapes;
  final double grid;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / grid);
    _paintShapes(canvas, shapes);
  }

  @override
  bool shouldRepaint(_ShapesPainter old) => old.grid != grid || !_sameShapes(old.shapes, shapes);
}

bool _sameShapes(List<_Shape> a, List<_Shape> b) =>
    a.length == b.length && [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((same) => same);

/// A caixa do que há para fazer: uma janelinha acesa enquanto falta; feita, apaga-se e fica com o visto.
class WindowPane extends StatelessWidget {
  const WindowPane({this.done = false, this.size = 28, super.key});

  final bool done;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _PanePainter(HouseColors.of(context), done: done),
  );
}

class _PanePainter extends CustomPainter {
  _PanePainter(this.colors, {required this.done});

  final HouseColors colors;
  final bool done;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 28);
    final frame = RRect.fromRectAndRadius(const Rect.fromLTWH(2, 2, 24, 24), const Radius.circular(3));
    Paint line(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawRRect(frame, Paint()..color = done ? colors.off : colors.lit);
    if (done) {
      canvas
        ..drawRRect(frame, line(colors.quiet.withValues(alpha: 0.6), 1.5))
        ..drawPath(_parse('M8.500 14.500l4 4l7.500 -8'), line(colors.done, 3));
    } else {
      canvas
        ..drawPath(_parse('M14 2v24M2 14h24'), line(colors.wood.withValues(alpha: 0.6), 1.5))
        ..drawRRect(frame, line(colors.wood, 2));
    }
  }

  @override
  bool shouldRepaint(_PanePainter old) => old.done != done || old.colors != colors;
}

/// Dá às caixas de marcar do que há para fazer (compras, passos, tomas, refeições) o aspeto da janelinha. Só para o que
/// se faz: numa opção por escolher, uma caixa acesa parecia ligada.
class WindowCheckTheme extends StatelessWidget {
  const WindowCheckTheme({required this.child, super.key});

  /// Quanto cresce a caixa (a do Material tem 18 px).
  static const scale = 1.4;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = HouseColors.of(context);
    return CheckboxTheme(
      data: CheckboxTheme.of(context).copyWith(
        fillColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) || s.contains(WidgetState.disabled) ? c.off : c.lit,
        ),
        checkColor: WidgetStatePropertyAll(c.done),
        shape: const _PaneBorder(),
        side: WidgetStateBorderSide.resolveWith(
          (s) => s.contains(WidgetState.selected) || s.contains(WidgetState.disabled)
              ? BorderSide(color: c.quiet.withValues(alpha: 0.6))
              : BorderSide(color: c.wood, width: _PaneBorder.open),
        ),
      ),
      child: child,
    );
  }
}

/// A moldura da caixa, com os caixilhos enquanto está por fazer (a espessura diz qual das duas é).
class _PaneBorder extends RoundedRectangleBorder {
  const _PaneBorder({super.side, super.borderRadius = const BorderRadius.all(Radius.circular(2.5))});

  static const open = 1.5;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    super.paint(canvas, rect, textDirection: textDirection);
    if (side.width != open) return;
    final line = Paint()
      ..color = side.color.withValues(alpha: 0.6)
      ..strokeWidth = 1;
    canvas
      ..drawLine(rect.topCenter, rect.bottomCenter, line)
      ..drawLine(rect.centerLeft, rect.centerRight, line);
  }

  @override
  _PaneBorder copyWith({BorderSide? side, BorderRadiusGeometry? borderRadius}) =>
      _PaneBorder(side: side ?? this.side, borderRadius: borderRadius ?? this.borderRadius);

  @override
  _PaneBorder scale(double t) => _PaneBorder(side: side.scale(t), borderRadius: borderRadius * t);
}

/// O interior de uma divisão: o candeeiro (com a luz, se estiver acesa) e a mobília encostada à direita.
class _RoomPainter extends CustomPainter {
  _RoomPainter(this.kind, this.colors, {required this.lit, this.floor = false, this.furnitureHeight = 74});

  final HouseRoomKind kind;
  final HouseColors colors;
  final bool lit;

  /// Uma régua de madeira em baixo (no topo das áreas).
  final bool floor;
  final double furnitureHeight;

  @override
  void paint(Canvas canvas, Size size) {
    final c = colors;
    canvas.drawRect(Offset.zero & size, Paint()..color = lit ? c.lit : c.off);
    final ground = size.height - (floor ? 6 : 0);
    final scale = math.min(furnitureHeight, ground * 0.78) / 80;
    final width = 90 * scale;
    // O candeeiro por cima da mobília; na casa, o das recompensas chega-se à parede, para não tapar o nome comprido.
    final x = kind == HouseRoomKind.rewards && !floor ? size.width - 24 : size.width - width * 0.55 - 6;
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    if (lit) {
      canvas.drawPath(
        Path()..addPolygon([
          Offset(x - 9, 22),
          Offset(x + 9, 22),
          Offset(x + 34, ground * 0.7),
          Offset(x - 34, ground * 0.7),
        ], true),
        Paint()..color = c.glow.withValues(alpha: 0.75),
      );
    }
    canvas
      ..drawLine(
        Offset(x, 0),
        Offset(x, 13),
        Paint()
          ..color = lit ? c.wood : c.quiet
          ..strokeWidth = 1.5,
      )
      ..drawPath(
        Path()..addPolygon([Offset(x - 9, 22), Offset(x - 4, 12), Offset(x + 4, 12), Offset(x + 9, 22)], true),
        Paint()..color = lit ? c.roof : Color.alphaBlend(c.quiet.withValues(alpha: 0.7), c.off),
      )
      ..restore()
      ..save()
      ..translate(size.width - width - 6, ground - 80 * scale)
      ..scale(scale);
    _paintShapes(canvas, _furniture(kind, c, lit: lit));
    canvas.restore();
    if (floor) canvas.drawRect(Rect.fromLTWH(0, ground, size.width, 6), Paint()..color = c.wood);
  }

  @override
  bool shouldRepaint(_RoomPainter old) =>
      old.kind != kind || old.lit != lit || old.colors != colors || old.furnitureHeight != furnitureHeight;
}

/// Uma divisão da casa do Hoje: [status] diz o que lá há ("2 por fazer"), e tocar abre a área.
@immutable
class HouseRoom {
  const HouseRoom({
    required this.kind,
    required this.title,
    required this.status,
    required this.lit,
    required this.onTap,
  });

  final HouseRoomKind kind;
  final String title;
  final String status;
  final bool lit;
  final VoidCallback onTap;
}

/// A casa em corte: o telhado, as divisões duas a duas e o jardim. Com letra grande, as divisões ficam umas por baixo
/// das outras, para o texto ter a largura toda.
class HouseView extends StatelessWidget {
  const HouseView({required this.rooms, super.key});

  final List<HouseRoom> rooms;

  static HouseRoom _widest(List<HouseRoom> row) => row.reduce((a, b) => b.title.length > a.title.length ? b : a);

  @override
  Widget build(BuildContext context) {
    final c = HouseColors.of(context);
    final stacked = hasLargeText(context);
    final rows = <List<HouseRoom>>[
      for (var i = 0; i < rooms.length; i += stacked ? 1 : 2)
        rooms.sublist(i, math.min(i + (stacked ? 1 : 2), rooms.length)),
    ];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 350 / 108,
              child: ExcludeSemantics(
                child: CustomPaint(painter: _RoofPainter(c, lit: rooms.any((r) => r.lit))),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: ColoredBox(
                color: c.wall,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: Column(
                    children: [
                      for (final (i, row) in rows.indexed)
                        Padding(
                          padding: EdgeInsets.only(top: i == 0 ? 0 : 6),
                          child: IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final (j, room) in row.indexed) ...[
                                  if (j > 0) const SizedBox(width: 6),
                                  // As paredes não ficam alinhadas de andar para andar, como numa casa a sério: a
                                  // divisão maior é a do nome maior ("Recompensas" não cabia na pequena).
                                  Expanded(
                                    flex: i.isEven
                                        ? 10
                                        : (room == _widest(row) ? (j == 0 ? 12 : 11) : (j == 0 ? 10 : 9)),
                                    child: _RoomTile(room),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            ExcludeSemantics(
              child: SizedBox(height: 18, child: CustomPaint(painter: _GardenPainter(c))),
            ),
          ],
        ),
      ),
    );
  }
}

class _RoomTile extends StatelessWidget {
  const _RoomTile(this.room);

  final HouseRoom room;

  @override
  Widget build(BuildContext context) {
    final c = HouseColors.of(context);
    final theme = Theme.of(context);
    final ink = room.lit ? c.onLit : theme.colorScheme.onSurface;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Material(
          color: room.lit ? c.lit : c.off,
          child: Ink(
            child: CustomPaint(
              painter: _RoomPainter(room.kind, c, lit: room.lit),
              child: InkWell(
                onTap: room.onTap,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 112),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(11, 9, 34, 9),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(room.title, style: theme.textTheme.titleMedium?.copyWith(color: ink, height: 1.15)),
                        const SizedBox(height: 2),
                        Text(
                          room.status,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: room.lit ? c.onLit : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoofPainter extends CustomPainter {
  _RoofPainter(this.c, {required this.lit});

  final HouseColors c;
  final bool lit;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 350);
    canvas
      ..drawRect(const Rect.fromLTWH(288, 22, 26, 62), Paint()..color = c.roofShade)
      ..drawPath(_parse('M0 108L175 2L350 108z'), Paint()..color = c.roof)
      ..drawPath(_parse('M175 2L350 108H175z'), Paint()..color = c.roofShade.withValues(alpha: 0.4))
      ..drawCircle(const Offset(175, 68), 19, Paint()..color = lit ? c.lit : c.off);
    final frame = Paint()
      ..color = c.wall
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5;
    canvas
      ..drawCircle(const Offset(175, 68), 19, frame)
      ..drawPath(_parse('M175 50v36M157 68h36'), frame..strokeWidth = 3);
  }

  @override
  bool shouldRepaint(_RoofPainter old) => old.c != c || old.lit != lit;
}

class _GardenPainter extends CustomPainter {
  _GardenPainter(this.c);

  final HouseColors c;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..drawCircle(const Offset(14, 2), 13, Paint()..color = c.bush)
      ..drawCircle(Offset(size.width - 12, 3), 11, Paint()..color = c.bush)
      ..drawRect(Offset.zero & size, Paint()..color = c.grass);
  }

  @override
  bool shouldRepaint(_GardenPainter old) => old.c != c;
}

/// Uma divisão apagada, emoldurada: os estados vazios.
class QuietRoom extends StatelessWidget {
  const QuietRoom(this.kind, {this.width = 140, super.key});

  final HouseRoomKind kind;
  final double width;

  @override
  Widget build(BuildContext context) {
    final c = HouseColors.of(context);
    return ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.all(5),
        color: c.wall,
        child: CustomPaint(size: Size(width, width * 0.78), painter: _RoomPainter(kind, c, lit: false, floor: true)),
      ),
    );
  }
}

/// O topo de uma área: a parede da divisão acesa, com a mobília, o candeeiro e o nome.
class RoomHeader extends StatelessWidget {
  const RoomHeader({required this.kind, required this.title, this.status, this.lit = true, this.style, super.key});

  final HouseRoomKind kind;
  final String title;

  /// O que lá há ("2 por fazer"); com letra grande não se mostra, para não tirar o lugar à lista.
  final String? status;

  /// Apagada quando não há lá nada à espera (no painel de cozinha).
  final bool lit;
  final TextStyle? style;

  /// Num ecrã baixo (telemóvel deitado, teclado aberto), a parede tirava o lugar à lista. A altura é a da janela.
  static bool fits(BuildContext context) =>
      MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom >= 640;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = HouseColors.of(context);
    return CustomPaint(
      painter: _RoomPainter(kind, c, lit: lit, floor: true, furnitureHeight: 64),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 88, minWidth: double.infinity),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 110, 20),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              header: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: (style ?? theme.textTheme.headlineMedium)?.copyWith(
                      color: lit ? c.onLit : theme.colorScheme.onSurface,
                    ),
                  ),
                  if (status case final status? when !hasLargeText(context))
                    Text(
                      status,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: lit ? c.onLit : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A casa toda acesa, só para ver (à entrada).
class HousePicture extends StatelessWidget {
  const HousePicture({this.width = 220, super.key});

  final double width;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size(width, width * 270 / 350), painter: _HousePainter(HouseColors.of(context))),
  );
}

class _HousePainter extends CustomPainter {
  _HousePainter(this.c);

  final HouseColors c;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 350);
    _RoofPainter(c, lit: true).paint(canvas, const Size(350, 108));
    canvas.drawRect(const Rect.fromLTWH(14, 108, 322, 146), Paint()..color = c.wall);
    void room(Rect r, HouseRoomKind kind, {required bool lit}) {
      canvas
        ..save()
        ..clipRect(r)
        ..translate(r.left, r.top);
      _RoomPainter(kind, c, lit: lit, furnitureHeight: 50).paint(canvas, r.size);
      canvas.restore();
    }

    room(const Rect.fromLTWH(22, 108, 98, 66), HouseRoomKind.chores, lit: true);
    room(const Rect.fromLTWH(126, 108, 98, 66), HouseRoomKind.calendar, lit: false);
    room(const Rect.fromLTWH(230, 108, 98, 66), HouseRoomKind.wall, lit: true);
    room(const Rect.fromLTWH(22, 180, 98, 66), HouseRoomKind.money, lit: false);
    room(const Rect.fromLTWH(126, 180, 98, 66), HouseRoomKind.shopping, lit: true);
    room(const Rect.fromLTWH(230, 180, 98, 66), HouseRoomKind.rewards, lit: true);
    canvas
      ..save()
      ..translate(0, 252);
    _GardenPainter(c).paint(canvas, const Size(350, 18));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HousePainter old) => old.c != c;
}
