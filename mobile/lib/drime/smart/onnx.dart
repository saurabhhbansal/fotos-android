import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// The part of ONNX Runtime's C interface that is needed to run a model on the processor. Its functions stand in one
/// table, whose order never changes (`struct OrtApi` in `onnxruntime_c_api.h`).
class Onnx {
  static const _apiVersion = 16;

  final Pointer<Pointer<NativeFunction<Void Function()>>> _table;
  late final Pointer<Void> _environment;
  late final Pointer<Void> _memory;

  Pointer<NativeFunction<F>> _function<F extends Function>(int index) => _table[index].cast();

  late final _errorMessage = _function<Pointer<Utf8> Function(Pointer<Void>)>(
    2,
  ).asFunction<Pointer<Utf8> Function(Pointer<Void>)>();
  late final _createSession =
      _function<Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Size, Pointer<Void>, Pointer<Pointer<Void>>)>(
        8,
      ).asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Void>, int, Pointer<Void>, Pointer<Pointer<Void>>)>();
  late final _run =
      _function<
            Pointer<Void> Function(
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
              Pointer<Pointer<Void>>,
              Size,
              Pointer<Pointer<Utf8>>,
              Size,
              Pointer<Pointer<Void>>,
            )
          >(9)
          .asFunction<
            Pointer<Void> Function(
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Pointer<Utf8>>,
              Pointer<Pointer<Void>>,
              int,
              Pointer<Pointer<Utf8>>,
              int,
              Pointer<Pointer<Void>>,
            )
          >();
  late final _createOptions = _function<Pointer<Void> Function(Pointer<Pointer<Void>>)>(
    10,
  ).asFunction<Pointer<Void> Function(Pointer<Pointer<Void>>)>();
  late final _disableArena = _function<Pointer<Void> Function(Pointer<Void>)>(
    19,
  ).asFunction<Pointer<Void> Function(Pointer<Void>)>();
  late final _setThreads = _function<Pointer<Void> Function(Pointer<Void>, Int32)>(
    24,
  ).asFunction<Pointer<Void> Function(Pointer<Void>, int)>();
  late final _createTensor =
      _function<
            Pointer<Void> Function(
              Pointer<Void>,
              Pointer<Void>,
              Size,
              Pointer<Int64>,
              Size,
              Int32,
              Pointer<Pointer<Void>>,
            )
          >(49)
          .asFunction<
            Pointer<Void> Function(Pointer<Void>, Pointer<Void>, int, Pointer<Int64>, int, int, Pointer<Pointer<Void>>)
          >();
  late final _data = _function<Pointer<Void> Function(Pointer<Void>, Pointer<Pointer<Float>>)>(
    51,
  ).asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Pointer<Float>>)>();
  late final _dimensionCount = _function<Pointer<Void> Function(Pointer<Void>, Pointer<Size>)>(
    61,
  ).asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Size>)>();
  late final _dimensions = _function<Pointer<Void> Function(Pointer<Void>, Pointer<Int64>, Size)>(
    62,
  ).asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Int64>, int)>();
  late final _shape = _function<Pointer<Void> Function(Pointer<Void>, Pointer<Pointer<Void>>)>(
    65,
  ).asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Pointer<Void>>)>();

  late final _releaseStatus = _release(93);
  late final _releaseSession = _release(95);
  late final _releaseValue = _release(96);
  late final _releaseShape = _release(99);
  late final _releaseOptions = _release(100);

  void Function(Pointer<Void>) _release(int index) =>
      _function<Void Function(Pointer<Void>)>(index).asFunction<void Function(Pointer<Void>)>();

  Onnx._(this._table) {
    using((arena) {
      final out = arena<Pointer<Void>>();
      _check(
        _function<Pointer<Void> Function(Int32, Pointer<Utf8>, Pointer<Pointer<Void>>)>(
          3,
        ).asFunction<Pointer<Void> Function(int, Pointer<Utf8>, Pointer<Pointer<Void>>)>()(
          3,
          'fotos'.toNativeUtf8(allocator: arena),
          out,
        ),
      );
      _environment = out.value;
      // it would tell Microsoft about its use (see also AndroidManifest.xml)
      _check(
        _function<Pointer<Void> Function(Pointer<Void>)>(
          6,
        ).asFunction<Pointer<Void> Function(Pointer<Void>)>()(_environment),
      );
      // memory of the arena allocator (0) for the processor (0)
      _check(
        _function<Pointer<Void> Function(Int32, Int32, Pointer<Pointer<Void>>)>(
          69,
        ).asFunction<Pointer<Void> Function(int, int, Pointer<Pointer<Void>>)>()(0, 0, out),
      );
      _memory = out.value;
    });
  }

  factory Onnx(DynamicLibrary library) {
    final base = library.lookupFunction<Pointer<Pointer<Void>> Function(), Pointer<Pointer<Void>> Function()>(
      'OrtGetApiBase',
    )();
    final get = base[0]
        .cast<NativeFunction<Pointer<Pointer<NativeFunction<Void Function()>>> Function(Uint32)>>()
        .asFunction<Pointer<Pointer<NativeFunction<Void Function()>>> Function(int)>();
    final table = get(_apiVersion);
    if (table == nullptr) {
      throw const OnnxException('This version of ONNX Runtime is too old.');
    }
    return Onnx._(table);
  }

  void _check(Pointer<Void> status) {
    if (status != nullptr) {
      final message = _errorMessage(status).toDartString();
      _releaseStatus(status);
      throw OnnxException(message);
    }
  }
}

