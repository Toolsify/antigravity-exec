# agye interface specification

[简体中文](spec.zh-CN.md)

`agye` is a Claude Code plugin that uses the Antigravity CLI (`agy`) as a second engineer alongside `cxe`.
It follows the same workflow. Claude writes the brief, runs the task in the background, reads the artifacts,
and accepts the result. Claude Code stays in control throughout, and `agy` only executes the task.

This document is the sole implementation reference for Codex. The markers indicate the evidence behind each item.

- **[verified]** indicates a probe with `agy` 1.5.25 while signed out, or a finding from the cxe source code.
- **probed 2026-12-08** indicates a live probe with a signed-in free account on `agy` 1.5.25. See §12 for the scope.
- **[open]** indicates an item to confirm after signing in. Keep the implementation in a table or constants.
- Never run `agy -p` before signing in, as it will wait for sign-in. Always use a fake `agy` in tests.

## 1. Naming and directory layout

| Item | Value |
|---|---|
| Plugin name / CLI | `agye` (corresponds to cxe's `cxe`) |
| Repository location | [Toolsify/antigravity-exec](https://github.com/Toolsify/antigravity-exec) |
| Configuration | `~/.config/agye/defaults.env`, with the environment variable prefix `AGYE_` |
| Run artifact root | `~/.cache/agye/runs/<timestamp>-<pid>/` |
| Implementation language | `/usr/bin/perl` with core modules including `JSON::PP`, matching cxe and using no third-party dependencies |

```
agye/
  .claude-plugin/plugin.json        # name=agye, omit version, no personal names or email addresses
  .claude-plugin/marketplace.json   # name=antigravity-exec, plugins[{name:agye, source:"./"}]
  bin/agye                          # main program (Perl)
  commands/agye.md                  # /agye:agye manual command
  skills/task-run/SKILL.md          # /agye:task-run (agy variant of cxe:task-run)
  install.sh                        # links to ~/.local/bin/agye, following the rules of cxe's install.sh
  defaults.env.example
  docs/spec.md                      # interface specification (English, default)
  docs/spec.zh-CN.md                 # interface specification (Simplified Chinese)
  tests/                            # fake-agy, run.sh, suite.sh, signal tests, plugin.pl
  LICENSE
  README.md
  README.zh-CN.md
```

**Reuse `cxe:task-accept` for acceptance. This plugin omits its own task-accept.** The skill only reads the
artifact directory and works independently of the engine. The wrapper only needs to synthesize a Codex-style
`turn.completed` event (see §5). The repair step is hardcoded to call `cxe`, so Codex handles `NEEDS_FIX`
results from agy as intended.

The guardian (process-group supervisor) design comes from cxe (MIT, Copyright (c) 2026 Toolsify).
Keep the original copyright and MIT notice in the header of any file containing directly ported code. Include
`LICENSE` (MIT) at the repository root and list the original authors in its copyright lines.

## 2. Command line

```
agye [options] [--task-file FILE | task words...] [-- native args...]
  -m, --model MODEL       pass to agy --model
  -e, --effort EFFORT     pass to agy --effort (low|medium|high|xhigh|max, validated by agy)
      --sandbox MODE      ws | ro (default ro, no yolo)
      --allow-cmd PREFIX  append a command prefix to the allowlist, repeatable, CLI only, requires --sandbox ws
  -C, --cd DIR            run agy in DIR (the wrapper calls chdir because agy has no -C)
      --task-file FILE    read the prompt from FILE (otherwise use task words or stdin)
      --out-dir DIR       artifact directory
      --timeout DUR       agy --print-timeout as a Go duration, default 45m
      --dry-run           print agy argv (one argument per line, including final settings) without creating artifacts or launching agy
  -h, --help
```

Behavior shared with cxe (**[verified]** from the cxe source code).

- Choose one prompt source from task words (joined with spaces), `--task-file`, or stdin. Providing both a file and
  task words is a usage error. A prompt consisting only of spaces, tabs, CR, or LF counts as empty and exits with code 64.
- Option parsing stops at the first non-option word. The remaining words are treated verbatim as task text.
  Everything after `--` is a native argument and passes through to `agy` unchanged.
- Unknown options, missing values, empty paths, and a `-C` path that is not a directory cause exit code 64 with a message
  prefixed by `agye:`.
- Default precedence is command line > `AGYE_*` environment variables > defaults.env. Unknown keys only produce a warning.
  Parse defaults.env without shell expansion.
- `--out-dir` follows the cxe rules. Require a real directory and reject symlinks. Reject a directory if it already
  contains a reserved filename, or if it is nonempty and its mode is other than 0700. Set empty directories to 0700
  automatically. Create all files with `O_EXCL` and umask 0077.

**Differences from cxe**

1. The sandbox offers only `ws` and `ro`, with `ro` as the default. cxe takes its default from the Codex configuration.
   agye has no such fallback and uses the most restrictive mode. There is no yolo mode.
2. Pass the prompt as an argument. `agy -p` requires a value. A probe showed that a bare `-p` treats the following
   `--output-format` as the prompt and exits with code 2 **[verified]**. Use the attached form `-p=<prompt>` so
   prompts starting with `-` are parsed correctly. agy's own error message also recommends this form.
   - Exit with code 64 if the prompt contains a NUL byte or exceeds 128 KiB. macOS has a 1 MiB `ARG_MAX` and the prompt
     is visible in `ps`, so the brief must contain no secrets, in line with the global preflight rules.
   - Substitute the placeholder `-p=<task.md>` for the prompt in `cmd.txt` and `--dry-run` output.
3. The native argument guard uses normalized names. agy uses Go-style flags, so `-name`, `--name`, `-name=value`,
   and `--name=value` are equivalent forms. The last occurrence wins, so arguments after `--` must never override
   the wrapper's managed flags. For **each** element after `--` that starts with `-`, take the part before the
   first `=` as the name. Apply the following rules in order and exit with code 64 on a rejected form.
   - For a name beginning with `--`, strip the leading `--` and convert it to lowercase. Reject it if it equals a
     managed name, either alone or with the prefix `no-`. The managed names are `print`, `prompt`,
     `prompt-interactive`, `output-format`, `input-format`, `print-timeout`, `sandbox`, `mode`, `settings`,
     `dangerously-skip-permissions`, `continue`, `conversation`, `resume`, and `allow-cmd`.
   - For a name consisting of a single `-` followed by one character, reject `p`, `i`, `c`, and `r` (short
     aliases for `--print`, `--prompt-interactive`, `--continue`, and `--conversation`). Pass through other
     single-character options unchanged so agy can report undefined options itself.
   - For a name starting with a single `-` followed by more than one character, reject all forms, including
     Go-style single-dash long names such as `-sandbox=false`, combined short options such as `-xp`, and
     attached values such as `-pfoo`. Tell the user to use `--long`, `-x value`, or `-x=value`.
     Pass through a standalone `-` as a positional argument.
   The rejection message must name the option and explain that agye manages it or that the form is unsupported.
   Pass through all other arguments unchanged after the wrapper's own arguments. These include `--add-dir`,
   `--agent`, and `--log-file`. This is a blocklist. Evaluate whether to switch to an allowlist after U10.
4. The model guard exits with code 64 when `--model` or `AGYE_MODEL` matches `/claude|sonnet|opus|fable/i`, unless
   `AGYE_ALLOW_CLAUDE=1` is set. This enforces the decision to use Gemini models in agy by default and exclude
   Claude models unless explicitly allowed. Exit with code 64 if a `--model` or `--effort` value starts with `-`,
   including values from the environment or defaults.env. This prevents agy from swallowing the value or treating
   it as a separate option.
5. `--timeout` is new and defaults to 45m. cxe has no equivalent. `agy -p` defaults to `0s` and waits indefinitely,
   so background tasks need a limit. Require a strictly positive Go duration, including values from `AGYE_TIMEOUT`
   and defaults.env. Values such as `0`, `0s`, `0.0s`, and negative durations cause exit code 64.

## 3. Execution flow (fixed order)

1. Parse and validate the arguments and defaults. Exit with code 64 on failure before creating any artifacts.
2. For `--dry-run`, print argv and exit with code 0.
3. Block cancellation signals, create the artifact directory and the files in §5, and print `agye: out-dir: <dir>`
   to stderr.
4. Write `cmd.txt` and save `task.md`. Use the same polling approach as cxe so that reads from stdin remain
   responsive to cancellation signals.
5. Run the **sign-in precheck** (§7). If it fails, record `turn.failed` and exit with code 69 without starting `agy -p`.
6. Start the guardian and the agy child process (§6). Redirect the child's stdin to `/dev/null`, stdout to
   `result.json`, and stderr to `stderr.log`.
7. Wait for the run to finish, evaluate it under §8, and write `last.txt`, the final line of `events.jsonl`,
   and `exit.code`.
8. Print `agye: exit <code>; last: <dir>/last.txt` to stderr. On failure append the tail of stderr, up to 10 lines and
   2048 bytes, replacing control characters with `?` as in cxe. Echo `last.txt` when stdout is a TTY.

## 4. Generated agy arguments

```
agy -p=<prompt> --output-format json --print-timeout <DUR>
    [--model M] [--effort E]
    <sandbox mode args> --settings '<JSON>'
    <native args...>
```

| Mode | Arguments | Purpose and write permissions |
|---|---|---|
| `ro` | `--sandbox --mode plan` | Investigation and review. Use `plan` mode and the allowlist to apply the read-only policy, then detect workspace changes after the run. |
| `ws` | `--sandbox --mode accept-edits` | Edit workspace code and run authorized tests. Allow `write_file(<real workspace path>)`. |

`--settings` injects session-level permissions as `{"permissions":{"allow":[...],"deny":[...]}}`. Encode the JSON in
canonical form and show the final settings in both `cmd.txt` and `--dry-run` output.

- Both modes start their allowlist with these built-in read-only commands in order. The commands are `ls`, `cat`,
  `head`, `tail`, `wc`, `grep`, `pwd`, `git status`, `git diff`, `git log`, and `git show`. Each entry uses
  `command(<command prefix>)` syntax. Prefixes may include subcommands.
- Allow rules only match command prefixes. The command still processes its arguments. The OS sandbox allows writes
  to the workspace, so `git diff`, `git log`, and `git show` can still write to it with `--output=<file>` in `ro`.
  After the run, compare `git status --short` (or a file inventory for non-Git workspaces) with the baseline captured
  before launch and report differences as a possible `ro` violation. The baseline comparison detects changes.
  It provides no guarantee against workspace writes.
- `--allow-cmd PREFIX` requires `--sandbox ws`. Exit with code 64 if the effective mode is `ro`, including by
  default. Since the OS sandbox permits workspace writes, granting additional commands would weaken the `ro` policy.
  Repeat the option to append `command(PREFIX)` entries one at a time. The `--allow-cmd=PREFIX` form also works.
  Require valid UTF-8 and trim leading and trailing whitespace. Deduplicate values in first-seen order and keep
  built-in prefixes in their original positions. Exit with code 64 for empty values, values containing `*`, `(`, `)`,
  newlines or other control characters, and values starting with `-`.
  Split the prefix on whitespace and take the basename of the first word, ignoring case. Exit with code 64 for
  `sh`, `bash`, `zsh`, `dash`, `ksh`, `fish`, `env`, `eval`, `exec`, `xargs`, `nohup`, `sudo`, `ssh`, `scp`,
  `csh`, `tcsh`, `ash`, `mksh`, `yash`, `rc`, `command`, `builtin`, `timeout`, `stdbuf`, `nice`, `time`,
  `doas`, `su`, `busybox`, and `setsid`. Also exit with code 64 if the first two words are `git push`, as the
  corresponding deny rule takes precedence.
  This option only takes effect on the wrapper's command line. Place it before the prompt and the native separator `--`.
  The first-word blocklist covers only some risks. Prefixes such as `find`, `awk`, `sed`, `make`, `npm`, `npx`,
  `python3 -c`, and `rg --pre` can still run arbitrary commands. Treat any use of `--allow-cmd` in `ws` as
  permission for arbitrary execution within the OS sandbox. The user must choose such permissions deliberately.
  For example, pass `--allow-cmd rg` explicitly in `ws` when ripgrep is needed.
- The last `ws` allow entry is `write_file(<real workspace path>)`, which covers files under that directory. Resolve
  the `-C` directory (or the current directory by default) with `abs_path`. Exit with code 64 if the path cannot be
  resolved, is `/`, contains `(`, `)`, `*`, or a control character, or is invalid UTF-8. Also exit with code 64
  in `ws` if the workspace is `$HOME`, the home directory in the passwd record, or an ancestor of either. Resolve
  each home directory independently with `abs_path` for comparison, falling back to the original value if resolution
  fails. Subdirectories of home directories are allowed. `ro` generates no `write_file` rule and is exempt from
  these path restrictions.
- With the allow prefix `command(cat)`, a probe found that the compound command `cat f; touch x`, the redirection
  `cat f > g`, and the command substitution `cat $(touch x; echo f)` were all denied automatically
  (`auto-denied`). No files were created.
- Both modes deny `command(git push)`, `command(ssh)`, `command(scp)`, and `command(sudo)`. Rule prefixes contain
  no wildcards. A probe showed that `command(git push)` blocks a direct invocation. With `command(git push origin)`
  allowed and `command(git push)` denied, the deny rule took precedence. The push was denied and the remote
  had no refs. A command run through a shell can bypass this deny rule. The allowlist and OS sandbox provide
  the primary security boundary, and the deny rules provide additional protection. Probes found that the OS
  sandbox blocks network access, writes to `.git/index.lock`, and reads from `~/.ssh`.

Always pass `--output-format json` to receive a single JSON envelope
(`conversation_id, status, response, error, duration_seconds, num_turns, usage{...}, finished_reason`).
The fields are **[verified]** from two signed-out failure envelopes.

### Free account limits

- On `agy` 1.5.25, using `--mode auto` with a free account prints a warning and falls back to the default mode.
  `ws` uses `accept-edits`. With `write_file` and command allow rules, a probe showed that it can repair code
  and run tests.
- Headless mode cannot display a permission prompt. It automatically denies `write_file` or `command` without an
  allow rule. `agy` can exit with code 0, returning `status:"SUCCESS"` and an empty `response` while logging
  `auto-denied` to stderr. For an empty response, `agye` exits with code 70 under §8.
- A `write_file` rule needs a real path. In a macOS probe, rules using `/var/...` had no effect. Use the resolved
  `/private/var/...` path.
- If acceptance requires a command outside the allowlist, pass each required prefix via its own `--allow-cmd`
  under `--sandbox ws`, as in `agye --sandbox ws --allow-cmd python3 --task-file brief.md`. Allowing an
  interpreter such as `python3` permits arbitrary code execution within the capabilities of the OS sandbox.
  The official agy documentation prohibits broad grants such as `command(*)`, `write_file(*)`, and `write_file(/)`.

## 5. Artifacts and events (cxe-compatible, with one additional artifact)

| File | Contents |
|---|---|
| `task.md` | Original prompt |
| `cmd.txt` | Final argv, one argument per line, including the `--settings` JSON and a placeholder for the prompt |
| `result.json` | **Specific to agye.** Raw agy stdout (the envelope) |
| `events.jsonl` | Synthetic events described below |
| `last.txt` | On success, the envelope's `response`. On failure, write the `response` if present, or leave the file empty. |
| `stderr.log` | agy stderr, including precheck output if the precheck fails |
| `exit.code` | A number followed by a newline. **Always write the complete file**, including on cancellation by signal. |

`events.jsonl` contains one JSON object per line.

```
{"type":"run.started","engine":"agy","run":"<out-dir basename>","cwd":"…","model":"…|null","sandbox":"ws|ro"}
{"type":"turn.completed","engine":"agy","run":"…","conversation_id":"…","status":"…","finished_reason":"…","duration_seconds":0,"num_turns":0,"usage":{…}}
{"type":"turn.failed","engine":"agy","run":"…","reason":"precheck|status|exit|parse|timeout|signal","status":"…","error":"…"}
```

- Write `turn.completed` only once and only on success under §8. Write `turn.failed` on failure. SIGKILL
  leaves neither event, so `cxe:task-accept` returns `BLOCKED` when it finds no `turn.completed` for this run.
- The `run` field proves that the event belongs to the current run.
- Omit the original prompt and environment variables from events. Keep sensitive information in `result.json` only.

## 6. Process control (matches the cxe guardian, **[verified]** from the cxe source code)

- A separate guardian process creates its own process group. agy and all its descendants join that group.
  The wrapper ensures that the whole group is cleaned up before it exits.
- Forward HUP, INT, QUIT, and TERM to the entire process group and send KILL after a two-second grace period.
  Record `128+N` in `exit.code` for signal number N (129/130/131/143), or 137 for escalation to KILL.
  Preserve an inherited `nohup`-style HUP ignore disposition. Always treat TERM as cancellation.
- Keep cancellation signals blocked throughout cleanup to ensure a complete write of `exit.code`.
- The guardian and wrapper use a pipe for the handshake. The wrapper starts agy only after the guardian is ready.
- As in cxe, lower CPU priority only in the task child. Before redirecting stderr, raise its niceness to 10 if
  it is below 10. The wrapper, guardian, and `agy models` precheck keep their priority. On failure, warn once
  on the wrapper's stderr and start agy as usual. Commands inherit the task's niceness. In agy's `ws` sandbox
  on macOS, `nice` cannot lower CPU priority (**[verified]**). The OS blocks `setpriority`, but the command
  still runs at the inherited niceness.
- An additional **watchdog** starts the cancellation sequence (TERM → 2s → KILL) and exits with code 124 if the run
  is still active after `--timeout` plus 60 seconds of wall time. `--print-timeout` does not cover sign-in
  (**[verified]** by a hang despite `--print-timeout 5s`).
- The skill layer prevents parallel runs in the same repository while a write is still in progress. `agye` itself
  does not implement this restriction.

## 7. Sign-in precheck

- Run `agy models`. When signed out, it prints `Error: Please sign in…` within about two seconds and exits
  with code 1 (**[verified]**). The successful output and exit code after sign-in are **[open]**.
- The precheck has its own 15-second watchdog and cleans up the process group on timeout. Write precheck output
  to `stderr.log` and omit it from `last.txt`.
- Exit code 0 passes the precheck. A nonzero exit, timeout, or missing `agy` fails it. Exit with code 69 for
  failure, or 127 if `agy` is missing, and print this line to stderr.
  `agye: not signed in to agy; run 'agy' interactively to sign in`.
- The precheck is **mandatory** and has no off switch because `agy -p` hangs when signed out instead of exiting
  with an error.
- On precheck failure, the skill pauses and reports what happened. It neither reassigns the task to Codex
  automatically nor retries.

## 8. Result evaluation (fail-closed)

Declare success (exit code 0) only when all of these conditions hold.

1. No signal canceled the run, the watchdog did not fire, and agy exited with code 0.
2. `result.json` is a valid JSON object.
3. `status` matches the default set `success|ok|completed|done` case-insensitively. The comma-separated
   `AGYE_OK_STATUS` can override this set. Live probes observed `SUCCESS`, which still has to meet the
   remaining conditions.
4. `error` is empty or absent.
5. `response` is nonempty after trimming whitespace.

Use the first matching exit code in order from top to bottom.

| Exit code | Meaning |
|---|---|
| 128+N | Canceled by signal N (129/130/131/143 for HUP/INT/QUIT/TERM, 137 for escalation to KILL) |
| 124 | Watchdog timeout |
| 127 | `agy` not found |
| 69 | Sign-in precheck failed |
| 64 | Usage error (as in cxe) |
| 74 | Wrapper I/O or guardian failure (as in cxe) |
| 1–63 | Pass through agy's nonzero exit code unchanged. Probes observed 2 for argument usage errors and 3 when `--print-timeout` expired. Map codes outside this range to 70 and record the real value in the event. |
| 70 | agy exited with code 0 and failed evaluation under §8 (unexpected status, error present, empty response, or invalid JSON) |
| 0 | Success |

## 9. Configuration file

`defaults.env.example` leaves every entry commented out for users to uncomment.

```
# AGYE_MODEL=<Gemini model ID listed by agy models after login>
# AGYE_EFFORT=
# AGYE_SANDBOX=ws
# AGYE_OUT_ROOT=/absolute/path/to/runs
# AGYE_TIMEOUT=45m
# AGYE_OK_STATUS=success,ok,completed,done
```

`AGYE_MODEL` is unset by default. Model IDs can only be looked up after signing in **[open]**.

## 10. Plugin layer (skill and command)

`/agye:task-run` follows `cxe:task-run` with the following differences.

- Call `agye` and forward `-m/-e/--sandbox/--timeout` values the user explicitly supplies. Use `--sandbox ws` for
  code changes and pass each additional command prefix required for the brief's acceptance checks with its own
  `--allow-cmd`. Use `--sandbox ro` for read-only research and reviews.
- At startup, read `agye: out-dir: `. Keep the four completion checks and require the `turn.completed` event
  to include `engine:"agy"` and the current `run`. Also check `stderr.log` even if the exit code is 0 and
  `turn.completed` is valid. If it contains `auto-denied`, report which tool or command was denied and that
  part of the work may not have run. Let the user decide whether to rerun with another `--allow-cmd` in `--sandbox ws`.
- On precheck failure (69), quota exhaustion, or sign-in failure, pause and report the problem without switching
  models or accounts.
- The brief template must spell out the applicable rules, since agy reads `GEMINI.md` and `AGENTS.md`.
  The OS sandbox blocks `~/.ssh`, `.env`, and `~/.git-credentials` and disables network access by default.
  Include credential references only. agy must never run `git add`, `git commit`, or `git push`. The task
  takes precedence over global commit instructions. Leave changes in the working tree for Claude to accept.
- Call `cxe:task-accept` on completion (reuse the skill across plugins). State in the skill text that Codex
  handles `NEEDS_FIX` repairs through `cxe`.
- Share the active-run ledger with cxe, with at most four active runs in total. If a write is still in progress
  in the same repository, start no further runs with either cxe or agye.
- Require separate user authorization each time before pushing or installing or updating a plugin.

The `/agye:agye` command corresponds to `/cxe:cxe`. Claude reviews the diff after one background run,
without editing code or committing.

## 11. Test requirements (acceptance criteria for step 3)

Use a fake `agy` throughout testing. **Never call the real `agy` or read from or write to the real `~/.gemini`,
`~/.claude`, or `~/.config`.** Follow the cxe approach. Point `HOME` to a temporary directory and keep only the fake
`agy` and system tools on PATH. On macOS, use `sandbox-exec` to block writes outside the temporary directory.
Compare lstat snapshots of the real HOME taken before and after the run.

The fake `agy` (`tests/fake-agy`) must support at least these modes, selected through environment variables.

| Mode | Behavior |
|---|---|
| Default | Print a success envelope and exit with code 0. Record argv (NUL-delimited), cwd, stdin, and niceness for each phase under `$HOME/fake/`. |
| `models` subcommand | Exit with code 0 by default. With `FAKE_MODELS=unauth`, print the sign-in prompt and exit with code 1. With `FAKE_MODELS=hang`, hang indefinitely. |
| Failure envelope | `status:"ERROR"` or an `error`, an empty `response`, invalid JSON, or empty output. All exit with code 0. |
| Nonzero exit | 1, 2, 70, 139 |
| Hang / signal | Match cxe's `fake-codex` modes `grandchild`, `stubborn`, `exit-cleanly`, `count-term`, and `release`. |

Required coverage corresponds case by case to cxe's `suite.sh`, excluding Codex-specific native argument classification.

- For all usage errors, exit with code 64 without starting agy. Cover empty prompts, missing values, unknown options,
  native argument guards (including single-dash long names, combined short options, the `--no-` prefix, and case variants),
  nonpositive `--timeout`, model or effort values beginning with `-`, prompts containing NUL or exceeding 128 KiB,
  `-C` pointing to a non-directory, a prompt file supplied with task words, and the Claude model guard.
- For argv construction, preserve prompt bytes, including newlines, a leading `-`, and non-UTF-8 input. Match the
  argv recorded by fake agy in `cmd.txt` except for the prompt placeholder. Preserve the order and boundaries of
  native arguments. Create no artifacts for `--dry-run`.
- For permissions, check the exact `--mode` and `--settings` contents and order in both modes. Cover resolving
  a symlink passed to `-C` to its real path, validating and deduplicating additional prefixes, and keeping the
  native argument guard active after appending prefixes.
- For artifacts, check that all seven files exist with mode 0600, that the directory has mode 0700, and that
  `exit.code` is complete. Reject existing reserved artifact names, symlinks, and nonempty directories with
  open permissions.
- For the precheck, signed-out, hung, and missing agy cases exit with codes 69, 69, and 127 respectively.
  In all three cases, **never** execute `agy -p`. The fake agy invocation record must contain no `-p=`.
- For CPU priority, check that the precheck keeps the inherited niceness and the task uses `max(10, inherited)`,
  including when the inherited value exceeds 10. A failed `setpriority` must produce one warning on the wrapper's
  stderr and leave `stderr.log`, argv, the other artifacts, and a nonzero agy exit code unchanged.
- For evaluation, exit with code 70 and write `turn.failed` for failed envelopes, including `SUCCESS` with an empty
  response after an automatic denial. For success envelopes, exit with code 0 and write `turn.completed` and a
  nonempty `last.txt`. Allow `AGYE_OK_STATUS` to override the default success statuses. Pass through agy codes
  1, 2, and 3 unchanged and map 139 to 70.
- For signals, map HUP/INT/QUIT/TERM to 129/130/131/143, including during precheck. Kill stubborn children and
  grandchildren together after two seconds and record 137, including during precheck. Cover consecutive TERM signals,
  a complete `exit.code` across 100 repeated TERM tests, cancellation while reading stdin, and watchdog exit code 124.
- Check default precedence (CLI > environment > file) and warnings for unknown `AGYE_*` keys.
- In `tests/plugin.pl`, verify that `.claude-plugin` contains only `plugin.json` and `marketplace.json`, that
  names are valid and `version` is omitted, and that there are no personal names, email addresses, or local paths.
  Require the CPU-heavy work rule with at most two concurrent processes and a bounded `timeout` of at most
  120 seconds per run. Reject `nice -n` anywhere in the brief template.

## 12. Step 6 probe results (after sign-in)

These results come from live probes with a free account on `agy` 1.5.25.

| ID | Probe results or questions to confirm | Impact |
|---|---|---|
| U1 | **probed 2026-12-08**. When a headless tool call is automatically denied, agy can exit with code 0 and return an envelope with `status:"SUCCESS"` and an empty `response`. The timeout envelope has `status:"ERROR"` and `finished_reason:"print_timeout"`. Other status values remain unconfirmed. | §8 success set |
| U2 | **probed 2026-12-08**. `ws` repaired code with `accept-edits` and the specified allow rules, and the test output was `ok`. `ro` completed a follow-up review in `plan` mode with the workspace unchanged, and only produced a plan for tasks that called for action. The OS sandbox blocked network access, writes to `.git/index.lock`, and reads from `~/.ssh`. | §4 mode table |
| U3 | **probed 2026-12-08**. The `command(cat)` allow rule did not permit the compound command `cat f; touch x`, the redirection `cat f > g`, or the command substitution `cat $(touch x; echo f)`. All three were denied automatically (`auto-denied`) and created no files. `command(git push)` blocked direct calls, and `command(git push*)` had no effect. With `command(git push origin)` allowed and `command(git push)` denied, the deny rule took precedence. The push was denied and the remote had no refs. A call wrapped in a shell can bypass the direct-command deny rule. | §4 permission rules |
| U4 | **probed 2026-12-08**. When sent TERM, `agye` exited with code 143 and recorded a `turn.failed` event with `reason:"signal"`. No `agy` or guardian processes remained. The effects of KILL and the session state and artifacts of a terminated `agy -p` run remain unconfirmed. | §6 |
| U5 | **probed 2026-12-08**. Multiline prompts worked when passed as `-p=<prompt>`. Prompts beginning with `-`, very large prompts, and stdin input remain unconfirmed. | §2 |
| U6 | **probed 2026-12-08**. After sign-in, `agy models` exited with code 0 and listed four models. The probe did not record their IDs. | §7, §9 |
| U7 | **probed 2026-12-08**. When `--print-timeout` expired, agy exited with code 3 and returned an envelope with `status:"ERROR"` and `finished_reason:"print_timeout"`. agye passed through the exit code unchanged. | §8 exit code table |
| U8 | **probed 2026-12-08**. Headless agy loads the workspace `AGENTS.md` and the user's global `~/.gemini/GEMINI.md`. The brief must explicitly prohibit commits to avoid repeated attempts triggered by global commit instructions. | Brief template |
| U9 | Confirm the event shape of `--output-format stream-json` and whether it can provide live progress. | Future enhancement. The current `json` mode only produces output at the end. |
| U10 | **probed 2026-12-08**. Valid `--mode` values are `accept-edits`, `auto`, and `plan`. On a free account, `auto` prints a warning and falls back. Single-dash long names, `--no-*`, combined short options, aliases, repeated options, and overrides from environment variables or project settings remain unconfirmed. | §2.3 native argument guard |
| U11 | Confirm whether `--add-dir` widens the areas that `ws` can write to, whether `--agent` comes with its own permission configuration, and whether `--log-file` can write to arbitrary paths. | §2.3 allowed arguments |
| U12 | **probed 2026-12-08**. The probe covered only `agy models`. It exited with code 0 on TERM and 137 on KILL. The exit code for an `agy -p` run terminated by an external signal remains unconfirmed. | §8 exit code table, §5 reason values |

## 13. Non-goals and known limitations

- Parallel scheduling of multiple instances and worktree management are handled by the skill or user.
- The plugin never switches models or accounts automatically. On quota exhaustion or sign-in failure, it pauses
  and reports the problem.
- `result.json` stays empty until the run ends, so background runs show no live progress (pending U9).
- The `agy -p` prompt is visible in `ps`. The brief must contain no secrets, and the program does not enforce that rule.
- Both an external signal killing agy and cancellation of the wrapper use `128+N` (U12). KILL escalation targets only
  the process group, so the wait may hang if agy leaves that group (unverified). Prompt errors after artifact
  creation are recorded as `reason:"status"`. §5 lists no specific reason value for them. The `eval`
  block relies on the final bare hash as its return value.
- U1 confirmed `SUCCESS` and the timeout's `ERROR`. The wrapper uses the default success set in §8 and evaluates
  the result against all the success conditions.
