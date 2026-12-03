import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tikky_takka/core/db/app_database.dart';

void main() {
  late Directory dir;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tikky_migration_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test(
    'version 2 gets the tables for shared sets and keeps its data',
    () async {
      final file = File(p.join(dir.path, 'db.sqlite'));

      // A database as version 2 left it: without the two tables.
      var db = AppDatabase(NativeDatabase(file));
      await db
          .into(db.entries)
          .insert(
            const EntryRow(
              id: 'e1',
              at: 5,
              personId: 'p',
              substanceId: 's',
              createdAt: 5,
              updatedAt: 5,
            ),
          );
      await db.customStatement('DROP TABLE sync_items');
      await db.customStatement('DROP TABLE shared_sets');
      await db.customStatement('PRAGMA user_version = 2');
      await db.close();

      db = AppDatabase(NativeDatabase(file));
      expect(await db.select(db.syncItems).get(), isEmpty);
      expect(await db.select(db.sharedSets).get(), isEmpty);
      expect((await db.select(db.entries).get()).single.id, 'e1');
      final indexes = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'index' "
            "AND tbl_name = 'sync_items'",
          )
          .get();
      expect(
        indexes.map((r) => r.read<String>('name')),
        containsAll(['idx_sync_items_ref', 'idx_sync_items_dirty']),
      );
      await db.close();
    },
  );
}
