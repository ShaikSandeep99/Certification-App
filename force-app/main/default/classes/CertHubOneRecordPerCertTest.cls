/** CERT-06: one Employee Certification record per employee and certification, on every channel. */
@IsTest
private class CertHubOneRecordPerCertTest {
    private static final String OPEN_IT = 'Open that record and update it instead.';

    private static Employee_Certification__c withStatus(Id contactId, Id certId, String status) {
        Employee_Certification__c ec = new Employee_Certification__c(
            Employee__c = contactId, Certification__c = certId, Status__c = status, Source__c = 'Coordinator',
            Exam_Date__c = Date.today().addMonths(-1)
        );
        insert ec;
        return ec;
    }

    private static String recordName(Id ecId) {
        return [SELECT Name FROM Employee_Certification__c WHERE Id = :ecId].Name;
    }

    private static Integer countFor(Id contactId, Id certId) {
        return [SELECT COUNT() FROM Employee_Certification__c WHERE Employee__c = :contactId AND Certification__c = :certId];
    }

    private static CertHubEligibilityService.Rule rule(CertHubEligibilityService.Result res, String id) {
        for (CertHubEligibilityService.Rule r : res.rules) {
            if (r.id == id) {
                return r;
            }
        }
        return null;
    }

    private static Map<String, Object> parse(String json) {
        return (Map<String, Object>) System.JSON.deserializeUntyped(json);
    }

