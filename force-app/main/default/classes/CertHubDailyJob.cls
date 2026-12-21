/**
 * Daily automation (scheduled once a day, early morning IST). Every send writes a sent-on date, so a
 * second run on the same day sends nothing (idempotent). Each step is isolated: one failing step is
 * logged and the others still run.
 *
 *  1. Certification expiry (CERT-03) and alerts at 90/60/30 days (ALR-01, T4/T5)
 *  2. Voucher expiry: vouchers Expired, unused requests 'Voucher Expired (Unused)' + T8 (VAL-14, VCH-08)
 *  3. Unassigned vouchers expiring within 30 days: one alert to the Coordinator (VCH-06, T16)
 *  4. Voucher expiry reminders at 30 and 7 days when no exam is scheduled (VCH-07, T7)
 *  5. Approval reminders to the approver (APR-03, T9)
 *  6. Exam reminders 7 days before (ALR-02, T10)
 *  7. Result reminders on day 2, day 7 (+ Coordinator task), then weekly (SDD 8.8, T12)
 *  8. Mondays: migrated records needing details (MIG-02, T13)
 *  9. Purge old login rows and logs
 *
 * Schedule: System.schedule('CertHub Daily', '0 30 5 * * ?', new CertHubDailyJob());
 */
public without sharing class CertHubDailyJob implements Schedulable {
    public void execute(SchedulableContext sc) {
        System.enqueueJob(new Runner());
    }

    /** Salesforce does not allow one class to be both Schedulable and Queueable, so the work runs here. */
    public without sharing class Runner implements Queueable {
        public void execute(QueueableContext qc) {
            runAll(Date.today());
        }
    }

    public static void runAll(Date today) {
        safe('certExpiry', today);
        safe('voucherExpiry', today);
        safe('unassignedVoucherAlert', today);
        safe('voucherReminders', today);
        safe('approvalReminders', today);
        safe('examReminders', today);
        safe('resultReminders', today);
        if (isMonday(today)) {
            safe('detailsNudge', today);
        }
        safe('purge', today);
    }

    private static void safe(String step, Date today) {
        Savepoint sp = Database.setSavepoint();
        try {
            switch on step {
                when 'certExpiry' { certExpiry(today); }
                when 'voucherExpiry' { voucherExpiry(today); }
                when 'unassignedVoucherAlert' { unassignedVoucherAlert(today); }
                when 'voucherReminders' { voucherReminders(today); }
                when 'approvalReminders' { approvalReminders(today); }
                when 'examReminders' { examReminders(today); }
                when 'resultReminders' { resultReminders(today); }
                when 'detailsNudge' { detailsNudge(today); }
                when 'purge' { purge(Datetime.now()); }
            }
        } catch (Exception e) {
            Database.rollback(sp);
            CertHubLogger.log('CertHubDailyJob.' + step, e, null);
        }
    }

    // ------------------------------------------------------------------ 1
    public static void certExpiry(Date today) {
        List<Employee_Certification__c> expired = [
            SELECT Id FROM Employee_Certification__c WHERE Status__c = 'Passed' AND Expiry_Date__c < :today LIMIT 5000
        ];
        for (Employee_Certification__c ec : expired) {
            ec.Status__c = 'Expired';
        }
        update expired;

        Date in90 = today.addDays(90);
        List<Employee_Certification__c> soon = [
            SELECT Id, Employee__c, Employee__r.FirstName, Employee__r.Is_Active__c, Employee__r.Coordinator__r.Email,
                Certification__r.Name, Expiry_Date__c, Alert_90_Sent_On__c, Alert_60_Sent_On__c, Alert_30_Sent_On__c
            FROM Employee_Certification__c
            WHERE Status__c = 'Passed' AND Expiry_Date__c >= :today AND Expiry_Date__c <= :in90
            AND (Alert_90_Sent_On__c = NULL OR Alert_60_Sent_On__c = NULL OR Alert_30_Sent_On__c = NULL)
            LIMIT 2000
        ];
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<Employee_Certification__c> updates = new List<Employee_Certification__c>();
        for (Employee_Certification__c ec : soon) {
            Integer days = today.daysBetween(ec.Expiry_Date__c);
            String template = null;
            List<String> cc = null;
            if (days <= 30 && ec.Alert_30_Sent_On__c == null) {
                template = CertHubEmailService.T5;
                cc = ec.Employee__r.Coordinator__r == null ? null : new List<String>{ ec.Employee__r.Coordinator__r.Email };
                ec.Alert_30_Sent_On__c = today;
                if (ec.Alert_60_Sent_On__c == null) { ec.Alert_60_Sent_On__c = today; }
                if (ec.Alert_90_Sent_On__c == null) { ec.Alert_90_Sent_On__c = today; }
            } else if (days <= 60 && days > 30 && ec.Alert_60_Sent_On__c == null) {
                template = CertHubEmailService.T4;
                ec.Alert_60_Sent_On__c = today;
                if (ec.Alert_90_Sent_On__c == null) { ec.Alert_90_Sent_On__c = today; }
            } else if (days > 60 && ec.Alert_90_Sent_On__c == null) {
                template = CertHubEmailService.T4;
                ec.Alert_90_Sent_On__c = today;
            }
            if (template == null) {
                continue;
            }
            updates.add(ec);
            if (ec.Employee__r.Is_Active__c == true) {
                mails.add(CertHubEmailService.build(template, ec.Employee__c, cc, new Map<String, String>{
                    'FirstName' => ec.Employee__r.FirstName,
                    'Certification' => ec.Certification__r.Name,
                    'ExpiryDate' => CertHubUtil.fmt(ec.Expiry_Date__c),
                    'DaysLeft' => String.valueOf(days)
                }));
            }
        }
        update updates;
        CertHubEmailService.send(mails, 'CertHubDailyJob.certExpiry');
    }

    // ------------------------------------------------------------------ 2
    /**
     * An unused (Available) voucher expires ON its expiry date. An Assigned voucher stays usable through its expiry
     * date (an exam booked on that day must still work) and expires the day after; its request is closed (T8).
     */
    public static void voucherExpiry(Date today) {
        List<Exam_Voucher__c> vouchers = [
            SELECT Id, Status__c, Voucher_Request__c FROM Exam_Voucher__c
            WHERE (Status__c = 'Available' AND Expiry_Date__c <= :today)
               OR (Status__c = 'Assigned' AND Expiry_Date__c < :today)
            LIMIT 5000
        ];
        Set<Id> requestIds = new Set<Id>();
        for (Exam_Voucher__c v : vouchers) {
            if (v.Voucher_Request__c != null) {
                requestIds.add(v.Voucher_Request__c);
            }
            v.Status__c = 'Expired';
        }
        List<Voucher_Request__c> requests = [
            SELECT Id, Name, Employee__c, Employee__r.FirstName, Employee__r.Is_Active__c, Employee__r.Coordinator__r.Email,
                Certification__r.Name, Financial_Year__c, Status__c
            FROM Voucher_Request__c
            WHERE Id IN :requestIds AND Status__c IN ('Voucher Assigned', 'Exam Scheduled')
        ];
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Voucher_Request__c r : requests) {
            r.Status__c = 'Voucher Expired (Unused)';
            if (r.Employee__r.Is_Active__c == true) {
                List<String> cc = r.Employee__r.Coordinator__r == null ? null : new List<String>{ r.Employee__r.Coordinator__r.Email };
                mails.add(CertHubEmailService.build(CertHubEmailService.T8, r.Employee__c, cc, new Map<String, String>{
                    'FirstName' => r.Employee__r.FirstName,
                    'RequestNumber' => r.Name,
                    'Certification' => r.Certification__r.Name,
                    'FinancialYear' => r.Financial_Year__c
                }));
            }
        }
        update requests;
        update vouchers;
        CertHubEmailService.send(mails, 'CertHubDailyJob.voucherExpiry');
    }

    // ------------------------------------------------------------------ 3
    public static void unassignedVoucherAlert(Date today) {
        Date in30 = today.addDays(30);
        List<Exam_Voucher__c> vouchers = [
            SELECT Id, Name, Certification__r.Name, Voucher_Type__c, Expiry_Date__c, OwnerId
            FROM Exam_Voucher__c
            WHERE Status__c = 'Available' AND Expiry_Date__c >= :today AND Expiry_Date__c <= :in30
            AND Expiry_Alert_Sent_On__c = NULL
            ORDER BY Expiry_Date__c ASC LIMIT 500
        ];
        if (vouchers.isEmpty()) {
            return;
        }
        Id coordinator = CertHubSettings.coordinatorUserId();
        if (coordinator == null) {
            coordinator = vouchers[0].OwnerId;
        }
        String html = '<ul>';
        for (Exam_Voucher__c v : vouchers) {
            html += '<li>' + CertHubUtil.htmlEscape(v.Name + ' - ' + v.Certification__r.Name + ' (' + v.Voucher_Type__c + ') - expires ' +
                CertHubUtil.fmt(v.Expiry_Date__c)) + '</li>';
            v.Expiry_Alert_Sent_On__c = today;
        }
        html += '</ul>';
        update vouchers;
        CertHubEmailService.sendOne(
            CertHubEmailService.build(CertHubEmailService.T16, coordinator, null, new Map<String, String>{
                'ListHtml' => html,
                'Count' => String.valueOf(vouchers.size())
            }),
            'CertHubDailyJob.unassignedVoucherAlert'
        );
    }

    // ------------------------------------------------------------------ 4
    public static void voucherReminders(Date today) {
        Date in30 = today.addDays(30);
        List<Voucher_Request__c> rows = [
            SELECT Id, Name, Employee__c, Employee__r.FirstName, Certification__r.Name, Voucher__r.Expiry_Date__c,
                Voucher__r.Name, Voucher_Reminder_30_Sent_On__c, Voucher_Reminder_7_Sent_On__c
            FROM Voucher_Request__c
            WHERE Status__c = 'Voucher Assigned' AND Employee__r.Is_Active__c = TRUE
            AND Voucher__r.Expiry_Date__c >= :today AND Voucher__r.Expiry_Date__c <= :in30
            AND (Voucher_Reminder_30_Sent_On__c = NULL OR Voucher_Reminder_7_Sent_On__c = NULL)
            LIMIT 2000
        ];
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<Voucher_Request__c> updates = new List<Voucher_Request__c>();
        for (Voucher_Request__c r : rows) {
            Integer days = today.daysBetween(r.Voucher__r.Expiry_Date__c);
            Boolean send = false;
            if (days <= 7 && r.Voucher_Reminder_7_Sent_On__c == null) {
                r.Voucher_Reminder_7_Sent_On__c = today;
                if (r.Voucher_Reminder_30_Sent_On__c == null) { r.Voucher_Reminder_30_Sent_On__c = today; }
                send = true;
            } else if (days > 7 && r.Voucher_Reminder_30_Sent_On__c == null) {
                r.Voucher_Reminder_30_Sent_On__c = today;
                send = true;
            }
            if (!send) {
                continue;
            }
            updates.add(r);
            mails.add(CertHubEmailService.build(CertHubEmailService.T7, r.Employee__c, null, new Map<String, String>{
                'FirstName' => r.Employee__r.FirstName,
                'RequestNumber' => r.Name,
                'Certification' => r.Certification__r.Name,
                'VoucherNumber' => r.Voucher__r.Name,
                'VoucherExpiry' => CertHubUtil.fmt(r.Voucher__r.Expiry_Date__c),
                'DaysLeft' => String.valueOf(days)
            }));
        }
        update updates;
        CertHubEmailService.send(mails, 'CertHubDailyJob.voucherReminders');
    }

    // ------------------------------------------------------------------ 5
    public static void approvalReminders(Date today) {
        Integer n = CertHubSettings.approvalReminderDays();
        Date cutoff = today.addDays(-n);
        List<Voucher_Request__c> rows = [
            SELECT Id, Name, Approver__c, Employee__r.Name, Certification__r.Name, Request_Date__c,
                Approval_Reminder_Sent_On__c
            FROM Voucher_Request__c
            WHERE Status__c = 'Submitted' AND Approver__c != NULL AND Request_Date__c <= :cutoff
            AND (Approval_Reminder_Sent_On__c = NULL OR Approval_Reminder_Sent_On__c <= :cutoff)
            LIMIT 2000
        ];
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Voucher_Request__c r : rows) {
            r.Approval_Reminder_Sent_On__c = today;
            mails.add(CertHubEmailService.build(CertHubEmailService.T9, r.Approver__c, null, new Map<String, String>{
                'RequestNumber' => r.Name,
                'EmployeeName' => r.Employee__r.Name,
                'Certification' => r.Certification__r.Name,
                'DaysWaiting' => String.valueOf(r.Request_Date__c.daysBetween(today)),
                'RecordUrl' => CertHubEmailService.recordUrl(r.Id)
            }));
        }
        update rows;
        CertHubEmailService.send(mails, 'CertHubDailyJob.approvalReminders');
    }

    // ------------------------------------------------------------------ 6
    public static void examReminders(Date today) {
        Date in7 = today.addDays(7);
        List<Voucher_Request__c> rows = [
            SELECT Id, Name, Employee__c, Employee__r.FirstName, Certification__r.Name, Scheduled_Exam_Date__c
            FROM Voucher_Request__c
            WHERE Status__c = 'Exam Scheduled' AND Exam_Reminder_Sent_On__c = NULL AND Employee__r.Is_Active__c = TRUE
            AND Scheduled_Exam_Date__c >= :today AND Scheduled_Exam_Date__c <= :in7
            LIMIT 2000
        ];
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Voucher_Request__c r : rows) {
            r.Exam_Reminder_Sent_On__c = today;
            mails.add(CertHubEmailService.build(CertHubEmailService.T10, r.Employee__c, null, new Map<String, String>{
                'FirstName' => r.Employee__r.FirstName,
                'RequestNumber' => r.Name,
                'Certification' => r.Certification__r.Name,
                'ExamDate' => CertHubUtil.fmt(r.Scheduled_Exam_Date__c)
            }));
        }
        update rows;
        CertHubEmailService.send(mails, 'CertHubDailyJob.examReminders');
    }

    // ------------------------------------------------------------------ 7
    public static void resultReminders(Date today) {
        Date dayTwo = today.addDays(-2);
        Integer maxCount = CertHubSettings.resultReminderMax();
        List<Voucher_Request__c> rows = [
            SELECT Id, Name, OwnerId, Approver__c, Employee__c, Employee__r.FirstName, Employee__r.Name,
                Employee__r.Is_Active__c, Certification__r.Name, Scheduled_Exam_Date__c, Result_Reminder_Count__c,
                Result_Reminder_Sent_On__c
            FROM Voucher_Request__c
            WHERE Status__c = 'Exam Scheduled' AND Scheduled_Exam_Date__c <= :dayTwo
            LIMIT 2000
        ];
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<Voucher_Request__c> updates = new List<Voucher_Request__c>();
        List<Voucher_Request__c> needTask = new List<Voucher_Request__c>();
        for (Voucher_Request__c r : rows) {
            Integer count = r.Result_Reminder_Count__c == null ? 0 : r.Result_Reminder_Count__c.intValue();
            Integer daysSince = r.Scheduled_Exam_Date__c.daysBetween(today);
            Boolean due = false;
            if (count == 0 && daysSince >= 2) {
                due = true;
            } else if (count == 1 && daysSince >= 7) {
                due = true;
            } else if (count >= 2 && count < maxCount && r.Result_Reminder_Sent_On__c != null &&
                r.Result_Reminder_Sent_On__c.daysBetween(today) >= 7) {
                due = true;
            }
            if (!due || count >= maxCount) {
                continue;
            }
            r.Result_Reminder_Count__c = count + 1;
            r.Result_Reminder_Sent_On__c = today;
            updates.add(r);
            if (r.Employee__r.Is_Active__c == true) {
                mails.add(CertHubEmailService.build(CertHubEmailService.T12, r.Employee__c, null, new Map<String, String>{
                    'FirstName' => r.Employee__r.FirstName,
                    'RequestNumber' => r.Name,
                    'Certification' => r.Certification__r.Name,
                    'ExamDate' => CertHubUtil.fmt(r.Scheduled_Exam_Date__c)
                }));
            }
            if (count + 1 >= 2) {
                needTask.add(r);
            }
        }
        update updates;
        createFollowUpTasks(needTask, today);
        CertHubEmailService.send(mails, 'CertHubDailyJob.resultReminders');
    }

    /** One open follow-up Task per request for the Coordinator (SDD 8.8). */
    private static void createFollowUpTasks(List<Voucher_Request__c> rows, Date today) {
        if (rows.isEmpty()) {
            return;
        }
        Set<Id> ids = new Set<Id>();
        for (Voucher_Request__c r : rows) {
            ids.add(r.Id);
        }
        Set<Id> hasOpen = new Set<Id>();
        for (Task t : [SELECT WhatId FROM Task WHERE WhatId IN :ids AND IsClosed = FALSE AND Subject LIKE 'Result overdue%']) {
            hasOpen.add(t.WhatId);
        }
        List<Task> tasks = new List<Task>();
        for (Voucher_Request__c r : rows) {
            if (hasOpen.contains(r.Id)) {
                continue;
            }
            tasks.add(new Task(
                OwnerId = r.Approver__c != null ? r.Approver__c : r.OwnerId,
                WhatId = r.Id,
                Subject = CertHubUtil.truncate('Result overdue - ' + r.Employee__r.Name + ' - ' + r.Certification__r.Name + ' (' + r.Name + ')', 255),
                ActivityDate = today.addDays(3),
                Priority = 'Normal',
                Status = 'Not Started',
                Description = 'Exam was on ' + CertHubUtil.fmt(r.Scheduled_Exam_Date__c) + '. Contact the employee, check the vendor portal, ' +
                    'and record the result on their behalf if needed. The system never decides Passed or Failed on its own.'
            ));
        }
        insert tasks;
    }

    // ------------------------------------------------------------------ 8
    public static void detailsNudge(Date today) {
        Map<Id, List<String>> namesByEmployee = new Map<Id, List<String>>();
        Map<Id, String> firstNames = new Map<Id, String>();
        for (Employee_Certification__c ec : [
            SELECT Employee__c, Employee__r.FirstName, Certification__r.Name
            FROM Employee_Certification__c
            WHERE Details_Needed__c = TRUE AND Employee__r.Is_Active__c = TRUE
            LIMIT 5000
        ]) {
            if (!namesByEmployee.containsKey(ec.Employee__c)) {
                namesByEmployee.put(ec.Employee__c, new List<String>());
                firstNames.put(ec.Employee__c, ec.Employee__r.FirstName);
            }
            namesByEmployee.get(ec.Employee__c).add(ec.Certification__r.Name);
        }
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Id empId : namesByEmployee.keySet()) {
            String html = '<ul>';
            for (String n : namesByEmployee.get(empId)) {
                html += '<li>' + CertHubUtil.htmlEscape(n) + '</li>';
            }
            html += '</ul>';
            mails.add(CertHubEmailService.build(CertHubEmailService.T13, empId, null, new Map<String, String>{
                'FirstName' => firstNames.get(empId),
                'ListHtml' => html
            }));
        }
        CertHubEmailService.send(mails, 'CertHubDailyJob.detailsNudge');
    }

    // ------------------------------------------------------------------ 9
    public static void purge(Datetime now) {
        Datetime loginCutoff = now.addDays(-CertHubSettings.loginRowRetentionDays());
        delete [
            SELECT Id FROM Employee_Login__c
            WHERE CreatedDate < :loginCutoff
            AND (Status__c IN ('Closed', 'Locked') OR Session_Expires_At__c < :now OR OTP_Expires_At__c < :now)
            LIMIT 9000
        ];
        Datetime logCutoff = now.addDays(-CertHubSettings.logRetentionDays());
        delete [SELECT Id FROM CertHub_Log__c WHERE CreatedDate < :logCutoff LIMIT 9000];
    }

    public static Boolean isMonday(Date d) {
        // 1 Jan 1900 was a Monday
        return Math.mod(Date.newInstance(1900, 1, 1).daysBetween(d), 7) == 0;
    }
}
