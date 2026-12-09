@IsTest
private class CertHubAuthServiceTest {
    private static Contact setup() {
        CertHubTestFactory.useSettings();
        return CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-2), null);
    }

    private static Employee_Login__c pendingRow(Id contactId) {
        return [
            SELECT Id, OTP_Hash__c, OTP_Attempts__c, Status__c, OTP_Expires_At__c
            FROM Employee_Login__c WHERE Contact__c = :contactId AND Status__c = 'OTP Sent' LIMIT 1
        ];
    }

    /** Replace the random code with a known one so the test can sign in. */
    private static void setKnownCode(Id contactId, String code) {
        Employee_Login__c row = pendingRow(contactId);
        row.OTP_Hash__c = CertHubAuthService.otpHash(contactId, code);
        update row;
    }

    @IsTest
    static void unknownEmailGetsGenericReplyAndNoCode() {
        setup();
        Test.startTest();
        String msg = CertHubAuthService.requestCode('nobody@example.com');
        Test.stopTest();
        Assert.areEqual(CertHubAuthService.GENERIC_SENT, msg);
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Login__c]);
    }

    @IsTest
    static void requestAndVerifyCodeOpensSession() {
        Contact c = setup();
        Test.startTest();
        String msg = CertHubAuthService.requestCode(c.Company_Email__c.toUpperCase());
        setKnownCode(c.Id, '123456');
        CertHubAuthService.LoginResult res = CertHubAuthService.verifyCode(c.Company_Email__c, '123 456');
        Test.stopTest();
        Assert.areEqual(CertHubAuthService.GENERIC_SENT, msg);
        Assert.isTrue(res.ok, 'login should succeed');
        Assert.areEqual(64, res.token.length());
        Assert.areEqual(c.Id, CertHubSessionUtil.requireSession(res.token));
        Contact after = [SELECT Last_Portal_Login__c, Failed_Login_Count__c FROM Contact WHERE Id = :c.Id];
        Assert.isNotNull(after.Last_Portal_Login__c);
        // the code is single use
        Assert.isFalse(CertHubAuthService.verifyCode(c.Company_Email__c, '123456').ok);
        // the plain code is never stored
        for (Employee_Login__c row : [SELECT OTP_Hash__c FROM Employee_Login__c WHERE Contact__c = :c.Id AND OTP_Hash__c != NULL]) {
            Assert.areNotEqual('123456', row.OTP_Hash__c);
        }
    }

    @IsTest
    static void wrongCodesLockTheAccount() {
        Contact c = setup();
        CertHubAuthService.requestCode(c.Company_Email__c);
        setKnownCode(c.Id, '111111');
        Test.startTest();
        for (Integer i = 0; i < 5; i++) {
            Assert.isFalse(CertHubAuthService.verifyCode(c.Company_Email__c, '999999').ok);
        }
        // even the right code fails while locked
        CertHubAuthService.LoginResult res = CertHubAuthService.verifyCode(c.Company_Email__c, '111111');
        Test.stopTest();
        Assert.isFalse(res.ok);
        Contact after = [SELECT Login_Locked_Until__c, Failed_Login_Count__c FROM Contact WHERE Id = :c.Id];
        Assert.isNotNull(after.Login_Locked_Until__c);
        Assert.areEqual(5, after.Failed_Login_Count__c.intValue());
        // a locked account gets no new code
        CertHubAuthService.requestCode(c.Company_Email__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = 'OTP Sent']);
    }

    @IsTest
    static void expiredCodeIsRejected() {
        Contact c = setup();
        CertHubAuthService.requestCode(c.Company_Email__c);
        Employee_Login__c row = pendingRow(c.Id);
        row.OTP_Hash__c = CertHubAuthService.otpHash(c.Id, '222222');
        row.OTP_Expires_At__c = Datetime.now().addMinutes(-1);
        update row;
        Test.startTest();
        Assert.isFalse(CertHubAuthService.verifyCode(c.Company_Email__c, '222222').ok);
        Test.stopTest();
        Assert.areEqual('Closed', [SELECT Status__c FROM Employee_Login__c WHERE Id = :row.Id].Status__c);
    }

    @IsTest
    static void codeRequestsAreThrottled() {
        Contact c = setup();
        Test.startTest();
        for (Integer i = 0; i < 7; i++) {
            CertHubAuthService.requestCode(c.Company_Email__c);
        }
        Test.stopTest();
        Assert.areEqual(5, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id]);
        Assert.areEqual(1, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = 'OTP Sent']);
    }

    @IsTest
    static void inactiveEmployeeCannotSignIn() {
        Contact c = setup();
        c.Is_Active__c = false;
        update c;
        Test.startTest();
        CertHubAuthService.requestCode(c.Company_Email__c);
        Test.stopTest();
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id]);
    }

    @IsTest
    static void sessionRulesAndLogout() {
        Contact c = setup();
        String token = CertHubTestFactory.session(c.Id);
        Test.startTest();
        Assert.areEqual(c.Id, CertHubSessionUtil.requireSession(token));
        // tampered token
        try {
            CertHubSessionUtil.requireSession(token.reverse());
            Assert.fail('tampered token must fail');
        } catch (CertHubException e) {
            Assert.areEqual('SESSION', e.code);
        }
        // idle timeout
        Employee_Login__c row = [SELECT Id FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = 'Active' LIMIT 1];
        row.Last_Activity_At__c = Datetime.now().addMinutes(-31);
        update row;
        try {
            CertHubSessionUtil.requireSession(token);
            Assert.fail('idle session must fail');
        } catch (CertHubException e) {
            Assert.areEqual('SESSION', e.code);
        }
        String token2 = CertHubTestFactory.session(c.Id);
        CertHubAuthService.logout(token2);
        Test.stopTest();
        try {
            CertHubSessionUtil.requireSession(token2);
            Assert.fail('logged out session must fail');
        } catch (CertHubException e) {
            Assert.areEqual('SESSION', e.code);
        }
    }

    @IsTest
    static void deactivationClosesSessions() {
        Contact c = setup();
        String token = CertHubTestFactory.session(c.Id);
        Test.startTest();
        update new Contact(Id = c.Id, Is_Active__c = false);
        Test.stopTest();
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = 'Active']);
        try {
            CertHubSessionUtil.requireSession(token);
            Assert.fail('session of a deactivated employee must fail');
        } catch (CertHubException e) {
            Assert.areEqual('SESSION', e.code);
        }
    }
}
