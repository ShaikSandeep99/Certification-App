/** Small formatting helpers shared by the site, emails and flows. */
public without sharing class CertHubUtil {
    private static final List<String> MONTHS = new List<String>{
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    };

    /** 07 Dec 2026 */
    public static String fmt(Date d) {
        if (d == null) {
            return '';
        }
        return String.valueOf(d.day()).leftPad(2, '0') + ' ' + MONTHS[d.month() - 1] + ' ' + d.year();
    }

    /** 07 Dec 2026, 10:14 (in the running user's time zone) */
    public static String fmt(Datetime dt) {
        if (dt == null) {
            return '';
        }
        return fmt(dt.date()) + ', ' + dt.format('HH:mm');
    }

    /** INR 12,345.00 */
    public static String money(Decimal amount) {
        if (amount == null) {
            return '';
        }
        Decimal v = amount.setScale(2, RoundingMode.HALF_UP);
        Boolean negative = v < 0;
        v = v.abs();
        String whole = String.valueOf(v.longValue());
        Integer cents = ((v - v.longValue()) * 100).setScale(0, RoundingMode.HALF_UP).intValue();
        String grouped = '';
        while (whole.length() > 3) {
            grouped = ',' + whole.right(3) + grouped;
            whole = whole.left(whole.length() - 3);
        }
        grouped = whole + grouped;
        return (negative ? '-' : '') + 'INR ' + grouped + '.' + String.valueOf(cents).leftPad(2, '0');
    }

    /** Parses yyyy-MM-dd from the site; returns null when blank or invalid. */
    public static Date parseDate(String s) {
        if (String.isBlank(s)) {
            return null;
        }
        try {
            return Date.valueOf(s.trim().left(10));
        } catch (Exception e) {
            return null;
        }
    }

    public static String iso(Date d) {
        return d == null ? null : String.valueOf(d);
    }

    /** Parses an 18 or 15 character Id; returns null when invalid. */
    public static Id toId(String s) {
        if (String.isBlank(s)) {
            return null;
        }
        try {
            return Id.valueOf(s.trim());
        } catch (Exception e) {
            return null;
        }
    }

    public static String htmlEscape(String s) {
        return s == null ? '' : s.escapeHtml4();
    }

    public static String truncate(String s, Integer max) {
        if (s == null) {
            return null;
        }
        return s.length() > max ? s.left(max) : s;
    }

    public static Boolean isValidEmail(String s) {
        if (String.isBlank(s) || s.length() > 80) {
            return false;
        }
        return Pattern.matches('^[A-Za-z0-9._%+\'-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$', s.trim());
    }
}
