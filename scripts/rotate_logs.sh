#!/usr/bin/env bash
#
# rotate_logs.sh
#
# Compresses log files older than $COMPRESS_DAYS days,
# and deletes files (compressed or not) older than $DELETE_DAYS days.
#
# Designed to run from cron. Assumes a directory tree like:
#   $LOG_ROOT/<year>/<month>/*.log
#
# IMPORTANT: LOG_ROOT is expected to be a folder (e.g. a user's home dir)
# that ALSO contains other, unrelated stuff (dotfiles, other directories,
# etc). To avoid touching any of that, this script only ever looks inside
# subdirectories of LOG_ROOT whose name is exactly 4 digits (e.g. 2025,
# 2026, 2027...). Anything else directly under LOG_ROOT is left alone,
# and no assumption is made about which years currently exist -- new
# year folders (2027, 2028, ...) are picked up automatically as they
# appear, with no script changes needed.
#
# This version tracks before/after byte counts so it can report:
#   - how many files were compressed, and how much disk space that
#     compression step recovered (size before zstd minus size after zstd)
#   - how many files were deleted, and how much disk space that freed
#     (sum of the size of every file removed)
#
# Note on the deletion clock: zstd preserves the source file's mtime on
# the .zst it writes, so compressing a file does NOT reset its age. A
# file is deleted $DELETE_DAYS days after it was last written, whether or
# not it got compressed along the way. That is the intended behaviour.

set -euo pipefail

# ---- Config -----------------------------------------------------------
COMPRESS_DAYS=5                    # compress files older than this (days)
DELETE_DAYS=90                     # delete files older than this (days)
FILE_PATTERN="*.log"               # which files to consider "log files"
COMPRESS_EXT="zst"                 # extension added by the compressor below
YEAR_DIR_PATTERN='[0-9][0-9][0-9][0-9]'  # glob matching year folder names (e.g. 2026)
SCRIPT_LOG_MAX=10M                 # keep only the last this-much of SCRIPT_LOG
REMOVE_EMPTY_DIRS=true             # clean up empty year/month dirs after deleting

# Our own log lives next to the script, not in the cwd: from cron the cwd is
# whatever HOME happens to be, so a bare relative name would scatter logs.
SCRIPT_DIR="/sdf/group/lcls/ds/tools/logrotate/"
# ------------------------------------------------------------------------

# ---- Argument parsing ---------------------------------------------------
# One required positional argument, accepted in either of two forms:
#
#   a hutch name     xpp  ->  /sdf/home/x/xppopr/daq/logs
#   an absolute path /sdf/home/x/xppopr/daq/logs  (used verbatim)
#
# The path form is what the existing per-hutch wrapper scripts pass, so both
# are supported rather than breaking them.

DRY_RUN=false
HUTCH=""
LOG_ROOT=""

usage() {
    cat <<EOF
Usage: ${0##*/} <hutch> [-n|--dry-run]

  <hutch>     hutch name, e.g. 'xpp', expanded to
              /sdf/home/<first-letter>/<hutch>opr/daq/logs

Options:
  -n, --dry-run   report what would be done, but change nothing
  -h, --help      show this message
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -n|--dry-run)
            DRY_RUN=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            # Anything else is a hutch name. Constrained to lowercase
            # alphanumerics so a stray argument can't turn into a surprising
            # path (../, globs, absolute-ish junk) once it is interpolated.
            HUTCH="$1"
            case "$HUTCH" in
                [a-z][a-z0-9]*) ;;
                *)
                    echo "ERROR: invalid hutch name '$HUTCH' (expected lowercase letters/digits, e.g. xpp)." >&2
                    exit 2
                    ;;
            esac
            LOG_ROOT="/sdf/home/${HUTCH:0:1}/${HUTCH}opr/daq/logs"
            shift
            ;;
    esac
done


# Normalise away any trailing slash so later "$LOG_ROOT/..." joins are clean.
LOG_ROOT="${LOG_ROOT%/}"

# Our log lives in LOG_ROOT, not next to the script: the shared tool dir is
# ps-pcds-writable only, and no <hutch>opr account is in ps-pcds, so every
# cron run there failed to open its log and silently fell back to stdout --
# which cron discards when the account has no mail spool. LOG_ROOT is owned
# by the <hutch>opr account that runs the job, so this works for every hutch
# with no ACL maintenance, and sits beside the lockfile we already create.
# Being directly under LOG_ROOT (not in a 4-digit year dir) keeps it outside
# everything the rotation steps scan, so our own log is never rotated.
# The name stays hutch-prefixed so a log is still identifiable if copied.
if [ -n "$HUTCH" ]; then
    SCRIPT_LOG="$LOG_ROOT/${HUTCH}_rotate_logs.log"
