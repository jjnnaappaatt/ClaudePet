#!/usr/bin/env bash
# Decides which CI jobs run on a pull request (from jjstack lean-ci's template).
# CI and the local proof run this same file, so what the proof shows is what CI does.
# Usage: ci-select.sh <event> < changed-paths   (one repo-relative path per line)
# Prints "<job>=true|false" per job, ready for "$GITHUB_OUTPUT".
# Any event other than pull_request (a push to the default branch, a dispatch) selects every job, and so does a
# pull_request with no changed path (a pull request always changes one: an empty list means the diff was not read).
# A rule line without a tab exits 2: it would never match, and its job would be skipped without a word.
# Runs on bash 3.2 (macOS): no associative arrays.
set -euo pipefail
event=${1:?usage: ci-select.sh <event> < changed-paths}

# One "job<TAB>extended regex" per line, built from the paths each job's scripts open.
# test: `swift test` builds every target in Package.swift (the app included) and the tests read only
# Tests/**/Fixtures via Bundle.module; nothing else in the tree (docs, .claude, frontend, scripts) is an input.
# job "ALL": a change here selects every job (workflows, this script, lockfiles, shared data).
RULES='
ALL	^\.github/
test	^(Package\.swift$|Package\.resolved$|Sources/|Tests/)
'

bad=$(printf '%s\n' "$RULES" | awk 'NF && index($0, "\t") == 0 { print; exit }')
if [ -n "$bad" ]; then echo "ci-select.sh: rule line without a tab: $bad" >&2; exit 2; fi

jobs=$(printf '%s\n' "$RULES" | awk -F'\t' 'NF == 2 && $1 != "ALL" { print $1 }')
changed=$(cat)

all=false
if [ "$event" != pull_request ] || [ -z "$changed" ]; then
  all=true
else
  all_re=$(printf '%s\n' "$RULES" | awk -F'\t' '$1 == "ALL" { print $2 }')
  if [ -n "$all_re" ] && grep -Eq -- "$all_re" <<< "$changed"; then all=true; fi
fi

for job in $jobs; do
  on=$all
  if [ "$on" = false ]; then
    re=$(printf '%s\n' "$RULES" | awk -F'\t' -v j="$job" '$1 == j { print $2 }')
    if [ -n "$changed" ] && grep -Eq -- "$re" <<< "$changed"; then on=true; fi
  fi
  echo "$job=$on"
done
