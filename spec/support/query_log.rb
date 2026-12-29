# frozen_string_literal: true

# The queries of one connection. A subscriber of sql.active_record hears those of every connection
# in the process, and Rails opens some in the background.
module QueryLog
  # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter]
  # @yield Code whose queries to record
  # @return [Array<String>] SQL of each query on the connection
  def self.record(connection, &)
    queries = []
    subscriber = ->(*, payload) { queries << payload[:sql] if payload[:connection].equal?(connection) }
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record', &)
    queries
  end

  # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] PostgreSQL
  # @param query [String]
  # @return [Numeric] Rows that all steps of the query read, also those they drop, in all their repetitions
  def self.rows_read(connection, query)
    nodes = [JSON.parse(connection.select_value("EXPLAIN (ANALYZE, FORMAT JSON) #{query}")).first.fetch('Plan')]
    # Grows while it is iterated
    nodes.each { |node| nodes.concat(node.fetch('Plans', [])) }
    nodes.sum { |node| node.fetch('Actual Loops') * node.values_at('Actual Rows', 'Rows Removed by Filter', 'Rows Removed by Join Filter', 'Rows Removed by Index Recheck').compact.sum }
  end
end
