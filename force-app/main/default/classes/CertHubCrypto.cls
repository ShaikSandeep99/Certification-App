/**
 * Hashing and secure random helpers. Secrets (OTP, session token, voucher code) are only ever
 * stored as SHA-256 hashes and are never logged.
 */
public without sharing class CertHubCrypto {
    public static String sha256Hex(String value) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(value == null ? '' : value)));
    }

    /** 256-bit random value as 64 hex characters (session token). */
    public static String randomToken() {
        return EncodingUtil.convertToHex(Crypto.generateAesKey(256));
    }

    /** Random numeric code of the given length (for example a 6-digit OTP). */
    public static String randomDigits(Integer length) {
        String out = '';
        while (out.length() < length) {
            Integer n = Math.abs(Math.mod(Crypto.getRandomInteger(), 10));
            out += String.valueOf(n);
        }
        return out;
    }

    /** Comparison that takes the same time whether or not the strings match early. */
    public static Boolean safeEquals(String a, String b) {
        if (a == null || b == null || a.length() != b.length()) {
            return false;
        }
        Integer diff = 0;
        for (Integer i = 0; i < a.length(); i++) {
            diff |= (a.charAt(i) ^ b.charAt(i));
        }
        return diff == 0;
    }
}
