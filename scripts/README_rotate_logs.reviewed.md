# rotate_logs.sh

Compresses and deletes old DAQ log files of one hutch, without touching logs
that a running process may still be writing to.

```bash
rotate_logs.sh <hutch> [-n|--dry-run]
rotate_logs.sh tmo -n      # show what would be done, change nothing
rotate_logs.sh tmo         # real run (normally from cron, as <hutch>opr)
```

`<hutch>` is expanded to `/sdf/home/<first letter>/<hutch>opr/daq/logs`
(`LOG_ROOT`). Only lowercase letters and digits are accepted.

Requires bash >= 4.4, GNU `find`, `zstd`, `flock` and `numfmt`.
Exit codes: 0 = done (also when another run holds the lock, or some files
failed to compress; check the log for ERROR lines), 1 = `LOG_ROOT` missing or
a tool not found, 2 = bad arguments.

## What it works on

```
$LOG_ROOT/
  <hutch>_rotate_logs.log      the script's own log (trimmed to 10 MB)
  .rotate_logs.lock            prevents overlapping runs
  <YYYY>/<MM>/<DD>_<HH:MM:SS>_<host>:<alias>.log[.zst]
```

- Only 4-digit year folders directly under `LOG_ROOT` are looked at. Anything
  else there (dotfiles, other folders, the script's own log) is left alone.
- The `<DD>_<HH:MM:SS>` prefix is the time daqmgr chose the log name, which is
  usually the process start (see scenario 4 for when it is not). Together with
  the `<YYYY>/<MM>` folders it gives the full start time.

## Settings

| Setting | Default | Meaning |
|---|---|---|
| `COMPRESS_DAYS` | 5 | compress `.log` files not written for more than this many days |
| `DELETE_DAYS` | 90 | delete `.log` and `.log.zst` files not written for more than this many days |
| `FILE_PATTERN` | `*.log` | which files are logs |
| `COMPRESS_EXT` | `zst` | compressed files are `<name>.log.zst` |
| `SCRIPT_LOG_MAX` | 10M | size limit of the script's own log |
| `REMOVE_EMPTY_DIRS` | true | remove empty folders under the year folders at the end |
| `YEAR_DIR_PATTERN` | `[0-9][0-9][0-9][0-9]` | which folders directly under `LOG_ROOT` are scanned |

Settings are variables at the top of the script, not environment variables.

Ages are always the file's last-write time (mtime), checked with
`find -mtime +N`, which counts whole days: with the defaults a file is
compressed once it is at least 6 days old and deleted at 91 days. zstd copies the mtime of
the `.log` to the `.zst`, so compressing does not restart the 90-day clock.

## Order of steps

| Step | What it does |
|---|---|
| 0 | Build the "do not touch" list (newest logs, see below) |
| 1 | Delete `.log` / `.log.zst` older than `DELETE_DAYS` |
| 2 | Compress the remaining `.log` older than `COMPRESS_DAYS` |
| 2b | Remove temporary files left by interrupted runs (older than 60 min) |
| 3 | Remove empty folders under the year folders, deepest first (including the year folder itself) |

A dry run (`-n`) goes through the same steps and reports exactly what a real
run would do, without changing anything.

## How the newest logs are found (Step 0)

Every `.log` is grouped by `<host>:<alias>` from its name, for example
`drp-srcf-mon010:pyxpm-12`. In each group two files are kept back from both
deleting and compressing:

- the one with the **latest start time** (from folder + file name), and
- the one **written most recently** (mtime).

Usually this is the same file. Compressed files are not part of the
comparison: an open log is always a plain `.log`. The list is rebuilt on
every run; nothing is remembered between runs.

## Case scenarios and solutions

### Writing to the logs

| # | Scenario | Risk | What the script does |
|---|---|---|---|
| 1 | A process is still running but has written nothing for more than 5 days (typical for pyxpm, hsdpvs, IOCs) | Compressing removes the `.log` while the process holds it open. Everything it writes afterwards goes to a file with no name and is lost; the disk space is not freed until the process exits. | Its newest log is on the "do not touch" list, so it is neither compressed nor deleted. Applies to every process, not just pyxpm/hsdpvs/ioc. |
| 2 | A process writes to its log while it is being compressed | The `.zst` would miss the latest lines. | After compressing, the `.zst` is decompressed and compared with the `.log`. If they differ, the `.zst` is thrown away, the `.log` is kept and an ERROR is logged. The write also makes the file "new" again, so it is not picked up for another 5 days. |
| 3 | The process writing a log runs on another node | `lsof` / `fuser` on the cron host cannot see it, so there is no direct way to ask "is this file open?" | Handled by scenario 1 (the newest log of each process is assumed to be open). |
| 4 | A process is restarted from a daqstat GUI that has been open for days | daqmgr picks the log name when the GUI starts, so every restart from that GUI writes to the **same old name**. The running process then owns a log whose name looks older than a later start. | The most recently written log of each process is kept back as well, not only the one with the latest start time. |
| 5 | A process is stopped for good, or moved to another node | Its last log stays on the "do not touch" list forever. | Accepted: at most one or two uncompressed files per `<host>:<alias>` ever used. A new run of the same process releases the old file. |

### Name clashes with existing archives

| # | Scenario | Risk | What the script does |
|---|---|---|---|
| 6 | A daqstat restart (scenario 4) or a Slurm requeue re-creates a `.log` with the same name as an existing `.log.zst` of an earlier run | Compressing the new `.log` to `<name>.log.zst` would overwrite the earlier run. | An existing `.zst` is never overwritten. The new archive is saved next to it as `<name>~<YYYYmmdd-HHMMSS>.log.zst` (last-write time of the `.log`); `-2`, `-3`, ... are added if that is taken too. These still end in `.log.zst`, so each is deleted on its own 90-day clock. |
| 7 | An earlier run crashed after writing the `.zst` but before removing the `.log` | The same content would be archived twice. | If an existing archive holds exactly the bytes of the `.log`, the `.log` is just removed ("Already archived as ..."). |
| 8 | An earlier run was killed while compressing | A half-written temporary file is left behind. | Compression always goes to `<name>.log.<pid>.tmp.zst` first and is only moved into place once verified. Leftover temporaries older than 60 minutes are removed in step 2b. A real `.zst` is never truncated. |

### Order, folders and first runs

| # | Scenario | Risk | What the script does |
|---|---|---|---|
| 9 | First run over a tree with very old uncompressed logs | Compressing first would create `.zst` files that are deleted only by the next run. | Deleting runs before compressing, so logs past 90 days are simply deleted. |
| 10 | The newest log of a process is in a different month or year folder than older ones | Comparing only within one folder would pick the wrong file. | All year/month folders are scanned in one go, and start times are compared as `YYYY/MM/DD_HH:MM:SS`, which sorts correctly across months and years. |
| 11 | A stray folder such as `2026/tmp/` | It would sort above every real month. | Only `YYYY/MM` folders take part in the newest-log comparison. |
| 12 | Month or year folders become empty after deleting | Clutter. | Step 3 removes them, deepest first, so a year folder that loses its last month goes in the same run. daqmgr/procmgr recreate `YYYY/MM` when a process starts. Folders containing anything else are never removed. |
| 13 | Two runs at the same time (cron overlap, or by hand, also from different nodes) | Both work on the same files. | A lock file in `LOG_ROOT` makes the second run exit immediately (exit code 0). If the lock file cannot be created, the run warns and continues without a lock. |
| 14 | The script's own log cannot be written | No record of what happened. | It warns and logs to stdout only; rotation still runs. |

## Known limitations

- **Logs outside `LOG_ROOT` are not seen.** Releases whose daqmgr writes to
  `$HOME/<YYYY>/<MM>` instead of `$HOME/daq/logs/<YYYY>/<MM>` (e.g. the tmo
  `lcls2_080426` release used by `setup_env_daq.sh` / `setup_env_ana.sh`)
  leave logs that are never rotated. Start processes with a current release
  or `daqmgr -o ~/daq/logs`.
- **Daylight saving.** Start times in names are local time. In the repeated
  hour when daylight saving ends, the start-time comparison can pick the wrong
  file; the most-recently-written check (scenario 4) usually still keeps the
  live one.
- **Files whose names do not match `DD_HH:MM:SS_<host>:<alias>.log`** are never
  kept back; they are deleted and compressed purely by age.
- **The path form of the argument** mentioned in the script's comments is not
  implemented; only hutch names are accepted.
- **Dry run vs. step 2b:** a dry run does not count leftover temporary files,
  so a folder holding only such a file is removed by a real run but not listed
  by `-n`.
- **Short race window:** a line written to a non-protected log between the
  verification and the removal of the `.log` (scenario 2) is lost. In practice
  only the newest log of a process is written to, and that one is protected.
- **`SCRIPT_DIR`** in the config block is no longer used.
- **Summary count:** a crash leftover cleaned up under scenario 7 is counted as
  "Compressed".

## Testing safely

Copy the script, point `LOG_ROOT` at a scratch tree, and run it with `-n`
first:

```bash
T=$(mktemp -d); mkdir -p $T/logs/2026/11
sed "s|^            LOG_ROOT=\"/sdf/home/.*|            LOG_ROOT=\"$T/logs\"|" rotate_logs.sh > $T/rot.sh
# create test files with touch -d "<N> days ago" ..., then:
bash $T/rot.sh test -n
```
