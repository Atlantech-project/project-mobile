import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/field_task.dart';
import '../models/outbox_event.dart';
import '../router/session_state.dart';
import '../storage/outbox_store.dart';
import '../utils/uuid_v4.dart';
import 'event_sender.dart';
import 'outbox_counters.dart';

/// The Outbox sync engine (MB-F4A, FR-MB-02/03, CT-07).
///
/// - [enqueue] saves an event as PENDING with a new UUID v4
///   `client_event_id` and `reported_at`, then starts a cycle when online
///   (DEC-41).
/// - [syncNow] runs one sync cycle: it checks the server first (backoff
///   2 s doubling, max 60 s, [maxConnectionTries] tries), then sends the
///   signed-in user's PENDING events in Outbox order, [EventSender.maxBatch]
///   per request. A transport failure puts the batch back to PENDING (same
///   `client_event_id`) and ends the cycle. A REJECTED event does not stop
///   the ones after it.
/// - Only one cycle runs at a time. A trigger during a cycle runs one more
///   cycle after it, unless the cycle ended on a failure.
/// - Never sends while signed out, expired, disabled, revoked, or while an
///   update or a password change is required. Never sends, deletes or
///   reassigns another user's events.
class SyncEngine {
  SyncEngine({
    required OutboxStore store,
    required SessionState session,
    required EventSender sender,
    required Future<bool> Function() checkConnection,
    required bool Function() isOnline,
    required SyncSource Function() syncSource,
    Future<void> Function(Duration)? delay,
    DateTime Function()? clock,
    String Function()? newEventId,
  }) : _store = store,
       _session = session,
       _sender = sender,
       _checkConnection = checkConnection,
       _isOnline = isOnline,
       _syncSource = syncSource,
       _delay = delay ?? Future<void>.delayed,
       _clock = clock ?? DateTime.now,
       _newEventId = newEventId ?? uuidV4 {
    _storeSub = _store.changes.listen((_) => _emitCounters());
    _session.addListener(_emitCounters);
  }

  /// DONE and REJECTED events older than this are deleted (FR-MB-02).
  static const Duration retention = Duration(days: 30);

  /// Connection checks before a cycle gives up (FR-MB-03).
  static const int maxConnectionTries = 5;

  static const Duration _firstBackoff = Duration(seconds: 2);
  static const Duration _maxBackoff = Duration(seconds: 60);

  final OutboxStore _store;
  final SessionState _session;
  final EventSender _sender;
  final Future<bool> Function() _checkConnection;
  final bool Function() _isOnline;
  final SyncSource Function() _syncSource;
  final Future<void> Function(Duration) _delay;
  final DateTime Function() _clock;
  final String Function() _newEventId;

  late final StreamSubscription<void> _storeSub;
  StreamSubscription<bool>? _connectionSub;
  final _counters = StreamController<OutboxCounters>.broadcast();
  OutboxCounters _lastCounters = OutboxCounters.empty;

  Future<void>? _running;
  bool _rerun = false;

  /// The wait before connection check number `retry + 2`: 2, 4, 8, 16, 32,
  /// then 60 s.
  static Duration backoffDelay(int retry) {
    final seconds = _firstBackoff.inSeconds << retry.clamp(0, 30);
    return seconds >= _maxBackoff.inSeconds
        ? _maxBackoff
        : Duration(seconds: seconds);
  }

  // ---- counters ------------------------------------------------------------

  /// The signed-in user's counters now (empty when signed out).
  OutboxCounters get counters => OutboxCounters.of(_userEvents());

  /// [counters] now, then every time they change.
  Stream<OutboxCounters> watchCounters() async* {
    yield counters;
    yield* _counters.stream;
  }

  void _emitCounters() {
    if (_counters.isClosed) return;
    final next = counters;
    if (next == _lastCounters) return;
    _lastCounters = next;
    _counters.add(next);
  }

  List<OutboxEvent> _userEvents() {
    final userId = _session.user?.userId;
    if (userId == null) return const [];
    return [
      for (final e in _store.events)
        if (e.userId == userId) e,
    ];
  }

  // ---- triggers ------------------------------------------------------------

  /// Starts a cycle each time [online] gives `true`. Fed with every
  /// connection check (`ConnectionCubit.checks`), so it covers the change to
  /// online and retries PENDING events every 30 s while online. A cycle with
  /// nothing to send, or with a sender that is not available, does nothing.
  void watchConnection(Stream<bool> online) {
    unawaited(_connectionSub?.cancel());
    _connectionSub = online.listen((value) {
      if (value) unawaited(syncNow());
    });
  }

  // ---- enqueue -------------------------------------------------------------

  /// Saves an event for [task] from the signed-in user. Returns null when
  /// nobody is signed in. Starts a cycle right away when online (DEC-41).
  Future<OutboxEvent?> enqueue({
    required FieldTask task,
    required OutboxEventType type,
    TaskStatus? newStatus,
  }) async {
    final user = _session.user;
    if (user == null) return null;
    final event = OutboxEvent(
      clientEventId: _newEventId(),
      type: type,
      payload: switch (type) {
        OutboxEventType.statusUpdate => {
          'plan_component_id': task.id,
          'new_status': newStatus?.code,
        },
        OutboxEventType.acknowledge => {'notification_id': task.notificationId},
      },
      syncSource: _syncSource(),
      taskId: task.id,
      taskReference: task.reference,
      planReference: task.planReference,
      vesselName: task.vesselName,
      terminal: task.terminal,
      berth: task.berth,
      newStatus: newStatus,
      reportedAt: _clock().toUtc(),
      userId: user.userId,
      username: user.username,
    );
    await _store.add(event);
    if (_isOnline()) unawaited(syncNow());
    return event;
  }

