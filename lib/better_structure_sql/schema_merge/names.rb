# frozen_string_literal: true

module BetterStructureSql
  class SchemaMerge
    # Compares names by the words in them
    #
    # A statement that holds the words "users" and "email" may be about the column users.email, however it is
    # quoted. Those are more statements than the ones that are, never less.
    module Names
      # Types known by their own name, without the arguments or the table that {SchemaDiff::ObjectKey} adds
      ROUTINES = %w[function procedure aggregate].freeze
      BARE = ['index', *ROUTINES].freeze
      BARE_NAME = /\A(?:"(?:[^"]|"")*"|[^( "])+/

      # @param text [String]
      # @return [Set<String>]
      def self.words(text) = text.downcase.scan(/[[:word:]$]+/).to_set

      # @param object [SchemaDiff::ObjectKey]
      # @return [String] Its name without the arguments or the table
      def self.bare(object) = object.name[BARE_NAME] || object.name

      # @param object [SchemaDiff::ObjectKey]
      # @return [Set<String>] What a statement holds that is about the object or uses it
      def self.words_of(object)
        words(BARE.include?(object.object_type) ? bare(object) : object.name.sub(' on ', ' '))
      end
    end
  end
end
