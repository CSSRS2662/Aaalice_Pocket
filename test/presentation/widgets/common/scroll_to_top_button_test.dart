import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/presentation/adaptive/interaction_policy.dart';
import 'package:nai_launcher/presentation/themes/app_theme.dart';
import 'package:nai_launcher/presentation/widgets/common/quiet_scrollbar.dart';
import 'package:nai_launcher/presentation/widgets/common/scroll_to_top_button.dart';
import 'package:nai_launcher/presentation/widgets/gallery/library_masonry_grid.dart';

void main() {
  testWidgets('滚动超过阈值后显示右下角圆形回顶按钮，点击平滑回到顶部并隐藏', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.getTheme(Brightness.dark),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InteractionPolicyScope(
          initialPolicy: InteractionPolicy.touchFirst,
          child: Scaffold(
            body: ScrollToTopOverlay(
              controller: controller,
              child: ListView.builder(
                controller: controller,
                itemCount: 80,
                itemBuilder: (_, index) => SizedBox(
                  height: 60,
                  child: Text('Item $index'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('scroll-to-top-button'));
    expect(button, findsNothing);

    controller.jumpTo(800);
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);

    final rect = tester.getRect(button);
    expect(rect.width, greaterThanOrEqualTo(48));
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(rect.right, closeTo(360 - 16, 1));
    expect(rect.bottom, closeTo(640 - 16, 1));

    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(controller.offset, closeTo(0, 0.5));
    expect(button, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果与 320px 宽 3x 字号下正常立即回顶且无溢出', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.getTheme(Brightness.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: const TextScaler.linear(3.0),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: ScrollToTopOverlay(
            controller: controller,
            child: ListView.builder(
              controller: controller,
              itemCount: 80,
              itemBuilder: (_, index) => SizedBox(
                height: 60,
                child: Text('Item $index'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final button = find.byKey(const ValueKey('scroll-to-top-button'));
    controller.jumpTo(600);
    await tester.pump();
    expect(button, findsOneWidget);

    await tester.tap(button);
    await tester.pump();
    expect(controller.offset, 0);
    expect(button, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ScrollToTopOverlay 默认挂载 QuietScrollbar 且主题样式符合胶囊规范', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    final darkTheme = AppTheme.getTheme(Brightness.dark);
    final scrollbarTheme = darkTheme.scrollbarTheme;
    expect(scrollbarTheme.interactive, isTrue);
    expect(scrollbarTheme.radius, const Radius.circular(999));
    expect(scrollbarTheme.crossAxisMargin, 3);
    expect(scrollbarTheme.minThumbLength, 44);
    expect(scrollbarTheme.thickness?.resolve(const {}), 4.0);
    expect(scrollbarTheme.thickness?.resolve(const {WidgetState.dragged}), 7.5);
    expect(
      scrollbarTheme.thumbColor?.resolve(const {WidgetState.dragged}),
      darkTheme.colorScheme.primary.withValues(alpha: 0.88),
    );
    expect(
      scrollbarTheme.trackBorderColor?.resolve(const {}),
      Colors.transparent,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: darkTheme,
        home: Scaffold(
          body: ScrollToTopOverlay(
            controller: controller,
            child: ListView.builder(
              controller: controller,
              itemCount: 60,
              itemBuilder: (_, index) => SizedBox(
                height: 64,
                child: Text('Row $index'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(QuietScrollbar), findsOneWidget);
    final scrollbar = tester.widget<Scrollbar>(find.byType(Scrollbar));
    expect(scrollbar.controller, same(controller));
    expect(scrollbar.interactive, isTrue);
    expect(scrollbar.thumbVisibility, isFalse);

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    expect(controller.offset, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('LibraryMasonryGrid 默认提供独立 QuietScrollbar，禁用时不重复挂载', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.getTheme(Brightness.light),
        home: Scaffold(
          body: LibraryMasonryGrid(
            preferredColumns: 2,
            itemCount: 30,
            aspectRatioOf: (_) => 1.0,
            itemBuilder: (_, index, _) => SizedBox(child: Text('Card $index')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuietScrollbar), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.getTheme(Brightness.light),
        home: Scaffold(
          body: LibraryMasonryGrid(
            preferredColumns: 2,
            itemCount: 30,
            showScrollbar: false,
            aspectRatioOf: (_) => 1.0,
            itemBuilder: (_, index, _) => SizedBox(child: Text('Card $index')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuietScrollbar), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
