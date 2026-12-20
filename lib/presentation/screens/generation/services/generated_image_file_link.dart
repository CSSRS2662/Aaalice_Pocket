import 'dart:io';

import '../../../../core/utils/image_save_utils.dart';
import '../../../../data/repositories/gallery_folder_repository.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../providers/local_gallery_provider.dart';
import '../../../utils/prompt_preset_import_utils.dart' show ProviderReader;

/// 收藏生成结果时把它存进图库：图库只放收藏，这是生成结果写进图库的唯一入口。
///
/// 保存后把路径记回这条生成结果，重复收藏、取消收藏都复用同一个文件。
class GeneratedImageFileLink {
  const GeneratedImageFileLink._();

  /// 返回这张图在图库里的文件路径。
  static Future<String> ensureSaved(
    ProviderReader read,
    GeneratedImage image,
    AppLocalizations l10n,
  ) {
    // 保存期间卡片可能被卸载，句柄必须在第一个 await 之前取好。
    final generation = read(imageGenerationNotifierProvider.notifier);
    final gallery = read(localGalleryNotifierProvider.notifier);
    // 同一张图的收藏写入排队进行，连点只写一份。
    return generation.queueImageSave(
      image.id,
      () => _linkOrSave(generation, gallery, image, l10n),
    );
  }

  static Future<String> _linkOrSave(
    ImageGenerationNotifier generation,
    LocalGalleryNotifier gallery,
    GeneratedImage image,
    AppLocalizations l10n,
  ) async {
    // 卡片持有的是构建时的快照，收藏可能已在之后写入路径。
    final current = generation.findImageById(image.id) ?? image;
    final existingPath = current.filePath;
    if (existingPath != null &&
        existingPath.isNotEmpty &&
        await File(existingPath).exists()) {
      return existingPath;
    }

    final rootPath = await GalleryFolderRepository.instance.getRootPath();
    if (rootPath == null || rootPath.isEmpty) {
      throw StateError(l10n.localGallery_saveDirectoryNotSet);
    }

    // 这份文件是这张图在图库里唯一的副本，与自动保存一样记下固定词与分区记录；
    // 若原图完整解析后缺少历史中已有的提示词，则用 current.metadata 补齐并保留原有参数。
    final saved = await ImageSaveUtils.saveResultImage(
      rootPath: rootPath,
      imageBytes: current.bytes,
      preserveOriginalBytes: current.preserveOriginalBytesOnSave,
      source: 'file-link',
      expectedMetadata: current.metadata,
      fixedTagUsageSnapshot: current.fixedTagUsageSnapshot,
      promptGroupSnapshot: current.metadata?.promptGroupSnapshot,
      rebuild: () async {
        final metadata = current.metadata;
        if (metadata == null || !metadata.hasData) return current.bytes;
        return ImageSaveUtils.supplementImageBytesWithMetadata(
          imageBytes: current.bytes,
          metadata: metadata,
        );
      },
      seed: await ImageSaveUtils.resolveSeed(
        metadata: current.metadata,
        bytes: current.bytes,
      ),
    );
    final filePath = saved.path;
    generation.updateImageFilePath(current.id, filePath);
    await gallery.addNewlySavedImages([filePath]);
    return filePath;
  }
}
