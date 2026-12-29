# frozen_string_literal: true

require_relative "test_helper"

class DocumentSyncTest < Minitest::Test
  URI = "file:///tmp/sync.rb"

  def setup
    @server = Sadr::Testing::FakeServer.new
    @client = Sadr::Testing::FakeClient.new(server: @server)
    @client.start
  end

  def teardown = @client.stop

  def edit(text, first, last, replacement = "X")
    @client.open(Sadr::Document.new(uri: URI, language_id: "ruby", version: 0, text: text))
    range = Sadr::Range_.new(start: Sadr::Position.new(*first), end: Sadr::Position.new(*last))
    @client.change(URI, 1, [Sadr::ContentChange.new(range: range, text: replacement)]).text
  end

  def test_only_lsp_line_endings_start_a_line
    assert_equal "a\u2028b\u2029\nX", edit("a\u2028b\u2029\nc", [1, 0], [1, 1])
    assert_equal "a\r\nb\rX\nd", edit("a\r\nb\rc\nd", [2, 0], [2, 1])
    assert_equal "aX\r\nb", edit("a\r\nb", [0, 9], [0, 9])
    assert_equal "a\nbX\nc", edit("a\nb\nc", [1, 9], [1, 9])
  end

  def test_ranges_count_utf16_units_and_clamp_past_the_end
    assert_equal "\u{1F642}Xc\n", edit("\u{1F642}\u00e9c\n", [0, 2], [0, 3])
    assert_equal "aX", edit("a\nb", [0, 1], [9, 9])
    assert_equal "a\nX", edit("a\n", [5, 0], [5, 0])
    error = assert_raises(Sadr::Error) { edit("\u{1F642}", [0, 1], [0, 2]) }
    assert_match(/surrogate/, error.message)
  end

  def test_reopening_closes_the_document_on_the_server_first
    2.times { |version| @client.open(Sadr::Document.new(uri: URI, language_id: "ruby", version: version, text: "")) }

    assert_equal %w[textDocument/didOpen textDocument/didClose textDocument/didOpen],
      @server.messages.map { |message| message["method"] }.grep(/textDocument/)
  end
end
