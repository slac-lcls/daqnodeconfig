#!/bin/bash
# select_release_ami.sh
# Interactively select an AMI/analysis software release and create a setup_env_ana.sh symlink
# in the hutch directory (where the symlink to this script lives) pointing to the chosen release's setup_env_ana.sh.
# Releases are taken from the hutch's own $BASE_REL_DIR/$hutch/psana.
# A shared release_history.xml file in the hutch directory records each
# selection, tagged with the link name it applies to. The last 5 selections are
# kept PER LINK (e.g. setup_env_ana.sh and setup_env_ana_split.sh are trimmed independently,
# and separately from the setup_env*.sh links written by the other select_release scripts).
# The hutch name is inferred from $USER (e.g. xppopr -> xpp) to locate ../rel/$hutch/psana.

# V 1.1.0
# Released 09/10/26 by RM

# If sourced (". script"), re-run as a normal subprocess so that paths resolve
# correctly and "exit" does not close the calling shell.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    bash "${BASH_SOURCE[0]}" "$@"
    return $?
fi

BASE_REL_DIR="/sdf/group/lcls/ds/ana/sw/conda2/rel"

# The script lives in /sdf/home/p/psrel/hutch_scripts and is run through a
# symlink in each hutch (e.g. /sdf/home/x/xppopr/daq/scripts). The setup link
# and history file are written next to that symlink, not next to the real file.
HUTCH_DIR="$(cd "$(dirname "$0")" && pwd)"
REAL_DIR="$(dirname "$(readlink -f "$0")")"
if [[ "$HUTCH_DIR" == "$REAL_DIR" ]]; then
    echo "Error: run this script via the symlink in the hutch directory" >&2
    echo "       (e.g. /sdf/home/x/xppopr/daq/scripts/$(basename "$0"))." >&2
    exit 1
fi
cd "$HUTCH_DIR" || { echo "Error: cannot cd to $HUTCH_DIR" >&2; exit 1; }
echo "Location: $HUTCH_DIR"
LINK_NAME="setup_env_ana${1:+_$1}.sh"
HISTORY_FILE="release_history.xml"
MAX_HISTORY=5

# Known LCLS hutch prefixes
HUTCHES=(xpp xcs mfx mec cxi tmo rix neo txi ued hxr sxr kfe lfe det)

# Detect hutch from username
hutch=""
for h in "${HUTCHES[@]}"; do
    if [[ "$USER" == "${h}"* ]]; then
        hutch="$h"
        break
    fi
done

if [[ -z "$hutch" ]]; then
    echo "Could not detect hutch from username '$USER'."
    read -r -p "Enter hutch name: " hutch
    if [[ -z "$hutch" ]]; then
        echo "Error: no hutch name provided." >&2
        exit 1
    fi
fi

echo "Hutch:    $hutch  (user: $USER)"
RELEASES_DIR="$BASE_REL_DIR/$hutch/psana"

# Verify releases directory exists
if [[ ! -d "$RELEASES_DIR" ]]; then
    echo "Error: releases directory not found: $RELEASES_DIR" >&2
    exit 1
fi

# Collect available releases (directories only)
mapfile -t releases < <(ls -1d "$RELEASES_DIR"/lcls2_*/  2>/dev/null | xargs -n1 basename | sort)

if [[ ${#releases[@]} -eq 0 ]]; then
    echo "No releases found in $RELEASES_DIR" >&2
    exit 1
fi

# Capture current release from existing symlink before any changes
previous_release="none"
if [[ -L "$LINK_NAME" ]]; then
    previous_release=$(basename "$(dirname "$(readlink "$LINK_NAME")")")
    echo "Current:  $previous_release  ($LINK_NAME -> $(readlink "$LINK_NAME"))"

    # Show previous release from XML history (last recorded <previous_release>
    # for THIS link specifically -- the file is shared across multiple links)
    if [[ -f "$HISTORY_FILE" ]]; then
        recorded_previous=$(awk -v want="$LINK_NAME" '
            /<selection>/        { buf=""; link=""; prev=""; in_block=1 }
            in_block              { buf = buf $0 "\n" }
            /<link>/              { line=$0; sub(/.*<link>/,"",line); sub(/<\/link>.*/,"",line); link=line }
            /<previous_release>/  { line=$0; sub(/.*<previous_release>/,"",line); sub(/<\/previous_release>.*/,"",line); prev=line }
            /<\/selection>/       { in_block=0; if (link == want) last_prev = prev }
            END { print last_prev }
        ' "$HISTORY_FILE")
        echo "Previous: ${recorded_previous:-none}"
    fi
    echo ""
fi

# Rebuild release_history.xml keeping only the most recent $MAX_HISTORY
# <selection>...</selection> blocks *per <link> value*, since one history file
# is shared across every setup_env*.sh link (including the _daq and _ana ones). Original chronological order is
# preserved. Always writes to a temp file first and moves it into place, so
# the source is never truncated before it's read.
trim_history() {
    local tmp
    tmp=$(mktemp) || { echo "Error: could not create temp file" >&2; return 1; }

    awk -v max="$MAX_HISTORY" '
        /<selection>/    { n++; buf=""; link=""; in_block=1 }
        in_block          { buf = buf $0 "\n" }
        /<link>/          { line=$0; sub(/.*<link>/,"",line); sub(/<\/link>.*/,"",line); link=line }
        /<\/selection>/   { in_block=0; blocks[n]=buf; linkof[n]=link; total[link]++ }
        END {
            print "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            print "<release_history>"
            for (i = 1; i <= n; i++) {
                l = linkof[i]
                seen[l]++
                # keep only if this block is within the last "max" for its link
                if (total[l] - seen[l] < max) printf "%s", blocks[i]
            }
            print "</release_history>"
        }
    ' "$HISTORY_FILE" > "$tmp" && mv "$tmp" "$HISTORY_FILE"
}

PS3=$'\nSelect a release (number): '
select choice in "Cancel" "${releases[@]}"; do
    case "$choice" in
        Cancel)
            echo "Cancelled."
            exit 0
            ;;
        "")
            echo "Invalid selection, try again."
            ;;
        *)
            target="$RELEASES_DIR/$choice/setup_env_ana.sh"
            if [[ ! -f "$target" ]]; then
                echo "Warning: setup_env_ana.sh not found in $RELEASES_DIR/$choice" >&2
                read -r -p "Create symlink anyway? [y/N] " confirm
                [[ "$confirm" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 1; }
            fi
            ln -sf "$target" "$LINK_NAME"
            echo "Created:  $LINK_NAME -> $target"

            # Append selection to XML history
            timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
            if [[ ! -f "$HISTORY_FILE" ]]; then
                printf '<?xml version="1.0" encoding="UTF-8"?>\n<release_history>\n</release_history>\n' > "$HISTORY_FILE"
            fi
            # Insert new entry before closing tag
            entry="  <selection>\n    <link>$LINK_NAME</link>\n    <hutch>$hutch</hutch>\n    <previous_release>$previous_release</previous_release>\n    <timestamp>$timestamp</timestamp>\n    <release>$choice</release>\n  </selection>"
            sed -i "s|</release_history>|${entry}\n</release_history>|" "$HISTORY_FILE"

            # Trim to the last $MAX_HISTORY entries only after a successful selection
            trim_history
            echo "Recorded: $HISTORY_FILE"

            break
            ;;
    esac
done
