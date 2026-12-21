/**
 * One invocable action used by the Coordinator screen flows. The flow passes an action name and inputs;
 * this class checks the CertHub_Manage permission, calls the service and returns ok/message and any
 * values the next screen needs. Errors are returned as messages so the flow can show them on a screen.
 *
 * Actions: reviewPrepare, reviewDecide, assignPrepare, assignNoVoucher, assignVoucher, cancelPrepare,
 *          cancel, register, deactivate, activatePrepare, activate, resendTempPassword, verifyPrepare, verify
 */
public without sharing class CertHubFlowActions {
    public class Request {
        @InvocableVariable(label='Action' required=true)
        public String action;
        @InvocableVariable(label='Record Id')
        public Id recordId;
        @InvocableVariable(label='Decision (Approve or Reject)')
        public String decision;
        @InvocableVariable(label='Comments or reason')
        public String comments;
        @InvocableVariable(label='Voucher Id')
        public Id voucherId;
        @InvocableVariable(label='Voucher code (never stored)')
        public String voucherCode;
        @InvocableVariable(label='Voucher handling on cancel')
        public String voucherHandling;
        @InvocableVariable(label='First name')
        public String firstName;
        @InvocableVariable(label='Last name')
        public String lastName;
        @InvocableVariable(label='Company email')
        public String email;
        @InvocableVariable(label='Employee ID')
        public String employeeId;
        @InvocableVariable(label='Department')
        public String department;
        @InvocableVariable(label='Employment type')
        public String employmentType;
        @InvocableVariable(label='Date of joining')
        public Date dateOfJoining;
        @InvocableVariable(label='Email a new temporary password (activate)')
        public Boolean sendTempPassword;
    }

    public class Result {
        @InvocableVariable(label='OK')
        public Boolean ok = false;
        @InvocableVariable(label='Message')
        public String message;
        @InvocableVariable(label='Summary')
        public String summary;
        @InvocableVariable(label='Details')
        public String details;
        @InvocableVariable(label='Details (HTML for display text)')
        public String detailsHtml;
        @InvocableVariable(label='Can act')
        public Boolean canAct = false;
        @InvocableVariable(label='Has voucher')
        public Boolean hasVoucher = false;
        @InvocableVariable(label='Available voucher count')
        public Integer availableCount = 0;
        @InvocableVariable(label='Certification Id')
        public Id certificationId;
        @InvocableVariable(label='Voucher type')
        public String voucherType;
        @InvocableVariable(label='Minimum voucher expiry')
        public Date minExpiry;
        @InvocableVariable(label='Contact Id')
        public Id contactId;
        @InvocableVariable(label='Pre-selected voucher Id (soonest expiry)')
        public Id voucherId;
        @InvocableVariable(label='Valid vouchers (soonest expiry first)')
        public List<Exam_Voucher__c> vouchers;
    }

    @InvocableMethod(label='CertHub: Run Coordinator Action' description='Runs a CertHub Coordinator action from a screen flow.' category='CertHub')
    public static List<Result> run(List<Request> requests) {
        List<Result> out = new List<Result>();
        for (Request req : requests) {
            out.add(runOne(req));
        }
        return out;
    }

    private static Result runOne(Request req) {
        Result res = new Result();
        Savepoint sp = Database.setSavepoint();
        try {
            if (!CertHubPermissions.has('CertHub_Manage')) {
                throw CertHubException.of('NOT_ALLOWED', 'You need the CertHub Coordinator or CertHub Admin permission set.');
            }
            switch on req.action {
                when 'reviewPrepare' {
                    reviewPrepare(req.recordId, res);
                }
                when 'reviewDecide' {
                    CertHubRequestService.decide(req.recordId, req.decision, req.comments);
                    res.ok = true;
                    res.message = req.decision == 'Approve'
                        ? 'Approved. Next step: Assign Voucher on this request.'
                        : 'Rejected. The employee has been emailed the reason.';
                }
                when 'assignPrepare' {
                    CertHubVoucherService.Preparation p = CertHubVoucherService.prepare(req.recordId);
                    res.ok = p.ok;
                    res.canAct = p.ok && p.availableCount > 0;
                    res.message = p.message;
                    res.summary = p.summary;
                    res.availableCount = p.availableCount;
                    res.certificationId = p.certificationId;
                    res.voucherType = p.voucherType;
                    res.minExpiry = p.minExpiry;
                    res.voucherId = p.defaultVoucherId;
                    res.vouchers = p.vouchers;
                }
                when 'assignNoVoucher' {
                    res.message = CertHubVoucherService.noVoucher(req.recordId);
                    res.ok = true;
                }
                when 'assignVoucher' {
                    CertHubVoucherService.assign(req.recordId, req.voucherId, req.voucherCode);
                    res.ok = true;
                    res.message = 'Voucher assigned. The code was emailed to the employee and was not stored in Salesforce.';
                }
                when 'cancelPrepare' {
                    cancelPrepare(req.recordId, res);
                }
                when 'cancel' {
                    CertHubRequestService.cancelByCoordinator(req.recordId, req.comments, req.voucherHandling);
                    res.ok = true;
                    res.message = 'The request was cancelled.';
                }
                when 'register' {
                    CertHubRegistrationService.Input i = new CertHubRegistrationService.Input();
                    i.firstName = req.firstName;
                    i.lastName = req.lastName;
                    i.email = req.email;
                    i.employeeId = req.employeeId;
                    i.department = req.department;
                    i.employmentType = req.employmentType;
                    i.dateOfJoining = req.dateOfJoining;
                    CertHubRegistrationService.Output o = CertHubRegistrationService.register(i);
                    res.ok = true;
                    res.contactId = o.contactId;
                    res.message = o.message;
                }
                when 'deactivate' {
                    CertHubRegistrationService.deactivate(req.recordId, req.comments);
                    res.ok = true;
                    res.message = 'The employee was deactivated. Open site sessions were closed.';
                }
                when 'activatePrepare' {
                    Contact c = CertHubRegistrationService.activatePrepare(req.recordId);
                    res.ok = true;
                    res.canAct = true;
                    res.contactId = c.Id;
                    res.summary = c.Name;
                    res.details = String.isBlank(c.Deactivation_Reason__c) ? null : 'Deactivation reason: ' + c.Deactivation_Reason__c;
                    res.message = 'Ready to activate.';
                }
                when 'activate' {
                    Boolean send = req.sendTempPassword == true;
                    CertHubRegistrationService.activate(req.recordId, send);
                    res.ok = true;
                    res.contactId = req.recordId;
                    res.message = 'The employee was activated.' + (send ? ' A new temporary password was emailed.' : '');
                }
                when 'resendTempPassword' {
                    resendTemporaryPassword(req.recordId);
                    res.ok = true;
                    res.message = 'A new temporary password was emailed to the employee. It expires in ' +
                        CertHubSettings.tempPasswordValidityHours() + ' hours. Any open site sessions were closed.';
                }
                when 'verifyPrepare' {
                    verifyPrepare(req.recordId, res);
                }
                when 'verify' {
                    verify(req.recordId);
                    res.ok = true;
                    res.message = 'The certification is marked as verified.';
                }
                when else {
                    throw CertHubException.of('VALIDATION', 'Unknown action: ' + req.action);
                }
            }
        } catch (CertHubException e) {
            Database.rollback(sp);
            res.ok = false;
            res.canAct = false;
            res.message = e.getMessage();
        } catch (DmlException e) {
            Database.rollback(sp);
            res.ok = false;
            res.canAct = false;
            res.message = e.getDmlMessage(0);
        } catch (Exception e) {
            Database.rollback(sp);
            String ref = CertHubLogger.log('CertHubFlowActions.' + req.action, e, req.recordId);
            res.ok = false;
            res.canAct = false;
            res.message = 'Something went wrong. Reference: ' + (ref == null ? 'n/a' : ref);
        }
        if (res.details != null) {
            res.detailsHtml = res.details.escapeHtml4().replace('\n', '<br/>');
        }
        return res;
    }

    private static void reviewPrepare(Id requestId, Result res) {
        List<Voucher_Request__c> rows = [
            SELECT Id, Name, Status__c, Approver__c, Employee__c, Employee__r.Name, Employee__r.Coordinator__c,
                Employment_Type__c, Certification__c, Certification__r.Name, Preferred_Exam_Date__c, Financial_Year__c,
                Voucher_Type__c, Estimated_Cost__c, Employee_Share__c, Deduction_Amount__c,
                Salary_Deduction_Applicable__c, Justification__c, Declaration_Accepted_On__c, Declaration_Version__c,
                Request_Date__c
            FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1
        ];
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        Voucher_Request__c r = rows[0];
        res.summary = r.Name + ' · ' + r.Employee__r.Name + ' (' + r.Employment_Type__c + ') · ' + r.Certification__r.Name +
            ' · preferred exam date ' + CertHubUtil.fmt(r.Preferred_Exam_Date__c) + ' · FY ' + r.Financial_Year__c;
        String money;
        if (String.isBlank(r.Voucher_Type__c)) {
            money = VoucherRequestTriggerHandler.voucherTypeText(null) + ' (estimated cost ' + CertHubUtil.money(r.Estimated_Cost__c) + ')';
        } else if (r.Employee_Share__c != null && r.Employee_Share__c > 0) {
            money = r.Voucher_Type__c + ' voucher, company pays ' + r.Voucher_Type__c + ' (employee pays ' +
                CertHubUtil.money(r.Employee_Share__c) + ' of ' + CertHubUtil.money(r.Estimated_Cost__c) + ')';
        } else {
            money = r.Voucher_Type__c + ' voucher (estimated cost ' + CertHubUtil.money(r.Estimated_Cost__c) + ')';
        }
        if (r.Salary_Deduction_Applicable__c) {
            money += ' · intern salary deduction ' + CertHubUtil.money(r.Deduction_Amount__c);
        }
        List<String> lines = new List<String>{ 'Voucher: ' + money, 'Justification: ' + (r.Justification__c == null ? '' : r.Justification__c) };
        // eligibility snapshot, re-checked on approval (D-10)
        Contact emp = CertHubEligibilityService.loadEmployee(r.Employee__c, false);
        Certification__c cert = CertHubEligibilityService.loadCertifications(new Set<Id>{ r.Certification__c }).get(r.Certification__c);
        CertHubEligibilityService.Result er = CertHubEligibilityService.evaluate(emp, cert, Date.today(), r.Id);
        lines.add('Eligibility snapshot (re-checked when you approve):');
        for (CertHubEligibilityService.Rule rule : er.rules) {
            lines.add((rule.passed ? '✓ ' : '✕ ') + (rule.passed ? rule.label : rule.message));
        }
        if (r.Declaration_Accepted_On__c != null) {
            lines.add('✓ Declaration accepted ' + CertHubUtil.fmt(r.Declaration_Accepted_On__c) + ' (' + r.Declaration_Version__c + ')');
        }
        res.details = String.join(lines, '\n');
        if (r.Status__c != 'Submitted') {
            res.ok = false;
            res.message = 'This request is ' + r.Status__c + ' and cannot be reviewed again.';
            return;
        }
        CertHubRequestService.actedAs(r); // throws NOT_ALLOWED when the running user may not decide
        res.ok = true;
        res.canAct = true;
        res.message = 'Ready to review.';
    }

    private static void cancelPrepare(Id requestId, Result res) {
        List<Voucher_Request__c> rows = [
            SELECT Id, Name, Status__c, Voucher__c, Voucher__r.Name, Voucher__r.Code_Last4__c, Employee__r.Name,
                Certification__r.Name
            FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1
        ];
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        Voucher_Request__c r = rows[0];
        res.summary = r.Name + ' · ' + r.Employee__r.Name + ' · ' + r.Certification__r.Name + ' · ' + r.Status__c;
        res.hasVoucher = r.Voucher__c != null;
        if (res.hasVoucher) {
            res.details = 'Voucher ' + r.Voucher__r.Name + ' (code ending ' + r.Voucher__r.Code_Last4__c +
                ') is already with the employee. Return it to Available only if the code is unused and still valid at the vendor.';
        }
        if (!CertHubEligibilityService.OPEN_STATUSES.contains(r.Status__c)) {
            res.message = 'Only open requests can be cancelled. This request is ' + r.Status__c + '.';
            return;
        }
        res.ok = true;
        res.canAct = true;
    }

    private static void verifyPrepare(Id recordId, Result res) {
        List<Employee_Certification__c> rows = [
            SELECT Id, Name, Status__c, Verified__c, Employee__r.Name, Certification__r.Name, Issue_Date__c,
                Expiry_Date__c, Credential_ID__c, Credential_URL__c, Proof_File_Name__c
            FROM Employee_Certification__c WHERE Id = :recordId LIMIT 1
        ];
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        Employee_Certification__c ec = rows[0];
        res.summary = ec.Name + ' · ' + ec.Employee__r.Name + ' · ' + ec.Certification__r.Name;
        res.details = 'Issued ' + CertHubUtil.fmt(ec.Issue_Date__c) + ' · expires ' + CertHubUtil.fmt(ec.Expiry_Date__c) +
            '\nCredential ID: ' + (ec.Credential_ID__c == null ? '-' : ec.Credential_ID__c) +
            '\nCredential URL: ' + (ec.Credential_URL__c == null ? '-' : ec.Credential_URL__c) +
            '\nProof file: ' + (ec.Proof_File_Name__c == null ? 'none uploaded' : ec.Proof_File_Name__c);
        if (ec.Status__c != 'Passed') {
            res.message = 'Only Passed certifications can be verified.';
            return;
        }
        if (ec.Verified__c) {
            res.message = 'This certification is already verified.';
            return;
        }
        res.ok = true;
        res.canAct = true;
        res.message = 'Ready to verify.';
    }

    private static void verify(Id recordId) {
        List<Employee_Certification__c> rows = [
            SELECT Id, Status__c, Verified__c FROM Employee_Certification__c WHERE Id = :recordId LIMIT 1 FOR UPDATE
        ];
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        if (rows[0].Status__c != 'Passed') {
            throw CertHubException.of('NOT_ALLOWED', 'Only Passed certifications can be verified.');
        }
        update new Employee_Certification__c(Id = recordId, Verified__c = true);
    }

    /** Only while the employee has no password of their own; after that they use Forgot password on the site. */
    private static void resendTemporaryPassword(Id contactId) {
        List<Contact> cs = [SELECT Id, Is_Active__c, Must_Change_Password__c, RecordType.DeveloperName FROM Contact WHERE Id = :contactId LIMIT 1];
        if (cs.isEmpty() || cs[0].RecordType.DeveloperName != 'Employee') {
            throw CertHubException.notFound();
        }
        Contact c = cs[0];
        if (c.Is_Active__c != true) {
            throw CertHubException.of('VALIDATION', 'The employee is inactive. Use Activate Employee first.');
        }
        if (c.Must_Change_Password__c != true && CertHubAuthService.hasCredential(c.Id)) {
            throw CertHubException.of('VALIDATION', 'This employee has already set their own password. They can use Forgot password on the sign-in page.');
        }
        CertHubAuthService.issueTemporaryPassword(c.Id);
    }
}
