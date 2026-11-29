class CallCounterProbe
  @@seen = [] of UInt128
  @@seen_lock = Mutex.new

  def self.seen
    @@seen_lock.synchronize { @@seen.dup }
  end

  def self.record(value : UInt128)
    @@seen_lock.synchronize { @@seen << value }
  end

  def counted
    1
  end

  def uncounted
    2
  end

  def hot
    3
  end

  trace("counted") do
    CallCounterProbe.record(__trace_method_call_counter__) if __trace_phase__ == :before
  end

  trace("uncounted") { nil }

  trace("hot") { __trace_method_call_counter__ }
end
