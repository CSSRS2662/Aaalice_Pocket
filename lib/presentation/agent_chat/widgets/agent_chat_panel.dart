import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../prompt_assistant/providers/prompt_assistant_config_provider.dart';
import '../../prompt_assistant/providers/web_access_provider.dart';
import '../../agent_settings/providers/agent_settings_provider.dart';
import '../../providers/generation/image_generation_selectors.dart';
import '../../providers/image_generation_provider.dart';
import '../../../core/agent/resources/agent_chat_resource_reference.dart';
import '../providers/agent_chat_fast_mode_provider.dart';
import '../providers/agent_chat_notifier.dart';
import '../providers/agent_chat_surface_registry.dart';
import 'agent_chat_composer.dart';
import 'agent_chat_header.dart';
import 'agent_chat_messages.dart';
import 'agent_chat_panel_controller.dart';
import 'agent_chat_panel_coordinator.dart';
import 'agent_chat_panel_view_data.dart';
import 'agent_chat_reading_preferences.dart';
import 'agent_resource_drop_region.dart';
import 'agent_chat_status.dart';
import 'agent_chat_question_card.dart';

final _agentChatViewportStoreProvider = Provider<AgentChatViewportStore>(
  (ref) => AgentChatViewportStore(),
);

/// Stable shell for the AI chat workspace.
///
/// Ephemeral editing, focus, scrolling, image and preview resources live in
/// [AgentChatPanelController]. Provider-facing operations live in
/// [AgentChatPanelCoordinator], while child widgets receive immutable data and
/// typed commands only.
class AgentChatPanel extends ConsumerStatefulWidget {
  const AgentChatPanel({
    super.key,
    this.onClose,
    this.onOpenSettings,
    this.fullScreen = false,
    this.headerWrapper,
    this.onPopOut,
    this.onDock,
    this.focusRequest,
    this.backgroundColor,
  });

  final VoidCallback? onClose;
  final VoidCallback? onOpenSettings;
  final bool fullScreen;
  final Widget Function(Widget child)? headerWrapper;
  final VoidCallback? onPopOut;
  final VoidCallback? onDock;

  /// Moves keyboard focus to the composer when the host asks for it, even if
  /// the request was issued before this panel mounted.
  final AgentChatFocusRequest? focusRequest;

  /// Canvas behind the stacked layout; defaults to the page surface.
  final Color? backgroundColor;

  @override
  ConsumerState<AgentChatPanel> createState() => _AgentChatPanelState();
}

class _AgentChatPanelState extends ConsumerState<AgentChatPanel> {
  late final AgentChatNotifier _notifier;
  late final AgentChatPanelController _controller;
  late final AgentChatPanelCoordinator _coordinator;
  late final AgentChatPanelCommands _commands = _coordinator.commands(context);