else
    SCRIPT_LOG="$LOG_ROOT/rotate_logs.log"
fi
# ------------------------------------------------------------------------

# ---- Logging -----------------------------------------------------------
# Everything this script says goes to SCRIPT_LOG *and* to stdout, so the
# output is captured whether it runs from cron or by hand. Opened once on
# fd 3 and appended to, rather than reopening per line.
#
# If SCRIPT_LOG can't be opened (unwritable directory, read-only mount),
# fall back to stdout only rather than dying -- losing the log file is not
# a good reason to stop rotating logs.
# The braces matter: a bare `exec 3>>file 2>/dev/null` still lets the shell
# print its own "Permission denied" to the real stderr, because the 2> only
# takes effect for the redirection that follows it. Grouping redirects the
# whole attempt, so the failure is reported once, by us, as a warning.
if { exec 3>>"$SCRIPT_LOG"; } 2>/dev/null; then
    SCRIPT_LOG_OK=true
else
    exec 3>&1
    SCRIPT_LOG_OK=false
fi

# Echo to stdout as well as to SCRIPT_LOG -- except when stdout IS
# SCRIPT_LOG, which is exactly what the cron entry does
# (`rotate_logs.sh xpp >> rotate_logs.log 2>&1`) and which otherwise lands
# every single line in the file twice. Comparing device:inode catches that
# case precisely, so piping to tee/less from a non-tty still shows output
# where a bare `-t 1` test would have silently swallowed it.
ECHO_TO_STDOUT=true
if [ "$SCRIPT_LOG_OK" = true ]; then
    # -ef is the right test here: it compares the device/inode pair that each
    # path actually resolves to. Doing this by hand with `stat -L /dev/stdout`
    # is unreliable -- on some systems that reports the /dev/stdout symlink's
    # own synthetic inode rather than the file it points at, so the comparison
    # never matches and the duplication survives.
    [ "$SCRIPT_LOG" -ef /dev/stdout ] && ECHO_TO_STDOUT=false
else
    # fd 3 was pointed at stdout, so printing again would duplicate.
    ECHO_TO_STDOUT=false
fi

# fd 4 is the script's real stdout. The echoed copy goes there rather than to
# plain stdout because log() is also called from compress_one, which runs
# inside a command substitution that captures stdout -- writing the log line
# to stdout there would splice it into the byte count being returned.
exec 4>&1

log() {
    local line
    line="$(date '+%Y-%m-%d %H:%M:%S') $*"
    printf '%s\n' "$line" >&3
    # Avoid double-printing when fd 3 already is stdout.
    [ "$ECHO_TO_STDOUT" = true ] && printf '%s\n' "$line" >&4
    return 0
}

[ "$SCRIPT_LOG_OK" = false ] && \
    log "WARNING: cannot write to SCRIPT_LOG '$SCRIPT_LOG'; logging to stdout only."
# ------------------------------------------------------------------------

# ---- Trim our own log so it can't grow without bound -------------------
# Guarded by -f: on the very first run SCRIPT_LOG does not exist yet, and
# under `set -e` a failing tail would abort the whole run before it starts.
#
# Trimming happens in place via `cat >` (not `mv`) so that the fd 3 we
# just opened above keeps pointing at the same inode -- a `mv` would leave
# this run appending to an unlinked file. `tail -n +2` drops the partial
# first line that a byte-based cut almost always produces.
trim_script_log() {
    [ "$SCRIPT_LOG_OK" = true ] || return 0
    [ -f "$SCRIPT_LOG" ] || return 0

    local max_bytes cur_bytes tmp_log
    max_bytes=$(numfmt --from=iec "$SCRIPT_LOG_MAX" 2>/dev/null) || return 0
    cur_bytes=$(stat -c '%s' "$SCRIPT_LOG" 2>/dev/null || echo 0)
    [ "$cur_bytes" -gt "$max_bytes" ] || return 0

    tmp_log=$(mktemp) || return 0
    if tail -c "$max_bytes" "$SCRIPT_LOG" | tail -n +2 > "$tmp_log"; then
        cat "$tmp_log" > "$SCRIPT_LOG"
    fi
    rm -f "$tmp_log"
}
trim_script_log
# ------------------------------------------------------------------------

