/**
 * Proof upload from the site (SITE-08, SDD 7.5). The browser sends the file as base64 through
 * JavaScript remoting. Checks: size against Max_Upload_MB, extension PDF/JPG/PNG, and that the first
 * bytes match the type. Files are linked to the employee certification record only and are never
 * visible to the guest user.
 */
public without sharing class CertHubFileService {
    private static final Map<String, List<String>> SIGNATURES = new Map<String, List<String>>{
        'pdf' => new List<String>{ '25504446' },
        'png' => new List<String>{ '89504e47' },
        'jpg' => new List<String>{ 'ffd8ff' },
        'jpeg' => new List<String>{ 'ffd8ff' }
    };

    public static String uploadProof(Id contactId, Id recordId, String fileName, String base64Data) {
        Employee_Certification__c ec = CertHubCertificationService.ownedRecord(contactId, recordId);
        if (ec.Verified__c == true) {
            throw CertHubException.of('NOT_ALLOWED', CertHubCertificationService.VERIFIED_LOCKED);
        }
        if (String.isBlank(fileName) || String.isBlank(base64Data)) {
            throw CertHubException.of('VALIDATION', 'Choose a file to upload.');
        }
        String data = base64Data.contains(',') ? base64Data.substringAfter(',') : base64Data;
        String name = fileName.trim().replaceAll('[\\\\/:*?"<>|]', '_');
        String ext = name.contains('.') ? name.substringAfterLast('.').toLowerCase() : '';
        if (!SIGNATURES.containsKey(ext)) {
            throw CertHubException.of('VALIDATION', 'Only PDF, JPG or PNG files can be uploaded.');
        }
        Decimal maxMb = CertHubSettings.maxUploadMb();
        Long maxBytes = (maxMb * 1024 * 1024).longValue();
        // base64 is about 4/3 of the file size; reject early before decoding
        if ((Long) data.length() * 3 / 4 > maxBytes + 4) {
            throw CertHubException.of('VALIDATION', 'Only PDF, JPG or PNG files up to ' + maxMb + ' MB can be uploaded.');
        }
        String head = EncodingUtil.convertToHex(EncodingUtil.base64Decode(data.left(12))).toLowerCase();
        Boolean signatureOk = false;
        for (String sig : SIGNATURES.get(ext)) {
            if (head.startsWith(sig)) {
                signatureOk = true;
            }
        }
        if (!signatureOk) {
            throw CertHubException.of('VALIDATION', 'The file content does not match its type. Upload a real PDF, JPG or PNG.');
        }
        Blob body = EncodingUtil.base64Decode(data);
        data = null;
        if (body.size() > maxBytes) {
            throw CertHubException.of('VALIDATION', 'Only PDF, JPG or PNG files up to ' + maxMb + ' MB can be uploaded.');
        }
        ContentVersion cv = new ContentVersion(
            Title = CertHubUtil.truncate(name.substringBeforeLast('.'), 255),
            PathOnClient = CertHubUtil.truncate(name, 255),
            VersionData = body,
            FirstPublishLocationId = ec.Id,
            OwnerId = CertHubSessionUtil.ownerFor(contactId)
        );
        insert cv;
        ec.Proof_File_Name__c = CertHubUtil.truncate(name, 255); // unverified here, so the Coordinator verifies it (CERT-04)
        update ec;
        return ec.Proof_File_Name__c;
    }
}
