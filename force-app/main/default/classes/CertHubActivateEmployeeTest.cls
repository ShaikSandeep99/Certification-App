/** Activate Employee action and clearing of the deactivation reason on reactivation. Creates no Users. */
@IsTest
private class CertHubActivateEmployeeTest {
    private static Integer seq = 0;

    /** An inactive employee as left by Deactivate Employee, with a failed-login lockout still on the record. */
    private static Contact inactiveEmployee(Id coordinatorId) {
        seq++;
        String key = 'act' + seq + String.valueOf(Math.abs(Crypto.getRandomInteger())).left(6);
        Contact c = new Contact(
            RecordTypeId = CertHubTestFactory.employeeRecordTypeId(),
            FirstName = 'Ravi',
            LastName = 'Tester',
            Company_Email__c = key + '@' + CertHubTestFactory.emailDomain(),
            Employee_ID__c = 'EMP-' + key.right(10),
            Department__c = 'Salesforce',
            Employment_Type__c = 'Full-time',
            Date_of_Joining__c = Date.today().addYears(-1),
            Coordinator__c = coordinatorId,
            Is_Active__c = false,
            Deactivation_Reason__c = 'Left the company',
            Failed_Login_Count__c = 4,
            Login_Locked_Until__c = Datetime.now().addHours(1)
        );
        insert c;
        return c;
    }

    private static Contact reload(Id contactId) {
        return [
            SELECT Is_Active__c, Deactivation_Reason__c, Failed_Login_Count__c, Login_Locked_Until__c, Coordinator__c,
                Must_Change_Password__c, Temp_Password_Expires_At__c
            FROM Contact WHERE Id = :contactId
        ];
    }

    private static CertHubFlowActions.Result run(String action, Id recordId, Boolean sendTempPassword) {
        CertHubFlowActions.Request r = new CertHubFlowActions.Request();
        r.action = action;
        r.recordId = recordId;
        r.sendTempPassword = sendTempPassword;
        return CertHubFlowActions.run(new List<CertHubFlowActions.Request>{ r })[0];
    }

    // ------------------------------------------------------------------ trigger
    @IsTest
    static void reactivationByEditClearsReasonAndLockout() {
        CertHubTestFactory.useSettings();
        Contact c = inactiveEmployee(UserInfo.getUserId());
        Test.startTest();
        update new Contact(Id = c.Id, Is_Active__c = true);
        Test.stopTest();
        Contact after = reload(c.Id);
        Assert.isTrue(after.Is_Active__c, 'employee should be active');
        Assert.isNull(after.Deactivation_Reason__c, 'reason is cleared on reactivation');
        Assert.areEqual(0, after.Failed_Login_Count__c, 'failed logins are reset on reactivation');
        Assert.isNull(after.Login_Locked_Until__c, 'lockout is cleared on reactivation');
    }

    @IsTest
    static void updateThatKeepsEmployeeInactiveKeepsReason() {
        CertHubTestFactory.useSettings();
        Contact c = inactiveEmployee(UserInfo.getUserId());
        Test.startTest();
        update new Contact(Id = c.Id, Title = 'Consultant');
        Test.stopTest();
        Contact after = reload(c.Id);
        Assert.isFalse(after.Is_Active__c, 'employee stays inactive');
        Assert.areEqual('Left the company', after.Deactivation_Reason__c, 'reason is kept while inactive');
        Assert.areEqual(4, after.Failed_Login_Count__c, 'failed logins are kept while inactive');
    }

    @IsTest
    static void bulkReactivationClearsEveryRow() {
        CertHubTestFactory.useSettings();
        List<Contact> rows = new List<Contact>();
        for (Integer i = 0; i < 20; i++) {
            rows.add(inactiveEmployee(UserInfo.getUserId()));
        }
        Contact keptInactive = inactiveEmployee(UserInfo.getUserId());
        List<Contact> upd = new List<Contact>();
        for (Contact c : rows) {
            upd.add(new Contact(Id = c.Id, Is_Active__c = true));
        }
        upd.add(new Contact(Id = keptInactive.Id, Title = 'Consultant'));
        Test.startTest();
        update upd;
        Test.stopTest();
        Assert.areEqual(0, [SELECT COUNT() FROM Contact WHERE Id IN :rows AND Deactivation_Reason__c != NULL],
            'every reactivated row is cleared');
        Assert.areEqual('Left the company', reload(keptInactive.Id).Deactivation_Reason__c, 'inactive row keeps its reason');
    }

    // ------------------------------------------------------------------ service
    @IsTest
    static void activateWithTemporaryPasswordSendsT14() {
        CertHubTestFactory.useSettings();
        Contact c = inactiveEmployee(UserInfo.getUserId());
        CertHubEmailService.sentInTest.clear();
        Test.startTest();
        CertHubRegistrationService.activate(c.Id, true);
        Test.stopTest();
        Contact after = reload(c.Id);
        Assert.isTrue(after.Is_Active__c, 'employee should be active');
        Assert.isNull(after.Deactivation_Reason__c, 'reason is cleared');
        Assert.isTrue(after.Must_Change_Password__c, 'temporary password must be changed at first sign-in');
        Assert.isNotNull(after.Temp_Password_Expires_At__c, 'temporary password has an expiry');
        Assert.areEqual(1, [SELECT COUNT() FROM Employee_Credential__c WHERE Contact__c = :c.Id AND Is_Temporary__c = TRUE],
            'a temporary credential is stored (hashed)');
        Assert.areEqual(1, CertHubEmailService.sentInTest.size(), 'T14 should be sent');
    }

