#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
git -C "$repo_root" config core.hooksPath release-tools/hooks
printf '%s\n' 'Configured core.hooksPath=release-tools/hooks'
