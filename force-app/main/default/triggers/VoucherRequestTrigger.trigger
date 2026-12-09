trigger VoucherRequestTrigger on Voucher_Request__c(before insert, before update, after insert, after update) {
    if (Trigger.isBefore && Trigger.isInsert) {
        VoucherRequestTriggerHandler.beforeInsert(Trigger.new);
    } else if (Trigger.isBefore && Trigger.isUpdate) {
        VoucherRequestTriggerHandler.beforeUpdate(Trigger.new, Trigger.oldMap);
    } else if (Trigger.isAfter && Trigger.isInsert) {
        VoucherRequestTriggerHandler.afterInsert(Trigger.new);
    } else if (Trigger.isAfter && Trigger.isUpdate) {
        VoucherRequestTriggerHandler.afterUpdate(Trigger.new, Trigger.oldMap);
    }
}
