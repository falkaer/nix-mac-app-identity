#!/usr/bin/env bash
# Usage: permissions.sh <plan>
#
# Warns about every permission an app or program declares that its signed copy
# does not have, naming what to grant it to. A permission counts as granted
# when a TCC database allows it to the bundle identifier (apps) or the path
# (programs) under a code requirement the signed copy satisfies, so a grant
# made under an earlier signature counts as missing. Reading the databases
# needs Full Disk Access; when they cannot be read, that is said once, and
# only if something declared a permission. This never fails the activation.
set -uo pipefail

plan=$1
CODESIGN=${CODESIGN-/usr/bin/codesign}
CSREQ=${CSREQ-/usr/bin/csreq}

applications=$(jq -r .applications "$plan")
systemDb=${TCC_SYSTEM_DB-/Library/Application Support/com.apple.TCC/TCC.db}
if [ -z "${TCC_USER_DB+set}" ]; then
  user=$(jq -r '.primaryUser // empty' "$plan")
  home=$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | sed 's/^NFSHomeDirectory: //')
  TCC_USER_DB=$home/Library/Application\ Support/com.apple.TCC/TCC.db
fi
databases=("$systemDb" "$TCC_USER_DB")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sqlQuote() {
  printf "'%s'" "${1//\'/\'\'}"
}

# Prints "<auth_value> <csreq as hex>" for every row granting or denying the
# service to the client, or fails when a database cannot be read.
lookup() {
  local service=$1 client=$2 type=$3 db
  for db in "${databases[@]}"; do
    sqlite3 -readonly "$db" \
      "select auth_value || ' ' || coalesce(hex(csreq), '') from access
       where service = $(sqlQuote "$service") and client = $(sqlQuote "$client") and client_type = $type;" \
      2>/dev/null || return 2
  done
}

# 0 granted, 1 not granted, 2 cannot tell.
granted() {
  local service=$1 client=$2 type=$3 path=$4 rows auth hex requirement
  rows=$(lookup "$service" "$client" "$type") || return 2
  while read -r auth hex; do
    # 2 allowed, 3 limited
    [ "$auth" = 2 ] || [ "$auth" = 3 ] || continue
    # Recorded without a requirement, the grant is matched by client alone.
    [ -n "$hex" ] || return 0
    printf '%s' "$hex" | perl -ne 'print pack("H*", $_)' >"$work/requirement.bin"
    requirement=$("$CSREQ" -r "$work/requirement.bin" -t 2>/dev/null) || continue
    "$CODESIGN" --verify -R="$requirement" "$path" &>/dev/null && return 0
  done <<<"$rows"
  return 1
}

unchecked=()
check() {
  local name=$1 client=$2 type=$3 path=$4 service status
  shift 4
  for service in "$@"; do
    granted "$service" "$client" "$type" "$path"
    status=$?
    if [ $status -eq 1 ]; then
      echo "warning: app-identity: $name does not have ${service#kTCCService}; grant it to $path" >&2
    elif [ $status -eq 2 ]; then
      unchecked+=("$name")
      return
    fi
  done
}

appCount=$(jq '.apps | length' "$plan")
for ((i = 0; i < appCount; i++)); do
  mapfile -t permissions < <(jq -r ".apps[$i].permissions[]?" "$plan")
  [ ${#permissions[@]} -gt 0 ] || continue
  manifest=$(jq -r ".apps[$i].manifest" "$plan")/manifest.json
  while IFS=$'\t' read -r bundle id; do
    check "$(basename "$bundle")" "$id" 0 "$applications/$(basename "$bundle")" "${permissions[@]}"
  done < <(jq -r '.apps[] | select(.mode == "sign") | [.path, .identifier] | @tsv' "$manifest")
done

programCount=$(jq '.programs | length' "$plan")
for ((i = 0; i < programCount; i++)); do
  mapfile -t permissions < <(jq -r ".programs[$i].permissions[]?" "$plan")
  [ ${#permissions[@]} -gt 0 ] || continue
  path=$(jq -r ".programs[$i].path" "$plan")
  check "$(jq -r ".programs[$i].name" "$plan")" "$path" 1 "$path" "${permissions[@]}"
done

if [ ${#unchecked[@]} -gt 0 ]; then
  echo "warning: app-identity: cannot read the TCC databases, so the permissions declared for ${unchecked[*]} are unchecked;" >&2
  echo "warning: app-identity: the process running the switch needs Full Disk Access to check them" >&2
fi
exit 0
