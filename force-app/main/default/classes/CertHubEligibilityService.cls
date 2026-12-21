/**
 * Eligibility engine (ELG-01 to ELG-04, REQ-03 to REQ-05). Returns every rule with pass/fail so the site
 * can show all failed rules together (REQ-05). Used by the site preview and submit, the Voucher Request
 * trigger guard (D-09) and the approval re-check (D-10). Bulk-safe: data for many employees is loaded once.
 */
public without sharing class CertHubEligibilityService {
    public static final Set<String> COUNTED_STATUSES = new Set<String>{
        'Approved', 'Voucher Assigned', 'Exam Scheduled', 'Completed', 'Voucher Expired (Unused)'
    };
    public static final Set<String> OPEN_STATUSES = new Set<String>{
        'Submitted', 'Approved', 'Voucher Assigned', 'Exam Scheduled'
    };

    public class Rule {
        public String id;
        public String label;
        public Boolean passed;
        public String message;
        public Rule(String id, String label, Boolean passed, String message) {
            this.id = id;
            this.label = label;
            this.passed = passed;
            this.message = message;
        }
    }

    public class Result {
        public Boolean eligible = true;
        public List<Rule> rules = new List<Rule>();
        /** Share the company pays (Full, 75%, 50%, 25%); null when no voucher is in stock (non-interns). */
        public String voucherType;
        public Boolean voucherInStock = false;
        public Integer companyPct;
        public Integer employeePct;
        public Decimal estimatedCost = 0;
        /** null with voucherType when no voucher is in stock: the purchased voucher sets the split. */
        public Decimal companyShare = 0;
        public Decimal employeeShare = 0;
        public Boolean salaryDeduction = false;
        public Decimal deductionAmount = 0;
        public Boolean declarationRequired = false;
        public String declarationText;
        public String declarationVersion;
        public String financialYear;
        public Integer countedThisFy = 0;

        public void add(Rule r) {
            rules.add(r);
            if (!r.passed) {
                eligible = false;
            }
        }

        public List<Rule> failed() {
            List<Rule> out = new List<Rule>();
            for (Rule r : rules) {
                if (!r.passed) {
                    out.add(r);
                }
            }
            return out;
        }

        public String failedText() {
            List<String> parts = new List<String>();
            for (Rule r : failed()) {
                parts.add(r.message);
            }
            return String.join(parts, ' ');
        }
    }

    /** Preloaded data for a set of employees. */
    public class Context {
        public Map<Id, List<Employee_Certification__c>> certsByEmployee = new Map<Id, List<Employee_Certification__c>>();
        public Map<Id, List<Voucher_Request__c>> requestsByEmployee = new Map<Id, List<Voucher_Request__c>>();
        /** Soonest-expiring Available voucher per certification (absent key = nothing in stock). */
        public Map<Id, Exam_Voucher__c> stockByCert = new Map<Id, Exam_Voucher__c>();
        public Set<Id> stockLoaded = new Set<Id>();
    }

    /**
     * The voucher that would be used for each certification: Available, Expiry_Date__c after today, in the same
     * order as assignment (Expiry_Date__c ASC, Name ASC). One query for all certifications not loaded yet.
     */
    public static void loadStock(Context ctx, Set<Id> certIds) {
        Set<Id> todo = new Set<Id>();
        for (Id cid : certIds) {
            if (cid != null && !ctx.stockLoaded.contains(cid)) {
                todo.add(cid);
            }
        }
        if (todo.isEmpty()) {
            return;
        }
        Date today = Date.today();
        for (Exam_Voucher__c v : [
            SELECT Id, Name, Certification__c, Voucher_Type__c, Expiry_Date__c
            FROM Exam_Voucher__c
            WHERE Certification__c IN :todo AND Status__c = 'Available' AND Expiry_Date__c > :today
                AND Voucher_Type__c != NULL
            ORDER BY Expiry_Date__c ASC, Name ASC
        ]) {
            if (!ctx.stockByCert.containsKey(v.Certification__c)) {
                ctx.stockByCert.put(v.Certification__c, v);
            }
        }
        ctx.stockLoaded.addAll(todo);
    }

    public static Context loadContext(Set<Id> contactIds) {
        Context ctx = new Context();
        for (Id cid : contactIds) {
            ctx.certsByEmployee.put(cid, new List<Employee_Certification__c>());
            ctx.requestsByEmployee.put(cid, new List<Voucher_Request__c>());
        }
        for (Employee_Certification__c ec : [
            SELECT Id, Employee__c, Certification__c, Status__c, Expiry_Date__c
            FROM Employee_Certification__c
            WHERE Employee__c IN :contactIds AND Status__c = 'Passed'
        ]) {
            ctx.certsByEmployee.get(ec.Employee__c).add(ec);
        }
        for (Voucher_Request__c r : [
            SELECT Id, Name, Employee__c, Certification__c, Status__c, Financial_Year__c, Scheduled_Exam_Date__c
            FROM Voucher_Request__c
            WHERE Employee__c IN :contactIds
        ]) {
            ctx.requestsByEmployee.get(r.Employee__c).add(r);
        }
        return ctx;
    }

    public static Contact loadEmployee(Id contactId, Boolean lockRow) {
        List<Contact> cs;
        if (lockRow) {
            cs = [
                SELECT Id, FirstName, LastName, Name, Company_Email__c, Department__c, Employment_Type__c,
                    Date_of_Joining__c, Coordinator__c, Is_Active__c, Linked_User__c, RecordType.DeveloperName
                FROM Contact WHERE Id = :contactId LIMIT 1 FOR UPDATE
            ];
        } else {
            cs = [
                SELECT Id, FirstName, LastName, Name, Company_Email__c, Department__c, Employment_Type__c,
                    Date_of_Joining__c, Coordinator__c, Is_Active__c, Linked_User__c, RecordType.DeveloperName
                FROM Contact WHERE Id = :contactId LIMIT 1
            ];
        }
        return cs.isEmpty() ? null : cs[0];
    }

    public static Map<Id, Contact> loadEmployees(Set<Id> contactIds) {
        return new Map<Id, Contact>([
            SELECT Id, FirstName, LastName, Name, Company_Email__c, Department__c, Employment_Type__c,
                Date_of_Joining__c, Coordinator__c, Is_Active__c, Linked_User__c, RecordType.DeveloperName
            FROM Contact WHERE Id IN :contactIds
        ]);
    }

    public static Map<Id, Certification__c> loadCertifications(Set<Id> certIds) {
        return new Map<Id, Certification__c>([
            SELECT Id, Name, Vendor__c, Product_Family__c, Level__c, Cost__c, Validity_Months__c, Is_Active__c,
                Prerequisite__c, Prerequisite__r.Name, Next_Certification__c, Exam_Link__c, Description__c,
                Maintenance_Required__c
            FROM Certification__c WHERE Id IN :certIds
        ]);
    }

    /** Single-employee convenience used by the site. */
    public static Result evaluate(Contact emp, Certification__c cert, Date requestDate, Id excludeRequestId) {
        Context ctx = loadContext(new Set<Id>{ emp.Id });
        return evaluate(emp, cert, requestDate, excludeRequestId, ctx);
    }

    public static Result evaluate(Contact emp, Certification__c cert, Date requestDate, Id excludeRequestId, Context ctx) {
        Result res = new Result();
        Date today = requestDate == null ? Date.today() : requestDate;
        String fy = CertHubSettings.financialYear(today);
        res.financialYear = fy;

        // Active employee with a Coordinator (EMP-04, EMP-05)
        if (emp.Is_Active__c != true) {
            res.add(new Rule('EMP-04', 'Active employee with a Coordinator', false,
                'Access (EMP-04): your access is not active. Contact your Coordinator.'));
        } else if (emp.Coordinator__c == null) {
            res.add(new Rule('EMP-05', 'Active employee with a Coordinator', false,
                'Manager (EMP-05): your manager is not set. Please contact HR.'));
        } else {
            res.add(new Rule('EMP-05', 'Active employee with a Coordinator', true, null));
        }

        // Certification available (SITE-04)
        if (cert == null || cert.Is_Active__c != true) {
            res.add(new Rule('SITE-04', 'Certification is in the active catalog', false,
                'Catalog (SITE-04): this certification is not available for requests.'));
        }

        List<Employee_Certification__c> passed = validPassed(ctx.certsByEmployee.get(emp.Id), today);

        if (cert != null) {
            res.add(notAlreadyCertified(cert, passed));
        }

        // Employment rules
        if (emp.Employment_Type__c == 'Intern') {
            res.add(new Rule('ELG-01', 'Interns are eligible (no tenure rule)', true, null));
        } else {
            Integer tenure = CertHubSettings.tenureMonths();
            if (emp.Date_of_Joining__c == null) {
                res.add(new Rule('ELG-02', tenure + ' months of service', false,
                    'Service (ELG-02): your date of joining is missing. Please contact HR.'));
            } else {
                Date eligibleFrom = emp.Date_of_Joining__c.addMonths(tenure);
                Boolean ok = eligibleFrom <= today;
                res.add(new Rule('ELG-02', tenure + ' months of service (joined ' + CertHubUtil.fmt(emp.Date_of_Joining__c) + ')', ok,
                    ok ? null : 'Service (ELG-02): you need ' + tenure + ' months of service. You joined on ' +
                        CertHubUtil.fmt(emp.Date_of_Joining__c) + ', so you can request from ' + CertHubUtil.fmt(eligibleFrom) + '.'));
            }
            Boolean hasPassed = !passed.isEmpty();
            res.add(new Rule('ELG-02', 'At least one passed certification', hasPassed,
                hasPassed ? null : 'Prior certification (ELG-02): you need at least one passed certification. ' +
                    'Add an older certification under My Certifications if you have one.'));
        }

        // Duplicate open request (REQ-04)
        Voucher_Request__c openDup = null;
        Integer counted = 0;
        Boolean resultOverdue = false;
        for (Voucher_Request__c r : ctx.requestsByEmployee.get(emp.Id)) {
            if (r.Id == excludeRequestId) {
                continue;
            }
            if (cert != null && r.Certification__c == cert.Id && OPEN_STATUSES.contains(r.Status__c)) {
                openDup = r;
            }
            if (r.Financial_Year__c == fy && COUNTED_STATUSES.contains(r.Status__c)) {
                counted++;
            }
            if (r.Status__c == 'Exam Scheduled' && r.Scheduled_Exam_Date__c != null && r.Scheduled_Exam_Date__c.addDays(7) <= today) {
                resultOverdue = true;
            }
        }
        res.countedThisFy = counted;
        res.add(new Rule('REQ-04', 'No open request for this certification', openDup == null,
            openDup == null ? null : 'Open request (REQ-04): you already have request ' + openDup.Name + ' for this certification.'));

        // Yearly limit (ELG-03)
        Integer limitFy = CertHubSettings.vouchersPerFy();
        Boolean underLimit = counted < limitFy;
        res.add(new Rule('ELG-03', 'FY ' + fy + ' voucher not yet used', underLimit,
            underLimit ? null : 'Yearly limit (ELG-03): you have already used your voucher for FY ' + fy + '.'));

        // Prerequisite (REQ-03)
        if (cert != null && cert.Prerequisite__c != null) {
            Boolean hasPre = false;
            for (Employee_Certification__c ec : passed) {
                if (ec.Certification__c == cert.Prerequisite__c) {
                    hasPre = true;
                }
            }
            String preName = cert.Prerequisite__r != null ? cert.Prerequisite__r.Name : 'the prerequisite';
            res.add(new Rule('REQ-03', 'Prerequisite ' + preName, hasPre,
                hasPre ? null : 'Prerequisite (REQ-03): you need ' + preName + ' before requesting this certification.'));
        } else {
            res.add(new Rule('REQ-03', 'No prerequisite needed', true, null));
        }

        // Optional soft rule (SDD 8.8)
        if (CertHubSettings.blockIfResultOverdue() && resultOverdue) {
            res.add(new Rule('RES-01', 'No overdue exam result', false,
                'Overdue result: please record the result of your last exam first.'));
        }

        if (cert != null && emp.Employment_Type__c != 'Intern') {
            loadStock(ctx, new Set<Id>{ cert.Id });
        }
        applyMoney(res, emp, cert, cert == null ? null : ctx.stockByCert.get(cert.Id));
        return res;
    }

    public static final String DECLARATION_FULL = 'The company pays the full cost of this voucher. If I do not take the exam ' +
        'before the voucher expires, the voucher still counts as my voucher for this financial year.';

    /**
     * Voucher type, cost, shares, salary deduction and declaration (ELG-01, ELG-04, REQ-07).
     * Interns: always Full, full cost deducted from salary. Everyone else: the split configured on the voucher
     * in stock (stockVoucher); with nothing in stock the type and shares stay blank until a voucher is bought.
     */
    public static void applyMoney(Result res, Contact emp, Certification__c cert, Exam_Voucher__c stockVoucher) {
        Decimal cost = (cert == null || cert.Cost__c == null) ? 0 : cert.Cost__c;
        res.estimatedCost = cost;
        res.declarationVersion = CertHubSettings.declarationVersion();
        res.declarationRequired = true;
        if (emp.Employment_Type__c == 'Intern') {
            res.voucherType = CertHubSettings.voucherTypeFor('Intern');
            res.voucherInStock = stockVoucher != null;
            setSplit(res, cost, 100);
            res.salaryDeduction = true;
            res.deductionAmount = cost;
            res.declarationText = CertHubSettings.declarationTextIntern();
            return;
        }
        Integer pct = stockVoucher == null ? null : CertHubSettings.companyPct(stockVoucher.Voucher_Type__c);
        if (pct == null) {
            res.voucherType = null;
            res.voucherInStock = false;
            res.companyPct = null;
            res.employeePct = null;
            res.companyShare = null;
            res.employeeShare = null;
            res.declarationText = 'The voucher your Coordinator buys sets your share of the exam cost. ' +
                CertHubSettings.declarationTextShare();
            return;
        }
        res.voucherType = stockVoucher.Voucher_Type__c;
        res.voucherInStock = true;
        setSplit(res, cost, pct);
        res.declarationText = res.employeeShare > 0
            ? 'Your share of the exam cost is ' + CertHubUtil.money(res.employeeShare) + ' (' + res.employeePct + '%). ' +
                CertHubSettings.declarationTextShare()
            : DECLARATION_FULL;
    }

    /** Company share = cost x pct (rounded to paise); the employee pays the rest. */
    public static void setSplit(Result res, Decimal cost, Integer companyPct) {
        res.companyPct = companyPct;
        res.employeePct = 100 - companyPct;
        res.companyShare = (cost * companyPct / 100).setScale(2, RoundingMode.HALF_UP);
        res.employeeShare = cost - res.companyShare;
    }

    /**
     * Sets a request's type and shares from the voucher actually assigned (it may differ from the snapshot taken
     * at submit). Interns keep Full with the salary deduction.
     */
    public static void applyAssignedVoucher(Voucher_Request__c r, Exam_Voucher__c v, Decimal cost) {
        Decimal c = cost == null ? 0 : cost;
        if (r.Employment_Type__c == 'Intern' || r.Salary_Deduction_Applicable__c == true) {
            r.Voucher_Type__c = CertHubSettings.VOUCHER_FULL;
            r.Company_Share__c = c;
            r.Employee_Share__c = 0;
            r.Employee_Share_Status__c = 'Not applicable';
            return;
        }
        Integer pct = CertHubSettings.companyPct(v.Voucher_Type__c);
        if (pct == null) {
            throw CertHubException.of('VALIDATION', v.Name + ' has no voucher type. Set Voucher Type on the voucher first.');
        }
        r.Voucher_Type__c = v.Voucher_Type__c;
        r.Company_Share__c = (c * pct / 100).setScale(2, RoundingMode.HALF_UP);
        r.Employee_Share__c = c - r.Company_Share__c;
        r.Employee_Share_Status__c = r.Employee_Share__c > 0 ? 'Pending' : 'Not applicable';
    }

    /** Copies eligibility results and snapshots onto a request (used by the site and the trigger). */
    public static void stamp(Voucher_Request__c r, Contact emp, Result res) {
        r.Department__c = emp.Department__c;
        r.Employment_Type__c = emp.Employment_Type__c;
        r.Financial_Year__c = res.financialYear;
        r.Voucher_Type__c = res.voucherType;
        r.Estimated_Cost__c = res.estimatedCost;
        r.Company_Share__c = res.companyShare;
        r.Employee_Share__c = res.employeeShare;
        r.Salary_Deduction_Applicable__c = res.salaryDeduction;
        r.Deduction_Amount__c = res.salaryDeduction ? res.deductionAmount : null;
        if (res.salaryDeduction && r.Deduction_Status__c == null) {
            r.Deduction_Status__c = 'Pending';
        }
        r.Employee_Share_Status__c = (res.employeeShare != null && res.employeeShare > 0) ? 'Pending' : 'Not applicable';
    }

    /** Approver for a new request: the Coordinator, or the Backup Approver for the Coordinator's own request (D-04). */
    public static Id approverFor(Contact emp) {
        Id coordinator = emp.Coordinator__c;
        if (emp.Linked_User__c != null && emp.Linked_User__c == coordinator) {
            Id backup = CertHubSettings.backupApproverId();
            if (backup != null && backup != coordinator) {
                return backup;
            }
        }
        return coordinator;
    }

    /**
     * CERT-06, not already certified: a valid Passed record (see validPassed) for this certification blocks a request.
     * Failed, Expired or Planned records do not. Used by evaluate and by the approval re-check (D-10).
     */
    public static Rule notAlreadyCertified(Certification__c cert, List<Employee_Certification__c> validPassedCerts) {
        Boolean holds = false;
        for (Employee_Certification__c ec : validPassedCerts) {
            if (ec.Certification__c == cert.Id) {
                holds = true;
            }
        }
        return new Rule('CERT-06', 'Not already certified', !holds,
            holds ? 'You already hold ' + cert.Name + '. Use Record maintenance on My certifications to keep it valid.' : null);
    }

    /** Passed and not past expiry: an expired certification does not count (Open Decision #8). */
    public static List<Employee_Certification__c> validPassed(List<Employee_Certification__c> certs, Date today) {
        List<Employee_Certification__c> out = new List<Employee_Certification__c>();
        if (certs == null) {
            return out;
        }
        for (Employee_Certification__c ec : certs) {
            if (ec.Status__c == 'Passed' && (ec.Expiry_Date__c == null || ec.Expiry_Date__c >= today)) {
                out.add(ec);
            }
        }
        return out;
    }
}
