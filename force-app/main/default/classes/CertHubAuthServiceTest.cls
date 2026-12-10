@IsTest
private class CertHubAuthServiceTest {
    private static final String PW = 'Welcome2026x';

    private static Contact setup() {
        CertHubTestFactory.useSettings();
        return CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-2), null);
    }

    private static Contact withPassword() {
        Contact c = setup();
        CertHubAuthService.setPassword(c.Id, PW, false);
        return c;
    }

    private static Employee_Login__c pendingRow(Id contactId) {
        return [
            SELECT Id, OTP_Hash__c, OTP_Attempts__c, Status__c, OTP_Expires_At__c
            FROM Employee_Login__c WHERE Contact__c = :contactId AND Status__c = 'OTP Sent' LIMIT 1
        ];
    }

    /** Replace the random reset code with a known one. */
    private static void setKnownCode(Id contactId, String code) {
        Employee_Login__c row = pendingRow(contactId);
        row.OTP_Hash__c = CertHubAuthService.otpHash(contactId, code);
        update row;
    }

    @IsTest
    static void signInWithPasswordOpensSession() {
        Contact c = withPassword();
        Test.startTest();
        CertHubAuthService.LoginResult res = CertHubAuthService.signIn(c.Company_Email__c.toUpperCase(), PW);
        Test.stopTest();
        Assert.isTrue(res.ok, res.message);
        Assert.isFalse(res.mustChangePassword);
        Assert.areEqual(64, res.token.length());
        Assert.areEqual(c.Id, CertHubSessionUtil.requireSession(res.token));
        Assert.isNotNull([SELECT Last_Portal_Login__c FROM Contact WHERE Id = :c.Id].Last_Portal_Login__c);
        // the password is never stored in clear
        Employee_Credential__c cred = [SELECT Password_Hash__c, Password_Salt__c FROM Employee_Credential__c WHERE Contact__c = :c.Id];
        Assert.areNotEqual(PW, cred.Password_Hash__c);
        Assert.areEqual(64, cred.Password_Hash__c.length());
        Assert.isNotNull(cred.Password_Salt__c);
    }

    @IsTest
    static void wrongPasswordUnknownEmailAndInactiveGetSameMessage() {
        Contact c = withPassword();
        Test.startTest();
        CertHubAuthService.LoginResult wrong = CertHubAuthService.signIn(c.Company_Email__c, 'Wrong2026xx');
        CertHubAuthService.LoginResult unknown = CertHubAuthService.signIn('nobody@example.com', PW);
        update new Contact(Id = c.Id, Is_Active__c = false);
        CertHubAuthService.LoginResult inactive = CertHubAuthService.signIn(c.Company_Email__c, PW);
        Test.stopTest();
        Assert.isFalse(wrong.ok);
        Assert.isFalse(unknown.ok);
        Assert.isFalse(inactive.ok);
        Assert.areEqual(wrong.message, unknown.message);
        Assert.areEqual(wrong.message, inactive.message);
        Assert.isTrue([SELECT COUNT() FROM CertHub_Log__c WHERE Severity__c = 'Info'] >= 1, 'unknown email is logged for the Coordinator');
    }

    @IsTest
    static void wrongPasswordsLockTheAccount() {
        Contact c = withPassword();
        Test.startTest();
        for (Integer i = 0; i < 5; i++) {
            Assert.isFalse(CertHubAuthService.signIn(c.Company_Email__c, 'Wrong2026xx').ok);
        }
        // even the right password fails while locked
        CertHubAuthService.LoginResult res = CertHubAuthService.signIn(c.Company_Email__c, PW);
        Test.stopTest();
        Assert.isFalse(res.ok);
        Assert.isNotNull([SELECT Login_Locked_Until__c FROM Contact WHERE Id = :c.Id].Login_Locked_Until__c);
        // a locked account gets no reset code
        CertHubAuthService.requestReset(c.Company_Email__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = 'OTP Sent']);
    }

    @IsTest
    static void temporaryPasswordMustBeChangedFirst() {
        Contact c = setup();
        CertHubEmailService.forceGuestContext = false;
        Test.startTest();
        CertHubAuthService.issueTemporaryPassword(c.Id);
        Test.stopTest();
        Contact after = [SELECT Must_Change_Password__c, Temp_Password_Expires_At__c FROM Contact WHERE Id = :c.Id];
        Assert.isTrue(after.Must_Change_Password__c);
        Assert.isNotNull(after.Temp_Password_Expires_At__c);
        Assert.isTrue([SELECT Is_Temporary__c FROM Employee_Credential__c WHERE Contact__c = :c.Id].Is_Temporary__c);
        // the temporary password went out by email only; set a known one to continue the journey
        Assert.isFalse(CertHubEmailService.sentInTest.isEmpty(), 'T14 should be sent');
        CertHubAuthService.setPassword(c.Id, 'Temp2026abcd', true);
        CertHubAuthService.LoginResult res = CertHubAuthService.signIn(c.Company_Email__c, 'Temp2026abcd');
        Assert.isTrue(res.ok, res.message);
        Assert.isTrue(res.mustChangePassword);
        // only the password change is allowed with this session
        try {
            CertHubSessionUtil.requireSession(res.token);
            Assert.fail('other site calls must wait for the password change');
        } catch (CertHubException e) {
            Assert.areEqual('PASSWORD_CHANGE', e.code);
        }
        Assert.isFalse(CertHubAuthService.changePassword(res.token, '', 'Temp2026abcd').ok, 'must differ from the temporary password');
        Assert.isFalse(CertHubAuthService.changePassword(res.token, '', 'short').ok, 'policy applies');
        CertHubAuthService.LoginResult changed = CertHubAuthService.changePassword(res.token, '', 'MyOwn2026pass');
        Assert.isTrue(changed.ok, changed.message);
        Assert.areEqual(c.Id, CertHubSessionUtil.requireSession(res.token));
        Assert.isFalse([SELECT Must_Change_Password__c FROM Contact WHERE Id = :c.Id].Must_Change_Password__c);
        Assert.isTrue(CertHubAuthService.signIn(c.Company_Email__c, 'MyOwn2026pass').ok);
    }

    @IsTest
    static void expiredTemporaryPasswordIsRefused() {
        Contact c = setup();
        CertHubAuthService.setPassword(c.Id, 'Temp2026abcd', true);
        update new Contact(Id = c.Id, Must_Change_Password__c = true, Temp_Password_Expires_At__c = Datetime.now().addHours(-1));
        Test.startTest();
        CertHubAuthService.LoginResult res = CertHubAuthService.signIn(c.Company_Email__c, 'Temp2026abcd');
        Test.stopTest();
        Assert.isFalse(res.ok);
        Assert.areEqual(CertHubAuthService.TEMP_EXPIRED, res.message);
    }

    @IsTest
    static void changePasswordChecksCurrentAndSignsOutOtherSessions() {
        Contact c = withPassword();
        String keep = CertHubAuthService.signIn(c.Company_Email__c, PW).token;
        String other = CertHubAuthService.signIn(c.Company_Email__c, PW).token;
        Test.startTest();
        Assert.isFalse(CertHubAuthService.changePassword(keep, 'Wrong2026xx', 'Newer2026pass').ok);
        Assert.isFalse(CertHubAuthService.changePassword(keep, PW, PW).ok, 'must differ from the current password');
        Assert.isTrue(CertHubAuthService.changePassword(keep, PW, 'Newer2026pass').ok);
        Test.stopTest();
        Assert.areEqual(c.Id, CertHubSessionUtil.requireSession(keep));
        try {
            CertHubSessionUtil.requireSession(other);
            Assert.fail('other sessions are signed out');
        } catch (CertHubException e) {
            Assert.areEqual('SESSION', e.code);
        }
        Assert.isNotNull([SELECT Password_Changed_On__c FROM Contact WHERE Id = :c.Id].Password_Changed_On__c);
    }

    @IsTest
    static void forgotPasswordResetsAndSignsIn() {
        Contact c = withPassword();
        Test.startTest();
        String msg = CertHubAuthService.requestReset(c.Company_Email__c);
        setKnownCode(c.Id, '123456');
        // a weak password keeps the code usable
        Assert.isFalse(CertHubAuthService.resetPassword(c.Company_Email__c, '123456', 'weak').ok);
        Assert.areEqual(1, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = 'OTP Sent']);
        CertHubAuthService.LoginResult res = CertHubAuthService.resetPassword(c.Company_Email__c, '123 456', 'Reset2026pass');
        Test.stopTest();
        Assert.areEqual(CertHubAuthService.GENERIC_RESET_SENT, msg);
        Assert.isTrue(res.ok, res.message);
        Assert.areEqual(c.Id, CertHubSessionUtil.requireSession(res.token));
        // the code is single use and the old password no longer works
        Assert.isFalse(CertHubAuthService.resetPassword(c.Company_Email__c, '123456', 'Again2026pass').ok);
        Assert.isFalse(CertHubAuthService.signIn(c.Company_Email__c, PW).ok);
        Assert.isTrue(CertHubAuthService.signIn(c.Company_Email__c, 'Reset2026pass').ok);
    }

    @IsTest
    static void unknownEmailGetsGenericReplyAndNoCode() {
        setup();
        Test.startTest();
        String msg = CertHubAuthService.requestReset('nobody@example.com');
        Test.stopTest();
        Assert.areEqual(CertHubAuthService.GENERIC_RESET_SENT, msg);
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Login__c]);
    }

    @IsTest
    static void siteGuestSendsCodeByEmailAddress() {
        Contact c = withPassword();
        CertHubEmailService.forceGuestContext = true;
        Test.startTest();
        CertHubAuthService.requestReset(c.Company_Email__c);
        Test.stopTest();
        Messaging.SingleEmailMessage m = CertHubEmailService.sentInTest[CertHubEmailService.sentInTest.size() - 1];
        Assert.areEqual(c.Company_Email__c, m.getToAddresses()[0], 'guest sends to the address, not the Contact Id');
        Assert.isNull(m.getTargetObjectId());
    }

    @IsTest
    static void wrongResetCodesLockTheAccount() {
        Contact c = withPassword();
        CertHubAuthService.requestReset(c.Company_Email__c);
        setKnownCode(c.Id, '111111');
        Test.startTest();
        for (Integer i = 0; i < 5; i++) {
            Assert.isFalse(CertHubAuthService.resetPassword(c.Company_Email__c, '999999', 'Reset2026pass').ok);
        }
        CertHubAuthService.LoginResult res = CertHubAuthService.resetPassword(c.Company_Email__c, '111111', 'Reset2026pass');
        Test.stopTest();
        Assert.isFalse(res.ok);
        Assert.isNotNull([SELECT Login_Locked_Until__c FROM Contact WHERE Id = :c.Id].Login_Locked_Until__c);
    }

    @IsTest
    static void expiredResetCodeIsRejected() {
        Contact c = withPassword();
        CertHubAuthService.requestReset(c.Company_Email__c);
        Employee_Login__c row = pendingRow(c.Id);
        row.OTP_Hash__c = CertHubAuthService.otpHash(c.Id, '222222');
        row.OTP_Expires_At__c = Datetime.now().addMinutes(-1);
        update row;
        Test.startTest();
        Assert.isFalse(CertHubAuthService.resetPassword(c.Company_Email__c, '222222', 'Reset2026pass').ok);
        Test.stopTest();
        Assert.areEqual('Closed', [SELECT Status__c FROM Employee_Login__c WHERE Id = :row.Id].Status__c);
    }

    @IsTest
    static void resetRequestsAreThrottled() {
        Contact c = withPassword();
        Test.startTest();
        for (Integer i = 0; i < 7; i++) {
            CertHubAuthService.requestReset(c.Company_Email__c);
        }
        Test.stopTest();
        Assert.areEqual(5, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id]);
        Assert.areEqual(1, [SELECT COUNT() FROM Employee_Login__c WHERE Contact__c = :c.Id AND Status__c = 'OTP Sent']);
    }

    @IsTest
    static void passwordPolicyAndTemporaryPasswordShape() {
        setup();
        Assert.isFalse(CertHubAuthService.policyErrors('Abcdef12345', null).size() > 0);
        Assert.isTrue(CertHubAuthService.policyErrors('short1', null).size() > 0);
        Assert.isTrue(CertHubAuthService.policyErrors('onlyletterslong', null).size() > 0);
        Assert.isTrue(CertHubAuthService.policyErrors('Abcdef12345', 'Abcdef12345').size() > 0);
        for (Integer i = 0; i < 20; i++) {
            String t = CertHubAuthService.generateTemporaryPassword();
            Assert.areEqual(12, t.length());
            Assert.areEqual(0, CertHubAuthService.policyErrors(t, null).size(), t);
        }
    }

    @IsTest
    static void sessionRulesAndLogout() {
        Contact c = setup();
        String token = CertHubTestFactory.session(c.Id);
        Test.startTest();
        Assert.areEqual(c.Id, CertHubSessionUtil.requireSession(token));
        try {
            CertHubSessionUtil.requireSession(token.reverse());
            Assert.fail('tampered token must fail');
        } catch (CertHubException e) {
            Assert.areEqual('SESSION', e.code);
        }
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
