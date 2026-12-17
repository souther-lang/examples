# The shell this repository runs, read as the checks of bin/check-scripts.rb read it: as commands,
# each with the code the shell runs and the parts it runs one by one.
#
# A check asks one of two things of the shell. What a command runs it asks of a part: a simple
# command, apart from the ones a pipe or a list joins it to and from the ones it substitutes, with the
# operator after it. Where a command is, inside which loop, it asks of the parts in their order, the
# reserved words that open and close a loop being the first words of parts. So a script is read for
# its quotes, its substitutions and subshells, its operators and its case patterns, the way the shell
# reads them, and for nothing else: where a backslash continues a line, the two are dropped, as the
# shell drops them.
#
# Nor is this repository's shell written in every form the shell reads. A form this reading would
# take otherwise than the shell does is refused, with where it is, and not read the nearest way: a
# line a pipe, an and or an or ends, which the shell goes on with past comments and blank lines; a
# comment or a blank line after a line a backslash continues, which ends the command; a command
# substituted between backquotes; a here document opened with `<<-`, whose end a tab may precede;
# one whose word is more than a name, quoted whole or not, up to where the shell's word ends; an
# unquoted one that substitutes a command, which would run code that is not a command's; and a
# script that ends inside a command. A here document is otherwise data, read from the line after the
# one that opens it up to a line that is its word and nothing else, and is no command's code.
#
# A function is one that opens with its name, a pair of parentheses and a brace on a line of its own
# and closes with a brace at the start of one.
#
# It is the reading of souther-native-compiler's Scripts, which the same checks there are asked of,
# written in Ruby.
module Shell
  # A form this reading would take otherwise than the shell does.
  class Refused < StandardError; end

  # A simple command of a command, or of a group: its code; its own, the code with what its groups
  # run left out, as `x="$()"`; the operator after it, `|`, `|&`, which pipes its standard error with
  # its output, `||`, `&&`, `;`, `;;` or `&`, where the end of a line, or of the group, is a `;`; and
  # the groups it holds, in order.
  Part = Struct.new(:code, :own, :operator, :groups) do
    # Whether its output, by `|`, or its output and its error, by `|&`, is the next part's input.
    def pipes?
      operator == "|" || operator == "|&"
    end

    # The loop it opens, by the reserved word it starts with, `while`, `until`, `for` or `select`, or "".
    def loop_kind
      first = own[FIRST_WORD, 0].to_s
      LOOPS.include?(first) ? first : ""
    end

    # The name of the command it runs: its first word after the reserved words and assignments before
    # it, and after `command`, `exec` or `env`, which run what follows; of a path, its last name; ""
    # where it runs none. A part that is a reserved word with no command after it, `for`, `done`,
    # `fi`, is named by that word.
    def command
      rest = own
      loop do
        stripped = rest.sub(RESERVED, "").sub(ASSIGNMENT, "").sub(RUNS_THE_NEXT, "")
        break if stripped == rest

        rest = stripped
      end
      word = rest[FIRST_WORD, 0].to_s.delete("'\"")
      word.empty? ? "" : File.basename(word)
    end

    # This part and every part of what it substitutes or runs in a subshell.
    def and_what_it_holds
      [self] + groups.flat_map { |group| group.parts.flat_map(&:and_what_it_holds) }
    end
  end

  # What a part runs apart: a command substitution, `$(...)`, or a subshell, `(...)`.
  Group = Struct.new(:substitution, :parts)

  # A command: where it is, `<file>:<line>`, the code the shell runs, its lines one after another and
  # no comment, its parts in order, and the function it is in, or "".
  Command = Struct.new(:where, :code, :parts, :function)

  # A reserved word before a command's name, which runs the command after it.
  RESERVED = /\A(?:!|\{|if|elif|while|until|do|then|else|time)(?:\s+|\z)/
  LOOPS = %w[while until for select].freeze
  ASSIGNMENT = /\A[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])?\+?=(?:'[^']*'|"(?:[^"\\]|\\.)*"|[^\s'"])*(?:\s+|\z)/
  # A command that runs the one after it.
  RUNS_THE_NEXT = /\A(?:command|exec|env)(?:\s+-\S+)*(?:\s+|\z)/
  FIRST_WORD = /\A(?:'[^']*'|"[^"]*"|\S+)/

  OPENS = /\A([A-Za-z_][A-Za-z0-9_]*)\(\) \{\s*\z/
  # A here document's word, after its `<<`, quoted or not.
  WORD = /\G\s*(['"]?)([A-Za-z_][A-Za-z0-9_]*)\1(?=[\s;|&()<>]|\z)/
  # What a part says where the next word is a case's first pattern.
  CASE = /\A\s*case\s.*\sin\z/m
  ESAC = /\Gesac(?=[\s;|&()<>]|\z)/
  # The operators that join the part after them to the pipeline or the list of the one before: a line
  # one ends goes on with the next. The others, `;`, `;;` and `&`, end a list.
  JOINING = ["|", "|&", "&&", "||"].freeze
  OPERATORS = ["||", "&&", ";;", "|&", "|", ";", "\n"].freeze

  # The commands of <text>, the shell of <name>; refuses a form it is not to be written in.
  def self.commands(name, text)
    lines = text.split("\n", -1)
    lines.pop if lines.last == ""
    commands = []
    code = +""
    function = ""
    pattern = false
    from = 0
    at = 0
    while at < lines.size
      line = lines[at]
      if code.empty?
        from = at
        if line.strip.empty? || line.strip.start_with?("#")
          at += 1
          next
        end
        if line.match?(OPENS) || line.start_with?("}")
          function = line[OPENS, 1].to_s
          at += 1
          next
        end
      end
      before = code.size
      code << line << "\n"
      at += 1
      begin
        reading = Reader.new(code, pattern).read
      rescue Refused => e
        raise Refused, "#{name}:#{at}: #{e.message}"
      end
      reading[:documents].each do |document|
        next if document[:at] < before

        opened = at
        body = +""
        while at < lines.size && lines[at] != document[:word]
          body << lines[at] << "\n"
          at += 1
        end
        raise Refused, "#{name}:#{opened}: a here document with no line that ends it: #{document[:word]}" if at == lines.size

        at += 1
        if !document[:quoted] && (body.include?("$(") || body.include?("`"))
          raise Refused, "#{name}:#{opened}: an unquoted here document that substitutes a command"
        end
      end
      next if reading[:open]

      commands << Command.new("#{name}:#{from + 1}", reading[:code], reading[:parts], function)
      pattern = reading[:pattern]
      code = +""
    end
    raise Refused, "#{name}:#{from + 1}: a command the script ends inside" unless code.empty?

    commands
  end

  # One read of a command's text, from outside any quote: one method to each context it opens.
  class Reader
    def initialize(text, pattern)
      @text = text
      @pattern = pattern
      @code = +""
      @documents = []
      @open = false
      @at = 0
    end

    def read
      parts = list(false)
      { code: @code.rstrip, parts: parts, documents: @documents, open: @open, pattern: @pattern }
    end

    # A part being read: where its code starts, and its groups with where each one's code is.
    class Building
      attr_reader :from, :groups, :spans

      def initialize(code, from)
        @code = code
        @from = from
        @groups = []
        @spans = []
      end

      def empty?
        @code[@from..].strip.empty? && @groups.empty?
      end

      def done(operator)
        own = +""
        after = @from
        @spans.each do |from, to|
          own << @code[after...from]
          after = to
        end
        own << @code[after..]
        Part.new(@code[@from..].strip, own.strip, operator, @groups.dup)
      end
    end

    private

    def building
      Building.new(@code, @code.size)
    end

    def char
      @text[@at]
    end

    # The parts of a list up to the end of the text, or, in a group, up to the parenthesis closing it.
    # A case's pattern, after its `in` and after each `;;` up to its `esac`, is no part, and an or in
    # it is no pipe.
    def list(group)
      parts = []
      part = building
      last = ";"
      pattern = !group && @pattern
      while @at < @text.size
        c = char
        if group && c == ")" && !pattern
          parts << part.done(";") unless part.empty?
          return parts
        end
        pattern = true if !pattern && c.match?(/\s/) && @code[part.from..].match?(CASE)
        if pattern && !c.match?(/\s/)
          parts << part.done(";") unless part.empty?
          pattern = false
          take_pattern unless ESAC.match(@text, @at)
          part = building
          next
        end
        from = @at
        operator = operator_here
        if operator
          if part.empty?
            if operator == "\n" && JOINING.include?(last)
              raise Refused, "a line that #{last} ends, which the next line goes on with"
            end
          else
            last = operator == "\n" ? ";" : operator
            parts << part.done(last)
          end
          pattern ||= operator == ";;"
          @code << @text[from...@at]
          part = building
          next
        end
        read_at(c, part)
      end
      @open ||= group
      parts << part.done(";") unless part.empty?
      @pattern = pattern unless group
      parts
    end

    # Reads what starts at <c>, outside quotes, into <part>.
    def read_at(c, part)
      if c == "\\"
        escape
      elsif c == "'"
        single
      elsif c == '"'
        double(part)
      elsif c == "`"
        raise Refused, "a command substituted between backquotes"
      elsif @text[@at, 2] == "$'"
        escaping
      elsif @text[@at, 2] == "$("
        take(2)
        group(true, part)
      elsif @text[@at, 2] == "${"
        parameter(part)
      elsif c == "("
        take(1)
        group(false, part)
      elsif c == "#" && (@at.zero? || @text[@at - 1].match?(/\s/))
        @at += 1 while @at < @text.size && char != "\n"
      elsif @text[@at, 3] == "<<<"
        take(3)
      elsif @text[@at, 2] == "<<"
        document
      else
        take(1)
      end
    end

    # The operator at the reader, taken, or nil: a line's end is one.
    def operator_here
      OPERATORS.each do |operator|
        if @text[@at, operator.size] == operator
          @at += operator.size
          return operator
        end
      end
      if char == "&" && @at.positive? && !"<>".include?(@text[@at - 1]) && @text[@at, 2] != "&>"
        @at += 1
        return "&"
      end
      nil
    end

    # A case's pattern, up to and with the parenthesis that ends it.
    def take_pattern
      while @at < @text.size
        c = char
        if c == ")"
          take(1)
          return
        end
        if c == "\\"
          take([2, @text.size - @at].min)
        elsif c == "'"
          single
        elsif c == '"'
          double(building)
        else
          take(1)
        end
      end
      @open = true
    end

    def group(substitution, part)
      from = @code.size
      parts = list(true)
      part.spans << [from, @code.size]
      part.groups << Group.new(substitution, parts)
      take(1) if @at < @text.size
    end

    # A backslash: before a line break, it and the break are nothing, as the shell drops them.
    def escape
      if @text[@at, 2] == "\\\n"
        @at += 2
        continued
      else
        take([2, @text.size - @at].min)
      end
    end

    # A `$'...'`, in which a backslash escapes a quote.
    def escaping
      take(2)
      while @at < @text.size
        c = char
        if c == "'"
          take(1)
          return
        end
        take(c == "\\" ? [2, @text.size - @at].min : 1)
      end
      @open = true
    end

    # After a line a backslash continues: the end of the text, or a line that is code.
    def continued
      if @at == @text.size
        @open = true
        return
      end
      ends = @text.index("\n", @at) || @text.size
      following = @text[@at...ends].strip
      if following.empty? || following.start_with?("#")
        raise Refused, "a comment or a blank line after a line a backslash continues"
      end
    end

    def single
      ends = @text.index("'", @at + 1)
      if ends.nil?
        @open = true
        take(@text.size - @at)
      else
        take(ends + 1 - @at)
      end
    end

    def double(part)
      take(1)
      while @at < @text.size
        c = char
        if c == '"'
          take(1)
          return
        end
        in_quotes(c, part)
      end
      @open = true
    end

    def parameter(part)
      take(2)
      while @at < @text.size
        c = char
        if c == "}"
          take(1)
          return
        end
        if c == "'"
          single
        elsif c == '"'
          double(part)
        else
          in_quotes(c, part)
        end
      end
      @open = true
    end

    # Reads what starts at <c> in double quotes or in a parameter's braces, into <part>.
    def in_quotes(c, part)
      if c == "\\"
        if @text[@at, 2] == "\\\n"
          @at += 2
        else
          take([2, @text.size - @at].min)
        end
      elsif c == "`"
        raise Refused, "a command substituted between backquotes"
      elsif @text[@at, 2] == "$("
        take(2)
        group(true, part)
      elsif @text[@at, 2] == "${"
        parameter(part)
      else
        take(1)
      end
    end

    def document
      opens = @at
      take(2)
      raise Refused, "a here document opened with <<-" if char == "-"

      word = WORD.match(@text, @at)
      raise Refused, "a here document whose word is not a name" if word.nil?

      @documents << { at: opens, word: word[2], quoted: !word[1].empty? }
      take(word.end(0) - @at)
    end

    def take(count)
      @code << @text[@at, count]
      @at += count
    end
  end
end
