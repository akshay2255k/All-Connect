import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

typedef JsonMap = Map<String, dynamic>;

class PairedPcInfo {
  final String pcId;
  final String pcName;
  final String ip;
  final List<String> localIps;
  final int port;
  final String fingerprint;
  final String sharedKeyB64;

  const PairedPcInfo({
    required this.pcId,
    required this.pcName,
    required this.ip,
    this.localIps = const [],
    required this.port,
    required this.fingerprint,
    required this.sharedKeyB64,
  });

  JsonMap toJson() => {
        'pc_id': pcId,
        'pc_name': pcName,
        'ip': ip,
        if (localIps.isNotEmpty) 'local_ips': localIps,
        'port': port,
        'fingerprint': fingerprint,
        'shared_key': sharedKeyB64,
      };

  factory PairedPcInfo.fromJson(JsonMap json) {
    final pcId = (json['pc_id'] ?? '').toString().trim();
    final sharedKey = (json['shared_key'] ?? '').toString().trim();
    if (pcId.isEmpty || sharedKey.isEmpty) {
      throw const FormatException('PairedPcInfo missing critical pc_id or shared_key');
    }
    final rawIps = json['local_ips'];
    final parsedIps = <String>[];
    if (rawIps is List) {
      for (final item in rawIps) {
        final s = item.toString().trim();
        if (s.isNotEmpty && !parsedIps.contains(s)) {
          parsedIps.add(s);
        }
      }
    }
    final primaryIp = (json['ip'] ?? '').toString().trim();
    if (primaryIp.isNotEmpty && !parsedIps.contains(primaryIp)) {
      parsedIps.insert(0, primaryIp);
    }
    final rawPort = json['port'];
    final port = rawPort is num
        ? rawPort.toInt()
        : (int.tryParse((rawPort ?? '').toString()) ?? 8765);
    return PairedPcInfo(
      pcId: pcId,
      pcName: (json['pc_name'] ?? 'Windows PC').toString(),
      ip: primaryIp,
      localIps: parsedIps,
      port: port,
      fingerprint: (json['fingerprint'] ?? '').toString(),
      sharedKeyB64: sharedKey,
    );
  }
}

