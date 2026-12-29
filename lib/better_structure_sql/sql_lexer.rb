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

    LINE_COMMENT = { postgresql: /--/, mysql: /#|--(?=\s|\z)/, sqlite: /--/ }.freeze

    # For PostgreSQL a carriage return ends the line as well
    REST_OF_LINE = { postgresql: /[^\r\n]*/, mysql: /.*/, sqlite: /.*/ }.freeze

    # What may stand between two keywords
    BLANK = LINE_COMMENT.to_h { |dialect, sign| [dialect, %r{(?>(?:\s|#{sign}#{REST_OF_LINE.fetch(dialect)}|/\*(?m:.*?)\*/)+)}] }.freeze
    private_constant :LINE_COMMENT, :REST_OF_LINE, :BLANK

    gap = BLANK.fetch(:mysql)

    # An END right after an operator, or a word that wants a value, is a name
    AFTER_VALUE = /(?<![-+*%=<>(,]|[-+*%=<>(,]\x20|(?:CASE|WHEN|THEN|ELSE)\x20)/i
    private_constant :AFTER_VALUE

    # Keywords that open or close a block of statements, or tell where the next statement starts. Some are valid
    # names as well (BEGIN, END), or have another meaning in an expression (REPEAT(), FOR): see #skip_body_keyword
    BODY_KEYWORDS = {
      postgresql: /BEGIN#{BLANK[:postgresql]}ATOMIC|CASE|END/,
      mysql: /
        BEGIN(?:#{gap}NOT#{gap}ATOMIC)? | #{AFTER_VALUE}END(?:#{gap}(?:IF|CASE|LOOP|WHILE|REPEAT|FOR))? |
        CASE | WHEN | ELSEIF | THEN | ELSE | DO | LOOP | WHILE | REPEAT | FOR | HANDLER#{gap}FOR
      /x,
      sqlite: /BEGIN|CASE|END/
    }.freeze

    # A name as MySQL reads it
    NAME = /(?:`[^`]*`|"[^"]*")+|[\w$\x80-\xFF]+/n

    # What a handler is for, up to its statement
    HANDLER_CONDITIONS = /
      (?<condition>#{gap}?(?:SQLSTATE#{gap}?(?:VALUE#{gap}?)?(?:'[^']*'|"[^"]*")|NOT#{gap}FOUND|#{NAME}))
      (?:#{gap}?,\g<condition>)*
    /inx

    # The name of a new object, after its kind
    OBJECT_NAME = /
      #{gap}(?:IF#{gap}NOT#{gap}EXISTS#{gap})?#{NAME}(?:#{gap}?\.#{gap}?#{NAME})?
    /inx

    # What a MySQL body follows: the header of a trigger or an event, or what it starts with: a statement. Statements
    # missing here do no harm, unless a name like "begin" follows. A type may be a SET('a') CHARACTER SET utf8mb4
    BODY_START = {
      'TRIGGER' => /FOR#{gap}EACH#{gap}ROW(?:#{gap}(?:FOLLOWS|PRECEDES)#{gap}#{NAME})?/,
      'EVENT' => /DO/,
      'ORACLE' => /BEGIN/,
      'ROUTINE' => /
        AS(?=#{gap}\$[^$\s]*\$) | CHAR(?:ACTER)?#{gap}SET | SET(?!#{gap}?\() |
        BEGIN | CASE | IF | LOOP | WHILE | REPEAT | FOR | ALTER | CALL | CREATE | DELETE | DESC(?:RIBE)? | DO | DROP | EXECUTE | EXPLAIN |
        GRANT | INSERT | KILL | PREPARE | RENAME | REPLACE | RETURN | REVOKE | SELECT | SHOW | SIGNAL | TABLE | TRUNCATE | UPDATE |
        VALUES | WITH | XA
      /x
    }.freeze

    # @return [Regexp] The tokens of the dialect, parentheses, the ":" after a label and the keywords
    def self.body_tokens(dialect, keywords)
      /#{TOKENS.fetch(dialect)}|[()]|:(?!=)|(?<![\w.@$\x80-\xFF])(?:#{keywords.source})(?![\w$\x80-\xFF])/inx
    end
    private_class_method :body_tokens

    BODY_TOKENS = BODY_KEYWORDS.to_h { |dialect, keywords| [dialect, body_tokens(dialect, keywords)] }.freeze
    HEADER_TOKENS = BODY_START.transform_values { |keywords| body_tokens(:mysql, keywords) }.freeze
    private_constant :NAME, :HANDLER_CONDITIONS, :OBJECT_NAME, :BODY_START, :HEADER_TOKENS

    # Statements that can hold a body (a RULE holds its statements in parentheses)
    BODY_STATEMENT = BLANK.transform_values do |blank|
      /
        (?:CREATE|ALTER)
        (?:#{blank}(?:OR\s+REPLACE|TEMP|TEMPORARY|AGGREGATE|DEFINER\s*=\s*(?:`[^`]*`|'[^']*'|[^\s`'])+))*
        #{blank}(?:PROCEDURE|FUNCTION|TRIGGER|EVENT|RULE|LIBRARY)\b
        | BEGIN\s+NOT\s+ATOMIC\b
      /imx
    end.freeze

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

    # Between two parts of one PostgreSQL string, up to the quote that opens the second: 'a' <line break> 'b'
    STRING_CONTINUATION = /(?>(?:[ \t\f\v]|--[^\r\n]*)*)[\r\n](?>(?:\s|--[^\r\n]*[\r\n])*)'/n
    private_constant :STRING_CONTINUATION

    # Lines pg_dump writes around a dump, for psql only
    RESTRICT = /\\(?:un)?restrict[ \t].*/n
    private_constant :RESTRICT

    BYTE_ORDER_MARK = /\xEF\xBB\xBF/n
    private_constant :BYTE_ORDER_MARK

    # @return [String] The sql_mode the text leaves behind, for the text that comes after it
    attr_reader :sql_mode

    # @return [String, nil] The sign that opens the string, quoted name or comment the text ends inside of
    attr_reader :unclosed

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
      @unclosed = nil
      @no_mode_restored = @dialect != :mysql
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

    # @return [Array<Range>] Where strings, quoted names (but the one of a MySQL routine), comments and dollar-quoted
    #   bodies stand, in bytes
    def quoted
      @quoted = []
      fragments
      @quoted
    ensure
      @quoted = nil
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
      @scanner.skip(PLAIN_TEXT.fetch(@dialect)) unless @quoted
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

    # Whitespace, comments, empty statements and lines for the client: DELIMITER of mysql, \restrict of psql
    def skip_gap
      loop do
        skip_blank
        next if @scanner.skip(/;+/) || @scanner.skip(BYTE_ORDER_MARK) || (@dialect == :postgresql && @scanner.skip(RESTRICT))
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
      token = @scanner.scan(LINE_COMMENT.fetch(@dialect)) || @scanner.scan(%r{/\*})
      return token if token.nil? || skip_quoted(token)

      @scanner.pos = start
      nil
    end

    def skip_statement
      if @delimiter != ';'
        skip_delimited_statement
      elsif skip_oracle_object
        nil # moved past the whole object
      elsif @scanner.match?(BODY_STATEMENT.fetch(@dialect))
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

    # Each search reads on to the next statement that restores the sql_mode. When there is none, it is the last one
    def skip_oracle_object
      return if @no_mode_restored || !(@scanner.match?(PACKAGE) || (oracle? && @scanner.match?(/CREATE\b/i)))

      length = @scanner.skip(ORACLE_OBJECT)
      @no_mode_restored = length.nil?
      length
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

    # @return [Boolean] Whether it ends before the text does
    def skip_quoted(opener)
      start = @scanner.pos - opener.bytesize
      closed =
        case opener
        when "'", '"' then skip_string(opener)
        when '`' then skip_to(/`/)
        when '[' then skip_to(/\]/)
        when '--', '#' then @scanner.skip(REST_OF_LINE.fetch(@dialect))
        when '/*' then skip_block_comment
        else skip_dollar_quoted(opener)
        end
      @unclosed = opener unless closed
      @quoted&.push(start...@scanner.pos)
      !closed.nil?
    end

    def skip_string(quote)
      return skip_to(quote == "'" ? /'/ : /"/) unless backslash_escapes?(quote)

      closed = skip_to(ESCAPED_STRINGS.fetch(quote))
      closed = skip_to(ESCAPED_STRINGS.fetch(quote)) while closed && @dialect == :postgresql && @scanner.skip(STRING_CONTINUATION)
      closed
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
      return @scanner.pos = closing + tag.bytesize if closing

      @scanner.terminate
      nil
    end

    def skip_block_comment
      return skip_conditional_comment if @dialect == :mysql && @scanner.skip(/M?!/)
      return skip_to(%r{\*/}) unless @dialect == :postgresql

      # PostgreSQL comments nest
      depth = 1
      while depth.positive? && (token = skip_to(%r{/\*|\*/}))
        depth += token == '/*' ? 1 : -1
      end
      token
    end

    # The code inside may hold strings and comments with a "*/" of their own
    def skip_conditional_comment
      while (token = skip_to(%r{\*/|#{TOKENS[:mysql]}}o)) && token != '*/'
        skip_quoted(token) unless token == ';'
      end
      token
    end

    # A ";" ends the statement only outside parentheses and blocks
    def skip_statement_with_body
      @blocks = []
      @parentheses = 0
      # Position where a statement of the body starts
      @statement_start = nil
      skip_header if @dialect == :mysql

      while (token = next_body_token(BODY_TOKENS.fetch(@dialect)))
        case token
        when ';'
          break if @blocks.empty? && @parentheses.zero?

          mark_statement_start
        when ':' then mark_statement_start
        else skip_body_keyword(token.upcase, @scanner.pos - token.bytesize)
        end
      end
    end

    # Moves right after the next keyword, ";" or ":", past quoted text, and counts the parentheses on the way
    def next_body_token(tokens)
      while (token = skip_to(tokens))
        case token
        when '(' then @parentheses += 1
        when ')' then @parentheses -= 1
        when /\A[a-z:;]/i then return token
        else skip_quoted(token)
        end
      end
    end

    # Moves to the first statement of a MySQL body, or to the ";" of a statement without a body
    def skip_header
      return mark_statement_start if @scanner.match?(/BEGIN/i) # NOT ATOMIC

      @scanner.skip(BODY_STATEMENT.fetch(:mysql))
      kind = @scanner.matched[/\w+\z/].upcase
      routine = !BODY_START.key?(kind)
      kind = oracle? ? 'ORACLE' : 'ROUTINE' if routine
      @scanner.skip(OBJECT_NAME)

      while (token = next_body_token(HEADER_TOKENS.fetch(kind)))
        next if @parentheses.positive? || token.match?(/\A(?::|CHAR)/i)
        next skip_foreign_body if token.match?(/\AAS/i)

        @scanner.pos -= token.bytesize if routine || token == ';'
        return mark_statement_start
      end
    end

    # The body of a MySQL routine in another language: AS $$ ... $$. Elsewhere $$ is a name
    def skip_foreign_body
      skip_blank
      skip_quoted(@scanner.scan(/\$[^$]*\$/))
    end

    def mark_statement_start
      skip_blank
      @statement_start = @scanner.pos
    end

    # A word that may also be a name or a part of an expression counts where a statement starts, which no name or
    # expression does. An expression has a CASE with WHEN, THEN, ELSE and END as well: a value follows them, not a
    # statement. Its place in @blocks is the depth of parentheses it stands in: in deeper ones its END cannot be
    def skip_body_keyword(keyword, position)
      starts_statement = position == @statement_start

      case keyword
      when /\ABEGIN/ then open_block if @dialect == :mysql ? starts_statement : @blocks.empty? && @parentheses.zero?
      when /\AEND/ then @blocks.pop if starts_statement || @blocks.last == @parentheses || keyword.end_with?('REPEAT')
      when 'CASE' then @blocks << (starts_statement ? :case_statement : @parentheses)
      when 'WHEN' then skip_when(starts_statement)
      when 'ELSEIF' then @blocks << :condition
      when 'THEN' then skip_then
      when 'ELSE' then mark_statement_start if starts_statement
      when 'DO' then mark_statement_start unless starts_statement
      when 'WHILE' then @blocks << :block # its DO is still to come
      when 'LOOP' then open_block
      when /\AHANDLER/
        @scanner.skip(HANDLER_CONDITIONS)
        mark_statement_start
      else open_block if starts_statement # REPEAT, FOR
      end
    end

    def open_block
      @blocks << :block
      mark_statement_start
    end

    # In a CASE statement the first WHEN comes after what it compares, the others where a statement starts
    def skip_when(starts_statement)
      first = @blocks.last == :case_statement
      @blocks[-1] = :block if first
      @blocks << (first || starts_statement ? :condition : :value_condition)
    end

    # A THEN that no WHEN or ELSEIF waits for makes an IF statement, unlike the IF() function and IF EXISTS
    def skip_then
      case @blocks.last
      when :value_condition then @blocks.pop
      when :condition
        @blocks.pop
        mark_statement_start
      else open_block
      end
    end
  end
end
