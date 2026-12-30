#!/bin/sh
# Portions derived from cxe. Copyright (c) 2026 Toolsify. MIT license.
set -eu
repo=$1
agye=$repo/bin/agye
tests=$repo/tests
fake=$HOME/fake
stdout=$HOME/wrapper.out
stderr=$HOME/wrapper.err
expected=$HOME/expected
run_id=0

pass() { printf 'ok - %s\n' "$*"; }
fail() {
    printf 'FAILED: %s\n' "$*" >&2
    if test -f "$stderr"; then cat "$stderr" >&2; fi
    exit 1
}
new_run() {
    run_id=$((run_id + 1))
    out="$HOME/run $run_id"
}
run() {
    "$agye" --out-dir "$out" "$@" >"$stdout" 2>"$stderr"
}
status_is() {
    wanted=$1
    shift
    actual=0
    "$@" || actual=$?
    test "$actual" -eq "$wanted" || fail "expected exit $wanted, got $actual"
}
verify_run() {
    /usr/bin/perl -I "$tests" -MAgyeTest=verify_run -e 'verify_run(@ARGV)' -- "$out" "$@"
}
call_count() {
    wc -l <"$fake/calls" | tr -d ' '
}
usage() {
    new_run
    before=$(call_count)
    status_is 64 run "$@"
    grep -q '^agye:' "$stderr" || fail 'usage diagnostic lacks agye: prefix'
    test ! -s "$stdout" && test ! -e "$out" || fail 'usage error printed argv or created artifacts'
    test "$(call_count)" -eq "$before" || fail 'usage error invoked fake agy'
}
args_are() {
    args_with_policy_are "$HOME/work" '' "$@"
}
args_with_policy_are() {
    /usr/bin/perl -I "$tests" -MAgyeTest=read_bytes -MEncode=decode -MJSON::PP -e '
        my ($fake, $out, $cwd, $extra, $prompt, $duration, $mode, $model, $effort, @native) = @ARGV;
        my @expected = ("-p=$prompt", "--output-format", "json", "--print-timeout", $duration);
        push @expected, ("--model", $model) if length $model;
        push @expected, ("--effort", $effort) if length $effort;
        my @allow = map { "command($_)" } (
            qw(ls cat head tail wc grep pwd), "git status", "git diff", "git log", "git show",
            split(/\n/, decode("UTF-8", $extra)),
        );
        push @allow, "write_file(" . decode("UTF-8", $cwd) . ")" if $mode eq "accept-edits";
        my @deny = ("command(git push)", "command(ssh)", "command(scp)", "command(sudo)");
        my $settings = JSON::PP->new->utf8->canonical->encode({ permissions => { allow => \@allow, deny => \@deny } });
        push @expected, ("--sandbox", "--mode", $mode, "--settings", $settings, @native);
        my $argv = read_bytes("$fake/argv");
        die "fake agy argv mismatch for mode $mode\n" unless $argv eq join("\0", @expected, "");
        $expected[0] = "-p=<task.md>";
        die "saved cmd.txt mismatch\n" unless read_bytes("$out/cmd.txt") eq join("\n", "agy", @expected, "");
        die "saved task.md mismatch\n" unless read_bytes("$out/task.md") eq $prompt;
    ' -- "$fake" "$out" "$@"
}

case "$HOME" in
    /tmp/agye-tests-*|/private/tmp/agye-tests-*) ;;
    *) fail 'must run with the temporary HOME from tests/run.sh' ;;
esac
test "$PATH" = "$HOME/bin:/usr/bin:/bin" && test "$(command -v agy)" = "$HOME/bin/agy" &&
    cmp -s "$HOME/bin/agy" "$tests/fake-agy" || fail 'PATH does not contain the isolated fake agy'
: > "$fake/calls"

new_run
run 'minimal task'
args_are 'minimal task' 45m plan '' ''
verify_run 0
printf 'models\nprint\n' >"$expected"
cmp "$expected" "$fake/calls" || fail 'expected precheck followed by main command'
printf 'models\0' >"$expected"
cmp "$expected" "$fake/models.argv" || fail 'unexpected precheck argv'
test ! -s "$fake/stdin" && test ! -s "$fake/models.stdin" || fail 'agy phase received wrapper stdin'
printf 'fake model list\nfake diagnostic\n' >"$expected"
cmp "$expected" "$out/stderr.log" || fail 'stderr.log lacks precheck output followed by agy diagnostics'
cmp "$fake/result" "$out/result.json" || fail 'result.json changed fake agy stdout'
printf 'agye: out-dir: %s\nagye: exit 0; last: %s/last.txt\n' "$out" "$out" >"$expected"
cmp "$expected" "$stderr" && test ! -s "$stdout" || fail 'unexpected non-TTY success summary'
pass 'default run prechecks login, uses ro and 45m, and writes an exact success envelope and event'

