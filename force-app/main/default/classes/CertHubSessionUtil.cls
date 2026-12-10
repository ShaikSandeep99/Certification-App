/**
 * Site session handling (D-03). The browser holds a random 256-bit token; only its SHA-256 hash is stored.
 * Every site call starts with requireSession(token), which derives the ContactId on the server.
 */
public without sharing class CertHubSessionUtil {
    public static final String ACTIVE = 'Active';
    public static final String CLOSED = 'Closed';

    /** Validates the token and returns the employee's ContactId, or throws a SESSION exception.
     *  While the employee still has a temporary password, only the password change is allowed (PASSWORD_CHANGE). */
    public static Id requireSession(String token) {
        return requireSession(token, false);
    }

    public static Id requireSession(String token, Boolean allowPasswordChange) {
        if (String.isBlank(token) || token.length() != 64) {
            throw CertHubException.session();
        }
        String hash = CertHubCrypto.sha256Hex(token);
        List<Employee_Login__c> rows = [
            SELECT Id, Contact__c, Status__c, Session_Expires_At__c, Last_Activity_At__c, Contact__r.Is_Active__c,
                Contact__r.Must_Change_Password__c
            FROM Employee_Login__c
            WHERE Session_Token_Hash__c = :hash
            LIMIT 1
        ];
        if (rows.isEmpty()) {
            throw CertHubException.session();
        }
        Employee_Login__c row = rows[0];
        Datetime now = Datetime.now();
        String reason = null;
        if (row.Status__c != ACTIVE) {
            reason = 'NotActive';
        } else if (row.Contact__c == null || row.Contact__r.Is_Active__c != true) {
            reason = 'EmployeeInactive';
        } else if (row.Session_Expires_At__c == null || row.Session_Expires_At__c < now) {
            reason = 'AbsoluteTimeout';
        } else if (row.Last_Activity_At__c == null || row.Last_Activity_At__c.addMinutes(CertHubSettings.sessionIdleMinutes()) < now) {
            reason = 'IdleTimeout';
        }
        if (reason != null) {
            if (row.Status__c == ACTIVE) {
                row.Status__c = CLOSED;
                row.Closed_Reason__c = reason;
                update row;
            }
            throw CertHubException.session();
        }
        // refresh idle timer at most once a minute to keep DML low
        if (row.Last_Activity_At__c.addMinutes(1) < now) {
            row.Last_Activity_At__c = now;
            update row;
        }
        if (allowPasswordChange != true && row.Contact__r.Must_Change_Password__c == true) {
            throw CertHubException.of('PASSWORD_CHANGE', 'Set your own password to continue.');
        }
        return row.Contact__c;
    }

    /** Opens a session for the employee and returns the token (shown to the browser once). */
    public static String openSession(Id contactId) {
        String token = CertHubCrypto.randomToken();
        Datetime now = Datetime.now();
        insert new Employee_Login__c(
            Contact__c = contactId,
            Status__c = ACTIVE,
            Session_Token_Hash__c = CertHubCrypto.sha256Hex(token),
            Session_Expires_At__c = now.addHours(CertHubSettings.sessionMaxHours()),
            Last_Activity_At__c = now,
            OwnerId = ownerFor(contactId)
        );
        return token;
    }

    public static void closeSession(String token, String reason) {
        if (String.isBlank(token)) {
            return;
        }
        String hash = CertHubCrypto.sha256Hex(token);
        List<Employee_Login__c> rows = [
            SELECT Id FROM Employee_Login__c WHERE Session_Token_Hash__c = :hash AND Status__c = :ACTIVE
        ];
        for (Employee_Login__c r : rows) {
            r.Status__c = CLOSED;
            r.Closed_Reason__c = reason;
        }
        update rows;
    }

    /** Signs the employee out everywhere except the session that made the change (password change). */
    public static void closeOtherSessions(Id contactId, String keepToken, String reason) {
        String keepHash = String.isBlank(keepToken) ? '' : CertHubCrypto.sha256Hex(keepToken);
        List<Employee_Login__c> rows = [
            SELECT Id FROM Employee_Login__c
            WHERE Contact__c = :contactId AND Status__c = :ACTIVE AND Session_Token_Hash__c != :keepHash
        ];
        for (Employee_Login__c r : rows) {
            r.Status__c = CLOSED;
            r.Closed_Reason__c = reason;
        }
        update rows;
    }

    /** Closes every open session and pending code for these employees (deactivation, EMP-04). */
    public static void closeAllForContacts(Set<Id> contactIds, String reason) {
        if (contactIds == null || contactIds.isEmpty()) {
            return;
        }
        List<Employee_Login__c> rows = [
            SELECT Id FROM Employee_Login__c
            WHERE Contact__c IN :contactIds AND Status__c IN ('Active', 'OTP Sent')
        ];
        for (Employee_Login__c r : rows) {
            r.Status__c = CLOSED;
            r.Closed_Reason__c = reason;
        }
        update rows;
    }

    /** Login rows are owned by an internal user (guest users cannot own records). */
    public static Id ownerFor(Id contactId) {
        Id owner = CertHubSettings.coordinatorUserId();
        if (owner == null && contactId != null) {
            List<Contact> cs = [SELECT Coordinator__c FROM Contact WHERE Id = :contactId LIMIT 1];
            if (!cs.isEmpty()) {
                owner = cs[0].Coordinator__c;
            }
        }
        return owner == null ? UserInfo.getUserId() : owner;
    }
}
