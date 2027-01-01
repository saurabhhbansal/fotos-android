import 'package:flutter/material.dart';

class ImmichTranslations {
  final String submit;
  final String password;
  final String undo;
  final String showPassword;
  final String hidePassword;

  const ImmichTranslations({String? submit, String? password, String? undo, String? showPassword, String? hidePassword})
    : submit = submit ?? 'Submit',
      password = password ?? 'Password',
      undo = undo ?? 'Undo',
      showPassword = showPassword ?? 'Show password',
      hidePassword = hidePassword ?? 'Hide password';
}

class ImmichTranslationProvider extends InheritedWidget {
  final ImmichTranslations? translations;

  const ImmichTranslationProvider({super.key, this.translations, required super.child});

  static ImmichTranslations of(BuildContext context) {
    final provider = context.dependOnInheritedWidgetOfExactType<ImmichTranslationProvider>();
    return provider?.translations ?? const .new();
  }

  @override
  bool updateShouldNotify(covariant ImmichTranslationProvider oldWidget) {
    return oldWidget.translations != translations;
  }
}
