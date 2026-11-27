/**
 * HTTP adapter for Orders webhooks: authenticate, parse, delegate, map to a status code.
 * Any non-2xx makes the sender retry (and eventually suspend the subscription), so
 * errors are only returned when the event was not safely recorded.
 */
@RestResource(urlMapping='/orders/events')
global with sharing class OrderEventRestResource {
    private static final String SIGNATURE_HEADER = 'Orders-Signature';

    @HttpPost
    global static void receive() {
        RestRequest request = RestContext.request;
        Boolean authentic = false;
        OrderEvent event;
        Apex_Log__c log;
        try {
            if (!WebhookSignatureVerifier.isValid(request.requestBody, header(request, SIGNATURE_HEADER))) {
                // The body is untrusted, so it is not stored.
                log = reply(401, 'error', 'Invalid signature', ApexLogger.Level.WARNING);
            } else {
                authentic = true;
                event = OrderEvent.parse(request.requestBody.toString());
                if (event.status == null) {
                    // Authentic but unknown type: retrying cannot help, so acknowledge it.
                    log = reply(200, 'result', 'ignored', ApexLogger.Level.WARNING);
                    log.Message__c = 'Unknown event type: ' + event.type;
                } else {
                    OrderEventService.Result result =
                        new OrderEventService().process(new List<OrderEvent>{ event })[0];
                    log = reply(200, 'result', result.name().toLowerCase(), ApexLogger.Level.INFO);
                }
            }
        } catch (OrderEvent.InvalidEventException e) {
            log = reply(400, 'error', e.getMessage(), ApexLogger.Level.WARNING);
        } catch (Exception e) {
            // Nothing was committed (the service rolls back), so a redelivery is safe.
            log = reply(500, 'error', 'Event could not be processed', ApexLogger.Level.ERROR);
            log.Message__c = e.getTypeName() + ': ' + e.getMessage();
            log.Stack_Trace__c = e.getStackTraceString();
        }

        if (event != null) {
            log.Event_Id__c = event.id;
            log.Orders_Order_Id__c = event.orderId;
        }
        // Keep the body of authentic requests that failed, to investigate or resend them.
        if (authentic && log.Status_Code__c >= 400) {
            log.Payload__c = request.requestBody.toString();
        }
        ApexLogger.save(new List<Apex_Log__c>{ log });
    }

    private static String header(RestRequest request, String name) {
        for (String key : request.headers.keySet()) {
            if (key.equalsIgnoreCase(name)) {
                return request.headers.get(key);
            }
        }
        return null;
    }

    /** Sets the HTTP response and returns the matching log entry. */
    private static Apex_Log__c reply(Integer statusCode, String key, String value, ApexLogger.Level level) {
        RestResponse response = RestContext.response;
        response.statusCode = statusCode;
        response.addHeader('Content-Type', 'application/json');
        response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, String>{ key => value }));

        Apex_Log__c log = ApexLogger.entry(level, 'OrderEventRestResource', value);
        log.Status_Code__c = statusCode;
        log.Result__c = key == 'result' ? value : (statusCode >= 500 ? 'failed' : 'rejected');
        return log;
    }
}
