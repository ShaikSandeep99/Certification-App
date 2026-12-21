/**
 * Voucher assignment (VCH-03 to VCH-05, D-06). The Coordinator types the code in a masked field; the code
 * is hashed for the uniqueness check, emailed to the employee (T2) and never stored. Only the hash and the
 * last 4 characters are kept. One voucher, one request, one person (D-15): rows are locked and re-checked.
 */
public without sharing class CertHubVoucherService {
    public class Preparation {
        public Boolean ok = false;
        public String message;
        public Id certificationId;
        public String voucherType;
        public Date minExpiry;
        public Integer availableCount = 0;
        public String summary;
        /** The soonest-expiring valid voucher, pre-selected on the Assign screen. */
        public Id defaultVoucherId;
        public List<Exam_Voucher__c> vouchers = new List<Exam_Voucher__c>();
    }

    /** Interns always get a Full voucher (full cost deducted from salary); others may get any type in stock. */
    public static Boolean internRequest(Voucher_Request__c r) {
        return r.Employment_Type__c == 'Intern' || r.Salary_Deduction_Applicable__c == true;
    }

    /**
     * Valid vouchers for a request, soonest expiry first (Expiry_Date__c ASC, Name ASC): Available, same
     * certification, expiring after today and on or after the preferred exam date (VAL-11, VAL-12). A voucher
     * that expires today is never offered. Any voucher type, except Full only for interns.
     */
    public static List<Exam_Voucher__c> validVouchers(Voucher_Request__c r, Date today) {
        Date min = minExpiry(r, today);
        List<String> types = internRequest(r)
            ? new List<String>{ CertHubSettings.VOUCHER_FULL }
            : new List<String>(CertHubSettings.COMPANY_PCT.keySet());
        return [
            SELECT Id, Name, Voucher_Type__c, Expiry_Date__c, Voucher_Label__c
            FROM Exam_Voucher__c
            WHERE Certification__c = :r.Certification__c AND Status__c = 'Available'
                AND Expiry_Date__c > :today AND Expiry_Date__c >= :min AND Voucher_Type__c IN :types
            ORDER BY Expiry_Date__c ASC, Name ASC
            LIMIT 200
        ];
    }

    public static Preparation prepare(Id requestId) {
        Preparation p = new Preparation();
        Voucher_Request__c r = loadRequest(requestId, false);
        if (r.Status__c != 'Approved') {
            p.message = 'A voucher can only be assigned to an Approved request. This request is ' + r.Status__c + '.';
            return p;
        }
        Date today = Date.today();
        p.ok = true;
        p.certificationId = r.Certification__c;
        p.voucherType = internRequest(r) ? CertHubSettings.VOUCHER_FULL : null;
        p.minExpiry = minExpiry(r, today);
        List<Exam_Voucher__c> valid = validVouchers(r, today);
        p.availableCount = valid.size();
        p.defaultVoucherId = valid.isEmpty() ? null : valid[0].Id;
        p.vouchers = valid;
        p.summary = 'Request ' + r.Name + ' · ' + r.Employee__r.Name + ' · ' + r.Certification__r.Name +
            ' · ' + VoucherRequestTriggerHandler.voucherTypeText(r.Voucher_Type__c) +
            ' · preferred date ' + CertHubUtil.fmt(r.Preferred_Exam_Date__c);
        String scope = internRequest(r) ? r.Certification__r.Name + ' (Full, intern)' : r.Certification__r.Name;
        if (p.availableCount == 0) {
            p.message = 'No voucher available, please purchase. There is no Available ' + scope +
                ' voucher that expires on or after ' + CertHubUtil.fmt(p.minExpiry) + '.';
        } else {
            p.message = p.availableCount + ' voucher(s) available. The soonest-expiring one is selected; ' +
                'the voucher type sets the split. Enter its code.';
        }
        return p;
    }

    /** VAL-11 and VAL-12: after today, and on or after the preferred exam date. */
    public static Date minExpiry(Voucher_Request__c r, Date today) {
        Date min = today.addDays(1);
        if (r.Preferred_Exam_Date__c != null && r.Preferred_Exam_Date__c > min) {
            min = r.Preferred_Exam_Date__c;
        }
        return min;
    }

    /** Assigns the voucher and emails the code. Nothing is committed if any step fails. */
    public static void assign(Id requestId, Id voucherId, String rawCode) {
        String code = rawCode == null ? '' : rawCode.trim().toUpperCase();
        if (code.length() < 4 || code.length() > 64) {
            throw CertHubException.of('VALIDATION', 'Enter the voucher code from the vendor portal (4 to 64 characters).');
        }
        if (voucherId == null) {
            throw CertHubException.of('VALIDATION', 'Choose a voucher.');
        }
        Savepoint sp = Database.setSavepoint();
        try {
            Voucher_Request__c r = loadRequest(requestId, true);
            if (r.Status__c != 'Approved') {
                throw CertHubException.of('NOT_ALLOWED', 'This request is ' + r.Status__c + '. Only Approved requests can get a voucher.');
            }
            List<Exam_Voucher__c> vs = [
                SELECT Id, Name, Status__c, Certification__c, Voucher_Type__c, Expiry_Date__c
                FROM Exam_Voucher__c WHERE Id = :voucherId LIMIT 1 FOR UPDATE
            ];
            if (vs.isEmpty()) {
                throw CertHubException.notFound();
            }
            Exam_Voucher__c v = vs[0];
            Date today = Date.today();
            if (v.Status__c != 'Available') {
                throw CertHubException.of('NOT_ALLOWED', v.Name + ' is no longer available. Choose another voucher.');
            }
            if (v.Certification__c != r.Certification__c) {
                throw CertHubException.of('VALIDATION', v.Name + ' is for a different certification.');
            }
            if (internRequest(r) && v.Voucher_Type__c != CertHubSettings.VOUCHER_FULL) {
                throw CertHubException.of('VALIDATION', 'Interns get a Full voucher. ' + v.Name + ' is ' + v.Voucher_Type__c + '.');
            }
            if (v.Expiry_Date__c == null || v.Expiry_Date__c <= today) {
                throw CertHubException.of('VALIDATION', v.Name + ' expires today or has expired. Choose another voucher.');
            }
            if (v.Expiry_Date__c < minExpiry(r, today)) {
                throw CertHubException.of('VALIDATION', v.Name + ' expires before the preferred exam date (VAL-12).');
            }
            String hash = CertHubCrypto.sha256Hex(code);
            Integer reused = [SELECT COUNT() FROM Exam_Voucher__c WHERE Code_Hash__c = :hash AND Id != :v.Id];
            if (reused > 0) {
                throw CertHubException.of('VALIDATION', 'This code was used before. Check the code in the vendor portal.');
            }
            v.Status__c = 'Assigned';
            v.Assigned_Employee__c = r.Employee__c;
            v.Assigned_On__c = today;
            v.Voucher_Request__c = r.Id;
            v.Code_Hash__c = hash;
            v.Code_Last4__c = code.right(4);
            update v;
            r.Voucher__c = v.Id;
            r.Status__c = 'Voucher Assigned';
            // final split comes from the voucher actually assigned (stock may have changed since submit)
            CertHubEligibilityService.applyAssignedVoucher(r, v,
                r.Estimated_Cost__c != null ? r.Estimated_Cost__c : r.Certification__r.Cost__c);
            update r;

            Map<String, String> tokens = new Map<String, String>{
                'FirstName' => r.Employee__r.FirstName,
                'RequestNumber' => r.Name,
                'Certification' => r.Certification__r.Name,
                'VoucherCode' => code,
                'VoucherNumber' => v.Name,
                'VoucherExpiry' => CertHubUtil.fmt(v.Expiry_Date__c),
                'ExamLink' => r.Certification__r.Exam_Link__c == null ? '' : r.Certification__r.Exam_Link__c,
                'FinancialYear' => r.Financial_Year__c,
                'CoordinatorName' => r.Employee__r.Coordinator__r == null ? '' : r.Employee__r.Coordinator__r.Name,
                'ShareText' => shareText(r)
            };
            CertHubEmailService.sendOne(
                CertHubEmailService.build(CertHubEmailService.T2, r.Employee__c, null, tokens),
                'CertHubVoucherService.assign'
            );
        } catch (Exception e) {
            Database.rollback(sp);
            throw e;
        }
    }

    /** Payment line of the T2 email, from the request after the assigned voucher set the split. */
    public static String shareText(Voucher_Request__c r) {
        if (r.Salary_Deduction_Applicable__c == true) {
            return 'Salary deduction: ' + CertHubUtil.money(r.Deduction_Amount__c) + ' (as declared).';
        }
        if (r.Employee_Share__c == null || r.Employee_Share__c <= 0) {
            return 'The company pays the full cost.';
        }
        return 'The company pays ' + r.Voucher_Type__c + ' (' + CertHubUtil.money(r.Company_Share__c) + '). Your share: ' +
            CertHubUtil.money(r.Employee_Share__c) + ' - your Coordinator will record your payment.';
    }

    /** VCH-04: no voucher in stock. Task for the Coordinator and T11 to the employee. */
    public static String noVoucher(Id requestId) {
        Voucher_Request__c r = loadRequest(requestId, false);
        String subject = CertHubUtil.truncate('Purchase voucher - ' + r.Certification__r.Name + ' (' + r.Name + ')', 255);
        Integer open = [SELECT COUNT() FROM Task WHERE WhatId = :r.Id AND Subject = :subject AND IsClosed = FALSE];
        if (open == 0) {
            insert new Task(
                OwnerId = UserInfo.getUserId(),
                WhatId = r.Id,
                Subject = subject,
                ActivityDate = Date.today().addDays(3),
                Priority = 'High',
                Status = 'Not Started',
                Description = 'No Available ' + (internRequest(r) ? 'Full (intern) ' : '') + 'voucher for ' + r.Certification__r.Name +
                    ' that expires on or after ' + CertHubUtil.fmt(minExpiry(r, Date.today())) + '. Add it to Exam Vouchers, then use Assign Voucher on the request.'
            );
            CertHubEmailService.sendOne(
                CertHubEmailService.build(CertHubEmailService.T11, r.Employee__c, null, new Map<String, String>{
                    'FirstName' => r.Employee__r.FirstName,
                    'RequestNumber' => r.Name,
                    'Certification' => r.Certification__r.Name
                }),
                'CertHubVoucherService.noVoucher'
            );
        }
        return 'Created a task for you: "' + subject + '", due in 3 days. Emailed ' + r.Employee__r.Name +
            ' that the voucher is being arranged (T11).';
    }

    private static Voucher_Request__c loadRequest(Id requestId, Boolean lockRow) {
        List<Voucher_Request__c> rows;
        if (lockRow) {
            rows = [
                SELECT Id, Name, Status__c, Employee__c, Employee__r.Name, Employee__r.FirstName,
                    Employee__r.Coordinator__r.Name, Certification__c, Certification__r.Name,
                    Certification__r.Exam_Link__c, Voucher_Type__c, Preferred_Exam_Date__c, Financial_Year__c,
                    Employee_Share__c, Salary_Deduction_Applicable__c, Deduction_Amount__c,
                    Employment_Type__c, Estimated_Cost__c, Company_Share__c, Employee_Share_Status__c, Certification__r.Cost__c
                FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1 FOR UPDATE
            ];
        } else {
            rows = [
                SELECT Id, Name, Status__c, Employee__c, Employee__r.Name, Employee__r.FirstName,
                    Employee__r.Coordinator__r.Name, Certification__c, Certification__r.Name,
                    Certification__r.Exam_Link__c, Voucher_Type__c, Preferred_Exam_Date__c, Financial_Year__c,
                    Employee_Share__c, Salary_Deduction_Applicable__c, Deduction_Amount__c,
                    Employment_Type__c, Estimated_Cost__c, Company_Share__c, Employee_Share_Status__c, Certification__r.Cost__c
                FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1
            ];
        }
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        return rows[0];
    }
}
