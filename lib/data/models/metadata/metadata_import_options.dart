import 'package:freezed_annotation/freezed_annotation.dart';

import '../gallery/nai_image_metadata.dart';

part 'metadata_import_options.freezed.dart';

enum UnknownFixedTagPolicy { disableCurrent, keepCurrent }

/// 元数据导入选项模型
///
/// 用于选择性地套用图片元数据中的参数
@freezed
class MetadataImportOptions with _$MetadataImportOptions {
  const factory MetadataImportOptions({
    // ========== 提示词相关 ==========
    @Default(true) bool importPrompt,
    @Default(true) bool importNegativePrompt,

    // 固定词
    @Default(true) bool importFixedTags,
    @Default(true) bool importFixedPrefix,
    @Default(true) bool importFixedSuffix,
    @Default(true) bool importFixedNegativePrefix,
    @Default(true) bool importFixedNegativeSuffix,
    @Default(UnknownFixedTagPolicy.disableCurrent)
    UnknownFixedTagPolicy unknownFixedTagPolicy,

    // 质量词
    @Default(true) bool importQualityTags,
    @Default([]) List<String> selectedQualityTags,

    // 角色提示词
    @Default(true) bool importCharacterPrompts,
    @Default([]) List<int> selectedCharacterIndices,

    // Vibe 数据
    @Default(true) bool importVibeReferences,
    @Default([]) List<int> selectedVibeIndices,

    // Precise Reference 数据
    @Default(true) bool importPreciseReferences,
    @Default([]) List<int> selectedPreciseReferenceIndices,

    // ========== 生成参数 ==========
    @Default(false) bool importSeed,
    @Default(false) bool importSteps,
    @Default(false) bool importScale,
    @Default(false) bool importSize,
    @Default(false) bool importSampler,
    @Default(false) bool importModel,
    @Default(false) bool importSmea,
    @Default(false) bool importSmeaDyn,
    @Default(false) bool importVarietyPlus,
    @Default(false) bool importNoiseSchedule,
    @Default(false) bool importCfgRescale,
    @Default(false) bool importQualityToggle,
    @Default(false) bool importUcPreset,
    @Default(false) bool importTransparentBackground,
  }) = _MetadataImportOptions;

  const MetadataImportOptions._();

  /// 快速预设：全部选中
  factory MetadataImportOptions.all() => const MetadataImportOptions(
    importSeed: true,
    importSteps: true,
    importScale: true,
    importSize: true,
    importSampler: true,
    importModel: true,
    importSmea: true,
    importSmeaDyn: true,
    importVarietyPlus: true,
    importNoiseSchedule: true,
    importCfgRescale: true,
    importQualityToggle: true,
    importUcPreset: true,
    importTransparentBackground: true,
  );

  /// 快速预设：仅提示词相关
  factory MetadataImportOptions.promptsOnly() => const MetadataImportOptions(
    importPrompt: true,
    importNegativePrompt: true,
    importFixedTags: true,
    importFixedPrefix: true,
    importFixedSuffix: true,
    importQualityTags: true,
    importCharacterPrompts: true,
    importVibeReferences: false,
    importPreciseReferences: false,
    importSeed: false,
    importSteps: false,
    importScale: false,
    importSize: false,
    importSampler: false,
    importModel: false,
    importSmea: false,
    importSmeaDyn: false,
    importVarietyPlus: false,
    importNoiseSchedule: false,
    importCfgRescale: false,
    importQualityToggle: false,
    importUcPreset: false,
    importTransparentBackground: false,
  );

  /// 快速预设：仅生成参数（不包含提示词）
  factory MetadataImportOptions.generationOnly() => const MetadataImportOptions(
    importPrompt: false,
    importNegativePrompt: false,
    importFixedTags: false,
    importFixedPrefix: false,
    importFixedSuffix: false,
    importFixedNegativePrefix: false,
    importFixedNegativeSuffix: false,
    importQualityTags: false,
    importCharacterPrompts: false,
    importVibeReferences: true,
    importPreciseReferences: true,
    importSeed: true,
    importSteps: true,
    importScale: true,
    importSize: true,
    importSampler: true,
    importModel: true,
    importSmea: true,
    importSmeaDyn: true,
    importVarietyPlus: true,
    importNoiseSchedule: true,
    importCfgRescale: true,
    importQualityToggle: true,
    importUcPreset: true,
    importTransparentBackground: true,
  );