inherited_nice=$(/usr/bin/perl -e 'print getpriority(0, 0)')
test "$(cat "$fake/models.nice")" -eq "$inherited_nice" || fail 'login precheck changed niceness'
test "$(cat "$fake/nice")" -eq "$((inherited_nice < 10 ? 10 : inherited_nice))" || fail 'wrong task niceness'
pass 'only the task raises niceness to at least 10'

cp "$out/cmd.txt" "$expected"
printf '%s\n' --add-dir x --agent=name --log-file '' - -x >>"$expected"
new_run
before=$(call_count)
status_is 0 run --dry-run task -- --add-dir x --agent=name --log-file '' - -x
cmp "$expected" "$stdout" && test ! -s "$stderr" || fail 'dry-run changed allowed native argv'
test ! -e "$out" && test "$(call_count)" -eq "$before" || fail 'dry-run created artifacts or invoked agy'
pass 'dry-run preserves native option order, an empty value, a lone dash and an unmanaged short option'

# Model niceness across fork and exec even when the test runner cannot change its own priority.
cat >'TestPriority.pm' <<'MOCK'
package TestPriority;
use Errno qw(EPERM);
BEGIN {
    *CORE::GLOBAL::getpriority = sub { $ENV{FAKE_NICE} };
    *CORE::GLOBAL::setpriority = sub {
        if ($ENV{FAKE_DENY_PRIORITY}) {
            $! = EPERM;
            return 0;
        }
        $ENV{FAKE_NICE} = $_[2];
        return 1;
    };
}
1;
MOCK
for initial in -1 10 15; do
    new_run
    (PERL5LIB="$HOME/work" PERL5OPT=-MTestPriority FAKE_NICE=$initial FAKE_DENY_PRIORITY=$((initial >= 10)) run task)
    verify_run 0
    test "$(cat "$fake/models.nice")" -eq "$initial" || fail "precheck changed inherited niceness $initial"
    test "$(cat "$fake/nice")" -eq "$((initial < 10 ? 10 : initial))" || fail "wrong task niceness for $initial"
    if grep -q '^agye: cannot lower agy priority:' "$stderr"; then fail "unexpected priority warning for $initial"; fi
done
pass 'a valid niceness of -1 becomes 10 and inherited values of 10 and 15 are left alone'

new_run
(PERL5LIB="$HOME/work" PERL5OPT=-MTestPriority FAKE_NICE=0 FAKE_DENY_PRIORITY=1 FAKE_EXIT=7 status_is 7 run task)
args_are task 45m plan '' ''
verify_run 7 exit 7
test "$(grep -c '^agye: cannot lower agy priority:' "$stderr")" -eq 1 &&
    grep -q '^agye: cannot lower agy priority: setpriority: .' "$stderr" || fail 'expected one setpriority warning'
printf 'fake model list\nfake diagnostic\n' >"$expected"
cmp "$expected" "$out/stderr.log" || fail 'setpriority failure changed stderr.log'
cmp "$fake/result" "$out/result.json" || fail 'setpriority failure changed result.json'
printf 'fake answer\n' >"$expected"
cmp "$expected" "$out/last.txt" || fail 'setpriority failure changed last.txt'
pass 'setpriority failure warns once on wrapper stderr and preserves argv, artifacts and exit 7'

new_run
run -m gemini-example -e unlisted --sandbox ws --timeout 1h30m task -- --add-dir 'native path' --agent=name
args_are task 1h30m accept-edits gemini-example unlisted --add-dir 'native path' --agent=name
verify_run 0
pass 'explicit model, effort, workspace sandbox, duration and native arguments reach agy in order'

policy_dir="$HOME/work/policy target 目录"
mkdir "$policy_dir"
ln -s "$policy_dir" 'policy link'
for tier in ws ro; do
    case "$tier" in
        ws)
            mode=accept-edits
            set -- --allow-cmd '  python3  ' --allow-cmd='git grep' --allow-cmd python3 --allow-cmd cat \
                --allow-cmd 'npm 测试' --allow-cmd 'python3 -m pytest' --allow-cmd 'git blame'
            extra_commands=$(printf '%s\n' python3 'git grep' 'npm 测试' 'python3 -m pytest' 'git blame')
            ;;
        ro)
            mode=plan
            set --
            extra_commands=''
            ;;
    esac
    set -- --sandbox "$tier" -C 'policy link' "$@" task
    new_run
    run "$@"
    args_with_policy_are "$policy_dir" "$extra_commands" task 45m "$mode" '' ''
    verify_run 0
    printf '%s' "$policy_dir" >"$expected"
    cmp "$expected" "$fake/cwd" && cmp "$expected" "$fake/models.cwd" || fail "$tier agy phases did not use the resolved directory"
    cp "$out/cmd.txt" "$expected"
    new_run
    before=$(call_count)
    status_is 0 run --dry-run "$@"
    cmp "$expected" "$stdout" && test ! -s "$stderr" || fail "$tier dry-run changed the expected policy or argv"
    test ! -e "$out" && test "$(call_count)" -eq "$before" || fail 'dry-run created artifacts or invoked agy'
    pass "$tier argv, cmd.txt and dry-run match the exact mode and rules with a symlinked cwd"
