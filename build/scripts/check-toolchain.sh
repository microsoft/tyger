#!/usr/bin/env bash

# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

set -euo pipefail

# The isolation step must have taken effect for this and later steps.
if [[ -z "${TYGER_JOB_DIR:-}" || "${HOME}" != "${TYGER_JOB_DIR}/home" \
  || "${DOCKER_CONFIG:-}" != "${TYGER_JOB_DIR}/docker" ]]; then
  echo "##vso[task.logissue type=error]This job's home and config directories aren't isolated."
  exit 1
fi

tools=(bash git curl tar make jq envsubst realpath sha256sum go yq)
[[ "${NEED_DOTNET,,}" == "true" ]] && tools+=(dotnet)
[[ "${NEED_DOCKER,,}" == "true" ]] && tools+=(docker)
[[ "${NEED_AZ,,}" == "true" ]] && tools+=(az)
[[ "${NEED_PWSH,,}" == "true" ]] && tools+=(pwsh)
[[ "${NEED_PSQL,,}" == "true" ]] && tools+=(psql)

missing=()
for tool in "${tools[@]}"; do
  command -v "${tool}" >/dev/null 2>&1 || missing+=("${tool}")
done
# Docker plugins are looked up in DOCKER_CONFIG too, so check them after
# isolation: plugins installed only in the agent account's home are lost.
if [[ "${NEED_DOCKER,,}" == "true" ]] && command -v docker >/dev/null 2>&1; then
  docker buildx version >/dev/null 2>&1 || missing+=("docker buildx")
  docker compose version >/dev/null 2>&1 || missing+=("docker compose")
  docker info >/dev/null 2>&1 || missing+=("a running Docker daemon")
fi
if (( ${#missing[@]} > 0 )); then
  echo "##vso[task.logissue type=error]Missing on this agent: ${missing[*]}." \
    "Add them to the pool image or install them in this template."
  exit 1
fi

go version
yq --version
if [[ "${NEED_DOTNET,,}" == "true" ]]; then dotnet --version; fi
if [[ "${NEED_DOCKER,,}" == "true" ]]; then
  docker version --format 'Docker client {{.Client.Version}}, server {{.Server.Version}}'
  docker buildx version
  docker compose version
fi
if [[ "${NEED_AZ,,}" == "true" ]]; then az version --query '"azure-cli"' -o tsv; fi
if [[ "${NEED_PWSH,,}" == "true" ]]; then pwsh --version; fi
if [[ "${NEED_PSQL,,}" == "true" ]]; then psql --version; fi
