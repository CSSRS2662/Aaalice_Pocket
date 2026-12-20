import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../platform/platform_capabilities.dart';
import '../utils/app_logger.dart';
import 'local_gallery_thumbnail_provider.dart';

/// 本地 L2 磁盘缩略图缓存统计。
@immutable
class LocalGalleryThumbnailDiskStatistics {
  const LocalGalleryThumbnailDiskStatistics({
    required this.entryCount,
    required this.totalBytes,
  });

  static const empty = LocalGalleryThumbnailDiskStatistics(
    entryCount: 0,
    totalBytes: 0,
  );

  final int entryCount;
  final int totalBytes;
}

class _PendingDiskStoreJob {
  const _PendingDiskStoreJob({required this.key, required this.imageInfo});

  final LocalGalleryThumbnailKey key;
  final ImageInfo imageInfo;
}

/// 本地画廊缩略图 L2 磁盘缓存。
///
/// 始终存放在系统应用缓存目录 `<appCacheDir>/local_gallery_thumbnails/`，
/// 绝不写入用户的图库目录。单张缩略图以 PNG 格式保存，保留透明通道并精确匹配
/// 解码目标像素尺寸；动图由调用方跳过，不写入磁盘缓存。
class LocalGalleryThumbnailDiskCache {
  LocalGalleryThumbnailDiskCache._();

  static final LocalGalleryThumbnailDiskCache instance =
      LocalGalleryThumbnailDiskCache._();

  static const String _subDirectoryName = 'local_gallery_thumbnails';
  static const int _mobileBudgetBytes = 120 * 1024 * 1024;
  static const int _desktopBudgetBytes = 240 * 1024 * 1024;
  static const double _evictTargetRatio = 0.8;
  static const int _maxConcurrentStores = 2;
  static const int _maxQueuedStores = 8;
  static const int _evictCheckStride = 24;
  static const Duration _touchMinInterval = Duration(minutes: 5);

  @visibleForTesting
  Directory? directoryOverride;

  @visibleForTesting
  int? maxBytesOverride;

  Future<Directory?>? _directoryFuture;
  bool _unavailable = false;
  final Queue<_PendingDiskStoreJob> _storeQueue = Queue();
  final Set<String> _inFlightHashes = {};
  int _activeStores = 0;
  int _writesSinceEvictCheck = 0;
  int? _estimatedBytes;
  bool _evictionInFlight = false;

  int get maxBytes =>
      maxBytesOverride ??
      (PlatformCapabilities.current.isMobile
          ? _mobileBudgetBytes
          : _desktopBudgetBytes);

