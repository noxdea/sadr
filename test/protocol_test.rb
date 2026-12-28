# frozen_string_literal: true

require_relative "test_helper"

class ProtocolTest < Minitest::Test
  def frame(message)
    json = JSON.generate(message)
    "Content-Length: #{json.bytesize}\r\n\r\n#{json}"
  end

  def test_framing_and_json_rpc_validation
    message = {"jsonrpc" => "2.0", "id" => 1, "result" => "日本🙂"}
    io = StringIO.new(frame(message) * 2)
    assert_equal message, Sadr::Transport.read_message(io)
    assert_equal message, Sadr::Transport.read_message(io)
    assert_nil Sadr::Transport.read_message(io)

    [nil, [], {"jsonrpc" => "1.0"}, {"jsonrpc" => "2.0", "method" => 4},
      {"jsonrpc" => "2.0", "method" => "test", "id" => []},
      {"jsonrpc" => "2.0", "method" => "test", "params" => "bad"},
      {"jsonrpc" => "2.0", "id" => 1},
      {"jsonrpc" => "2.0", "id" => 1, "result" => nil, "error" => {}},
      {"jsonrpc" => "2.0", "id" => 1, "error" => {"code" => "bad", "message" => 1}}].each do |value|
      assert_raises(Sadr::Error) { Sadr::Transport.validate_message(value) }
    end

    ["Content-Length: -1\r\n\r\n", "Content-Length: 999999999999\r\n\r\n", "Bad\r\n\r\n",
      "Content-Length: 10\r\n\r\n{}", "Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}",
      "Content-Length: 2\r\nContent-Type: application/vscode-jsonrpc; charset=latin1\r\n\r\n{}",
      "Content-Length: 1\r\n\r\n\xff".b, "Content-Length: 1\r\n\r\n{"].each do |invalid|
      assert_raises(Sadr::Error) { Sadr::Transport.read_message(StringIO.new(invalid)) }
    end
    assert_raises(ArgumentError) { Sadr::Transport.new(["bad\0command"]) {} }
  end

  def test_uri_utf16_ranges_and_text_edits_use_a_duck_typed_index
    index = TextIndex.new("a🙂日\nnext")
    assert_equal Sadr::Position.new(line: 0, character: 3), Sadr::Protocol.position(index, 5)
    assert_equal 5, Sadr::Protocol.offset(index, {"line" => 0, "character" => 3})
    assert_equal 8, Sadr::Protocol.offset(index, Sadr::Position.new(line: 0, character: 1000))
    range = Sadr::Protocol.range(index, 1...8)
    assert_equal Sadr::Position.new(line: 0, character: 1), range.start
    assert_equal Sadr::Position.new(line: 0, character: 4), range.end

    edits = Sadr::Protocol.text_edits(index, [{"range" => {"start" => {"line" => 0, "character" => 1}, "end" => {"line" => 0, "character" => 3}}, "newText" => "x"}])
    assert_equal [[1...5, "x"]], edits
    assert_includes Sadr::Protocol.uri("/tmp/a b.rb"), "a%20b.rb"
    assert_equal File.expand_path("/tmp/a b.rb"), Sadr::Protocol.path(Sadr::Protocol.uri("/tmp/a b.rb"))
    assert_raises(Sadr::Error) { Sadr::Protocol.path("file:///tmp/x%00") }
    assert_raises(Sadr::Error) { Sadr::Protocol.path("file:///tmp/x?query") }
    assert_raises(Sadr::Error) { Sadr::Protocol.offset(index, {"line" => 0, "character" => -1}) }
    assert_raises(RangeError) { Sadr::Protocol.offset(index, {"line" => 0, "character" => 2}) }
  end

  def test_value_objects_match_data_on_all_supported_rubies
    positional = Sadr::Position.new(1, 2)
    keyword = Sadr::Position.new(line: 1, character: 2)
    assert_equal keyword, positional
    assert_equal Sadr::Position.new(1, 3), positional.with(character: 3)
    assert_same positional, positional.with
    assert positional.frozen?
    refute positional.respond_to?(:line=)
    assert_raises(NoMethodError) { positional.line = 3 }
    assert_raises(ArgumentError) { Sadr::Position.new(line: 1) }
    assert_raises(ArgumentError) { positional.with(unknown: 1) }
  end

  def test_semantic_tokens_deltas_and_diagnostics_are_strict
    data = Sadr::Protocol.semantic_delta([0, 0, 3, 0, 0], [{"start" => 5, "deleteCount" => 0, "data" => [1, 2, 4, 1, 0]}])
    tokens = Sadr::Protocol.semantic_tokens(data)
    assert_equal [0, 1], tokens.map(&:line)
    assert tokens.all? { |token| token.is_a?(Sadr::Token) }

    [[0, 0, 0, 0, 0], [0, 0, 1, -1, 0], [0, 0, 1, 0, 1 << 31], [0, 0, 1.0, 0, 0], [1]].each do |invalid|
      assert_raises(Sadr::Error) { Sadr::Protocol.semantic_tokens(invalid) }
    end
    assert_raises(Sadr::Error) { Sadr::Protocol.semantic_tokens([0, 0, 1, 2, 0], legend: {"tokenTypes" => ["type"], "tokenModifiers" => []}) }
    assert_raises(Sadr::Error) { Sadr::Protocol.semantic_delta(data, [{"start" => -1, "deleteCount" => 2}]) }
    assert_raises(Sadr::Error) { Sadr::Protocol.semantic_delta([], [{"start" => nil}]) }
    assert_raises(Sadr::Error) do
      Sadr::Protocol.semantic_delta(data, [{"start" => 0, "deleteCount" => 5}, {"start" => 4, "deleteCount" => 1}])
    end
    assert_raises(Sadr::Error) do
      Sadr::Protocol.semantic_delta(data, [{"start" => 0, "deleteCount" => 0}, {"start" => 0, "deleteCount" => 0}])
    end
    assert_raises(Sadr::Error) { Sadr::Protocol.diagnostics([{"message" => "bad", "range" => {}}]) }
    assert_raises(Sadr::Error) do
      Sadr::Protocol.diagnostics([{"message" => "bad", "severity" => nil, "range" => {"start" => {"line" => 0, "character" => 0}, "end" => {"line" => 0, "character" => 0}}}])
    end
    assert_raises(Sadr::Error) do
      Sadr::Protocol.diagnostics([{"message" => "bad", "range" => {"start" => {"line" => 1, "character" => 0}, "end" => {"line" => 0, "character" => 0}}}])
    end
  end

  def test_semantic_delta_fast_path_matches_token_validation
    non_integer = Object.new
    def non_integer.coerce(*) = raise "coercion attempted"

    invalid = [
      [0, 0, 0, 0, 0], [0, 0, 1, -1, 0], [0, 0, 1, 0, 1 << 31],
      [0, 0, 1.0, 0, 0], [0, 0, 1, 0, non_integer], [1],
      [0x7fffffff, 0, 1, 0, 0, 1, 0, 1, 0, 0],
      [0, 0x7ffffffe, 1, 0, 0, 0, 1, 1, 0, 0]
    ]
    invalid.each do |data|
      assert_raises(Sadr::Error) { Sadr::Protocol.semantic_tokens(data) }
      assert_raises(Sadr::Error) { Sadr::Protocol.semantic_delta(data, []) }
    end

    boundary = [0x7fffffff, 0x7ffffffe, 1, 0x7fffffff, 0x7fffffff]
    assert_equal boundary, Sadr::Protocol.semantic_delta(boundary, [])
  end

  def test_workspace_edits_validate_known_shapes_and_preserve_extensions
    range = {"start" => {"line" => 0, "character" => 0}, "end" => {"line" => 0, "character" => 1}}
    edit = {
      "changes" => {"file:///tmp/a.rb" => [{"range" => range, "newText" => "x", "annotationId" => "a"}]},
      "documentChanges" => [
        {"textDocument" => {"uri" => "file:///tmp/a.rb", "version" => -1}, "edits" => [{"range" => range, "newText" => "y"}]},
        {"kind" => "create", "uri" => "file:///tmp/b.rb", "options" => {"overwrite" => true}},
        {"kind" => "rename", "oldUri" => "file:///tmp/b.rb", "newUri" => "file:///tmp/c.rb"},
        {"kind" => "delete", "uri" => "file:///tmp/c.rb", "extension" => {"kept" => true}}
      ],
      "changeAnnotations" => {"a" => {"label" => "kept"}}
    }
    assert_same edit, Sadr::Protocol.workspace_edit(edit)
    assert_equal({"kept" => true}, edit.dig("documentChanges", 3, "extension"))

    assert_raises(Sadr::Error) { Sadr::Protocol.workspace_edit("bad") }
    assert_raises(Sadr::Error) { Sadr::Protocol.workspace_edit("changes" => {"not a uri" => []}) }
    assert_raises(Sadr::Error) { Sadr::Protocol.workspace_edit("changes" => {"file:///tmp/a" => [{"newText" => "x"}]}) }
    assert_raises(Sadr::Error) { Sadr::Protocol.workspace_edit("documentChanges" => [{"kind" => "copy", "uri" => "file:///tmp/a"}]) }
    assert_raises(Sadr::Error) { Sadr::Protocol.workspace_edit("documentChanges" => [{"textDocument" => {"uri" => "file:///tmp/a", "version" => 0x80000000}, "edits" => []}]) }
  end

  def test_positions_past_the_last_line_clamp_to_the_end_of_the_document
    ["", "one", "one\ntwo", "one\n"].each do |text|
      index = TextIndex.new(text)
      whole = {"range" => {"start" => {"line" => 0, "character" => 0}, "end" => {"line" => 1_000_000, "character" => 5}}, "newText" => "x"}

      assert_equal [[0...text.bytesize, "x"]], Sadr::Protocol.text_edits(index, [whole])
    end
  end

  def test_semantic_delta_edits_may_arrive_unsorted
    data = [0, 1, 1, 0, 0, 0, 2, 1, 0, 0]
    edits = [{"start" => 6, "deleteCount" => 1, "data" => [9]}, {"start" => 1, "deleteCount" => 1, "data" => [8]}]

    assert_equal [0, 8, 1, 0, 0, 0, 9, 1, 0, 0], Sadr::Protocol.semantic_delta(data, edits)
    assert_equal 6, edits.first["start"]
  end

  def test_command_without_arguments_is_no_shell_command
    assert_raises(SystemCallError) { Sadr::Transport.new(["#{RbConfig.ruby} -v"]) { nil } }
  end
end
