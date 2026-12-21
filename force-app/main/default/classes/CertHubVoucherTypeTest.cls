/**
 * Voucher type = share of the exam cost the company pays, taken from the voucher in stock (preview and submit)
 * and from the assigned voucher (assignment). Interns stay Full with a salary deduction. Creates no Users.
 */
@IsTest
private class CertHubVoucherTypeTest {
    private static Certification__c admin;
    private static Certification__c cert;
    private static Contact emp;

    /** Eligible full-time employee and a certification that costs INR 22,000. */
    private static void setup() {
        CertHubTestFactory.useSettings();
        admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        cert = CertHubTestFactory.cert('JavaScript Developer I', 22000, null);
        emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
    }

    private static Map<String, Object> preview(Id contactId, Id certId) {
        String token = CertHubTestFactory.session(contactId);
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(CertHubSiteController.getRequestPreview(token, certId));
        Assert.isTrue((Boolean) res.get('ok'), String.valueOf(res));
        return (Map<String, Object>) res.get('data');
    }

    private static Voucher_Request__c load(Id requestId) {
        return [
            SELECT Id, Status__c, Voucher_Type__c, Company_Share__c, Employee_Share__c, Employee_Share_Status__c,
                Salary_Deduction_Applicable__c, Deduction_Amount__c, Employment_Type__c
            FROM Voucher_Request__c WHERE Id = :requestId
        ];
    }

    private static String lastT2() {
        String body = null;
        for (Messaging.SingleEmailMessage m : CertHubEmailService.sentInTest) {
            if (m.getHtmlBody() != null && m.getHtmlBody().contains('CODE-')) {
                body = m.getHtmlBody();
            }
        }
        Assert.isNotNull(body, 'T2 should be sent');
        return body;
    }

    // ------------------------------------------------------------------ preview (Cost card)
    @IsTest
    static void previewShowsTheSoonestVouchersTypeAndShares() {
        setup();
        CertHubTestFactory.voucher(cert.Id, '25%', Date.today().addDays(60));
        CertHubTestFactory.voucher(cert.Id, '75%', Date.today().addDays(30)); // soonest: this one would be used
        CertHubTestFactory.voucher(cert.Id, 'Full', Date.today()); // expires today: not counted
        Test.startTest();
        Map<String, Object> p = preview(emp.Id, cert.Id);
        Test.stopTest();
        Assert.areEqual('INR 22,000.00', p.get('estimatedCost'));
        Assert.areEqual('75%', p.get('voucherType'), 'type of the soonest-expiring voucher, as stored');
        Assert.isTrue((Boolean) p.get('voucherInStock'));
        Assert.areEqual(75, p.get('companyPct'));
        Assert.areEqual('INR 16,500.00', p.get('companyShare'));
        Assert.areEqual(25, p.get('sharePct'));
        Assert.areEqual('INR 5,500.00', p.get('employeeShare'));
        Assert.isTrue((Boolean) p.get('declarationRequired'));
        Assert.isTrue(((String) p.get('declarationText')).contains('INR 5,500.00'), 'declaration states the amount');
    }

    @IsTest
    static void previewFullVoucherHasNoEmployeeShare() {
        setup();
        CertHubTestFactory.voucher(cert.Id, 'Full', Date.today().addDays(30));
        Test.startTest();
        Map<String, Object> p = preview(emp.Id, cert.Id);
        Test.stopTest();
        Assert.areEqual('Full', p.get('voucherType'));
        Assert.areEqual(100, p.get('companyPct'));
        Assert.areEqual('INR 22,000.00', p.get('companyShare'));
        Assert.areEqual(0, p.get('sharePct'), 'the site hides "You pay" for Full');
        Assert.isTrue((Boolean) p.get('declarationRequired'), 'declaration is required for non-interns');
        Assert.areEqual(CertHubEligibilityService.DECLARATION_FULL, p.get('declarationText'));
    }

    @IsTest
    static void previewWithoutStockSaysSetWhenPurchased() {
        setup();
        Test.startTest();
        Map<String, Object> p = preview(emp.Id, cert.Id);
        Test.stopTest();
        Assert.isNull(p.get('voucherType'), 'shown as "Set when a voucher is purchased"');
        Assert.isFalse((Boolean) p.get('voucherInStock'));
        Assert.isNull(p.get('sharePct'));
        Assert.isTrue((Boolean) p.get('declarationRequired'));
        Assert.isTrue(((String) p.get('declarationText')).contains('sets your share'), 'general declaration text');
    }

