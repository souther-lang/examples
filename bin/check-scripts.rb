# Fails if the shell this repository runs is written so that whether it passes depends on how fast
# the machine is, which no change here makes, or if a Maven cache's save is run where it saves
# nothing a job downloaded. The shell is every tracked shell script and the `run` of every step of a
# workflow or a composite action, each with no comment line, where the words of a command are said
# without running them.
#
# A pipe into a reader that stops before the end closes it while what writes it may have more to
# write. That writer is killed by SIGPIPE, and under pipefail the pipeline fails with it: a race on
# how much is written, which the save of a Maven cache lost to a cold cache's list. What such a
# reader reads is given it whole, or what it answers is asked of the shell: [[ ]], ${text%%$'\n'*}.
# What is found is the readers written here, `head`, `read`, `grep` with -q, -m, -l or -L and a
# `sed` that quits, after a pipe, a line break or `command`: the forms a script here writes them in,
# read by a pattern, and not every way the shell could be told to run one.
#
# A wait on a process a script started is two questions with two owners. Whether what it waits for
# is ready, or has stopped, is the script's, and it asks for as long as that is running: a count of
# tries gives up after so many seconds, and how many a machine takes to start a process is not this
# repository's to say. How long it may take is the workflow's, as a timeout-minutes, which GitHub
# reads of a job and of a job's step and of nothing in a composite action. So a step of a job that
# runs such a wait, through a script or a composite action that runs one, says it, or its job does.
#
# maven-repository-save reads what the restore of the job's cache recorded under the cache's name,
# and where there is no record it saves nothing, as for a job that failed before its restore. So the
# save names a cache its job restored before, or it never saves; and it is run on a failed job too,
# with a condition that asks failure(), always() or !cancelled(), since keeping what a failed job
# downloaded is what it is for.
#
# CI runs this as `ruby bin/check-scripts.rb`; Ruby reads the workflows as the YAML they are.
require "yaml"

INTO_A_READER_THAT_STOPS = /(?<![|])\|(?![|])(?:\s|\\\n)*(?:command\s+)?(?:head\b|read\b|grep\b[^|\n]*\s-(?:-quiet|-silent|-max-count|-files-with|[A-Za-z]*[qlmL])|sed\b[^|\n]*[;{'0-9]\s*q\s*[;}'])/
COUNTED_WAIT = /\bfor\s+\w+\s+in\s+(?:\$\(seq\b[^)]*\)|\{\d+\.\.\d+\})\s*;?\s*do\b(?:(?!\bdone\b).)*\bsleep\b/m
WAITS_ON_A_PROCESS = /\bkill\s+-0\b/
RESTORE = "./.github/actions/maven-repository-restore"
SAVE = "./.github/actions/maven-repository-save"

# What shell <text> runs: its lines but the ones that are comments.
def code(text)
  text.to_s.lines.reject { |line| line.strip.start_with?("#") }.join
end

# A workflow or a composite action at <path>, of <text>: its jobs, each with its own keys and its
# steps, and, of an action, its steps and what a step writes in `uses` to run it.
def workflow(path, text)
  yaml = YAML.safe_load(text) || {}
  jobs = (yaml["jobs"] || {}).map { |name, job| { where: "#{path} #{name}", yaml: job, steps: job["steps"] || [] } }
  action = yaml.key?("runs") ? "./#{File.dirname(path)}" : nil
  { path: path, jobs: jobs, action: action, steps: jobs.flat_map { |job| job[:steps] } + ((yaml["runs"] || {})["steps"] || []) }
end

def where(job, step)
  "#{job[:where]}: #{step['name'] || step['uses'] || code(step['run']).strip.lines.first.to_s.strip}"
end

# Whether <step> runs a wait: what it runs names one of <scripts>, or it uses one of <actions>.
def waits(step, scripts, actions)
  runs = code(step["run"])
  scripts.any? { |script| runs.include?(script) } || actions.include?(step["uses"])
end

