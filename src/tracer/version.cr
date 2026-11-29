module Tracer
  {% begin %}
  # The version of the installed Tracer shard.
  VERSION = {{ read_file("#{__DIR__}/../../VERSION").chomp }}
  {% end %}
end
