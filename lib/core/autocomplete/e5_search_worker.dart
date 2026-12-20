import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:onnxruntime_v2/onnxruntime_v2.dart';

import 'e5_tokenizer.dart';
import 'e5_vector_index.dart';

/// Owns model, tokenizer and vector memory away from the Flutter UI isolate.
void e5SearchWorker((SendPort, String) arguments) async {
  final (reply, directory) = arguments;
  OrtSession? session;
  final inbox = ReceivePort();
  try {
    final manifest =
        jsonDecode(File('$directory/manifest.json').readAsStringSync()) as Map;
    final dimension = manifest['dimensions'] as int;
    final tags =
        jsonDecode(File('$directory/tags.json').readAsStringSync()) as List;
    if (dimension != 384 || tags.length != manifest['count']) {
      throw const FormatException('E5 vector pack dimensions do not match');
    }
    final index = _loadVectorIndex(directory, dimension, tags);
    if (index.viewCount != manifest['views']) {
      throw const FormatException('E5 view count does not match the manifest');
    }
    final tokenizer = E5Tokenizer(
      File('$directory/tokenizer.json').readAsStringSync(),
    );
    final options = OrtSessionOptions()
      ..setIntraOpNumThreads(2)
      ..setInterOpNumThreads(1)
      ..setSessionGraphOptimizationLevel(GraphOptimizationLevel.ortEnableAll)
      ..setSessionExecutionMode(OrtSessionExecutionMode.ortSequential);
    try {
      session = Platform.isWindows
          ? OrtSession.fromBuffer(
              File('$directory/model.onnx').readAsBytesSync(),
              options,
            )
          : OrtSession.fromFile(File('$directory/model.onnx'), options);
    } finally {
      options.release();
    }
    final activeSession = session;
    reply.send(inbox.sendPort);

    // 最新请求覆盖队列：用户连续打字时自动丢弃积压的过期语义请求，只跑最新一条。
    final done = Completer<void>();
    List<dynamic>? pendingRequest;
    var scheduled = false;
    var shutdownRequested = false;

    void processLatest() {
      scheduled = false;
      if (shutdownRequested) {
        final dropped = pendingRequest;
        pendingRequest = null;
        if (dropped != null) {
          (dropped[0] as SendPort).send(const <List<dynamic>>[]);
        }
        if (!done.isCompleted) done.complete();
        return;
      }
      final request = pendingRequest;
      pendingRequest = null;
      if (request == null) return;
      final resultPort = request[0] as SendPort;
      try {
        final ids = tokenizer.encodeQuery(request[1] as String);
        final inputs = {
          'token_type_ids': OrtValueTensor.createTensorWithDataList(
            Int64List(ids.length),
            [1, ids.length],
          ),
          'input_ids': OrtValueTensor.createTensorWithDataList(
            Int64List.fromList(ids),
            [1, ids.length],
          ),
          'attention_mask': OrtValueTensor.createTensorWithDataList(
            Int64List.fromList(List.filled(ids.length, 1)),
            [1, ids.length],
          ),
        };
        final runOptions = OrtRunOptions();
        List<OrtValue?>? outputs;
        final embedding = Float32List(dimension);
        try {
          outputs = activeSession.run(runOptions, inputs);
          final hidden = (outputs.first!.value as List).first as List;
          for (final token in hidden) {
            final values = token as List;
            for (var d = 0; d < dimension; d++) {
              embedding[d] += (values[d] as num).toDouble() / ids.length;
            }
          }
        } finally {
          for (final output in outputs ?? <OrtValue?>[]) {
            output?.release();
          }
          for (final input in inputs.values) {
            input.release();
          }
          runOptions.release();
        }
        var norm = 0.0;
        for (final value in embedding) {
          norm += value * value;
        }
        norm = math.sqrt(norm);
        if (!norm.isFinite || norm == 0) {
          throw StateError('Invalid E5 embedding');
        }
        for (var d = 0; d < dimension; d++) {
          embedding[d] /= norm;
        }
        final best = index.search(embedding, (request[2] as int).clamp(1, 50));
        resultPort.send([
          for (final (tag, score) in best)
            [...(tags[tag] as List).take(3), score],
        ]);
      } catch (error) {
        resultPort.send(error.toString());
      }
    }

    inbox.listen((message) {
      if (message == null) {
        shutdownRequested = true;
        final dropped = pendingRequest;
        pendingRequest = null;
        if (dropped != null) {
          (dropped[0] as SendPort).send(const <List<dynamic>>[]);
        }
        if (!done.isCompleted) done.complete();
        return;
      }
      final previous = pendingRequest;
      pendingRequest = message as List;
      if (previous != null) {
        (previous[0] as SendPort).send(const <List<dynamic>>[]);
      }
      if (!scheduled) {
        scheduled = true;
        // 通过事件队列让出一次，把同一批次已送达 inbox 的更新请求合并后只执行最新一条。
        Timer.run(processLatest);
      }
    });

    await done.future;
  } catch (error) {
    reply.send(error.toString());
  } finally {
    inbox.close();
    await session?.release();
  }
}

/// Keeps the raw int8 bytes local to this call so they can be collected as
/// soon as the rows are expanded into the index.
E5VectorIndex _loadVectorIndex(String directory, int dimension, List tags) {
  final scaleBytes = ByteData.sublistView(
    File('$directory/scales.f32').readAsBytesSync(),
  );
  if (scaleBytes.lengthInBytes % 4 != 0) {
    throw const FormatException('E5 scale file is truncated');
  }
  final scales = Float32List(scaleBytes.lengthInBytes ~/ 4);
  for (var row = 0; row < scales.length; row++) {
    scales[row] = scaleBytes.getFloat32(row * 4, Endian.little);
  }
  return E5VectorIndex.fromQuantized(
    dimension: dimension,
    values: Int8List.sublistView(
      File('$directory/vectors.i8').readAsBytesSync(),
    ),
    scales: scales,
    viewCounts: [for (final row in tags) (row as List)[3] as int],
  );
}
