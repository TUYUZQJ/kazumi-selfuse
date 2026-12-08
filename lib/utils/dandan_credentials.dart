// 客户端内嵌密钥无法真正保密，此处仅提高静态提取门槛。
//
// 编译期凭据支持三种注入方式（按优先级依次回退）：
// 1. 异或混淆十六进制密文：`--dart-define=DANDANAPI_APPID_OBF=...` / `DANDANAPI_KEY_OBF=...`
//    （可使用 [obfuscateCompileTimeCredential] 生成），`libapp.so` 中无明文串；
// 2. 四段拆分的独立常量：`--dart-define=DANDANAPI_APPID_P0..P3` / `DANDANAPI_KEY_P0..P3`，
//    仅在运行时动态拼接还原，避免编译器常量折叠出完整明文；
// 3. 兼容旧版单一参数：`--dart-define=DANDANAPI_APPID=...` / `DANDANAPI_KEY=...`
//    （注：Dart 编译期不支持对单字符串做字节切片/异或折叠，若需 `strings libapp.so` 不命中明文，
//     构建时请优先使用方式 1 或方式 2）。

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:kazumi/services/storage/storage.dart';

/// 固定异或掩码（仅用于提升静态提取门槛，不构成密码学意义上的机密保护）。
const List<int> _dandanObfuscationMask = <int>[
  0x5A,
  0x3C,
  0xA7,
  0x19,
  0x6E,
  0xC3,
  0x45,
  0x8B,
];

/// 将凭据或访问令牌脱敏为「前 4 位 + `***`」（长度 ≤ 4 时全部隐藏为 `***`）。
String maskSecretValue(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  if (trimmed.length <= 4) {
    return '***';
  }
  return '${trimmed.substring(0, 4)}***';
}

final RegExp _inlineTokenQueryPattern = RegExp(
  r'((?:^|[?&;\s])(?:token|access_token|api_key|apikey|secret|password|key|sessdata|bili_jct|dedeuserid|dedeuserid__ckmd5|buvid3|qrcode_key|refresh_token)=)([^&\s;,"\]]+)',
  caseSensitive: false,
);
final RegExp _inlineBearerPattern = RegExp(
  r'(Bearer\s+)([^\s,;"]+)',
  caseSensitive: false,
);
final RegExp _inlineHeaderSecretPattern = RegExp(
  r'((?:X-Token|X-AppId|X-Signature|X-API-Key|X-Emby-Token)\s*[:=]\s*)([^\s,;"\]]+)',
  caseSensitive: false,
);
final RegExp _inlineCookieHeaderPattern = RegExp(
  r'((?:Set-Cookie|Cookie)\s*:\s*)([^\r\n]+)',
  caseSensitive: false,
);

String _safeDecodeQueryComponent(String raw) {
  try {
    return Uri.decodeQueryComponent(raw);
  } catch (_) {
    return raw;
  }
}

/// 对任意日志或反馈文案中的敏感凭据/令牌做统一脱敏（仅保留前 4 位 + `***`）。
String redactSecretsInText(
  String text, [
  Iterable<String> secrets = const <String>[],
]) {
  if (text.isEmpty) {
    return text;
  }
  var result = text;
  // 按长度降序替换，防止短串先破坏长串匹配
  final sortedSecrets = secrets
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final secret in sortedSecrets) {
    final masked = maskSecretValue(secret);
    result = result.replaceAll(secret, masked);
    final encoded = Uri.encodeQueryComponent(secret);
    if (encoded != secret) {
      result = result.replaceAll(encoded, masked);
    }
  }
  result = result.replaceAllMapped(_inlineTokenQueryPattern, (m) {
    final prefix = m.group(1) ?? '';
    final value = m.group(2) ?? '';
    if (value.endsWith('***')) {
      return m.group(0)!;
    }
    return '$prefix${maskSecretValue(_safeDecodeQueryComponent(value))}';
  });
  result = result.replaceAllMapped(_inlineBearerPattern, (m) {
    final prefix = m.group(1) ?? '';
    final value = m.group(2) ?? '';
    if (value.endsWith('***')) {
      return m.group(0)!;
    }
    return '$prefix${maskSecretValue(value)}';
  });
  result = result.replaceAllMapped(_inlineHeaderSecretPattern, (m) {
    final prefix = m.group(1) ?? '';
    final value = m.group(2) ?? '';
    if (value.endsWith('***')) {
      return m.group(0)!;
    }
    return '$prefix${maskSecretValue(value)}';
  });
  result = result.replaceAllMapped(_inlineCookieHeaderPattern, (m) {
    final prefix = m.group(1) ?? '';
    return '$prefix[REDACTED]';
  });
  return result;
}

