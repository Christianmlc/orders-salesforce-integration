@IsTest
private class OrderEventRestResourceTest {
    private static final String SECRET = 'orders-takehome-2026';

    @TestSetup
    static void configure() {
        insert new Orders_Settings__c(SetupOwnerId = UserInfo.getOrganizationId(), Webhook_Secret__c = SECRET);
    }

    @IsTest
    static void sampleSequenceReachesExpectedState() {
        Test.setMock(HttpCalloutMock.class, new OrdersMock(200));
        Test.startTest();
        List<String> results = new List<String>{
            send(body('evt_001', 'inProgress', 'ord_77d1e9')),
            send(body('evt_002', 'waitingForParticipant', 'ord_77d1e9')),
            send(body('evt_001', 'inProgress', 'ord_77d1e9')),
            send(body('evt_004', 'sent', 'ord_77d1e9')),
            send(body('evt_003', 'cleared', 'ord_52ab10'))
        };
        Test.stopTest();

        Assert.areEqual('applied,applied,duplicate,applied,applied', String.join(results, ','));
        Map<String, String> statuses = new Map<String, String>();
        for (External_Order__c o : [SELECT Orders_Order_Id__c, Status__c FROM External_Order__c]) {
            statuses.put(o.Orders_Order_Id__c, o.Status__c);
        }
        Assert.areEqual('sent', statuses.get('ord_77d1e9'));
        Assert.areEqual('cleared', statuses.get('ord_52ab10'));
        Assert.areEqual(1, [SELECT COUNT() FROM Order_Event__c WHERE Event_Id__c = 'evt_001']);
        Assert.areEqual(1, [SELECT COUNT() FROM Account WHERE Orders_Account_Id__c = 'acct_8f3c2a']);
    }

    @IsTest
    static void lateEventDoesNotMoveStatusBackward() {
        Test.setMock(HttpCalloutMock.class, new OrdersMock(500));
        Test.startTest();
        send(body('evt_b', 'returned', 'ord_1'));
        String result = send(body('evt_a', 'sent', 'ord_1'));
        Test.stopTest();

        Assert.areEqual('superseded', result);
        External_Order__c record = [SELECT Status__c, Sync_Error__c FROM External_Order__c];
        Assert.areEqual('returned', record.Status__c, 'Failed enrichment must not affect status');
        Assert.isNotNull(record.Sync_Error__c);
    }

    @IsTest
    static void enrichmentStoresAmountAndAccountName() {
        Test.setMock(HttpCalloutMock.class, new OrdersMock(200));
        Test.startTest();
        send(body('evt_a', 'inProgress', 'ord_1'));
        Test.stopTest();

        External_Order__c record = [SELECT Amount__c, Account__r.Name FROM External_Order__c];
        Assert.areEqual(1250, record.Amount__c);
        Assert.areEqual('Northwind Plan Sponsor LLC', record.Account__r.Name);
    }

    @IsTest
    static void serviceHandlesBulkInput() {
        List<OrderEvent> events = new List<OrderEvent>();
        for (Integer i = 0; i < 200; i++) {
            events.add(OrderEvent.parse(body('evt_' + i, 'sent', 'ord_' + i)));
        }
        Test.setMock(HttpCalloutMock.class, new OrdersMock(200));
        Test.startTest();
        new OrderEventService().process(events);
        Test.stopTest();
        Assert.areEqual(200, [SELECT COUNT() FROM External_Order__c]);
    }

    @IsTest
    static void rejectsBadSignatureAndStoresNothing() {
        String payload = body('evt_a', 'sent', 'ord_1');
        Assert.areEqual(401, call(payload, 'deadbeef').statusCode);
        Assert.areEqual(401, call(payload, null).statusCode);
        Assert.areEqual(0, [SELECT COUNT() FROM Order_Event__c]);
    }

    @IsTest
    static void rejectsMalformedAndIgnoresUnknownType() {
        Assert.areEqual(400, call('{"nope":1}', sign('{"nope":1}')).statusCode);
        Assert.areEqual('ignored', send(body('evt_a', 'archived', 'ord_1')));
        Assert.areEqual(0, [SELECT COUNT() FROM External_Order__c]);
    }

