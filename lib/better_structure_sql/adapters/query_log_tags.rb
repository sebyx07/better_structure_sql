# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    # Removes the comment that ActiveRecord::QueryLogs appends to every statement: /*application='Blog'*/
    #
    # SQLite and MySQL store it with some of the objects a tagged statement creates. New Rails applications
    # have config.active_record.query_log_tags_enabled in development only, so without this the same schema
    # would dump differently there than on CI.
    #
    # Only what Rails must have written is removed, any other comment belongs to the author of the statement:
    # the comment has the exact form of one of the two formatters, and each of its tags is one of Rails with a
    # value it can have, or one the application has configured.
    module QueryLogTags
      # A value of the :legacy format, which writes it as it is, up to the next tag
      WORD = /(?:(?!,\w+:|\*)\S)+/
      TEXT = %r{(?:(?!,\w+:|/\*|\*/).)+}
      private_constant :WORD, :TEXT

      # The tags of Rails and the values it gives them
      RAILS_TAGS = {
        'application' => /[[:upper:]][[:word:]]*/, 'pid' => /\d+/, 'socket' => TEXT, 'db_host' => WORD, 'database' => TEXT,
        'source_location' => /#{WORD}:\d+(?::in #{TEXT})?/, 'controller' => WORD, 'action' => WORD, 'namespaced_controller' => WORD, 'job' => WORD
      }.freeze

      # A value of the :sqlcommenter format, which encodes it as in a URL
      ENCODED = /'(?:[\w.~-]|%\h\h)*'/
      private_constant :ENCODED

      module_function

      # The statement without a tag comment at its end
      #
      # Removes what Rails has added, the comment and the space before it. Whitespace that was there before stays:
      # some statements are stored with it, and some without.
      #
      # @param sql [String] Stored text of an object
      # @param dialect [Symbol] Dialect of the text, see {SqlLexer}
      # @param sql_mode [String] MySQL sql_mode the text is read in
      # @return [String]
      def strip(sql, dialect:, sql_mode: '')
        start = sql.rindex('/*') if sql.end_with?('*/')
        return sql unless start&.positive? && sql[start - 1] == ' ' && tags?(sql[start..])

        statement = sql[0...(start - 1)]
        # "/* see /*application:Blog*/" is one comment, of the author
        ends_inside_comment?(statement, dialect, sql_mode) ? sql : statement
      end

      # @param comment [String] A comment, with the signs around it
      # @return [Boolean] Whether it holds query log tags and nothing else
      def tags?(comment)
        names = configured_names
        legacy = Regexp.union(RAILS_TAGS.map { |name, value| /#{name}:#{value}/ } + names.map { |name| /#{Regexp.escape(name)}:#{TEXT}/ })
        sqlcommenter = /#{Regexp.union(RAILS_TAGS.keys | names)}=#{ENCODED}/

        [legacy, sqlcommenter].any? { |tag| comment.match?(%r{\A/\*#{tag}(?:,#{tag})*\*/\z}) }
      end

      # Tags of the application, whose values can be anything: those Rails does not have, and those it has with a value
      # of the application, query_log_tags = [{ application: 'My blog' }]. While the option is off, only the
      # configuration of the application knows them.
      #
      # @return [Array<String>]
      def configured_names
        config = Rails.application.config if defined?(Rails.application) && Rails.application
        tags = [*ActiveRecord::QueryLogs.tags, *(config.active_record.query_log_tags if config.respond_to?(:active_record))]
        with_value, names = tags.partition { |tag| tag.is_a?(Hash) }
        names = (names + ActiveRecord::QueryLogs.taggings.keys).map(&:to_s) - RAILS_TAGS.keys

        names | with_value.flat_map(&:keys).map(&:to_s)
      end

      # @return [Boolean] Whether what follows the statement belongs to a comment, or a string, that it opens
      def ends_inside_comment?(statement, dialect, sql_mode)
        lexer = SqlLexer.new(statement, dialect:, sql_mode:)
        lexer.statements
        !lexer.unclosed.nil?
      end
      private_class_method :configured_names, :ends_inside_comment?
    end
  end
end
