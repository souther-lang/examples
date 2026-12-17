# Two kinds of check, which promise different things.
#
# Of the workflows, as the YAML they are, the check is whole over what it knows: where a Maven cache
# is restored and saved, on what condition, what a job runs before its restore, and which shell runs
# a step's `run`, of the shells GitHub names and the runners it hosts. A step whose shell is anything
# else, a self-hosted runner's included, is refused until it says one.
#
# Of the shell, the scripts and the runs bash runs, the check is a lint: it finds the forms known
# here to race, as a pattern over the text with no comment line, and promises nothing of any other
# way to write the same. So the waits it asks to be bounded are the ones it finds, and every one of
# those is asked of; a wait written another way is not found. What the shell does is held by running
# it: shellcheck reads the scripts, and the scripts that matter to a job are run by the job,
# verify.sh first.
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
# of nothing in a composite action. A wait found is a loop that sleeps until something is so, and a
# question whether a process still runs, in the text; a step of a job that runs one found, in its own
# run that bash runs, in a script its run names, whatever shell runs it, or in a composite action it
# uses, says how long it may take, or its job does. Text that only mentions a wait asks for a timeout
# too, which costs a line of YAML.
#
# maven-repository-save reads what the restore of the job's cache recorded under the cache's name,
# and where there is no record it saves nothing, as for a job that failed before its restore. So in
# each job a cache is restored once, with no condition, and saved once, as the job's last step; and
# before its last restore a job uses nothing but the other restores and the actions of
# BEFORE_A_RESTORE, which put it in place and build nothing. A job that restores keeps no other cache
# of the directory its cache is, or of one in it or around it: not actions/setup-java's own, and not
# one of actions/cache, either of which would restore over it and save it apart from the job's save,
# in a step of the job or of a composite action of this repository a step uses, however deep.
# Which steps resolve from Maven's repository is a question of what they run, which is not read
# here; what is read is that every step but those runs between the restore and the save. All of that
# is read of a job as it runs the steps: an action that restores or saves inside it is refused. A
# fallback names a cache some job restores, by the names its matrix gives it. The save
# runs where the job passed and where it failed, and not where it was cancelled, as its description
# says, with `success() || failure()`. That is the one condition taken: whether another holds the
# same is a question of how GitHub evaluates it, which reading its text cannot answer.
#
# CI runs this as `ruby bin/check-scripts.rb`.
require "set"
require "yaml"

INTO_A_READER_THAT_STOPS = /(?<![|])\|&?(?![|])(?:\s|\\\n)*(?:command\s+)?(?:head\b|read\b|grep\b[^|\n]*\s-(?:-quiet|-silent|-max-count|-files-with|[A-Za-z]*[qlmL])|sed\b[^|\n]*[;{'0-9]\s*q\s*[;}'])/
COUNTED_WAIT = /\bfor\s+\w+\s+in\s+(?:\$\(seq\b[^)]*\)|\{\d+\.\.\d+\})\s*;?\s*do\b(?:(?!\bdone\b).)*\bsleep\b/m
WAITS = /\bkill\s+-0\b|\b(?:while|until)\b(?:(?!\bdone\b).)*\bsleep\b/m
ON_A_PASSED_OR_FAILED_JOB = "success()||failure()"
RESTORE = "./.github/actions/maven-repository-restore"
SAVE = "./.github/actions/maven-repository-save"
# The actions a job may use before its last restore: they put the job in place, write nothing a
# restore lays a cache over and build nothing. An artifact a job downloads is downloaded after.
BEFORE_A_RESTORE = %w[actions/checkout actions/setup-java].freeze
# The actions that keep a cache of a directory a step names.
CACHES = %w[actions/cache actions/cache/restore actions/cache/save].freeze
# A value of the job's matrix, by the names that lead to it.
MATRIX_VALUE = /\$\{\{\s*matrix\.([A-Za-z0-9_.-]+)\s*\}\}/

# <text> read as YAML as GitHub reads a workflow: true and false, in the cases GitHub reads, are the
# only booleans, and a plain empty value, ~ and null are nothing. `on`, `off`, `yes` and `no`, which
# YAML 1.1 reads as booleans, are words, as a workflow's `on:` and a matrix's `on` are; a number is
# its text, as a time is; an alias is the value its anchor names; and a key `<<` merges nothing.
def yaml_of(text)
  document = Psych.parse(text)
  document ? value_of(document.root, {}) : nil
end

