/**
 * Builds and sends CertHub emails from the org-wide address (NFR-11).
 * Templates are Classic email templates in the CertHub_Emails folder; Admins can edit the wording (ALR-04).
 * Placeholders use {{Token}} syntax. Values are HTML-escaped, except tokens whose name ends in "Html".
 * Secrets (sign-in code, voucher code) are passed as tokens in memory only and the email is never saved
 * as an activity.
 */
public without sharing class CertHubEmailService {
    public static final String T1 = 'CertHub_T1_Request_Submitted';
    public static final String T1C = 'CertHub_T1C_Request_Submitted_Coordinator';
    public static final String T2 = 'CertHub_T2_Voucher_Assigned';
    public static final String T3 = 'CertHub_T3_Request_Rejected';
    public static final String T4 = 'CertHub_T4_Cert_Expiring';
    public static final String T5 = 'CertHub_T5_Cert_Expiring_30';
    public static final String T6 = 'CertHub_T6_Sign_In_Code';
    public static final String T7 = 'CertHub_T7_Voucher_Expiry_Reminder';
    public static final String T8 = 'CertHub_T8_Voucher_Expired_Unused';
    public static final String T9 = 'CertHub_T9_Approval_Reminder';
    public static final String T10 = 'CertHub_T10_Exam_Reminder';
    public static final String T11 = 'CertHub_T11_Voucher_Being_Arranged';
    public static final String T12 = 'CertHub_T12_Result_Reminder';
    public static final String T13 = 'CertHub_T13_Complete_Details';
    public static final String T14 = 'CertHub_T14_Welcome';
    public static final String T15 = 'CertHub_T15_Password_Changed';
    public static final String T16 = 'CertHub_T16_Vouchers_Expiring_Unassigned';

    @TestVisible
    private static List<Messaging.SingleEmailMessage> sentInTest = new List<Messaging.SingleEmailMessage>();
    private static Map<String, EmailTemplate> templateCache = new Map<String, EmailTemplate>();

    /** Fallback wording when a template is missing, so a missing template never blocks the process. */
    private static final Map<String, List<String>> FALLBACK = new Map<String, List<String>>{
        T1 => new List<String>{ 'Request {{RequestNumber}} submitted', '<p>Hello {{FirstName}},</p><p>Your request {{RequestNumber}} for {{Certification}} was submitted. {{CoordinatorName}} will review it.</p>' },
        T1C => new List<String>{ 'New voucher request {{RequestNumber}} to review', '<p>{{EmployeeName}} requested a voucher for {{Certification}} ({{RequestNumber}}). <a href="{{RecordUrl}}">Open the request</a>.</p>' },
        T2 => new List<String>{ 'Your exam voucher for {{Certification}}', '<p>Hello {{FirstName}},</p><p>Your voucher code: <b>{{VoucherCode}}</b>. It expires on {{VoucherExpiry}}. Take your exam before then.</p>' },
        T3 => new List<String>{ 'Request {{RequestNumber}} was not approved', '<p>Hello {{FirstName}},</p><p>Your request {{RequestNumber}} for {{Certification}} was rejected. Reason: {{Reason}}</p>' },
        T4 => new List<String>{ '{{Certification}} expires in {{DaysLeft}} days', '<p>Hello {{FirstName}},</p><p>Your {{Certification}} certification expires on {{ExpiryDate}}.</p>' },
        T5 => new List<String>{ '{{Certification}} expires in {{DaysLeft}} days', '<p>Hello {{FirstName}},</p><p>Your {{Certification}} certification expires on {{ExpiryDate}}.</p>' },
        T6 => new List<String>{ 'Your Certification Hub password reset code', '<p>Hello {{FirstName}},</p><p>Your password reset code is <b>{{Code}}</b>. It is valid for {{ValidityMinutes}} minutes and can be used once. If you did not ask to reset your password, ignore this email.</p>' },
        T7 => new List<String>{ 'Your voucher expires on {{VoucherExpiry}}', '<p>Hello {{FirstName}},</p><p>Your voucher for {{Certification}} expires on {{VoucherExpiry}}. Schedule your exam.</p>' },
        T8 => new List<String>{ 'Voucher expired unused ({{RequestNumber}})', '<p>Hello {{FirstName}},</p><p>Your voucher for {{Certification}} expired without being used. It counts as your voucher for FY {{FinancialYear}}.</p>' },
        T9 => new List<String>{ 'Reminder: request {{RequestNumber}} is waiting for you', '<p>{{EmployeeName}} is waiting for a decision on {{RequestNumber}}. <a href="{{RecordUrl}}">Open the request</a>.</p>' },
        T10 => new List<String>{ 'Your {{Certification}} exam is on {{ExamDate}}', '<p>Hello {{FirstName}},</p><p>Your exam for {{Certification}} is on {{ExamDate}}.</p>' },
        T11 => new List<String>{ 'Your voucher is being arranged ({{RequestNumber}})', '<p>Hello {{FirstName}},</p><p>There is no voucher in stock for {{Certification}} yet. Your Coordinator is arranging one.</p>' },
        T12 => new List<String>{ 'Please record your {{Certification}} result', '<p>Hello {{FirstName}},</p><p>Your exam was on {{ExamDate}}. Please record your result in Certification Hub.</p>' },
        T13 => new List<String>{ 'Please complete your certification details', '<p>Hello {{FirstName}},</p><p>Please add the issue date and credential for: {{ListHtml}}</p>' },
        T14 => new List<String>{ 'Your Certification Hub sign-in details', '<p>Hello {{FirstName}},</p><p>{{CoordinatorName}} has given you access to Certification Hub.</p><p>Site: {{SiteUrl}}<br/>Email: {{Email}}<br/>Temporary password: <b>{{TempPassword}}</b></p><p>The temporary password expires on {{TempExpires}}. When you sign in you will be asked to set your own password.</p>' },
        T15 => new List<String>{ 'Your Certification Hub password was changed', '<p>Hello {{FirstName}},</p><p>Your Certification Hub password was changed on {{ChangedOn}}. If you did not do this, contact your Coordinator straight away.</p>' },
        T16 => new List<String>{ 'Unassigned vouchers expiring soon', '<p>These available vouchers expire within 30 days:</p>{{ListHtml}}' }
    };

    /** Builds a message to a Contact or User. Returns null if the target has no email address. */
    public static Messaging.SingleEmailMessage build(String templateName, Id targetId, List<String> ccAddresses, Map<String, String> tokens) {
        if (targetId == null) {
            return null;
        }
        Map<String, String> t = tokens == null ? new Map<String, String>() : tokens.clone();
        if (!t.containsKey('SiteUrl')) {
            t.put('SiteUrl', CertHubSettings.siteUrl());
        }
        List<String> parts = render(templateName, t);
        Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
        if (isGuestContext() && targetId.getSObjectType() == Contact.SObjectType) {
            // The site guest user has no access to Contact records, so a send by targetObjectId can be refused.
            // From the site, address the employee by email instead (sign-in code T6, request submitted T1).
            String toAddress = contactEmail(targetId);
            if (String.isBlank(toAddress)) {
                CertHubLogger.log('CertHubEmailService.build', 'Employee has no email address; ' + templateName + ' not sent.', 'Warning', targetId);
                return null;
            }
            m.setToAddresses(new List<String>{ toAddress });
        } else {
            m.setTargetObjectId(targetId);
            m.setTreatTargetObjectAsRecipient(true);
        }
        m.setSaveAsActivity(false);
        m.setSubject(parts[0]);
        m.setHtmlBody(parts[1]);
        m.setPlainTextBody(toPlainText(parts[1]));
        m.setCharset('UTF-8');
        Id owea = CertHubSettings.orgWideEmailId();
        if (owea != null) {
            m.setOrgWideEmailAddressId(owea);
        } else {
            m.setSenderDisplayName('Certification Hub');
            if (isGuestContext()) {
                // Without an org-wide address, site emails (sign-in codes) go out from the guest user's internal
                // address and are often filtered by the recipient's mail provider. Make that visible in the log.
                CertHubLogger.log('CertHubEmailService.build', 'Site email ' + templateName +
                    ' sent without an org-wide address: set Org_Wide_Email_Address__c to a verified address ' +
                    'that the site guest profile may use.', 'Warning', null);
            }
        }
        if (ccAddresses != null) {
            List<String> cc = new List<String>();
            for (String c : ccAddresses) {
                if (String.isNotBlank(c)) {
                    cc.add(c);
                }
            }
            if (!cc.isEmpty()) {
                m.setCcAddresses(cc);
            }
        }
        return m;
    }

    /** Returns subject and HTML body with tokens replaced. */
    public static List<String> render(String templateName, Map<String, String> tokens) {
        EmailTemplate tpl = loadTemplate(templateName);
        String subject;
        String body;
        if (tpl != null && String.isNotBlank(tpl.HtmlValue)) {
            subject = tpl.Subject;
            body = tpl.HtmlValue;
        } else if (tpl != null && String.isNotBlank(tpl.Body)) {
            subject = tpl.Subject;
            body = tpl.Body.escapeHtml4().replace('\n', '<br/>');
        } else {
            List<String> fb = FALLBACK.containsKey(templateName) ? FALLBACK.get(templateName) : new List<String>{ 'Certification Hub', '' };
            subject = fb[0];
            body = fb[1];
        }
        for (String key : tokens.keySet()) {
            String raw = tokens.get(key) == null ? '' : tokens.get(key);
            String html = key.endsWith('Html') ? raw : raw.escapeHtml4();
            body = body.replace('{{' + key + '}}', html);
            subject = subject.replace('{{' + key + '}}', key.endsWith('Html') ? '' : raw);
        }
        // remove any placeholders that had no value
        body = body.replaceAll('\\{\\{[A-Za-z0-9]+\\}\\}', '');
        subject = subject.replaceAll('\\{\\{[A-Za-z0-9]+\\}\\}', '');
        return new List<String>{ subject, body };
    }

    /** Sends the messages (nulls ignored). Failures are logged, never thrown. */
    public static void send(List<Messaging.SingleEmailMessage> messages, String source) {
        List<Messaging.SingleEmailMessage> toSend = new List<Messaging.SingleEmailMessage>();
        for (Messaging.SingleEmailMessage m : messages) {
            if (m != null) {
                toSend.add(m);
            }
        }
        if (toSend.isEmpty()) {
            return;
        }
        if (Test.isRunningTest()) {
            sentInTest.addAll(toSend);
        }
        String who = isGuestContext() ? 'site guest user' : UserInfo.getUserType();
        try {
            Messaging.reserveSingleEmailCapacity(toSend.size());
        } catch (Exception e) {
            CertHubLogger.log(source, 'Email not sent: the daily single-email limit of this org is reached (' + e.getMessage() +
                '). It resets after 24 hours.', 'Error', null);
            return;
        }
        try {
            List<Messaging.SendEmailResult> results = Messaging.sendEmail(toSend, false);
            List<Messaging.SingleEmailMessage> retry = new List<Messaging.SingleEmailMessage>();
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    continue;
                }
                String err = errorText(results[i]);
                if (toSend[i].getOrgWideEmailAddressId() != null) {
                    // the org-wide address can be refused (unverified, not allowed for this profile): retry without it
                    CertHubLogger.log(source, 'Email refused with the org-wide address (' + who + '): ' + err + ' - retrying without it.', 'Warning', null);
                    retry.add(withoutOrgWide(toSend[i]));
                } else {
                    CertHubLogger.log(source, 'Email not sent (' + who + '): ' + err, 'Error', null);
                }
            }
            if (!retry.isEmpty()) {
                if (Test.isRunningTest()) {
                    sentInTest.addAll(retry);
                }
                for (Messaging.SendEmailResult r : Messaging.sendEmail(retry, false)) {
                    if (!r.isSuccess()) {
                        CertHubLogger.log(source, 'Email not sent on retry (' + who + '): ' + errorText(r), 'Error', null);
                    }
                }
            }
        } catch (Exception e) {
            CertHubLogger.log(source + ' (email, ' + who + ')', e, null);
        }
    }

    private static String errorText(Messaging.SendEmailResult r) {
        return r.getErrors().isEmpty() ? 'unknown' : r.getErrors()[0].getStatusCode() + ': ' + r.getErrors()[0].getMessage();
    }

    /** Same message, sent from the running user / site with a display name instead of the org-wide address. */
    @TestVisible
    private static Messaging.SingleEmailMessage withoutOrgWide(Messaging.SingleEmailMessage m) {
        Messaging.SingleEmailMessage c = new Messaging.SingleEmailMessage();
        if (m.getTargetObjectId() != null) {
            c.setTargetObjectId(m.getTargetObjectId());
            c.setTreatTargetObjectAsRecipient(true);
        }
        if (m.getToAddresses() != null) {
            c.setToAddresses(m.getToAddresses());
        }
        if (m.getCcAddresses() != null) {
            c.setCcAddresses(m.getCcAddresses());
        }
        c.setSaveAsActivity(false);
        c.setSubject(m.getSubject());
        c.setHtmlBody(m.getHtmlBody());
        c.setPlainTextBody(m.getPlainTextBody());
        c.setCharset('UTF-8');
        c.setSenderDisplayName('Certification Hub');
        return c;
    }

    public static void sendOne(Messaging.SingleEmailMessage m, String source) {
        send(new List<Messaging.SingleEmailMessage>{ m }, source);
    }

    public static String recordUrl(Id recordId) {
        return recordId == null ? '' : Url.getOrgDomainUrl().toExternalForm() + '/' + recordId;
    }

    @TestVisible
    private static Boolean forceGuestContext = false;

    /** True when running as the site guest user (employee site). */
    public static Boolean isGuestContext() {
        return forceGuestContext || UserInfo.getUserType() == 'Guest';
    }

    private static String contactEmail(Id contactId) {
        List<Contact> cs = [SELECT Email, Company_Email__c FROM Contact WHERE Id = :contactId LIMIT 1];
        if (cs.isEmpty()) {
            return null;
        }
        return String.isNotBlank(cs[0].Company_Email__c) ? cs[0].Company_Email__c : cs[0].Email;
    }

    private static EmailTemplate loadTemplate(String name) {
        if (!templateCache.containsKey(name)) {
            List<EmailTemplate> rows = [
                SELECT Id, Subject, HtmlValue, Body
                FROM EmailTemplate
                WHERE DeveloperName = :name
                LIMIT 1
            ];
            templateCache.put(name, rows.isEmpty() ? null : rows[0]);
        }
        return templateCache.get(name);
    }

    private static String toPlainText(String html) {
        if (html == null) {
            return '';
        }
        String s = html.replaceAll('(?i)<br\\s*/?>', '\n').replaceAll('(?i)</p>', '\n\n').replaceAll('<[^>]+>', '');
        return s.unescapeHtml4().trim();
    }
}
