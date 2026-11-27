/** A validated, typed order event. */
public with sharing class OrderEvent {
    public class InvalidEventException extends Exception {}

    private static final String TYPE_PREFIX = 'order.';
    private static final Integer MAX_ID_LENGTH = 80;

    public String id { get; private set; }
    public String type { get; private set; }
    /** Null when the event type is not one we understand. */
    public String status { get; private set; }
    public Datetime occurredAt { get; private set; }
    public String subscriptionId { get; private set; }
    public String orderId { get; private set; }
    public String orderFriendlyId { get; private set; }
    public String accountId { get; private set; }
    public String accountFriendlyId { get; private set; }

    public static OrderEvent parse(String body) {
        return fromJson(deserialize(body));
    }

    /** The result is either one event (a map) or a batch (a list). */
    public static Object deserialize(String body) {
        try {
            return JSON.deserializeUntyped(body);
        } catch (Exception e) {
            throw new InvalidEventException('Malformed JSON');
        }
    }

    public static OrderEvent fromJson(Object node) {
        try {
            Map<String, Object> root = (Map<String, Object>) node;
            Map<String, Object> header = (Map<String, Object>) root.get('event');
            Map<String, Object> data = (Map<String, Object>) root.get('data');
            if (header == null || data == null) {
                throw new InvalidEventException('Both "event" and "data" are required');
            }

            OrderEvent result = new OrderEvent();
            result.subscriptionId = (String) root.get('subscriptionId');
            result.id = required(header, 'id');
            result.type = required(header, 'type');
            result.status = statusFrom(result.type);
            result.occurredAt = (Datetime) JSON.deserialize(
                JSON.serialize(required(header, 'occurredAt')), Datetime.class);
            result.orderId = required(data, 'orderId');
            result.orderFriendlyId = required(data, 'orderFriendlyId');
            result.accountId = required(data, 'accountId');
            result.accountFriendlyId = required(data, 'accountFriendlyId');
            return result;
        } catch (InvalidEventException e) {
            throw e;
        } catch (Exception e) {
            // Wrong value types or an unparseable timestamp.
            throw new InvalidEventException('Malformed event payload');
        }
    }

    private static String required(Map<String, Object> source, String key) {
        String value = (String) source.get(key);
        if (String.isBlank(value) || value.length() > MAX_ID_LENGTH) {
            throw new InvalidEventException('Missing or oversized field: ' + key);
        }
        return value;
    }

    private static String statusFrom(String type) {
        if (!type.startsWith(TYPE_PREFIX)) {
            return null;
        }
        String status = type.substring(TYPE_PREFIX.length());
        return OrderStatus.isKnown(status) ? status : null;
    }
}