    // ------------------------------------------------------------------ submit snapshot
    @IsTest
    static void submitStoresTheSnapshotFromStock() {
        setup();
        CertHubTestFactory.voucher(cert.Id, '75%', Date.today().addDays(30));
        Test.startTest();
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(emp.Id, cert.Id, Date.today().addDays(10), 'Client project', true);
        Test.stopTest();
        Assert.isTrue(res.ok, String.valueOf(res.failedRules));
        Voucher_Request__c r = load(res.requestId);
        Assert.areEqual('75%', r.Voucher_Type__c);
        Assert.areEqual(16500, r.Company_Share__c.intValue());
        Assert.areEqual(5500, r.Employee_Share__c.intValue());
        Assert.areEqual('Pending', r.Employee_Share_Status__c);
    }

    @IsTest
    static void submitWithoutStockLeavesTypeAndSharesBlank() {
        setup();
        Test.startTest();
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(emp.Id, cert.Id, Date.today().addDays(10), 'Client project', true);
        Test.stopTest();
        Assert.isTrue(res.ok, String.valueOf(res.failedRules));
        Voucher_Request__c r = load(res.requestId);
        Assert.isNull(r.Voucher_Type__c);
        Assert.isNull(r.Company_Share__c);
        Assert.isNull(r.Employee_Share__c);
        Assert.areEqual('Not applicable', r.Employee_Share_Status__c);
        // My requests shows the request values
        String token = CertHubTestFactory.session(emp.Id);
        Map<String, Object> home = (Map<String, Object>) ((Map<String, Object>) JSON.deserializeUntyped(CertHubSiteController.getHome(token))).get('data');
        Map<String, Object> row = (Map<String, Object>) ((List<Object>) home.get('requests'))[0];
        Assert.areEqual('Set when a voucher is purchased', row.get('voucherType'));
        Assert.areEqual('Set when a voucher is purchased', row.get('yourShare'));
    }

    @IsTest
    static void submitWithoutDeclarationIsRefused() {
        setup();
        CertHubTestFactory.voucher(cert.Id, 'Full', Date.today().addDays(30));
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(emp.Id, cert.Id, Date.today().addDays(10), 'Client project', false);
        Assert.isFalse(res.ok, 'declaration required for non-interns, even with a Full voucher');
        Assert.areEqual(0, [SELECT COUNT() FROM Voucher_Request__c]);
    }

    // ------------------------------------------------------------------ assignment
    @IsTest
    static void assignedVoucherOfAnotherTypeSetsTheFinalSplit() {
        setup();
        Exam_Voucher__c seventyFive = CertHubTestFactory.voucher(cert.Id, '75%', Date.today().addDays(40));
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(emp.Id, cert.Id, Date.today().addDays(10), 'Client project', true);
        Assert.areEqual('75%', load(res.requestId).Voucher_Type__c, 'snapshot at submit');
        update new Voucher_Request__c(Id = res.requestId, Status__c = 'Approved');
        // the stock changed: a 25% voucher arrived and the 75% one was used elsewhere
        Exam_Voucher__c quarter = CertHubTestFactory.voucher(cert.Id, '25%', Date.today().addDays(60));
        update new Exam_Voucher__c(Id = seventyFive.Id, Status__c = 'Expired');
        Test.startTest();
        CertHubVoucherService.Preparation p = CertHubVoucherService.prepare(res.requestId);
        Assert.areEqual(1, p.availableCount);
        Assert.areEqual(quarter.Id, p.defaultVoucherId);
        Assert.isTrue(p.vouchers[0].Voucher_Label__c.contains('25%'), 'type is in the label');
        CertHubVoucherService.assign(res.requestId, quarter.Id, 'CODE-25PCT');
        Test.stopTest();
        Voucher_Request__c r = load(res.requestId);
        Assert.areEqual('25%', r.Voucher_Type__c, 'type of the assigned voucher');
        Assert.areEqual(5500, r.Company_Share__c.intValue());
        Assert.areEqual(16500, r.Employee_Share__c.intValue());
        Assert.areEqual('Pending', r.Employee_Share_Status__c);
        Assert.isTrue(lastT2().contains('The company pays 25% (INR 5,500.00). Your share: INR 16,500.00'), 'T2 states the final split');
    }

