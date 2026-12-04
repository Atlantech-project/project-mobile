// DEV-ONLY (Flutter Screens): replaced by the real repository in MB-P54/P55.
import '../../../core/mock/mock_backend.dart';
import '../../../core/models/field_task.dart';
import '../../../core/models/outbox_event.dart';
import '../../sync/data/outbox_repository.dart';
import 'tasks_repository.dart';

class MockTasksRepository implements TasksRepository {
  MockTasksRepository(this._backend, this._outbox);

  final MockBackend _backend;
  final OutboxRepository _outbox;

  @override
  Stream<void> get changes => _backend.changes;

  @override
  List<FieldTask> get cachedTasks => _backend.tasks;

  @override
  DateTime? get lastSync => _backend.lastTaskSync;

  @override
  Future<List<FieldTask>> refresh() => _backend.fetchTasks();

  @override
  FieldTask? cachedTask(String id) =>
      _backend.tasks.where((t) => t.id == id).firstOrNull;

  @override
  Future<void> acknowledge(FieldTask task) =>
      _save(task, OutboxEventType.acknowledge);

  @override
  Future<void> updateStatus(FieldTask task, TaskStatus status) =>
      _save(task, OutboxEventType.statusUpdate, status);

  Future<void> _save(
    FieldTask task,
    OutboxEventType type, [
    TaskStatus? status,
  ]) async {
    final event = await _outbox.enqueue(
      task: task,
      type: type,
      newStatus: status,
    );
    if (event != null) _backend.clearUpdatedLabel(task.id);
  }
}
