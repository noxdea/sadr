# frozen_string_literal: true

require_relative "test_helper"

class ClientStateTest < Minitest::Test
  URI = "file:///tmp/state.rb"
  POINT = Sadr::Position.new(line: 0, character: 0)
  AREA = Sadr::Range_.new(start: POINT, end: Sadr::Position.new(line: 0, character: 1))
  WIRE_AREA = {start: {line: 0, character: 0}, end: {line: 0, character: 1}}.freeze
  LEGEND = {"tokenTypes" => ["a"], "tokenModifiers" => []}.freeze
  LONG = "a#{"x" * 3000}"

  def setup = @clients = []
  def teardown = @clients.each(&:stop)

  def client(capabilities = Sadr::Testing::FakeServer::DEFAULT_CAPABILITIES, responses: {}, **options)
    server = Sadr::Testing::FakeServer.new(capabilities: capabilities, responses: responses)
    Sadr::Testing::FakeClient.new(server: server, **options).tap do |instance|
      @clients << instance
      instance.start
    end
  end

  def document(text: "abc", version: 0) = Sadr::Document.new(uri: URI, language_id: "ruby", version: version, text: text)
  def change(text = "x", range: nil) = [Sadr::ContentChange.new(range: range, text: text)]
  def sent(client) = client.server.messages.map { |message| message["method"] }

  # Hands the client a message as its transport does, and returns the client's reply to it.
  def receive(client, method, params = {}, id: "server")
    count = client.server.messages.length
    client.send(:receive, {"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}.compact, nil)
    client.server.messages.drop(count).find { |message| message["id"] == id && !message.key?("method") }
  end

  def assert_error(message, type = Sadr::Error, &block)
    assert_includes assert_raises(type, message, &block).message, message
  end

  def test_arguments_are_checked_before_anything_is_sent
    client = client()
    client.open(document)
    count = client.server.messages.length
    lens = {range: WIRE_AREA}
    {
      "handler required" => [-> { client.on("x") }],
      "expected a Document" => [-> { client.open(URI) }],
      "invalid URI" => ["", "relative", "file:///a b", "file:///a\0", 1].flat_map do |uri|
        [-> { client.open(document.with(uri: uri)) }, -> { client.change(uri, 1, change) }, -> { client.save(uri) }, -> { client.close(uri) }, -> { client.hover(uri, POINT) },
          -> { client.document_symbol(uri) }, -> { client.selection_range(uri, []) }, -> { client.watches_file?(uri, 1) }, -> { client.did_create_files([uri]) }]
      end,
      "language id must be a nonempty" => ["", 1].map { |id| -> { client.open(document.with(language_id: id)) } },
      "document version must be an unsigned" => [-1, "1", 0x80000000].map { |version| -> { client.open(document(version: version)) } },
      "document version must increase" => [0, "1"].map { |version| -> { client.change(URI, version, change) } },
      "content changes must be" => [[], 1].map { |changes| -> { client.change(URI, 1, changes) } },
      "expected a ContentChange" => [-> { client.change(URI, 1, [1]) }],
      "invalid LSP range" => [-> { client.change(URI, 1, change(range: AREA.with(start: AREA.end, end: AREA.start))) }],
      "change text must be valid UTF-8" => [-> { client.change(URI, 1, change(1)) }],
      "saved text must be valid UTF-8" => [-> { client.save(URI, text: 1) }],
      "document is not open" => [-> { client.change("file:///b", 1, change) }, -> { client.save("file:///b") }, -> { client.close("file:///b") }],
      "invalid save reason" => [0, 4, "1"].map { |reason| -> { client.will_save_wait_until(URI, reason: reason) } },
      "new name must be" => [-> { client.rename(URI, POINT, 1) }],
      "formatting options must be an object" => [-> { client.formatting(URI, 1) }],
      "code action context must be" => [-> { client.code_action(URI, AREA, 1) }],
      "color must be JSON" => [-> { client.color_presentation(URI, Object.new, AREA) }],
      "invalid color" => [-> { client.color_presentation(URI, {}, AREA) }],
      "positions must be an Array" => [-> { client.selection_range(URI, 1) }],
      "file events must be an Array" => [-> { client.did_change_watched_files({uri: URI, type: 1}) }],
      "invalid file event" => [1, [], {uri: URI}, {uri: URI, type: 0}, {uri: URI, type: 4}, {uri: URI, type: "1"}].map { |event| -> { client.did_change_watched_files([event]) } } +
        [0, 4, "1"].map { |type| -> { client.watches_file?(URI, type) } },
      "workspace folders must be an Array" => [-> { client.did_change_workspace_folders(removed: "/a") }],
      "path must be a String" => [-> { client.did_change_workspace_folders(added: [1]) }],
      "file URIs must be an Array" => [-> { client.did_delete_files(URI) }],
      "renamed files must map" => [-> { client.will_rename_files([[URI, URI]]) }],
      "previous result id must be" => [-> { client.diagnostic(URI, previous_result_id: 1) }],
      "query must be" => [-> { client.workspace_symbols(1) }],
      "document link must be JSON" => [-> { client.resolve_document_link(Object.new) }],
      "invalid document link" => [-> { client.resolve_document_link({}) }],
      "hierarchy item must be JSON" => [-> { client.type_hierarchy_subtypes(Object.new) }],
      "invalid hierarchy item" => [-> { client.type_hierarchy_subtypes({}) }],
      "command must be a nonempty" => ["", 1].map { |command| -> { client.execute_command(command) } },
      "arguments must be an Array" => [-> { client.execute_command("x", arguments: 1) }],
      "resolve value must be an object" => [-> { client.resolve_completion(1) }, -> { client.resolve_code_lens([lens]) }]
    }.each { |message, calls| calls.each { |call| assert_error(message, StandardError, &call) } }
    assert_equal count, client.server.messages.length

    [1, 2, 3].each { |reason| client.will_save_wait_until(URI, reason: reason) }
    client.did_change_watched_files([1, 2, 3].map { |type| {uri: URI, type: type} })
    refute client.watches_file?(URI, 1)
    client.color_presentation(URI, {red: 0, green: 0, blue: 0, alpha: 0}, AREA)
    client.type_hierarchy_subtypes({name: "A", kind: 5, uri: URI, range: WIRE_AREA, selectionRange: WIRE_AREA})
    client.did_delete_files([URI])
    assert_equal 7, client.server.messages.length - count
  end

  def test_json_values_have_limits
    client = client()
    nested = ->(depth, wrap) { depth.times.reduce(1) { |value, _| wrap.call(value) } }
    client.did_change_configuration([-0x80000000, 0x7fffffff, 0.5, nil, true, "x", {a: {"b" => []}}])
    [->(value) { [value] }, ->(value) { {"a" => value} }].each do |wrap|
      client.did_change_configuration(nested.call(100, wrap))
      cycle = wrap.call(nil)
      cycle.is_a?(Array) ? cycle[0] = cycle : cycle["a"] = cycle
      [nested.call(101, wrap), cycle].each { |value| assert_error("settings must be JSON") { client.did_change_configuration(value) } }
    end
    [-0x80000001, 0x80000000, Float::NAN, "\xFF", :x, {1 => 2}, {"\xFF" => 1}, {a: 1, "a" => 2}].each do |value|
      assert_error("settings must be JSON") { client.did_change_configuration([value]) }
    end
    options = {tabSize: 2, insertSpaces: true}
    [-0x80000000, 0x7fffffff, "x", false].each { |value| client.range_formatting(URI, AREA, options.merge(extra: value)) }
    [0.5, nil, []].each { |value| assert_error("invalid formatting options") { client.range_formatting(URI, AREA, options.merge(extra: value)) } }
  end

  def test_each_kind_of_synchronization_sends_what_the_server_asked_for
    all = %w[didOpen didChange didSave didClose].map { |name| "textDocument/#{name}" }
    {
      nil => [], 0 => [], 1 => all, 2 => all, {} => [], {"openClose" => true} => all.values_at(0, 3), {"openClose" => false, "change" => 1} => [all[1]],
      {"change" => 0, "save" => true} => [all[2]], {"save" => false} => [], {"save" => {}} => [all[2]], {"save" => {"includeText" => true}} => [all[2]]
    }.each do |mode, expected|
      client = client({"textDocumentSync" => mode}.compact)
      client.open(document)
      client.change(URI, 1, change("new"))
      client.save(URI)
      client.close(URI)
      assert_equal expected, sent(client).grep(/textDocument/), mode.inspect
      save = client.server.messages.find { |message| message["method"] == all[2] }
      assert_equal [mode == {"save" => {"includeText" => true}} ? "new" : nil], [save&.dig("params", "text")]
    end
  end

  def test_start_checks_what_the_server_can_do
    {
      "invalid text document synchronization mode" => [3, -1, "1", {"change" => 3}].map { |mode| {"textDocumentSync" => mode} },
      "unadvertised position encoding utf-8" => [{"positionEncoding" => "utf-8"}],
      "missing semantic token legend" => [1, true, {}, {"legend" => 1}].map { |provider| {"semanticTokensProvider" => provider} },
      "missing LSP property tokenModifiers" => [{"semanticTokensProvider" => {"legend" => {"tokenTypes" => []}}}],
      "invalid semantic token legend" => [{"semanticTokensProvider" => {"legend" => {"tokenTypes" => [1], "tokenModifiers" => []}}}]
    }.each do |message, cases|
      cases.each do |capabilities|
        client = Sadr::Testing::FakeClient.new(server: Sadr::Testing::FakeServer.new(capabilities: capabilities))
        assert_error(message) { client.start }
        assert_equal :failed, client.state
        refute client.transport.alive?
        assert_equal ["initialize"], sent(client)
      end
    end
  end

  def test_initialization
    server = Sadr::Testing::FakeServer.new
    server.define_singleton_method(:dispatch) do |message|
      super(message).each { |reply| reply["result"]["serverInfo"] = {"name" => "fake"} if message["method"] == "initialize" }
    end
    client = Sadr::Testing::FakeClient.new(server: server, initialization_options: {a: 1})
    client.start
    assert_equal({"name" => "fake"}, client.server_info)
    assert_equal %w[initialize initialized], sent(client)
    assert_equal [true, false], %w[textDocumentSync hoverProvider].map { |name| client.supports?(name) }
    params = server.messages.first["params"]
    assert_equal({"a" => 1}, params["initializationOptions"])

    dynamic, flags = [], {}
    walk = lambda do |value, path|
      next flags[path] = value unless value.is_a?(Hash)

      value.each do |key, item|
        key == "dynamicRegistration" ? (dynamic << path if item) : walk.call(item, [*path, key])
      end
    end
    walk.call(params["capabilities"], [])
    assert_equal [%w[workspace didChangeWatchedFiles]], dynamic
    assert_equal [%w[textDocument foldingRange lineFoldingOnly], %w[textDocument diagnostic relatedDocumentSupport],
      %w[textDocument semanticTokens overlappingTokenSupport], %w[textDocument semanticTokens multilineTokenSupport]], flags.select { |_, value| value == false }.keys
  end

  def test_a_stopped_client_refuses_work_and_forgets_documents
    pending = Sadr::Testing::FakeServer.new
    pending.define_singleton_method(:dispatch) { |message| message["method"] == "never" ? [] : super(message) }
    client = Sadr::Testing::FakeClient.new(server: pending)
    @clients << client
    calls = [-> { client.open(document) }, -> { client.change(URI, 1, change) }, -> { client.save(URI) }, -> { client.close(URI) },
      -> { client.did_change_configuration({}) }, -> { client.did_change_workspace_folders(added: ["/a"]) }]
    calls.each { |call| assert_error("language server is not running", &call) }
    assert_error("language server is not connected") { client.notify("x") }
    client.start
    client.open(document)
    receive(client, "textDocument/publishDiagnostics", {"uri" => URI, "diagnostics" => []}, id: nil)
    assert_equal [URI], client.diagnostics.keys
    waiting = client.request("never")
    client.stop

    assert_error("language server stopped") { waiting.await(timeout: 1) }
    assert_equal [:stopped, {}], [client.state, client.diagnostics]
    calls.each { |call| assert_error("language server is not running", &call) }
    client.start
    assert_error("document is not open") { client.change(URI, 1, change) }
    client.notify("custom", nil)
    assert_equal({"jsonrpc" => "2.0", "method" => "custom"}, pending.messages.last)
  end

  def test_semantic_tokens
    answers = []
    provider = {"legend" => LEGEND, "full" => {"delta" => true}}
    capabilities = {"textDocumentSync" => 1, "semanticTokensProvider" => provider}
    responses = %w[full full/delta].to_h { |name| ["textDocument/semanticTokens/#{name}", ->(*) { answers.shift }] }
    client = client(capabilities, responses: responses)
    ask = lambda do |answer, version: 0|
      answers.replace([answer])
      count = client.server.messages.length
      [client.semantic_tokens(URI, version: version).length, *client.server.messages.drop(count).map { |message| [message["method"][/\w+\z/], message.dig("params", "previousResultId")] }]
    end
    full = {"resultId" => "1", "data" => [0, 0, 1, 0, 0]}
    assert_equal [0], ask.call(full)
    client.open(document)
    assert_equal [0], ask.call(full, version: 1)
    assert_equal [0, ["full", nil]], ask.call(nil)
    assert_equal [1, ["full", nil]], ask.call(full.slice("data"))
    assert_equal [1, ["full", nil]], ask.call(full)
    assert_equal [1, ["delta", "1"]], ask.call({"resultId" => "2", "edits" => []})
    [{"edits" => [1]}, {"edits" => [{"start" => 0}]}, {"edits" => 1}, {"resultId" => 1, "data" => []}].each do |broken|
      assert_raises(Sadr::Error) { ask.call(broken) }
      assert_equal [1, ["full", nil]], ask.call(full)
    end
    receive(client, "workspace/semanticTokens/refresh", nil)
    assert_equal [1, ["full", nil]], ask.call(full)
    client.open(document(version: 3))
    assert_error("unexpected semantic token delta") { ask.call({"edits" => []}, version: 3) }

    [nil, {"legend" => LEGEND}, {"legend" => LEGEND, "full" => false}].each do |other|
      client = client({"textDocumentSync" => 1, "semanticTokensProvider" => other}.compact)
      client.open(document)
      assert_equal [0], ask.call(full)
    end
  end

  def test_diagnostics_from_the_server
    client = client()
    publish = lambda do |params|
      receive(client, "textDocument/publishDiagnostics", params, id: nil)
      client.errors.last&.message
    end
    [-0x80000000, 0x7fffffff].each { |version| assert_nil publish.call({"uri" => URI, "version" => version, "diagnostics" => []}) }
    assert_equal [], client.diagnostics[URI]
    client.open(document)
    assert_empty client.diagnostics
    {
      "invalid diagnostics notification" => [[], {}, {"uri" => URI, "diagnostics" => 1}],
      "invalid diagnostic version" => [-0x80000001, 0x80000000, "1"].map { |version| {"uri" => URI, "version" => version, "diagnostics" => []} },
      "invalid URI" => [{"uri" => "", "diagnostics" => []}],
      "invalid LSP diagnostics" => [{"uri" => URI, "diagnostics" => [{"range" => {}, "message" => 1}]}]
    }.each { |message, cases| cases.each { |params| assert_equal "Sadr::Error: #{message}", publish.call(params) } }
    assert_empty client.diagnostics
  end

  def test_requests_from_the_server
    client = client(root: "/work/app")
    assert_equal [{"uri" => Sadr::Protocol.uri("/work/app"), "name" => "app"}], receive(client, "workspace/workspaceFolders", nil)["result"]
    %w[window/workDoneProgress/create workspace/inlayHint/refresh].each { |method| assert_equal [true, nil], receive(client, method).then { |reply| [reply.key?("result"), reply["result"]] } }
    [1, {}].each { |items| assert_equal(-32603, receive(client, "workspace/configuration", {"items" => items}).dig("error", "code")) }
    assert_equal({"code" => -32601, "message" => "unsupported client request other"}, receive(client, "other")["error"])

    failing, answered, late = Array.new(3) { Sadr::Future.new(nil) }
    futures = {"failing" => failing.tap { failing.fulfill(error: Sadr::Error.new(LONG)) }, "answered" => answered.tap { answered.fulfill([1]) }, "late" => late}
    futures.each { |method, future| client.on(method) { future } }
    assert_equal({"code" => -32603, "message" => LONG[0, 2048]}, receive(client, "failing")["error"])
    assert_equal [1], receive(client, "answered")["result"]
    assert_nil receive(client, "late")
    seen = []
    client.on("event") { |params| seen << params }
    count = client.server.messages.length
    receive(client, "event", {"a" => 1}, id: nil)
    assert_equal [[{"a" => 1}], count], [seen, client.server.messages.length]

    client.on("broken") { raise LONG }
    errors = client.errors.length
    201.times { receive(client, "broken") }
    assert_equal [2, 200], [errors, client.errors.length]
    assert_equal "RuntimeError: #{LONG}"[0, 2048], client.errors.last.message

    client.notify("bare", nil)
    assert_equal %w[jsonrpc method], client.server.messages.last.keys
    client.errors.clear
    client.stop
    late.fulfill(1)
    assert_empty client.errors
  end

  def test_registrations
    client = client()
    register = ->(*registrations) { receive(client, "client/registerCapability", {"registrations" => registrations}) }
    watch = ->(options) { register.call({"id" => "w", "method" => "workspace/didChangeWatchedFiles", "registerOptions" => options}).key?("result") }
    watcher = ->(glob, **rest) { {"globPattern" => glob}.merge(rest.transform_keys(&:to_s)) }
    [{"watchers" => [watcher.call("a")] * 10_000}, {"watchers" => [watcher.call("a" * 8192, kind: 7)]}].each { |options| assert watch.call(options) }
    [nil, 1, {}, {"watchers" => 1}, *[1, [], {}, watcher.call(1), watcher.call("a" * 8193), watcher.call("a\0"), watcher.call("a", kind: "1"), watcher.call("a", kind: -1),
      watcher.call([]), watcher.call({"baseUri" => URI}), watcher.call({"baseUri" => URI, "pattern" => 1}), watcher.call({"baseUri" => 1, "pattern" => "a"})].map { |value| {"watchers" => [value]} },
      {"watchers" => [watcher.call("a")] * 10_001}, {"watchers" => [watcher.call("a")] * 9_999 + [watcher.call("{a,b}")]}].each { |options| refute watch.call(options), options.inspect[0, 80] }
    assert_equal ["Sadr::Error: invalid capability registration"], client.errors.map(&:message).uniq

    folder = {"uri" => Sadr::Protocol.uri("/shared"), "name" => "shared"}
    assert watch.call({"watchers" => [watcher.call("/other/*.rb"), watcher.call({"baseUri" => folder, "pattern" => "*.yml"})]})
    {"/other/a.rb" => true, "/other/a.yml" => false, "/shared/a.yml" => true, "/shared/a.rb" => false}.each do |path, watched|
      assert_equal watched, client.watches_file?(Sadr::Protocol.uri(path), 1), path
    end
    assert client.registrations.first.frozen?

    [1, [], {"id" => 1, "method" => "x"}, {"id" => "a", "method" => 1}, {"id" => "a"}].each { |registration| assert register.call(registration).key?("error") }
    [nil, 1, [1], [[]], [{}], [{"id" => 1}]].each do |removed|
      assert receive(client, "client/unregisterCapability", {"unregisterations" => removed}).key?("error")
      assert_equal "Sadr::Error: invalid capability unregistration", client.errors.last.message
    end
    assert register.call(*Array.new(9_999) { |index| {"id" => index.to_s, "method" => "x"} }).key?("result")
    assert_equal 10_000, client.registrations.length
    assert register.call({"id" => "more", "method" => "x"}).key?("error")
    assert_empty client.registrations
  end

  def test_file_operation_filters_have_limits
    wants = lambda do |filters|
      operations = {"didCreate" => {"filters" => filters}}
      client({"workspace" => {"fileOperations" => operations}}).file_operation?(:did_create, Sadr::Protocol.uri("/a"))
    end
    filter = ->(glob) { {"pattern" => {"glob" => glob}} }
    [[filter.call("/a")] * 10_000, [filter.call("/{a,#{"b" * 8187}}")]].each { |filters| assert wants.call(filters) }
    [[filter.call("/a")] * 10_001, [filter.call("/a")] * 9_999 + [filter.call("{b,c}")], [filter.call("/{a,#{"b" * 8188}}")]].each { |filters| refute wants.call(filters) }
  end

  def test_handlers_run_where_the_client_dispatches_them
    queue = []
    client = client(dispatch: ->(&block) { queue << block })
    seen = []
    client.on("event") { seen << :called }
    receive(client, "event", id: nil)
    assert_empty seen
    queue.shift.call
    assert_equal [:called], seen
    receive(client, "event", id: nil)
    client.stop
    queue.shift.call
    assert_equal [:called], seen

    broken = false
    client = client(dispatch: ->(&block) { broken ? raise("no loop") : block.call })
    broken = true
    assert_equal({"code" => -32603, "message" => "client dispatch failed"}, receive(client, "x")["error"])
    count = client.server.messages.length
    receive(client, "x", id: nil)
    assert_equal count, client.server.messages.length
    assert_equal ["RuntimeError: no loop"] * 2, client.errors.map(&:message)
  end

  def test_a_server_that_keeps_failing_is_restarted_three_times_with_growing_pauses
    starts = 0
    client = restarting_client do |message, _client|
      raise Sadr::Error, "cannot start" if message["method"] == "initialize" && (starts += 1) > 1
    end
    crash(client)
    wait_until { client.errors.length == 4 }
    sleep(0.05)
    assert_equal [4, :failed], [starts, client.state]
    [0.2, 0.4, 0.6].zip(@pauses) { |expected, pause| assert_in_delta expected, pause }
    assert_equal ["Sadr::Error: closed", *["Sadr::Error: cannot start"] * 3], client.errors.map(&:message)
  end

  def test_a_server_that_keeps_crashing_is_restarted_three_times_after_it_was_stable
    starts = 0
    client = restarting_client { |message, _client| starts += 1 if message["method"] == "initialize" }
    client.instance_variable_set(:@restarts, 2)
    client.instance_variable_set(:@running_since, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 181)
    1.upto(4) do |crashes|
      crash(client)
      wait_until { client.running? } if crashes < 4
    end
    sleep(0.05)
    assert_equal [4, :failed], [starts, client.state]
  end

  def test_a_new_server_starts_without_the_state_of_the_last_one
    answer = {"resultId" => "1", "data" => [0, 0, 1, 0, 0]}
    capabilities = {"textDocumentSync" => 1, "semanticTokensProvider" => {"legend" => LEGEND, "full" => {"delta" => true}}}
    client = restarting_client(capabilities, responses: {"textDocument/semanticTokens/full" => answer})
    use = lambda do
      client.semantic_tokens(URI, version: 0)
      assert_equal "textDocument/semanticTokens/full", sent(client).last
      assert_empty client.registrations
      receive(client, "client/registerCapability", {"registrations" => [{"id" => "a", "method" => "x"}]})
      assert_equal 1, client.registrations.length
    end
    client.open(document)
    use.call
    crash(client)
    wait_until { client.running? }
    use.call
  end

  def test_a_client_restarts_its_server_only_if_asked
    assert_equal :stopped, Sadr::Testing::FakeClient.new.state
    [client(), restarting_client(restart: false)].each do |client|
      pauses = []
      client.define_singleton_method(:sleep) { |seconds| pauses << seconds }
      crash(client)
      sleep(0.05)
      assert_equal [:failed, []], [client.state, pauses]
    end
    client = client()
    client.stop
    assert_equal %w[shutdown exit], sent(client).last(2)
  end

  private

  # A client that restarts its server at once, and keeps the pauses that it would have made.
  def restarting_client(capabilities = Sadr::Testing::FakeServer::DEFAULT_CAPABILITIES, responses: {}, restart: true)
    server = Sadr::Testing::FakeServer.new(capabilities: capabilities, responses: responses)
    client = Sadr::Testing::FakeClient.new(server: server, restart: restart)
    server.define_singleton_method(:dispatch) do |message|
      yield message, client if block_given?
      super(message)
    end
    pauses = @pauses = []
    client.define_singleton_method(:sleep) { |seconds| pauses << seconds }
    @clients << client
    client.start
    client
  end

  def crash(client) = client.send(:receive, nil, Sadr::Error.new("closed"))
end
