/** An employee can change a certification only until it is verified; maintenance stays allowed. Creates no Users. */
@IsTest
private class CertHubEditLockTest {
    private static Contact emp;
    private static Employee_Certification__c ec;

    private static void setup() {
        CertHubTestFactory.useSettings();
        Certification__c admin = CertHubTestFactory.cert('Platform Administrator', 20000, null);
        emp = CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-2), null);
        ec = CertHubTestFactory.passed(emp.Id, admin.Id, Date.today().addMonths(-2));
    }

    private static CertHubCertificationService.Payload details(String credentialId) {
        CertHubCertificationService.Payload p = new CertHubCertificationService.Payload();
        p.issueDate = String.valueOf(Date.today().addMonths(-2));
        p.credentialId = credentialId;
        p.credentialUrl = 'https://trailhead.example.com/' + credentialId;
        return p;
    }

    /** canEditDetails for the record as the site sends it. */
    private static Boolean siteCanEdit(String token, Id recordId) {
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(CertHubSiteController.getMyCertifications(token));
        Map<String, Object> data = (Map<String, Object>) res.get('data');
        for (Object o : (List<Object>) data.get('certifications')) {
            Map<String, Object> c = (Map<String, Object>) o;
            if (c.get('id') == String.valueOf(recordId)) {
                return (Boolean) c.get('canEditDetails');
            }
        }
        Assert.fail('record not on the site');
        return null;
    }

    @IsTest
    static void unverifiedRecordCanBeEdited() {
        setup();
        String token = CertHubTestFactory.session(emp.Id);
        Test.startTest();
        Assert.isTrue(siteCanEdit(token, ec.Id), 'Update details is shown before verification');
        CertHubCertificationService.recordResult(emp.Id, ec.Id, details('NEW-1'));
        Test.stopTest();
        Employee_Certification__c after = [SELECT Credential_ID__c, Verified__c FROM Employee_Certification__c WHERE Id = :ec.Id];
        Assert.areEqual('NEW-1', after.Credential_ID__c, 'details saved');
        Assert.isFalse(after.Verified__c, 'still waiting for verification');
    }

    @IsTest
    static void verifiedRecordIsLockedButMaintenanceWorks() {
        setup();
        update new Employee_Certification__c(Id = ec.Id, Verified__c = true);
        String token = CertHubTestFactory.session(emp.Id);
        Test.startTest();
        Assert.isFalse(siteCanEdit(token, ec.Id), 'Update details is hidden after verification');
        try {
            CertHubCertificationService.recordResult(emp.Id, ec.Id, details('CHANGED-1'));
            Assert.fail('a verified record must not be changed by the employee');
        } catch (CertHubException e) {
            Assert.areEqual('NOT_ALLOWED', e.code, 'error code');
            Assert.areEqual(CertHubCertificationService.VERIFIED_LOCKED, e.getMessage(), 'error message');
        }
        try {
            CertHubFileService.uploadProof(emp.Id, ec.Id, 'certificate.pdf', EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 test')));
            Assert.fail('a new certificate must not be uploaded to a verified record');
        } catch (CertHubException e) {
            Assert.areEqual('NOT_ALLOWED', e.code, 'upload refused');
        }
        // the site facade returns the same refusal (the UI is not relied on)
        Map<String, Object> viaSite = (Map<String, Object>) JSON.deserializeUntyped(
            CertHubSiteController.recordResult(token, ec.Id, JSON.serialize(details('CHANGED-2'))));
        Assert.areEqual('NOT_ALLOWED', viaSite.get('code'), 'site refuses too');
        CertHubCertificationService.SaveResult m = CertHubCertificationService.recordMaintenance(emp.Id, ec.Id, Date.today());
        Test.stopTest();
        Assert.isNotNull(m.newExpiry, 'maintenance recalculates expiry');
        Employee_Certification__c after = [
            SELECT Credential_ID__c, Verified__c, Maintenance_Completed_On__c FROM Employee_Certification__c WHERE Id = :ec.Id
        ];
        Assert.areNotEqual('CHANGED-1', after.Credential_ID__c, 'nothing changed');
        Assert.areNotEqual('CHANGED-2', after.Credential_ID__c, 'nothing changed');
        Assert.areEqual(Date.today(), after.Maintenance_Completed_On__c, 'maintenance recorded on a verified record');
        Assert.isTrue(after.Verified__c, 'maintenance keeps it verified');
    }

    @IsTest
    static void untickingVerifiedReopensEditing() {
        setup();
        update new Employee_Certification__c(Id = ec.Id, Verified__c = true);
        String token = CertHubTestFactory.session(emp.Id);
        Test.startTest();
        Assert.isFalse(siteCanEdit(token, ec.Id), 'locked while verified');
        update new Employee_Certification__c(Id = ec.Id, Verified__c = false); // the Coordinator in Salesforce
        Assert.isTrue(siteCanEdit(token, ec.Id), 'editable again');
        CertHubCertificationService.recordResult(emp.Id, ec.Id, details('FIXED-1'));
        Test.stopTest();
        Assert.areEqual('FIXED-1', [SELECT Credential_ID__c FROM Employee_Certification__c WHERE Id = :ec.Id].Credential_ID__c,
            'details saved after re-opening');
    }
}
