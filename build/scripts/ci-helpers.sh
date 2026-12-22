#!/usr/bin/env bash

# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# Shell functions shared by the Azure Pipelines definitions in build/.
# Source this file from a pipeline step, from the repository root:
#
#   source build/scripts/ci-helpers.sh
#
# Sourcing this file defines functions only. Capture ci_signed_blob_url in a
# variable; never log its output. Call these helpers under set -euo pipefail
# or check their return status.

ci_error() {
  echo "##vso[task.logissue type=error]$*"
}

ci_warning() {
  echo "##vso[task.logissue type=warning]$*"
}

# ci_render_config FILE
# Renders this job's Tyger environment configuration once, into FILE, and
# checks that it targets the environment the job was set up for. Later
# commands read FILE; they never render the configuration again.
ci_render_config() {
  local file="$1" private="${TYGER_USE_PRIVATE_LINK:-false}" json
  if [[ -z "${TYGER_ENVIRONMENT_NAME:-}" ]]; then
    ci_error "TYGER_ENVIRONMENT_NAME isn't set."
    return 1
  fi
  if [[ "${private}" != "true" && "${private}" != "false" ]]; then
    ci_error "TYGER_USE_PRIVATE_LINK must be true or false."
    return 1
  fi

  scripts/get-config.sh >"${file}" || return 1
  json="$(yq -o=json '.' "${file}")" || return 1
  if ! jq -e --arg env "${TYGER_ENVIRONMENT_NAME}" --argjson private "${private}" \
    --arg tag "${EXPLICIT_IMAGE_TAG:-}" '
      .kind == "azureCloud"
      and .environmentName == $env
      and .cloud.resourceGroup == $env
      and .cloud.privateNetworking == $private
      and (.organizations | length) > 0
      and ($tag == "" or all(.organizations[]; .api.helm.tyger.values.image | endswith(":" + $tag)))
    ' <<<"${json}" >/dev/null; then
    ci_error "The rendered configuration doesn't match this job" \
      "(environment ${TYGER_ENVIRONMENT_NAME}, private network ${private}, image tag ${EXPLICIT_IMAGE_TAG:-unset})."
    return 1
  fi
  echo "Configuration rendered for ${TYGER_ENVIRONMENT_NAME} (private network: ${private})."
}

# ci_require_image_tag
# Rejects a missing image tag or an architecture suffix without a base tag.
ci_require_image_tag() {
  if [[ -z "${EXPLICIT_IMAGE_TAG:-}" || "${EXPLICIT_IMAGE_TAG}" == "-amd64" ]]; then
    ci_error "No image tag from the Build stage."
    return 1
  fi
}

# ci_check_clusters_idle FILE [ALLOW_MISSING]
# Before deploying: neither any cluster in the configuration nor any of its
# node pools may have an Azure operation in progress (which would mean another
# writer is active). Every cluster must exist, unless ALLOW_MISSING is "true"
# and Azure reports the cluster or its resource group as not found; the deploy
# then creates it. Any other error stops the deploy. This narrows the window
# for a collision; it doesn't replace the environment's exclusive lock or
# stopping other writers.
ci_check_clusters_idle() {
  local file="$1" allow_missing="${2:-false}" subscription resource_group clusters cluster state pools err
  subscription="$(yq -r '.cloud.subscriptionId' "${file}")" || return 1
  resource_group="$(yq -r '.cloud.resourceGroup' "${file}")" || return 1
  clusters="$(yq -r '.cloud.compute.clusters[].name' "${file}")" || return 1
  if [[ -z "${clusters}" ]]; then
    ci_error "The configuration lists no clusters."
    return 1
  fi
  err="$(mktemp)"

  while read -r cluster; do
    if ! state="$(az aks show --subscription "${subscription}" -g "${resource_group}" -n "${cluster}" \
      --query provisioningState -o tsv 2>"${err}")"; then
      if [[ "${allow_missing}" == "true" ]] && grep -qE '\((ResourceNotFound|ResourceGroupNotFound)\)' "${err}"; then
        echo "Cluster ${cluster} doesn't exist yet; the deploy creates it."
        continue
      fi
      rm -f "${err}"
      if [[ "${allow_missing}" == "true" ]]; then
        ci_error "Couldn't read cluster ${cluster}."
      else
        ci_error "Couldn't read cluster ${cluster}. Shared environments must already exist."
      fi
      return 1
    fi
    if ! ci_provisioning_state_ok "cluster ${cluster}" "${state}"; then
      rm -f "${err}"
      return 1
    fi
    if ! pools="$(az aks nodepool list --subscription "${subscription}" -g "${resource_group}" \
      --cluster-name "${cluster}" --query "[].[name, provisioningState]" -o tsv 2>"${err}")"; then
      rm -f "${err}"
      ci_error "Couldn't list the node pools of cluster ${cluster}."
      return 1
    fi
    while read -r pool state; do
      [[ -z "${pool}" ]] && continue
      if ! ci_provisioning_state_ok "node pool ${cluster}/${pool}" "${state}"; then
        rm -f "${err}"
        return 1
      fi
    done <<<"${pools}"
    echo "Cluster ${cluster}: no operation in progress."
  done <<<"${clusters}"
  rm -f "${err}"
}

