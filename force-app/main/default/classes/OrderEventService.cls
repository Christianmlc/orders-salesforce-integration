/**
 * Applies order events to Salesforce: idempotent, order-independent, bulk safe and atomic.
 * Runs without sharing because the integration must find records regardless of ownership;
 * otherwise an invisible record would be re-created and fail on its unique ID.
 */
public without sharing class OrderEventService {
    public enum Result { APPLIED, SUPERSEDED, DUPLICATE }
    public class RecordingException extends Exception {}

    /** Events must have a known status. Results are returned in input order. */
    public List<Result> process(List<OrderEvent> events) {
        Savepoint savepoint = Database.setSavepoint();
        try {
            List<Result> results = new List<Result>();
            Map<Integer, Order_Event__c> fresh = recordNewEvents(events, results);
            if (!fresh.isEmpty()) {
                apply(events, fresh, results);
            }
            return results;
        } catch (Exception e) {
            // The event log must not survive a failed update, or the retry would be dropped.
            Database.rollback(savepoint);
            throw e;
        }
    }

    /**
     * Inserts one log row per event. The unique Event ID makes the database the judge of
     * duplicates, which also holds when two deliveries race each other.
     * Returns the new rows keyed by input position and marks every position as a
     * duplicate until proven otherwise.
     */
    private Map<Integer, Order_Event__c> recordNewEvents(List<OrderEvent> events, List<Result> results) {
        Map<Integer, Order_Event__c> rows = new Map<Integer, Order_Event__c>();
        Set<String> idsInBatch = new Set<String>();
        for (Integer i = 0; i < events.size(); i++) {
            OrderEvent event = events[i];
            results.add(Result.DUPLICATE);
            if (idsInBatch.add(event.id)) {
                rows.put(i, new Order_Event__c(
                    Event_Id__c = event.id,
                    Event_Type__c = event.type,
                    Occurred_At__c = event.occurredAt,
                    Orders_Order_Id__c = event.orderId,
                    Subscription_Id__c = event.subscriptionId
                ));
            }
        }

        for (Database.SaveResult save : Database.insert(rows.values(), false)) {
            if (!save.isSuccess() && save.getErrors()[0].getStatusCode() != StatusCode.DUPLICATE_VALUE) {
                throw new RecordingException('Could not record event: ' + save.getErrors()[0].getMessage());
            }
        }
        // Rows that were rejected as duplicates have no Id.
        for (Integer position : new List<Integer>(rows.keySet())) {
            if (rows.get(position).Id == null) {
                rows.remove(position);
            }
        }
        return rows;
    }

    private void apply(List<OrderEvent> events, Map<Integer, Order_Event__c> fresh, List<Result> results) {
        List<OrderEvent> newEvents = new List<OrderEvent>();
        for (Integer position : fresh.keySet()) {
            newEvents.add(events[position]);
        }

        Map<String, Account> accounts = findOrCreateAccounts(newEvents);
        Map<String, External_Order__c> orders = lockOrders(newEvents);
        Map<String, External_Order__c> changed = new Map<String, External_Order__c>();

        for (Integer position = 0; position < events.size(); position++) {
            if (!fresh.containsKey(position)) {
                continue;
            }
            OrderEvent event = events[position];
            External_Order__c record = orders.get(event.orderId);
            if (record == null) {
                record = new External_Order__c(
                    Name = event.orderFriendlyId,
                    Orders_Order_Id__c = event.orderId,
                    Account__c = accounts.get(event.accountId).Id
                );
                orders.put(event.orderId, record);
            }

            Boolean advances = OrderStatus.advances(record.Status__c, event.status);
            if (advances) {
                record.Status__c = event.status;
                record.Status_Changed_At__c = event.occurredAt;
                changed.put(event.orderId, record);
            }
            results[position] = advances ? Result.APPLIED : Result.SUPERSEDED;
            fresh.get(position).Outcome__c = advances ? 'Applied' : 'Superseded';
        }

        List<External_Order__c> inserts = new List<External_Order__c>();
        List<External_Order__c> updates = new List<External_Order__c>();
        for (External_Order__c record : changed.values()) {
            if (record.Id == null) {
                inserts.add(record);
            } else {
                updates.add(record);
            }
        }
        insert inserts;
        update updates;
        update fresh.values();

        requestMissingDetails(changed.values(), accounts.values());
    }

    private Map<String, Account> findOrCreateAccounts(List<OrderEvent> events) {
        Map<String, OrderEvent> wanted = new Map<String, OrderEvent>();
        for (OrderEvent event : events) {
            wanted.put(event.accountId, event);
        }

        Map<String, Account> found = new Map<String, Account>();
        for (Account existing : [
            SELECT Id, Orders_Account_Id__c, Orders_Synced_At__c
            FROM Account
            WHERE Orders_Account_Id__c IN :wanted.keySet()
        ]) {
            found.put(existing.Orders_Account_Id__c, existing);
        }

        List<Account> missing = new List<Account>();
        for (String externalId : wanted.keySet()) {
            if (!found.containsKey(externalId)) {
                // The event has no account name; the friendly ID stands in until it is fetched.
                Account placeholder = new Account(
                    Name = wanted.get(externalId).accountFriendlyId,
                    Orders_Account_Id__c = externalId,
                    Orders_Friendly_Id__c = wanted.get(externalId).accountFriendlyId
                );
                missing.add(placeholder);
                found.put(externalId, placeholder);
            }
        }
        insert missing;
        return found;
    }

    /** Row locks serialise concurrent events for the same order. */
    private Map<String, External_Order__c> lockOrders(List<OrderEvent> events) {
        Set<String> orderIds = new Set<String>();
        for (OrderEvent event : events) {
            orderIds.add(event.orderId);
        }
        Map<String, External_Order__c> result = new Map<String, External_Order__c>();
        for (External_Order__c record : [
            SELECT Id, Orders_Order_Id__c, Status__c, Details_Synced_At__c, Account__c
            FROM External_Order__c
            WHERE Orders_Order_Id__c IN :orderIds
            FOR UPDATE
        ]) {
            result.put(record.Orders_Order_Id__c, record);
        }
        return result;
    }

    /** Fetches what events do not carry, once per record, after this transaction commits. */
    private void requestMissingDetails(List<External_Order__c> orders, List<Account> accounts) {
        Set<Id> incompleteAccounts = new Set<Id>();
        for (Account parent : accounts) {
            if (parent.Orders_Synced_At__c == null) {
                incompleteAccounts.add(parent.Id);
            }
        }
        List<String> orderIds = new List<String>();
        for (External_Order__c record : orders) {
            if (record.Details_Synced_At__c == null || incompleteAccounts.contains(record.Account__c)) {
                orderIds.add(record.Orders_Order_Id__c);
            }
        }
        if (!orderIds.isEmpty()) {
            OrderEnrichmentJob.enqueue(orderIds);
        }
    }
}
