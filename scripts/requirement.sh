# shellcheck shell=bash
# Sourced by the scripts that sign. Builds designated requirements in their
# binary form, so nothing outside the Nix store is needed to produce one.

# Four big-endian bytes as printf %b escapes.
requirementWord() {
  printf '\\0%03o\\0%03o\\0%03o\\0%03o' \
    $(($1 >> 24 & 255)) $(($1 >> 16 & 255)) $(($1 >> 8 & 255)) $(($1 & 255))
}

# Binary form of one of:
#   designated => identifier "<id>"
#   designated => identifier "<id>" and certificate leaf = H"<sha1>"
# magic(4) length(4) kind(4), then the expression in prefix form: opAnd(6)
# opIdent(2) strlen(4) identifier padding opAnchorHash(4) slot(4) hashlen(4)
# hash. Slot 0 is the leaf certificate.
emitRequirement() {
  local LC_ALL=C
  local identifier=$1 file=$2 certHash=${3-} len pad expr="" padding="" n byte
  len=${#identifier}
  pad=$(((4 - len % 4) % 4))
  for ((n = 0; n < pad; n++)); do padding+='\0000'; done

  local ident
  ident=$(requirementWord 2)$(requirementWord "$len")
  local exprLength=$((8 + len + pad))
  if [ -n "$certHash" ]; then
    if ! [[ $certHash =~ ^[0-9a-fA-F]{40}$ ]]; then
      echo "error: certificate hash $certHash is not a SHA-1 digest" >&2
      return 1
    fi
    expr=$(requirementWord 4)$(requirementWord 0)$(requirementWord 20)
    for ((n = 0; n < 40; n += 2)); do
      byte=$((16#${certHash:n:2}))
      expr+=$(printf '\\0%03o' "$byte")
    done
    exprLength=$((4 + exprLength + 32))
    printf '%b%b%s%b%b' \
      "$(requirementWord $((0xfade0c00)))$(requirementWord $((12 + exprLength)))$(requirementWord 1)$(requirementWord 6)" \
      "$ident" "$identifier" "$padding" "$expr" >"$file"
  else
    printf '%b%b%s%b' \
      "$(requirementWord $((0xfade0c00)))$(requirementWord $((12 + exprLength)))$(requirementWord 1)" \
      "$ident" "$identifier" "$padding" >"$file"
  fi
}

# The requirement as text, in the form `codesign -R` reads and
# `rcodesign print-signature-info` prints back.
requirementText() {
  if [ -n "${2-}" ]; then
    printf '(identifier "%s") and (certificate leaf = H"%s")' "$1" "$(printf '%s' "$2" | tr 'A-F' 'a-f')"
  else
    printf 'identifier "%s"' "$1"
  fi
}

# The designated requirement a signed file carries, decoded back to text.
designatedOf() {
  rcodesign print-signature-info "$1" |
    sed -n "s/^ *- 'designated([0-9]*): [0-9]*: \(.*\);'$/\1/p" |
    head -1
}

# Runs rcodesign, keeping its progress output to show only if it fails.
quietly() {
  local log
  log=$(mktemp)
  if ! "$@" >"$log" 2>&1; then
    cat "$log" >&2
    rm -f "$log"
    return 1
  fi
  rm -f "$log"
}

# SHA-1 of the certificate in a PEM file, as bare lowercase hex.
certificateHash() {
  openssl x509 -in "$1" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f'
}