# ci_provisioning_state_ok WHAT STATE
# Succeeded passes. Failed and Canceled are terminal states. Warn and allow another install attempt; its result determines whether recovery succeeded.
# Any other state means an operation is running (or the state is unknown), so
# the deploy stops.
ci_provisioning_state_ok() {
  local what="$1" state="$2"
  case "${state}" in
    Succeeded) return 0 ;;
    Failed | Canceled)
      ci_warning "The ${what} is in state '${state}' from an earlier operation; installing again."
      return 0
      ;;
    *)
      ci_error "The ${what} is in state '${state}': another operation may be running. Not deploying."
      return 1
      ;;
  esac
}

# ci_pr_environment_slot PR_NUMBER
# Prints the pull request environment slot for PR_NUMBER: (PR_NUMBER mod 15)
# plus 38. Reuse the slot formula from the existing GitHub Actions workflow to limit the number of certificate names.
# Slot N deploys to tyger-gprN and, on a private network, tyger-gprNpriv.
ci_pr_environment_slot() {
  local number="$1"
  if ! [[ "${number}" =~ ^[1-9][0-9]{0,8}$ ]]; then
    ci_error "Not a pull request number: '${number}'."
    return 1
  fi
  echo $(((number % 15) + 38))
}

# ci_pull_request_number
# Prints the number of the pull request this run validates. Fails unless the
# run was triggered by a pull request.
ci_pull_request_number() {
  local number="${SYSTEM_PULLREQUEST_PULLREQUESTNUMBER:-}"
  if [[ "${BUILD_REASON:-}" != "PullRequest" ]]; then
    ci_error "This run wasn't triggered by a pull request."
    return 1
  fi
  if [[ -z "${number}" && "${BUILD_SOURCEBRANCH:-}" =~ ^refs/pull/([0-9]+)/(merge|head)$ ]]; then
    number="${BASH_REMATCH[1]}"
  fi
  if ! [[ "${number}" =~ ^[1-9][0-9]{0,8}$ ]]; then
    ci_error "Couldn't determine the pull request number."
    return 1
  fi
  echo "${number}"
}

# ci_open_pull_requests OWNER/REPO
# Read open PR numbers from GitHub, one page at a time. Return failure if a page cannot be fetched or validated. The pages are not a point-in-time snapshot.
ci_open_pull_requests() {
  local repo="$1" page=1 body count numbers=""
  body="$(mktemp)"
  while :; do
    if ! curl -sSf --retry 3 --connect-timeout 10 --max-time 60 \
      -H 'Accept: application/vnd.github+json' -o "${body}" \
      "https://api.github.com/repos/${repo}/pulls?state=open&per_page=100&page=${page}"; then
      rm -f "${body}"
      ci_error "Couldn't list the open pull requests."
      return 1
    fi
    if ! count="$(jq -e 'if type == "array" and all(.[]; (.number | type) == "number"
          and .number >= 1 and .number == (.number | floor))
        then length else error("unexpected") end' "${body}" 2>/dev/null)"; then
      rm -f "${body}"
      ci_error "Unexpected response when listing the open pull requests."
      return 1
    fi
    local page_numbers
    page_numbers="$(jq -r '.[].number' "${body}")" || {
      rm -f "${body}"
      ci_error "Could not read pull request numbers; keeping this slot." >&2
      return 1
    }
    numbers+="${page_numbers}"$'\n'
    if ((count < 100)); then
      break
    fi
    page=$((page + 1))
    if ((page > 20)); then
      rm -f "${body}"
      ci_error "Too many pages of open pull requests."
      return 1
    fi
  done
  rm -f "${body}"
  sed '/^$/d' <<<"${numbers}"
}

