import '../models/outbox_event.dart';

/// `result` of one event in the `POST /sync/events` answer (CT-07 section 3).
enum EventResultType {
  applied('APPLIED'),
  duplicate('DUPLICATE'),
  rejected('REJECTED');

  const EventResultType(this.code);

  final String code;

  static EventResultType? fromCode(String? code) =>
      values.where((r) => r.code == code).firstOrNull;
}

/// The server's answer for one event.
class EventResult {
  const EventResult({
    required this.clientEventId,
    required this.result,
    this.reasonCode,
  });

  final String clientEventId;
  final EventResultType result;

  /// Kept exactly as sent, so an unknown code is shown as a general
  /// rejection (CT-07).
  final String? reasonCode;
}

/// Sends a batch of Outbox events to the server.
///
/// [send] returns one result per event. Any exception means the request did
/// not get an answer for its events (transport failure, or the whole request
/// was refused: 401, 403, 426); the engine keeps every event and ends the
/// cycle.
abstract interface class EventSender {
  /// The most events one request may hold (CT-07: 100).
  static const int maxBatch = 100;

  /// False while the app has no way to send yet; the engine then holds the
  /// Outbox without touching it.
  bool get available;

  Future<List<EventResult>> send(List<OutboxEvent> events);
}

/// Holds every event as PENDING: used with the real backend until
/// `POST /sync/events` exists.
// TODO(MB-F4B): replace with the Dio sender on `POST /api/v1/sync/events`.
class HoldEventSender implements EventSender {
  const HoldEventSender();

  @override
  bool get available => false;

  @override
  Future<List<EventResult>> send(List<OutboxEvent> events) =>
      throw StateError('HoldEventSender never sends');
}
