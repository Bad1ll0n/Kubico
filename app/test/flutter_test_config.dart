import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:kubico/src/l10n/strings.dart';

/// Corre antes de cada ficheiro de testes: os textos em inglês ficam já lidos (na app só se leem ao escolher inglês).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  AppLanguage.useEnglishTexts(
    (jsonDecode(File('assets/l10n/en.json').readAsStringSync()) as Map<String, dynamic>).cast<String, String>(),
  );
  await testMain();
}
