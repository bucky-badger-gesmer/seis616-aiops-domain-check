#!/bin/bash
# Load test with ApacheBench (ab), run from inside us-east-1 by the CodeBuild
# project domain-check-loadtest (infra/loadtest.tf), then print ab's results.
#
#   loadtest/run.sh [processes] [concurrency] [seconds]
#
# Defaults: 4 ab processes x 200 concurrent requests for 15 minutes against
# /?domain=mask.icloud.com. Every request looks up a domain, so every request
# reaches MySQL. Uses the current AWS credentials (AWS_PROFILE).
set -euo pipefail

project=domain-check-loadtest
overrides=$(printf '[{"name":"PROCESSES","value":"%s"},{"name":"CONCURRENCY","value":"%s"},{"name":"DURATION","value":"%s"}]' \
  "${1:-4}" "${2:-200}" "${3:-900}")

build=$(aws codebuild start-build --project-name "$project" \
  --environment-variables-override "$overrides" --query build.id --output text)
echo "started $build at $(date +%H:%M:%S)"
echo "progress: https://console.aws.amazon.com/codesuite/codebuild/projects/$project/history"

while :; do
  status=$(aws codebuild batch-get-builds --ids "$build" --query 'builds[0].buildStatus' --output text)
  [ "$status" != IN_PROGRESS ] && break
  sleep 30
done
echo "finished $(date +%H:%M:%S): $status"

stream=$(aws codebuild batch-get-builds --ids "$build" --query 'builds[0].logs.streamName' --output text)
aws logs get-log-events --log-group-name "/aws/codebuild/$project" --log-stream-name "$stream" \
  --query 'events[].message' --output text | tr '\t' '\n' | grep -E '^(ab:|started|finished|\[ab )' || true
[ "$status" = SUCCEEDED ]
