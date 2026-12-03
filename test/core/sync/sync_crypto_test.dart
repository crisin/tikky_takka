import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/core/sync/sync_crypto.dart';
import 'package:tikky_takka/core/sync/sync_invite.dart';
import 'package:tikky_takka/core/sync/sync_record.dart';

const _setId = '6f1c2f0e-8a57-4d0b-9c35-0c2a51a0d111';
final _secret = base64Url
    .encode(List.generate(32, (i) => i))
    .replaceAll('=', '');

SyncRecord _entry({int updatedAt = 1764790000000, String note = ''}) =>
    SyncRecord(
      kind: SyncKind.entry,
      id: 'e1',
      updatedAt: updatedAt,
      device: 'dev-a',
      data: {'at': 5, 'personId': 'p1', 'substanceId': 't1', 'note': note},
    );

void main() {
  late SyncKeys keys;

  setUp(() async {
    keys = await SyncKeys.derive(setId: _setId, secret: _secret);
  });

  group('SyncKeys', () {
    test('a sealed record opens again as the same record', () async {
      final record = _entry(note: 'Grüße, „so“');
      final sealed = (await keys.seal(record))!;

      expect(sealed.rev, record.updatedAt);
      expect(await keys.open(sealed), record);
    });

    test('the server sees neither kind, id nor content', () async {
      final sealed = (await keys.seal(_entry(note: 'geheim')))!;

      expect(sealed.key, matches(RegExp(r'^[A-Za-z0-9_-]{1,64}$')));
      expect(sealed.key, isNot(contains('e1')));
      final raw = latin1.decode(base64.decode(sealed.blob));
      expect(raw, isNot(contains('geheim')));
      expect(raw, isNot(contains('entry')));
    });

    test('the same state gives the same blob, another state another', () async {
      final a = (await keys.seal(_entry()))!;
      final b = (await keys.seal(_entry()))!;
      final c = (await keys.seal(_entry(note: 'x')))!;

      expect(a.blob, b.blob);
      expect(a.key, c.key);
      expect(a.blob, isNot(c.blob));
    });

    test('token and hash follow from the secret alone', () async {
      final again = await SyncKeys.derive(setId: _setId, secret: _secret);
      final other = await SyncKeys.derive(setId: _setId, secret: '${_secret}x');

      expect(again.token, keys.token);
      expect(keys.tokenHash, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(other.token, isNot(keys.token));
      expect(keys.token, isNot(contains(_secret)));
    });

    test('another secret does not open it', () async {
      final other = await SyncKeys.derive(setId: _setId, secret: '${_secret}x');
      final sealed = (await keys.seal(_entry()))!;

      expect(await other.open(sealed), isNull);
    });

    test('a blob under another name or state is refused', () async {
      final sealed = (await keys.seal(_entry()))!;

      expect(
        await keys.open(
          SealedRecord(key: sealed.key, rev: sealed.rev + 1, blob: sealed.blob),
        ),
        isNull,
      );
      expect(
        await keys.open(
          SealedRecord(
            key: await keys.nameOf('entry:e2'),
            rev: sealed.rev,
            blob: sealed.blob,
          ),
        ),
        isNull,
      );
      expect(
        await keys.open(
          SealedRecord(key: sealed.key, rev: sealed.rev, blob: 'AAAA'),
        ),
        isNull,
      );
      expect(
        await keys.open(
          SealedRecord(key: sealed.key, rev: sealed.rev, blob: 'kein base64!'),
        ),
        isNull,
      );
    });

    test('a record too large for the server is not sealed', () async {
      expect(await keys.seal(_entry(note: 'x' * 7000)), isNull);
      final fits = (await keys.seal(_entry(note: 'x' * 5000)))!;
      expect(fits.blob.length, lessThanOrEqualTo(SyncKeys.maxBlobLength));
    });
  });

  group('SyncInvite', () {
    const invite = SyncInvite(
      setId: _setId,
      secret: 'abcdefghijklmnopqrstuvwxyz0123456789-_ABCDEFG',
      serverUrl: 'https://sync.example.org',
    );

    test('a link reads back as the same invitation', () {
      final link = invite.link('https://app.example.org/tikky/');
      final read = SyncInvite.parse(link)!;

      expect(link, startsWith('https://app.example.org/tikky/#join='));
      expect(read.setId, invite.setId);
      expect(read.secret, invite.secret);
      expect(read.serverUrl, invite.serverUrl);
    });

    test('reads the bare part and ignores what follows the link', () {
      final link = invite.link('https://app.example.org/');
      final bare = link.substring(link.indexOf('join='));

      expect(SyncInvite.parse(bare)?.setId, _setId);
      expect(
        SyncInvite.parse('Komm dazu: $link\nbis gleich')?.serverUrl,
        invite.serverUrl,
      );
    });

    test('anything else is no invitation', () {
      expect(SyncInvite.parse(''), isNull);
      expect(SyncInvite.parse('https://app.example.org/'), isNull);
      expect(SyncInvite.parse('#join=nur-eine-id'), isNull);
      expect(
        SyncInvite.parse('#join=$_setId.kurz.https%3A%2F%2Fx.org'),
        isNull,
      );
      expect(SyncInvite.parse('#join=$_setId.${invite.secret}.'), isNull);
    });

    test('server addresses are stored in one form', () {
      expect(
        normalizeServerUrl(' sync.example.org/ '),
        'https://sync.example.org',
      );
      expect(
        normalizeServerUrl('http://localhost:3001'),
        'http://localhost:3001',
      );
      expect(normalizeServerUrl('https://a.org/api//'), 'https://a.org/api');
      expect(normalizeServerUrl(''), isNull);
      expect(normalizeServerUrl('ftp://a.org'), isNull);
      expect(normalizeServerUrl('https://a.org/?x=1'), isNull);
    });
  });
}