# The steps of a job, of <workflows>, that run a wait on a process, and neither say how long they may
# take nor are in a job that does; a composite action runs one where a step of it does.
def unbounded(waiting, workflows)
  actions = []
  loop do
    more = workflows.select { |it| it[:action] && !actions.include?(it[:action]) && it[:steps].any? { |step| waits(step, waiting, actions) } }
    break if more.empty?
    actions.concat(more.map { |it| it[:action] })
  end
  workflows.flat_map do |it|
    it[:jobs].reject { |job| job[:yaml].key?("timeout-minutes") }.flat_map do |job|
      job[:steps].select { |step| waits(step, waiting, actions) && !step.key?("timeout-minutes") }.map { |step| where(job, step) }
    end
  end
end

# What the pattern is to find and not to find, and that a wait run through an action is bounded
# where a job uses it: asked first, so that a check that could find nothing is not taken as passed.
[["printf '%s\\n' \"$records\" | head -n 20 >&2", true],
 ["git ls-remote o | read first", true],
 ["find \"$repository\" |\n    command head -n 1", true],
 ["find \"$repository\" | \\\n    head -n 1", true],
 ["head -n 20 <<< \"$records\" >&2", false],
 ["printf '%s\\n' \"$x\" | while IFS= read -r l; do :; done", false]].each do |text, found|
  abort "the pattern of a pipe into a reader that stops is wrong of #{text.inspect}" unless (text =~ INTO_A_READER_THAT_STOPS ? true : false) == found
end
action = workflow(".github/actions/verify-cache/action.yml", <<~YAML)
  runs:
    using: composite
    steps:
      - shell: bash
        run: ${{ github.action_path }}/verify.sh
YAML
uses = workflow(".github/workflows/a.yml", <<~YAML)
  jobs:
    step:
      steps:
        - uses: ./.github/actions/verify-cache
          timeout-minutes: 3
    job:
      timeout-minutes: 10
      steps:
        - uses: ./.github/actions/verify-cache
    neither:
      steps:
        - name: Say why find | head is not written here
          uses: ./.github/actions/verify-cache
YAML
unless unbounded(["verify.sh"], [action, uses]) == [".github/workflows/a.yml neither: Say why find | head is not written here"]
  abort "a wait run through a composite action is not bounded where the job uses it"
end

Dir.chdir(File.expand_path("..", __dir__))
files = IO.popen(["git", "ls-files", "*.sh", ".github/workflows/*.yml", ".github/workflows/*.yaml",
                  ".github/actions/*/action.yml", ".github/actions/*/action.yaml"], &:read).split("\n")
abort "git ls-files failed" unless $?.success?
scripts = files.select { |file| file.end_with?(".sh") }
workflows = (files - scripts).map { |file| workflow(file, File.read(file)) }

shell = scripts.map { |script| [script, code(File.read(script))] } +
        workflows.flat_map { |it| it[:steps].map { |step| ["#{it[:path]}: #{step['name'] || step['uses'] || code(step['run']).strip.lines.first.to_s.strip}", code(step["run"])] } }

refused = []
shell.each do |at, runs|
  refused << "#{at}: a pipe into a reader that may stop before what writes it has written all" if runs =~ INTO_A_READER_THAT_STOPS
  refused << "#{at}: a wait that gives up after a count of tries" if runs =~ COUNTED_WAIT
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
unbounded(waiting, workflows).each do |step|
  refused << "#{step}: runs a wait on a process, and neither it nor its job says timeout-minutes"
end

saves = 0
workflows.each do |it|
  it[:jobs].each do |job|
    restored = []
    job[:steps].each do |step|
      if step["uses"] == RESTORE
        restored << (step["with"] || {})["cache"]
      elsif step["uses"] == SAVE
        saves += 1
        cache = (step["with"] || {})["cache"]
        refused << "#{where(job, step)}: saves #{cache}, which the job did not restore before" unless restored.include?(cache)
        asked = step["if"].to_s.downcase.gsub(/\s/, "")
        unless ["failure()", "always()", "!cancelled()"].any? { |status| asked.include?(status) }
          refused << "#{where(job, step)}: not run on a failed job: if: #{step['if']}"
        end
      end
    end
  end
end
abort "no save of a Maven cache found: what is asked of the saves asks nothing" if saves.zero?

unless refused.empty?
  warn refused
  abort "refused: see above"
end
puts "No script races what it reads or waits for, and every Maven cache saved is one its job restored."
