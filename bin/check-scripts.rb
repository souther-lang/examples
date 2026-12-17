# Fails if the shell this repository runs is written so that whether it passes depends on how fast
# the machine is, which no change here makes, or if a Maven cache's save is run where it saves
# nothing a job downloaded. The shell is every tracked shell script and the `run` of every step of a
# workflow or a composite action that bash runs, each read as bin/shell.rb reads it: as commands and
# their parts, where the words of a command said in a comment, a quote or a document are not run.
#
# Each rule is said as what is let through, and what it does not know is refused: a form the reading
# does not read as the shell does, a command after a pipe it does not know to read to the end, a
# sleep anywhere but in the one shape of a wait, a step whose shell it cannot tell. So a new way to
# write the thing a rule is about stops here, and the reply is to write it the known way or to add
# it to what is known with why, and not that it passed unseen.
#
# A pipe into a reader that stops before the end closes it while what writes it may have more to
# write. That writer is killed by SIGPIPE, and under pipefail the pipeline fails with it: a race on
# how much is written, which the save of a Maven cache lost to a cold cache's list. So a pipe, `|` or
# `|&`, feeds only a command that reads its input to the end, by its name: READS_WHOLE, `grep` asked
# for no more than whether or so many, a `sed` that does not quit, an `awk` that does not exit before
# its `END`, a `curl` that reads its options from it, a `while` loop that does not leave before its
# input does, and a function whose body reads it with one of those. What such a reader would read is otherwise
# given it whole, or what it answers is asked of the shell: [[ ]], ${text%%$'\n'*}.
#
# A wait is two questions with two owners. Whether what it waits for is ready, or has stopped, is
# the shell's that waits, and it asks for as long as that is running: a count of tries gives up
# after so many seconds, and how many a machine takes to start a process is not this repository's to
# say. How long it may take is the workflow's, as a timeout-minutes, which GitHub reads of a job and
# of a job's step and of nothing in a composite action. So a `sleep` is only ever the pause of a
# `while` or `until` loop that counts nothing, in its condition or its body: no arithmetic, no
# comparison of numbers, no SECONDS; a `for` or `select` that sleeps counts the items it goes
# through, and a sleep outside a loop waits for a time the script chose. A wait is a sleep, or a
# question whether a process still runs; a step of a job that runs one, in its own run, in a script
# it runs or in a composite action it uses, says how long it may take, or its job does.
#
# maven-repository-save reads what the restore of the job's cache recorded under the cache's name,
# and where there is no record it saves nothing, as for a job that failed before its restore. So in
# each job a cache is restored once, with no condition, and saved once, as the job's last step: then
# every step of the job runs between the two, and what any of them downloads is saved. The save
# runs where the job passed and where it failed, and not where it was cancelled, as its description
# says, with `success() || failure()`. That is the one condition taken: whether another holds the
# same is a question of how GitHub evaluates it, which reading its text cannot answer.
#
# CI runs this as `ruby bin/check-scripts.rb`; Ruby reads the workflows as the YAML they are.
require "yaml"
require_relative "shell"

ON_A_PASSED_OR_FAILED_JOB = "success()||failure()"
RESTORE = "./.github/actions/maven-repository-restore"
SAVE = "./.github/actions/maven-repository-save"

# What reads its input to the end whatever it is given, by its name.
READS_WHOLE = %w[base64 cat cksum cut diff gzip jq md5sum od sha1sum sha256sum sha512sum shasum sort
                 tail tar tee tr uniq wc xz zstd].freeze
