@IsTest
private class CertHubEligibilityServiceTest {
    private static Boolean hasFailed(CertHubEligibilityService.Result res, String ruleId) {
        for (CertHubEligibilityService.Rule r : res.failed()) {
            if (r.id == ruleId) {
                return true;
            }
        }
        return false;
    }

    @IsTest
    static void eligibleFullTimeGetsFiftyPercentVoucher() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        // the voucher type now comes from the voucher in stock (company pays 50%)
        CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(90));
        Test.startTest();
        CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(
            CertHubEligibilityService.loadEmployee(emp.Id, false),
            CertHubEligibilityService.loadCertifications(new Set<Id>{ builder.Id }).get(builder.Id),
            Date.today(), null);
        Test.stopTest();
        Assert.isTrue(res.eligible, res.failedText());
        Assert.areEqual('50%', res.voucherType);
        Assert.areEqual(10000, res.employeeShare.intValue());
        Assert.areEqual(10000, res.companyShare.intValue());
        Assert.isTrue(res.declarationRequired);
        Assert.isFalse(res.salaryDeduction);
    }

    @IsTest
    static void newFullTimeFailsTenureAndPriorCertTogether() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c sales = CertHubTestFactory.cert('Sales Cloud Consultant', 20000, admin.Id);
        Contact emp = CertHubTestFactory.employee('Karan', 'Full-time', Date.today().addMonths(-6), null);
        Test.startTest();
        CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(
            CertHubEligibilityService.loadEmployee(emp.Id, false),
            CertHubEligibilityService.loadCertifications(new Set<Id>{ sales.Id }).get(sales.Id),
            Date.today(), null);
        Test.stopTest();
        Assert.isFalse(res.eligible);
        // all failed rules are returned together (REQ-05): tenure, prior certification, prerequisite
        Assert.areEqual(3, res.failed().size(), res.failedText());
        Assert.isTrue(hasFailed(res, 'ELG-02'));
        Assert.isTrue(hasFailed(res, 'REQ-03'));
        Assert.isTrue(res.failedText().contains('12 months'));
    }

    @IsTest
    static void internIsEligibleWithSalaryDeduction() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 18000, null);
        Contact emp = CertHubTestFactory.employee('Rohit', 'Intern', Date.today().addMonths(-1), null);
        CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(
            CertHubEligibilityService.loadEmployee(emp.Id, false),
            CertHubEligibilityService.loadCertifications(new Set<Id>{ admin.Id }).get(admin.Id),
            Date.today(), null);
        Assert.isTrue(res.eligible, res.failedText());
        Assert.areEqual('Full', res.voucherType);
        Assert.isTrue(res.salaryDeduction);
        Assert.areEqual(18000, res.deductionAmount.intValue());
        Assert.areEqual(18000, res.companyShare.intValue());
        Assert.isTrue(res.declarationRequired);
        Assert.isNotNull(res.declarationText);
    }

    @IsTest
    static void expiredCertificationDoesNotCount() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, admin.Id);
        Contact emp = CertHubTestFactory.employee('Neha', 'Full-time', Date.today().addYears(-3), null);
        // issued 13 months ago with 12-month validity: expired
        Employee_Certification__c ec = CertHubTestFactory.passed(emp.Id, admin.Id, Date.today().addMonths(-13));
        CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(
            CertHubEligibilityService.loadEmployee(emp.Id, false),
            CertHubEligibilityService.loadCertifications(new Set<Id>{ builder.Id }).get(builder.Id),
            Date.today(), null);
        Assert.isFalse(res.eligible);
        Assert.isTrue(hasFailed(res, 'REQ-03'), 'expired prerequisite must not count');
        Assert.isTrue(hasFailed(res, 'ELG-02'), 'expired certification is not a passed certification');
    }

    @IsTest
    static void yearlyLimitAndDuplicateRequest() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c pd1 = CertHubTestFactory.cert('Platform Developer I', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Vikram', null, admin);
        CertHubTestFactory.approved(emp, builder);
        Test.startTest();
        Contact loaded = CertHubEligibilityService.loadEmployee(emp.Id, false);
        Map<Id, Certification__c> certs = CertHubEligibilityService.loadCertifications(new Set<Id>{ builder.Id, pd1.Id });
        CertHubEligibilityService.Result other = CertHubEligibilityService.evaluate(loaded, certs.get(pd1.Id), Date.today(), null);
        CertHubEligibilityService.Result same = CertHubEligibilityService.evaluate(loaded, certs.get(builder.Id), Date.today(), null);
        Test.stopTest();
        Assert.isTrue(hasFailed(other, 'ELG-03'), 'approved request uses the FY voucher');
        Assert.isFalse(hasFailed(other, 'REQ-04'));
        Assert.isTrue(hasFailed(same, 'REQ-04'), 'open request for the same certification');
        Assert.areEqual(1, other.countedThisFy);
    }

    @IsTest
    static void missingCoordinatorAndInactive() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Contact emp = CertHubTestFactory.employee('Sneha', 'Intern', Date.today(), null);
        Contact loaded = CertHubEligibilityService.loadEmployee(emp.Id, false);
        Certification__c c = CertHubEligibilityService.loadCertifications(new Set<Id>{ admin.Id }).get(admin.Id);
        loaded.Coordinator__c = null;
        Assert.isTrue(CertHubEligibilityService.evaluate(loaded, c, Date.today(), null).failedText().contains('manager is not set'));
        loaded.Is_Active__c = false;
        Assert.isTrue(hasFailed(CertHubEligibilityService.evaluate(loaded, c, Date.today(), null), 'EMP-04'));
        c.Is_Active__c = false;
        Assert.isTrue(hasFailed(CertHubEligibilityService.evaluate(loaded, c, Date.today(), null), 'SITE-04'));
    }

    @IsTest
    static void financialYearLabels() {
        CertHubTestFactory.useSettings();
        Assert.areEqual('2026-27', CertHubSettings.financialYear(Date.newInstance(2026, 12, 3)));
        Assert.areEqual('2025-26', CertHubSettings.financialYear(Date.newInstance(2026, 3, 31)));
        Assert.areEqual(Date.newInstance(2026, 4, 1), CertHubSettings.fyStart(Date.newInstance(2026, 4, 1)));
        Assert.areEqual(Date.newInstance(2027, 3, 31), CertHubSettings.fyEnd(Date.newInstance(2026, 12, 3)));
    }
}
