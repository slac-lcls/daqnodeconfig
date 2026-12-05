#!/bin/bash
#
# Clone a dated release into the daq and psana folders of one hutch, or of all:
#   <REL_ROOT>/<hutch>/daq/lcls2_<DATE>
#   <REL_ROOT>/<hutch>/psana/lcls2_<DATE>
#   <REL_ROOT>/<hutch>/psana/ami_<DATE>
#
# Usage: install_release_hutch.sh <hutch|all> [DATE] [--daq|--psana] [--no-build] [--no-tag]
#   all = every hutch in HUTCHES. DATE defaults to today (MMDDYY).
#   --daq / --psana install only that folder; default is both.
#   Each clone is built, like install_release_daq.sh /
#   install_release_ana.sh; --no-build only clones.
#
# All clones of one run are pinned to the same lcls2 and ami commits, taken
# from GitHub when the run starts. Once everything is installed, those commits
# are tagged <hutch>-<YYYYMMDD> (all-<YYYYMMDD> for all; -2, -3, ... if taken)
# and the tags pushed to GitHub through the tag_repo_* clones, like the
# existing xpp-YYYYMMDD tags. --no-tag skips this.

set -euo pipefail

HUTCHES="tmo rix xpp mfx txi ued"
REL_ROOT="${REL_ROOT:-/sdf/group/lcls/ds/ana/sw/conda2/rel}"
LCLS2_URL="https://github.com/slac-lcls/lcls2.git"
AMI_URL="https://github.com/slac-lcls/ami.git"
TAG_REPO_LCLS2="$REL_ROOT/tag_repo_lcls2/lcls2"
TAG_REPO_AMI="$REL_ROOT/tag_repo_ami/ami"

usage() {
    echo "Usage: ${0##*/} <hutch|all> [DATE] [--daq|--psana] [--no-build] [--no-tag]   (hutch: ${HUTCHES// /, })"
}

HUTCH=""
DATE=$(date +'%m%d%y')
BUILD=true
TAG=true
DO_DAQ=true
DO_PSANA=true
for arg in "$@"; do
    case "$arg" in
        --no-build) BUILD=false ;;
        --no-tag) TAG=false ;;
        --daq) DO_PSANA=false ;;
        --psana) DO_DAQ=false ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "Unknown option: $arg" >&2; usage >&2; exit 2 ;;
        *)
            if [ -z "$HUTCH" ]; then HUTCH="$arg"; else DATE="$arg"; fi
            ;;
    esac
done

if [ "$DO_DAQ" = false ] && [ "$DO_PSANA" = false ]; then
    echo "--daq and --psana cannot be used together (default is both)." >&2
    exit 2
fi

if [ "$HUTCH" = all ]; then
    TARGETS="$HUTCHES"
elif [ -n "$HUTCH" ] && [[ " $HUTCHES " == *" $HUTCH "* ]]; then
    TARGETS="$HUTCH"
else
    usage >&2
    exit 2
fi

if [ "$(whoami)" != "psrel" ]; then
    echo "Script must be run as user: psrel"
    exit 255
fi

# Folders to be created for hutch $1, one per line.
targets_of() {
    [ "$DO_DAQ" = false ] || echo "$REL_ROOT/$1/daq/lcls2_$DATE"
    [ "$DO_PSANA" = false ] || printf '%s\n' "$REL_ROOT/$1/psana/lcls2_$DATE" "$REL_ROOT/$1/psana/ami_$DATE"
}

# Check every target of every hutch before cloning anything, so a clash
# leaves nothing half done.
clash=false
for h in $TARGETS; do
    while IFS= read -r d; do
        if [ -e "$d" ]; then
            echo "$d already exists"
            clash=true
        fi
    done < <(targets_of "$h")
done
[ "$clash" = false ] || exit 1

# Tag date: from DATE when it is MMDDYY (as the folder names), else today.
if [[ "$DATE" =~ ^([0-9]{2})([0-9]{2})([0-9]{2})$ ]]; then
    TAG_DATE="20${BASH_REMATCH[3]}${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
else
    TAG_DATE=$(date +'%Y%m%d')
fi

if [ "$TAG" = true ]; then
    for r in "$TAG_REPO_LCLS2" $([ "$DO_PSANA" = false ] || echo "$TAG_REPO_AMI"); do
        if ! git -C "$r" rev-parse --git-dir >/dev/null 2>&1; then
            echo "Tag repo $r not found (use --no-tag to skip tagging)." >&2
            exit 1
        fi
    done
fi

