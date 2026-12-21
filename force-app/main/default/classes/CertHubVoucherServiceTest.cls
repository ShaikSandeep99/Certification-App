@IsTest
private class CertHubVoucherServiceTest {
    private static Certification__c admin;
    private static Certification__c builder;
    private static Contact emp;

    private static Voucher_Request__c setup() {
        CertHubTestFactory.useSettings();
        admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        return CertHubTestFactory.approved(emp, builder);
    }

    @IsTest
    static void prepareCountsOnlyValidVouchers() {
        Voucher_Request__c r = setup();
        // expires before the preferred exam date (VAL-12): not offered
        CertHubTestFactory.voucher(builder.Id, '50%', r.Preferred_Exam_Date__c.addDays(-1));
        // expires today: Expired at once by the trigger, never offered
        Exam_Voucher__c expiresToday = CertHubTestFactory.voucher(builder.Id, '50%', Date.today());
        // any voucher type is offered; the type sets the split. Soonest expiry first and pre-selected.
        Exam_Voucher__c later = CertHubTestFactory.voucher(builder.Id, 'Full', r.Preferred_Exam_Date__c.addDays(40));
        Exam_Voucher__c soonest = CertHubTestFactory.voucher(builder.Id, '50%', r.Preferred_Exam_Date__c.addDays(30));
        Test.startTest();
        CertHubVoucherService.Preparation p = CertHubVoucherService.prepare(r.Id);
        Test.stopTest();
        Assert.isTrue(p.ok);
        Assert.areEqual(2, p.availableCount);
        Assert.areEqual(r.Preferred_Exam_Date__c, p.minExpiry);
        Assert.isNull(p.voucherType, 'no fixed type for full-time staff');
        Assert.areEqual(soonest.Id, p.defaultVoucherId, 'soonest-expiring voucher is pre-selected');
        Assert.areEqual(soonest.Id, p.vouchers[0].Id);
        Assert.areEqual(later.Id, p.vouchers[1].Id);
        Assert.areEqual('Expired', [SELECT Status__c FROM Exam_Voucher__c WHERE Id = :expiresToday.Id].Status__c);
    }

    @IsTest
    static void assignHashesCodeAndEmailsT2() {
        Voucher_Request__c r = setup();
        Exam_Voucher__c v = CertHubTestFactory.voucher(builder.Id, '50%', r.Preferred_Exam_Date__c.addDays(30));
        Test.startTest();
        CertHubVoucherService.assign(r.Id, v.Id, ' abcd-7qx2 ');
        Test.stopTest();
        Exam_Voucher__c after = [
            SELECT Status__c, Assigned_Employee__c, Voucher_Request__c, Code_Hash__c, Code_Last4__c, Assigned_On__c
            FROM Exam_Voucher__c WHERE Id = :v.Id
        ];
        Assert.areEqual('Assigned', after.Status__c);
        Assert.areEqual(emp.Id, after.Assigned_Employee__c);
        Assert.areEqual(r.Id, after.Voucher_Request__c);
        Assert.areEqual('7QX2', after.Code_Last4__c);
        Assert.areEqual(CertHubCrypto.sha256Hex('ABCD-7QX2'), after.Code_Hash__c);
        Voucher_Request__c req = [SELECT Status__c, Voucher__c, Voucher_Type__c, Company_Share__c, Employee_Share__c, Employee_Share_Status__c FROM Voucher_Request__c WHERE Id = :r.Id];
        Assert.areEqual('Voucher Assigned', req.Status__c);
        Assert.areEqual(v.Id, req.Voucher__c);
        // the split comes from the assigned voucher (nothing was in stock at submit)
        Assert.areEqual('50%', req.Voucher_Type__c);
        Assert.areEqual(10000, req.Company_Share__c.intValue());
        Assert.areEqual(10000, req.Employee_Share__c.intValue());
        Assert.areEqual('Pending', req.Employee_Share_Status__c);
        Boolean codeEmailed = false;
        for (Messaging.SingleEmailMessage m : CertHubEmailService.sentInTest) {
            if (m.getHtmlBody() != null && m.getHtmlBody().contains('ABCD-7QX2')) {
                codeEmailed = true;
            }
        }
        Assert.isTrue(codeEmailed, 'T2 must carry the code');
    }

    @IsTest
    static void reusedCodeAndUnavailableVoucherAreRejected() {
        Voucher_Request__c r = setup();
        Exam_Voucher__c used = CertHubTestFactory.voucher(builder.Id, '50%', r.Preferred_Exam_Date__c.addDays(30));
        used.Code_Hash__c = CertHubCrypto.sha256Hex('DUPLICATE1');
        update used;
        Exam_Voucher__c v = CertHubTestFactory.voucher(builder.Id, '50%', r.Preferred_Exam_Date__c.addDays(30));
        Test.startTest();
        try {
            CertHubVoucherService.assign(r.Id, v.Id, 'duplicate1');
            Assert.fail('a code used before must be rejected');
        } catch (CertHubException e) {
            Assert.isTrue(e.getMessage().contains('used before'));
        }
        try {
            CertHubVoucherService.assign(r.Id, v.Id, 'ab');
            Assert.fail('short code');
        } catch (CertHubException e) {
            Assert.areEqual('VALIDATION', e.code);
        }
        v.Status__c = 'Expired';
        update v;
        try {
            CertHubVoucherService.assign(r.Id, v.Id, 'NEWCODE99');
            Assert.fail('voucher not available');
        } catch (CertHubException e) {
            Assert.areEqual('NOT_ALLOWED', e.code);
        }
        Test.stopTest();
        Assert.areEqual('Approved', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c);
    }

    @IsTest
    static void noVoucherCreatesOneTaskAndT11() {
        Voucher_Request__c r = setup();
        Test.startTest();
        CertHubVoucherService.Preparation p = CertHubVoucherService.prepare(r.Id);
        String msg = CertHubVoucherService.noVoucher(r.Id);
        CertHubVoucherService.noVoucher(r.Id);
        Test.stopTest();
        Assert.areEqual(0, p.availableCount);
        Assert.isTrue(p.message.contains('No voucher available'));
        Assert.isTrue(msg.contains('task'));
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :r.Id]);
    }

    @IsTest
    static void prepareRefusesRequestThatIsNotApproved() {
        CertHubTestFactory.useSettings();
        Certification__c a = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c b = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact e = CertHubTestFactory.eligibleFullTime('Neha', null, a);
        Voucher_Request__c r = CertHubTestFactory.submitted(e, b);
        CertHubVoucherService.Preparation p = CertHubVoucherService.prepare(r.Id);
        Assert.isFalse(p.ok);
        Assert.isTrue(p.message.contains('Approved'));
    }
}
