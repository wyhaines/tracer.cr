require "./spec_helper"

describe "Tracer call counter" do
  it "advances only for wrappers that read it" do
    probe = CallCounterProbe.new
    before = Tracer::METHOD_COUNTER.get
    3.times { probe.uncounted.should eq 2 }
    Tracer::METHOD_COUNTER.get.should eq before

    3.times { probe.counted.should eq 1 }
    Tracer::METHOD_COUNTER.get.should eq before + 3
  end

  it "gives every call a distinct value across concurrent callers" do
    probe = CallCounterProbe.new
    workers = 8
    calls = 2_000
    already = CallCounterProbe.seen.size
    done = Channel(Nil).new(workers)
    {% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 || flag?(:execution_context) %}
      parallel = Fiber::ExecutionContext::Parallel.new("tracer-counter-spec", 4)
    {% end %}
    workers.times do
      worker = -> do
        calls.times { probe.counted }
        done.send(nil)
      end
      {% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 || flag?(:execution_context) %}
        parallel.spawn { worker.call }
      {% else %}
        spawn { worker.call }
      {% end %}
    end
    workers.times { done.receive }

    values = CallCounterProbe.seen[already..]
    values.size.should eq workers * calls
    values.uniq.size.should eq values.size
  end

  it "loses no increments under parallel callers" do
    probe = CallCounterProbe.new
    workers = 8
    calls = 50_000
    before = Tracer::METHOD_COUNTER.get
    done = Channel(Nil).new(workers)
    {% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 || flag?(:execution_context) %}
      parallel = Fiber::ExecutionContext::Parallel.new("tracer-counter-hot-spec", 4)
    {% end %}
    workers.times do
      worker = -> do
        calls.times { probe.hot }
        done.send(nil)
      end
      {% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 || flag?(:execution_context) %}
        parallel.spawn { worker.call }
      {% else %}
        spawn { worker.call }
      {% end %}
    end
    workers.times { done.receive }

    (Tracer::METHOD_COUNTER.get - before).should eq (workers * calls).to_u64
  end
end
