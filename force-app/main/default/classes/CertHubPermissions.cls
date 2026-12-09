/**
 * Custom permission checks (CertHub_Manage, CertHub_Admin). Tests can override the result so they do not
 * need extra users (a Developer Edition org has very few Salesforce licences).
 */
public without sharing class CertHubPermissions {
    @TestVisible
    private static Map<String, Boolean> overrides = new Map<String, Boolean>();

    public static Boolean has(String customPermission) {
        if (overrides.containsKey(customPermission)) {
            return overrides.get(customPermission);
        }
        return FeatureManagement.checkPermission(customPermission);
    }
}