done

printf '%s\n\377\n\n' '-leading prompt $HOME `uname` quote: "' >'task input'
prompt=$(cat 'task input'; printf '@')
prompt=${prompt%@}
native_bytes=$(printf 'path\200')
native_lines=$(printf 'first\nsecond')
mkdir 'nested dir'
new_run
run --cd 'nested dir' --task-file 'task input' -- --add-dir "$native_bytes" --agent "$native_lines" --log-file ''
args_are "$prompt" 45m plan '' '' --add-dir "$native_bytes" --agent "$native_lines" --log-file ''
verify_run 0
printf %s "$HOME/work/nested dir" >"$expected"
cmp "$expected" "$fake/cwd" && cmp "$expected" "$fake/models.cwd" || fail 'one agy phase used the wrong cwd'
if grep -Fq 'leading prompt' "$out/events.jsonl"; then fail 'events exposed prompt text'; fi
pass 'task-file preserves leading dash, newlines and non-UTF-8 bytes and native argv boundaries under -C'

new_run
run 'two words' '--dry-run' '--allow-cmd' tail -- --add-dir 'another path'
args_are 'two words --dry-run --allow-cmd tail' 45m plan '' '' --add-dir 'another path'
verify_run 0
new_run
run <'task input'
args_are "$prompt" 45m plan '' ''
verify_run 0
test ! -s "$fake/stdin" && test ! -s "$fake/models.stdin" || fail 'wrapper did not consume stdin itself'
new_run
printf '\013\014' >"$expected"
run <"$expected"
args_are "$(cat "$expected")" 45m plan '' ''
verify_run 0
pass 'first positional word ends wrapper option parsing and stdin capture preserves the prompt bytes'

new_run
run --timeout 500ms -m example 'unique prompt text' -- --agent 'two words'
verify_run 0
args_are 'unique prompt text' 500ms plan example '' --agent 'two words'
cp "$out/cmd.txt" "$expected"
new_run
before=$(call_count)
(PATH=/usr/bin:/bin run --dry-run --timeout 500ms -m example 'unique prompt text' -- --agent 'two words')
cmp "$expected" "$stdout" && test ! -s "$stderr" || fail 'dry-run did not show the final placeholder argv'
test ! -e "$out" && test "$(call_count)" -eq "$before" || fail 'dry-run created artifacts or invoked agy'
(PATH=/usr/bin:/bin run --help)
grep -iq 'usage:.*agye' "$stdout" || fail 'help did not show usage'
grep -Fq -- '--allow-cmd PREFIX' "$stdout" || fail 'help did not show --allow-cmd PREFIX'
test ! -e "$out" && test "$(call_count)" -eq "$before" || fail 'help created artifacts or invoked agy'
pass 'dry-run and help work without agy and create no artifacts'

usage --unknown
grep -Fq -- '--unknown' "$stderr" || fail 'unknown option diagnostic lacks spelling'
for option in -m --model -e --effort -C --cd --sandbox --allow-cmd --task-file --out-dir --timeout; do usage "$option"; done
usage --sandbox yolo task
usage --task-file ''
usage --out-dir '' task
usage --cd '' task
usage --task-file 'task input' extra words
usage --task-file 'missing task'
usage -C 'missing dir' task
usage --dry-run --cd 'task input' task
pass 'unknown, missing, invalid and conflicting options fail with exit 64 before agy starts'

usage --sandbox ws --allow-cmd= task
for prefix in '' '   ' 'git*' 'git(' 'git)' "$(printf 'git\nstatus')" \
    "$(printf 'git\rstatus')" "$(printf 'git\tstatus')" "$(printf 'git\177')" \
    "$(printf 'git\302\205status')" "$(printf 'git\342\200\250status')" '-python3' '  --settings  '; do
    usage --sandbox ws --allow-cmd "$prefix" task
    grep -Fq -- '--allow-cmd' "$stderr" || fail 'invalid-prefix diagnostic omitted --allow-cmd'
done
for command in sh bash zsh dash ksh fish env eval exec xargs nohup sudo ssh scp /bin/sh ./bash /usr/bin/env SH \
    csh tcsh ash mksh yash rc command builtin timeout stdbuf nice time doas su busybox setsid /usr/bin/timeout TIMEOUT; do
    usage --sandbox ws --allow-cmd "  $command arg  " task
    grep -Fq -- "--allow-cmd does not permit $command as the first word" "$stderr" ||
        fail "forbidden-prefix diagnostic lacks the blocked first word $command"
done
pass 'allow-cmd rejects malformed prefixes and blocked first-word basenames regardless of case'

printf '%s\n' 'agye: value for --allow-cmd must be valid UTF-8' >"$expected"
for prefix in "$(printf 'git\377')" "$(printf 'git\300\200')" "$(printf '\377')"; do
    usage --sandbox ws --allow-cmd "$prefix" task
    cmp "$expected" "$stderr" || fail 'invalid UTF-8 prefix did not produce only the expected --allow-cmd diagnostic'
    usage --sandbox ws --allow-cmd="$prefix" task
    cmp "$expected" "$stderr" || fail 'invalid UTF-8 prefix did not produce only the expected --allow-cmd diagnostic'
