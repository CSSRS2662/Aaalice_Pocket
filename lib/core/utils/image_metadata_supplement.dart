import 'dart:convert';
import 'dart:typed_data';

import '../../data/models/gallery/nai_image_metadata.dart';
import '../../data/models/gallery/nai_image_metadata_raw_decoder.dart';
import '../../data/services/metadata/unified_metadata_parser.dart';

/// 校验 PNG 内嵌 NovelAI 元数据提示词完整性，并在缺失时用已知元数据补齐。
class ImageMetadataSupplement {
  const ImageMetadataSupplement._();

  static const List<String> _launcherPrivateKeys = [
    'aaalice_fixed_tags',
    'aaalice_prompt_groups',
    'fixed_prefix',
    'fixed_suffix',
    'fixed_negative_prefix',
    'fixed_negative_suffix',
  ];

  static bool hasEmbeddedPromptContent(Map<String, dynamic> commentJson) {
    if (NaiImageMetadataRawDecoder.extractPromptText(
      commentJson,
    ).trim().isNotEmpty) {
      return true;
    }
    if (NaiImageMetadataRawDecoder.extractNegativePromptText(
      commentJson,
    ).trim().isNotEmpty) {
      return true;
    }
    return hasNonEmptyStructuredCharCaptions(commentJson, 'v4_prompt') ||
        hasNonEmptyStructuredCharCaptions(commentJson, 'v4_negative_prompt');
  }

  static bool hasAnyPromptContent(NaiImageMetadata metadata) =>
      metadata.prompt.trim().isNotEmpty ||
      metadata.negativePrompt.trim().isNotEmpty ||
      metadata.characterPrompts.any((item) => item.trim().isNotEmpty) ||
      metadata.characterNegativePrompts.any((item) => item.trim().isNotEmpty);

  static bool isMissingExpectedPrompts({
    required NaiImageMetadata parsed,
    required NaiImageMetadata expected,
  }) {
    final missingPositive =
        expected.prompt.trim().isNotEmpty && parsed.prompt.trim().isEmpty;
    final missingNegative =
        expected.negativePrompt.trim().isNotEmpty &&
        parsed.negativePrompt.trim().isEmpty;
    final missingCharacters =
        expected.characterPrompts.any((item) => item.trim().isNotEmpty) &&
        parsed.characterPrompts.every((item) => item.trim().isEmpty);
    final missingCharacterNegatives =
        expected.characterNegativePrompts.any(
          (item) => item.trim().isNotEmpty,
        ) &&
        parsed.characterNegativePrompts.every((item) => item.trim().isEmpty);
    return missingPositive ||
        missingNegative ||
        missingCharacters ||
        missingCharacterNegatives;
  }

  static ({
    Map<String, dynamic> commentJson,
    String description,
    String software,
    String source,
  })
  buildSupplementedPayload({
    required Uint8List imageBytes,
    required NaiImageMetadata metadata,
    required String Function(String model) modelSourceName,
  }) {
    final textData = UnifiedMetadataParser.isPngHeader(imageBytes)
        ? UnifiedMetadataParser.extractPngTextData(imageBytes)
        : const <String, String>{};
    final existingComment = _extractExistingCommentMap(imageBytes, textData);
    final fallbackComment = _buildFallbackCommentMapFromMetadata(metadata);
    final mergedComment = <String, dynamic>{
      ...fallbackComment,
      if (existingComment != null) ...existingComment,
    };

    final fallbackPrompt = _recordedPromptOf(metadata);
    if (NaiImageMetadataRawDecoder.extractPromptText(
          mergedComment,
        ).trim().isEmpty &&
        fallbackPrompt.trim().isNotEmpty) {
      mergedComment['prompt'] = fallbackPrompt;
      _fillStructuredBaseCaption(
        mergedComment,
        sectionKey: 'v4_prompt',
        baseCaption: fallbackPrompt,
      );
    }

    if (NaiImageMetadataRawDecoder.extractNegativePromptText(
          mergedComment,
        ).trim().isEmpty &&
        metadata.negativePrompt.trim().isNotEmpty) {
      mergedComment['uc'] = metadata.negativePrompt;
      _fillStructuredBaseCaption(
        mergedComment,
        sectionKey: 'v4_negative_prompt',
        baseCaption: metadata.negativePrompt,
      );
    }

    _supplementCharacterCaptions(mergedComment, metadata);
    for (final key in _launcherPrivateKeys) {
      mergedComment.remove(key);
    }

    final existingDescription = textData['Description'];
    final description =
        (existingDescription != null && existingDescription.trim().isNotEmpty)
        ? existingDescription
        : NaiImageMetadataRawDecoder.extractPromptText(mergedComment);
    final existingSoftware = textData['Software'];
    final software =
        (existingSoftware != null && existingSoftware.trim().isNotEmpty)
        ? existingSoftware
        : (metadata.software != null && metadata.software!.trim().isNotEmpty)
        ? metadata.software!
        : 'NovelAI';
    final existingSource = textData['Source'];
    final source =
        (existingSource != null && existingSource.trim().isNotEmpty)
        ? existingSource
        : (metadata.source != null && metadata.source!.trim().isNotEmpty)
        ? metadata.source!
        : (metadata.effectiveModel != null
              ? modelSourceName(metadata.effectiveModel!)
              : 'NovelAI');

    return (
      commentJson: mergedComment,
      description: description,
      software: software,
      source: source,
    );
  }

