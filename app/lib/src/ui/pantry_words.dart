import '../l10n/strings.dart';
import 'dates_pt.dart';

/// "acaba o prazo amanhã", "até sexta-feira, 12 de março" ou "passou do prazo há 3 dias".
String describeExpiry(DateTime date, DateTime today) {
  final days = DateTime.utc(
    date.year,
    date.month,
    date.day,
  ).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
  return switch (days) {
    0 => 'Acaba o prazo hoje'.tr,
    1 => 'Acaba o prazo amanhã'.tr,
    -1 => 'Passou do prazo ontem'.tr,
    < 0 => 'Passou do prazo há ${-days} dias'.tr,
    < 7 => 'Até ${weekdayName(date.weekday)}, ${formatDayMonth(date)}'.tr,
    _ => 'Até ${formatShortDate(date)}'.tr,
  };
}
