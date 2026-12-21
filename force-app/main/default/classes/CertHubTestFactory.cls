/** Shared test data for CertHub tests (SDD 13.2). */
@IsTest
public class CertHubTestFactory {
    private static Integer seq = 0;

    /**
     * Domain for test employee emails. The CertHub_Email_Domain validation rule reads the org's real CertHub Setting
     * (tests cannot override custom metadata in a formula), so test data must use the configured domain when one is set.
     */
    public static String emailDomain() {
        CertHub_Setting__mdt real = CertHub_Setting__mdt.getInstance('Default');
        String d = real == null ? null : real.Allowed_Email_Domain__c;
        return String.isBlank(d) ? 'example.com' : d.trim().toLowerCase();
    }

    /** Deterministic settings for tests: the given user is Coordinator; no backup, no domain rule. */
    public static CertHub_Setting__mdt useSettings(User coordinator) {
        CertHub_Setting__mdt s = CertHubSettings.defaults();
        s.Coordinator_Username__c = coordinator == null ? UserInfo.getUserName() : coordinator.Username;
        s.Backup_Approver_Username__c = null;
        s.Allowed_Email_Domain__c = null;
        s.Org_Wide_Email_Address__c = null;
        s.Site_URL__c = 'https://certhub.example.com';
        s.Password_Hash_Iterations__c = 500; // lowest allowed value keeps tests fast
        CertHubSettings.cached = s;
        return s;
    }

    public static CertHub_Setting__mdt useSettings() {
        return useSettings(null);
    }

    /** Grants or denies CertHub custom permissions for the running user (no extra users needed). */
    public static void permissions(Boolean manage, Boolean admin) {
        CertHubPermissions.overrides.put('CertHub_Manage', manage);
        CertHubPermissions.overrides.put('CertHub_Admin', admin);
    }

    public static Id employeeRecordTypeId() {
        return CertHubRegistrationService.employeeRecordTypeId();
    }

    public static Contact employee(String firstName, String employmentType, Date dateOfJoining, Id coordinatorId) {
        seq++;
        String key = firstName.toLowerCase() + seq + String.valueOf(Math.abs(Crypto.getRandomInteger())).left(6);
        Contact c = new Contact(
            RecordTypeId = employeeRecordTypeId(),
            FirstName = firstName,
            LastName = 'Tester',
            Company_Email__c = key + '@' + emailDomain(),
            Employee_ID__c = 'EMP-' + key.right(10),
            Department__c = 'Salesforce',
            Employment_Type__c = employmentType,
            Date_of_Joining__c = dateOfJoining,
            Coordinator__c = coordinatorId == null ? UserInfo.getUserId() : coordinatorId,
            Is_Active__c = true
        );
        insert c;
        return c;
    }

    /** Full-time employee who meets every general rule (2 years of service and one passed certification). */
    public static Contact eligibleFullTime(String firstName, Id coordinatorId, Certification__c heldCert) {
        Contact c = employee(firstName, 'Full-time', Date.today().addYears(-2), coordinatorId);
        passed(c.Id, heldCert.Id, Date.today().addMonths(-2));
        return c;
    }

    public static Certification__c cert(String name, Decimal cost, Id prerequisiteId) {
        seq++;
        Certification__c c = new Certification__c(
            Name = name,
            Vendor__c = 'Salesforce',
            Product_Family__c = 'Developer',
            Level__c = 'Professional',
            Exam_Code__c = 'EX-' + seq + '-' + String.valueOf(Math.abs(Crypto.getRandomInteger())).left(5),
            Cost__c = cost,
            Validity_Months__c = 12,
            Prerequisite__c = prerequisiteId,
            Is_Active__c = true,
            Exam_Link__c = 'https://example.com/exam'
        );
        insert c;
        return c;
    }

    public static Employee_Certification__c passed(Id contactId, Id certId, Date issueDate) {
        Employee_Certification__c ec = new Employee_Certification__c(
            Employee__c = contactId,
            Certification__c = certId,
            Status__c = 'Passed',
            Source__c = 'Coordinator',
            Exam_Date__c = issueDate,
            Issue_Date__c = issueDate,
            Credential_ID__c = 'CRED-' + seq
        );
        insert ec;
        return ec;
    }

    public static Exam_Voucher__c voucher(Id certId, String voucherType, Date expiry) {
        Exam_Voucher__c v = new Exam_Voucher__c(
            Certification__c = certId,
            Voucher_Type__c = voucherType,
            Cost__c = 20000,
            Purchase_Date__c = expiry.addMonths(-6) < Date.today() ? expiry.addMonths(-6) : Date.today(),
            Expiry_Date__c = expiry,
            Status__c = 'Available'
        );
        insert v;
        return v;
    }

    /** A Submitted request created through the trigger (eligibility, snapshots and money stamped there). */
    public static Voucher_Request__c submitted(Contact emp, Certification__c cert) {
        Voucher_Request__c r = new Voucher_Request__c(
            Employee__c = emp.Id,
            Certification__c = cert.Id,
            Status__c = 'Submitted',
            Preferred_Exam_Date__c = Date.today().addDays(20),
            Justification__c = 'Needed for a client project.',
            Declaration_Accepted_On__c = Datetime.now(),
            Declaration_Version__c = 'v1'
        );
        insert r;
        return [SELECT Id, Name, Status__c, Employee__c, Certification__c, Voucher_Type__c, Financial_Year__c, OwnerId,
                Approver__c, Preferred_Exam_Date__c FROM Voucher_Request__c WHERE Id = :r.Id];
    }

    public static Voucher_Request__c approved(Contact emp, Certification__c cert) {
        Voucher_Request__c r = submitted(emp, cert);
        r.Status__c = 'Approved';
        update r;
        return r;
    }

    /** Approved request with an assigned voucher (as the Assign Voucher flow leaves it). */
    public static Voucher_Request__c assigned(Contact emp, Certification__c cert, Date voucherExpiry) {
        Voucher_Request__c r = approved(emp, cert);
        // the request may have no type yet (nothing was in stock at submit); a 50% voucher is a typical one
        Exam_Voucher__c v = voucher(cert.Id, r.Voucher_Type__c != null ? r.Voucher_Type__c : CertHubSettings.VOUCHER_HALF, voucherExpiry);
        v.Status__c = 'Assigned';
        v.Assigned_Employee__c = emp.Id;
        v.Voucher_Request__c = r.Id;
        v.Assigned_On__c = Date.today();
        v.Code_Last4__c = 'AB12';
        update v;
        r.Voucher__c = v.Id;
        r.Status__c = 'Voucher Assigned';
        update r;
        return r;
    }

    /** Opens a site session and returns the token. */
    public static String session(Id contactId) {
        return CertHubSessionUtil.openSession(contactId);
    }
}
