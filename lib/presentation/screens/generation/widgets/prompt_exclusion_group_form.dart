import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/utils/localization_extension.dart';
import '../../../../core/utils/prompt_exclusion.dart';
import '../../../adaptive/adaptive_presenter.dart';
import '../../../adaptive/content_sized_adaptive_form.dart';
import '../../../providers/prompt_exclusion_provider.dart';
import '../../../widgets/autocomplete/autocomplete_config.dart';
import '../../../widgets/autocomplete/autocomplete_wrapper.dart';

class PromptExclusionGroupForm extends StatefulWidget {
  const PromptExclusionGroupForm({
    super.key,
    required this.scroll,
    required this.group,
    required this.save,
  });

  final ScrollController scroll;
  final PromptExclusionGroup? group;
  final Future<PromptExclusionSaveResult> Function(PromptExclusionGroup) save;

  @override
  State<PromptExclusionGroupForm> createState() =>
      _PromptExclusionGroupFormState();
}

class _PromptExclusionGroupFormState extends State<PromptExclusionGroupForm> {
  late final _name = TextEditingController(text: widget.group?.name);
  late final _tags = TextEditingController(
    text: widget.group?.zones
        .where(_isStandalone)
        .expand((zone) => zone.tags)
        .join(', '),
  );
  late final _zones = [
    for (final zone in widget.group?.zones ?? const <PromptExclusionZone>[])
      if (!_isStandalone(zone)) zone,
  ];
  bool _saving = false;
  PromptExclusionSaveResult? _error;

