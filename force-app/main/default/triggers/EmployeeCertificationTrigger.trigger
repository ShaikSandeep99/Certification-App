trigger EmployeeCertificationTrigger on Employee_Certification__c(before insert, before update, after insert, after update) {
    if (Trigger.isBefore) {
        EmployeeCertificationTriggerHandler.beforeSave(Trigger.new, Trigger.isUpdate ? Trigger.oldMap : null);
    } else {
        EmployeeCertificationTriggerHandler.afterSave(Trigger.new, Trigger.isUpdate ? Trigger.oldMap : null);
    }
}
