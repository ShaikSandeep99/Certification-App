@IsTest
private class CertHubSiteControllerTest {
    private static Map<String, Object> parse(String json) {
        return (Map<String, Object>) System.JSON.deserializeUntyped(json);
    }

    private static Boolean isOk(String json) {
        return (Boolean) parse(json).get('ok');
    }

    private static Map<String, Object> data(String json) {
        return (Map<String, Object>) parse(json).get('data');
    }

    @IsTest
    static void signInThroughTheFacade() {
        CertHubTestFactory.useSettings();
        Contact emp = CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-2), null);
        CertHubAuthService.setPassword(emp.Id, 'Welcome2026x', false);
        CertHubSiteController page = new CertHubSiteController();
        Assert.areEqual(10, page.getPasswordMinLength());
        Test.startTest();
        String bad = CertHubSiteController.signIn(emp.Company_Email__c, 'wrong-password1');
        String good = CertHubSiteController.signIn(emp.Company_Email__c, 'Welcome2026x');
        Assert.isTrue(isOk(CertHubSiteController.requestReset(emp.Company_Email__c)));
        String badReset = CertHubSiteController.resetPassword(emp.Company_Email__c, '000000', 'Another2026x');
        Test.stopTest();
        Assert.isFalse(isOk(bad));
        Assert.areEqual('AUTH', parse(bad).get('code'));
        Assert.isFalse(isOk(badReset));
        Assert.isTrue(isOk(good));
        Assert.isFalse((Boolean) data(good).get('mustChangePassword'));
        String token = (String) data(good).get('token');
        Assert.areEqual(64, token.length());
        String weak = CertHubSiteController.changePassword(token, 'Welcome2026x', 'short');
        Assert.areEqual('VALIDATION', parse(weak).get('code'));
        Assert.isTrue(isOk(CertHubSiteController.changePassword(token, 'Welcome2026x', 'Brandnew2026x')));
        Assert.isTrue(isOk(CertHubSiteController.logout(token)));
        Assert.areEqual('SESSION', parse(CertHubSiteController.getHome(token)).get('code'));
    }

    @IsTest
    static void requestJourneyAndOwnershipChecks() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Certification__c pd2 = CertHubTestFactory.cert('Platform Developer II', 20000, builder.Id);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Contact other = CertHubTestFactory.eligibleFullTime('Karan', null, admin);
        String token = CertHubTestFactory.session(emp.Id);
        String otherToken = CertHubTestFactory.session(other.Id);
        Test.startTest();
        // home
        Map<String, Object> home = data(CertHubSiteController.getHome(token));
        Assert.areEqual('Asha', home.get('firstName'));
        Assert.isTrue((Boolean) home.get('canRequest'));
        // catalog marks completed and missing prerequisite
        List<Object> catalog = (List<Object>) parse(CertHubSiteController.getCatalog(token)).get('data');
        Map<String, String> stateByName = new Map<String, String>();
        for (Object o : catalog) {
            Map<String, Object> item = (Map<String, Object>) o;
            stateByName.put((String) item.get('name'), (String) item.get('state'));
        }
        Assert.areEqual('completed', stateByName.get('Platform Administrator'));
        Assert.areEqual('needsPrereq', stateByName.get('Platform Developer II'));
        Assert.areEqual('available', stateByName.get('Platform App Builder'));
        // preview: the voucher type comes from the voucher in stock (company pays 50%)
        CertHubTestFactory.voucher(builder.Id, '50%', Date.today().addDays(90));
        Map<String, Object> preview = data(CertHubSiteController.getRequestPreview(token, builder.Id));
        Assert.isTrue((Boolean) preview.get('eligible'));
        Assert.areEqual('50%', preview.get('voucherType'));
        // submit without declaration fails with rules, then succeeds
        String payload = JSON.serialize(new Map<String, Object>{
            'certificationId' => builder.Id, 'preferredExamDate' => String.valueOf(Date.today().addDays(20)),
            'justification' => 'Client project', 'declarationAccepted' => false
        });
        String rules = CertHubSiteController.submitRequest(token, payload);
        Assert.areEqual('RULES', parse(rules).get('code'));
        payload = JSON.serialize(new Map<String, Object>{
            'certificationId' => builder.Id, 'preferredExamDate' => String.valueOf(Date.today().addDays(20)),
            'justification' => 'Client project', 'declarationAccepted' => true
        });
        String submitted = CertHubSiteController.submitRequest(token, payload);
        Assert.isTrue(isOk(submitted), submitted);
        Voucher_Request__c r = [SELECT Id FROM Voucher_Request__c WHERE Employee__c = :emp.Id];
        // another employee cannot cancel it (changed-Id attack)
        Assert.areEqual('NOT_FOUND', parse(CertHubSiteController.cancelRequest(otherToken, r.Id, 'x')).get('code'));
        Assert.areEqual('NOT_FOUND', parse(CertHubSiteController.cancelRequest(token, 'not-an-id', 'x')).get('code'));
        // the owner can
        Assert.isTrue(isOk(CertHubSiteController.cancelRequest(token, r.Id, 'Changed plans')));
        // scheduling is only possible once a voucher is assigned
        Assert.areEqual('NOT_ALLOWED', parse(CertHubSiteController.scheduleExam(token, r.Id, String.valueOf(Date.today()))).get('code'));
        Test.stopTest();
        Assert.areEqual('Cancelled', [SELECT Status__c FROM Voucher_Request__c WHERE Id = :r.Id].Status__c);
    }

    @IsTest
    static void scheduleResultProofAndMaintenance() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        Certification__c builder = CertHubTestFactory.cert('Platform App Builder', 20000, null);
        Contact emp = CertHubTestFactory.eligibleFullTime('Asha', null, admin);
        Voucher_Request__c r = CertHubTestFactory.assigned(emp, builder, Date.today().addDays(40));
        String token = CertHubTestFactory.session(emp.Id);
        Test.startTest();
        Assert.isTrue(isOk(CertHubSiteController.scheduleExam(token, r.Id, String.valueOf(Date.today()))));
        Map<String, Object> certs = data(CertHubSiteController.getMyCertifications(token));
        Id plannedId = null;
        for (Object o : (List<Object>) certs.get('certifications')) {
            Map<String, Object> c = (Map<String, Object>) o;
            if (c.get('status') == 'Planned') {
                plannedId = Id.valueOf((String) c.get('id'));
            }
        }
        Assert.isNotNull(plannedId, 'planned record created when the exam was scheduled');
        // record a passed result
        String resultJson = JSON.serialize(new Map<String, Object>{
            'status' => 'Passed', 'examDate' => String.valueOf(Date.today()), 'issueDate' => String.valueOf(Date.today()),
            'score' => 78, 'credentialId' => 'ABC-123', 'credentialUrl' => 'https://trailhead.example.com/cred'
        });
        String saved = CertHubSiteController.recordResult(token, plannedId, resultJson);
        Assert.isTrue(isOk(saved), saved);
        // upload a small PDF
        String pdf = EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 test certificate'));
        Assert.isTrue(isOk(CertHubSiteController.uploadProof(token, plannedId, 'PD1_certificate.pdf', pdf)));
        // a file whose bytes do not match its extension is refused
        String fake = EncodingUtil.base64Encode(Blob.valueOf('not really a png file'));
        Assert.areEqual('VALIDATION', parse(CertHubSiteController.uploadProof(token, plannedId, 'x.png', fake)).get('code'));
        Assert.areEqual('VALIDATION', parse(CertHubSiteController.uploadProof(token, plannedId, 'x.exe', pdf)).get('code'));
        // maintenance extends expiry
        Assert.isTrue(isOk(CertHubSiteController.recordMaintenance(token, plannedId, String.valueOf(Date.today()))));
        // add an older certification
        Certification__c ai = CertHubTestFactory.cert('AI Associate', 10000, null);
        String addJson = JSON.serialize(new Map<String, Object>{
            'certificationId' => ai.Id, 'issueDate' => String.valueOf(Date.today().addMonths(-3)), 'credentialId' => 'AI-1'
        });
        Assert.isTrue(isOk(CertHubSiteController.addCertification(token, addJson)));
        Test.stopTest();
        Employee_Certification__c ec = [SELECT Status__c, Expiry_Date__c, Proof_File_Name__c FROM Employee_Certification__c WHERE Id = :plannedId];
        Assert.areEqual('Passed', ec.Status__c);
        Assert.areEqual(Date.today().addMonths(12), ec.Expiry_Date__c);
        Assert.areEqual('PD1_certificate.pdf', ec.Proof_File_Name__c);
        Assert.areEqual(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :plannedId]);
        Voucher_Request__c req = [SELECT Status__c, Exam_Outcome__c, Voucher__r.Status__c FROM Voucher_Request__c WHERE Id = :r.Id];
        Assert.areEqual('Completed', req.Status__c);
        Assert.areEqual('Passed', req.Exam_Outcome__c);
        Assert.areEqual('Used', req.Voucher__r.Status__c);
    }

    @IsTest
    static void invalidTokenIsRejectedEverywhere() {
        CertHubTestFactory.useSettings();
        String t = 'x';
        Assert.areEqual('SESSION', parse(CertHubSiteController.getHome(t)).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.getCatalog(t)).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.getRequestPreview(t, null)).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.submitRequest(t, '{}')).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.getMyCertifications(t)).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.recordResult(t, null, '{}')).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.addCertification(t, '{}')).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.recordMaintenance(t, null, null)).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.uploadProof(t, null, null, null)).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.scheduleExam(t, null, null)).get('code'));
        Assert.areEqual('SESSION', parse(CertHubSiteController.cancelRequest(t, null, null)).get('code'));
    }
}
