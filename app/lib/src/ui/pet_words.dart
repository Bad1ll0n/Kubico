import '../l10n/strings.dart';
import 'dates_pt.dart';

/// Quando é um cuidado: "hoje", "daqui a 5 dias", "a 3 de março" ou "por fazer há 2 dias".
String describePetDue(DateTime due, DateTime today) {
  // Em UTC, para contar dias de calendário e não de 23 ou 25 horas.
  final days = DateTime.utc(
    due.year,
    due.month,
    due.day,
  ).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
  return switch (days) {
    0 => 'hoje'.tr,
    1 => 'amanhã'.tr,
    -1 => 'por fazer desde ontem'.tr,
    < 0 => 'por fazer há ${-days} dias'.tr,
    <= 14 => 'daqui a $days dias'.tr,
    _ => due.year == today.year ? 'a ${formatDayMonth(due)}'.tr : 'a ${formatShortDate(due)}'.tr,
  };
}

/// "850 g", "4,3 kg" (em inglês, "4.3 kg").
String formatWeight(int grams) {
  if (grams < 1000) return '$grams g';
  var text = (grams / 1000).toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  if (!AppLanguage.isEnglish) text = text.replaceFirst('.', ',');
  return '$text kg';
}

/// "4,3" ou "4.3" (quilos) em gramas; null se não for um peso.
int? parseWeight(String text) {
  final kilos = double.tryParse(text.trim().replaceAll(',', '.'));
  if (kilos == null || !kilos.isFinite) return null;
  final grams = (kilos * 1000).round();
  return grams >= 1 && grams <= 2000000 ? grams : null;
}