# A grep that stops at the first line it matches, or at so many, or once it knows a file matches.
GREP_STOPS = /\s-(?:-(?:quiet|silent|max-count|files-with)|[A-Za-z]*[qmlL])/
# A sed script with a command that quits: `q` or `Q` where a command starts and ends.
SED_QUITS = /(?:\A|[;{'"\s\d\/])[qQ](?=\s*(?:[;}'"\d]|\z))/
AWK_EXITS = /\bexit\b/
# An awk program's `END` action, which runs once all its input is read; an exit there leaves nothing unread.
AWK_AT_THE_END = /\bEND\s*\{[^{}]*\}/
# A curl told to read its options from its input, which it reads to the end where it reads its
# options, before it sends anything.
CURL_CONFIGURED = /\s(?:-K|--config)\s+-(?:\s|\z)/
# What counts: arithmetic, a comparison of numbers, the shell's count of seconds, a sequence.
COUNTS = /\$\(\(|\(\(|\blet\s|\bexpr\s|\bSECONDS\b|\s-(?:lt|le|gt|ge|eq|ne)\s|\bseq\b/
LEAVES = %w[break exit return].freeze

# Whether <part> reads what a pipe gives it to the end; a `while` is asked of its body at its end,
# and a function of <functions> of the first part of each body of its name, but one of <asked>,
# which a function that calls itself would ask again.
def reads_whole?(part, functions, asked = [])
  return true if part.loop_kind == "while"

  command = part.command
  return true if READS_WHOLE.include?(command)
  return part.own !~ GREP_STOPS if command == "grep"
  return part.own !~ SED_QUITS if command == "sed"
  return part.own.gsub(AWK_AT_THE_END, "") !~ AWK_EXITS if command == "awk"
  return part.own =~ CURL_CONFIGURED ? true : false if command == "curl"
  return false if !functions.key?(command) || asked.include?(command)

  asked << command
  functions[command].all? { |first| reads_whole?(first, functions, asked) }
end

# Of each function <read> defines, by its name, the first part of each body of that name.
def functions_of(read)
  functions = Hash.new { |hash, name| hash[name] = [] }
  read.each do |it|
    (it[:commands] || []).reject { |command| command.function.empty? || command.parts.empty? }
                         .uniq(&:function).each { |command| functions[command.function] << command.parts.first }
  end
  functions
end

# What <parts>, a list of the shell in the order the shell reads it, of <where>, is refused for, of
# pipes and of sleeps, each with where it is, where <functions> are the functions the scripts
# define; and the groups of each part read the same, apart.
def refused_of(where, parts, functions = {})
  refused = []
  frames = []
  parts.each_with_index do |part, at|
    command = part.command
    fed = at.positive? && parts[at - 1].pipes?
    if fed && !reads_whole?(part, functions)
      refused << "#{where}: a pipe into #{part.own.lines.first.strip}, which is not known to read all it is given"
    end
    frames.each { |frame| frame[:parts] << part }
    if !part.loop_kind.empty?
      frames << { kind: part.loop_kind, parts: [part], fed: fed, sleeps: 0 }
    elsif command == "done" && !frames.empty?
      frame = frames.pop
      body = frame[:parts]
      if frame[:fed] && body.any? { |it| LEAVES.include?(it.command) }
        refused << "#{where}: a pipe into a while loop that may leave before its input does"
      end
      if frame[:sleeps].positive? && !%w[while until].include?(frame[:kind])
        refused << "#{where}: a #{frame[:kind]} loop that sleeps, a wait that gives up after a count of tries"
      elsif frame[:sleeps].positive? && body.any? { |it| it.code =~ COUNTS }
        refused << "#{where}: a #{frame[:kind]} loop that sleeps and counts, a wait that gives up after a count of tries"
      end
    elsif command == "sleep"
      if frames.empty?
        refused << "#{where}: a sleep that is no loop's pause, a wait for a time the script chose"
      else
        frames.last[:sleeps] += 1
      end
    end
    part.groups.each { |group| refused.concat(refused_of(where, group.parts, functions)) }
  end
  refused << "#{where}: a loop this does not see the end of" unless frames.empty?
  refused
end

# Whether <parts>, or what they hold, wait: a sleep, or a question whether a process still runs.
def waits?(parts)
  parts.flat_map(&:and_what_it_holds).any? do |part|
    command = part.command
    command == "sleep" || (command == "kill" && part.own =~ /\s-0(?:\s|\z)/)
  end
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
  "#{within} steps[#{at}]: #{step['name'] || step['uses'] || step['run'].to_s.strip.lines.first.to_s.strip}"
end

# Whether a step's <shell> is bash, which reads its run as a script here is read.
def bash?(shell)
  !shell.nil? && (shell == "bash" || shell == "sh" || shell.start_with?("bash "))
end

# Each step's run of <workflows> that bash runs, read: where it is, and its parts or why it is refused.
def runs(workflows)
  workflows.flat_map { |it| it[:steps] }.select { |placed| placed[:step]["run"] }.map do |placed|
    if placed[:shell].nil?
      { where: placed[:where], refused: "a step whose shell is not told, on a runner an expression names: say shell:" }
    elsif !bash?(placed[:shell])
      nil
    else
      read(placed[:where], placed[:step]["run"].to_s)
    end
  end.compact
end

# <text>, of <where>, read: what it runs, its commands' code with no comment and no document, and
# its parts; or why it is refused.
def read(where, text)
  commands = Shell.commands(where, text)
  { where: where, commands: commands, code: commands.map(&:code).join("\n"), parts: commands.flat_map(&:parts) }
rescue Shell::Refused => e
  { where: where, refused: e.message }
end

# The steps of a job, of <workflows>, that run a wait, each as what it is said as and whether it or
# its job says how long it may take; a composite action runs one where a step of it does. Two steps
# may be said alike, so each is one of a list, and never a key.
def steps_that_wait(scripts, workflows)
  waiting = lambda do |placed, actions|
    run = placed[:step]["run"] && bash?(placed[:shell]) ? read(placed[:where], placed[:step]["run"].to_s) : {}
    waits?(run[:parts] || []) || scripts.any? { |script| run[:code].to_s.include?(script) } ||
      actions.include?(placed[:step]["uses"])
  end
  actions = []
  loop do
    more = workflows.select { |it| it[:action] && !actions.include?(it[:action]) && it[:steps].any? { |placed| waiting.call(placed, actions) } }
    break if more.empty?

    actions.concat(more.map { |it| it[:action] })
  end
  workflows.flat_map do |it|
    it[:jobs].flat_map do |job|
      placed(job[:where], job[:steps], job[:shell]).select { |placed| waiting.call(placed, actions) }
                                                  .map { |placed| [placed[:where], job[:yaml].key?("timeout-minutes") || placed[:step].key?("timeout-minutes")] }
    end
  end
end

# The names of <scripts>, each a path, what it runs and its parts, that wait, and of the ones that
# run them, by what they run: what one runs names the other by its file name, which two scripts may share,
# so a name waits where any script of that name does. That is more than the script a step runs where
# two share a name, and asks a step that runs the other to say how long it may take: what a name
# runs is not read here.
def waiting_names(scripts)
  named = scripts.map { |path, text, parts| [File.basename(path), text, parts] }
  waiting = named.select { |_, _, parts| waits?(parts) }.map(&:first).uniq
  loop do
    more = named.select { |name, text, _| !waiting.include?(name) && waiting.any? { |it| text.include?(it) } }.map(&:first).uniq
    break if more.empty?

    waiting.concat(more)
  end
  waiting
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

# What each rule is to find and not to find, asked first, so that a check that could find nothing
# is not taken as passed.
def refuses?(text)
  parts = read("a.sh", text)
  !parts.key?(:parts) || !refused_of("a.sh", parts[:parts]).empty?
end
{
  "printf '%s\\n' \"$records\" | head -n 20 >&2" => true,
  "find \"$repository\" | /usr/bin/head -n 1" => true,
  "find . | LC_ALL=C command head -n 1" => true,
  "git ls-remote o | read first" => true,
  "seq 100000 |& head -n 1" => true,
  "find . | grep -q x" => true,
  "find . | sed 5q" => true,
  "find . | sed '/x/q'" => true,
  "find . | awk 'NR == 1 { print; exit }'" => true,
  "find . | xargs echo" => true,
  "find . | while read -r f; do\n  break\ndone" => true,
  "x=`date`" => true,
  "printf '%s' \"$data\" | curl -T - \"$url\"" => true,
  "printf 'header = \"%s\"\\n' \"$h\" | curl -q -K - \"$@\"" => false,
  "# printf '%s\\n' \"$records\" | head -n 20" => false,
  "head -n 20 <<< \"$records\" >&2" => false,
  "find . | LC_ALL=C sort" => false,
  "find . | sed -n 's/q/x/p'" => false,
  "find . | grep -v x" => false,
  "printf '%s\\n' \"$s\" | awk 'NF != 2 { bad = 1 } END { exit bad }'" => false,
  "printf '%s\\n' \"$x\" | while IFS= read -r l; do :; done" => false,
  "x=\"$(jq -r '.a | .b' f)\"" => false,
  "case \"$x\" in\n  a|b) echo ;;\nesac" => false,
  "for i in $(seq 1 30); do\n  [ -s port ] && break\n  sleep 1\ndone" => true,
  "for i in {1..30}; do sleep 1; done" => true,
  "for ((i = 0; i < 30; i++)); do\n  [ -s port ] && break\n  sleep 1\ndone" => true,
  "tries=0\nwhile [ ! -s port ] && [ \"$tries\" -lt 30 ]; do\n  sleep 1\n  tries=$((tries + 1))\ndone" => true,
  "for i in 1 2 3 4 5; do\n  curl -sf x && break\n  sleep 2\ndone" => true,
  "n=30\nuntil [ -s port ]; do\n  n=$((n - 1))\n  [ \"$n\" -eq 0 ] && exit 1\n  sleep 1\ndone" => true,
  "while [ ! -s port ]; do\n  :\ndone\nsleep 5" => true,
  "while [ ! -s port ] && kill -0 \"$pid\" 2>/dev/null; do\n  sleep 0.02\ndone" => false,
  "while true; do\n  case \"$(state)\" in\n    DONE) exit 0 ;;\n  esac\n  sleep 10\ndone" => false
}.each do |text, refused|
  abort "what is refused of the shell is wrong of #{text.inspect}" unless refuses?(text) == refused
end
# A function the scripts define is read through: its input is the input of the first part of its
# body, so it reads to the end where that does, and where every function of its name does.
piped = read("a.sh", "whole() {\n    grep -E 'v[0-9]+' || true\n}\nfirst() {\n    head -n 1\n}\nfind . | whole\nfind . | first\n")
unless refused_of("a.sh", piped[:parts], functions_of([piped])) ==
       ["a.sh: a pipe into first, which is not known to read all it is given"]
  abort "a pipe into a function is not asked of what its body reads with"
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
         ["bin/release.sh", "\"$here/verify.sh\""], ["bin/notes.sh", "# not verify.sh\necho done"]]
        .map { |path, text| read(path, text).values_at(:where, :code, :parts) }
unless [named, named.reverse].map { |it| waiting_names(it).sort } == [%w[release.sh verify.sh]] * 2
  abort "a script of a name that another shares is not read for whether it waits"
end
# Each step is read apart, however it is called: two of one name that pipe into a reader that stops
# are two, and two of one name that do not are none, whatever their text joined would be.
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
          run: "echo done # |"
        - name: Inspect
          run: head -n 1 input.txt
    windows:
      runs-on: windows-latest
      steps:
        - run: Get-ChildItem | Select-Object -First 1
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
found = runs([named]).select { |it| it[:refused] || !refused_of(it[:where], it[:parts]).empty? }.map { |it| it[:where] }
unless found == [".github/workflows/a.yml j steps[1]: List", ".github/workflows/a.yml j steps[2]: List",
                 ".github/workflows/a.yml mixed steps[0]: echo done",
                 ".github/workflows/a.yml unnamed steps[0]: echo done"]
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
scripts = files.select { |file| file.end_with?(".sh") }.map { |file| [file, File.read(file)] }
workflows = files.reject { |file| file.end_with?(".sh") }.map { |file| workflow(file, File.read(file)) }

refused = []
read_scripts = scripts.map { |file, text| read(file, text) }
functions = functions_of(read_scripts)
(read_scripts + runs(workflows)).each do |it|
  if it[:refused]
    refused << "#{it[:where]}: #{it[:refused]}"
  else
    refused.concat(refused_of(it[:where], it[:parts], functions))
  end
end

waiting = steps_that_wait(waiting_names(read_scripts.select { |it| it[:parts] }.map { |it| it.values_at(:where, :code, :parts) }), workflows)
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
puts "No script races what it reads or waits for, and every Maven cache saved is one its job restored around all it runs."
