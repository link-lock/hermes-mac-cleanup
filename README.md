# hermes-mac-cleanup

A macOS cleanup tool for [Nous Research Hermes Agent](https://hermes-agent.nousresearch.com/).

`hermes uninstall --full` removes the main installation, but it can leave small
traces behind: a loaded launchd runtime job, an orphan `~/.local/bin` PATH line,
`~/.local/state/hermes`, a Preferences plist, temporary installer directories,
and shared caches. This script finds those leftovers, **prints every path first**,
and only deletes them after confirmation.

> Not affiliated with Nous Research. Use at your own risk, but read the output
> before confirming.

## Features

- Finds Hermes processes, launchd jobs, files, directories, shell config lines,
  and Keychain entries.
- Shows all findings before asking for permission.
- Requires an explicit `y` to delete anything.
- Never uses `sudo`; system-level leftovers are reported but not removed.
- Backs up shell configs to `$TMPDIR/.hermes-cleanup-backup-*` before editing.
- Detects the difference between "leftovers" and a working installation:
  if `~/.hermes` or the `hermes` command still exists, it warns you.
- Optional deep scan (`--deep`) for unusual locations; results are informational
  and are not deleted automatically.

## Requirements

- macOS
- Bash 3.2+ (the preinstalled `/bin/bash` is enough)
- No third-party dependencies

## Usage

```bash
git clone https://github.com/link-lock/hermes-mac-cleanup.git
cd hermes-mac-cleanup
chmod +x hermes-cleanup.sh
```

Always start with a dry run:

```bash
./hermes-cleanup.sh --dry-run
```

If the output looks right:

```bash
./hermes-cleanup.sh
```

The script prints the found paths and asks:

```
Удалить основные остатки? [y/N]
```

Nothing is changed unless you answer `y` or `yes` (or `д`/`да`).

### Options

| Option | Description |
| --- | --- |
| `-n`, `--dry-run` | Only find and print leftovers; change nothing. |
| `-y`, `--yes` | Delete without an interactive confirmation. |
| `-a`, `--aggressive` | Also remove shared/optional leftovers: `~/.cache/uv`, an empty `~/.local/bin`, and `uv-*.lock` files in `TMPDIR`. |
| `--deep` | Extra `find` through the home directory. Results are only shown, never deleted. |
| `-h`, `--help` | Show help. |

Examples:

```bash
./hermes-cleanup.sh --dry-run
./hermes-cleanup.sh --aggressive
./hermes-cleanup.sh --deep --dry-run
```

## What it looks for

- `~/.hermes` and sibling paths such as `~/.hermes-clone-*`
- `~/.local/bin/hermes`, `hermes-acp`, `hermes-agent`
- `~/.local/state/hermes`, `~/.local/share/hermes`, `~/.cache/hermes`
- `~/Library/Preferences/com.nousresearch.hermes.plist` and `ByHost` variants
- `~/Library/Caches`, `Logs`, `WebKit`, `HTTPStorages`, `Saved Application State`,
  `Application Support`, `Containers`, `LaunchAgents` entries containing
  `hermes` or `nousresearch`
- `/Applications/Hermes.app` and `~/Applications/Hermes.app`
- Temporary installer directories in `$TMPDIR`
- Hermes lines in `.zshrc`, `.zprofile`, `.bashrc`, `.bash_profile`, `.profile`,
  and fish `config.fish`
- Running processes and launchd labels matching `hermes` / `nousresearch`
- Keychain generic-password entries (reported only)

## Safety

- **Search first, delete later.** The list is printed before the prompt.
- `safe_rm` only accepts paths under your home directory, `/Applications/*Hermes*.app`,
  the three standard `/usr/local/bin/hermes*` wrappers, or your `TMPDIR`.
- Shell configs are backed up before editing; symlinked rc files are skipped.
- Launchd jobs are unloaded before files are removed.
- System paths (`/Library/LaunchAgents`, `/Library/LaunchDaemons`,
  `/Library/PrivilegedHelperTools`) are printed with a `sudo rm` suggestion but
  are never removed automatically.
- Keychain entries are never deleted automatically.
- TCC permissions are not inspected (macOS protects `TCC.db`). If needed:
  `tccutil reset All com.nousresearch.hermes`.

## Testing

```bash
bash tests/run-tests.sh
```

The tests create a temporary `HOME` and `TMPDIR`, disable system scans with
`HERMES_CLEANUP_NO_SYSTEM=1` and `HERMES_CLEANUP_NO_PREFS=1`, and verify:
dry-run behavior, cleanup, optional `--aggressive` paths, `--deep`, symlinked
shell configs, and the empty-home case.

## License

MIT. See [LICENSE](LICENSE).
