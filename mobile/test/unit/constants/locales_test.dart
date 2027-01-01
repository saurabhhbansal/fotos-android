import 'dart:convert';
import 'dart:io';

import 'package:easy_localization/src/easy_localization_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/locales.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  Set<String> texts(String file) =>
      (jsonDecode(File('../i18n/$file.json').readAsStringSync()) as Map<String, dynamic>).keys.toSet();

  test('every language that is offered has every text', () {
    for (final locale in locales.values) {
      final file = locale.toLanguageTag().replaceAll('-', '_');
      expect(texts('en').difference(texts(file)), isEmpty, reason: file);
    }
  });

  test('English is what a phone set to anything else gets', () {
    for (final saved in const [Locale('en', 'GB'), Locale('de', 'DE'), Locale('pt', 'BR')]) {
      final restored = EasyLocalizationController.selectLocaleFrom(
        supportedLocales,
        saved,
        fallbackLocale: defaultLocale,
      );
      expect(restored, const Locale('en'), reason: 'saved $saved');
    }
  });

  test('English is written as usual in the region of the phone', () async {
    await initializeDateFormatting();
    expect(englishIn('US'), 'en_US');
    expect(englishIn('IN'), 'en_IN');
    expect(englishIn('DE'), 'en_GB');
    expect(englishIn(null), 'en_US');
  });
}
