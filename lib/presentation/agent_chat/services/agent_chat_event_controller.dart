import 'dart:async';
import 'dart:collection';

import '../../../core/agent/agent.dart';
import '../../../core/agent/context_usage.dart';
import '../../../core/agent/harness/session/session_types.dart'
    as session_types;
import '../models/agent_chat_prompt_envelope.dart';
import '../providers/agent_chat_state.dart';
import 'agent_chat_session_controller.dart';
import 'agent_tool_permission_controller.dart';

class AgentChatEventController {
  AgentChatEventController({
    required AgentChatSessionController sessionController,
    required AgentToolPermissionController permissionController,
    required AgentChatState Function() readState,
    required void Function(AgentChatState state) writeState,
    required bool Function() isMounted,
  }) : _sessionController = sessionController,
       _permissionController = permissionController,
       _readState = readState,
       _writeState = writeState,
       _isMounted = isMounted;

  static const Duration _streamUpdateInterval = Duration(milliseconds: 50);

  final AgentChatSessionController _sessionController;
  final AgentToolPermissionController _permissionController;
  final AgentChatState Function() _readState;
  final void Function(AgentChatState) _writeState;
  final bool Function() _isMounted;
  final Queue<_AgentRunTurnContext> _runContexts = Queue();
  Timer? _streamFlushTimer;
  AssistantMessage? _pendingStreamingMessage;
  AgentChatWorkPhase? _pendingWorkPhase;
  DateTime? _lastStreamEmitAt;

  void _discardPendingStreamDelta() {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _pendingStreamingMessage = null;
    _pendingWorkPhase = null;
  }

  void _flushPendingStreamDelta() {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    final pendingMessage = _pendingStreamingMessage;
    final pendingPhase = _pendingWorkPhase;
    _pendingStreamingMessage = null;
    _pendingWorkPhase = null;
    if (pendingMessage == null || pendingPhase == null || !_isMounted()) {
      return;
    }
    _lastStreamEmitAt = DateTime.now();
    _writeState(
      _readState().copyWith(
        streamingMessage: pendingMessage,
        workPhase: pendingPhase,
      ),
    );
  }

  void _enqueueStreamDelta(
    AssistantMessage partial,
    AgentChatWorkPhase phase,
  ) {
    final now = DateTime.now();
    final lastEmit = _lastStreamEmitAt;
    final currentPhase = _readState().workPhase;
    final elapsed = lastEmit == null ? null : now.difference(lastEmit);
    if (_streamFlushTimer == null &&
        (elapsed == null ||
            elapsed >= _streamUpdateInterval ||
            currentPhase != phase)) {
      _pendingStreamingMessage = null;
      _pendingWorkPhase = null;
      _lastStreamEmitAt = now;
      _writeState(
        _readState().copyWith(
          streamingMessage: partial,
          workPhase: phase,
        ),
      );
      return;
    }
    _pendingStreamingMessage = partial;
    _pendingWorkPhase = phase;
    if (_streamFlushTimer == null) {
      final remaining = elapsed == null
          ? _streamUpdateInterval
          : _streamUpdateInterval - elapsed;
      _streamFlushTimer = Timer(
        remaining > Duration.zero ? remaining : Duration.zero,
        _flushPendingStreamDelta,
      );
    }
  }

  void dispose() {
    _discardPendingStreamDelta();
    _lastStreamEmitAt = null;
  }

  _AgentRunTurnContext? get _currentRunContext =>
      _runContexts.isEmpty ? null : _runContexts.last;

  _AgentRunTurnContext? get _contextWithActiveTurn {
    for (final context in _runContexts.toList().reversed) {
      if (context.currentTurnId != null) return context;
    }
    return null;
  }

