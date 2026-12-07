#!/bin/bash
# Load test with ApacheBench (ab ships with macOS).
#
#   loadtest/run.sh [concurrency] [seconds] [url]
#
# Defaults: 100 concurrent requests for 15 minutes against the site_url output
# of infra/. Every request looks up a domain, so every request reaches MySQL.
# Keep-alive (-k) stops the client running out of local ports; the load balancer
# still spreads requests across the web servers.
set -euo pipefail

concurrency=${1:-100}
seconds=${2:-900}
url=${3:-$(terraform -chdir="$(dirname "$0")/../infra" output -raw site_url)}
target="$url/?domain=mask.icloud.com"

echo "ab: $concurrency concurrent for ${seconds}s -> $target"
echo "started $(date -u +%FT%TZ)"
# -n is a ceiling only; -t ends the run. -s: per-request timeout. -r: keep going on errors.
ab -k -r -c "$concurrency" -t "$seconds" -n 100000000 -s 30 "$target"
echo "finished $(date -u +%FT%TZ)"
