#!/usr/bin/env bash
# Install the Terraform version in $TF_VERSION into CodeBuild, after checking
# the download against HashiCorp's published SHA-256 checksums.
set -euo pipefail

version="${TF_VERSION:?TF_VERSION is not set}"
zip="terraform_${version}_linux_amd64.zip"
base="https://releases.hashicorp.com/terraform/${version}"

cd "$(mktemp -d)"
curl -sSfLO "${base}/${zip}"
curl -sSfLO "${base}/terraform_${version}_SHA256SUMS"
grep " ${zip}\$" "terraform_${version}_SHA256SUMS" | sha256sum -c -
unzip -oq "${zip}" -d /usr/local/bin
terraform version
