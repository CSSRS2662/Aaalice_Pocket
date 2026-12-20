import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../core/services/system_font_service.dart';
import '../../core/storage/local_storage_service.dart';

part 'font_provider.g.dart';

/// 字体来源类型
enum FontSource {
  system, // 系统字体
  google, // Google Fonts
}

/// 字体配置
class FontConfig {
  final String displayName; // 显示名称
  final String fontFamily; // 字体族名称
  final FontSource source; // 来源

  const FontConfig({
    required this.displayName,
    required this.fontFamily,
    required this.source,
  });

  /// 存储键
  String get key => '${source.name}:$fontFamily';

  /// 从键解析
  static FontConfig fromKey(String key) {
    if (key.isEmpty || key == 'system:') {
      return defaultFont;
    }
    final parts = key.split(':');
    if (parts.length >= 2) {
      final source = parts[0] == 'google'
          ? FontSource.google
          : FontSource.system;
      final fontFamily = parts.sublist(1).join(':'); // 处理字体名中包含冒号的情况

      // 检查是否是默认字体
      if (fontFamily == defaultFont.fontFamily) {
        return defaultFont;
      }

      return FontConfig(
        displayName: fontFamily,
        fontFamily: fontFamily,
        source: source,
      );
    }
    return defaultFont;
  }

  /// 随应用打包的默认字体。
  static const defaultFont = FontConfig(
    displayName: 'LXGW ZhenKai GB',
    fontFamily: 'LXGW ZhenKai GB',
    source: FontSource.system,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FontConfig &&
          runtimeType == other.runtimeType &&
          fontFamily == other.fontFamily &&
          source == other.source;

  @override
  int get hashCode => fontFamily.hashCode ^ source.hashCode;
}

/// Google Fonts 预设列表
/// 注意：fontFamily 必须是 GoogleFonts.getFont() 能识别的名称格式
class GoogleFontPresets {
  static final all = List<FontConfig>.unmodifiable([
    for (final family in const [
      'Noto Sans SC',
      'Noto Serif SC',
      'Noto Sans HK',
      'Noto Sans Mono',
      'ZCOOL XiaoWei',
      'ZCOOL KuaiLe',
      'Ma Shan Zheng',
      'Long Cang',
      'Liu Jian Mao Cao',
      'Zhi Mang Xing',
      'Source Code Pro',
      'Saira Condensed',
      'Cinzel',
      'Orbitron',
      'Rajdhani',
    ])
      FontConfig(
        displayName: family,
        fontFamily: family,
        source: FontSource.google,
      ),
  ]);
}

/// 字体状态 Notifier
@riverpod
class FontNotifier extends _$FontNotifier {
  @override
  FontConfig build() {
    final storage = ref.read(localStorageServiceProvider);
    final fontKey = storage.getFontFamily();
    return FontConfig.fromKey(fontKey);
  }

  /// 设置字体
  Future<void> setFont(FontConfig font) async {
    state = font;
    final storage = ref.read(localStorageServiceProvider);
    await storage.setFontFamily(font.key);
  }
}

/// 系统字体列表 Provider（异步加载）
@riverpod
Future<List<FontConfig>> systemFontList(Ref ref) async {
  final service = ref.read(systemFontServiceProvider);
  final fonts = await service.getSystemFonts();

  // 转换为 FontConfig 列表
  final fontConfigs = fonts.map((name) {
    return FontConfig(
      displayName: name,
      fontFamily: name,
      source: FontSource.system,
    );
  }).toList();

  // 按名称排序
  fontConfigs.sort(
    (a, b) =>
        a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
  );

  return fontConfigs;
}

/// 所有可用字体列表 Provider
@riverpod
Future<Map<String, List<FontConfig>>> allFonts(Ref ref) async {
  final fontGroups = <String, List<FontConfig>>{
    '应用默认': [FontConfig.defaultFont],
    'Google Fonts': GoogleFontPresets.all,
  };

  if (PlatformCapabilities.current.supportsSystemFontEnumeration) {
    fontGroups['系统字体'] = await ref.watch(systemFontListProvider.future);
  }

  return fontGroups;
}
