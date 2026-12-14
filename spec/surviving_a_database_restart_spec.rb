# frozen_string_literal: true

require_relative 'spec_helper'

# TECTONIC-6: Postgres was restarted underneath the app, and the requests that followed were
# handed pooled connections the server had already closed. lib/tectonic/db.rb now checks a
# connection that has sat idle as it leaves the pool, and replaces a dead one.
module SeverConnection
  # Terminates this thread's pooled connection from a second connection on another thread,
  # which is what a restart does to every connection at once. It is held while that happens
  # so the other thread cannot be handed the same connection and terminate itself.
  def sever_this_threads_connection
    DB.synchronize do |connection|
      pid = connection.backend_pid
      Thread.new { DB.get(Sequel.function(:pg_terminate_backend, pid)) }.join
      pid
    end
  end
end

describe 'a connection the server has closed' do
  include SeverConnection

  # Past the one-second validation timeout, the way any connection is after it sits idle in
  # the pool between requests. The sleep is the real thing rather than a stubbed clock,
  # because Sequel reads its own monotonic timer.
  it 'is replaced before a query runs on it' do
    severed = sever_this_threads_connection
    sleep 1.1

    assert_equal 1, DB.get(1)
    refute_equal severed, DB.synchronize(&:backend_pid)
  end

  # The other half of the trade: a connection that has just been used isn't checked, so
  # back-to-back queries cost no extra round trip.
  it 'is not checked again on the next query in the same breath' do
    statements = StringIO.new
    logger = Logger.new(statements)
    DB.get(1)
    DB.loggers << logger
    begin
      DB.get(1)
      DB.get(1)
    ensure
      DB.loggers.delete(logger)
    end

    refute_includes statements.string, 'SELECT NULL'
  end
end

