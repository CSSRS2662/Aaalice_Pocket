import 'package:flutter/material.dart';

import '../../../../../core/extensions/precise_ref_type_extensions.dart';
import '../../../../../core/utils/localization_extension.dart';
import '../../../../../data/models/image/image_params.dart';
import '../../../../adaptive/adaptive_form_footer.dart';
import '../../../../adaptive/adaptive_presenter.dart';
import '../../../../adaptive/content_sized_adaptive_form.dart';
import '../../../../widgets/common/decoded_memory_image.dart';
import '../../../../widgets/common/themed_form_input.dart';

typedef PreciseReferenceGroupEdit = ({
  String? name,
  Set<PreciseReference> members,
});

class PreciseReferenceGroupDialog extends StatefulWidget {
  const PreciseReferenceGroupDialog._({
    required this.references,
    required this.groupNames,
    required this.groupId,
    required this.scrollController,
  });

  final List<PreciseReference> references;
  final Map<String, String> groupNames;
  final String? groupId;
  final ScrollController scrollController;

  static Future<PreciseReferenceGroupEdit?> show(
    BuildContext context, {
    required ImageParams params,
    String? groupId,
  }) => AdaptivePresenter.showForm<PreciseReferenceGroupEdit>(
    context: context,
    title: groupId == null
        ? context.l10n.preciseRef_addGroup
        : context.l10n.preciseRef_editGroup,
    headerScrollsWithContent: true,
    builder: (_, scrollController) => PreciseReferenceGroupDialog._(
      references: params.preciseReferences,
      groupNames: params.preciseReferenceGroupNames,
      groupId: groupId,
      scrollController: scrollController,
    ),
  );

  @override
  State<PreciseReferenceGroupDialog> createState() =>
      _PreciseReferenceGroupDialogState();
}

class _PreciseReferenceGroupDialogState
    extends State<PreciseReferenceGroupDialog> {
  late String _name = widget.groupNames[widget.groupId] ?? '';
  late final _members = Set<PreciseReference>.identity()
    ..addAll(
      widget.references.where(
        (reference) =>
            widget.groupId != null && reference.groupId == widget.groupId,
      ),
    );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ContentSizedAdaptiveForm(
      scrollController: widget.scrollController,
      content: [
        ThemedFormInput(
          initialValue: _name,
          labelText: l10n.preciseRef_groupName,
          onChanged: (name) => setState(() => _name = name),
        ),
        if (widget.references.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            l10n.preciseRef_groupMembers,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final (index, reference) in widget.references.indexed)
            _buildReferenceChoice(index, reference),
        ],
      ],
      footer: AdaptiveFormFooter(
        leading: [
          if (widget.groupId != null)
            TextButton(
              onPressed: () => Navigator.of(
                context,
              ).pop<PreciseReferenceGroupEdit>((name: null, members: const {})),
              child: Text(l10n.preciseRef_ungroup),
            ),
        ],
        primary: FilledButton(
          onPressed: _name.trim().isEmpty
              ? null
              : () => Navigator.of(
                  context,
                ).pop((name: _name.trim(), members: _members)),
          child: Text(l10n.common_save),
        ),
      ),
    );
  }

  Widget _buildReferenceChoice(int index, PreciseReference reference) {
    final l10n = context.l10n;
    final previousGroup = widget.groupNames[reference.groupId];
    final type = reference.type.getDisplayName(
      character: l10n.preciseRef_typeCharacter,
      style: l10n.preciseRef_typeStyle,
      characterAndStyle: l10n.preciseRef_typeCharacterAndStyle,
      outfit: l10n.preciseRef_typeOutfit,
    );
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      secondary: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox.square(
          dimension: 40,
          child: DecodedMemoryImage(bytes: reference.image),
        ),
      ),
      title: Text('${index + 1}. $type'),
      subtitle: previousGroup == null || reference.groupId == widget.groupId
          ? null
          : Text(previousGroup),
      value: _members.contains(reference),
      onChanged: (selected) => setState(() {
        if (selected == true) {
          _members.add(reference);
        } else {
          _members.remove(reference);
        }
      }),
    );
  }
}