done
pass 'allow-cmd rejects invalid UTF-8 in separate and equals values'

for prefix in 'git push' 'git push origin' '  git   push origin main  '; do
    usage --sandbox ws --allow-cmd "$prefix" task
    grep -Fq -- '--allow-cmd does not permit git push prefixes because git push is denied' "$stderr" ||
        fail 'git push prefix diagnostic does not explain the deny rule'
done
pass 'allow-cmd rejects git push and longer prefixes with the same first two words'

allow_cmd_ro_usage() {
    usage "$@"
    grep -Fq -- '--allow-cmd requires --sandbox ws' "$stderr" || fail 'allow-cmd diagnostic lacks the sandbox requirement'
}
allow_cmd_ro_usage --allow-cmd cat task
allow_cmd_ro_usage --sandbox ro --allow-cmd python3 task
(AGYE_SANDBOX=ro allow_cmd_ro_usage --allow-cmd='git blame' task)
pass 'allow-cmd requires ws with the default, explicit or environment-selected ro sandbox'

mkdir 'star*dir'
usage --sandbox ws -C / task
usage --sandbox ws -C 'star*dir' task
pass 'workspace write rules reject the filesystem root and wildcard paths'

for unsafe_dir in 'paren)dir' 'paren(dir' "$(printf 'control\tdir')" "$(printf 'control\302\205dir')"; do
    mkdir "$unsafe_dir"
    usage --sandbox ws -C "$unsafe_dir" task
    grep -Fq -- 'working directory for --sandbox ws must not contain parentheses or control characters' "$stderr" ||
        fail 'workspace diagnostic lacks the path character restriction'
    new_run
    run --sandbox ro -C "$unsafe_dir" task
    args_with_policy_are "$HOME/work/$unsafe_dir" '' task 45m plan '' ''
    verify_run 0
    printf '%s' "$HOME/work/$unsafe_dir" >"$expected"
    cmp "$expected" "$fake/cwd" && cmp "$expected" "$fake/models.cwd" ||
        fail 'ro agy phases did not use the directory with a rule-unsafe character'
done
ln -s 'paren)dir' 'unsafe policy link'
usage --sandbox ws -C 'unsafe policy link' task
grep -Fq -- 'working directory for --sandbox ws must not contain parentheses or control characters' "$stderr" ||
    fail 'workspace diagnostic did not identify the unsafe symlink target'
pass 'ws rejects resolved paths with parentheses or controls while ro uses them without a write rule'

invalid_utf8_parent=$(mktemp -d "$HOME/work/invalid-utf8-XXXXXXXX")
invalid_utf8_dir="$invalid_utf8_parent/$(printf 'bad\377dir')"
if mkdir "$invalid_utf8_dir" 2>"$stderr"; then
    usage --sandbox ws -C "$invalid_utf8_dir" task
    printf '%s\n' 'agye: working directory for --sandbox ws must be valid UTF-8' >"$expected"
    cmp "$expected" "$stderr" || fail 'invalid UTF-8 workspace path did not produce the expected ws diagnostic'
    new_run
    run --sandbox ro -C "$invalid_utf8_dir" task
    args_with_policy_are "$invalid_utf8_dir" '' task 45m plan '' ''
    verify_run 0
    printf '%s' "$invalid_utf8_dir" >"$expected"
    cmp "$expected" "$fake/cwd" && cmp "$expected" "$fake/models.cwd" ||
        fail 'ro agy phases did not use the directory with invalid UTF-8'
    rmdir "$invalid_utf8_dir"
    pass 'ws rejects a directory with invalid UTF-8 while ro uses it without a write rule'
else
    printf 'skip - cannot create a directory with invalid UTF-8 (%s)\n' "$(sed 's/^.*: //' "$stderr")"
fi
rmdir "$invalid_utf8_parent"

home_workspace_usage() {
    usage --sandbox ws -C "$1" task
    grep -Fq -- 'working directory for --sandbox ws must not be a home directory or its ancestor' "$stderr" ||
        fail 'workspace diagnostic lacks the home directory restriction'
}
home_workspace_usage "$HOME"
mkdir -p 'home parent/home/child' 'home parent/home-sibling'
ln -s 'home parent/home' 'home alias'
ln -s "$fake" 'home parent/home/fake'
home_alias="$HOME/work/home alias"
cat >'TestPasswdHome.pm' <<'MOCK'
package TestPasswdHome;
BEGIN {
    *CORE::GLOBAL::getpwuid = sub { (('') x 7, $ENV{AGYE_TEST_PASSWD_HOME}) };
}
1;
MOCK
for directory in 'home parent/home' 'home parent'; do
    (HOME="$home_alias" home_workspace_usage "$directory")
    (PERL5LIB="$HOME/work" PERL5OPT=-MTestPasswdHome AGYE_TEST_PASSWD_HOME="$home_alias" \
        home_workspace_usage "$directory")