  @override
  void dispose() {
    _name.dispose();
    _tags.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final result = await widget.save(
        PromptExclusionGroup.fromZones(_name.text.trim(), [
          for (final tag in _parseTags(_tags.text))
            PromptExclusionZone('', [tag]),
          ..._zones,
        ]),
      );
      if (!mounted) return;
      if (result == PromptExclusionSaveResult.saved) {
        Navigator.of(context).pop();
      } else {
        setState(() => _error = result);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _changed() => setState(() => _error = null);

  Future<void> _editZone([int? index]) async {
    final l10n = context.l10n;
    final zone = await AdaptivePresenter.showForm<PromptExclusionZone>(
      context: context,
      title: index == null ? l10n.promptExclusion_addZone : l10n.common_edit,
      headerScrollsWithContent: true,
      builder: (context, scroll) =>
          _ZoneForm(scroll: scroll, zone: index == null ? null : _zones[index]),
    );
    if (!mounted || zone == null) return;
    if (index == null) {
      _zones.add(zone);
    } else {
      _zones[index] = zone;
    }
    _changed();
  }

  void _dissolveZone(int index) {
    _tags.text = [
      ..._parseTags(_tags.text),
      ..._zones.removeAt(index).tags,
    ].join(', ');
    _changed();
  }

  Future<void> _moveTags() async {
    final tags = _parseTags(_tags.text);
    final move = await AdaptivePresenter.showForm<_TagMove>(
      context: context,
      title: context.l10n.promptExclusion_moveTags,
      headerScrollsWithContent: true,
      builder: (context, scroll) =>
          _MoveTagsForm(scroll: scroll, standalone: tags, zones: _zones),
    );
    if (!mounted || move == null) return;
    final moving = <String>[];
    final (destination, target) = move.destination;
    List<String> remaining(List<String> source, int zone) {
      final kept = <String>[];
      for (final (index, tag) in source.indexed) {
        if (zone == -1 && index == target) continue;
        (move.tags.contains((zone, index)) ? moving : kept).add(tag);
      }
      return kept;
    }

    final standalone = remaining(tags, -1);
    for (final (index, zone) in _zones.indexed) {
      _zones[index] = PromptExclusionZone(
        zone.name,
        remaining(zone.tags, index),
      );
    }
    if (target != null) {
      _zones.add(PromptExclusionZone('', [tags[target], ...moving]));
    } else if (destination < 0) {
      standalone.addAll(moving);
    } else {
      final zone = _zones[destination];
      _zones[destination] = PromptExclusionZone(zone.name, [
        ...zone.tags,
        ...moving,
      ]);
    }
    standalone.addAll(_zones.where(_isStandalone).expand((zone) => zone.tags));
    _zones.removeWhere(_isStandalone);
    _tags.text = standalone.join(', ');
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final standaloneCount = _parseTags(_tags.text).length;
    final canMove =
        standaloneCount > 1 ||
        (_zones.isNotEmpty &&
            (standaloneCount > 0 ||
                _zones.any((zone) => zone.tags.isNotEmpty)));
    return ContentSizedAdaptiveForm(
      scrollController: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      content: [
        TextField(
          controller: _name,
          onChanged: (_) => _changed(),
          decoration: InputDecoration(labelText: l10n.promptExclusion_name),
        ),
        const SizedBox(height: 12),
        _TagField(
          controller: _tags,
          label: _zones.isEmpty
              ? l10n.promptExclusion_tags
              : l10n.promptExclusion_standaloneTags,
          onChanged: (_) => _changed(),
        ),
        for (final (index, zone) in _zones.indexed)
          _ZoneTile(
            name: _zoneLabel(context, zone, index),
            tags: zone.tags,
            onEdit: _saving ? null : () => _editZone(index),
            onDelete: _saving ? null : () => _dissolveZone(index),
          ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              error == PromptExclusionSaveResult.stale
                  ? l10n.promptExclusion_changed
                  : l10n.promptExclusion_duplicate,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton(
              onPressed: _saving ? null : _editZone,
              child: Text(l10n.promptExclusion_addZone),
            ),
            if (canMove)
              TextButton(
                onPressed: _saving ? null : _moveTags,
                child: Text(l10n.promptExclusion_moveTags),
              ),
            FilledButton(
              onPressed: _saving || _name.text.trim().isEmpty ? null : _save,
              child: Text(l10n.common_save),
            ),
          ],
        ),
      ],
    );
  }
}

bool _isStandalone(PromptExclusionZone zone) =>
    zone.name.isEmpty && zone.tags.length <= 1;

String _zoneLabel(BuildContext context, PromptExclusionZone zone, int index) =>
    zone.name.isEmpty
    ? '${context.l10n.promptExclusion_zone} ${index + 1}'
    : zone.name;

List<String> _parseTags(String text) => text
    .split(RegExp(r'[,，\n]+'))
    .map((tag) => tag.trim())
    .where((tag) => tag.isNotEmpty)
    .toList();

class _ZoneTile extends StatelessWidget {
  const _ZoneTile({
    required this.name,
    required this.tags,
    required this.onEdit,
    required this.onDelete,
  });

  final String name;
  final List<String> tags;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: ListTile(
        title: Text(name),
        subtitle: tags.isEmpty ? null : Text(tags.join(', ')),
        onTap: onEdit,
        trailing: IconButton(
          tooltip: l10n.promptExclusion_dissolveZone,
          onPressed: onDelete,
          icon: const Icon(Icons.delete_outline),
        ),
      ),
    );
  }
}

class _ZoneForm extends StatefulWidget {
  const _ZoneForm({required this.scroll, required this.zone});

  final ScrollController scroll;
  final PromptExclusionZone? zone;

  @override
  State<_ZoneForm> createState() => _ZoneFormState();
}

class _ZoneFormState extends State<_ZoneForm> {
  late final _name = TextEditingController(text: widget.zone?.name);
  late final _tags = TextEditingController(text: widget.zone?.tags.join(', '));

  @override
  void dispose() {
    _name.dispose();
    _tags.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ContentSizedAdaptiveForm(
      scrollController: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      content: [
        TextField(
          controller: _name,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(labelText: l10n.promptExclusion_zoneName),
        ),
        const SizedBox(height: 12),
        _TagField(controller: _tags, label: l10n.promptExclusion_tags),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(
            onPressed: _name.text.trim().isEmpty
                ? null
                : () => Navigator.of(context).pop(
                    PromptExclusionZone(
                      _name.text.trim(),
                      _parseTags(_tags.text),
                    ),
                  ),
            child: Text(l10n.common_save),
          ),
        ),
      ],
    );
  }
}

