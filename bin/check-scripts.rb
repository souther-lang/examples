# Two kinds of check, which promise different things.
#
# Of the workflows, as the YAML they are, what is checked is all there is to it, and the check is
# whole: where a Maven cache is restored and saved, on what condition, whether a step that runs a
# wait says how long it may take, and which shell runs a step's `run`.
#
# Of the shell, the scripts and the runs bash runs, the check is a lint: it finds the forms known
# here to race, as a pattern over the text with no comment line, and promises nothing of any other
# way to write the same. What the shell does is held by running it: shellcheck reads the scripts,
# and the scripts that matter to a job are run by the job, verify.sh first.
#
# A pipe into a reader that stops before the end closes it while what writes it may have more to
# write. That writer is killed by SIGPIPE, and under pipefail the pipeline fails with it: a race on
# how much is written, which the save of a Maven cache lost to a cold cache's list. What such a
# reader reads is given it whole, or what it answers is asked of the shell: [[ ]], ${text%%$'\n'*}.
# What is found is the readers written here, `head`, `read`, `grep` with -q, -m, -l or -L and a
# `sed` that quits, after a pipe, `|` or `|&`, a line break or `command`.
#
# A wait is two questions with two owners. Whether what it waits for is ready, or has stopped, is
# the shell's that waits, and it asks for as long as that is running: a count of tries gives up
# after so many seconds, and how many a machine takes to start a process is not this repository's to
# say. What is found of that is a `for` over `$(seq …)` or `{1..N}` that sleeps. How long a wait may
# take is the workflow's, as a timeout-minutes, which GitHub reads of a job and of a job's step and
# of nothing in a composite action. A wait is a loop that sleeps until something is so, and a
# question whether a process still runs, found in the text; a step of a job that runs one, in its
# own run, in a script it runs or in a composite action it uses, says how long it may take, or its
# job does. Text that only mentions a wait asks for a timeout too, which costs a line of YAML.
#
# maven-repository-save reads what the restore of the job's cache recorded under the cache's name,
# and where there is no record it saves nothing, as for a job that failed before its restore. So in
# each job a cache is restored once, with no condition, and saved once, as the job's last step: then
# every step of the job runs between the two, and what any of them downloads is saved. The save
# runs where the job passed and where it failed, and not where it was cancelled, as its description
# says, with `success() || failure()`. That is the one condition taken: whether another holds the
# same is a question of how GitHub evaluates it, which reading its text cannot answer.
#
# CI runs this as `ruby bin/check-scripts.rb`.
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
# of an action, each with where it is and the shell that runs it.
def workflow(path, text)
  yaml = YAML.safe_load(text) || {}
  outer = (yaml["defaults"] || {}).dig("run", "shell")
  jobs = (yaml["jobs"] || {}).map do |name, job|
    { where: "#{path} #{name}", yaml: job, steps: job["steps"] || [],
      shell: (job["defaults"] || {}).dig("run", "shell") || outer || runner_shell(job) }
  end
  action = yaml.key?("runs") ? "./#{File.dirname(path)}" : nil
  { path: path, jobs: jobs, action: action,
    steps: jobs.flat_map { |job| placed(job[:where], job[:steps], job[:shell]) } +
           placed(path, (yaml["runs"] || {})["steps"] || [], nil) }
end

# The shell GitHub runs a step's run with on the runners of <job>, where the step and the job name
# none: pwsh on Windows and bash elsewhere. A runner named `${{ matrix.<name> }}` is each value the
# job's matrix gives that name, in its list or in an entry it includes; where those are not all of
# one kind, or a runner is named by any other expression, nil, which the text does not tell.
def runner_shell(job)
  runs_on = job["runs-on"]
  named = runs_on.to_s[/\A\$\{\{\s*matrix\.([A-Za-z0-9_-]+)\s*\}\}\z/, 1]
  runners = if named
              matrix = (job["strategy"] || {})["matrix"] || {}
              Array(matrix[named]) + Array(matrix["include"]).map { |it| it[named] }.compact
            else
              [runs_on]
            end
  shells = runners.map { |it| Array(it).join(" ") }
                  .map { |it| it.include?("${{") ? nil : it.include?("windows") ? "pwsh" : "bash" }.uniq
  shells.size == 1 ? shells.first : nil
end

# Each of <steps>, of the job or action <within>, with where it is and its shell, where <shell> is
# the one a step that names none is run with.
def placed(within, steps, shell)
  steps.each_with_index.map { |step, at| { where: where(within, at, step), step: step, shell: step["shell"] || shell } }
end

# Where the step <at> of <within> is, for a reader: by its place among the steps and what it is
# called. What it is called is no step's own, and two may share it, so it is never a key.
def where(within, at, step)
  "#{within} steps[#{at}]: #{step['name'] || step['uses'] || code(step['run']).strip.lines.first.to_s.strip}"
end

# Whether a step's <shell> is bash, which reads its run as a script here is read.
def bash?(shell)
  !shell.nil? && (shell == "bash" || shell == "sh" || shell.start_with?("bash "))
