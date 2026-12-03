import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/repo/repo.dart';
import '../../core/services/export_service.dart';
import '../../core/sync/sync_file.dart';
import '../../l10n/strings.dart';

/// The shared sets of this device by set id.
final sharedSetsProvider = StreamProvider<Map<String, SharedSet>>(
  (ref) => ref
      .watch(syncRepositoryProvider)
      .watchAllShared()
      .map((list) => {for (final s in list) s.setId: s}),
);

final setExchangeProvider = Provider<SetExchange>(
  (ref) => SetExchange(ref.watch(syncRepositoryProvider)),
);

/// A set file that was read but not taken in yet.
final class ReadSetFile {
  const ReadSetFile({
    required this.file,
    required this.name,
    required this.known,
    required this.sameNamed,
    this.fromLink = false,
  });

  final SyncFile file;

  /// The name of the set: from the file, or the fallback.
  final String name;

  /// This device shares the set already: taking the file in merges.
  final bool known;

  /// Persons and things here that carry a name from the file.
  final List<SameNamed> sameNamed;

  /// Fetched from the server with an invitation link, not read from a file.
  final bool fromLink;
}

/// Sharing a set by file: writes the file, reads one, takes it in. No
/// plugin work in here; handing the file over is the export service's.
class SetExchange {
  SetExchange(this._sync);

  final SyncRepository _sync;

  /// The whole state of the shared set [setId] as a file.
  Future<ExportFile> buildFile(String setId) async {
    final shared = await _sync.getShared(setId);
    if (shared == null) throw StateError('Set $setId is not shared');
    final file = SyncFile(
      setId: setId,
      secret: shared.secret,
      serverUrl: shared.serverUrl,
      records: await _sync.records(setId),
    );
    return ExportFile(
      fileName: SyncFile.fileName(
        file.setName ?? Strings.sharedSetFallbackName,
      ),
      // No type of its own is registered anywhere: plain bytes pass every
      // share target.
      mimeType: 'application/octet-stream',
      bytes: utf8.encode(file.encode()),
    );
  }

  /// Reads [source] and looks at what taking it in would meet here.
  /// Writes nothing. Throws [FormatException] for anything but a set file.
  Future<ReadSetFile> read(String source) async =>
      inspect(SyncFile.decode(source));

  /// Looks at what taking [file] in would meet here. Writes nothing.
  Future<ReadSetFile> inspect(SyncFile file, {bool fromLink = false}) async {
    return ReadSetFile(
      file: file,
      name: file.setName ?? Strings.sharedSetFallbackName,
      known: await _sync.getShared(file.setId) != null,
      sameNamed: await _sync.sameNamedIn(file.records),
      fromLink: fromLink,
    );
  }

  /// Takes [read] in: joins the set or merges into it. Each of [same] is
  /// answered with "the same": the local one moves over to the shared one.
  Future<SyncApplyReport> take(
    ReadSetFile read, {
    Iterable<SameNamed> same = const [],
  }) async {
    final report = await _sync.join(
      setId: read.file.setId,
      secret: read.file.secret,
      serverUrl: read.file.serverUrl,
      records: read.file.records,
    );
    for (final s in same) {
      await _sync.adopt(
        localId: s.localId,
        sharedId: s.sharedId,
        person: s.person,
      );
    }
    return report;
  }
}
