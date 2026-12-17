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
# `sed` that quits, after a pipe, `|` or `|&`, a line break or `command`: the forms a script here writes them in,
# read by a pattern, and not every way the shell could be told to run one.
#
# A wait is two questions with two owners. Whether what it waits for is ready, or has stopped, is
# the shell's that waits, and it asks for as long as that is running: a count of tries gives up
# after so many seconds, and how many a machine takes to start a process is not this repository's to
# say. How long it may take is the workflow's, as a timeout-minutes, which GitHub reads of a job and
# of a job's step and of nothing in a composite action. A wait is a loop that sleeps until something
# is so, and a question whether a process still runs. So a step of a job that runs one, written in
# its own run, in a script it runs or in a composite action it uses, says how long it may take, or
# its job does.
#
# maven-repository-save reads what the restore of the job's cache recorded under the cache's name,
# and where there is no record it saves nothing, as for a job that failed before its restore. So in
# each job a cache is restored once and saved once, after: a save named otherwise, or a restore with
# no save, never saves. The save runs where the job passed and where it failed, and not where it was
# cancelled, as its description says, with `success() || failure()`. That is the one condition
# taken: whether another holds the same is a question of how GitHub evaluates it, which reading its
# text cannot answer.
#
# CI runs this as `ruby bin/check-scripts.rb`; Ruby reads the workflows as the YAML they are.
require "yaml"

INTO_A_READER_THAT_STOPS = /(?<![|])\|&?(?![|])(?:\s|\\\n)*(?:command\s+)?(?:head\b|read\b|grep\b[^|\n]*\s-(?:-quiet|-silent|-max-count|-files-with|[A-Za-z]*[qlmL])|sed\b[^|\n]*[;{'0-9]\s*q\s*[;}'])/
COUNTED_WAIT = /\bfor\s+\w+\s+in\s+(?:\$\(seq\b[^)]*\)|\{\d+\.\.\d+\})\s*;?\s*do\b(?:(?!\bdone\b).)*\bsleep\b/m
WAITS = /\bkill\s+-0\b|\b(?:while|until)\b(?:(?!\bdone\b).)*\bsleep\b/m
ON_A_PASSED_OR_FAILED_JOB = "success()||failure()"
RESTORE = "./.github/actions/maven-repository-restore"
SAVE = "./.github/actions/maven-repository-save"

# What shell <text> runs: its lines but the ones that are comments.
def code(text)
  text.to_s.lines.reject { |line| line.strip.start_with?("#") }.join
end

# A workflow or a composite action at <path>, of <text>: its jobs, each with its own keys and its
# steps, and, of an action, what a step writes in `uses` to run it; and every step, of its jobs and
# of an action, each with where it is.
def workflow(path, text)
  yaml = YAML.safe_load(text) || {}
  jobs = (yaml["jobs"] || {}).map { |name, job| { where: "#{path} #{name}", yaml: job, steps: job["steps"] || [] } }
  action = yaml.key?("runs") ? "./#{File.dirname(path)}" : nil
  { path: path, jobs: jobs, action: action,
    steps: jobs.flat_map { |job| placed(job[:where], job[:steps]) } + placed(path, (yaml["runs"] || {})["steps"] || []) }
end

# Each of <steps>, of the job or action <within>, with where it is.
def placed(within, steps)
  steps.each_with_index.map { |step, at| [where(within, at, step), step] }
end

# Where the step <at> of <within> is, for a reader: by its place among the steps and what it is
# called. What it is called is no step's own, and two may share it, so it is never a key.
def where(within, at, step)
  "#{within} steps[#{at}]: #{step['name'] || step['uses'] || code(step['run']).strip.lines.first.to_s.strip}"
end

# Whether <step> runs a wait: its own run waits, what it runs names one of <scripts>, or it uses one
# of <actions>.
def waits(step, scripts, actions)
  runs = code(step["run"])
  runs =~ WAITS || scripts.any? { |script| runs.include?(script) } || actions.include?(step["uses"])
end

