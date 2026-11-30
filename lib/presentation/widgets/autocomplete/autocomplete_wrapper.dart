import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/autocomplete/autocomplete_providers.dart';
import '../../providers/autocomplete_services_provider.dart';
import '../../../core/autocomplete/autocomplete_settings.dart';
import '../../../core/autocomplete/cooccurrence_data_pack_provider.dart';
import '../../../core/autocomplete/completion_models.dart';
import '../../../core/autocomplete/completion_orchestrator.dart';
import '../../../core/autocomplete/lexical/lexical_search_providers.dart';
import '../../../core/autocomplete/prompt_token_parser.dart';
import '../../../core/utils/app_logger.dart';
import '../../../core/utils/localization_extension.dart';
import '../../adaptive/interaction_policy.dart';
import '../../router/app_routes.dart';
import 'autocomplete_config.dart';
import 'autocomplete_overlay_handle.dart';
import 'autocomplete_utils.dart';
import 'completion_exclusion_scope.dart';
import 'completion_overlay.dart';
import 'completion_candidate_rows.dart';
import 'completion_category_filter.dart';
import 'completion_multi_selection.dart';
import 'completion_tile_layout.dart';

/// Unified local-first autocomplete shared by every tag and prompt field.
class AutocompleteWrapper extends ConsumerStatefulWidget {
  const AutocompleteWrapper({
    super.key,
    required this.child,
    required this.controller,
    this.focusNode,
    this.enabled = true,
    this.onChanged,
    this.onSuggestionSelected,
    this.textStyle,
    this.contentPadding,
    this.maxLines,
    this.expands = false,
    this.config,
    this.overlayHandle,
  });

  final Widget child;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool enabled;
  final ValueChanged<String>? onChanged;

  /// Receives the complete updated field value after a suggestion is applied.
  final ValueChanged<String>? onSuggestionSelected;
  final TextStyle? textStyle;
  final EdgeInsetsGeometry? contentPadding;
  final int? maxLines;
  final bool expands;
  final AutocompleteConfig? config;
  final AutocompleteOverlayHandle? overlayHandle;

  factory AutocompleteWrapper.localTag({
    Key? key,
    required Widget child,
    required TextEditingController controller,
    required WidgetRef ref,
    AutocompleteConfig config = const AutocompleteConfig(),
    FocusNode? focusNode,
    bool enabled = true,
    ValueChanged<String>? onChanged,
    ValueChanged<String>? onSuggestionSelected,
    TextStyle? textStyle,
    EdgeInsetsGeometry? contentPadding,
    int? maxLines,
    bool expands = false,
  }) {
    return AutocompleteWrapper(
      key: key,
      controller: controller,
      focusNode: focusNode,
      enabled: enabled,
      onChanged: onChanged,
      onSuggestionSelected: onSuggestionSelected,
      textStyle: textStyle,
      contentPadding: contentPadding,
      maxLines: maxLines,
      expands: expands,
      config: config,
      child: child,
    );
  }

  factory AutocompleteWrapper.withAlias({
    Key? key,
    required Widget child,
    required TextEditingController controller,
    required WidgetRef ref,
    AutocompleteConfig config = const AutocompleteConfig(),
    FocusNode? focusNode,
    bool enabled = true,
    ValueChanged<String>? onChanged,
    ValueChanged<String>? onSuggestionSelected,
    TextStyle? textStyle,
    EdgeInsetsGeometry? contentPadding,
    int? maxLines,
    bool expands = false,
  }) {
    return AutocompleteWrapper.localTag(
      key: key,
      controller: controller,
      ref: ref,
      config: config,
      focusNode: focusNode,
      enabled: enabled,
      onChanged: onChanged,
      onSuggestionSelected: onSuggestionSelected,
      textStyle: textStyle,
      contentPadding: contentPadding,
      maxLines: maxLines,
      expands: expands,
      child: child,
    );
  }

  @override
  ConsumerState<AutocompleteWrapper> createState() =>
      _AutocompleteWrapperState();
}

class _AutocompleteWrapperState extends ConsumerState<AutocompleteWrapper> {
  final GlobalKey _anchorKey = GlobalKey(debugLabel: 'autocomplete-anchor');
  final ScrollController _scrollController = ScrollController();
  Timer? _visibleTranslationDebounce;
  OverlayEntry? _overlayEntry;
  FocusNode? _ownedFocusNode;
  CompletionOrchestrator? _orchestrator;
  String? _selectedId;
  int _selectedIndex = -1;
  bool _applyingSuggestion = false;
  bool _cursorMetricsScheduled = false;
  bool _wasComposing = false;
  bool _descendantHasFocus = false;
  TextEditingValue? _lastObservedValue;
  bool? _keepEmptyQueryVisible;
  final Set<int> _relatedClickPointers = <int>{};
  final Set<int> _regularClickPointers = <int>{};
  Offset? _cursorOffset;
  double _caretLineHeight = 0;
  String? _pinnedRelatedTag;

  /// Suggestions opened by themselves at an empty slot: shown only when
  /// there are some, and nothing is picked until the user moves to one.
  bool _continuation = false;

  /// Sections (1-based) already holding each tag of a grouped prompt.
  Map<String, List<int>> _tagSections = const {};

  /// Categories the related suggestions of [_relatedFilterTag] are narrowed
  /// to. They last for that tag's popup: closing it or moving on to another
  /// tag clears them, a pinned tag keeps them.
  Set<TagCategory> _relatedFilter = const {};
  String? _relatedFilterTag;

  /// Related tags per category of [_relatedCountsTag] for the header
  /// buttons; null until counted.
  Map<TagCategory, int>? _relatedCounts;
  String? _relatedCountsTag;
  Object? _relatedCountsRequest;

  /// Categories typed matches are narrowed to; they last until the popup
  /// closes.
  Set<TagCategory> _typedFilter = const {};

  /// Local matches per category of the typed query; null until counted or
  /// when the token is Chinese.
  Map<TagCategory, int>? _typedCounts;
  Object? _typedCountsRequest;

  /// Tile sizes survive rebuilds; the row layout drives keyboard scrolling
  /// and on-screen translation.
  final CompletionTileMeasurer _tileMeasurer = CompletionTileMeasurer();
  final CompletionListGeometry _listGeometry = CompletionListGeometry();

