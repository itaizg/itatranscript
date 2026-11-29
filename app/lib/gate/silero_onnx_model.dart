import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:path_provider/path_provider.dart';

import 'speech_gate.dart';

/// Silero VAD v5 through `flutter_onnxruntime`: the same model file as the harness.
///
/// The plugin talks to native ONNX Runtime over a method channel, so it only works inside the
/// app (and in integration tests), not in plain `flutter test`.
class SileroOnnxModel implements VadModel {
  SileroOnnxModel._(this._session);

  /// Writes [modelBytes] to a temp file (the plugin loads from a path) and opens a session.
  static Future<SileroOnnxModel> load(Uint8List modelBytes) async {
    final Directory dir = await getTemporaryDirectory();
    final File file = File('${dir.path}/silero_vad.onnx');
    await file.writeAsBytes(modelBytes, flush: true);
    final OrtSession session = await OnnxRuntime().createSession(
      file.path,
      options: OrtSessionOptions(intraOpNumThreads: 1, interOpNumThreads: 1),
    );
    return SileroOnnxModel._(session);
  }

  static const int _context = 64;
  final OrtSession _session;
  Float32List _state = Float32List(2 * 1 * 128);
  Float32List _ctx = Float32List(_context);

  @override
  Future<double> probability(Float32List chunk) async {
    final Float32List input = Float32List(_context + chunk.length)
      ..setAll(0, _ctx)
      ..setAll(_context, chunk);
    final OrtValue inputTensor = await OrtValue.fromList(input, <int>[
      1,
      input.length,
    ]);
    final OrtValue stateTensor = await OrtValue.fromList(_state, <int>[
      2,
      1,
      128,
    ]);
    final OrtValue srTensor = await OrtValue.fromList(
      Int64List.fromList(<int>[16000]),
      <int>[],
    );
    Map<String, OrtValue> outputs = <String, OrtValue>{};
    try {
      outputs = await _session.run(<String, OrtValue>{
        'input': inputTensor,
        'state': stateTensor,
        'sr': srTensor,
      });
      final List<OrtValue> ordered = _session.outputNames
          .map((String n) => outputs[n]!)
          .toList();
      final List<dynamic> out = await ordered[0].asFlattenedList();
      final List<dynamic> next = await ordered[1].asFlattenedList();
      _state = Float32List.fromList(
        next.map((dynamic v) => (v as num).toDouble()).toList(),
      );
      _ctx = Float32List.fromList(input.sublist(input.length - _context));
      return (out.first as num).toDouble();
    } finally {
      await inputTensor.dispose();
      await stateTensor.dispose();
      await srTensor.dispose();
      for (final OrtValue o in outputs.values) {
        await o.dispose();
      }
    }
  }

  /// Frees the native session.
  Future<void> release() => _session.close();
}