# The steps of a job, of <workflows>, that run a wait, each as what it is said as and whether it or
# its job says how long it may take; a composite action runs one where a step of it does. Two steps
# may be said alike, so each is one of a list, and never a key.
def steps_that_wait(scripts, workflows)
  actions = []
  loop do
    more = workflows.select { |it| it[:action] && !actions.include?(it[:action]) && it[:steps].any? { |_, step| waits(step, scripts, actions) } }
    break if more.empty?
    actions.concat(more.map { |it| it[:action] })
  end
  workflows.flat_map do |it|
    it[:jobs].flat_map do |job|
      placed(job[:where], job[:steps]).select { |_, step| waits(step, scripts, actions) }
                                       .map { |at, step| [at, job[:yaml].key?("timeout-minutes") || step.key?("timeout-minutes")] }
    end
  end
end

# The names of <scripts>, each a path and what it runs, that wait, and of the ones that run them:
# what one runs names the other by its file name, which two scripts may share, so a name waits where
# any script of that name does. That is more than the script a step runs where two share a name, and
# asks a step that runs the other to say how long it may take: what a name runs is not read here.
def waiting_names(scripts)
  named = scripts.map { |path, text| [File.basename(path), text] }
  waiting = named.select { |_, text| text =~ WAITS }.map(&:first).uniq
  loop do
    more = named.select { |name, text| !waiting.include?(name) && waiting.any? { |it| text.include?(it) } }.map(&:first).uniq
    break if more.empty?
    waiting.concat(more)
  end
  waiting
end

# Where, of <shell>, each a place and what it runs, <pattern> is found.
def found(pattern, shell)
  shell.select { |_, runs| runs =~ pattern }.map(&:first)
end

# The shell of <scripts> and of each step's run of <workflows>, each with where it is.
def shell(scripts, workflows)
  scripts + workflows.flat_map { |it| it[:steps].map { |at, step| [at, code(step["run"])] } }
end

def unbounded(waiting)
  waiting.reject { |_, bounded| bounded }.map(&:first)
end

# <condition> as GitHub reads its words: with no space, whose names are of any case, and the same in
# ${{ }} as bare.
def condition(text)
  read = text.to_s.gsub(/\s/, "").downcase
  read.start_with?("${{") && read.end_with?("}}") ? read[3...-2] : read
end

# What the pattern is to find and not to find, and that a wait run through an action is bounded
# where a job uses it: asked first, so that a check that could find nothing is not taken as passed.
[["printf '%s\\n' \"$records\" | head -n 20 >&2", true],
 ["git ls-remote o | read first", true],
 ["find \"$repository\" |\n    command head -n 1", true],
 ["find \"$repository\" | \\\n    head -n 1", true],
 ["seq 100000 |& head -n 1", true],
 ["head -n 20 <<< \"$records\" >&2", false],
 ["printf '%s\\n' \"$x\" | while IFS= read -r l; do :; done", false]].each do |text, found|
  abort "the pattern of a pipe into a reader that stops is wrong of #{text.inspect}" unless (text =~ INTO_A_READER_THAT_STOPS ? true : false) == found
end
by_script = workflow(".github/actions/verify-cache/action.yml", <<~YAML)
  runs:
    using: composite
    steps:
      - shell: bash
        run: ${{ github.action_path }}/verify.sh
YAML
inline = workflow(".github/actions/maven/listen/action.yml", <<~YAML)
  runs:
    using: composite
    steps:
      - shell: bash
        run: |
          while kill -0 "$pid" 2>/dev/null; do
            sleep 1
          done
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
        - run: until [ -s port ]; do sleep 1; done
    neither:
      steps:
        - uses: ./.github/actions/verify-cache
        - uses: ./.github/actions/maven/listen
        - run: ./verify.sh
        - name: Wait for the server
          run: |
            while kill -0 "$pid" 2>/dev/null; do
              sleep 1
            done
        - run: echo none
    twice:
      steps:
        - uses: ./.github/actions/verify-cache
        - uses: ./.github/actions/verify-cache
          timeout-minutes: 3
YAML
unless unbounded(steps_that_wait(["verify.sh"], [by_script, inline, uses])) ==
       [".github/workflows/a.yml neither steps[0]: ./.github/actions/verify-cache",
        ".github/workflows/a.yml neither steps[1]: ./.github/actions/maven/listen",
        ".github/workflows/a.yml neither steps[2]: ./verify.sh",
        ".github/workflows/a.yml neither steps[3]: Wait for the server",
        ".github/workflows/a.yml twice steps[0]: ./.github/actions/verify-cache"]
  abort "a wait is not bounded where a job runs it, wherever it is written"
