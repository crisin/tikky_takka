import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The sync server (`/tikky/v1` of the backend) rebuilt in memory, with
/// the same rules: the higher `rev` wins, at the same `rev` the greater
/// blob, every accepted record gets the next `seq` of its list.
class FakeSyncServer {
  FakeSyncServer({this.apiToken = 'api-token', this.pageSize = 500});

  static const url = 'https://sync.test';

  final String apiToken;
  final int pageSize;

  /// List id -> its state.
  final lists = <String, FakeList>{};

  /// Every request the server saw, as `METHOD path`.
  final requests = <String>[];

  /// While set, no request gets through.
  bool offline = false;

  /// Answers every request with this status instead.
  int? failWith;

  late final http.Client client = MockClient(_handle);

  int get syncCalls =>
      requests.where((r) => r.startsWith('POST') && r.endsWith('/sync')).length;

  Future<http.Response> _handle(http.Request request) async {
    if (offline) throw http.ClientException('offline', request.url);
    requests.add('${request.method} ${request.url.path}');
    final fail = failWith;
    if (fail != null) return _json(fail, {'statusCode': fail});
    final parts = request.url.pathSegments;
    if (parts.length < 4 ||
        parts[0] != 'tikky' ||
        parts[1] != 'v1' ||
        parts[2] != 'lists') {
      return _json(404, {});
    }
    final listId = parts[3];
    final auth = request.headers['Authorization'] ?? '';
    final bearer = auth.startsWith('Bearer ') ? auth.substring(7) : '';

    if (parts.length == 5 && parts[4] == 'sync' && request.method == 'POST') {
      final list = lists[listId];
      final hash = [
        for (final b in const DartSha256().hashSync(utf8.encode(bearer)).bytes)
          b.toRadixString(16).padLeft(2, '0'),
      ].join();
      if (list == null || list.tokenHash != hash) return _json(401, {});
      final body = jsonDecode(request.body) as Map;
      final since = (body['since'] as int?) ?? 0;
      for (final r in (body['push'] as List? ?? const [])) {
        final key = r['key'] as String;
        final rev = r['rev'] as int;
        final blob = r['blob'] as String;
        final have = list.records[key];
        final wins =
            have == null ||
            rev > have.rev ||
            (rev == have.rev && blob.compareTo(have.blob) > 0);
        if (!wins) continue;
        list.records[key] = FakeRecord(key, rev, ++list.head, blob);
      }
      final rows = [
        for (final r in list.records.values)
          if (r.seq > since) r,
      ]..sort((a, b) => a.seq.compareTo(b.seq));
      return _json(200, {
        'head': list.head,
        'records': [
          for (final r in rows.take(pageSize))
            {'key': r.key, 'rev': r.rev, 'seq': r.seq, 'blob': r.blob},
        ],
        'more': rows.length > pageSize,
      });
    }

    if (bearer != apiToken) return _json(401, {});
    if (parts.length == 4 && request.method == 'PUT') {
      final hash = ((jsonDecode(request.body) as Map)['tokenHash'] as String)
          .toLowerCase();
      final existing = lists[listId];
      if (existing != null && existing.tokenHash != hash) {
        return _json(409, {'code': 'TIKKY_LIST_EXISTS'});
      }
      lists[listId] ??= FakeList(hash);
      return _json(200, {'id': listId, 'head': lists[listId]!.head});
    }
    if (parts.length == 4 && request.method == 'DELETE') {
      return lists.remove(listId) == null ? _json(404, {}) : _json(204, {});
    }
    return _json(404, {});
  }

  http.Response _json(int status, Object body) => http.Response(
    status == 204 ? '' : jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

class FakeList {
  FakeList(this.tokenHash);

  final String tokenHash;
  int head = 0;
  final records = <String, FakeRecord>{};
}

class FakeRecord {
  FakeRecord(this.key, this.rev, this.seq, this.blob);

  final String key;
  final int rev;
  final int seq;
  final String blob;
}
