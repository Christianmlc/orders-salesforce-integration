/** Verifies the hex HMAC-SHA256 signature computed over the raw request bytes. */
public with sharing class WebhookSignatureVerifier {
    public class ConfigurationException extends Exception {}

    public static Boolean isValid(Blob rawBody, String signature) {
        if (rawBody == null || String.isBlank(signature)) {
            return false;
        }
        return constantTimeEquals(sign(rawBody, secret()), signature.trim().toLowerCase());
    }

    @TestVisible
    private static String sign(Blob rawBody, String key) {
        return EncodingUtil.convertToHex(Crypto.generateMac('hmacSHA256', rawBody, Blob.valueOf(key)));
    }

    private static String secret() {
        String value = Orders_Settings__c.getOrgDefaults().Webhook_Secret__c;
        if (String.isBlank(value)) {
            // Surfaces as a 500, so events are retried instead of being rejected as forged.
            throw new ConfigurationException('Orders webhook secret is not configured');
        }
        return value;
    }

    /** Compares every character so response time does not reveal how much matched. */
    private static Boolean constantTimeEquals(String expected, String actual) {
        if (expected.length() != actual.length()) {
            return false;
        }
        Integer difference = 0;
        for (Integer i = 0; i < expected.length(); i++) {
            difference |= expected.charAt(i) ^ actual.charAt(i);
        }
        return difference == 0;
    }
}
