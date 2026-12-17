#!/usr/bin/env bash
# Usage: activate.sh <plan>
#
# Brings the signed copies outside the store in line with a plan built by
# index.py, signing with the key the plan names. Run during activation, after
# the key has been provisioned. Work is skipped for anything already installed
# from the same manifest or source with the same certificate, so a switch that
# changes nothing signs nothing and restarts nothing.
#
# Plan fields:
#   key           PEM file with the signing key and its certificate
#   installRoot   directory holding the installed packages (<hash>-<name>)
#   applications  directory holding the copies of their .app bundles
#   programRoot   directory holding signed bare executables
#   apps[]        {manifest, dest}
#   programs[]    {name, source, path}
#   jobs[]        {label, domain, user, needs[]}: launchd jobs and the
#                 "app:<dest>" and "program:<name>" they depend on
set -euo pipefail

scripts=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=requirement.sh
source "$scripts/requirement.sh"

plan=$1
LAUNCHCTL=${LAUNCHCTL-/bin/launchctl}
SUDO=${SUDO-/usr/bin/sudo}
CODESIGN=${CODESIGN-/usr/bin/codesign}

key=$(jq -r .key "$plan")
installRoot=$(jq -r .installRoot "$plan")
applications=$(jq -r .applications "$plan")
programRoot=$(jq -r .programRoot "$plan")

if [ ! -r "$key" ]; then
  echo "error: the signing key $key is missing or unreadable" >&2
  exit 1
fi
certHash=$(certificateHash "$key")

# Checked by the platform's own verifier as well, when it is there: rcodesign
# decoding a requirement is not the same as macOS accepting it.
platformVerify() {
  [ -n "$CODESIGN" ] || return 0
  "$CODESIGN" --verify --strict -R="$(requirementText "$1" "$certHash")" "$2"
}

# Running state is read the way home-manager reads it for its own agents: from
# the top-level fields of launchctl's diagnostic output.
#   running      restarted, it holds the previous copy
#   not running  started only when it depends on an app installed for the first
#                time in this activation: its plist was loaded before the
#                install existed, so it failed to start. A job that ran and
#                finished, such as a one-shot at boot, is left alone.
refreshJob() {
  local label=$1 domain=$2 user=$3 startIfStopped=$4 target output state pid
  if [ "$domain" = system ]; then
    target="system/$label"
  else
    target="$domain/$(id -u -- "$user")/$label"
  fi
  output=$("$LAUNCHCTL" print "$target" 2>/dev/null) || return 0
  state=$(printf '%s\n' "$output" | sed -n 's/^\tstate = //p')
  pid=$(printf '%s\n' "$output" | sed -n 's/^\tpid = //p')
  if [[ $pid =~ ^[1-9][0-9]*$ ]]; then
    launchctlFor "$domain" "$user" kickstart -k "$target"
  elif [[ -z $pid && ($state == "not running" || $state == "spawn scheduled") ]]; then
    if [ -n "$startIfStopped" ]; then
      launchctlFor "$domain" "$user" kickstart "$target"
    fi
  else
    echo "error: cannot determine whether $target is running: state=$state pid=$pid" >&2
    return 1
  fi
}

launchctlFor() {
  local domain=$1 user=$2
  shift 2
  if [ "$domain" = system ]; then
    "$LAUNCHCTL" "$@"
  else
    "$LAUNCHCTL" asuser "$(id -u -- "$user")" "$SUDO" --user="$user" -- "$LAUNCHCTL" "$@"
  fi
}

mkdir -p "$installRoot" "$applications" "$programRoot/.state"

