#!/bin/bash
# install_hutch_links.sh
# Create the select_release and log_search symlinks in a hutch directory, pointing to the
# scripts in the directory this installer lives in (/sdf/home/p/psrel/hutch_scripts).
# Run it as the hutch account (e.g. xppopr). The default hutch directory is
# /sdf/home/<first letter of $USER>/$USER/daq/scripts; pass a directory to override.
# Existing files or links with a different target are renamed to <name>.old
# (or <name>.old.<timestamp> if that already exists) rather than overwritten.

# V 1.0.0
# Released 11/09/26 by RM

# If sourced (". script"), re-run as a normal subprocess so that paths resolve
# correctly and "exit" does not close the calling shell.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    bash "${BASH_SOURCE[0]}" "$@"
    return $?
fi

SCRIPTS=(select_release.sh select_release_daq.sh select_release_ami.sh log_search.sh)

SRC_DIR="$(dirname "$(readlink -f "$0")")"
HUTCH_DIR="${1:-/sdf/home/${USER:0:1}/$USER/daq/scripts}"

if [[ ! -d "$HUTCH_DIR" ]]; then
    echo "Error: hutch directory not found: $HUTCH_DIR" >&2
    exit 1
fi
HUTCH_DIR="$(cd "$HUTCH_DIR" && pwd)"

if [[ "$HUTCH_DIR" == "$SRC_DIR" ]]; then
    echo "Error: hutch directory is the source directory ($SRC_DIR)." >&2
    exit 1
fi

echo "Source:   $SRC_DIR"
echo "Hutch:    $HUTCH_DIR  (user: $USER)"
echo ""

status=0
for name in "${SCRIPTS[@]}"; do
    src="$SRC_DIR/$name"
    dest="$HUTCH_DIR/$name"

    if [[ ! -f "$src" ]]; then
        echo "Error:    $src not found, skipping $name" >&2
        status=1
        continue
    fi

    if [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]]; then
        echo "OK:       $name -> $src (already linked)"
        continue
    fi

    if [[ -e "$dest" || -L "$dest" ]]; then
        backup="$dest.old"
        [[ -e "$backup" || -L "$backup" ]] && backup="$dest.old.$(date +%Y%m%d_%H%M%S)"
        if ! mv "$dest" "$backup"; then
            echo "Error:    could not move existing $dest aside" >&2
            status=1
            continue
        fi
        echo "Moved:    $name -> $(basename "$backup")"
    fi

    if ln -s "$src" "$dest"; then
        echo "Created:  $name -> $src"
    else
        echo "Error:    could not create $dest" >&2
        status=1
    fi
done

exit $status
