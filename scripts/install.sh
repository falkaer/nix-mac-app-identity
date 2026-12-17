#!/usr/bin/env bash
# Usage: install.sh <manifest> <key> <dest> [staging]
#
# Installs the package a manifest from analyze.sh describes at <dest>, which
# has to be exactly as long as the package's store path: every reference to the
# store path is rewritten in place to <dest>, then every bundle the manifest
# marks for signing is signed with the certificate and key in the PEM file <key>
# under the requirement
#
#   identifier "<bundle id>" and certificate leaf = H"<certificate sha1>"
#
# The copy is assembled under <staging> (default: next to <dest>) and moved to
# <dest> only once it is complete and verified, so <dest> never holds a
# half-signed package.
set -euo pipefail

# shellcheck source=requirement.sh
source "$(dirname "${BASH_SOURCE[0]}")/requirement.sh"

manifest=$1
key=$2
dest=$3
staging=${4:-$(dirname "$dest")}

source=$(jq -r .source "$manifest")
if [ ${#dest} -ne ${#source} ]; then
  echo "error: $dest and $source differ in length, so references to one cannot be rewritten in place to the other" >&2
  exit 1
fi
if [ ! -r "$key" ]; then
  echo "error: cannot read the signing key $key" >&2
  exit 1
fi
certHash=$(certificateHash "$key")

mkdir -p "$staging"
work=$(mktemp -d "$staging/.install.XXXXXX")
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
pkg=$work/pkg

rsync --archive --copy-unsafe-links "$source/" "$pkg/"
chmod -R u+w "$pkg"

while IFS=$'\t' read -r path target; do
  ln -sf "$target" "$pkg/$path"
done < <(jq -r '.links[] | [.path, .target] | @tsv' "$manifest")

while IFS= read -r -d "" rel; do
  SOURCE=$source DEST=$dest perl -0777 -pi -e 's/\Q$ENV{SOURCE}\E/$ENV{DEST}/g' "$pkg/$rel"
  if grep -qaF "$source" "$pkg/$rel"; then
    echo "error: $rel still names $source after the rewrite" >&2
    exit 1
  fi
done < <(jq -j '.rewrite[] | . + "\u0000"' "$manifest")

count=$(jq '.apps | length' "$manifest")
for ((i = 0; i < count; i++)); do
  [ "$(jq -r ".apps[$i].mode" "$manifest")" = sign ] || continue
  app=$pkg/$(jq -r ".apps[$i].path" "$manifest")
  name=$(basename "$app")
  id=$(jq -r ".apps[$i].identifier" "$manifest")
  mapfile -t executables < <(jq -r ".apps[$i].executables[]" "$manifest")

  emitRequirement "$id" "$work/requirement.bin" "$certHash"
  echo "$name: signing as \"$id\""
  # Nested Mach-Os inherit neither identifier nor requirement from the main
  # scope, so each is named to rcodesign.
  scoped=()
  for exe in "${executables[@]}"; do
    scoped+=(--binary-identifier "$exe:$id" --code-requirements-file "$exe:$work/requirement.bin")
  done
  rcodesign sign \
    --pem-file "$key" \
    --timestamp-url none \
    --binary-identifier "$id" \
    --code-requirements-file "$work/requirement.bin" \
    "${scoped[@]}" \
    "$app"

  want=$(requirementText "$id" "$certHash")
  for exe in "${executables[@]}"; do
    got=$(designatedOf "$app/$exe")
    if [ "$got" != "$want" ]; then
      echo "error: $name/$exe came out under the requirement ${got:-<none>}," >&2
      echo "not $want" >&2
      exit 1
    fi
  done
done

chmod -R go-w "$pkg"
if [ -e "$dest" ] || [ -L "$dest" ]; then
  mv "$dest" "$work/old"
fi
mv "$pkg" "$dest"
