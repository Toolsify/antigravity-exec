package AgyeTest;
use strict;
use warnings;
use Exporter qw(import);
use File::Basename qw(basename);
use JSON::PP qw(decode_json);

our @EXPORT_OK = qw(read_bytes write_bytes verify_run);

sub read_bytes {
    my ($path) = @_;
    open my $file, '<:raw', $path or die "open $path: $!\n";
    return do { local $/; <$file> } // '';
}

sub write_bytes {
    my ($path, $content) = @_;
    open my $file, '>:raw', $path or die "open $path: $!\n";
    print {$file} $content or die "write $path: $!\n";
    close $file or die "close $path: $!\n";
}

sub verify_run {
    my ($out, $code, $reason, $raw_exit) = @_;
    my $exit = read_bytes("$out/exit.code");
    die "$out: exit.code differs from the exact string for $code\n" unless $exit eq "$code\n";
    my $events = read_bytes("$out/events.jsonl");
    my @lines = split /\n/, $events, -1;
    die "$out: need exactly two events, each newline terminated\n" unless @lines == 3 && $lines[-1] eq '';
    my ($start, $end) = map { decode_json($_) } @lines[0, 1];
    my $run = basename($out);
    for my $event ($start, $end) {
        die "$out: event lacks the expected engine or run id\n"
            unless ref($event) eq 'HASH' && ($event->{engine} // '') eq 'agy' && ($event->{run} // '') eq $run;
    }
    die "$out: first event must be run.started\n" unless ($start->{type} // '') eq 'run.started';
    die "$out: run.started lacks run metadata\n"
        unless ($start->{cwd} // '') =~ m{\A/} && ($start->{sandbox} // '') =~ /\A(?:ro|ws)\z/ && exists $start->{model};
    if ($code == 0) {
        die "$out: last event must be turn.completed\n" unless ($end->{type} // '') eq 'turn.completed';
        die "$out: completed event did not preserve envelope metadata\n"
            unless ($end->{conversation_id} // '') eq 'fake-conversation' && ($end->{finished_reason} // '') eq 'stop'
            && ($end->{status} // '') ne '' && ($end->{duration_seconds} // -1) == 0.25 && ($end->{num_turns} // -1) == 2
            && ref($end->{usage}) eq 'HASH' && ($end->{usage}{input_tokens} // -1) == 4
            && ($end->{usage}{output_tokens} // -1) == 3;
        die "$out: last.txt did not preserve response bytes\n" unless read_bytes("$out/last.txt") eq "fake answer\n";
    } else {
        die "$out: last event must be turn.failed ($reason)\n"
            unless ($end->{type} // '') eq 'turn.failed' && ($end->{reason} // '') eq $reason;
        die "$out: failed event lacks status or error fields\n" unless exists $end->{status} && exists $end->{error};
        die "$out: failed event leaks the upstream error body\n" if index($events, 'fake envelope error') >= 0;
        die "$out: failed event lost the real agy exit ($raw_exit)\n"
            if defined $raw_exit && (!defined($end->{exit_code}) || $end->{exit_code} ne $raw_exit);
    }
    return ($start, $end);
}

1;
