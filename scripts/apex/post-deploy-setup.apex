// Run once after deploying (Developer Console > Execute Anonymous, or:
//   sf apex run --file scripts/apex/post-deploy-setup.apex --target-org certhub)
// Creates the parent Account, checks the settings record and schedules the daily job.

CertHub_Setting__mdt s = CertHub_Setting__mdt.getInstance('Default');
System.debug('Settings record found: ' + (s != null));

// 1. Parent Account for all employees (SDD D-01)
Id accId = CertHubContactTriggerHandler.employeeAccountId();
System.debug('Employee Account: ' + accId);

// 2. Users named in settings
System.debug('Coordinator user: ' + CertHubSettings.coordinatorUserId() + ' (from ' + s.Coordinator_Username__c + ')');
System.debug('Backup approver: ' + CertHubSettings.backupApproverId() + ' (from ' + s.Backup_Approver_Username__c + ')');
System.debug('Org-wide email address Id: ' + CertHubSettings.orgWideEmailId() + ' (from ' + s.Org_Wide_Email_Address__c + ')');
if (String.isBlank(s.Site_URL__c)) {
    System.debug(LoggingLevel.WARN, 'Site_URL__c is blank: set it in Setup > Custom Metadata Types > CertHub Setting > Default after creating the site.');
}

// 3. Daily job at 05:30 in the running user's time zone (set your user to Asia/Kolkata for IST)
List<CronTrigger> existing = [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'CertHub Daily'];
if (existing.isEmpty()) {
    System.schedule('CertHub Daily', '0 30 5 * * ?', new CertHubDailyJob());
    System.debug('Scheduled CertHub Daily');
} else {
    System.debug('CertHub Daily already scheduled');
}