  /// 全不选
  factory MetadataImportOptions.none() => const MetadataImportOptions(
    importPrompt: false,
    importNegativePrompt: false,
    importFixedTags: false,
    importFixedPrefix: false,
    importFixedSuffix: false,
    importFixedNegativePrefix: false,
    importFixedNegativeSuffix: false,
    importQualityTags: false,
    importCharacterPrompts: false,
    importVibeReferences: false,
    importPreciseReferences: false,
    importSeed: false,
    importSteps: false,
    importScale: false,
    importSize: false,
    importSampler: false,
    importModel: false,
    importSmea: false,
    importSmeaDyn: false,
    importVarietyPlus: false,
    importNoiseSchedule: false,
    importCfgRescale: false,
    importQualityToggle: false,
    importUcPreset: false,
    importTransparentBackground: false,
  );

  /// 获取已选中的可用参数数量。
  ///
  /// 与 [selectedCount] 不同，这里只统计当前图片元数据里实际存在的数据，
  /// 避免“仅提示词”把空的固定词/质量词开关也计入数量。
  int selectedCountFor(NaiImageMetadata metadata) {
    var count = 0;

    if (importPrompt && metadata.prompt.isNotEmpty) count++;
    if (importNegativePrompt && metadata.negativePrompt.isNotEmpty) count++;

    final hasSelectedFixedPrefix =
        importFixedPrefix && metadata.fixedPrefixTags.isNotEmpty;
    final hasSelectedFixedSuffix =
        importFixedSuffix && metadata.fixedSuffixTags.isNotEmpty;
    final hasSelectedNegativeFixedPrefix =
        importFixedNegativePrefix &&
        metadata.fixedNegativePrefixTags.isNotEmpty;
    final hasSelectedNegativeFixedSuffix =
        importFixedNegativeSuffix &&
        metadata.fixedNegativeSuffixTags.isNotEmpty;
    if (importFixedTags &&
        (hasSelectedFixedPrefix ||
            hasSelectedFixedSuffix ||
            hasSelectedNegativeFixedPrefix ||
            hasSelectedNegativeFixedSuffix ||
            (metadata.hasExplicitFixedTagMetadata &&
                (importFixedPrefix ||
                    importFixedSuffix ||
                    importFixedNegativePrefix ||
                    importFixedNegativeSuffix)))) {
      count++;
    }

    if (importQualityTags &&
        selectedQualityTags.any(metadata.qualityTags.contains)) {
      count++;
    }

    if (importCharacterPrompts &&
        (selectedCharacterIndices.any(
              (index) => index >= 0 && index < metadata.characterInfos.length,
            ) ||
            (metadata.characterInfos.isEmpty &&
                metadata.characterPrompts.isNotEmpty))) {
      count++;
    }

    if (importVibeReferences &&
        selectedVibeIndices.any(
          (index) => index >= 0 && index < metadata.vibeReferences.length,
        )) {
      count++;
    }

    if (importPreciseReferences &&
        selectedPreciseReferenceIndices.any(
          (index) => index >= 0 && index < metadata.preciseReferences.length,
        )) {
      count++;
    }

    for (final option in MetadataGenerationOption.values) {
      if (option.availableFor(metadata) && option.isSelected(this)) count++;
    }

    return count;
  }

