import 'dart:async';
import 'dart:collection';

import '../utils/image_header_dimensions.dart';

/// 按文件路径缓存图片宽高比，供库页面的瀑布流在构建卡片前确定高度。
///
/// 库条目的原图导入后不会原地改写，路径即可作为键；读取失败按方形处理。
class ImageFileAspectRatioCache {
  ImageFileAspectRatioCache._();

  static final instance = ImageFileAspectRatioCache._();

  static const int _capacity = 4096;
  static const int _maxConcurrentReads = 6;

  final LinkedHashMap<String, double> _ratios = LinkedHashMap();
  final Map<String, Future<void>> _pending = {};
  final Queue<Completer<void>> _readWaiters = Queue();
  int _activeReads = 0;

  /// 已知的宽高比；未知时返回 null。
  double? ratioOf(String path) {
    final cached = _ratios.remove(path);
    if (cached != null) _ratios[path] = cached;
    return cached;
  }

  /// 为尚未知道宽高比的文件读取文件头。
  Future<void> resolve(Iterable<String> paths) {
    final work = <Future<void>>[];
    for (final path in paths) {
      if (_ratios.containsKey(path)) continue;
      work.add(
        _pending[path] ??= _read(
          path,
        ).whenComplete(() => _pending.remove(path)),
      );
    }
    return Future.wait(work);
  }

  Future<void> _acquireReadSlot() async {
    if (_activeReads < _maxConcurrentReads) {
      _activeReads++;
      return;
    }
    final waiter = Completer<void>();
    _readWaiters.add(waiter);
    await waiter.future;
  }

  void _releaseReadSlot() {
    if (_readWaiters.isNotEmpty) {
      _readWaiters.removeFirst().complete();
    } else {
      _activeReads--;
    }
  }

  Future<void> _read(String path) async {
    await _acquireReadSlot();
    try {
      final size = await ImageHeaderDimensions.read(path);
      _ratios.remove(path);
      _ratios[path] = size == null ? 1.0 : size.width / size.height;
      while (_ratios.length > _capacity) {
        _ratios.remove(_ratios.keys.first);
      }
    } finally {
      _releaseReadSlot();
    }
  }
}
