#!/bin/bash
# select_release.sh
# Run both release selectors for this hutch, one after the other:
#   select_release_daq.sh -> setup_env_daq${1:+_$1}.sh  (release's setup_env_daq.sh)
#   select_release_ami.sh -> setup_env_ana${1:+_$1}.sh  (release's setup_env_ana.sh)
# Like the individual scripts, it lives in /sdf/home/p/psrel/hutch_scripts and is
# run through a symlink in the hutch directory (e.g. /sdf/home/x/xppopr/daq/scripts),
# which must also contain the select_release_daq.sh and select_release_ami.sh symlinks.
# An optional argument is passed to both scripts.

# V 2.0.0
# Released 11/09/26 by RM

# If sourced (". script"), re-run as a normal subprocess so that paths resolve
# correctly and "exit" does not close the calling shell.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    bash "${BASH_SOURCE[0]}" "$@"
    return $?
fi

HUTCH_DIR="$(cd "$(dirname "$0")" && pwd)"
REAL_DIR="$(dirname "$(readlink -f "$0")")"
if [[ "$HUTCH_DIR" == "$REAL_DIR" ]]; then
    echo "Error: run this script via the symlink in the hutch directory" >&2
    echo "       (e.g. /sdf/home/x/xppopr/daq/scripts/$(basename "$0"))." >&2
    exit 1
fi

status=0
for kind in daq ami; do
    script="$HUTCH_DIR/select_release_${kind}.sh"
    echo "===== ${kind^^} release ====="
    if [[ ! -x "$script" ]]; then
        echo "Error: $script not found or not executable" >&2
        status=1
        continue
    fi
    "$script" "$@" || status=1
    echo ""
done

exit $status
