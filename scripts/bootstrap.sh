#!/usr/bin/env bash
# Usage: bootstrap.sh <plan>
#
# Run before anything else in an activation. A program whose fixed path does
# not exist yet gets an unsigned copy there, so whatever runs it before the
# signing key is provisioned (the nix daemon, during the first activation)
# finds it. activate.sh replaces it with the signed copy later in the same
# activation. No permission can have been granted to a path that did not exist.
set -euo pipefail

plan=$1

count=$(jq '.programs | length' "$plan")
for ((i = 0; i < count; i++)); do
  path=$(jq -r ".programs[$i].path" "$plan")
  [ -e "$path" ] && continue
  source=$(jq -r ".programs[$i].source" "$plan")
  echo "app-identity: installing $(basename "$path") unsigned until the signing key is provisioned"
  mkdir -p "$(dirname "$path")"
  cp "$source" "$path.bootstrap"
  chmod 555 "$path.bootstrap"
  mv -f "$path.bootstrap" "$path"
done
