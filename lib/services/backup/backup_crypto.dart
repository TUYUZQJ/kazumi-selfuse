import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:kazumi/services/backup/backup_models.dart';

export 'package:kazumi/services/backup/backup_models.dart'
    show BackupCryptoException;

class EncryptedSecretsEnvelope {
  const EncryptedSecretsEnvelope({
    required this.algorithm,
    required this.iterations,
    required this.salt,
    required this.nonce,
    required this.ciphertext,
    required this.mac,
  });

  final String algorithm;
  final int iterations;
  final String salt;
  final String nonce;
  final String ciphertext;
  final String mac;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'algorithm': algorithm,
      'iterations': iterations,
      'salt': salt,
      'nonce': nonce,
      'ciphertext': ciphertext,
      'mac': mac,
    };
  }

  factory EncryptedSecretsEnvelope.fromJson(Map<String, dynamic> json) {
    final algorithm = json['algorithm'];
    final iterations = json['iterations'];
    final salt = json['salt'];
    final nonce = json['nonce'];
    final ciphertext = json['ciphertext'];
    final mac = json['mac'];

    if (algorithm is! String ||
        algorithm != BackupCrypto.algorithmId ||
        iterations is! int ||
        iterations < BackupCrypto.minIterations ||
        iterations > BackupCrypto.maxIterations ||
        salt is! String ||
        salt.isEmpty ||
        nonce is! String ||
        nonce.isEmpty ||
        ciphertext is! String ||
        mac is! String ||
        mac.isEmpty) {
      throw const BackupCryptoException('备份密码错误或加密数据已损坏');
    }

    return EncryptedSecretsEnvelope(
      algorithm: algorithm,
      iterations: iterations,
      salt: salt,
      nonce: nonce,
      ciphertext: ciphertext,
      mac: mac,
    );
  }
}

/// Authenticated symmetric encryption for sensitive backup credentials.
///
/// Uses PBKDF2-HMAC-SHA256 to derive 64 bytes (32-byte encryption key + 32-byte
/// MAC key), HMAC-SHA256-CTR stream encryption with a random 16-byte salt and
/// 16-byte nonce, and Encrypt-then-MAC authentication verified in constant time
/// before decryption. Heavy KDF derivation runs inside `Isolate.run`.
abstract final class BackupCrypto {
  static const String algorithmId = 'PBKDF2-HMAC-SHA256+HMAC-SHA256-CTR-ETM';
  static const int defaultIterations = 100000;
  static const int minIterations = 1000;
  static const int maxIterations = 1000000;
  static const int saltLength = 16;
  static const int nonceLength = 16;
  static const int derivedKeyLength = 64;
  static const int macLength = 32;
  static const String _macDomainSeparator = 'kazumi-backup-secrets-v1';

  static Future<EncryptedSecretsEnvelope> encryptJson(
    Map<String, dynamic> data,
    String passphrase, {
    int iterations = defaultIterations,
  }) async {
    if (passphrase.isEmpty) {
      throw const BackupCryptoException('备份密码不能为空');
    }
    if (iterations < minIterations || iterations > maxIterations) {
      throw const BackupCryptoException('加密迭代次数超出有效范围');
    }

    final plaintext = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    final salt = _randomBytes(saltLength);
    final nonce = _randomBytes(nonceLength);
    final passwordBytes = Uint8List.fromList(utf8.encode(passphrase));

    final result = await Isolate.run(
      () => _encryptWorker(
        plaintext: plaintext,
        passwordBytes: passwordBytes,
        salt: salt,
        nonce: nonce,
        iterations: iterations,
      ),
    );

    return EncryptedSecretsEnvelope(
      algorithm: algorithmId,
      iterations: iterations,
      salt: base64Encode(salt),
      nonce: base64Encode(nonce),
      ciphertext: base64Encode(result.$1),
      mac: base64Encode(result.$2),
    );
  }

