#!/usr/bin/perl
# Portions derived from cxe. Copyright (c) 2026 Toolsify. MIT license.
use strict;
use warnings;
use File::Path qw(make_path);
use FindBin qw($Bin);
use JSON::PP qw(decode_json);
use POSIX qw(SIGKILL WNOHANG WIFSIGNALED WTERMSIG setpgid _exit);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC usleep);
use lib $Bin;
use AgyeTest qw(read_bytes write_bytes verify_run);

my ($agye) = @ARGV;
my $test_home = $ENV{HOME};
die "must run under the isolated temporary HOME and PATH from tests/run.sh\n"
    unless $test_home =~ m{\A/(?:private/)?tmp/agye-tests-[^/]+\z}
        && $ENV{PATH} eq "$test_home/bin:/usr/bin:/bin"
        && read_bytes("$test_home/bin/agy") eq read_bytes("$Bin/fake-agy");
my $run;
my %code = (HUP => 129, INT => 130, QUIT => 131, TERM => 143);

sub now { clock_gettime(CLOCK_MONOTONIC) }

sub await {
    my ($deadline, $done, $message, $interval) = @_;
    do {
        return if $done->();
        usleep($interval // 5_000);
    } while now() < $deadline;
    die "$message\n";
}

sub running {
    my ($pid) = @_;
    return 0 unless defined $pid && kill(0, $pid);
    # Container PID 1 on Linux may leave dead, adopted children as zombies.
    # A macOS runner may forbid ps, so use only the exact PID probes there.
    return 1 unless $^O eq 'linux';
    open my $stat, '<', "/proc/$pid/stat" or return !$!{ENOENT};
    my $line = <$stat> // '';
    return $line !~ /\) Z /;
}

sub live_pids { grep { running($_) } @_ }

sub read_id {
    my ($filename) = @_;
    return unless -s $filename;
    my $id = read_bytes($filename);
    return $id if $id =~ /\A[0-9]+\z/ && $id > 1;
    return;
}

sub remember_family {
    my ($phase) = @_;
    my $base = "$run->{log}/$phase";
    my $child = read_id("$base.pid");
    my $gc = read_id("$base.gc.pid");
    my $group = read_id("$base.pgid");
    return unless $child && $group;
    $run->{families}{$phase} = { child => $child, gc => $gc, group => $group };
    return $run->{families}{$phase};
}

sub reap_wrapper {
    return 1 if defined $run->{wait_status};
    return 0 unless waitpid($run->{pid}, WNOHANG) == $run->{pid};
    $run->{wait_status} = $?;
    return 1;
}

