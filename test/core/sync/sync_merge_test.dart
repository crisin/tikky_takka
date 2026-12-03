import 'package:flutter_test/flutter_test.dart';
import 'package:tikky_takka/core/sync/sync_merge.dart';
import 'package:tikky_takka/core/sync/sync_record.dart';

SyncRecord _r(
  String id,
  int at, {
  String name = 'x',
  bool deleted = false,
  String device = 'a',
}) => SyncRecord(
  kind: SyncKind.person,
  id: id,
  updatedAt: at,
  device: device,
  deleted: deleted,
  data: deleted ? const {} : {'name': name},
);

void main() {
  test('a record survives JSON', () {
    final record = SyncRecord(
      kind: SyncKind.entry,
      id: 'e1',
      updatedAt: 42,
      device: 'dev',
      data: const {
        'at': 7,
        'amount': null,
        'extra': {'b': 1, 'a': 2},
      },
    );
    expect(SyncRecord.fromJson(record.toJson()), record);
    expect(record.toJson()['v'], SyncRecord.version);
    expect(record.key, 'entry:e1');
  });

  test('canonical JSON does not depend on key order', () {
    expect(
      canonicalJson({
        'b': 1,
        'a': [
          {'d': 1, 'c': 2},
        ],
      }),
      canonicalJson({
        'a': [
          {'c': 2, 'd': 1},
        ],
        'b': 1,
      }),
    );
  });

  test('scene item ids', () {
    expect(sceneItemId('x', person: true), 'p:x');
    expect(parseSceneItemId('t:abc'), (refId: 'abc', person: false));
    expect(parseSceneItemId('abc'), isNull);
  });

  test('the later state wins, whoever wrote it', () {
    expect(syncCompare(_r('p', 2), _r('p', 1)), greaterThan(0));
    expect(syncCompare(_r('p', 1, device: 'z'), _r('p', 2)), lessThan(0));
    expect(syncCompare(_r('p', 2, deleted: true), _r('p', 1)), greaterThan(0));
  });

  test('same instant: alive beats deleted, then the content decides', () {
    expect(syncCompare(_r('p', 1), _r('p', 1, deleted: true)), greaterThan(0));
    expect(
      syncCompare(_r('p', 1, name: 'b'), _r('p', 1, name: 'a')),
      greaterThan(0),
    );
    // Same content from two devices is the same state.
    expect(syncCompare(_r('p', 1, device: 'a'), _r('p', 1, device: 'b')), 0);
  });

  test('decide: take, keep, restamp', () {
    expect(syncDecide(null, _r('p', 1)), SyncVerdict.take);
    expect(syncDecide(_r('p', 1), _r('p', 2)), SyncVerdict.take);
    expect(syncDecide(_r('p', 2), _r('p', 1)), SyncVerdict.keep);
    expect(syncDecide(_r('p', 1), _r('p', 1)), SyncVerdict.keep);
    expect(
      syncDecide(_r('p', 1, name: 'b'), _r('p', 1, name: 'a')),
      SyncVerdict.restamp,
    );
    expect(
      syncDecide(_r('p', 1, name: 'a'), _r('p', 1, name: 'b')),
      SyncVerdict.take,
    );
  });

  test('merging: order does not matter, twice changes nothing', () {
    final a = [_r('p1', 1, name: 'alt'), _r('p2', 5), _r('p3', 3)];
    final b = [
      _r('p1', 2, name: 'neu'),
      _r('p2', 4, deleted: true),
      _r('p3', 3, deleted: true),
    ];
    final c = [_r('p4', 1), _r('p1', 2, name: 'anders')];

    final expected = mergeRecords([a, b, c]);
    expect(expected['person:p1']!.data['name'], 'neu');
    expect(expected['person:p2']!.deleted, isFalse);
    expect(expected['person:p3']!.deleted, isFalse);
    expect(expected.length, 4);

    for (final order in [
      [a, c, b],
      [b, a, c],
      [b, c, a],
      [c, a, b],
      [c, b, a],
      [a, b, c, a, b, c],
      [expected.values, c, a],
    ]) {
      expect(mergeRecords(order), expected);
    }
  });

  test('delete, then undo: the later one stands', () {
    final merged = mergeRecords([
      [_r('p', 3)],
      [_r('p', 2, deleted: true)],
      [_r('p', 1)],
    ]);
    expect(merged['person:p']!.deleted, isFalse);
    expect(merged['person:p']!.updatedAt, 3);
  });
}
