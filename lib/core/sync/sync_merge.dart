import 'sync_record.dart';

/// Which of two states of the same thing is the one to keep.
///
/// Positive: [a] wins. Negative: [b] wins. Zero: they are the same state.
///
/// 1. The later `updatedAt` wins.
/// 2. At the same instant a living state wins over a deleted one (rather
///    twice than not at all).
/// 3. At the same instant and both alive (or both deleted), the content
///    decides, by plain string order. That says nothing about which one is
///    "right"; it only makes every device pick the same one, whatever
///    order the records arrive in.
///
/// The writing device does not take part: two devices that hold the same
/// content must agree without knowing who wrote it.
int syncCompare(SyncRecord a, SyncRecord b) {
  final byTime = a.updatedAt.compareTo(b.updatedAt);
  if (byTime != 0) return byTime;
  if (a.deleted != b.deleted) return a.deleted ? -1 : 1;
  if (a.deleted) return 0;
  return a.canonicalData.compareTo(b.canonicalData);
}

/// What to do with an incoming record.
enum SyncVerdict {
  /// The incoming record replaces what is here.
  take,

  /// What is here is the same state or a newer one.
  keep,

  /// Both were written at the same instant and what is here wins: write
  /// it again one millisecond later, so that a store that cannot read the
  /// content (the server) also ends up with it.
  restamp,
}

/// Decides between the state held here ([current], `null` when unknown)
/// and an [incoming] one.
SyncVerdict syncDecide(SyncRecord? current, SyncRecord incoming) {
  if (current == null) return SyncVerdict.take;
  final order = syncCompare(incoming, current);
  if (order > 0) return SyncVerdict.take;
  if (order == 0) return SyncVerdict.keep;
  return incoming.updatedAt == current.updatedAt
      ? SyncVerdict.restamp
      : SyncVerdict.keep;
}

/// Merges any number of record lists into one state per record key.
///
/// The result does not depend on the order of the lists or of the records
/// in them, and merging a list twice changes nothing.
Map<String, SyncRecord> mergeRecords(Iterable<Iterable<SyncRecord>> lists) {
  final result = <String, SyncRecord>{};
  for (final list in lists) {
    for (final record in list) {
      final current = result[record.key];
      if (current == null || syncCompare(record, current) > 0) {
        result[record.key] = record;
      }
    }
  }
  return result;
}
