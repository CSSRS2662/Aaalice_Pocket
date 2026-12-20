import '../../core/utils/app_logger.dart';
import '../../data/models/gallery/fixed_tag_usage_projection.dart';
import '../../data/models/gallery/local_image_record.dart';
import '../../data/models/gallery/nai_image_metadata.dart';
import '../../data/services/gallery/gallery_path_utils.dart';
import '../../data/services/image_metadata_service.dart';
import '../providers/generation/generation_models.dart';

typedef LocalGalleryMetadataLoader =
    Future<NaiImageMetadata?> Function(String path);

Future<NaiImageMetadata?> resolveLocalGalleryMetadata(
  LocalImageRecord record, {
  LocalGalleryMetadataLoader? loadFromFile,
  NaiImageMetadata? historyMetadata,
}) async {
  NaiImageMetadata? resolved;
  try {
    final parsed = await (loadFromFile ?? _loadMetadataFromFile)(record.path);
    if (parsed?.hasData == true) {
      resolved = parsed!.upgradeFromRawJsonIfNeeded();
    }
  } catch (error) {
    AppLogger.w(
      'Failed to refresh local gallery metadata for ${record.path}: $error',
      'LocalGalleryMetadata',
    );
  }

  final indexed = record.metadata?.upgradeFromRawJsonIfNeeded();
  if (resolved == null && indexed?.hasData == true) {
    resolved = indexed;
  }

  return mergeLocalGalleryMetadataWithFallback(
    resolved,
    fallback: historyMetadata?.upgradeFromRawJsonIfNeeded(),
  );
}

/// 按规范化路径在生成历史中查找同一收藏文件关联的元数据，用于补救缺失提示词的已有收藏。
NaiImageMetadata? findHistoryMetadataForGalleryPath(
  ImageGenerationState state,
  String filePath,
) {
  final targetKey = galleryFilePathKey(filePath);
  if (targetKey.isEmpty) return null;

  for (final image in <GeneratedImage>[
    ...state.currentImages,
    ...state.history,
    ...state.displayImages,
  ]) {
    final linkedPath = image.filePath;
    if (linkedPath == null || linkedPath.isEmpty) continue;
    if (galleryFilePathKey(linkedPath) != targetKey) continue;
    final metadata = image.metadata?.upgradeFromRawJsonIfNeeded();
    if (metadata == null || !metadata.hasData) continue;
    final snapshot = image.fixedTagUsageSnapshot;
    if (snapshot != null && metadata.fixedTagUsageData == null) {
      return metadata.withFixedTagUsageData(snapshot.toJson());
    }
    return metadata;
  }
  return null;
}

