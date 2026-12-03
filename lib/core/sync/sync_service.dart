import 'dart:async';

import 'package:http/http.dart' as http;

import '../clock.dart';
import '../repo/sync_repository.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';
import 'sync_invite.dart';
import 'sync_record.dart';

/// Why the last exchange with the server did not work.
enum SyncFailure {
  /// The server could not be reached.
  offline,

  /// The server does not know the list (any more) or refuses the token.
  rejected,

  /// The list holds as many records as the server allows.
  full,

  /// Anything else; the next try may work.
  failed,
}

/// Where the exchange of one shared set with its server stands.
final class SyncStatus {
  const SyncStatus({this.syncedAt, this.failure, this.busy = false});

  /// When the last exchange went through (UTC milliseconds); `null` when
  /// none has since the app started.
  final int? syncedAt;

  /// Why the last try failed; `null` when it went through.
  final SyncFailure? failure;

  /// An exchange is running right now.
  final bool busy;

  @override
  bool operator ==(Object other) =>
      other is SyncStatus &&
      other.syncedAt == syncedAt &&
      other.failure == failure &&
      other.busy == busy;

  @override
  int get hashCode => Object.hash(syncedAt, failure, busy);
}

/// The exchange of shared sets with their server: seals what waits here,
/// sends it, fetches what is new there and hands it to the repository,
/// which merges. When and how often is the [SyncRunner]'s business.
class SyncService {
  SyncService(this._repo, this._client);

  /// One call sends and fetches a page; this many in a row are plenty for
  /// any list the server allows.
  static const _maxRounds = 250;

  final SyncRepository _repo;
  final SyncClient _client;
  final _keys = <String, SyncKeys>{};
  final _running = <String, Future<void>>{};

  Future<SyncKeys> _keysOf(String setId, String secret) async =>
      _keys['$setId\n$secret'] ??= await SyncKeys.derive(
        setId: setId,
        secret: secret,
      );

  /// One exchange of [setId] with its server, until nothing waits on
  /// either side. Does nothing for a set without a server. Throws what
  /// went wrong; nothing is lost by that, the next exchange catches up.
  Future<void> syncSet(String setId) {
    final running = _running[setId];
    if (running != null) return running;
    // A block, not an arrow: returning the removed future from here would
    // make this future wait for itself.
    final run = _syncSet(setId).whenComplete(() {
      _running.remove(setId);
    });
    return _running[setId] = run;
  }

  Future<void> _syncSet(String setId) async {
    final shared = await _repo.getShared(setId);
    final server = shared?.serverUrl;
    if (shared == null || server == null) return;
    final keys = await _keysOf(setId, shared.secret);
    var since = shared.pulledSeq;
    var more = false;
    // Records too large for the server: they stay waiting, without
    // holding up the others.
    final tooLarge = <String>{};

    for (var round = 0; round < _maxRounds; round++) {
      final sent = <SyncRecord>[];
      final sealed = <SealedRecord>[];
      for (final record in await _repo.records(setId, onlyDirty: true)) {
        if (sealed.length == SyncClient.pageSize) break;
        if (tooLarge.contains(record.key)) continue;
        final blob = await keys.seal(record);
        if (blob == null) {
          tooLarge.add(record.key);
          continue;
        }
        sent.add(record);
        sealed.add(blob);
      }
      if (round > 0 && sealed.isEmpty && !more) break;

      final page = await _client.sync(
        server: server,
        listId: setId,
        token: keys.token,
        since: since,
        push: sealed,
      );
      if (page.head < since) {
        // The list was made anew on the server: it knows nothing of what
        // this device believes to have sent.
        await _repo.attachServer(setId, server);
        since = 0;
        more = true;
        continue;
      }
      final incoming = <SyncRecord>[];
      for (final blob in page.records) {
        final record = await keys.open(blob);
        if (record != null) incoming.add(record);
      }
      // Take in first, remember the place after: stopping in between
      // fetches the same page again, which changes nothing.
      await _repo.apply(setId, incoming);
      await _repo.markSent(setId, sent);
      if (page.maxSeq > since) {
        since = page.maxSeq;
        await _repo.setPulledSeq(setId, since);
      }
      more = page.more;
    }
  }

