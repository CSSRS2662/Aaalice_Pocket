import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/autocomplete/e5_completion_source.dart';
import 'package:nai_launcher/core/autocomplete/e5_tokenizer.dart';

void main() {
  // Android copies pack files through a native whitelist; a file the manifest
  // lists but Kotlin rejects silently disables semantic search on phones only.
  test('Android 资源复制白名单与语义包清单一致', () {
    final manifest =
        jsonDecode(
              File('assets/semantic_search/manifest.json').readAsStringSync(),
            )
            as Map;
    final channel = Directory('android/app/src/main/kotlin')
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((file) => file.path.endsWith('AndroidAssetCopyChannel.kt'))
        .readAsStringSync();
    final whitelist = RegExp(
      r'ALLOWED_ASSETS\s*=\s*setOf\(([^)]*)\)',
    ).firstMatch(channel)!.group(1)!;
    final allowed = RegExp(r'"assets/semantic_search/([^"]+)"')
        .allMatches(whitelist)
        .map((match) => match.group(1)!)
        .toSet();

    expect(allowed, (manifest['files'] as Map).keys.toSet());
  });

  test('更新语义包后只清理哈希命名的旧版本目录', () async {
    final root = await Directory.systemTemp.createTemp('e5-pack-versions-');
    addTearDown(() => root.delete(recursive: true));
    final keep = 'a' * 64;
    final stale = 'b' * 64;
    await Directory('${root.path}/$keep').create();
    await File('${root.path}/$stale/vectors.f32').create(recursive: true);
    await Directory('${root.path}/notes').create();
    await File('${root.path}/${'c' * 64}').writeAsString('not a directory');

    await E5CompletionSource.removeStaleVersions(root, keep: keep);

    expect(Directory('${root.path}/$keep').existsSync(), isTrue);
    expect(Directory('${root.path}/$stale').existsSync(), isFalse);
    expect(Directory('${root.path}/notes').existsSync(), isTrue);
    expect(File('${root.path}/${'c' * 64}').existsSync(), isTrue);
  });

  test('裁剪后的语义包文件大小与 manifest 一致且中英分词无 unk', () {
    final manifest =
        jsonDecode(
              File('assets/semantic_search/manifest.json').readAsStringSync(),
            )
            as Map;
    final files = manifest['files'] as Map;
    for (final entry in files.entries) {
      final file = File('assets/semantic_search/${entry.key}');
      expect(file.existsSync(), isTrue, reason: '缺少语义包文件: ${entry.key}');
      expect(
        file.lengthSync(),
        (entry.value as Map)['bytes'],
        reason: '语义包文件大小与 manifest 不一致: ${entry.key}',
      );
    }

    final tokenizer = E5Tokenizer(
      File('assets/semantic_search/tokenizer.json').readAsStringSync(),
    );
    for (final sample in const [
      '不穿袜子',
      '衣服不要塞进裙子',
      'JK制服 白色过膝袜 夕阳逆光',
      'cyberpunk cityscape neon lights anime girl',
    ]) {
      final ids = tokenizer.encodeQuery(sample);
      expect(ids.first, 0);
      expect(ids.last, 2);
      expect(ids.contains(3), isFalse, reason: '样本出现 <unk>: $sample -> $ids');
    }
  });
}
