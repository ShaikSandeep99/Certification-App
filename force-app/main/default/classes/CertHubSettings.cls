/**
 * Reads the single CertHub_Setting__mdt record (Default) and exposes typed values with safe fallbacks.
 * Admins change values in Setup > Custom Metadata Types without a deployment (ELG-05, D-08).
 */
public without sharing class CertHubSettings {
    /** Voucher Type = share of the exam cost the COMPANY pays; the employee pays the rest. */
    public static final String VOUCHER_FULL = 'Full';
    public static final String VOUCHER_75 = '75%';
    public static final String VOUCHER_HALF = '50%';
    public static final String VOUCHER_25 = '25%';
    public static final Map<String, Integer> COMPANY_PCT = new Map<String, Integer>{
        VOUCHER_FULL => 100, VOUCHER_75 => 75, VOUCHER_HALF => 50, VOUCHER_25 => 25
    };

    @TestVisible
    private static CertHub_Setting__mdt cached;
    private static Map<String, Id> userIdsByUsername = new Map<String, Id>();
    private static Id orgWideId;
    private static Boolean orgWideLoaded = false;

    public static CertHub_Setting__mdt get() {
        if (cached == null) {
            CertHub_Setting__mdt rec = CertHub_Setting__mdt.getInstance('Default');
            cached = rec != null ? rec : defaults();
        }
        return cached;
    }

    /** Values used when the Default record is missing (and as a baseline in tests). */
    public static CertHub_Setting__mdt defaults() {
        return new CertHub_Setting__mdt(
            Tenure_Months__c = 12,
            Vouchers_Per_FY__c = 1,
            FY_Start_Month__c = 4,
            Employee_Share_Pct__c = 50,
            Intern_Voucher_Type__c = VOUCHER_FULL,
            FullTime_Voucher_Type__c = VOUCHER_HALF,
            OTP_Validity_Minutes__c = 3,
            OTP_Max_Attempts__c = 5,
            Lockout_Minutes__c = 15,
            OTP_Requests_Per_Hour__c = 5,
            Session_Idle_Minutes__c = 30,
            Session_Max_Hours__c = 8,
            Max_Upload_MB__c = 2,
            Temp_Password_Validity_Hours__c = 72,
            Password_Min_Length__c = 10,
            Login_Max_Attempts__c = 5,
            Password_Hash_Iterations__c = 2000,
            Approval_Reminder_Days__c = 3,
            Result_Reminder_Max__c = 4,
            Block_If_Result_Overdue__c = false,
            Declaration_Version__c = 'v1',
            Declaration_Text_Intern__c = 'I understand the company pays for this voucher now and the full cost will be deducted from my salary. Deduction status is recorded by my Coordinator.',
            Declaration_Text_Share__c = 'I agree to pay my share of the exam cost as recorded by my Coordinator. If I do not take the exam before the voucher expires, the voucher still counts as my voucher for this financial year.',
            Employee_Account_Name__c = 'CertHub Employees',
            Log_Retention_Days__c = 90,
            Login_Row_Retention_Days__c = 7
        );
    }

    // ------------------------------------------------------------------ typed getters
    public static Integer tenureMonths() { return intOr(get().Tenure_Months__c, 12); }
    public static Integer vouchersPerFy() { return intOr(get().Vouchers_Per_FY__c, 1); }
    public static Integer fyStartMonth() {
        Integer m = intOr(get().FY_Start_Month__c, 4);
        return (m < 1 || m > 12) ? 4 : m;
    }
    public static Integer otpValidityMinutes() { return intOr(get().OTP_Validity_Minutes__c, 3); }
    public static Integer otpMaxAttempts() { return intOr(get().OTP_Max_Attempts__c, 5); }
    public static Integer lockoutMinutes() { return intOr(get().Lockout_Minutes__c, 15); }
    public static Integer otpRequestsPerHour() { return intOr(get().OTP_Requests_Per_Hour__c, 5); }
    public static Integer sessionIdleMinutes() { return intOr(get().Session_Idle_Minutes__c, 30); }
    public static Integer sessionMaxHours() { return intOr(get().Session_Max_Hours__c, 8); }
    public static Decimal maxUploadMb() {
        Decimal d = get().Max_Upload_MB__c;
        return d == null ? 2 : d;
    }
    public static Integer tempPasswordValidityHours() { return intOr(get().Temp_Password_Validity_Hours__c, 72); }
    public static Integer passwordMinLength() {
        Integer n = intOr(get().Password_Min_Length__c, 10);
        return n < 8 ? 8 : n;
    }
    public static Integer loginMaxAttempts() { return intOr(get().Login_Max_Attempts__c, 5); }
    public static Integer passwordHashIterations() {
        Integer n = intOr(get().Password_Hash_Iterations__c, 2000);
        return n < 500 ? 500 : (n > 20000 ? 20000 : n);
    }
    public static Integer approvalReminderDays() { return intOr(get().Approval_Reminder_Days__c, 3); }
    public static Integer resultReminderMax() { return intOr(get().Result_Reminder_Max__c, 4); }
    public static Boolean blockIfResultOverdue() { return get().Block_If_Result_Overdue__c == true; }
    public static String declarationVersion() { return strOr(get().Declaration_Version__c, 'v1'); }
    public static String declarationTextIntern() { return strOr(get().Declaration_Text_Intern__c, defaults().Declaration_Text_Intern__c); }
    public static String declarationTextShare() { return strOr(get().Declaration_Text_Share__c, defaults().Declaration_Text_Share__c); }
    public static String allowedEmailDomain() { return get().Allowed_Email_Domain__c == null ? null : get().Allowed_Email_Domain__c.trim().toLowerCase(); }
    public static String employeeAccountName() { return strOr(get().Employee_Account_Name__c, 'CertHub Employees'); }
    public static String siteUrl() { return strOr(get().Site_URL__c, ''); }
    public static Integer logRetentionDays() { return intOr(get().Log_Retention_Days__c, 90); }
    public static Integer loginRowRetentionDays() { return intOr(get().Login_Row_Retention_Days__c, 7); }

    /**
     * Fixed voucher type for an employment type: interns always get Full (the cost is deducted from salary).
     * For everyone else the type comes from the Exam Voucher in stock, so this returns null
     * (FullTime_Voucher_Type__c is no longer used).
     */
    public static String voucherTypeFor(String employmentType) {
        return employmentType == 'Intern' ? VOUCHER_FULL : null;
    }

    /** Share of the exam cost the company pays for a voucher type: Full 100, 75% 75, 50% 50, 25% 25; null if unknown. */
    public static Integer companyPct(String voucherType) {
        return voucherType == null ? null : COMPANY_PCT.get(voucherType);
    }

    public static Id coordinatorUserId() { return userIdFor(get().Coordinator_Username__c); }
    public static Id backupApproverId() { return userIdFor(get().Backup_Approver_Username__c); }

    public static Id userIdFor(String username) {
        if (String.isBlank(username)) {
            return null;
        }
        String key = username.trim().toLowerCase();
        if (!userIdsByUsername.containsKey(key)) {
            List<User> users = [SELECT Id FROM User WHERE Username = :username.trim() AND IsActive = TRUE LIMIT 1];
            userIdsByUsername.put(key, users.isEmpty() ? null : users[0].Id);
        }
        return userIdsByUsername.get(key);
    }

    /**
     * Org-wide address to send from: the configured address (case-insensitive). If it does not match any
     * org-wide address, the first one that all profiles (including the site guest) may use, plus a warning log.
     */
    public static Id orgWideEmailId() {
        if (!orgWideLoaded) {
            orgWideLoaded = true;
            String addr = get().Org_Wide_Email_Address__c == null ? '' : get().Org_Wide_Email_Address__c.trim().toLowerCase();
            Id fallback = null;
            for (OrgWideEmailAddress o : [SELECT Id, Address, IsAllowAllProfiles FROM OrgWideEmailAddress ORDER BY CreatedDate]) {
                if (String.isNotBlank(addr) && o.Address != null && o.Address.toLowerCase() == addr) {
                    orgWideId = o.Id;
                }
                if (fallback == null && o.IsAllowAllProfiles) {
                    fallback = o.Id;
                }
            }
            // Blank setting = no org-wide address on purpose. A configured address that matches nothing (typo, not
            // created) falls back to an address all profiles may use, so site emails still go out from a verified sender.
            if (orgWideId == null && fallback != null && String.isNotBlank(addr)) {
                orgWideId = fallback;
                CertHubLogger.log('CertHubSettings.orgWideEmailId',
                    'Org-Wide Email Address in CertHub Setting does not match any org-wide address; using another address that all profiles may use.',
                    'Warning', null);
            }
        }
        return orgWideId;
    }

    // ------------------------------------------------------------------ financial year
    /** Start date of the financial year containing d (FY_Start_Month, default April). */
    public static Date fyStart(Date d) {
        Integer m = fyStartMonth();
        Integer y = d.month() >= m ? d.year() : d.year() - 1;
        return Date.newInstance(y, m, 1);
    }

    public static Date fyEnd(Date d) {
        return fyStart(d).addYears(1).addDays(-1);
    }

    /** Label such as 2026-27 for 3 Dec 2026 (FY starting 1 Apr 2026). */
    public static String financialYear(Date d) {
        Date s = fyStart(d);
        if (fyStartMonth() == 1) {
            return String.valueOf(s.year());
        }
        String nextYY = String.valueOf(Math.mod(s.year() + 1, 100)).leftPad(2, '0');
        return s.year() + '-' + nextYY;
    }

    // ------------------------------------------------------------------ helpers
    private static Integer intOr(Decimal d, Integer dflt) { return d == null ? dflt : d.intValue(); }
    private static String strOr(String s, String dflt) { return String.isBlank(s) ? dflt : s; }
}