    @IsTest
    static void activateWithoutTemporaryPasswordSendsNothing() {
        CertHubTestFactory.useSettings();
        Contact c = inactiveEmployee(UserInfo.getUserId());
        CertHubEmailService.sentInTest.clear();
        Test.startTest();
        CertHubRegistrationService.activate(c.Id, false);
        Test.stopTest();
        Contact after = reload(c.Id);
        Assert.isTrue(after.Is_Active__c, 'employee should be active');
        Assert.isNull(after.Deactivation_Reason__c, 'reason is cleared');
        Assert.areNotEqual(true, after.Must_Change_Password__c, 'no temporary password was issued');
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Credential__c WHERE Contact__c = :c.Id], 'no credential created');
        Assert.isTrue(CertHubEmailService.sentInTest.isEmpty(), 'no email should be sent');
    }

    @IsTest
    static void activateAlreadyActiveIsRefused() {
        CertHubTestFactory.useSettings();
        Contact c = CertHubTestFactory.employee('Meera', 'Full-time', Date.today().addYears(-1), null);
        Test.startTest();
        try {
            CertHubRegistrationService.activate(c.Id, true);
            Assert.fail('activating an active employee must be refused');
        } catch (CertHubException e) {
            Assert.areEqual('NOT_ALLOWED', e.code, 'error code');
            Assert.areEqual('This employee is already active.', e.getMessage(), 'error message');
        }
        Test.stopTest();
    }

    @IsTest
    static void activateFillsBlankCoordinatorWithRunningUser() {
        CertHub_Setting__mdt s = CertHubTestFactory.useSettings();
        s.Coordinator_Username__c = null; // no default Coordinator, so the trigger leaves it blank
        Contact c = inactiveEmployee(null);
        Assert.isNull(reload(c.Id).Coordinator__c, 'precondition: no Coordinator');
        Test.startTest();
        CertHubRegistrationService.activate(c.Id, false);
        Test.stopTest();
        Contact after = reload(c.Id);
        Assert.isTrue(after.Is_Active__c, 'employee should be active');
        Assert.areEqual(UserInfo.getUserId(), after.Coordinator__c, 'running user becomes the Coordinator');
    }

    // ------------------------------------------------------------------ flow actions
    @IsTest
    static void flowActionsActivatePath() {
        CertHubTestFactory.useSettings();
        CertHubTestFactory.permissions(true, false);
        Contact c = inactiveEmployee(UserInfo.getUserId());
        CertHubEmailService.sentInTest.clear();
        Test.startTest();
        CertHubFlowActions.Result prep = run('activatePrepare', c.Id, null);
        Assert.isTrue(prep.ok, prep.message);
        Assert.isTrue(prep.canAct, 'inactive employee can be activated');
        Assert.isTrue(prep.summary.contains('Ravi'), 'summary shows the employee name');
        Assert.isTrue(prep.detailsHtml.contains('Left the company'), 'screen shows the old reason');

        CertHubFlowActions.Result res = run('activate', c.Id, true);
        Assert.isTrue(res.ok, res.message);
        Assert.areEqual('The employee was activated. A new temporary password was emailed.', res.message, 'message');
        Assert.areEqual(1, CertHubEmailService.sentInTest.size(), 'T14 should be sent');

        CertHubFlowActions.Result again = run('activatePrepare', c.Id, null);
        Assert.isFalse(again.ok, 'already active');
        Assert.isFalse(again.canAct, 'already active');
        Assert.areEqual('This employee is already active.', again.message, 'message');
        CertHubFlowActions.Result againActivate = run('activate', c.Id, false);
        Assert.isFalse(againActivate.ok, 'already active');
        Test.stopTest();
        Assert.isNull(reload(c.Id).Deactivation_Reason__c, 'reason is cleared');
    }

    @IsTest
    static void flowActionsActivateWithoutEmailAndDeactivateRoundTrip() {
        CertHubTestFactory.useSettings();
        CertHubTestFactory.permissions(true, false);
        Contact c = CertHubTestFactory.employee('Kiran', 'Full-time', Date.today().addYears(-1), null);
        Test.startTest();
        CertHubFlowActions.Request deact = new CertHubFlowActions.Request();
        deact.action = 'deactivate';
        deact.recordId = c.Id;
        deact.comments = 'Long leave';
        Assert.isTrue(CertHubFlowActions.run(new List<CertHubFlowActions.Request>{ deact })[0].ok, 'deactivated');
        Assert.areEqual('Long leave', reload(c.Id).Deactivation_Reason__c, 'reason stored on deactivation');
        CertHubEmailService.sentInTest.clear();
        CertHubFlowActions.Result res = run('activate', c.Id, false);
        Assert.isTrue(res.ok, res.message);
        Assert.areEqual('The employee was activated.', res.message, 'message');
        Assert.isTrue(CertHubEmailService.sentInTest.isEmpty(), 'no email should be sent');
        Test.stopTest();
        Contact after = reload(c.Id);
        Assert.isTrue(after.Is_Active__c, 'employee should be active');
        Assert.isNull(after.Deactivation_Reason__c, 'reason is cleared');
    }

    @IsTest
    static void activateNeedsManagePermission() {
        CertHubTestFactory.useSettings();
        CertHubTestFactory.permissions(false, false);
        Contact c = inactiveEmployee(UserInfo.getUserId());
        CertHubFlowActions.Result res = run('activate', c.Id, false);
        Assert.isFalse(res.ok, 'refused without CertHub_Manage');
        Assert.isFalse(reload(c.Id).Is_Active__c, 'employee stays inactive');
    }
}
