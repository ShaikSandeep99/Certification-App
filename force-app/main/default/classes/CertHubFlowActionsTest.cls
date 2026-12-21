@IsTest
private class CertHubFlowActionsTest {
    private static CertHubFlowActions.Result run(CertHubFlowActions.Request req) {
        return CertHubFlowActions.run(new List<CertHubFlowActions.Request>{ req })[0];
    }

    private static CertHubFlowActions.Request req(String action, Id recordId) {
        CertHubFlowActions.Request r = new CertHubFlowActions.Request();
        r.action = action;
        r.recordId = recordId;
        return r;
    }

    @IsTest
    static void coordinatorJourneyThroughFlowActions() {
        CertHubTestFactory.useSettings();
        CertHubTestFactory.permissions(true, false);
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Voucher_Request__c r = CertHubTestFactory.submitted(emp, builder);
        Exam_Voucher__c v = CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(90));
        Test.startTest();
        CertHubFlowActions.Result prep = run(req('reviewPrepare', r.Id));
        Assert.isTrue(prep.ok, prep.message);
        Assert.isTrue(prep.details.contains('Eligibility snapshot'));
        Assert.isTrue(prep.detailsHtml.contains('<br/>'));

        CertHubFlowActions.Request decide = req('reviewDecide', r.Id);
        decide.decision = 'Approve';
        decide.comments = 'Go ahead';
        Assert.isTrue(run(decide).ok);

        CertHubFlowActions.Result ap = run(req('assignPrepare', r.Id));
        Assert.isTrue(ap.canAct, ap.message);
        Assert.areEqual(1, ap.availableCount);

        CertHubFlowActions.Request assign = req('assignVoucher', r.Id);
        assign.voucherId = v.Id;
        assign.voucherCode = 'SECRET-1234';
        CertHubFlowActions.Result assigned = run(assign);
        Assert.isTrue(assigned.ok, assigned.message);