def value_of(node, anchors)
  value = case node
          when Psych::Nodes::Alias then return anchors.fetch(node.anchor) { abort "no anchor &#{node.anchor}" }
          when Psych::Nodes::Mapping
            node.children.each_slice(2).map { |key, it| [value_of(key, anchors), value_of(it, anchors)] }.to_h
          when Psych::Nodes::Sequence then node.children.map { |it| value_of(it, anchors) }
          when Psych::Nodes::Scalar then scalar_of(node)
          else abort "#{node.class} is not read here: write the value out"
          end
  anchors[node.anchor] = value if node.anchor
  value
end

def scalar_of(node)
  return node.value unless node.plain

  case node.value
  when /\A(?:true|True|TRUE)\z/ then true
  when /\A(?:false|False|FALSE)\z/ then false
  when /\A(?:|~|null|Null|NULL)\z/ then nil
  else node.value
  end
end

# Whether <step> uses <action>, as GitHub resolves the name: one of this repository's, `./` and a
# path, by the path as written, with or without a `/` after; one on GitHub, `owner/repository`, at a
# ref after `@`, by a name whose case GitHub does not read.
def uses?(step, action)
  uses = step["uses"].to_s
  return uses == action || uses == "#{action}/" if action.start_with?("./")

  name = uses[/\A([^@]+)@/, 1]
  !name.nil? && name.casecmp?(action)
end

# What shell <text> runs: its lines but the ones that are comments.
def code(text)
  text.to_s.lines.reject { |line| line.strip.start_with?("#") }.join
end

# A workflow or a composite action at <path>, of <text>: its jobs, each with its own keys and its
# steps, and, of an action, what a step writes in `uses` to run it; and every step, of its jobs and
# of an action, each with where it is and the shell that runs it.
def workflow(path, text)
  yaml = yaml_of(text) || {}
  outer = (yaml["defaults"] || {}).dig("run", "shell")
  jobs = (yaml["jobs"] || {}).map do |name, job|
    own = (job["defaults"] || {}).dig("run", "shell")
    { where: "#{path} #{name}", yaml: job, steps: job["steps"] || [],
      shell: own ? shell_named(own) : outer ? shell_named(outer) : runner_shell(job) }
  end
  action = yaml.key?("runs") ? "./#{File.dirname(path)}" : nil
  { path: path, jobs: jobs, action: action, inputs: yaml["inputs"] || {},
    steps: jobs.flat_map { |job| placed(job[:where], job[:steps], job[:shell]) } +
           placed(path, (yaml["runs"] || {})["steps"] || [], nil) }
end

# What runs a step's run, of what the text says: :bash, bash or sh, which the lint reads as shell;
# :other, a shell that is not either; or nil, untold, where the text names no shell this knows or a
# runner this does not, which is refused rather than taken for either. A shell is known by the names
# GitHub gives its own; a command written in their place, with options and {0}, an expression, or a
# `shell:` with no value, is untold.
def shell_named(shell)
  case shell
  when "bash", "sh" then :bash
  when "pwsh", "powershell", "cmd", "python" then :other
  end
end

# The shell of a runner's <label>, where a step names none: of a runner GitHub hosts, bash on Ubuntu
# and macOS and pwsh on Windows; of any other, a self-hosted runner's, untold.
def label_shell(label)
  case label
  when /\A(?:ubuntu|macos)-[A-Za-z0-9.-]+\z/ then :bash
  when /\Awindows-[A-Za-z0-9.-]+\z/ then :other
  end
end

# The shell GitHub runs a step's run with on the runners of <job>, where the step and the job name
# none, as label_shell reads a label. A runner named `${{ matrix.<name> }}` is each value the job's
# matrix gives that name, in its list or in an entry it includes. Where those are not all of one
# kind, where a label is not one GitHub hosts, or where the runner is named by any other expression,
# a list of labels or a group, or where the matrix, or what it includes, is itself an expression,
# nil, untold.
def runner_shell(job)
  runs_on = job["runs-on"]
  named = runs_on.to_s[/\A\$\{\{\s*matrix\.([A-Za-z0-9_-]+)\s*\}\}\z/, 1]
  runners = if named
              strategy = job["strategy"]
              matrix = strategy.is_a?(Hash) ? strategy["matrix"] : nil
              return nil unless matrix.is_a?(Hash)

              include = matrix["include"]
              return nil unless include.nil? || (include.is_a?(Array) && include.all? { |it| it.is_a?(Hash) })

              Array(matrix[named]) + (include || []).map { |it| it[named] }.compact
            else
              [runs_on]
            end
  shells = runners.map { |it| label_shell(it.is_a?(String) ? it : nil) }.uniq
  shells.size == 1 ? shells.first : nil
