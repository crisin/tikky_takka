import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/json_utils.dart';
import 'sync_crypto.dart';

/// The server answered, and said no.
final class SyncApiException implements Exception {
  const SyncApiException(this.status, {this.code});

  final int status;

  /// The server's own name for the refusal (`TIKKY_LIST_FULL`, …), if any.
  final String? code;

  /// The list is unknown to the server or the token does not open it.
  bool get unauthorized => status == 401;

  @override
  String toString() =>
      'SyncApiException($status${code == null ? '' : ' $code'})';
}

/// One answer of the sync call.
final class SyncPage {
  const SyncPage({
    required this.head,
    required this.records,
    required this.maxSeq,
    required this.more,
  });

  /// The last number the list has handed out.
  final int head;
  final List<SealedRecord> records;

  /// The highest number among [records]; 0 when there are none.
  final int maxSeq;

  /// There is more: ask again with [maxSeq].
  final bool more;
}

/// The calls of the sync server (`/tikky/v1`). Knows nothing about keys or
/// records: it moves sealed blobs.
///
/// Anything but a [SyncApiException] thrown from here means the server
/// could not be reached.
class SyncClient {
  SyncClient(this._http, {this.timeout = const Duration(seconds: 20)});

  /// The most records the server takes or gives in one call.
  static const int pageSize = 500;

  final http.Client _http;
  final Duration timeout;

  Uri _uri(String server, String path) => Uri.parse('$server/tikky/v1$path');

  /// Creates the list of a shared set. Repeating the call changes nothing.
  Future<void> createList({
    required String server,
    required String apiToken,
    required String listId,
    required String tokenHash,
  }) async {
    final response = await _http
        .put(
          _uri(server, '/lists/$listId'),
          headers: _headers(apiToken),
          body: jsonEncode({'tokenHash': tokenHash}),
        )
        .timeout(timeout);
    _check(response);
  }

  /// Removes the list with everything in it, for every device.
  Future<void> deleteList({
    required String server,
    required String apiToken,
    required String listId,
  }) async {
    final response = await _http
        .delete(_uri(server, '/lists/$listId'), headers: _headers(apiToken))
        .timeout(timeout);
    _check(response);
  }

  /// Sends [push] and fetches what came after [since], in one call.
  Future<SyncPage> sync({
    required String server,
    required String listId,
    required String token,
    required int since,
    List<SealedRecord> push = const [],
  }) async {
    final response = await _http
        .post(
          _uri(server, '/lists/$listId/sync'),
          headers: _headers(token),
          body: jsonEncode({
            'since': since,
            'push': [
              for (final r in push)
                {'key': r.key, 'rev': r.rev, 'blob': r.blob},
            ],
          }),
        )
        .timeout(timeout);
    _check(response);
    final Object? json = jsonDecode(utf8.decode(response.bodyBytes));
    if (json is! Map) throw const FormatException('Not a sync answer');
    final list = json['records'];
    final records = <SealedRecord>[];
    var maxSeq = 0;
    if (list is List) {
      for (final r in list) {
        if (r is! Map) continue;
        final seq = jsonInt(r['seq'], 0);
        if (seq > maxSeq) maxSeq = seq;
        final key = r['key'];
        final blob = r['blob'];
        if (key is! String || blob is! String) continue;
        records.add(
          SealedRecord(key: key, rev: jsonInt(r['rev'], 0), blob: blob),
        );
      }
    }
    return SyncPage(
      head: jsonInt(json['head'], 0),
      records: records,
      maxSeq: maxSeq,
      more: jsonBool(json['more'], false),
    );
  }

  Map<String, String> _headers(String bearer) => {
    'Authorization': 'Bearer $bearer',
    'Content-Type': 'application/json',
  };

  void _check(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    String? code;
    try {
      final Object? json = jsonDecode(utf8.decode(response.bodyBytes));
      if (json is Map && json['code'] is String) code = json['code'] as String;
    } on FormatException {
      // No JSON body: the status has to do.
    }
    throw SyncApiException(response.statusCode, code: code);
  }
}
