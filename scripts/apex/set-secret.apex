// Shared secret from the exercise spec (a fixture, not a real credential).
Orders_Settings__c settings = Orders_Settings__c.getOrgDefaults();
settings.Webhook_Secret__c = 'orders-takehome-2026';
upsert settings;
