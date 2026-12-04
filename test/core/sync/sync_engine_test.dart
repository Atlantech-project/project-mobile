import 'dart:async';
import 'dart:io';

import 'package:atlantech/core/models/field_task.dart';
import 'package:atlantech/core/models/field_user.dart';
import 'package:atlantech/core/models/outbox_event.dart';
import 'package:atlantech/core/router/session_state.dart';
import 'package:atlantech/core/storage/outbox_store.dart';
import 'package:atlantech/core/sync/event_sender.dart';
import 'package:atlantech/core/sync/outbox_counters.dart';
import 'package:atlantech/core/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';

const _userA = FieldUser(
  userId: '11',
  username: 'pilot.a',
  displayName: 'Pilot A',
  role: FieldRole.marinePilot,
);
const _userB = FieldUser(
  userId: '22',
  username: 'pilot.b',
  displayName: 'Pilot B',
  role: FieldRole.marinePilot,
);

FieldTask _task(String id) => FieldTask(
  id: id,
  reference: 'PT-A-$id',
  planReference: 'OP-A-$id',
  terminal: 'DCT',
  componentType: TaskComponentType.pilot,
  vesselName: 'MSC Aurora',
  berth: 'B12',
  plannedStart: DateTime.utc(2026, 12, 4, 6),
  plannedEnd: DateTime.utc(2026, 12, 4, 18),
  version: 'v1',
  notificationId: 'N-$id',
);

OutboxEvent _event(
  String id,
  FieldUser user, {
  OutboxStatus status = OutboxStatus.pending,
  DateTime? reportedAt,
  DateTime? dispatchedAt,
  DateTime? acceptedAt,
  DateTime? rejectedAt,
}) => OutboxEvent(
  clientEventId: id,
  type: OutboxEventType.statusUpdate,
  payload: {'plan_component_id': '1', 'new_status': 'STARTED'},
  syncSource: SyncSource.tablet,
  taskId: '1',
  taskReference: 'PT-A-1',
  planReference: 'OP-A-1',
  vesselName: 'MSC Aurora',
  terminal: 'DCT',
  berth: 'B12',
  newStatus: TaskStatus.started,
  reportedAt: reportedAt ?? DateTime.utc(2026, 12, 1),
  userId: user.userId,
  username: user.username,
  status: status,
  dispatchedAt: dispatchedAt,
  acceptedAt: acceptedAt,
  rejectedAt: rejectedAt,
);

/// Records every request. [onSend] decides the answer; by default every
/// event is APPLIED.
class _FakeSender implements EventSender {
  final List<List<OutboxEvent>> requests = [];
  Future<List<EventResult>> Function(List<OutboxEvent> events)? onSend;
  int inFlight = 0;
  int maxInFlight = 0;

  @override
  bool available = true;

  List<List<String>> get requestIds => [
    for (final r in requests) [for (final e in r) e.clientEventId],
  ];

  @override
  Future<List<EventResult>> send(List<OutboxEvent> events) async {
    requests.add(events);
    inFlight++;
    maxInFlight = inFlight > maxInFlight ? inFlight : maxInFlight;
    try {
      final handler = onSend;
      if (handler != null) return await handler(events);
      return [
        for (final e in events)
          EventResult(
            clientEventId: e.clientEventId,
            result: EventResultType.applied,
          ),
      ];
    } finally {
      inFlight--;
    }
  }
}

/// Waits for [condition]; Hive writes are real file I/O, so the microtask
/// queue alone is not enough.
Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 400 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue, reason: 'condition not reached');
}

final _uuidV4 = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

