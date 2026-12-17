#!/bin/sh
# Stands in for launchctl in the activation check. Logs every call to
# $STUB_DIR/launchctl.log and answers `print <domain>/<label>` from
# $STUB_DIR/state/<label>: running, stopped, or absent for a job not loaded.
echo "$*" >>"$STUB_DIR/launchctl.log"
[ "$1" = print ] || exit 0
label=${2##*/}
[ -f "$STUB_DIR/state/$label" ] || exit 113
if [ "$(cat "$STUB_DIR/state/$label")" = running ]; then
  printf '\tstate = running\n\tpid = 4242\n'
else
  printf '\tstate = not running\n'
fi