end

# Each of <steps>, of the job or action <within>, with where it is and its shell, where <shell> is
# the one a step that names none is run with.
def placed(within, steps, shell)
  steps.each_with_index.map do |step, at|
    { where: where(within, at, step), step: step, shell: step.key?("shell") ? shell_named(step["shell"]) : shell }
  end
end

# Where the step <at> of <within> is, for a reader: by its place among the steps and what it is
# called. What it is called is no step's own, and two may share it, so it is never a key.
def where(within, at, step)
  "#{within} steps[#{at}]: #{step['name'] || step['uses'] || code(step['run']).strip.lines.first.to_s.strip}"
end

# Whether a step's <shell> is bash, which reads its run as a script here is read.
def bash?(shell)
  shell == :bash
end

# What bash runs of the step <placed>: its run with no comment line, or "" where it runs none or
# another shell runs it.
def bash_run(placed)
  placed[:step]["run"] && bash?(placed[:shell]) ? code(placed[:step]["run"]) : ""
end

# Each step's run of <workflows> that bash runs, as where it is and what it runs; and each whose
# shell the text does not tell, as where it is and nil.
def runs(workflows)
  workflows.flat_map { |it| it[:steps] }.reject { |placed| placed[:step]["run"].to_s.empty? }.map do |placed|
    if placed[:shell].nil?
      [placed[:where], nil]
    elsif bash?(placed[:shell])
      [placed[:where], bash_run(placed)]
    end
  end.compact
end

# Whether the step <placed> runs a wait that is found: one written in what bash runs of it, which is
# read as shell; a script of <scripts> named in its run, whatever shell runs it, since any of them can
# run a script; or an action of <actions> it uses.
def waits(placed, scripts, actions)
  runs = code(placed[:step]["run"])
  bash_run(placed) =~ WAITS || scripts.any? { |script| runs.include?(script) } || actions.any? { |it| uses?(placed[:step], it) }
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
      ["#{at}: a step whose shell the text does not tell: say shell: bash, sh, pwsh, powershell, cmd or python"]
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
  restore = workflows.find { |it| it[:path] == "#{RESTORE[2..]}/action.yml" }
  by_default = restore && (restore[:inputs]["path"] || {})["default"]
  actions = workflows.select { |it| it[:action] }.to_h { |it| [it[:action], it] }
  names = []
  fallbacks = {}
  workflows.each do |it|
    if it[:action]
      it[:steps].select { |placed| uses?(placed[:step], RESTORE) || uses?(placed[:step], SAVE) }.each do |placed|
        refused << "#{placed[:where]}: restores or saves a Maven cache inside an action, where what runs around it is not read"
      end
    end
    it[:jobs].each do |job|
      restored = {}
      saved = {}
      directories = []
      job[:steps].each_with_index do |step, at|
        with = step["with"] || {}
        cache = with["cache"]
        if uses?(step, RESTORE)
          names.concat(names_of(job, cache.to_s))
          fallbacks[with["fallback"].to_s] = where(job[:where], at, step) unless with["fallback"].to_s.empty?
          directories << (with.key?("path") ? with["path"] : by_default).to_s
          refused << "#{where(job[:where], at, step)}: restores #{cache} a second time" if restored.key?(cache)
          refused << "#{where(job[:where], at, step)}: restores #{cache} on a condition: if: #{step['if']}" if step.key?("if")
          restored[cache] ||= at
        elsif uses?(step, SAVE)
          refused << "#{where(job[:where], at, step)}: saves #{cache} a second time" if saved.key?(cache)
          saved[cache] ||= at
          unless condition(step["if"]) == ON_A_PASSED_OR_FAILED_JOB
            refused << "#{where(job[:where], at, step)}: run on another condition than success() || failure(): if: #{step['if']}"
          end
        end
      end
      unless restored.empty?
        job[:steps].each_with_index do |step, at|
          if keeps_a_cache_of?(step, directories, actions, Set.new)
            refused << "#{where(job[:where], at, step)}: a cache of its own of the directory a Maven cache of the job is, restored and saved apart from it"
          end
        end
      end
      job[:steps].take(restored.values.max || 0).each_with_index do |step, at|
        if !uses?(step, RESTORE) && BEFORE_A_RESTORE.none? { |it| uses?(step, it) }
          refused << "#{where(job[:where], at, step)}: runs before the restore, and what it downloads is not saved"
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
  fallbacks.each do |fallback, at|
    refused << "#{at}: falls back on #{fallback}, which no job restores" unless names.include?(fallback)
  end
  [refused, pairs]