  /// 获取已选中的参数数量（按逻辑分组计数）
  int get selectedCount {
    var count = 0;
    if (importPrompt) count++;
    if (importNegativePrompt) count++;
    if (importFixedTags &&
        (importFixedPrefix ||
            importFixedSuffix ||
            importFixedNegativePrefix ||
            importFixedNegativeSuffix)) {
      count++;
    }
    if (importQualityTags && selectedQualityTags.isNotEmpty) count++;
    if (importCharacterPrompts && selectedCharacterIndices.isNotEmpty) count++;
    if (importVibeReferences && selectedVibeIndices.isNotEmpty) count++;
    if (importPreciseReferences && selectedPreciseReferenceIndices.isNotEmpty) {
      count++;
    }
    for (final option in MetadataGenerationOption.values) {
      if (option.isSelected(this)) count++;
    }
    return count;
  }

  /// 是否全部选中
  bool get isAllSelected => selectedCount == 20;

  /// 是否全部未选中
  bool get isNoneSelected => selectedCount == 0;

  /// 是否导入任何提示词相关
  bool get isImportingAnyPrompt =>
      importPrompt ||
      importNegativePrompt ||
      (importFixedTags &&
          (importFixedPrefix ||
              importFixedSuffix ||
              importFixedNegativePrefix ||
              importFixedNegativeSuffix)) ||
      (importQualityTags && selectedQualityTags.isNotEmpty) ||
      (importCharacterPrompts && selectedCharacterIndices.isNotEmpty);

  bool isNoneSelectedFor(NaiImageMetadata metadata) =>
      selectedCountFor(metadata) == 0;
}

enum MetadataGenerationOption {
  seed,
  steps,
  scale,
  size,
  sampler,
  model,
  smea,
  smeaDyn,
  varietyPlus,
  noiseSchedule,
  cfgRescale,
  qualityToggle,
  ucPreset,
  transparentBackground;

  bool availableFor(NaiImageMetadata metadata) => switch (this) {
    seed => metadata.seed != null,
    steps => metadata.steps != null,
    scale => metadata.scale != null,
    size => metadata.width != null && metadata.height != null,
    sampler => metadata.sampler != null,
    model => metadata.effectiveModel != null,
    smea => metadata.smea == true || metadata.smeaDyn == true,
    smeaDyn => metadata.smeaDyn == true,
    varietyPlus => metadata.varietyPlus != null,
    noiseSchedule => metadata.noiseSchedule != null,
    cfgRescale => metadata.cfgRescale != null && metadata.cfgRescale! > 0,
    qualityToggle => metadata.qualityToggle != null,
    ucPreset => metadata.ucPreset != null,
    transparentBackground => metadata.transparentBackground != null,
  };

  bool isSelected(MetadataImportOptions options) => switch (this) {
    seed => options.importSeed,
    steps => options.importSteps,
    scale => options.importScale,
    size => options.importSize,
    sampler => options.importSampler,
    model => options.importModel,
    smea => options.importSmea,
    smeaDyn => options.importSmeaDyn,
    varietyPlus => options.importVarietyPlus,
    noiseSchedule => options.importNoiseSchedule,
    cfgRescale => options.importCfgRescale,
    qualityToggle => options.importQualityToggle,
    ucPreset => options.importUcPreset,
    transparentBackground => options.importTransparentBackground,
  };

  MetadataImportOptions select(MetadataImportOptions options, bool selected) =>
      switch (this) {
        seed => options.copyWith(importSeed: selected),
        steps => options.copyWith(importSteps: selected),
        scale => options.copyWith(importScale: selected),
        size => options.copyWith(importSize: selected),
        sampler => options.copyWith(importSampler: selected),
        model => options.copyWith(importModel: selected),
        smea => options.copyWith(importSmea: selected),
        smeaDyn => options.copyWith(importSmeaDyn: selected),
        varietyPlus => options.copyWith(importVarietyPlus: selected),
        noiseSchedule => options.copyWith(importNoiseSchedule: selected),
        cfgRescale => options.copyWith(importCfgRescale: selected),
        qualityToggle => options.copyWith(importQualityToggle: selected),
        ucPreset => options.copyWith(importUcPreset: selected),
        transparentBackground => options.copyWith(
          importTransparentBackground: selected,
        ),
      };
}
