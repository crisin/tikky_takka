import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../clock.dart';
import '../domain/domain.dart';
import '../repo/providers.dart';
import 'sync_client.dart';
import 'sync_service.dart';

/// The HTTP client of the sync server. Tests put a fake one here.
final syncHttpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

final syncServiceProvider = Provider<SyncService>(
  (ref) => SyncService(
    ref.watch(syncRepositoryProvider),
    SyncClient(ref.watch(syncHttpClientProvider)),
  ),
);

/// Keeps shared sets in step with their server while the app runs. Kept
/// alive by the app shell; with no set on a server it does nothing.
final syncRunnerProvider = Provider<SyncRunner>((ref) {
  final runner = SyncRunner(
    ref.watch(syncServiceProvider),
    ref.watch(syncRepositoryProvider),
    ref.watch(clockProvider),
  )..start();
  ref.listen<TrackSet?>(
    activeSetProvider,
    (_, set) => runner.openSetId = set?.id,
    fireImmediately: true,
  );
  ref.onDispose(runner.dispose);
  return runner;
});

/// Where the exchange with the server stands, per shared set.
final syncStatusesProvider = StreamProvider<Map<String, SyncStatus>>(
  (ref) => ref.watch(syncRunnerProvider).watch(),
);
