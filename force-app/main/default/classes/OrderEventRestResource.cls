/**
 * HTTP adapter for Orders webhooks: authenticate, delegate, map to a status code and log.
 * The body is one event (the Orders contract) or an array of events (batching middleware).
 * Any non-2xx makes the sender retry (and eventually suspend the subscription), so a
 * batch only fails as a whole when retrying it can help.
 */
@RestResource(urlMapping='/orders/events')
global with sharing class OrderEventRestResource {
    private static final String SIGNATURE_HEADER = 'Orders-Signature';
    @TestVisible private static final Integer MAX_BATCH_SIZE = 200;

    @HttpPost
    global static void receive() {
        RestRequest request = RestContext.request;
        Boolean authentic = false;
        List<Apex_Log__c> logs = new List<Apex_Log__c>();
        try {
            if (!WebhookSignatureVerifier.isValid(request.requestBody, header(request, SIGNATURE_HEADER))) {
                // The body is untrusted, so it is not stored.
                logs.add(fail(401, 'Invalid signature', ApexLogger.Level.WARNING));
            } else {
                authentic = true;
                Object body = OrderEvent.deserialize(request.requestBody.toString());
                if (body instanceof List<Object>) {
                    logs = receiveBatch((List<Object>) body);
                } else {
                    logs.add(receiveSingle(body));
                }
            }
        } catch (OrderEvent.InvalidEventException e) {
            logs.add(fail(400, e.getMessage(), ApexLogger.Level.WARNING));
        } catch (Exception e) {
            // Nothing was committed (the service rolls back), so a redelivery is safe.
            Apex_Log__c log = fail(500, 'Event could not be processed', ApexLogger.Level.ERROR);
            log.Message__c = e.getTypeName() + ': ' + e.getMessage();
            log.Stack_Trace__c = e.getStackTraceString();
            logs.add(log);
        }

        // Keep the body of authentic requests that failed, to investigate or resend them.
        if (authentic && RestContext.response.statusCode >= 400) {
            logs[0].Payload__c = request.requestBody.toString();
        }
        ApexLogger.save(logs);
    }

    private static Apex_Log__c receiveSingle(Object body) {
        OrderEventIntake.Outcome outcome = new OrderEventIntake().handle(new List<Object>{ body })[0];
        if (outcome.result == OrderEventIntake.INVALID) {
            return fail(400, outcome.error, ApexLogger.Level.WARNING);
        }
        send(200, new Map<String, Object>{ 'result' => outcome.result });
        return toLog(outcome);
    }

    private static List<Apex_Log__c> receiveBatch(List<Object> items) {
        if (items.isEmpty()) {
            return new List<Apex_Log__c>{ fail(400, 'Empty batch', ApexLogger.Level.WARNING) };
        }
        if (items.size() > MAX_BATCH_SIZE) {
            return new List<Apex_Log__c>{ fail(413,
                'A batch can hold at most ' + MAX_BATCH_SIZE + ' events', ApexLogger.Level.WARNING) };
        }

        List<OrderEventIntake.Outcome> outcomes = new OrderEventIntake().handle(items);
        send(200, new Map<String, Object>{ 'results' => outcomes });
        List<Apex_Log__c> logs = new List<Apex_Log__c>();
        for (OrderEventIntake.Outcome outcome : outcomes) {
            Apex_Log__c log = toLog(outcome);
            if (outcome.result == OrderEventIntake.INVALID) {
                // Acknowledged and never redelivered, so keep it here.
                log.Payload__c = JSON.serialize(items[outcome.index]);
            }
            logs.add(log);
        }
        return logs;
    }

    private static String header(RestRequest request, String name) {
        for (String key : request.headers.keySet()) {
            if (key.equalsIgnoreCase(name)) {
                return request.headers.get(key);
            }
        }
        return null;
    }

    private static void send(Integer statusCode, Map<String, Object> body) {
        RestResponse response = RestContext.response;
        response.statusCode = statusCode;
        response.addHeader('Content-Type', 'application/json');
        response.responseBody = Blob.valueOf(JSON.serialize(body, true));
    }

    /** Sets an error response and returns the matching log entry. */
    private static Apex_Log__c fail(Integer statusCode, String error, ApexLogger.Level level) {
        send(statusCode, new Map<String, Object>{ 'error' => error });
        Apex_Log__c log = ApexLogger.entry(level, 'OrderEventRestResource', error);
        log.Status_Code__c = statusCode;
        log.Result__c = statusCode >= 500 ? 'failed' : 'rejected';
        return log;
    }

    private static Apex_Log__c toLog(OrderEventIntake.Outcome outcome) {
        Boolean problem = outcome.error != null;
        Apex_Log__c log = ApexLogger.entry(
            problem ? ApexLogger.Level.WARNING : ApexLogger.Level.INFO,
            'OrderEventRestResource', problem ? outcome.error : outcome.result);
        log.Status_Code__c = RestContext.response.statusCode;
        log.Result__c = outcome.result;
        log.Event_Id__c = outcome.eventId;
        log.Orders_Order_Id__c = outcome.orderId;
        return log;
    }
}
