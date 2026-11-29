require "./spec_helper"

class SignatureProbe
  getter phases = [] of Symbol

  def exercise
    {combine, combine(4, "item", label: "named", enabled: true), keyword_only(name: "explicit"), identity([2]), overload(3), overload("a")}
  end

  protected def combine(base = 2, *items, label name = "default", **options)
    {base, items, name, options}
  end

  private def keyword_only(*, name = "default")
    name
  end

  private def identity(items : Array(T)) : T forall T
    items.first
  end

  private def overload(value : Int32) : Int32
    value + 1
  end

  private def overload(value : String) : String
    value.upcase
  end

  trace("combine") { @phases << __trace_phase__ }
  trace("keyword_only") { @phases << __trace_phase__ }
  trace("identity") { @phases << __trace_phase__ }
  trace("overload") { @phases << __trace_phase__ }
end

class BlockProbe
  getter phases = [] of Symbol

  def implicit(value = 3, &)
    yield value, "item"
  end

  def typed(value : Int32, *, suffix : String = "!", &transform : Int32, String -> String) : String
    transform.call(value, suffix)
  end

  def manual_implicit(value = 2, &)
    yield value
  end

  def unnamed(& : Int32 -> Int32) : Int32
    yield 2
  end

  # ameba:disable Lint/UnusedBlockArgument
  def typed_yield(&unused : Int32 -> Int32) : Int32
    yield 2
  end

  def either
    :no_block
  end

  def either(&)
    yield
  end

  def manual(value : Int32, & : Int32 -> Int32)
    yield value
  end

  trace("implicit") { @phases << __trace_phase__ }
  trace("typed") { @phases << __trace_phase__ }
  trace("manual_implicit") do
    @phases << __trace_phase__
    around { previous_def }
  end

  def around(&)
    yield
  end

  trace("unnamed") { @phases << __trace_phase__ }
  trace("typed_yield") { @phases << __trace_phase__ }
  trace("either") { @phases << __trace_phase__ }
  trace("manual", block_def: "&block : Int32 -> Int32") do
    previous_def(value) { |arg| block.call(arg) }
  end
end

class WrapperShadowedTarget
  def self.identify
    :original
  end
end

module WrapperReceiverProbe
  module Target
    def self.identify
      :original
    end
  end

  trace("::WrapperReceiverProbe::Target.identify") do
    previous_def
    __trace_method_receiver__
  end

  class WrapperShadowedTarget
    def self.identify
      :shadow
    end
  end

  trace("::WrapperShadowedTarget.identify") do
    previous_def
    __trace_method_receiver__
  end

  module NestedTarget
    def self.identify
      :original
    end
  end

  module Nested
    trace("NestedTarget.identify") do
      previous_def
      __trace_method_receiver__
    end
  end
end

class ManualHookProbe
  getter events = [] of String

  def implicit(value = 5)
    @events << "original #{value}"
    value
  end

  def manual(value)
    value * 2
  end

  def named(value)
    value
  end

  def proc_hook
    :original
  end

  def interpolated
    7
  end

  def failing
    raise "original failure"
  end

  def note(value : String)
    @events << value
  end

  module Qualified
    def self.previous_def
      "qualified call"
    end
  end

  trace("implicit") do
    @events << "previous_def()"
    note(Qualified.previous_def)
    note(/previous_def()/.source)
  end

  trace("manual") do
    result = previous_def()
    result + 1
  end

  add_method_hooks("named") do
    previous_def(value: value + 1)
  end

  trace("proc_hook", -> { note("previous_def") })

  trace("interpolated") do
    text = "#{previous_def}"
    text.to_i + 1
  end

  trace("failing") { @events << __trace_phase__.to_s }
end

describe "Tracer wrapper signatures" do
  it "preserves visibility, splats, named defaults, generic returns and overloads" do
    probe = SignatureProbe.new
    probe.exercise.should eq({ {2, Tuple.new, "default", NamedTuple.new}, {4, {"item"}, "named", {enabled: true}}, "explicit", 2, 4, "A" })
    probe.phases.should eq([:before, :after] * 6)
    {{ SignatureProbe.methods.find { |method| method.name == "combine" }.visibility }}.should eq :protected
    {{ SignatureProbe.methods.find { |method| method.name == "identity" }.visibility }}.should eq :private
  end

  it "forwards implicit yields and runs the after hook on a block break" do
    probe = BlockProbe.new
    probe.implicit { |value, suffix| "#{value} #{suffix}" }.should eq "3 item"
    probe.implicit { break :stopped }.should eq :stopped
    probe.phases.should eq [:before, :after, :before, :after]
  end

  it "forwards the caller block through a nested manual hook" do
    probe = BlockProbe.new
    probe.manual_implicit { |value| value * 3 }.should eq 6
    probe.phases.should eq [:before]
  end

  it "forwards typed captured, unnamed and yielding blocks" do
    probe = BlockProbe.new
    probe.typed(3, suffix: "?") { |value, suffix| "#{value}#{suffix}" }.should eq "3?"
    probe.unnamed { |value| value * 3 }.should eq 6
    probe.typed_yield { |value| value * 4 }.should eq 8
    probe.phases.should eq([:before, :after] * 3)
  end

  it "preserves overloads selected by block presence and an explicit block definition" do
    probe = BlockProbe.new
    probe.either.should eq :no_block
    probe.either { :block }.should eq :block
    probe.manual(3) { |value| value * 2 }.should eq 6
    probe.phases.should eq([:before, :after] * 2)
  end

  it "resolves absolute and enclosing receiver names and records their types" do
    WrapperReceiverProbe::Target.identify.should eq WrapperReceiverProbe::Target
    WrapperReceiverProbe::NestedTarget.identify.should eq WrapperReceiverProbe::NestedTarget
    WrapperShadowedTarget.identify.should eq WrapperShadowedTarget
    WrapperReceiverProbe::WrapperShadowedTarget.identify.should eq :shadow
    Tracer::TRACED_METHODS.should contain({"identify", WrapperReceiverProbe::Target})
    Tracer::TRACED_METHODS_BY_RECEIVER[WrapperReceiverProbe::NestedTarget].should eq({"identify"})
  end

  it "preserves strings and qualified calls that mention previous_def" do
    probe = ManualHookProbe.new
    probe.implicit.should eq 5
    probe.events.should eq ["previous_def()", "qualified call", "previous_def()", "original 5", "previous_def()", "qualified call", "previous_def()"]
    probe.proc_hook.should eq :original
    probe.events.last(2).should eq ["previous_def", "previous_def"]
  end

  it "retains legacy empty-parentheses forwarding in manual hooks" do
    ManualHookProbe.new.manual(4).should eq 9
  end

  it "preserves named arguments in an explicit previous_def call" do
    ManualHookProbe.new.named(value: 3).should eq 4
  end

  it "retains manual delegation inside a string interpolation" do
    ManualHookProbe.new.interpolated.should eq 8
  end

  it "runs the after hook when the original method raises" do
    probe = ManualHookProbe.new
    expect_raises(Exception, "original failure") { probe.failing }
    probe.events.should eq ["before", "after"]
  end
end