    @IsTest
    static void liveDetailsAreReadFromOrders() {
        Test.setMock(HttpCalloutMock.class, new OrdersMock(200));
        Account parent = new Account(Name = 'Test');
        insert parent;
        External_Order__c record = new External_Order__c(
            Name = 'OR-1', Orders_Order_Id__c = 'ord_1', Account__c = parent.Id, Status__c = 'sent');
        insert record;
        // The test user needs the same field access a real user gets from the permission set.
        PermissionSet access = [SELECT Id FROM PermissionSet WHERE Name = 'Orders_Integration'];
        System.runAs(new User(Id = UserInfo.getUserId())) {
            // Ignored if already assigned.
            Database.insert(
                new PermissionSetAssignment(AssigneeId = UserInfo.getUserId(), PermissionSetId = access.Id), false);
        }

        // startTest separates the setup DML from the callout.
        Test.startTest();
        OrdersApiClient.OrderDetails details = OrderLinesController.getDetails(record.Id);
        Test.stopTest();

        Assert.areEqual('p_4411', details.participantRef);

        Test.setMock(HttpCalloutMock.class, new OrdersMock(500));
        try {
            OrderLinesController.getDetails(record.Id);
            Assert.fail('Expected a handled error');
        } catch (AuraHandledException e) {
            Assert.areEqual('Live order details are unavailable.', e.getMessage());
        }
    }

    @IsTest
    static void everyRequestIsLogged() {
        Test.setMock(HttpCalloutMock.class, new OrdersMock(500));
        Test.startTest();
        String payload = body('evt_a', 'sent', 'ord_1');
        send(payload);
        send(payload);
        call(payload, 'deadbeef');
        call('[]', sign('[]'));
        Test.stopTest();

        Map<String, Apex_Log__c> logs = new Map<String, Apex_Log__c>();
        for (Apex_Log__c log : [
            SELECT Level__c, Result__c, Status_Code__c, Payload__c
            FROM Apex_Log__c
            WHERE Source__c = 'OrderEventRestResource'
        ]) {
            logs.put(log.Result__c + ' ' + log.Status_Code__c, log);
        }
        Assert.areEqual('Info', logs.get('applied 200').Level__c);
        Assert.isTrue(logs.containsKey('duplicate 200'));
        Assert.isNull(logs.get('rejected 401').Payload__c, 'Untrusted bodies are not stored');
        Assert.areEqual('[]', logs.get('rejected 400').Payload__c);
        Assert.isTrue(
            [SELECT COUNT() FROM Apex_Log__c WHERE Source__c = 'OrderEnrichmentJob'] > 0,
            'Failed callouts are logged');
    }

    @IsTest
    static void unexpectedFailureReturns500AndKeepsTheLog() {
        delete [SELECT Id FROM Orders_Settings__c];

        RestResponse response = call(body('evt_a', 'sent', 'ord_1'), 'deadbeef');

        Assert.areEqual(500, response.statusCode);
        Apex_Log__c log = [SELECT Level__c, Message__c, Stack_Trace__c FROM Apex_Log__c];
        Assert.areEqual('Error', log.Level__c);
        Assert.isTrue(log.Message__c.contains('secret is not configured'));
    }

    @IsTest
    static void batchReachesExpectedState() {
        Test.setMock(HttpCalloutMock.class, new OrdersMock(200));
        Test.startTest();
        String results = sendBatch(new List<String>{
            body('evt_001', 'inProgress', 'ord_77d1e9'),
            body('evt_002', 'waitingForParticipant', 'ord_77d1e9'),
            body('evt_001', 'inProgress', 'ord_77d1e9'),
            body('evt_004', 'sent', 'ord_77d1e9'),
            body('evt_003', 'cleared', 'ord_52ab10')
        });
        Test.stopTest();

        Assert.areEqual('applied,applied,duplicate,applied,applied', results);
        Assert.areEqual(1, [SELECT COUNT() FROM External_Order__c
            WHERE Orders_Order_Id__c = 'ord_77d1e9' AND Status__c = 'sent']);
    }