  static bool hasNonEmptyStructuredCharCaptions(
    Map<String, dynamic> commentJson,
    String sectionKey,
  ) {
    final section = commentJson[sectionKey];
    if (section is! Map) return false;
    final caption = section['caption'];
    if (caption is! Map) return false;
    final chars = caption['char_captions'];
    if (chars is! List) return false;
    for (final item in chars) {
      if (item is Map) {
        final text = item['char_caption'];
        if (text is String && text.trim().isNotEmpty) return true;
      }
    }
    return false;
  }

  static Map<String, dynamic> unwrapCommentIfWrapped(
    Map<String, dynamic> map,
  ) {
    final nested = map['Comment'];
    if (map.containsKey('prompt') ||
        NaiImageMetadataRawDecoder.hasStructuredPromptSection(map)) {
      return map;
    }
    if (nested is Map<String, dynamic>) {
      return nested;
    }
    if (nested is String && nested.isNotEmpty) {
      return _tryDecodeJsonMap(nested) ?? map;
    }
    return map;
  }

  static Map<String, dynamic>? _extractExistingCommentMap(
    Uint8List imageBytes,
    Map<String, String> textData,
  ) {
    final rawComment = textData['Comment'];
    if (rawComment != null && rawComment.isNotEmpty) {
      final decoded = _tryDecodeJsonMap(rawComment);
      if (decoded != null) {
        return Map<String, dynamic>.from(unwrapCommentIfWrapped(decoded));
      }
    }

    final parsed = UnifiedMetadataParser.parseFromPng(imageBytes);
    final rawData = parsed.rawData;
    if (parsed.success && rawData != null && rawData.isNotEmpty) {
      final decoded = _tryDecodeJsonMap(rawData);
      if (decoded != null) {
        return Map<String, dynamic>.from(unwrapCommentIfWrapped(decoded));
      }
    }
    return null;
  }

  static Map<String, dynamic> _buildFallbackCommentMapFromMetadata(
    NaiImageMetadata metadata,
  ) {
    final fromRaw = metadata.rawJson != null && metadata.rawJson!.isNotEmpty
        ? _tryDecodeJsonMap(metadata.rawJson!)
        : null;
    final comment = fromRaw != null
        ? Map<String, dynamic>.from(unwrapCommentIfWrapped(fromRaw))
        : <String, dynamic>{};

    final recordedPrompt = _recordedPromptOf(metadata);
    comment.putIfAbsent('prompt', () => recordedPrompt);
    comment.putIfAbsent('uc', () => metadata.negativePrompt);
    if (metadata.seed != null) comment.putIfAbsent('seed', () => metadata.seed);
    if (metadata.steps != null) {
      comment.putIfAbsent('steps', () => metadata.steps);
    }
    if (metadata.width != null) {
      comment.putIfAbsent('width', () => metadata.width);
    }
    if (metadata.height != null) {
      comment.putIfAbsent('height', () => metadata.height);
    }
    if (metadata.scale != null) {
      comment.putIfAbsent('scale', () => metadata.scale);
    }
    if (metadata.sampler != null) {
      comment.putIfAbsent('sampler', () => metadata.sampler);
    }
    if (metadata.noiseSchedule != null) {
      comment.putIfAbsent('noise_schedule', () => metadata.noiseSchedule);
    }
    if (metadata.cfgRescale != null) {
      comment.putIfAbsent('cfg_rescale', () => metadata.cfgRescale);
    }
    if (metadata.smea != null) comment.putIfAbsent('sm', () => metadata.smea);
    if (metadata.smeaDyn != null) {
      comment.putIfAbsent('sm_dyn', () => metadata.smeaDyn);
    }
    if (metadata.effectiveModel != null) {
      comment.putIfAbsent('model', () => metadata.effectiveModel);
    }
    if (metadata.qualityToggle != null) {
      comment.putIfAbsent('quality_toggle', () => metadata.qualityToggle);
    }
    if (metadata.ucPreset != null) {
      comment.putIfAbsent('uc_preset', () => metadata.ucPreset);
    }
    if (metadata.varietyPlus != null) {
      comment.putIfAbsent('variety_plus', () => metadata.varietyPlus);
    }
    if (metadata.transparentBackground == true) {
      comment.putIfAbsent('tag_hint_transparent_background', () => true);
    }
    if (metadata.isImg2Img) {
      if (metadata.strength != null) {
        comment.putIfAbsent('strength', () => metadata.strength);
      }
      if (metadata.noise != null) {
        comment.putIfAbsent('noise', () => metadata.noise);
      }
    }
    if (metadata.version != null) {
      comment.putIfAbsent('version', () => metadata.version);
    }
    return comment;
  }

