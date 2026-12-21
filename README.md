# Certification Hub (CertHub) - Salesforce DX project

Salesforce build of the Certification Hub BRD / Solution Design Document v0.1 and the CertHub Build Workbook
(7 Dec 2026), adapted to the decisions confirmed on 9 Dec 2026 (see *Decisions applied*).

- **Employees (no licence)** use a classic **Salesforce Site** (Visualforce + plain JavaScript) and sign in with
  **company email + password**. Registration emails a temporary password (T14, valid 72 hours); the employee sets
  their own password at first sign-in. Forgot password uses a 6-digit reset code by email (T6).
- **The Coordinator and Admins** (licensed) use the **CertHub Console** Lightning app, with screen flows for
  their actions.
- Background automation is in **Apex**, with test classes. Coordinator actions are **screen flows** that call
  one invocable Apex action.

API version **68.0**. Currency **INR** (set as the org currency, see manual steps).

---

## 1. Project structure

```
force-app/            Core - deploy first (runs the CertHub tests)
  objects/            Contact fields + Employee record type, Certification__c, Voucher_Request__c,
                      Exam_Voucher__c, Employee_Certification__c, Approval_History__c, Employee_Login__c,
                      CertHub_Log__c, CertHub_Setting__mdt (+ validation rules, list views)
  customMetadata/     CertHub_Setting.Default (all tunable values)
  classes/ triggers/  Apex services, site facade, triggers, daily job, 10 test classes
  pages/              CertHubSite (employee site) + CertHubException / CertHubUnauthorized / CertHubMaintenance
  staticresources/    certhub_js (site app), certhub_css (site styles)
  lwc/                certHubSecureInput (masked voucher code in flow), certHubCoordinatorHome (Home page)
  flows/              6 screen flows: Register Employee, Review Request, Assign Voucher, Cancel Request,
                      Deactivate Employee, Verify Certification
  quickActions/ layouts/ tabs/ customPermissions/ permissionsets/ email/ (16 templates)
force-app-ui/         CertHub Console app, CertHub Home page + tab, Voucher Request path,
                      CertHub_Console_Access permission set
force-app-reports/    4 report types, 15 reports, Certification Overview dashboard
manifest/             package.xml for each package directory (generated from source)
scripts/apex/         post-deploy-setup.apex, run-daily-job-now.apex
scripts/sh/           deploy.sh (3-stage deploy), load-catalog.sh
data/                 certification_catalog.csv, certification_prerequisites.csv, load templates
```

### Main components

| Area | Components |
|---|---|
| Site facade (only class the guest user can call) | `CertHubSiteController` (Visualforce remote actions, JSON DTOs only) |
| Sign-in | `CertHubAuthService` (password, reset code, temporary password; `Employee_Credential__c` holds only a salted hash), `CertHubSessionUtil` (token hash, idle and absolute timeout), `CertHubCrypto` |
| Business rules | `CertHubEligibilityService` (ELG-01..04, REQ-03..05), `CertHubRequestService`, `CertHubCertificationService`, `CertHubFileService`, `CertHubVoucherService`, `CertHubRegistrationService` |
| Coordinator flows | `CertHubFlowActions` (one invocable, action name per step) + 6 screen flows + quick actions |
| Triggers | `VoucherRequestTrigger` (eligibility guard, status lifecycle, FY re-check on approval, T1/T3, Planned record), `EmployeeCertificationTrigger` (expiry, details, verify, completes request), `CertHubContactTrigger` (email, account, owner, close sessions) |
| Scheduled | `CertHubDailyJob` (expiry, alerts, reminders, follow-up tasks, weekly nudge, purge) |
| Email | `CertHubEmailService` + Classic templates T1-T16 in folder *CertHub Emails* (`{{Token}}` placeholders) |
| Settings / logging | `CertHubSettings` (custom metadata), `CertHubLogger` (`CertHub_Log__c`, secrets scrubbed), `CertHubPermissions` |

---

## 2. Prerequisites

- Salesforce CLI (`sf`) v2, VS Code with the Salesforce Extension Pack.
- Target org: **Developer Edition** (or a sandbox). **Lightning Experience** on. **Sites** available.
- Authorise the org: `sf org login web --alias certhub`.

## 3. Validate, then deploy

```bash
# 1) Check-only deploy of the core with the CertHub tests (nothing is saved)
./scripts/sh/deploy.sh certhub validate

# 2) Real deploy in three stages: core (with tests) -> UI -> reports
./scripts/sh/deploy.sh certhub
```

Or run the stages by hand:

```bash
sf project deploy start --source-dir force-app --target-org certhub --test-level RunSpecifiedTests \
  --tests CertHubAuthServiceTest --tests CertHubEligibilityServiceTest --tests CertHubRequestServiceTest \
  --tests CertHubVoucherServiceTest --tests CertHubFlowActionsTest --tests CertHubSiteControllerTest \
  --tests EmployeeCertificationTriggerTest --tests CertHubDailyJobTest --tests CertHubHomeControllerTest \
  --tests CertHubUtilTest
sf project deploy start --source-dir force-app-ui --target-org certhub
sf project deploy start --source-dir force-app-reports --target-org certhub
```

