#!/usr/bin/env bash
# Usage: sign-program.sh <identifier> <source> <key> <dest> [staging]
#
# Installs a signed copy of the executable <source> at <dest>, signed with the
# certificate and key in the PEM file <key> under the requirement
#
#   identifier "<identifier>" and certificate leaf = H"<certificate sha1>"
#
# A bare executable is recorded by its path, so <dest> is the fixed path the
# permission is granted to. The copy replaces <dest> by a rename, so a process
# still running the previous copy keeps the file it was started from.
set -euo pipefail

# shellcheck source=requirement.sh
source "$(dirname "${BASH_SOURCE[0]}")/requirement.sh"

id=$1
source=$2
key=$3
dest=$4
staging=${5:-$(dirname "$dest")}

case $(od -An -tx4 -N4 "$source" | tr -d " ") in
feedfacf | cffaedfe | feedface | cefaedfe | cafebabe | bebafeca | cafebabf | bfbafeca) ;;
*)
  echo "error: $source is not a Mach-O executable, so it cannot carry a signature" >&2
  exit 1
  ;;
esac
if [ ! -r "$key" ]; then
  echo "error: cannot read the signing key $key" >&2
  exit 1
fi
certHash=$(certificateHash "$key")

mkdir -p "$staging" "$(dirname "$dest")"
work=$(mktemp -d "$staging/.sign.XXXXXX")
trap 'rm -rf "$work"' EXIT

cp "$source" "$work/program"
chmod u+w "$work/program"
emitRequirement "$id" "$work/requirement.bin" "$certHash"
echo "$id: signing $source"
rcodesign sign \
  --pem-file "$key" \
  --timestamp-url none \
  --binary-identifier "$id" \
  --code-requirements-file "$work/requirement.bin" \
  "$work/program"

want=$(requirementText "$id" "$certHash")
got=$(designatedOf "$work/program")
if [ "$got" != "$want" ]; then
  echo "error: $id came out under the requirement ${got:-<none>}, not $want" >&2
  exit 1
fi

chmod 555 "$work/program"
mv -f "$work/program" "$dest"
