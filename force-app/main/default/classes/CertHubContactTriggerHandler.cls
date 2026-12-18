/**
 * Employee Contact automation (record type Employee only):
 *  before save - lower-case company email and copy to Email (EMP-01, ALR-03), default the parent Account
 *                (D-01), default the Coordinator from settings, owner = Coordinator (SEC-02); on reactivation
 *                (Portal Active false -> true) clear Deactivation Reason, failed logins and the lockout
 *  after update - deactivation closes open site sessions (EMP-04)
 */
public without sharing class CertHubContactTriggerHandler {
    public static void beforeSave(List<Contact> rows, Map<Id, Contact> oldMap) {
        Id rtId = CertHubRegistrationService.employeeRecordTypeId();
        List<Contact> employees = new List<Contact>();
        for (Contact c : rows) {
            if (rtId != null && c.RecordTypeId == rtId) {
                employees.add(c);
            }
        }
        if (employees.isEmpty()) {
            return;
        }
        Id defaultCoordinator = null;
        Boolean coordinatorLoaded = false;
        Id accountId = null;
        for (Contact c : employees) {
            Contact old = oldMap == null ? null : oldMap.get(c.Id);
            if (c.Company_Email__c != null) {
                c.Company_Email__c = c.Company_Email__c.trim().toLowerCase();
                c.Email = c.Company_Email__c;
            }
            if (c.Coordinator__c == null) {
                if (!coordinatorLoaded) {
                    defaultCoordinator = CertHubSettings.coordinatorUserId();
                    coordinatorLoaded = true;
                }
                c.Coordinator__c = defaultCoordinator;
            }
            if (c.AccountId == null) {
                if (accountId == null) {
                    accountId = employeeAccountId();
                }
                c.AccountId = accountId;
            }
            // reactivated by any route (Activate Employee, editing the checkbox, Register Employee, data load):
            // the old deactivation reason and any sign-in lockout no longer apply
            if (old != null && old.Is_Active__c != true && c.Is_Active__c == true) {
                c.Deactivation_Reason__c = null;
                c.Failed_Login_Count__c = 0;
                c.Login_Locked_Until__c = null;
            }
            Boolean coordinatorChanged = old == null || old.Coordinator__c != c.Coordinator__c;
            if (c.Coordinator__c != null && coordinatorChanged && c.OwnerId != c.Coordinator__c) {
                c.OwnerId = c.Coordinator__c;
            }
        }
    }

    public static void afterUpdate(List<Contact> rows, Map<Id, Contact> oldMap) {
        Set<Id> deactivated = new Set<Id>();
        for (Contact c : rows) {
            Contact old = oldMap.get(c.Id);
            if (old.Is_Active__c == true && c.Is_Active__c != true) {
                deactivated.add(c.Id);
            }
        }
        if (!deactivated.isEmpty()) {
            CertHubSessionUtil.closeAllForContacts(deactivated, 'Deactivated');
        }
    }

    /** The single parent Account for all employees; created on first use. */
    public static Id employeeAccountId() {
        String name = CertHubSettings.employeeAccountName();
        List<Account> accs = [SELECT Id FROM Account WHERE Name = :name ORDER BY CreatedDate LIMIT 1];
        if (!accs.isEmpty()) {
            return accs[0].Id;
        }
        Account a = new Account(Name = name);
        Id coordinator = CertHubSettings.coordinatorUserId();
        if (coordinator != null) {
            a.OwnerId = coordinator;
        }
        insert a;
        return a.Id;
    }
}