# Portable "size in bytes of a file" helper (GNU stat vs BSD/macOS stat)
file_size() {
    stat -c '%s' "$1" 2>/dev/null || stat -f '%z' "$1" 2>/dev/null || echo 0
}

# Human-readable byte formatter (falls back to raw bytes if numfmt is missing)
human_size() {
    local bytes="$1"
    if command -v numfmt >/dev/null 2>&1; then
        numfmt --to=iec --suffix=B "$bytes" 2>/dev/null || echo "${bytes}B"
    else
        echo "${bytes}B"
    fi
}

# ---- Preflight ---------------------------------------------------------
# Validated before locking, so a bad path or a missing zstd reports the
# real problem rather than a confusing lockfile warning.
if [ ! -d "$LOG_ROOT" ]; then
    log "ERROR: LOG_ROOT '$LOG_ROOT' does not exist. Aborting."
    exit 1
fi

for tool in zstd find flock; do
    command -v "$tool" >/dev/null 2>&1 || { log "ERROR: required tool '$tool' not found. Aborting."; exit 1; }
done

# ---- Prevent overlapping runs ------------------------------------------
# The lockfile lives beside the logs rather than in /tmp, so the lock is
# shared between hosts that mount the same tree -- a /tmp lock would only
# serialise runs on one node.
LOCKFILE="${LOG_ROOT%/}/.rotate_logs.lock"
if { exec 200>"$LOCKFILE"; } 2>/dev/null; then
    if ! flock -n 200; then
        # Not an error: the previous run is simply still going. Exit 0 so
        # cron doesn't report a failure every time a long run overlaps.
        log "Another instance is already running. Exiting."
        exit 0
    fi
else
    log "WARNING: cannot create lockfile '$LOCKFILE'; proceeding without a lock."
fi

if [ "$DRY_RUN" = true ]; then
    log "=== Starting log rotation run (DRY RUN - no changes will be made) | LOG_ROOT=$LOG_ROOT ==="
else
    log "=== Starting log rotation run | LOG_ROOT=$LOG_ROOT ==="
fi

# ---- Discover year directories (e.g. 2025, 2026, 2027...) ----
# Only directories directly under LOG_ROOT whose name is exactly 4 digits
# are considered. Everything else under LOG_ROOT (dotfiles, unrelated
# folders, etc.) is never touched or even looked at.
year_dirs=()
while IFS= read -r -d '' d; do
    year_dirs+=("$d")
done < <(find "$LOG_ROOT" -mindepth 1 -maxdepth 1 -type d -name "$YEAR_DIR_PATTERN" -print0)