void main() {
  late Directory dir;
  late Box<String> box;
  late OutboxStore store;
  late SessionState session;
  late _FakeSender sender;
  late SyncEngine engine;
  late bool online;
  late List<bool> checks;
  late List<Duration> delays;
  late DateTime now;
  var boxNo = 0;

  SyncEngine makeEngine() => SyncEngine(
    store: store,
    session: session,
    sender: sender,
    checkConnection: () async {
      final result = checks.isEmpty ? true : checks.removeAt(0);
      return result;
    },
    isOnline: () => online,
    syncSource: () => SyncSource.tablet,
    delay: (d) async => delays.add(d),
    clock: () => now,
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('outbox_test');
    Hive.init(dir.path);
    box = await Hive.openBox<String>('outbox_${boxNo++}');
    store = OutboxStore(box);
    session = SessionState()..signIn(FieldRole.marinePilot, user: _userA);
    sender = _FakeSender();
    online = false;
    checks = [];
    delays = [];
    now = DateTime.utc(2026, 12, 4, 10);
    engine = makeEngine();
  });

  tearDown(() async {
    await engine.dispose();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  OutboxEvent stored(String id) =>
      store.events.firstWhere((e) => e.clientEventId == id);

  group('enqueue', () {
    test('writes a UUID v4 client_event_id and UTC reported_at', () async {
      now = DateTime.parse('2026-12-04T12:30:00.123456+02:00');
      final a = await engine.enqueue(
        task: _task('5012'),
        type: OutboxEventType.statusUpdate,
        newStatus: TaskStatus.started,
      );
      final b = await engine.enqueue(
        task: _task('5012'),
        type: OutboxEventType.acknowledge,
      );

      expect(a!.clientEventId, matches(_uuidV4));
      expect(b!.clientEventId, matches(_uuidV4));
      expect(a.clientEventId, isNot(b.clientEventId));
      expect(a.reportedAt.isUtc, isTrue);
      expect(a.reportedAt, DateTime.utc(2026, 12, 4, 10, 30, 0, 123, 456));
      expect(a.status, OutboxStatus.pending);
      expect(a.attempts, 0);
      expect(a.userId, _userA.userId);
      expect(a.syncSource, SyncSource.tablet);
      expect(a.payload, {'plan_component_id': '5012', 'new_status': 'STARTED'});
      expect(b.payload, {'notification_id': 'N-5012'});
      expect(store.events.map((e) => e.clientEventId), [
        a.clientEventId,
        b.clientEventId,
      ]);
      // Offline: nothing was sent.
      expect(sender.requests, isEmpty);
    });

    test('returns null and saves nothing when signed out', () async {
      session.signOut();
      final e = await engine.enqueue(
        task: _task('1'),
        type: OutboxEventType.acknowledge,
      );
      expect(e, isNull);
      expect(store.events, isEmpty);
    });

    test('starts a cycle right away when online (DEC-41)', () async {
      online = true;
      final e = await engine.enqueue(
        task: _task('1'),
        type: OutboxEventType.acknowledge,
      );
      expect(engine.isSyncing, isTrue);
      await engine.syncNow();
      expect(sender.requestIds, [
        [e!.clientEventId],
      ]);
      expect(stored(e.clientEventId).status, OutboxStatus.done);
    });
  });

  group('sync cycle', () {
    test('sends PENDING events in Outbox order and marks them DONE', () async {
      for (final id in ['e1', 'e2', 'e3']) {
        await store.add(_event(id, _userA));
      }
      await engine.syncNow();

      expect(sender.requestIds, [
        ['e1', 'e2', 'e3'],
      ]);
      for (final e in sender.requests.single) {
        expect(e.status, OutboxStatus.sending);
        expect(e.clientSentAt, now);
      }
      for (final id in ['e1', 'e2', 'e3']) {
        final e = stored(id);
        expect(e.status, OutboxStatus.done);
        expect(e.attempts, 1);
        expect(e.acceptedAt, now);
        expect(e.clientSentAt, now);
      }
    });

    test('sends at most 100 events per request, in order', () async {
      final ids = [for (var i = 0; i < 101; i++) 'e$i'];
      for (final id in ids) {
        await store.add(_event(id, _userA));
      }
      await engine.syncNow();
      expect(sender.requestIds, [ids.sublist(0, 100), ids.sublist(100)]);
    });

    test('APPLIED and DUPLICATE both make the event DONE', () async {
      await store.add(_event('applied', _userA));
      await store.add(_event('duplicate', _userA));
      sender.onSend = (events) async => const [
        EventResult(clientEventId: 'applied', result: EventResultType.applied),
        EventResult(
          clientEventId: 'duplicate',
          result: EventResultType.duplicate,
        ),
      ];
      await engine.syncNow();
      expect(stored('applied').status, OutboxStatus.done);
      expect(stored('duplicate').status, OutboxStatus.done);
    });

    test(
      'REJECTED keeps reason_code and the next events still go through',
      () async {
        for (final id in ['e1', 'e2', 'e3']) {
          await store.add(_event(id, _userA));
        }
        sender.onSend = (events) async => const [
          EventResult(
            clientEventId: 'e1',
            result: EventResultType.rejected,
            reasonCode: 'PLAN_CANCELLED',
          ),
          EventResult(
            clientEventId: 'e2',
            result: EventResultType.rejected,
            reasonCode: 'SOMETHING_NEW',
          ),
          EventResult(clientEventId: 'e3', result: EventResultType.applied),
        ];
        await engine.syncNow();

        final e1 = stored('e1');
        expect(e1.status, OutboxStatus.rejected);
        expect(e1.reasonCode, 'PLAN_CANCELLED');
        expect(e1.reason, RejectReason.planCancelled);
        expect(e1.rejectedAt, now);
        final e2 = stored('e2');
        expect(e2.status, OutboxStatus.rejected);
        expect(e2.reasonCode, 'SOMETHING_NEW');
        expect(e2.reason, RejectReason.unknown);
        expect(stored('e3').status, OutboxStatus.done);

        // A rejected event is never sent again.
        sender.requests.clear();
        await engine.syncNow();
        expect(sender.requests, isEmpty);
      },
    );

    test('a transport failure puts the batch back to PENDING and ends the '
        'cycle; the retry reuses the same client_event_id', () async {
      final ids = [for (var i = 0; i < 101; i++) 'e$i'];
      for (final id in ids) {
        await store.add(_event(id, _userA));
      }
      sender.onSend = (_) async => throw const SocketException('down');
      await engine.syncNow();

      // Only the first request was tried: the cycle ended on the failure.
      expect(sender.requests, hasLength(1));
      for (final id in ids.sublist(0, 100)) {
        final e = stored(id);
        expect(e.status, OutboxStatus.pending);
        expect(e.lastAttemptFailed, isTrue);
        expect(e.attempts, 1);
      }
      expect(stored('e100').attempts, 0);

      sender
        ..onSend = null
        ..requests.clear();
      await engine.syncNow();
      expect(sender.requestIds, [ids.sublist(0, 100), ids.sublist(100)]);
      final retried = stored('e0');
      expect(retried.status, OutboxStatus.done);
      expect(retried.attempts, 2);
      expect(retried.lastAttemptFailed, isFalse);
    });

    test('an event missing from the answer stays PENDING', () async {
      await store.add(_event('e1', _userA));
      await store.add(_event('e2', _userA));
      sender.onSend = (_) async => const [
        EventResult(clientEventId: 'e1', result: EventResultType.applied),
      ];
      await engine.syncNow();
      expect(sender.requests, hasLength(1));
      expect(stored('e1').status, OutboxStatus.done);
      expect(stored('e2').status, OutboxStatus.pending);
      expect(stored('e2').lastAttemptFailed, isTrue);
    });

    test('never sends or changes another user\'s events', () async {
      await store.add(_event('b1', _userB));
      await store.add(_event('a1', _userA));
      await store.add(_event('b2', _userB, status: OutboxStatus.sending));
      await engine.syncNow();

      expect(sender.requestIds, [
        ['a1'],
      ]);
      expect(stored('b1').status, OutboxStatus.pending);
      expect(stored('b1').attempts, 0);
      expect(stored('b2').status, OutboxStatus.sending);
    });

    for (final (name, end) in <(String, void Function(SessionState))>[
      ('signed out', (s) => s.signOut()),
      ('session expired', (s) => s.expireSession()),
      ('account disabled', (s) => s.disableAccount()),
      ('device revoked', (s) => s.revokeDevice()),
      ('update required', (s) => s.setUpdateRequired(true)),
      ('password change required', (s) => s.requirePasswordChange()),
    ]) {
      test('does not send when $name', () async {
        await store.add(_event('a1', _userA));
        end(session);
        await engine.syncNow();
        expect(sender.requests, isEmpty);
        expect(stored('a1').status, OutboxStatus.pending);
        expect(stored('a1').attempts, 0);
      });
    }

    test('holds the Outbox when the sender is not available', () async {
      await store.add(_event('a1', _userA));
      sender.available = false;
      await engine.syncNow();
      expect(sender.requests, isEmpty);
      expect(checks, isEmpty);
      expect(stored('a1').status, OutboxStatus.pending);
    });

    test('runs one cycle at a time; a trigger during a cycle runs one more '
        'after it', () async {
      await store.add(_event('e1', _userA));
      final gate = Completer<void>();
      sender.onSend = (events) async {
        if (sender.requests.length == 1) await gate.future;
        return [
          for (final e in events)
            EventResult(
              clientEventId: e.clientEventId,
              result: EventResultType.applied,
            ),
        ];
      };

      final first = engine.syncNow();
      await _until(() => sender.requests.length == 1);
      await store.add(_event('e2', _userA));
      final second = engine.syncNow();
      final third = engine.syncNow();
      await pumpEventQueue();
      expect(sender.requests, hasLength(1));

      gate.complete();
      await Future.wait([first, second, third]);
      expect(sender.maxInFlight, 1);
      expect(sender.requestIds, [
        ['e1'],
        ['e2'],
      ]);
      expect(stored('e2').status, OutboxStatus.done);
    });

    test('starts a cycle when the connection turns online', () async {
      await store.add(_event('a1', _userA));
      final connection = StreamController<bool>();
      engine.watchConnection(connection.stream);
      connection.add(false);
      await pumpEventQueue();
      expect(sender.requests, isEmpty);
      connection.add(true);
      await _until(() => stored('a1').status == OutboxStatus.done);
      expect(sender.requests, hasLength(1));
      await connection.close();
    });
  });

  group('periodic retry (every passing connection check)', () {
    test('retries PENDING events on the next check after a failure', () async {
      await store.add(_event('a1', _userA));
      sender.onSend = (_) async => throw const SocketException('down');
      final checksIn = StreamController<bool>();
      engine.watchConnection(checksIn.stream);

      checksIn.add(true);
      await _until(() => stored('a1').lastAttemptFailed);
      expect(stored('a1').status, OutboxStatus.pending);

      sender.onSend = null;
      checksIn.add(true);
      await _until(() => stored('a1').status == OutboxStatus.done);
      expect(sender.requestIds, [
        ['a1'],
        ['a1'],
      ]);
      await checksIn.close();
    });

    test('does nothing when there is nothing to send', () async {
      await store.add(_event('a1', _userA, status: OutboxStatus.done));
      final checksIn = StreamController<bool>();
      engine.watchConnection(checksIn.stream);
      checks = [true, true, true];
      for (var i = 0; i < 3; i++) {
        checksIn.add(true);
      }
      await pumpEventQueue();
      await engine.syncNow();
      expect(sender.requests, isEmpty);
      expect(checks, hasLength(3), reason: 'no extra connection checks');
      await checksIn.close();
    });

    test('never sends with the hold sender (real mode)', () async {
      await store.add(_event('a1', _userA));
      sender.available = false;
      final checksIn = StreamController<bool>();
      engine.watchConnection(checksIn.stream);
      checks = [true, true, true];
      for (var i = 0; i < 3; i++) {
        checksIn.add(true);
      }
      await pumpEventQueue();
      await engine.syncNow();
      expect(sender.requests, isEmpty);
      expect(checks, hasLength(3), reason: 'no extra connection checks');
      expect(stored('a1').status, OutboxStatus.pending);
      expect(stored('a1').attempts, 0);
      await checksIn.close();
    });

    test('does not send while the session is expired', () async {
      await store.add(_event('a1', _userA));
      session.expireSession();
      final checksIn = StreamController<bool>();
      engine.watchConnection(checksIn.stream);
      checksIn
        ..add(true)
        ..add(true);
      await pumpEventQueue();
      await engine.syncNow();
      expect(sender.requests, isEmpty);
      await checksIn.close();
    });
  });

  group('backoff connection check', () {
    test('waits 2, 4, 8, 16, 32 s then caps at 60 s', () {
      expect(
        [for (var i = 0; i < 7; i++) SyncEngine.backoffDelay(i)],
        const [
          Duration(seconds: 2),
          Duration(seconds: 4),
          Duration(seconds: 8),
          Duration(seconds: 16),
          Duration(seconds: 32),
          Duration(seconds: 60),
          Duration(seconds: 60),
        ],
      );
    });

    test('tries 5 times, then ends the cycle without sending', () async {
      await store.add(_event('a1', _userA));
      checks = [false, false, false, false, false, false];
      await engine.syncNow();
      expect(checks, hasLength(1), reason: 'exactly 5 checks');
      expect(delays, const [
        Duration(seconds: 2),
        Duration(seconds: 4),
        Duration(seconds: 8),
        Duration(seconds: 16),
      ]);
      expect(sender.requests, isEmpty);
      expect(stored('a1').status, OutboxStatus.pending);
      expect(stored('a1').attempts, 0);
    });

    test('sends as soon as a check succeeds', () async {
      await store.add(_event('a1', _userA));
      checks = [false, false, true];
      await engine.syncNow();
      expect(delays, const [Duration(seconds: 2), Duration(seconds: 4)]);
      expect(stored('a1').status, OutboxStatus.done);
    });

    test('skips the check when there is nothing to send', () async {
      checks = [false];
      await engine.syncNow();
      expect(checks, [false]);
    });
  });

  group('start-up', () {
    test('SENDING events go back to PENDING with the same id', () async {
      await store.add(_event('a1', _userA, status: OutboxStatus.sending));
      await store.add(_event('b1', _userB, status: OutboxStatus.sending));
      await store.add(_event('a2', _userA, status: OutboxStatus.done));
      await engine.recoverOnStart();

      expect(stored('a1').status, OutboxStatus.pending);
      expect(stored('a1').lastAttemptFailed, isTrue);
      expect(stored('b1').status, OutboxStatus.pending);
      expect(stored('b1').userId, _userB.userId);
      expect(stored('a2').status, OutboxStatus.done);
      expect(store.events.map((e) => e.clientEventId), ['a1', 'b1', 'a2']);
    });

    test('purges DONE and REJECTED after 30 days, not before', () async {
      final old = now.subtract(const Duration(days: 30, minutes: 1));
      final recent = now.subtract(const Duration(days: 29, hours: 23));
      await store.add(
        _event('done-old', _userA, status: OutboxStatus.done, acceptedAt: old),
      );
      await store.add(
        _event(
          'done-new',
          _userA,
          status: OutboxStatus.done,
          acceptedAt: recent,
        ),
      );
      await store.add(
        _event(
          'rej-old',
          _userB,
          status: OutboxStatus.rejected,
          rejectedAt: old,
        ),
      );
      await store.add(
        _event(
          'rej-new',
          _userA,
          status: OutboxStatus.rejected,
          rejectedAt: recent,
        ),
      );
      // Rejected before MB-F4A: no rejected_at, falls back to dispatched_at.
      await store.add(
        _event(
          'rej-legacy',
          _userA,
          status: OutboxStatus.rejected,
          dispatchedAt: old,
          reportedAt: old,
        ),
      );
      await store.add(_event('pending-old', _userA, reportedAt: old));
      await store.add(
        _event(
          'sending-old',
          _userA,
          status: OutboxStatus.sending,
          reportedAt: old,
        ),
      );

      await engine.purge();
      expect(store.events.map((e) => e.clientEventId), [
        'done-new',
        'rej-new',
        'pending-old',
        'sending-old',
      ]);
    });

    test('reads Outbox records saved before rejected_at existed', () {
      final json = _event('legacy', _userA).toJson()..remove('rejected_at');
      final e = OutboxEvent.fromJson(json);
      expect(e.clientEventId, 'legacy');
      expect(e.rejectedAt, isNull);
    });
  });

  group('counters', () {
    test('count the signed-in user\'s events and follow changes', () async {
      await store.add(_event('a1', _userA));
      await store.add(_event('a2', _userA, status: OutboxStatus.done));
      await store.add(_event('b1', _userB));

      expect(engine.counters, const OutboxCounters(pending: 1, done: 1));

      final seen = <OutboxCounters>[];
      final sub = engine.watchCounters().listen(seen.add);
      await _until(() => seen.length == 1);
      await store.add(_event('a3', _userA, status: OutboxStatus.rejected));
      await _until(() => seen.length == 2);
      session.signOut();
      await _until(() => seen.length == 3);
      await sub.cancel();

      expect(seen, const [
        OutboxCounters(pending: 1, done: 1),
        OutboxCounters(pending: 1, done: 1, rejected: 1),
        OutboxCounters.empty,
      ]);
    });
  });
}
