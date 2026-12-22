#!/usr/bin/env bash

# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

set -euo pipefail

# `make install-cli` installs tyger, tyger-proxy and buffer-sidecar here.
gopath_bin="$(go env GOPATH)/bin"
mkdir -p "${gopath_bin}"
echo "##vso[task.prependpath]${gopath_bin}"

# yq: same version as .devcontainer/install-tools.sh, checked against the
# SHA-256 published with that release.
yq_version="v4.47.2"
yq_sha256="76453f017fedde0d1c0fbfa7565376f6abc183305d379a9be5b7b6efc049ad48"
if ! command -v yq >/dev/null 2>&1 || [[ "$(yq --version)" != *"${yq_version}"* ]]; then
  tools_dir="${TYGER_JOB_DIR}/tools"
  mkdir -p "${tools_dir}"
  archive="${tools_dir}/yq_linux_amd64.tar.gz"
  curl -sSfL --retry 3 -o "${archive}" \
    "https://github.com/mikefarah/yq/releases/download/${yq_version}/yq_linux_amd64.tar.gz"
  echo "${yq_sha256}  ${archive}" | sha256sum --check --strict
  tar -xzf "${archive}" -C "${tools_dir}" ./yq_linux_amd64
  mv "${tools_dir}/yq_linux_amd64" "${tools_dir}/yq"
  chmod +x "${tools_dir}/yq"
  echo "##vso[task.prependpath]${tools_dir}"
fi
