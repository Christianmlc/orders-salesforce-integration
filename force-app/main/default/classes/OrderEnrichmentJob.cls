/**
 * Fills in what events do not carry (amount, account name and status). A failure here
 * never affects the status already applied from the event.
 * Works in small slices, backs off on 429 and outages, and records permanent failures.
 */
public without sharing class OrderEnrichmentJob implements Queueable, Database.AllowsCallouts {
    @TestVisible private static final Integer SLICE_SIZE = 20; // at most 40 callouts per run
    private static final Integer MAX_ATTEMPTS = 5;
    private static final Integer MAX_DELAY_MINUTES = 10; // platform maximum
    private static final Integer MAX_STACK_DEPTH = 100; // Developer Edition defaults to 5

    private final List<String> orderIds;
    private final Integer attempt;

    public OrderEnrichmentJob(List<String> orderIds, Integer attempt) {
        this.orderIds = orderIds;
        this.attempt = attempt;
    }

    public static void enqueue(List<String> orderIds) {
        enqueue(new OrderEnrichmentJob(orderIds, 1), 0);
    }

    public void execute(QueueableContext context) {
        Integer sliceEnd = Math.min(SLICE_SIZE, orderIds.size());
        List<String> remaining = new List<String>();
        for (Integer i = sliceEnd; i < orderIds.size(); i++) {
            remaining.add(orderIds[i]);
        }

        List<External_Order__c> records = [
            SELECT Id, Orders_Order_Id__c, Account__c, Account__r.Orders_Account_Id__c,
                   Account__r.Orders_Synced_At__c
            FROM External_Order__c
            WHERE Orders_Order_Id__c IN :slice(sliceEnd)
        ];

        // All callouts happen before any DML.
        OrdersApiClient client = new OrdersApiClient();
        Map<Id, OrdersApiClient.OrderDetails> orders = new Map<Id, OrdersApiClient.OrderDetails>();
        Map<Id, Account> accounts = new Map<Id, Account>();
        Map<Id, String> errors = new Map<Id, String>();
        OrdersApiClient.ApiException backOff;

        for (External_Order__c record : records) {
            if (backOff != null) {
                remaining.add(record.Orders_Order_Id__c);
                continue;
            }
            try {
                orders.put(record.Id, client.getOrder(record.Orders_Order_Id__c));
                if (record.Account__r.Orders_Synced_At__c == null && !accounts.containsKey(record.Account__c)) {
                    OrdersApiClient.AccountDetails details =
                        client.getAccount(record.Account__r.Orders_Account_Id__c);
                    accounts.put(record.Account__c, toAccount(record.Account__c, details));
                }
            } catch (OrdersApiClient.ApiException e) {
                errors.put(record.Id, e.getMessage().abbreviate(255));
                if (e.isRetryable()) {
                    backOff = e;
                    remaining.add(record.Orders_Order_Id__c);
                }
            }
        }

        save(orders, errors);
        update accounts.values();
        scheduleRemaining(remaining, backOff);
    }

    private List<String> slice(Integer size) {
        List<String> result = new List<String>();
        for (Integer i = 0; i < size; i++) {
            result.add(orderIds[i]);
        }
        return result;
    }

    private static Account toAccount(Id accountId, OrdersApiClient.AccountDetails details) {
        Account synced = new Account(
            Id = accountId,
            Orders_Account_Status__c = details.status,
            Orders_Synced_At__c = System.now()
        );
        if (String.isNotBlank(details.name)) {
            synced.Name = details.name;
        }
        return synced;
    }

    private void save(Map<Id, OrdersApiClient.OrderDetails> orders, Map<Id, String> errors) {
        Set<Id> touched = new Set<Id>(orders.keySet());
        touched.addAll(errors.keySet());
        // Re-read under lock: events may have advanced the status during the callouts.
        List<External_Order__c> records = [
            SELECT Id, Orders_Order_Id__c, Status__c FROM External_Order__c
            WHERE Id IN :touched
            FOR UPDATE
        ];
        for (External_Order__c record : records) {
            OrdersApiClient.OrderDetails details = orders.get(record.Id);
            if (details != null) {
                record.Amount__c = details.amount;
                record.Currency_Code__c = details.currencyCode;
                record.Details_Synced_At__c = System.now();
                // Catches up on missed events, under the same forward-only rule.
                if (OrderStatus.advances(record.Status__c, details.status)) {
                    record.Status__c = details.status;
                    record.Status_Changed_At__c = details.updatedAt;
                }
            }
            record.Sync_Error__c = errors.get(record.Id);
        }
        update records;
        logFailures(records, errors);
    }

    private void logFailures(List<External_Order__c> records, Map<Id, String> errors) {
        List<Apex_Log__c> logs = new List<Apex_Log__c>();
        for (External_Order__c record : records) {
            if (errors.containsKey(record.Id)) {
                Apex_Log__c log = ApexLogger.entry(ApexLogger.Level.WARNING, 'OrderEnrichmentJob',
                    'Attempt ' + attempt + ': ' + errors.get(record.Id));
                log.Orders_Order_Id__c = record.Orders_Order_Id__c;
                logs.add(log);
            }
        }
        ApexLogger.save(logs);
    }

    private void scheduleRemaining(List<String> remaining, OrdersApiClient.ApiException backOff) {
        if (remaining.isEmpty()) {
            return;
        }
        Integer nextAttempt = backOff == null ? 1 : attempt + 1;
        if (nextAttempt > MAX_ATTEMPTS) {
            ApexLogger.save(new List<Apex_Log__c>{ ApexLogger.entry(ApexLogger.Level.ERROR,
                'OrderEnrichmentJob', 'Gave up enriching orders: ' + String.join(remaining, ', ')) });
            return;
        }
        Integer delayMinutes = 0;
        if (backOff != null) {
            delayMinutes = backOff.retryAfterSeconds != null
                ? (backOff.retryAfterSeconds + 59) / 60
                : attempt * 2;
            delayMinutes = Math.max(1, Math.min(MAX_DELAY_MINUTES, delayMinutes));
        }
        // Apex tests cannot chain Queueables.
        if (!(Test.isRunningTest() && System.isQueueable())) {
            enqueue(new OrderEnrichmentJob(remaining, nextAttempt), delayMinutes);
        }
    }

    private static void enqueue(OrderEnrichmentJob job, Integer delayMinutes) {
        AsyncOptions options = new AsyncOptions();
        options.MinimumQueueableDelayInMinutes = delayMinutes;
        // The stack depth can only be set by the first job in a chain.
        if (!System.isQueueable()) {
            options.MaximumQueueableStackDepth = MAX_STACK_DEPTH;
        }
        System.enqueueJob(job, options);
    }
}
