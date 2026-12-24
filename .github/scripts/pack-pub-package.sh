#!/usr/bin/env bash
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Validates a workspace Dart package before GCP authentication:
#   1. Rejects -wip or malformed versions and versions already published on pub.dev.
#   2. Optionally verifies generated version.g.dart is up to date (firebase_admin_sdk).
#   3. Runs dart pub get and dart pub publish --dry-run.
#   4. Packs the exact file tree listed by dart pub publish --dry-run (respecting all
#      .pubignore and .gitignore rules) and audits the tarball against forbidden files.

set -euo pipefail
umask 077

: "${PACKAGE_NAME:?PACKAGE_NAME is required}"
CHECK_GEN_VERSION="${CHECK_GEN_VERSION:-false}"
RUNNER_TEMP="${RUNNER_TEMP:-/tmp}"

pkg_dir="packages/${PACKAGE_NAME}"
if [ ! -f "${pkg_dir}/pubspec.yaml" ]; then
  echo "ERROR: pubspec.yaml not found at ${pkg_dir}/pubspec.yaml" >&2
  exit 1
fi

pkg_version="$(awk '/^version:[[:space:]]*/ {sub(/^version:[[:space:]]*/, ""); sub(/[[:space:]]*#.*$/, ""); gsub(/["'\''\r]/, ""); print; exit}' "${pkg_dir}/pubspec.yaml")"
if [ -z "${pkg_version}" ]; then
  echo "ERROR: Failed to parse version from ${pkg_dir}/pubspec.yaml" >&2
  exit 1
fi

if [[ ! "${pkg_version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
  echo "ERROR: Invalid semver '${pkg_version}' in ${pkg_dir}/pubspec.yaml" >&2
  exit 1
fi

# Guard 1: Fail fast on -wip versions (dart pub publish --dry-run exits 0 on -wip).
if [[ "${pkg_version}" == *-wip* ]]; then
  echo "ERROR: Refusing to publish WIP version ${PACKAGE_NAME} ${pkg_version}." >&2
  exit 1
fi

# Guard 2: Fail fast if this version already exists on pub.dev (dry-run also exits 0).
pub_api_url="https://pub.dev/api/packages/${PACKAGE_NAME}"
pub_resp_file="${RUNNER_TEMP}/pub-api-${PACKAGE_NAME}.json"
trap 'rm -f "${pub_resp_file}" "${dry_run_log:-}"' EXIT INT TERM

http_code="$(curl -sS -o "${pub_resp_file}" -w '%{http_code}' "${pub_api_url}")"
if [ "${http_code}" = "200" ]; then
  if ! jq -e '.versions | type == "array"' "${pub_resp_file}" >/dev/null; then
    echo "ERROR: Unexpected JSON response from ${pub_api_url}." >&2
    exit 1
  fi
  if jq -e --arg ver "${pkg_version}" '.versions[] | select(.version == $ver)' "${pub_resp_file}" >/dev/null; then
    echo "ERROR: ${PACKAGE_NAME} ${pkg_version} is already published on pub.dev." >&2
    exit 1
  fi
  echo "Verified ${PACKAGE_NAME} ${pkg_version} is not yet published on pub.dev."
elif [ "${http_code}" = "404" ]; then
  echo "Package ${PACKAGE_NAME} not yet found on pub.dev (HTTP 404); proceeding with initial publish."
else
  echo "ERROR: Failed to query ${pub_api_url} (HTTP ${http_code})." >&2
  exit 1
fi
rm -f "${pub_resp_file}"

# Guard 3: For firebase_admin_sdk, verify committed version.g.dart matches pubspec.yaml.
if [ "${CHECK_GEN_VERSION}" = "true" ]; then
  ./scripts/gen-version.sh
  if ! git diff --exit-code -- "${pkg_dir}/lib/src/version.g.dart"; then
    echo "ERROR: ${pkg_dir}/lib/src/version.g.dart is stale for version ${pkg_version}. Run ./scripts/gen-version.sh and commit the update." >&2
    exit 1
  fi
fi

dart pub get

stage_dir="${RUNNER_TEMP}/pub-stage-${PACKAGE_NAME}"
dry_run_log="${RUNNER_TEMP}/pub-dry-run-${PACKAGE_NAME}.log"
rm -rf "${stage_dir}" "${dry_run_log}"
mkdir -p "${stage_dir}"
archive_path="${stage_dir}/${PACKAGE_NAME}-${pkg_version}.tar.gz"

(
  cd "${pkg_dir}"
  dart pub publish --dry-run
) | tee "${dry_run_log}"

python3 - "${pkg_dir}" "${dry_run_log}" "${archive_path}" "${PACKAGE_NAME}" "${pkg_version}" <<'PY'
import os, re, sys, tarfile

pkg_dir, log_path, archive_path, pkg_name, pkg_ver = sys.argv[1:6]
pkg_abs = os.path.realpath(pkg_dir)
lines = open(log_path, encoding="utf-8").read().splitlines()

header_prefix = f"Publishing {pkg_name} {pkg_ver} to "
start_idx = next((i for i, l in enumerate(lines) if l.startswith(header_prefix)), None)
if start_idx is None:
    raise SystemExit(f"ERROR: Could not locate '{header_prefix}' in dart pub publish --dry-run output")

tree_re = re.compile(r"^((?:│   |\|   |    )*)(├── |└── |\|-- |'-- )(.+)$")
size_re = re.compile(r"\s+\((?:<)?\d+(?:\.\d+)?\s*(?:B|KB|MB|GB)\)$")

stack = []
rel_files = []
for line in lines[start_idx + 1:]:
    if not line.strip():
        break
    m = tree_re.match(line)
    if not m:
        break
    prefix, _, raw_entry = m.groups()
    if "..." in raw_entry:
        raise SystemExit(f"ERROR: Truncated tree entry detected in dry-run output: {line}")
    depth = len(prefix) // 4
    is_file = bool(size_re.search(raw_entry))
    name = size_re.sub("", raw_entry) if is_file else raw_entry
    stack = stack[:depth] + [name]
    rel_path = "/".join(stack)
    if is_file:
        rel_files.append(rel_path)

if "pubspec.yaml" not in rel_files or len(rel_files) < 2:
    raise SystemExit(f"ERROR: Unexpected file list parsed from dry-run ({len(rel_files)} files)")

def reset_meta(ti):
    ti.uid = 0
    ti.gid = 0
    ti.uname = ""
    ti.gname = ""
    return ti

with tarfile.open(archive_path, "w:gz") as tf:
    for rel in sorted(set(rel_files)):
        full = os.path.realpath(os.path.join(pkg_abs, rel))
        if not (full.startswith(pkg_abs + os.sep) and os.path.isfile(full)):
            raise SystemExit(f"ERROR: Invalid or escaping path in archive list: {rel}")
        tf.add(full, arcname=rel, recursive=False, filter=reset_meta)

print(f"Packed {len(set(rel_files))} files into {archive_path} matching dart pub publish --dry-run.")
PY

rm -f "${dry_run_log}"

tar_entries="$(tar -tzf "${archive_path}")"
if grep -Eq '(^|/)(gha-creds-[^/]*\.json|manifest\.json|pubspec\.lock|\.git|\.dart_tool|\.pubignore|\.gitignore)(/|$)|^tool/pipeline_golden(/|$)' <<< "${tar_entries}"; then
  echo "ERROR: Forbidden or sensitive file detected inside archive ${archive_path}" >&2
  exit 1
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "pkg_version=${pkg_version}" >> "${GITHUB_OUTPUT}"
  echo "archive_path=${archive_path}" >> "${GITHUB_OUTPUT}"
fi
