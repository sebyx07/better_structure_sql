# frozen_string_literal: true

module BetterStructureSql
  # ActiveSupport::Notifications events, so a host app can log or measure what the gem does
  #
  # | Event                         | Payload |
  # |-------------------------------|---------|
  # | `dump.better_structure_sql`   | `:output_path`, `:layout` (`:single_file`, `:chunked` or `:per_object`), `:objects` (statements per section, `{ tables: 12, indexes: 30 }`), `:file_count` |
  # | `load.better_structure_sql`   | `:path` (absolute file or directory), `:file_count` and `:statement_count` (not for a `.rb` schema) |
  # | `store.better_structure_sql`  | `:output_path`, `:stored` (false when the schema did not change), `:version_id`, `:content_hash` |
  #
  # A failed operation adds Rails' usual `:exception` and `:exception_object` and leaves
  # out the keys it did not get to.
  #
  # @example
  #   ActiveSupport::Notifications.subscribe('dump.better_structure_sql') do |event|
  #     Rails.logger.info("Schema dump: #{event.duration.round} ms, #{event.payload[:objects]}")
  #   end
  module Instrumentation
    # @param operation [Symbol] :dump, :load or :store
    # @param payload [Hash] What is known before the operation starts
    # @yieldparam payload [Hash] The same hash, to add what the operation finds out
    # @return [Object] Result of the block
    def self.instrument(operation, payload, &)
      ActiveSupport::Notifications.instrument("#{operation}.better_structure_sql", payload, &)
    end
  end
end
