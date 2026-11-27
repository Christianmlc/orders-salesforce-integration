// Removes the sample data so the simulation can be run again.
delete [SELECT Id FROM Order_Event__c WHERE Event_Id__c IN ('evt_001', 'evt_002', 'evt_003', 'evt_004')];
delete [SELECT Id FROM External_Order__c WHERE Orders_Order_Id__c IN ('ord_77d1e9', 'ord_52ab10')];
delete [SELECT Id FROM Account WHERE Orders_Account_Id__c = 'acct_8f3c2a'];
delete [SELECT Id FROM Apex_Log__c WHERE Orders_Order_Id__c IN ('ord_77d1e9', 'ord_52ab10')];
