import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:nai_launcher/core/constants/api_constants.dart';
import 'package:nai_launcher/core/network/nai_api_endpoint.dart';
import 'package:nai_launcher/data/models/image/image_params.dart';
import 'package:nai_launcher/data/models/user/user_subscription.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/presentation/providers/cost_estimate_provider.dart';
import 'package:nai_launcher/presentation/providers/generation/image_generation_selectors.dart';
import 'package:nai_launcher/presentation/providers/generation/mobile_generation_presentation_provider.dart';
import 'package:nai_launcher/presentation/providers/image_generation_provider.dart';
import 'package:nai_launcher/presentation/providers/subscription_provider.dart';
import 'package:nai_launcher/presentation/providers/third_party_wallet_balance_provider.dart';
import 'package:nai_launcher/presentation/screens/generation/mobile_generation_view_data.dart';
import 'package:nai_launcher/presentation/screens/generation/mobile_workbench/mobile_generate_bar.dart';
import 'package:nai_launcher/presentation/screens/generation/widgets/generation_controls/generation_loading_indicator.dart';
import 'package:nai_launcher/presentation/themes/app_theme.dart';
import 'package:nai_launcher/presentation/themes/theme_extension.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  final generate = find.byKey(const ValueKey('generation-mobile-generate'));
  final bar = find.byKey(const ValueKey('generation-mobile-bottom-bar'));

  testWidgets('底栏只有一行：智能体、队列在生成按钮左侧，额度不在底栏', (tester) async {
    for (final (width, scale) in [(390.0, 1.0), (320.0, 1.0), (320.0, 3.0)]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpWidget(_subject(textScale: scale));
      await tester.pump();
      final reason = '$width@$scale';

      // Stamina and balance moved to the header.
      expect(find.byKey(const ValueKey('opus-stamina-bar')), findsNothing);
      expect(find.text('9,993'), findsNothing);

      final generateRect = tester.getRect(generate);
      var previousRight = 0.0;
      for (final key in [
        'generation-add-current-to-queue',
        'generation-agent-drawer-action',
        'generation-mobile-queue-action',
      ]) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(rect.left, greaterThanOrEqualTo(previousRight), reason: key);
        expect(rect.right, lessThanOrEqualTo(generateRect.left), reason: key);
        expect(rect.shortestSide, greaterThanOrEqualTo(44), reason: key);
        expect((rect.center.dy - generateRect.center.dy).abs(), lessThan(1));
        previousRight = rect.right;
      }
      expect(generateRect.right, lessThanOrEqualTo(width));
      expect(
        tester.getRect(bar).height - generateRect.height,
        lessThanOrEqualTo(18 + 0.1),
        reason: 'only padding around the one action row',
      );
      expect(tester.takeException(), isNull, reason: reason);
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('第三方生成按钮省略 Anlas 预估', (tester) async {
    await tester.pumpWidget(_subject(thirdParty: true, cost: 18));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: generate, matching: find.text('生成')),
      findsOneWidget,
    );
    expect(find.text('18'), findsNothing);
  });

  testWidgets('生成开始和满进度时立即切换底色，收尾时可以停止', (tester) async {
    final container = ProviderContainer(
      overrides: [
        imageGenerationNotifierProvider.overrideWith(
          () => _StateImageGenerationNotifier(const ImageGenerationState()),
        ),
      ],
    );
    addTearDown(container.dispose);
    final notifier =
        container.read(imageGenerationNotifierProvider.notifier)
            as _StateImageGenerationNotifier;
    var cancelled = 0;
    final theme = AppTheme.getTheme(Brightness.light);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: theme,
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                child: Consumer(
                  builder: (context, ref, _) {
                    final state = ref.watch(imageGenerationNotifierProvider);
                    return MobileGenerateActionButton(
                      isGenerating: state.isGenerating,
                      showCancel: state.isGenerating,
                      isPreparing: state.isPreparing,
                      cooldownRemainingSeconds: 0,
                      showCost: false,
                      requiresLogin: false,
                      onGenerate: () => notifier.update(
                        const ImageGenerationState(
                          status: GenerationStatus.generating,
                          currentImage: 1,
                          totalImages: 2,
                          progress: 0.5,
                          loadingStyle: GenerationLoadingStyle.focus,
                          isSubmitting: true,
                        ),
                      ),
                      onCancel: () => cancelled++,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Rect colorBounds(Color color) => tester.getRect(
      find.descendant(
        of: generate,
        matching: find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color == color,
        ),
      ),
    );
    final initial = tester.getRect(generate);
    final primary = theme.colorScheme.primary;
    final neutral = theme.colorScheme.surfaceContainerHighest;
    expect(colorBounds(primary), initial);
    expect(colorBounds(neutral).width, 0);
    final progressFill = find.byKey(
      const ValueKey('generation-mobile-progress-fill'),
    );
    double fillWidth() => tester.getSize(progressFill).width;
    await tester.tap(generate);
    await tester.pump();
    expect(find.text('生成'), findsNothing);
    expect(find.text('1/2 50%'), findsOneWidget);
    final loader = find.byType(GenerationLoadingIndicator);
    expect(
      tester.widget<GenerationLoadingIndicator>(loader).style,
      GenerationLoadingStyle.focus,
    );
    final loaderState = tester.state(loader);
    expect(colorBounds(primary), initial);
    expect(fillWidth(), 0);
    await tester.pump(const Duration(milliseconds: 80));
    final activeBounds = colorBounds(neutral);
    final squeezedBounds = colorBounds(primary);
    expect(find.text('生成'), findsNothing);
    expect(tester.getRect(generate), initial);
    expect(activeBounds.right, closeTo(initial.right, 0.01));
    expect(activeBounds.left, inExclusiveRange(initial.left, initial.right));
    expect(squeezedBounds.left, initial.left);
    expect(squeezedBounds.right, closeTo(activeBounds.left, 0.01));
    expect(fillWidth(), inExclusiveRange(0.0, 100.0));
    await tester.tap(generate);
    expect(cancelled, 1);
    final inFlightWidth = fillWidth();
    const nearlyDone = ImageGenerationState(
      status: GenerationStatus.generating,
      currentImage: 2,
      totalImages: 2,
      progress: 0.995,
      loadingStyle: GenerationLoadingStyle.focus,
      isSubmitting: true,
    );
    notifier.update(nearlyDone);
    await tester.pump();
    expect(fillWidth(), closeTo(inFlightWidth, 0.01));
    expect(find.text('2/2 99%'), findsOneWidget);
    expect(tester.state(loader), same(loaderState));
    await tester.pump(const Duration(milliseconds: 250));
    expect(fillWidth(), closeTo(199, 0.01));
    expect(colorBounds(neutral), initial);
    expect(colorBounds(primary).width, 0);
    expect(find.text('生成'), findsNothing);

    notifier.update(nearlyDone.copyWith(progress: 1));
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
    expect(find.textContaining('100%'), findsNothing);
    expect(loader, findsNothing);
    await tester.pump(const Duration(milliseconds: 40));
    final returning = colorBounds(primary);
    expect(returning.left, initial.left);
    expect(returning.width, inExclusiveRange(0, initial.width));
    await tester.tap(generate);
    expect(cancelled, 2);

    final completed = nearlyDone.copyWith(
      status: GenerationStatus.completed,
      progress: 1,
    );
    notifier.update(completed);
    await tester.pump();
    expect(colorBounds(primary), returning);
    expect(find.text('生成'), findsNothing);

    notifier.update(completed.copyWith(isSubmitting: false));
    await tester.pump();
    expect(find.text('生成'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('generation-active-progress')),
      findsNothing,
    );
    await tester.pump(const Duration(milliseconds: 40));
    expect(colorBounds(primary).width, greaterThan(returning.width));
    expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);
    await tester.pumpAndSettle();
    expect(colorBounds(primary), initial);
    expect(fillWidth(), closeTo(200, 0.01));
    expect(find.text('生成'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('生成按钮显示批次和进度，重试只在后台计数', (tester) async {
    Widget button(ImageGenerationState state) => ProviderScope(
      key: UniqueKey(),
      overrides: [
        imageGenerationNotifierProvider.overrideWith(
          () => _StateImageGenerationNotifier(state),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.getTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: MobileGenerateActionButton(
                isGenerating: true,
                showCancel: true,
                isPreparing: false,
                cooldownRemainingSeconds: 0,
                showCost: true,
                requiresLogin: false,
                onGenerate: () {},
                onCancel: () {},
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(
      button(
        const ImageGenerationState(
          status: GenerationStatus.generating,
          progress: 0.4,
          retryAttempt: 3,
          maxRetries: 5,
          currentImage: 1,
          totalImages: 4,
        ),
      ),
    );
    expect(find.text('1/4 40%'), findsOneWidget);
    expect(find.textContaining('重试'), findsNothing);

    await tester.pumpWidget(
      button(
        const ImageGenerationState(
          status: GenerationStatus.generating,
          progress: 0.4,
        ),
      ),
    );
    expect(find.text('1/1 40%'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('generation-mobile-retry-label')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('三种动效只驱动图标重绘，并支持减少动态效果', (tester) async {
    for (final style in GenerationLoadingStyle.values) {
      Widget indicator({
        required bool reduceMotion,
        bool tickersEnabled = true,
      }) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: TickerMode(
            enabled: tickersEnabled,
            child: Center(child: GenerationLoadingIndicator(style: style)),
          ),
        ),
      );
      await tester.pumpWidget(indicator(reduceMotion: false));
      final glyph = find.descendant(
        of: find.byType(GenerationLoadingIndicator),
        matching: find.byType(CustomPaint),
      );
      final paint = tester.widget<CustomPaint>(glyph);
      var frames = 0;
      void countFrame() => frames++;
      paint.painter!.addListener(countFrame);
      await tester.pump(const Duration(milliseconds: 80));
      expect(frames, greaterThan(0), reason: style.name);
      expect(tester.getSize(glyph), const Size.square(18));
      expect(tester.widget<CustomPaint>(glyph), same(paint));
      paint.painter!.removeListener(countFrame);

      await tester.pumpWidget(
        indicator(reduceMotion: false, tickersEnabled: false),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.transientCallbackCount, 0, reason: style.name);

      await tester.pumpWidget(indicator(reduceMotion: true));
      final staticPainter = tester.widget<CustomPaint>(glyph).painter!;
      frames = 0;
      staticPainter.addListener(countFrame);
      await tester.pump(const Duration(milliseconds: 100));
      expect(frames, 0, reason: style.name);
      expect(tester.binding.transientCallbackCount, 0);
      staticPainter.removeListener(countFrame);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('按钮先完成回填，再发布同一帧到达的成图', (tester) async {
    const active = ImageGenerationState(
      status: GenerationStatus.generating,
      progress: 0.8,
      currentImage: 1,
      totalImages: 2,
      isSubmitting: true,
    );
    final container = ProviderContainer(
      overrides: [
        imageGenerationNotifierProvider.overrideWith(
          () => _StateImageGenerationNotifier(active),
        ),
        isFreeGenerationProvider.overrideWith((ref) => true),
      ],
    );
    addTearDown(container.dispose);
    final theme = AppTheme.getTheme(Brightness.light);
    final duration = theme.appTheme.normalDuration;
    final presentation = mobileGenerationPresentationProvider(duration);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (context, ref, _) {
              final batch = ref.watch(
                imageGenerationNotifierProvider.select(
                  selectGenerationButtonViewData,
                ),
              );
              return Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    final image = ref
                        .watch(presentation)
                        .displayImages
                        .firstOrNull;
                    return Text(image?.id ?? 'pending');
                  },
                ),
                bottomNavigationBar: MobileGenerateBar(
                  data: MobileGenerationViewData(
                    batchStatus: batch,
                    cooldownRemainingSeconds: 0,
                    keyboardVisible: false,
                    isGenerating: batch.isGenerating,
                    isLauncherGenerating: batch.isGenerating,
                    requiresLogin: false,
                    showRandomTools: false,
                    isUpscaleMode: false,
                    randomModeEnabled: false,
                  ),
                  onGenerate: () {},
                  onCancel: () {},
                  onSkipCurrent: () {},
                  onAddToQueue: () {},
                  onOpenAgent: () {},
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    final skip = find.byKey(const ValueKey('generation-mobile-skip-current'));
    final accent = find.descendant(
      of: generate,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == theme.colorScheme.primary,
      ),
    );
    expect(skip, findsOneWidget);
    expect(tester.getSize(accent).width, 0);

    final result = GeneratedImage(
      id: 'final-result',
      bytes: Uint8List(0),
      width: 832,
      height: 1216,
    );
    final notifier =
        container.read(imageGenerationNotifierProvider.notifier)
            as _StateImageGenerationNotifier;
    notifier.update(
      active.copyWith(
        status: GenerationStatus.completed,
        progress: 1,
        currentImage: 0,
        totalImages: 0,
        isSubmitting: false,
        currentImages: [result],
        displayImages: [result],
        history: [result],
      ),
    );
    await tester.pump();
    expect(skip, findsNothing);
    expect(tester.getSize(accent).width, 0);
    expect(find.text('final-result'), findsNothing);
    const intermediate = Duration(milliseconds: 60);
    await tester.pump(intermediate);
    expect(
      tester.getSize(accent).width,
      inExclusiveRange(0, tester.getSize(generate).width),
    );
    expect(find.text('final-result'), findsNothing);

    await tester.pump(duration - intermediate);
    expect(tester.getSize(accent).width, tester.getSize(generate).width);
    expect(find.text('final-result'), findsNothing);
    await tester.pump();
    expect(find.text('final-result'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _StateImageGenerationNotifier extends ImageGenerationNotifier {
  _StateImageGenerationNotifier(this.initial);

  final ImageGenerationState initial;

  @override
  ImageGenerationState build() => initial;
  void update(ImageGenerationState value) => state = value;
}

Widget _subject({
  String model = ImageModels.animeDiffusionV5Full,
  double textScale = 1,
  bool thirdParty = false,
  int cost = 0,
}) => ProviderScope(
  overrides: [
    subscriptionNotifierProvider.overrideWith(_FakeSubscriptionNotifier.new),
    generationParamsNotifierProvider.overrideWith(
      () => _FakeGenerationParamsNotifier(model),
    ),
    estimatedCostProvider.overrideWith((ref) => cost),
    isFreeGenerationProvider.overrideWith((ref) => cost == 0),
    if (thirdParty)
      thirdPartyWalletEndpointProvider.overrideWithValue(
        const NaiApiEndpointConfig(
          mainBaseUrl: 'https://example.test/v1',
          imageBaseUrl: 'https://example.test/v1',
        ),
      ),
  ],
  child: MaterialApp(
    theme: AppTheme.getTheme(Brightness.light),
    locale: const Locale('zh'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, app) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: true,
        textScaler: TextScaler.linear(textScale),
      ),
      child: app!,
    ),
    home: Scaffold(
      body: const SizedBox.expand(),
      bottomNavigationBar: MobileGenerateBar(
        data: const MobileGenerationViewData(
          batchStatus: (
            isGenerating: false,
            isPreparing: false,
            currentImage: 0,
            totalImages: 0,
          ),
          cooldownRemainingSeconds: 0,
          keyboardVisible: false,
          isGenerating: false,
          isLauncherGenerating: false,
          requiresLogin: false,
          showRandomTools: false,
          isUpscaleMode: false,
          randomModeEnabled: false,
        ),
        onGenerate: () {},
        onCancel: () {},
        onSkipCurrent: () {},
        onAddToQueue: () {},
        onOpenAgent: () {},
      ),
    ),
  ),
);

class _FakeSubscriptionNotifier extends SubscriptionNotifier {
  @override
  SubscriptionState build() => const SubscriptionState.loaded(
    UserSubscription(
      tier: 3,
      active: true,
      trainingStepsLeft: TrainingStepsInfo(fixedTrainingStepsLeft: 9993),
      usage: OpusUsageInfo(
        percent: 86,
        isNegative: false,
        timeUntilNextPercent: 6780,
      ),
    ),
  );
}

class _FakeGenerationParamsNotifier extends GenerationParamsNotifier {
  _FakeGenerationParamsNotifier(this.model);

  final String model;

  @override
  ImageParams build() => ImageParams(model: model);
}