end

# Whether <step> keeps a cache of its own of one of <directories>, a Maven cache's, or of one in it or
# around it: actions/setup-java with a cache, which keeps all of ~/.m2/repository, or a cache of
# CACHES with a path, of the lines it names, one of those or within or around one, a path read as
# written, by whole names between `/`; or it uses an action of <actions>, by what a step writes to use
# it, a step of which does, however deep, each action read once.
def keeps_a_cache_of?(step, directories, actions, read)
  return false if uses?(step, RESTORE) || uses?(step, SAVE)

  action = actions[step["uses"].to_s.sub(%r{/+\z}, "")]
  if action
    return false unless read.add?(action[:action])

    return action[:steps].any? { |placed| keeps_a_cache_of?(placed[:step], directories, actions, read) }
  end
  return (step["with"] || {}).key?("cache") if uses?(step, "actions/setup-java")
  return false if CACHES.none? { |it| uses?(step, it) }

  (step["with"] || {})["path"].to_s.lines.map(&:strip).reject(&:empty?).any? do |path|
    directories.any? { |it| within?(path, it) || within?(it, path) }
  end
end

# Whether <path> is <directory> or a path in it, by whole names.
def within?(path, directory)
  inner = path.sub(%r{/+\z}, "")
  outer = directory.sub(%r{/+\z}, "")
  inner == outer || inner.start_with?("#{outer}/")
end

# The names <cache>, as a restore of <job> writes it, stands for: each a value of the job's matrix
# gives a `${{ matrix.<name>... }}` in it, from its lists and what it includes, and the name as
# written where it reads none.
def names_of(job, cache)
  reference = MATRIX_VALUE.match(cache)
  return [cache] unless reference

  strategy = job[:yaml]["strategy"]
  matrix = strategy.is_a?(Hash) ? strategy["matrix"] : nil
  return [] unless matrix.is_a?(Hash)

  path = reference[1].split(".")
  found = matrix[path[0]].is_a?(Array) ? matrix[path[0]].dup : [matrix[path[0]]].compact
  if matrix["include"].is_a?(Array)
    matrix["include"].each { |entry| found << entry[path[0]] if entry.is_a?(Hash) && !entry[path[0]].nil? }
  end
  found.flat_map do |value|
    at = path.drop(1).reduce(value) { |inner, name| inner.is_a?(Hash) ? inner[name] : nil }
    at.nil? ? [] : names_of(job, "#{reference.pre_match}#{at}#{reference.post_match}")
  end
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
        - shell: pwsh
          run: bash ./verify.sh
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
        ".github/workflows/a.yml neither steps[6]: bash ./verify.sh",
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
# from the matrix, a job's default is the shell of its steps, and a step whose shell the text does
# not tell, on a runner GitHub does not host or by a shell named otherwise than GitHub names its own,
# is refused.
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
        - shell:
          run: echo done
        - run: |
            # the first command names the step
            find . | head -n 1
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
    hosted:
      runs-on: self-hosted
      steps:
        - run: echo done
        - shell: ${{ inputs.shell }}
          run: echo done
        - shell: bash -e {0}
          run: echo done
        - shell: bash
          run: echo done
    computed:
      strategy:
        matrix: ${{ fromJSON(inputs.matrix) }}
      runs-on: ${{ matrix.os }}
      steps:
        - run: echo done
    included:
      strategy:
        matrix:
          os: [ubuntu-latest]
          include: ${{ fromJSON(inputs.extra) }}
      runs-on: ${{ matrix.os }}
      steps:
        - run: echo done
    defaulted:
      runs-on: self-hosted
      defaults:
        run:
          shell: bash
      steps:
        - run: find . | head -n 1
YAML
composite = workflow(".github/actions/a/action.yml", <<~YAML)
  runs:
    using: composite
    steps:
      - run: echo done
      - shell: bash
        run: echo done
YAML
defaults = workflow(".github/workflows/b.yml", <<~YAML)
  defaults:
    run:
      shell: bash
  jobs:
    hosted:
      runs-on: self-hosted
      steps:
        - run: find . | head -n 1
    own:
      runs-on: ubuntu-latest
      defaults:
        run:
          shell: pwsh
      steps:
        - run: find . | head -n 1