The three stages are separate on purpose. If a report or the dashboard fails in your org, the core app is
already in place, so you only fix and redeploy `force-app-reports`.

Target Apex coverage is above 85%. Check it with `sf apex run test --code-coverage --result-format human --target-org certhub`.

---

## 4. Manual steps after deployment

These cannot be deployed as source, or depend on your org. Do them in order.

1. **Org currency INR.** Setup > Company Information > Currency Locale / Currency = INR (Developer Edition is
   single-currency).
2. **Permission sets.** Assign *CertHub Admin* (or *CertHub Coordinator*) **and** *CertHub Console Access* to your
   user:
   `sf org assign permset --name CertHub_Admin --name CertHub_Console_Access --target-org certhub`
3. **Settings record.** Setup > Custom Metadata Types > CertHub Setting > Manage Records > Default. Check
   `Coordinator Username` and `Backup Approver Username` (both are currently `Sk.sandeeplucky.2003@gmail.com`;
   they must equal an **active Salesforce username** in this org, and in a Developer Edition org the username
   is often not the same as the email address). `Full-time Voucher Type` and `Employee Share Pct` are no longer used: the voucher type comes from the Exam Voucher in stock.
   Set `Site URL` after step 6.
4. **Org-wide email address.** Setup > Organization-Wide Addresses: add `Sk.sandeeplucky.2003@gmail.com` and
   verify it (Salesforce emails a verification link). Until it is verified, emails go out as the running user
   or the site.
5. **Email deliverability.** Setup > Deliverability > Access level = **All email**.
6. **Create the site.** Setup > Sites > register a domain (first time only) > New:
   - Label `Certification Hub`, Name `CertHub`, Active Site Home Page = `CertHubSite`, Active = on.
   - Require Secure Connections (HTTPS) = on. Clickjack protection: *Allow framing by the same origin only*
     (or stricter).
   - Error pages: Authorization Required (401) = `CertHubUnauthorized`; Generic Error, Page Not Found and
     Bandwidth/Service limits = `CertHubException`; In Maintenance = `CertHubMaintenance`.
   - **Public Access Settings:** give the guest user no object permissions. Then assign the guest permission set:
     `sf org assign permset --name CertHub_Site_Guest --on-behalf-of "<site guest user username>" --target-org certhub`
     (Setup > Sites > CertHub > Public Access Settings > View Users shows the guest username.)
   - Copy the site URL into the settings record `Site URL` (step 3). It is used in every email.
7. **Guest file upload.** Setup > Salesforce Files > General Settings: enable *Allow site guest users to upload
   files* (needed for the proof upload, SITE-08).