  /// Puts the shared set [setId] on [server]: creates its list there with
  /// the account behind [apiToken] and connects the set to it. Doing it
  /// again changes nothing (and brings back a list the server dropped).
  Future<void> publish({
    required String setId,
    required String server,
    required String apiToken,
  }) async {
    final shared = await _repo.getShared(setId);
    if (shared == null) throw StateError('Set $setId is not shared');
    final keys = await _keysOf(setId, shared.secret);
    await _client.createList(
      server: server,
      apiToken: apiToken,
      listId: setId,
      tokenHash: keys.tokenHash,
    );
    if (shared.serverUrl != server) await _repo.attachServer(setId, server);
  }

  /// Everything the server holds for [invite], to look at before joining.
  Future<List<SyncRecord>> fetch(SyncInvite invite) async {
    final keys = await _keysOf(invite.setId, invite.secret);
    final records = <SyncRecord>[];
    var since = 0;
    for (var round = 0; round < _maxRounds; round++) {
      final page = await _client.sync(
        server: invite.serverUrl,
        listId: invite.setId,
        token: keys.token,
        since: since,
      );
      for (final blob in page.records) {
        final record = await keys.open(blob);
        if (record != null) records.add(record);
      }
      if (!page.more || page.maxSeq <= since) break;
      since = page.maxSeq;
    }
    return records;
  }

  /// What [error], thrown by one of the calls above, means for the user.
  static SyncFailure failureOf(Object error) {
    if (error is SyncApiException) {
      if (error.unauthorized) return SyncFailure.rejected;
      if (error.code == 'TIKKY_LIST_FULL') return SyncFailure.full;
      return SyncFailure.failed;
    }
    if (error is http.ClientException || error is TimeoutException) {
      return SyncFailure.offline;
    }
    return SyncFailure.failed;
  }
}

/// Decides when shared sets are exchanged with their server:
///
/// * [debounce] after a change on this device,
/// * when the app comes to the front ([foreground]),
/// * every [poll] while a shared set is open ([openSetId]).
///
/// After a failure the next try waits longer each time, up to [maxWait].
/// Nothing here is in the way of entering: it only reads what the
/// repositories have written already.
class SyncRunner {
  SyncRunner(
    this._service,
    this._repo,
    this._clock, {
    this.debounce = const Duration(seconds: 2),
    this.poll = const Duration(seconds: 10),
    this.maxWait = const Duration(minutes: 5),
  });

  final SyncService _service;
  final SyncRepository _repo;
  final Clock _clock;
  final Duration debounce;
  final Duration poll;
  final Duration maxWait;

  final _status = <String, SyncStatus>{};
  final _changes = StreamController<Map<String, SyncStatus>>.broadcast();

  /// The sets that have a server.
  final _servers = <String>{};
  final _pending = <String, int>{};
  final _debounces = <String, Timer>{};
  final _retries = <String, Timer>{};
  final _failures = <String, int>{};
  final _running = <String>{};
  final _again = <String>{};
  StreamSubscription<List<SharedSet>>? _sharedSub;
  StreamSubscription<Map<String, int>>? _pendingSub;
  Timer? _pollTimer;
  String? _openSetId;
  bool _foreground = true;
  bool _disposed = false;

  /// The state per shared set that has a server.
  Map<String, SyncStatus> get statuses => Map.unmodifiable(_status);

  /// [statuses] now and after every change.
  Stream<Map<String, SyncStatus>> watch() =>
      Stream<Map<String, SyncStatus>>.multi((controller) {
        controller.add(statuses);
        final sub = _changes.stream.listen(controller.add);
        controller.onCancel = sub.cancel;
      });

  void start() {
    _sharedSub ??= _repo.watchAllShared().listen(_onShared, onError: (_) {});
    _pendingSub ??= _repo.watchPendingCounts().listen(
      _onPending,
      onError: (_) {},
    );
  }

  /// The set on screen; only that one is asked for news all the time.
  set openSetId(String? setId) {
    if (_openSetId == setId) return;
    _openSetId = setId;
    _updatePoll();
  }

