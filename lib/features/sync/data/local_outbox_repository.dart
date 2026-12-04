import '../../../core/models/field_task.dart';
import '../../../core/models/outbox_event.dart';
import '../../../core/storage/outbox_store.dart';
import '../../../core/sync/outbox_counters.dart';
import '../../../core/sync/sync_engine.dart';
import 'outbox_repository.dart';

/// The Outbox on the encrypted Hive box, sent by the [SyncEngine].
class LocalOutboxRepository implements OutboxRepository {
  LocalOutboxRepository(this._store, this._engine);

  final OutboxStore _store;
  final SyncEngine _engine;

  @override
  Stream<void> get changes => _store.changes;

  @override
  List<OutboxEvent> get events => _store.events;

  @override
  Stream<OutboxCounters> get counters => _engine.watchCounters();

  @override
  Future<OutboxEvent?> enqueue({
    required FieldTask task,
    required OutboxEventType type,
    TaskStatus? newStatus,
  }) => _engine.enqueue(task: task, type: type, newStatus: newStatus);

  @override
  Future<void> syncNow() => _engine.syncNow();
}
