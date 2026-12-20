import 'dart:collection';

import 'package:flutter/material.dart';

import '../../../../core/utils/prompt_edit_document.dart';
import '../../../../core/utils/prompt_exclusion.dart';
import '../../../widgets/prompt/prompt_exclusion_scope.dart';

/// Two-line preview of a prompt section: whole tags only, then `+N` for the
/// tags that did not fit instead of an ellipsis.
class PromptGroupSummary extends StatelessWidget {
  const PromptGroupSummary({
    super.key,
    required this.text,
    required this.style,
    required this.emptyLabel,
    this.roleAt,
    this.lineLimit = maxLines,
  });

  static const int maxLines = 2;
  static const int _fitCacheLimit = 512;
  static final LinkedHashMap<Object, int> _fitCache =
      LinkedHashMap<Object, int>();

  final String text;
  final TextStyle style;
  final String emptyLabel;
  final PromptExclusionRole? Function(int offset)? roleAt;
  final int lineLimit;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = PromptEditDocument.parse(text);
    if (items.isEmpty) {
      return Text(
        emptyLabel,
        style: style.copyWith(color: colors.onSurfaceVariant),
        maxLines: lineLimit,
        overflow: TextOverflow.ellipsis,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final textScaler = MediaQuery.textScalerOf(context);
        final direction = Directionality.of(context);
        TextSpan build(int shown) => summarySpan(
          items,
          shown,
          style: style,
          colors: colors,
          roleAt: roleAt,
        );
        final widthKey = constraints.maxWidth.isFinite
            ? (constraints.maxWidth * 2).round()
            : -1;
        final roleKey = _roleSignature(items, roleAt);
        final cacheKey = (
          text,
          widthKey,
          textScaler,
          style.fontSize,
          style.fontWeight,
          style.fontFamily,
          style.letterSpacing,
          style.height,
          direction,
          lineLimit,
          roleKey,
        );
        var shown = _fitCache.remove(cacheKey);
        if (shown != null) {
          _fitCache[cacheKey] = shown;
        } else {
          shown = fitShownCount(
            itemCount: items.length,
            build: build,
            maxWidth: constraints.maxWidth,
            textScaler: textScaler,
            textDirection: direction,
            lineLimit: lineLimit,
          );
          if (_fitCache.length >= _fitCacheLimit) {
            _fitCache.remove(_fitCache.keys.first);
          }
          _fitCache[cacheKey] = shown;
        }
        return Text.rich(
          build(shown),
          maxLines: lineLimit,
          overflow: TextOverflow.clip,
        );
      },
    );
  }

  static int? _roleSignature(
    List<PromptEditSpan> items,
    PromptExclusionRole? Function(int offset)? roleAt,
  ) {
    if (roleAt == null) return null;
    var hash = 0;
    for (final item in items) {
      final start = item.contentStart;
      if (start == null) continue;
      final role = roleAt(start);
      if (role != null) {
        hash = Object.hash(hash, start, role);
      }
    }
    return hash;
  }

  /// The largest number of leading items whose preview, including the `+N`
  /// remainder, still fits in [maxLines]. At least one item is always shown.
  @visibleForTesting
  static int fitShownCount({
    required int itemCount,
    required TextSpan Function(int shown) build,
    required double maxWidth,
    required TextScaler textScaler,
    required TextDirection textDirection,
    int lineLimit = maxLines,
  }) {
    bool fits(int shown) {
      final painter = TextPainter(
        text: build(shown),
        maxLines: lineLimit,
        textScaler: textScaler,
        textDirection: textDirection,
      )..layout(maxWidth: maxWidth);
      final exceeded = painter.didExceedMaxLines;
      painter.dispose();
      return !exceeded;
    }

    if (itemCount <= 1 || fits(itemCount)) return itemCount;
    var low = 1;
    var high = itemCount - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (fits(mid)) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// Raw prompt text of the first [shown] items, weight syntax dimmed and
  /// disabled tags struck through, followed by the hidden tag count.
  static TextSpan summarySpan(
    List<PromptEditSpan> items,
    int shown, {
    required TextStyle style,
    required ColorScheme colors,
    PromptExclusionRole? Function(int offset)? roleAt,
  }) {
    final dim = TextStyle(color: colors.onSurfaceVariant);
    final children = <InlineSpan>[];
    for (var index = 0; index < shown && index < items.length; index++) {
      if (index > 0) children.add(const TextSpan(text: ', '));
      final item = items[index];
      void append(PromptEditSpan item) {
        final role = roleAt?.call(item.start);
        final color = promptExclusionColor(colors, role);
        final labelStyle = color == null ? null : TextStyle(color: color);
        if (item.disabled) {
          children.add(
            TextSpan(
              text: item.text,
              style: dim.copyWith(decoration: TextDecoration.lineThrough),
            ),
          );
        } else if (item.children.isNotEmpty && roleAt != null) {
          var cursor = item.start;
          for (final child in item.children) {
            children.add(
              TextSpan(
                text: item.raw.substring(
                  cursor - item.start,
                  child.start - item.start,
                ),
                style: dim,
              ),
            );
            append(child);
            cursor = child.end;
          }
          children.add(
            TextSpan(text: item.raw.substring(cursor - item.start), style: dim),
          );
        } else if (item.prefix.isNotEmpty || item.suffix.isNotEmpty) {
          children.addAll([
            TextSpan(text: item.prefix, style: dim),
            TextSpan(text: item.label, style: labelStyle),
            TextSpan(text: item.suffix, style: dim),
          ]);
        } else {
          children.add(TextSpan(text: item.raw, style: labelStyle));
        }
      }

      append(item);
    }
    final hidden = hiddenTagCount(items, shown);
    if (hidden > 0) {
      children.add(
        TextSpan(
          text: ' +$hidden',
          style: TextStyle(color: colors.primary, fontWeight: FontWeight.w700),
        ),
      );
    }
    return TextSpan(style: style, children: children);
  }

  /// Tags left out of the preview; a weighted group counts each of its tags.
  static int hiddenTagCount(List<PromptEditSpan> items, int shown) {
    var count = 0;
    for (final item in items.skip(shown)) {
      count += item.disabled ? 1 : item.leaves.length;
    }
    return count;
  }
}
