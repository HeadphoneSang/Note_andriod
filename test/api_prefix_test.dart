import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 回归测试：001-split-auth 后端拆分后，所有后端接口必须经网关访问：
///   认证域 → /api/auth/**（auth-module）
///   笔记域 → /api/note/**（note-module）
///
/// 扫描 lib/ 下所有 .dart 源码，凡命中后端路径前缀
/// （/user、/captcha、/note、/notebook、/noteBlock、/noteTag、/tag）
/// 的字符串字面量，必须以 /api/ 开头，防止新增调用点时漏写前缀、
/// 直连下游服务路径。
void main() {
  test('lib/ 下所有后端接口路径均带 /api/ 网关前缀', () {
    final apiPathPattern = RegExp(
      r'''['"](/(?:user|captcha|note|notebook|noteBlock|noteTag|tag)(?:/[^'"]*)?)['"]''',
    );

    final offenders = <String>[];
    final libDir = Directory('lib');
    expect(
      libDir.existsSync(),
      isTrue,
      reason: '找不到 lib/ 目录，请在项目根目录运行测试',
    );

    for (final entity in libDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        // 去掉注释部分（全行 //、/// 或行尾注释），避免注释里的示例路径误报
        final code = lines[i].split('//').first;
        for (final match in apiPathPattern.allMatches(code)) {
          final path = match.group(1)!;
          if (!path.startsWith('/api/')) {
            offenders.add('${entity.path}:${i + 1}: $path');
          }
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason: '以下接口路径缺少 /api/ 网关前缀'
          '（认证域 /api/auth/**，笔记域 /api/note/**）：\n'
          '${offenders.join('\n')}',
    );
  });
}
