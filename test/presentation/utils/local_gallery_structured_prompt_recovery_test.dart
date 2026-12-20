import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/core/constants/api_constants.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/utils/image_save_utils.dart';
import 'package:nai_launcher/data/models/gallery/local_image_record.dart';
import 'package:nai_launcher/data/models/gallery/nai_image_metadata.dart';
import 'package:nai_launcher/data/models/gallery/prompt_group_snapshot.dart';
import 'package:nai_launcher/data/models/metadata/metadata_import_options.dart';
import 'package:nai_launcher/data/services/image_metadata_service.dart';
import 'package:nai_launcher/data/services/metadata/cache_manager.dart';
import 'package:nai_launcher/data/services/metadata/hash_calculator.dart';
import 'package:nai_launcher/data/services/metadata/metadata_cache_entry_codec.dart';
import 'package:nai_launcher/data/services/metadata/unified_metadata_parser.dart';
import 'package:nai_launcher/data/services/prompt_group/prompt_group_record_store.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/presentation/providers/fixed_tags_provider.dart';
import 'package:nai_launcher/presentation/providers/generation/generation_models.dart';
import 'package:nai_launcher/presentation/providers/generation/generation_params_notifier.dart';
import 'package:nai_launcher/presentation/providers/prompt_group_state_provider.dart';
import 'package:nai_launcher/presentation/utils/fixed_tag_import_resolution.dart';
import 'package:nai_launcher/presentation/utils/local_gallery_metadata_resolver.dart';
import 'package:nai_launcher/presentation/utils/metadata_import_coordinator.dart';
import 'package:nai_launcher/presentation/widgets/metadata/metadata_import_dialog.dart';

import '../../helpers/fixed_tag_usage_fixture.dart';