# ci_check_node_pool_minimums FILE
# Every node pool's minimum must match FILE. Fails if FILE lists no pools or a
# pool can't be read.
ci_check_node_pool_minimums() {
  local file="$1" subscription resource_group expected cluster pool want actual failed=false
  subscription="$(yq -r '.cloud.subscriptionId' "${file}")" || return 1
  resource_group="$(yq -r '.cloud.resourceGroup' "${file}")" || return 1
  expected="$(yq -o=json '.' "${file}" | jq -r '.cloud.compute.clusters[] | .name as $c
    | ([.systemNodePool] + (.userNodePools // []))[]
    | "\($c) \(.name) \(.minCount)"')" || return 1
  if [[ -z "${expected}" ]]; then
    ci_error "The configuration lists no node pools; nothing to check."
    return 1
  fi

  while read -r cluster pool want; do
    if ! actual="$(az aks nodepool show --subscription "${subscription}" -g "${resource_group}" \
      --cluster-name "${cluster}" -n "${pool}" --query minCount -o tsv)"; then
      ci_error "Couldn't read node pool ${cluster}/${pool}."
      failed=true
      continue
    fi
    echo "${cluster}/${pool}: minCount ${actual} (expected ${want})"
    [[ "${actual}" == "${want}" ]] || failed=true
  done <<<"${expected}"

  if [[ "${failed}" == "true" ]]; then
    ci_error "Node-pool minimums don't match the configuration."
    return 1
  fi
}

# ci_tyger_sign_in ORG EXPECTED_ROLES
# Signs in to ORG's Tyger API with this job's identity (TYGER_AUTH_METHOD),
# then checks the server it signed in to and the roles it holds there.
# EXPECTED_ROLES is a JSON array such as '["owner"]', or
# 'any' to skip the role check. TYGER_CACHE_FILE must point into this job's
# own directory, so no earlier sign-in can be reused.
ci_tyger_sign_in() {
  local org="$1" expected="$2" url status
  case "${TYGER_CACHE_FILE:-}" in
    "${TYGER_JOB_DIR:-/nonexistent}"/*) ;;
    *)
      ci_error "TYGER_CACHE_FILE must be inside this job's directory."
      return 1
      ;;
  esac
  rm -f "${TYGER_CACHE_FILE}"

  url="$(make -s get-tyger-url TYGER_ORG="${org}")" || return 1
  make -s login TYGER_ORG="${org}" || return 1
  status="$(tyger login status --format json)" || return 1
  if ! jq -e --arg url "${url}" --arg expected "${expected}" '
      (.serverUrl | rtrimstr("/")) == ($url | rtrimstr("/"))
      and ($expected == "any" or ((.roles // []) | sort) == ($expected | fromjson | sort))
    ' <<<"${status}" >/dev/null; then
    ci_error "Signed in to $(jq -r '.serverUrl' <<<"${status}") with roles $(jq -c '.roles // []' <<<"${status}");" \
      "expected ${url} with roles ${expected}."
    return 1
  fi
  echo "Tyger sign-in and the requested role check succeeded for ${org}."
}

# Operator tests use Azure directly. A role-free identity must be refused
# by Tyger, not signed in as an owner or contributor to satisfy test setup.
ci_run_operator_tests() {
  local tests="$1" url result
  make -s install-cli || return 1
  url="$(make -s get-tyger-url TYGER_ORG=lamna)" || return 1
  if result="$(tyger login "${url}" --az 2>&1)"; then
    ci_error "The operator unexpectedly signed in to Tyger."
    return 1
  fi
  if [[ "${result}" != *"the principal does not have any assigned roles"* ]]; then
    ci_error "Could not confirm that Tyger refused the operator for lack of roles."
    return 1
  fi
  echo "Tyger refused the operator because it has no assigned roles."
  (cd cli/integrationtest && go test -tags=integrationtest -count=1 -run "${tests}" -cloud-operator)
}

# ci_check_fresh_token RESOURCE
# Asks the Azure CLI for a token for RESOURCE, which nothing else in the job
# requests. Once the pipeline's federated sign-in assertion has expired (about
# 10 minutes into a step), this succeeds only if the Azure CLI session is being
# renewed. Prints the expiry time, never the token.
ci_check_fresh_token() {
  local resource="$1" out
  if out="$(az account get-access-token --resource "${resource}" --query expiresOn -o tsv 2>&1)"; then
    echo "New Azure token for ${resource}: obtained (expires ${out})."
    return 0
  fi
  if [[ "${out}" == *AADSTS700024* ]]; then
    ci_error "Couldn't get a new Azure token: the pipeline's sign-in assertion expired (AADSTS700024)."
  else
    ci_error "Couldn't get a new Azure token for ${resource}."
  fi
  return 1
}

# ci_signed_blob_url CONTAINER_SAS_URL
# Prints the signed URL of the buffer's end-marker blob (.bufferend), which a
# completed write leaves with the content {"status":"complete"}. A GET of it is
# a plain Azure Storage blob read, signed with the buffer's own signature.
ci_signed_blob_url() {
  local sas="$1"
  if [[ "${sas}" != https://*\?* ]]; then
    ci_error "Unexpected buffer access URL format."
    return 1
  fi
  printf '%s/.bufferend?%s\n' "${sas%%\?*}" "${sas#*\?}"
}

# ci_http_get URL BODY_FILE
# One bounded GET. Prints "<curl exit code> <HTTP status> <storage error code>"
# and writes the body to BODY_FILE. Never prints the URL or the body.
ci_http_get() {
  local url="$1" body="$2" headers status code err
  headers="$(mktemp)"
  status="$(curl -sS -o "${body}" -D "${headers}" -w '%{http_code}' \
    --connect-timeout 10 --max-time 30 "${url}" 2>/dev/null)" && code=0 || code=$?
  err="$(tr -d '\r' <"${headers}" | awk -F': ' 'tolower($1)=="x-ms-error-code"{print $2}')"
  rm -f "${headers}"
  echo "${code} ${status:-000} ${err:-none}"
}

# ci_protected_round TAG
# One round of calls that each need a valid Tyger access token: a control-plane
# list, and a buffer created, written and read back.
ci_protected_round() {
  local tag="$1" buffer_id
  tyger codespec list --limit 1 >/dev/null || return 1
  buffer_id="$(tyger buffer create)" || return 1
  echo "round ${tag}" | tyger buffer write "${buffer_id}" || return 1
  [[ "$(tyger buffer read "${buffer_id}")" == "round ${tag}" ]]
}

# ci_token_renewal_proof MAX_MINUTES FRESH_TOKEN_RESOURCE
# Run straight after ci_tyger_sign_in. Keeps calling Tyger until the access
# token obtained at sign-in has expired, then requires a protected call to
# succeed with a newer token. Tyger reuses its token until 10 minutes before
# it expires, so only a call after the original expiry proves renewal. Also
# requires a new Azure token for an unrelated resource once the pipeline's
# federated sign-in assertion has expired (after 15 minutes).
ci_token_renewal_proof() {
  local max_minutes="$1" resource="$2"
  local start now first_expiry latest_expiry round=0 fresh_checked=false wait_for
  start="$(date +%s)"
  first_expiry="$(yq -r '.lastTokenExpiration // ""' "${TYGER_CACHE_FILE}")" || return 1
  if ! [[ "${first_expiry}" =~ ^[0-9]+$ ]] || ((first_expiry <= start)); then
    ci_error "No usable token expiry in the Tyger cache after sign-in."
    return 1
  fi
  echo "The sign-in token expires $(((first_expiry - start) / 60)) minutes after the start."
  if ((first_expiry + 120 > start + max_minutes * 60)); then
    ci_error "Inconclusive: the sign-in token outlives this test's ${max_minutes}-minute limit."
    return 1
  fi

  while :; do
    round=$((round + 1))
    now="$(date +%s)"
    echo "[$(date -u +%FT%TZ)] round ${round}, $(((now - start) / 60)) min elapsed"
    if ! ci_protected_round "${round}"; then
      ci_error "A protected Tyger call failed after $(((now - start) / 60)) minutes."
      return 1
    fi
    if [[ "${fresh_checked}" == "false" ]] && ((now - start >= 15 * 60)); then
      ci_check_fresh_token "${resource}" || return 1
      fresh_checked=true
    fi
    if ((now > first_expiry + 60)) && [[ "${fresh_checked}" == "true" ]]; then
      break
    fi
    wait_for=$((first_expiry + 90 - now))
    if ((wait_for > 300 || wait_for < 30)); then
      wait_for=300
    fi
    sleep "${wait_for}"
  done

  latest_expiry="$(yq -r '.lastTokenExpiration // ""' "${TYGER_CACHE_FILE}")" || return 1
  if ! [[ "${latest_expiry}" =~ ^[0-9]+$ ]] || ((latest_expiry <= first_expiry)); then
    ci_error "The protected calls succeeded, but the Tyger cache shows no newer token."
    return 1
  fi
  echo "Renewal proven: a protected call succeeded after the original token expired," \
    "with a token valid until $(date -u -d "@${latest_expiry}" +%FT%TZ)."
}
