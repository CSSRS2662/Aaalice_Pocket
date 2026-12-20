import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/shortcuts/shortcut_config.dart';
import 'package:nai_launcher/data/models/gallery/nai_image_metadata.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/presentation/adaptive/interaction_policy.dart';
import 'package:nai_launcher/presentation/providers/shortcuts_provider.dart';
import 'package:nai_launcher/presentation/widgets/common/horizontal_resize_handle.dart';
import 'package:nai_launcher/presentation/widgets/common/image_detail/components/detail_metadata_panel.dart';
import 'package:nai_launcher/presentation/widgets/common/image_detail/components/detail_thumbnail_bar.dart';
import 'package:nai_launcher/presentation/widgets/common/image_detail/components/detail_top_bar.dart';
import 'package:nai_launcher/presentation/widgets/common/image_detail/image_detail_data.dart';
import 'package:nai_launcher/presentation/widgets/common/image_detail/image_detail_viewer.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'single image adapts from compact to wide metadata presentation',
    (tester) async {
      final image = _TestImageData('single', _validPngBytes);

      for (final width in [360.0, 700.0, 900.0, 1200.0, 1600.0]) {
        await tester.binding.setSurfaceSize(Size(width, 700));
        await _pumpViewer(tester, images: [image]);
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('1 / 1'), findsOneWidget, reason: 'width=$width');
        expect(find.byType(DetailThumbnailBar), findsNothing);
        expect(
          find.byType(DetailMetadataPanel),
          width >= 1100 ? findsOneWidget : findsNothing,
          reason: 'width=$width',
        );
        expect(tester.takeException(), isNull, reason: 'width=$width');
      }

      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets(
    'wide metadata panel can be resized without squeezing the image',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await _pumpViewer(
        tester,
        images: [
          GeneratedImageDetailData(
            imageBytes: _validPngBytes,
            metadata: const NaiImageMetadata(
              source: 'NovelAI Diffusion V4.5 Full',
              prompt: '1girl, detailed background',
              seed: 123456789,
              steps: 28,
              width: 1024,
              height: 1024,
            ),
          ),
        ],
      );
      await tester.pump(const Duration(milliseconds: 200));

      final panel = find.byType(DetailMetadataPanel);
      final handle = find.byKey(
        const ValueKey('image-detail-metadata-resize-handle'),
      );
      final initialPanelWidth = tester.getSize(panel).width;

      expect(handle, findsOneWidget);
      expect(tester.getSize(handle).width, ResizeHandle.defaultWidth);
      expect(initialPanelWidth, 420);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(handle));
      await mouse.down(tester.getCenter(handle));
      await mouse.moveBy(const Offset(-80, 0));
      await mouse.up();
      await tester.pump();

      expect(tester.getSize(panel).width, closeTo(500, 0.01));
      expect(tester.getTopLeft(panel).dx, greaterThanOrEqualTo(480 + 8));

      await mouse.down(tester.getCenter(handle));
      await mouse.moveBy(const Offset(240, 0));
      await mouse.up();
      await tester.pump();

      expect(tester.getSize(panel).width, 320);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('three-times text scale keeps metadata action reachable', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pumpViewer(
      tester,
      images: [_TestImageData('scaled', _validPngBytes)],
      textScaler: const TextScaler.linear(3),
    );
    await tester.pump();

    expect(find.byIcon(Icons.info_outline), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact metadata action opens the adaptive panel', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pumpViewer(
      tester,
      images: [_TestImageData('panel', _validPngBytes)],
      textScaler: const TextScaler.linear(3),
    );
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(DetailMetadataPanel), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('multiple images page with arrows, thumbnails, and keyboard', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(840, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final images = [
      _TestImageData('first', _validPngBytes),
      _TestImageData('second', _validPngBytes),
      _TestImageData('third', _validPngBytes),
    ];

    // Touch swipes between pages; the arrows only cover the image.
    await _pumpViewer(
      tester,
      images: images,
      interactionPolicy: InteractionPolicy.touchFirst,
    );
    await tester.pump();
    expect(find.byIcon(Icons.chevron_right), findsNothing);

    await _pumpViewer(tester, images: images, interactionPolicy: _mousePolicy);
    await tester.pump();

    expect(find.byType(DetailThumbnailBar), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('double tap zoom hands horizontal drags to the image', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpViewer(
      tester,
      images: [
        _TestImageData('first', _validPngBytes),
        _TestImageData('second', _validPngBytes),
      ],
      interactionPolicy: InteractionPolicy.touchFirst,
      showMetadataPanel: false,
    );
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.byType(PageView));
    final transform = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;

    Future<void> doubleTap() async {
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
    }

    await doubleTap();
    expect(transform.value.getMaxScaleOnAxis(), 2.5);
    final startX = transform.value.getTranslation().x;
    await tester.timedDragFrom(
      center,
      const Offset(-250, 0),
      const Duration(milliseconds: 450),
    );
    await tester.pumpAndSettle();
    expect(transform.value.getTranslation().x, lessThan(startX));
    expect(find.text('1 / 2'), findsOneWidget);

    final pannedX = transform.value.getTranslation().x;
    await tester.timedDragFrom(
      center,
      const Offset(180, 0),
      const Duration(milliseconds: 450),
    );
    await tester.pumpAndSettle();
    expect(transform.value.getTranslation().x, greaterThan(pannedX));
    expect(find.text('1 / 2'), findsOneWidget);

    await doubleTap();
    expect(transform.value.getMaxScaleOnAxis(), 1);
    await tester.flingFrom(center, const Offset(-260, 0), 850);
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('failed image replaces loading state with explicit error', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pumpViewer(
      tester,
      images: [
        _TestImageData('broken', Uint8List.fromList([1, 2, 3])),
      ],
      showMetadataPanel: false,
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.broken_image), findsOneWidget);
    expect(find.text('Failed to load image'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('top-bar operations dispatch for the current page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(840, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final saved = <String>[];
    final images = [
      _TestImageData('one', _validPngBytes),
      _TestImageData('two', _validPngBytes),
    ];

    await _pumpViewer(
      tester,
      images: images,
      interactionPolicy: _mousePolicy,
      callbacks: ImageDetailCallbacks(
        onSave: (image) async {
          saved.add(image.identifier);
        },
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.save_alt));
    await tester.pump();

    expect(saved, ['two']);
  });

  testWidgets('close action returns to the previous route', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final image = _TestImageData('route', _validPngBytes);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          shortcutConfigNotifierProvider.overrideWith(
            _FakeShortcutConfigNotifier.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => ImageDetailViewer.showSingle(
                  context,
                  image: image,
                  showMetadataPanel: false,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(ImageDetailViewer), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ImageDetailViewer), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('a finger tap toggles the bars; a mouse click leaves them', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpViewer(
      tester,
      images: [
        _TestImageData('one', _validPngBytes),
        _TestImageData('two', _validPngBytes),
      ],
      showMetadataPanel: false,
    );
    await tester.pumpAndSettle();
    Offset barOffset() => tester
        .widget<AnimatedSlide>(
          find.ancestor(
            of: find.byType(DetailTopBar),
            matching: find.byType(AnimatedSlide),
          ),
        )
        .offset;
    final center = tester.getCenter(find.byType(ImageDetailViewer));

    await tester.tapAt(center);
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(barOffset(), const Offset(0, -1));

    await tester.tapAt(center);
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(barOffset(), Offset.zero);

    await tester.tapAt(center, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(barOffset(), Offset.zero, reason: 'mouse keeps the bars');
  });

  testWidgets('swiping down past the threshold closes; a short swipe returns', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final image = _TestImageData('swipe', _validPngBytes);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          shortcutConfigNotifierProvider.overrideWith(
            _FakeShortcutConfigNotifier.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => ImageDetailViewer.showSingle(
                  context,
                  image: image,
                  showMetadataPanel: false,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.byType(ImageDetailViewer));

    await tester.timedDragFrom(
      center,
      const Offset(0, 70),
      const Duration(milliseconds: 700),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ImageDetailViewer), findsOneWidget);
    final page = find.byType(PageView);
    expect(tester.getTopLeft(page).dy, 0, reason: 'sprang back');

    await tester.timedDragFrom(
      center,
      const Offset(0, 260),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ImageDetailViewer), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });
}

Future<void> _pumpViewer(
  WidgetTester tester, {
  required List<ImageDetailData> images,
  ImageDetailCallbacks? callbacks,
  bool showMetadataPanel = true,
  TextScaler textScaler = TextScaler.noScaling,
  InteractionPolicy? interactionPolicy,
}) {
  return tester.pumpWidget(
    ProviderScope(
      key: ValueKey(interactionPolicy),
      overrides: [
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: child!,
        ),
        home: InteractionPolicyScope(
          initialPolicy: interactionPolicy,
          child: ImageDetailViewer(
            images: images,
            callbacks: callbacks,
            showMetadataPanel: showMetadataPanel,
          ),
        ),
      ),
    ),
  );
}

const _mousePolicy = InteractionPolicy(
  modality: InteractionModality.pointer,
  touchAvailable: false,
  precisePointerAvailable: true,
);

final Uint8List _validPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _FakeShortcutConfigNotifier extends ShortcutConfigNotifier {
  @override
  Future<ShortcutConfig> build() async => ShortcutConfig.createDefault();
}

class _TestImageData implements ImageDetailData {
  _TestImageData(this.identifier, this.bytes);

  final Uint8List bytes;

  @override
  final String identifier;

  @override
  FileInfo? get fileInfo => null;

  @override
  ImageProvider<Object> getImageProvider() => MemoryImage(bytes);

  @override
  Future<Uint8List> getImageBytes() async => bytes;

  @override
  bool get isFavorite => false;

  @override
  NaiImageMetadata? get metadata => null;

  @override
  bool get preserveOriginalBytesOnSave => true;

  @override
  bool get showCopyButton => false;

  @override
  bool get showFavoriteButton => false;

  @override
  bool get showSaveButton => true;
}
