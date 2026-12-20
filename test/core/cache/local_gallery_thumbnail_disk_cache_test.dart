import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/core/cache/gallery_cache_manager.dart';
import 'package:nai_launcher/core/cache/local_gallery_thumbnail_disk_cache.dart';
import 'package:nai_launcher/core/cache/local_gallery_thumbnail_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory galleryDir;
  late Directory cacheDir;

  setUp(() async {
    galleryDir = await Directory.systemTemp.createTemp('nai_l2_gallery_');
    cacheDir = await Directory.systemTemp.createTemp('nai_l2_disk_cache_');
    LocalGalleryThumbnailDiskCache.instance
      ..resetForTesting()
      ..directoryOverride = cacheDir;
  });

  tearDown(() async {
    LocalGalleryThumbnailMemoryCache.instance.clear();
    PaintingBinding.instance.imageCache.clear();
    await LocalGalleryThumbnailDiskCache.instance.flushForTesting();
    LocalGalleryThumbnailDiskCache.instance.resetForTesting();
    if (await galleryDir.exists()) {
      await galleryDir.delete(recursive: true);
    }
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  });

  test('透明 PNG 首次解码写入应用缓存目录而不触碰图库目录，二次加载命中磁盘缓存并保留 alpha', () async {
    final sourceFile = File(
      '${galleryDir.path}${Platform.pathSeparator}transparent.png',
    );
    final sourceImage = img.Image(width: 400, height: 300, numChannels: 4)
      ..clear(img.ColorRgba8(10, 200, 30, 0));
    await sourceFile.writeAsBytes(img.encodePng(sourceImage), flush: true);
    final stat = await sourceFile.stat();

    final provider = LocalGalleryThumbnailProvider(
      source: LocalGallerySourceIdentity.fromRecord(
        path: sourceFile.path,
        size: stat.size,
        modifiedAt: stat.modified,
      ),
      target: const LocalGalleryThumbnailTarget(width: 128, height: 128),
      fit: LocalGalleryThumbnailFit.contain,
    );

    final firstInfo = await _resolve(provider);
    expect((firstInfo.image.width, firstInfo.image.height), (128, 96));
    firstInfo.dispose();

    await LocalGalleryThumbnailDiskCache.instance.flushForTesting();

    // 用户图库目录只能包含原始图片本身，不得产生任何派生缩略图文件。
    final galleryFiles = await galleryDir.list().toList();
    expect(galleryFiles, hasLength(1));

    final stats = await LocalGalleryThumbnailDiskCache.instance.statistics();
    expect(stats.entryCount, 1);
    expect(stats.totalBytes, greaterThan(0));
    final cachedFile = await LocalGalleryThumbnailDiskCache.instance.lookupFile(
      provider.cacheKey,
    );
    expect(cachedFile, isNotNull);

    // 清空 L1 内存缓存后，第二次加载命中 L2 磁盘缓存并完整保留透明通道与尺寸。
    PaintingBinding.instance.imageCache.clear();
    final secondInfo = await _resolve(provider);
    addTearDown(secondInfo.dispose);
    expect((secondInfo.image.width, secondInfo.image.height), (128, 96));
    final rgba = await secondInfo.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    expect(rgba, isNotNull);
    expect(rgba!.getUint8(3), 0);

    await LocalGalleryThumbnailDiskCache.instance.clear();
    final afterClear = await LocalGalleryThumbnailDiskCache.instance.statistics();
    expect(afterClear.entryCount, 0);
    expect(afterClear.totalBytes, 0);
  });

  test('超过容量预算时按修改时间淘汰最旧缩略图缓存文件', () async {
    LocalGalleryThumbnailDiskCache.instance.maxBytesOverride = 600;

    final older = File('${cacheDir.path}${Platform.pathSeparator}older.png');
    final newer = File('${cacheDir.path}${Platform.pathSeparator}newer.png');
    await older.writeAsBytes(List<int>.filled(400, 1), flush: true);
    await older.setLastModified(DateTime(2025, 1, 1));
    await newer.writeAsBytes(List<int>.filled(400, 2), flush: true);
    await newer.setLastModified(DateTime(2025, 1, 2));

    // 触发一次真实解码落盘，写入后会发现总大小超过预算并触发淘汰。
    final sourceFile = File(
      '${galleryDir.path}${Platform.pathSeparator}trigger.png',
    );
    final sourceImage = img.Image(width: 64, height: 64, numChannels: 4)
      ..clear(img.ColorRgba8(100, 120, 140, 255));
    await sourceFile.writeAsBytes(img.encodePng(sourceImage), flush: true);
    final stat = await sourceFile.stat();

    final provider = LocalGalleryThumbnailProvider(
      source: LocalGallerySourceIdentity.fromRecord(
        path: sourceFile.path,
        size: stat.size,
        modifiedAt: stat.modified,
      ),
      target: const LocalGalleryThumbnailTarget(width: 64, height: 64),
    );
    // 先调用 statistics() 初始化估算字节数，让下一次写入立即触发预算检查。
    await LocalGalleryThumbnailDiskCache.instance.statistics();
    final info = await _resolve(provider);
    info.dispose();
    await LocalGalleryThumbnailDiskCache.instance.flushForTesting();

    expect(await older.exists(), isFalse);
    final afterEvict = await LocalGalleryThumbnailDiskCache.instance.statistics();
    expect(afterEvict.totalBytes, lessThanOrEqualTo(600));
  });

  test('CacheStatistics 默认值与总字节计算兼容新增磁盘缩略图字段', () {
    final legacy = CacheStatistics(
      l1MemorySize: 10,
      l1HitRate: 0.5,
      l1MemoryBytes: 1000,
      l2HiveSize: 20,
      l2HitRate: 0.7,
      l2HiveBytes: 2000,
      l3DatabaseImageCount: 30,
      l3DatabaseMetadataCount: 25,
      totalHitRate: 0.6,
      lastUpdated: DateTime(2026, 1, 1),
    );
    expect(legacy.thumbnailDiskCacheCount, 0);
    expect(legacy.thumbnailDiskCacheBytes, 0);
    expect(legacy.totalBytes, 3000);

    final withThumbs = CacheStatistics(
      l1MemorySize: 10,
      l1HitRate: 0.5,
      l1MemoryBytes: 1000,
      l2HiveSize: 20,
      l2HitRate: 0.7,
      l2HiveBytes: 2000,
      l3DatabaseImageCount: 30,
      l3DatabaseMetadataCount: 25,
      thumbnailDiskCacheCount: 5,
      thumbnailDiskCacheBytes: 4096,
      totalHitRate: 0.6,
      lastUpdated: DateTime(2026, 1, 1),
    );
    expect(withThumbs.totalBytes, 7096);
    final roundTrip = CacheStatistics.fromJson(withThumbs.toJson());
    expect(roundTrip.thumbnailDiskCacheCount, 5);
    expect(roundTrip.thumbnailDiskCacheBytes, 4096);
  });
}

Future<ImageInfo> _resolve(ImageProvider provider) {
  final completer = Completer<ImageInfo>();
  late ImageStreamListener listener;
  final stream = provider.resolve(ImageConfiguration.empty);
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      if (!completer.isCompleted) completer.complete(info);
    },
    onError: (Object error, StackTrace? stackTrace) {
      stream.removeListener(listener);
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    },
  );
  stream.addListener(listener);
  return completer.future.timeout(const Duration(seconds: 5));
}
