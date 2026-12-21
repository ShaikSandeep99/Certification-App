trigger ExamVoucherTrigger on Exam_Voucher__c(before insert, before update) {
    ExamVoucherTriggerHandler.beforeSave(Trigger.new);
}
