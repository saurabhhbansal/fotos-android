import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// One-time products in Play Console (docs/play-store/tips.md). An ID can never be used again, so don't rename them.
const tipIds = ['tip_small', 'tip_medium', 'tip_large', 'tip_huge'];

typedef Tip = ({String id, String name, String price, int micros});

enum TipMessage { thanks, waiting, failed }

/// [products] cheapest first. Empty: Google Play has none for this person now, and the app shows no way to them.
typedef Tips = ({List<Tip> products, String? buying, TipMessage? message});

/// Tips to the developer, only in the build for Google Play (`TipJar` of the iPhone app). They unlock nothing, so nothing is
/// written down about them. The other side is `src/play/…/Tips.kt`.
final tipsProvider = NotifierProvider<TipJar, Tips>(TipJar.new);

class TipJar extends Notifier<Tips> {
  static const _channel = MethodChannel('fotos/tips');

  @override
  Tips build() {
    _channel.setMethodCallHandler((call) async => _told(call.arguments));
    ref.onDispose(() => _channel.setMethodCallHandler(null));
    return (products: const [], buying: null, message: null);
  }

  void _told(Object? what) => state = (
    products: state.products,
    buying: null,
    message: switch (what) {
      'thanks' => TipMessage.thanks,
      'waiting' => TipMessage.waiting,
      'failed' => TipMessage.failed,
      _ => null, // cancelled
    },
  );

  /// At every start: a tip that was paid or allowed while the app was closed is taken up then, or Google pays it back.
  Future<void> load() async {
    try {
      final found = await _channel.invokeListMethod<Map<Object?, Object?>>('load', tipIds);
      final products = [
        for (final product in found ?? const <Map<Object?, Object?>>[])
          if (product case {
            'id': final String id,
            'name': final String name,
            'price': final String price,
            'micros': final int micros,
          })
            (id: id, name: name, price: price, micros: micros),
      ]..sort((a, b) => a.micros.compareTo(b.micros));
      state = (products: products, buying: state.buying, message: state.message);
    } on PlatformException {
      // no Google Play, nobody signed in there, or offline: the next start asks again
    } on MissingPluginException {
      // (not the app from the store)
    }
  }

  Future<void> buy(Tip tip) async {
    if (state.buying != null) {
      return;
    }
    state = (products: state.products, buying: tip.id, message: null);
    try {
      await _channel.invokeMethod<void>('buy', tip.id);
    } on PlatformException {
      _told('failed');
    }
  }

  void forgetMessage() => state = (products: state.products, buying: state.buying, message: null);
}