/// 以原图/索引元数据为主，仅在提示词或快照字段缺失时用关联历史记录补齐。
NaiImageMetadata? mergeLocalGalleryMetadataWithFallback(
  NaiImageMetadata? primary, {
  NaiImageMetadata? fallback,
}) {
  final hasPrimary = primary != null && primary.hasData;
  final hasFallback = fallback != null && fallback.hasData;
  if (!hasPrimary) return hasFallback ? fallback : null;
  if (!hasFallback) return primary;

  final adoptPrompt =
      primary.prompt.trim().isEmpty && fallback.prompt.trim().isNotEmpty;
  final adoptNegative =
      primary.negativePrompt.trim().isEmpty &&
      fallback.negativePrompt.trim().isNotEmpty;
  final adoptCharacters =
      primary.characterPrompts.every((item) => item.trim().isEmpty) &&
      fallback.characterPrompts.any((item) => item.trim().isNotEmpty);
  final adoptCharacterNegatives =
      primary.characterNegativePrompts.every((item) => item.trim().isEmpty) &&
      fallback.characterNegativePrompts.any((item) => item.trim().isNotEmpty);
  final adoptCharacterInfos =
      primary.characterInfos.isEmpty && fallback.characterInfos.isNotEmpty;
  final adoptFixedTags =
      primary.fixedTagUsageData == null &&
      !primary.hasRecordedFixedTagFields &&
      primary.fixedPrefixTags.isEmpty &&
      primary.fixedSuffixTags.isEmpty &&
      primary.fixedNegativePrefixTags.isEmpty &&
      primary.fixedNegativeSuffixTags.isEmpty;

  final merged = primary.copyWith(
    prompt: adoptPrompt ? fallback.prompt : primary.prompt,
    negativePrompt: adoptNegative
        ? fallback.negativePrompt
        : primary.negativePrompt,
    originalPrompt:
        (primary.originalPrompt == null ||
                primary.originalPrompt!.trim().isEmpty) &&
            fallback.originalPrompt != null &&
            fallback.originalPrompt!.trim().isNotEmpty
        ? fallback.originalPrompt
        : primary.originalPrompt,
    seed: primary.seed ?? fallback.seed,
    sampler: primary.sampler ?? fallback.sampler,
    steps: primary.steps ?? fallback.steps,
    scale: primary.scale ?? fallback.scale,
    width: primary.width ?? fallback.width,
    height: primary.height ?? fallback.height,
    model: primary.model ?? fallback.model,
    smea: primary.smea ?? fallback.smea,
    smeaDyn: primary.smeaDyn ?? fallback.smeaDyn,
    noiseSchedule: primary.noiseSchedule ?? fallback.noiseSchedule,
    cfgRescale: primary.cfgRescale ?? fallback.cfgRescale,
    ucPreset: primary.ucPreset ?? fallback.ucPreset,
    qualityToggle: primary.qualityToggle ?? fallback.qualityToggle,
    qualityTier: primary.qualityTier ?? fallback.qualityTier,
    varietyPlus: primary.varietyPlus ?? fallback.varietyPlus,
    transparentBackground:
        primary.transparentBackground ?? fallback.transparentBackground,
    software: primary.software ?? fallback.software,
    source: primary.source ?? fallback.source,
    version: primary.version ?? fallback.version,
    rawJson: primary.rawJson ?? fallback.rawJson,
    characterPrompts: adoptCharacters
        ? fallback.characterPrompts
        : primary.characterPrompts,
    characterNegativePrompts: adoptCharacterNegatives
        ? fallback.characterNegativePrompts
        : primary.characterNegativePrompts,
    characterInfos: adoptCharacterInfos
        ? fallback.characterInfos
        : primary.characterInfos,
    characterUseCoords:
        primary.characterUseCoords ?? fallback.characterUseCoords,
    qualityTags: primary.qualityTags.isEmpty
        ? fallback.qualityTags
        : primary.qualityTags,
    fixedPrefixTags: adoptFixedTags
        ? fallback.fixedPrefixTags
        : primary.fixedPrefixTags,
    fixedSuffixTags: adoptFixedTags
        ? fallback.fixedSuffixTags
        : primary.fixedSuffixTags,
    fixedNegativePrefixTags: adoptFixedTags
        ? fallback.fixedNegativePrefixTags
        : primary.fixedNegativePrefixTags,
    fixedNegativeSuffixTags: adoptFixedTags
        ? fallback.fixedNegativeSuffixTags
        : primary.fixedNegativeSuffixTags,
    fixedTagUsageData: primary.fixedTagUsageData ?? fallback.fixedTagUsageData,
    hasRecordedFixedTagFields:
        primary.hasRecordedFixedTagFields || fallback.hasRecordedFixedTagFields,
    promptGroupData: primary.promptGroupData ?? fallback.promptGroupData,
    vibeReferences: primary.vibeReferences.isEmpty
        ? fallback.vibeReferences
        : primary.vibeReferences,
    preciseReferenceImages: primary.preciseReferenceImages.isEmpty
        ? fallback.preciseReferenceImages
        : primary.preciseReferenceImages,
    preciseReferenceTypes: primary.preciseReferenceTypes.isEmpty
        ? fallback.preciseReferenceTypes
        : primary.preciseReferenceTypes,
    preciseReferenceStrengths: primary.preciseReferenceStrengths.isEmpty
        ? fallback.preciseReferenceStrengths
        : primary.preciseReferenceStrengths,
    preciseReferenceFidelities: primary.preciseReferenceFidelities.isEmpty
        ? fallback.preciseReferenceFidelities
        : primary.preciseReferenceFidelities,
  );
  return projectFixedTagUsageSnapshot(merged);
}

Future<NaiImageMetadata?> _loadMetadataFromFile(String path) {
  return ImageMetadataService().getMetadataImmediate(path);
}