  static Future<Map<String, dynamic>> decryptJson(
    EncryptedSecretsEnvelope envelope,
    String passphrase,
  ) async {
    if (passphrase.isEmpty ||
        envelope.algorithm != algorithmId ||
        envelope.iterations < minIterations ||
        envelope.iterations > maxIterations) {
      throw const BackupCryptoException('备份密码错误或加密数据已损坏');
    }

    late final Uint8List salt;
    late final Uint8List nonce;
    late final Uint8List ciphertext;
    late final Uint8List expectedMac;
    try {
      salt = Uint8List.fromList(base64Decode(envelope.salt));
      nonce = Uint8List.fromList(base64Decode(envelope.nonce));
      ciphertext = Uint8List.fromList(base64Decode(envelope.ciphertext));
      expectedMac = Uint8List.fromList(base64Decode(envelope.mac));
    } catch (_) {
      throw const BackupCryptoException('备份密码错误或加密数据已损坏');
    }

    if (salt.length != saltLength ||
        nonce.length != nonceLength ||
        expectedMac.length != macLength) {
      throw const BackupCryptoException('备份密码错误或加密数据已损坏');
    }

    final passwordBytes = Uint8List.fromList(utf8.encode(passphrase));
    final iterations = envelope.iterations;

    final plaintext = await Isolate.run(
      () => _decryptWorker(
        ciphertext: ciphertext,
        expectedMac: expectedMac,
        passwordBytes: passwordBytes,
        salt: salt,
        nonce: nonce,
        iterations: iterations,
      ),
    );

    if (plaintext == null) {
      throw const BackupCryptoException('备份密码错误或加密数据已损坏');
    }

    try {
      final decoded = jsonDecode(utf8.decode(plaintext));
      if (decoded is! Map) {
        throw const BackupCryptoException('备份密码错误或加密数据已损坏');
      }
      return Map<String, dynamic>.from(decoded);
    } on BackupCryptoException {
      rethrow;
    } catch (_) {
      throw const BackupCryptoException('备份密码错误或加密数据已损坏');
    }
  }

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = random.nextInt(256);
    }
    return bytes;
  }

  static (Uint8List ciphertext, Uint8List mac) _encryptWorker({
    required Uint8List plaintext,
    required Uint8List passwordBytes,
    required Uint8List salt,
    required Uint8List nonce,
    required int iterations,
  }) {
    final derived = _pbkdf2HmacSha256(
      passwordBytes,
      salt,
      iterations,
      derivedKeyLength,
    );
    final encKey = Uint8List.sublistView(derived, 0, 32);
    final macKey = Uint8List.sublistView(derived, 32, 64);

    final ciphertext = _xorHmacCtr(plaintext, encKey, nonce);
    final mac = _computeMac(macKey, salt, nonce, ciphertext);
    return (ciphertext, mac);
  }

  static Uint8List? _decryptWorker({
    required Uint8List ciphertext,
    required Uint8List expectedMac,
    required Uint8List passwordBytes,
    required Uint8List salt,
    required Uint8List nonce,
    required int iterations,
  }) {
    final derived = _pbkdf2HmacSha256(
      passwordBytes,
      salt,
      iterations,
      derivedKeyLength,
    );
    final encKey = Uint8List.sublistView(derived, 0, 32);
    final macKey = Uint8List.sublistView(derived, 32, 64);

    final computedMac = _computeMac(macKey, salt, nonce, ciphertext);
    if (!_constantTimeEquals(computedMac, expectedMac)) {
      return null;
    }

    return _xorHmacCtr(ciphertext, encKey, nonce);
  }

  static Uint8List _pbkdf2HmacSha256(
    Uint8List passwordBytes,
    Uint8List salt,
    int iterations,
    int dkLen,
  ) {
    final hmac = Hmac(sha256, passwordBytes);
    const hashLen = 32;
    final blockCount = (dkLen + hashLen - 1) ~/ hashLen;
    final output = Uint8List(blockCount * hashLen);
    final saltWithIndex = Uint8List(salt.length + 4)
      ..setRange(0, salt.length, salt);

    for (var blockIndex = 1; blockIndex <= blockCount; blockIndex++) {
      saltWithIndex[salt.length] = (blockIndex >> 24) & 0xff;
      saltWithIndex[salt.length + 1] = (blockIndex >> 16) & 0xff;
      saltWithIndex[salt.length + 2] = (blockIndex >> 8) & 0xff;
      saltWithIndex[salt.length + 3] = blockIndex & 0xff;

      var u = hmac.convert(saltWithIndex).bytes;
      final t = Uint8List.fromList(u);
      for (var i = 1; i < iterations; i++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < hashLen; j++) {
          t[j] ^= u[j];
        }
      }
      output.setRange((blockIndex - 1) * hashLen, blockIndex * hashLen, t);
    }

    return Uint8List.sublistView(output, 0, dkLen);
  }

  static Uint8List _xorHmacCtr(
    Uint8List input,
    Uint8List encKey,
    Uint8List nonce,
  ) {
    final output = Uint8List(input.length);
    final hmac = Hmac(sha256, encKey);
    final counterBlock = Uint8List(nonce.length + 4)
      ..setRange(0, nonce.length, nonce);

    const blockSize = 32;
    var blockIndex = 0;
    for (var offset = 0; offset < input.length; offset += blockSize) {
      counterBlock[nonce.length] = (blockIndex >> 24) & 0xff;
      counterBlock[nonce.length + 1] = (blockIndex >> 16) & 0xff;
      counterBlock[nonce.length + 2] = (blockIndex >> 8) & 0xff;
      counterBlock[nonce.length + 3] = blockIndex & 0xff;

      final keystream = hmac.convert(counterBlock).bytes;
      final remaining = input.length - offset;
      final chunkLen = remaining < blockSize ? remaining : blockSize;
      for (var j = 0; j < chunkLen; j++) {
        output[offset + j] = input[offset + j] ^ keystream[j];
      }
      blockIndex++;
    }
    return output;
  }

  static Uint8List _computeMac(
    Uint8List macKey,
    Uint8List salt,
    Uint8List nonce,
    Uint8List ciphertext,
  ) {
    final domainBytes = utf8.encode(_macDomainSeparator);
    final buffer = Uint8List(
      domainBytes.length + salt.length + nonce.length + ciphertext.length,
    );
    var offset = 0;
    buffer.setRange(offset, offset + domainBytes.length, domainBytes);
    offset += domainBytes.length;
    buffer.setRange(offset, offset + salt.length, salt);
    offset += salt.length;
    buffer.setRange(offset, offset + nonce.length, nonce);
    offset += nonce.length;
    buffer.setRange(offset, offset + ciphertext.length, ciphertext);

    return Uint8List.fromList(Hmac(sha256, macKey).convert(buffer).bytes);
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
