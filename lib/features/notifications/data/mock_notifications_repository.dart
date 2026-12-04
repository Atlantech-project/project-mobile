// DEV-ONLY (Flutter Screens): replaced by the real repository in MB-P19.
import '../../../core/mock/mock_backend.dart';
import '../../../core/models/field_notification.dart';
import '../../../core/models/outbox_event.dart';
import '../../sync/data/outbox_repository.dart';
import 'notifications_repository.dart';

class MockNotificationsRepository implements NotificationsRepository {
  MockNotificationsRepository(this._backend, this._outbox);

  final MockBackend _backend;
  final OutboxRepository _outbox;

  @override
  Stream<void> get changes => _backend.changes;

  @override
  Future<List<FieldNotification>> refresh() => _backend.fetchNotifications();

  @override
  Future<void> acknowledge(FieldNotification notification) async {
    final task = _backend.tasks
        .where((t) => t.id == notification.taskId)
        .firstOrNull;
    if (task == null) return;
    final event = await _outbox.enqueue(
      task: task,
      type: OutboxEventType.acknowledge,
    );
    if (event != null) _backend.clearUpdatedLabel(task.id);
  }
}
