class ExternalTraceManager
  @@log : Hash(Tuple(String, String, UInt128), Array(Time::Instant)) = Hash(Tuple(String, String, UInt128), Array(Time::Instant)).new { |hash, key| hash[key] = [] of Time::Instant }

  def self.log(receiver, identifier, counter)
    @@log[{receiver.name, identifier, counter}] << Time.instant
  end

  def self.log
    @@log
  end
end