8. **Page layout for employees.** Setup > Object Manager > Contact > Page Layouts > Page Layout Assignment:
   assign *Contact-CertHub Employee Layout* to record type **Employee** for System Administrator (and the
   Coordinator's profile).
9. **Sharing (SEC-02, optional in a Developer Edition org).** Setup > Sharing Settings: Account and Contact =
   Private. The *CertHub Employees* account and all employee contacts are owned by the Coordinator.
10. **Parent account and daily job.** Run `sf apex run --file scripts/apex/post-deploy-setup.apex --target-org certhub`.
    It creates the *CertHub Employees* account, reports which settings users it found, and schedules
    `CertHub Daily` at 05:30. Set your user's time zone to Asia/Kolkata first so this is 05:30 IST.
11. **Report and dashboard folders.** Share *CertHub Reports* and *CertHub Dashboards* with the Coordinator.
12. **Catalog.** `./scripts/sh/load-catalog.sh certhub`, then set `Cost` (INR) and `Exam Link` on each
    certification. Costs are 0 in the sample file on purpose.
13. **Employees.** Either register them one by one with **Register Employee** on CertHub Home (sends the welcome
    email T14), or load the HR file (see `data/employees_template.csv`, upsert on `Employee_ID__c`) and then
    migrate old certifications with `data/migrated_certifications_template.csv` (MIG-01).

### Developer Edition limits to know about

- A Developer Edition org can send only a small number of emails per day to external addresses. Temporary passwords
  and reset codes are emails too, so test with a few employees and check Setup > Email Log Files if a code does not arrive.
- Only 2 Salesforce licences. The tests do not create users, so they do not need spare licences.

---

## 5. How to test end to end

1. On CertHub Home, click **Register Employee**. Use an email you can read. The employee gets T14 with a temporary password.
2. Open the site URL. Sign in with that email and the temporary password, then set your own password (S03).
   Employees loaded from CSV get their temporary password from `scripts/apex/issue-temp-passwords.apex`.
   The Coordinator can resend one with **Resend Temporary Password** on the employee record.
3. **Catalog** > Request voucher. The eligibility box shows every rule. Ineligible requests list all failed rules
   together (S08).
4. Submit. The confirmation shows VR-xxxx; T1 goes to the employee and the Coordinator.
5. In the console, open the request and use **Review Request**, then **Assign Voucher** (choose a voucher and type
   the code twice). T2 carries the code; Salesforce keeps only a hash and the last 4 characters.
6. On the site: **Schedule exam**. A Planned certification record is created. After the exam date:
   **My Certifications > Record result**, with proof upload.
7. In the console, open the employee certification and use **Verify**.
8. Run `scripts/apex/run-daily-job-now.apex` to see expiry, reminder and follow-up behaviour.

---

## 6. Decisions applied (9 Dec 2026)

| # | Decision | How it is built |
|---|---|---|
| 1 | Password sign-in (changed from the SDD's email OTP on request, Dec 2026) | `CertHubAuthService`, `Employee_Credential__c` (salted, iterated SHA-256; never the password). Rules: 10+ characters with a letter and a number; temporary password 72 h and must be changed; 5 wrong attempts lock for 15 min; Forgot password by 6-digit code. Settings in CertHub Setting. |
| 2 | One Coordinator for all employees | `Coordinator Username` in settings is the default Coordinator. The model still supports more (Contact.Coordinator__c). |
| 3 | Interns get a Full voucher; full-time split comes from the voucher in stock | Voucher Type on each Exam Voucher = share the **company** pays: Full, 75%, 50% or 25%; the employee pays the rest. The request preview and the submit snapshot use the soonest-expiring Available voucher; on assignment the assigned voucher sets the final split. Interns always get Full with the full cost deducted from salary. (`Full-time Voucher Type` / `Employee Share Pct` settings are no longer used.) |
| 4 | Intern salary deduction | `Salary_Deduction_Applicable__c`, `Deduction_Amount__c` (= full cost), `Declaration_Accepted_On__c` + version. The declaration is mandatory. |
| 5 | Expired certification does not count | `validPassed()` ignores Expired status and past expiry dates for ELG-02 and prerequisites. |
| 6 | Coordinator can cancel after assignment; voucher handling to confirm | The Cancel Request flow asks: *Returned to Available* (hash cleared so the code can be re-entered) or *Marked Expired*. |
| 7 | Phase 1 + 2, no Next Certificates / retake | Reminders, Home page, dashboard and maintenance tracking are in. Recommendations and retake handling are out (the `Next_Certification__c` field is kept for later). |
| 8 | Apex for background logic, screen flows for the Coordinator | All record-triggered and scheduled logic is in Apex. The six screen flows call `CertHubFlowActions`. |
| 9 | Org details | No email-domain restriction (`Allowed Email Domain` blank). Sender and backup approver = `Sk.sandeeplucky.2003@gmail.com`. Departments: Salesforce, QA, Delivery, HR, Finance, Admin. INR. Developer Edition. API 68.0. |

### Other choices made during the build

- **Upload limit 2 MB** (setting `Max Upload MB`). The file travels as base64 through Visualforce remoting and
  Apex has a 6 MB heap, so 3 MB is close to the limit (SDD spike #2). Raise the setting only after testing.
- **Duplicate warning (CERT-06)** is done in Apex, not with a duplicate rule. The site shows a warning and saves.
- **Approval history** is immutable (validation rule). The trigger re-checks the yearly limit on approval (D-10).
- **Admin override.** Users with the *CertHub Admin* permission (custom permission `CertHub_Admin`) can approve
  for an absent Coordinator. This is recorded as *Acted As = Admin*.
- **Email templates** are Classic templates with `{{Token}}` placeholders, filled by `CertHubEmailService`
  (secrets stay in memory, never saved as activity). Admins may edit the wording but must keep the tokens.
- **Results overdue (SDD 8.8):** T12 on day 2 and day 7 (plus a Coordinator task), then weekly up to
  `Result Reminder Max`. The system never sets Passed or Failed by itself.

### Still open (from SDD section 15)

#6 Full-time voucher %, #10 cost recovery for unused vouchers, #11 IT Security values (OTP attempts, lockout,
idle timeout, upload size), #14 name of the Backup Approver, #15 voucher reuse after cancellation, and the
exam costs and links for the catalog.

---

## 7. What was validated offline

The project was checked before packaging, without access to an org:

- `sf project convert source` succeeds for all three package directories (every file maps to a valid metadata type).
- All Apex classes and triggers were parsed with the Apex parser (no syntax errors).
- Every custom field and relationship used in Apex SOQL, layouts, list views, permission sets, validation
  rules, reports and report types exists in the data model.
- Flow element references resolve. LWC JavaScript and templates parse. All XML is well formed.
- The site JavaScript passes `node --check`.

**Not possible offline:** compiling against your org, running the Apex tests, and org-specific checks (licences,
site domain, email settings). Run `./scripts/sh/deploy.sh certhub validate` first. The reports and dashboard
are the most org-sensitive part, which is why they are in their own package directory.