class OnnxException implements Exception {
  final String message;
  const OnnxException(this.message);

  @override
  String toString() => message;
}

/// Where a model lies: in a file of its own, or uncompressed inside the app's package
typedef OnnxFile = ({String path, int offset, int length});

typedef OnnxResult = ({Float32List data, List<int> shape});

class OnnxModel {
  final Onnx _onnx;
  final String input;
  final List<String> outputs;
  final Pointer<Void> _session;

  OnnxModel._(this._onnx, this._session, this.input, this.outputs);

  factory OnnxModel(Onnx onnx, OnnxFile file, {required String input, required List<String> outputs, int threads = 2}) {
    final bytes = malloc<Uint8>(file.length);
    final open = File(file.path).openSync();
    try {
      open.setPositionSync(file.offset);
      final view = bytes.asTypedList(file.length);
      var read = 0;
      while (read < file.length) {
        final more = open.readIntoSync(view, read);
        if (more <= 0) {
          throw const OnnxException('The model is cut off.');
        }
        read += more;
      }
      return using((arena) {
        final out = arena<Pointer<Void>>();
        onnx._check(onnx._createOptions(out));
        final options = out.value;
        try {
          onnx._check(onnx._setThreads(options, threads));
          // gives memory back between two pictures
          onnx._check(onnx._disableArena(options));
          onnx._check(onnx._createSession(onnx._environment, bytes.cast(), file.length, options, out));
        } finally {
          onnx._releaseOptions(options);
        }
        return OnnxModel._(onnx, out.value, input, outputs);
      });
    } finally {
      open.closeSync();
      malloc.free(bytes);
    }
  }

  void close() => _onnx._releaseSession(_session);

  /// [data]: numbers for the input, either [Float32List] or [Int64List], in the order of [shape]
  List<OnnxResult> run(TypedData data, List<int> shape) => using((arena) {
    final isWhole = data is Int64List;
    final size = data.lengthInBytes;
    final memory = arena<Uint8>(size);
    memory.asTypedList(size).setAll(0, data.buffer.asUint8List(data.offsetInBytes, size));
    final dimensions = arena<Int64>(shape.length);
    dimensions.asTypedList(shape.length).setAll(0, shape);
    final value = arena<Pointer<Void>>();
    _onnx._check(
      _onnx._createTensor(_onnx._memory, memory.cast(), size, dimensions, shape.length, isWhole ? 7 : 1, value),
    );
    final results = arena<Pointer<Void>>(outputs.length);
    for (var i = 0; i < outputs.length; i++) {
      results[i] = nullptr;
    }
    try {
      final inputNames = arena<Pointer<Utf8>>()..value = input.toNativeUtf8(allocator: arena);
      final outputNames = arena<Pointer<Utf8>>(outputs.length);
      for (final (index, name) in outputs.indexed) {
        outputNames[index] = name.toNativeUtf8(allocator: arena);
      }
      _onnx._check(_onnx._run(_session, nullptr, inputNames, value, 1, outputNames, outputs.length, results));
      return [for (var i = 0; i < outputs.length; i++) _read(results[i], arena)];
    } finally {
      _onnx._releaseValue(value.value);
      for (var i = 0; i < outputs.length; i++) {
        if (results[i] != nullptr) {
          _onnx._releaseValue(results[i]);
        }
      }
    }
  });

  OnnxResult _read(Pointer<Void> value, Arena arena) {
    final out = arena<Pointer<Void>>();
    _onnx._check(_onnx._shape(value, out));
    final List<int> shape;
    try {
      final count = arena<Size>();
      _onnx._check(_onnx._dimensionCount(out.value, count));
      final dimensions = arena<Int64>(count.value);
      _onnx._check(_onnx._dimensions(out.value, dimensions, count.value));
      shape = dimensions.asTypedList(count.value).toList();
    } finally {
      _onnx._releaseShape(out.value);
    }
    final data = arena<Pointer<Float>>();
    _onnx._check(_onnx._data(value, data));
    final length = shape.fold(1, (all, side) => all * side);
    return (data: Float32List.fromList(data.value.asTypedList(length)), shape: shape);
  }
}
