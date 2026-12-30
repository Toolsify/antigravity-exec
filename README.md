# agye

[简体中文](README.zh-CN.md)

`agye` runs the Antigravity CLI (`agy`) headless as a second engineer alongside `cxe`. It is a terminal wrapper and a Claude Code plugin that saves cxe-compatible run artifacts for review with `cxe:task-accept`.

## Install

`agye` uses `/usr/bin/perl` and core modules only. Put `agy` on PATH and sign in before running tasks. The wrapper runs `agy models` as a login precheck. The Claude Code workflow also needs the `cxe` plugin for the automatic acceptance step in `/agye:task-run`.

**Claude Code plugin**

```sh
claude plugin marketplace add Toolsify/antigravity-exec
claude plugin install agye@antigravity-exec
```

**Terminal CLI**

Clone the repository and run these commands from its root.

```sh
./install.sh --dry-run
./install.sh
```

The installer links `~/.local/bin/agye` to `bin/agye` in the checkout and refuses an existing destination. Keep the checkout and add `~/.local/bin` to PATH to run `agye` by name.

## Usage

```sh
bin/agye --help
bin/agye --dry-run --sandbox ws --timeout 1h30m 'Review the retry logic'
bin/agye --sandbox ro --task-file brief.md
bin/agye --sandbox ws --allow-cmd python3 --task-file brief.md
printf '%s\n' 'Review the retry logic' | bin/agye --sandbox ro
```

In Claude Code, invoke either command with a task.

```text
/agye:task-run Review the retry logic
/agye:agye --sandbox ws Add an empty input test to the parser
```

Use `--sandbox ws` when a one-shot task needs edits. The wrapper defaults to `--sandbox ro` and a `45m` timeout.

`agye` lowers the CPU priority of the `agy` task by raising its niceness to 10 if it is below 10. Commands run by `agy` inherit that value. The wrapper, guardian, and `agy models` precheck keep their priority. If the adjustment fails, `agye` warns once on stderr and continues.

## Pipeline skills

```text
Request → /agye:task-run → run artifacts → /cxe:task-accept (automatic)
```

- `/agye:task-run <task>` records a baseline, writes a brief, and starts one background run. With no explicit sandbox choice, it uses `ws` for code changes and `ro` for research, audits, and reviews. It hands off the run directory, exit code, and a response summary, then calls `cxe:task-accept` automatically once the completion checks pass. If acceptance returns `NEEDS_FIX`, Codex handles the repair run through `cxe`.
- `/agye:agye <task>` starts one background run. After success, Claude reviews the working-tree diff, staged changes, and any commits from the run.

The pipeline waits for `agye` to exit, then requires `exit.code` to be `0`, `last.txt` to be nonempty, and a parsed `turn.completed` event for this run with `engine` set to `agy` and `run` matching the artifact directory name. Even on exit `0` with a valid event, check `stderr.log` for `auto-denied`. Report the denied tool or command and any work that may have been skipped. The user decides whether to rerun with an additional `--allow-cmd` in `ws`.

## Options

| Option | Effect |
| --- | --- |
| `-m, --model MODEL` | Passes `--model MODEL` to `agy`. |
| `-e, --effort EFFORT` | Passes `--effort EFFORT` to `agy`. |
| `--sandbox MODE` | `ro` passes `--sandbox --mode plan`. `ws` passes `--sandbox --mode accept-edits` and adds a `write_file(<workspace real path>)` rule. |
| `--allow-cmd PREFIX` | Adds one command prefix per occurrence. CLI only, requires `ws`, and goes before the task text and native argument separator. Quote prefixes that contain spaces. |
| `-C, --cd DIR` | Runs `agy` in `DIR`. Defaults to the current directory. |
| `--task-file FILE`, task words, or stdin | Choose one prompt source. Task words are joined with a space. File and stdin input preserve the prompt bytes. |
| `--out-dir DIR` | Sets the run directory. Use a new path, an empty directory, or an existing nonempty directory with mode `0700`. A symlink or a directory containing a reserved artifact name is rejected. |
| `--timeout DUR` | Passes a strictly positive Go duration to `agy --print-timeout`, for example `30s` or `1h30m`. |
| `-- native args…` | Passes native arguments in order after the wrapper's arguments. Managed options such as `--sandbox`, `--mode`, and `--settings` are rejected. |
| `--dry-run` | Prints the argument list, including the final `--settings` JSON, one argument per line. It exits before creating artifacts or starting `agy`. |
| `-h, --help` | Shows usage. |

## Defaults and precedence

Explicit CLI options override environment variables, which override `~/.config/agye/defaults.env`. Copy [defaults.env.example](defaults.env.example) and uncomment the keys you need. The file reads literal `KEY=VALUE` entries without shell expansion and warns on unknown keys.

The supported keys are `AGYE_MODEL`, `AGYE_EFFORT`, `AGYE_SANDBOX`, `AGYE_OUT_ROOT`, `AGYE_TIMEOUT`, and `AGYE_OK_STATUS`. The sandbox defaults to `ro` and the timeout to `45m`. With no model or effort set, the wrapper leaves those choices to `agy`. The case-insensitive success statuses default to `success,ok,completed,done`. Set `AGYE_OK_STATUS` to replace that list.