    @IsTest
    static void fullVoucherAssignmentEmailSaysCompanyPaysAll() {
        setup();
        Voucher_Request__c r0 = CertHubTestFactory.approved(emp, cert); // nothing in stock at submit
        Exam_Voucher__c full = CertHubTestFactory.voucher(cert.Id, 'Full', Date.today().addDays(60));
        Test.startTest();
        CertHubVoucherService.assign(r0.Id, full.Id, 'CODE-FULL1');
        Test.stopTest();
        Voucher_Request__c r = load(r0.Id);
        Assert.areEqual('Full', r.Voucher_Type__c);
        Assert.areEqual(0, r.Employee_Share__c.intValue());
        Assert.areEqual('Not applicable', r.Employee_Share_Status__c);
        Assert.isTrue(lastT2().contains('The company pays the full cost.'));
    }

    @IsTest
    static void internStaysFullWithSalaryDeduction() {
        setup();
        Contact intern = CertHubTestFactory.employee('Rohit', 'Intern', Date.today().addMonths(-2), null);
        Exam_Voucher__c half = CertHubTestFactory.voucher(cert.Id, '50%', Date.today().addDays(30));
        Map<String, Object> p = preview(intern.Id, cert.Id);
        Assert.areEqual('Full', p.get('voucherType'), 'interns always get Full');
        Assert.isTrue((Boolean) p.get('salaryDeduction'));
        Assert.areEqual('INR 22,000.00', p.get('deductionAmount'));
        CertHubRequestService.SubmitResult res = CertHubRequestService.submit(intern.Id, cert.Id, Date.today().addDays(10), 'Learning', true);
        Assert.isTrue(res.ok, String.valueOf(res.failedRules));
        Voucher_Request__c r = load(res.requestId);
        Assert.areEqual('Full', r.Voucher_Type__c);
        Assert.isTrue(r.Salary_Deduction_Applicable__c);
        Assert.areEqual(22000, r.Deduction_Amount__c.intValue());
        update new Voucher_Request__c(Id = r.Id, Status__c = 'Approved');
        Exam_Voucher__c full = CertHubTestFactory.voucher(cert.Id, 'Full', Date.today().addDays(45));
        Test.startTest();
        CertHubVoucherService.Preparation prep = CertHubVoucherService.prepare(r.Id);
        Assert.areEqual(1, prep.availableCount, 'only Full vouchers are offered for interns');
        Assert.areEqual(full.Id, prep.defaultVoucherId);
        try {
            CertHubVoucherService.assign(r.Id, half.Id, 'CODE-HALF1');
            Assert.fail('an intern cannot get a 50% voucher');
        } catch (CertHubException e) {
            Assert.areEqual('VALIDATION', e.code);
        }
        CertHubVoucherService.assign(r.Id, full.Id, 'CODE-INTERN');
        Test.stopTest();
        Voucher_Request__c after = load(r.Id);
        Assert.areEqual('Full', after.Voucher_Type__c);
        Assert.areEqual(0, after.Employee_Share__c.intValue());
        Assert.isTrue(lastT2().contains('Salary deduction: INR 22,000.00'), 'T2 keeps the salary deduction line');
    }

    // ------------------------------------------------------------------ review screen
    @IsTest
    static void reviewScreenShowsSnapshotOrSetWhenPurchased() {
        setup();
        CertHubTestFactory.permissions(true, false);
        Voucher_Request__c noStock = CertHubTestFactory.submitted(emp, cert);
        Test.startTest();
        CertHubFlowActions.Request req = new CertHubFlowActions.Request();
        req.action = 'reviewPrepare';
        req.recordId = noStock.Id;
        CertHubFlowActions.Result res = CertHubFlowActions.run(new List<CertHubFlowActions.Request>{ req })[0];
        Test.stopTest();
        Assert.isTrue(res.details.contains('Voucher type set when a voucher is purchased'), res.details);
        Assert.areEqual('Voucher type set when a voucher is purchased', VoucherRequestTriggerHandler.voucherTypeText(null));
        Assert.areEqual('75%', VoucherRequestTriggerHandler.voucherTypeText('75%'));
    }
}
