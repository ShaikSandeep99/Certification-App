/**
 * Backstop for every channel (site, Lightning, Data Loader, API) - D-09:
 *  - new requests: defaults, snapshots and the full eligibility check
 *  - status transitions only along the allowed lifecycle (REQ-08)
 *  - yearly limit and "not already certified" (CERT-06) re-checked on approval (D-10)
 *  - T1 on creation, T3 on rejection, Planned certification when the exam is scheduled (CERT-07)
 */
public without sharing class VoucherRequestTriggerHandler {
    public static final Map<String, Set<String>> ALLOWED = new Map<String, Set<String>>{
        'Draft' => new Set<String>{ 'Submitted', 'Cancelled' },
        'Submitted' => new Set<String>{ 'Approved', 'Rejected', 'Cancelled' },
        'Approved' => new Set<String>{ 'Voucher Assigned', 'Cancelled' },
        'Voucher Assigned' => new Set<String>{ 'Exam Scheduled', 'Completed', 'Voucher Expired (Unused)', 'Cancelled' },
        'Exam Scheduled' => new Set<String>{ 'Completed', 'Voucher Expired (Unused)', 'Cancelled' }
    };

    public static void beforeInsert(List<Voucher_Request__c> rows) {
        Set<Id> empIds = new Set<Id>();
        Set<Id> certIds = new Set<Id>();
        for (Voucher_Request__c r : rows) {
            if (r.Status__c == null) {
                r.Status__c = 'Submitted';
            }
            if (r.Employee__c != null) {
                empIds.add(r.Employee__c);
            }
            if (r.Certification__c != null) {
                certIds.add(r.Certification__c);
            }
        }
        Map<Id, Contact> emps = CertHubEligibilityService.loadEmployees(empIds);
        Map<Id, Certification__c> certs = CertHubEligibilityService.loadCertifications(certIds);
        CertHubEligibilityService.Context ctx = CertHubEligibilityService.loadContext(empIds);
        CertHubEligibilityService.loadStock(ctx, certIds); // voucher type snapshot from stock, one query
        Date today = Date.today();
        for (Voucher_Request__c r : rows) {
            if (r.Status__c != 'Submitted' && r.Status__c != 'Draft') {
                r.addError('New requests must start as Submitted.');
                continue;
            }
            Contact emp = emps.get(r.Employee__c);
            Certification__c cert = certs.get(r.Certification__c);
            if (emp == null || cert == null) {
                continue; // validation rule reports the missing lookup
            }
            if (r.Request_Date__c == null) {
                r.Request_Date__c = today;
            }
            CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(emp, cert, r.Request_Date__c, null, ctx);
            if (r.Status__c == 'Submitted' && !res.eligible) {
                r.addError(res.failedText());
                continue;
            }
            if (r.Voucher_Type__c == null && r.Estimated_Cost__c == null) {
                CertHubEligibilityService.stamp(r, emp, res);
            } else if (r.Financial_Year__c == null) {
                r.Financial_Year__c = res.financialYear;
            }
            if (r.Department__c == null) {
                r.Department__c = emp.Department__c;
            }
            if (r.Employment_Type__c == null) {
                r.Employment_Type__c = emp.Employment_Type__c;
            }
            if (r.Approver__c == null) {
                r.Approver__c = CertHubEligibilityService.approverFor(emp);
            }
            if (emp.Coordinator__c != null && r.OwnerId != emp.Coordinator__c) {
                r.OwnerId = emp.Coordinator__c;
            }
            // count this request in the context so a second row for the same employee in one load is checked too
            ctx.requestsByEmployee.get(emp.Id).add(new Voucher_Request__c(
                Employee__c = emp.Id, Certification__c = cert.Id, Status__c = r.Status__c, Financial_Year__c = r.Financial_Year__c
            ));
        }
    }

    public static void beforeUpdate(List<Voucher_Request__c> rows, Map<Id, Voucher_Request__c> oldMap) {
        List<Voucher_Request__c> approvals = new List<Voucher_Request__c>();
        for (Voucher_Request__c r : rows) {
            Voucher_Request__c old = oldMap.get(r.Id);
            if (r.Status__c == old.Status__c) {
                continue;
            }
            Set<String> allowed = ALLOWED.get(old.Status__c);
            if (allowed == null || !allowed.contains(r.Status__c)) {
                r.Status__c.addError('Status cannot change from ' + old.Status__c + ' to ' + r.Status__c + '.');
                continue;
            }
            if (r.Status__c == 'Approved') {
                if (r.Approval_Date__c == null) {
                    r.Approval_Date__c = Date.today();
                }
                approvals.add(r);
            }
            if (r.Status__c == 'Cancelled' && r.Cancelled_On__c == null) {
                r.Cancelled_On__c = Datetime.now();
            }
        }
        if (approvals.isEmpty()) {
            return;
        }
        Set<Id> empIds = new Set<Id>();
        Set<Id> certIds = new Set<Id>();
        for (Voucher_Request__c r : approvals) {
            empIds.add(r.Employee__c);
            certIds.add(r.Certification__c);
        }
        CertHubEligibilityService.Context ctx = CertHubEligibilityService.loadContext(empIds);
        Map<Id, Certification__c> certs = CertHubEligibilityService.loadCertifications(certIds);
        Integer limitFy = CertHubSettings.vouchersPerFy();
        Date today = Date.today();
        for (Voucher_Request__c r : approvals) {
            // CERT-06: the employee may have passed this certification since the request was submitted
            Certification__c cert = certs.get(r.Certification__c);
            if (cert != null) {
                CertHubEligibilityService.Rule held = CertHubEligibilityService.notAlreadyCertified(
                    cert, CertHubEligibilityService.validPassed(ctx.certsByEmployee.get(r.Employee__c), today));
                if (!held.passed) {
                    r.addError('Cannot approve: the employee already holds ' + cert.Name + ' (CERT-06).');
                    continue;
                }
            }
            Integer counted = 0;
            for (Voucher_Request__c other : ctx.requestsByEmployee.get(r.Employee__c)) {
                if (other.Id != r.Id && other.Financial_Year__c == r.Financial_Year__c &&
                    CertHubEligibilityService.COUNTED_STATUSES.contains(other.Status__c)) {
                    counted++;
                }
            }
            if (counted >= limitFy) {
                r.addError('Cannot approve: this employee has already used the voucher for FY ' + r.Financial_Year__c + ' (ELG-03).');
            }
        }
    }

    public static void afterInsert(List<Voucher_Request__c> rows) {
        List<Id> submitted = new List<Id>();
        for (Voucher_Request__c r : rows) {
            if (r.Status__c == 'Submitted') {
                submitted.add(r.Id);
            }
        }
        if (submitted.isEmpty()) {
            return;
        }
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Voucher_Request__c r : loadForEmail(submitted)) {
            Map<String, String> t = tokens(r);
            mails.add(CertHubEmailService.build(CertHubEmailService.T1, r.Employee__c, null, t));
            if (r.Approver__c != null) {
                mails.add(CertHubEmailService.build(CertHubEmailService.T1C, r.Approver__c, null, t));
            }
        }
        CertHubEmailService.send(mails, 'VoucherRequestTrigger.T1');
    }

    public static void afterUpdate(List<Voucher_Request__c> rows, Map<Id, Voucher_Request__c> oldMap) {
        List<Id> rejected = new List<Id>();
        List<Voucher_Request__c> scheduled = new List<Voucher_Request__c>();
        for (Voucher_Request__c r : rows) {
            Voucher_Request__c old = oldMap.get(r.Id);
            if (r.Status__c == old.Status__c) {
                continue;
            }
            if (r.Status__c == 'Rejected') {
                rejected.add(r.Id);
            } else if (r.Status__c == 'Exam Scheduled') {
                scheduled.add(r);
            }
        }
        if (!rejected.isEmpty()) {
            List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
            for (Voucher_Request__c r : loadForEmail(rejected)) {
                Map<String, String> t = tokens(r);
                t.put('Reason', r.Rejection_Reason__c);
                mails.add(CertHubEmailService.build(CertHubEmailService.T3, r.Employee__c, null, t));
            }
            CertHubEmailService.send(mails, 'VoucherRequestTrigger.T3');
        }
        if (!scheduled.isEmpty()) {
            createPlannedCertifications(scheduled);
        }
    }

    /**
     * CERT-07: a Planned record for the request when the exam is scheduled. CERT-06 allows one record per employee
     * and certification, so an existing record (for example Failed or Expired) is reused: it is linked to this
     * request, set to Planned and its old result is cleared. A new record is inserted only when none exists.
     */
    private static void createPlannedCertifications(List<Voucher_Request__c> rows) {
        Set<Id> ids = new Set<Id>();
        Set<String> keys = new Set<String>();
        for (Voucher_Request__c r : rows) {
            ids.add(r.Id);
            keys.add(EmployeeCertificationTriggerHandler.keyOf(r.Employee__c, r.Certification__c));
        }
        Set<Id> already = new Set<Id>();
        Map<String, Employee_Certification__c> byKey = new Map<String, Employee_Certification__c>();
        for (Employee_Certification__c ec : [
            SELECT Id, Voucher_Request__c, Duplicate_Key__c FROM Employee_Certification__c
            WHERE Voucher_Request__c IN :ids OR Duplicate_Key__c IN :keys
        ]) {
            if (ec.Voucher_Request__c != null && ids.contains(ec.Voucher_Request__c)) {
                already.add(ec.Voucher_Request__c);
            }
            byKey.put(ec.Duplicate_Key__c, ec);
        }
        Map<Id, Employee_Certification__c> updates = new Map<Id, Employee_Certification__c>();
        Map<String, Employee_Certification__c> inserts = new Map<String, Employee_Certification__c>();
        for (Voucher_Request__c r : rows) {
            if (already.contains(r.Id)) {
                continue;
            }
            String key = EmployeeCertificationTriggerHandler.keyOf(r.Employee__c, r.Certification__c);
            Employee_Certification__c existing = byKey.get(key);
            if (existing != null) {
                updates.put(existing.Id, new Employee_Certification__c(
                    Id = existing.Id,
                    Voucher_Request__c = r.Id,
                    Status__c = 'Planned',
                    Exam_Date__c = r.Scheduled_Exam_Date__c,
                    Source__c = 'Site',
                    // the previous attempt's result no longer applies
                    Issue_Date__c = null,
                    Score__c = null,
                    Credential_ID__c = null,
                    Credential_URL__c = null,
                    Verified__c = false,
                    Verified_By__c = null,
                    Verified_On__c = null,
                    Maintenance_Completed_On__c = null,
                    Alert_90_Sent_On__c = null,
                    Alert_60_Sent_On__c = null,
                    Alert_30_Sent_On__c = null,
                    Details_Needed__c = false
                ));
            } else if (!inserts.containsKey(key)) {
                inserts.put(key, new Employee_Certification__c(
                    Employee__c = r.Employee__c,
                    Certification__c = r.Certification__c,
                    Voucher_Request__c = r.Id,
                    Status__c = 'Planned',
                    Exam_Date__c = r.Scheduled_Exam_Date__c,
                    Source__c = 'Site',
                    OwnerId = r.OwnerId
                ));
            }
        }
        update updates.values();
        insert inserts.values();
    }

    /** Review screen, T1 and T1C: the snapshot type when known. */
    public static String voucherTypeText(String voucherType) {
        return String.isBlank(voucherType) ? 'Voucher type set when a voucher is purchased' : voucherType;
    }

    private static List<Voucher_Request__c> loadForEmail(List<Id> ids) {
        return [
            SELECT Id, Name, Employee__c, Employee__r.FirstName, Employee__r.Name, Approver__c, Certification__r.Name,
                Preferred_Exam_Date__c, Rejection_Reason__c, Financial_Year__c, Employee__r.Coordinator__r.Name,
                Voucher_Type__c, Justification__c
            FROM Voucher_Request__c WHERE Id IN :ids
        ];
    }

    private static Map<String, String> tokens(Voucher_Request__c r) {
        return new Map<String, String>{
            'FirstName' => r.Employee__r.FirstName,
            'EmployeeName' => r.Employee__r.Name,
            'RequestNumber' => r.Name,
            'Certification' => r.Certification__r.Name,
            'PreferredDate' => CertHubUtil.fmt(r.Preferred_Exam_Date__c),
            'FinancialYear' => r.Financial_Year__c,
            'VoucherType' => voucherTypeText(r.Voucher_Type__c),
            'Justification' => r.Justification__c,
            'CoordinatorName' => r.Employee__r.Coordinator__r == null ? 'your Coordinator' : r.Employee__r.Coordinator__r.Name,
            'RecordUrl' => CertHubEmailService.recordUrl(r.Id)
        };
    }
}
