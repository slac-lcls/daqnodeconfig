#!/bin/bash
# log_search.sh
# Open the most recent DAQ log file(s) whose name matches a pattern.
# Logs are searched in $LOG_PATH/<yyyy/mm>. If LOG_PATH is not set, the hutch
# log directory $HOME/daq/logs is used (falling back to ~ if it does not exist).
# Based on the log_search function from the hutch dotfiles (bash_functions);
# lives in /sdf/home/p/psrel/hutch_scripts and is linked in each hutch.
#
# Usage: log_search.sh [-d yyyy/mm] [-n level] name
#   -d  month folder to search (default: current month)
#   -n  number of most recent matching files to open (default: 1)

# V 1.0.0
# Released 11/09/26 by RM

# If sourced (". script"), re-run as a normal subprocess so that paths resolve
# correctly and "exit" does not close the calling shell.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    bash "${BASH_SOURCE[0]}" "$@"
    return $?
fi

usage() {
    echo "log_search -d date(yyyy/mm) -n level (1-5) name"
    echo " provide LOG_PATH, otherwise $HOME/daq/logs (or ~) is used"
}

data=$(date '+%Y/%m')
nlevel=1

while getopts "hd:n:" flag; do
    case $flag in
        h) usage; exit 0 ;;
        d) data=${OPTARG} ;;
        n) nlevel=${OPTARG} ;;
        *) usage; exit 1 ;;
    esac
done
shift "$((OPTIND-1))"

if [[ -z "$LOG_PATH" ]]; then
    if [[ -d "$HOME/daq/logs" ]]; then
        LOG_PATH="$HOME/daq/logs"
    else
        LOG_PATH=~
    fi
fi

if [[ -z "$1" ]]; then
    echo "please provide a name to search"
    exit 1
fi

if [[ ! "$nlevel" =~ ^[0-9]+$ || "$nlevel" -lt 1 ]]; then
    echo "Error: level must be a positive number (got '$nlevel')" >&2
    exit 1
fi

if [[ ! -d "$LOG_PATH/$data" ]]; then
    echo "Error: log folder not found: $LOG_PATH/$data" >&2
    exit 1
fi

echo "Searching:"
echo "   name $1"
echo "   in folder $LOG_PATH/$data"
echo "   at level $nlevel "

mapfile -t files < <(ls -rtd "$LOG_PATH/$data"/* | grep -- "$1" | tail -n "$nlevel")
if [[ ${#files[@]} -eq 0 ]]; then
    echo "No log file matching '$1' found."
    exit 1
fi

echo "filename: ${files[*]}"
${EDITOR:-vim} "${files[@]}"
