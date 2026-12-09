/**
 * Voucher request lifecycle actions: submit (site), cancel (site or Coordinator), schedule exam (site),
 * approve and reject (Coordinator). Status transitions are also guarded by VoucherRequestTriggerHandler.
 */
public without sharing class CertHubRequestService {
    public class SubmitResult {
        public Boolean ok = false;
        public Id requestId;
        public String requestNumber;
        public List<CertHubEligibilityService.Rule> failedRules = new List<CertHubEligibilityService.Rule>();
    }

    // ------------------------------------------------------------------ submit (site)
    public static SubmitResult submit(Id contactId, Id certificationId, Date preferredDate, String justification, Boolean declarationAccepted) {
        SubmitResult out = new SubmitResult();
        // lock the employee row so two quick submissions cannot both pass (SDD 8.3 step 1)
        Contact emp = CertHubEligibilityService.loadEmployee(contactId, true);
        if (emp == null) {
            throw CertHubException.session();
        }
        Map<Id, Certification__c> certs = CertHubEligibilityService.loadCertifications(new Set<Id>{ certificationId });
        Certification__c cert = certs.get(certificationId);
        if (cert == null) {
            throw CertHubException.notFound();
        }
        Date today = Date.today();
        CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(emp, cert, today, null);
        List<CertHubEligibilityService.Rule> failed = res.failed();
        if (preferredDate == null || preferredDate < today) {
            failed.add(new CertHubEligibilityService.Rule('VAL-03', 'Preferred exam date', false,
                'Preferred exam date (VAL-03): choose today or a later date.'));
        }
        if (String.isBlank(justification)) {
            failed.add(new CertHubEligibilityService.Rule('REQ-01', 'Justification', false,
                'Justification (REQ-01): tell your Coordinator why you need this certification.'));
        }
        if (res.declarationRequired && declarationAccepted != true) {
            failed.add(new CertHubEligibilityService.Rule('ELG-01', 'Declaration', false,
                'Declaration: tick the declaration to continue.'));
        }
        if (!failed.isEmpty()) {
            out.failedRules = failed;
            return out;
        }
        Voucher_Request__c r = new Voucher_Request__c(
            Employee__c = emp.Id,
            Certification__c = cert.Id,
            Status__c = 'Submitted',
            Request_Date__c = today,
            Preferred_Exam_Date__c = preferredDate,
            Justification__c = CertHubUtil.truncate(justification.trim(), 2000),
            Approver__c = CertHubEligibilityService.approverFor(emp),
            OwnerId = emp.Coordinator__c
        );
        CertHubEligibilityService.stamp(r, emp, res);
        if (res.declarationRequired) {
            r.Declaration_Accepted_On__c = Datetime.now();
            r.Declaration_Version__c = res.declarationVersion;
        }
        insert r;
        out.ok = true;
        out.requestId = r.Id;
        out.requestNumber = [SELECT Name FROM Voucher_Request__c WHERE Id = :r.Id].Name;
        return out;
    }

    // ------------------------------------------------------------------ cancel
    /** Employee cancels from the site: only while Submitted or Approved (SITE-06). */
    public static void cancelByEmployee(Id contactId, Id requestId, String reason) {
        Voucher_Request__c r = ownedRequest(contactId, requestId, true);
        if (r.Status__c != 'Submitted' && r.Status__c != 'Approved') {
            throw CertHubException.of('NOT_ALLOWED', 'This request can no longer be cancelled here. Please contact your Coordinator.');
        }
        r.Status__c = 'Cancelled';
        r.Cancelled_On__c = Datetime.now();
        r.Cancelled_By__c = 'Employee';
        r.Cancellation_Reason__c = CertHubUtil.truncate(reason, 255);
        update r;
    }

    /**
     * Coordinator cancels. After a voucher was assigned the Coordinator chooses what happens to it:
     * 'Returned to Available' (code unused and still valid at the vendor) or 'Marked Expired'.
     */
    public static void cancelByCoordinator(Id requestId, String reason, String voucherHandling) {
        List<Voucher_Request__c> rows = [
            SELECT Id, Status__c, Voucher__c FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1 FOR UPDATE
        ];
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        Voucher_Request__c r = rows[0];
        if (!CertHubEligibilityService.OPEN_STATUSES.contains(r.Status__c)) {
            throw CertHubException.of('NOT_ALLOWED', 'Only open requests can be cancelled (current status: ' + r.Status__c + ').');
        }
        if (String.isBlank(reason)) {
            throw CertHubException.of('VALIDATION', 'Enter a cancellation reason.');
        }
        Boolean hasVoucher = r.Voucher__c != null;
        if (hasVoucher && voucherHandling != 'Returned to Available' && voucherHandling != 'Marked Expired') {
            throw CertHubException.of('VALIDATION', 'Choose what happens to the assigned voucher.');
        }
        r.Status__c = 'Cancelled';
        r.Cancelled_On__c = Datetime.now();
        r.Cancelled_By__c = 'Coordinator';
        r.Cancellation_Reason__c = CertHubUtil.truncate(reason, 255);
        if (hasVoucher) {
            r.Voucher_On_Cancellation__c = voucherHandling;
            Exam_Voucher__c v = [SELECT Id, Status__c FROM Exam_Voucher__c WHERE Id = :r.Voucher__c FOR UPDATE];
            if (voucherHandling == 'Returned to Available') {
                v.Status__c = 'Available';
                v.Assigned_Employee__c = null;
                v.Assigned_On__c = null;
                v.Voucher_Request__c = null;
                v.Code_Hash__c = null;
                v.Code_Last4__c = null;
            } else {
                v.Status__c = 'Expired';
            }
            update r;
            update v;
        } else {
            update r;
        }
        // remove the placeholder Planned record created when the exam was scheduled
        delete [SELECT Id FROM Employee_Certification__c WHERE Voucher_Request__c = :r.Id AND Status__c = 'Planned'];
    }

    // ------------------------------------------------------------------ schedule exam (site)
    public static void scheduleExam(Id contactId, Id requestId, Date examDate) {
        Voucher_Request__c r = ownedRequest(contactId, requestId, true);
        if (r.Status__c != 'Voucher Assigned' && r.Status__c != 'Exam Scheduled') {
            throw CertHubException.of('NOT_ALLOWED', 'You can schedule the exam once a voucher has been assigned.');
        }
        Date expiry = r.Voucher__r == null ? null : r.Voucher__r.Expiry_Date__c;
        Date today = Date.today();
        if (examDate == null || examDate < today || (expiry != null && examDate > expiry)) {
            throw CertHubException.of('VALIDATION', 'Choose a date between ' + CertHubUtil.fmt(today) + ' and ' +
                CertHubUtil.fmt(expiry) + ' (the voucher expiry).');
        }
        if (r.Scheduled_Exam_Date__c != examDate) {
            r.Exam_Reminder_Sent_On__c = null;
            r.Result_Reminder_Count__c = 0;
            r.Result_Reminder_Sent_On__c = null;
        }
        r.Scheduled_Exam_Date__c = examDate;
        r.Status__c = 'Exam Scheduled';
        update r;
    }

    // ------------------------------------------------------------------ approve / reject (Coordinator)
    /** Returns the 'Acted As' value, or throws when the running user may not decide. */
    public static String actedAs(Voucher_Request__c r) {
        Id me = UserInfo.getUserId();
        Id backup = CertHubSettings.backupApproverId();
        if (me == r.Approver__c) {
            return (backup != null && me == backup && r.Approver__c != r.Employee__r.Coordinator__c) ? 'Backup Approver' : 'Coordinator';
        }
        if (backup != null && me == backup) {
            return 'Backup Approver';
        }
        if (CertHubPermissions.has('CertHub_Admin')) {
            return 'Admin';
        }
        throw CertHubException.of('NOT_ALLOWED', 'Only the approver for this request (or the Backup Approver) can decide.');
    }

    public static void decide(Id requestId, String decision, String comments) {
        List<Voucher_Request__c> rows = [
            SELECT Id, Status__c, Approver__c, Employee__c, Employee__r.Coordinator__c
            FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1 FOR UPDATE
        ];
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        Voucher_Request__c r = rows[0];
        if (r.Status__c != 'Submitted') {
            throw CertHubException.of('NOT_ALLOWED', 'This request is ' + r.Status__c + ' and cannot be decided again.');
        }
        String acted = actedAs(r);
        if (decision == 'Reject') {
            if (String.isBlank(comments)) {
                throw CertHubException.of('VALIDATION', 'Enter the rejection reason in Comments.');
            }
            r.Status__c = 'Rejected';
            r.Rejection_Reason__c = CertHubUtil.truncate(comments.trim(), 255);
        } else if (decision == 'Approve') {
            r.Status__c = 'Approved';
            r.Approval_Date__c = Date.today();
            r.Approval_Comments__c = CertHubUtil.truncate(comments, 255);
        } else {
            throw CertHubException.of('VALIDATION', 'Choose Approve or Reject.');
        }
        update r; // trigger re-checks the yearly limit on approval (D-10)
        insert new Approval_History__c(
            Voucher_Request__c = r.Id,
            Decision__c = r.Status__c,
            Approver__c = UserInfo.getUserId(),
            Decided_On__c = Datetime.now(),
            Comments__c = CertHubUtil.truncate(comments, 1000),
            Acted_As__c = acted
        );
    }

    // ------------------------------------------------------------------ helpers
    /** Re-queries a request by Id scoped to the session employee (SEC-03). Not found = no access. */
    public static Voucher_Request__c ownedRequest(Id contactId, Id requestId, Boolean lockRow) {
        if (requestId == null) {
            throw CertHubException.notFound();
        }
        List<Voucher_Request__c> rows;
        if (lockRow) {
            rows = [
                SELECT Id, Name, Status__c, Scheduled_Exam_Date__c, Voucher__c, Voucher__r.Expiry_Date__c,
                    Exam_Reminder_Sent_On__c, Result_Reminder_Count__c
                FROM Voucher_Request__c
                WHERE Id = :requestId AND Employee__c = :contactId
                LIMIT 1 FOR UPDATE
            ];
        } else {
            rows = [
                SELECT Id, Name, Status__c, Scheduled_Exam_Date__c, Voucher__c, Voucher__r.Expiry_Date__c,
                    Exam_Reminder_Sent_On__c, Result_Reminder_Count__c
                FROM Voucher_Request__c
                WHERE Id = :requestId AND Employee__c = :contactId
                LIMIT 1
            ];
        }
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        return rows[0];
    }
}
