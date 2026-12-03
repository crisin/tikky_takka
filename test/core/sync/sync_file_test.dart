import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/core/sync/sync_file.dart';
import 'package:tikky_takka/core/sync/sync_record.dart';

void main() {
  const records = [
    SyncRecord(kind: SyncKind.set, id: 's1', updatedAt: 5, data: {'name': 'A'}),
    SyncRecord(
      kind: SyncKind.entry,
      id: 'e1',
      updatedAt: 7,
      device: 'd',
      data: {'at': 7, 'personId': 'p', 'substanceId': 't'},
    ),
    SyncRecord(kind: SyncKind.entry, id: 'e2', updatedAt: 9, deleted: true),
  ];

  test('a file comes back as it was written', () {
    const file = SyncFile(
      setId: 's1',
      secret: 'geheim',
      serverUrl: 'https://example.org',
      records: records,
    );
    final back = SyncFile.decode(file.encode());
    expect(back.setId, 's1');
    expect(back.secret, 'geheim');
    expect(back.serverUrl, 'https://example.org');
    expect(back.records, records);
    expect(back.setName, 'A');
    // The deleted entry travels along but is not counted.
    expect(back.entryCount, 1);
  });

  test('no server is no server, and a byte order mark does not matter', () {
    const file = SyncFile(setId: 's1', secret: 'x', records: []);
    final back = SyncFile.decode(
      '${String.fromCharCode(0xFEFF)}${file.encode()}',
    );
    expect(back.serverUrl, isNull);
    expect(back.records, isEmpty);
    expect(back.setName, isNull);
  });

  test('records of an unknown kind stay, broken ones are left out', () {
    final source = jsonEncode({
      'format': SyncFile.format,
      'version': 7,
      'set': {'id': 's1', 'secret': 'x'},
      'records': [
        {'kind': 'track', 'id': 't1', 'updatedAt': 3},
        'nonsense',
        {'kind': 'entry'},
      ],
    });
    final back = SyncFile.decode(source);
    expect([for (final r in back.records) r.key], ['track:t1']);
  });

  test('anything else is refused', () {
    void refused(String source) =>
        expect(() => SyncFile.decode(source), throwsFormatException);
    refused('');
    refused('not json');
    refused('[]');
    // A backup of the app.
    refused(jsonEncode({'schemaVersion': 3, 'sets': <Object>[]}));
    refused(jsonEncode({'format': SyncFile.format, 'records': <Object>[]}));
    refused(
      jsonEncode({
        'format': SyncFile.format,
        'set': {'id': 's1', 'secret': ''},
      }),
    );
  });

  test('the file is named after the set', () {
    expect(SyncFile.fileName('Festival'), 'Festival.tikky');
    expect(SyncFile.fileName('  Küche / Hof: 2  '), 'Küche Hof 2.tikky');
    expect(SyncFile.fileName('???'), 'Set.tikky');
    expect(SyncFile.fileName('..'), 'Set.tikky');
  });
}
