#!/usr/bin/env bash

# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# shellcheck disable=SC2016 # The jq programs use jq's own $variables.
set +x
set -euo pipefail

fail() {
  echo "##vso[task.logissue type=error]$*"
  exit 1
}
# Azure Pipelines renders boolean parameters as True/False. Normalize
# them to the literals true/false; anything else stops the check.
export POOL_EXPECTS_NO_IDENTITY="${POOL_EXPECTS_NO_IDENTITY:-}"
export POOL_EXPECTS_NO_IDENTITY="${POOL_EXPECTS_NO_IDENTITY,,}"
export REPORT_AGENT_IDENTITY="${REPORT_AGENT_IDENTITY:-}"
export REPORT_AGENT_IDENTITY="${REPORT_AGENT_IDENTITY,,}"
for flag in "${POOL_EXPECTS_NO_IDENTITY}" "${REPORT_AGENT_IDENTITY}"; do
  if [[ "${flag}" != "true" && "${flag}" != "false" ]]; then
    fail "poolExpectsNoIdentity and reportAgentIdentity must be true or false."
  fi
done
uuid_re='^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'

if [[ "${REPORT_AGENT_IDENTITY}" != "true" && "${POOL_EXPECTS_NO_IDENTITY}" != "true" ]] \
  && ! { [[ "${EXPECTED_TENANT_ID:-}" =~ ${uuid_re} ]] && [[ "${EXPECTED_PRINCIPAL_ID:-}" =~ ${uuid_re} ]]; }; then
  fail "Set TygerPoolPlatformTenantId and TygerPoolPlatformPrincipalId in the variable group tyger-pool-identity from the verified platform identity."
fi

url='http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://management.azure.com/'
curl_rc=0
response="$(curl -q --noproxy '*' -sS --connect-timeout 5 --max-time 10 -H 'Metadata: true' \
  -w '\n%{http_code}' "${url}" 2>/dev/null)" || curl_rc=$?
status="${response##*$'\n'}"
if (( curl_rc != 0 )) || ! [[ "${status}" =~ ^[0-9]{3}$ ]]; then
  response=""
  fail "Instance metadata gave no usable response (curl exit ${curl_rc}); can't check the agent's identity."
fi
echo "Instance metadata: HTTP ${status}"

# Shared jq definitions. Input: the response body, a newline, then the
# HTTP status.
prelude='
  def uuid: strings | ascii_downcase | select(test("\\A[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\\z"));
  def b64json:
    gsub("-"; "+") | gsub("_"; "/")
    | . + ("=" * ((4 - length % 4) % 4)) | @base64d | fromjson | objects;
  def claims:
    strings | split(".")
    | select(length == 3 and all(.[];
        test("\\A[A-Za-z0-9_-]+\\z") and (length % 4 != 1)))
    | . as $parts | ($parts[0] | b64json) as $header | $parts[1] | b64json;
  def mirid_subscription:
    strings | capture("\\A/subscriptions/(?<s>[^/]+)/"; "i") | .s | uuid;
  (env.TYGER_DEV_SUBSCRIPTION_ID | uuid) as $dev
  | (env.TYGER_TEST_TENANT_ID | uuid) as $test
  | split("\n") | .[-1] as $status | (.[0:-1] | join("\n") | fromjson) as $body
'

if [[ "${REPORT_AGENT_IDENTITY}" == "true" ]]; then
  report=""
  if [[ "${status}" == "200" ]]; then
    report="$(printf '%s' "${response}" | jq -e -r -R -s "${prelude}"'
      | $body.access_token | claims
      | (.tid | uuid) as $tid | (.oid | uuid) as $oid
      | "tid=\($tid) oid=\($oid)"' 2>/dev/null)" || report=""
  fi
  response=""
  if [[ -n "${report}" ]]; then
    echo "Agent default identity: ${report}"
  else
    echo "No identity to report (HTTP ${status}, or the token couldn't be read)."
  fi
  fail "reportAgentIdentity is set: report mode always fails the run."
fi

if printf '%s' "${response}" | jq -e -R -s "${prelude}"'
    | if $status == "400" then
        env.POOL_EXPECTS_NO_IDENTITY == "true"
        and $body.error == "invalid_request" and $body.error_description == "Identity not found"
      elif $status == "200" then
        (env.EXPECTED_TENANT_ID | uuid) as $want_tid
        | (env.EXPECTED_PRINCIPAL_ID | uuid) as $want_oid
        | $body.access_token | claims
        | (.tid | uuid) as $tid | (.oid | uuid) as $oid
        | (.xms_mirid | mirid_subscription) as $sub
        | env.POOL_EXPECTS_NO_IDENTITY == "false"
          and $tid == $want_tid and $oid == $want_oid and $tid != $test and $sub != $dev
      else false end' >/dev/null 2>&1; then
  response=""
  if [[ "${status}" == "200" ]]; then
    echo "The agent's default managed identity matches the pool configuration."
  else
    echo "Instance metadata reports no identity, as the pool configuration expects."
  fi
else
  response=""
  fail "The agent's default managed identity doesn't match the pool configuration, or the metadata response was inconclusive (HTTP ${status})."
fi
