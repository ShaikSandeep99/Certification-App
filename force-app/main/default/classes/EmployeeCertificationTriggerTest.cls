@IsTest
private class EmployeeCertificationTriggerTest {
    @IsTest
    static void expiryDetailsAndVerification() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c forever = CertHubTestFactory.cert('Never Expires', 0, null);
        forever.Validity_Months__c = 0;
        update forever;
        Contact emp = CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-2), null);
        Date issued = Date.today().addMonths(-1);
        Test.startTest();
        Employee_Certification__c migrated = new Employee_Certification__c(
            Employee__c = emp.Id, Certification__c = admin.Id, Status__c = 'Passed', Source__c = 'Migrated', Details_Needed__c = true
        );
        insert migrated;
        Employee_Certification__c noExpiry = CertHubTestFactory.passed(emp.Id, forever.Id, issued);
        Employee_Certification__c m = [SELECT Expiry_Date__c, Duplicate_Key__c FROM Employee_Certification__c WHERE Id = :migrated.Id];
        Assert.isNull(m.Expiry_Date__c, 'no issue date yet');
        Assert.areEqual(String.valueOf(emp.Id) + '-' + String.valueOf(admin.Id), m.Duplicate_Key__c);
        // employee adds the issue date: Details Needed cleared, expiry calculated (CERT-02, CERT-08)
        migrated.Issue_Date__c = issued;
        migrated.Alert_90_Sent_On__c = Date.today();
        update migrated;
        m = [SELECT Expiry_Date__c, Details_Needed__c, Alert_90_Sent_On__c FROM Employee_Certification__c WHERE Id = :migrated.Id];
        Assert.areEqual(issued.addMonths(12), m.Expiry_Date__c);
        Assert.isFalse(m.Details_Needed__c);
        Assert.isNull(m.Alert_90_Sent_On__c, 'alert flags reset when expiry changes');
        Assert.isNull([SELECT Expiry_Date__c FROM Employee_Certification__c WHERE Id = :noExpiry.Id].Expiry_Date__c);
        // verify needs a credential; verified by/on stamped
        migrated.Verified__c = true;
        try {
            update migrated;
            Assert.fail('verification needs a credential ID or URL');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('credential'));
        }
        migrated.Credential_ID__c = 'CRED-1';
        update migrated;
        Employee_Certification__c v = [SELECT Verified_By__c, Verified_On__c FROM Employee_Certification__c WHERE Id = :migrated.Id];
        Assert.areEqual(UserInfo.getUserId(), v.Verified_By__c);
        Assert.areEqual(Date.today(), v.Verified_On__c);
        Test.stopTest();
    }

    @IsTest
    static void expiredBecomesPassedAfterMaintenance() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Contact emp = CertHubTestFactory.employee('Neha', 'Full-time', Date.today().addYears(-3), null);
        Employee_Certification__c ec = CertHubTestFactory.passed(emp.Id, admin.Id, Date.today().addMonths(-13));
        ec.Status__c = 'Expired';
        update ec;
        Test.startTest();
        ec.Maintenance_Completed_On__c = Date.today();
        update ec;
        Test.stopTest();
        Employee_Certification__c after = [SELECT Status__c, Expiry_Date__c FROM Employee_Certification__c WHERE Id = :ec.Id];
        Assert.areEqual('Passed', after.Status__c);
        Assert.areEqual(Date.today().addMonths(12), after.Expiry_Date__c);
    }

    @IsTest
    static void failedResultCompletesRequestAndUsesVoucher() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Vikram', null, admin);
        Voucher_Request__c r = CertHubTestFactory.assigned(emp, builder, Date.today().addDays(30));
        Employee_Certification__c ec = new Employee_Certification__c(
            Employee__c = emp.Id, Certification__c = builder.Id, Voucher_Request__c = r.Id, Status__c = 'Planned'
        );
        insert ec;
        Test.startTest();
        ec.Status__c = 'Failed';
        ec.Exam_Date__c = Date.today();
        update ec;
        Test.stopTest();
        Voucher_Request__c after = [SELECT Status__c, Exam_Outcome__c, Voucher__r.Status__c FROM Voucher_Request__c WHERE Id = :r.Id];
        Assert.areEqual('Completed', after.Status__c);
        Assert.areEqual('Failed', after.Exam_Outcome__c);
        Assert.areEqual('Used', after.Voucher__r.Status__c);
    }
}
