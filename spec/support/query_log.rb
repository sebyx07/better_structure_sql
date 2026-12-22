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
end