  /// Tags picked in multi-select; it ends with the popup.
  final CompletionMultiSelection _picks = CompletionMultiSelection();

  FocusNode get _focusNode => widget.focusNode ?? _ownedFocusNode!;

  bool get _hasInputFocus => _focusNode.hasFocus || _descendantHasFocus;

  bool get _supportsNewlines => widget.expands || (widget.maxLines ?? 1) > 1;

  @override
  void initState() {
    super.initState();
    if (widget.focusNode == null) _ownedFocusNode = FocusNode();
    _lastObservedValue = widget.controller.value;
    final composing = widget.controller.value.composing;
    _wasComposing = composing.isValid && !composing.isCollapsed;
    widget.controller.addListener(_onTextChanged);
    _focusNode.addListener(_onFocusChanged);
    _scrollController.addListener(_onCompletionScrolled);
    _picks.addListener(_onPicksChanged);
    widget.overlayHandle?.bindRelated(_showRelatedTags);
    widget.overlayHandle?.bindSuggestNext(_suggestNext);
    WidgetsBinding.instance.addPostFrameCallback((_) => _initializeUnified());
  }

  /// Related tags of the tag at the caret alone, for an explicit request on
  /// that tag (its toolbar, menu, Ctrl+click or shortcut).
  void _showRelatedTags() => _startQuery(
    related: true,
    resetPinnedRelatedTag: true,
    keepEmptyVisible: true,
    tagOnly: true,
  );

  /// What fits next with the tags around the caret: the 联想 key, or after
  /// the 分词 key typed a separator ([quiet], shown only when some fit).
  void _suggestNext({required bool quiet}) {
    if (_continueFromContext(quiet: quiet) || quiet) return;
    // Caret on a tag rather than after one: suggest from that tag on.
    _startQuery(
      related: true,
      resetPinnedRelatedTag: true,
      keepEmptyVisible: true,
    );
  }

  void _onCompletionScrolled() {
    _visibleTranslationDebounce?.cancel();
    _visibleTranslationDebounce = Timer(
      const Duration(milliseconds: 300),
      _translateSettledViewport,
    );
  }

  void _translateSettledViewport() {
    _visibleTranslationDebounce = null;
    final orchestrator = _orchestrator;
    if (orchestrator == null || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions || position.viewportDimension <= 0) {
      return;
    }
    final visible = _listGeometry.visibleIndices(
      position.pixels,
      position.viewportDimension,
    );
    if (visible == null) return;
    orchestrator.translateVisibleCandidates(
      firstIndex: visible.first,
      lastIndex: visible.last,
      settings: ref.read(autocompleteSettingsProvider),
    );
  }

  void _initializeUnified() {
    if (!mounted || _orchestrator != null) return;
    _orchestrator = ref.read(autocompleteServicesProvider).createOrchestrator()
      ..addListener(_onCompletionStateChanged);
    _updateCursorMetrics();
  }

