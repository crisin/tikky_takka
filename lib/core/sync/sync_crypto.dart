import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'sync_record.dart';

/// A record as the server holds it: it can read none of it.
final class SealedRecord {
  const SealedRecord({
    required this.key,
    required this.rev,
    required this.blob,
  });

  /// Opaque name of the record on the server.
  final String key;

  /// The state's `updatedAt`; the server keeps the higher one.
  final int rev;

  /// The encrypted record, base64.
  final String blob;
}

/// The keys of one shared set, all derived from its invite secret (HKDF):
/// one to encrypt, one to name records, one for nonces and the token that
/// opens the list on the server. The server only ever learns the hash of
/// the token and the opaque names.
///
/// Sealing is deterministic: the same state gives the same blob on every
/// device. A state sent twice is then the same state to the server too,
/// which only compares blobs.
final class SyncKeys {
  SyncKeys._(
    this.setId,
    this.token,
    this.tokenHash,
    this._enc,
    this._name,
    this._nonce,
  );

  /// The longest blob the server takes (characters of base64).
  static const int maxBlobLength = 8192;

  static const _version = 1;
  static const _nonceLength = 12;
  static const _macLength = 16;
  static final _salt = utf8.encode('tikky-sync/v1');

  // Pure Dart on purpose: the same code on all four platforms, and no
  // dependence on Web Crypto, which browsers only offer on secure origins.
  static final _crypto = DartCryptography.defaultInstance;
  static final Cipher _cipher = _crypto.chacha20Poly1305Aead();
  static final Hmac _hmac = _crypto.hmac(_crypto.sha256());

  final String setId;

  /// The list token: `Authorization: Bearer <token>`.
  final String token;

  /// sha256 of [token] as hex; what the server stores.
  final String tokenHash;

  final SecretKey _enc;
  final SecretKey _name;
  final SecretKey _nonce;

  static Future<SyncKeys> derive({
    required String setId,
    required String secret,
  }) async {
    final master = SecretKey(_secretBytes(secret));
    Future<SecretKey> sub(String purpose) => _crypto
        .hkdf(hmac: _hmac, outputLength: 32)
        .deriveKey(
          secretKey: master,
          nonce: _salt,
          info: utf8.encode('$purpose:$setId'),
        );
    final token = _b64url(await (await sub('token')).extractBytes());
    final hash = await _crypto.sha256().hash(utf8.encode(token));
    return SyncKeys._(
      setId,
      token,
      _hex(hash.bytes),
      await sub('enc'),
      await sub('name'),
      await sub('nonce'),
    );
  }

  /// The secret is base64url; anything else is taken as it is written.
  static List<int> _secretBytes(String secret) {
    try {
      final bytes = base64Url.decode(base64Url.normalize(secret));
      if (bytes.length >= 16) return bytes;
    } on FormatException {
      // Not base64.
    }
    return utf8.encode(secret);
  }

  /// The name of the record `kind:id` on the server.
  Future<String> nameOf(String recordKey) async {
    final mac = await _hmac.calculateMac(
      utf8.encode(recordKey),
      secretKey: _name,
    );
    return _b64url(mac.bytes);
  }

  /// Encrypts [record]. `null` when it is too large for the server.
  Future<SealedRecord?> seal(SyncRecord record) async {
    final key = await nameOf(record.key);
    final clear = utf8.encode(canonicalJson(record.toJson()));
    final aad = _aad(key, record.updatedAt);
    // Derived from the content, so the same state always gets the same
    // nonce and no two different states ever share one.
    final nonceMac = await _hmac.calculateMac([
      ...aad,
      0,
      ...clear,
    ], secretKey: _nonce);
    final box = await _cipher.encrypt(
      clear,
      secretKey: _enc,
      nonce: nonceMac.bytes.sublist(0, _nonceLength),
      aad: aad,
    );
    final blob = base64.encode([
      _version,
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
    if (blob.length > maxBlobLength) return null;
    return SealedRecord(key: key, rev: record.updatedAt, blob: blob);
  }

  /// Decrypts a record from the server. `null` for anything that is not a
  /// record of this set under this name and state: a wrong key, a blob
  /// moved to another name or given another `rev`, a later format.
  Future<SyncRecord?> open(SealedRecord sealed) async {
    try {
      final bytes = base64.decode(sealed.blob);
      if (bytes.length < 1 + _nonceLength + _macLength) return null;
      if (bytes[0] != _version) return null;
      final macStart = bytes.length - _macLength;
      final clear = await _cipher.decrypt(
        SecretBox(
          Uint8List.sublistView(bytes, 1 + _nonceLength, macStart),
          nonce: Uint8List.sublistView(bytes, 1, 1 + _nonceLength),
          mac: Mac(Uint8List.sublistView(bytes, macStart)),
        ),
        secretKey: _enc,
        aad: _aad(sealed.key, sealed.rev),
      );
      final Object? json = jsonDecode(utf8.decode(clear));
      if (json is! Map) return null;
      final record = SyncRecord.fromJson(json.cast<String, Object?>());
      if (record.updatedAt != sealed.rev) return null;
      if (await nameOf(record.key) != sealed.key) return null;
      return record;
    } on FormatException {
      return null;
    } on SecretBoxAuthenticationError {
      return null;
    }
  }

  /// Binds a blob to its set, its name and its state.
  List<int> _aad(String key, int rev) => utf8.encode('$setId\n$key\n$rev');

  static String _b64url(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static String _hex(List<int> bytes) =>
      [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
}