  @override
  void initState() {
    super.initState();
    _notifier = ref.read(agentChatNotifierProvider.notifier);
    final initialState = ref.read(agentChatNotifierProvider);
    _controller = AgentChatPanelController(
      viewportStore: ref.read(_agentChatViewportStoreProvider),
      initialSessionId: initialState.activeSessionId,
    )..addListener(_refresh);
    _controller.syncComposerText(initialState.composerText);
    _controller.inputController.addListener(_syncComposerDraft);
    _coordinator = AgentChatPanelCoordinator(
      ref: ref,
      controller: _controller,
      isMounted: () => mounted,
    );
    widget.focusRequest?.addListener(_scheduleRequestedFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(agentChatNotifierProvider.notifier).ensureInitialized(),
      );
      _applyRequestedFocus();
    });
  }

  @override
  void didUpdateWidget(AgentChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusRequest != widget.focusRequest) {
      oldWidget.focusRequest?.removeListener(_scheduleRequestedFocus);
      widget.focusRequest?.addListener(_scheduleRequestedFocus);
      _scheduleRequestedFocus();
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _syncComposerDraft() {
    ref
        .read(agentChatNotifierProvider.notifier)
        .setComposerText(_controller.inputController.text);
  }

  // Hosts request focus in the frame that reveals them; waiting for layout
  // lets focus land on a composer that is already visible.
  void _scheduleRequestedFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyRequestedFocus());
  }

  void _applyRequestedFocus() {
    if (!mounted || widget.focusRequest?.consume() != true) return;
    _controller.inputFocus.requestFocus();
  }

  @override
  void dispose() {
    widget.focusRequest?.removeListener(_scheduleRequestedFocus);
    _controller.removeListener(_refresh);
    _controller.inputController.removeListener(_syncComposerDraft);
    _notifier.flushComposerDraftSync();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 仅在非 composerText 字段变化时重建整个面板；输入框打字只经由
    // AgentChatComposer 本地按需刷新，避免每次按键重绘消息列表与顶栏。
    ref.listen<String>(
      agentChatNotifierProvider.select((s) => s.composerText),
      (_, next) => _controller.syncComposerText(next),
    );
    final state = ref
        .watch(
          agentChatNotifierProvider.select(_AgentChatPanelStateSnapshot.new),
        )
        .state;
    final config = ref.watch(promptAssistantConfigProvider);
    final agentSettings = ref.watch(agentSettingsProvider);
    final webAccess = ref.watch(webAccessConfigProvider);
    final fastModeEnabled = ref.watch(agentChatFastModeProvider);
    final currentCanvasId = ref.watch(
      imageGenerationNotifierProvider.select(selectCurrentCanvasImageId),
    );
    final currentCanvasReference = currentCanvasId == null
        ? null
        : AgentChatResourceReference(
            kind: AgentChatResourceKind.generatedImage,
            source: 'generation_history',
            resourceId: currentCanvasId,
          );
    _controller
      ..attachOverlayContext(context)
      ..observe(state)
      ..syncComposerText(state.composerText);
    _coordinator.currentCanvasReference = currentCanvasReference;
    final commands = _commands;

    return LayoutBuilder(
      builder: (context, constraints) {
        final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
        final viewData = AgentChatPanelViewData(
          state: state,
          config: config,
          agentSettings: agentSettings,
          webAccess: webAccess,
          fullScreen: widget.fullScreen,
          compactHeight: constraints.maxHeight <= 520 || keyboardVisible,
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          onClose: widget.onClose,
          onOpenSettings: widget.onOpenSettings,
          headerWrapper: widget.headerWrapper,
          onPopOut: widget.onPopOut,
          onDock: widget.onDock,
          currentCanvasReference: currentCanvasReference,
          fastModeEnabled: fastModeEnabled,
        );
        final useStackedLayout =
            widget.fullScreen ||
            constraints.maxWidth < 600 ||
            viewData.compactHeight;
        final panel = AgentResourceDropRegion(
          onDrop: commands.addPendingResource,
          child: useStackedLayout
              ? _MobileAgentChatLayout(
                  viewData: viewData,
                  commands: commands,
                  controller: _controller,
                  backgroundColor:
                      widget.backgroundColor ??
                      Theme.of(context).colorScheme.surface,
                )
              : _EmbeddedAgentChatLayout(
                  viewData: viewData,
                  commands: commands,
                  controller: _controller,
                ),
        );
        return AgentChatReadingPreferences(
          config: agentSettings.settings.chat,
          desktop: switch (Theme.of(context).platform) {
            TargetPlatform.windows ||
            TargetPlatform.macOS ||
            TargetPlatform.linux => true,
            _ => false,
          },
          child: SafeArea(child: panel),
        );
      },
    );
  }
}

class _EmbeddedAgentChatLayout extends StatelessWidget {
  const _EmbeddedAgentChatLayout({
    required this.viewData,
    required this.commands,
    required this.controller,
  });

  final AgentChatPanelViewData viewData;
  final AgentChatPanelCommands commands;
  final AgentChatPanelController controller;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      AgentChatHeader(viewData: viewData, commands: commands),
      Expanded(
        child: AgentChatMessages(
          viewData: viewData,
          commands: commands,
          controller: controller,
        ),
      ),
      AgentChatStatus(viewData: viewData, commands: commands),
      if (viewData.state.questionRequest case final request?)
        Expanded(
          flex: 2,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: AgentChatQuestionCard(request: request),
          ),
        )
      else if (viewData.state.routeReady)
        AgentChatComposer(
          viewData: viewData,
          commands: commands,
          controller: controller,
        ),
    ],
  );
}

class _MobileAgentChatLayout extends StatelessWidget {
  const _MobileAgentChatLayout({
    required this.viewData,
    required this.commands,
    required this.controller,
    required this.backgroundColor,
  });

