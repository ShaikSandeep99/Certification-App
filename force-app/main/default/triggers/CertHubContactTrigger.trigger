trigger CertHubContactTrigger on Contact(before insert, before update, after update) {
    if (Trigger.isBefore) {
        CertHubContactTriggerHandler.beforeSave(Trigger.new, Trigger.isUpdate ? Trigger.oldMap : null);
    } else if (Trigger.isAfter && Trigger.isUpdate) {
        CertHubContactTriggerHandler.afterUpdate(Trigger.new, Trigger.oldMap);
    }
}
