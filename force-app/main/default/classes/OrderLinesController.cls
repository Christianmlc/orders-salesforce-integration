/** Reads an order's lines live from Orders for the record page component. Nothing is stored. */
public with sharing class OrderLinesController {
    @AuraEnabled(cacheable=true)
    public static OrdersApiClient.OrderDetails getDetails(Id recordId) {
        // User mode: only people who can see the record can read its live details.
        External_Order__c record = [
            SELECT Orders_Order_Id__c
            FROM External_Order__c
            WHERE Id = :recordId
            WITH USER_MODE
        ];
        try {
            return new OrdersApiClient().getOrder(record.Orders_Order_Id__c);
        } catch (OrdersApiClient.ApiException e) {
            System.debug(LoggingLevel.ERROR, e.getMessage());
            AuraHandledException error = new AuraHandledException('Live order details are unavailable.');
            error.setMessage('Live order details are unavailable.');
            throw error;
        }
    }
}
