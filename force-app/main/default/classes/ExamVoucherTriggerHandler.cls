/**
 * Exam Voucher automation, every channel (Lightning, Data Loader, API, Apex):
 *  before insert / update - an Available voucher whose expiry date is today or earlier is Expired at once,
 *  so a voucher saved with a past or today's expiry date can never be offered for assignment.
 *  Assigned vouchers are left alone here: they stay usable through their expiry date and the daily job
 *  (CertHubDailyJob.voucherExpiry) expires them the day after, closing the request.
 */
public without sharing class ExamVoucherTriggerHandler {
    public static void beforeSave(List<Exam_Voucher__c> rows) {
        Date today = Date.today();
        for (Exam_Voucher__c v : rows) {
            if (v.Status__c == 'Available' && v.Expiry_Date__c != null && v.Expiry_Date__c <= today) {
                v.Status__c = 'Expired';
            }
        }
    }
}
