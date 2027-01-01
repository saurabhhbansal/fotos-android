import 'dart:ui';

import 'package:collection/collection.dart';

/// English only, like the iPhone app: other languages are offered once every text exists in them
/// (test/unit/locales_test.dart checks that).
const Map<String, Locale> locales = {'English (en)': Locale('en')};

const Locale defaultLocale = Locale('en');

// Variants first: easy_localization restores the first locale that supports the saved one.
final List<Locale> supportedLocales = locales.values.sortedBy(
  (locale) => locale.countryCode == null && locale.scriptCode == null ? 1 : 0,
);

const String translationsPath = 'assets/i18n';

const List<Locale> localesNotSupportedByAppFont = [Locale('el', 'GR'), Locale('sr', 'Cyrl')];
