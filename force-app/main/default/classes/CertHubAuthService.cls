/**
 * Email one-time-code sign-in for the site (SDD section 6). No passwords.
 * 1. requestCode: generic reply whether or not the email is registered (SITE-02); throttled per hour.
 * 2. verifyCode: 3-minute single-use code, attempt limit, lockout; on success opens a session.
 * Methods return results instead of throwing so that counters and lockouts are saved.
 */
public without sharing class CertHubAuthService {
    public static final String GENERIC_SENT = 'If this email is registered, a code has been sent. Check your inbox and spam folder.';
    public static final String GENERIC_FAIL = 'The code is incorrect or has expired. Request a new code if needed.';
    public static final String OTP_SENT = 'OTP Sent';

    public class LoginResult {
        public Boolean ok = false;
        public String token;
        public String firstName;
        public String message;
    }

    public static String requestCode(String email) {
        Contact c = findEmployee(email);
        if (c == null) {
            return GENERIC_SENT;
        }
        Datetime now = Datetime.now();
        if (c.Login_Locked_Until__c != null && c.Login_Locked_Until__c > now) {
            return GENERIC_SENT;
        }
        Datetime hourAgo = now.addHours(-1);
        Integer recent = [
            SELECT COUNT() FROM Employee_Login__c
            WHERE Contact__c = :c.Id AND OTP_Requested_At__c >= :hourAgo
        ];
        if (recent >= CertHubSettings.otpRequestsPerHour()) {
            return GENERIC_SENT;
        }
        // a new code replaces any code still pending
        List<Employee_Login__c> pending = [
            SELECT Id FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = :OTP_SENT
        ];
        for (Employee_Login__c p : pending) {
            p.Status__c = CertHubSessionUtil.CLOSED;
            p.Closed_Reason__c = 'Superseded';
        }
        update pending;

        String code = CertHubCrypto.randomDigits(6);
        insert new Employee_Login__c(
            Contact__c = c.Id,
            Status__c = OTP_SENT,
            OTP_Hash__c = otpHash(c.Id, code),
            OTP_Expires_At__c = now.addMinutes(CertHubSettings.otpValidityMinutes()),
            OTP_Attempts__c = 0,
            OTP_Requested_At__c = now,
            OwnerId = CertHubSessionUtil.ownerFor(c.Id)
        );
        CertHubEmailService.sendOne(
            CertHubEmailService.build(CertHubEmailService.T6, c.Id, null, new Map<String, String>{
                'FirstName' => c.FirstName,
                'Code' => code,
                'ValidityMinutes' => String.valueOf(CertHubSettings.otpValidityMinutes())
            }),
            'CertHubAuthService.requestCode'
        );
        return GENERIC_SENT;
    }

    public static LoginResult verifyCode(String email, String code) {
        LoginResult res = new LoginResult();
        res.message = GENERIC_FAIL;
        String cleanCode = code == null ? '' : code.replaceAll('[^0-9]', '');
        Contact c = findEmployee(email);
        if (c == null || cleanCode.length() != 6) {
            return res;
        }
        Datetime now = Datetime.now();
        if (c.Login_Locked_Until__c != null && c.Login_Locked_Until__c > now) {
            return res;
        }
        // FOR UPDATE cannot be combined with ORDER BY, so find the latest code row first, then lock it by Id.
        // Status is re-checked in the locking query so a row consumed in between is not used.
        List<Employee_Login__c> latest = [
            SELECT Id
            FROM Employee_Login__c
            WHERE Contact__c = :c.Id AND Status__c = :OTP_SENT
            ORDER BY OTP_Requested_At__c DESC
            LIMIT 1
        ];
        if (latest.isEmpty()) {
            return res;
        }
        List<Employee_Login__c> rows = [
            SELECT Id, OTP_Hash__c, OTP_Expires_At__c, OTP_Attempts__c, Status__c
            FROM Employee_Login__c
            WHERE Id = :latest[0].Id AND Status__c = :OTP_SENT
            FOR UPDATE
        ];
        if (rows.isEmpty()) {
            return res;
        }
        Employee_Login__c row = rows[0];
        if (row.OTP_Expires_At__c == null || row.OTP_Expires_At__c < now) {
            row.Status__c = CertHubSessionUtil.CLOSED;
            row.Closed_Reason__c = 'Expired';
            update row;
            return res;
        }
        row.OTP_Attempts__c = (row.OTP_Attempts__c == null ? 0 : row.OTP_Attempts__c) + 1;
        Integer failedCount = c.Failed_Login_Count__c == null ? 0 : c.Failed_Login_Count__c.intValue();
        if (!CertHubCrypto.safeEquals(row.OTP_Hash__c, otpHash(c.Id, cleanCode))) {
            Contact upd = new Contact(Id = c.Id, Failed_Login_Count__c = failedCount + 1);
            if (row.OTP_Attempts__c >= CertHubSettings.otpMaxAttempts()) {
                row.Status__c = 'Locked';
                row.Closed_Reason__c = 'TooManyAttempts';
                upd.Login_Locked_Until__c = now.addMinutes(CertHubSettings.lockoutMinutes());
            }
            update row;
            update upd;
            return res;
        }
        // success: the code is single use
        row.Status__c = CertHubSessionUtil.CLOSED;
        row.Closed_Reason__c = 'Used';
        update row;
        update new Contact(Id = c.Id, Failed_Login_Count__c = 0, Login_Locked_Until__c = null, Last_Portal_Login__c = now);
        res.ok = true;
        res.token = CertHubSessionUtil.openSession(c.Id);
        res.firstName = c.FirstName;
        res.message = null;
        return res;
    }

    public static void logout(String token) {
        CertHubSessionUtil.closeSession(token, 'Logout');
    }

    /** Active employee by company email, or null. */
    private static Contact findEmployee(String email) {
        if (!CertHubUtil.isValidEmail(email)) {
            return null;
        }
        String norm = email.trim().toLowerCase();
        List<Contact> cs = [
            SELECT Id, FirstName, Is_Active__c, Login_Locked_Until__c, Failed_Login_Count__c
            FROM Contact
            WHERE Company_Email__c = :norm AND RecordType.DeveloperName = 'Employee'
            LIMIT 1
        ];
        if (cs.isEmpty() || cs[0].Is_Active__c != true) {
            return null;
        }
        return cs[0];
    }

    /** The hash is bound to the employee so a code cannot be replayed for another account. */
    @TestVisible
    private static String otpHash(Id contactId, String code) {
        return CertHubCrypto.sha256Hex(String.valueOf(contactId) + ':' + code);
    }
}
