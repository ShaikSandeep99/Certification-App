@IsTest
private class CertHubDailyJobTest {
    @IsTest
    static void certificationExpiryAndAlerts() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c ai = CertHubTestFactory.cert('AI Associate', 10000, null);
        Certification__c pd1 = CertHubTestFactory.cert('Platform Developer I', 20000, null);
        Contact emp = CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-3), null);
        Date today = Date.today();
        Employee_Certification__c expired = CertHubTestFactory.passed(emp.Id, admin.Id, today.addMonths(-13));
        Employee_Certification__c in20 = CertHubTestFactory.passed(emp.Id, ai.Id, today.addMonths(-12).addDays(20));
        Employee_Certification__c in80 = CertHubTestFactory.passed(emp.Id, pd1.Id, today.addMonths(-12).addDays(80));
        Test.startTest();
        CertHubDailyJob.certExpiry(today);
        Integer firstRun = CertHubEmailService.sentInTest.size();
        CertHubDailyJob.certExpiry(today); // idempotent
        Test.stopTest();
        Assert.areEqual('Expired', [SELECT Status__c FROM Employee_Certification__c WHERE Id = :expired.Id].Status__c);
        Employee_Certification__c a20 = [SELECT Alert_30_Sent_On__c, Alert_60_Sent_On__c, Alert_90_Sent_On__c FROM Employee_Certification__c WHERE Id = :in20.Id];
        Assert.areEqual(today, a20.Alert_30_Sent_On__c);
        Assert.areEqual(today, a20.Alert_90_Sent_On__c, 'earlier flags marked so only one email is sent');
        Employee_Certification__c a80 = [SELECT Alert_30_Sent_On__c, Alert_90_Sent_On__c FROM Employee_Certification__c WHERE Id = :in80.Id];
        Assert.areEqual(today, a80.Alert_90_Sent_On__c);
        Assert.isNull(a80.Alert_30_Sent_On__c);
        Assert.areEqual(2, firstRun);
        Assert.areEqual(firstRun, CertHubEmailService.sentInTest.size(), 'second run sends nothing');
    }

    @IsTest
    static void voucherExpiryRemindersAndResultFollowUp() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c pd1 = CertHubTestFactory.cert('Platform Developer I', 20000, null);
        Contact a = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Contact b = CertHubTestFactory.eligibleFullTime('Vikram', null, admin);
        Voucher_Request__c ra = CertHubTestFactory.assigned(a, builder, Date.today().addDays(5));
        Voucher_Request__c rb = CertHubTestFactory.assigned(b, pd1, Date.today().addDays(60));
        CertHubRequestService.scheduleExam(b.Id, rb.Id, Date.today().addDays(3));
        Exam_Voucher__c spare = CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(20));
        Test.startTest();
        Date today = Date.today();
        CertHubDailyJob.voucherReminders(today);
        CertHubDailyJob.unassignedVoucherAlert(today);
        CertHubDailyJob.examReminders(today);
        // simulate the job running 10 days later: voucher A expired unused; exam B is 7 days in the past
        Date later = today.addDays(10);
        CertHubDailyJob.voucherExpiry(later);
        CertHubDailyJob.resultReminders(later);
        CertHubDailyJob.resultReminders(later.addDays(1));
        Test.stopTest();
        Voucher_Request__c afterA = [SELECT Status__c, Voucher_Reminder_7_Sent_On__c, Voucher__r.Status__c FROM Voucher_Request__c WHERE Id = :ra.Id];
        Assert.areEqual(today, afterA.Voucher_Reminder_7_Sent_On__c);
        Assert.areEqual('Voucher Expired (Unused)', afterA.Status__c);
        Assert.areEqual('Expired', afterA.Voucher__r.Status__c);
        Assert.areEqual(today, [SELECT Expiry_Alert_Sent_On__c FROM Exam_Voucher__c WHERE Id = :spare.Id].Expiry_Alert_Sent_On__c);
        Voucher_Request__c afterB = [SELECT Exam_Reminder_Sent_On__c, Result_Reminder_Count__c FROM Voucher_Request__c WHERE Id = :rb.Id];
        Assert.areEqual(today, afterB.Exam_Reminder_Sent_On__c);
        Assert.areEqual(2, afterB.Result_Reminder_Count__c.intValue(), 'day 2 and day 7 reminders');
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :rb.Id], 'one follow-up task for the Coordinator');
    }

    @IsTest
    static void approvalRemindersNudgePurgeAndSchedule() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact a = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Voucher_Request__c r = CertHubTestFactory.submitted(a, builder);
        insert new Employee_Certification__c(Employee__c = a.Id, Certification__c = builder.Id, Status__c = 'Passed',
            Source__c = 'Migrated', Details_Needed__c = true);
        insert new Employee_Login__c(Contact__c = a.Id, Status__c = 'Closed');
        Test.startTest();
        CertHubDailyJob.approvalReminders(Date.today().addDays(4));
        CertHubDailyJob.detailsNudge(Date.today());
        CertHubDailyJob.purge(Datetime.now().addDays(30));
        String jobId = System.schedule('CertHub Daily test', '0 30 5 * * ?', new CertHubDailyJob());
        CertHubDailyJob.runAll(Date.today());
        Test.stopTest();
        Assert.isNotNull(jobId);
        Assert.areEqual(Date.today().addDays(4), [SELECT Approval_Reminder_Sent_On__c FROM Voucher_Request__c WHERE Id = :r.Id].Approval_Reminder_Sent_On__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Employee_Login__c WHERE Status__c = 'Closed']);
        Assert.isTrue(CertHubDailyJob.isMonday(Date.newInstance(2026, 12, 7)));
        Assert.isFalse(CertHubDailyJob.isMonday(Date.newInstance(2026, 12, 9)));
    }
}
