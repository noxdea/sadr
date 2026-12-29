# frozen_string_literal: true

require "tmpdir"
require_relative "test_helper"

class LimitsTest < Minitest::Test
  URI = "file:///tmp/a.rb"
  RANGE = {"start" => {"line" => 0, "character" => 0}, "end" => {"line" => 0, "character" => 1}}.freeze
  JSON_TWO = {"jsonrpc" => "2.0"}.freeze
  UINT = 0x7fffffff

  def assert_error(message, type = Sadr::Error, &block)
    assert_includes assert_raises(type, message, &block).message, message
  end

  def test_message_headers
    body = JSON.generate(JSON_TWO.merge("id" => 1, "result" => nil))
    read = ->(*headers, content: body) { Sadr::Transport.read_message(StringIO.new("#{headers.join("\r\n")}\r\n\r\n#{content}".b)) }
    length = "Content-Length: #{body.bytesize}"
    fill = ->(name, size) { "#{name}: #{"x" * (size - name.length - 4)}" }

    [[length], ["content-length:#{body.bytesize}"], ["Content-Length: 00#{body.bytesize}"], [length, fill.call("X", 8192)],
      [length, "Content-Type: application/vscode-jsonrpc; charset=utf-8"], [length, "Content-Type: x; charset = \"UTF8\""], [length, "Content-Type: x"],
      [length, fill.call("X", 8192), fill.call("Y", 16_384 - 8192 - length.length - 2)]].each do |headers|
      assert_equal 1, read.call(*headers)["id"], headers.first
    end
    {
      "truncated or oversized LSP header" => [[length, fill.call("X", 8193)]],
      "oversized LSP headers" => [[length, fill.call("X", 8192), fill.call("Y", 16_384 - 8192 - length.length - 1)]],
      "non-ASCII LSP header" => [[length, "X: \u00e9"]],
      "invalid LSP header" => [["Bad"], [": 1"], ["X Y: 1"]],
      "duplicate LSP header" => [[length, length], [length, length.downcase]],
      "missing or invalid Content-Length" => [["X: 1"], ["Content-Length: -1"], ["Content-Length: 0x10"], ["#{length}:1"]],
      "oversized LSP message" => [["Content-Length: 0"], ["Content-Length: #{(32 << 20) + 1}"]],
      "unsupported LSP character encoding" => [[length, "Content-Type: x; charset=latin1"]],
      "truncated LSP body" => [["Content-Length: #{body.bytesize + 1}"]]
    }.each { |message, cases| cases.each { |headers| assert_error(message) { read.call(*headers) } } }
    assert_error("truncated or oversized LSP header") { Sadr::Transport.read_message(StringIO.new(length)) }
    assert_error("truncated LSP body") { read.call(length, content: "") }
    assert_error("invalid LSP UTF-8 body") { read.call("Content-Length: 3", content: "\"\xFF\"") }
    assert_match(/\Ainvalid LSP JSON: \S/, assert_raises(Sadr::Error) { read.call("Content-Length: 1", content: "{") }.message)
  end

  def test_messages
    call = JSON_TWO.merge("method" => "x")
    answer = JSON_TWO.merge("id" => 1)
    [call, call.merge("id" => "a", "params" => []), answer.merge("result" => nil), answer.merge("id" => nil, "error" => {"code" => 1, "message" => "m"})].each do |message|
      assert_same message, Sadr::Transport.validate_message(message)
    end
    {
      "invalid JSON-RPC message" => [1, "x", {"method" => "x"}],
      "invalid JSON-RPC method" => [call.merge("method" => ""), call.merge("method" => nil)],
      "invalid JSON-RPC parameters" => [call.merge("params" => 1), call.merge("params" => nil)],
      "request contains a response" => [call.merge("result" => 1), call.merge("error" => {})],
      "invalid JSON-RPC response" => [answer, answer.merge("result" => 1, "error" => {}), JSON_TWO.merge("result" => 1)],
      "invalid JSON-RPC error" => [1, [], "x", {}, {"code" => 1}, {"message" => "m"}, {"code" => "1", "message" => "m"}].map { |error| answer.merge("error" => error) },
      "invalid JSON-RPC id" => [call.merge("id" => nil), call.merge("id" => 1.5), answer.merge("id" => true, "result" => 1)]
    }.each { |message, cases| cases.each { |value| assert_error(message) { Sadr::Transport.validate_message(value) } } }

    reason = assert_raises(JSON::ParserError) { JSON.parse("{") }.message
    error = assert_raises(Sadr::Error) { Sadr::Transport.read_message(StringIO.new("Content-Length: 1\r\n\r\n{")) }
    assert_equal "invalid LSP JSON: #{reason}", error.message
    reason = assert_raises(JSON::GeneratorError) { JSON.generate([Float::NAN]) }.message
    error = assert_raises(Sadr::Error) { Sadr::Testing::FakeServer.new.transport {}.write(call.merge("params" => [Float::NAN])) }
    assert_equal "invalid LSP JSON: #{reason}", error.message
  end

  def test_a_transport_runs_in_a_directory_and_ends_a_server_that_does_not_stop
    script = <<~'RUBY'
      trap("TERM", "IGNORE")
      body = %({"jsonrpc":"2.0","method":"started","params":[#{Dir.pwd.dump}]})
      STDERR.write("e" * 8192 + "rest")
      STDOUT.write("Content-Length: #{body.bytesize}\r\n\r\n#{body}")
      STDOUT.flush
      sleep
    RUBY
    received = Queue.new
    directory = File.realpath(Dir.tmpdir)
    transport = Sadr::Transport.new([RbConfig.ruby, "-e", script], cwd: directory) { |message, _error| received << message }
    assert_equal [directory], received.pop["params"]
    assert transport.try_write(jsonrpc: "2.0", method: "small")
    refute transport.try_write(jsonrpc: "2.0", method: "x" * 512)
    assert_error("expected JSON-RPC object") { transport.write(1) }
    wait_until { transport.stderr_lines.any? }
    assert_equal ["e" * 8192], transport.stderr_lines

    transport.close
    refute transport.alive?
    assert_nil transport.close
    refute transport.try_write(jsonrpc: "2.0", method: "small")
    assert_error("language server write failed") { transport.write(jsonrpc: "2.0", method: "small") }
  ensure
    transport&.close
  end

  def test_a_transport_reports_what_a_server_writes_wrongly
    {"Content-Length: x\r\n\r\n" => "missing or invalid Content-Length", "" => "language server closed stdout"}.each do |output, message|
      received = Queue.new
      transport = Sadr::Transport.new([RbConfig.ruby, "-e", "STDOUT.write(ARGV[0])", output]) { |value, error| received << [value, error.message] }
      assert_equal [nil, message], received.pop
    ensure
      transport&.close
    end
  end

  def test_a_request_that_does_not_fit_into_a_full_pipe_leaves_the_connection_open
    skip "a pipe cannot be written without blocking" if Gem.win_platform?
    transport = Sadr::Transport.new([RbConfig.ruby, "-e", "sleep"]) { |_message, _error| }
    message = {jsonrpc: "2.0", method: "x" * 400}
    assert 1_000.times.find { !transport.try_write(message) }
    writer = Thread.new { transport.write(message) }
    writer.report_on_exception = false
    assert_nil writer.join(0.05)
  ensure
    Process.kill("KILL", transport.pid) if transport
    writer&.join rescue nil
    transport&.close
  end

  def test_a_server_that_ignores_the_end_of_its_input_can_leave_on_a_signal
    skip "there is no TERM signal" if Gem.win_platform?
    Dir.mktmpdir do |directory|
      script = 'trap("TERM") { File.binwrite("left", ""); exit! }; STDERR.puts("ready"); sleep'
      transport = Sadr::Transport.new([RbConfig.ruby, "-e", script], cwd: directory) { |_message, _error| }
      wait_until { transport.stderr_lines.any? }
      transport.close
      assert File.exist?(File.join(directory, "left"))
    ensure
      transport&.close
    end
  end

  def test_transport_arguments
    [nil, "ruby", [], [1], ["ruby", 1], ["a\0"]].each do |command|
      assert_error("command must be a nonempty argument array", ArgumentError) { Sadr::Transport.new(command) {} }
    end
    assert_error("receiver required", ArgumentError) { Sadr::Transport.new(["ruby"]) }
    server = Sadr::Testing::FakeServer.new
    assert_error("receiver required", ArgumentError) { server.transport }
    assert_error("responses must be a Hash", ArgumentError) { Sadr::Testing::FakeServer.new(responses: []) }
    assert_error("capabilities must be a Hash", ArgumentError) { Sadr::Testing::FakeServer.new(capabilities: []) }
    [{"method" => "x"}, {"id" => 1, "result" => nil}].each { |message| assert_empty server.dispatch(message) }

    transport = server.transport { |_message, _error| }
    size = ->(value) { "Content-Length: 000\r\n\r\n".bytesize + JSON.generate({jsonrpc: "2.0", method: "x", params: {v: value}}).bytesize }
    [["x" * (512 - size.call("")), true], ["x" * (513 - size.call("")), false]].each do |value, sent|
      assert_equal sent, transport.try_write(jsonrpc: "2.0", method: "x", params: {v: value})
    end
  ensure
    transport&.close
  end

  def test_futures
    assert_error("callback required", ArgumentError) { Sadr::Future.new(1).then }
    assert_error("callback required", ArgumentError) { Sadr::Future.new(1).on_complete }
    future = Sadr::Future.new(1) { future.cancel }
    ["1", -1, -0.5, Float::INFINITY, true].each { |timeout| assert_error("timeout must be finite", ArgumentError) { future.await(timeout: timeout) } }
    assert future.cancel
    assert_error("request cancelled") { future.await }

    future = Sadr::Future.new(2)
    assert_same future, future.fulfill(1)
    assert_nil future.fulfill(2)
    seen = []
    future.on_complete { seen << :now }
    assert_equal [1, [:now]], [future.await, seen]
    future.then { raise "\u65e5" * 1000 }
    assert_equal "RuntimeError: #{"\u65e5" * 678}", future.callback_errors.first.message

    error = Sadr::ServerError.new("code" => 3, "message" => "m", "data" => [1])
    assert_equal [3, "m", [1]], [error.code, error.message, error.data]
  end

  def test_positions_and_ranges
    index = TextIndex.new("a\nbc\nd")
    assert_equal 4, Sadr::Protocol.offset(index, {line: 1, character: 1000})
    [0..3, 0...4].each { |range| assert_equal [1, 2], Sadr::Protocol.range(index, range).end.then { |point| [point.line, point.character] } }
    [1, "a".."b", 1.., ..1].each { |range| assert_error("invalid byte range") { Sadr::Protocol.range(index, range) } }
    [1, "a\0b"].each { |path| assert_error("path must be a String") { Sadr::Protocol.uri(path) } }
    empty = Object.new
    empty.define_singleton_method(:line_start) { |_row| raise IndexError }
    assert_error("no first line") { Sadr::Protocol.offset(empty, {line: 0, character: 0}) }

    assert_equal UINT, Sadr::Protocol.position_value({line: 0, character: UINT}).character
    [1, {}, {line: 0}, {line: 0, character: UINT + 1}, Sadr::Position.new(line: -1, character: 0)].each do |position|
      assert_error(position.is_a?(Hash) && position.length < 2 ? "missing LSP property" : "invalid LSP position") { Sadr::Protocol.position_value(position) }
    end
    point = {"line" => 0, "character" => 0}
    assert_equal({start: {line: 0, character: 0}, end: {line: 0, character: 0}}, Sadr::Protocol.range_hash({"start" => point, "end" => point}))
    reversed = Sadr::Range_.new(start: Sadr::Position.new(0, 1), end: Sadr::Position.new(0, 0))
    [1, reversed, {"start" => reversed.start, "end" => reversed.end}].each { |range| assert_error("invalid LSP range") { Sadr::Protocol.range_value(range) } }
    [{}, {"start" => point}].each { |range| assert_error("missing LSP property") { Sadr::Protocol.range_value(range) } }
  end

  def test_text_edits
    index = TextIndex.new("abc")
    edit = {"range" => RANGE, "newText" => "x"}
    {
      "invalid LSP text edits" => [1, edit],
      "invalid LSP text edit" => [[1], ["x"], [[]], [edit.merge("range" => 1)], [edit.merge("newText" => 1)], [edit.merge("newText" => "\xFF")]],
      "invalid LSP text edit range" => [[edit.merge("range" => {"start" => RANGE["end"], "end" => RANGE["start"]})]]
    }.each { |message, cases| cases.each { |edits| assert_error(message) { Sadr::Protocol.text_edits(index, edits) } } }
  end

  def test_semantic_tokens
    token = ->(*values) { Sadr::Token.new(*values) }
    data = [0, 3, 2, 1, 1, 0, 4, 1, 0, 2, 2, 5, 1, 1, 0, 0, 1, 1, 0, 0, 1, 0, 1, 0, 3]
    assert_equal [token.call(0, 3, 2, 1, 1), token.call(0, 7, 1, 0, 2), token.call(2, 5, 1, 1, 0), token.call(2, 6, 1, 0, 0), token.call(3, 0, 1, 0, 3)],
      Sadr::Protocol.semantic_tokens(data, legend: {"tokenTypes" => %w[a b], "tokenModifiers" => %w[c d]})
    [[UINT, UINT - 1, 1, 0, 0], [0, UINT - 1, 1, 0, 0]].each do |edge|
      assert_equal [edge.first, UINT - 1], Sadr::Protocol.semantic_tokens(edge).first.then { |found| [found.line, found.character] }
      assert_equal edge, Sadr::Protocol.semantic_delta(edge, [])
    end
    [1, {}, {"tokenTypes" => ["a"]}, {"tokenTypes" => "a", "tokenModifiers" => []}, {"tokenTypes" => [1], "tokenModifiers" => []}].each do |legend|
      assert_error(legend.is_a?(Hash) && legend.length < 2 ? "missing LSP property" : "invalid semantic token legend") { Sadr::Protocol.semantic_tokens([], legend: legend) }
    end
    small = {"tokenTypes" => ["a"], "tokenModifiers" => ["b"]}
    [[0, 0, 1, 1, 0], [0, 0, 1, 0, 2]].each { |values| assert_error("exceeds legend") { Sadr::Protocol.semantic_tokens(values, legend: small) } }

    base = [0, 1, 1, 0, 0]
    assert_equal [0, 7, 1, 0, 0], Sadr::Protocol.semantic_delta(base, [{"start" => 0, "deleteCount" => 1, "data" => [0]}, {"start" => 1, "deleteCount" => 1, "data" => [7]}])
    [[1, []], [base, 1], [base, [1]], [base, [[]]], [base, [{"start" => 0, "deleteCount" => 0, "data" => 1}]], [base, [{"start" => 1, "deleteCount" => 5}]],
      [base, [{"start" => 0, "deleteCount" => 2}, {"start" => 1, "deleteCount" => 4}]]].each do |values, edits|
      assert_error("invalid semantic token delta") { Sadr::Protocol.semantic_delta(values, edits) }
    end
  end

  def test_diagnostics
    diagnostic = {"message" => "m", "range" => RANGE}
    same = {"start" => RANGE["end"], "end" => RANGE["end"]}
    valid = [diagnostic, diagnostic.merge("range" => same), *(1..4).map { |severity| diagnostic.merge("severity" => severity) }]
    assert_same valid, Sadr::Protocol.diagnostics(valid)
    [1, [1], ["x"], [[]], [diagnostic.merge("message" => 1)], [diagnostic.merge("range" => 1)], *[0, 5, "1"].map { |severity| [diagnostic.merge("severity" => severity)] },
      [diagnostic.merge("range" => {"start" => RANGE["end"], "end" => RANGE["start"]})]].each do |values|
      assert_error("invalid LSP diagnostics") { Sadr::Protocol.diagnostics(values) }
    end
  end

  def test_workspace_edits
    document = ->(version) { {"documentChanges" => [{"textDocument" => {"uri" => URI, "version" => version}, "edits" => []}]} }
    [{}, document.call(nil), document.call(-UINT - 1), document.call(UINT)].each { |edit| assert_same edit, Sadr::Protocol.workspace_edit(edit) }
    changes = ->(*values) { values.map { |value| {"documentChanges" => [value]} } }
    {
      "invalid workspace edit changes" => [{"changes" => 1}, {"changes" => []}],
      "invalid URI" => ["", "relative", "file:///a b", "file:///a\0", "\xFF"].map { |uri| {"changes" => {uri => []}} } +
        changes.call({"kind" => "create", "uri" => 1}, {"kind" => "delete", "uri" => ""}, {"kind" => "rename", "oldUri" => "relative", "newUri" => URI},
          {"kind" => "rename", "oldUri" => URI, "newUri" => "relative"}, {"textDocument" => {"uri" => "relative", "version" => 1}, "edits" => []}),
      "invalid LSP text edits" => [{"changes" => {URI => 1}}, {"changes" => {URI => {}}}],
      "missing LSP property" => [{"changes" => {URI => [{"newText" => "x"}]}}] +
        changes.call({"kind" => "create"}, {"kind" => "rename", "newUri" => URI}, {"textDocument" => {"uri" => URI, "version" => 1}}, {"textDocument" => {"version" => 1}, "edits" => []}),
      "invalid LSP text edit" => [1, "x", [], {"range" => RANGE}, {"range" => RANGE, "newText" => 1}, {"range" => RANGE, "newText" => "\xFF"}].map { |edit| {"changes" => {URI => [edit]}} },
      "invalid workspace document changes" => [{"documentChanges" => 1}, {"documentChanges" => {}}],
      "invalid workspace document change" => changes.call(1, "x", []),
      "invalid workspace text document" => changes.call({}, {"textDocument" => 1}),
      "invalid workspace document version" => changes.call({"textDocument" => {"uri" => URI}, "edits" => []}) + ["1", UINT + 1, -UINT - 2].map(&document),
      "unknown workspace resource operation" => changes.call({"kind" => "copy"}),
      "invalid workspace resource options" => changes.call({"kind" => "create", "uri" => URI, "options" => 1})
    }.each { |message, edits| edits.each { |edit| assert_error(message) { Sadr::Protocol.workspace_edit(edit) } } }
  end
end
