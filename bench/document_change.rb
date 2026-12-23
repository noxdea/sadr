# frozen_string_literal: true

require_relative "../lib/sadr/testing"

uri = "file:///bench.rb"
client = Sadr::Testing::FakeClient.new
client.start(timeout: 1)
client.open(Sadr::Document.new(uri: uri, language_id: "ruby", version: 0, text: "puts :hello\n" * 10_000))
position = Sadr::Position.new(line: 9_999, character: 4)
change = Sadr::ContentChange.new(range: Sadr::Range_.new(start: position, end: position), text: "x")
samples = Array.new(50) do |index|
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  client.change(uri, index + 1, [change])
  Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
end
median = samples.sort.fetch(samples.length / 2)
raise "incremental change exceeded 10ms: #{(median * 1000).round(2)}ms median" if ENV["BUDGET"] == "1" && median > 0.010

puts "10k-line incremental change (50 runs): #{(median * 1000).round(3)}ms median"
client.stop
