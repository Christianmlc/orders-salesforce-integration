/** Read-only client for the Orders API. The base URL and token live in the Named Credential. */
public with sharing class OrdersApiClient {
    private static final String BASE = 'callout:Orders_API';
    private static final Integer TIMEOUT_MS = 10000;

    public class ApiException extends Exception {
        /** Null when no response was received. */
        public Integer statusCode;
        public Integer retryAfterSeconds;

        public Boolean isRetryable() {
            return statusCode == null || statusCode == 429 || statusCode >= 500;
        }
    }

    public class Money {
        public String value;
        public String currencyCode;
    }

    public class OrderLine {
        @AuraEnabled public String id;
        @AuraEnabled public String type;
        @AuraEnabled public String status;
        @AuraEnabled public Decimal amount;
        @AuraEnabled public String currencyCode;
    }

    public class OrderDetails {
        @AuraEnabled public String participantRef;
        @AuraEnabled public String status;
        @AuraEnabled public Decimal amount;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public List<OrderLine> lines = new List<OrderLine>();
        public Datetime updatedAt;
    }

    public class AccountDetails {
        public String name;
        public String status;
    }

    public OrderDetails getOrder(String orderId) {
        Map<String, Object> body = get('/orders/' + EncodingUtil.urlEncode(orderId, 'UTF-8'));
        try {
            OrderDetails details = new OrderDetails();
            details.participantRef = (String) body.get('participantRef');
            details.status = (String) body.get('status');
            details.updatedAt = (Datetime) JSON.deserialize(JSON.serialize(body.get('updatedAt')), Datetime.class);
            Map<String, Object> amount = (Map<String, Object>) body.get('amount');
            details.amount = Decimal.valueOf((String) amount.get('value'));
            details.currencyCode = (String) amount.get('currency');
            List<Object> lines = (List<Object>) body.get('lines');
            if (lines != null) {
                for (Object item : lines) {
                    details.lines.add(toLine((Map<String, Object>) item));
                }
            }
            return details;
        } catch (Exception e) {
            throw failure('Unexpected order response', 200, null);
        }
    }

    public AccountDetails getAccount(String accountId) {
        Map<String, Object> body = get('/accounts/' + EncodingUtil.urlEncode(accountId, 'UTF-8'));
        try {
            AccountDetails details = new AccountDetails();
            details.name = (String) body.get('name');
            details.status = (String) body.get('status');
            return details;
        } catch (Exception e) {
            throw failure('Unexpected account response', 200, null);
        }
    }

    private static OrderLine toLine(Map<String, Object> source) {
        Map<String, Object> amount = (Map<String, Object>) source.get('amount');
        OrderLine line = new OrderLine();
        line.id = (String) source.get('id');
        line.type = (String) source.get('type');
        line.status = (String) source.get('status');
        line.amount = Decimal.valueOf((String) amount.get('value'));
        line.currencyCode = (String) amount.get('currency');
        return line;
    }

    private Map<String, Object> get(String path) {
        HttpRequest request = new HttpRequest();
        request.setMethod('GET');
        request.setEndpoint(BASE + path);
        request.setHeader('Accept', 'application/json');
        request.setTimeout(TIMEOUT_MS);

        HttpResponse response;
        try {
            response = new Http().send(request);
        } catch (CalloutException e) {
            throw failure('Orders could not be reached: ' + e.getMessage(), null, null);
        }

        Integer status = response.getStatusCode();
        if (status != 200) {
            String retryAfter = response.getHeader('Retry-After');
            throw failure('Orders returned HTTP ' + status, status,
                retryAfter != null && retryAfter.isNumeric() ? Integer.valueOf(retryAfter) : null);
        }
        try {
            return (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
        } catch (Exception e) {
            throw failure('Orders returned invalid JSON', status, null);
        }
    }

    private static ApiException failure(String message, Integer statusCode, Integer retryAfterSeconds) {
        ApiException error = new ApiException();
        error.setMessage(message);
        error.statusCode = statusCode;
        error.retryAfterSeconds = retryAfterSeconds;
        return error;
    }
}
