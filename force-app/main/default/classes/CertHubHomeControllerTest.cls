@IsTest
private class CertHubHomeControllerTest {
    @IsTest
    static void homeListsWorkQueues() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c pd1 = CertHubTestFactory.cert('Platform Developer I', 20000, null);
        Contact a = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Contact b = CertHubTestFactory.eligibleFullTime('Vikram', null, admin);
        CertHubTestFactory.submitted(a, builder);
        CertHubTestFactory.approved(b, pd1);
        CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(10));
        Test.startTest();
        CertHubHomeController.HomeData d = CertHubHomeController.getHomeData();
        Test.stopTest();
        Assert.areEqual(1, d.pendingApprovals.size());
        Assert.areEqual(1, d.awaitingVoucher.size());
        Assert.areEqual(1, d.vouchersExpiring.size());
        Assert.areEqual(2, d.toVerify.size(), 'passed but not verified');
    }
}
