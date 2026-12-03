import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:kazumi/utils/bangumi_mirror_credentials.dart';
import 'package:kazumi/utils/dandan_credentials.dart';

String generateDandanSignature(
  String path,
  int timestamp, {
  String? appId,
  String? appSecret,
}) {
  final DandanCredentials? resolved =
      (appId == null || appSecret == null) ? resolveDandanCredentials() : null;
  final id = (appId ?? resolved!.appId).trim();
  final value = (appSecret ?? resolved!.appSecret).trim();
  final data = id + timestamp.toString() + path + value;
  final bytes = utf8.encode(data);
  final digest = sha256.convert(bytes);
  return base64Encode(digest.bytes);
}

String generateBangumiMirrorSearchSignature({
  required String method,
  required String path,
  required String body,
  required int timestamp,
}) {
  final id = bangumiMirrorCredentials['id']!;
  final value = bangumiMirrorCredentials['value']!;
  final bodyDigest = sha256.convert(utf8.encode(body)).toString();
  final data = id + timestamp.toString() + method + path + bodyDigest + value;
  final digest = sha256.convert(utf8.encode(data));
  return base64Encode(digest.bytes);
}

Future<String> calculateFileHash(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}