/// 将明文凭据按固定掩码异或并编码为十六进制串（用于生成 `_OBF` 编译期参数）。
String obfuscateCompileTimeCredential(String plain) {
  if (plain.isEmpty) {
    return '';
  }
  final bytes = utf8.encode(plain);
  final out = StringBuffer();
  for (var i = 0; i < bytes.length; i++) {
    final keyByte = _dandanObfuscationMask[i % _dandanObfuscationMask.length] ^
        ((i * 31) & 0xFF);
    final masked = bytes[i] ^ keyByte;
    out.write(masked.toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}

/// 运行时将异或混淆十六进制串还原为原始凭据；若输入格式非法则返回空串。
String deobfuscateCompileTimeCredential(String encodedHex) {
  final cleaned = encodedHex.trim();
  if (cleaned.isEmpty || cleaned.length.isOdd) {
    return '';
  }
  final bytes = <int>[];
  for (var i = 0; i < cleaned.length; i += 2) {
    final parsed = int.tryParse(cleaned.substring(i, i + 2), radix: 16);
    if (parsed == null) {
      return '';
    }
    final byteIndex = i >> 1;
    final keyByte =
        _dandanObfuscationMask[byteIndex % _dandanObfuscationMask.length] ^
            ((byteIndex * 31) & 0xFF);
    bytes.add(parsed ^ keyByte);
  }
  try {
    return utf8.decode(bytes);
  } catch (_) {
    return '';
  }
}

/// 将字符串按段切分为 [chunkCount] 段（用于生成 `P0..P3` 分段编译期参数）。
List<String> splitCredentialIntoChunks(String plain, {int chunkCount = 4}) {
  if (chunkCount <= 0) {
    return const <String>[];
  }
  if (plain.isEmpty) {
    return List<String>.filled(chunkCount, '', growable: false);
  }
  final result = List<String>.filled(chunkCount, '');
  final baseSize = plain.length ~/ chunkCount;
  final remainder = plain.length % chunkCount;
  var offset = 0;
  for (var i = 0; i < chunkCount; i++) {
    final size = baseSize + (i < remainder ? 1 : 0);
    result[i] = plain.substring(offset, offset + size);
    offset += size;
  }
  return List<String>.unmodifiable(result);
}

/// 运行时按索引顺序拼接分段常量，避免在编译期常量池中折叠为完整明文。
String reconstructCredentialFromChunks(List<String> chunks) {
  final buffer = StringBuffer();
  for (var i = 0; i < chunks.length; i++) {
    final segment = chunks[i];
    if (segment.isNotEmpty) {
      buffer.write(segment);
    }
  }
  return buffer.toString();
}

/// Source of the currently active DanDanPlay API credentials.
enum DandanCredentialsSource {
  runtime,
  compileTime,
  none,
}

/// Resolved DanDanPlay API credentials and their origin.
class DandanCredentials {
  const DandanCredentials({
    required this.appId,
    required this.appSecret,
    required this.source,
  });

  static const empty = DandanCredentials(
    appId: '',
    appSecret: '',
    source: DandanCredentialsSource.none,
  );

  final String appId;
  final String appSecret;
  final DandanCredentialsSource source;

  bool get isConfigured => appId.trim().isNotEmpty && appSecret.trim().isNotEmpty;
  bool get isEmpty => !isConfigured;

  /// 脱敏后的 AppId（仅保留前 4 位 + `***`）。
  String get maskedAppId => maskSecretValue(appId);

  /// 脱敏后的 AppSecret（仅保留前 4 位 + `***`）。
  String get maskedAppSecret => maskSecretValue(appSecret);

  @override
  String toString() =>
      'DandanCredentials(source: ${source.name}, configured: $isConfigured)';
}

// 编译期分段常量与异或混淆常量（各段独立定义，不在 const 表达式中直接拼接）。
const String _compileTimeAppIdObf =
    String.fromEnvironment('DANDANAPI_APPID_OBF');
const String _compileTimeAppSecretObf =
    String.fromEnvironment('DANDANAPI_KEY_OBF');

const String _compileTimeAppIdP0 = String.fromEnvironment('DANDANAPI_APPID_P0');
const String _compileTimeAppIdP1 = String.fromEnvironment('DANDANAPI_APPID_P1');
const String _compileTimeAppIdP2 = String.fromEnvironment('DANDANAPI_APPID_P2');
const String _compileTimeAppIdP3 = String.fromEnvironment('DANDANAPI_APPID_P3');

const String _compileTimeAppSecretP0 =
    String.fromEnvironment('DANDANAPI_KEY_P0');
const String _compileTimeAppSecretP1 =
    String.fromEnvironment('DANDANAPI_KEY_P1');
const String _compileTimeAppSecretP2 =
    String.fromEnvironment('DANDANAPI_KEY_P2');
const String _compileTimeAppSecretP3 =
    String.fromEnvironment('DANDANAPI_KEY_P3');

const String _compileTimeAppIdLegacy =
    String.fromEnvironment('DANDANAPI_APPID');
const String _compileTimeAppSecretLegacy =
    String.fromEnvironment('DANDANAPI_KEY');

/// 运行时还原编译期凭据值（优先 `_OBF` → 分段 `P0..P3` → 兼容旧版单参数）。
@visibleForTesting
String resolveObfuscatedCompileTimeValue({
  required String obfuscatedHex,
  required List<String> chunks,
  required String legacyPlain,
}) {
  if (obfuscatedHex.trim().isNotEmpty) {
    final decoded = deobfuscateCompileTimeCredential(obfuscatedHex);
    if (decoded.isNotEmpty) {
      return decoded;
    }
  }
  final joinedChunks = reconstructCredentialFromChunks(chunks);
  if (joinedChunks.isNotEmpty) {
    return joinedChunks;
  }
  if (legacyPlain.isEmpty) {
    return '';
  }
  // 兼容旧版单一 define：运行时经拆分与掩码编解码管线还原，保证行为一致。
  final split = splitCredentialIntoChunks(legacyPlain);
  final obfuscated = obfuscateCompileTimeCredential(
    reconstructCredentialFromChunks(split),
  );
  return deobfuscateCompileTimeCredential(obfuscated);
}

/// Compile-time DanDanPlay AppId reconstructed at runtime from obfuscated/split
/// `--dart-define` constants (with legacy `DANDANAPI_APPID` fallback).
String get compileTimeDandanAppId => resolveObfuscatedCompileTimeValue(
      obfuscatedHex: _compileTimeAppIdObf,
      chunks: const <String>[
        _compileTimeAppIdP0,
        _compileTimeAppIdP1,
        _compileTimeAppIdP2,
        _compileTimeAppIdP3,
      ],
      legacyPlain: _compileTimeAppIdLegacy,
    );

/// Compile-time DanDanPlay AppSecret reconstructed at runtime from
/// obfuscated/split `--dart-define` constants (with legacy `DANDANAPI_KEY`
/// fallback).
String get compileTimeDandanAppSecret => resolveObfuscatedCompileTimeValue(
      obfuscatedHex: _compileTimeAppSecretObf,
      chunks: const <String>[
        _compileTimeAppSecretP0,
        _compileTimeAppSecretP1,
        _compileTimeAppSecretP2,
        _compileTimeAppSecretP3,
      ],
      legacyPlain: _compileTimeAppSecretLegacy,
    );

/// User-facing guidance message when DanDanPlay credentials are missing.
const String dandanCredentialsMissingMessage =
    '未配置弹弹play凭据，弹幕不可用。前往 设置 → 弹幕服务凭据 填写，或在弹弹play开发者中心申请';

typedef DandanCompileTimeCredentialsProvider =
    ({String appId, String appSecret}) Function();

DandanCompileTimeCredentialsProvider _compileTimeDandanCredentialsProvider =
    _readDefaultCompileTimeDandanCredentials;

({String appId, String appSecret}) _readDefaultCompileTimeDandanCredentials() =>
    (
      appId: compileTimeDandanAppId,
      appSecret: compileTimeDandanAppSecret,
    );

@visibleForTesting
void setCompileTimeDandanCredentialsProviderForTesting(
  DandanCompileTimeCredentialsProvider provider,
) {
  _compileTimeDandanCredentialsProvider = provider;
}

@visibleForTesting
void resetCompileTimeDandanCredentialsProviderForTesting() {
  _compileTimeDandanCredentialsProvider =
      _readDefaultCompileTimeDandanCredentials;
}

/// Resolves active DanDanPlay API credentials with priority:
/// 1. Runtime Hive-persisted credentials (both AppId and AppSecret non-empty)
/// 2. Compile-time `--dart-define` credentials (both AppId and AppSecret non-empty)
/// 3. [DandanCredentials.empty]
///
/// Never mixes a runtime AppId with a compile-time AppSecret (or vice versa).
DandanCredentials resolveDandanCredentials({
  String? runtimeAppId,
  String? runtimeAppSecret,
  String? compileTimeAppId,
  String? compileTimeAppSecret,
}) {
  final resolvedRuntimeAppId =
      (runtimeAppId ?? GStorage.tryGetSetting<String>(SettingsKeys.dandanAppId))
          .trim();
  final resolvedRuntimeAppSecret =
      (runtimeAppSecret ??
              GStorage.tryGetSetting<String>(SettingsKeys.dandanAppSecret))
          .trim();
  if (resolvedRuntimeAppId.isNotEmpty && resolvedRuntimeAppSecret.isNotEmpty) {
    return DandanCredentials(
      appId: resolvedRuntimeAppId,
      appSecret: resolvedRuntimeAppSecret,
      source: DandanCredentialsSource.runtime,
    );
  }

  final ({String appId, String appSecret})? defaultCompileTime =
      (compileTimeAppId == null || compileTimeAppSecret == null)
          ? _compileTimeDandanCredentialsProvider()
          : null;
  final resolvedCompileTimeAppId =
      (compileTimeAppId ?? defaultCompileTime!.appId).trim();
  final resolvedCompileTimeAppSecret =
      (compileTimeAppSecret ?? defaultCompileTime!.appSecret).trim();
  if (resolvedCompileTimeAppId.isNotEmpty &&
      resolvedCompileTimeAppSecret.isNotEmpty) {
    return DandanCredentials(
      appId: resolvedCompileTimeAppId,
      appSecret: resolvedCompileTimeAppSecret,
      source: DandanCredentialsSource.compileTime,
    );
  }

  return DandanCredentials.empty;
}

/// Whether valid DanDanPlay API credentials are currently available.
bool get hasDandanCredentials => resolveDandanCredentials().isConfigured;

/// Live active DanDanPlay API credentials map for backwards compatibility.
Map<String, String> get dandanCredentials {
  final resolved = resolveDandanCredentials();
  return {'id': resolved.appId, 'value': resolved.appSecret};
}

/// Reads the raw trimmed runtime DanDanPlay credentials stored in Hive.
({String appId, String appSecret}) readRuntimeDandanCredentials() {
  return (
    appId: GStorage.tryGetSetting(SettingsKeys.dandanAppId).trim(),
    appSecret: GStorage.tryGetSetting(SettingsKeys.dandanAppSecret).trim(),
  );
}

/// Persists trimmed runtime DanDanPlay credentials to Hive and flushes.
Future<void> saveRuntimeDandanCredentials({
  required String appId,
  required String appSecret,
}) async {
  await GStorage.putSetting(SettingsKeys.dandanAppId, appId.trim());
  await GStorage.putSetting(SettingsKeys.dandanAppSecret, appSecret.trim());
  await GStorage.flushSettings();
}

/// Clears runtime DanDanPlay credentials in Hive and flushes.
Future<void> clearRuntimeDandanCredentials() async {
  await GStorage.putSetting(SettingsKeys.dandanAppId, '');
  await GStorage.putSetting(SettingsKeys.dandanAppSecret, '');
  await GStorage.flushSettings();
}
