@IsTest
private class CertHubUtilTest {
    @IsTest
    static void formattingAndParsing() {
        Assert.areEqual('07 Dec 2026', CertHubUtil.fmt(Date.newInstance(2026, 12, 7)));
        Assert.areEqual('', CertHubUtil.fmt((Date) null));
        Assert.isTrue(CertHubUtil.fmt(Datetime.now()).contains(','));
        Assert.areEqual('INR 1,234,567.50', CertHubUtil.money(1234567.5));
        Assert.areEqual('INR 0.00', CertHubUtil.money(0));
        Assert.areEqual('-INR 12.00', CertHubUtil.money(-12));
        Assert.areEqual(Date.newInstance(2027, 1, 10), CertHubUtil.parseDate('2027-01-10'));
        Assert.isNull(CertHubUtil.parseDate('bad'));
        Assert.isNull(CertHubUtil.toId('bad'));
        Assert.isTrue(CertHubUtil.isValidEmail('a.b@example.com'));
        Assert.isFalse(CertHubUtil.isValidEmail('not-an-email'));
        Assert.areEqual('ab', CertHubUtil.truncate('abc', 2));
        Assert.areEqual('&lt;b&gt;', CertHubUtil.htmlEscape('<b>'));
    }

    @IsTest
    static void cryptoHelpers() {
        Assert.areEqual(64, CertHubCrypto.randomToken().length());
        Assert.areNotEqual(CertHubCrypto.randomToken(), CertHubCrypto.randomToken());
        Assert.isTrue(Pattern.matches('[0-9]{6}', CertHubCrypto.randomDigits(6)));
        Assert.areEqual(CertHubCrypto.sha256Hex('x'), CertHubCrypto.sha256Hex('x'));
        Assert.isTrue(CertHubCrypto.safeEquals('abc', 'abc'));
        Assert.isFalse(CertHubCrypto.safeEquals('abc', 'abd'));
        Assert.isFalse(CertHubCrypto.safeEquals('abc', null));
    }

    @IsTest
    static void loggerScrubsSecrets() {
        String ref = CertHubLogger.log('Test', 'code 123456 for a.b@example.com token ' + CertHubCrypto.randomToken(), 'Error', null);
        Assert.isTrue(ref.startsWith('LOG-'));
        String msg = [SELECT Message__c FROM CertHub_Log__c LIMIT 1].Message__c;
        Assert.isFalse(msg.contains('123456'));
        Assert.isFalse(msg.contains('example.com'));
        Assert.isTrue(msg.contains('[redacted]'));
        Assert.isNotNull(CertHubLogger.log('Test', new CertHubException('boom'), null));
    }

    @IsTest
    static void emailRenderingAndSettings() {
        CertHubTestFactory.useSettings();
        List<String> parts = CertHubEmailService.render('Missing_Template_Name', new Map<String, String>{ 'X' => '<b>' });
        Assert.areEqual('Certification Hub', parts[0]);
        List<String> t6 = CertHubEmailService.render(CertHubEmailService.T6, new Map<String, String>{
            'FirstName' => 'Asha', 'Code' => '123456', 'ValidityMinutes' => '3'
        });
        Assert.isTrue(t6[1].contains('123456'));
        Assert.isFalse(t6[1].contains('{{'));
        Messaging.SingleEmailMessage m = CertHubEmailService.build(CertHubEmailService.T16, UserInfo.getUserId(),
            new List<String>{ 'cc@example.com', '' }, new Map<String, String>{ 'ListHtml' => '<ul><li>x</li></ul>' });
        Assert.isTrue(m.getHtmlBody().contains('<li>x</li>'));
        Assert.isNull(CertHubEmailService.build(CertHubEmailService.T1, null, null, null));
        CertHubEmailService.sendOne(m, 'test');
        Assert.areEqual('Full', CertHubSettings.voucherTypeFor('Intern'));
        // full-time staff: the type comes from the voucher in stock, not from settings
        Assert.isNull(CertHubSettings.voucherTypeFor('Full-time'));
        Assert.areEqual(100, CertHubSettings.companyPct('Full'));
        Assert.areEqual(75, CertHubSettings.companyPct('75%'));
        Assert.areEqual(50, CertHubSettings.companyPct('50%'));
        Assert.areEqual(25, CertHubSettings.companyPct('25%'));
        Assert.isNull(CertHubSettings.companyPct(null));
        Assert.areEqual(UserInfo.getUserId(), CertHubSettings.coordinatorUserId());
        Assert.isNull(CertHubSettings.backupApproverId());
        Assert.isNull(CertHubSettings.orgWideEmailId());
        Assert.areEqual(3, CertHubSettings.otpValidityMinutes());
        Assert.areEqual(2, CertHubSettings.maxUploadMb().intValue());
        Assert.isFalse(CertHubSettings.blockIfResultOverdue());
        Assert.isNull(CertHubSettings.allowedEmailDomain());
        Assert.areEqual('CertHub Employees', CertHubSettings.employeeAccountName());
        Assert.isNotNull(CertHubSettings.get());
        CertHubSettings.cached = null;
        Assert.isNotNull(CertHubSettings.get(), 'deployed Default record (or defaults)');
    }

    @IsTest
    static void siteEmailsUseTheEmployeeAddressAndCanDropTheOrgWideSender() {
        CertHubTestFactory.useSettings(); // no org-wide address configured
        Contact emp = CertHubTestFactory.employee('Asha', 'Full-time', Date.today().addYears(-1), null);

        // from the site (guest user) the employee is addressed by email, not by record
        CertHubEmailService.forceGuestContext = true;
        Messaging.SingleEmailMessage site = CertHubEmailService.build(CertHubEmailService.T6, emp.Id,
            new List<String>{ 'cc@example.com' }, new Map<String, String>{ 'FirstName' => 'Asha', 'Code' => '123456', 'ValidityMinutes' => '3' });
        CertHubEmailService.forceGuestContext = false;
        Assert.isNull(site.getTargetObjectId(), 'site emails are not sent by record');
        Assert.areEqual(new List<String>{ emp.Company_Email__c }, site.getToAddresses());
        Assert.isTrue(site.getHtmlBody().contains('123456'));
        Assert.areEqual(1, [SELECT COUNT() FROM CertHub_Log__c WHERE Source__c = 'CertHubEmailService.build' AND Severity__c = 'Warning'],
            'a site email without an org-wide sender is logged');

        // the retry copy keeps recipients and content but has no org-wide sender
        Messaging.SingleEmailMessage copy = CertHubEmailService.withoutOrgWide(site);
        Assert.isNull(copy.getOrgWideEmailAddressId());
        Assert.areEqual(site.getToAddresses(), copy.getToAddresses());
        Assert.areEqual(site.getCcAddresses(), copy.getCcAddresses());
        Assert.areEqual(site.getSubject(), copy.getSubject());
        Assert.areEqual(site.getHtmlBody(), copy.getHtmlBody());

        // internal sends keep the record as the recipient
        Messaging.SingleEmailMessage internal = CertHubEmailService.build(CertHubEmailService.T14, emp.Id, null,
            new Map<String, String>{ 'FirstName' => 'Asha' });
        Assert.areEqual(emp.Id, internal.getTargetObjectId());
        Assert.areEqual(emp.Id, CertHubEmailService.withoutOrgWide(internal).getTargetObjectId());
    }
}
