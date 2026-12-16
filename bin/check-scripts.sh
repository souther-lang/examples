#!/usr/bin/env bash
# Fail if a shell script or a workflow of this repository is written so that whether it passes
# depends on how fast the machine is, which no change here makes. Two ways are refused.
#
# A pipe into a reader that stops before the end, `head`, `grep -q` or `-m` or `-l`, `read`, or a
# `sed` that quits, closes the pipe while what writes it may have more to write. That writer is
# killed by SIGPIPE, and under pipefail the pipeline fails with it: a race on how much is written,
# which the save of a Maven cache lost to a cold cache's list. What such a reader reads is given it
# whole, or what it answers is asked of the shell: [[ ]], ${text%%$'\n'*}.
#
# A wait that gives up after a count of tries gives up after so many seconds, and how many a machine
# takes to start a process is not this repository's to say. A wait lasts as long as what it waits
# for is running; a step's timeout ends a wait on what hangs.
#
# CI runs this; perl reads every file once, as one text, so a loop over several lines is seen whole.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

# Every tracked script and workflow but this one, which holds the two forms as the text of its
# patterns, not as commands.
files=()
while IFS= read -r file; do
  [ "$file" = bin/check-scripts.sh ] || files+=("$file")
done < <(git ls-files '*.sh' '.github/workflows/*.yml')

perl -0777 -ne '
  my $pipe = qr/(?<![|])\|(?![|])\s*(?:head\b|read\b|grep\b[^|\n]*\s-(?:-quiet|-silent|-max-count|-files-with|[A-Za-z]*[qlmL])|sed\b[^|\n]*[;{\x270-9]\s*q\s*[;}\x27])/;
  my $wait = qr/\bfor\s+\w+\s+in\s+(?:\$\(seq\b[^)]*\)|\{\d+\.\.\d+\})\s*;?\s*do\b(?:(?!\bdone\b).)*\bsleep\b/s;
  if (/$pipe/) { print "$ARGV: a pipe into a reader that may stop before what writes it has written all\n"; $found = 1 }
  if (/$wait/) { print "$ARGV: a wait that gives up after a count of tries\n"; $found = 1 }
  END { exit($found ? 1 : 0) }
' "${files[@]}" >&2 || {
  echo "refused: see above" >&2
  exit 1
}
echo "No script races what it reads or waits for."