  void _scheduleCursorMetricsUpdate() {
    if (_cursorMetricsScheduled) return;
    _cursorMetricsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _cursorMetricsScheduled = false;
      _updateCursorMetrics();
    });
  }

  void _updateCursorMetrics() {
    if (!mounted) return;
    final anchorContext = _anchorKey.currentContext;
    if (anchorContext == null) return;
    if (_overlayEntry != null && _hasInputFocus) {
      AutocompleteUtils.revealCaret(anchorContext);
    }
    final isMultiline = AutocompleteUtils.isMultilineTextInput(
      context: anchorContext,
      maxLines: widget.maxLines,
      expands: widget.expands,
    );
    final nextOffset = isMultiline
        ? AutocompleteUtils.getCursorOffset(
            context: anchorContext,
            controller: widget.controller,
            textStyle: widget.textStyle,
            contentPadding: widget.contentPadding,
            maxLines: widget.maxLines,
            expands: widget.expands,
          )
        : null;
    final nextLineHeight = isMultiline
        ? AutocompleteUtils.getPreferredLineHeight(
            context: anchorContext,
            textStyle: widget.textStyle,
          )
        : 0.0;
    if (_cursorOffset == nextOffset && _caretLineHeight == nextLineHeight) {
      return;
    }
    _cursorOffset = nextOffset;
    _caretLineHeight = nextLineHeight;
    _overlayEntry?.markNeedsBuild();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleCursorMetricsUpdate();
  }

  @override
  void reassemble() {
    super.reassemble();
    _lastObservedValue = widget.controller.value;
    final composing = widget.controller.value.composing;
    _wasComposing = composing.isValid && !composing.isCollapsed;
  }

  @override
  void didUpdateWidget(covariant AutocompleteWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.overlayHandle != widget.overlayHandle) {
      oldWidget.overlayHandle?.unbindRelated(_showRelatedTags);
      oldWidget.overlayHandle?.unbindSuggestNext(_suggestNext);
      widget.overlayHandle?.bindRelated(_showRelatedTags);
      widget.overlayHandle?.bindSuggestNext(_suggestNext);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      _lastObservedValue = widget.controller.value;
      final composing = widget.controller.value.composing;
      _wasComposing = composing.isValid && !composing.isCollapsed;
      widget.controller.addListener(_onTextChanged);
    }
    _scheduleCursorMetricsUpdate();
    if (oldWidget.focusNode != widget.focusNode) {
      final oldFocus = oldWidget.focusNode ?? _ownedFocusNode;
      oldFocus?.removeListener(_onFocusChanged);
      if (oldWidget.focusNode == null) _ownedFocusNode?.dispose();
      _ownedFocusNode = widget.focusNode == null ? FocusNode() : null;
      _focusNode.addListener(_onFocusChanged);
    }
  }

  void _onTextChanged() {
    final value = widget.controller.value;
    final previousValue = _lastObservedValue;
    _lastObservedValue = value;
    if (previousValue == null) {
      _recoverAfterStateReload(value);
      return;
    }

    final text = value.text;
    final textChanged = text != previousValue.text;
    final activeTokenChanged =
        textChanged &&
        PromptTokenParser.editChangesActiveToken(
          previousText: previousValue.text,
          previousCursorPosition: _cursorPosition(previousValue),
          currentText: text,
          currentCursorPosition: _cursorPosition(value),
          splitOnSpaces: widget.config?.treatSpacesAsSeparators ?? false,
        );
    final composingRange = value.composing;
    final isComposing = composingRange.isValid && !composingRange.isCollapsed;
    final compositionCommitted = _wasComposing && !isComposing;
    _wasComposing = isComposing;

    if (_applyingSuggestion) return;
    if (_picks.active && textChanged && _typedLineBreak(previousValue, value)) {
      // Soft keyboards may deliver Enter as a typed line break: take it
      // back and write the picks, as the Enter key does.
      _applyingSuggestion = true;
      widget.controller.value = previousValue;
      _applyingSuggestion = false;
      _insertPicks();
      return;
    }
    _scheduleCursorMetricsUpdate();
    if (textChanged) widget.onChanged?.call(text);

    // NaiSyntaxController also notifies listeners when only its paint cache or
    // search highlighting changes. Ignore those identical value notifications;
    // only a real caret/selection move should dismiss an unpinned popup.
    if (!textChanged && !compositionCommitted) {
      final selectionChanged = value.selection != previousValue.selection;
      final composingChanged = value.composing != previousValue.composing;
      if (!selectionChanged && !composingChanged) return;
      // Click-opened and related popups own their pointer lifecycle: pointer-up
      // either opens the newly clicked tag or explicitly closes the popup, and
      // caret movement keys are handled below. Ignoring controller selection
      // synchronization here prevents the tap recognizer's delayed caret update
      // from closing the menu it just opened.
      if (_keepEmptyQueryVisible ?? false) return;
      if (_pinnedRelatedTag == null) _dismissOverlay('selection changed');
      return;
    }
    if (isComposing) {
      if (_pinnedRelatedTag == null) _dismissOverlay('composition started');
      return;
    }
    if (textChanged && !activeTokenChanged) {
      _closeOverlay();
      return;
    }
    if (_hasInputFocus) {
      _startQuery(
        related: _pinnedRelatedTag != null,
        relatedTagOverride: _pinnedRelatedTag,
      );
    }
  }

  void _recoverAfterStateReload(TextEditingValue value) {
    final composing = value.composing;
    _wasComposing = composing.isValid && !composing.isCollapsed;
    if (_applyingSuggestion || _wasComposing || !_hasInputFocus) {
      return;
    }
    widget.onChanged?.call(value.text);
    _startQuery(
      related: _pinnedRelatedTag != null,
      relatedTagOverride: _pinnedRelatedTag,
    );
  }

  int _cursorPosition(TextEditingValue value) => value.selection.isValid
      ? value.selection.extentOffset
      : value.text.length;

  /// Whether [next] is [previous] with one line break typed at its caret.
  static bool _typedLineBreak(
    TextEditingValue previous,
    TextEditingValue next,
  ) {
    final selection = previous.selection;
    if (!selection.isValid || !selection.isCollapsed) return false;
    final caret = selection.extentOffset;
    final text = previous.text;
    return next.selection.isCollapsed &&
        next.selection.extentOffset == caret + 1 &&
        next.text == '${text.substring(0, caret)}\n${text.substring(caret)}';
  }

  void _onFocusChanged() => _handleEffectiveFocusChanged();

  void _onDescendantFocusChanged(bool hasFocus) {
    _descendantHasFocus = hasFocus;
    _handleEffectiveFocusChanged();
  }

  void _handleEffectiveFocusChanged() {
    if (!_hasInputFocus) {
      if (_pinnedRelatedTag == null) _dismissOverlay('focus lost');
      return;
    }
    _scheduleCursorMetricsUpdate();
  }

  bool _atContinuationSlot() {
    final selection = widget.controller.selection;
    if (!selection.isValid || !selection.isCollapsed) return false;
    return PromptTokenParser.isContinuationSlot(
      text: widget.controller.text,
      cursorPosition: selection.extentOffset,
      splitOnSpaces: widget.config?.treatSpacesAsSeparators ?? false,
    );
  }

  /// Suggests what to write next from the tags already there when the caret
  /// rests in an empty slot after them. [quiet] suggestions show only when
  /// some fit and preselect nothing. Returns whether it started.
  bool _continueFromContext({bool quiet = true}) {
    if (!mounted || !widget.enabled) return false;
    if (!ref.read(autocompleteSettingsProvider).relatedTagsEnabled ||
        !_atContinuationSlot()) {
      return false;
    }
    _initializeUnified();
    final pinned = _pinnedRelatedTag;
    final current = _orchestrator?.state.query;
    final next = PromptTokenParser.parseRelated(
      text: widget.controller.text,
      cursorPosition: widget.controller.selection.extentOffset,
      limit: 1,
      locale: '',
      splitOnSpaces: widget.config?.treatSpacesAsSeparators ?? false,
    );
    if (next == null) return false;
    // Already showing these suggestions; a space after the comma keeps them.
    if (_overlayEntry != null &&
        current?.relatedTag == (pinned ?? next.relatedTag) &&
        current?.cursorPosition == next.cursorPosition &&
        _sameTags(current!.contextTags, next.contextTags)) {
      return true;
    }
    _startQuery(
      related: true,
      relatedTagOverride: pinned ?? next.relatedTag,
      keepEmptyVisible: !quiet,
      continuation: quiet,
    );
    return true;
  }

  static bool _sameTags(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) return false;
    }
    return true;
  }

  void _startQuery({
    bool related = false,
    String? relatedTagOverride,
    bool resetPinnedRelatedTag = false,
    bool keepEmptyVisible = false,
    bool continuation = false,
    bool tagOnly = false,
  }) {
    if (!mounted || !widget.enabled) return;
    _continuation = continuation;
    final settings = ref.read(autocompleteSettingsProvider);
    _maybePromptZhDictionary(settings);
    final config = widget.config;
    final selection = widget.controller.selection;
    final cursorPosition = selection.isValid
        ? selection.extentOffset
        : widget.controller.text.length;
    final fallbackQuery = PromptTokenParser.parse(
      text: widget.controller.text,
      cursorPosition: cursorPosition,
      limit: config?.maxSuggestions ?? settings.resultLimit,
      locale: Localizations.localeOf(context).toLanguageTag(),
      splitOnSpaces: config?.treatSpacesAsSeparators ?? false,
    );
    var query = related
        ? PromptTokenParser.parseRelated(
            text: widget.controller.text,
            cursorPosition: cursorPosition,
            limit: config?.maxSuggestions ?? settings.resultLimit,
            locale: Localizations.localeOf(context).toLanguageTag(),
            splitOnSpaces: config?.treatSpacesAsSeparators ?? false,
          )
        : fallbackQuery;
    if (resetPinnedRelatedTag) _pinnedRelatedTag = null;
    if (query != null && relatedTagOverride != null) {
      query = query.copyWith(relatedTag: relatedTagOverride);
    }
    if (query == null) {
      _dismissOverlay();
      return;
    }
    if (tagOnly && query.contextTags.isNotEmpty) {
      query = query.copyWith(contextTags: const []);
    }
    if (!_sameRelatedTag(query.relatedTag, _relatedFilterTag)) {
      _resetRelatedFilter();
    } else if (_relatedFilter.isNotEmpty) {
      query = query.copyWith(relatedCategories: _relatedFilter);
    }
    if (query.relatedTag == null &&
        query.kind == CompletionQueryKind.tag &&
        _typedFilter.isNotEmpty) {
      query = query.copyWith(typedCategories: _typedFilter);
    }
    final scope = CompletionExclusionScope.maybeOf(context);
    _tagSections = const {};
    if (query.relatedTag != null) {
      // Tags in other sections or the fixed tags are not suggested again.
      final elsewhere = scope?.tags() ?? const <String>{};
      if (elsewhere.isNotEmpty) {
        query = query.copyWith(
          existingTags: {...query.existingTags, ...elsewhere},
        );
      }
    } else if (query.kind == CompletionQueryKind.tag && scope != null) {
      // A grouped prompt counts a tag written in any section as written,
      // and says which sections hold it.
      final sections = <String, List<int>>{
        for (final MapEntry(:key, :value)
            in (scope.otherSections?.call() ?? const {}).entries)
          key: [...value],
      };
      if (scope.sectionNumber case final here?) {
        for (final tag in query.existingTags) {
          (sections[tag] ??= []).add(here);
        }
      }
      for (final numbers in sections.values) {
        numbers.sort();
      }
      _tagSections = sections;
      if (sections.isNotEmpty) {
        query = query.copyWith(
          existingTags: {...query.existingTags, ...sections.keys},
        );
      }
    }
    _keepEmptyQueryVisible =
        keepEmptyVisible ||
        query.relatedTag != null ||
        query.categoryFilter != null;
    _orchestrator?.query(
      query,
      settings,
      relatedFallbackQuery: related && relatedTagOverride == null
          ? fallbackQuery
          : null,
    );
    _countCategories(query);
  }

  static bool _sameRelatedTag(String? a, String? b) {
    if (a == null || b == null) return false;
    String normalized(String tag) =>
        tag.trim().toLowerCase().replaceAll(' ', '_');
    return normalized(a) == normalized(b);
  }

  void _resetRelatedFilter() {
    _relatedFilter = const {};
    _relatedFilterTag = null;
  }

  void _resetTypedFilter() {
    _typedFilter = const {};
    _typedCounts = null;
    _typedCountsRequest = null;
  }

  /// The header buttons for the popup of [query]: related suggestions narrow
  /// to their three categories, typed tags to the common ones. Library
  /// lookups have none.
  CompletionCategoryFilter? _categoryFilterFor(
    CompletionQuery? query,
    AutocompleteSettings settings,
  ) {
    if (query == null) return null;
    if (query.relatedTag != null) {
      return CompletionCategoryFilter(
        categories: CompletionCategoryFilter.relatedCategories,
        chosen: _relatedFilter,
        counts: _sameRelatedTag(query.relatedTag, _relatedCountsTag)
            ? _relatedCounts
            : null,
        listsOnlineRows: settings.danbooruEnabled,
        onToggleCategory: _toggleRelatedCategory,
        onClear: () => _narrowRelatedTo(const {}),
      );
    }
    if (query.kind != CompletionQueryKind.tag) return null;
    return CompletionCategoryFilter(
      categories: CompletionCategoryFilter.typedCategories,
      chosen: _typedFilter,
      counts: _typedCounts,
      listsOnlineRows: settings.danbooruEnabled,
      onToggleCategory: _toggleTypedCategory,
      onClear: () => _narrowTypedTo(const {}),
    );
  }

  void _toggleRelatedCategory(TagCategory category) {
    final next = {..._relatedFilter};
    if (!next.remove(category)) next.add(category);
    _narrowRelatedTo(next);
  }

  /// Lists the related tags of the open popup again, narrowed to
  /// [categories]; none lifts the filter.
  void _narrowRelatedTo(Set<TagCategory> categories) {
    final orchestrator = _orchestrator;
    final current = orchestrator?.state.query;
    final tag = current?.relatedTag;
    if (orchestrator == null || current == null || tag == null) return;
    // Narrowing makes a quiet popup an ordinary one: it stays up while the
    // list reloads or comes back empty.
    _continuation = false;
    _relatedFilter = categories;
    _relatedFilterTag = categories.isEmpty ? null : tag;
    _selectedId = null;
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    orchestrator.query(
      current.copyWith(relatedCategories: categories),
      ref.read(autocompleteSettingsProvider),
    );
  }

  void _toggleTypedCategory(TagCategory category) {
    final next = {..._typedFilter};
    if (!next.remove(category)) next.add(category);
    _narrowTypedTo(next);
  }

  /// Lists the typed matches again, narrowed to [categories]; none lifts the
  /// filter. An empty narrowed list stays up to say why.
  void _narrowTypedTo(Set<TagCategory> categories) {
    final orchestrator = _orchestrator;
    final current = orchestrator?.state.query;
    if (orchestrator == null ||
        current == null ||
        current.relatedTag != null ||
        current.kind != CompletionQueryKind.tag) {
      return;
    }
    _continuation = false;
    _keepEmptyQueryVisible = true;
    _typedFilter = categories;
    _selectedId = null;
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    orchestrator.query(
      current.copyWith(typedCategories: categories),
      ref.read(autocompleteSettingsProvider),
    );
    _overlayEntry?.markNeedsBuild();
  }

  /// Counts for the header buttons of the popup [query] opens.
  void _countCategories(CompletionQuery query) {
    if (query.relatedTag != null) {
      unawaited(_countRelatedCategories(query));
    } else if (query.kind == CompletionQueryKind.tag) {
      unawaited(_countTypedCategories(query));
    }
  }

  Future<void> _countRelatedCategories(CompletionQuery query) async {
    final count = ref.read(autocompleteServicesProvider).relatedCategoryCounts;
    final tag = query.relatedTag;
    if (tag == null || count == null) return;
    // The counts belong to the tag; a pinned or repeated tag keeps them.
    if (_relatedCounts != null && _sameRelatedTag(tag, _relatedCountsTag)) {
      return;
    }
    final request = _relatedCountsRequest = Object();
    _relatedCounts = null;
    _relatedCountsTag = tag;
    Map<TagCategory, int>? counts;
    try {
      counts = await count(query);
    } catch (_) {
      // Buttons without counts still narrow the list.
    }
    if (!mounted || !identical(request, _relatedCountsRequest)) return;
    _relatedCounts = counts;
    _overlayEntry?.markNeedsBuild();
  }

  Future<void> _countTypedCategories(CompletionQuery query) async {
    final count = ref.read(autocompleteServicesProvider).typedCategoryCounts;
    final request = _typedCountsRequest = Object();
    // Chinese tokens match through the dictionaries, which the catalog
    // counts do not cover: show the buttons without numbers.
    if (count == null || query.isChinese || query.token.trim().isEmpty) {
      _typedCounts = null;
      return;
    }
    Map<TagCategory, int>? counts;
    try {
      counts = await count(query);
    } catch (_) {
      // Buttons without counts still narrow the list.
    }
    if (!mounted || !identical(request, _typedCountsRequest)) return;
    _typedCounts = counts;
    _overlayEntry?.markNeedsBuild();
  }

  void _maybePromptZhDictionary(AutocompleteSettings settings) {
    if (!settings.showTranslations || settings.zhInstallPromptDismissed) return;
    if (!Localizations.localeOf(
      context,
    ).languageCode.toLowerCase().startsWith('zh')) {
      return;
    }
    final dictionary = ref.read(zhDictionaryServiceProvider);
    if (dictionary.state.isInstalled || dictionary.state.isBusy) return;
    ref.read(autocompleteSettingsProvider.notifier).dismissZhInstallPrompt();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(context.l10n.autocomplete_zhInstallPrompt),
          action: SnackBarAction(
            label: context.l10n.autocomplete_install,
            onPressed: () => dictionary.installOrUpdate(),
          ),
        ),
      );
    });
  }

  void _onCompletionStateChanged() {
    if (!mounted) return;
    final state = _orchestrator!.state;
    final candidates = state.candidates;
    // Picks are written in the syntax they were made for: completing a
    // library reference instead ends them.
    if (_picks.active && state.query?.kind != _picks.kind) _picks.end();
    final hasVisibleState =
        candidates.isNotEmpty ||
        !_continuation &&
            (state.isLocalLoading ||
                state.isRemoteLoading ||
                state.localError?.isNotEmpty == true ||
                state.remoteError != null ||
                state.translationError?.isNotEmpty == true ||
                state.query?.relatedTag != null ||
                ((_keepEmptyQueryVisible ?? false) && state.query != null));
    if (!hasVisibleState || (!_hasInputFocus && _pinnedRelatedTag == null)) {
      if (_overlayEntry != null) {
        AppLogger.d(
          'Removing popup from state: visible=$hasVisibleState '
              'related=${state.query?.relatedTag ?? ''} '
              'localLoading=${state.isLocalLoading} '
              'remoteLoading=${state.isRemoteLoading} '
              'focused=$_hasInputFocus',
          'Autocomplete',
        );
      }
      _removeOverlay();
      return;
    }
    if (candidates.isEmpty) {
      _selectedIndex = -1;
      _selectedId = null;
      _showOrUpdateOverlay();
      return;
    }
    final stableIndex = _selectedId == null
        ? -1
        : candidates.indexWhere((value) => value.stableId == _selectedId);
    if (stableIndex >= 0) {
      _selectedIndex = stableIndex;
    } else if (_continuation) {
      _selectedIndex = -1;
      _selectedId = null;
    } else {
      _selectedIndex = candidates.indexWhere((value) => !value.isExisting);
      if (_selectedIndex < 0) _selectedIndex = 0;
      _selectedId = candidates[_selectedIndex].stableId;
    }
    _showOrUpdateOverlay();
  }

  void _showOrUpdateOverlay() {
    final currentEntry = _overlayEntry;
    if (currentEntry != null) {
      currentEntry.markNeedsBuild();
      return;
    }
    final entry = OverlayEntry(builder: _buildOverlay);
    _overlayEntry = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
    widget.overlayHandle?.attach(_stepBack);
  }

  Widget _buildOverlay(BuildContext overlayContext) {
    final anchor = _anchorKey.currentContext?.findRenderObject();
    final rootOverlay = Overlay.of(context, rootOverlay: true);
    final theater = rootOverlay.context.findRenderObject();
    if (anchor is! RenderBox ||
        theater is! RenderBox ||
        !anchor.attached ||
        !theater.attached ||
        !anchor.hasSize ||
        !theater.hasSize) {
      return const SizedBox.shrink();
    }
    final targetRect =
        anchor.localToGlobal(Offset.zero, ancestor: theater) & anchor.size;
    final cursorOffset = _cursorOffset;
    final caretLeft = cursorOffset == null
        ? targetRect.left
        : targetRect.left + cursorOffset.dx;
    final caretBottom = cursorOffset == null
        ? targetRect.bottom
        : targetRect.top + cursorOffset.dy;
    final caretTop = cursorOffset == null
        ? targetRect.top
        : caretBottom - _caretLineHeight;
    final screen = theater.size;
    const viewportInset = 8.0;
    const caretGap = 8.0;
    final touchCompact =
        context.interactionPolicy.touchAvailable && screen.width < 600;
    final flutterView = View.of(overlayContext);
    final rawKeyboardInset =
        flutterView.viewInsets.bottom / flutterView.devicePixelRatio;
    final keyboardInset = math
        .max(MediaQuery.viewInsetsOf(overlayContext).bottom, rawKeyboardInset)
        .clamp(0.0, screen.height);
    // Overlay coordinates may already be inside a resized Scaffold. Translate
    // the window's keyboard edge instead of subtracting its inset twice.
    final overlayOrigin = theater.localToGlobal(Offset.zero);
    final logicalWindowHeight =
        flutterView.physicalSize.height / flutterView.devicePixelRatio;
    final safeInsets = MediaQuery.viewPaddingOf(overlayContext);
    final visibleTop = math.max(
      viewportInset,
      safeInsets.top - overlayOrigin.dy + viewportInset,
    );
    final visibleBottom = math.min(
      screen.height,
      logicalWindowHeight -
          keyboardInset -
          overlayOrigin.dy -
          (keyboardInset > 0 ? 0 : safeInsets.bottom),
    );
    final below = math.max(
      visibleBottom - viewportInset - caretBottom - caretGap,
      0.0,
    );
    final above = math.max(
      math.min(caretTop, visibleBottom) - caretGap - visibleTop,
      0.0,
    );
    final placeBelow = below >= 180 || below >= above;
    final availableHeight = placeBelow ? below : above;
    if (availableHeight < 44) {
      return const SizedBox.shrink();
    }
    final maxHeight = math.min(availableHeight, touchCompact ? 320.0 : 410.0);

    // Phone completion is a stable edge-aligned panel. Roomy viewports retain
    // the editor-style footprint and keep some leading text visible.
    final availableWidth = math.max(screen.width - viewportInset * 2, 0.0);
    final responsiveWidth = touchCompact
        ? availableWidth
        : math.max(360.0, availableWidth * 0.62);
    final width = math.min(672.0, math.min(availableWidth, responsiveWidth));
    final leadingContext = math.min(width * 0.12, 72.0);
    final maxLeft = screen.width - viewportInset - width;
    final left = touchCompact
        ? viewportInset
        : (caretLeft - leadingContext).clamp(viewportInset, maxLeft);
    final settings = ref.read(autocompleteSettingsProvider);
    final dictionaryState = ref.read(zhDictionaryServiceProvider).state;
    final cooccurrenceDataPackState = ref.read(
      cooccurrenceDataPackServiceProvider,
    );

    return Positioned(
      left: left,
      top: placeBelow ? caretBottom + caretGap : null,
      bottom: placeBelow ? null : screen.height - caretTop + caretGap,
      width: width,
      child: TextFieldTapRegion(
        child: CompletionOverlay(
          state: _orchestrator!.state,
          selectedIndex: _selectedIndex,
          maxHeight: maxHeight,
          scrollController: _scrollController,
          settings: settings,
          dictionaryState: dictionaryState,
          cooccurrenceDataPackState: cooccurrenceDataPackState,
          showAliases:
              settings.showAliases && (widget.config?.showTranslation ?? true),
          showTranslations:
              settings.showTranslations &&
              (widget.config?.showTranslation ?? true),
          showCategory: widget.config?.showCategory ?? true,
          showCount: widget.config?.showCount ?? true,
          onSelected: _tapIndex,
          onLongPressed: _longPressIndex,
          pickedIds: _picks.pickedIds,
          onCancelPicks: _picks.end,
          onInsertPicks: _insertPicks,
          onClose: _closeOverlay,
          onOpenSettings: _openAutocompleteSettings,
          // On touch the popup may cover the editor's own 分词 key.
          tagSections: _tagSections,
          movableTags: {
            for (final tag in _tagSections.keys)
              if (_moveSources(tag).isNotEmpty) tag,
          },
          onInsertSeparator:
              context.interactionPolicy.prefersTouchPresentation &&
                  !(widget.config?.treatSpacesAsSeparators ?? false)
              ? _insertSeparator
              : null,
          isRelatedPinned: _pinnedRelatedTag != null,
          onToggleRelatedPin: _orchestrator!.state.query?.relatedTag == null
              ? null
              : _toggleRelatedPin,
          measurer: _tileMeasurer,
          geometry: _listGeometry,
          categoryFilter: _categoryFilterFor(
            _orchestrator!.state.query,
            settings,
          ),
        ),
      ),
    );
  }

  /// Ends the tag at the caret with ", ", like the editor's 分词 key, and
  /// carries on with what fits next.
  void _insertSeparator() {
    final value = widget.controller.value;
    final caret = value.selection.isValid
        ? value.selection.end
        : value.text.length;
    final next = PromptTokenParser.insertSeparator(
      text: value.text,
      cursorPosition: caret,
    );
    widget.controller.value = TextEditingValue(
      text: next.text,
      selection: TextSelection.collapsed(offset: next.cursorPosition),
    );
    if (!_continueFromContext()) {
      _dismissOverlay('separator without a new slot');
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final relatedShortcut =
        event.logicalKey == LogicalKeyboardKey.space &&
        keyboard.isShiftPressed &&
        (keyboard.isControlPressed || keyboard.isMetaPressed);
    if (relatedShortcut) {
      _startQuery(related: true, resetPinnedRelatedTag: true, tagOnly: true);
      return KeyEventResult.handled;
    }
    if (_overlayEntry == null) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.enter &&
        keyboard.isShiftPressed &&
        _supportsNewlines) {
      if (event is KeyDownEvent) _closeOverlay();
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) _stepBack();
      return KeyEventResult.handled;
    }
    final movesTextCaret =
        event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.home ||
        event.logicalKey == LogicalKeyboardKey.end;
    if (movesTextCaret) {
      if (event is KeyDownEvent) _dismissOverlay('keyboard caret move');
      return KeyEventResult.ignored;
    }
    if (_picks.active) {
      // Enter or Tab writes the picks; the arrows, which choose a single
      // insert, do nothing rather than move the caret away.
      if (event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.tab) {
        if (event is KeyDownEvent) _insertPicks();
        return KeyEventResult.handled;
      }
      return event.logicalKey == LogicalKeyboardKey.arrowDown ||
              event.logicalKey == LogicalKeyboardKey.arrowUp
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    final candidates = _orchestrator?.state.candidates ?? const [];
    if (candidates.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1, candidates);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1, candidates);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.tab) {
      // Nothing picked yet: the key keeps its usual meaning.
      if (_selectedIndex < 0) return KeyEventResult.ignored;
      if (event is KeyDownEvent) {
        _selectIndex(_selectedIndex);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  void _moveSelection(int delta, List<CompletionCandidate> candidates) {
    _selectedIndex = (_selectedIndex + delta) % candidates.length;
    if (_selectedIndex < 0) _selectedIndex += candidates.length;
    _selectedId = candidates[_selectedIndex].stableId;
    _overlayEntry?.markNeedsBuild();
    _ensureSelectionVisible();
  }

  void _ensureSelectionVisible() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;

    final span = _listGeometry.spanOf(_selectedIndex);
    if (span == null) return;
    final itemTop = span.top;
    final itemBottom = span.bottom;
    final viewportTop = position.pixels;
    final viewportBottom = viewportTop + position.viewportDimension;
    double? target;

    if (itemTop < viewportTop) {
      target = itemTop;
    } else if (itemBottom > viewportBottom) {
      target = itemBottom - position.viewportDimension;
    }
    if (target == null) return;

    final boundedTarget = target.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((boundedTarget - position.pixels).abs() < 0.5) return;
    // Keyboard repeat is a high-frequency interaction. Match the reference
    // plugin's immediate edge scroll instead of starting overlapping animations
    // that make the list appear to bounce between rows.
    _scrollController.jumpTo(boundedTarget);
  }

  CompletionCandidate? _candidateAt(int index) {
    final candidates = _orchestrator?.state.candidates ?? const [];
    return index < 0 || index >= candidates.length ? null : candidates[index];
  }

  Iterable<int> _moveSources(String tag) {
    final scope = CompletionExclusionScope.maybeOf(context);
    final sections = _tagSections[tag];
    if (scope == null ||
        scope.takeTagFromSection == null ||
        sections == null ||
        sections.contains(scope.sectionNumber)) {
      return const [];
    }
    return sections.where(scope.movableSections.contains);
  }

  void _tapIndex(int index) {
    final candidate = _candidateAt(index);
    if (candidate == null) return;
    if (_picks.active) {
      _picks.toggle(candidate);
    } else if (candidate.isExisting) {
      _moveExistingTag(candidate);
    } else {
      _insert([candidate]);
    }
  }

  void _moveExistingTag(CompletionCandidate candidate) {
    final query = _orchestrator?.state.query;
    final text = widget.controller.text;
    if (query == null || query.fullText != text) return;

    final tag = candidate.canonicalTag;
    final range = query.replacementRange;
    final remaining = text.replaceRange(range.start, range.end, ',');
    if (PromptTokenParser.contextTags(
      text: remaining,
      cursorPosition: range.start,
      max: remaining.length,
    ).contains(tag)) {
      return;
    }

    final takeTag = CompletionExclusionScope.maybeOf(
      context,
    )?.takeTagFromSection;
    if (takeTag == null) return;
    for (final number in _moveSources(tag)) {
      final fragment = takeTag(number, tag);
      if (fragment == null) continue;
      _insert([candidate], movedFragment: fragment);
      return;
    }
  }

  /// A long press starts multi-select with the tile picked, or picks and
  /// drops it like a tap once the mode is on.
  void _longPressIndex(int index) {
    final candidate = _candidateAt(index);
    final query = _orchestrator?.state.query;
    if (candidate == null || query == null) return;
    if (_picks.active) {
      _picks.toggle(candidate);
    } else {
      _picks.start(candidate, query.kind);
    }
  }

  void _onPicksChanged() {
    _overlayEntry?.markNeedsBuild();
    // The Back handler follows the mode.
    if (mounted) setState(() {});
  }

  /// Back and Escape: leave multi-select first, then close the popup.
  void _stepBack() {
    if (_picks.active) {
      _picks.end();
    } else {
      _closeOverlay();
    }
  }

  /// Writes the picks in the order they were picked and leaves the mode.
  void _insertPicks() {
    final picks = _picks.picked;
    _picks.end();
    if (picks.isNotEmpty) _insert(picks);
  }

  void _selectIndex(int index) {
    final candidate = _candidateAt(index);
    if (candidate == null || candidate.isExisting) return;
    _insert([candidate]);
  }

  void _insert(List<CompletionCandidate> candidates, {String? movedFragment}) {
    final query = _orchestrator?.state.query;
    if (query == null) return;
    final settings = ref.read(autocompleteSettingsProvider);
    final tags = [for (final candidate in candidates) candidate.canonicalTag];
    final completedTags = query.kind == CompletionQueryKind.tag
        ? tags
        : const <String>[];
    final applied = movedFragment == null
        ? PromptTokenParser.applyAll(
            text: widget.controller.text,
            query: query,
            canonicalTags: tags,
            autoInsertComma:
                settings.autoInsertComma &&
                (widget.config?.autoInsertComma ?? true),
            replaceUnderscores:
                settings.replaceUnderscores ||
                (widget.config?.replaceUnderscoreWithSpace ?? false),
          )
        : PromptTokenParser.applyFragment(
            text: widget.controller.text,
            query: query,
            fragment: movedFragment,
            autoInsertComma: true,
          );
    _applyingSuggestion = true;
    widget.controller.value = TextEditingValue(
      text: applied.text,
      selection: TextSelection.collapsed(offset: applied.cursorPosition),
    );
    _applyingSuggestion = false;
    _scheduleCursorMetricsUpdate();
    widget.onChanged?.call(applied.text);
    widget.onSuggestionSelected?.call(applied.text);
    if (movedFragment == null && settings.personalRankingEnabled) {
      for (final tag in completedTags) {
        unawaited(ref.read(tagUsageHistoryProvider).record(tag));
      }
    }
    if (movedFragment == null &&
        completedTags.isNotEmpty &&
        settings.pairLearningEnabled) {
      final insertAt = query.replacementRange.start;
      var previous = PromptTokenParser.contextTags(
        text: query.fullText.substring(0, insertAt),
        cursorPosition: insertAt,
        max: 3,
        splitOnSpaces: widget.config?.treatSpacesAsSeparators ?? false,
      );
      // Each pick follows the ones written before it, nearest first.
      for (final tag in completedTags) {
        unawaited(ref.read(tagPairHistoryProvider).record(previous, tag));
        previous = [tag, ...previous.take(2)];
      }
    }
    _selectedId = null;
    _dismissOverlay();
    final nextRelatedTag = _pinnedRelatedTag ?? completedTags.lastOrNull;
    if (settings.relatedTagsEnabled &&
        (widget.config?.showRelatedAfterInsert ?? true) &&
        nextRelatedTag != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hasInputFocus) {
          _startQuery(related: true, relatedTagOverride: nextRelatedTag);
        }
      });
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    final keyboard = HardwareKeyboard.instance;
    final isPrimaryClick = event.buttons == kPrimaryButton;
    final requestsRelated = keyboard.isControlPressed || keyboard.isMetaPressed;
    if (isPrimaryClick && requestsRelated) {
      _relatedClickPointers.add(event.pointer);
      _regularClickPointers.remove(event.pointer);
    } else if (isPrimaryClick) {
      _regularClickPointers.add(event.pointer);
      _relatedClickPointers.remove(event.pointer);
    } else {
      _relatedClickPointers.remove(event.pointer);
      _regularClickPointers.remove(event.pointer);
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _scheduleCursorMetricsUpdate();
    final keyboard = HardwareKeyboard.instance;
    final startedAsRelated = _relatedClickPointers.remove(event.pointer);
    final startedAsRegular = _regularClickPointers.remove(event.pointer);
    final isPrimaryClick = startedAsRelated || startedAsRegular;
    final requestsRelated =
        isPrimaryClick &&
        (startedAsRelated ||
            keyboard.isControlPressed ||
            keyboard.isMetaPressed);
    if (requestsRelated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hasInputFocus) {
          _startQuery(
            related: true,
            resetPinnedRelatedTag: true,
            keepEmptyVisible: true,
            tagOnly: true,
          );
        }
      });
      return;
    }

    final settings = ref.read(autocompleteSettingsProvider);
    final selection = widget.controller.selection;
    if (!startedAsRegular ||
        !settings.openOnTagClick ||
        !selection.isValid ||
        !selection.isCollapsed) {
      if (_pinnedRelatedTag == null) {
        _dismissOverlay('pointer interaction without an open intent');
      }
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _hasInputFocus) {
        _startQuery(resetPinnedRelatedTag: true, keepEmptyVisible: true);
      }
    });
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _relatedClickPointers.remove(event.pointer);
    _regularClickPointers.remove(event.pointer);
  }

  void _toggleRelatedPin() {
    final relatedTag = _orchestrator?.state.query?.relatedTag;
    if (relatedTag == null) return;
    _pinnedRelatedTag = _pinnedRelatedTag == null ? relatedTag : null;
    _overlayEntry?.markNeedsBuild();
  }

  void _closeOverlay() {
    _pinnedRelatedTag = null;
    _dismissOverlay('explicit close');
  }

  void _dismissOverlay([String reason = 'query replaced']) {
    _keepEmptyQueryVisible = false;
    _continuation = false;
    // What the header buttons narrowed goes with the popup; a pinned tag,
    // whose popup comes straight back, keeps its related filter.
    if (_pinnedRelatedTag == null) _resetRelatedFilter();
    _resetTypedFilter();
    final state = _orchestrator?.state;
    if (_overlayEntry != null || state?.query != null) {
      AppLogger.d(
        'Closing popup: reason=$reason '
            'query=${state?.query?.token ?? ''} '
            'related=${state?.query?.relatedTag ?? ''} '
            'localLoading=${state?.isLocalLoading ?? false} '
            'remoteLoading=${state?.isRemoteLoading ?? false} '
            'focused=$_hasInputFocus',
        'Autocomplete',
      );
    }
    _orchestrator?.cancel();
    _removeOverlay();
  }

  void _removeOverlay() {
    final entry = _overlayEntry;
    if (entry == null) return;
    _overlayEntry = null;
    widget.overlayHandle?.detach(_stepBack);
    _picks.end();
    entry.remove();
    entry.dispose();
  }

  void _openAutocompleteSettings() {
    _closeOverlay();
    _focusNode.unfocus();
    // Let the root overlay entry detach before GoRouter replaces its anchor.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.go('${AppRoutes.settings}?section=storage');
    });
  }

  void _disposeOrchestrator() {
    _orchestrator?.removeListener(_onCompletionStateChanged);
    _orchestrator?.dispose();
    _orchestrator = null;
  }

  @override
  void dispose() {
    _visibleTranslationDebounce?.cancel();
    widget.overlayHandle?.unbindRelated(_showRelatedTags);
    widget.overlayHandle?.unbindSuggestNext(_suggestNext);
    widget.controller.removeListener(_onTextChanged);
    _focusNode.removeListener(_onFocusChanged);
    _picks.removeListener(_onPicksChanged);
    _removeOverlay();
    _picks.dispose();
    _ownedFocusNode?.dispose();
    _disposeOrchestrator();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AutocompleteSettings>(autocompleteSettingsProvider, (_, next) {
      if (!next.enabled) {
        _dismissOverlay('autocomplete disabled');
        return;
      }
      if (!next.relatedTagsEnabled) _pinnedRelatedTag = null;
      final activeRelatedTag = _orchestrator?.state.query?.relatedTag;
      final relatedTag = _pinnedRelatedTag ?? activeRelatedTag;
      if (_hasInputFocus && (_overlayEntry != null || relatedTag != null)) {
        _startQuery(
          related: relatedTag != null,
          relatedTagOverride: relatedTag,
          keepEmptyVisible: _keepEmptyQueryVisible ?? false,
        );
      }
    });
    ref.listen(zhDictionaryServiceProvider, (_, __) {
      _overlayEntry?.markNeedsBuild();
    });
    // Back leaves multi-select before anything else, unless the editor
    // around the field steps the popup back itself.
    final hostHandlesBack = widget.overlayHandle?.hostHandlesBack ?? false;
    return SizedBox(
      key: _anchorKey,
      child: PopScope<void>(
        canPop: hostHandlesBack || !_picks.active,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !hostHandlesBack) _picks.end();
        },
        child: Focus(
          onFocusChange: _onDescendantFocusChanged,
          onKeyEvent: _onKeyEvent,
          child: Listener(
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: NotificationListener<ScrollNotification>(
              onNotification: (_) {
                _scheduleCursorMetricsUpdate();
                return false;
              },
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
