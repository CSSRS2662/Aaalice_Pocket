import 'package:flutter/material.dart';

import '../../../../../core/constants/model_capabilities.dart';
import '../../../../../core/enums/precise_ref_type.dart';
import '../../../../../core/extensions/precise_ref_type_extensions.dart';
import '../../../../../core/utils/localization_extension.dart';
import '../../../../../data/models/image/image_params.dart';
import '../../../../themes/core/input_surface_style.dart';
import '../../../../widgets/common/decoded_memory_image.dart';
import '../../../../widgets/common/hover_image_preview.dart';
import '../../../../widgets/common/image_card_action.dart';
import '../../../../widgets/common/image_viewport_surface.dart';
import 'precise_reference_card_header.dart';
import 'precise_reference_slider_row.dart';
import 'precise_reference_warning.dart';

class PreciseReferenceImageCard extends StatelessWidget {
  const PreciseReferenceImageCard({
    super.key,
    required this.index,
    required this.grouped,
    required this.reference,
    required this.capabilities,
    required this.outfitWillBeSkipped,
    required this.onRemove,
    required this.onSaveToLibrary,
    required this.onEnabledChanged,
    required this.onTypeChanged,
    required this.onPreferSameOutfitChanged,
    required this.onStrengthChanged,
    required this.onFidelityChanged,
  });

  final int index;
  final bool grouped;
  final PreciseReference reference;
  final PreciseReferenceCapabilities capabilities;
  final bool outfitWillBeSkipped;
  final VoidCallback onRemove;
  final ImageCardCallback onSaveToLibrary;
  final ValueChanged<bool> onEnabledChanged;
  final ValueChanged<PreciseRefType> onTypeChanged;
  final ValueChanged<bool?> onPreferSameOutfitChanged;
  final ValueChanged<double> onStrengthChanged;
  final ValueChanged<double> onFidelityChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final showPreference =
        capabilities.supportsOutfit &&
        reference.type.acceptsSameOutfitPreference;
    return Container(
      padding: EdgeInsets.fromLTRB(
        grouped ? 6 : 8,
        grouped ? 6 : 8,
        grouped ? 6 : 8,
        3,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: AnimatedOpacity(
        key: ValueKey('precise-reference-enabled-opacity-$index'),
        opacity: reference.enabled ? 1.0 : 0.64,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context),
            if (outfitWillBeSkipped &&
                reference.type == PreciseRefType.costume) ...[
              const SizedBox(height: 8),
              PreciseReferenceWarning(
                message: l10n.preciseRef_outfitUnsupported,
              ),
            ],
            const SizedBox(height: 4),
            PreciseReferenceSliderRow(
              label: l10n.preciseRef_strength,
              value: reference.strength,
              maximum: capabilities.strengthSliderMax,
              enabled: reference.enabled,
              onChanged: onStrengthChanged,
              leading: _buildTypeDropdown(context),
            ),
            if (showPreference) _buildOutfitPreference(context),
            if (capabilities.supportsFidelity)
              PreciseReferenceSliderRow(
                label: l10n.preciseRef_fidelity,
                value: reference.fidelity,
                enabled: reference.enabled,
                onChanged: onFidelityChanged,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PreciseReferenceCardHeader(
      index: index,
      enabled: reference.enabled,
      grouped: grouped,
      onEnabledChanged: onEnabledChanged,
      thumbnail: _buildThumbnail(),
      actions: [
        ImageCardAction(
          id: ImageCardActionId.saveToLibrary,
          key: Key('precise-reference-save-to-library-$index'),
          icon: Icons.bookmark_add_outlined,
          iconColor: colors.primary,
          label: context.l10n.preciseRefLib_saveCurrentToLibrary,
          invoke: onSaveToLibrary,
        ),
        ImageCardAction(
          id: ImageCardActionId.delete,
          key: Key('precise-reference-delete-$index'),
          icon: Icons.delete_outline,
          iconColor: colors.error,
          label: context.l10n.preciseRef_remove,
          invoke: onRemove,
          isDanger: true,
        ),
      ],
    );
  }

  Widget _buildOutfitPreference(BuildContext context) {
    final type = reference.type;
    return Material(
      type: MaterialType.transparency,
      child: CheckboxListTile(
        key: ValueKey('precise-reference-prefer-outfit-$index'),
        dense: true,
        visualDensity: VisualDensity.compact,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(
          context.l10n.preciseRef_preferSameOutfit,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        value: type.effectiveSameOutfitPreference(reference.preferSameOutfit),
        onChanged: onPreferSameOutfitChanged,
      ),
    );
  }

  Widget _buildTypeDropdown(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final types = {
      ...PreciseRefType.selectable(outfit: capabilities.supportsOutfit),
      reference.type,
    };
    String label(PreciseRefType type) => type.getDisplayName(
      character: l10n.preciseRef_typeCharacter,
      style: l10n.preciseRef_typeStyle,
      characterAndStyle: l10n.preciseRef_typeCharacterAndStyle,
      outfit: l10n.preciseRef_typeOutfit,
    );
    final style = theme.textTheme.bodySmall;
    return Semantics(
      label: l10n.preciseRef_referenceType,
      child: Material(
        color: inputSurfaceFillColor(theme.colorScheme),
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<PreciseRefType>(
            value: reference.type,
            style: style,
            isDense: true,
            isExpanded: true,
            iconSize: 14,
            itemHeight: null,
            menuWidth: 200,
            borderRadius: BorderRadius.circular(12),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            items: [
              for (final type in types)
                DropdownMenuItem(value: type, child: Text(label(type))),
            ],
            selectedItemBuilder: (context) => [
              for (final type in types)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    label(type),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null && value != reference.type) {
                onTypeChanged(value);
              }
            },
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail() {
    return HoverImagePreview(
      imageBytes: reference.image,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Container(
          color: ImageViewportSurface.background,
          child: DecodedMemoryImage(
            bytes: reference.image,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => const Center(
              child: Icon(
                Icons.person,
                size: 24,
                color: ImageViewportSurface.mutedForeground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
