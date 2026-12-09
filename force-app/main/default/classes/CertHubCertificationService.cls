/**
 * Employee certification actions from the site: record result (SITE-08), complete migrated details
 * (CERT-08), add an older certification, record maintenance (SDD 3.1 step 8). Only whitelisted fields
 * are written; status Passed/Failed is the only status the employee can set, and only from Planned.
 */
public without sharing class CertHubCertificationService {
    public class Payload {
        public String certificationId;
        public String status;
        public String examDate;
        public String issueDate;
        public Decimal score;
        public String credentialId;
        public String credentialUrl;
    }

    public class SaveResult {
        public Boolean ok = true;
        public Id recordId;
        public String warning;
        public String newExpiry;
    }

    public static SaveResult recordResult(Id contactId, Id recordId, Payload p) {
        Employee_Certification__c ec = ownedRecord(contactId, recordId);
        Date today = Date.today();
        Date examDate = CertHubUtil.parseDate(p.examDate);
        Date issueDate = CertHubUtil.parseDate(p.issueDate);
        validateCommon(p, examDate, issueDate, today);
        Boolean credentialChanged = false;

        if (ec.Status__c == 'Planned' || ec.Status__c == 'Requested') {
            if (p.status != 'Passed' && p.status != 'Failed') {
                throw CertHubException.of('VALIDATION', 'Choose Passed or Failed.');
            }
            if (examDate == null) {
                throw CertHubException.of('VALIDATION', 'Enter the exam date.');
            }
            if (p.status == 'Passed' && issueDate == null) {
                throw CertHubException.of('VALIDATION', 'Enter the issue date for a passed certification.');
            }
            ec.Status__c = p.status;
        } else if (ec.Status__c == 'Passed') {
            if (ec.Details_Needed__c == true && issueDate == null) {
                throw CertHubException.of('VALIDATION', 'Enter the issue date.');
            }
        } else {
            throw CertHubException.of('NOT_ALLOWED', 'This record can no longer be changed here. Please contact your Coordinator.');
        }
        if (examDate != null) {
            ec.Exam_Date__c = examDate;
        }
        if (issueDate != null) {
            ec.Issue_Date__c = issueDate;
        }
        if (p.score != null) {
            ec.Score__c = p.score;
        }
        String newId = CertHubUtil.truncate(trimToNull(p.credentialId), 80);
        String newUrl = trimToNull(p.credentialUrl);
        if (newId != ec.Credential_ID__c || newUrl != ec.Credential_URL__c) {
            credentialChanged = true;
        }
        ec.Credential_ID__c = newId;
        ec.Credential_URL__c = newUrl;
        if (credentialChanged && ec.Verified__c == true) {
            ec.Verified__c = false; // CERT-04: changed details must be verified again
        }
        update ec;

        SaveResult out = new SaveResult();
        out.recordId = ec.Id;
        if (ec.Status__c == 'Passed') {
            out.warning = duplicateWarning(contactId, ec.Certification__c, ec.Id);
        }
        return out;
    }

    /** Adds an older or self-funded certification (Source = Site). The Coordinator verifies it. */
    public static SaveResult addCertification(Id contactId, Payload p) {
        Id certId = CertHubUtil.toId(p.certificationId);
        List<Certification__c> certs = [SELECT Id FROM Certification__c WHERE Id = :certId LIMIT 1];
        if (certs.isEmpty()) {
            throw CertHubException.of('VALIDATION', 'Choose a certification from the catalog.');
        }
        Date today = Date.today();
        Date examDate = CertHubUtil.parseDate(p.examDate);
        Date issueDate = CertHubUtil.parseDate(p.issueDate);
        validateCommon(p, examDate, issueDate, today);
        if (issueDate == null) {
            throw CertHubException.of('VALIDATION', 'Enter the issue date.');
        }
        Contact emp = [SELECT Id, Coordinator__c FROM Contact WHERE Id = :contactId];
        Employee_Certification__c ec = new Employee_Certification__c(
            Employee__c = contactId,
            Certification__c = certId,
            Status__c = 'Passed',
            Source__c = 'Site',
            Exam_Date__c = examDate,
            Issue_Date__c = issueDate,
            Score__c = p.score,
            Credential_ID__c = CertHubUtil.truncate(trimToNull(p.credentialId), 80),
            Credential_URL__c = trimToNull(p.credentialUrl),
            OwnerId = emp.Coordinator__c != null ? emp.Coordinator__c : CertHubSessionUtil.ownerFor(contactId)
        );
        SaveResult out = new SaveResult();
        out.warning = duplicateWarning(contactId, certId, null);
        insert ec;
        out.recordId = ec.Id;
        return out;
    }

    /** Maintenance keeps a certification current without a new exam; expiry is recalculated by the trigger. */
    public static SaveResult recordMaintenance(Id contactId, Id recordId, Date maintenanceDate) {
        Employee_Certification__c ec = ownedRecord(contactId, recordId);
        if (ec.Status__c != 'Passed' && ec.Status__c != 'Expired') {
            throw CertHubException.of('NOT_ALLOWED', 'Maintenance can only be recorded on a passed certification.');
        }
        if (maintenanceDate == null || maintenanceDate > Date.today()) {
            throw CertHubException.of('VALIDATION', 'Enter the date you completed the maintenance (today or earlier).');
        }
        if (ec.Issue_Date__c != null && maintenanceDate < ec.Issue_Date__c) {
            throw CertHubException.of('VALIDATION', 'The maintenance date cannot be before the issue date.');
        }
        ec.Maintenance_Completed_On__c = maintenanceDate;
        update ec;
        SaveResult out = new SaveResult();
        out.recordId = ec.Id;
        out.newExpiry = CertHubUtil.fmt([SELECT Expiry_Date__c FROM Employee_Certification__c WHERE Id = :ec.Id].Expiry_Date__c);
        return out;
    }

    /** Re-queries by Id scoped to the session employee (SEC-03). */
    public static Employee_Certification__c ownedRecord(Id contactId, Id recordId) {
        if (recordId == null) {
            throw CertHubException.notFound();
        }
        List<Employee_Certification__c> rows = [
            SELECT Id, Employee__c, Certification__c, Status__c, Exam_Date__c, Issue_Date__c, Score__c,
                Credential_ID__c, Credential_URL__c, Verified__c, Details_Needed__c, Maintenance_Completed_On__c
            FROM Employee_Certification__c
            WHERE Id = :recordId AND Employee__c = :contactId
            LIMIT 1
            FOR UPDATE
        ];
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        return rows[0];
    }

    private static void validateCommon(Payload p, Date examDate, Date issueDate, Date today) {
        if (String.isNotBlank(p.examDate) && examDate == null) {
            throw CertHubException.of('VALIDATION', 'Enter a valid exam date.');
        }
        if (String.isNotBlank(p.issueDate) && issueDate == null) {
            throw CertHubException.of('VALIDATION', 'Enter a valid issue date.');
        }
        if (examDate != null && examDate > today) {
            throw CertHubException.of('VALIDATION', 'The exam date cannot be in the future.');
        }
        if (issueDate != null && issueDate > today) {
            throw CertHubException.of('VALIDATION', 'The issue date cannot be in the future.');
        }
        if (p.score != null && (p.score < 0 || p.score > 100)) {
            throw CertHubException.of('VALIDATION', 'Score must be between 0 and 100.');
        }
        String url = trimToNull(p.credentialUrl);
        if (url != null && !(url.startsWithIgnoreCase('https://') || url.startsWithIgnoreCase('http://'))) {
            throw CertHubException.of('VALIDATION', 'The credential URL must start with https://');
        }
        if (url != null && url.length() > 255) {
            throw CertHubException.of('VALIDATION', 'The credential URL is too long.');
        }
    }

    /** CERT-06: renewals create a new record; warn (do not block) when one already exists. */
    private static String duplicateWarning(Id contactId, Id certId, Id excludeId) {
        Integer n = [
            SELECT COUNT() FROM Employee_Certification__c
            WHERE Employee__c = :contactId AND Certification__c = :certId AND Status__c IN ('Passed', 'Expired')
            AND Id != :excludeId
        ];
        return n > 0 ? 'You already have a record for this certification. This one is kept as a renewal.' : null;
    }

    private static String trimToNull(String s) {
        return String.isBlank(s) ? null : s.trim();
    }
}
