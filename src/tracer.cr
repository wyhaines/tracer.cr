require "./tracer/version"

module Tracer
  # Process-wide call count shared by wrappers that use the counter.
  METHOD_COUNTER = Atomic(UInt64).new(0_u64)

  # Compile-time registry of traced `{method_name, receiver_name}` pairs.
  TRACED_METHOD_NAMES = {} of Tuple(String, String) => Bool

  macro finished
    {%
      traced_methods = [] of Nil
      traced_methods_by_receiver = {} of Nil => Array(String)
    %}
    {% for name_pair in TRACED_METHOD_NAMES.keys %}
      {%
        method_name, receiver_name = name_pair
        receiver = parse_type("::#{receiver_name.id}")
        traced_methods << [method_name, receiver]
        if !traced_methods_by_receiver[receiver]
          traced_methods_by_receiver[receiver] = [] of String
        end
        traced_methods_by_receiver[receiver] << method_name
      %}
    {% end %}
    {% if traced_methods.size > 0 %}
    # Traced `{method_name, receiver_type}` pairs, deduplicated across overloads.
    TRACED_METHODS = {
      {% for pair in traced_methods %}
      { {{ pair[0] }}, {{ pair[1].id }} },
      {% end %}
    }

    # Traced method names grouped by receiver type.
    TRACED_METHODS_BY_RECEIVER = {
      {% for receiver, methods in traced_methods_by_receiver %}
      {{ receiver.id }} => {
        {% for method in methods %}
        {{ method }},
        {% end %}
      },
      {% end %}
    }
    {% else %}
    # Traced `{method_name, receiver_type}` pairs, deduplicated across overloads.
    TRACED_METHODS = Tuple.new
    # Traced method names grouped by receiver type.
    TRACED_METHODS_BY_RECEIVER = {} of Nil => Nil
    {% end %}
    {% debug if flag? :DEBUG %}
  end
end

# This annotation will be used to support annotation based trace management.
# This feature hasn't been built yet.
annotation Trace
end

# Wraps existing overloads with the supplied method body. Use `previous_def`
# to delegate to the original method. The wrapper exposes the same method
# metadata as the block form of `trace`, except for `__trace_phase__`.
macro add_method_hooks(method_name, block_def = nil, &block)
  __tracer_wrap({{ method_name }}, {{ block_def }}, :body) do
    {{ block.body }}
  end
end

# Runs a named method or a Proc literal before and after the original method.
# Named methods receive the target, phase, identifier, call counter and `self`.
# Proc literals receive the leading zero to five arguments from that list.
macro trace(method_name, callback, block_def = nil)
  __tracer_wrap({{ method_name }}, {{ block_def }}, :callback, {{ callback }})
end

# Runs the hook with `__trace_phase__` set to `:before` and then `:after`.
# A hook that calls `previous_def` controls delegation and runs once instead.
#
# The hook body can access the method parameters, `self`,
# `__trace_method_name__` (String), `__trace_method_identifier__` (String),
# `__trace_method_receiver__` (the receiver type), and
# `__trace_method_call_counter__` (UInt128).
macro trace(method_name, block_def = nil, &block)
  __tracer_wrap({{ method_name }}, {{ block_def }}, :block) do
    {{ block.body }}
  end
end