done
if test -d 'HOME PARENT/HOME'; then
    (HOME="$home_alias" home_workspace_usage 'HOME PARENT/HOME')
fi
(HOME="$HOME/work/home parent/missing/home" home_workspace_usage 'home parent')
for directory in 'home parent/home/child' 'home parent/home-sibling'; do
    new_run
    (HOME="$home_alias" run --sandbox ws -C "$directory" task)
    args_with_policy_are "$HOME/work/$directory" '' task 45m accept-edits '' ''
    verify_run 0
done
pass 'ws applies the home restrictions to both home sources and accepts descendants and sibling paths'

native_diagnostic() {
    grep -Fq -- "${1%%=*}" "$stderr" || fail "native diagnostic lacks option $1"
    if test "$2" = managed; then
        grep -Eiq 'manag|reserv|control' "$stderr" || fail "native diagnostic does not identify $1 as managed"
    else
        for form in --long '-x value' '-x=value'; do
            grep -Fq -- "$form" "$stderr" || fail "native diagnostic for $1 lacks advice to use $form"
        done
    fi
}
native_usage() {
    usage task -- "$1"
    native_diagnostic "$@"
    usage task -- --agent example "$1"
    native_diagnostic "$@"
    usage --dry-run task -- --agent example -- "$1"
    native_diagnostic "$@"
    usage --sandbox ws --allow-cmd python3 task -- --agent example "$1"
    native_diagnostic "$@"
}
for option in -p --print --prompt --prompt-interactive -i --output-format --input-format \
    --print-timeout --sandbox --mode --settings --allow-cmd --no-allow-cmd --ALLOW-CMD --dangerously-skip-permissions \
    -c --continue --conversation -r --resume --no-sandbox --no-dangerously-skip-permissions \
    --Sandbox --SANDBOX; do
    for spelling in "$option" "$option=value"; do
        native_usage "$spelling" managed
    done
done
native_usage --SANDBOX=false managed
usage --dry-run task -- --settings='{}'
pass 'reserved native options, including short aliases, case and no- variants, are rejected even after a second delimiter'

for spelling in -sandbox -sandbox=false -mode=auto '-settings={}' -allow-cmd -dangerously-skip-permissions \
    -output-format=text -print-timeout=0s -xp=1 -pvalue -mclaude; do
    native_usage "$spelling" unsupported
done
pass 'native Go-style long options, clusters and attached short values are rejected with spelling advice'

model_usage() {
    usage "$@"
    grep -Fq 'AGYE_ALLOW_CLAUDE=1' "$stderr" || fail 'restricted model did not reach the model guard'
}
for model in hidden-Claude example-SONNET example-opus example-FaBlE; do
    model_usage --model "$model" task
done
(AGYE_MODEL=example-sonnet model_usage task)
(AGYE_ALLOW_CLAUDE=true model_usage -m example-fable task)
model_usage --model claude-x task
model_usage --model=example-sonnet task
model_usage -m example-opus task
model_usage -m=example-fable task
model_usage task -- --model claude-x
model_usage task -- --model=example-sonnet
model_usage task -- -m example-opus
model_usage task -- -m=example-fable
new_run
(AGYE_ALLOW_CLAUDE=1 AGYE_MODEL=example-sonnet run task)
args_are task 45m plan example-sonnet ''
verify_run 0
new_run
run -m=gemini-wrapper task
args_are task 45m plan gemini-wrapper ''
verify_run 0
new_run
run task -- --model=gemini-native
args_are task 45m plan '' '' --model=gemini-native
verify_run 0
pass 'restricted model names are rejected case-insensitively unless AGYE_ALLOW_CLAUDE=1'

for dash_value in -x --foo; do
    usage -m "$dash_value" task
    usage -e "$dash_value" task
done
(AGYE_MODEL=-x usage task)
(AGYE_EFFORT=-x usage task)
pass 'dash-leading CLI and environment model and effort values are rejected before agy starts'

printf '\r\n \t' >'blank task'
printf 'a\000b\n' >'nul task'
/usr/bin/perl -e 'print "a" x (128 * 1024 + 1)' >'oversize task'
usage ''
usage "$(cat 'blank task')"
usage --task-file 'blank task'
usage --task-file 'nul task'
usage --task-file 'oversize task'
before=$(call_count)
for prompt_file in /dev/null 'blank task' 'nul task' 'oversize task'; do
    new_run
    status_is 64 run <"$prompt_file"
    verify_run 64 status
done
test "$(call_count)" -eq "$before" || fail 'invalid prompts invoked fake agy'
pass 'empty, ASCII-blank, NUL and over-128-KiB prompts fail with exit 64 before login precheck'

for duration in 30 1m30 garbage 1e3s 0.4 '1h 2m' 5d 10SEC; do usage --timeout "$duration" task; done
(AGYE_TIMEOUT=forever usage task)
new_run
(AGYE_TIMEOUT=30s run task)
args_are task 30s plan '' ''
verify_run 0
pass 'Go-style duration strings are accepted verbatim and malformed CLI and environment values exit 64'

