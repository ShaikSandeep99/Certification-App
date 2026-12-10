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
        p.voucherType = r.Voucher_Type__c;
        p.minExpiry = minExpiry(r, today);
        p.availableCount = [
            SELECT COUNT() FROM Exam_Voucher__c
            WHERE Certification__c = :r.Certification__c AND Status__c = 'Available'
            AND Voucher_Type__c = :r.Voucher_Type__c AND Expiry_Date__c >= :p.minExpiry
        ];
        p.summary = 'Request ' + r.Name + ' · ' + r.Employee__r.Name + ' · ' + r.Certification__r.Name +
            ' · ' + r.Voucher_Type__c + ' voucher · preferred date ' + CertHubUtil.fmt(r.Preferred_Exam_Date__c);
        if (p.availableCount == 0) {
            p.message = 'No voucher available, please purchase. There is no Available ' + r.Certification__r.Name + ' (' +
                r.Voucher_Type__c + ') voucher that expires on or after ' + CertHubUtil.fmt(p.minExpiry) + '.';
        } else {
            p.message = p.availableCount + ' voucher(s) available. Choose one and enter its code.';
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
            if (v.Certification__c != r.Certification__c || v.Voucher_Type__c != r.Voucher_Type__c) {
                throw CertHubException.of('VALIDATION', v.Name + ' is for a different certification or voucher type.');
            }
            if (v.Expiry_Date__c == null || v.Expiry_Date__c < minExpiry(r, today)) {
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
                'ShareText' => r.Voucher_Type__c == CertHubSettings.VOUCHER_HALF
                    ? 'Your share (' + CertHubSettings.employeeSharePct().intValue() + '%): ' + CertHubUtil.money(r.Employee_Share__c) + ' - your Coordinator will record payment.'
                    : (r.Salary_Deduction_Applicable__c ? 'Salary deduction: ' + CertHubUtil.money(r.Deduction_Amount__c) + ' (as declared).' : 'The company pays the full cost.')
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
                Description = 'No Available ' + r.Voucher_Type__c + ' voucher for ' + r.Certification__r.Name +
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
                    Employee_Share__c, Salary_Deduction_Applicable__c, Deduction_Amount__c
                FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1 FOR UPDATE
            ];
        } else {
            rows = [
                SELECT Id, Name, Status__c, Employee__c, Employee__r.Name, Employee__r.FirstName,
                    Employee__r.Coordinator__r.Name, Certification__c, Certification__r.Name,
                    Certification__r.Exam_Link__c, Voucher_Type__c, Preferred_Exam_Date__c, Financial_Year__c,
                    Employee_Share__c, Salary_Deduction_Applicable__c, Deduction_Amount__c
                FROM Voucher_Request__c WHERE Id = :requestId LIMIT 1
            ];
        }
        if (rows.isEmpty()) {
            throw CertHubException.notFound();
        }
        return rows[0];
    }
}