    // ------------------------------------------------------------------ database guarantee (trigger + unique key)
    @IsTest
    static void salesforceInsertOfADuplicateIsBlockedWithAClearMessage() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Contact emp = CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-2), null);
        Employee_Certification__c first = CertHubTestFactory.passed(emp.Id, admin.Id, Date.today().addMonths(-2));
        try {
            withStatus(emp.Id, admin.Id, 'Failed');
            Assert.fail('a second record for the same certification must be refused');
        } catch (DmlException e) {
            Assert.areEqual('Asha Tester already has Platform Administrator (' + recordName(first.Id) + '). ' + OPEN_IT,
                e.getDmlMessage(0));
        }
        Assert.areEqual(1, countFor(emp.Id, admin.Id));
    }

    @IsTest
    static void duplicatesInTheSameBatchAreBlocked() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Contact emp = CertHubTestFactory.employee('Ravi', 'Full-time', Date.today().addYears(-2), null);
        List<Employee_Certification__c> rows = new List<Employee_Certification__c>{
            new Employee_Certification__c(Employee__c = emp.Id, Certification__c = admin.Id, Status__c = 'Planned', Source__c = 'Coordinator'),
            new Employee_Certification__c(Employee__c = emp.Id, Certification__c = admin.Id, Status__c = 'Planned', Source__c = 'Coordinator')
        };
        List<Database.SaveResult> results = Database.insert(rows, false);
        Assert.isTrue(results[0].isSuccess(), 'the first row of the pair is saved');
        Assert.isFalse(results[1].isSuccess(), 'the second row of the pair is refused');
        Assert.isTrue(results[1].getErrors()[0].getMessage().contains('Ravi Tester already has Platform Administrator'));
        Assert.isTrue(results[1].getErrors()[0].getMessage().endsWith(OPEN_IT));
        Assert.areEqual(1, countFor(emp.Id, admin.Id));
    }

    @IsTest
    static void updateThatMovesARecordOntoAnotherCertificationIsBlocked() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.employee('Meera', 'Full-time', Date.today().addYears(-2), null);
        Employee_Certification__c a = CertHubTestFactory.passed(emp.Id, admin.Id, Date.today().addMonths(-2));
        Employee_Certification__c b = withStatus(emp.Id, builder.Id, 'Failed');
        // an update that keeps employee and certification is not affected
        update new Employee_Certification__c(Id = a.Id, Score__c = 81);
        try {
            update new Employee_Certification__c(Id = b.Id, Certification__c = admin.Id);
            Assert.fail('moving a record onto a certification the employee already has must be refused');
        } catch (DmlException e) {
            Assert.areEqual('Meera Tester already has Platform Administrator (' + recordName(a.Id) + '). ' + OPEN_IT,
                e.getDmlMessage(0));
        }
        Assert.areEqual(builder.Id, [SELECT Certification__c FROM Employee_Certification__c WHERE Id = :b.Id].Certification__c);
    }

    @IsTest
    static void dataLoadWithADuplicateFailsOnlyThatRow() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c ai = CertHubTestFactory.cert('AI Associate', 10000, null);
        Contact emp = CertHubTestFactory.employee('Kiran', 'Full-time', Date.today().addYears(-2), null);
        CertHubTestFactory.passed(emp.Id, admin.Id, Date.today().addMonths(-2));
        List<Employee_Certification__c> load = new List<Employee_Certification__c>{
            new Employee_Certification__c(Employee__c = emp.Id, Certification__c = builder.Id, Status__c = 'Passed',
                Source__c = 'Migrated', Issue_Date__c = Date.today().addMonths(-5)),
            new Employee_Certification__c(Employee__c = emp.Id, Certification__c = admin.Id, Status__c = 'Passed',
                Source__c = 'Migrated', Issue_Date__c = Date.today().addMonths(-30)),
            new Employee_Certification__c(Employee__c = emp.Id, Certification__c = ai.Id, Status__c = 'Passed',
                Source__c = 'Migrated', Issue_Date__c = Date.today().addMonths(-4))
        };
        List<Database.SaveResult> results = Database.insert(load, false);
        Assert.isTrue(results[0].isSuccess());
        Assert.isFalse(results[1].isSuccess(), 'the duplicate row fails');
        Assert.isTrue(results[1].getErrors()[0].getMessage().contains('already has Platform Administrator'));
        Assert.isTrue(results[2].isSuccess(), 'other rows of the load are saved');
        Assert.areEqual(1, countFor(emp.Id, admin.Id));
        Assert.areEqual(3, [SELECT COUNT() FROM Employee_Certification__c WHERE Employee__c = :emp.Id]);
    }

    // ------------------------------------------------------------------ employee site
    @IsTest
    static void siteAddIsBlockedAndThePickerListsOnlyNewCertifications() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c ai = CertHubTestFactory.cert('AI Associate', 10000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Priya', null, admin);
        withStatus(emp.Id, builder.Id, 'Failed');
        String token = CertHubTestFactory.session(emp.Id);
        Test.startTest();
        Map<String, Object> mine = (Map<String, Object>) parse(CertHubSiteController.getMyCertifications(token)).get('data');
        Set<String> offered = new Set<String>();
        for (Object o : (List<Object>) mine.get('catalog')) {
            offered.add((String) ((Map<String, Object>) o).get('id'));
        }
        Assert.isFalse(offered.contains(String.valueOf(admin.Id)), 'a held certification is not offered');
        Assert.isFalse(offered.contains(String.valueOf(builder.Id)), 'a certification with any record (Failed) is not offered');
        Assert.isTrue(offered.contains(String.valueOf(ai.Id)), 'a certification without a record is offered');

        String addJson = JSON.serialize(new Map<String, Object>{
            'certificationId' => admin.Id, 'issueDate' => String.valueOf(Date.today().addMonths(-3)), 'credentialId' => 'X-1'
        });
        Map<String, Object> refused = parse(CertHubSiteController.addCertification(token, addJson));
        Test.stopTest();
        Assert.isFalse((Boolean) refused.get('ok'));
        Assert.areEqual('DUPLICATE', refused.get('code'));
        Assert.areEqual('You already have Platform Administrator in My certifications. Use Update details or Record maintenance on that record.',
            refused.get('message'));
        Assert.areEqual(1, countFor(emp.Id, admin.Id));
    }

    // ------------------------------------------------------------------ requests (CERT-06) and exam scheduling
    @IsTest
    static void requestIsBlockedWhenTheEmployeeAlreadyHoldsTheCertification() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Sneha', null, admin);
        CertHubEligibilityService.Result res = CertHubEligibilityService.evaluate(
            CertHubEligibilityService.loadEmployee(emp.Id, false),
            CertHubEligibilityService.loadCertifications(new Set<Id>{ admin.Id }).get(admin.Id), Date.today(), null);
        CertHubEligibilityService.Rule held = rule(res, 'CERT-06');
        Assert.isNotNull(held);
        Assert.isFalse(held.passed);
        Assert.areEqual('Not already certified', held.label);
        Assert.areEqual('You already hold Platform Administrator. Use Record maintenance on My certifications to keep it valid.', held.message);
        Assert.isFalse(res.eligible);

        // the site submit returns it with the other failed rules and saves nothing
        CertHubRequestService.SubmitResult submitted = CertHubRequestService.submit(emp.Id, admin.Id, Date.today().addDays(20), 'Renewal', true);
        Assert.isFalse(submitted.ok);
        Boolean listed = false;
        for (CertHubEligibilityService.Rule r : submitted.failedRules) {
            listed = listed || r.id == 'CERT-06';
        }
        Assert.isTrue(listed, 'CERT-06 is shown with the other failed rules');
        // any other channel is stopped by the trigger guard
        try {
            CertHubTestFactory.submitted(emp, admin);
            Assert.fail('the trigger guard must refuse the request');
        } catch (DmlException e) {
            Assert.isTrue(e.getDmlMessage(0).contains('You already hold Platform Administrator'), e.getDmlMessage(0));
        }
        Assert.areEqual(0, [SELECT COUNT() FROM Voucher_Request__c WHERE Employee__c = :emp.Id]);
    }

    @IsTest
    static void approvalIsBlockedWhenTheEmployeePassedInTheMeantime() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Divya', null, admin);
        Voucher_Request__c r = CertHubTestFactory.submitted(emp, builder);
        CertHubTestFactory.passed(emp.Id, builder.Id, Date.today().addDays(-1)); // passed on their own meanwhile
        try {
            update new Voucher_Request__c(Id = r.Id, Status__c = 'Approved');
            Assert.fail('the approval re-check (D-10) must refuse it');
        } catch (DmlException e) {
            Assert.areEqual('Cannot approve: the employee already holds Platform App Builder (CERT-06).', e.getDmlMessage(0));
        }
        Assert.areEqual('Submitted', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c);
    }

    @IsTest
    static void failedOrExpiredRecordAllowsARequestAndTheScheduledExamReusesIt() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c ai = CertHubTestFactory.cert('AI Associate', 10000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Anil', null, admin);
        // a Failed record does not block a request
        withStatus(emp.Id, ai.Id, 'Failed');
        CertHubEligibilityService.Result aiRes = CertHubEligibilityService.evaluate(
            CertHubEligibilityService.loadEmployee(emp.Id, false),
            CertHubEligibilityService.loadCertifications(new Set<Id>{ ai.Id }).get(ai.Id), Date.today(), null);
        Assert.isTrue(rule(aiRes, 'CERT-06').passed, 'Failed does not block');

        // an Expired record with an old result and alerts
        Employee_Certification__c old = new Employee_Certification__c(
            Employee__c = emp.Id, Certification__c = builder.Id, Status__c = 'Expired', Source__c = 'Coordinator',
            Exam_Date__c = Date.today().addMonths(-26), Issue_Date__c = Date.today().addMonths(-26), Score__c = 72,
            Credential_ID__c = 'OLD-1', Credential_URL__c = 'https://example.com/old', Verified__c = true,
            Maintenance_Completed_On__c = Date.today().addMonths(-14),
            Alert_90_Sent_On__c = Date.today().addMonths(-5), Alert_60_Sent_On__c = Date.today().addMonths(-4),
            Alert_30_Sent_On__c = Date.today().addMonths(-3), Details_Needed__c = false
        );
        insert old;
        CertHubEligibilityService.Result builderRes = CertHubEligibilityService.evaluate(
            CertHubEligibilityService.loadEmployee(emp.Id, false),
            CertHubEligibilityService.loadCertifications(new Set<Id>{ builder.Id }).get(builder.Id), Date.today(), null);
        Assert.isTrue(rule(builderRes, 'CERT-06').passed, 'Expired does not block');

        Voucher_Request__c r = CertHubTestFactory.assigned(emp, builder, Date.today().addDays(40));
        Test.startTest();
        CertHubRequestService.scheduleExam(emp.Id, r.Id, Date.today().addDays(5));
        Test.stopTest();

        Assert.areEqual(1, countFor(emp.Id, builder.Id), 'the scheduled exam reuses the record');
        Employee_Certification__c ec = [
            SELECT Id, Status__c, Voucher_Request__c, Exam_Date__c, Source__c, Issue_Date__c, Score__c, Credential_ID__c,
                Credential_URL__c, Verified__c, Verified_By__c, Verified_On__c, Maintenance_Completed_On__c,
                Alert_90_Sent_On__c, Alert_60_Sent_On__c, Alert_30_Sent_On__c, Details_Needed__c, Expiry_Date__c
            FROM Employee_Certification__c WHERE Employee__c = :emp.Id AND Certification__c = :builder.Id
        ];
        Assert.areEqual(old.Id, ec.Id);
        Assert.areEqual('Planned', ec.Status__c);
        Assert.areEqual(r.Id, ec.Voucher_Request__c);
        Assert.areEqual(Date.today().addDays(5), ec.Exam_Date__c);
        Assert.areEqual('Site', ec.Source__c);
        Assert.isNull(ec.Issue_Date__c);
        Assert.isNull(ec.Score__c);
        Assert.isNull(ec.Credential_ID__c);
        Assert.isNull(ec.Credential_URL__c);
        Assert.isFalse(ec.Verified__c);
        Assert.isNull(ec.Verified_By__c);
        Assert.isNull(ec.Verified_On__c);
        Assert.isNull(ec.Maintenance_Completed_On__c);
        Assert.isNull(ec.Alert_90_Sent_On__c);
        Assert.isNull(ec.Alert_60_Sent_On__c);
        Assert.isNull(ec.Alert_30_Sent_On__c);
        Assert.isFalse(ec.Details_Needed__c);
        Assert.isNull(ec.Expiry_Date__c, 'no issue date, so no expiry');
    }

    @IsTest
    static void scheduledExamWithoutAnyRecordStillInsertsOne() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Ira', null, admin);
        Voucher_Request__c r = CertHubTestFactory.assigned(emp, builder, Date.today().addDays(40));
        Test.startTest();
        CertHubRequestService.scheduleExam(emp.Id, r.Id, Date.today().addDays(3));
        Test.stopTest();
        Employee_Certification__c ec = [SELECT Status__c, Voucher_Request__c FROM Employee_Certification__c
            WHERE Employee__c = :emp.Id AND Certification__c = :builder.Id];
        Assert.areEqual('Planned', ec.Status__c);
        Assert.areEqual(r.Id, ec.Voucher_Request__c);
    }
}
