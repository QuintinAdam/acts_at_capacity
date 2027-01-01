#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATTERN='abetterflorist|florist|flower|bouquet|delivery_calendar|delivery_day_exception|claim_place|gifting_plan|sender_email|out_of_area|parcel_shipping|prosopite|wayfinder|chiren|/Users/|/home/'
TARGET_PATHS=(lib app config skills test docs templates scripts .github README.md CHANGELOG.md CONTRIBUTING.md SECURITY.md CODE_OF_CONDUCT.md CITATION.cff acts_at_capacity.gemspec)

EXISTING_PATHS=()
for rel in "${TARGET_PATHS[@]}"; do
  if [[ -e "${ROOT_DIR}/${rel}" ]]; then
    EXISTING_PATHS+=("${ROOT_DIR}/${rel}")
  fi
done

if [[ ${#EXISTING_PATHS[@]} -eq 0 ]]; then
  echo "CLEAN_ROOM_AUDIT_PASSED"
  exit 0
fi

MATCHES="$(
  grep -rniE \
    --exclude="clean_room_audit.sh" \
    --exclude="clean_room_audit_test.rb" \
    --exclude="*.png" \
    --exclude="*.gif" \
    --exclude="*.mp4" \
    --exclude="*.pyc" \
    -- "${PATTERN}" "${EXISTING_PATHS[@]}" || true
)"

if [[ -n "${MATCHES}" ]]; then
  echo "CLEAN_ROOM_AUDIT_FAILED: Forbidden reference/domain terms detected:" >&2
  echo "${MATCHES}" >&2
  exit 1
fi

echo "CLEAN_ROOM_AUDIT_PASSED"
