import 'dart:async';
import 'dart:collection';
import 'dart:isolate';

import 'package:flutter/services.dart';

import 'prompt_token_encoder.dart';
import 'qwen_prompt_token_encoder.dart';
import 't5_prompt_token_encoder.dart';

/// 支持单次批量计数的分词器扩展接口，避免多次 IPC 往返。
abstract class BatchPromptTokenEncoder implements PromptTokenEncoder {
  Future<List<int>> countTokensBatch(List<String> texts);
}

enum PromptTokenizerFamily { t5, qwen35 }

/// 将 T5 / Qwen 词表解压解析与分词计数全部放在常驻轻量后台 Isolate 执行，
/// 避免 1.3MB gzip 词表解析与长提示词 BPE/SentencePiece 分词阻塞 UI 线程。
class BackgroundPromptTokenEncoder implements BatchPromptTokenEncoder {
  BackgroundPromptTokenEncoder({
    required PromptTokenizerFamily family,
    required String assetPath,
  }) : _family = family,
       _assetPath = assetPath;

  final PromptTokenizerFamily _family;
  final String _assetPath;

  static final _TokenizerWorkerClient _worker = _TokenizerWorkerClient();

  @override
  Future<int> countTokens(String text) async {
    if (text.isEmpty) return 0;
    final counts = await countTokensBatch([text]);
    return counts.first;
  }

  @override
  Future<List<int>> countTokensBatch(List<String> texts) {
    if (texts.isEmpty) return Future<List<int>>.value(const []);
    return _worker.countBatch(
      family: _family,
      assetPath: _assetPath,
      texts: texts,
    );
  }
}

class _TokenizerWorkerClient {
  Isolate? _isolate;
  SendPort? _sendPort;
  ReceivePort? _responses;
  ReceivePort? _exitPort;
  Future<SendPort>? _starting;
  final Map<String, Future<void>> _loadedAssets = {};
  final Map<int, Completer<Object?>> _pending = {};
  int _nextId = 1;

  Future<List<int>> countBatch({
    required PromptTokenizerFamily family,
    required String assetPath,
    required List<String> texts,
  }) async {
    final port = await _ensureWorker();
    await _ensureAssetLoaded(port, family: family, assetPath: assetPath);
    final result = await _send(port, {
      'op': 'countBatch',
      'key': _assetKey(family, assetPath),
      'texts': texts,
    });
    return (result as List<dynamic>).cast<int>();
  }

  String _assetKey(PromptTokenizerFamily family, String assetPath) =>
      '${family.name}:$assetPath';

  Future<SendPort> _ensureWorker() {
    final port = _sendPort;
    if (port != null) return Future<SendPort>.value(port);
    return _starting ??= _startWorker();
  }

  Future<SendPort> _startWorker() async {
    final ready = Completer<SendPort>();
    final responses = ReceivePort();
    final exitPort = ReceivePort();
    responses.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is List && message.length == 3) {
        final id = message[0] as int;
        final ok = message[1] as bool;
        final payload = message[2];
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;
        if (ok) {
          completer.complete(payload);
        } else {
          completer.completeError(StateError(payload.toString()));
        }
      }
    });
    exitPort.listen((_) {
      _resetWorker('Prompt tokenizer worker exited unexpectedly');
    });

    try {
      _isolate = await Isolate.spawn(
        _promptTokenizerWorkerMain,
        responses.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'PromptTokenizerWorker',
      );
      _responses = responses;
      _exitPort = exitPort;
      final port = await ready.future;
      _sendPort = port;
      return port;
    } catch (error) {
      responses.close();
      exitPort.close();
      _starting = null;
      rethrow;
    }
  }

  Future<void> _ensureAssetLoaded(
    SendPort port, {
    required PromptTokenizerFamily family,
    required String assetPath,
  }) {
    final key = _assetKey(family, assetPath);
    final existing = _loadedAssets[key];
    if (existing != null) return existing;
    final future = () async {
      final data = await rootBundle.load(assetPath);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      await _send(port, {
        'op': 'load',
        'key': key,
        'family': family.name,
        'bytes': TransferableTypedData.fromList([bytes]),
      });
    }().catchError((Object error) {
      _loadedAssets.remove(key);
      throw error;
    });
    _loadedAssets[key] = future;
    return future;
  }

  Future<Object?> _send(SendPort port, Map<String, Object?> request) {
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    port.send({...request, 'id': id});
    return completer.future;
  }

  void _resetWorker(String reason) {
    _sendPort = null;
    _starting = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _loadedAssets.clear();
    _responses?.close();
    _responses = null;
    _exitPort?.close();
    _exitPort = null;
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(StateError(reason));
      }
    }
  }
}

void _promptTokenizerWorkerMain(SendPort replyPort) {
  final inbox = ReceivePort();
  replyPort.send(inbox.sendPort);

  final encoders = <String, _WorkerEncoderEntry>{};

  inbox.listen((message) async {
    if (message is! Map) return;
    final id = message['id'] as int?;
    if (id == null) return;
    try {
      final op = message['op'] as String?;
      final key = message['key'] as String;
      if (op == 'load') {
        if (!encoders.containsKey(key)) {
          final family = message['family'] as String;
          final transferable = message['bytes'] as TransferableTypedData;
          final bytes = transferable.materialize().asUint8List();
          final PromptTokenEncoder encoder =
              family == PromptTokenizerFamily.qwen35.name
              ? QwenPromptTokenEncoder.fromCompressedBytes(bytes)
              : T5PromptTokenEncoder.fromModelBytes(bytes);
          encoders[key] = _WorkerEncoderEntry(encoder);
        }
        replyPort.send([id, true, null]);
        return;
      }
      if (op == 'countBatch') {
        final entry = encoders[key];
        if (entry == null) {
          throw StateError('Tokenizer "$key" not loaded in worker');
        }
        final texts = (message['texts'] as List<dynamic>).cast<String>();
        final counts = List<int>.filled(texts.length, 0);
        for (var i = 0; i < texts.length; i++) {
          counts[i] = await entry.count(texts[i]);
        }
        replyPort.send([id, true, counts]);
        return;
      }
      throw StateError('Unknown tokenizer worker op: $op');
    } catch (error) {
      replyPort.send([id, false, error.toString()]);
    }
  });
}

class _WorkerEncoderEntry {
  _WorkerEncoderEntry(this.encoder);

  static const int _cacheLimit = 1024;

  final PromptTokenEncoder encoder;
  final LinkedHashMap<String, int> _cache = LinkedHashMap<String, int>();

  Future<int> count(String text) async {
    if (text.isEmpty) return 0;
    final cached = _cache.remove(text);
    if (cached != null) {
      _cache[text] = cached;
      return cached;
    }
    final count = await encoder.countTokens(text);
    if (_cache.length >= _cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
    _cache[text] = count;
    return count;
  }
}