end
# Two scripts of one name are both read, in either order, and one that runs one that waits waits.
named = [["bin/verify.sh", "while [ ! -s port ]; do sleep 1; done"], ["packaging/verify.sh", "echo done"],
         ["bin/release.sh", "\"$here/verify.sh\""]]
unless [named, named.reverse].map { |it| waiting_names(it).sort } == [%w[release.sh verify.sh]] * 2
  abort "a script of a name that another shares is not read for whether it waits"
end
# Each step is read apart, however it is called: two of one name that pipe into a reader that stops
# are two, and two of one name that do not are none, whatever their text joined would be.
named = workflow(".github/workflows/a.yml", <<~YAML)
  jobs:
    j:
      steps:
        - name: Say why find | head is not written here
          run: ./bin/verify.sh
        - name: List
          run: |
            find "$repository" |
                command head -n 1
        - name: List
          run: git ls-remote o | read first
        - name: Inspect
          run: "echo done # |"
        - name: Inspect
          run: head -n 1 input.txt
YAML
unless found(INTO_A_READER_THAT_STOPS, shell([], [named])) ==
       [".github/workflows/a.yml j steps[1]: List", ".github/workflows/a.yml j steps[2]: List"]
  abort "a step is not read apart from another of its name"
end
unless condition("${{ Success() || failure() }}") == ON_A_PASSED_OR_FAILED_JOB && condition("failure()") != ON_A_PASSED_OR_FAILED_JOB
  abort "a save's condition is not read as GitHub reads its words"
end

Dir.chdir(File.expand_path("..", __dir__))
files = IO.popen(["git", "ls-files", "*.sh", ".github/workflows/*.yml", ".github/workflows/*.yaml",
                  ".github/actions/*/action.yml", ".github/actions/*/action.yaml"], &:read).split("\n")
abort "git ls-files failed" unless $?.success?
scripts = files.select { |file| file.end_with?(".sh") }.map { |file| [file, code(File.read(file))] }
workflows = files.reject { |file| file.end_with?(".sh") }.map { |file| workflow(file, File.read(file)) }

refused = []
found(INTO_A_READER_THAT_STOPS, shell(scripts, workflows)).each do |at|
  refused << "#{at}: a pipe into a reader that may stop before what writes it has written all"
end
found(COUNTED_WAIT, shell(scripts, workflows)).each { |at| refused << "#{at}: a wait that gives up after a count of tries" }

waits = steps_that_wait(waiting_names(scripts), workflows)
abort "no step of a job waits: what is asked of the steps asks nothing" if waits.empty?
unbounded(waits).each do |step|
  refused << "#{step}: runs a wait, and neither it nor its job says timeout-minutes"
end

pairs = 0
workflows.each do |it|
  it[:jobs].each do |job|
    restored = {}
    saved = {}
    job[:steps].each_with_index do |step, at|
      cache = (step["with"] || {})["cache"]
      if step["uses"] == RESTORE
        refused << "#{where(job[:where], at, step)}: restores #{cache} a second time" if restored.key?(cache)
        restored[cache] ||= at
      elsif step["uses"] == SAVE
        refused << "#{where(job[:where], at, step)}: saves #{cache} a second time" if saved.key?(cache)
        saved[cache] ||= at
        unless condition(step["if"]) == ON_A_PASSED_OR_FAILED_JOB
          refused << "#{where(job[:where], at, step)}: run on another condition than success() || failure(): if: #{step['if']}"
        end
      end
    end
    (restored.keys - saved.keys).each { |cache| refused << "#{job[:where]}: restores #{cache}, and saves it nowhere after" }
    saved.each do |cache, at|
      if restored.key?(cache) && restored[cache] < at
        pairs += 1
      else
        refused << "#{job[:where]}: saves #{cache}, which it did not restore before"
      end
    end
  end
end
abort "no cache restored and saved: what is asked of the saves asks nothing" if pairs.zero?

unless refused.empty?
  warn refused
  abort "refused: see above"
end
puts "No script races what it reads or waits for, and every Maven cache saved is one its job restored."
