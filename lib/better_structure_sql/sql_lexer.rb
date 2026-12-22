# frozen_string_literal: true

require 'strscan'

module BetterStructureSql
  # Splits SQL text into statements, aware of everything a ";" can hide in:
  # strings, quoted identifiers, comments, dollar quoting and routine bodies.
  #
  # A single pass over the bytes: the scanner jumps from one significant token
  # to the next. Only statements that can hold a body (CREATE FUNCTION, TRIGGER,
  # ...) are scanned for keywords as well.
  #
  # Plain Ruby only, no ActiveSupport methods (blank?, squish, ...): this file is
  # also loaded without Rails or ActiveRecord.
  class SqlLexer
    # One statement: its text including the ";" and the 1-based line it starts on
    Statement = Data.define(:text, :line)

    # What can hide or end a statement, by dialect. Doubled quotes need no case: 'it''s' reads as two adjacent strings
    TOKENS = {
      postgresql: %r{[;'"]|--|/\*|(?<![\w$\x80-\xFF])\$(?:[A-Za-z_\x80-\xFF][\w\x80-\xFF]*)?\$}n,
      mysql: %r{[;'"`#]|--(?=\s|\z)|/\*},
      sqlite: %r{[;'"`\[]|--|/\*}
    }.freeze

    # Text without a token, and quoted text without anything special in it: most of a dump. Taking it in one match
    # is only an optimization, more than twice as fast. The limit bounds the memory the match needs.
    QUOTED_TEXT = /"[^"\\]*"|(?<![eE])'[^'\\]*'/
    PLAIN_TEXT = {
      postgresql: %r{(?>(?:[^;'"$/-]+|#{QUOTED_TEXT}){0,1000})}n,
      mysql: %r{(?>(?:[^;'"`#/-]+|`[^`]*`|#{QUOTED_TEXT}){0,1000})}n,
      sqlite: %r{(?>(?:[^;'"`\[/-]+|`[^`]*`|#{QUOTED_TEXT}){0,1000})}n
    }.freeze
    private_constant :QUOTED_TEXT, :PLAIN_TEXT

    # What may stand between two keywords
    BLANK = %r{(?>(?:\s|--[^\n]*|/\*(?m:.*?)\*/)+)}
    private_constant :BLANK

    # Keywords that open or close a block of statements, or tell where the next statement starts.
    # BEGIN and END are valid column names in MySQL and SQLite, hence the position checks in #skip_body_keyword.
    BODY_KEYWORDS = {
      postgresql: /BEGIN#{BLANK}ATOMIC|CASE|END/,
      mysql: /
        BEGIN(?!\s*[,;=<>]) | RETURN | SELECT | END(?:#{BLANK}(?:IF|CASE|LOOP|WHILE|REPEAT|FOR))? | CASE | WHEN | ELSEIF | THEN |
        ELSE | DO | LOOP | WHILE | REPEAT(?!\s*\() | FOR\s+\S+\s+IN | HANDLER
      /x,
      sqlite: /BEGIN|CASE|END/
    }.freeze

    BODY_TOKENS = BODY_KEYWORDS.to_h do |dialect, keywords|
      [dialect, /#{TOKENS.fetch(dialect)}|[()]|:(?!=)|(?<![\w.@$])(?:#{keywords.source})(?![\w$])/inx]
    end.freeze

    # Statements that can hold a body (a RULE holds its statements in parentheses)
    BODY_STATEMENT = /
      (?:CREATE|ALTER)
      (?:#{BLANK}(?:OR\s+REPLACE|TEMP|TEMPORARY|AGGREGATE|DEFINER\s*=\s*(?:`[^`]*`|'[^']*'|[^\s`'])+))*
      #{BLANK}(?:PROCEDURE|FUNCTION|TRIGGER|EVENT|RULE)\b
      | BEGIN\s+NOT\s+ATOMIC\b
    /imx

    # The rest of a string with backslash escapes, by its quote
    ESCAPED_STRINGS = {
      "'" => /(?:[^'\\]+|\\.|'')*+'/mn,
      '"' => /(?:[^"\\]+|\\.|"")*+"/mn
    }.freeze

    # The value a MySQL statement gives to sql_mode, which decides what a backslash means from there on. @sql_mode
    # is a variable of the user
    SQL_MODE_ASSIGNMENT = %r{\A(?:/\*!\d*\s*)?SET\b.*(?<!(?<!@)@)\bsql_mode\s*:?=\s*('[^']*'|[^\s,;]+)}im

    # The variable a statement keeps the current sql_mode in, to set it again later
    SAVED_SQL_MODE = %r{\A(?:/\*!\d*\s*)?SET\b.*?(@\w+)\s*:?=\s*@@(?:SESSION\.)?sql_mode\b}im

    # MariaDB's packages and Oracle mode have a block syntax of their own. A dump sets the sql_mode
    # for each such object and restores it right after, which tells where the object ends.
    ORACLE_OBJECT = /CREATE\b.*?;(?=\s*^SET\b[^;\n]*\bsql_mode = @saved_sql_mode\b)/im
    PACKAGE = /CREATE\s+(?:OR\s+REPLACE\s+)?PACKAGE\b/i

    # Position right after the opening quote of a PostgreSQL E'...' string
    AFTER_ESCAPE_PREFIX = /(?<=[eE]')(?<![\w$\x80-\xFF][eE]')/n

    # @return [String] The sql_mode the text leaves behind, for the text that comes after it
    attr_reader :sql_mode

    # @param sql [String] SQL text
    # @param dialect [Symbol] :postgresql, :mysql or :sqlite
    # @param sql_mode [String] The MySQL sql_mode the text starts with
    def initialize(sql, dialect: :postgresql, sql_mode: '')
      @sql = sql
      @dialect = dialect
      @tokens = TOKENS.fetch(dialect)
      @initial_sql_mode = sql_mode
    end

    # Splits the text into statements; text holding only comments yields none
    #
    # @return [Array<Statement>] Statements in order, without the comments before them
    def statements
      fragments.filter_map(&:last)
    end

    # Splits the text into statements and what stands between them
    #
    # @return [Array<Array(String, Statement)>] Whitespace and comments before each statement, and the
    #   statement (nil in the last pair)
    def fragments
      # Bytes: positions are cheap and invalid characters do not raise
      @scanner = StringScanner.new(@sql.b, fixed_anchor: true)
      @delimiter = ';'
      @sql_mode = @initial_sql_mode
      @saved_sql_modes = {}
      @line = 1
      result = []

      loop do
        gap = consume { skip_gap }
        return result << [gap, nil] if @scanner.eos?

        line = @line
        text = consume { skip_statement }
        track_sql_mode(text) if @dialect == :mysql
        result << [gap, Statement.new(text: with_semicolon(text), line:)]
      end
    end

    private

    # Runs the block and counts the lines it moved past
    #
    # @return [String] The text the block moved past
    def consume
      start = @scanner.pos
      yield
      length = @scanner.pos - start
      @line += @scanner.string.byteslice(start, length).count("\n")
      @sql.byteslice(start, length)
    end

    def track_sql_mode(statement)
      sql = statement.b
      variable = sql[SAVED_SQL_MODE, 1]
      @saved_sql_modes[variable.upcase] = @sql_mode if variable
      value = sql[SQL_MODE_ASSIGNMENT, 1]&.upcase
      @sql_mode = @saved_sql_modes.fetch(value, value) if value
    end

    # Moves right after the next token that needs a closer look
    def skip_plain_text
      @scanner.skip(PLAIN_TEXT.fetch(@dialect))
      skip_to(@tokens)
    end

    # Moves right after the next match, or to the end of the text
    #
    # @return [String, nil] The match
    def skip_to(pattern)
      return @scanner.matched if @scanner.skip_until(pattern)

      @scanner.terminate
      nil
    end

    # Whitespace, comments, empty statements and the mysql client's DELIMITER lines
    def skip_gap
      loop do
        skip_blank
        next if @scanner.skip(/;+/)
        break unless @dialect == :mysql && @scanner.skip(/DELIMITER[ \t]+(\S+).*/i)

        @delimiter = @scanner[1]
      end
    end

    def skip_blank
      nil while @scanner.skip(/\s+/) || skip_comment
    end

    # A conditional comment (/*! ... */) is code, not a comment. One without an end is given as a
    # statement: the file may be cut off, and SQLite accepts that.
    def skip_comment
      return if @dialect == :mysql && @scanner.match?(%r{/\*M?!})

      start = @scanner.pos
      token = @scanner.scan(@dialect == :mysql ? %r{#|--(?=\s|\z)|/\*} : %r{--|/\*})
      return token if token.nil? || skip_quoted(token)

      @scanner.pos = start
      nil
    end

    def skip_statement
      if @delimiter != ';'
        skip_delimited_statement
      elsif (oracle? || @scanner.match?(PACKAGE)) && @scanner.skip(ORACLE_OBJECT)
        nil # moved past the whole object
      elsif @scanner.match?(BODY_STATEMENT)
        skip_statement_with_body
      else
        while (token = skip_plain_text) && token != ';'
          skip_quoted(token)
        end
      end
      trim_unterminated_statement if @scanner.eos?
    end

    def oracle?
      @sql_mode.include?('ORACLE')
    end

    # After a DELIMITER line only that delimiter ends a statement, whatever the body holds
    def skip_delimited_statement
      tokens = Regexp.union(@delimiter, @tokens)
      while (token = skip_to(tokens)) && token != @delimiter
        skip_quoted(token) unless token == ';'
      end
    end

    # The last statement may lack its ";": leave the whitespace after it to the next gap
    def trim_unterminated_statement
      @scanner.pos -= 1 while @scanner.string.getbyte(@scanner.pos - 1)&.chr&.match?(/\s/)
    end

    def with_semicolon(text)
      return text if @delimiter == ';'

      "#{text.delete_suffix(@delimiter).rstrip.delete_suffix(';')};"
    end

    def skip_quoted(opener)
      case opener
      when "'", '"' then skip_string(opener)
      when '`' then skip_to(/`/)
      when '[' then skip_to(/\]/)
      when '--', '#' then @scanner.skip(/.*/)
      when '/*' then skip_block_comment
      else skip_dollar_quoted(opener)
      end
    end

    def skip_string(quote)
      if backslash_escapes?(quote)
        skip_to(ESCAPED_STRINGS.fetch(quote))
      else
        skip_to(quote == "'" ? /'/ : /"/)
      end
    end

    # "..." is a string in MySQL, unless the sql_mode says otherwise, and an identifier elsewhere
    def backslash_escapes?(quote)
      case @dialect
      when :postgresql then quote == "'" && @scanner.match?(AFTER_ESCAPE_PREFIX)
      when :mysql then !@sql_mode.match?(quote == "'" ? /NO_BACKSLASH_ESCAPES/ : /NO_BACKSLASH_ESCAPES|ANSI_QUOTES/)
      end
    end

    def skip_dollar_quoted(tag)
      closing = @scanner.string.byteindex(tag, @scanner.pos)
      closing ? @scanner.pos = closing + tag.bytesize : @scanner.terminate
    end

    def skip_block_comment
      return skip_conditional_comment if @dialect == :mysql && @scanner.skip(/M?!/)
      return skip_to(%r{\*/}) unless @dialect == :postgresql

      # PostgreSQL comments nest
      depth = 1
      while depth.positive? && (token = skip_to(%r{/\*|\*/}))
        depth += token == '/*' ? 1 : -1
      end
      depth.zero?
    end

    # The code inside may hold strings and comments with a "*/" of their own
    def skip_conditional_comment
      while (token = skip_to(%r{\*/|#{TOKENS[:mysql]}}o)) && token != '*/'
        skip_quoted(token) unless token == ';'
      end
    end

    # A ";" ends the statement only outside parentheses and blocks
    def skip_statement_with_body
      @blocks = []
      @parentheses = 0
      # Position where a statement of the body starts
      @statement_start = nil
      # Whether the routine's (or a handler's) BEGIN is still to come
      @expects_begin = true

      while (token = skip_to(BODY_TOKENS.fetch(@dialect)))
        case token
        when ';'
          break if @blocks.empty? && @parentheses.zero?

          end_body_statement
        when '(' then @parentheses += 1
        when ')' then @parentheses -= 1
        when ':' then mark_statement_start
        when /\A[a-z]/i then skip_body_keyword(token.upcase, @scanner.pos - token.bytesize)
        else skip_quoted(token)
        end
      end
    end

    def end_body_statement
      # A CASE with statements inside is a block: from here only an END in statement position closes it
      @blocks[-1] = :block if @blocks.last == :case
      @expects_begin = false
      mark_statement_start
    end

    def mark_statement_start
      skip_blank
      @statement_start = @scanner.pos
    end

    # Only THEN tells an IF statement from the IF() function and IF EXISTS: it opens the block
    # unless a WHEN or ELSEIF is waiting for it
    def skip_body_keyword(keyword, position)
      case keyword
      when /\ABEGIN/ then open_begin_block(position)
      when /\AEND/ then close_block(position, keyword)
      when 'CASE' then @blocks << :case
      when 'WHEN', 'ELSEIF' then @blocks << :condition
      when 'THEN'
        @blocks.last == :condition ? @blocks.pop : @blocks << :block
        mark_statement_start
      when 'ELSE', 'DO' then mark_statement_start
      when 'HANDLER' then @expects_begin = true
      when 'RETURN', 'SELECT'
        # The body is this one statement, unless Oracle mode says "FUNCTION f RETURN int AS BEGIN"
        @expects_begin &&= oracle? || @parentheses.positive?
      else # LOOP, WHILE, REPEAT, FOR ... IN
        @blocks << :block
        mark_statement_start
      end
    end

    def open_begin_block(position)
      return unless @parentheses.zero? && (@expects_begin || position == @statement_start)

      @blocks << :block
      @expects_begin = false
      mark_statement_start
    end

    # "END" closes a CASE expression anywhere and a block only in statement position; "END IF" and friends always close
    def close_block(position, keyword)
      @blocks.pop if @blocks.last == :case || position == @statement_start || keyword != 'END'
    end
  end
end