# :nodoc:
macro __tracer_wrap(target, block_def, kind, callback = nil, &block)
  {%
    method_name = target
    receiver = @type
    class_side = target.includes?(".")
    if class_side
      receiver_name, method_name = target.split(".")
      receiver = if receiver_name == "self"
                   @type
                 elsif receiver_name.starts_with?("::")
                   parse_type(receiver_name).resolve?
                 else
                   parse_type("::#{receiver_name.id}").resolve? || parse_type(receiver_name).resolve?
                 end
    end

    methods = receiver ? (class_side ? receiver.class : receiver).methods.select { |method| method.name.id == method_name && !method.abstract? } : [] of Nil

    # Crystal macros do not expose a generic AST visitor. Match the printed
    # call token, skipping literal strings, chars and symbols.
    previous_def_call = /
      (?:
        "(?:\\.|[^"\\])*"
        | '(?:\\.|[^'\\])*'
        | \/(?![\s\/])(?:\\.|[^\/\\])*\/[imx]*
        | (?<!:):[a-zA-Z_]\w*[!?]?(?!:)
      )(*SKIP)(*F)
      | (?<![\w@$.?:])previous_def(?![\w!?=:])(?:\(\))?
        (?:(?=[ \t]*(?:\(|\{|do\b))|())
    /x
    proc_callback = callback.is_a?(ProcLiteral) || callback.is_a?(Block)
    hook = proc_callback || block ? (proc_callback ? callback : block.body).stringify : nil
    interpolation_call = /(?<!\\)\#\{\s*previous_def(?![\w!?:=])/
    manual = hook && (hook =~ previous_def_call || hook =~ interpolation_call)

    before_hook = hook && hook.id
    after_hook = before_hook
    if proc_callback
      proc_source = hook.gsub(previous_def_call, "previous_def").id
      call_metadata = ["__trace_method_identifier__".id, "__trace_method_call_counter__".id, "self".id]
      before_args = ([target, :before] + call_metadata)[0, callback.args.size]
      after_args = ([target, :after] + call_metadata)[0, callback.args.size]
      before_hook = "#{proc_source}.call(#{before_args.splat})".id
      after_hook = "#{proc_source}.call(#{after_args.splat})".id
    elsif kind == :callback
      call_metadata = "__trace_method_identifier__, __trace_method_call_counter__, self"
      before_hook = "#{callback.id}(#{target}, :before, #{call_metadata.id})".id
      after_hook = "#{callback.id}(#{target}, :after, #{call_metadata.id})".id
    end
  %}
  {% for method in methods %}
    {%
      receiver_name = receiver.name(generic_args: false)
      receiver_path = "::#{receiver_name}".id
      method_args = [] of Nil
      method.args.each_with_index do |arg, index|
        method_args << (index == method.splat_index ? "*#{arg}".id : arg)
      end
      method_args << "**#{method.double_splat}".id if method.double_splat

      if block_def
        method_args << block_def.id
      elsif method.block_arg
        method_args << "&#{method.block_arg}".id
      elsif method.accepts_block?
        method_args << "&".id
      end

      visibility = method.visibility.id == "public" ? "".id : method.visibility.id
      # Crystal accepts absolute paths when reopening a type, but does not
      # allow them as a def receiver. Reopen only when the relative name is shadowed.
      reopen_kind = nil
      if class_side && receiver != @type && parse_type("#{receiver_name}").resolve? != receiver
        reopen_kind = if receiver.module?
                        "module".id
                      elsif receiver.struct?
                        "struct".id
                      elsif receiver.class?
                        "class".id
                      end
      end
      definition_receiver = class_side ? (receiver == @type || reopen_kind ? "self.".id : "#{receiver_name}.".id) : "".id
      identifier = "#{receiver_name}__#{method_name.id}__#{method.line_number.id}X#{method.column_number.id}"
      Tracer::TRACED_METHOD_NAMES[{method_name, "#{receiver_name}"}] = true

      # Bare previous_def forwards arguments, but does not forward blocks.
      # Keep yielding blocks inline to preserve break and return.
      forward = "previous_def"
      if method.accepts_block?
        block_name = method.block_arg ? method.block_arg.internal_name : nil
        if block_def
          block_match = block_def.id.stringify.match(/^&([a-zA-Z_]\w*)/)
          block_name = block_match ? block_match[1].id : nil
        end
        yields = method.body.stringify =~ /(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')(*SKIP)(*F)|(?<![\w@$.:])yield(?![\w!?=:])/
        forward = if block_name && block_name != "".id && !yields
                    "previous_def &#{block_name}"
                  else
                    "previous_def { |*__trace_forwarded_block_args__| yield *__trace_forwarded_block_args__ }"
                  end
      end

      wrapped_hook = before_hook
      if hook && !proc_callback && (kind == :body || manual)
        wrapped_hook = hook.gsub(previous_def_call) do |_, captures|
          captures[1] && method.accepts_block? ? "(#{forward.id})" : "previous_def"
        end.id
      end
    %}
    {% if reopen_kind %}
      {{ reopen_kind }} {{ receiver_path }}
    {% end %}
    {{ visibility }} def {{ definition_receiver }}{{ method.name }}({{ method_args.splat }}){% if method.return_type %} : {{ method.return_type }}{% end %}{% unless method.free_vars.empty? %} forall {{ method.free_vars.splat }}{% end %}
      __trace_method_receiver__ = {{ receiver_path }}
      {% if hook && hook.stringify.includes?("__trace_method_call_counter__") ||
              kind == :callback && (!proc_callback || callback.args.size > 3) %}
        __trace_method_call_counter__ = ::Tracer::METHOD_COUNTER.add(1_u64).to_u128
      {% end %}
      __trace_method_name__ = {{ method_name }}
      __trace_method_identifier__ = {{ identifier }}

      {% if kind == :block %}
        __trace_phase__ = :before
      {% end %}
      {% if kind == :body || manual %}
        {{ wrapped_hook }}
      {% else %}
        begin
          {{ before_hook }}
          {{ forward.id }}
        ensure
          {% if kind == :block %}
            __trace_phase__ = :after
          {% end %}
          {{ after_hook }}
        end
      {% end %}
    end
    {% if reopen_kind %}
      end
    {% end %}
  {% end %}
  {% debug if flag? :DEBUG %}
end
