import '../../../core/models/field_task.dart';
import '../../../core/models/outbox_event.dart';
import '../../../core/sync/outbox_counters.dart';

/// The Outbox saved on the device (MB-F4A).
abstract interface class OutboxRepository {
  /// Fires when an event is saved or changes status.
  Stream<void> get changes;

  /// Every event on the device, oldest first.
  List<OutboxEvent> get events;

  /// The signed-in user's counters now, then on every change.
  Stream<OutboxCounters> get counters;

  /// Saves an event for [task] from the signed-in user, then sends it when
  /// online (DEC-41). Returns null when nobody is signed in.
  Future<OutboxEvent?> enqueue({
    required FieldTask task,
    required OutboxEventType type,
    TaskStatus? newStatus,
  });

  /// Sends the PENDING events of the signed-in user now.
  Future<void> syncNow();
}
