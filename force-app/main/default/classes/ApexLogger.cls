/**
 * Writes Apex_Log__c records. Logging is best effort: it must never change the outcome
 * of the work being logged. Records are lost if the surrounding transaction fails with
 * an unhandled exception.
 */
public without sharing class ApexLogger {
    public enum Level { INFO, WARNING, ERROR }

    private static final Integer LONG_TEXT_LENGTH = 32768;
    private static final Integer ID_LENGTH = 80;

    public static Apex_Log__c entry(Level level, String source, String message) {
        return new Apex_Log__c(
            Level__c = level.name().toLowerCase().capitalize(),
            Source__c = truncate(source, ID_LENGTH),
            Message__c = truncate(message, LONG_TEXT_LENGTH)
        );
    }

    public static void save(List<Apex_Log__c> entries) {
        try {
            for (Apex_Log__c log : entries) {
                log.Stack_Trace__c = truncate(log.Stack_Trace__c, LONG_TEXT_LENGTH);
                log.Payload__c = truncate(log.Payload__c, LONG_TEXT_LENGTH);
            }
            for (Database.SaveResult result : Database.insert(entries, false)) {
                if (!result.isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'Log not saved: ' + result.getErrors()[0].getMessage());
                }
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Logging failed: ' + e.getMessage());
        }
    }

    private static String truncate(String value, Integer length) {
        return value == null ? null : value.abbreviate(length);
    }
}
