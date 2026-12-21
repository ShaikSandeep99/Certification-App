@IsTest
private class CertHubRequestServiceTest {
    @IsTest
    static void submitCreatesRequestAndSendsT1() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        // the snapshot type and shares come from the voucher in stock (company pays 50%)
        CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(90));
        Test.startTest();
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(
            emp.Id, builder.Id, Date.today().addDays(30), 'Client project', true);
        Test.stopTest();
        Assert.isTrue(res.ok, String.valueOf(res.failedRules));
        Assert.isTrue(res.requestNumber.startsWith('VR-'));
        Voucher_Request__c r = [
            SELECT Status__c, Voucher_Type__c, Employee_Share__c, Company_Share__c, Employee_Share_Status__c,
                Financial_Year__c, Department__c, Employment_Type__c, Approver__c, OwnerId, Declaration_Accepted_On__c
            FROM Voucher_Request__c WHERE Id = :res.requestId
        ];
        Assert.areEqual('Submitted', r.Status__c);
        Assert.areEqual('50%', r.Voucher_Type__c);
        Assert.areEqual(10000, r.Employee_Share__c.intValue());
        Assert.areEqual('Pending', r.Employee_Share_Status__c);
        Assert.areEqual(CertHubSettings.financialYear(Date.today()), r.Financial_Year__c);
        Assert.areEqual('Salesforce', r.Department__c);
        Assert.areEqual(UserInfo.getUserId(), r.Approver__c);
        Assert.areEqual(UserInfo.getUserId(), r.OwnerId);
        Assert.isNotNull(r.Declaration_Accepted_On__c);
        Assert.isTrue(CertHubEmailService.sentInTest.size() >= 1, 'T1 should be sent');
    }

    @IsTest
    static void submitReturnsAllFailedRulesAndSavesNothing() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Contact emp = CertHubTestFactory.employee('Karan', 'Full-time', Date.today().addMonths(-6), null);
        Test.startTest();
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(emp.Id, admin.Id, Date.today().addDays(-1), '', false);
        Test.stopTest();
        Assert.isFalse(res.ok);
        // tenure, prior certification, past date, justification, declaration
        Assert.areEqual(5, res.failedRules.size());
        Assert.areEqual(0, [SELECT COUNT() FROM Voucher_Request__c]);
    }

    @IsTest
    static void internSubmitStoresDeduction() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 18000, null);
        Contact emp = CertHubTestFactory.employee('Rohit', 'Intern', Date.today().addMonths(-2), null);
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(emp.Id, admin.Id, Date.today().addDays(10), 'Learning', true);
        Assert.isTrue(res.ok);
        Voucher_Request__c r = [
            SELECT Voucher_Type__c, Salary_Deduction_Applicable__c, Deduction_Amount__c, Deduction_Status__c, Declaration_Version__c
            FROM Voucher_Request__c WHERE Id = :res.requestId
        ];
        Assert.areEqual('Full', r.Voucher_Type__c);
        Assert.isTrue(r.Salary_Deduction_Applicable__c);
        Assert.areEqual(18000, r.Deduction_Amount__c.intValue());
        Assert.areEqual('Pending', r.Deduction_Status__c);
        Assert.areEqual('v1', r.Declaration_Version__c);
    }

    @IsTest
    static void employeeCancelOnlyWhileOpenAndOnlyOwnRequest() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Contact other = CertHubTestFactory.eligibleFullTime('Meera', null, admin);
        Voucher_Request__c r = CertHubTestFactory.submitted(emp, builder);
        Test.startTest();
        try {
            CertHubRequestService.cancelByEmployee(other.Id, r.Id, 'not mine');
            Assert.fail('another employee must not see this request');
        } catch (CertHubException e) {
            Assert.areEqual('NOT_FOUND', e.code);
        }
        CertHubRequestService.cancelByEmployee(emp.Id, r.Id, 'Changed plans');
        Test.stopTest();
        Voucher_Request__c after = [SELECT Status__c, Cancelled_By__c, Cancelled_On__c FROM Voucher_Request__c WHERE Id = :r.Id];
        Assert.areEqual('Cancelled', after.Status__c);
        Assert.areEqual('Employee', after.Cancelled_By__c);
        Assert.isNotNull(after.Cancelled_On__c);
    }

    @IsTest
    static void decideApproveAndRejectWithHistory() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c pd1 = CertHubTestFactory.cert('Platform Developer I', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Voucher_Request__c r1 = CertHubTestFactory.submitted(emp, builder);
        Voucher_Request__c r2 = CertHubTestFactory.submitted(emp, pd1);
        Test.startTest();
        try {
            CertHubRequestService.decide(r1.Id, 'Reject', '');
            Assert.fail('reason required');
        } catch (CertHubException e) {
            Assert.areEqual('VALIDATION', e.code);
        }
        CertHubRequestService.decide(r1.Id, 'Approve', 'Book before January');
        // D-10: the second request in the same FY cannot also be approved
        try {
            CertHubRequestService.decide(r2.Id, 'Approve', null);
            Assert.fail('yearly limit must be re-checked on approval');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('ELG-03'));
        }
        CertHubRequestService.decide(r2.Id, 'Reject', 'Only one voucher per year');
        Test.stopTest();
        Assert.areEqual('Approved', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r1.Id].Status__c);
        Assert.areEqual('Rejected', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r2.Id].Status__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Approval_History__c]);
        Approval_History__c h = [SELECT Decision__c, Acted_As__c FROM Approval_History__c WHERE Voucher_Request__c = :r1.Id];
        Assert.areEqual('Approved', h.Decision__c);
        Assert.areEqual('Coordinator', h.Acted_As__c);
        try {
            update new Approval_History__c(Id = [SELECT Id FROM Approval_History__c LIMIT 1].Id, Comments__c = 'edit');
            Assert.fail('history is immutable');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('cannot be changed'));
        }
    }

    @IsTest
    static void invalidTransitionIsBlocked() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Voucher_Request__c r = CertHubTestFactory.submitted(emp, builder);
        Test.startTest();
        try {
            update new Voucher_Request__c(Id = r.Id, Status__c = 'Completed');
            Assert.fail('Submitted to Completed is not allowed');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('Status cannot change'));
        }
        try {
            insert new Voucher_Request__c(Employee__c = emp.Id, Certification__c = builder.Id, Status__c = 'Approved',
                Preferred_Exam_Date__c = Date.today().addDays(5), Justification__c = 'x');
            Assert.fail('new requests must start as Submitted');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('Submitted'));
        }
        Test.stopTest();
    }

    @IsTest
    static void triggerGuardBlocksIneligibleInsertFromAnyChannel() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Contact emp = CertHubTestFactory.employee('Karan', 'Full-time', Date.today().addMonths(-3), null);
        Test.startTest();
        try {
            insert new Voucher_Request__c(Employee__c = emp.Id, Certification__c = admin.Id, Status__c = 'Submitted',
                Preferred_Exam_Date__c = Date.today().addDays(5), Justification__c = 'x', Declaration_Accepted_On__c = Datetime.now());
            Assert.fail('ineligible request must be blocked');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('ELG-02'));
        }
        Test.stopTest();
    }

    @IsTest
    static void scheduleExamCreatesPlannedRecord() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Voucher_Request__c r = CertHubTestFactory.assigned(emp, builder, Date.today().addDays(40));
        Test.startTest();
        try {
            CertHubRequestService.scheduleExam(emp.Id, r.Id, Date.today().addDays(60));
            Assert.fail('date after voucher expiry');
        } catch (CertHubException e) {
            Assert.areEqual('VALIDATION', e.code);
        }
        CertHubRequestService.scheduleExam(emp.Id, r.Id, Date.today().addDays(10));
        Test.stopTest();
        Assert.areEqual('Exam Scheduled', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c);
        Employee_Certification__c ec = [SELECT Status__c, Exam_Date__c FROM Employee_Certification__c WHERE Voucher_Request__c = :r.Id];
        Assert.areEqual('Planned', ec.Status__c);
        Assert.areEqual(Date.today().addDays(10), ec.Exam_Date__c);
    }

    @IsTest
    static void coordinatorCancelAfterAssignmentReturnsOrExpiresVoucher() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c pd1 = CertHubTestFactory.cert('Platform Developer I', 20000, null);
        Contact a = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Contact b = CertHubTestFactory.eligibleFullTime('Vikram', null, admin);
        Voucher_Request__c r1 = CertHubTestFactory.assigned(a, builder, Date.today().addDays(40));
        Voucher_Request__c r2 = CertHubTestFactory.assigned(b, pd1, Date.today().addDays(40));
        Test.startTest();
        try {
            CertHubRequestService.cancelByCoordinator(r1.Id, 'Left project', null);
            Assert.fail('voucher handling is required');
        } catch (CertHubException e) {
            Assert.areEqual('VALIDATION', e.code);
        }
        CertHubRequestService.cancelByCoordinator(r1.Id, 'Left project', 'Returned to Available');
        CertHubRequestService.cancelByCoordinator(r2.Id, 'Code given out', 'Marked Expired');
        Test.stopTest();
        Exam_Voucher__c v1 = [SELECT Status__c, Assigned_Employee__c, Code_Last4__c FROM Exam_Voucher__c WHERE Voucher_Request__c = NULL AND Certification__c = :builder.Id];
        Assert.areEqual('Available', v1.Status__c);
        Assert.isNull(v1.Assigned_Employee__c);
        Assert.isNull(v1.Code_Last4__c);
        Assert.areEqual('Expired', [SELECT Status__c FROM Exam_Voucher__c WHERE Certification__c = :pd1.Id].Status__c);
        Assert.areEqual('Returned to Available', [SELECT Voucher_On_Cancellation__c FROM Voucher_Request__c WHERE Id = :r1.Id].Voucher_On_Cancellation__c);
    }
}
