/**
 * Employee certification automation:
 *  before save - expiry date (CERT-02), duplicate key (CERT-06), clear Details Needed (CERT-08),
 *                reset alert flags when expiry changes (ALR-01), verified by/on (CERT-04),
 *                an Expired record brought current by maintenance becomes Passed again
 *  after save  - Passed/Failed result completes the request and marks the voucher Used (CERT-05, G1)
 */
public without sharing class EmployeeCertificationTriggerHandler {
    public static void beforeSave(List<Employee_Certification__c> rows, Map<Id, Employee_Certification__c> oldMap) {
        Set<Id> certIds = new Set<Id>();
        for (Employee_Certification__c ec : rows) {
            if (ec.Certification__c != null) {
                certIds.add(ec.Certification__c);
            }
        }
        Map<Id, Certification__c> certs = new Map<Id, Certification__c>([
            SELECT Id, Name, Validity_Months__c FROM Certification__c WHERE Id IN :certIds
        ]);
        Date today = Date.today();
        for (Employee_Certification__c ec : rows) {
            if (ec.Employee__c != null && ec.Certification__c != null) {
                ec.Duplicate_Key__c = keyOf(ec.Employee__c, ec.Certification__c);
            }
        }
        blockDuplicates(rows, oldMap, certs);
        for (Employee_Certification__c ec : rows) {
            Employee_Certification__c old = oldMap == null ? null : oldMap.get(ec.Id);
            // expiry = latest of issue or maintenance date + validity months; blank when validity is 0
            Date base = ec.Issue_Date__c;
            if (ec.Maintenance_Completed_On__c != null && (base == null || ec.Maintenance_Completed_On__c > base)) {
                base = ec.Maintenance_Completed_On__c;
            }
            Certification__c cert = certs.get(ec.Certification__c);
            Integer months = (cert == null || cert.Validity_Months__c == null) ? 0 : cert.Validity_Months__c.intValue();
            ec.Expiry_Date__c = (base == null || months <= 0) ? null : base.addMonths(months);
            if (old != null && old.Expiry_Date__c != ec.Expiry_Date__c) {
                ec.Alert_90_Sent_On__c = null;
                ec.Alert_60_Sent_On__c = null;
                ec.Alert_30_Sent_On__c = null;
            }
            if (ec.Details_Needed__c == true && ec.Issue_Date__c != null) {
                ec.Details_Needed__c = false;
            }
            if (ec.Status__c == 'Expired' && old != null && old.Expiry_Date__c != ec.Expiry_Date__c &&
                (ec.Expiry_Date__c == null || ec.Expiry_Date__c >= today)) {
                ec.Status__c = 'Passed';
            }
            Boolean wasVerified = old != null && old.Verified__c == true;
            if (ec.Verified__c == true && !wasVerified) {
                ec.Verified_By__c = UserInfo.getUserId();
                ec.Verified_On__c = today;
            } else if (ec.Verified__c != true) {
                ec.Verified_By__c = null;
                ec.Verified_On__c = null;
            }
        }
    }

    /** Employee + certification key; the unique field Duplicate_Key__c holds it (one record per pair). */
    public static String keyOf(Id employeeId, Id certificationId) {
        return String.valueOf(employeeId) + '-' + String.valueOf(certificationId);
    }

    /**
     * CERT-06: one record per employee and certification. Checks new records, and updated records whose employee
     * or certification changed, against saved records and against each other in the same batch, so the user gets
     * a clear message before the unique index on Duplicate_Key__c would reject the row.
     */
    private static void blockDuplicates(List<Employee_Certification__c> rows, Map<Id, Employee_Certification__c> oldMap,
            Map<Id, Certification__c> certs) {
        List<Boolean> check = new List<Boolean>();
        Set<String> keys = new Set<String>();
        Set<Id> employeeIds = new Set<Id>();
        Set<Id> batchIds = new Set<Id>();
        for (Employee_Certification__c ec : rows) {
            if (ec.Id != null) {
                batchIds.add(ec.Id);
            }
            Employee_Certification__c old = oldMap == null ? null : oldMap.get(ec.Id);
            Boolean changed = ec.Duplicate_Key__c != null &&
                (old == null || old.Employee__c != ec.Employee__c || old.Certification__c != ec.Certification__c);
            check.add(changed);
            if (changed) {
                keys.add(ec.Duplicate_Key__c);
                employeeIds.add(ec.Employee__c);
            }
        }
        if (keys.isEmpty()) {
            return;
        }
        // saved records with the same key; records in this batch are judged by their new values below
        Map<String, Employee_Certification__c> saved = new Map<String, Employee_Certification__c>();
        for (Employee_Certification__c ec : [
            SELECT Id, Name, Duplicate_Key__c FROM Employee_Certification__c
            WHERE Duplicate_Key__c IN :keys AND Id NOT IN :batchIds
        ]) {
            saved.put(ec.Duplicate_Key__c, ec);
        }
        // every row of the batch (checked or not) claims its key, so a changed row cannot take an unchanged row's key
        Map<String, Employee_Certification__c> claimed = new Map<String, Employee_Certification__c>();
        for (Integer i = 0; i < rows.size(); i++) {
            Employee_Certification__c ec = rows[i];
            if (ec.Duplicate_Key__c != null && !check[i] && !claimed.containsKey(ec.Duplicate_Key__c)) {
                claimed.put(ec.Duplicate_Key__c, ec);
            }
        }
        Map<Id, Contact> employees = new Map<Id, Contact>([SELECT Id, Name FROM Contact WHERE Id IN :employeeIds]);
        for (Integer i = 0; i < rows.size(); i++) {
            if (!check[i]) {
                continue;
            }
            Employee_Certification__c ec = rows[i];
            Employee_Certification__c other = saved.get(ec.Duplicate_Key__c);
            if (other == null) {
                other = claimed.get(ec.Duplicate_Key__c);
            }
            if (other == null) {
                claimed.put(ec.Duplicate_Key__c, ec);
                continue;
            }
            Contact emp = employees.get(ec.Employee__c);
            Certification__c cert = certs.get(ec.Certification__c);
            String recordName = other.Name != null ? other.Name : 'another row in this save';
            ec.addError((emp == null ? 'This employee' : emp.Name) + ' already has ' +
                (cert == null ? 'this certification' : cert.Name) + ' (' + recordName + '). ' +
                'Open that record and update it instead.');
        }
    }

    public static void afterSave(List<Employee_Certification__c> rows, Map<Id, Employee_Certification__c> oldMap) {
        Map<Id, String> outcomeByRequest = new Map<Id, String>();
        for (Employee_Certification__c ec : rows) {
            Employee_Certification__c old = oldMap == null ? null : oldMap.get(ec.Id);
            Boolean becameResult = (ec.Status__c == 'Passed' || ec.Status__c == 'Failed') &&
                (old == null || old.Status__c != ec.Status__c) && old?.Status__c != 'Expired';
            if (becameResult && ec.Voucher_Request__c != null) {
                outcomeByRequest.put(ec.Voucher_Request__c, ec.Status__c);
            }
        }
        if (outcomeByRequest.isEmpty()) {
            return;
        }
        List<Voucher_Request__c> requests = [
            SELECT Id, Status__c, Voucher__c FROM Voucher_Request__c
            WHERE Id IN :outcomeByRequest.keySet() AND Status__c IN ('Voucher Assigned', 'Exam Scheduled')
        ];
        Set<Id> voucherIds = new Set<Id>();
        for (Voucher_Request__c r : requests) {
            r.Status__c = 'Completed';
            r.Exam_Outcome__c = outcomeByRequest.get(r.Id);
            if (r.Voucher__c != null) {
                voucherIds.add(r.Voucher__c);
            }
        }
        update requests;
        List<Exam_Voucher__c> vouchers = [
            SELECT Id FROM Exam_Voucher__c WHERE Id IN :voucherIds AND Status__c = 'Assigned'
        ];
        for (Exam_Voucher__c v : vouchers) {
            v.Status__c = 'Used';
        }
        update vouchers;
    }
}
