import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../core/utils/localization_extension.dart';
import '../../../../providers/image_generation_provider.dart';
import 'generation_loading_indicator.dart';

class GenerationActiveLabel extends ConsumerWidget {
  const GenerationActiveLabel({super.key, this.showLoadingIndicator = false});

  final bool showLoadingIndicator;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(
      imageGenerationNotifierProvider.select(
        (state) => (
          current: state.currentImage,
          total: state.totalImages,
          percent: state.progress >= 1
              ? null
              : (state.progress * 100).clamp(0, 99).round(),
          completed: state.currentImages.length,
          loadingStyle:
              showLoadingIndicator && state.isBusy && state.progress < 1
              ? state.loadingStyle
              : null,
        ),
      ),
    );
    final total = data.total > 0
        ? data.total
        : data.completed > 0
        ? data.completed
        : 1;
    final percent = data.percent;
    final current = data.current == 0 && percent == null
        ? total
        : data.current.clamp(1, total);
    final label = percent == null
        ? '$current/$total'
        : '$current/$total $percent%';
    return Semantics(
      label: '${context.l10n.common_cancel} · $label',
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.stop_circle_outlined, size: 20),
            const SizedBox(width: 6),
            Text(
              label,
              key: const ValueKey('generation-active-progress'),
              softWrap: false,
            ),
            if (data.loadingStyle case final style?) ...[
              const SizedBox(width: 6),
              GenerationLoadingIndicator(style: style),
            ],
          ],
        ),
      ),
    );
  }
}
