#!/bin/sh
# Copyright (c) 2026 Toolsify
# Licensed under the MIT License. See LICENSE.
set -eu
umask 077

dry_run=false
if [ "$#" -eq 1 ] && [ "$1" = --dry-run ]; then
    dry_run=true
elif [ "$#" -ne 0 ]; then
    echo 'usage: install.sh [--dry-run]' >&2
    exit 64
fi

repo=$(CDPATH= cd -P "$(dirname "$0")" && pwd -P)
bin_dir=${HOME:?HOME is required}/.local/bin
source_file=$repo/bin/agye
destination=$bin_dir/agye

if [ ! -f "$source_file" ]; then
    printf 'install.sh: missing source: %s\n' "$source_file" >&2
    exit 66
fi
if [ -L "$destination" ] || [ -e "$destination" ]; then
    printf 'install.sh: destination already exists: %s\n' "$destination" >&2
    exit 73
fi
printf '%s -> %s\n' "$destination" "$source_file"
if [ "$dry_run" = false ]; then
    mkdir -p "$bin_dir"
    ln -s "$source_file" "$bin_dir/"
fi
