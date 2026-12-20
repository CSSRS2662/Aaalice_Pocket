import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../services/android_asset_copy_service.dart';
import 'completion_models.dart';
import 'e5_search_worker.dart';

final e5CompletionSourceProvider = Provider<E5CompletionSource>((ref) {
  final source = E5CompletionSource();
  ref.onDispose(source.dispose);
  return source;
});

/// Local E5 retrieval pack; no user text or model state enters cloud backup.
class E5CompletionSource implements CompletionSource {
  E5CompletionSource({
    Duration idleUnloadTimeout = defaultIdleUnloadTimeout,
  }) : _idleUnloadTimeout = idleUnloadTimeout;

  static const Duration defaultIdleUnloadTimeout = Duration(minutes: 4);
  static const String _installStateFileName = '.install.json';

  final Duration _idleUnloadTimeout;
  Future<SendPort>? _opening;
  Isolate? _worker;
  SendPort? _port;
  Timer? _idleTimer;
  int _workerEpoch = 0;
  bool _disposed = false;
  DateTime? _retryAfter;
  final _cache = <String, List<CompletionCandidate>>{};
  final _pending = <Completer<dynamic>, ReceivePort>{};

  bool get isLoaded => _port != null || _worker != null || _opening != null;

  @override
  Future<List<CompletionCandidate>> search(CompletionQuery query) async {
    if (_disposed ||
        !query.isChinese ||
        query.token.trim().runes.length < 2 ||
        query.kind != CompletionQueryKind.tag ||
        query.relatedTag != null ||
        !(query.typedCategoryScope?.contains(TagCategory.general) ?? true)) {
      return const [];
    }
    final text = query.token.trim();
    final cached = _cache[text];
    if (cached != null) {
      _touchIdleTimer();
      return cached.take(query.limit).toList();
    }
    if (_retryAfter?.isAfter(DateTime.now()) == true) {
      throw StateError('E5 initialization failed; retry available shortly');
    }
    final epoch = _workerEpoch;
    final opening = _opening ??= _open(epoch);
    final SendPort port;
    try {
      port = await opening;
    } catch (_) {
      if (identical(_opening, opening)) {
        _opening = null;
        _retryAfter = DateTime.now().add(const Duration(seconds: 30));
      }
      rethrow;
    }
    if (_disposed || epoch != _workerEpoch) return const [];
    _touchIdleTimer();
    final response = ReceivePort();
    final completion = Completer<dynamic>();
    _pending[completion] = response;
    response.listen((message) {
      if (!completion.isCompleted) completion.complete(message);
    });
    try {
      port.send([response.sendPort, text, 50]);
      final raw = await completion.future.timeout(const Duration(seconds: 30));
      if (raw is String) throw StateError(raw);
      final results = (raw as List)
          .cast<List>()
          .map(
            (row) => CompletionCandidate(
              canonicalTag: row[0] as String,
              category: TagCategory.general,
              postCount: row[1] as int,
              translation: (row[2] as String).isEmpty ? null : row[2] as String,
              matchKind: CompletionMatchKind.fullText,
              sources: const {CompletionSourceKind.base},
              semanticScore: row[3] as double,
            ),
          )
          .toList(growable: false);
      if (!_disposed && results.isNotEmpty) {
        if (_cache.length >= 32) _cache.remove(_cache.keys.first);
        _cache[text] = results;
      }
      _touchIdleTimer();
      return results.take(query.limit).toList();
    } finally {
      _pending.remove(completion);
      response.close();
    }
  }

