/**
 * Turns the received JSON items into one outcome each. An item that can never succeed
 * (invalid or unknown type) is reported on its own and does not block the others.
 */
public with sharing class OrderEventIntake {
    public static final String INVALID = 'invalid';
    public static final String IGNORED = 'ignored';

    public class Outcome {
        public Integer index;
        public String eventId;
        public String orderId;
        /** applied, superseded, duplicate, ignored or invalid. */
        public String result;
        public String error;
    }

    /** Outcomes are returned in input order. Persistence failures are thrown. */
    public List<Outcome> handle(List<Object> items) {
        List<Outcome> outcomes = new List<Outcome>();
        List<OrderEvent> events = new List<OrderEvent>();
        List<Outcome> pending = new List<Outcome>();

        for (Integer i = 0; i < items.size(); i++) {
            Outcome outcome = new Outcome();
            outcome.index = i;
            outcomes.add(outcome);
            try {
                OrderEvent event = OrderEvent.fromJson(items[i]);
                outcome.eventId = event.id;
                outcome.orderId = event.orderId;
                if (event.status == null) {
                    outcome.result = IGNORED;
                    outcome.error = 'Unknown event type: ' + event.type;
                } else {
                    events.add(event);
                    pending.add(outcome);
                }
            } catch (OrderEvent.InvalidEventException e) {
                outcome.result = INVALID;
                outcome.error = e.getMessage();
            }
        }

        if (!events.isEmpty()) {
            List<OrderEventService.Result> results = new OrderEventService().process(events);
            for (Integer i = 0; i < results.size(); i++) {
                pending[i].result = results[i].name().toLowerCase();
            }
        }
        return outcomes;
    }
}