for duration in 0 0s 0.0s +0 -5s; do usage --timeout "$duration" task; done
(AGYE_TIMEOUT=0 usage task)
for duration in 45m 500ms 1.5h; do
    new_run
    before=$(call_count)
    status_is 0 run --dry-run --timeout "$duration" task
    test "$(awk '$0 == "--print-timeout" { getline; print }' "$stdout")" = "$duration" &&
        test ! -s "$stderr" || fail "dry-run did not preserve --print-timeout $duration"
    test ! -e "$out" && test "$(call_count)" -eq "$before" || fail 'dry-run created artifacts or invoked agy'
done
pass 'non-positive CLI and environment durations exit 64 and positive durations are preserved on dry-run'

new_run
mkdir "$out"
chmod 0755 "$out"
run task
verify_run 0
/usr/bin/perl -e '
    my %expected = map { $_ => 1 } qw(task.md cmd.txt result.json events.jsonl last.txt stderr.log exit.code);
    my $out = shift;
    die "wrong directory permissions\n" unless ((lstat $out)[2] & 07777) == 0700;
    opendir my $dir, $out or die "$out: $!\n";
    for my $name (readdir $dir) {
        next if $name eq "." || $name eq "..";
        die "unexpected artifact $name\n" unless delete $expected{$name};
        my $mode = (lstat "$out/$name")[2];
        die "wrong artifact type or mode for $name\n" unless defined $mode && ($mode & 0177777) == 0100600;
    }
    die "missing artifacts: " . join(", ", sort keys %expected) . "\n" if %expected;
' "$out"
pass 'an empty existing out-dir becomes 0700 and contains exactly seven regular 0600 artifacts'

before=$(call_count)
new_run
mkdir "$out"
chmod 0755 "$out"
printf 'keep this\n' >"$out/notes"
status_is 64 run task
grep -Fq '0755' "$stderr" || fail 'open-directory diagnostic omits mode'
test ! -e "$out/task.md" && test "$(cat "$out/notes")" = 'keep this' || fail 'open directory was changed'
test "$(call_count)" -eq "$before" || fail 'open directory rejection invoked fake agy'
chmod 0700 "$out"
run task
verify_run 0
test "$(cat "$out/notes")" = 'keep this' || fail 'private directory file changed'
pass 'nonempty open out-dir is refused and nonempty private out-dir preserves existing unrelated files'

before=$(call_count)
new_run
mkdir "$HOME/symlink-target"
ln -s "$HOME/symlink-target" "$out"
status_is 64 run task
test -z "$(ls -A "$HOME/symlink-target")" || fail 'out-dir symlink was followed'
new_run
printf 'keep this\n' >"$out"
status_is 64 run task
test "$(cat "$out")" = 'keep this' || fail 'regular out-dir was changed'
for name in task.md cmd.txt result.json events.jsonl last.txt stderr.log exit.code; do
    new_run
    mkdir -m 0700 "$out"
    printf 'keep this\n' >"$out/$name"
    status_is 64 run task
    test "$(ls -A "$out")" = "$name" && test "$(cat "$out/$name")" = 'keep this' || fail "overwrote $name"
done
new_run
mkdir -m 0700 "$out"
ln -s "$HOME/absent-target" "$out/task.md"
status_is 64 run task
test -L "$out/task.md" && test ! -e "$HOME/absent-target" || fail 'followed an existing artifact symlink'
test "$(call_count)" -eq "$before" || fail 'out-dir rejection invoked fake agy'
pass 'non-directories, out-dir symlinks and all existing reserved artifact names are rejected with exit 64'

before=$(call_count)
new_run
(FAKE_MODELS=unauth status_is 69 run task)
verify_run 69 precheck
grep -Fxq "agye: not signed in to agy; run 'agy' interactively to sign in" "$stderr" || fail 'missing sign-in instruction'
printf 'Error: Please sign in\nfake models diagnostic\n' >"$expected"
cmp "$expected" "$out/stderr.log" && test ! -s "$out/last.txt" && test ! -s "$out/result.json" || fail 'misrouted failed precheck output'
test "$(call_count)" -eq "$((before + 1))" && test "$(tail -n 1 "$fake/calls")" = models || fail 'login failure invoked main agy'
new_run
(PATH=/usr/bin:/bin status_is 127 run task)
verify_run 127 precheck
grep -Fxq "agye: not signed in to agy; run 'agy' interactively to sign in" "$stderr" || fail 'missing sign-in instruction when agy is missing'
test "$(call_count)" -eq "$((before + 1))" || fail 'missing agy path ran fake agy'
test ! -s "$out/result.json" && test ! -s "$out/last.txt" || fail 'missing agy created a response'
pass 'login refusal and missing agy write one precheck failure, return 69 or 127, and never run main agy'

