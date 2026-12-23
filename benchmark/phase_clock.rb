# frozen_string_literal: true

# Splits a run into phases: elapsed time, CPU time of this process, queries and allocated
# objects of each. Elapsed minus CPU time is what a phase waited for the database or the disk.
#
# Every moment belongs to exactly one phase, the innermost one running, so the phases
# of a run always add up to its total.
class PhaseClock
  Cost = Struct.new(:seconds, :cpu, :queries, :objects) do
    # @return [Cost] Both costs together
    def +(other) = self.class.new(*zip(other).map(&:sum))

    # @return [Cost] What was added since the other reading
    def -(other) = self.class.new(*zip(other).map { |now, before| now - before })
  end

  NOTHING = Cost.new(0.0, 0.0, 0, 0).freeze

  attr_reader :phases

  def initialize
    @queries = 0
    @running = []
    ActiveSupport::Notifications.subscribe('sql.active_record') { @queries += 1 }
    reset
  end

  # Forgets the phases of the previous run
  def reset
    @phases = Hash.new(NOTHING)
    @mark = now
  end

  # @return [Cost] Sum of all phases
  def total = phases.values.sum(NOTHING)

  # Charges the block to a phase
  #
  # @param phase [Symbol] Name of the phase
  # @return [Object] Result of the block
  def measure(phase)
    charge
    @running.push(phase)
    yield
  ensure
    charge
    @running.pop
  end

  # Charges every call of the given methods to a phase
  #
  # @param owner [Class] Class whose instances are watched
  # @param methods [Array<Symbol>] Methods of that class
  # @param phase [Symbol, nil] Name of the phase (nil: the name of each method)
  def watch(owner, *methods, phase: nil)
    clock = self
    owner.prepend(Module.new do
      methods.each do |method|
        define_method(method) { |*args, **options, &block| clock.measure(phase || method) { super(*args, **options, &block) } }
      end
    end)
  end

  private

  # Books what happened since the last call to the phase that was running
  def charge
    current = now
    @phases[@running.last] += current - @mark if @running.any?
    @mark = current
  end

  def now
    Cost.new(Process.clock_gettime(Process::CLOCK_MONOTONIC), Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID),
             @queries, GC.stat(:total_allocated_objects))
  end
end