  static String _recordedPromptOf(NaiImageMetadata metadata) {
    final original = metadata.originalPrompt;
    if (original != null && original.trim().isNotEmpty) return original;
    return metadata.prompt;
  }

  static void _fillStructuredBaseCaption(
    Map<String, dynamic> commentJson, {
    required String sectionKey,
    required String baseCaption,
  }) {
    final section = commentJson[sectionKey];
    if (section is! Map) return;
    final updatedSection = Map<String, dynamic>.from(section);
    final caption = updatedSection['caption'];
    final updatedCaption = caption is Map
        ? Map<String, dynamic>.from(caption)
        : <String, dynamic>{};
    final current = updatedCaption['base_caption'];
    if (current is! String || current.trim().isEmpty) {
      updatedCaption['base_caption'] = baseCaption;
    }
    updatedSection['caption'] = updatedCaption;
    commentJson[sectionKey] = updatedSection;
  }

  static void _supplementCharacterCaptions(
    Map<String, dynamic> commentJson,
    NaiImageMetadata metadata,
  ) {
    final hasPositiveChars = metadata.characterPrompts.any(
      (item) => item.trim().isNotEmpty,
    );
    if (hasPositiveChars &&
        !hasNonEmptyStructuredCharCaptions(commentJson, 'v4_prompt')) {
      final charCaptions = _buildCharCaptionsFromMetadata(
        metadata,
        negative: false,
      );
      final existingSection = commentJson['v4_prompt'];
      final section = existingSection is Map
          ? Map<String, dynamic>.from(existingSection)
          : <String, dynamic>{
              'use_coords': metadata.characterUseCoords ?? false,
              'use_order': true,
              'legacy_uc': false,
            };
      final existingCaption = section['caption'];
      final caption = existingCaption is Map
          ? Map<String, dynamic>.from(existingCaption)
          : <String, dynamic>{
              'base_caption': NaiImageMetadataRawDecoder.extractPromptText(
                commentJson,
              ),
            };
      caption['char_captions'] = charCaptions;
      section['caption'] = caption;
      commentJson['v4_prompt'] = section;
    }

    final hasNegativeChars = metadata.characterNegativePrompts.any(
      (item) => item.trim().isNotEmpty,
    );
    if (hasNegativeChars &&
        !hasNonEmptyStructuredCharCaptions(commentJson, 'v4_negative_prompt')) {
      final negCharCaptions = _buildCharCaptionsFromMetadata(
        metadata,
        negative: true,
      );
      final existingSection = commentJson['v4_negative_prompt'];
      final section = existingSection is Map
          ? Map<String, dynamic>.from(existingSection)
          : <String, dynamic>{
              'use_coords': false,
              'use_order': false,
              'legacy_uc': false,
            };
      final existingCaption = section['caption'];
      final caption = existingCaption is Map
          ? Map<String, dynamic>.from(existingCaption)
          : <String, dynamic>{
              'base_caption':
                  NaiImageMetadataRawDecoder.extractNegativePromptText(
                    commentJson,
                  ),
            };
      caption['char_captions'] = negCharCaptions;
      section['caption'] = caption;
      commentJson['v4_negative_prompt'] = section;
    }
  }

  static List<Map<String, dynamic>> _buildCharCaptionsFromMetadata(
    NaiImageMetadata metadata, {
    required bool negative,
  }) {
    if (metadata.characterInfos.isNotEmpty) {
      return [
        for (final info in metadata.characterInfos)
          {
            'char_caption': negative ? (info.negativePrompt ?? '') : info.prompt,
            'centers': [
              {'x': info.centerX ?? 0.5, 'y': info.centerY ?? 0.5},
            ],
          },
      ];
    }
    final prompts = negative
        ? metadata.characterNegativePrompts
        : metadata.characterPrompts;
    return [
      for (final text in prompts)
        {
          'char_caption': text,
          'centers': [
            {'x': 0.5, 'y': 0.5},
          ],
        },
    ];
  }

  static Map<String, dynamic>? _tryDecodeJsonMap(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {
      // noop
    }
    return null;
  }
}
