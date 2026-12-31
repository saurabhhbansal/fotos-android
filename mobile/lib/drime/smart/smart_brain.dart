import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/onnx.dart';
import 'package:immich_mobile/drime/smart/pixels.dart';
import 'package:immich_mobile/drime/smart/smart_models.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';

/// Looks at pictures and reads sentences; null if it can't
abstract interface class SmartLooker {
  /// [withFaces]: also looks for faces, which needs a yes of the person. [known]: those that are somebody's are looked at
  /// more closely if they are not found at once.
  Future<SeenPicture?> look(Pixels picture, {required bool withFaces, List<SeenFace> known = const []});
  Future<Float32List?> sentence(String text);

  /// Only the text on it
  Future<List<SeenLine>?> read(Pixels picture);
  Future<void> close();
}

typedef _Start = ({SendPort ready, String library, Map<String, OnnxFile> models});
typedef _Ask = ({SendPort answer, Object? what});

/// A [SmartReader] in an isolate of its own, because a picture takes it a second or more. It ends when there was nothing
/// to do for a while, as the models take a lot of memory.
class SmartBrain implements SmartLooker {
  static const _rest = Duration(seconds: 45);

  /// ONNX Runtime
  final String library;
  final Map<String, OnnxFile> models;

  Future<SendPort>? _port;
  int _asked = 0;
  Timer? _resting;

  SmartBrain({required this.library, required this.models});

  /// Everything [SmartReader] needs is in the app.
  static bool isWhole(Map<String, OnnxFile> models) =>
      models.containsKey('clip.merges') && smartModels.keys.every(models.containsKey);

  @override
  Future<SeenPicture?> look(Pixels picture, {required bool withFaces, List<SeenFace> known = const []}) async =>
      await _ask((picture: picture, withFaces: withFaces, known: known)) as SeenPicture?;

  @override
  Future<Float32List?> sentence(String text) async => await _ask(text) as Float32List?;

  @override
  Future<List<SeenLine>?> read(Pixels picture) async => await _ask((text: picture)) as List<SeenLine>?;

  Future<Object?> _ask(Object what) async {
    _resting?.cancel();
    _asked++;
    try {
      final port = await (_port ??= _start());
      final answer = ReceivePort();
      port.send((answer: answer.sendPort, what: what));
      return await answer.first;
    } on IsolateSpawnException {
      _port = null;
      return null;
    } finally {
      if (--_asked == 0) {
        _resting = Timer(_rest, () => unawaited(close()));
      }
    }
  }

  @override
  Future<void> close() async {
    _resting?.cancel();
    final port = _port;
    _port = null;
    if (port != null) {
      final answer = ReceivePort();
      (await port).send((answer: answer.sendPort, what: null));
      await answer.first;
    }
  }

  Future<SendPort> _start() async {
    final ready = ReceivePort();
    await Isolate.spawn<_Start>(
      _run,
      (ready: ready.sendPort, library: library, models: models),
      debugName: 'smart',
      errorsAreFatal: false,
    );
    return await ready.first as SendPort;
  }

  static Future<void> _run(_Start start) async {
    final asks = ReceivePort();
    start.ready.send(asks.sendPort);
    SmartReader? reader;
    SmartReader open() {
      final onnx = Onnx(DynamicLibrary.open(start.library));
      return SmartReader(
        open: (name) => openSmartModel(onnx, start.models[name]!, name),
        merges: () {
          final (:path, :offset, :length) = start.models['clip.merges']!;
          final file = File(path).openSync()..setPositionSync(offset);
          try {
            return utf8.decode(file.readSync(length));
          } finally {
            file.closeSync();
          }
        },
      );
    }

    await for (final ask in asks) {
      final (:answer, :what) = ask as _Ask;
      Object? result;
      try {
        switch (what) {
          case (:final Pixels picture, :final bool withFaces, :final List<SeenFace> known):
            result = (reader ??= open()).look(picture, withFaces: withFaces, known: known);
          case (text: final Pixels picture):
            result = (reader ??= open()).read(picture);
          case final String text:
            result = (reader ??= open()).vectorOfText(text);
          case null:
            reader?.close();
            asks.close();
        }
      } catch (_) {
        // a damaged picture, or no memory left for the models
        result = null;
      }
      answer.send(result);
    }
  }
}
