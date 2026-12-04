import '../models/outbox_event.dart';

/// How many of one user's Outbox events are in each state (P-56, header).
class OutboxCounters {
  const OutboxCounters({
    this.pending = 0,
    this.sending = 0,
    this.done = 0,
    this.rejected = 0,
    this.failed = 0,
  });

  factory OutboxCounters.of(Iterable<OutboxEvent> events) {
    var pending = 0, sending = 0, done = 0, rejected = 0, failed = 0;
    for (final e in events) {
      switch (e.status) {
        case OutboxStatus.pending:
          pending++;
          if (e.lastAttemptFailed) failed++;
        case OutboxStatus.sending:
          sending++;
        case OutboxStatus.done:
          done++;
        case OutboxStatus.rejected:
          rejected++;
      }
    }
    return OutboxCounters(
      pending: pending,
      sending: sending,
      done: done,
      rejected: rejected,
      failed: failed,
    );
  }

  static const empty = OutboxCounters();

  final int pending;
  final int sending;
  final int done;
  final int rejected;

  /// PENDING events whose last send failed before the server answered.
  final int failed;

  /// Events not delivered yet (PENDING and SENDING).
  int get unsent => pending + sending;

  @override
  bool operator ==(Object other) =>
      other is OutboxCounters &&
      other.pending == pending &&
      other.sending == sending &&
      other.done == done &&
      other.rejected == rejected &&
      other.failed == failed;

  @override
  int get hashCode => Object.hash(pending, sending, done, rejected, failed);

  @override
  String toString() =>
      'OutboxCounters(pending: $pending, sending: $sending, done: $done, '
      'rejected: $rejected, failed: $failed)';
}