Uint8List _blankPng() {
  final image = img.Image(width: 4, height: 4);
  img.fill(image, color: img.ColorRgb8(24, 48, 72));
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _pngWithComment(
  Map<String, dynamic> comment, {
  String software = 'NovelAI',
  String source = 'NovelAI Diffusion V4.5 4BDE2A90',
  String? description,
}) {
  return UnifiedMetadataParser.embedTextChunks(_blankPng(), {
    'Comment': jsonEncode(comment),
    'Software': software,
    'Source': source,
    if (description != null) 'Description': description,
  });
}

PromptGroupSnapshot _sampleGroups() => const PromptGroupSnapshot(
  groupedMode: true,
  positiveSections: [
    PromptGroupSectionSnapshot(id: 'pos-1', text: '1girl', enabled: true),
    PromptGroupSectionSnapshot(id: 'pos-2', text: 'sunset sky', enabled: true),
  ],
  negativeSections: [
    PromptGroupSectionSnapshot(
      id: 'neg-1',
      text: 'lowres, bad hands',
      enabled: true,
    ),
  ],
  sentPositivePrompt: 'masterpiece, 1girl, sunset sky',
  sentNegativePrompt: 'lowres, bad hands',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'gallery_structured_prompt_recovery_',
    );
    Hive.init(tempDir.path);
    await ImageMetadataService().initialize();
  });

  tearDown(() async {
    await ImageMetadataService().clearCache();
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('structured V4/V5 prompt decoding & cache recovery', () {
    test(
      'falls back to v4_prompt and v4_negative_prompt base_caption when top-level prompt/uc are empty',
      () {
        final bytes = _pngWithComment({
          'prompt': '',
          'uc': '',
          'seed': 987654321,
          'steps': 28,
          'scale': 5.0,
          'width': 832,
          'height': 1216,
          'tag_hint_qt': 1,
          'v4_prompt': {
            'caption': {
              'base_caption':
                  '1girl, sunset, very aesthetic, masterpiece, no text',
              'char_captions': [
                {
                  'char_caption': 'blue eyes',
                  'centers': [
                    {'x': 0.5, 'y': 0.5},
                  ],
                },
              ],
            },
            'use_coords': false,
            'use_order': true,
          },
          'v4_negative_prompt': {
            'caption': {
              'base_caption': 'lowres, bad hands',
              'char_captions': [
                {
                  'char_caption': 'red eyes',
                  'centers': [
                    {'x': 0.5, 'y': 0.5},
                  ],
                },
              ],
            },
            'legacy_uc': false,
          },
        });

        final parsed = UnifiedMetadataParser.parseFromPng(bytes);

        expect(parsed.success, isTrue);
        expect(parsed.sourceFormat, 'NovelAI');
        final metadata = parsed.metadata!;
        expect(
          metadata.prompt,
          '1girl, sunset, very aesthetic, masterpiece, no text',
        );
        expect(metadata.negativePrompt, 'lowres, bad hands');
        expect(metadata.seed, 987654321);
        expect(metadata.qualityToggle, isTrue);
        expect(metadata.qualityTags, ['very aesthetic', 'masterpiece', 'no text']);
        expect(metadata.mainPrompt, '1girl, sunset');
        expect(metadata.characterPrompts, ['blue eyes']);
        expect(metadata.characterNegativePrompts, ['red eyes']);
      },
    );

    test(
      'NovelAiParser recognizes Comment containing only v4_prompt/v4_negative_prompt without top-level prompt',
      () {
        final bytes = _pngWithComment({
          'seed': 42,
          'steps': 24,
          'v4_prompt': {
            'caption': {
              'base_caption': '1girl, moonlit garden',
              'char_captions': const [],
            },
            'use_coords': false,
            'use_order': true,
          },
          'v4_negative_prompt': {
            'caption': {
              'base_caption': 'blurry, watermark',
              'char_captions': const [],
            },
            'legacy_uc': false,
          },
        });

        final parsed = UnifiedMetadataParser.parseFromPng(bytes);

        expect(parsed.success, isTrue);
        expect(parsed.sourceFormat, 'NovelAI');
        expect(parsed.metadata!.prompt, '1girl, moonlit garden');
        expect(parsed.metadata!.negativePrompt, 'blurry, watermark');
        expect(parsed.metadata!.seed, 42);
      },
    );

    test(
      'upgradeFromRawJsonIfNeeded recovers empty prompts and re-projects fixed tags',
      () {
        final rawJson = jsonEncode({
          'prompt': '',
          'uc': '',
          'seed': 777,
          'v4_prompt': {
            'caption': {
              'base_caption': 'masterpiece, 1girl, sunset',
              'char_captions': const [],
            },
          },
          'v4_negative_prompt': {
            'caption': {
              'base_caption': 'lowres, bad anatomy',
              'char_captions': const [],
            },
          },
        });
        final stale = NaiImageMetadata(
          prompt: '',
          negativePrompt: '',
          seed: 777,
          rawJson: rawJson,
          fixedTagUsageData: fixedTagUsageSnapshotOf('masterpiece').toJson(),
        );

        final upgraded = stale.upgradeFromRawJsonIfNeeded();

        expect(upgraded.prompt, 'masterpiece, 1girl, sunset');
        expect(upgraded.negativePrompt, 'lowres, bad anatomy');
        expect(upgraded.fixedPrefixTags, ['masterpiece']);
        expect(upgraded.mainPrompt, '1girl, sunset');
      },
    );

    test(
      're-parses original PNG when a legacy cache entry has empty prompts and no rawJson',
      () async {
        final bytes = _pngWithComment({
          'prompt': '',
          'uc': '',
          'seed': 5150,
          'v4_prompt': {
            'caption': {
              'base_caption': 'masterpiece, 1girl, sunset sky',
              'char_captions': const [],
            },
          },
          'v4_negative_prompt': {
            'caption': {
              'base_caption': 'lowres, bad hands',
              'char_captions': const [],
            },
          },
        });
        final file = File('${tempDir.path}/cached_structured.png');
        await file.writeAsBytes(bytes);
        final hash = FileHashCalculator().calculateFromBytes(bytes);

        // 模拟旧版写入的异常 L2 缓存（无 rawJson，提示词为空但有 seed）
        await MetadataCacheManager().box!.put(
          hash,
          MetadataCacheEntryCodec.encode(
            jsonEncode(const NaiImageMetadata(seed: 5150).toJson()),
            writtenAtMillis: 1000,
          ),
        );
        await PromptGroupRecordStore().record(
          contentHash: hash,
          snapshot: _sampleGroups(),
        );

        final metadata = await ImageMetadataService().getMetadataImmediate(
          file.path,
        );

        expect(metadata, isNotNull);
        expect(metadata!.prompt, 'masterpiece, 1girl, sunset sky');
        expect(metadata.negativePrompt, 'lowres, bad hands');
        expect(metadata.promptGroupSnapshot?.positiveSections, hasLength(2));
      },
    );

    test('cache migration from v8 clears stale empty-prompt snapshots', () async {
      final hash = 'e' * 64;
      final box = MetadataCacheManager().box!;
      await box.put('_cacheVersion', '8');
      await box.put(
        hash,
        MetadataCacheEntryCodec.encode(
          jsonEncode(const NaiImageMetadata(seed: 1).toJson()),
          writtenAtMillis: 1000,
        ),
      );
      await Hive.close();

      Hive.init(tempDir.path);
      await MetadataCacheManager().initialize();

      expect(MetadataCacheManager().getFromPersistent(hash), isNull);
      expect(MetadataCacheManager().box!.get('_cacheVersion'), '9');
    });
  });

  group('favorite save supplementation & history fallback', () {
    test(
      'preserves untouched bytes when structured base_caption already contains expected prompts',
      () async {
        final bytes = _pngWithComment({
          'prompt': '',
          'uc': '',
          'seed': 1024,
          'v4_prompt': {
            'caption': {
              'base_caption': 'masterpiece, 1girl, sunset sky',
              'char_captions': const [],
            },
          },
          'v4_negative_prompt': {
            'caption': {
              'base_caption': 'lowres, bad hands',
              'char_captions': const [],
            },
          },
        });
        final historyMetadata = NaiImageMetadata(
          prompt: 'masterpiece, 1girl, sunset sky',
          negativePrompt: 'lowres, bad hands',
          seed: 1024,
          promptGroupData: _sampleGroups().toJson(),
        );
        final galleryRoot = await tempDir.createTemp('gallery-structured-');

        final saved = await ImageSaveUtils.saveResultImage(
          rootPath: galleryRoot.path,
          imageBytes: bytes,
          preserveOriginalBytes: false,
          source: 'file-link',
          expectedMetadata: historyMetadata,
          fixedTagUsageSnapshot: fixedTagUsageSnapshotOf('masterpiece'),
          promptGroupSnapshot: historyMetadata.promptGroupSnapshot,
          seed: 1024,
          rebuild: () async =>
              fail('structured PNG with complete prompts must not be rewritten'),
        );

        expect(saved.bytes, orderedEquals(bytes));
        expect(
          PromptGroupRecordStore()
              .lookup(saved.contentHash)
              ?.positiveSections
              .map((s) => s.text),
          ['1girl', 'sunset sky'],
        );
      },
    );

    test(
      'supplements missing prompts from current.metadata while preserving original params and survives restart',
      () async {
        // 模拟服务端返回的 PNG 顶层 prompt/uc 为空且无 base_caption，但保留了 seed/steps/signed_hash 等原参数
        final missingPromptPng = _pngWithComment({
          'prompt': '',
          'uc': '',
          'seed': 20261220,
          'steps': 28,
          'scale': 5.5,
          'sampler': 'k_euler_ancestral',
          'width': 832,
          'height': 1216,
          'signed_hash': 'keep-me-intact',
          'v4_prompt': {
            'caption': {'base_caption': '', 'char_captions': const []},
            'use_coords': false,
            'use_order': true,
          },
          'v4_negative_prompt': {
            'caption': {'base_caption': '', 'char_captions': const []},
            'legacy_uc': false,
          },
        });
        expect(
          ImageSaveUtils.hasEmbeddedNovelAiMetadata(missingPromptPng),
          isFalse,
        );

        final historyMetadata = NaiImageMetadata(
          prompt: 'masterpiece, 1girl, sunset sky',
          negativePrompt: 'lowres, bad hands',
          seed: 20261220,
          steps: 28,
          scale: 5.5,
          model: ImageModels.animeDiffusionV45Full,
          software: 'NovelAI',
          source: 'NovelAI Diffusion V4.5 4BDE2A90',
          fixedTagUsageData: fixedTagUsageSnapshotOf('masterpiece').toJson(),
          promptGroupData: _sampleGroups().toJson(),
        );
        final galleryRoot = await tempDir.createTemp('gallery-supplement-');

        final saved = await ImageSaveUtils.saveResultImage(
          rootPath: galleryRoot.path,
          imageBytes: missingPromptPng,
          preserveOriginalBytes: false,
          source: 'file-link',
          expectedMetadata: historyMetadata,
          fixedTagUsageSnapshot: fixedTagUsageSnapshotOf('masterpiece'),
          promptGroupSnapshot: historyMetadata.promptGroupSnapshot,
          seed: 20261220,
          rebuild: () => ImageSaveUtils.supplementImageBytesWithMetadata(
            imageBytes: missingPromptPng,
            metadata: historyMetadata,
          ),
        );

        // 验证原参数完整保留、补齐了提示词且未写入私有字段
        final savedTextData = UnifiedMetadataParser.extractPngTextData(
          saved.bytes,
        );
        final savedComment =
            jsonDecode(savedTextData['Comment']!) as Map<String, dynamic>;
        expect(savedComment['seed'], 20261220);
        expect(savedComment['steps'], 28);
        expect(savedComment['scale'], 5.5);
        expect(savedComment['signed_hash'], 'keep-me-intact');
        expect(savedComment['prompt'], 'masterpiece, 1girl, sunset sky');
        expect(savedComment['uc'], 'lowres, bad hands');
        expect(
          savedComment['v4_prompt']['caption']['base_caption'],
          'masterpiece, 1girl, sunset sky',
        );
        expect(
          savedComment['v4_negative_prompt']['caption']['base_caption'],
          'lowres, bad hands',
        );
        expect(savedComment, isNot(contains('aaalice_fixed_tags')));
        expect(savedComment, isNot(contains('aaalice_prompt_groups')));

        // 模拟重启 App：清空内存缓存、关闭并重新打开 Hive，再走图库链路解析
        await Hive.close();
        Hive.init(tempDir.path);
        await ImageMetadataService().initialize();
        await ImageMetadataService().clearCache();
        // 重新初始化后确保旁路库仍保持持久化记录
        expect(
          Hive.isBoxOpen(StorageKeys.promptGroupRecordsBox),
          isTrue,
        );

        final file = File(saved.path);
        final stat = await file.stat();
        final record = LocalImageRecord(
          path: file.path,
          size: stat.size,
          modifiedAt: stat.modified,
        );

        final resolvedFromGallery = await resolveLocalGalleryMetadata(record);

        expect(resolvedFromGallery, isNotNull);
        expect(resolvedFromGallery!.prompt, historyMetadata.prompt);
        expect(
          resolvedFromGallery.negativePrompt,
          historyMetadata.negativePrompt,
        );
        expect(resolvedFromGallery.seed, 20261220);
        expect(resolvedFromGallery.fixedPrefixTags, ['masterpiece']);
        // 验证图库复用（重启后）与历史复用实际导入的正负提示词与分区完全一致
        Future<
          ({
            String prompt,
            String negative,
            PromptGroupRestoreRequest? restoreRequest,
          })
        >
        applyImport(NaiImageMetadata source) async {
          if (!Hive.isBoxOpen(StorageKeys.settingsBox)) {
            await Hive.openBox<dynamic>(StorageKeys.settingsBox);
          }
          if (!Hive.isBoxOpen(StorageKeys.historyBox)) {
            await Hive.openBox<dynamic>(StorageKeys.historyBox);
          }
          await Hive.box<dynamic>(StorageKeys.settingsBox).clear();
          final container = ProviderContainer();
          try {
            final l10n = lookupAppLocalizations(const Locale('zh'));
            final resolution = resolveFixedTagImport(
              metadata: source,
              entries: container.read(fixedTagsNotifierProvider).entries,
            );
            await MetadataImportCoordinator.apply(
              read: container.read,
              metadata: resolution.metadata,
              options: MetadataImportOptions.all(),
              l10n: l10n,
              fixedTagResolution: resolution,
            );
            final params = container.read(generationParamsNotifierProvider);
            final restoreRequest = container.read(
              promptGroupRestoreRequestProvider,
            );
            return (
              prompt: params.prompt,
              negative: params.negativePrompt,
              restoreRequest: restoreRequest,
            );
          } finally {
            container.dispose();
          }
        }

        final historyImported = await applyImport(historyMetadata);
        final galleryImported = await applyImport(resolvedFromGallery);
        expect(galleryImported.prompt, historyImported.prompt);
        expect(galleryImported.negative, historyImported.negative);
        expect(galleryImported.restoreRequest, isNotNull);
        expect(historyImported.restoreRequest, isNotNull);
        expect(
          galleryImported.restoreRequest!.snapshot.toJson(),
          equals(historyImported.restoreRequest!.snapshot.toJson()),
        );
        expect(
          galleryImported.restoreRequest!.expectedPositive,
          equals(historyImported.restoreRequest!.expectedPositive),
        );
        expect(
          galleryImported.restoreRequest!.expectedNegative,
          equals(historyImported.restoreRequest!.expectedNegative),
        );
      },
    );

    test(
      'rescues an existing favorite missing prompts using path-linked history metadata',
      () async {
        final brokenFile = File('${tempDir.path}/existing_favorite.png');
        await brokenFile.writeAsBytes(
          _pngWithComment({
            'prompt': '',
            'uc': '',
            'seed': 334455,
            'steps': 28,
          }),
        );
        final stat = await brokenFile.stat();
        final record = LocalImageRecord(
          path: brokenFile.path,
          size: stat.size,
          modifiedAt: stat.modified,
        );
        final historyMetadata = NaiImageMetadata(
          prompt: 'masterpiece, 1girl, sunset sky',
          negativePrompt: 'lowres, bad hands',
          seed: 334455,
          promptGroupData: _sampleGroups().toJson(),
        );
        final generationState = ImageGenerationState(
          history: [
            GeneratedImage(
              id: 'hist-1',
              bytes: await brokenFile.readAsBytes(),
              width: 4,
              height: 4,
              metadata: historyMetadata,
              fixedTagUsageSnapshot: fixedTagUsageSnapshotOf('masterpiece'),
              filePath: brokenFile.path,
            ),
          ],
        );

        final linkedHistory = findHistoryMetadataForGalleryPath(
          generationState,
          record.path,
        );
        final resolved = await resolveLocalGalleryMetadata(
          record,
          historyMetadata: linkedHistory,
        );

        expect(resolved, isNotNull);
        expect(resolved!.seed, 334455);
        expect(resolved.steps, 28);
        expect(resolved.prompt, 'masterpiece, 1girl, sunset sky');
        expect(resolved.negativePrompt, 'lowres, bad hands');
        expect(resolved.fixedPrefixTags, ['masterpiece']);
        expect(resolved.promptGroupSnapshot?.positiveSections, hasLength(2));
      },
    );

    testWidgets(
      'dialog enables prompt checkboxes for recovered metadata and still shows no-data when truly empty',
      (tester) async {
        Future<void> pumpDialog(NaiImageMetadata metadata) async {
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                locale: const Locale('zh'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: MetadataImportDialog(
                    metadata: metadata,
                    initialOptions: MetadataImportOptions.all(),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        // 1. 恢复后的结构化元数据：正负提示词可勾选，不显示「（无数据）」
        final recoveredPng = _pngWithComment({
          'prompt': '',
          'uc': '',
          'seed': 888,
          'v4_prompt': {
            'caption': {
              'base_caption': '1girl, blue sky',
              'char_captions': const [],
            },
          },
          'v4_negative_prompt': {
            'caption': {
              'base_caption': 'lowres',
              'char_captions': const [],
            },
          },
        });
        final recovered = UnifiedMetadataParser.parseFromPng(
          recoveredPng,
        ).metadata!;
        await pumpDialog(recovered);

        final l10n = lookupAppLocalizations(const Locale('zh'));
        expect(find.text(l10n.metadataImport_noData), findsNothing);
        final mainTile = tester.widget<CheckboxListTile>(
          find.widgetWithText(CheckboxListTile, l10n.metadataImport_mainPrompt),
        );
        final negativeTile = tester.widget<CheckboxListTile>(
          find.widgetWithText(
            CheckboxListTile,
            l10n.metadataImport_negativePrompt,
          ),
        );
        expect(mainTile.value, isTrue);
        expect(mainTile.onChanged, isNotNull);
        expect(negativeTile.value, isTrue);
        expect(negativeTile.onChanged, isNotNull);

        // 2. 原图、快照与历史均无提示词：继续显示「（无数据）」且禁用勾选
        const trulyPromptless = NaiImageMetadata(seed: 888, steps: 28);
        await pumpDialog(trulyPromptless);

        expect(find.text(l10n.metadataImport_noData), findsNWidgets(2));
        final disabledMain = tester.widget<CheckboxListTile>(
          find.widgetWithText(CheckboxListTile, l10n.metadataImport_mainPrompt),
        );
        final disabledNegative = tester.widget<CheckboxListTile>(
          find.widgetWithText(
            CheckboxListTile,
            l10n.metadataImport_negativePrompt,
          ),
        );
        expect(disabledMain.value, isFalse);
        expect(disabledMain.onChanged, isNull);
        expect(disabledNegative.value, isFalse);
        expect(disabledNegative.onChanged, isNull);
      },
    );
  });
}
