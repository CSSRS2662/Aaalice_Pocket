import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../core/utils/app_logger.dart';

/// Bytes of history images that live in files rather than in memory.
///
/// Holds the most recently used images up to [effectiveBudgetBytes], so a long
/// history does not keep every PNG in memory. [prefetch] reads ahead off the UI
/// thread; [read] is the synchronous fallback for an image nobody prefetched.
abstract final class GeneratedImageFileCache {
  static const int budgetBytes = 96 * 1024 * 1024;
  static const int mobileBudgetBytes = 32 * 1024 * 1024;
  static const int _maxConcurrentPrefetchReads = 4;

  @visibleForTesting
  static int? budgetBytesOverride;

  static int get effectiveBudgetBytes =>
      budgetBytesOverride ??
      ((Platform.isAndroid || Platform.isIOS)
          ? mobileBudgetBytes
          : budgetBytes);

  static final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  static final Map<String, Future<void>> _pending = {};
  static final Queue<Completer<void>> _readWaiters = Queue();
  static int _activePrefetchReads = 0;
  static int _size = 0;

  static Uint8List read(String path) {
    final cached = _touch(path);
    if (cached != null) return cached;
    try {
      return _put(path, File(path).readAsBytesSync());
    } on Object catch (error) {
      AppLogger.w('History image $path is unreadable: $error', 'History');
      return Uint8List(0);
    }
  }

  /// Loads [paths] into the cache without blocking the UI thread.
  static Future<void> prefetch(Iterable<String> paths) => Future.wait([
    for (final path in paths)
      if (!_cache.containsKey(path))
        _pending[path] ??= _prefetchSingle(path).whenComplete(() {
          _pending.remove(path);
        }),
  ]);

  static Future<void> _prefetchSingle(String path) async {
    if (_activePrefetchReads < _maxConcurrentPrefetchReads) {
      _activePrefetchReads++;
    } else {
      final waiter = Completer<void>();
      _readWaiters.add(waiter);
      await waiter.future;
    }
    try {
      if (_cache.containsKey(path)) return;
      final bytes = await File(path).readAsBytes();
      _put(path, bytes);
    } catch (_) {
    } finally {
      if (_readWaiters.isNotEmpty) {
        _readWaiters.removeFirst().complete();
      } else {
        _activePrefetchReads--;
      }
    }
  }

  static bool isCached(String path) => _cache.containsKey(path);

  /// The cached bytes of [path], without touching the file.
  static Uint8List? peek(String path) => _touch(path);

  /// The bytes of [path], read off the UI thread when they are not cached;
  /// empty when the file cannot be read, like [read].
  static Future<Uint8List> load(String path) async {
    final cached = _touch(path);
    if (cached != null) return cached;
    await prefetch([path]);
    final loaded = _touch(path);
    if (loaded != null) return loaded;
    try {
      // Evicted again before we looked: keep these bytes for the caller.
      return _put(path, await File(path).readAsBytes());
    } on Object catch (error) {
      AppLogger.w('History image $path is unreadable: $error', 'History');
      return Uint8List(0);
    }
  }

  /// Caches [bytes] already in memory as the content of [path].
  static void remember(String path, Uint8List bytes) => _put(path, bytes);

  static void evict(String path) {
    final removed = _cache.remove(path);
    if (removed != null) _size -= removed.length;
  }

  static void clear() {
    _cache.clear();
    _size = 0;
  }

  static Uint8List? _touch(String path) {
    final cached = _cache.remove(path);
    if (cached != null) _cache[path] = cached;
    return cached;
  }

  static Uint8List _put(String path, Uint8List bytes) {
    final existing = _touch(path);
    if (existing != null) return existing;
    _cache[path] = bytes;
    _size += bytes.length;
    final budget = effectiveBudgetBytes;
    while (_size > budget && _cache.length > 1) {
      final oldest = _cache.keys.first;
      _size -= _cache.remove(oldest)!.length;
    }
    return bytes;
  }
}