YAML
kinds = linted(runs([named, composite, defaults])).map do |it|
  it.sub(/: a pipe into a reader .*\z/, " (pipe)").sub(/: a step whose shell the text does not tell.*\z/, " (untold)")
end
unless kinds ==
       [".github/workflows/a.yml j steps[1]: List (pipe)", ".github/workflows/a.yml j steps[2]: List (pipe)",
        ".github/workflows/a.yml j steps[4]: echo done (untold)", ".github/workflows/a.yml j steps[5]: find . | head -n 1 (pipe)",
        ".github/workflows/a.yml mixed steps[0]: echo done (untold)", ".github/workflows/a.yml unnamed steps[0]: echo done (untold)",
        ".github/workflows/a.yml hosted steps[0]: echo done (untold)", ".github/workflows/a.yml hosted steps[1]: echo done (untold)",
        ".github/workflows/a.yml hosted steps[2]: echo done (untold)", ".github/workflows/a.yml computed steps[0]: echo done (untold)",
        ".github/workflows/a.yml included steps[0]: echo done (untold)",
        ".github/workflows/a.yml defaulted steps[0]: find . | head -n 1 (pipe)",
        ".github/actions/a/action.yml steps[0]: echo done (untold)",
        ".github/workflows/b.yml hosted steps[0]: find . | head -n 1 (pipe)"]
  abort "a step is not read apart from another of its name, or by the shell that runs it"
end
unless yaml_of("on: yes\noff: [no, 1]\nt: True\nf: false\nz: ~\nq: 'true'\ntime: 2026-01-01\n" \
               "a: &a { x: 1 }\nb: *a\n<<: { merged: 1 }\n") ==
       { "on" => "yes", "off" => %w[no 1], "t" => true, "f" => false, "z" => nil, "q" => "true", "time" => "2026-01-01",
         "a" => { "x" => "1" }, "b" => { "x" => "1" }, "<<" => { "merged" => "1" } }
  abort "YAML is not read as GitHub reads a workflow"
end
unless ["bash", "sh", "pwsh", "powershell", "cmd", "python", "bash -e {0}", "zsh", nil].map { |it| shell_named(it) } ==
       [:bash, :bash, :other, :other, :other, :other, nil, nil, nil]
  abort "a shell is not told by the names GitHub gives its own"
end
unless condition("${{ Success() || failure() }}") == ON_A_PASSED_OR_FAILED_JOB && condition("failure()") != ON_A_PASSED_OR_FAILED_JOB
  abort "a save's condition is not read as GitHub reads its words"
end
# Each way a restore or a save is out of its place is refused, each by what it is; a job restored and
# saved around all it runs is not.
restore = workflow(".github/actions/maven-repository-restore/action.yml", <<~YAML)
  inputs:
    path:
      default: ~/.m2/repository/cached
  runs:
    using: composite
    steps:
      - uses: actions/cache/restore@v5
YAML
wrapped = workflow(".github/actions/wrapped/action.yml", <<~YAML)
  runs:
    using: composite
    steps:
      - uses: #{RESTORE}/
        with: { cache: wrapped }
      - uses: #{SAVE}
        with: { cache: wrapped }
YAML
setup = workflow(".github/actions/setup/action.yml", <<~YAML)
  runs:
    using: composite
    steps:
      - uses: actions/setup-java@v5
        with: { cache: maven }
YAML
outer = workflow(".github/actions/outer/action.yml", <<~YAML)
  runs:
    using: composite
    steps:
      - uses: ./.github/actions/outer
      - uses: ./.github/actions/setup
