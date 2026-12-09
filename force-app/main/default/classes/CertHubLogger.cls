/**
 * Writes CertHub_Log__c rows without personal data or secrets (NFR-09). Returns the log number so a
 * friendly error can show a reference (for example LOG-000123).
 */
public without sharing class CertHubLogger {
    public static String log(String source, Exception ex, Id recordId) {
        String msg = ex == null ? '' : ex.getTypeName() + ': ' + ex.getMessage() + '\n' + ex.getStackTraceString();
        return log(source, msg, 'Error', recordId);
    }

    public static String log(String source, String message, String severity, Id recordId) {
        try {
            CertHub_Log__c row = new CertHub_Log__c(
                Source__c = CertHubUtil.truncate(source, 120),
                Severity__c = severity == null ? 'Error' : severity,
                Message__c = CertHubUtil.truncate(scrub(message), 5000),
                Record_Id__c = recordId == null ? null : String.valueOf(recordId),
                Occurred_On__c = Datetime.now()
            );
            insert row;
            return [SELECT Name FROM CertHub_Log__c WHERE Id = :row.Id].Name;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'CertHubLogger failed: ' + e.getMessage());
            return null;
        }
    }

    /** Removes anything that could be a code, token or email address. */
    public static String scrub(String s) {
        if (s == null) {
            return null;
        }
        String out = s.replaceAll('[A-Fa-f0-9]{32,}', '[redacted]');
        out = out.replaceAll('\\b\\d{6}\\b', '[redacted]');
        out = out.replaceAll('[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}', '[email]');
        return out;
    }
}
