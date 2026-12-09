#!/usr/bin/env bash
# Certification Hub - deploy in three stages. Usage: ./scripts/sh/deploy.sh <org-alias> [validate]
set -euo pipefail
ORG="${1:?Usage: deploy.sh <org-alias> [validate]}"
MODE="${2:-deploy}"
TESTS="CertHubAuthServiceTest CertHubEligibilityServiceTest CertHubRequestServiceTest CertHubVoucherServiceTest \
CertHubFlowActionsTest CertHubSiteControllerTest EmployeeCertificationTriggerTest CertHubDailyJobTest \
CertHubHomeControllerTest CertHubUtilTest"
TEST_ARGS=""
for t in $TESTS; do TEST_ARGS="$TEST_ARGS --tests $t"; done

if [ "$MODE" = "validate" ]; then
  echo "== Validating core (check-only, runs CertHub tests)"
  sf project deploy validate --source-dir force-app --target-org "$ORG" --test-level RunSpecifiedTests $TEST_ARGS --wait 30
  exit 0
fi

echo "== 1/3 Core: data model, Apex, LWC, Visualforce, flows, emails"
sf project deploy start --source-dir force-app --target-org "$ORG" --test-level RunSpecifiedTests $TEST_ARGS --wait 30

echo "== 2/3 UI: app, home page, path, permission sets"
sf project deploy start --source-dir force-app-ui --target-org "$ORG" --wait 20

echo "== 3/3 Reports and dashboard"
sf project deploy start --source-dir force-app-reports --target-org "$ORG" --wait 20

echo "== Assign permission sets to the running user (Admin)"
sf org assign permset --name CertHub_Admin --name CertHub_Console_Access --target-org "$ORG" || true

echo "Done. Now follow README section 'Manual steps after deployment'."
