import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'theme.dart';

/// "Quem vê?": a escolha e, por baixo, o que os outros ficam a ver (fase 5F).
class VisibilityField extends StatelessWidget {
  const VisibilityField({
    super.key,
    required this.value,
    required this.onChanged,
    this.label,
    this.minimum = EventVisibility.household,
  });

  final EventVisibility value;
  final ValueChanged<EventVisibility>? onChanged;
  final String? label;

  /// Um dia de uma série privada não pode ser mais aberto do que ela.
  final EventVisibility minimum;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<EventVisibility>(
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label ?? 'Quem vê?'.tr, prefixIcon: Icon(visibilityIcon(value))),
    items: [
      for (final v in EventVisibility.values)
        if (v.index >= minimum.index)
          DropdownMenuItem(
            value: v,
            child: Text(v.label, overflow: TextOverflow.ellipsis),
          ),
    ],
    onChanged: onChanged == null ? null : (v) => onChanged!(v!),
  );
}

IconData visibilityIcon(EventVisibility visibility) =>
    visibility == EventVisibility.household ? Icons.groups_rounded : Icons.lock_rounded;

/// O título como se mostra: de um "ocupado" de outra pessoa, diz-se de quem é.
String eventTitle(CalendarEvent event, String? Function(String userId)? nameOf) {
  final owner = event.isRedacted && event.ownerUserId != null ? nameOf?.call(event.ownerUserId!) : null;
  return owner == null ? event.title : '${event.title} · $owner';
}

/// As riscas cinzentas do tempo ocupado de outra pessoa: distinguem-se de um evento sem depender da cor.
class BusyStripes extends StatelessWidget {
  const BusyStripes({super.key, this.enabled = true, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => enabled
      ? CustomPaint(
          painter: _StripesPainter(Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.12)),
          child: child,
        )
      : child;
}

class _StripesPainter extends CustomPainter {
  const _StripesPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 4;
    for (var x = -size.height; x < size.width; x += 12) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), paint);
    }
  }

  @override
  bool shouldRepaint(_StripesPainter old) => old.color != color;
}

/// O que os outros ficam a ver, com a escolha feita no editor.
class VisibilityPreview extends StatelessWidget {
  const VisibilityPreview({super.key, required this.visibility, required this.when, required this.owner});

  final EventVisibility visibility;

  /// As horas (ou "Dia todo") e o nome de quem fica ocupado, como os outros os veem.
  final String when;
  final String owner;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: switch (visibility) {
        EventVisibility.household => Text('Quem vê o calendário da casa vê o que é, quando e onde.'.tr, style: small),
        EventVisibility.private => Text('Ninguém vê nada, nem quem administra a casa.'.tr, style: small),
        EventVisibility.busy => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Os outros veem só isto:'.tr, style: small),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(KubicoRadius.xs),
              child: BusyStripes(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Text([when, 'Ocupado'.tr, owner].join(' · '), style: theme.textTheme.labelLarge),
                ),
              ),
            ),
          ],
        ),
      },
    );
  }
}