        CertHubFlowActions.Result cp = run(req('cancelPrepare', r.Id));
        Assert.isTrue(cp.hasVoucher);
        CertHubFlowActions.Request cancel = req('cancel', r.Id);
        cancel.comments = 'Project cancelled';
        cancel.voucherHandling = 'Returned to Available';
        Assert.isTrue(run(cancel).ok);
        Test.stopTest();
        Assert.areEqual('Cancelled', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c);
        Assert.areEqual('Available', [SELECT Status__c FROM Exam_Voucher__c WHERE Id = :v.Id].Status__c);
    }

    @IsTest
    static void registerDeactivateAndVerify() {
        CertHubTestFactory.useSettings();
        CertHubTestFactory.permissions(true, true);
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Test.startTest();
        CertHubFlowActions.Request reg = req('register', null);
        reg.firstName = 'Priya';
        reg.lastName = 'Nair';
        reg.email = 'Priya.Nair@' + CertHubTestFactory.emailDomain().toUpperCase(); // mixed case, lower-cased on save
        reg.employeeId = 'EMP-0041';
        reg.department = 'Salesforce';
        reg.employmentType = 'Full-time';
        reg.dateOfJoining = Date.today().addDays(-10);
        CertHubFlowActions.Result res = run(reg);
        Assert.isTrue(res.ok, res.message);
        Contact c = [
            SELECT Company_Email__c, Email, Coordinator__c, Is_Active__c, Registered_By__c, AccountId, OwnerId
            FROM Contact WHERE Id = :res.contactId
        ];
        Assert.areEqual('priya.nair@' + CertHubTestFactory.emailDomain(), c.Company_Email__c);
        Assert.areEqual(c.Company_Email__c, c.Email);
        Assert.areEqual(UserInfo.getUserId(), c.Coordinator__c);
        Assert.areEqual(UserInfo.getUserId(), c.Registered_By__c);
        Assert.isTrue(c.Is_Active__c);
        Assert.isNotNull(c.AccountId);
        // registering the same email again is refused
        Assert.isFalse(run(reg).ok);
        // registration issues a temporary password that must be changed at first sign-in
        Contact pw = [SELECT Must_Change_Password__c, Temp_Password_Expires_At__c FROM Contact WHERE Id = :c.Id];
        Assert.isTrue(pw.Must_Change_Password__c);
        Assert.isNotNull(pw.Temp_Password_Expires_At__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Employee_Credential__c WHERE Contact__c = :c.Id AND Is_Temporary__c = TRUE]);
        String firstHash = [SELECT Password_Hash__c FROM Employee_Credential__c WHERE Contact__c = :c.Id].Password_Hash__c;
        CertHubFlowActions.Result resend = run(req('resendTempPassword', c.Id));
        Assert.isTrue(resend.ok, resend.message);
        Assert.areNotEqual(firstHash, [SELECT Password_Hash__c FROM Employee_Credential__c WHERE Contact__c = :c.Id].Password_Hash__c);
        // once the employee has their own password, resend is refused (they use Forgot password)
        update new Contact(Id = c.Id, Must_Change_Password__c = false);
        Assert.isFalse(run(req('resendTempPassword', c.Id)).ok);

        Employee_Certification__c ec = CertHubTestFactory.passed(c.Id, admin.Id, Date.today().addMonths(-1));
        CertHubFlowActions.Result vp = run(req('verifyPrepare', ec.Id));
        Assert.isTrue(vp.canAct, vp.message);
        Assert.isTrue(run(req('verify', ec.Id)).ok);
        Employee_Certification__c after = [SELECT Verified__c, Verified_By__c FROM Employee_Certification__c WHERE Id = :ec.Id];
        Assert.isTrue(after.Verified__c);
        Assert.areEqual(UserInfo.getUserId(), after.Verified_By__c);
        Assert.isFalse(run(req('verifyPrepare', ec.Id)).canAct, 'already verified');

        CertHubFlowActions.Request deact = req('deactivate', c.Id);
        deact.comments = 'Left the company';
        Assert.isTrue(run(deact).ok);
        Assert.isFalse([SELECT Is_Active__c FROM Contact WHERE Id = :c.Id].Is_Active__c);
        Assert.isFalse(run(req('unknownAction', null)).ok);
        Test.stopTest();
    }

    @IsTest
    static void noVoucherPathAndWrongApprover() {
        CertHubTestFactory.useSettings();
        CertHubTestFactory.permissions(true, false);
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Sneha', null, admin);
        Voucher_Request__c r = CertHubTestFactory.submitted(emp, builder);
        // someone else is the approver: the running user (not Admin) may not decide
        update new Voucher_Request__c(Id = r.Id, Approver__c = null);
        Test.startTest();
        CertHubFlowActions.Result denied = run(req('reviewPrepare', r.Id));
        Assert.isFalse(denied.canAct, 'only the approver can decide');
        Assert.isTrue(denied.message.contains('approver'));
        // an Admin may act for an absent Coordinator
        CertHubTestFactory.permissions(true, true);
        Assert.isTrue(run(req('reviewPrepare', r.Id)).canAct);
        update new Voucher_Request__c(Id = r.Id, Status__c = 'Approved');
        CertHubFlowActions.Result ap = run(req('assignPrepare', r.Id));
        Assert.isTrue(ap.ok);
        Assert.isFalse(ap.canAct);
        Assert.isTrue(run(req('assignNoVoucher', r.Id)).ok);
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :r.Id]);
    }

    @IsTest
    static void userWithoutPermissionIsRefused() {
        CertHubTestFactory.useSettings();
        CertHubTestFactory.permissions(false, false);
        CertHubFlowActions.Result res = run(req('reviewPrepare', null));
        Assert.isFalse(res.ok);
        Assert.isTrue(res.message.contains('permission'));
        // the real permission check runs without error
        CertHubPermissions.overrides.clear();
        Assert.isNotNull(CertHubPermissions.has('CertHub_Manage'));
    }
}
