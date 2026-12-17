#!/usr/bin/env bash
# Usage: analyze.sh <source> <work> <manifest>
#
# Decides, at build time, everything about how <source> is installed and signed
# outside the store, and refuses a package that cannot be given a stable
# identity. <work> receives the copy the decisions are made on, laid out exactly
# as install.sh lays out the installed one; <manifest> receives the decisions.
# Nothing is signed here: the key that signs is not readable by builds.
set -euo pipefail

source=$1
out=$2
manifest=$3
allowUnsupported=${allowUnsupported:-}

unsupported() {
  if [ -n "$allowUnsupported" ]; then
    echo "warning: $1" >&2
    return 0
  fi
  echo "error: $1" >&2
  echo "pass allowUnsupported = true to accept this package unsigned" >&2
  exit 1
}

rsync --archive --copy-unsafe-links "$source/" "$out/"
chmod -R u+w "$out"

# A second copy of a bundle executable outside the bundle is identified by its
# own path, so a grant made against the bundle does not reach it.
links=()
shopt -s nullglob
for app in "$out"/Applications/*.app; do
  for exe in "$app"/Contents/MacOS/*; do
    [ -f "$exe" ] || continue
    for dup in "$out"/bin/*; do
      { [ -f "$dup" ] && [ ! -L "$dup" ]; } || continue
      cmp -s "$exe" "$dup" || continue
      echo "bin/$(basename "$dup"): linking into $(basename "$app"), a second copy would keep its own identity"
      target="../Applications/$(basename "$app")/Contents/MacOS/$(basename "$exe")"
      ln -sf "$target" "$dup"
      links+=("$(jq -n --arg path "${dup#"$out/"}" --arg target "$target" '{path: $path, target: $target}')")
    done
  done
done

isMachO() {
  case $(od -An -tx4 -N4 "$1" | tr -d " ") in
  feedfacf | cffaedfe | feedface | cefaedfe | cafebabe | bebafeca | cafebabf | bfbafeca) return 0 ;;
  *) return 1 ;;
  esac
}

# rcodesign seals these without signing them, even when they are Mach-O
# (code_resources.rs omit rules and bundle_signing.rs exclusions), so a rewrite
# would leave a signature its bytes no longer match.
notResigned() {
  local app=$1 path=$2 root dir rel
  # The rules are relative to the nearest bundle rcodesign signs on its own.
  root=$app
  dir=$(dirname "$path")
  # rcodesign never takes an app's own Contents for a bundle.
  while [[ $dir == "$app"/* ]]; do
    if [ "$dir" != "$app/Contents" ] && isBundle "$dir"; then
      root=$dir
      break
    fi
    dir=$(dirname "$dir")
  done
  if [ -d "$root/Contents" ]; then
    rel=${path#"$root/Contents/"}
  else
    rel=${path#"$root/"}
  fi
  case $rel in
  .DS_Store | */.DS_Store | Info.plist | PkgInfo | CodeResources | CodeResources/* | _MASReceipt | _MASReceipt/* | _CodeSignature/* | *.lproj/locversion.plist) return 0 ;;
  *) return 1 ;;
  esac
}

insideNestedBundle() {
  local app=$1 dir
  dir=$(dirname "$2")
  while [[ $dir == "$app"/* ]]; do
    [ "$dir" != "$app/Contents" ] && isBundle "$dir" && return 0
    dir=$(dirname "$dir")
  done
  return 1
}

# Converted to XML rather than read where it lies: an Info.plist may be in the
# binary format, which has no text for a reader to match against.
plistString() {
  plistutil -i "$1" -f xml -o - 2>/dev/null |
    xmllint --xpath "string(/plist/dict/key[.=\"$2\"]/following-sibling::*[1][self::string])" - 2>/dev/null
}

# An empty string is still a string to rcodesign, so presence is asked apart.
plistHasString() {
  plistutil -i "$1" -f xml -o - 2>/dev/null |
    xmllint --xpath "/plist/dict/key[.=\"$2\"]/following-sibling::*[1][self::string]" - >/dev/null 2>&1
}

# The test rcodesign itself applies when it discovers nested bundles, which it
# signs on their own under their own identifier. Anything that fails it is a
# plain directory to rcodesign, so it is walked into here too.
isBundle() {
  local plist
  if [ -f "$1/Resources/Info.plist" ]; then
    plist=$1/Resources/Info.plist
  elif [[ $1 == *.framework ]] && [ -f "$1/Info.plist" ]; then
    plist=$1/Info.plist
  elif [ -d "$1/Contents" ]; then
    plist=$1/Contents/Info.plist
  else
    plist=$1/Info.plist
  fi
  [ -f "$plist" ] || return 1
  plistutil -i "$plist" -f xml -o - 2>/dev/null | xmllint --xpath '/plist/dict' - >/dev/null 2>&1 || return 1
  if plistHasString "$plist" CFBundlePackageType; then
    [ "$(plistString "$plist" CFBundlePackageType)" != dSYM ]
  else
    plistHasString "$plist" CFBundleIdentifier
  fi
}

# codesign seals everything under Contents/MacOS as code, so a bundle with a
# script anywhere in there cannot be sealed by any signer, rcodesign included.
scanMacOS() {
  local app=$1 dir entry target
  local -A seen=()
  executables=()
  unsignable=""
  local -a pending=("$app/Contents/MacOS")
  while [ ${#pending[@]} -gt 0 ]; do
    dir=${pending[0]}
    pending=("${pending[@]:1}")
    for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
      target=$entry
      if [ -L "$entry" ]; then
        if ! target=$(readlink -f "$entry" 2>/dev/null); then
          unsignable="$unsignable ${entry#"$app/Contents/MacOS/"}"
          continue
        fi
        # A link to a directory could reach code that rcodesign signs under
        # its own identity, so it is not followed; a link into a nested bundle
        # would put this bundle's identity on code signed under that one's.
        if [ -d "$target" ] || [[ $target != "$app"/* ]] || [ ! -f "$target" ] || insideNestedBundle "$app" "$target"; then
          unsignable="$unsignable ${entry#"$app/Contents/MacOS/"}"
          continue
        fi
      fi
      if [ -d "$target" ]; then
        isBundle "$target" || pending+=("$target")
      elif [ -f "$target" ]; then
        # rcodesign reads ':' and '@' in a scoped path as its own syntax, so
        # such a Mach-O cannot be named to it.
        if ! isMachO "$target" || [[ ${target#"$app/"} == *[:@]* ]] || notResigned "$app" "$target"; then
          unsignable="$unsignable ${entry#"$app/Contents/MacOS/"}"
        elif [ -z "${seen[$target]-}" ]; then
          seen[$target]=1
          executables+=("${target#"$app/"}")
        fi
      fi
    done
  done
}

apps=("$out"/Applications/*.app)
if [ ${#apps[@]} -eq 0 ]; then
  unsupported "$source has no .app under Applications, so nothing here can be given an identity"
fi

# Decided before anything else: a bundle this does not sign, whether it keeps a
# vendor signature or is passed through as unsupported, has to keep every byte
# it came with.
declare -A mode=() identifier=()
for app in "${apps[@]}"; do
  name=$(basename "$app")
  plist="$app/Contents/Info.plist"

  # Only the main executable says who signed the app: a bundled framework may
  # carry its own vendor's signature over an app that is otherwise ad-hoc. A
  # main executable that is not a Mach-O carries no signature of its own, so
  # the bundle as a whole is asked instead.
  signed=$app
  main=""
  [ -f "$plist" ] && main=$(plistString "$plist" CFBundleExecutable)
  if [ -n "$main" ] && [ -f "$app/Contents/MacOS/$main" ] && isMachO "$app/Contents/MacOS/$main"; then
    signed="$app/Contents/MacOS/$main"
  fi
  # Piping rcodesign reports SIGPIPE as a signing failure. Non-zero exit means
  # the file is unreadable (unsigned ones succeed), so do not fall through.
  if ! rcodesign print-signature-info "$signed" >info.yaml 2>info.err; then
    echo "error: $name: cannot read the existing signature:" >&2
    cat info.err >&2
    exit 1
  fi
  if grep -q '^ *team_name:' info.yaml; then
    mode[$app]=vendor
    continue
  fi
  scanMacOS "$app"
  if [ -n "$unsignable" ]; then
    unsupported "$name: Contents/MacOS holds files that are not Mach-O:$unsignable"
    mode[$app]=unsupported
    continue
  fi

  # rcodesign identifies a bundle by CFBundleIdentifier, so the requirement has
  # to name that and not whatever the existing signature happens to say.
  id=""
  [ -f "$plist" ] && id=$(plistString "$plist" CFBundleIdentifier)
  if [ -z "$id" ]; then
    echo "error: $name has no readable CFBundleIdentifier" >&2
    exit 1
  fi
  # The install rewrites the plist, but an identity that names a store path is
  # the instability this exists to remove, not one to carry over.
  if [[ $id == *"$source"* ]]; then
    echo "error: $name: CFBundleIdentifier names $source, so it cannot be a stable identity" >&2
    exit 1
  fi
  identifier[$app]=$id
  mode[$app]=sign
done

# Looked up rather than read off the path: the copy itself may be named
# <App>.app, so the first ".app/" in a path is not the bundle.
appOf() {
  local app
  for app in "${apps[@]}"; do
    [[ $1 == "$app"/* ]] && printf '%s' "$app" && return 0
  done
  return 1
}

leftAlone() {
  local app
  for app in "${!mode[@]}"; do
    [[ ${mode[$app]} != sign && $1 == "$app"/* ]] && return 0
  done
  return 1
}

# The install repoints every reference to the source to the install path,
# which has the same length, so a Mach-O inside a bundle that gets signed
# can be rewritten in place and is rebuilt by the signer afterwards. Binaries
# outside a bundle pointing to the source could execute the unsigned original,
# and nothing signs them after a rewrite. Any other binary file keeps whatever
# internal checksums it has and is left as it is.
rewrite=()
escapes=""
sealedOnly=""
while IFS= read -r -d "" f; do
  app=$(appOf "$f" || true)
  if leftAlone "$f"; then
    continue
  elif grep -qI "" "$f"; then
    rewrite+=("${f#"$out/"}")
  elif [ -z "$app" ]; then
    escapes="$escapes  $f
"
  elif ! isMachO "$f"; then
    continue
  elif notResigned "$app" "$f"; then
    sealedOnly="$sealedOnly  $f
"
  else
    rewrite+=("${f#"$out/"}")
  fi
done < <(grep -rlaZF "$source" "$out" 2>/dev/null || true)

failed=""
if [ -n "$escapes" ]; then
  echo "error: these binaries name this package's own store path from outside the bundle," >&2
  echo "so they can reach the unsigned original and the path cannot be rewritten in place:" >&2
  printf '%s' "$escapes" >&2
  failed=1
fi
if [ -n "$sealedOnly" ]; then
  echo "error: these binaries name $source but sit where rcodesign seals without signing," >&2
  echo "so a rewrite would leave a signature their bytes no longer match:" >&2
  printf '%s' "$sealedOnly" >&2
  failed=1
fi
[ -z "$failed" ] || exit 1

appEntries=()
for app in "${apps[@]}"; do
  name=$(basename "$app")
  executables=()
  case ${mode[$app]} in
  vendor)
    echo "$name: keeping the vendor signature, its requirement is already stable"
    ;;
  sign)
    # A wrapper in Contents/MacOS execs a sibling, and the kernel holds that
    # sibling, so every Mach-O there needs the bundle's identity.
    scanMacOS "$app"
    echo "$name: to be signed as \"${identifier[$app]}\""
    ;;
  esac
  appEntries+=("$(
    jq -n \
      --arg path "${app#"$out/"}" \
      --arg mode "${mode[$app]}" \
      --arg identifier "${identifier[$app]-}" \
      --args '{path: $path, mode: $mode, identifier: $identifier, executables: $ARGS.positional}' \
      "${executables[@]}"
  )")
done

jq -n \
  --arg source "$source" \
  --argjson links "$(printf '%s\n' "${links[@]}" | jq -s 'map(select(. != null))')" \
  --argjson rewrite "$(printf '%s\0' "${rewrite[@]}" | jq -Rs 'split("\u0000") | map(select(. != ""))')" \
  --argjson apps "$(printf '%s\n' "${appEntries[@]}" | jq -s 'map(select(. != null))')" \
  '{source: $source, links: $links, rewrite: $rewrite, apps: $apps}' >"$manifest"
