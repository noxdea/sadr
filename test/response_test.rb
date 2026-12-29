# frozen_string_literal: true

require_relative "test_helper"

class ResponseTest < Minitest::Test
  URI = "file:///tmp/response.rb"
  POSITION = Sadr::Position.new(line: 2, character: 3)
  AREA = Sadr::Range_.new(start: POSITION, end: POSITION)
  NOT_OBJECTS = [1, "x", true, []].freeze

  def self.range(first, last)
    {"start" => {"line" => 2, "character" => first}, "end" => {"line" => 2, "character" => last}}
  end

  RANGE = range(3, 5).freeze
  SYMBOL = {"name" => "A", "kind" => 5}.freeze
  ITEM = SYMBOL.merge("uri" => URI, "range" => RANGE, "selectionRange" => RANGE).freeze
  EDIT = {"range" => RANGE, "newText" => "x"}.freeze
  COMMAND = {"title" => "Run", "command" => "run"}.freeze
  COLOR = {"red" => 0, "green" => 0.5, "blue" => 1, "alpha" => 1}.freeze
  LINK = {"targetUri" => URI, "targetRange" => RANGE, "targetSelectionRange" => RANGE}.freeze
  LENS = {"range" => RANGE}.freeze
  HINT = {"position" => {"line" => 0, "character" => 0}, "label" => "x"}.freeze

  # Sends each answer to the request, and expects it back or a Sadr::Error.
  def check(valid:, invalid:, null: true, &request)
    answer = nil
    method = nil
    server = Sadr::Testing::FakeServer.new
    server.define_singleton_method(:dispatch) do |message|
      next super(message) if message["method"] == "initialize" || !message.key?("id")

      method = message["method"]
      [{"jsonrpc" => "2.0", "id" => message["id"], "result" => answer}]
    end
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start
    (null ? [*valid, nil] : valid).each do |value|
      answer = value
      value.nil? ? assert_nil(request.call(client).await(timeout: 5)) : assert_equal(value, request.call(client).await(timeout: 5))
    end
    [1, "x", true, *invalid].each do |value|
      answer = value
      assert_raises(Sadr::Error, "#{method} accepted #{value.inspect}") { request.call(client).await(timeout: 5) }
    end
  ensure
    client&.stop
  end

  def in_lists(values) = values.map { |value| [value] }

  def test_hover
    marked = {"language" => "ruby", "value" => "x"}
    check(
      valid: ["x", [], ["x", marked], marked, {"kind" => "markdown", "value" => ""}].map { |contents| {"contents" => contents} } << {"contents" => "x", "range" => RANGE},
      invalid: [[], {}, {"contents" => "x", "range" => {}}] +
        [1, true, [1], [[]], [{"value" => "x"}], {}, {"language" => "ruby"}, {"value" => "x"}, {"language" => 1, "value" => "x"},
          {"kind" => "html", "value" => "x"}, {"kind" => "markdown", "value" => 1}].map { |contents| {"contents" => contents} }
    ) { |client| client.hover(URI, POSITION) }
  end

  def test_signature_help
    help = ->(signature = {}, **rest) { {"signatures" => [{"label" => "f(x)"}.merge(signature)]}.merge(rest.transform_keys(&:to_s)) }
    parameters = ->(*labels) { help.call({"parameters" => labels.map { |label| {"label" => label} }}) }
    check(
      valid: [{"signatures" => []}, help.call({"activeParameter" => 0}, activeSignature: 0, activeParameter: 1), help.call({"activeParameter" => nil}, activeParameter: nil),
        parameters.call("x", [2, 3], [2, 2])],
      invalid: [[], {}, {"signatures" => 1}, {"signatures" => {}}, help.call(activeSignature: -1), help.call(activeSignature: "0"), help.call(activeParameter: -1),
        help.call({"label" => 1}), help.call({"activeParameter" => "0"}), help.call({"parameters" => 1}),
        *NOT_OBJECTS.flat_map { |value| [{"signatures" => [value]}, help.call({"parameters" => [value]})] },
        *[1, [1], [1, 2, 3], [3, 2], [-1, 2], ["a", "b"]].map { |label| parameters.call(label) }]
    ) { |client| client.signature_help(URI, POSITION) }
  end

  def test_symbols
    location = {"uri" => URI, "range" => RANGE}
    ranged = SYMBOL.merge("range" => RANGE, "selectionRange" => RANGE)
    named = [*NOT_OBJECTS, {}, {"name" => 1, "kind" => 5}, {"name" => "A", "kind" => "5"}, {"name" => "A", "kind" => 0}, {"name" => "A", "kind" => 27}]
    check(
      valid: [[], [ranged.merge("kind" => 1), ranged.merge("kind" => 26, "children" => [ranged])], [SYMBOL.merge("location" => location)]],
      invalid: in_lists(named.map { |value| value.is_a?(Hash) ? value.merge("range" => RANGE, "selectionRange" => RANGE) : value }) +
        in_lists([SYMBOL.merge("range" => RANGE), SYMBOL.merge("selectionRange" => RANGE), ranged.merge("range" => {}), ranged.merge("selectionRange" => {}), {"location" => location}]) +
        in_lists([1, [1], [{}], [SYMBOL]].map { |children| ranged.merge("children" => children) }) +
        in_lists([1, {}, {"uri" => URI}, {"range" => RANGE}, {"uri" => "no scheme", "range" => RANGE}].map { |place| SYMBOL.merge("location" => place) })
    ) { |client| client.document_symbol(URI) }

    found = SYMBOL.merge("location" => {"uri" => URI})
    invalid = named.map { |value| value.is_a?(Hash) ? value.merge("location" => location) : value } +
      [SYMBOL, *[1, [], {}, {"uri" => "relative"}, {"uri" => URI, "range" => {}}].map { |place| SYMBOL.merge("location" => place) }]
    check(valid: [[], [found, SYMBOL.merge("location" => location)]], invalid: in_lists(invalid)) { |client| client.workspace_symbols("A") }
    check(valid: [found], invalid: invalid, null: false) { |client| client.resolve_workspace_symbol(found) }
  end

  def test_locations
    location = {"uri" => URI, "range" => RANGE}
    invalid = [*NOT_OBJECTS, {}, {"uri" => URI}, {"uri" => "", "range" => RANGE}, {"uri" => 1, "range" => RANGE}, {"uri" => URI, "range" => {}},
      LINK.reject { |key, _| key == "targetRange" }, LINK.reject { |key, _| key == "targetSelectionRange" }, LINK.merge("targetUri" => "relative"),
      LINK.merge("targetRange" => {}), LINK.merge("targetSelectionRange" => {}), LINK.merge("originSelectionRange" => {})]
    check(valid: [location, [], [location], [LINK, LINK.merge("originSelectionRange" => RANGE)]], invalid: invalid.drop(NOT_OBJECTS.length) + in_lists(invalid)) do |client|
      client.definition(URI, POSITION)
    end
  end

  def test_renames_and_highlights
    check(
      valid: [RANGE, {"range" => RANGE, "placeholder" => "x"}, {"defaultBehavior" => true}],
      invalid: [[], {}, {"range" => RANGE}, {"range" => RANGE, "placeholder" => 1}, {"range" => {}, "placeholder" => "x"}, {"defaultBehavior" => 1}]
    ) { |client| client.prepare_rename(URI, POSITION) }
    check(
      valid: [[], [{"range" => RANGE}, *(1..3).map { |kind| {"range" => RANGE, "kind" => kind} }]],
      invalid: in_lists([*NOT_OBJECTS, {}, {"range" => {}}, *[0, 4, "1"].map { |kind| {"range" => RANGE, "kind" => kind} }])
    ) { |client| client.document_highlight(URI, POSITION) }
    check(valid: [{}, {"changes" => {URI => [EDIT]}}], invalid: [[], {"changes" => 1}, {"documentChanges" => 1}]) { |client| client.rename(URI, POSITION, "x") }
  end

  def test_hierarchies
    items = [*NOT_OBJECTS, {}, SYMBOL, ITEM.merge("kind" => 0), ITEM.merge("uri" => "relative"), ITEM.merge("range" => {}), ITEM.merge("selectionRange" => self.class.range(3, 6)),
      ITEM.merge("detail" => 1), ITEM.merge("tags" => 1), ITEM.merge("tags" => [2]), ITEM.merge("data" => 1 << 40)]
    valid = [[], [ITEM, ITEM.merge("detail" => "d", "tags" => [1], "data" => {"a" => 1})]]
    check(valid: valid, invalid: in_lists(items)) { |client| client.prepare_call_hierarchy(URI, POSITION) }
    check(valid: valid, invalid: in_lists(items)) { |client| client.type_hierarchy_supertypes(ITEM) }
    {"from" => :call_hierarchy_incoming_calls, "to" => :call_hierarchy_outgoing_calls}.each do |key, request|
      call = {key => ITEM, "fromRanges" => [RANGE]}
      check(valid: [[], [call]], invalid: in_lists([*NOT_OBJECTS, {}, {key => ITEM}, *items.map { |item| call.merge(key => item) }, *[1, [1], [{}]].map { |ranges| call.merge("fromRanges" => ranges) }])) do |client|
        client.public_send(request, ITEM)
      end
    end
  end

  def test_answers_hold_at_most_ten_thousand_items
    link = {"range" => RANGE}
    call = ->(key) { {key => ITEM, "fromRanges" => []} }
    {
      ->(client) { client.prepare_call_hierarchy(URI, POSITION) } => ->(count) { [ITEM] * count },
      ->(client) { client.call_hierarchy_incoming_calls(ITEM) } => ->(count) { [call.call("from")] * count },
      ->(client) { client.call_hierarchy_outgoing_calls(ITEM) } => ->(count) { [call.call("to")] * count },
      ->(client) { client.type_hierarchy_subtypes(ITEM) } => ->(count) { [ITEM] * count },
      ->(client) { client.call_hierarchy_incoming_calls(ITEM.merge("detail" => "x")) } => ->(count) { [call.call("from").merge("fromRanges" => [RANGE] * count)] },
      ->(client) { client.document_link(URI) } => ->(count) { [link] * count }
    }.each { |request, answer| check(valid: [answer.call(10_000)], invalid: [answer.call(10_001)], &request) }
  end

  def test_ranges_in_a_document
    range = self.class.method(:range)
    check(
      valid: [{"ranges" => []}, {"ranges" => [range.call(4, 5), range.call(1, 2), range.call(2, 4)], "wordPattern" => "a+"}],
      invalid: [[], {}, {"ranges" => 1}, {"ranges" => {}}, {"ranges" => [1]}, {"ranges" => [range.call(3, 5), range.call(1, 4)]}, {"ranges" => [], "wordPattern" => 1}]
    ) { |client| client.linked_editing_range(URI, POSITION) }
    line = {"startLine" => 1, "endLine" => 1}
    check(
      valid: [[], [line, line.merge("startCharacter" => 2, "endCharacter" => 2), line.merge("kind" => "region", "collapsedText" => "..."), {"startLine" => 1, "startCharacter" => 9, "endLine" => 2, "endCharacter" => 0}]],
      invalid: in_lists([*NOT_OBJECTS, {}, {"startLine" => 1}, {"endLine" => 1}, {"startLine" => 2, "endLine" => 1},
        *[["startCharacter", -1], ["endCharacter", "1"], ["kind", 1], ["collapsedText", 1]].map { |key, value| line.merge(key => value) },
        line.merge("startCharacter" => 3, "endCharacter" => 2)])
    ) { |client| client.folding_range(URI) }
    link = {"range" => RANGE, "target" => "https://example.com/", "tooltip" => "Open", "data" => [1]}
    links = [*NOT_OBJECTS, {}, {"range" => {}}, link.merge("target" => "relative"), link.merge("tooltip" => 1), link.merge("data" => 1 << 40)]
    check(valid: [[], [link, {"range" => RANGE}]], invalid: in_lists(links)) { |client| client.document_link(URI) }
    check(valid: [link], invalid: links, null: false) { |client| client.resolve_document_link({range: RANGE}) }
  end

  def test_selection_ranges
    range = self.class.method(:range)
    chain = ->(count) { count.times.reduce(nil) { |parent, _| {"range" => RANGE, "parent" => parent}.compact } }
    parent = ->(value) { [{"range" => RANGE, "parent" => {"range" => value}}] }
    check(
      valid: [[{"range" => RANGE}], parent.call(range.call(1, 7)), [chain.call(256)]],
      invalid: [{}, [], [{"range" => RANGE}] * 2, [1], [[]], [{}], [{"range" => {}}], [{"range" => range.call(4, 5)}], parent.call(range.call(3, 4)), parent.call({}), [chain.call(257)]]
    ) { |client| client.selection_range(URI, [POSITION]) }
  end

  def test_completions_and_actions
    items = [*NOT_OBJECTS, {}, {"label" => 1}]
    check(
      valid: [[], [{"label" => "x"}], {"isIncomplete" => false, "items" => []}, {"isIncomplete" => true, "items" => [{"label" => "x"}]}],
      invalid: in_lists(items) + [{}, {"items" => []}, {"isIncomplete" => 1, "items" => []}, {"isIncomplete" => true}, {"isIncomplete" => true, "items" => [1]}]
    ) { |client| client.completion(URI, POSITION) }
    check(valid: [{"label" => "x"}], invalid: items, null: false) { |client| client.resolve_completion("label" => "x") }

    diagnostic = {"range" => RANGE, "message" => "m"}
    actions = [*NOT_OBJECTS, {}, {"title" => 1}, {"command" => "run"}, COMMAND.merge("arguments" => 1),
      *[1, {}, {"title" => "x"}, {"command" => "x"}, COMMAND.merge("arguments" => 1)].map { |command| {"title" => "Fix", "command" => command} },
      {"title" => "Fix", "diagnostics" => [1]}, {"title" => "Fix", "diagnostics" => 1}, {"title" => "Fix", "edit" => 1}, {"title" => "Fix", "edit" => {"changes" => 1}}]
    action = {"title" => "Fix", "command" => COMMAND, "diagnostics" => [diagnostic], "edit" => {"changes" => {URI => [EDIT]}}}
    check(valid: [[], [COMMAND, COMMAND.merge("arguments" => []), action]], invalid: in_lists(actions)) { |client| client.code_action(URI, AREA, diagnostics: []) }
    check(valid: [action], invalid: actions, null: false) { |client| client.resolve_code_action("title" => "Fix") }
  end

  def test_lenses_hints_and_diagnostics
    lenses = [*NOT_OBJECTS, {}, {"range" => {}}, *[1, {}, {"title" => "x"}].map { |command| LENS.merge("command" => command) }]
    check(valid: [[], [LENS, LENS.merge("command" => COMMAND)]], invalid: in_lists(lenses)) { |client| client.code_lens(URI) }
    check(valid: [LENS], invalid: lenses, null: false) { |client| client.resolve_code_lens(LENS) }
    hints = [*NOT_OBJECTS, {}, {"label" => "x"}, HINT.merge("position" => {}), *[1, {}, [1], ["x"], [[]], [{}], [{"value" => 1}]].map { |label| HINT.merge("label" => label) }]
    check(valid: [[], [HINT, HINT.merge("label" => [{"value" => "x"}])]], invalid: in_lists(hints)) { |client| client.inlay_hint(URI, AREA) }
    check(valid: [HINT], invalid: hints, null: false) { |client| client.resolve_inlay_hint(HINT) }
    check(
      valid: [{"kind" => "full", "items" => []}, {"kind" => "unchanged", "resultId" => "1"}],
      invalid: [[], {}, {"kind" => "other", "items" => []}, {"kind" => "full"}, {"kind" => "full", "items" => [1]}, {"kind" => "unchanged"}, {"kind" => "unchanged", "resultId" => 1}]
    ) { |client| client.diagnostic(URI) }
  end

  def test_colors_and_edits
    color = {"range" => RANGE, "color" => COLOR}
    check(
      valid: [[], [color]],
      invalid: in_lists([*NOT_OBJECTS, {}, {"range" => RANGE}, {"color" => COLOR}, color.merge("range" => {}), color.merge("color" => []),
        *[-0.5, 1.5, "1"].map { |red| color.merge("color" => COLOR.merge("red" => red)) }])
    ) { |client| client.document_color(URI) }
    edits = [*NOT_OBJECTS, {}, {"range" => RANGE}, {"newText" => "x"}, EDIT.merge("newText" => 1), EDIT.merge("range" => {})]
    check(
      valid: [[], [{"label" => "red"}, {"label" => "red", "textEdit" => EDIT, "additionalTextEdits" => [EDIT]}]],
      invalid: in_lists([*NOT_OBJECTS, {}, {"label" => 1}, {"label" => "red", "additionalTextEdits" => 1}, *edits.flat_map { |edit| [{"label" => "red", "textEdit" => edit}, {"label" => "red", "additionalTextEdits" => [edit]}] }])
    ) { |client| client.color_presentation(URI, {red: 0, green: 0.5, blue: 1, alpha: 1}, AREA) }
    check(valid: [[], [EDIT]], invalid: [{}, *in_lists(edits)]) { |client| client.formatting(URI, tabSize: 2) }
  end
end
