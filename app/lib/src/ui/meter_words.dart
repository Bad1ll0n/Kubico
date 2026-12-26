import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'dates_pt.dart';

IconData meterIcon(MeterKind kind) => switch (kind) {
  MeterKind.water => Icons.water_drop_rounded,
  MeterKind.electricity => Icons.bolt_rounded,
  MeterKind.gas => Icons.local_fire_department_rounded,
  MeterKind.other => Icons.speed_rounded,
};

/// "Leitura a 12/12", "Leitura hoje", "Falta a leitura de 12/12".
String describeMeterDue(DateTime due, DateTime today) {
  final date = formatDayMonthShort(due);
  if (DateUtils.isSameDay(due, today)) return 'A leitura é hoje'.tr;
  return due.isBefore(today) ? 'Falta a leitura de $date'.tr : 'Próxima leitura a $date'.tr;
}