    @IsTest
    static void badItemsDoNotBlockTheRestOfABatch() {
        Test.setMock(HttpCalloutMock.class, new OrdersMock(200));
        Test.startTest();
        String results = sendBatch(new List<String>{
            body('evt_b', 'sent', 'ord_1'),
            '{"nope":1}',
            '42',
            body('evt_c', 'archived', 'ord_1'),
            body('evt_a', 'inProgress', 'ord_1')
        });
        Test.stopTest();

        Assert.areEqual('applied,invalid,invalid,ignored,superseded', results);
        Assert.areEqual(2, [SELECT COUNT() FROM Order_Event__c]);
        Assert.areEqual(2, [SELECT COUNT() FROM Apex_Log__c WHERE Result__c = 'invalid']);
    }

    @IsTest
    static void largestBatchStaysWithinLimits() {
        List<String> items = new List<String>();
        for (Integer i = 0; i < OrderEventRestResource.MAX_BATCH_SIZE; i++) {
            items.add(body('evt_' + i, 'sent', 'ord_' + i));
        }
        Test.setMock(HttpCalloutMock.class, new OrdersMock(200));
        Test.startTest();
        sendBatch(items);
        Test.stopTest();
        Assert.areEqual(OrderEventRestResource.MAX_BATCH_SIZE, [SELECT COUNT() FROM External_Order__c]);
    }

    @IsTest
    static void rejectsEmptyAndOversizedBatches() {
        List<String> items = new List<String>();
        for (Integer i = 0; i <= OrderEventRestResource.MAX_BATCH_SIZE; i++) {
            items.add('{}');
        }
        String oversized = '[' + String.join(items, ',') + ']';

        Assert.areEqual(400, call('[]', sign('[]')).statusCode);
        Assert.areEqual(413, call(oversized, sign(oversized)).statusCode);
        Assert.areEqual(0, [SELECT COUNT() FROM Order_Event__c]);
    }

    private static String sendBatch(List<String> items) {
        String payload = '[' + String.join(items, ',') + ']';
        RestResponse response = call(payload, sign(payload));
        Assert.areEqual(200, response.statusCode, response.responseBody.toString());
        Map<String, Object> parsed =
            (Map<String, Object>) JSON.deserializeUntyped(response.responseBody.toString());
        List<String> results = new List<String>();
        for (Object item : (List<Object>) parsed.get('results')) {
            results.add((String) ((Map<String, Object>) item).get('result'));
        }
        return String.join(results, ',');
    }

    private static String body(String eventId, String status, String orderId) {
        return JSON.serialize(new Map<String, Object>{
            'subscriptionId' => 'sub_test',
            'event' => new Map<String, Object>{
                'id' => eventId, 'type' => 'order.' + status,
                'occurredAt' => '2026-10-12T14:03:11Z', 'version' => '1.0'
            },
            'data' => new Map<String, Object>{
                'orderId' => orderId, 'orderFriendlyId' => 'OR-' + orderId,
                'accountId' => 'acct_8f3c2a', 'accountFriendlyId' => 'AC-260914-017-2231'
            }
        });
    }

    private static String sign(String payload) {
        return WebhookSignatureVerifier.sign(Blob.valueOf(payload), SECRET);
    }

    private static RestResponse call(String payload, String signature) {
        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestBody = Blob.valueOf(payload);
        if (signature != null) {
            RestContext.request.addHeader('Orders-Signature', signature);
        }
        OrderEventRestResource.receive();
        return RestContext.response;
    }

    private static String send(String payload) {
        RestResponse response = call(payload, sign(payload));
        Assert.areEqual(200, response.statusCode, response.responseBody.toString());
        Map<String, Object> parsed =
            (Map<String, Object>) JSON.deserializeUntyped(response.responseBody.toString());
        return (String) parsed.get('result');
    }

    private class OrdersMock implements HttpCalloutMock {
        private final Integer status;
        OrdersMock(Integer status) {
            this.status = status;
        }
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(status);
            response.setBody(request.getEndpoint().contains('/orders/')
                ? '{"participantRef":"p_4411","status":"created","amount":{"value":"1250.00","currency":"USD"},"lines":[],"updatedAt":"2026-10-12T14:03:11Z"}'
                : '{"name":"Northwind Plan Sponsor LLC","status":"active"}');
            return response;
        }
    }
}