class SecurityService {
  static const String _protocolInfo = 'AllConnect-v1-AES256GCM';
  static const String _deviceIdKey = 'all_connect_phone_id';
  static const String _pairedPcKey = 'all_connect_paired_pc';

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: true),
  );
  final X25519 _x25519 = X25519();
  final Hmac _hmacSha256 = Hmac.sha256();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Uuid _uuid = const Uuid();
  final Random _secureRandom = Random.secure();
  int _clockOffsetSec = 0;

  int get clockOffsetSec => _clockOffsetSec;

  void updateServerTime(int serverTimeSec) {
    if (serverTimeSec <= 0) return;
    final localSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _clockOffsetSec = serverTimeSec - localSec;
  }

  String _randomNonceHex({int numBytes = 12}) {
    final sb = StringBuffer();
    for (int i = 0; i < numBytes; i++) {
      sb.write(_secureRandom.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// Signs an HTTP / WebSocket upgrade request with exact Stage 1 Gateway v2 HMAC-SHA256.
  /// `pathOnly` MUST be the raw URL path without query string (e.g. `/files/list`, `/unlock`).
  Future<Map<String, String>> buildHmacHeaders({
    required String method,
    required String pathOnly,
    required String deviceId,
    required Uint8List sharedKeyBytes,
  }) async {
    final ts = ((DateTime.now().millisecondsSinceEpoch ~/ 1000) + _clockOffsetSec).toString();
    final nonce = _randomNonceHex(numBytes: 12);
    final cleanPath = pathOnly.split('?').first;
    final canonical =
        '${method.toUpperCase()}\n$cleanPath\n$deviceId\n$ts\n$nonce';
    final mac = await _hmacSha256.calculateMac(
      utf8.encode(canonical),
      secretKey: SecretKey(sharedKeyBytes),
    );
    return {
      'X-AC-Device': deviceId,
      'X-AC-Ts': ts,
      'X-AC-Nonce': nonce,
      'X-AC-Sig': base64Encode(mac.bytes),
    };
  }

  Future<Map<String, String>> buildHmacQueryParams({
    required String method,
    required String pathOnly,
    required String deviceId,
    required Uint8List sharedKeyBytes,
  }) async {
    final h = await buildHmacHeaders(
      method: method,
      pathOnly: pathOnly,
      deviceId: deviceId,
      sharedKeyBytes: sharedKeyBytes,
    );
    return {
      'device_id': h['X-AC-Device']!,
      'ts': h['X-AC-Ts']!,
      'nonce': h['X-AC-Nonce']!,
      'sig': h['X-AC-Sig']!,
    };
  }

  Future<String> getOrCreateDeviceId() async {
    final existing = await _storage.read(key: _deviceIdKey);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final shortId = _uuid.v4().replaceAll('-', '').substring(0, 12);
    final newId = 'phone-$shortId';
    await _storage.write(key: _deviceIdKey, value: newId);
    return newId;
  }

  Future<SimpleKeyPair> generatePairingKeyPair() async {
    return _x25519.newKeyPair();
  }

  Future<String> extractPublicKeyB64(SimpleKeyPair keyPair) async {
    final pubKey = await keyPair.extractPublicKey();
    return base64Encode(pubKey.bytes);
  }

  Future<Uint8List> deriveSharedKey({
    required SimpleKeyPair myKeyPair,
    required String pcPublicKeyB64,
    required String pairingTokenB64,
  }) async {
    final remotePublicKey = SimplePublicKey(
      base64Decode(pcPublicKeyB64),
      type: KeyPairType.x25519,
    );
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: myKeyPair,
      remotePublicKey: remotePublicKey,
    );
    final derivedKey = await _hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: base64Decode(pairingTokenB64),
      info: utf8.encode(_protocolInfo),
    );
    return Uint8List.fromList(await derivedKey.extractBytes());
  }

  Future<JsonMap> encryptPayload({
    required Uint8List aesKeyBytes,
    required JsonMap data,
    required String aadText,
  }) async {
    final nonce = _aesGcm.newNonce();
    final plaintextBytes = utf8.encode(jsonEncode(data));
    final secretBox = await _aesGcm.encrypt(
      plaintextBytes,
      secretKey: SecretKey(aesKeyBytes),
      nonce: nonce,
      aad: utf8.encode(aadText),
    );

    final combined = Uint8List.fromList([
      ...secretBox.cipherText,
      ...secretBox.mac.bytes,
    ]);

    return {
      'v': 1,
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(combined),
    };
  }

  Future<JsonMap> decryptPayload({
    required Uint8List aesKeyBytes,
    required JsonMap packet,
    required String aadText,
  }) async {
    if (packet['v'] != 1) {
      throw const FormatException('Unsupported encryption packet version');
    }
    final nonceRaw = packet['nonce'];
    final ctRaw = packet['ciphertext'];
    if (nonceRaw is! String || nonceRaw.isEmpty || ctRaw is! String || ctRaw.isEmpty) {
      throw const FormatException('Invalid encryption packet fields');
    }
    final nonce = base64Decode(nonceRaw);
    if (nonce.length != 12) {
      throw const FormatException('Invalid AES-GCM nonce length');
    }
    final raw = base64Decode(ctRaw);
    if (raw.length < 16) {
      throw const FormatException('Invalid encryption packet');
    }

    final cipherText = raw.sublist(0, raw.length - 16);
    final macBytes = raw.sublist(raw.length - 16);

    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );
    final clearBytes = await _aesGcm.decrypt(
      secretBox,
      secretKey: SecretKey(aesKeyBytes),
      aad: utf8.encode(aadText),
    );
    return jsonDecode(utf8.decode(clearBytes)) as JsonMap;
  }

  Future<void> savePairedPc(PairedPcInfo info) async {
    await _storage.write(key: _pairedPcKey, value: jsonEncode(info.toJson()));
  }

  Future<PairedPcInfo?> loadPairedPc() async {
    final raw = await _storage.read(key: _pairedPcKey);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    return PairedPcInfo.fromJson(jsonDecode(raw) as JsonMap);
  }

  Future<void> clearPairedPc() async {
    await _storage.delete(key: _pairedPcKey);
  }
}