if [ ${#year_dirs[@]} -eq 0 ]; then
    log "No year directories (pattern: $YEAR_DIR_PATTERN) found directly under $LOG_ROOT. Nothing to do."
    log "=== Log rotation run finished ==="
    exit 0
fi

log "Found ${#year_dirs[@]} year director$([ ${#year_dirs[@]} -eq 1 ] && echo y || echo ies): ${year_dirs[*]}"

# ---- Step 0: Find the newest log of each process ----
# Long-running processes (pyxpm, hsdpvs, IOCs, ...) can run for weeks while
# logging nothing, so their log passes the age test while the writer still
# holds it open. Compressing and removing it then sends all later output to
# an unlinked inode, where it is lost. The writer runs on another node, so
# lsof/fuser here cannot tell; instead, the newest log of every
# <host>:<alias> is treated as possibly open and left alone by both the
# compress and delete steps. That costs at most one uncompressed file per
# <host>:<alias> ever used.
#
# Log names are <YYYY>/<MM>/<DD>_<HH:MM:SS>_<host>:<alias>.log, so
# "<YYYY>/<MM>/<DD>_<HH:MM:SS>" is the start time and sorts as a string.
# Only plain .log files are compared: an open log is never a .zst, so the
# newest .log is the only candidate worth keeping.
#
# The name alone is not enough: daqmgr fixes the name when its Runner is
# created, so every restart from a long-lived daqstat GUI (and every Slurm
# requeue) writes to the SAME old name. The running process then owns a log
# whose name looks older than a later start. So per <host>:<alias> two logs
# are kept: the latest start by name and the latest written by mtime.
# Usually they are the same file.
declare -A newest_stamp=() newest_file=() newest_mtime=() newest_mtime_file=() protected=()
log_name_re='^([0-9]{2}_[0-9]{2}:[0-9]{2}:[0-9]{2})_([^:/]+):(.+)\.log$'

while IFS= read -r -d '' rec; do
    mtime="${rec%% *}"
    mtime="${mtime%.*}"
    file="${rec#* }"
    [[ "${file##*/}" =~ $log_name_re ]] || continue
    start="${BASH_REMATCH[1]}"
    key="${BASH_REMATCH[2]}:${BASH_REMATCH[3]}"

    month_dir="${file%/*}"
    year_dir="${month_dir%/*}"
    stamp="${year_dir##*/}/${month_dir##*/}/$start"
    # The string comparison below is only chronological for YYYY/MM/... stamps.
    [[ "$stamp" =~ ^[0-9]{4}/[0-9]{2}/ ]] || continue
    if [[ -z "${newest_stamp[$key]:-}" || "$stamp" > "${newest_stamp[$key]}" ]]; then
        newest_stamp[$key]="$stamp"
        newest_file[$key]="$file"
    fi
    if [[ -z "${newest_mtime[$key]:-}" ]] || [ "$mtime" -gt "${newest_mtime[$key]}" ]; then
        newest_mtime[$key]="$mtime"
        newest_mtime_file[$key]="$file"
    fi
done < <(find "${year_dirs[@]}" -type f -name "$FILE_PATTERN" -printf '%T@ %p\0')

for key in "${!newest_file[@]}"; do
    file="${newest_file[$key]}"
    protected[$file]=1
    log "Protecting newest log of $key (latest start, may still be open): $file"
    file="${newest_mtime_file[$key]}"
    if [ -z "${protected[$file]:-}" ]; then
        protected[$file]=1
        log "Protecting newest log of $key (latest write, may still be open): $file"
    fi
done
log "Newest-log protection done. Files protected: ${#protected[@]}"
declare -A protected_skipped=()

# ---- Step 1: Delete files (log or log.zst) older than DELETE_DAYS ----
# Deleting runs before compressing, so a .log already past DELETE_DAYS (e.g.
# on the first run over an old tree) is simply removed instead of being
# compressed first and deleted only by the next run. A dry run deletes
# nothing, so it remembers what it would have deleted and Step 2 leaves
# those out, keeping the preview identical to a real run.
deleted_count=0
deleted_bytes=0
declare -A dry_deleted=()
while IFS= read -r -d '' file; do
    if [ -n "${protected[$file]:-}" ]; then
        log "Skipping deletion (newest log, may still be open): $file"
        protected_skipped[$file]=1
        continue
    fi
    size=$(file_size "$file")
    if [ "$DRY_RUN" = true ]; then
        log "[DRY RUN] Would delete: $file ($(human_size "$size"))"
        dry_deleted[$file]=1
        deleted_count=$((deleted_count + 1))
        deleted_bytes=$((deleted_bytes + size))
    elif rm -f -- "$file"; then
        deleted_count=$((deleted_count + 1))
        deleted_bytes=$((deleted_bytes + size))
        log "Deleted: $file ($(human_size "$size"))"
    else
        log "ERROR deleting: $file"
    fi
done < <(find "${year_dirs[@]}" -type f \( -name "$FILE_PATTERN" -o -name "${FILE_PATTERN}.${COMPRESS_EXT}" \) -mtime +"$DELETE_DAYS" -print0)

log "Deletion step done. Files deleted: $deleted_count | Space freed: $(human_size "$deleted_bytes")"

# ---- Step 2: Compress files older than COMPRESS_DAYS, not already compressed ----
# zstd, unlike gzip, does NOT remove the source file by default -- it writes
# <file>.zst and leaves <file> in place. So the original has to be removed
# explicitly once the compressed copy is known to be good.
#
# We deliberately do NOT use `zstd --rm` directly onto <file>.zst, because
# zstd refuses to overwrite an existing output file and exits 1. Any stale
# <file>.zst left behind by an earlier interrupted or buggy run would then
# fail forever, every run, and the plain .log would never go away. Instead:
#
#   1. compress to a unique temporary name (never collides)
#   2. verify the temporary decompresses to exactly the original bytes
#   3. pick the archive name (see archive_name), never an existing .zst
#   4. atomically mv it into place
#   5. only then remove the original
#
# An existing <file>.zst is NOT always stale: a daqstat restart or a Slurm
# requeue reuses the old log name, so a new <file> can appear next to the
# .zst of an earlier run. Overwriting it would lose that run. So an existing
# archive is only reused if it already holds exactly <file> (a crash between
# steps 4 and 5); otherwise the new one goes beside it as
# <stem>~<YYYYmmdd-HHMMSS of the log's last write>.log.zst, which still
# matches the delete pattern and ages on its own clock.
#
# A crash at any point leaves either the original or a complete .zst (or a
# harmless .tmp that the next run cleans up) -- never a truncated .zst in
# place of real log data. mv preserves the mtime zstd copied from the
# source, so the deletion clock in step 1 is unaffected.
compressed_count=0
compress_failed=0
compress_bytes_before=0
compress_bytes_after=0

# Print the archive name for $1: <file>.zst if free, else the first free
# <stem>~<last-write time>[-N].log.zst. Exits 1 (printing that archive) if an
# existing candidate already holds exactly the bytes of $1. Assumes
# FILE_PATTERN files end in .log.
archive_name() {
    local file="$1" dest suffix n=1
    dest="${file}.${COMPRESS_EXT}"
    suffix=$(date -r "$file" '+%Y%m%d-%H%M%S')
    while [ -e "$dest" ]; do
        if ( set -o pipefail; zstd -dcq -- "$dest" 2>/dev/null | cmp -s - "$file" ); then
            printf '%s' "$dest"
            return 1
        fi
        if [ "$n" -eq 1 ]; then
            dest="${file%.log}~${suffix}.log.${COMPRESS_EXT}"
        else
            dest="${file%.log}~${suffix}-${n}.log.${COMPRESS_EXT}"
        fi
        n=$((n + 1))
    done
    printf '%s' "$dest"
}

compress_one() {
    local file="$1" tmp dest size_after
    tmp="${file}.$$.tmp.${COMPRESS_EXT}"

    # Already archived by a run that died before removing the original.
    if ! dest=$(archive_name "$file"); then
        if ! rm -f -- "$file"; then
            log "ERROR removing original that is already archived as $dest: $file"
            return 1
        fi
        log "Already archived as $dest, removed original: $file"
        printf '%s' "$(file_size "$dest")"
        return 0
    fi

    if ! zstd -q -o "$tmp" -- "$file" 2>/dev/null; then
        rm -f -- "$tmp"
        log "ERROR compressing (zstd failed): $file"
        return 1
    fi

    # Verify before we throw away the only uncompressed copy. pipefail is
    # needed so a zstd failure isn't masked by cmp's exit status.
    if ! ( set -o pipefail; zstd -dcq -- "$tmp" 2>/dev/null | cmp -s - "$file" ); then
        rm -f -- "$tmp"
        log "ERROR compressing (verification failed, original kept): $file"
        return 1
    fi

    # -n: never replace an archive, even one that appeared since archive_name.
    if ! mv -n -- "$tmp" "$dest" || [ -e "$tmp" ]; then
        rm -f -- "$tmp"
        log "ERROR compressing (could not install $dest): $file"
        return 1
    fi

    if ! rm -f -- "$file"; then
        log "ERROR removing original after compression: $file"
        return 1
    fi

    [ "$dest" = "${file}.${COMPRESS_EXT}" ] || \
        log "Archive ${file##*/}.${COMPRESS_EXT} already exists from an earlier run; kept it and wrote ${dest##*/}"
    size_after=$(file_size "$dest")
    printf '%s' "$size_after"
    return 0
}

while IFS= read -r -d '' file; do
    [ -n "${dry_deleted[$file]:-}" ] && continue
    if [ -n "${protected[$file]:-}" ]; then
        log "Skipping compression (newest log, may still be open): $file"
        protected_skipped[$file]=1
        continue
    fi
    size_before=$(file_size "$file")
    if [ "$DRY_RUN" = true ]; then
        if ! dest=$(archive_name "$file"); then
            log "[DRY RUN] Would remove original (already archived as ${dest##*/}): $file ($(human_size "$size_before"))"
        elif [ "$dest" != "${file}.${COMPRESS_EXT}" ]; then
            log "[DRY RUN] Would compress as ${dest##*/} (keeping the existing .${COMPRESS_EXT}): $file ($(human_size "$size_before"))"
        else
            log "[DRY RUN] Would compress: $file ($(human_size "$size_before"))"
        fi
        compressed_count=$((compressed_count + 1))
        compress_bytes_before=$((compress_bytes_before + size_before))
        # In dry-run mode we don't actually compress, so we can't know the
        # real compressed size. Estimate using a typical ~80% reduction just
        # so the dry-run summary is in the right ballpark; real runs use the
        # actual post-compression size instead.
        compress_bytes_after=$((compress_bytes_after + size_before / 5))
    elif size_after=$(compress_one "$file"); then
        compressed_count=$((compressed_count + 1))
        compress_bytes_before=$((compress_bytes_before + size_before))
        compress_bytes_after=$((compress_bytes_after + size_after))
        log "Compressed: $file ($(human_size "$size_before") -> $(human_size "$size_after"))"
    else
        compress_failed=$((compress_failed + 1))
    fi
done < <(find "${year_dirs[@]}" -type f -name "$FILE_PATTERN" -mtime +"$COMPRESS_DAYS" -print0)

compress_bytes_saved=$((compress_bytes_before - compress_bytes_after))
log "Compression step done. Files compressed: $compressed_count | Failed: $compress_failed | Space recovered: $(human_size "$compress_bytes_saved") (before: $(human_size "$compress_bytes_before"), after: $(human_size "$compress_bytes_after"))"

# ---- Step 2b: Sweep stale temporaries from interrupted runs ----
# Only ours ($$) are predictable, but a killed earlier run can leave its
# own behind. These are always safe to remove: the original .log is still
# present whenever a .tmp exists, since the original is removed last.
if [ "$DRY_RUN" = false ]; then
    stale_tmps=0
    while IFS= read -r -d '' t; do
        rm -f -- "$t" && stale_tmps=$((stale_tmps + 1))
    done < <(find "${year_dirs[@]}" -type f -name "${FILE_PATTERN}.*.tmp.${COMPRESS_EXT}" -mmin +60 -print0)
    [ "$stale_tmps" -gt 0 ] && log "Cleaned up $stale_tmps stale temporary file(s) from interrupted runs."
fi

# ---- Step 3: Optionally clean up empty month and year directories ----
# The directory list is collected in full first, bottom-up (-depth), and
# only then walked, so a month dir is removed before its year dir is tried
# and a year dir emptied by losing its last month goes in this same pass.
# rmdir only ever removes empty directories, so trying each one is safe.
# LOG_ROOT itself is never in the list. Removing the current year/month is
# harmless: daqmgr and procmgr recreate <YYYY>/<MM> when a process starts.
#
# A dry run has deleted nothing, so instead a directory counts as empty if
# everything in it is a file Step 1 would have deleted or a subdirectory
# already found empty. Compression only swaps a .log for a .zst, so it
# never changes whether a directory is empty.
if [ "$REMOVE_EMPTY_DIRS" = true ]; then
    removed_dirs=0
    mapfile -d '' all_dirs < <(find "${year_dirs[@]}" -depth -type d -print0)
    declare -A dry_removed=()
    for dir in "${all_dirs[@]}"; do
        if [ "$DRY_RUN" = true ]; then
            would_be_empty=true
            while IFS= read -r -d '' entry; do
                if [ -d "$entry" ] && [ ! -L "$entry" ]; then
                    [ -n "${dry_removed[$entry]:-}" ] && continue
                else
                    [ -n "${dry_deleted[$entry]:-}" ] && continue
                fi
                would_be_empty=false
                break
            done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0)
            if [ "$would_be_empty" = true ]; then
                dry_removed[$dir]=1
                removed_dirs=$((removed_dirs + 1))
                log "[DRY RUN] Would remove empty directory: $dir"
            fi
        elif rmdir -- "$dir" 2>/dev/null; then
            removed_dirs=$((removed_dirs + 1))
            log "Removed empty directory: $dir"
        fi
    done
    log "Empty directory cleanup done. Directories removed: $removed_dirs"
fi

# ---- Final summary ----
log "=== Summary ==="
log "Compressed: $compressed_count file(s) | Space recovered by compression: $(human_size "$compress_bytes_saved")"
log "Deleted:    $deleted_count file(s) | Space freed by deletion:          $(human_size "$deleted_bytes")"
log "Total space reclaimed this run: $(human_size "$((compress_bytes_saved + deleted_bytes))")"
[ "$compress_failed" -gt 0 ] && log "NOTE: $compress_failed file(s) failed to compress; see ERROR lines above."
[ "${#protected_skipped[@]}" -gt 0 ] && log "NOTE: ${#protected_skipped[@]} file(s) skipped as the newest log of their process."

if [ "$DRY_RUN" = true ]; then
    log "=== Log rotation run finished (DRY RUN - nothing was actually changed) ==="
else
    log "=== Log rotation run finished ==="
fi
