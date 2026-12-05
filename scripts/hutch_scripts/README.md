# Hutch release scripts

Install dated lcls2/ami releases per hutch, then choose which one a hutch uses.

| Script | Run as | Lives in |
|---|---|---|
| `install_release_hutch.sh` | `psrel` | `/sdf/group/lcls/ds/ana/sw/conda2/rel/` |
| `select_release_daq.sh` | `<hutch>opr` | `/sdf/home/p/psrel/hutch_scripts/`, run via a symlink in the hutch |
| `select_release_ami.sh` | `<hutch>opr` | same |
| `select_release.sh` | `<hutch>opr` | same; runs the two above, daq first |

## Release layout

```
/sdf/group/lcls/ds/ana/sw/conda2/rel/<hutch>/
  daq/lcls2_<MMDDYY>/        used by select_release_daq.sh
  psana/lcls2_<MMDDYY>/      used by select_release_ami.sh
  psana/ami_<MMDDYY>/
```

Hutches: tmo, rix, xpp, mfx, txi, ued.

## install_release_hutch.sh

```bash
install_release_hutch.sh <hutch|all> [DATE] [--daq|--psana] [--no-build] [--no-tag]
install_release_hutch.sh tmo                     # clone and build today's release for tmo
install_release_hutch.sh tmo --psana             # psana only (lcls2 + ami)
install_release_hutch.sh all 120426 --no-build   # every hutch, given date, clone only
```

- Clones lcls2 into `daq/`, and lcls2 + ami into `psana/`, from
  `github.com/slac-lcls`, default branch.
- All clones of a run use the same lcls2 and ami commits (GitHub `HEAD` when
  the run starts).
- After everything is installed and built, the commits are tagged
  `<hutch>-<YYYYMMDD>` (`all-<YYYYMMDD>` for `all`) in lcls2, and in ami when
  psana is installed, and pushed to GitHub from `rel/tag_repo_lcls2/lcls2` and
  `rel/tag_repo_ami/ami`. The date is taken from `DATE`. If the name is taken,
  `-2`, `-3`, ... is added. The tag message lists the commit and every installed
  path. No tag is made if any clone or build fails. `--no-tag` skips tagging.
- `--daq` installs only `daq/`, `--psana` only `psana/`; default is both.
  Only the selected folders are checked for clashes.
- `DATE` defaults to today (`MMDDYY`).
- Each clone is then built (skip with `--no-build`): `clean_lcls2.sh` +
  `build_all.sh`, the daq copy with
  `setup_env_daq.sh`, the psana copy with `setup_env_ana.sh`, then ami's
  `build_all.sh`. Each build runs in its own subshell.
- Creates `daq/` and `psana/` if missing.
- If any target folder already exists (for any hutch with `all`), it lists them
  and exits 1 before cloning anything.
- Hutches are done in turn; a failure stops the run, earlier hutches stay
  installed.
- Exit codes: 0 done, 1 target exists, 2 bad arguments, 255 not `psrel`;
  a failed clone or build exits with that command's code.
- `REL_ROOT=<dir>` overrides the release root (for testing).

## select_release_daq.sh / select_release_ami.sh

```bash
cd /sdf/home/<h>/<hutch>opr/daq/scripts
./select_release_daq.sh          # -> setup_env_daq.sh
./select_release_ami.sh          # -> setup_env_ana.sh
./select_release.sh              # both
./select_release.sh old          # both, -> setup_env_daq_old.sh / setup_env_ana_old.sh
```

- Show a numbered menu of `lcls2_*` releases and link the chosen one in the
  hutch folder:

  | Script | Lists | Link | Points to |
  |---|---|---|---|
  | `select_release_daq.sh [name]` | `rel/<hutch>/daq/lcls2_*` | `setup_env_daq[_name].sh` | the release's `setup_env_daq.sh` |
  | `select_release_ami.sh [name]` | `rel/<hutch>/psana/lcls2_*` | `setup_env_ana[_name].sh` | the release's `setup_env_ana.sh` |

- The hutch comes from `$USER` (`xppopr` -> `xpp`); otherwise it asks.
- Must be run through the symlink in the hutch folder; the link and history
  are written there. Sourcing works too (re-runs as a subprocess).
- Each selection is recorded in `release_history.xml` in the hutch folder
  (link, hutch, previous release, time, release). The last 5 are kept per link
  name.
- If the release has no `setup_env_*.sh`, it asks before linking.

## Setting up a hutch

As the hutch account, create the symlinks once:

```bash
/sdf/home/p/psrel/hutch_scripts/install_hutch_links.sh   # default: ~/daq/scripts
```

Existing files with the same names are renamed to `<name>.old`.

## Notes

- Until releases are installed under `daq/` and `psana/`, the selectors list
  nothing. Releases in `rel/<hutch>/lcls2_*` and `rel/ana/` are no longer shown.
- To pin a release to a tag or branch, `git checkout` it in the clone after
  installing (install with `--no-build`, check out, then build, or rebuild).