  Future<void> handle(AgentEvent event, AbortSignal signal) async {
    if (!_isMounted()) return;
    switch (event) {
      case AgentEventAgentStart():
        final turnId = await _sessionController.startTurn();
        if (turnId != null) {
          _runContexts.add(_AgentRunTurnContext(turnId));
        }
      case AgentEventMessageStart():
        _discardPendingStreamDelta();
        _lastStreamEmitAt = null;
        if (event.message is AssistantMessage) {
          _writeState(
            _readState().copyWith(
              streamingMessage: event.message as AssistantMessage,
              workPhase: AgentChatWorkPhase.thinking,
            ),
          );
        }
      case AgentEventMessageUpdate():
        final update = event.assistantMessageEvent;
        if (update is AmTextDelta || update is AmThinkingDelta) {
          _enqueueStreamDelta(
            update.partial,
            update is AmThinkingDelta
                ? AgentChatWorkPhase.thinking
                : AgentChatWorkPhase.responding,
          );
        }
      case AgentEventMessageEnd():
        _discardPendingStreamDelta();
        _lastStreamEmitAt = null;
        final message = event.message;
        final shouldPersist =
            message is! AssistantMessage ||
            message.content.any(
              (content) => switch (content) {
                AssistantTextContent() =>
                  content.text.trim().isNotEmpty ||
                      content.signature?.isNotEmpty == true,
                AssistantThinkingContent() =>
                  content.thinking.trim().isNotEmpty ||
                      content.signature?.isNotEmpty == true,
                ToolCallContent() =>
                  content.id.trim().isNotEmpty &&
                      content.name.trim().isNotEmpty,
              },
            );
        if (!shouldPersist) {
          _writeState(_readState().copyWith(clearStreamingMessage: true));
        } else {
          _writeState(
            _readState().copyWith(
              messages: [..._readState().messages, message],
              clearStreamingMessage: true,
            ),
          );
          await _sessionController.persistMessage(message);
          if (isVisualUserMessage(message)) {
            await _sessionController.autoNameSession();
          }
        }
        if (message is AssistantMessage && message.usage != null) {
          _sessionController.totalUsage =
              _sessionController.totalUsage + message.usage!;
        }
        final current = _readState();
        final contextUsage = resolveAgentContextUsage(
          _sessionController.agent?.state.messages ?? current.messages,
          contextWindow: current.contextUsage.contextWindow,
        );
        _writeState(
          current.copyWith(
            totalUsage: _sessionController.totalUsage,
            lastRequestUsage: message is AssistantMessage
                ? message.usage
                : null,
            clearLastRequestUsage:
                message is AssistantMessage && message.usage == null,
            contextUsage: contextUsage,
          ),
        );
      case AgentEventToolExecutionStart():
        _flushPendingStreamDelta();
        final args = event.args;
        final normalizedArgs = args is Map<String, dynamic>
            ? args
            : const <String, dynamic>{};
        final turnId =
            _contextWithActiveTurn?.currentTurnId ??
            _sessionController.activeTurnId;
        await _sessionController.recordToolStarted(
          toolCallId: event.toolCallId,
          toolName: event.toolName,
          args: normalizedArgs,
        );
        final startedAt = DateTime.now().millisecondsSinceEpoch;
        _writeState(
          _readState().copyWith(
            activities: [
              ..._readState().activities,
              AgentToolActivity(
                toolCallId: event.toolCallId,
                toolName: event.toolName,
                args: normalizedArgs,
                turnId: turnId,
                itemId: 'call:${event.toolCallId}',
                startedAt: startedAt,
              ),
            ],
            workPhase: AgentChatWorkPhase.usingTools,
          ),
        );
      case AgentEventToolExecutionUpdate():
        final preview = event.partialResult.content
            .whereType<ToolResultTextContent>()
            .map((content) => content.text)
            .join();
        _writeState(
          _readState().copyWith(
            activities: [
              for (final activity in _readState().activities)
                activity.toolCallId == event.toolCallId
                    ? activity.copyWith(content: preview)
                    : activity,
            ],
          ),
        );
      case AgentEventToolExecutionEnd():
        await _permissionController.writeAudit(
          id: '${event.toolCallId}.result',
          summary: '${event.toolName} completed',
          result: _permissionController.takeDecision(event.toolCallId),
          error: event.isError ? _resultPreview(event.result) : null,
        );
        _writeState(
          _readState().copyWith(
            activities: [
              for (final activity in _readState().activities)
                activity.toolCallId == event.toolCallId
                    ? activity.copyWith(
                        status: event.isError
                            ? AgentToolActivityStatus.failed
                            : AgentToolActivityStatus.succeeded,
                        content: _resultPreview(event.result),
                        completedAt: DateTime.now().millisecondsSinceEpoch,
                      )
                    : activity,
            ],
          ),
        );
      case AgentEventAgentEnd():
        _flushPendingStreamDelta();
        final runContext = _runContexts.isEmpty ? null : _runContexts.first;
        final turnId = runContext?.currentTurnId ?? runContext?.lastTurnId;
        AssistantMessage? lastAssistant;
        for (final message in event.messages.reversed) {
          if (message is AssistantMessage) {
            lastAssistant = message;
            break;
          }
        }
        final failed = lastAssistant?.stopReason == StopReason.error;
        final aborted = lastAssistant?.stopReason == StopReason.aborted;
        final agent = _sessionController.agent;
        if (agent != null) {
          final unconsumed = _queuedMessages(agent);
          for (final queued in unconsumed) {
            await _sessionController.cancelQueuedPrompt(queued.message);
          }
          agent.clearAllQueues();
        }
        if (turnId != null) {
          await _sessionController.finishTurn(
            turnId: turnId,
            outcome: failed
                ? session_types.OperationOutcomeKind.failed
                : aborted
                ? session_types.OperationOutcomeKind.aborted
                : session_types.OperationOutcomeKind.completed,
            error: failed ? lastAssistant?.errorMessage : null,
          );
        }
        if (runContext != null) {
          _runContexts.remove(runContext);
        }
        _writeState(
          _readState().copyWith(
            activities: const [],
            sessions: await _sessionController.listSessions(),
            queuedMessages: agent == null ? const [] : _queuedMessages(agent),
            workPhase: AgentChatWorkPhase.idle,
          ),
        );
      case AgentEventTurnEnd():
        _flushPendingStreamDelta();
        final message = event.message;
        // A Pi run operation spans the complete Agent lifecycle. Individual
        // assistant turns may still be followed by steering, tools, or
        // follow-up input, so only AgentEnd may persist operation_finished.
        if (message is AssistantMessage &&
            message.errorMessage != null &&
            message.stopReason == StopReason.error) {
          _writeState(_readState().copyWith(error: message.errorMessage));
          _writeState(
            _readState().copyWith(workPhase: AgentChatWorkPhase.failed),
          );
        }
      case AgentEventTurnStart():
        final runContext = _currentRunContext;
        if (runContext == null) {
          final turnId = await _sessionController.startTurn();
          if (turnId != null) {
            _runContexts.add(_AgentRunTurnContext(turnId));
          }
        } else if (runContext.currentTurnId == null) {
          final turnId = await _sessionController.startTurn();
          if (turnId != null) {
            runContext
              ..currentTurnId = turnId
              ..lastTurnId = turnId;
          }
        }
        final agent = _sessionController.agent;
        if (agent != null) {
          _writeState(
            _readState().copyWith(queuedMessages: _queuedMessages(agent)),
          );
        }
    }
  }

  String _resultPreview(AgentToolResult result) => result.content
      .whereType<ToolResultTextContent>()
      .map((content) => content.text)
      .join();

  List<AgentQueuedMessage> _queuedMessages(Agent agent) => [
    for (final entry in agent.steeringQueue)
      AgentQueuedMessage(
        kind: AgentQueuedMessageKind.steering,
        id: entry.id,
        message: entry.message,
      ),
    for (final entry in agent.followUpQueue)
      AgentQueuedMessage(
        kind: AgentQueuedMessageKind.followUp,
        id: entry.id,
        message: entry.message,
      ),
  ];
}

final class _AgentRunTurnContext {
  _AgentRunTurnContext(String turnId)
    : currentTurnId = turnId,
      lastTurnId = turnId;

  String? currentTurnId;
  String lastTurnId;
}
