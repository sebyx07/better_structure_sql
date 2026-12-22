# frozen_string_literal: true

module SchemaFuzzer
  # Every random decision of a schema: same seed, same schema
  class Dice
    # Fragments that break naive quoting, splitting or formatting of SQL
    HOSTILE = [
      '"', "'", ' ', '  ', '.', ',', ';', '--', '/*', '*/', '$$', '$1', '%', '%s', '%%', '\\', '\\n', '\\0', "\n", "\t", '(', ')',
      '[]', '{', '}', "\#{x}", '::text', ' = ANY (ARRAY[', '@', '?', ':a', '&', '|', '=', '<>', '`', '~', '!', "''", '""', "\u00a0", "\u200b"
    ].freeze
    WORDS = %w[orders users Items item_id Name CamelCase status total a b x9 created_at public main id sqlite3cache].freeze
    RESERVED = %w[
      select table order group user primary constraint default from where check references all end begin null true
      column index view function trigger values current_date session_user
    ].freeze
    # Types and functions of PostgreSQL: one of the same name in public must stay apart
    BUILTIN = %w[point path interval name date text money lower length count now].freeze
    UNICODE = ['naïve', 'таблица', '表', '😀', 'İstanbul', 'ß', "e\u0301", 'Ωmega'].freeze
    # Text a formatter may take for the layout of the dump
    LAYOUT = ["\n\n\n", " \n", "\t\n", "\n-- Tables\n", "\r\n", "it's", "\nEND;\n", "';\n"].freeze
    MAX_IDENTIFIER_BYTES = 63

    # @param fold_case [Boolean] Whether names that differ only in case are the same name (SQLite)
    def initialize(seed, fold_case: false)
      @random = Random.new(seed)
      @fold_case = fold_case
      @taken = Hash.new { |hash, scope| hash[scope] = Set.new }
    end

    # A random element, nil when there is none
    def pick(list) = list.empty? ? nil : list[@random.rand(list.size)]

    def chance(percent) = @random.rand(100) < percent

    def between(low, high) = @random.rand(low..high)

    # low..high distinct elements in random order
    def some(list, low, high) = list.sample(between(low, high), random: @random)

    # An identifier no other object of the scope has
    def name(scope)
      loop do
        candidate = fit(identifier)
        return candidate if @taken[scope].add?(@fold_case ? candidate.downcase : candidate)
      end
    end

    # Free text for comments, literals and labels
    def text
      return '' if chance(5)

      Array.new(between(1, 4)) { pick(pick([WORDS, HOSTILE, HOSTILE, RESERVED, UNICODE, LAYOUT])) }.join
    end

    private

    def identifier
      case between(1, 100)
      when 1..45 then "#{pick(WORDS)}_#{between(1, 99)}"
      when 46..52 then pick(RESERVED)
      when 53..54 then pick(BUILTIN)
      when 55..60 then pick(UNICODE) + between(1, 9).to_s
      when 61..66 then "#{between(0, 99)}#{pick(WORDS)}"
      # Names equal in their first bytes: whatever derives a name from them must not collide
      when 67..74 then ('long_' * 12) + between(100, 999).to_s
      when 75..78 then ('é' * 31) + pick(%w[a b c])
      else [pick(WORDS), pick(HOSTILE), pick(WORDS + HOSTILE)].join
      end
    end

    def fit(identifier) = identifier.byteslice(0, MAX_IDENTIFIER_BYTES).scrub('')
  end
end
