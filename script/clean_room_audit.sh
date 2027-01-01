#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATTERN='abetterflorist|florist|flower|bouquet|delivery_calendar|delivery_day_exception|claim_place|gifting_plan|sender_email|out_of_area|parcel_shipping|prosopite'
TARGET_DIRS=(lib app config skills test)

EXISTING_DIRS=()
for dir in "${TARGET_DIRS[@]}"; do
  if [[ -d "${ROOT_DIR}/${dir}" ]]; then
    EXISTING_DIRS+=("${ROOT_DIR}/${dir}")
  fi
done

if [[ ${#EXISTING_DIRS[@]} -eq 0 ]]; then
  echo "CLEAN_ROOM_AUDIT_PASSED"
  exit 0
fi

MATCHES="$(
  grep -rniE \
    --exclude="clean_room_audit.sh" \
    --exclude="clean_room_audit_test.rb" \
    -- "${PATTERN}" "${EXISTING_DIRS[@]}" || true
)"

if [[ -n "${MATCHES}" ]]; then
  echo "CLEAN_ROOM_AUDIT_FAILED: Forbidden reference/domain terms detected:" >&2
  echo "${MATCHES}" >&2
  exit 1
fi

echo "CLEAN_ROOM_AUDIT_PASSED"
