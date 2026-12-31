import 'package:flutter/material.dart';
import 'package:immich_mobile/services/keep_awake.dart';

/// Shows how far [work] is at the bottom of the screen, which stays on meanwhile. The bar goes when it ends.
Future<T> withProgressBar<T>(
  ScaffoldMessengerState? messenger, {
  required String Function(int done) text,
  required Future<T> Function(void Function(int done) progress) work,
}) async {
  final at = ValueNotifier(0);
  final need = Object();
  KeepAwake.set(need, isOn: true);
  final bar = messenger?.showSnackBar(
    SnackBar(
      duration: const Duration(days: 1),
      content: ValueListenableBuilder(valueListenable: at, builder: (_, done, _) => Text(text(done))),
    ),
  );
  try {
    return await work((done) => at.value = done);
  } finally {
    KeepAwake.set(need, isOn: false);
    bar?.close();
  }
}