end

# What bash runs of the step <placed>: its run with no comment line, or "" where it runs none or
# another shell runs it.
def bash_run(placed)
  placed[:step]["run"] && bash?(placed[:shell]) ? code(placed[:step]["run"]) : ""
end

# Each step's run of <workflows> that bash runs, as where it is and what it runs; and each whose
# shell the text does not tell, as where it is and nil.
def runs(workflows)
  workflows.flat_map { |it| it[:steps] }.select { |placed| placed[:step]["run"] }.map do |placed|
    if placed[:shell].nil?
      [placed[:where], nil]
    elsif bash?(placed[:shell])
      [placed[:where], bash_run(placed)]
    end
  end.compact
end

# Whether the step <placed> runs a wait: what bash runs of it waits, names one of <scripts>, or it
# uses one of <actions>.
def waits(placed, scripts, actions)
  runs = bash_run(placed)
  runs =~ WAITS || scripts.any? { |script| runs.include?(script) } || actions.include?(placed[:step]["uses"])
end

# The steps of a job, of <workflows>, that run a wait, each as what it is said as and whether it or
# its job says how long it may take; a composite action runs one where a step of it does. Two steps
# may be said alike, so each is one of a list, and never a key.
def steps_that_wait(scripts, workflows)
  actions = []
  loop do
    more = workflows.select { |it| it[:action] && !actions.include?(it[:action]) && it[:steps].any? { |placed| waits(placed, scripts, actions) } }
    break if more.empty?

    actions.concat(more.map { |it| it[:action] })
  end
  workflows.flat_map do |it|
    it[:jobs].flat_map do |job|
      placed(job[:where], job[:steps], job[:shell]).select { |placed| waits(placed, scripts, actions) }
                                                  .map { |placed| [placed[:where], job[:yaml].key?("timeout-minutes") || placed[:step].key?("timeout-minutes")] }
    end
  end
end

# The names of <scripts>, each a path and what it runs, that wait, and of the ones that run them:
# what one runs names the other by its file name, which two scripts may share, so a name waits where
# any script of that name does. That is more than the script a step runs where two share a name, and
# asks a step that runs the other to say how long it may take.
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

def unbounded(waiting)
  waiting.reject { |_, bounded| bounded }.map(&:first)
end

# Where, of <shell>, each a place and what it runs, <pattern> is found.
def found(pattern, shell)
  shell.select { |_, runs| runs =~ pattern }.map(&:first)
end

# What each of <shell>, a place and what it runs, or nil where the text does not tell which shell
# runs it, is refused for.
def linted(shell)
  shell.flat_map do |at, runs|
    if runs.nil?
      ["#{at}: a step whose shell the text does not tell, on runners an expression names: say shell:"]
    else
      [].tap do |refused|
        refused << "#{at}: a pipe into a reader that may stop before what writes it has written all" if runs =~ INTO_A_READER_THAT_STOPS
        refused << "#{at}: a wait that gives up after a count of tries" if runs =~ COUNTED_WAIT
      end
    end
  end
end

# <condition> as GitHub reads its words: with no space, whose names are of any case, and the same in
# ${{ }} as bare.
def condition(text)
  read = text.to_s.gsub(/\s/, "").downcase
  read.start_with?("${{") && read.end_with?("}}") ? read[3...-2] : read
end

# What each job of <workflows> is refused for, of the caches it restores and saves, and how many
# caches are restored and saved as they are to be.
def lifecycle(workflows)
  refused = []
  pairs = 0
  workflows.each do |it|
    it[:jobs].each do |job|
      restored = {}
      saved = {}
      job[:steps].each_with_index do |step, at|
        cache = (step["with"] || {})["cache"]
        if step["uses"] == RESTORE
          refused << "#{where(job[:where], at, step)}: restores #{cache} a second time" if restored.key?(cache)
          refused << "#{where(job[:where], at, step)}: restores #{cache} on a condition: if: #{step['if']}" if step.key?("if")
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
      saves = saved.values.sort
      unless saves.empty? || saves == ((job[:steps].size - saves.size)...job[:steps].size).to_a
        refused << "#{job[:where]}: a step runs after the save of a cache, and what it downloads is not saved"
      end
      saved.each do |cache, at|
        if restored.key?(cache) && restored[cache] < at
          pairs += 1
        else
          refused << "#{job[:where]}: saves #{cache}, which it did not restore before"
        end
      end
    end
  end
  [refused, pairs]
end

