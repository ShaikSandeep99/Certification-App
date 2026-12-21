/** Exam vouchers expire on their expiry date (Available) or the day after (Assigned). Creates no Users. */
@IsTest
private class CertHubVoucherExpiryTest {
    private static Certification__c admin;
    private static Certification__c builder;
    private static Contact emp;

    private static void setup() {
        CertHubTestFactory.useSettings();
        admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
    }

    private static String statusOf(Id voucherId) {
        return [SELECT Status__c FROM Exam_Voucher__c WHERE Id = :voucherId].Status__c;
    }

    // ------------------------------------------------------------------ trigger
    @IsTest
    static void triggerExpiresAvailableVoucherSavedWithTodayOrPastExpiry() {
        setup();
        Test.startTest();
        Exam_Voucher__c expiresToday = CertHubTestFactory.voucher(builder.Id, '50%', Date.today());
        Exam_Voucher__c yesterday = CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(-1));
        Exam_Voucher__c tomorrow = CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(1));
        Test.stopTest();
        Assert.areEqual('Expired', statusOf(expiresToday.Id), 'Available expiring today is Expired on insert');
        Assert.areEqual('Expired', statusOf(yesterday.Id), 'Available with a past expiry is Expired on insert');
        Assert.areEqual('Available', statusOf(tomorrow.Id), 'expiring tomorrow is still Available');
    }

    @IsTest
    static void triggerExpiresOnUpdateButLeavesAssignedAlone() {
        setup();
        Exam_Voucher__c v = CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(30));
        Voucher_Request__c r = CertHubTestFactory.assigned(emp, builder, Date.today().addDays(30));
        Id assignedId = r.Voucher__c;
        Test.startTest();
        update new Exam_Voucher__c(Id = v.Id, Expiry_Date__c = Date.today());
        update new Exam_Voucher__c(Id = assignedId, Expiry_Date__c = Date.today());
        // bulk: many rows in one save
        List<Exam_Voucher__c> many = new List<Exam_Voucher__c>();
        for (Integer i = 0; i < 50; i++) {
            many.add(new Exam_Voucher__c(Certification__c = builder.Id, Voucher_Type__c = '25%', Cost__c = 100,
                Purchase_Date__c = Date.today().addDays(-30), Expiry_Date__c = Date.today().addDays(Math.mod(i, 2) == 0 ? 0 : 5),
                Status__c = 'Available'));
        }
        insert many;
        Test.stopTest();
        Assert.areEqual('Expired', statusOf(v.Id), 'Available moved to today is Expired');
        Assert.areEqual('Assigned', statusOf(assignedId), 'Assigned stays usable through its expiry date');
        Assert.areEqual(25, [SELECT COUNT() FROM Exam_Voucher__c WHERE Id IN :many AND Status__c = 'Expired'], 'bulk: today -> Expired');
        Assert.areEqual(25, [SELECT COUNT() FROM Exam_Voucher__c WHERE Id IN :many AND Status__c = 'Available'], 'bulk: later -> Available');
    }

    // ------------------------------------------------------------------ daily job
    @IsTest
    static void jobExpiresAvailableOnExpiryDateAndAssignedTheDayAfter() {
        setup();
        Date d = Date.today().addDays(10);
        Exam_Voucher__c spare = CertHubTestFactory.voucher(builder.Id, '50%', d);
        Voucher_Request__c r = CertHubTestFactory.assigned(emp, builder, d);
        Id assignedId = r.Voucher__c;
        Test.startTest();
        // the job running on the expiry date
        CertHubDailyJob.voucherExpiry(d);
        Assert.areEqual('Expired', statusOf(spare.Id), 'Available expires ON its expiry date');
        Assert.areEqual('Assigned', statusOf(assignedId), 'Assigned stays usable on its expiry date');
        Assert.areEqual('Voucher Assigned', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c,
            'an exam booked on the expiry date must not break');
        // the job running the day after
        CertHubDailyJob.voucherExpiry(d.addDays(1));
        Test.stopTest();
        Assert.areEqual('Expired', statusOf(assignedId), 'Assigned expires the day after its expiry date');
        Assert.areEqual('Voucher Expired (Unused)', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c,
            'existing request handling for expired assigned vouchers');
    }

    // ------------------------------------------------------------------ assignment
    @IsTest
    static void assignmentNeverOffersAVoucherExpiringToday() {
        setup();
        Voucher_Request__c r = CertHubTestFactory.approved(emp, builder);
        Date exp = r.Preferred_Exam_Date__c.addDays(10);
        Exam_Voucher__c v = CertHubTestFactory.voucher(builder.Id, '50%', exp);
        Voucher_Request__c full = [
            SELECT Id, Certification__c, Preferred_Exam_Date__c, Employment_Type__c, Salary_Deduction_Applicable__c
            FROM Voucher_Request__c WHERE Id = :r.Id
        ];
        Exam_Voucher__c expiresToday = CertHubTestFactory.voucher(builder.Id, '50%', Date.today());
        Test.startTest();
        // seen from the voucher's expiry date it is not offered; the day before it is
        Assert.areEqual(0, CertHubVoucherService.validVouchers(full, exp).size(), 'expiring that day: not offered');
        Assert.areEqual(1, CertHubVoucherService.validVouchers(full, exp.addDays(-1)).size(), 'expiring the next day: offered');
        CertHubVoucherService.Preparation p = CertHubVoucherService.prepare(r.Id);
        Assert.areEqual(1, p.availableCount, 'only the valid voucher, not the one expiring today');
        Assert.areEqual(v.Id, p.defaultVoucherId);
        try {
            CertHubVoucherService.assign(r.Id, expiresToday.Id, 'CODE-TODAY1');
            Assert.fail('a voucher expiring today must not be assignable');
        } catch (CertHubException e) {
            Assert.areEqual('NOT_ALLOWED', e.code, 'it is Expired, so no longer available');
        }
        Test.stopTest();
        Assert.areEqual('Approved', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c, 'nothing assigned');
    }
}