  /// Whether the app is in front. Coming to the front exchanges at once.
  set foreground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    if (value) {
      _servers.forEach(syncNow);
    } else {
      for (final timer in _retries.values) {
        timer.cancel();
      }
      _retries.clear();
    }
    _updatePoll();
  }

  /// Exchanges [setId] now, whatever the last tries did.
  Future<void> syncNow(String setId) async {
    _failures.remove(setId);
    _retries.remove(setId)?.cancel();
    await _run(setId);
  }

  void dispose() {
    _disposed = true;
    unawaited(_sharedSub?.cancel());
    unawaited(_pendingSub?.cancel());
    _pollTimer?.cancel();
    for (final timer in [..._debounces.values, ..._retries.values]) {
      timer.cancel();
    }
    unawaited(_changes.close());
  }

  void _onShared(List<SharedSet> shared) {
    if (_disposed) return;
    final now = {
      for (final s in shared)
        if (s.serverUrl != null) s.setId,
    };
    for (final gone in _servers.difference(now)) {
      _debounces.remove(gone)?.cancel();
      _retries.remove(gone)?.cancel();
      _failures.remove(gone);
      _pending.remove(gone);
      _status.remove(gone);
    }
    final added = now.difference(_servers);
    _servers
      ..clear()
      ..addAll(now);
    _emit();
    _updatePoll();
    if (_foreground) added.forEach(_run);
  }

  void _onPending(Map<String, int> counts) {
    if (_disposed) return;
    for (final setId in _servers) {
      final count = counts[setId] ?? 0;
      if (count > 0 && count != _pending[setId]) {
        _debounces[setId]?.cancel();
        _debounces[setId] = Timer(debounce, () {
          _debounces.remove(setId);
          // A try that is waiting its turn takes these along.
          if (!_retries.containsKey(setId)) unawaited(_run(setId));
        });
      }
    }
    _pending
      ..clear()
      ..addAll(counts);
  }

  void _updatePoll() {
    final wanted = _foreground && _servers.contains(_openSetId) && !_disposed;
    if (!wanted) {
      _pollTimer?.cancel();
      _pollTimer = null;
      return;
    }
    _pollTimer ??= Timer.periodic(poll, (_) {
      final setId = _openSetId;
      if (setId == null || _retries.containsKey(setId)) return;
      unawaited(_run(setId));
    });
  }

  Future<void> _run(String setId) async {
    if (_disposed || !_servers.contains(setId)) return;
    if (!_running.add(setId)) {
      _again.add(setId);
      return;
    }
    _set(setId, busy: true);
    SyncFailure? failure;
    try {
      await _service.syncSet(setId);
    } catch (error) {
      failure = SyncService.failureOf(error);
    }
    _running.remove(setId);
    if (_disposed || !_servers.contains(setId)) return;
    if (failure == null) {
      _failures.remove(setId);
      _status[setId] = SyncStatus(syncedAt: _clock.nowMs());
      _emit();
      if (_again.remove(setId)) unawaited(_run(setId));
      return;
    }
    _again.remove(setId);
    _status[setId] = SyncStatus(
      syncedAt: _status[setId]?.syncedAt,
      failure: failure,
    );
    _emit();
    if (!_foreground) return;
    final tries = (_failures[setId] ?? 0) + 1;
    _failures[setId] = tries;
    // A list the server does not know will not appear by asking often.
    var wait = failure == SyncFailure.rejected || tries > 6
        ? maxWait
        : poll * (1 << (tries - 1));
    if (wait > maxWait) wait = maxWait;
    _retries[setId]?.cancel();
    _retries[setId] = Timer(wait, () {
      _retries.remove(setId);
      unawaited(_run(setId));
    });
  }

  void _set(String setId, {required bool busy}) {
    final current = _status[setId] ?? const SyncStatus();
    _status[setId] = SyncStatus(
      syncedAt: current.syncedAt,
      failure: current.failure,
      busy: busy,
    );
    _emit();
  }

  void _emit() {
    if (!_changes.isClosed) _changes.add(statuses);
  }
}
