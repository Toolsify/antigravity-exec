#!/usr/bin/perl
# Copyright (c) 2026 Toolsify
# Licensed under the MIT License. See LICENSE.
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Find qw(find);
use FindBin qw($Bin);
use JSON::PP qw(decode_json);

my $repo = abs_path(shift // "$Bin/..") // die "cannot resolve repository directory\n";
my $metadata_dir = "$repo/.claude-plugin";
opendir my $dir, $metadata_dir or die "open .claude-plugin: $!\n";
my @files = sort grep { $_ ne '.' && $_ ne '..' } readdir $dir;
closedir $dir or die "close .claude-plugin: $!\n";
die "expected only marketplace.json and plugin.json in .claude-plugin\n"
    unless "@files" eq 'marketplace.json plugin.json';

sub read_file {
    my ($path) = @_;
    die "expected a regular file at $path\n" unless -f "$repo/$path" && !-l "$repo/$path";
    open my $file, '<:raw', "$repo/$path" or die "open $path: $!\n";
    my $text = do { local $/; <$file> } // '';
    close $file or die "close $path: $!\n";
    return $text;
}

sub check_version {
    my ($value, $path) = @_;
    if (ref($value) eq 'HASH') {
        die "$path must omit version\n" if exists $value->{version};
        check_version($_, $path) for values %$value;
    } elsif (ref($value) eq 'ARRAY') {
        check_version($_, $path) for @$value;
    }
}

sub read_json {
    my ($name) = @_;
    my $path = ".claude-plugin/$name";
    my $text = read_file($path);
    my $object = eval { decode_json($text) };
    die "$path must contain a JSON object\n" unless ref($object) eq 'HASH';
    check_version($object, $path);
    return $object;
}

sub check_name {
    my ($name, $expected) = @_;
    die "expected name $expected in plugin metadata\n"
        unless defined($name) && !ref($name) && $name eq $expected
        && $name =~ /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/;
}

sub check_identity {
    my ($value, $label) = @_;
    die "$label must contain only the name local\n"
        unless ref($value) eq 'HASH' && keys(%$value) == 1 && ($value->{name} // '') eq 'local';
}

my $plugin = read_json('plugin.json');
check_name($plugin->{name}, 'agye');
check_identity($plugin->{author}, 'plugin author');
die "plugin.json must declare the MIT license\n" unless ($plugin->{license} // '') eq 'MIT';
my $keywords = $plugin->{keywords};
die "plugin.json must declare the expected keywords\n"
    unless ref($keywords) eq 'ARRAY' && @$keywords == 4 && "@$keywords" eq 'agy antigravity claude-code cli';

my $marketplace = read_json('marketplace.json');
check_name($marketplace->{name}, 'agye-local');
check_identity($marketplace->{owner}, 'marketplace owner');
my $entries = $marketplace->{plugins};
die "marketplace.json must contain one plugin entry\n"
    unless ref($entries) eq 'ARRAY' && @$entries == 1 && ref($entries->[0]) eq 'HASH';
my $entry = $entries->[0];
check_name($entry->{name}, $plugin->{name});
die "marketplace plugin must contain the name and ./ source\n"
    unless keys(%$entry) == 2 && ($entry->{source} // '') eq './';

sub check_private_text {
    my ($path) = @_;
    my $text = read_file($path);
    die "$path contains an email address or a local home path\n"
        if $text =~ m{/(?:Users|home)/|[\w.+-]+\@[\w.-]+\.[a-z]{2,}}i;

    for my $line (split /\n/, $text) {
        next if $line =~ /\A(?:# )?Copyright \(c\) 2026 (?:Toolsify|agye contributors)\z/;
        die "$path contains an unexpected attribution\n"
            if $line =~ m{
                \A\s*(?:\#|//|<!--)?\s*
                (?:copyright\b|(?:author|maintainer|owner|contributors?)\s*:|(?:written|created)\s+by\b)
            }ix;
    }
}

for my $path (qw(install.sh defaults.env.example LICENSE README.md)) {
    check_private_text($path);
}
for my $path (qw(bin/agye install.sh)) {
    die "$path must be executable\n" unless -f "$repo/$path" && -x _;
}
find({ no_chdir => 1, wanted => sub {
    my $path = substr($File::Find::name, length($repo) + 1);
    die "$path must not be a symlink\n" if -l $File::Find::name;
    check_private_text($path) unless -d _;
} }, "$repo/bin", $metadata_dir);
