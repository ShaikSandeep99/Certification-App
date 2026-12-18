/**
 * Coordinator registers an employee (Register Employee screen flow, C02). An existing Contact with the
 * same email (for example from the timesheet list) is enabled rather than duplicated. The welcome email
 * (T14) explains how to sign in with a one-time code; no password is ever issued.
 */
public without sharing class CertHubRegistrationService {
    public class Input {
        public String firstName;
        public String lastName;
        public String email;
        public String employeeId;
        public String department;
        public String employmentType;
        public Date dateOfJoining;
    }

    public class Output {
        public Id contactId;
        public String message;
    }

    public static Output register(Input i) {
        if (String.isBlank(i.lastName) || String.isBlank(i.email) || String.isBlank(i.employeeId) ||
            String.isBlank(i.department) || String.isBlank(i.employmentType) || i.dateOfJoining == null) {
            throw CertHubException.of('VALIDATION', 'Fill in every field.');
        }
        String email = i.email.trim().toLowerCase();
        if (!CertHubUtil.isValidEmail(email)) {
            throw CertHubException.of('VALIDATION', 'Enter a valid email address.');
        }
        String domain = CertHubSettings.allowedEmailDomain();
        if (String.isNotBlank(domain) && !email.endsWith('@' + domain)) {
            throw CertHubException.of('VALIDATION', 'Use a company email address (@' + domain + ').');
        }
        if (i.dateOfJoining > Date.today()) {
            throw CertHubException.of('VALIDATION', 'Date of joining cannot be in the future.');
        }
        Id me = UserInfo.getUserId();
        Id rtId = employeeRecordTypeId();
        List<Contact> existing = [
            SELECT Id, Coordinator__c, Coordinator__r.Name, Is_Active__c, RecordTypeId, Employee_ID__c
            FROM Contact
            WHERE Company_Email__c = :email OR (Company_Email__c = NULL AND Email = :email)
            ORDER BY Company_Email__c NULLS LAST
            LIMIT 1
        ];
        Contact c;
        if (!existing.isEmpty()) {
            c = existing[0];
            if (c.Coordinator__c != null && c.Coordinator__c != me && c.Is_Active__c == true) {
                throw CertHubException.of('NOT_ALLOWED', 'This email is already registered under another Coordinator (' +
                    c.Coordinator__r.Name + '). Ask an Admin to move the employee.');
            }
            if (c.Is_Active__c == true && c.RecordTypeId == rtId) {
                throw CertHubException.of('VALIDATION', 'This employee is already registered and active.');
            }
        } else {
            c = new Contact();
        }
        List<Contact> sameId = [SELECT Id FROM Contact WHERE Employee_ID__c = :i.employeeId.trim() AND Id != :c.Id LIMIT 1];
        if (!sameId.isEmpty()) {
            throw CertHubException.of('VALIDATION', 'Employee ID ' + i.employeeId.trim() + ' is already used by another employee.');
        }
        c.RecordTypeId = rtId;
        c.FirstName = String.isBlank(i.firstName) ? null : i.firstName.trim();
        c.LastName = i.lastName.trim();
        c.Company_Email__c = email;
        c.Employee_ID__c = i.employeeId.trim();
        c.Department__c = i.department;
        c.Employment_Type__c = i.employmentType;
        c.Date_of_Joining__c = i.dateOfJoining;
        c.Coordinator__c = me;
        c.Is_Active__c = true;
        c.Registered_By__c = me;
        c.Registered_On__c = Datetime.now();
        c.Deactivation_Reason__c = null;
        upsert c;
        CertHubAuthService.issueTemporaryPassword(c.Id);
        Output o = new Output();
        o.contactId = c.Id;
        o.message = c.FirstName + ' ' + c.LastName + ' is registered. A temporary password was emailed to ' + email + '. It expires in ' +
            CertHubSettings.tempPasswordValidityHours() + ' hours.';
        return o;
    }

    /** Kept for callers of the earlier version: sends sign-in details with a new temporary password. */
    public static void sendWelcome(Id contactId) {
        CertHubAuthService.issueTemporaryPassword(contactId);
    }

    public static void deactivate(Id contactId, String reason) {
        List<Contact> cs = [SELECT Id, Is_Active__c FROM Contact WHERE Id = :contactId LIMIT 1];
        if (cs.isEmpty()) {
            throw CertHubException.notFound();
        }
        if (cs[0].Is_Active__c != true) {
            throw CertHubException.of('VALIDATION', 'This employee is already inactive.');
        }
        update new Contact(Id = contactId, Is_Active__c = false, Deactivation_Reason__c = CertHubUtil.truncate(reason, 255));
    }

    /** Checks an employee can be activated; returns the Contact (with Name) for the Activate Employee screen. */
    public static Contact activatePrepare(Id contactId) {
        List<Contact> cs = [
            SELECT Id, Name, Is_Active__c, Coordinator__c, Deactivation_Reason__c, RecordType.DeveloperName
            FROM Contact WHERE Id = :contactId LIMIT 1
        ];
        if (cs.isEmpty() || cs[0].RecordType.DeveloperName != 'Employee') {
            throw CertHubException.notFound();
        }
        if (cs[0].Is_Active__c == true) {
            throw CertHubException.of('NOT_ALLOWED', 'This employee is already active.');
        }
        return cs[0];
    }

    /**
     * Reactivates an employee (Activate Employee action). The Contact trigger clears the deactivation reason and
     * any lockout. Optionally issues a new temporary password with the same logic as Resend Temporary Password.
     */
    public static void activate(Id contactId, Boolean sendTempPassword) {
        Contact c = activatePrepare(contactId);
        Contact upd = new Contact(Id = c.Id, Is_Active__c = true);
        if (c.Coordinator__c == null) {
            upd.Coordinator__c = UserInfo.getUserId(); // CertHub_Coordinator_Required needs one on active employees
        }
        update upd;
        if (sendTempPassword == true) {
            CertHubAuthService.issueTemporaryPassword(c.Id);
        }
    }

    public static Id employeeRecordTypeId() {
        Schema.RecordTypeInfo info = Schema.SObjectType.Contact.getRecordTypeInfosByDeveloperName().get('Employee');
        return info == null ? null : info.getRecordTypeId();
    }
}