  void _touchIdleTimer() {
    if (_disposed || (_port == null && _worker == null)) return;
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleUnloadTimeout, () => unload());
  }

  /// 释放 E5 Worker Isolate 及其持有的 ONNX 模型与向量内存；下次中文语义补全时按需拉起。
  void unload({bool clearCache = false}) {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (clearCache) _cache.clear();
    if (_port == null && _worker == null && _opening == null) return;
    _workerEpoch++;
    final port = _port;
    final worker = _worker;
    _port = null;
    _worker = null;
    _opening = null;
    port?.send(null);
    for (final request in _pending.entries) {
      request.value.close();
      if (!request.key.isCompleted) {
        request.key.complete(const <List<dynamic>>[]);
      }
    }
    _pending.clear();
    if (worker != null) {
      // 优先让 worker 正常释放 ONNX 会话；若正忙或初始化卡住则在短暂宽限后兜底终止。
      Timer(const Duration(seconds: 2), () {
        try {
          worker.kill(priority: Isolate.immediate);
        } catch (_) {}
      });
    }
  }

  Future<SendPort> _open(int epoch) async {
    final rawManifest = await rootBundle.loadString(
      'assets/semantic_search/manifest.json',
    );
    final manifest = jsonDecode(rawManifest) as Map;
    final version = sha256.convert(utf8.encode(rawManifest)).toString();
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/semantic_search/$version');
    await directory.create(recursive: true);

    final filesMap = manifest['files'] as Map;
    final alreadyVerified = await _installStateMatches(
      directory,
      version: version,
      files: filesMap,
    );
    if (!alreadyVerified) {
      final installedFiles = <String, Map<String, int>>{};
      for (final entry in filesMap.entries) {
        if (_disposed || epoch != _workerEpoch) {
          throw StateError('E5 source unloaded');
        }
        final name = entry.key as String;
        final expected = entry.value as Map;
        final expectedBytes = expected['bytes'] as int;
        final expectedSha = expected['sha256'] as String;
        final file = File('${directory.path}/$name');
        var validExisting = false;
        if (await file.exists() && await file.length() == expectedBytes) {
          final existingSha = await Isolate.run(() => _sha256File(file.path));
          validExisting = existingSha == expectedSha;
        }
        if (!validExisting) {
          final partial = File('${file.path}.partial');
          if (Platform.isAndroid) {
            await AndroidAssetCopyService.copyAssetToFile(
              assetKey: 'assets/semantic_search/$name',
              target: partial,
            );
          } else {
            final bytes = await rootBundle.load('assets/semantic_search/$name');
            await partial.writeAsBytes(
              bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
              flush: true,
            );
          }
          if (await partial.length() != expectedBytes ||
              await Isolate.run(() => _sha256File(partial.path)) !=
                  expectedSha) {
            throw FormatException('E5 asset verification failed: $name');
          }
          await partial.rename(file.path);
        }
        final stat = await file.stat();
        installedFiles[name] = {
          'bytes': stat.size,
          'mtime': stat.modified.millisecondsSinceEpoch,
        };
      }
      await File(
        '${directory.path}/manifest.json',
      ).writeAsString(rawManifest, flush: true);
      await _writeInstallState(
        directory,
        version: version,
        files: installedFiles,
      );
      await removeStaleVersions(directory.parent, keep: version);
    }

    if (_disposed || epoch != _workerEpoch) {
      throw StateError('E5 source unloaded');
    }
    final ready = ReceivePort();
    Isolate? spawned;
    try {
      spawned = await Isolate.spawn(e5SearchWorker, (
        ready.sendPort,
        directory.path,
      ));
      final result = await ready.first.timeout(const Duration(seconds: 90));
      if (result is! SendPort) throw StateError('E5 initialization: $result');
      if (_disposed || epoch != _workerEpoch) {
        result.send(null);
        throw StateError('E5 source unloaded');
      }
      _worker = spawned;
      _port = result;
      _touchIdleTimer();
      return result;
    } catch (_) {
      spawned?.kill(priority: Isolate.immediate);
      rethrow;
    } finally {
      ready.close();
    }
  }

  static Future<bool> _installStateMatches(
    Directory directory, {
    required String version,
    required Map<dynamic, dynamic> files,
  }) async {
    try {
      final stampFile = File('${directory.path}/$_installStateFileName');
      final manifestFile = File('${directory.path}/manifest.json');
      if (!await stampFile.exists() || !await manifestFile.exists()) {
        return false;
      }
      final raw = jsonDecode(await stampFile.readAsString());
      if (raw is! Map || raw['version'] != version) return false;
      final recordedFiles = raw['files'];
      if (recordedFiles is! Map) return false;
      for (final entry in files.entries) {
        final name = entry.key as String;
        final expectedBytes = (entry.value as Map)['bytes'] as int;
        final recorded = recordedFiles[name];
        if (recorded is! Map || recorded['bytes'] != expectedBytes) {
          return false;
        }
        final stat = await File('${directory.path}/$name').stat();
        if (stat.type != FileSystemEntityType.file ||
            stat.size != expectedBytes ||
            stat.modified.millisecondsSinceEpoch != recorded['mtime']) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _writeInstallState(
    Directory directory, {
    required String version,
    required Map<String, Map<String, int>> files,
  }) async {
    final target = File('${directory.path}/$_installStateFileName');
    final temp = File('${target.path}.partial');
    await temp.writeAsString(
      jsonEncode({'version': version, 'files': files}),
      flush: true,
    );
    await temp.rename(target.path);
  }

  static Future<String> _sha256File(String path) async {
    return (await sha256.bind(File(path).openRead()).first).toString();
  }

  /// Earlier verified packs are copies of bundled assets; keeping them would
  /// leave hundreds of megabytes behind after every pack update.
  @visibleForTesting
  static Future<void> removeStaleVersions(
    Directory root, {
    required String keep,
  }) async {
    final version = RegExp(r'^[0-9a-f]{64}$');
    await for (final entity in root.list(followLinks: false)) {
      final name = entity.uri.pathSegments.lastWhere(
        (segment) => segment.isNotEmpty,
        orElse: () => '',
      );
      if (entity is! Directory || !version.hasMatch(name) || name == keep) {
        continue;
      }
      try {
        await entity.delete(recursive: true);
      } on FileSystemException {
        // A locked leftover is retried on the next initialization.
      }
    }
  }

  void dispose() {
    _disposed = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    _workerEpoch++;
    _cache.clear();
    final port = _port;
    final worker = _worker;
    _port = null;
    _worker = null;
    _opening = null;
    port?.send(null);
    for (final request in _pending.entries) {
      request.value.close();
      if (!request.key.isCompleted) {
        request.key.completeError(StateError('E5 source disposed'));
      }
    }
    _pending.clear();
    if (worker != null) {
      Timer(const Duration(seconds: 1), () {
        try {
          worker.kill(priority: Isolate.immediate);
        } catch (_) {}
      });
    }
  }
}
