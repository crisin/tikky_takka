import 'dart:convert';

import '../domain/json_utils.dart';
import 'sync_record.dart';

/// A shared set as a file (`<name>.tikky`): the way of exchange without a
/// network, and an invitation at the same time.
///
/// Always the whole state of the set, deletions included, never a part of
/// it: taking the same file in twice changes nothing.
///
/// The file is plain JSON and not encrypted. It carries the [secret].
final class SyncFile {
  const SyncFile({
    required this.setId,
    required this.secret,
    required this.records,
    this.serverUrl,
  });

  /// Reads a file. Throws [FormatException] when [source] is not a set
  /// file. Records of an unknown kind are kept: taking them in skips them.
  factory SyncFile.decode(String source) {
    // A byte order mark in front would stop the parser.
    final Object? json = jsonDecode(
      source.startsWith(_bom) ? source.substring(1) : source,
    );
    if (json is! Map || json['format'] != format) {
      throw const FormatException('Not a Tikky Takka set file');
    }
    final set = json['set'];
    final setId = set is Map ? jsonString(set['id'], '') : '';
    final secret = set is Map ? jsonString(set['secret'], '') : '';
    if (setId.isEmpty || secret.isEmpty) {
      throw const FormatException('Set file without set id or secret');
    }
    final server = set is Map ? jsonString(set['server'], '') : '';
    final list = json['records'];
    return SyncFile(
      setId: setId,
      secret: secret,
      serverUrl: server.isEmpty ? null : server,
      records: [
        if (list is List)
          for (final r in list)
            if (r is Map && r['kind'] is String && r['id'] is String)
              SyncRecord.fromJson(r.cast<String, Object?>()),
      ],
    );
  }

  static final _bom = String.fromCharCode(0xFEFF);

  /// Marks the file as a set file (a backup has no such field).
  static const format = 'tikky-set';

  /// Version of the file format.
  static const int version = 1;

  static const extension = 'tikky';

  final String setId;

  /// The invite secret: who has it can read and write the set.
  final String secret;

  /// `null` = shared by file only.
  final String? serverUrl;
  final List<SyncRecord> records;

  /// The name of the set as the file has it, or `null`.
  String? get setName {
    for (final r in records) {
      if (r.kind == SyncKind.set && r.id == setId && !r.deleted) {
        final name = jsonString(r.data['name'], '').trim();
        if (name.isNotEmpty) return name;
      }
    }
    return null;
  }

  /// How many entries the file holds (deleted ones not counted).
  int get entryCount => [
    for (final r in records)
      if (r.kind == SyncKind.entry && !r.deleted) r,
  ].length;

  String encode() => jsonEncode({
    'format': format,
    'version': version,
    'set': {'id': setId, 'secret': secret, 'server': serverUrl},
    'records': [for (final r in records) r.toJson()],
  });

  /// `Festival.tikky`: [name] without what a file system does not take.
  static String fileName(String name) {
    final clean = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final base = clean.isEmpty || clean.replaceAll('.', '').isEmpty
        ? 'Set'
        : clean;
    return '$base.$extension';
  }
}
