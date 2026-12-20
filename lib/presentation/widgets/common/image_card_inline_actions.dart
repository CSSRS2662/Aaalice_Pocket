import 'dart:async';

import 'package:flutter/material.dart';

import 'image_card_action.dart';
import 'image_card_action_dispatch.dart';
import 'image_card_action_region.dart';

/// Reference forms keep their inline controls while sharing action execution
/// and context-menu semantics with image tiles.
class ImageCardInlineActions extends StatelessWidget {
  const ImageCardInlineActions({
    super.key,
    required this.actions,
    this.direction = Axis.horizontal,
    this.buttonSize = const Size.square(48),
    this.showDividers = false,
  });
  final List<ImageCardAction> actions;
  final Axis direction;
  final Size buttonSize;
  final bool showDividers;

  @override
  Widget build(BuildContext context) => ImageCardActionRegion(
    actions: actions,
    builder: (context, bound) => Flex(
      direction: direction,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, action)
            in bound.where((action) => action.visible).indexed) ...[
          if (showDividers && index > 0)
            SizedBox(
              width: 1,
              height: 14,
              child: ColoredBox(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          SizedBox.fromSize(
            size: buttonSize,
            child: IconButton(
              key: action.key,
              tooltip: action.label,
              onPressed: action.canInvoke
                  ? () => unawaited(dispatchImageCardAction(context, action))
                  : null,
              icon: action.isLoading
                  ? SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        value: MediaQuery.disableAnimationsOf(context)
                            ? .72
                            : null,
                      ),
                    )
                  : Icon(action.icon, size: 18, color: action.iconColor),
            ),
          ),
        ],
      ],
    ),
  );
}
