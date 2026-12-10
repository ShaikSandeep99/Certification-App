// Certification Hub: send a temporary password to every active employee who has no password yet
// (for example employees loaded from the CSV before password sign-in, or registered under the old OTP version).
// Each employee gets email T14 with a temporary password (default valid 72 hours) and must set their own at first sign-in.
// Safe to run again: employees who already have a password are skipped.
// Run with: sf apex run --file scripts/apex/issue-temp-passwords.apex --target-org <alias>
// Mind the Developer Edition daily limit for external emails (about 15 a day): if you have many employees,
// set MAX_PER_RUN to a small number and run it once a day.
Integer MAX_PER_RUN = 10;

Set<String> withPassword = new Set<String>();
for (Employee_Credential__c cr : [SELECT Contact_Key__c FROM Employee_Credential__c]) {
    withPassword.add(cr.Contact_Key__c);
}
Integer sent = 0;
Integer skipped = 0;
List<String> failures = new List<String>();
for (Contact c : [
    SELECT Id, Name, Company_Email__c FROM Contact
    WHERE RecordType.DeveloperName = 'Employee' AND Is_Active__c = TRUE AND Company_Email__c != NULL
    ORDER BY Name
]) {
    if (withPassword.contains(String.valueOf(c.Id))) {
        skipped++;
        continue;
    }
    if (sent >= MAX_PER_RUN) {
        System.debug('CHK-PW limit of ' + MAX_PER_RUN + ' reached; run the script again to continue.');
        break;
    }
    try {
        CertHubAuthService.issueTemporaryPassword(c.Id);
        sent++;
        System.debug('CHK-PW sent to ' + c.Name + ' <' + c.Company_Email__c + '>');
    } catch (Exception e) {
        failures.add(c.Name + ': ' + e.getMessage());
    }
}
System.debug('CHK-PW summary: sent=' + sent + ', already had a password=' + skipped + ', failures=' + failures.size());
for (String f : failures) {
    System.debug('CHK-PW failure ' + f);
}