  // ---- start-up ------------------------------------------------------------

  /// Puts events left in SENDING (the app stopped mid-request) back to
  /// PENDING. The re-send keeps their `client_event_id`, so the server
  /// answers DUPLICATE if it applied them. Call once at app start.
  Future<void> recoverOnStart() => _store.updateAll([
    for (final e in _store.events)
      if (e.status == OutboxStatus.sending)
        e.copyWith(status: OutboxStatus.pending, lastAttemptFailed: true),
  ]);

  /// Deletes DONE and REJECTED events answered more than [retention] ago.
  /// PENDING and SENDING events are never deleted.
  Future<void> purge([DateTime? now]) {
    final cutoff = (now ?? _clock()).toUtc().subtract(retention);
    return _store.removeWhere((e) {
      final DateTime? at;
      switch (e.status) {
        case OutboxStatus.done:
          at = e.acceptedAt;
        case OutboxStatus.rejected:
          at = e.rejectedAt;
        case OutboxStatus.pending || OutboxStatus.sending:
          return false;
      }
      // REJECTED records from before MB-F4A have no answer time.
      final answered = at ?? e.dispatchedAt ?? e.reportedAt;
      return answered.isBefore(cutoff);
    });
  }

  // ---- sync cycle ----------------------------------------------------------

  /// Whether the Outbox may send for the current session.
  bool get canSend =>
      _session.user != null &&
      _session.isAuthenticated &&
      !_session.sessionExpired &&
      !_session.accountDisabled &&
      !_session.deviceRevoked &&
      !_session.updateRequired &&
      !_session.passwordChangeRequired;

  bool get isSyncing => _running != null;

  /// Runs a sync cycle (manual Sync now, connectivity change, DEC-41).
  /// While one runs, returns it and runs one more after it.
  Future<void> syncNow() {
    final running = _running;
    if (running != null) {
      _rerun = true;
      return running;
    }
    return _running = _loop().whenComplete(() => _running = null);
  }

  Future<void> _loop() async {
    try {
      do {
        _rerun = false;
        if (!await _cycle()) break;
      } while (_rerun);
    } finally {
      _rerun = false;
    }
  }

  /// One cycle. Returns false when it ended on a failure.
  Future<bool> _cycle() async {
    if (!_sender.available || !_hasWork()) return true;
    if (!await _waitForConnection()) return false;

    while (true) {
      if (!canSend) return true;
      final userId = _session.user!.userId;
      final batch = [
        for (final e in _store.events)
          if (e.userId == userId && e.status == OutboxStatus.pending) e,
      ].take(EventSender.maxBatch).toList();
      if (batch.isEmpty) return true;
      if (!await _sendBatch(batch)) return false;
    }
  }

  bool _hasWork() {
    if (!canSend) return false;
    final userId = _session.user!.userId;
    return _store.events.any(
      (e) => e.userId == userId && e.status == OutboxStatus.pending,
    );
  }

  /// Checks the server up to [maxConnectionTries] times, waiting
  /// [backoffDelay] between tries.
  Future<bool> _waitForConnection() async {
    for (var tryNo = 0; tryNo < maxConnectionTries; tryNo++) {
      if (tryNo > 0) await _delay(backoffDelay(tryNo - 1));
      if (!canSend) return false;
      if (await _checkConnection()) return true;
    }
    return false;
  }

  Future<bool> _sendBatch(List<OutboxEvent> batch) async {
    final sentAt = _clock().toUtc();
    final sending = [
      for (final e in batch)
        e.copyWith(
          status: OutboxStatus.sending,
          attempts: e.attempts + 1,
          clientSentAt: sentAt,
          dispatchedAt: sentAt,
        ),
    ];
    await _store.updateAll(sending);

    final List<EventResult> results;
    try {
      results = await _sender.send(sending);
    } on Object catch (e) {
      debugPrint('SyncEngine: send failed, events kept as PENDING ($e)');
      await _store.updateAll([
        for (final e in sending)
          e.copyWith(status: OutboxStatus.pending, lastAttemptFailed: true),
      ]);
      return false;
    }

    final answeredAt = _clock().toUtc();
    final byId = {for (final r in results) r.clientEventId: r};
    var complete = true;
    await _store.updateAll([
      for (final e in sending)
        switch (byId[e.clientEventId]) {
          null => () {
            complete = false;
            return e.copyWith(
              status: OutboxStatus.pending,
              lastAttemptFailed: true,
            );
          }(),
          EventResult(
            result: EventResultType.applied || EventResultType.duplicate,
          ) =>
            e.copyWith(
              status: OutboxStatus.done,
              lastAttemptFailed: false,
              acceptedAt: answeredAt,
            ),
          EventResult(result: EventResultType.rejected, :final reasonCode) =>
            e.copyWith(
              status: OutboxStatus.rejected,
              lastAttemptFailed: false,
              reasonCode: reasonCode,
              rejectedAt: answeredAt,
            ),
        },
    ]);
    // An event the server did not answer for stays PENDING; the cycle ends
    // so it is not sent again in a loop.
    return complete;
  }

  Future<void> dispose() async {
    _session.removeListener(_emitCounters);
    await _storeSub.cancel();
    await _connectionSub?.cancel();
    await _counters.close();
  }
}