class _TagField extends StatefulWidget {
  const _TagField({
    required this.controller,
    required this.label,
    this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final ValueChanged<String>? onChanged;

  @override
  State<_TagField> createState() => _TagFieldState();
}

class _TagFieldState extends State<_TagField> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AutocompleteWrapper(
    controller: widget.controller,
    focusNode: _focus,
    maxLines: 7,
    config: const AutocompleteConfig(showRelatedAfterInsert: false),
    onChanged: widget.onChanged,
    child: TextField(
      controller: widget.controller,
      focusNode: _focus,
      minLines: 3,
      maxLines: 7,
      inputFormatters: [
        TextInputFormatter.withFunction(
          (_, value) => value.composing.isCollapsed
              ? value.copyWith(text: value.text.replaceAll('，', ','))
              : value,
        ),
      ],
      decoration: InputDecoration(labelText: widget.label),
    ),
  );
}

// The second index targets one of the standalone tags, when present.
typedef _Destination = (int, int?);
typedef _TagMove = ({_Destination destination, Set<(int, int)> tags});

class _MoveTagsForm extends StatefulWidget {
  const _MoveTagsForm({
    required this.scroll,
    required this.standalone,
    required this.zones,
  });

  final ScrollController scroll;
  final List<String> standalone;
  final List<PromptExclusionZone> zones;

  @override
  State<_MoveTagsForm> createState() => _MoveTagsFormState();
}

class _MoveTagsFormState extends State<_MoveTagsForm> {
  final _tags = <(int, int)>{};
  _Destination? _destination;

  bool _isTarget(int zone, int index) => switch (_destination) {
    (final destination, final target) =>
      destination == zone && (target == null || target == index),
    null => false,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ContentSizedAdaptiveForm(
      scrollController: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      content: [
        DropdownButtonFormField<_Destination>(
          isExpanded: true,
          itemHeight: null,
          decoration: InputDecoration(labelText: l10n.promptExclusion_moveTo),
          items: [
            DropdownMenuItem(
              value: (-1, null),
              child: Text(l10n.promptExclusion_standalone),
            ),
            for (final (index, zone) in widget.zones.indexed)
              DropdownMenuItem(
                value: (index, null),
                child: Text(
                  _zoneLabel(context, zone, index),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            for (final (index, tag) in widget.standalone.indexed)
              DropdownMenuItem(
                value: (-1, index),
                child: Text(tag, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (value) => setState(() {
            _destination = value;
            _tags.removeWhere((tag) => _isTarget(tag.$1, tag.$2));
          }),
        ),
        const SizedBox(height: 12),
        if (widget.standalone.indexed.any((tag) => !_isTarget(-1, tag.$1)))
          _choices(-1, l10n.promptExclusion_standalone, widget.standalone),
        for (final (index, zone) in widget.zones.indexed)
          if (zone.tags.isNotEmpty && !_isTarget(index, 0))
            _choices(index, _zoneLabel(context, zone, index), zone.tags),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(
            onPressed: _destination == null || _tags.isEmpty
                ? null
                : () => Navigator.of(
                    context,
                  ).pop((destination: _destination!, tags: _tags)),
            child: Text(l10n.common_move),
          ),
        ),
      ],
    );
  }

  Widget _choices(int zone, String label, List<String> tags) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: Theme.of(context).textTheme.titleSmall),
      for (final (index, tag) in tags.indexed)
        if (!_isTarget(zone, index))
          CheckboxListTile(
            title: Text(tag),
            value: _tags.contains((zone, index)),
            onChanged: (checked) => setState(() {
              if (checked == true) {
                _tags.add((zone, index));
              } else {
                _tags.remove((zone, index));
              }
            }),
          ),
    ],
  );
}
