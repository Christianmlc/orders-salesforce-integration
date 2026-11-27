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
        try {
            if (!WebhookSignatureVerifier.isValid(request.requestBody, header(request, SIGNATURE_HEADER))) {
                respond(401, 'error', 'Invalid signature');
                return;
            }
            OrderEvent event = OrderEvent.parse(request.requestBody.toString());
            if (event.status == null) {
                // Authentic but unknown type: retrying cannot help, so acknowledge it.
                System.debug(LoggingLevel.WARN, 'Ignored event ' + event.id + ' of type ' + event.type);
                respond(200, 'result', 'ignored');
                return;
            }
            OrderEventService.Result result = new OrderEventService().process(new List<OrderEvent>{ event })[0];
            respond(200, 'result', result.name().toLowerCase());
        } catch (OrderEvent.InvalidEventException e) {
            respond(400, 'error', e.getMessage());
        } catch (Exception e) {
            // Nothing was committed (the service rolls back), so a redelivery is safe.
            System.debug(LoggingLevel.ERROR, e.getTypeName() + ': ' + e.getMessage() + '\n' + e.getStackTraceString());
            respond(500, 'error', 'Event could not be processed');
        }
    }

    private static String header(RestRequest request, String name) {
        for (String key : request.headers.keySet()) {
            if (key.equalsIgnoreCase(name)) {
                return request.headers.get(key);
            }
        }
        return null;
    }

    private static void respond(Integer statusCode, String key, String value) {
        RestResponse response = RestContext.response;
        response.statusCode = statusCode;
        response.addHeader('Content-Type', 'application/json');
        response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, String>{ key => value }));
    }
}