# One line per bundle or program about to be signed, naming the path to grant
# permissions to, worked out before any of it is signed.
for ((i = 0; i < $(jq '.apps | length' "$plan"); i++)); do
  manifest=$(jq -r ".apps[$i].manifest" "$plan")
  dest=$(jq -r ".apps[$i].dest" "$plan")
  if [ "$(cat "$dest/.app-identity" 2>/dev/null)" != "$manifest
$certHash" ]; then
    while IFS= read -r bundle; do
      echo "app-identity: signing $applications/$bundle"
    done < <(jq -r '.apps[] | select(.mode == "sign") | .path | split("/") | last' "$manifest/manifest.json")
  fi
done
for ((i = 0; i < $(jq '.programs | length' "$plan"); i++)); do
  if [ "$(cat "$programRoot/.state/$(jq -r ".programs[$i].name" "$plan")" 2>/dev/null)" != "$(jq -r ".programs[$i].source" "$plan")
$certHash" ]; then
    echo "app-identity: signing $(jq -r ".programs[$i].path" "$plan")"
  fi
done

declare -A wantedDest=() wantedApp=() appSource=() changed=() created=()

appCount=$(jq '.apps | length' "$plan")
for ((i = 0; i < appCount; i++)); do
  manifest=$(jq -r ".apps[$i].manifest" "$plan")
  dest=$(jq -r ".apps[$i].dest" "$plan")
  wantedDest[$dest]=1

  marker="$manifest
$certHash"
  if [ "$(cat "$dest/.app-identity" 2>/dev/null)" != "$marker" ]; then
    [ -e "$dest" ] || created["app:$dest"]=1
    bash "$scripts/install.sh" "$manifest/manifest.json" "$key" "$dest" "$installRoot"
    count=$(jq '.apps | length' "$manifest/manifest.json")
    for ((j = 0; j < count; j++)); do
      [ "$(jq -r ".apps[$j].mode" "$manifest/manifest.json")" = sign ] || continue
      platformVerify "$(jq -r ".apps[$j].identifier" "$manifest/manifest.json")" \
        "$dest/$(jq -r ".apps[$j].path" "$manifest/manifest.json")"
    done
    printf '%s' "$marker" >"$dest/.app-identity"
    changed["app:$dest"]=1
  fi

  # The copy launched from Spotlight and the Dock sits at a path that does not
  # change between versions, so what is pinned or set to open at login keeps
  # pointing at it.
  for bundle in "$dest"/Applications/*.app; do
    [ -d "$bundle" ] || continue
    name=$(basename "$bundle")
    if [ -n "${appSource[$name]-}" ]; then
      echo "error: $name is in both ${appSource[$name]} and $dest" >&2
      exit 1
    fi
    appSource[$name]=$dest
    wantedApp[$name]=1
    stamp="$applications/.$name.source"
    if [ ! -d "$applications/$name" ] || [ "$(cat "$stamp" 2>/dev/null)" != "$dest
$certHash" ]; then
      rm -rf "$applications/.$name.new" "$applications/.$name.old"
      rsync --archive "$bundle/" "$applications/.$name.new/"
      if [ -e "$applications/$name" ]; then
        mv "$applications/$name" "$applications/.$name.old"
      fi
      mv "$applications/.$name.new" "$applications/$name"
      rm -rf "$applications/.$name.old"
      printf '%s\n%s' "$dest" "$certHash" >"$stamp"
      changed["app:$dest"]=1
    fi
  done
done

# A copy no longer in the plan was removed from the configuration.
for bundle in "$applications"/*.app; do
  [ -e "$bundle" ] || continue
  name=$(basename "$bundle")
  [ -n "${wantedApp[$name]-}" ] && continue
  rm -rf "$bundle" "$applications/.$name.source"
done

# An installed package lives as long as the manifest it was installed from,
# which lives as long as some system generation refers to it: a process of an
# older generation can still be running from it.
for dir in "$installRoot"/* "$installRoot"/.install.*; do
  [ -e "$dir" ] || continue
  [ -n "${wantedDest[$dir]-}" ] && continue
  from=$(head -n1 "$dir/.app-identity" 2>/dev/null || true)
  if [ -z "$from" ] || [ ! -e "$from" ]; then
    chmod -R u+w "$dir"
    rm -rf "$dir"
  fi
done

declare -A wantedProgram=()
programCount=$(jq '.programs | length' "$plan")
for ((i = 0; i < programCount; i++)); do
  name=$(jq -r ".programs[$i].name" "$plan")
  source=$(jq -r ".programs[$i].source" "$plan")
  path=$(jq -r ".programs[$i].path" "$plan")
  wantedProgram[$name]=1
  stamp="$programRoot/.state/$name"
  if [ "$(cat "$stamp" 2>/dev/null)" != "$source
$certHash" ]; then
    bash "$scripts/sign-program.sh" "$name" "$source" "$key" "$path" "$programRoot"
    platformVerify "$name" "$path"
    printf '%s\n%s' "$source" "$certHash" >"$stamp"
    changed["program:$name"]=1
  fi
done

for path in "$programRoot"/*; do
  [ -e "$path" ] || continue
  name=$(basename "$path")
  [ -n "${wantedProgram[$name]-}" ] && continue
  rm -f "$path" "$programRoot/.state/$name"
done

# A job is refreshed when anything it depends on, however indirectly, was
# installed or signed anew.
jobCount=$(jq '.jobs | length' "$plan")
for ((i = 0; i < jobCount; i++)); do
  affected="" startIfStopped=""
  while IFS= read -r need; do
    [ -n "${changed[$need]-}" ] && affected=1
    [ -n "${created[$need]-}" ] && startIfStopped=1
  done < <(jq -r ".jobs[$i].needs[]" "$plan")
  [ -n "$affected" ] || continue
  refreshJob "$(jq -r ".jobs[$i].label" "$plan")" "$(jq -r ".jobs[$i].domain" "$plan")" \
    "$(jq -r ".jobs[$i].user // empty" "$plan")" "$startIfStopped"
done

# Only ever warns.
bash "$scripts/permissions.sh" "$plan" || true
