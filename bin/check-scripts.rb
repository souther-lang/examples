# Fails if a shell script or a workflow of this repository is written so that whether it passes
# depends on how fast the machine is, which no change here makes. Asked of what each runs, with no
# comment line, where the words of a command are said without running them; and of every tracked
# shell script and workflow, this one not among them, since it is neither.
#
# A pipe into a reader that stops before the end, `head`, `grep -q` or `-m` or `-l`, `read`, or a
# `sed` that quits, closes the pipe while what writes it may have more to write. That writer is
# killed by SIGPIPE, and under pipefail the pipeline fails with it: a race on how much is written,
# which the save of a Maven cache lost to a cold cache's list. What such a reader reads is given it
# whole, or what it answers is asked of the shell: [[ ]], ${text%%$'\n'*}.
#
# A wait on a process a script started is two questions with two owners. Whether what it waits for
# is ready, or has stopped, is the script's, and it asks for as long as that is running: a count of
# tries gives up after so many seconds, and how many a machine takes to start a process is not this
# repository's to say. How long a step may take is the workflow's, as the step's timeout-minutes,
# which ends a wait on what hangs; so every step that runs such a script, directly or through
# another, says it.
#
# CI runs this as `ruby bin/check-scripts.rb`; Ruby reads the workflows as the YAML they are.
require "yaml"

INTO_A_READER_THAT_STOPS = /(?<![|])\|(?![|])\s*(?:head\b|read\b|grep\b[^|\n]*\s-(?:-quiet|-silent|-max-count|-files-with|[A-Za-z]*[qlmL])|sed\b[^|\n]*[;{'0-9]\s*q\s*[;}'])/
COUNTED_WAIT = /\bfor\s+\w+\s+in\s+(?:\$\(seq\b[^)]*\)|\{\d+\.\.\d+\})\s*;?\s*do\b(?:(?!\bdone\b).)*\bsleep\b/m
WAITS_ON_A_PROCESS = /\bkill\s+-0\b/

# What shell <text> runs: its lines but the ones that are comments.
def code(text)
  text.lines.reject { |line| line.strip.start_with?("#") }.join
end

Dir.chdir(File.expand_path("..", __dir__))
files = IO.popen(["git", "ls-files", "*.sh", ".github/workflows/*.yml", ".github/workflows/*.yaml",
                  ".github/actions/*/action.yml", ".github/actions/*/action.yaml"], &:read).split("\n")
abort "git ls-files failed" unless $?.success?
scripts = files.select { |file| file.end_with?(".sh") }

refused = []
files.each do |file|
  runs = code(File.read(file))
  refused << "#{file}: a pipe into a reader that may stop before what writes it has written all" if runs =~ INTO_A_READER_THAT_STOPS
  refused << "#{file}: a wait that gives up after a count of tries" if runs =~ COUNTED_WAIT
end

# The scripts that wait on a process, and the ones that run them, by file name.
runs = scripts.map { |script| [File.basename(script), code(File.read(script))] }.to_h
waiting = runs.select { |_, text| text =~ WAITS_ON_A_PROCESS }.keys
loop do
  more = runs.select { |script, text| !waiting.include?(script) && waiting.any? { |it| text.include?(it) } }.keys
  break if more.empty?
  waiting.concat(more)
end
abort "no script waits on a process: what is asked of the steps asks nothing" if waiting.empty?

(files - scripts).each do |file|
  yaml = YAML.safe_load(File.read(file)) || {}
  steps = (yaml["jobs"] || {}).values.flat_map { |job| job["steps"] || [] } + ((yaml["runs"] || {})["steps"] || [])
  steps.each do |step|
    runs = code(step["run"].to_s)
    if waiting.any? { |script| runs.include?(script) } && !step.key?("timeout-minutes")
      refused << "#{file}: `#{runs.strip}` runs a wait on a process and says no timeout-minutes"
    end
  end
end

unless refused.empty?
  warn refused
  abort "refused: see above"
end
puts "No script races what it reads or waits for."
