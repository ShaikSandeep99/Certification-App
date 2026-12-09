/**
 * Business exception with a short code the site and flows can act on.
 * Codes: SESSION (sign in again), NOT_FOUND, NOT_ALLOWED, VALIDATION, ERROR.
 */
public class CertHubException extends Exception {
    public String code = 'VALIDATION';

    public static CertHubException of(String code, String message) {
        CertHubException e = new CertHubException(message);
        e.code = code;
        return e;
    }

    public static CertHubException session() {
        return of('SESSION', 'Your session has ended. Please sign in again.');
    }

    public static CertHubException notFound() {
        return of('NOT_FOUND', 'We could not find that record.');
    }
}
