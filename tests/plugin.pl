#!/usr/bin/perl
# Copyright (c) 2026 Toolsify
# Licensed under the MIT License. See LICENSE.
use strict;
use warnings;
use Cwd qw(abs_path);
use Encode qw(decode FB_CROAK);
use Fcntl qw(S_ISDIR S_ISLNK S_ISREG);
use File::Find qw(find);
use File::Temp qw(tempdir);
use FindBin qw($Bin);
use JSON::PP qw(decode_json);

my $repo = abs_path(shift // "$Bin/..") // die "cannot resolve repository directory\n";
my $metadata_dir = "$repo/.claude-plugin";
opendir my $dir, $metadata_dir or die "open .claude-plugin: $!\n";
my @files = sort grep { $_ ne '.' && $_ ne '..' } readdir $dir;
closedir $dir or die "close .claude-plugin: $!\n";
die "expected only marketplace.json and plugin.json in .claude-plugin\n"
    unless "@files" eq 'marketplace.json plugin.json';

sub read_bytes {
    my ($path) = @_;
    die "expected a regular file at $path\n" unless -f $path && !-l $path;
    open my $file, '<:raw', $path or die "open $path: $!\n";
    my $text = do { local $/; <$file> } // '';
    close $file or die "close $path: $!\n";
    return $text;
}

sub read_file {
    my ($path) = @_;
    return read_bytes("$repo/$path");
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

sub check_no_han {
    my ($path, $text) = @_;
    die "$path contains unexpected Han characters\n"
        if decode('UTF-8', $text, FB_CROAK) =~ /\p{Han}/;
}

sub read_json {
    my ($name) = @_;
    my $path = ".claude-plugin/$name";
    my $text = read_file($path);
    my $object = eval { decode_json($text) };
    die "$path must contain a JSON object\n" unless ref($object) eq 'HASH';
    check_version($object, $path);
    check_no_han($path, $text);
    check_no_han($path, JSON::PP->new->utf8->encode($object));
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
    die "$label must contain only the name Toolsify\n"
        unless ref($value) eq 'HASH' && keys(%$value) == 1 && ($value->{name} // '') eq 'Toolsify';
}

my $english_description = qr/\A(?=.*[A-Za-z]+ [A-Za-z]+)[\x20-\x7e]+\z/;
my $plugin = read_json('plugin.json');
check_name($plugin->{name}, 'agye');
check_identity($plugin->{author}, 'plugin author');
die "plugin.json must declare the public repository URL\n"
    unless ($plugin->{repository} // '') eq 'https://github.com/Toolsify/antigravity-exec';
my $description = $plugin->{description};
die "plugin.json must have a one-line English description\n"
    unless defined($description) && !ref($description) && $description =~ $english_description;
die "plugin.json must declare the MIT license\n" unless ($plugin->{license} // '') eq 'MIT';
my $keywords = $plugin->{keywords};
die "plugin.json must declare the expected keywords\n"
    unless ref($keywords) eq 'ARRAY' && @$keywords == 4 && "@$keywords" eq 'agy antigravity claude-code cli';

my $marketplace = read_json('marketplace.json');
check_name($marketplace->{name}, 'antigravity-exec');
check_identity($marketplace->{owner}, 'marketplace owner');
my $metadata = $marketplace->{metadata};
die "marketplace.json must describe the public marketplace\n"
    unless ref($metadata) eq 'HASH'
    && ($metadata->{description} // '') eq 'Antigravity CLI headless execution for Claude Code.';
my $entries = $marketplace->{plugins};
die "marketplace.json must contain one plugin entry\n"
    unless ref($entries) eq 'ARRAY' && @$entries == 1 && ref($entries->[0]) eq 'HASH';
my $entry = $entries->[0];
check_name($entry->{name}, $plugin->{name});
die "marketplace plugin must contain the name, ./ source and matching description\n"
    unless keys(%$entry) == 3 && ($entry->{source} // '') eq './'
    && ($entry->{description} // '') eq $description;
print "ok - plugin and marketplace declare public release metadata\n";

sub check_private_text {
    my ($path, $plugin_text) = @_;
    my $text = read_file($path);
    die "$path contains an email address or a local home path\n"
        if $text =~ m{[\\/](?:Users|home)[\\/]|[\w.+-]+\@[\w.-]+\.[a-z]{2,}}i;

    if ($plugin_text) {
        die "$path contains a machine-specific path\n"
            if $text =~ m{/(?:Volumes|(?:private/)?var/folders|opt/homebrew|usr/local|mnt|media|srv)/}i;
        die "$path contains a cxe checkout path\n"
            if $text =~ m{\b(?:cx|cxe)[\\/]|[\\/](?:cx|cxe)\b(?=[\s`"')]|\z)}i;
        die "$path contains a disallowed model name\n"
            if $text =~ /\b(?:opus|sonnet|fable|haiku)\b/i;
    }

    for my $line (split /\n/, $text) {
        next if !$plugin_text && $line =~ /\A(?:# )?Copyright \(c\) 2026 (?:Toolsify|agye contributors)\z/;
        die "$path contains an unexpected attribution\n"
            if $line =~ m{
                \A\s*(?:\#+|//|<!--|[-*+>])?\s*\**
                (?:copyright\b|(?:author|maintainer|owner|contributors?)\s*:|(?:written|created)\s+by\b)
            }ix;
    }
}

my $readme = 'README.md';
my $readme_zh_cn = 'README.zh-CN.md';
my $spec = 'docs/spec.md';
my $spec_zh_cn = 'docs/spec.zh-CN.md';
for my $path (qw(install.sh defaults.env.example LICENSE), $readme, $readme_zh_cn, $spec, $spec_zh_cn) {
    check_private_text($path);
}
check_no_han('defaults.env.example', read_file('defaults.env.example'));
for my $path (qw(bin/agye install.sh)) {
    die "$path must be executable\n" unless -f "$repo/$path" && -x _;
}
find({ no_chdir => 1, wanted => sub {
    my $path = substr($File::Find::name, length($repo) + 1);
    die "$path must not be a symlink\n" if -l $File::Find::name;
    check_private_text($path) unless -d _;
} }, "$repo/bin", $metadata_dir);

my $skill = 'skills/task-run/SKILL.md';
my $command = 'commands/agye.md';
my %expected_entries = (
    skills => 'directory', 'skills/task-run' => 'directory',
    commands => 'directory', $skill => 'file', $command => 'file',
);
my @plugin_roots = map { "$repo/$_" } qw(skills commands);
for my $root (@plugin_roots) {
    die "expected a real plugin directory at $root\n" unless -d $root && !-l $root;
}
find({ no_chdir => 1, wanted => sub {
    my $path = substr($File::Find::name, length($repo) + 1);
    my @stat = lstat $File::Find::name;
    die "lstat $path: $!\n" unless @stat;
    my $mode = $stat[2];
    die "$path must not be a symlink\n" if S_ISLNK($mode);
    my $expected = delete $expected_entries{$path} // die "unexpected plugin entry $path\n";
    if ($expected eq 'directory') {
        die "$path must be a directory\n" unless S_ISDIR($mode);
    } else {
        die "$path must be a regular file\n" unless S_ISREG($mode);
        die "$path must not have executable bits\n" if $mode & 0111;
    }
} }, @plugin_roots);
die "missing plugin entries: " . join(', ', sort keys %expected_entries) . "\n" if %expected_entries;
print "ok - plugin ships exactly the expected skill and command as regular, non-executable files\n";

sub frontmatter {
    my ($path, $text) = @_;
    my ($header) = $text =~ /\A---\n(.*?)\n---\n/s;
    die "$path must begin with frontmatter\n" unless defined $header;
    my %fields;
    for my $line (split /\n/, $header) {
        my ($key, $value) = $line =~ /\A([a-z][a-z-]*): +(\S.*)\z/;
        die "$path must have single-line frontmatter fields\n" unless defined $key;
        die "$path contains a duplicate $key field\n" if exists $fields{$key};
        $fields{$key} = $value;
    }
    return %fields;
}

my $skill_text = read_file($skill);
my %skill_fields = frontmatter($skill, $skill_text);
die "$skill has unexpected frontmatter\n"
    unless keys(%skill_fields) == 3 && ($skill_fields{name} // '') eq 'task-run'
    && ($skill_fields{'allowed-tools'} // '') eq 'Bash, Read, Glob, Grep';
die "$skill must have a one-line English description\n"
    unless ($skill_fields{description} // '') =~ $english_description;
print "ok - task-run skill declares its name, English description and allowed tools\n";

my $command_text = read_file($command);
my %command_fields = frontmatter($command, $command_text);
die "$command has unexpected frontmatter\n"
    unless keys(%command_fields) == 4 && ($command_fields{description} // '') =~ /[A-Za-z]/
    && ($command_fields{'argument-hint'} // '') =~ /[A-Za-z]/
    && ($command_fields{'allowed-tools'} // '') eq 'Bash'
    && ($command_fields{'disable-model-invocation'} // '') eq 'true';
print "ok - agye command declares its description, argument hint and Bash-only manual invocation\n";

sub check_phrases {
    my ($path, $text, @phrases) = @_;
    for my $phrase (@phrases) {
        die "$path is missing required text: $phrase\n" if index($text, $phrase) < 0;
    }
}

check_phrases($skill, $skill_text, 'agye --task-file', 'agye: out-dir: ', 'cxe:task-accept',
    qw(engine GEMINI.md AGENTS.md CLAUDE.md), '--sandbox ws', '--sandbox ro');
die "$skill must describe exit 69\n" unless $skill_text =~ /\b69\b/;
my ($options) = $skill_text =~ /^3\. \*\*Choose options\.\*\*(.*?)^4\. /ms;
die "$skill must describe option selection\n" unless defined $options;
check_phrases($skill, $options, '`--allow-cmd` requires `--sandbox ws`', 'For `ws`, pass one `--allow-cmd PREFIX`',
    "the brief's acceptance checks",
    qw(`python3` `npm` `cargo`), 'Pass only the prefixes those checks require',
    'Do not pass shells', 'first word agye rejects');
my ($completion) = $skill_text =~ /^5\. \*\*Wait for completion\.\*\*(.*?)^6\. /ms;
die "$skill must describe completion checks\n" unless defined $completion;
check_phrases($skill, $completion, 'Even on exit `0` with a valid `turn.completed`, read `stderr.log`',
    'If it contains `auto-denied`', 'report the denied tool or command', 'part of the work may not have run',
    'Let the user decide whether to rerun with an additional `--allow-cmd` using `--sandbox ws`');
for my $rule (
    ['`3`', '--print-timeout', 'incomplete', 'Report the timeout and stop without retrying automatically'],
    ['`1`–`63` (other)', 'agy returned its own error code', 'stderr.log', 'result.json'],
    ['`70`', 'auto-denied', 'tool or command missing an allow rule', 'let the user decide',
        '--allow-cmd', 'Never use `--dangerously-skip-permissions` or switch to Codex'],
) {
    my ($code, @phrases) = @$rule;
    my ($meaning) = $skill_text =~ /^\s*\| \Q$code\E \| ([^\n]+) \|$/m;
    die "$skill must have an exit $code table row\n" unless defined $meaning;
    check_phrases($skill, $meaning, @phrases);
}
my ($template) = $skill_text =~ /^```markdown\n(.*?)^```$/ms;
die "$skill must include the brief template\n" unless defined $template;
die "$skill brief template must not use nice -n\n" if $template =~ /\bnice\s+-n/;
my ($boundaries) = $template =~ /^## Execution boundaries\n(.*?)^## Handoff\n/ms;
die "$skill must include execution boundaries in the brief template\n" unless defined $boundaries;
check_phrases($skill, $boundaries, 'Antigravity must not run `git add`, `git commit`, or `git push`',
    'even if global instructions require committing', 'working tree for Claude to review and accept');
check_phrases($skill, $boundaries,
    '- For CPU-heavy work such as fuzzing, stress, benchmark, or mutation loops, run at most two concurrent processes, '
    . 'start each with a bounded `timeout` (no longer than 120 seconds per run), never leave an unbounded loop or an '
    . 'unsupervised background job, write outputs to a task-specific temporary directory, and when finished, '
    . 'check for and clean up only the processes this run started, identified by recorded PID or PGID.');
check_phrases($command, $command_text, 'agye --task-file "$task"', '--sandbox ro', '--allow-cmd PREFIX');
print "ok - skill and command document their required launch, sandbox and handoff details\n";

check_phrases($skill, $completion, 'compare `git status --short`', 'file inventory for non-Git workspaces',
    'baseline recorded before launch', 'possible `ro` violation', 'do not auto-revert');
my $readme_text = read_file($readme);
my $readme_zh_cn_text = read_file($readme_zh_cn);
my @ro_phrases = ('read-only by policy plus detection', 'prefix allow rules check only the command prefix',
    '`--output` can write inside the workspace');
check_phrases($command, $command_text, @ro_phrases);
my @readme_ro_phrases = ('前缀 allow 规则只匹配命令前缀', 'Git 的 `--output` 仍可写入工作区',
    '`ro` 采用只读策略', '运行后与基线比较以检测工作区变化');
check_phrases($readme, $readme_text, @ro_phrases);
check_phrases($readme_zh_cn, $readme_zh_cn_text, @readme_ro_phrases);
my @allow_cmd_phrases = ('first-word blocklist is partial', 'arbitrary execution inside the OS sandbox',
    'prefixes the user deliberately authorizes');
check_phrases($skill, $options, @allow_cmd_phrases);
my @readme_allow_cmd_phrases = ('首词阻止列表只覆盖部分命令', '在 `ws` 下，每项 `--allow-cmd` 都应视为允许',
    '在 OS 沙箱内任意执行命令', '仅使用用户审慎选择并明确授权的前缀');
check_phrases($readme, $readme_text, @allow_cmd_phrases);
check_phrases($readme_zh_cn, $readme_zh_cn_text, @readme_allow_cmd_phrases);
print "ok - skill, command and both READMEs document ro detection and command prefix risks\n";

for my $variant (
    [$readme, $readme_text, '[简体中文](README.zh-CN.md)'],
    [$readme_zh_cn, $readme_zh_cn_text, '[English](README.md)'],
) {
    my ($path, $text, $switch) = @$variant;
    die "$path must place $switch on the first nonblank line after its title\n"
        unless $text =~ /\A# [^\r\n]+\r?\n(?:[ \t]*\r?\n)*\Q$switch\E\r?$/m;
    die "$path contains forbidden attribution or a hardcoded branch name\n"
        if $text =~ /Co-Authored-By|Generated\s+with|\b(?:main|master)\s+branch\b/i;
    if ($path eq $readme) {
        $text =~ s/^\Q$switch\E\r?$//m;
        check_no_han($path, $text);
    }
}
print "ok - both READMEs link to each other directly below their titles\n";
print "ok - both READMEs pass privacy, attribution and branch name checks\n";

sub markdown_structure {
    my ($path, $text) = @_;
    my $headings = 0;
    my @languages;
    my @sections;
    my @prose;
    my $closing_fence;
    for my $line (split /\r?\n/, $text) {
        if (defined $closing_fence) {
            undef $closing_fence if $line =~ $closing_fence;
        } elsif ($line =~ /^ {0,3}(`{3,}|~{3,})[ \t]*(\S*)/) {
            my ($fence, $language) = ($1, $2);
            my $marker = substr $fence, 0, 1;
            $closing_fence = qr/^ {0,3}\Q$fence\E\Q$marker\E*[ \t]*$/;
            push @languages, $language;
            push @prose, '';
        } else {
            push @prose, $line;
            ++$headings if $line =~ /^## /;
            push @sections, $1 if $line =~ /^## ([0-9]+)\. /;
        }
    }
    die "$path contains an unclosed code fence\n" if defined $closing_fence;
    return ($headings, \@languages, \@sections, join("\n", @prose));
}

my ($headings, $languages) = markdown_structure($readme, $readme_text);
my ($headings_zh_cn, $languages_zh_cn) = markdown_structure($readme_zh_cn, $readme_zh_cn_text);
die "READMEs must have the same number of level-two headings\n" unless $headings == $headings_zh_cn;
print "ok - both READMEs have the same number of level-two headings\n";
die "READMEs must have the same sequence of fenced code-block languages\n"
    unless @$languages == @$languages_zh_cn && join(' ', @$languages) eq join(' ', @$languages_zh_cn);
print "ok - both READMEs have the same sequence of fenced code-block languages\n";

my $spec_text = read_file($spec);
my $spec_zh_cn_text = read_file($spec_zh_cn);
my $spec_switch = '[简体中文](spec.zh-CN.md)';
for my $variant (
    [$spec, $spec_text, $spec_switch],
    [$spec_zh_cn, $spec_zh_cn_text, '[English](spec.md)'],
) {
    my ($path, $text, $switch) = @$variant;
    die "$path must place $switch on line 3 with a blank line after it\n"
        unless $text =~ /\A# [^\r\n]+\r?\n\r?\n\Q$switch\E\r?\n\r?\n/;
    die "$path contains forbidden attribution\n" if $text =~ /Co-Authored-By|Generated\s+with/i;
}
print "ok - both specs link to each other on line 3 and pass privacy and attribution checks\n";

my ($spec_headings, $spec_languages, $spec_sections, $spec_prose) = markdown_structure($spec, $spec_text);
my ($spec_headings_zh_cn, $spec_languages_zh_cn, $spec_sections_zh_cn) = markdown_structure($spec_zh_cn, $spec_zh_cn_text);
die "specs must have the same 13 level-two headings in section order\n"
    unless $spec_headings == 13 && $spec_headings == $spec_headings_zh_cn
    && "@$spec_sections" eq join(' ', 1..13) && "@$spec_sections" eq "@$spec_sections_zh_cn";
print "ok - both specs have 13 level-two headings with the same section numbers\n";
die "specs must have the same sequence of fenced code-block languages\n"
    unless @$spec_languages == @$spec_languages_zh_cn && "@$spec_languages" eq "@$spec_languages_zh_cn";
print "ok - both specs have the same sequence of fenced code-block languages\n";

for my $variant ([$readme, $readme_text, $spec], [$readme_zh_cn, $readme_zh_cn_text, $spec_zh_cn]) {
    my ($path, $text, $expected) = @$variant;
    my @targets = $text =~ /\]\(([^()\s]*\bdocs\/spec(?:\.zh-CN)?\.md)(?:#[^)\s]*)?\)/g;
    die "$path must link to its matching spec ($expected)\n"
        unless @targets && !grep { $_ ne $expected } @targets;
}
print "ok - both READMEs link to the matching spec\n";

$spec_prose =~ s/^\Q$spec_switch\E$//m;
for my $block (split /\n[ \t]*\n/, $spec_prose) {
    $block =~ s/(?<![`\\])(`+)(?!`).*?(?<!`)\1(?!`)//gs;
    check_no_han($spec, $block);
}
print "ok - English docs, plugin manifests and example defaults restrict Han characters\n";

check_private_text($_, 1) for ($skill, $command);
print "ok - shipped plugin text passes privacy, attribution, checkout path and model name checks\n";

sub write_bytes {
    my ($path, $bytes) = @_;
    open my $file, '>:raw', $path or die "open $path: $!\n";
    print {$file} $bytes or die "write $path: $!\n";
    close $file or die "close $path: $!\n";
}

my ($launch) = $command_text =~ /^```bash\n(.*?)^```[ \t]*$/ms;
die "$command is missing a fenced bash snippet\n" unless defined $launch;
my $task = <<'TASK';
'single quotes' "double quotes" $AGYE_TEST_EXPANSION
$(printf touched > dollar-expanded)
`printf touched > backtick-expanded`
!`printf touched > bang-expanded`
AGYE_TASK_EO
-- --sandbox


TASK
my $replacements = $launch =~ s/^Replace this line with the complete task text\.\n/$task\n/mg;
die "$command must contain exactly one task placeholder in its first bash snippet\n"
    unless $replacements == 1;

my $temp = abs_path(tempdir('agye-plugin-XXXXXXXX', TMPDIR => 1, CLEANUP => 1))
    // die "cannot resolve plugin test directory\n";
my $task_tmp = "$temp/task tmp";
mkdir "$temp/bin", 0700 or die "mkdir fake bin: $!\n";
mkdir $task_tmp, 0700 or die "mkdir task temp directory: $!\n";
symlink '/usr/bin/mktemp', "$temp/bin/mktemp" or die "link system mktemp: $!\n";
symlink '/bin/rm', "$temp/bin/rm" or die "link system rm: $!\n";
write_bytes("$temp/bin/agye", <<'FAKE');
#!/bin/sh
set -eu
printf '%s\n' "$@" > "$HOME/argv"
/bin/cat < "$2" > "$HOME/task-copy"
printf '%s\n' 'agye: out-dir: /tmp/example' >&2
FAKE
chmod 0700, "$temp/bin/agye" or die "chmod fake agye: $!\n";
write_bytes("$temp/launch.sh", $launch);

my $pid = fork;
die "fork command launch test: $!\n" unless defined $pid;
if ($pid == 0) {
    %ENV = (
        HOME => $temp,
        TMPDIR => $task_tmp,
        PATH => "$temp/bin",
        LC_ALL => 'C',
        AGYE_TEST_EXPANSION => 'expanded',
    );
    chdir $temp or die "chdir command launch test: $!\n";
    open STDIN, '<', '/dev/null' or die "redirect command launch stdin: $!\n";
    open STDOUT, '>', '/dev/null' or die "redirect command launch stdout: $!\n";
    open STDERR, '>', 'stderr' or die "redirect command launch stderr: $!\n";
    exec '/bin/bash', '--noprofile', '--norc', 'launch.sh' or die "exec bash: $!\n";
}
waitpid($pid, 0) == $pid or die "wait for command launch: $!\n";
die "command launch failed (wait status $?): " . read_bytes("$temp/stderr") unless $? == 0;
die "fake agye must report its out-dir on stderr\n"
    unless read_bytes("$temp/stderr") eq "agye: out-dir: /tmp/example\n";

my @argv = split /\n/, read_bytes("$temp/argv"), -1;
my ($option, $task_file, $end) = @argv;
die "command launch must pass exactly --task-file and the owned temporary task path\n"
    unless @argv == 3 && $option eq '--task-file' && $task_file =~ m{\A\Q$task_tmp/agye-task.\E[A-Za-z0-9]{8}\z}
    && $end eq '';
print "ok - command snippet invokes fake agye with only the temporary task-file argument\n";

die "command launch changed the original task bytes\n" unless read_bytes("$temp/task-copy") eq $task;
for my $marker (qw(dollar-expanded backtick-expanded bang-expanded)) {
    die "command launch unexpectedly executed task text: $marker\n" if -e "$temp/$marker" || -l "$temp/$marker";
}
print "ok - command snippet preserves hostile task text and trailing newlines without expansion\n";

die "command launch left the temporary task file behind\n" if -e $task_file || -l $task_file;
print "ok - command snippet removes its temporary task file\n";
