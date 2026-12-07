#!/bin/sh
# Portions derived from cxe. Copyright (c) 2026 Toolsify. MIT license.
set -eu
umask 077
PATH=/usr/bin:/bin
export PATH
tests=$(CDPATH='' cd -P "$(dirname "$0")" && pwd -P)
repo=${tests%/*}
real_home=$HOME
require_guard=${AGYE_TEST_REQUIRE_GUARD:-0}
test_home=$(mktemp -d /tmp/agye-tests-XXXXXXXX)
trap 'find "$test_home" -delete' EXIT
trap 'exit 1' HUP INT QUIT TERM
test_home=$(CDPATH='' cd -P "$test_home" && pwd -P)
mkdir "$test_home/tmp" "$test_home/bin" "$test_home/work" "$test_home/fake"
cp "$tests/fake-agy" "$test_home/bin/agy"
chmod 0700 "$test_home/bin/agy"

if command -v agy >/dev/null 2>&1; then
    echo 'The system PATH contains agy and cannot isolate the missing-CLI test.' >&2
    exit 1
fi

# Inspect only the directory entries in real HOME, never the protected directories' contents.
snapshot() {
    /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/perl -MTime::HiRes -e '
        for my $entry (qw(.gemini .claude .config .codex .local .cache)) {
            my @stat = Time::HiRes::lstat("$ARGV[0]/$entry");
            if (!@stat) {
                die "lstat $entry: $!\n" unless $!{ENOENT};
                print "$entry missing\n";
                next;
            }
            # Exclude atime, which can change due to an unrelated reader.
            print join(" ", $entry, @stat[0..7,9,10]), "\n";
        }
    ' "$real_home"
}

isolated() {
    /usr/bin/env -i HOME="$test_home" TMPDIR="$test_home/tmp" \
        PATH="$test_home/bin:/usr/bin:/bin" LC_ALL=C "$@"
}

cd "$test_home/work"
snapshot >"$test_home/before"
guarded=no
set --
if test "$(uname -s)" = Darwin && test -x /usr/bin/sandbox-exec &&
    isolated /usr/bin/sandbox-exec -p '(version 1) (allow default)' /usr/bin/true \
        >"$test_home/guard-probe.log" 2>&1; then
    profile="$test_home/sandbox.sb"
    cat >"$profile" <<'PROFILE'
(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath (param "TEST_HOME")) (literal "/dev/null"))
(deny file-write* (subpath (param "CANARY")))
(deny network*)
PROFILE
    mkdir "$test_home/canary"
    set -- /usr/bin/sandbox-exec -D "TEST_HOME=$test_home" -D "CANARY=$test_home/canary" -f "$profile"
    guarded=yes
else
    echo 'NOTICE: running unguarded (sandbox-exec is unavailable or its profile cannot be applied)'
fi

result=0
report="$test_home/results"
: > "$report"
if test "$guarded" = yes; then
    # Keep even a failed canary inside this run's temporary directory.
    if isolated "$@" /usr/bin/touch "$test_home/canary/probe" 2>"$test_home/canary.err" ||
       test -e "$test_home/canary/probe" ||
       ! grep -Eq 'Operation not permitted|Permission denied' "$test_home/canary.err"; then
        cat "$test_home/canary.err" >&2
        echo 'Sandbox did not deny the canary write.' >&2
        result=1
    else
        echo 'ok - sandbox-exec denied a write to the canary directory' >>"$report"
    fi
elif test "$require_guard" = 1; then
    echo 'AGYE_TEST_REQUIRE_GUARD=1 requires a working macOS write guard.' >&2
    result=1
fi

if test "$result" -eq 0; then
    isolated "$@" /bin/sh "$tests/suite.sh" "$repo" </dev/null >>"$report" || result=$?
fi
if test "$result" -eq 0; then
    isolated "$@" /usr/bin/perl "$tests/signal.pl" "$repo/bin/agye" </dev/null >>"$report" || result=$?
fi

if test "$result" -eq 0 && test -x /usr/bin/script; then
    tty_out=$test_home/tty-run
    tty_log=$test_home/tty.log
    if test "$(uname -s)" = Darwin; then
        # Allocate the pseudo-terminal before applying the optional write guard.
        isolated /usr/bin/script -q /dev/null "$@" "$repo/bin/agye" --out-dir "$tty_out" task \
            </dev/null >"$tty_log" 2>&1 || result=$?
    else
        isolated env AGYE_BIN="$repo/bin/agye" AGYE_TTY_OUT="$tty_out" \
            /usr/bin/script -q -e -c 'exec "$AGYE_BIN" --out-dir "$AGYE_TTY_OUT" task' /dev/null \
            </dev/null >"$tty_log" 2>&1 || result=$?
    fi
    if test "$result" -eq 0 && grep -Fq 'fake answer' "$tty_log" &&
        isolated "$@" /usr/bin/perl -I "$tests" -MAgyeTest=verify_run -e 'verify_run($ARGV[0], 0)' "$tty_out"; then
        echo 'ok - TTY stdout displays the saved response' >>"$report"
    else
        cat "$tty_log" >&2
        echo 'TTY stdout did not display the response of a successful run.' >&2
        result=1
    fi
fi

snapshot >"$test_home/after"
if cmp -s "$test_home/before" "$test_home/after"; then
    echo 'ok - real HOME lstat snapshots match' >>"$report"
else
    echo 'Real HOME lstat snapshots differ.' >&2
    diff -u "$test_home/before" "$test_home/after" >&2 || :
    result=1
fi
awk '/^ok - / { printf "ok %d - %s\n", ++n, substr($0, 6); next } { print }' "$report"
exit "$result"