  final AgentChatPanelViewData viewData;
  final AgentChatPanelCommands commands;
  final AgentChatPanelController controller;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: const ValueKey('agent-chat-mobile-viewport'),
      color: backgroundColor,
      child: Column(
        children: [
          AgentChatHeader(viewData: viewData, commands: commands),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Keep decisions adjacent to the composer without allowing a
                // long approval or error to displace input on an IME viewport.
                final statusFraction = viewData.compactHeight ? 0.24 : 0.38;
                final statusMaxHeight = (constraints.maxHeight * statusFraction)
                    .clamp(0.0, 280.0);
                return Column(
                  children: [
                    Expanded(
                      child: AgentChatMessages(
                        viewData: viewData,
                        commands: commands,
                        controller: controller,
                      ),
                    ),
                    _AgentChatStatusViewport(
                      key: const ValueKey('agent-chat-mobile-status-viewport'),
                      maxHeight: statusMaxHeight,
                      viewData: viewData,
                      commands: commands,
                    ),
                    if (viewData.state.questionRequest case final request?)
                      Expanded(
                        flex: 2,
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: AgentChatQuestionCard(request: request),
                        ),
                      )
                    else if (viewData.state.routeReady)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: constraints.maxHeight * 0.82,
                        ),
                        child: _composer(),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _composer() {
    // Keep the EditableText under the same element hierarchy when the IME
    // changes the available height. Swapping this wrapper only for the compact
    // layout detached the externally-owned FocusNode and dismissed Android's
    // keyboard immediately after it opened.
    return AgentChatComposer(
      viewData: viewData,
      commands: commands,
      controller: controller,
    );
  }
}

class _AgentChatStatusViewport extends StatelessWidget {
  const _AgentChatStatusViewport({
    super.key,
    required this.maxHeight,
    required this.viewData,
    required this.commands,
  });

  final double maxHeight;
  final AgentChatPanelViewData viewData;
  final AgentChatPanelCommands commands;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: maxHeight),
    child: SingleChildScrollView(
      primary: false,
      child: AgentChatStatus(viewData: viewData, commands: commands),
    ),
  );
}

/// 包装 [AgentChatState]，将相等性比较限定为除 `composerText` 之外的全部字段。
class _AgentChatPanelStateSnapshot {
  const _AgentChatPanelStateSnapshot(this.state);

  final AgentChatState state;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _AgentChatPanelStateSnapshot) return false;
    final a = state;
    final b = other.state;
    if (identical(a, b)) return true;
    return a.initialized == b.initialized &&
        a.status == b.status &&
        identical(a.messages, b.messages) &&
        identical(a.streamingMessage, b.streamingMessage) &&
        identical(a.activities, b.activities) &&
        identical(a.queuedMessages, b.queuedMessages) &&
        a.workPhase == b.workPhase &&
        identical(a.sessions, b.sessions) &&
        a.activeSessionId == b.activeSessionId &&
        identical(a.skills, b.skills) &&
        a.routeLabel == b.routeLabel &&
        a.routeReady == b.routeReady &&
        a.routeError == b.routeError &&
        a.error == b.error &&
        a.compacting == b.compacting &&
        a.sessionTransitioning == b.sessionTransitioning &&
        a.sessionContentLoading == b.sessionContentLoading &&
        identical(a.approvalRequest, b.approvalRequest) &&
        identical(a.questionRequest, b.questionRequest) &&
        identical(a.totalUsage, b.totalUsage) &&
        identical(a.lastRequestUsage, b.lastRequestUsage) &&
        a.contextUsage == b.contextUsage &&
        a.thinkingLevel == b.thinkingLevel &&
        identical(a.availableThinkingLevels, b.availableThinkingLevels) &&
        identical(a.pendingResources, b.pendingResources) &&
        identical(a.unavailableResourceKeys, b.unavailableResourceKeys) &&
        a.sessionInstructions == b.sessionInstructions &&
        identical(a.turns, b.turns) &&
        a.hasEarlierTurns == b.hasEarlierTurns &&
        a.historyLoading == b.historyLoading &&
        a.historyCursor == b.historyCursor &&
        a.prependAnchorEntryId == b.prependAnchorEntryId;
  }

  @override
  int get hashCode => Object.hash(
    state.initialized,
    state.status,
    identityHashCode(state.messages),
    identityHashCode(state.streamingMessage),
    identityHashCode(state.activities),
    identityHashCode(state.queuedMessages),
    state.workPhase,
    state.activeSessionId,
    state.routeReady,
    state.error,
    state.compacting,
    state.sessionTransitioning,
    state.sessionContentLoading,
    identityHashCode(state.approvalRequest),
    identityHashCode(state.questionRequest),
    identityHashCode(state.turns),
  );
}
