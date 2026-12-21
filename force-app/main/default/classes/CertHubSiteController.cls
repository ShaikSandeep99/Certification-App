/**
 * The ONLY Apex class the site guest user can call (SDD 7.1, 7.2). Rules for every method:
 *  1. Session methods start with CertHubSessionUtil.requireSession(token); the ContactId comes from the
 *     token, never from the browser.
 *  2. Record Ids from the browser are re-queried with Employee__c = session ContactId.
 *  3. Only small DTOs are returned (as JSON), never sObjects. Voucher codes, OTPs and tokens never appear
 *     in a response or a log.
 *  4. Only whitelisted fields are written.
 *  5. Runs without sharing because the guest user has no record access, but only after step 1.
 *  6. All exceptions are caught and returned as friendly messages; technical detail goes to CertHub_Log__c.
 */
public without sharing class CertHubSiteController {
    public CertHubSiteController() {
    }

    // ------------------------------------------------------------------ response envelope
    public class Response {
        public Boolean ok = true;
        public String code;
        public String message;
        public Object data;
    }

    private static String ok(Object data) {
        Response r = new Response();
        r.data = data;
        return JSON.serialize(r, true);
    }

    private static String fail(String code, String message, Object data) {
        Response r = new Response();
        r.ok = false;
        r.code = code;
        r.message = message;
        r.data = data;
        return JSON.serialize(r, true);
    }

    private static String handle(Exception e, String source) {
        if (e instanceof CertHubException) {
            CertHubException ce = (CertHubException) e;
            return fail(ce.code, ce.getMessage(), null);
        }
        if (e instanceof DmlException) {
            DmlException de = (DmlException) e;
            StatusCode sc = de.getDmlType(0);
            if (sc == StatusCode.FIELD_CUSTOM_VALIDATION_EXCEPTION) {
                return fail('VALIDATION', de.getDmlMessage(0), null);
            }
        }
        String ref = CertHubLogger.log('CertHubSiteController.' + source, e, null);
        return fail('ERROR', 'We could not complete that. Please try again in a few minutes. If it keeps happening, ' +
            'contact your Coordinator and mention reference ' + (ref == null ? 'n/a' : ref) + '.', null);
    }

    // ------------------------------------------------------------------ DTOs
    public class LoginDTO {
        public String token;
        public String firstName;
        public Boolean mustChangePassword = false;
    }

    public class RequestDTO {
        public String id;
        public String requestNumber;
        public String certification;
        public String raised;
        public String financialYear;
        public String status;
        public String details;
        public Boolean canCancel = false;
        public Boolean canSchedule = false;
        public String voucherType;
        public String yourShare;
        public String voucherNumber;
        public String voucherExpiry;
        public String voucherExpiryIso;
        public String scheduledDate;
        public String scheduledDateIso;
        public String preferredDate;
        public String assignedOn;
        public Integer voucherDaysLeft;
    }

    public class HomeDTO {
        public String firstName;
        public String fullName;
        public String initials;
        public String email;
        public String department;
        public String employmentType;
        public String dateOfJoining;
        public String coordinatorName;
        public String financialYear;
        public String fyRange;
        public Integer vouchersUsed;
        public Integer vouchersAllowed;
        public Boolean canRequest;
        public String eligibilitySummary;
        public List<String> eligibilityIssues = new List<String>();
        public List<String> actions = new List<String>();
        public List<RequestDTO> requests = new List<RequestDTO>();
        public String todayIso;
    }

    public class CatalogItemDTO {
        public String id;
        public String name;
        public String vendor;
        public String family;
        public String level;
        public String validity;
        public String cost;
        public String prerequisite;
        public Boolean prerequisiteMet = true;
        public String state; // available, completed, inProgress, needsPrereq
        public String description;
        public String examLink;
    }

    public class PreviewDTO {
        public String certificationId;
        public String certification;
        public String employeeName;
        public String department;
        public String coordinatorName;
        public String employmentType;
        public String dateOfJoining;
        public String requestDate;
        public String financialYear;
        public Boolean eligible;
        public List<RuleDTO> rules = new List<RuleDTO>();
        public List<RuleDTO> failedRules = new List<RuleDTO>();
        public String voucherType;
        public String estimatedCost;
        public String companyShare;
        public String employeeShare;
        public Boolean salaryDeduction;
        public String deductionAmount;
        public Boolean declarationRequired;
        public String declarationText;
        public String declarationVersion;
        public Integer sharePct;
        public Integer companyPct;
        public Boolean voucherInStock;
        public String todayIso;
    }

    public class RuleDTO {
        public String id;
        public String label;
        public Boolean passed;
        public String message;
    }

    public class CertDTO {
        public String id;
        public String recordNumber;
        public String certificationId;
        public String certification;
        public String status;
        public String examDate;
        public String examDateIso;
        public String issueDate;
        public String issueDateIso;
        public String expiryDate;
        public Integer daysLeft;
        public Boolean verified;
        public Boolean needsDetails;
        public String source;
        public String requestNumber;
        public String credentialId;
        public String credentialUrl;
        public Decimal score;
        public String proofFileName;
        public String maintenanceDate;
        public Boolean canRecordResult = false;
        public Boolean canEditDetails = false;
        public Boolean canRecordMaintenance = false;
    }

    public class MyCertsDTO {
        public List<CertDTO> certifications = new List<CertDTO>();
        public List<CatalogItemDTO> catalog = new List<CatalogItemDTO>();
        public Integer expiringSoon = 0;
        public Integer needsDetails = 0;
        public String todayIso;
        public Decimal maxUploadMb;
    }

    // ------------------------------------------------------------------ sign-in (password)
    /** Shown on the page so the browser can check the password rules as the employee types. */
    public Integer getPasswordMinLength() {
        return CertHubSettings.passwordMinLength();
    }

    private static String loginResponse(CertHubAuthService.LoginResult r) {
        if (!r.ok) {
            return fail('AUTH', r.message, null);
        }
        LoginDTO d = new LoginDTO();
        d.token = r.token;
        d.firstName = r.firstName;
        d.mustChangePassword = r.mustChangePassword == true;
        return ok(d);
    }

    @RemoteAction
    public static String signIn(String email, String password) {
        try {
            return loginResponse(CertHubAuthService.signIn(email, password));
        } catch (Exception e) {
            return handle(e, 'signIn');
        }
    }

    @RemoteAction
    public static String requestReset(String email) {
        try {
            return ok(new Map<String, String>{ 'message' => CertHubAuthService.requestReset(email) });
        } catch (Exception e) {
            return handle(e, 'requestReset');
        }
    }

    @RemoteAction
    public static String resetPassword(String email, String code, String newPassword) {
        try {
            return loginResponse(CertHubAuthService.resetPassword(email, code, newPassword));
        } catch (Exception e) {
            return handle(e, 'resetPassword');
        }
    }

    @RemoteAction
    public static String changePassword(String token, String currentPassword, String newPassword) {
        try {
            CertHubAuthService.LoginResult r = CertHubAuthService.changePassword(token, currentPassword, newPassword);
            if (!r.ok) {
                return fail('VALIDATION', r.message, null);
            }
            return ok(new Map<String, String>{ 'message' => 'Your password was changed.' });
        } catch (Exception e) {
            return handle(e, 'changePassword');
        }
    }

    @RemoteAction
    public static String logout(String token) {
        try {
            CertHubAuthService.logout(token);
            return ok(null);
        } catch (Exception e) {
            return handle(e, 'logout');
        }
    }

    // ------------------------------------------------------------------ home / my requests
    @RemoteAction
    public static String getHome(String token) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            return ok(buildHome(contactId));
        } catch (Exception e) {
            return handle(e, 'getHome');
        }
    }

    private static HomeDTO buildHome(Id contactId) {
        Contact emp = CertHubEligibilityService.loadEmployee(contactId, false);
        Contact extra = [SELECT Coordinator__r.Name FROM Contact WHERE Id = :contactId];
        Date today = Date.today();
        HomeDTO h = new HomeDTO();
        h.firstName = emp.FirstName;
        h.fullName = emp.Name;
        h.initials = initials(emp);
        h.email = emp.Company_Email__c;
        h.department = emp.Department__c;
        h.employmentType = emp.Employment_Type__c;
        h.dateOfJoining = CertHubUtil.fmt(emp.Date_of_Joining__c);
        h.coordinatorName = extra.Coordinator__r == null ? 'Not set' : extra.Coordinator__r.Name;
        h.financialYear = CertHubSettings.financialYear(today);
        h.fyRange = CertHubUtil.fmt(CertHubSettings.fyStart(today)) + ' - ' + CertHubUtil.fmt(CertHubSettings.fyEnd(today));
        h.vouchersAllowed = CertHubSettings.vouchersPerFy();
        h.todayIso = CertHubUtil.iso(today);

        // general eligibility (without a specific certification)
        CertHubEligibilityService.Result gen = CertHubEligibilityService.evaluate(emp, null, today, null);
        h.vouchersUsed = gen.countedThisFy;
        h.canRequest = true;
        for (CertHubEligibilityService.Rule r : gen.failed()) {
            if (r.id == 'SITE-04' || r.id == 'REQ-04') {
                continue; // certification-specific
            }
            h.canRequest = false;
            h.eligibilityIssues.add(r.message);
        }
        Integer passedCount = CertHubEligibilityService.validPassed(
            [SELECT Id, Status__c, Expiry_Date__c FROM Employee_Certification__c WHERE Employee__c = :contactId AND Status__c = 'Passed'],
            today
        ).size();
        h.eligibilitySummary = emp.Employment_Type__c + ' · joined ' + h.dateOfJoining + ' · ' + passedCount +
            ' passed certification' + (passedCount == 1 ? '' : 's');

        for (Voucher_Request__c r : [
            SELECT Id, Name, Status__c, Request_Date__c, Financial_Year__c, Certification__r.Name, Rejection_Reason__c,
                Preferred_Exam_Date__c, Scheduled_Exam_Date__c, Voucher_Type__c, Voucher__r.Name, Voucher__r.Expiry_Date__c,
                Employee_Share__c, Salary_Deduction_Applicable__c, Deduction_Amount__c,
                Voucher__r.Assigned_On__c, Exam_Outcome__c, Cancellation_Reason__c, LastModifiedDate
            FROM Voucher_Request__c
            WHERE Employee__c = :contactId
            ORDER BY CreatedDate DESC
            LIMIT 100
        ]) {
            RequestDTO d = new RequestDTO();
            d.id = r.Id;
            d.requestNumber = r.Name;
            d.certification = r.Certification__r.Name;
            d.raised = CertHubUtil.fmt(r.Request_Date__c);
            d.financialYear = r.Financial_Year__c;
            d.status = r.Status__c;
            d.voucherType = String.isBlank(r.Voucher_Type__c) ? 'Set when a voucher is purchased' : r.Voucher_Type__c;
            d.yourShare = yourShare(r);
            d.preferredDate = CertHubUtil.fmt(r.Preferred_Exam_Date__c);
            d.scheduledDate = CertHubUtil.fmt(r.Scheduled_Exam_Date__c);
            d.scheduledDateIso = CertHubUtil.iso(r.Scheduled_Exam_Date__c);
            d.canCancel = r.Status__c == 'Submitted' || r.Status__c == 'Approved';
            d.canSchedule = r.Status__c == 'Voucher Assigned' || r.Status__c == 'Exam Scheduled';
            if (r.Voucher__r != null) {
                d.voucherNumber = r.Voucher__r.Name;
                d.voucherExpiry = CertHubUtil.fmt(r.Voucher__r.Expiry_Date__c);
                d.voucherExpiryIso = CertHubUtil.iso(r.Voucher__r.Expiry_Date__c);
                d.assignedOn = CertHubUtil.fmt(r.Voucher__r.Assigned_On__c);
                if (r.Voucher__r.Expiry_Date__c != null) {
                    d.voucherDaysLeft = today.daysBetween(r.Voucher__r.Expiry_Date__c);
                }
            }
            d.details = requestDetails(r, d);
            if (r.Status__c == 'Voucher Assigned' && d.voucherExpiry != null) {
                h.actions.add('Your voucher for ' + d.certification + ' expires on ' + d.voucherExpiry + '. Schedule your exam before then.|' + d.id);
            }
            if (r.Status__c == 'Exam Scheduled' && r.Scheduled_Exam_Date__c != null && r.Scheduled_Exam_Date__c < today) {
                h.actions.add('Your ' + d.certification + ' exam was on ' + d.scheduledDate + '. Record your result under My Certifications.|certs');
            }
            h.requests.add(d);
        }
        return h;
    }

    private static String requestDetails(Voucher_Request__c r, RequestDTO d) {
        String out = '';
        switch on r.Status__c {
            when 'Submitted' { out = 'Waiting for your Coordinator · preferred date ' + d.preferredDate; }
            when 'Approved' { out = 'Approved · your voucher is being arranged'; }
            when 'Voucher Assigned' { out = 'Voucher expires ' + d.voucherExpiry + ' (' + d.voucherDaysLeft + ' days)'; }
            when 'Exam Scheduled' { out = 'Exam on ' + d.scheduledDate + ' · voucher expires ' + d.voucherExpiry; }
            when 'Completed' { out = 'Result: ' + (r.Exam_Outcome__c == null ? 'recorded' : r.Exam_Outcome__c); }
            when 'Rejected' { out = 'Reason: ' + (r.Rejection_Reason__c == null ? '' : r.Rejection_Reason__c); }
            when 'Cancelled' { out = r.Cancellation_Reason__c == null ? 'Cancelled' : 'Cancelled: ' + r.Cancellation_Reason__c; }
            when 'Voucher Expired (Unused)' { out = 'The voucher expired unused. It counts for FY ' + r.Financial_Year__c + '.'; }
        }
        return out;
    }

    @RemoteAction
    public static String cancelRequest(String token, String requestId, String reason) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            CertHubRequestService.cancelByEmployee(contactId, CertHubUtil.toId(requestId), reason);
            return ok(buildHome(contactId));
        } catch (Exception e) {
            return handle(e, 'cancelRequest');
        }
    }

    @RemoteAction
    public static String scheduleExam(String token, String requestId, String examDate) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            Date d = CertHubUtil.parseDate(examDate);
            CertHubRequestService.scheduleExam(contactId, CertHubUtil.toId(requestId), d);
            return ok(new Map<String, String>{ 'examDate' => CertHubUtil.fmt(d) });
        } catch (Exception e) {
            return handle(e, 'scheduleExam');
        }
    }

    // ------------------------------------------------------------------ catalog and request
    @RemoteAction
    public static String getCatalog(String token) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            return ok(buildCatalog(contactId));
        } catch (Exception e) {
            return handle(e, 'getCatalog');
        }
    }

    private static List<CatalogItemDTO> buildCatalog(Id contactId) {
        Date today = Date.today();
        Set<Id> held = new Set<Id>();
        for (Employee_Certification__c ec : CertHubEligibilityService.validPassed(
            [SELECT Id, Certification__c, Status__c, Expiry_Date__c FROM Employee_Certification__c WHERE Employee__c = :contactId AND Status__c = 'Passed'],
            today
        )) {
            held.add(ec.Certification__c);
        }
        Set<Id> inProgress = new Set<Id>();
        for (Voucher_Request__c r : [
            SELECT Certification__c FROM Voucher_Request__c
            WHERE Employee__c = :contactId AND Status__c IN :CertHubEligibilityService.OPEN_STATUSES
        ]) {
            inProgress.add(r.Certification__c);
        }
        List<CatalogItemDTO> out = new List<CatalogItemDTO>();
        for (Certification__c c : [
            SELECT Id, Name, Vendor__c, Product_Family__c, Level__c, Cost__c, Validity_Months__c, Prerequisite__c,
                Prerequisite__r.Name, Description__c, Exam_Link__c
            FROM Certification__c
            WHERE Is_Active__c = TRUE
            ORDER BY Vendor__c, Name
            LIMIT 500
        ]) {
            CatalogItemDTO d = new CatalogItemDTO();
            d.id = c.Id;
            d.name = c.Name;
            d.vendor = c.Vendor__c;
            d.family = c.Product_Family__c;
            d.level = c.Level__c;
            Integer months = c.Validity_Months__c == null ? 0 : c.Validity_Months__c.intValue();
            d.validity = months == 0 ? 'Does not expire' : months + ' months';
            d.cost = CertHubUtil.money(c.Cost__c);
            d.description = c.Description__c;
            d.examLink = c.Exam_Link__c;
            if (c.Prerequisite__c != null) {
                d.prerequisite = c.Prerequisite__r.Name;
                d.prerequisiteMet = held.contains(c.Prerequisite__c);
            }
            if (held.contains(c.Id)) {
                d.state = 'completed';
            } else if (inProgress.contains(c.Id)) {
                d.state = 'inProgress';
            } else if (!d.prerequisiteMet) {
                d.state = 'needsPrereq';
            } else {
                d.state = 'available';
            }
            out.add(d);
        }
        return out;
    }

    @RemoteAction
    public static String getRequestPreview(String token, String certificationId) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            Id certId = CertHubUtil.toId(certificationId);
            Certification__c cert = CertHubEligibilityService.loadCertifications(new Set<Id>{ certId }).get(certId);
            if (cert == null || cert.Is_Active__c != true) {
                throw CertHubException.notFound();
            }
            Contact emp = CertHubEligibilityService.loadEmployee(contactId, false);
            Contact extra = [SELECT Coordinator__r.Name FROM Contact WHERE Id = :contactId];
            Date today = Date.today();
            CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(emp, cert, today, null);
            PreviewDTO p = new PreviewDTO();
            p.certificationId = cert.Id;
            p.certification = cert.Name;
            p.employeeName = emp.Name;
            p.department = emp.Department__c;
            p.coordinatorName = extra.Coordinator__r == null ? 'Not set' : extra.Coordinator__r.Name;
            p.employmentType = emp.Employment_Type__c;
            p.dateOfJoining = CertHubUtil.fmt(emp.Date_of_Joining__c);
            p.requestDate = CertHubUtil.fmt(today);
            p.financialYear = res.financialYear;
            p.eligible = res.eligible;
            for (CertHubEligibilityService.Rule r : res.rules) {
                RuleDTO rd = toDto(r);
                p.rules.add(rd);
                if (!r.passed) {
                    p.failedRules.add(rd);
                }
            }
            p.voucherType = res.voucherType;
            p.estimatedCost = CertHubUtil.money(res.estimatedCost);
            p.companyShare = CertHubUtil.money(res.companyShare);
            p.employeeShare = CertHubUtil.money(res.employeeShare);
            p.salaryDeduction = res.salaryDeduction;
            p.deductionAmount = CertHubUtil.money(res.deductionAmount);
            p.declarationRequired = res.declarationRequired;
            p.declarationText = res.declarationText;
            p.declarationVersion = res.declarationVersion;
            p.sharePct = res.employeePct; // what the employee pays; null when no voucher is in stock
            p.companyPct = res.companyPct;
            p.voucherInStock = res.voucherInStock;
            p.todayIso = CertHubUtil.iso(today);
            return ok(p);
        } catch (Exception e) {
            return handle(e, 'getRequestPreview');
        }
    }

    /** "Your share" on My requests, from the request snapshot (updated from the assigned voucher). */
    public static String yourShare(Voucher_Request__c r) {
        if (r.Salary_Deduction_Applicable__c == true) {
            return CertHubUtil.money(r.Deduction_Amount__c) + ' (salary deduction)';
        }
        if (String.isBlank(r.Voucher_Type__c)) {
            return 'Set when a voucher is purchased';
        }
        if (r.Employee_Share__c == null || r.Employee_Share__c <= 0) {
            return 'None - the company pays the full cost';
        }
        Integer pct = CertHubSettings.companyPct(r.Voucher_Type__c);
        return CertHubUtil.money(r.Employee_Share__c) + (pct == null ? '' : ' (' + (100 - pct) + '%)');
    }

    public class SubmitPayload {
        public String certificationId;
        public String preferredExamDate;
        public String justification;
        public Boolean declarationAccepted;
    }

    @RemoteAction
    public static String submitRequest(String token, String payloadJson) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            SubmitPayload p = (SubmitPayload) JSON.deserialize(payloadJson, SubmitPayload.class);
            CertHubRequestService.SubmitResult r = CertHubRequestService.submit(
                contactId,
                CertHubUtil.toId(p.certificationId),
                CertHubUtil.parseDate(p.preferredExamDate),
                p.justification,
                p.declarationAccepted
            );
            if (!r.ok) {
                List<RuleDTO> failed = new List<RuleDTO>();
                for (CertHubEligibilityService.Rule rule : r.failedRules) {
                    failed.add(toDto(rule));
                }
                return fail('RULES', 'We can\'t submit this request. Nothing has been saved.', new Map<String, Object>{ 'failedRules' => failed });
            }
            return ok(new Map<String, String>{ 'requestNumber' => r.requestNumber });
        } catch (Exception e) {
            return handle(e, 'submitRequest');
        }
    }

    // ------------------------------------------------------------------ my certifications
    @RemoteAction
    public static String getMyCertifications(String token) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            MyCertsDTO out = new MyCertsDTO();
            Date today = Date.today();
            out.todayIso = CertHubUtil.iso(today);
            out.maxUploadMb = CertHubSettings.maxUploadMb();
            for (Employee_Certification__c ec : [
                SELECT Id, Name, Certification__c, Certification__r.Name, Certification__r.Maintenance_Required__c, Status__c,
                    Exam_Date__c, Issue_Date__c, Expiry_Date__c, Verified__c, Details_Needed__c, Source__c,
                    Voucher_Request__r.Name, Credential_ID__c, Credential_URL__c, Score__c, Proof_File_Name__c,
                    Maintenance_Completed_On__c
                FROM Employee_Certification__c
                WHERE Employee__c = :contactId
                ORDER BY CreatedDate DESC
                LIMIT 200
            ]) {
                CertDTO d = new CertDTO();
                d.id = ec.Id;
                d.recordNumber = ec.Name;
                d.certificationId = ec.Certification__c;
                d.certification = ec.Certification__r.Name;
                d.status = ec.Status__c;
                d.examDate = CertHubUtil.fmt(ec.Exam_Date__c);
                d.examDateIso = CertHubUtil.iso(ec.Exam_Date__c);
                d.issueDate = CertHubUtil.fmt(ec.Issue_Date__c);
                d.issueDateIso = CertHubUtil.iso(ec.Issue_Date__c);
                d.expiryDate = CertHubUtil.fmt(ec.Expiry_Date__c);
                d.daysLeft = ec.Expiry_Date__c == null ? null : today.daysBetween(ec.Expiry_Date__c);
                d.verified = ec.Verified__c;
                d.needsDetails = ec.Details_Needed__c;
                d.source = ec.Source__c;
                d.requestNumber = ec.Voucher_Request__r == null ? null : ec.Voucher_Request__r.Name;
                d.credentialId = ec.Credential_ID__c;
                d.credentialUrl = ec.Credential_URL__c;
                d.score = ec.Score__c;
                d.proofFileName = ec.Proof_File_Name__c;
                d.maintenanceDate = CertHubUtil.fmt(ec.Maintenance_Completed_On__c);
                d.canRecordResult = ec.Status__c == 'Planned' || ec.Status__c == 'Requested';
                d.canEditDetails = CertHubCertificationService.canEditDetails(ec); // locked once verified
                d.canRecordMaintenance = (ec.Status__c == 'Passed' || ec.Status__c == 'Expired') && ec.Expiry_Date__c != null;
                if (ec.Status__c == 'Passed' && d.daysLeft != null && d.daysLeft <= 90) {
                    out.expiringSoon++;
                }
                if (ec.Details_Needed__c == true) {
                    out.needsDetails++;
                }
                out.certifications.add(d);
            }
            // the Add form lists only certifications the employee has no record of yet (CERT-06: one record each)
            Set<Id> recorded = new Set<Id>();
            for (Employee_Certification__c ec : [SELECT Certification__c FROM Employee_Certification__c WHERE Employee__c = :contactId]) {
                recorded.add(ec.Certification__c);
            }
            for (CatalogItemDTO item : buildCatalog(contactId)) {
                if (!recorded.contains(Id.valueOf(item.id))) {
                    out.catalog.add(item);
                }
            }
            return ok(out);
        } catch (Exception e) {
            return handle(e, 'getMyCertifications');
        }
    }

    @RemoteAction
    public static String recordResult(String token, String recordId, String payloadJson) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            CertHubCertificationService.Payload p = (CertHubCertificationService.Payload) JSON.deserialize(
                payloadJson, CertHubCertificationService.Payload.class);
            CertHubCertificationService.SaveResult r = CertHubCertificationService.recordResult(contactId, CertHubUtil.toId(recordId), p);
            return ok(new Map<String, String>{ 'recordId' => r.recordId });
        } catch (Exception e) {
            return handle(e, 'recordResult');
        }
    }

    @RemoteAction
    public static String addCertification(String token, String payloadJson) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            CertHubCertificationService.Payload p = (CertHubCertificationService.Payload) JSON.deserialize(
                payloadJson, CertHubCertificationService.Payload.class);
            CertHubCertificationService.SaveResult r = CertHubCertificationService.addCertification(contactId, p);
            return ok(new Map<String, String>{ 'recordId' => r.recordId });
        } catch (Exception e) {
            return handle(e, 'addCertification');
        }
    }

    @RemoteAction
    public static String recordMaintenance(String token, String recordId, String maintenanceDate) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            CertHubCertificationService.SaveResult r = CertHubCertificationService.recordMaintenance(
                contactId, CertHubUtil.toId(recordId), CertHubUtil.parseDate(maintenanceDate));
            return ok(new Map<String, String>{ 'newExpiry' => r.newExpiry });
        } catch (Exception e) {
            return handle(e, 'recordMaintenance');
        }
    }

    @RemoteAction
    public static String uploadProof(String token, String recordId, String fileName, String base64Data) {
        try {
            Id contactId = CertHubSessionUtil.requireSession(token);
            String name = CertHubFileService.uploadProof(contactId, CertHubUtil.toId(recordId), fileName, base64Data);
            return ok(new Map<String, String>{ 'fileName' => name });
        } catch (Exception e) {
            return handle(e, 'uploadProof');
        }
    }

    // ------------------------------------------------------------------ helpers
    private static RuleDTO toDto(CertHubEligibilityService.Rule r) {
        RuleDTO d = new RuleDTO();
        d.id = r.id;
        d.label = r.label;
        d.passed = r.passed;
        d.message = r.message;
        return d;
    }

    private static String initials(Contact c) {
        String a = String.isBlank(c.FirstName) ? '' : c.FirstName.left(1);
        String b = String.isBlank(c.LastName) ? '' : c.LastName.left(1);
        return (a + b).toUpperCase();
    }
}