YAML
cached = workflow(".github/workflows/a.yml", <<~YAML)
  jobs:
    whole:
      strategy:
        matrix:
          shard: [{ name: a }, { name: b }]
          include:
            - shard: { name: d }
      steps:
        - uses: #{RESTORE}
          with: { cache: 'whole-${{ matrix.shard.name }}' }
        - uses: actions/setup-java@v5
          with: { cache: maven }
        - run: mvn verify
        - uses: ./.github/actions/outer/
        - if: ${{ Success() || failure() }}
          uses: #{SAVE}
          with: { cache: 'whole-${{ matrix.shard.name }}' }
    others:
      steps:
        - uses: actions/setup-java@v5
          with: { cache: maven }
        - uses: actions/cache@v5
          with: { path: ~/.m2/repository }
    conditioned:
      steps:
        - if: false
          uses: #{RESTORE}
          with: { cache: conditioned, fallback: whole-b }
        - run: mvn verify
        - if: always()
          uses: #{SAVE}/
          with: { cache: conditioned }
    early:
      steps:
        - uses: #{RESTORE}
          with: { cache: early, fallback: whole-c }
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: early }
        - run: mvn verify
    twice:
      steps:
        - uses: #{RESTORE}
          with: { cache: twice }
        - uses: #{RESTORE}
          with: { cache: twice }
        - uses: #{RESTORE}
          with: { cache: never }
        - uses: actions/cache/restore@v5
          with:
            path: |
              ~/go
              ~/.m2/repository/cached/t
        - uses: actions/cache@v5
          with: { path: ~/.m2 }
        - uses: actions/cache@v5
          with: { path: ~/.m2/repository/cachedness }
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: twice }
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: twice }
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: unrestored }
    late:
      steps:
        - uses: actions/checkout@v5
        - uses: actions/setup-java@v5
        - uses: actions/download-artifact@v5
          with: { path: dist }
        - run: mvn verify
        - uses: actions/setup-java@v5
          with: { cache: maven }
        - uses: ./.github/actions/build
        - uses: actions/download-artifact@v5
        - uses: actions/checkout
        - uses: #{RESTORE}
          with: { cache: late }
        - run: mvn verify
        - uses: #{RESTORE}
          with: { cache: later, path: ~/elsewhere, fallback: whole-d }
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: late }
        - if: success() || failure()
          uses: #{SAVE}
          with: { cache: later }
YAML
before = ": runs before the restore, and what it downloads is not saved"
overlaid = ": a cache of its own of the directory a Maven cache of the job is, restored and saved apart from it"
inside = ": restores or saves a Maven cache inside an action, where what runs around it is not read"
after = "a step runs after the save of a cache, and what it downloads is not saved"
a = ".github/workflows/a.yml"
unless lifecycle([restore, wrapped, setup, outer, cached]) ==
       [[".github/actions/wrapped/action.yml steps[0]: #{RESTORE}/#{inside}",
         ".github/actions/wrapped/action.yml steps[1]: #{SAVE}#{inside}",
         "#{a} whole steps[1]: actions/setup-java@v5#{overlaid}",
         "#{a} whole steps[3]: ./.github/actions/outer/#{overlaid}",
         "#{a} conditioned steps[0]: #{RESTORE}: restores conditioned on a condition: if: false",
         "#{a} conditioned steps[2]: #{SAVE}/: run on another condition than success() || failure(): if: always()",
         "#{a} early: #{after}",
         "#{a} twice steps[1]: #{RESTORE}: restores twice a second time",
         "#{a} twice steps[7]: #{SAVE}: saves twice a second time",
         "#{a} twice steps[3]: actions/cache/restore@v5#{overlaid}",
         "#{a} twice steps[4]: actions/cache@v5#{overlaid}",
         "#{a} twice: restores never, and saves it nowhere after",
         "#{a} twice: #{after}",
         "#{a} twice: saves unrestored, which it did not restore before",
         "#{a} late steps[4]: actions/setup-java@v5#{overlaid}",
         "#{a} late steps[2]: actions/download-artifact@v5#{before}",
         "#{a} late steps[3]: mvn verify#{before}",
         "#{a} late steps[5]: ./.github/actions/build#{before}",
         "#{a} late steps[6]: actions/download-artifact@v5#{before}",
         "#{a} late steps[7]: actions/checkout#{before}",
         "#{a} late steps[9]: mvn verify#{before}",
         "#{a} early steps[0]: #{RESTORE}: falls back on whole-c, which no job restores"], 6]
  abort "a cache's restore and save are not read as a job runs them"
end

Dir.chdir(File.expand_path("..", __dir__))
files = IO.popen(["git", "ls-files", "*.sh"], &:read).split("\n")
abort "git ls-files failed" unless $?.success?
scripts = files.map { |file| [file, code(File.read(file))] }
# Every workflow, which GitHub reads only directly in .github/workflows, and every composite action,
# which a step may use from any depth of .github/actions, as the files are, tracked or not.
workflows = (Dir.glob(".github/workflows/*.{yml,yaml}") + Dir.glob(".github/actions/**/action.{yml,yaml}"))
            .select { |file| File.file?(file) }.sort.map { |file| workflow(file, File.read(file)) }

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
puts "No known racing form in the shell, every wait found bounded, every step's shell told, and every Maven cache saved is one its job restored before all it runs but the actions that put it in place."
