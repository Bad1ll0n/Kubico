import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubico/src/ui/design/components.dart';
import 'package:kubico/src/ui/design/house.dart';
import 'package:kubico/src/ui/theme.dart';

/// O contraste das cores do design system (WCAG 2.2): texto ≥ 4,5:1, gráficos e ícones ≥ 3:1. Uma cor nova que
/// falhe faz este teste falhar.
void main() {
  void expectContrast(Color text, Color background, double minimum, String what) {
    final ratio = contrastRatio(text, background);
    expect(ratio, greaterThanOrEqualTo(minimum), reason: '$what: ${ratio.toStringAsFixed(2)}:1');
  }

  for (final (name, scheme, colors) in [
    ('claro', KubicoPalette.light, KubicoColors.light),
    ('escuro', KubicoPalette.dark, KubicoColors.dark),
  ]) {
    test('tema $name: o texto lê-se sobre todas as superfícies', () {
      for (final surface in [
        scheme.surface,
        scheme.surfaceContainerLow,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
        scheme.surfaceContainerHighest,
      ]) {
        expectContrast(scheme.onSurface, surface, 4.5, 'onSurface');
        expectContrast(scheme.onSurfaceVariant, surface, 4.5, 'onSurfaceVariant');
        expectContrast(scheme.primary, surface, 3, 'primary (ícones)');
      }
      expectContrast(scheme.outline, scheme.surface, 4.5, 'outline sobre surface');
      expectContrast(scheme.outline, scheme.surfaceContainerLow, 4.5, 'outline sobre os cartões');
    });

    test('tema $name: cada cor com o seu par', () {
      expectContrast(scheme.onPrimary, scheme.primary, 4.5, 'primary');
      expectContrast(scheme.onPrimaryContainer, scheme.primaryContainer, 4.5, 'primaryContainer');
      expectContrast(scheme.onSecondary, scheme.secondary, 4.5, 'secondary');
      expectContrast(scheme.onSecondaryContainer, scheme.secondaryContainer, 4.5, 'secondaryContainer');
      expectContrast(scheme.onTertiary, scheme.tertiary, 4.5, 'tertiary');
      expectContrast(scheme.onTertiaryContainer, scheme.tertiaryContainer, 4.5, 'tertiaryContainer');
      expectContrast(scheme.onError, scheme.error, 4.5, 'error');
      expectContrast(scheme.onErrorContainer, scheme.errorContainer, 4.5, 'errorContainer');
      expectContrast(colors.onSuccessContainer, colors.successContainer, 4.5, 'successContainer');
      expectContrast(colors.onWarningContainer, colors.warningContainer, 4.5, 'warningContainer');
      expectContrast(colors.onInfoContainer, colors.infoContainer, 4.5, 'infoContainer');
      for (final c in [colors.success, colors.warning, colors.info]) {
        expectContrast(c, scheme.surface, 3, 'estado sobre surface');
      }
      for (final MapEntry(key: area, value: c) in colors.areas.entries) {
        expectContrast(c.onContainer, c.container, 4.5, 'área ${area.name}');
        expectContrast(c.color, scheme.surface, 3, 'ícone da área ${area.name}');
      }
    });

    test('tema $name: as cores dos membros (iniciais, blocos e gráficos)', () {
      final brightness = scheme.brightness;
      for (final color in MemberPalette.colors) {
        final tones = MemberPalette.tones(color.key, brightness);
        expectContrast(tones.onFill, tones.fill, 4.5, 'iniciais em ${color.key}');
        expectContrast(tones.onSoft, tones.soft, 4.5, 'texto do bloco em ${color.key}');
        expectContrast(tones.fill, scheme.surface, 3, '${color.key} como gráfico');
        expectContrast(tones.fill, scheme.surfaceContainerLow, 3, '${color.key} sobre os cartões');
      }
    });
  }

  for (final (name, scheme, house) in [
    ('claro', KubicoPalette.light, HouseColors.light),
    ('escuro', KubicoPalette.dark, HouseColors.dark),
  ]) {
    test('tema $name: a casa lê-se, acesa e apagada', () {
      expectContrast(house.onLit, house.lit, 4.5, 'texto numa divisão acesa');
      expectContrast(house.onLit, house.glow, 4.5, 'texto sobre a luz do candeeiro');
      expectContrast(scheme.onSurface, house.off, 4.5, 'nome de uma divisão apagada');
      expectContrast(scheme.onSurfaceVariant, house.off, 4.5, 'estado de uma divisão apagada');
      expectContrast(house.done, house.off, 3, 'o visto na janela apagada');
      expectContrast(house.quiet, house.wall, 3, 'símbolos da barra');
    });
  }

  test('os hex antigos dos membros passam para a paleta nova, e um hex desconhecido usa-se como vem', () {
    expect(MemberPalette.resolve('#F2CC8F').key, 'mostarda');
    expect(MemberPalette.resolve('#4f7cac').key, 'azul');
    expect(MemberPalette.resolve('#2F64A8').key, 'azul');
    final custom = MemberPalette.tones('#000000', Brightness.light);
    expect(custom.onFill, const Color(0xFFFFFFFF));
  });

  test('a inicial é o primeiro carácter visível', () {
    expect(initialOf('élia'), 'É');
    expect(initialOf('  rui'), 'R');
    expect(initialOf(''), '?');
    expect(initialOf('🦁 Leão'), '🦁');
  });

  test('o ecrã de carregamento da web e o manifesto usam as cores da paleta (não divergem)', () {
    String hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    final html = File('web/index.html').readAsStringSync().toLowerCase();
    final manifest = File('web/manifest.json').readAsStringSync().toLowerCase();
    const light = KubicoPalette.light;
    const dark = KubicoPalette.dark;

    for (final color in [light.surface, light.primary, light.surfaceContainerHighest, dark.surface, dark.primary]) {
      expect(html, contains(hex(color)), reason: 'web/index.html');
    }
    expect(manifest, contains('"background_color": "${hex(light.surface)}"'));
    expect(manifest, contains('"theme_color": "${hex(light.primary)}"'));
  });

  test('os textos só usam símbolos das nossas fontes (senão aparecem quadrados até o motor da web ir à Google)', () {
    final fonts = [
      for (final name in ['BricolageGrotesque', 'AtkinsonHyperlegibleNext'])
        _charactersOf(File('assets/fonts/$name.ttf').readAsBytesSync()),
    ];
    final missing = <String>{};
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      // Os emojis dos avatares e das reações vêm mesmo da fonte de emojis do aparelho.
      if (!file.path.endsWith('.dart') ||
          file.path.endsWith('account_screen.dart') ||
          file.path.endsWith('emojis.dart')) {
        continue;
      }
      for (final line in file.readAsLinesSync()) {
        final code = line.replaceFirst(RegExp(r'(^|\s)//.*'), '');
        for (final rune in code.runes.where((r) => r > 126)) {
          if (!fonts.every((f) => f.contains(rune))) missing.add('${String.fromCharCode(rune)} em ${file.path}');
        }
      }
    }
    expect(missing, isEmpty);
  });
}

/// Os caracteres que uma fonte TrueType desenha (tabela cmap, formato 4).
Set<int> _charactersOf(Uint8List font) {
  final data = ByteData.sublistView(font);
  final characters = <int>{};
  for (var i = 0; i < data.getUint16(4); i++) {
    final record = 12 + 16 * i;
    if (String.fromCharCodes(font, record, record + 4) != 'cmap') continue;
    final cmap = data.getUint32(record + 8);
    for (var s = 0; s < data.getUint16(cmap + 2); s++) {
      final table = cmap + data.getUint32(cmap + 8 + 8 * s);
      if (data.getUint16(table) != 4) continue;
      final size = data.getUint16(table + 6);
      for (var k = 0; k < size; k += 2) {
        final end = data.getUint16(table + 14 + k);
        for (var c = data.getUint16(table + 16 + size + k); c <= end; c++) {
          characters.add(c);
        }
      }
    }
  }
  return characters;
}
