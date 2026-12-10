/**
 * Password sign-in for the employee site (Build Workbook / mocks S01, S02, S03, S13, E01, E02).
 *  - Registration issues a temporary password, emailed only to the employee (T14). The Coordinator never sees it.
 *  - First sign-in with a temporary password: only the "Set your own password" screen opens (S03).
 *  - Sign in: same message for unknown email, inactive employee and wrong password; lockout after
 *    Login_Max_Attempts (default 5) for Lockout_Minutes (default 15).
 *  - Forgot password: 6-digit reset code by email (T6), 3 minutes, single use, attempt limit (S02).
 *  - Change password (S13): other sessions are signed out; confirmation email (T15).
 * Passwords are stored only as a salted, iterated SHA-256 hash in Employee_Credential__c and are never logged.
 * Methods that count failures return results instead of throwing, so counters and lockouts are saved.
 */
public without sharing class CertHubAuthService {
    public static final String GENERIC_FAIL = 'Email or password is incorrect. After 5 wrong attempts sign-in is locked for 15 minutes.';
    public static final String GENERIC_RESET_SENT = 'If this email is registered, a code has been sent. Check your inbox and spam folder.';
    public static final String RESET_FAIL = 'The code is incorrect or has expired. Request a new code if needed.';
    public static final String TEMP_EXPIRED = 'Your temporary password has expired. Ask your Coordinator to send a new one.';
    public static final String OTP_SENT = 'OTP Sent';
    private static final String TEMP_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';

    public class LoginResult {
        public Boolean ok = false;
        public String token;
        public String firstName;
        public Boolean mustChangePassword = false;
        public String message;
    }

    // ------------------------------------------------------------------ sign in (S01)
    public static LoginResult signIn(String email, String password) {
        LoginResult res = new LoginResult();
        res.message = GENERIC_FAIL;
        Contact c = findEmployee(email);
        if (c == null || String.isBlank(password)) {
            CertHubLogger.log('CertHubAuthService.signIn',
                'Sign-in failed: no active Employee contact with this Company Email (check Company Email, Portal Active and record type Employee).',
                'Info', null);
            return res;
        }
        Datetime now = Datetime.now();
        if (c.Login_Locked_Until__c != null && c.Login_Locked_Until__c > now) {
            return res;
        }
        Employee_Credential__c cred = credentialFor(c.Id);
        if (cred == null) {
            CertHubLogger.log('CertHubAuthService.signIn',
                'Sign-in failed: this employee has no password yet. Use Resend Temporary Password on the employee record.', 'Info', c.Id);
            return res;
        }
        if (!matches(cred, password)) {
            registerFailure(c, now);
            return res;
        }
        if (c.Must_Change_Password__c == true && c.Temp_Password_Expires_At__c != null && c.Temp_Password_Expires_At__c < now) {
            res.message = TEMP_EXPIRED;
            return res;
        }
        update new Contact(Id = c.Id, Failed_Login_Count__c = 0, Login_Locked_Until__c = null, Last_Portal_Login__c = now);
        res.ok = true;
        res.token = CertHubSessionUtil.openSession(c.Id);
        res.firstName = c.FirstName;
        res.mustChangePassword = c.Must_Change_Password__c == true;
        res.message = 'Signed in.';
        return res;
    }

    // ------------------------------------------------------------------ change password (S03 first login, S13)
    public static LoginResult changePassword(String token, String currentPassword, String newPassword) {
        Id contactId = CertHubSessionUtil.requireSession(token, true);
        Contact c = loadContact(contactId);
        Employee_Credential__c cred = credentialFor(contactId);
        LoginResult res = new LoginResult();
        Boolean firstLogin = c.Must_Change_Password__c == true;
        if (cred == null || (!firstLogin && (String.isBlank(currentPassword) || !matches(cred, currentPassword)))) {
            Datetime now = Datetime.now();
            Boolean locked = registerFailure(c, now);
            if (locked) {
                CertHubSessionUtil.closeAllForContacts(new Set<Id>{ contactId }, 'TooManyAttempts');
                throw CertHubException.session();
            }
            res.message = 'Your current password is incorrect.';
            return res;
        }
        List<String> problems = policyErrors(newPassword, firstLogin ? null : currentPassword);
        if (firstLogin && problems.isEmpty() && matches(cred, newPassword)) {
            problems.add('Choose a password different from the temporary one.');
        }
        if (!problems.isEmpty()) {
            res.message = String.join(problems, ' ');
            return res;
        }
        setPassword(contactId, newPassword, false);
        update new Contact(Id = contactId, Must_Change_Password__c = false, Temp_Password_Expires_At__c = null,
            Password_Changed_On__c = Datetime.now(), Failed_Login_Count__c = 0, Login_Locked_Until__c = null);
        CertHubSessionUtil.closeOtherSessions(contactId, token, 'PasswordChanged');
        sendPasswordChanged(c);
        res.ok = true;
        res.firstName = c.FirstName;
        res.token = token;
        res.message = 'Your password was changed.';
        return res;
    }

    // ------------------------------------------------------------------ forgot password (S02)
    public static String requestReset(String email) {
        Contact c = findEmployee(email);
        if (c == null) {
            CertHubLogger.log('CertHubAuthService.requestReset',
                'No reset code sent: no active Employee contact with this Company Email.', 'Info', null);
            return GENERIC_RESET_SENT;
        }
        Datetime now = Datetime.now();
        if (c.Login_Locked_Until__c != null && c.Login_Locked_Until__c > now) {
            CertHubLogger.log('CertHubAuthService.requestReset', 'No reset code sent: sign-in is locked.', 'Info', c.Id);
            return GENERIC_RESET_SENT;
        }
        Datetime hourAgo = now.addHours(-1);
        Integer recent = [
            SELECT COUNT() FROM Employee_Login__c
            WHERE Contact__c = :c.Id AND OTP_Requested_At__c >= :hourAgo
        ];
        if (recent >= CertHubSettings.otpRequestsPerHour()) {
            CertHubLogger.log('CertHubAuthService.requestReset',
                'No reset code sent: hourly limit of ' + CertHubSettings.otpRequestsPerHour() + ' codes reached.', 'Info', c.Id);
            return GENERIC_RESET_SENT;
        }
        List<Employee_Login__c> pending = [SELECT Id FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = :OTP_SENT];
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
            'CertHubAuthService.requestReset'
        );
        return GENERIC_RESET_SENT;
    }

    /** Checks the reset code, sets the new password and signs the employee in. */
    public static LoginResult resetPassword(String email, String code, String newPassword) {
        LoginResult res = new LoginResult();
        res.message = RESET_FAIL;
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
        if (!CertHubCrypto.safeEquals(row.OTP_Hash__c, otpHash(c.Id, cleanCode))) {
            row.OTP_Attempts__c = (row.OTP_Attempts__c == null ? 0 : row.OTP_Attempts__c) + 1;
            Contact upd = new Contact(Id = c.Id, Failed_Login_Count__c = (c.Failed_Login_Count__c == null ? 0 : c.Failed_Login_Count__c) + 1);
            if (row.OTP_Attempts__c >= CertHubSettings.otpMaxAttempts()) {
                row.Status__c = 'Locked';
                row.Closed_Reason__c = 'TooManyAttempts';
                upd.Login_Locked_Until__c = now.addMinutes(CertHubSettings.lockoutMinutes());
            }
            update row;
            update upd;
            return res;
        }
        // the code is right: check the new password before using up the code
        List<String> problems = policyErrors(newPassword, null);
        if (!problems.isEmpty()) {
            res.message = String.join(problems, ' ');
            return res;
        }
        row.Status__c = CertHubSessionUtil.CLOSED;
        row.Closed_Reason__c = 'Used';
        update row;
        setPassword(c.Id, newPassword, false);
        update new Contact(Id = c.Id, Must_Change_Password__c = false, Temp_Password_Expires_At__c = null,
            Password_Changed_On__c = now, Failed_Login_Count__c = 0, Login_Locked_Until__c = null, Last_Portal_Login__c = now);
        CertHubSessionUtil.closeAllForContacts(new Set<Id>{ c.Id }, 'PasswordReset');
        sendPasswordChanged(c);
        res.ok = true;
        res.token = CertHubSessionUtil.openSession(c.Id);
        res.firstName = c.FirstName;
        res.message = 'Your password was reset.';
        return res;
    }

    public static void logout(String token) {
        CertHubSessionUtil.closeSession(token, 'Logout');
    }

    // ------------------------------------------------------------------ temporary password (registration, resend)
    /** Creates a temporary password, emails it to the employee only (T14) and signs out any open session. */
    public static void issueTemporaryPassword(Id contactId) {
        Contact c = [
            SELECT Id, FirstName, Company_Email__c, Is_Active__c, Coordinator__r.Name
            FROM Contact WHERE Id = :contactId
        ];
        if (c.Is_Active__c != true) {
            throw CertHubException.of('NOT_ALLOWED', 'The employee is not active.');
        }
        String temp = generateTemporaryPassword();
        Datetime expires = Datetime.now().addHours(CertHubSettings.tempPasswordValidityHours());
        setPassword(c.Id, temp, true);
        update new Contact(Id = c.Id, Must_Change_Password__c = true, Temp_Password_Expires_At__c = expires,
            Failed_Login_Count__c = 0, Login_Locked_Until__c = null);
        CertHubSessionUtil.closeAllForContacts(new Set<Id>{ c.Id }, 'TemporaryPasswordIssued');
        CertHubEmailService.sendOne(
            CertHubEmailService.build(CertHubEmailService.T14, c.Id, null, new Map<String, String>{
                'FirstName' => c.FirstName,
                'Email' => c.Company_Email__c,
                'TempPassword' => temp,
                'TempExpires' => CertHubUtil.fmt(expires) + ' (' + CertHubSettings.tempPasswordValidityHours() + ' hours)',
                'CoordinatorName' => c.Coordinator__r == null ? 'Your Coordinator' : c.Coordinator__r.Name
            }),
            'CertHubAuthService.issueTemporaryPassword'
        );
    }

    public static Boolean hasCredential(Id contactId) {
        return credentialFor(contactId) != null;
    }

    // ------------------------------------------------------------------ password policy and storage
    /** Password rules (shown live on the site): length, a letter and a number, different from the current one. */
    public static List<String> policyErrors(String newPassword, String currentPassword) {
        List<String> out = new List<String>();
        Integer min = CertHubSettings.passwordMinLength();
        String p = newPassword == null ? '' : newPassword;
        if (p.length() < min) {
            out.add('Use at least ' + min + ' characters.');
        }
        if (p.length() > 128) {
            out.add('Use at most 128 characters.');
        }
        if (!Pattern.matches('.*[A-Za-z].*', p) || !Pattern.matches('.*[0-9].*', p)) {
            out.add('Include at least one letter and one number.');
        }
        if (currentPassword != null && p == currentPassword) {
            out.add('Choose a password different from the current one.');
        }
        return out;
    }

    @TestVisible
    private static void setPassword(Id contactId, String password, Boolean temporary) {
        Employee_Credential__c cred = credentialFor(contactId);
        if (cred == null) {
            cred = new Employee_Credential__c(Contact__c = contactId, Contact_Key__c = String.valueOf(contactId),
                OwnerId = CertHubSessionUtil.ownerFor(contactId));
        }
        Integer iterations = CertHubSettings.passwordHashIterations();
        String salt = CertHubCrypto.randomToken();
        cred.Password_Salt__c = salt;
        cred.Hash_Iterations__c = iterations;
        cred.Password_Hash__c = hash(password, salt, iterations);
        cred.Is_Temporary__c = temporary;
        upsert cred;
    }

    private static Boolean matches(Employee_Credential__c cred, String password) {
        Integer iterations = cred.Hash_Iterations__c == null ? 2000 : cred.Hash_Iterations__c.intValue();
        return CertHubCrypto.safeEquals(cred.Password_Hash__c, hash(password, cred.Password_Salt__c, iterations));
    }

    /** Salted SHA-256, repeated to slow down guessing. */
    @TestVisible
    private static String hash(String password, String salt, Integer iterations) {
        Blob h = Crypto.generateDigest('SHA-256', Blob.valueOf(salt + ':' + password));
        for (Integer i = 1; i < iterations; i++) {
            h = Crypto.generateDigest('SHA-256', Blob.valueOf(EncodingUtil.convertToHex(h) + salt));
        }
        return EncodingUtil.convertToHex(h);
    }

    /** 12 characters without look-alike characters, always with a letter and a number. */
    @TestVisible
    private static String generateTemporaryPassword() {
        String letters = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz';
        String digits = '23456789';
        String out = '';
        for (Integer i = 0; i < 10; i++) {
            out += pick(TEMP_ALPHABET);
        }
        return out + pick(letters) + pick(digits);
    }

    private static String pick(String alphabet) {
        Integer idx = Math.abs(Math.mod(Crypto.getRandomInteger(), alphabet.length()));
        return alphabet.substring(idx, idx + 1);
    }

    // ------------------------------------------------------------------ helpers
    /** Counts a failed attempt and locks when the limit is reached. Returns true when now locked. */
    private static Boolean registerFailure(Contact c, Datetime now) {
        Integer failed = (c.Failed_Login_Count__c == null ? 0 : c.Failed_Login_Count__c.intValue()) + 1;
        Contact upd = new Contact(Id = c.Id, Failed_Login_Count__c = failed);
        Boolean locked = false;
        if (failed >= CertHubSettings.loginMaxAttempts()) {
            upd.Login_Locked_Until__c = now.addMinutes(CertHubSettings.lockoutMinutes());
            upd.Failed_Login_Count__c = 0;
            locked = true;
        }
        update upd;
        return locked;
    }

    private static void sendPasswordChanged(Contact c) {
        CertHubEmailService.sendOne(
            CertHubEmailService.build(CertHubEmailService.T15, c.Id, null, new Map<String, String>{
                'FirstName' => c.FirstName,
                'ChangedOn' => CertHubUtil.fmt(Datetime.now())
            }),
            'CertHubAuthService.sendPasswordChanged'
        );
    }

    private static Employee_Credential__c credentialFor(Id contactId) {
        String key = String.valueOf(contactId);
        List<Employee_Credential__c> rows = [
            SELECT Id, Contact__c, Contact_Key__c, Password_Hash__c, Password_Salt__c, Hash_Iterations__c, Is_Temporary__c
            FROM Employee_Credential__c WHERE Contact_Key__c = :key LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static Contact loadContact(Id contactId) {
        return [
            SELECT Id, FirstName, Company_Email__c, Is_Active__c, Login_Locked_Until__c, Failed_Login_Count__c,
                Must_Change_Password__c, Temp_Password_Expires_At__c
            FROM Contact WHERE Id = :contactId
        ];
    }

    /** Active employee by company email, or null. */
    private static Contact findEmployee(String email) {
        if (!CertHubUtil.isValidEmail(email)) {
            return null;
        }
        String norm = email.trim().toLowerCase();
        List<Contact> cs = [
            SELECT Id, FirstName, Company_Email__c, Is_Active__c, Login_Locked_Until__c, Failed_Login_Count__c,
                Must_Change_Password__c, Temp_Password_Expires_At__c
            FROM Contact
            WHERE Company_Email__c = :norm AND RecordType.DeveloperName = 'Employee'
            LIMIT 1
        ];
        if (cs.isEmpty() || cs[0].Is_Active__c != true) {
            return null;
        }
        return cs[0];
    }

    /** The reset-code hash is bound to the employee so a code cannot be replayed for another account. */
    @TestVisible
    private static String otpHash(Id contactId, String code) {
        return CertHubCrypto.sha256Hex(String.valueOf(contactId) + ':' + code);
    }
}
