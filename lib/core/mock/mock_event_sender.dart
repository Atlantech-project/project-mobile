// DEV-ONLY (Flutter Screens): sends Outbox events to the mock backend.
// Replaced by the Dio sender on `POST /sync/events` in MB-F4B.
import '../models/outbox_event.dart';
import '../sync/event_sender.dart';
import 'mock_backend.dart';

class MockEventSender implements EventSender {
  const MockEventSender(this._backend);

  final MockBackend _backend;

  @override
  bool get available => true;

  @override
  Future<List<EventResult>> send(List<OutboxEvent> events) =>
      _backend.receiveEvents(events);
}