# Pin every clone of this run to the same commits, so one tag fits them all.
LCLS2_COMMIT=$(git ls-remote "$LCLS2_URL" HEAD | cut -f1)
AMI_COMMIT=""
[ "$DO_PSANA" = false ] || AMI_COMMIT=$(git ls-remote "$AMI_URL" HEAD | cut -f1)
if [ -z "$LCLS2_COMMIT" ] || { [ "$DO_PSANA" = true ] && [ -z "$AMI_COMMIT" ]; }; then
    echo "Could not read the current commit from GitHub." >&2
    exit 1
fi
echo "lcls2 commit: $LCLS2_COMMIT"
[ -z "$AMI_COMMIT" ] || echo "ami commit:   $AMI_COMMIT"

# Clone $1 into $2 and move it to commit $3.
clone_at() {
    git clone "$1" "$2"
    git -C "$2" reset -q --hard "$3"
}

install_daq() {
    local DAQ_DIR="$REL_ROOT/$1/daq"

    mkdir -p "$DAQ_DIR"
    clone_at "$LCLS2_URL" "$DAQ_DIR/lcls2_$DATE" "$LCLS2_COMMIT"

    if [ "$BUILD" = true ]; then
        # Builds run in a subshell so the daq and ana environments don't mix.
        # setup_env_*.sh are not written for set -u, so it is turned off around them.
        (
            set +u
            cd "$DAQ_DIR/lcls2_$DATE"
            source ./setup_env_daq.sh
            ./clean_lcls2.sh
            ./build_all.sh
        )
    fi
}

install_psana() {
    local PSANA_DIR="$REL_ROOT/$1/psana"

    mkdir -p "$PSANA_DIR"
    clone_at "$LCLS2_URL" "$PSANA_DIR/lcls2_$DATE" "$LCLS2_COMMIT"
    clone_at "$AMI_URL" "$PSANA_DIR/ami_$DATE" "$AMI_COMMIT"

    if [ "$BUILD" = true ]; then
        (
            set +u
            cd "$PSANA_DIR/lcls2_$DATE"
            source ./setup_env_ana.sh
            ./clean_lcls2.sh
            ./build_all.sh
            cd "$PSANA_DIR/ami_$DATE"
            ./build_all.sh
        )
    fi
}

# True if tag $1 exists in tag repo $2, locally or on GitHub.
tag_taken() {
    git -C "$2" rev-parse -q --verify "refs/tags/$1" >/dev/null ||
        [ -n "$(git -C "$2" ls-remote --tags origin "refs/tags/$1")" ]
}

# Tag commit $3 as $1 in tag repo $2 and push it. $4 is the clone holding the
# commit; the rest are the installed paths, listed in the tag message.
tag_and_push() {
    local name="$1" repo="$2" commit="$3" src="$4" msg p
    shift 4
    msg="Tag for $LABEL install"$'\n'"Commit: $commit"$'\n'"Repo: ${1##*/}"
    for p in "$@"; do msg+=$'\n'"Path: $p"; done
    git -C "$repo" fetch -q "$src" "$commit"
    git -C "$repo" tag -a "$name" -m "$msg" "$commit"
    git -C "$repo" push -q origin "refs/tags/$name"
    echo "Tagged ${repo##*/} $commit as $name"
}

for h in $TARGETS; do
    [ "$DO_DAQ" = false ] || install_daq "$h"
    [ "$DO_PSANA" = false ] || install_psana "$h"
    echo "Done $h: $(targets_of "$h" | paste -sd ' ')"
done

[ "$TAG" = true ] || exit 0

# Only reached when every clone (and build) succeeded: set -e stops earlier.
if [ "$HUTCH" = all ]; then LABEL=all; else LABEL="$HUTCH"; fi
lcls2_paths=() ami_paths=()
for h in $TARGETS; do
    [ "$DO_DAQ" = false ] || lcls2_paths+=("$REL_ROOT/$h/daq/lcls2_$DATE")
    if [ "$DO_PSANA" = true ]; then
        lcls2_paths+=("$REL_ROOT/$h/psana/lcls2_$DATE")
        ami_paths+=("$REL_ROOT/$h/psana/ami_$DATE")
    fi
done

# One name for both repos, free in each.
TAG_NAME="$LABEL-$TAG_DATE"
n=2
while tag_taken "$TAG_NAME" "$TAG_REPO_LCLS2" ||
      { [ "$DO_PSANA" = true ] && tag_taken "$TAG_NAME" "$TAG_REPO_AMI"; }; do
    TAG_NAME="$LABEL-$TAG_DATE-$n"
    n=$((n + 1))
done

tag_and_push "$TAG_NAME" "$TAG_REPO_LCLS2" "$LCLS2_COMMIT" "${lcls2_paths[0]}" "${lcls2_paths[@]}"
[ "$DO_PSANA" = false ] ||
    tag_and_push "$TAG_NAME" "$TAG_REPO_AMI" "$AMI_COMMIT" "${ami_paths[0]}" "${ami_paths[@]}"
