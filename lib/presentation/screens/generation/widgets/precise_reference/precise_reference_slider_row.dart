import 'package:flutter/material.dart';

import '../../../../widgets/common/editable_double_field.dart';
import '../../../../widgets/common/one_line_field_width.dart';
import 'precise_reference_strength_scale.dart';

class PreciseReferenceSliderRow extends StatelessWidget {
  const PreciseReferenceSliderRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.maximum = 1,
    this.leading,
    required this.enabled,
  });

  final String label;
  final double value;
  final ValueChanged<double> onChanged;
  final double maximum;
  final Widget? leading;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    final numberStyle = style?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final position = preciseReferenceStrengthPosition(value, maximum);
    const numberMinWidth = 42.0;
    final numberWidth = EditableDoubleField.widthFor(
      context,
      value: value,
      width: numberMinWidth,
      textStyle: numberStyle,
      compact: true,
    );
    final labelWidth = oneLineFieldWidth(
      context,
      samples: [label],
      style: style,
      horizontalPadding: 0,
    );
    final typeEditor = leading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final textScaler = MediaQuery.textScalerOf(context);
            final minTypeWidth = textScaler.scale(43);
            final inline =
                typeEditor != null &&
                constraints.maxWidth >= minTypeWidth + numberWidth + 6;
            final showLabel =
                !inline ||
                constraints.maxWidth >=
                    textScaler.scale(47) + numberWidth + labelWidth + 8;
            final labelWidget = Padding(
              padding: const EdgeInsetsDirectional.only(end: 3),
              child: Text(label, style: style),
            );
            return Flex(
              direction: inline ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: inline
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.stretch,
              children: [
                if (typeEditor != null) ...[
                  Expanded(flex: inline ? 1 : 0, child: typeEditor),
                  SizedBox(width: inline ? 4 : 0, height: inline ? 0 : 4),
                ],
                Row(
                  mainAxisSize: inline ? MainAxisSize.min : MainAxisSize.max,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (inline && showLabel)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 3),
                        child: SizedBox(
                          width: 1,
                          height: 16,
                          child: ColoredBox(
                            color: theme.colorScheme.outlineVariant,
                          ),
                        ),
                      ),
                    if (showLabel)
                      inline ? labelWidget : Flexible(child: labelWidget),
                    Semantics(
                      label: label,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: inline
                              ? numberWidth
                              : constraints.maxWidth / 2,
                        ),
                        child: EditableDoubleField(
                          value: value,
                          width: numberMinWidth,
                          compact: true,
                          onChanged: onChanged,
                          textStyle: numberStyle,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
        SizedBox(
          height: 21,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
              trackHeight: 4,
              trackShape: const RoundedRectSliderTrackShape(),
              tickMarkShape: SliderTickMarkShape.noTickMark,
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 5.5,
                elevation: 0,
                pressedElevation: 0,
              ),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Semantics(
              label: label,
              child: Slider(
                value: position,
                divisions: maximum == 1 ? 20 : null,
                activeColor: enabled ? null : theme.colorScheme.outline,
                inactiveColor: theme.colorScheme.outlineVariant.withValues(
                  alpha: 0.48,
                ),
                semanticFormatterCallback: (position) =>
                    preciseReferenceStrengthAtPosition(
                      position,
                      maximum,
                    ).toStringAsFixed(2),
                onChanged: (position) => onChanged(
                  preciseReferenceStrengthAtPosition(position, maximum),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
