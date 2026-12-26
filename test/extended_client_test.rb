# frozen_string_literal: true

require_relative "test_helper"

class ExtendedClientTest < Minitest::Test
  POSITION = Sadr::Position.new(line: 2, character: 3)
  RANGE = Sadr::Range_.new(start: POSITION, end: Sadr::Position.new(line: 2, character: 5))
  WIRE_RANGE = {"start" => {"line" => 2, "character" => 3}, "end" => {"line" => 2, "character" => 5}}.freeze
  OUTER_RANGE = {"start" => {"line" => 2, "character" => 1}, "end" => {"line" => 2, "character" => 7}}.freeze
  URI = "file:///tmp/extended.rb"

  def test_new_request_wrappers_validate_and_send_protocol_parameters
    item = {"name" => "Example", "kind" => 5, "uri" => URI, "range" => WIRE_RANGE, "selectionRange" => WIRE_RANGE}
    responses = {
      "textDocument/prepareRename" => {"range" => WIRE_RANGE, "placeholder" => "old"},
      "textDocument/documentHighlight" => [{"range" => WIRE_RANGE, "kind" => 2}],
      "textDocument/prepareCallHierarchy" => [item],
      "textDocument/prepareTypeHierarchy" => [item.merge("tags" => [1])],
      "textDocument/linkedEditingRange" => {"ranges" => [WIRE_RANGE], "wordPattern" => "[a-z]+"},
      "textDocument/foldingRange" => [{"startLine" => 2, "startCharacter" => 3, "endLine" => 4, "endCharacter" => 0, "kind" => "region"}],
      "textDocument/selectionRange" => [{"range" => WIRE_RANGE, "parent" => {"range" => WIRE_RANGE}}],
      "textDocument/documentLink" => [{"range" => WIRE_RANGE, "target" => "https://example.com", "tooltip" => "Open"}],
      "textDocument/rangeFormatting" => [{"range" => WIRE_RANGE, "newText" => "formatted"}]
    }
    server = Sadr::Testing::FakeServer.new(responses: responses)
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    assert_equal "old", client.prepare_rename(URI, POSITION).await["placeholder"]
    assert_equal 2, client.document_highlight(URI, POSITION).await.first["kind"]
    assert_equal "Example", client.prepare_call_hierarchy(URI, POSITION).await.first["name"]
    assert_equal [1], client.prepare_type_hierarchy(URI, POSITION).await.first["tags"]
    assert_equal "[a-z]+", client.linked_editing_range(URI, POSITION).await["wordPattern"]
    assert_equal 4, client.folding_range(URI).await.first["endLine"]
    assert_equal WIRE_RANGE, client.selection_range(URI, [POSITION]).await.first["range"]
    assert_equal "https://example.com", client.document_link(URI).await.first["target"]
    assert_equal "formatted", client.range_formatting(URI, RANGE, tabSize: 2, insertSpaces: true).await.first["newText"]

    messages = server.messages
    positioned = messages.find { |message| message["method"] == "textDocument/documentHighlight" }
    assert_equal({"line" => 2, "character" => 3}, positioned.dig("params", "position"))
    selection = messages.find { |message| message["method"] == "textDocument/selectionRange" }
    assert_equal [{"line" => 2, "character" => 3}], selection.dig("params", "positions")
    formatting = messages.find { |message| message["method"] == "textDocument/rangeFormatting" }
    assert_equal 2, formatting.dig("params", "options", "tabSize")
  ensure
    client&.stop
  end

  def test_workspace_notifications_validate_and_normalize_values
    server = Sadr::Testing::FakeServer.new
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    settings = {ruby: {lint: true}}
    client.did_change_configuration(settings)
    settings[:ruby][:lint] = false
    client.did_change_watched_files([{uri: URI, type: 2}, {"uri" => URI, "type" => 3}])

    configuration = server.messages.find { |message| message["method"] == "workspace/didChangeConfiguration" }
    assert_equal true, configuration.dig("params", "settings", "ruby", "lint")
    watched = server.messages.find { |message| message["method"] == "workspace/didChangeWatchedFiles" }
    assert_equal [2, 3], watched.dig("params", "changes").map { |event| event["type"] }

    known, values = client.send(:built_in_request, "workspace/configuration",
      {"items" => [{"section" => "ruby.lint"}]})
    assert known
    assert_equal [true], values

    client.did_change_configuration([1, true, nil])
    known, values = client.send(:built_in_request, "workspace/configuration",
      {"items" => [{}, {"section" => "ruby.lint"}]})
    assert known
    assert_equal [[1, true, nil], nil], values

    [Object.new, 0x80000000, {"same" => 1, same: 2}].each do |invalid|
      assert_raises(Sadr::Error) { client.did_change_configuration(invalid) }
    end
    assert_raises(Sadr::Error) { client.did_change_watched_files([{"uri" => URI, "type" => 4}]) }
    assert_raises(Sadr::Error) { client.did_change_watched_files([{"uri" => "not a uri", "type" => 1}]) }
  ensure
    client&.stop
  end

  def test_new_wrappers_reject_malformed_server_results_without_stopping_client
    invalid = {
      "textDocument/prepareRename" => {"defaultBehavior" => "yes"},
      "textDocument/documentHighlight" => [{"range" => WIRE_RANGE, "kind" => 4}],
      "textDocument/prepareCallHierarchy" => [{"name" => "missing fields", "kind" => 5}],
      "textDocument/prepareTypeHierarchy" => [{"name" => "bad kind", "kind" => 27, "uri" => URI, "range" => WIRE_RANGE, "selectionRange" => WIRE_RANGE}],
      "textDocument/linkedEditingRange" => {"ranges" => [WIRE_RANGE, WIRE_RANGE]},
      "textDocument/foldingRange" => [{"startLine" => 5, "endLine" => 2}],
      "textDocument/selectionRange" => [],
      "textDocument/documentLink" => [{"range" => WIRE_RANGE, "target" => 5}],
      "textDocument/rangeFormatting" => [{"range" => {}, "newText" => "x"}]
    }
    server = Sadr::Testing::FakeServer.new(responses: invalid)
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    requests = [
      -> { client.prepare_rename(URI, POSITION) },
      -> { client.document_highlight(URI, POSITION) },
      -> { client.prepare_call_hierarchy(URI, POSITION) },
      -> { client.prepare_type_hierarchy(URI, POSITION) },
      -> { client.linked_editing_range(URI, POSITION) },
      -> { client.folding_range(URI) },
      -> { client.selection_range(URI, [POSITION]) },
      -> { client.document_link(URI) },
      -> { client.range_formatting(URI, RANGE, tabSize: 2, insertSpaces: true) }
    ]
    requests.each { |request| assert_raises(Sadr::Error) { request.call.await } }
    assert client.running?
    assert_equal({"ok" => true}, client.request("still-running", ok: true).await)
  ensure
    client&.stop
  end

  def test_null_properties_count_as_absent
    command = {"title" => "Run", "command" => "run", "arguments" => [nil, {"a" => nil}]}
    edit = {"changes" => nil, "documentChanges" => [{"textDocument" => {"uri" => URI, "version" => nil}, "edits" => []}]}
    server = Sadr::Testing::FakeServer.new(responses: {
      "initialize" => {"capabilities" => {"textDocumentSync" => 1, "positionEncoding" => nil}},
      "textDocument/hover" => {"contents" => "text", "range" => nil},
      "textDocument/codeAction" => [{"title" => "Fix", "command" => nil, "diagnostics" => nil, "edit" => edit, "data" => {"b" => nil}}, command.merge("tooltip" => nil)],
      "textDocument/documentLink" => [{"range" => WIRE_RANGE, "target" => nil, "data" => nil}],
      "textDocument/signatureHelp" => {"signatures" => [{"label" => "f(a)", "parameters" => nil}], "activeSignature" => nil, "activeParameter" => nil},
      "textDocument/selectionRange" => [{"range" => WIRE_RANGE, "parent" => nil}]
    })
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    assert_equal "utf-16", client.position_encoding
    assert_equal({"contents" => "text"}, client.hover(URI, POSITION).await)
    kept = {"title" => "Fix", "edit" => edit.slice("documentChanges"), "data" => {"b" => nil}}
    assert_equal [kept, command], client.code_action(URI, RANGE, {diagnostics: []}).await
    assert_equal [{"range" => WIRE_RANGE, "data" => nil}], client.document_link(URI).await
    assert_equal({"signatures" => [{"label" => "f(a)"}], "activeParameter" => nil}, client.signature_help(URI, POSITION).await)
    assert_equal WIRE_RANGE, client.selection_range(URI, [POSITION]).await.first["range"]
  ensure
    client&.stop
  end

  def test_deeply_nested_invalid_response_does_not_stop_the_client
    deep = {"contents" => 5}
    1000.times.reduce(deep) { |hash, _| hash["x"] = {} }
    client = Sadr::Testing::FakeClient.new(server: Sadr::Testing::FakeServer.new(responses: {"textDocument/hover" => deep, "ok" => true}))
    client.start

    assert_raises(Sadr::Error) { client.hover(URI, POSITION).await(timeout: 5) }
    assert_equal true, client.request("ok").await(timeout: 5)
  ensure
    client&.stop
  end

  def test_nullable_and_empty_results_allowed_by_the_protocol
    server = Sadr::Testing::FakeServer.new(responses: {
      "textDocument/prepareRename" => {"defaultBehavior" => false},
      "textDocument/selectionRange" => nil,
      "textDocument/linkedEditingRange" => {"ranges" => []}
    })
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    assert_equal false, client.prepare_rename(URI, POSITION).await["defaultBehavior"]
    assert_nil client.selection_range(URI, [POSITION]).await
    assert_equal [], client.linked_editing_range(URI, POSITION).await["ranges"]
  ensure
    client&.stop
  end

  def test_new_response_validators_enforce_cross_field_constraints
    selection_results = [
      [{"range" => {"start" => {"line" => 2, "character" => 4}, "end" => {"line" => 2, "character" => 5}}}],
      [{"range" => WIRE_RANGE, "parent" => {"range" => {"start" => {"line" => 2, "character" => 4}, "end" => {"line" => 2, "character" => 6}}}}]
    ]
    invalid_item = {"name" => "Example", "kind" => 5, "uri" => URI,
      "range" => WIRE_RANGE, "selectionRange" => OUTER_RANGE}
    server = Sadr::Testing::FakeServer.new(responses: {
      "textDocument/prepareRename" => {"range" => WIRE_RANGE},
      "textDocument/prepareCallHierarchy" => [invalid_item],
      "textDocument/selectionRange" => ->(_params, _message) { selection_results.shift }
    })
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    assert_raises(Sadr::Error) { client.prepare_rename(URI, POSITION).await }
    assert_raises(Sadr::Error) { client.prepare_call_hierarchy(URI, POSITION).await }
    2.times { assert_raises(Sadr::Error) { client.selection_range(URI, [POSITION]).await } }
    assert client.running?
  ensure
    client&.stop
  end

  def test_deep_selection_parents_are_rejected_without_recursion
    selection = {"range" => OUTER_RANGE}
    256.times { selection = {"range" => OUTER_RANGE, "parent" => selection} }

    refute Sadr::Client.allocate.send(:valid_selection_ranges?, [selection], [{line: 2, character: 3}])
  end

  def test_range_formatting_validates_and_snapshots_options
    server = Sadr::Testing::FakeServer.new(responses: {"textDocument/rangeFormatting" => []})
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    options = {tabSize: 2, insertSpaces: true, trimTrailingWhitespace: false}
    assert_equal [], client.range_formatting(URI, RANGE, options).await
    options[:tabSize] = -1
    sent = server.messages.find { |message| message["method"] == "textDocument/rangeFormatting" }
    assert_equal 2, sent.dig("params", "options", "tabSize")

    [{}, {tabSize: -1, insertSpaces: true}, {tabSize: 2, insertSpaces: nil},
      {tabSize: 2, insertSpaces: true, extension: []}].each do |invalid|
      assert_raises(Sadr::Error) { client.range_formatting(URI, RANGE, invalid) }
    end
  ensure
    client&.stop
  end

  def test_configuration_updates_are_safe_under_concurrent_input_mutation
    server = Sadr::Testing::FakeServer.new
    initial = {sequence: 99}
    client = Sadr::Testing::FakeClient.new(server: server, configuration: initial)
    initial[:sequence] = -1
    client.start
    inputs = Array.new(12) { |index| {sequence: index} }

    known, values = client.send(:built_in_request, "workspace/configuration", {"items" => [{}]})
    assert known
    assert_equal 99, values.first["sequence"]

    threads = inputs.map do |settings|
      Thread.new do
        client.did_change_configuration(settings)
        settings[:sequence] = -1
      end
    end
    threads.each { |thread| assert thread.join(2), "configuration update remained blocked" }

    notifications = server.messages.select { |message| message["method"] == "workspace/didChangeConfiguration" }
    assert_equal (0...12).to_a, notifications.map { |message| message.dig("params", "settings", "sequence") }.sort
    known, values = client.send(:built_in_request, "workspace/configuration", {"items" => [{}]})
    assert known
    assert_includes 0...12, values.first["sequence"]
  ensure
    threads&.each { |thread| thread.kill unless thread.join(0.1) }
    client&.stop
  end

  def test_initialization_advertises_new_client_capabilities
    server = Sadr::Testing::FakeServer.new
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    initialize = server.messages.find { |message| message["method"] == "initialize" }
    text = initialize.dig("params", "capabilities", "textDocument")
    %w[documentHighlight foldingRange selectionRange rename callHierarchy typeHierarchy documentLink linkedEditingRange rangeFormatting].each do |name|
      assert text.key?(name), "missing #{name} capability"
    end
    assert_equal true, text.dig("rename", "prepareSupport")
    assert_equal 1, text.dig("rename", "prepareSupportDefaultBehavior")
    workspace = initialize.dig("params", "capabilities", "workspace")
    assert_equal false, workspace.dig("didChangeConfiguration", "dynamicRegistration")
    assert_equal true, workspace.dig("didChangeWatchedFiles", "dynamicRegistration")
  ensure
    client&.stop
  end

  def test_declaration_on_type_formatting_and_inlay_hint_resolution
    hint = {"position" => {"line" => 0, "character" => 0}, "label" => "x"}
    server = Sadr::Testing::FakeServer.new(responses: {
      "textDocument/declaration" => {"uri" => URI, "range" => WIRE_RANGE},
      "textDocument/onTypeFormatting" => [{"range" => WIRE_RANGE, "newText" => "y"}],
      "inlayHint/resolve" => ->(params, _message) { params.merge("tooltip" => "resolved") }
    })
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    assert_equal URI, client.declaration(URI, POSITION).await["uri"]
    assert_equal "y", client.on_type_formatting(URI, POSITION, "\n", {tabSize: 2, insertSpaces: true}).await.first["newText"]
    sent = server.messages.last["params"]
    assert_equal ["\n", {"tabSize" => 2, "insertSpaces" => true}], sent.values_at("ch", "options")
    assert_equal "resolved", client.resolve_inlay_hint(hint).await["tooltip"]
    assert_raises(Sadr::Error) { client.resolve_inlay_hint({}).await }
    assert_raises(Sadr::Error) { client.on_type_formatting(URI, POSITION, 1, {tabSize: 2, insertSpaces: true}) }
  ensure
    client&.stop
  end

  def test_edits_before_saving_colors_and_workspace_symbol_resolution
    color = {"red" => 1, "green" => 0.5, "blue" => 0, "alpha" => 1}
    symbol = {"name" => "A", "kind" => 5, "location" => {"uri" => URI}}
    server = Sadr::Testing::FakeServer.new(responses: {
      "textDocument/willSaveWaitUntil" => [{"range" => WIRE_RANGE, "newText" => "y"}],
      "textDocument/documentColor" => [{"range" => WIRE_RANGE, "color" => color}],
      "textDocument/colorPresentation" => [{"label" => "red", "textEdit" => nil}],
      "workspaceSymbol/resolve" => ->(params, _message) { params.merge("location" => {"uri" => URI, "range" => WIRE_RANGE}) }
    })
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    assert_equal "y", client.will_save_wait_until(URI, reason: 3).await.first["newText"]
    assert_equal 3, server.messages.last.dig("params", "reason")
    found = client.document_color(URI).await.first
    assert_equal [{"label" => "red"}], client.color_presentation(URI, found["color"], found["range"]).await
    assert_equal({"textDocument" => {"uri" => URI}, "color" => color, "range" => WIRE_RANGE}, server.messages.last["params"])
    assert_equal WIRE_RANGE, client.resolve_workspace_symbol(symbol).await.dig("location", "range")
    assert_raises(Sadr::Error) { client.will_save_wait_until(URI, reason: 4) }
    assert_raises(Sadr::Error) { client.color_presentation(URI, color.merge("red" => 2), RANGE) }
  ensure
    client&.stop
  end

  def test_workspace_folder_changes_are_sent_and_answered
    server = Sadr::Testing::FakeServer.new
    client = Sadr::Testing::FakeClient.new(server: server, root: "/work/app")
    client.start
    client.did_change_workspace_folders(added: ["/work/lib", "/work/lib"])
    client.did_change_workspace_folders(added: ["/work/lib"], removed: ["/work/app"])

    event = server.messages.last.dig("params", "event")
    assert_equal [Sadr::Protocol.uri("/work/app")], event["removed"].map { |folder| folder["uri"] }
    folders = client.send(:built_in_request, "workspace/workspaceFolders", nil).last
    assert_equal [{uri: Sadr::Protocol.uri("/work/lib"), name: "lib"}], folders
    assert_raises(Sadr::Error) { client.did_change_workspace_folders(added: "/work/lib") }
  ensure
    client&.stop
  end

  def register(client, method, params)
    client.send(:receive, {"jsonrpc" => "2.0", "id" => "r", "method" => method, "params" => params}, nil)
    client.server.messages.last
  end

  def test_registered_file_watchers_decide_which_events_matter
    client = Sadr::Testing::FakeClient.new(root: "/work/app")
    client.start
    watchers = [
      {"globPattern" => "**/*.{rb,erb}"}, {"globPattern" => "config/**", "kind" => 4},
      {"globPattern" => {"baseUri" => Sadr::Protocol.uri("/shared"), "pattern" => "*.yml"}}
    ]
    registration = {"id" => "w", "method" => "workspace/didChangeWatchedFiles", "registerOptions" => {"watchers" => watchers}}
    refute client.watches_file?(Sadr::Protocol.uri("/work/app/a.rb"), 2)
    assert_nil register(client, "client/registerCapability", {"registrations" => [registration]}).fetch("result")

    assert_equal [registration], client.registrations
    watched = ->(path, type = 2) { client.watches_file?(Sadr::Protocol.uri(path), type) }
    assert watched.call("/work/app/a.rb")
    assert watched.call("/work/app/.hidden/b/c.erb")
    refute watched.call("/work/other/a.rb")
    refute watched.call("/work/app/config/x/y")
    assert watched.call("/work/app/config/x/y", 3)
    assert watched.call("/shared/a.yml")
    refute watched.call("/shared/b/a.yml")

    register(client, "client/unregisterCapability", {"unregisterations" => [{"id" => "w", "method" => "workspace/didChangeWatchedFiles"}]})
    assert_empty client.registrations
  ensure
    client&.stop
  end

  def test_malformed_and_oversized_registrations_are_refused
    client = Sadr::Testing::FakeClient.new
    client.start
    watch = lambda do |*globs|
      watchers = globs.map { |glob| {"globPattern" => glob} }
      [{"id" => "w", "method" => "workspace/didChangeWatchedFiles", "registerOptions" => {"watchers" => watchers}}]
    end

    [nil, [{}], watch.call(1), watch.call("{a,b}" * 30), watch.call("{a,b}" * 13, "{a,b}" * 13),
      watch.call({"baseUri" => "http://x/", "pattern" => "*"})].each do |registrations|
      response = register(client, "client/registerCapability", {"registrations" => registrations})
      assert_equal(-32603, response.dig("error", "code"))
    end
    assert_empty client.registrations
    assert client.running?
  ensure
    client&.stop
  end

  def test_file_operations_send_uris_and_return_checked_edits
    old, new = Sadr::Protocol.uri("/work/a.rb"), Sadr::Protocol.uri("/work/b.rb")
    edit = {"changes" => {URI => [{"range" => WIRE_RANGE, "newText" => "b"}]}}
    server = Sadr::Testing::FakeServer.new(responses: {
      "workspace/willRenameFiles" => edit, "workspace/willCreateFiles" => nil, "workspace/willDeleteFiles" => {"changes" => 1}
    })
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start

    assert_equal edit, client.will_rename_files(old => new).await(timeout: 1)
    assert_nil client.will_create_files([new]).await(timeout: 1)
    assert_raises(Sadr::Error) { client.will_delete_files([old]).await(timeout: 1) }
    client.did_rename_files(old => new)
    client.did_create_files([new])
    client.did_delete_files([old])

    sent = server.messages.to_h { |message| [message["method"], message["params"]] }
    %w[willRename didRename].each do |name|
      assert_equal({"files" => [{"oldUri" => old, "newUri" => new}]}, sent.fetch("workspace/#{name}Files"))
    end
    assert_equal({"files" => [{"uri" => new}]}, sent.fetch("workspace/didCreateFiles"))
    assert_equal({"files" => [{"uri" => old}]}, sent.fetch("workspace/didDeleteFiles"))
    assert_raises(Sadr::Error) { client.did_rename_files([old, new]) }
    assert_raises(Sadr::Error) { client.did_create_files(["not a uri"]) }
  ensure
    client&.stop
  end

  def test_file_operation_filters_decide_which_paths_matter
    filters = lambda do |*patterns|
      {"filters" => patterns.map { |pattern| pattern.is_a?(Hash) && pattern.key?("pattern") ? pattern : {"pattern" => pattern} }}
    end
    operations = {
      "willRename" => filters.call({"glob" => "**/*.{ts,js}", "matches" => "file"}, {"glob" => "**/lib", "matches" => "folder"},
        {"glob" => "**/work/**", "options" => {"ignoreCase" => true}}),
      "didRename" => filters.call({"scheme" => "untitled", "pattern" => {"glob" => "**"}}),
      "willDelete" => filters.call({"glob" => "{a,b}" * 30}, {"glob" => 1}, 2),
      "didDelete" => {"filters" => nil}
    }
    server = Sadr::Testing::FakeServer.new(capabilities:
      Sadr::Testing::FakeServer::DEFAULT_CAPABILITIES.merge("workspace" => {"fileOperations" => operations}))
    client = Sadr::Testing::FakeClient.new(server: server)
    wants = ->(operation, path, **options) { client.file_operation?(operation, Sadr::Protocol.uri(path), **options) }
    refute wants.call(:will_rename, "/x/a.ts")
    client.start

    assert wants.call(:will_rename, "/x/.y/a.ts")
    refute wants.call(:will_rename, "/x/a.ts", folder: true)
    refute wants.call(:will_rename, "/x/a.rb")
    assert wants.call(:will_rename, "/x/lib", folder: true)
    assert wants.call(:will_rename, "/WORK/x/a.rb")
    %i[did_rename will_delete did_delete will_create].each { |operation| refute wants.call(operation, "/x/a.ts") }
    assert_raises(Sadr::Error) { wants.call(:rename, "/x/a.ts") }
  ensure
    client&.stop
  end
end
