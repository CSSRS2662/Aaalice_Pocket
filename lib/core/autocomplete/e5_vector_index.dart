import 'dart:typed_data';

/// Multi-view E5 vectors: each tag owns consecutive rows and scores by its best
/// row, matching the offline evaluation. Rows stay quantized as int8 with one
/// float32 scale per row to save ~136 MB RAM and 75% memory bandwidth.
class E5VectorIndex {
  E5VectorIndex._(this.dimension, this._values, this._scales, this._starts);

  factory E5VectorIndex.fromQuantized({
    required int dimension,
    required Int8List values,
    required Float32List scales,
    required List<int> viewCounts,
  }) {
    if (dimension <= 0 || dimension % 4 != 0) {
      throw ArgumentError.value(
        dimension,
        'dimension',
        'must be a multiple of 4',
      );
    }
    if (values.length != scales.length * dimension) {
      throw const FormatException('E5 vector rows and scales do not match');
    }
    final starts = Int32List(viewCounts.length + 1);
    var total = 0;
    for (var tag = 0; tag < viewCounts.length; tag++) {
      final count = viewCounts[tag];
      if (count < 1) {
        throw const FormatException('Every E5 tag needs at least one view');
      }
      starts[tag] = total;
      total += count;
    }
    starts[viewCounts.length] = total;
    if (total != scales.length) {
      throw const FormatException(
        'E5 view counts do not match the vector rows',
      );
    }
    return E5VectorIndex._(dimension, values, scales, starts);
  }

  final int dimension;
  final Int8List _values;
  final Float32List _scales;
  final Int32List _starts;

  int get tagCount => _starts.length - 1;

  int get viewCount => _starts[tagCount];

  /// Tag positions with their best cosine score, highest first. Ties keep the
  /// earlier tag, as the single-view pack did.
  List<(int, double)> search(Float32List query, int limit) {
    if (query.length != dimension) {
      throw ArgumentError.value(query.length, 'query', 'dimension mismatch');
    }
    final dim = dimension;
    final values = _values;
    final scales = _scales;
    final starts = _starts;
    final best = <(int, double)>[];
    for (var tag = 0; tag < tagCount; tag++) {
      var score = double.negativeInfinity;
      final endView = starts[tag + 1];
      for (var view = starts[tag]; view < endView; view++) {
        var acc0 = 0.0;
        var acc1 = 0.0;
        var acc2 = 0.0;
        var acc3 = 0.0;
        var offset = view * dim;
        for (var d = 0; d < dim; d += 4) {
          acc0 += values[offset] * query[d];
          acc1 += values[offset + 1] * query[d + 1];
          acc2 += values[offset + 2] * query[d + 2];
          acc3 += values[offset + 3] * query[d + 3];
          offset += 4;
        }
        final value = (acc0 + acc1 + acc2 + acc3) * scales[view];
        if (value > score) score = value;
      }
      if (best.length == limit && score <= best.last.$2) continue;
      final position = best.indexWhere((item) => score > item.$2);
      best.insert(position < 0 ? best.length : position, (tag, score));
      if (best.length > limit) best.removeLast();
    }
    return best;
  }
}
