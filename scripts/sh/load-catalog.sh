#!/usr/bin/env bash
# Loads the sample certification catalog (upsert on Exam_Code__c), then links prerequisites.
# Usage: ./scripts/sh/load-catalog.sh <org-alias>
set -euo pipefail
ORG="${1:?Usage: load-catalog.sh <org-alias>}"
sf data upsert bulk --sobject Certification__c --file data/certification_catalog.csv --external-id Exam_Code__c --target-org "$ORG" --wait 10
sf data upsert bulk --sobject Certification__c --file data/certification_prerequisites.csv --external-id Exam_Code__c --target-org "$ORG" --wait 10
echo "Catalog loaded. Set Cost__c (INR) and Exam_Link__c on each certification."
