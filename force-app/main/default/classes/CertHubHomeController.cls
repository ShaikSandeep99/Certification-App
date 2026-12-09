/**
 * Data for the CertHub Coordinator Home page (RPT-04, C01). Runs with sharing, so the Coordinator sees
 * only the records they own (Admins with View All see everything).
 */
public with sharing class CertHubHomeController {
    public class Row {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String employee;
        @AuraEnabled public String certification;
        @AuraEnabled public String info;
        @AuraEnabled public String status;
        @AuraEnabled public Boolean warn = false;
    }

    public class HomeData {
        @AuraEnabled public String firstName;
        @AuraEnabled public List<Row> pendingApprovals = new List<Row>();
        @AuraEnabled public List<Row> awaitingVoucher = new List<Row>();
        @AuraEnabled public List<Row> vouchersExpiring = new List<Row>();
        @AuraEnabled public List<Row> certsExpiring = new List<Row>();
        @AuraEnabled public List<Row> resultsOverdue = new List<Row>();
        @AuraEnabled public List<Row> toVerify = new List<Row>();
    }

    @AuraEnabled
    public static HomeData getHomeData() {
        HomeData d = new HomeData();
        d.firstName = UserInfo.getFirstName();
        Date today = Date.today();
        Integer reminderDays = CertHubSettings.approvalReminderDays();
        for (Voucher_Request__c r : [
            SELECT Id, Name, Employee__r.Name, Employee__r.Employment_Type__c, Certification__r.Name, Request_Date__c
            FROM Voucher_Request__c WHERE Status__c = 'Submitted' ORDER BY Request_Date__c ASC LIMIT 50
        ]) {
            Row x = row(r.Id, r.Name, r.Employee__r.Name + (r.Employee__r.Employment_Type__c == 'Intern' ? ' (Intern)' : ''), r.Certification__r.Name);
            Integer waiting = r.Request_Date__c == null ? 0 : r.Request_Date__c.daysBetween(today);
            x.info = waiting == 0 ? 'today' : waiting + (waiting == 1 ? ' day' : ' days');
            x.warn = waiting > reminderDays;
            d.pendingApprovals.add(x);
        }
        for (Voucher_Request__c r : [
            SELECT Id, Name, Employee__r.Name, Certification__r.Name, Preferred_Exam_Date__c
            FROM Voucher_Request__c WHERE Status__c = 'Approved' ORDER BY Preferred_Exam_Date__c ASC LIMIT 50
        ]) {
            Row x = row(r.Id, r.Name, r.Employee__r.Name, r.Certification__r.Name);
            x.info = CertHubUtil.fmt(r.Preferred_Exam_Date__c);
            d.awaitingVoucher.add(x);
        }
        Date in30 = today.addDays(30);
        for (Exam_Voucher__c v : [
            SELECT Id, Name, Certification__r.Name, Status__c, Expiry_Date__c, Assigned_Employee__r.Name
            FROM Exam_Voucher__c
            WHERE Status__c IN ('Available', 'Assigned') AND Expiry_Date__c >= :today AND Expiry_Date__c <= :in30
            ORDER BY Expiry_Date__c ASC LIMIT 50
        ]) {
            Row x = row(v.Id, v.Name, v.Assigned_Employee__r == null ? '' : v.Assigned_Employee__r.Name, v.Certification__r.Name);
            x.status = v.Status__c;
            x.info = CertHubUtil.fmt(v.Expiry_Date__c);
            x.warn = v.Status__c == 'Available';
            d.vouchersExpiring.add(x);
        }
        Date in90 = today.addDays(90);
        for (Employee_Certification__c ec : [
            SELECT Id, Name, Employee__r.Name, Certification__r.Name, Expiry_Date__c
            FROM Employee_Certification__c
            WHERE Status__c = 'Passed' AND Expiry_Date__c >= :today AND Expiry_Date__c <= :in90
            ORDER BY Expiry_Date__c ASC LIMIT 50
        ]) {
            Row x = row(ec.Id, ec.Name, ec.Employee__r.Name, ec.Certification__r.Name);
            Integer days = today.daysBetween(ec.Expiry_Date__c);
            x.info = CertHubUtil.fmt(ec.Expiry_Date__c) + ' (' + days + ' days)';
            x.warn = days <= 30;
            d.certsExpiring.add(x);
        }
        Date overdueBefore = today.addDays(-7);
        for (Voucher_Request__c r : [
            SELECT Id, Name, Employee__r.Name, Certification__r.Name, Scheduled_Exam_Date__c, Result_Reminder_Count__c
            FROM Voucher_Request__c
            WHERE Status__c = 'Exam Scheduled' AND Scheduled_Exam_Date__c <= :overdueBefore
            ORDER BY Scheduled_Exam_Date__c ASC LIMIT 50
        ]) {
            Row x = row(r.Id, r.Name, r.Employee__r.Name, r.Certification__r.Name);
            Integer sent = r.Result_Reminder_Count__c == null ? 0 : r.Result_Reminder_Count__c.intValue();
            x.info = 'Exam ' + CertHubUtil.fmt(r.Scheduled_Exam_Date__c) + ' · ' + sent + ' reminder' + (sent == 1 ? '' : 's') + ' sent';
            x.warn = true;
            d.resultsOverdue.add(x);
        }
        for (Employee_Certification__c ec : [
            SELECT Id, Name, Employee__r.Name, Certification__r.Name, Source__c
            FROM Employee_Certification__c
            WHERE Status__c = 'Passed' AND Verified__c = FALSE
            ORDER BY CreatedDate ASC LIMIT 50
        ]) {
            Row x = row(ec.Id, ec.Name, ec.Employee__r.Name, ec.Certification__r.Name + (ec.Source__c == 'Migrated' ? ' (migrated)' : ''));
            d.toVerify.add(x);
        }
        return d;
    }

    private static Row row(Id id, String name, String employee, String certification) {
        Row x = new Row();
        x.id = id;
        x.name = name;
        x.employee = employee;
        x.certification = certification;
        return x;
    }
}