for result in status error response missing-status missing-response structured-response structured-error \
    numeric-response invalid empty array multiple; do
    case "$result" in
        invalid|empty|array|multiple) reason=parse ;;
        *) reason=status ;;
    esac
    new_run
    (FAKE_RESULT=$result status_is 70 run task)
    verify_run 70 "$reason"
    cmp "$fake/result" "$out/result.json" || fail "$result altered the raw result.json"
    /usr/bin/perl -I "$tests" -MAgyeTest=read_bytes -MJSON::PP -e '
        my $env = eval { JSON::PP->new->allow_bignum->decode(read_bytes("$ARGV[0]/result.json")) };
        my $response = ref($env) eq "HASH" && !ref($env->{response}) ? ($env->{response} // "") : "";
        die "wrong last.txt for failed envelope\n" unless read_bytes("$ARGV[0]/last.txt") eq $response;
    ' "$out"
    pass "failed envelope ($result) records one $reason event and exits 70"
done

new_run
diagnostic='jetski: no output produced — a tool required the "write_file" permission that headless mode cannot prompt for, so it was auto-denied.'
(FAKE_STATUS=SUCCESS FAKE_RESULT=empty-response FAKE_STDERR="$diagnostic" status_is 70 run --sandbox ws task)
verify_run 70 status
cmp "$fake/result" "$out/result.json" && test ! -s "$out/last.txt" || fail 'auto-denied run changed result.json or produced a response'
grep -Fxq "$diagnostic" "$out/stderr.log" || fail 'auto-denied diagnostic was lost'
pass 'an auto-denied operation with a SUCCESS status and empty response still exits 70'

for status in success OK cOmPlEtEd done; do
    new_run
    (FAKE_STATUS=$status FAKE_RESULT=missing-error run task)
    verify_run 0
done
new_run
(AGYE_OK_STATUS=custom,finished FAKE_STATUS=FiNiShEd run task)
verify_run 0
new_run
(AGYE_OK_STATUS=custom,finished status_is 70 run task)
verify_run 70 status
pass 'default success statuses ignore case, missing error is allowed, and status override replaces the set'

for raw in 1 2 63 64 70 139; do
    mapped=$raw
    if test "$raw" -gt 63; then mapped=70; fi
    new_run
    (FAKE_EXIT=$raw status_is "$mapped" run task)
    verify_run "$mapped" exit "$raw"
    printf 'fake answer\n' >"$expected"
    cmp "$expected" "$out/last.txt" || fail 'numeric exit lost the envelope response'
    pass "agy process exit $raw maps to $mapped and is preserved in one exit event"
done

new_run
(FAKE_RESULT=print-timeout FAKE_EXIT=3 status_is 3 run --timeout 500ms task)
args_are task 500ms plan '' ''
verify_run 3 exit 3
cmp "$fake/result" "$out/result.json" || fail 'agy print-timeout changed the raw result.json'
printf 'fake partial answer\n' >"$expected"
cmp "$expected" "$out/last.txt" || fail 'agy print-timeout lost the partial response'
pass 'agy print-timeout preserves the result and partial response and passes through exit 3'

failure_tail_is() {
    tail_label=$1
    shift
    printf 'agye: exit 3; last: %s/last.txt\nagye: stderr tail:%s\n' "$out" "$tail_label" >"$expected"
    printf '%s\n' "$@" >>"$expected"
    sed -n '/^agye: exit /,$p' "$stderr" | cmp "$expected" - || fail 'unexpected failure stderr tail'
}
new_run
diagnostic=$(printf 'color\033[31m\r\377\302\233\342\200\256\t中文\nlast')
(FAKE_EXIT=3 FAKE_STDERR="$diagnostic" status_is 3 run task)
verify_run 3 exit 3
failure_tail_is '' 'fake model list' "$(printf 'color?[31m????\t中文')" last
printf 'fake model list\n%s' "$diagnostic" >"$expected"
cmp "$expected" "$out/stderr.log" && test ! -s "$stdout" || fail 'display tail changed raw output or leaked to stdout'
pass 'stderr tail sanitizes controls and invalid UTF-8 without changing stderr.log'

new_run
diagnostic=$(/usr/bin/perl -e 'print "line $_\n" for 1..12')
(FAKE_EXIT=3 FAKE_STDERR="$diagnostic" status_is 3 run task)
verify_run 3 exit 3
failure_tail_is ' (truncated)' 'line 3' 'line 4' 'line 5' 'line 6' 'line 7' 'line 8' 'line 9' 'line 10' 'line 11' 'line 12'
new_run
diagnostic=$(/usr/bin/perl -e 'print "discard this prefix\n", "x" x 4096, "end"')
(FAKE_EXIT=3 FAKE_STDERR="$diagnostic" status_is 3 run task)
verify_run 3 exit 3
failure_tail_is ' (truncated)' "$(/usr/bin/perl -e 'print "x" x 2044, "end"')"
pass 'failure stderr tail limits output to ten lines and 2048 bytes'

defaults=$HOME/.config/agye/defaults.env
mkdir -p "$HOME/.config/agye"
for invalid_default in 'AGYE_TIMEOUT=-1m' 'AGYE_MODEL=-x' 'AGYE_EFFORT=-x'; do
    printf '%s\n' "$invalid_default" >"$defaults"
    usage task
done
pass 'non-positive timeout and dash-leading model or effort in defaults.env exit 64 before agy starts'

printf '%s\n' AGYE_TIMEOUT=-1m AGYE_MODEL=-x AGYE_EFFORT=-x >"$defaults"
new_run
(AGYE_MODEL=gemini-env AGYE_EFFORT=-x AGYE_TIMEOUT=-2m run --effort cli-effort --timeout 30s task)
args_are task 30s plan gemini-env cli-effort
verify_run 0
pass 'selected timeout, model and effort override invalid lower-priority values'

cat >"$defaults" <<'DEFAULTS'
# optional defaults
AGYE_MODEL=gemini-file
AGYE_EFFORT=file-effort
AGYE_SANDBOX=ws
AGYE_TIMEOUT=40m
AGYE_OK_STATUS=file-status
AGYE_ALLOW_CMD=npm
AGYE_SURPRISE=ignored
DEFAULTS
new_run
(FAKE_STATUS=file-status AGYE_ALLOW_CMD=python3 run task)
args_are task 40m accept-edits gemini-file file-effort
verify_run 0
grep -Eq '^agye:.*AGYE_ALLOW_CMD' "$stderr" || fail 'allow-cmd was accepted in defaults.env'
grep -Eq '^agye:.*AGYE_SURPRISE' "$stderr" || fail 'unknown key lacked a warning'
new_run
(AGYE_MODEL=gemini-env AGYE_EFFORT=env-effort AGYE_SANDBOX=ro AGYE_TIMEOUT=30s AGYE_OK_STATUS=env-status \
    FAKE_STATUS=env-status run task)
args_are task 30s plan gemini-env env-effort
verify_run 0
new_run
(AGYE_MODEL=gemini-env AGYE_EFFORT=env-effort AGYE_SANDBOX=ro AGYE_TIMEOUT=30s AGYE_OK_STATUS=env-status \
    FAKE_STATUS=env-status run --model gemini-cli --effort cli-effort --sandbox ws --timeout 500ms task)
args_are task 500ms accept-edits gemini-cli cli-effort
verify_run 0
pass 'CLI overrides environment overrides defaults file and unknown file keys warn'

cat >"$defaults" <<'DEFAULTS'
AGYE_MODEL=$(touch SENTINEL)
AGYE_EFFORT=`touch ALSO_SENTINEL`
DEFAULTS
new_run
run task
args_are task 45m plan '$(touch SENTINEL)' '`touch ALSO_SENTINEL`'
verify_run 0
test ! -e SENTINEL && test ! -e ALSO_SENTINEL || fail 'defaults file performed shell expansion'
new_run
(AGYE_MODEL= AGYE_EFFORT= run task)
args_are task 45m plan '' ''
verify_run 0
pass 'defaults retain literal shell syntax and empty environment model and effort mask file values'

root_run() {
    root=$1
    shift
    "$agye" "$@" task >"$stdout" 2>"$stderr"
    set -- "$root"/*
    test "$#" -eq 1 && test -d "$1" || fail "expected one run at $root"
    out=$1
    printf '%s\n' "${out##*/}" | grep -Eq '^[0-9]{8}-[0-9]{6}-[0-9]+$' || fail 'invalid autogenerated run directory name'
    verify_run 0
}
printf 'AGYE_OUT_ROOT=%s\n' "$HOME/file root" >"$defaults"
root_run "$HOME/file root"
(AGYE_OUT_ROOT="$HOME/env root" root_run "$HOME/env root")
unlink "$defaults"
root_run "$HOME/.cache/agye/runs"
pass 'default and configured output roots contain private timestamp-and-PID run directories'

/usr/bin/perl "$tests/plugin.pl" "$repo"
pass 'plugin metadata and shipped files satisfy metadata and privacy checks'

install_home=$HOME/install-home
mkdir "$install_home"
test_install() {
    HOME="$install_home" /bin/sh "$repo/install.sh" --dry-run >"$stdout" 2>"$stderr"
}
test_install
printf '%s -> %s\n' "$install_home/.local/bin/agye" "$agye" >"$expected"
cmp "$expected" "$stdout" && test -z "$(ls -A "$install_home")" || fail 'installer dry-run output is wrong or wrote files'
pass 'installer dry-run prints the symlink and leaves the temporary HOME empty'

mkdir -p "$install_home/.local/bin"
installed=$install_home/.local/bin/agye
printf 'foreign file\n' >"$installed"
status_is 73 test_install
test "$(cat "$installed")" = 'foreign file' || fail 'installer changed the existing file'
unlink "$installed"
for target in "$agye" "$install_home/missing"; do
    ln -s "$target" "$installed"
    status_is 73 test_install
    test "$(readlink "$installed")" = "$target" || fail 'installer changed the existing symlink'
    unlink "$installed"
done
pass 'installer dry-run refuses any existing destination with exit 73 and preserves it'