  /// 生成稳定的磁盘缓存文件哈希键。
  static String hashForKey(LocalGalleryThumbnailKey key) {
    final raw =
        '${key.source.path}|${key.source.size}|${key.source.modifiedAtMillis}|'
        '${key.target.width}x${key.target.height}|${key.fit.name}';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  /// 查询命中的磁盘缓存文件；未命中或缓存不可用时返回 null。
  Future<File?> lookupFile(LocalGalleryThumbnailKey key) async {
    final dir = await _resolveDirectory();
    if (dir == null) return null;
    final file = File(p.join(dir.path, '${hashForKey(key)}.png'));
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
        return null;
      }
      final age = DateTime.now().difference(stat.modified);
      if (age >= _touchMinInterval) {
        unawaited(
          file.setLastModified(DateTime.now()).catchError((Object _) => file),
        );
      }
      return file;
    } catch (_) {
      return null;
    }
  }

  /// 删除损坏或失效的单个缓存文件。
  Future<void> evictKey(LocalGalleryThumbnailKey key) async {
    final dir = await _resolveDirectory();
    if (dir == null) return;
    final file = File(p.join(dir.path, '${hashForKey(key)}.png'));
    try {
      if (await file.exists()) {
        final len = await file.length();
        await file.delete();
        if (_estimatedBytes != null) {
          _estimatedBytes = (_estimatedBytes! - len).clamp(0, 1 << 60);
        }
      }
    } catch (_) {}
  }

  /// 将已解码的单帧 [ImageInfo] 加入后台写入队列；所有权移交给本方法并在完成后释放。
  void scheduleStore(LocalGalleryThumbnailKey key, ImageInfo imageInfo) {
    if (_unavailable) {
      imageInfo.dispose();
      return;
    }
    final hash = hashForKey(key);
    if (_inFlightHashes.contains(hash)) {
      imageInfo.dispose();
      return;
    }
    if (_storeQueue.length >= _maxQueuedStores) {
      // 队列已满时优先释放最老的待写帧，避免在快速滚动期间堆积 GPU 图像句柄。
      final dropped = _storeQueue.removeFirst();
      _inFlightHashes.remove(hashForKey(dropped.key));
      dropped.imageInfo.dispose();
    }
    _inFlightHashes.add(hash);
    _storeQueue.add(_PendingDiskStoreJob(key: key, imageInfo: imageInfo));
    _drainStoreQueue();
  }

  void _drainStoreQueue() {
    while (_activeStores < _maxConcurrentStores && _storeQueue.isNotEmpty) {
      final job = _storeQueue.removeFirst();
      _activeStores++;
      unawaited(_runStoreJob(job));
    }
  }

  Future<void> _runStoreJob(_PendingDiskStoreJob job) async {
    final hash = hashForKey(job.key);
    try {
      final dir = await _resolveDirectory();
      if (dir == null) return;
      final targetPath = p.join(dir.path, '$hash.png');
      final targetFile = File(targetPath);
      if (await targetFile.exists()) return;

      final byteData = await job.imageInfo.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (byteData == null || byteData.lengthInBytes == 0) return;

      final bytes = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      final tempFile = File(
        '$targetPath.${DateTime.now().microsecondsSinceEpoch}.partial',
      );
      try {
        await tempFile.writeAsBytes(bytes, flush: false);
        if (await targetFile.exists()) {
          await tempFile.delete();
        } else {
          await tempFile.rename(targetPath);
          if (_estimatedBytes != null) {
            _estimatedBytes = _estimatedBytes! + bytes.length;
          }
          _writesSinceEvictCheck++;
          if (_writesSinceEvictCheck >= _evictCheckStride ||
              (_estimatedBytes != null && _estimatedBytes! > maxBytes)) {
            _writesSinceEvictCheck = 0;
            unawaited(_enforceBudget(dir));
          }
        }
      } catch (_) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
      }
    } catch (error) {
      AppLogger.d(
        'Failed to persist local gallery thumbnail: $error',
        'ThumbnailDiskCache',
      );
    } finally {
      job.imageInfo.dispose();
      _inFlightHashes.remove(hash);
      _activeStores--;
      _drainStoreQueue();
    }
  }

  Future<void> _enforceBudget(Directory dir) async {
    if (_evictionInFlight) return;
    _evictionInFlight = true;
    try {
      final entries = <({File file, int size, DateTime modified})>[];
      var totalBytes = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.partial')) {
          try {
            final stat = await entity.stat();
            if (DateTime.now().difference(stat.modified) >
                const Duration(minutes: 2)) {
              await entity.delete();
            }
          } catch (_) {}
          continue;
        }
        try {
          final stat = await entity.stat();
          totalBytes += stat.size;
          entries.add((
            file: entity,
            size: stat.size,
            modified: stat.modified,
          ));
        } catch (_) {}
      }
      _estimatedBytes = totalBytes;
      final limit = maxBytes;
      if (totalBytes <= limit) return;

      final targetBytes = (limit * _evictTargetRatio).floor();
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      var remaining = totalBytes;
      for (final entry in entries) {
        if (remaining <= targetBytes) break;
        try {
          await entry.file.delete();
          remaining -= entry.size;
        } catch (_) {}
      }
      _estimatedBytes = remaining.clamp(0, 1 << 60);
    } catch (_) {
    } finally {
      _evictionInFlight = false;
    }
  }

  /// 读取磁盘缩略图缓存统计。
  Future<LocalGalleryThumbnailDiskStatistics> statistics() async {
    final dir = await _resolveDirectory();
    if (dir == null) return LocalGalleryThumbnailDiskStatistics.empty;
    var count = 0;
    var bytes = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File || entity.path.endsWith('.partial')) continue;
        try {
          final stat = await entity.stat();
          count++;
          bytes += stat.size;
        } catch (_) {}
      }
      _estimatedBytes = bytes;
    } catch (_) {
      return LocalGalleryThumbnailDiskStatistics.empty;
    }
    return LocalGalleryThumbnailDiskStatistics(
      entryCount: count,
      totalBytes: bytes,
    );
  }

  /// 清空磁盘缩略图缓存目录。
  Future<void> clear() async {
    while (_storeQueue.isNotEmpty) {
      final job = _storeQueue.removeFirst();
      _inFlightHashes.remove(hashForKey(job.key));
      job.imageInfo.dispose();
    }
    final dir = await _resolveDirectory();
    if (dir == null) return;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
      _estimatedBytes = 0;
      _writesSinceEvictCheck = 0;
    } catch (_) {}
  }

  /// 等待当前正在执行的后台写盘与淘汰任务完成（仅供测试使用）。
  @visibleForTesting
  Future<void> flushForTesting() async {
    for (var attempt = 0; attempt < 200; attempt++) {
      if (_activeStores == 0 && _storeQueue.isEmpty && !_evictionInFlight) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  @visibleForTesting
  void resetForTesting() {
    while (_storeQueue.isNotEmpty) {
      final job = _storeQueue.removeFirst();
      job.imageInfo.dispose();
    }
    _inFlightHashes.clear();
    directoryOverride = null;
    maxBytesOverride = null;
    _directoryFuture = null;
    _unavailable = false;
    _estimatedBytes = null;
    _writesSinceEvictCheck = 0;
  }

  Future<Directory?> _resolveDirectory() {
    final override = directoryOverride;
    if (override != null) {
      return _ensureDirectory(override);
    }
    if (_unavailable) return Future<Directory?>.value(null);
    return _directoryFuture ??= _initCacheDirectory();
  }

  Future<Directory?> _initCacheDirectory() async {
    try {
      final baseDir = await getApplicationCacheDirectory();
      final cacheDir = Directory(p.join(baseDir.path, _subDirectoryName));
      return await _ensureDirectory(cacheDir);
    } catch (_) {
      _unavailable = true;
      _directoryFuture = null;
      return null;
    }
  }

  Future<Directory?> _ensureDirectory(Directory dir) async {
    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (_) {
      return null;
    }
  }
}