# What each check is to find and not to find, asked first, so that a check that could find nothing
# is not taken as passed.
{
  "printf '%s\\n' \"$records\" | head -n 20 >&2" => true,
  "git ls-remote o | read first" => true,
  "find \"$repository\" |\n    command head -n 1" => true,
  "find \"$repository\" | \\\n    head -n 1" => true,
  "seq 100000 |& head -n 1" => true,
  "find . | grep -q x" => true,
  "find . | sed '5q'" => true,
  "for i in $(seq 1 30); do\n  [ -s port ] && break\n  sleep 1\ndone" => true,
  "for i in {1..30}; do sleep 1; done" => true,
  "head -n 20 <<< \"$records\" >&2" => false,
  "printf '%s\\n' \"$x\" | while IFS= read -r l; do :; done" => false,
  "find . | grep -v x" => false,
  "while [ ! -s port ] && kill -0 \"$pid\" 2>/dev/null; do\n  sleep 0.02\ndone" => false
}.each do |text, refused|
  abort "what the lint finds is wrong of #{text.inspect}" unless linted([["a.sh", code(text)]]).empty? != refused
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
      runs-on: ubuntu-latest
      steps:
        - uses: ./.github/actions/verify-cache
          timeout-minutes: 3
    job:
      runs-on: ubuntu-latest
      timeout-minutes: 10
      steps:
        - uses: ./.github/actions/verify-cache
        - run: until [ -s port ]; do sleep 1; done
    neither:
      runs-on: ubuntu-latest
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
        - shell: pwsh
          run: Start-Sleep 1; while ($true) { sleep 1 }
    twice:
      runs-on: ubuntu-latest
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
# Each step is read apart, however it is called, and by the shell that runs it: two of one name that
# pipe into a reader that stops are two, a run pwsh runs is not bash's, a matrix's runners are read
# from the matrix, and a step whose shell the text does not tell is refused.
named = workflow(".github/workflows/a.yml", <<~YAML)
  jobs:
    j:
      runs-on: ubuntu-latest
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
          run: head -n 1 input.txt
    windows:
      runs-on: windows-latest
      steps:
        - run: Get-ChildItem | Select-Object -First 1 | head
    linux:
      strategy:
        matrix:
          runner: [ubuntu-latest]
          include:
            - { runner: ubuntu-24.04-arm, image: debian }
      runs-on: ${{ matrix.runner }}
      steps:
        - run: echo done
    mixed:
      strategy:
        matrix:
          include:
            - { on: ubuntu-latest }
            - { on: windows-latest }
      runs-on: ${{ matrix.on }}
      steps:
        - run: echo done
        - shell: bash
          run: echo done
    unnamed:
      runs-on: ${{ inputs.runner }}
      steps:
        - run: echo done
YAML
unless linted(runs([named])).map { |it| it[/\A.*?steps\[\d+\]: [^:]*/] } ==
       [".github/workflows/a.yml j steps[1]: List", ".github/workflows/a.yml j steps[2]: List",
        ".github/workflows/a.yml mixed steps[0]: echo done", ".github/workflows/a.yml unnamed steps[0]: echo done"]
  abort "a step is not read apart from another of its name, or by the shell that runs it"
end
unless condition("${{ Success() || failure() }}") == ON_A_PASSED_OR_FAILED_JOB && condition("failure()") != ON_A_PASSED_OR_FAILED_JOB
  abort "a save's condition is not read as GitHub reads its words"
end
# A restore on a condition, and a step after the save, are refused; a job restored and saved around
# all it runs is not.
cached = workflow(".github/workflows/a.yml", <<~YAML)
  jobs:
    whole:
      steps:
        - uses: #{RESTORE}
          with: { cache: whole }
        - run: mvn verify
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: whole }
    conditioned:
      steps:
        - if: false
          uses: #{RESTORE}
          with: { cache: conditioned }
        - run: mvn verify
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: conditioned }
    early:
      steps:
        - uses: #{RESTORE}
          with: { cache: early }
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: early }
        - run: mvn verify
YAML
unless lifecycle([cached]) == [[".github/workflows/a.yml conditioned steps[0]: #{RESTORE}: restores conditioned on a condition: if: false",
                                ".github/workflows/a.yml early: a step runs after the save of a cache, and what it downloads is not saved"], 3]
  abort "a cache's restore and save are not read as a job runs them"
end

Dir.chdir(File.expand_path("..", __dir__))
files = IO.popen(["git", "ls-files", "*.sh", ".github/workflows/*.yml", ".github/workflows/*.yaml",
                  ".github/actions/*/action.yml", ".github/actions/*/action.yaml"], &:read).split("\n")
abort "git ls-files failed" unless $?.success?
scripts = files.select { |file| file.end_with?(".sh") }.map { |file| [file, code(File.read(file))] }
workflows = files.reject { |file| file.end_with?(".sh") }.map { |file| workflow(file, File.read(file)) }

refused = linted(scripts + runs(workflows))

waiting = steps_that_wait(waiting_names(scripts), workflows)
abort "no step of a job waits: what is asked of the steps asks nothing" if waiting.empty?
unbounded(waiting).each do |step|
  refused << "#{step}: runs a wait, and neither it nor its job says timeout-minutes"
end

cache_refused, pairs = lifecycle(workflows)
refused.concat(cache_refused)
abort "no cache restored and saved: what is asked of the saves asks nothing" if pairs.zero?

unless refused.empty?
  warn refused
  abort "refused: see above"
end
puts "No known racing form in the shell, every wait bounded, and every Maven cache saved is one its job restored around all it runs."
