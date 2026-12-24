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

# Stages a pre-packed Dart package tarball to Artifact Registry and uploads a
# version-scoped OSS Exit Gate manifest to trigger pub.dev publication.

set -euo pipefail
umask 077

: "${PACKAGE_NAME:?PACKAGE_NAME is required}"
: "${PKG_VERSION:?PKG_VERSION is required}"
: "${ARCHIVE_PATH:?ARCHIVE_PATH is required}"
: "${RUN_ID:?RUN_ID is required}"
: "${RUN_ATTEMPT:?RUN_ATTEMPT is required}"
: "${AR_PROJECT:?AR_PROJECT is required}"
: "${AR_LOCATION:?AR_LOCATION is required}"
: "${AR_REPO:?AR_REPO is required}"
: "${MANIFEST_BUCKET:?MANIFEST_BUCKET is required}"
RUNNER_TEMP="${RUNNER_TEMP:-/tmp}"

if [ ! -f "${ARCHIVE_PATH}" ]; then
  echo "ERROR: Archive not found at ${ARCHIVE_PATH}" >&2
  exit 1
fi

manifest_path="${RUNNER_TEMP}/manifest-${PACKAGE_NAME}-${RUN_ID}-${RUN_ATTEMPT}.json"
trap 'rm -f "${manifest_path}" "${ARCHIVE_PATH}"' EXIT INT TERM

if gcloud artifacts versions describe "${PKG_VERSION}" \
    --project="${AR_PROJECT}" \
    --location="${AR_LOCATION}" \
    --repository="${AR_REPO}" \
    --package="${PACKAGE_NAME}" >/dev/null 2>&1; then
  echo "Deleting colliding staged version ${PACKAGE_NAME}@${PKG_VERSION} from ${AR_REPO}..."
  gcloud artifacts versions delete "${PKG_VERSION}" \
    --project="${AR_PROJECT}" \
    --location="${AR_LOCATION}" \
    --repository="${AR_REPO}" \
    --package="${PACKAGE_NAME}" \
    --quiet
fi

gcloud artifacts generic upload \
  --project="${AR_PROJECT}" \
  --location="${AR_LOCATION}" \
  --repository="${AR_REPO}" \
  --package="${PACKAGE_NAME}" \
  --version="${PKG_VERSION}" \
  --source="${ARCHIVE_PATH}"

jq -n --arg pkg "${PACKAGE_NAME}" --arg ver "${PKG_VERSION}" '{
  publish_all: false,
  publishing_groups: [
    {
      packages: [
        {
          name: $pkg,
          version: $ver
        }
      ]
    }
  ]
}' > "${manifest_path}"

manifest_dest="${MANIFEST_BUCKET}/manifest-${PACKAGE_NAME}-${RUN_ID}-${RUN_ATTEMPT}.json"
gcloud storage cp --if-generation-match=0 "${manifest_path}" "${manifest_dest}"
echo "Uploaded OSS Exit Gate pub.dev manifest for ${PACKAGE_NAME}==${PKG_VERSION} to ${manifest_dest}."