END {
    local $?;
    if ($run && ($run->{pid} // 0) > 1) {
        my $errfile = "$run->{home}/wrapper.err";
        print STDERR "$run->{name} wrapper stderr:\n", read_bytes($errfile) if -f $errfile;
        unless (reap_wrapper()) {
            kill 'TERM', $run->{pid};
            eval { await(now() + 3, \&reap_wrapper, 'cleanup could not reap wrapper') };
            unless (reap_wrapper()) {
                kill 'KILL', $run->{pid};
                eval { await(now() + 1, \&reap_wrapper, 'cleanup could not reap wrapper') };
            }
        }
        for my $phase (qw(models print)) {
            my $family = remember_family($phase) or next;
            my @recorded = @{$family}{qw(child gc group)};
            for my $pid (live_pids(@recorded)) {
                # Verify the recorded group still owns this PID before signalling it.
                kill 'KILL', $pid if getpgrp($pid) == $family->{group};
            }
        }
    }
}

sub launch {
    my ($name, $stage, $ignore, %env) = @_;
    my $home = "$test_home/$name";
    $run = { name => $name, home => $home, out => "$home/out", log => "$home/fake" };
    make_path($run->{log});
    pipe my $reader, my $writer or die "stdin pipe: $!\n";
    $run->{pid} = fork() // die "fork wrapper: $!\n";
    if (!$run->{pid}) {
        # A shell background job can inherit ignored INT or QUIT. Set the
        # dispositions here so each signal test controls what agye inherits.
        $SIG{$_} = 'DEFAULT' for keys %code;
        $SIG{$_} = 'IGNORE' for @$ignore;
        $ENV{HOME} = $home;
        @ENV{keys %env} = values %env;
        setpgid(0, 0) or _exit(97);
        close $writer;
        open STDIN, '<&', $reader or _exit(97);
        close $reader;
        open STDOUT, '>', "$home/wrapper.out" or _exit(97);
        open STDERR, '>', "$home/wrapper.err" or _exit(97);
        my @task = $stage eq 'stdin' ? () : ('signal test');
        exec $agye, '--out-dir', $run->{out}, @task or _exit(98);
    }
    close $reader;
    # Hold stdin open. A phase that inherits this pipe instead of /dev/null
    # cannot get past the fake's read and announce readiness.
    $run->{input} = $writer;
    if ($stage eq 'stdin') {
        my $partial = 'incomplete task';
        my $length = syswrite $writer, $partial;
        die "write partial stdin: $!\n" unless defined($length) && $length == length($partial);
        await(now() + 5, sub { -s "$run->{out}/task.md" }, 'wrapper did not capture partial stdin');
    }
}

sub await_family {
    my ($phase, $grandchild, $inspect) = @_;
    my $log = $run->{log};
    my $family;
    await(now() + 5, sub { -s "$log/$phase.ready" && ($family = remember_family($phase)) },
        "fake agy $phase did not become ready");
    die "fake $phase does not have a private process group\n" if $family->{group} == getpgrp($run->{pid});
    die "missing fake $phase grandchild PID\n" if $grandchild && !$family->{gc};
    if ($inspect) {
        my ($child, $gc, $group) = @{$family}{qw(child gc group)};
        die "fake $phase did not enter its recorded process group\n"
            unless running($child) && getpgrp($child) == $group;
        die "fake $phase grandchild did not inherit the group\n"
            if $grandchild && (!running($gc) || getpgrp($gc) != $group);
        die "main agy must join a separate guardian led group\n"
            if $phase eq 'print' && ($group == $child || !running($group) || getpgrp($group) != $group
                || (read_id("$log/$phase.ppid") // 0) != $run->{pid});
    }
    return $family;
}

sub assert_no_main {
    my ($expected_calls) = @_;
    my $calls = "$run->{log}/calls";
    my $actual = -e $calls ? read_bytes($calls) : '';
    die "unexpected agy calls in $run->{name}: $actual\n" unless $actual eq $expected_calls;
    die "main agy recorded argv in $run->{name}\n" if -e "$run->{log}/argv";
    die "main agy created a result in $run->{name}\n" if -s "$run->{out}/result.json";
}

sub assert_finished {
    my ($deadline, $code, $reason, $during_wait) = @_;
    await($deadline, sub {
        return 1 if reap_wrapper();
        $during_wait->() if $during_wait;
        return 0;
    }, "$run->{name} wrapper did not exit", $during_wait ? 500 : undef);
    die "$run->{name}: wrapper status $run->{wait_status}, expected exit $code\n"
        unless $run->{wait_status} == ($code << 8);
    verify_run($run->{out}, $code, $reason);
}

sub assert_reaped {
    my ($phase) = @_;
    my $family = $run->{families}{$phase} // die "no recorded $phase family\n";
    my @pids = @{$family}{qw(child gc group)};
    return unless grep { defined($_) && kill(0, $_) } @pids;
    await(now() + 1, sub { !live_pids(@pids) }, "$run->{name}: a recorded $phase process survived");
}

sub send_to_wrapper {
    my ($signal) = @_;
    kill $signal, $run->{pid} or die "send $signal to $run->{name} wrapper: $!\n";
}

sub assert_forwarded {
    my ($phase, $signal) = @_;
    die "$run->{name}: fake agy $phase did not receive $signal\n"
        unless read_bytes("$run->{log}/$phase.signal") eq $signal;
}

for my $signal (qw(HUP INT QUIT TERM)) {
    my $expected = $code{$signal};
    my $grandchild = $signal eq 'HUP';
    launch("main-$signal", 'print', [], FAKE_WAIT => $grandchild ? 'grandchild' : 'child');
    await_family('print', $grandchild, 1);
    send_to_wrapper($signal);
    assert_finished(now() + 6, $expected, 'signal');
    assert_forwarded('print', $signal);
    assert_reaped('print');
    $run = undef;
    print "ok - SIG$signal reaches main agy, exits $expected, and writes one signal event\n";

    launch("stdin-$signal", 'stdin', []);
    send_to_wrapper($signal);
    assert_finished(now() + 6, $expected, 'signal');
    assert_no_main('');
    die "partial task.md changed after cancellation\n" unless read_bytes("$run->{out}/task.md") eq 'incomplete task';
    $run = undef;
    print "ok - SIG$signal during stdin capture exits $expected and does not start login precheck\n";
}

launch('precheck-cancel', 'models', [], FAKE_MODELS => 'hang');
await_family('models', 1, 1);
send_to_wrapper('TERM');
assert_finished(now() + 6, 143, 'signal');
assert_forwarded('models', 'TERM');
assert_reaped('models');
assert_no_main("models\n");
die "precheck did not use /dev/null for stdin\n" if -s "$run->{log}/models.stdin";
$run = undef;
print "ok - cancellation during precheck exits 143, shuts down its process group, and never starts main agy\n";

launch('precheck-cancel-stubborn', 'models', [], FAKE_MODELS => 'hang', FAKE_MODELS_WAIT => 'stubborn');
await_family('models', 1, 1);
my $precheck_cancelled_at = now();
send_to_wrapper('QUIT');
assert_finished($precheck_cancelled_at + 6, 131, 'signal');
die "stubborn precheck bypassed the two-second grace period\n" if now() - $precheck_cancelled_at < 1.8;
assert_reaped('models');
assert_no_main("models\n");
$run = undef;
print "ok - precheck escalation keeps the original QUIT cancellation code 131 after killing both processes\n";

launch('precheck-timeout', 'models', [], FAKE_MODELS => 'hang', FAKE_MODELS_WAIT => 'stubborn',
    AGYE_TEST_PRECHECK_TIMEOUT => 0.75);
await_family('models', 1, 1);
assert_finished(now() + 6, 69, 'precheck');
assert_reaped('models');
assert_no_main("models\n");
die "precheck timeout did not show sign-in instruction\n"
    unless read_bytes("$run->{home}/wrapper.err") =~ /not signed in to agy/;
die "precheck timeout lost captured output\n" unless read_bytes("$run->{out}/stderr.log") eq "fake model list\n";
$run = undef;
print "ok - hung precheck kills the stubborn group, exits 69, and never starts main agy\n";

launch('watchdog', 'print', [], FAKE_WAIT => 'grandchild', AGYE_TIMEOUT => '500ms', AGYE_TEST_WATCHDOG_GRACE => '0.4');
await_family('print', 1, 1);
assert_finished(now() + 5, 124, 'timeout');
assert_forwarded('print', 'TERM');
assert_reaped('print');
my $waited = read_bytes("$run->{log}/print.signal-at") - read_bytes("$run->{log}/print.ready");
die "watchdog ignored the 500ms duration or its grace (waited $waited seconds after readiness)\n"
    if $waited < 0.7 || $waited > 2;
$run = undef;
print "ok - main watchdog applies the parsed duration and grace, forwards TERM, and records 124 even with a success envelope\n";

launch('stubborn', 'print', [], FAKE_WAIT => 'stubborn');
my $stubborn = await_family('print', 1, 1);
my $start = now();
send_to_wrapper('TERM');
usleep(100_000);
die "guardian exited prematurely during grace period\n" unless live_pids($stubborn->{group});
assert_finished($start + 6, 137, 'signal');
die "wrapper bypassed the two-second grace period\n" if now() - $start < 1.8;
assert_reaped('print');
$run = undef;
print "ok - stubborn agy and its stubborn grandchild are killed after grace, with exit 137 and one signal event\n";

launch('exit-cleanly', 'print', [], FAKE_WAIT => 'exit-cleanly');
await_family('print', 1, 1);
send_to_wrapper('TERM');
assert_finished(now() + 6, 143, 'signal');
assert_forwarded('print', 'TERM');
assert_reaped('print');
$run = undef;
print "ok - a clean agy exit on TERM still exits 143 and cleans up its stubborn grandchild\n";

launch('repeat', 'print', [], FAKE_WAIT => 'count-term');
await_family('print', 0, 1);
$start = now();
send_to_wrapper('TERM');
for (1 .. 2) {
    usleep(150_000);
    send_to_wrapper('TERM');
}
assert_finished($start + 6, 137, 'signal');
die "fake agy did not receive exactly one TERM\n" unless read_bytes("$run->{log}/print.terms") eq "TERM\n";
die "repeated TERM bypassed the two-second grace period\n" if now() - $start < 1.8;
assert_reaped('print');
$run = undef;
print "ok - three spaced TERMs are forwarded once and escalation records exit 137\n";

for my $round (1 .. 100) {
    launch("burst-$round", 'print', [], FAKE_WAIT => 'child');
    await_family('print', 0, 0);
    send_to_wrapper('TERM');
    assert_finished(now() + 6, 143, 'signal', sub { kill 'TERM', $run->{pid} });
    assert_forwarded('print', 'TERM');
    assert_reaped('print');
    $run = undef;
}
print "ok - 100 runs under repeated TERM each exit 143 with a complete exit.code and exactly one signal event\n";

for my $signal (qw(HUP INT QUIT)) {
    launch("ignore-$signal", 'print', [$signal], FAKE_WAIT => 'release');
    my $child = await_family('print', 0, 1)->{child};
    send_to_wrapper($signal);
    kill $signal, $child or die "send inherited $signal directly to fake agy: $!\n";
    usleep(100_000);
    die "wrapper handled inherited ignored $signal\n" if reap_wrapper();
    die "agy handled inherited ignored $signal\n" if -e "$run->{log}/print.signal" || !kill(0, $child);
    write_bytes("$run->{log}/print.release", 'released');
    assert_finished(now() + 5, 0, undef);
    assert_reaped('print');
    $run = undef;
    print "ok - inherited SIG$signal ignore survives through wrapper and main agy\n";
}

launch('ignore-term', 'print', ['HUP', 'TERM'], FAKE_WAIT => 'grandchild');
await_family('print', 1, 1);
send_to_wrapper('TERM');
assert_finished(now() + 6, 143, 'signal');
assert_forwarded('print', 'TERM');
assert_reaped('print');
$run = undef;
print "ok - the wrapper takes over inherited TERM ignore and cancels the group with exit 143\n";

launch('normal-group-cleanup', 'print', [], FAKE_WAIT => 'release-grandchild');
await_family('print', 1, 1);
write_bytes("$run->{log}/print.release", 'released');
assert_finished(now() + 5, 0, undef);
assert_reaped('print');
$run = undef;
print "ok - normal completion reaps the guardian and cleans up the remaining agy process group\n";

write_bytes("$test_home/AgyeLateSignal.pm", <<'MODULE');
package AgyeLateSignal;
END {
    if ($0 eq $ENV{AGYE_TEST_WRAPPER}) {
        open my $marker, '>', "$ENV{HOME}/late-signal" or die $!;
        print {$marker} "sent\n" or die $!;
        close $marker or die $!;
        kill 'TERM', $$ or die $!;
    }
}
1;
MODULE
launch('late-term', 'print', [], PERL5LIB => $test_home, PERL5OPT => '-MAgyeLateSignal', AGYE_TEST_WRAPPER => $agye);
assert_finished(now() + 6, 0, undef);
die "late signal injector did not reach wrapper finalization\n" unless read_bytes("$run->{home}/late-signal") eq "sent\n";
$run = undef;
print "ok - TERM sent after finalization preserves the successful process status, event, and exit.code\n";

for my $stage (qw(print models)) {
    my %env = $stage eq 'print' ? (FAKE_WAIT => 'grandchild') : (FAKE_MODELS => 'hang');
    launch("kill9-$stage", $stage, [], %env);
    await_family($stage, 1, 1);
    send_to_wrapper('KILL');
    await(now() + 2, \&reap_wrapper, 'SIGKILL did not stop wrapper');
    die "wrapper was not killed by SIGKILL\n"
        unless WIFSIGNALED($run->{wait_status}) && WTERMSIG($run->{wait_status}) == SIGKILL;
    die "SIGKILL unexpectedly left a record in exit.code\n" if length read_bytes("$run->{out}/exit.code");
    my $lines = read_bytes("$run->{out}/events.jsonl");
    die "SIGKILL unexpectedly wrote a terminal event\n" unless $lines =~ /\A([^\n]+)\n\z/;
    my $event = decode_json($1);
    die "SIGKILL left the wrong start event\n"
        unless $event->{type} eq 'run.started' && $event->{engine} eq 'agy' && $event->{run} eq 'out';
    my @pids = @{$run->{families}{$stage}}{qw(child gc group)};
    await(now() + 5, sub { !live_pids(@pids) }, "guardian left a live $stage process after wrapper SIGKILL");
    assert_forwarded($stage, 'TERM');
    assert_no_main("models\n") if $stage eq 'models';
    $run = undef;
    print "ok - wrapper SIGKILL during $stage leaves no terminal event and its guardian cleans up the group\n";
}