## Artifacts

Each run reports its artifact directory on stderr. The default is `~/.cache/agye/runs/<timestamp>-<pid>/`. Use `AGYE_OUT_ROOT` to change the root or `--out-dir` to set the run directory directly. The directory uses mode `0700` and the files use `0600`.

| File | Contents |
| --- | --- |
| `task.md` | The original prompt. |
| `cmd.txt` | The final arguments, one per line, with `-p=<task.md>` in place of the prompt. |
| `result.json` | Raw stdout from `agy`, normally a single JSON envelope. |
| `events.jsonl` | Wrapper-generated JSONL events. Completion is recorded as `turn.completed` on success or `turn.failed` on failure. |
| `last.txt` | The response from the envelope if one is available. |
| `stderr.log` | Diagnostics from the login precheck and `agy`. |
| `exit.code` | The wrapper's numeric exit code followed by a newline. |

## Exit codes

The wrapper fails closed. Success requires no cancellation or watchdog timeout, exit `0` from `agy`, a valid JSON object with an accepted `status`, an empty or absent `error`, and a nonblank `response`. A `SUCCESS` envelope with a blank response therefore fails.

The first matching row applies.

| Exit code | Meaning |
| --- | --- |
| `128+N` | Cancelled by signal `N`. HUP, INT, QUIT, and TERM give `129`, `130`, `131`, and `143` respectively. Escalation to KILL gives `137`. |
| `124` | Watchdog timeout. |
| `127` | Missing `agy` executable. |
| `69` | Login precheck failed. |
| `64` | Usage error. |
| `74` | Wrapper I/O or guardian failure. |
| `1`–`63` | Nonzero `agy` status passed through unchanged. Observed values include `2` for argument usage and `3` for expiry of `--print-timeout`. Values outside this range map to `70`, with the original status recorded in the event. |
| `70` | `agy` exited `0` but the verdict failed because of invalid JSON, an unaccepted status, an error, or an empty response. |
| `0` | Success. |

## Known boundaries

- Both sandboxes start with the read-only command allowlist `ls`, `cat`, `head`, `tail`, `wc`, `grep`, `pwd`, `git status`, `git diff`, `git log`, and `git show`. Both use the deny rules `command(git push)`, `command(ssh)`, `command(scp)`, and `command(sudo)`. A deny takes precedence over a matching allow. Shell-wrapped calls can evade the direct-command deny, so the allowlist and OS sandbox provide the primary controls.
- Because prefix allow rules check only the command prefix and Git's `--output` can write inside the workspace, `ro` is read-only by policy plus detection. After the run, the pipeline compares `git status --short` or a non-Git file inventory with the baseline and reports any changes as possible `ro` violations.
- `--allow-cmd` rejects shell and launcher names such as `sh`, `env`, and `xargs` in the first word, as well as the `git push` prefix. The first-word blocklist is partial, so treat every `--allow-cmd` on `ws` as arbitrary execution inside the OS sandbox and use only prefixes the user deliberately authorizes.
- The prompt appears in process arguments. Include credential references only. Headless mode automatically denies tools and commands that need permission to run, and JSON output is available at the end of the run.

## Testing

Run these checks from the checkout.

```sh
sh tests/run.sh
/usr/bin/perl tests/plugin.pl
```

The suite puts `tests/fake-agy` on PATH as `agy` and uses an isolated temporary HOME. It checks argument handling, permissions, defaults, artifacts, login precheck outcomes, exit codes, cancellation, and the installer dry run. The plugin test checks manifests, shipped files, and the bilingual README pair.

## Verification status

**Automated tests use a fake `agy`.** Section 12 records the real probes on one free account with `agy` 1.5.25 on 2026-12-08. With the appropriate allow rules, `ws` edited code and ran authorized tests. `ro` completed a review without workspace changes and returned only a plan when asked to make edits. The recorded probes also cover headless permission denials, TERM cancellation, login precheck, and print timeout. See the [interface spec](docs/spec.md), section 12.

**Still unverified with real `agy`**

- Other status values beyond the observed `SUCCESS` and timeout `ERROR`.
- What happens after KILL, the session state and artifacts of terminated `agy -p` runs, and the exit codes when `agy -p` receives an external signal.
- Leading-dash prompts, very large prompts, and prompts supplied on stdin.
- The event shape of `--output-format stream-json` and whether it can provide live progress.
- Single-dash long options, `--no-*`, bundled short options, aliases, repeated options, and overrides from the environment or project settings.
- Whether `--add-dir` expands the writable scope in `ws`, `--agent` carries its own permissions, or `--log-file` can write to arbitrary paths.

The probes did not record model IDs. Behavior when `agy` leaves its process group also remains unverified. See the [interface spec](docs/spec.md), section 12.

## License

[MIT](LICENSE) © 2026 Toolsify and agye contributors.
