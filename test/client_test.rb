# frozen_string_literal: true

require_relative "test_helper"

class ClientTest < Minitest::Test
  class BlockingWriter
    attr_reader :closed, :entered

    def initialize(io)
      @io = io
      @entered = Queue.new
      @closed = Queue.new
      @release = Queue.new
      @first = true
    end

    def write(value)
      if @first
        @first = false
        @entered << true
        @release.pop
      end
      @io.write(value)
    end

    def flush = @io.flush
    def closed? = @io.closed?

    def close
      @closed << true
      @release << true
      @io.close unless @io.closed?
    end
  end

  POSITION = Sadr::Position.new(line: 0, character: 2)
  RANGE = Sadr::Range_.new(start: POSITION, end: Sadr::Position.new(line: 0, character: 3))

  def with_client(restart: false, command: Sadr::Testing::FakeServer.command, **options)
    instance = Sadr::Client.new(command: command, restart: restart, **options)
    capabilities = instance.start(timeout: 3)
    assert_same capabilities, instance.capabilities
    yield instance
  ensure
    instance&.stop
  end

  def document(version: 0, text: "🙂a")
    Sadr::Document.new(uri: Sadr::Protocol.uri(File.expand_path("test.rb")), language_id: "ruby", version: version, text: text)
  end

  def probe(instance)
    instance.request("probe").await
  end

  def test_initialize_document_sync_semantic_delta_and_stale_diagnostics
    with_client do |client|
      assert client.running?
      assert_equal "Sadr", probe(client).find { |message| message["method"] == "initialize" }.dig("params", "clientInfo", "name")

      uri = client.open(document)
      first = client.semantic_tokens(uri, version: 0)
      assert_equal 1, first.first.length

      updated = client.change(uri, 1, [Sadr::ContentChange.new(range: RANGE, text: "new")])
      assert_equal "🙂new", updated.text
      assert_equal 2, client.semantic_tokens(uri, version: 1).first.length
      client.save(uri)

      messages = probe(client)
      change = messages.find { |message| message["method"] == "textDocument/didChange" }
      assert_equal({"line" => 0, "character" => 2}, change.dig("params", "contentChanges", 0, "range", "start"))
      save = messages.find { |message| message["method"] == "textDocument/didSave" }
      assert_equal "🙂new", save.dig("params", "text")

      client.request("server_notification", method: "textDocument/publishDiagnostics", params: {uri: uri, version: 0, diagnostics: []}).await
      refute client.diagnostics.key?(uri)
      client.request("server_notification", method: "textDocument/publishDiagnostics", params: {uri: uri, version: 1, diagnostics: []}).await
      assert_equal [], client.diagnostics[uri]

      client.close(uri)
      refute client.diagnostics.key?(uri)
      assert_raises(Sadr::Error) { client.change(uri, 2, [Sadr::ContentChange.new(range: nil, text: "x")]) }
    end
  end

  def test_invalid_publish_diagnostics_are_isolated_without_polluting_state
    with_client do |client|
      invalid_version_uri = Sadr::Protocol.uri(File.expand_path("invalid-version.rb"))
      legal_uri = Sadr::Protocol.uri(File.expand_path("legal-version.rb"))
      nullable_uri = Sadr::Protocol.uri(File.expand_path("nullable-version.rb"))
      initial_errors = client.errors.length

      client.request("server_notification", method: "textDocument/publishDiagnostics",
        params: {uri: "not a URI", diagnostics: []}).await
      client.request("server_notification", method: "textDocument/publishDiagnostics",
        params: {uri: invalid_version_uri, version: 0x80000000, diagnostics: []}).await
      client.request("server_notification", method: "textDocument/publishDiagnostics",
        params: {uri: legal_uri, version: -1, diagnostics: []}).await
      client.request("server_notification", method: "textDocument/publishDiagnostics",
        params: {uri: nullable_uri, version: nil, diagnostics: [
          {range: {start: {line: 0, character: 0}, end: {line: 0, character: 1}}, message: "m", severity: nil, code: nil, data: nil}
        ]}).await

      wait_until { client.errors.length == initial_errors + 2 }
      refute client.diagnostics.key?("not a URI")
      refute client.diagnostics.key?(invalid_version_uri)
      assert_equal [], client.diagnostics[legal_uri]
      assert_equal [%w[range message data]], client.diagnostics[nullable_uri].map(&:keys)
      assert client.running?
      assert probe(client).is_a?(Array)
    end
  end

  def test_public_request_wrappers_use_uri_positions_and_protocol_names
    with_client do |client|
      uri = client.open(document)
      position_methods = {
        completion: "completion", hover: "hover", definition: "definition",
        type_definition: "typeDefinition", implementation: "implementation",
        signature_help: "signatureHelp"
      }
      position_methods.each do |ruby_name, lsp_name|
        client.public_send(ruby_name, uri, POSITION).await
        request = probe(client).reverse.find { |message| message["method"] == "textDocument/#{lsp_name}" }
        assert_equal uri, request.dig("params", "textDocument", "uri")
        assert_equal({"line" => 0, "character" => 2}, request.dig("params", "position"))
      end

      client.references(uri, POSITION).await
      client.rename(uri, POSITION, "renamed").await
      client.document_symbol(uri).await
      client.formatting(uri, tabSize: 2).await
      client.code_action(uri, RANGE, diagnostics: []).await
      client.code_lens(uri).await
      client.inlay_hint(uri, RANGE).await
      client.diagnostic(uri, previous_result_id: "previous").await
      client.workspace_symbols("q").await
      assert_equal "x", client.resolve_completion("label" => "x").await["label"]
      assert_equal "quickfix", client.resolve_code_action("title" => "Fix", "kind" => "quickfix").await["kind"]
      lens = {"range" => {"start" => {"line" => 0, "character" => 0}, "end" => {"line" => 0, "character" => 1}}, "command" => {"title" => "Lens", "command" => "lens"}}
      assert_equal "lens", client.resolve_code_lens(lens).await.dig("command", "command")
      assert_equal [1], client.execute_command("run", arguments: [1]).await["arguments"]

      messages = probe(client)
      assert_equal true, messages.reverse.find { |message| message["method"] == "textDocument/references" }.dig("params", "context", "includeDeclaration")
      assert_equal "renamed", messages.reverse.find { |message| message["method"] == "textDocument/rename" }.dig("params", "newName")
      assert_equal 2, messages.reverse.find { |message| message["method"] == "textDocument/formatting" }.dig("params", "options", "tabSize")
      assert_equal "previous", messages.reverse.find { |message| message["method"] == "textDocument/diagnostic" }.dig("params", "previousResultId")
      assert_equal "q", messages.reverse.find { |message| message["method"] == "workspace/symbol" }.dig("params", "query")
    end
  end

  def test_full_sync_sends_the_final_document_text
    script = Sadr::Testing::FakeServer::SCRIPT.sub("change: 2", "change: 1")
    with_client(command: [RbConfig.ruby, "-e", script]) do |client|
      uri = client.open(document)
      client.change(uri, 1, [
        Sadr::ContentChange.new(range: RANGE, text: "new"),
        Sadr::ContentChange.new(range: nil, text: "final")
      ])
      change = probe(client).find { |message| message["method"] == "textDocument/didChange" }
      assert_equal [{"text" => "final"}], change.dig("params", "contentChanges")
    end
  end

  def test_server_requests_failures_cancellation_and_stderr_are_contained
    with_client(configuration: {"ruby" => {"lint" => true}}) do |client|
      assert_raises(Sadr::Error) { client.start }
      assert client.running?
      client.on("explode") { raise "boom" }
      client.on("error") { raise "error handler also failed" }
      assert client.request("server_request", method: "explode").await
      wait_until do
        probe(client).any? { |message| message["id"] == "server-1" && message.dig("error", "code") == -32603 }
      end

      client.request("server_request", method: "unknown").await
      assert probe(client).any? { |message| message["id"] == "server-1" && message.dig("error", "code") == -32601 }
      client.request("server_request", method: "workspace/configuration", params: {items: [{section: "ruby.lint"}]}).await
      assert probe(client).any? { |message| message["id"] == "server-1" && message["result"] == [true] }

      deferred = Sadr::Future.new(nil)
      client.on("deferred") { deferred }
      client.request("server_request", method: "deferred").await
      deferred.fulfill(false)
      assert probe(client).any? { |message| message["id"] == "server-1" && message["result"] == false }

      client.request("probe").then { raise "callback failed" }.await
      wait_until { client.errors.any? { |error| error.message.include?("callback failed") } }
      assert probe(client).is_a?(Array)

      client.request("never").tap { |future| assert_raises(Sadr::Timeout) { future.await(timeout: 0.01) } }
      assert probe(client).any? { |message| message["method"] == "$/cancelRequest" }
      client.request("stderr").await
      wait_until { client.transport.stderr_lines.length == 200 }
      assert client.transport.stderr_lines.all? { |line| line.bytesize <= 8192 }
      assert_operator client.errors.length, :>=, 1
      assert client.running?
    end
  end

  def test_deferred_reply_never_moves_to_a_replacement_transport
    entered = Queue.new
    release = Queue.new
    client = Sadr::Client.new(command: Sadr::Testing::FakeServer.command, restart: true)
    client.start(timeout: 3)
    deferred = Sadr::Future.new(nil)
    client.on("deferred") { deferred }
    client.request("server_request", method: "deferred").await
    source, first_line = Sadr::Client.instance_method(:reply).source_location
    lines = File.readlines(source)
    target_line = ((first_line - 1)...lines.length).find { |index| lines[index].include?("response = {jsonrpc:") } + 1
    trace = TracePoint.new(:line) do |event|
      next unless event.path == source && event.lineno == target_line

      entered << true
      release.pop
    end
    trace.enable
    replying = Thread.new { deferred.fulfill("old") }
    wait_until { !entered.empty? }
    entered.pop
    old_pid = client.transport.pid

    assert_raises(Sadr::Error) { client.request("crash").await }
    wait_until { client.running? && client.transport.pid != old_pid }
    release << true
    assert replying.join(3), "deferred reply remained blocked"
    refute probe(client).any? { |message| message["id"] == "server-1" }
  ensure
    trace&.disable
    release << true if release
    if replying && !replying.join(1)
      replying.kill
      replying.join(1)
    end
    client&.stop
  end

  def test_crash_restarts_and_reopens_documents_once
    with_client(restart: true) do |client|
      uri = client.open(document)
      pid = client.transport.pid
      assert_raises(Sadr::Error) { client.request("crash").await }
      wait_until { client.running? && client.transport.pid != pid }
      messages = probe(client)
      assert_equal 1, messages.count { |message| message["method"] == "textDocument/didOpen" && message.dig("params", "textDocument", "uri") == uri }

      client.change(uri, 1, [Sadr::ContentChange.new(range: nil, text: "new")])
      assert_equal 1, probe(client).count { |message| message["method"] == "textDocument/didChange" }
    end
  end

  def test_public_messages_are_rejected_while_starting
    entered = Queue.new
    release = Queue.new
    klass = Class.new(Sadr::Client) do
      define_method(:build_transport) do |epoch|
        value = super(epoch)
        if state == :starting
          entered << true
          release.pop
        end
        value
      end
    end
    client = klass.new(command: Sadr::Testing::FakeServer.command, restart: false)
    starter = Thread.new { client.start(timeout: 3) }
    wait_until { !entered.empty? }
    entered.pop
    refute client.running?
    assert_raises(Sadr::Error) { client.request("during_start").await }
    assert_raises(Sadr::Error) { client.notify("during_start") }
    assert_raises(Sadr::Error) { client.hover(document.uri, POSITION).await }

    release << true
    assert starter.join(3), "start remained blocked"
    starter.value
    refute probe(client).any? { |message| message["method"] == "during_start" || message["method"] == "textDocument/hover" }
  ensure
    release << true if release
    if starter && !starter.join(1)
      starter.kill
      starter.join(1)
    end
    client&.stop
  end

  def test_stop_tracks_a_spawned_transport_without_killing_the_start_caller
    entered = Queue.new
    release = Queue.new
    result = Queue.new
    existing_threads = Thread.list
    client = Sadr::Client.new(command: Sadr::Testing::FakeServer.command, restart: false)
    source, first_line = Sadr::Transport.instance_method(:initialize).source_location
    lines = File.readlines(source)
    spawn_line = ((first_line - 1)...lines.length).find { |index| lines[index].include?("on_spawn&.call") } + 1
    target_line = spawn_line + 1
    transport = nil
    trace = TracePoint.new(:line) do |event|
      next unless event.path == source && event.lineno == target_line

      transport = event.self
      entered << true
      release.pop
    end
    trace.enable
    starter = Thread.new do
      client.start(timeout: 3)
      result << nil
    rescue StandardError => error
      result << error
    end
    wait_until { !entered.empty? }
    entered.pop

    client.stop
    assert starter.alive?, "stop killed its caller thread"
    refute transport.alive?

    release << true
    assert starter.join(3), "start did not observe transport cancellation"
    assert_instance_of Sadr::Error, result.pop
    assert_equal :stopped, client.state
    wait_until { (Thread.list - existing_threads).empty? }
  ensure
    trace&.disable
    release << true if release
    if starter && !starter.join(1)
      starter.kill
      starter.join(1)
    end
    client&.stop
  end

  def test_running_stays_false_until_restart_reopens_every_document
    entered = Queue.new
    release = Queue.new
    klass = Class.new(Sadr::Client) do
      define_method(:notify_open) do |value|
        if state == :restarting
          entered << true
          release.pop
        end
        super(value)
      end
    end
    client = klass.new(command: Sadr::Testing::FakeServer.command, restart: true)
    client.start(timeout: 3)
    uri = client.open(document)

    2.times do
      assert_raises(Sadr::Error) { client.request("crash").await }
      wait_until { !entered.empty? }
      entered.pop
      assert_equal :restarting, client.state
      refute client.running?
      assert_raises(Sadr::Error) { client.request("during_restart").await }
      assert_raises(Sadr::Error) { client.notify("during_restart") }
      assert_raises(Sadr::Error) { client.hover(uri, POSITION).await }
      release << true
      wait_until { client.running? }
      messages = client.request("probe").await
      assert_equal 1, messages.count { |message| message["method"] == "textDocument/didOpen" }
      refute messages.any? { |message| message["method"] == "during_restart" || message["method"] == "textDocument/hover" }
    end
  ensure
    release << true if release
    client&.stop
  end

  def test_stop_cancels_a_restart_even_after_its_transport_is_created
    entered = Queue.new
    klass = Class.new(Sadr::Client) do
      define_method(:build_transport) do |epoch|
        value = super(epoch)
        if state == :restarting
          entered << value
          sleep(0.005) while value.alive?
        end
        value
      end
    end
    client = klass.new(command: Sadr::Testing::FakeServer.command, restart: true)
    client.start(timeout: 3)
    assert_raises(Sadr::Error) { client.request("crash").await }
    wait_until { !entered.empty? }
    restarted_transport = entered.pop
    restart = client.instance_variable_get(:@restart_thread)

    client.stop
    assert restart.join(3), "restart did not observe cancellation"
    assert_equal :stopped, client.state
    refute client.running?
    refute restarted_transport.alive?
  ensure
    client&.stop
  end

  def test_stop_reaps_a_restart_interrupted_between_spawn_and_tracking
    entered = Queue.new
    release = Queue.new
    existing_threads = Thread.list
    client = Sadr::Client.new(command: Sadr::Testing::FakeServer.command, restart: true)
    client.start(timeout: 3)
    source, first_line = Sadr::Transport.instance_method(:initialize).source_location
    lines = File.readlines(source)
    target_line = ((first_line - 1)...lines.length).find { |index| lines[index].include?("@pid = @process.pid") } + 1
    transport = nil
    trace = TracePoint.new(:line) do |event|
      next unless event.path == source && event.lineno == target_line

      transport = event.self
      entered << true
      release.pop
    end
    trace.enable

    assert_raises(Sadr::Error) { client.request("crash").await }
    wait_until { !entered.empty? }
    entered.pop
    restart = client.instance_variable_get(:@restart_thread)
    process = transport.instance_variable_get(:@process)

    client.stop
    assert restart.join(3), "interrupted restart thread remained alive"
    refute process.alive?
    wait_until { (Thread.list - existing_threads).empty? }
  ensure
    trace&.disable
    release << true if release
    transport&.close
    client&.stop
  end

  def test_an_older_overlapping_stop_cannot_clobber_a_new_lifecycle
    entered = Queue.new
    release = Queue.new
    begin_stop = Queue.new
    client = Sadr::Client.new(command: Sadr::Testing::FakeServer.command, restart: false)
    client.start(timeout: 3)
    source, first_line = Sadr::Client.instance_method(:stop).source_location
    lines = File.readlines(source)
    target_line = ((first_line - 1)...lines.length).find { |index| lines[index].include?("[transport, connecting]") } + 1
    first_stop = Thread.new do
      begin_stop.pop
      client.stop
    end
    trace = TracePoint.new(:line) do |event|
      next unless Thread.current == first_stop && event.path == source && event.lineno == target_line

      entered << true
      release.pop
    end
    trace.enable
    begin_stop << true
    wait_until { !entered.empty? }
    entered.pop

    second_stop = Thread.new { client.stop }
    assert second_stop.join(3), "second stop remained blocked"
    client.start(timeout: 3)
    replacement = client.transport
    release << true
    assert first_stop.join(3), "first stop remained blocked"
    assert client.running?
    assert_same replacement, client.transport
    assert probe(client).is_a?(Array)

    client.stop
    refute replacement.alive?
  ensure
    trace&.disable
    release << true if release
    [first_stop, second_stop].compact.each do |thread|
      next if thread.join(1)

      thread.kill
      thread.join(1)
    end
    client&.stop
  end

  def test_stop_prevents_a_queued_restart_from_creating_a_transport
    entered = Queue.new
    release = Queue.new
    built = Queue.new
    klass = Class.new(Sadr::Client) do
      define_method(:connect) do |**options|
        if options[:state] == :restarting
          entered << true
          release.pop
        end
        super(**options)
      end
      define_method(:build_transport) do |epoch|
        built << true if state == :restarting
        super(epoch)
      end
    end
    client = klass.new(command: Sadr::Testing::FakeServer.command, restart: true)
    client.start(timeout: 3)
    assert_raises(Sadr::Error) { client.request("crash").await }
    wait_until { !entered.empty? }
    entered.pop
    restart = client.instance_variable_get(:@restart_thread)

    client.stop
    release << true
    assert restart.join(3), "restart did not observe cancellation"
    assert built.empty?
    assert_equal :stopped, client.state
    refute client.running?
  ensure
    release << true if release
    client&.stop
  end

  def test_restart_is_not_lost_when_the_new_transport_fails_before_the_loop_exits
    client = Sadr::Client.new(command: Sadr::Testing::FakeServer.command, restart: true)
    client.start(timeout: 3)
    source, first_line = Sadr::Client.instance_method(:restart_loop).source_location
    lines = File.readlines(source)
    running_line = ((first_line - 1)...lines.length).find { |index| lines[index].include?("@state = :running") } + 1
    target_line = running_line + 3
    killed = Queue.new
    fired = false
    trace = TracePoint.new(:line) do |event|
      next unless !fired && event.path == source && event.lineno == target_line

      fired = true
      pid = client.transport.pid
      Process.kill("KILL", pid)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
      sleep(0.005) until client.state == :failed || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      killed << [pid, client.state]
    end
    trace.enable

    assert_raises(Sadr::Error) { client.request("crash").await }
    wait_until { !killed.empty? }
    pid, state = killed.pop
    assert_equal :failed, state
    wait_until { client.running? && client.transport.pid != pid }
  ensure
    trace&.disable
    client&.stop
  end

  def test_stale_transport_error_cannot_fail_a_replacement_connection
    entered = Queue.new
    release = Queue.new
    client = Sadr::Client.new(command: Sadr::Testing::FakeServer.command, restart: false)
    client.start(timeout: 3)
    epoch = client.instance_variable_get(:@epoch)
    source, first_line = Sadr::Client.instance_method(:receive).source_location
    lines = File.readlines(source)
    target_line = ((first_line - 1)...lines.length).find { |index| lines[index].include?("if error") } + 1
    begin_receive = Queue.new
    receiver = Thread.new do
      begin_receive.pop
      client.send(:receive, nil, Sadr::Error.new("stale transport"), epoch)
    end
    trace = TracePoint.new(:line) do |event|
      next unless Thread.current == receiver && event.path == source && event.lineno == target_line

      entered << true
      release.pop
    end
    trace.enable
    begin_receive << true
    wait_until { !entered.empty? }
    entered.pop

    client.stop
    client.start(timeout: 3)
    release << true
    assert receiver.join(3), "stale receiver remained blocked"
    assert client.running?
    assert probe(client).is_a?(Array)
  ensure
    trace&.disable
    release << true if release
    if receiver && !receiver.join(1)
      receiver.kill
      receiver.join(1)
    end
    client&.stop
  end

  def test_stale_semantic_response_cannot_repopulate_the_cache
    started = Queue.new
    with_client(env: {"SADR_SEMANTIC_DELAY" => "0.05"}) do |client|
      client.on("semantic_started") { started << true }
      uri = client.open(document)
      request = Thread.new { client.semantic_tokens(uri, version: 0) }
      wait_until { !started.empty? }
      started.pop
      client.change(uri, 1, [Sadr::ContentChange.new(range: nil, text: "new")])
      assert_equal [], request.value
      assert_equal 1, client.semantic_tokens(uri, version: 1).first.length

      messages = probe(client)
      assert_equal 2, messages.count { |message| message["method"] == "textDocument/semanticTokens/full" }
      assert_equal 0, messages.count { |message| message["method"] == "textDocument/semanticTokens/full/delta" }
    end
  end

  def test_only_the_latest_concurrent_semantic_request_updates_the_cache
    started = Queue.new
    first = nil
    with_client(env: {"SADR_SEMANTIC_REVERSE" => "1"}) do |client|
      client.on("semantic_started") { started << true }
      uri = client.open(document)
      first = Thread.new { client.semantic_tokens(uri, version: 0) }
      wait_until { !started.empty? }
      started.pop

      latest = client.semantic_tokens(uri, version: 0)
      assert first.join(3), "older semantic request remained blocked"
      assert_equal [], first.value
      assert_equal 2, latest.first.length
    end
  ensure
    if first && !first.join(1)
      first.kill
      first.join(1)
    end
  end

  def test_semantic_refresh_rejects_an_inflight_result_from_the_old_generation
    with_client(env: {"SADR_SEMANTIC_REFRESH" => "1"}) do |client|
      uri = client.open(document)
      assert_equal [], client.semantic_tokens(uri, version: 0)
      assert_equal 1, client.semantic_tokens(uri, version: 0).first.length

      messages = probe(client)
      assert_equal 2, messages.count { |message| message["method"] == "textDocument/semanticTokens/full" }
      assert_equal 0, messages.count { |message| message["method"] == "textDocument/semanticTokens/full/delta" }
    end
  end

  def test_semantic_refresh_invalidates_before_asynchronous_dispatch
    dispatches = Queue.new
    dispatch = ->(&block) { dispatches << block }
    with_client(env: {"SADR_SEMANTIC_REFRESH" => "1"}, dispatch: dispatch) do |client|
      uri = client.open(document)
      assert_equal [], client.semantic_tokens(uri, version: 0)
      assert_equal 1, dispatches.length
      assert_equal 1, client.semantic_tokens(uri, version: 0).first.length
    end
  end

  def test_stopping_closes_the_transport_while_a_document_write_is_blocked
    with_client do |client|
      uri = client.open(document)
      transport = client.transport
      writer = BlockingWriter.new(transport.instance_variable_get(:@stdin))
      transport.instance_variable_set(:@stdin, writer)
      change = Thread.new do
        client.change(uri, 1, [Sadr::ContentChange.new(range: nil, text: "new")])
      rescue Sadr::Error
        nil
      end
      wait_until { !writer.entered.empty? }

      stopping = Thread.new { client.stop }
      assert stopping.join(3), "stop remained blocked behind a document write"
      assert change.join(3), "document write did not unblock after transport close"
      refute writer.closed.empty?
    end
  end

  def test_stopping_closes_the_transport_while_a_request_write_is_blocked
    with_client do |client|
      transport = client.transport
      writer = BlockingWriter.new(transport.instance_variable_get(:@stdin))
      transport.instance_variable_set(:@stdin, writer)
      existing_threads = Thread.list
      request = Thread.new do
        client.request("probe").await
      rescue Sadr::Error
        nil
      end
      wait_until { !writer.entered.empty? }

      stopping = Thread.new { client.stop }
      assert stopping.join(4), "stop remained blocked behind a request write"
      assert request.join(3), "request write did not unblock after transport close"
      refute writer.closed.empty?
      wait_until { (Thread.list - existing_threads).empty? }
    end
  end

  def test_timeout_and_public_cancel_do_not_wait_for_a_blocked_writer
    blocked = nil
    with_client do |client|
      timed = client.request("never")
      cancelled = client.request("never")
      transport = client.transport
      writer = BlockingWriter.new(transport.instance_variable_get(:@stdin))
      transport.instance_variable_set(:@stdin, writer)
      blocked = Thread.new do
        client.request("probe")
      rescue Sadr::Error
        nil
      end
      wait_until { !writer.entered.empty? }

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_raises(Sadr::Timeout) { timed.await(timeout: 0.01) }
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert cancelled.cancel
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5

      client.stop
      assert blocked.join(3), "blocked writer did not stop"
    end
  ensure
    if blocked && !blocked.join(1)
      blocked.kill
      blocked.join(1)
    end
  end

  def test_invalid_utf8_inputs_do_not_mutate_document_state
    invalid = "\xFF".b
    with_client do |client|
      assert_raises(Sadr::Error) { client.open(document(text: invalid)) }
      assert_raises(Sadr::Error) do
        client.open(Sadr::Document.new(uri: document.uri, language_id: invalid, version: 0, text: "x"))
      end
      assert_raises(Sadr::Error) do
        client.open(Sadr::Document.new(uri: invalid, language_id: "ruby", version: 0, text: "x"))
      end

      base = document(text: "abc".b)
      binary = Sadr::Document.new(uri: base.uri.b, language_id: base.language_id.b, version: base.version, text: base.text)
      uri = client.open(binary)
      assert_equal Encoding::UTF_8, uri.encoding
      assert_raises(Sadr::Error) { client.change(uri, 1, [Sadr::ContentChange.new(range: nil, text: invalid)]) }
      assert_raises(Sadr::Error) { client.save(uri, text: invalid) }
      assert_raises(Sadr::Error) { client.rename(uri, POSITION, invalid) }
      assert_raises(Sadr::Error) { client.request("invalid", value: invalid).await }
      assert_raises(Sadr::Error) { client.notify("invalid", value: invalid) }
      updated = client.change(uri, 1, [Sadr::ContentChange.new(range: nil, text: "next".b)])
      assert_equal Encoding::UTF_8, updated.text.encoding
      assert_equal "next", updated.text

      messages = probe(client)
      assert_equal 1, messages.count { |message| message["method"] == "textDocument/didOpen" }
      assert_equal 1, messages.count { |message| message["method"] == "textDocument/didChange" }
      refute messages.any? { |message| message["method"] == "textDocument/didSave" || message["method"] == "textDocument/rename" }
    end
  end

  def test_invalid_wrapper_response_fails_only_its_future
    with_client(env: {"SADR_INVALID_METHOD" => "textDocument/hover"}) do |client|
      uri = client.open(document)
      assert_raises(Sadr::Error) { client.hover(uri, POSITION).await }
      assert probe(client).is_a?(Array)
      assert client.running?
    end
    with_client(env: {"SADR_INVALID_METHOD" => "textDocument/formatting"}) do |client|
      uri = client.open(document)
      assert_raises(Sadr::Error) { client.formatting(uri, tabSize: 2).await }
      assert client.running?
    end
  end

  def test_invalid_wrapper_elements_fail_only_their_futures
    with_client(env: {"SADR_INVALID_ELEMENTS" => "1"}) do |client|
      uri = client.open(document)
      requests = [
        -> { client.completion(uri, POSITION) },
        -> { client.definition(uri, POSITION) },
        -> { client.code_action(uri, RANGE, diagnostics: []) },
        -> { client.code_lens(uri) },
        -> { client.inlay_hint(uri, RANGE) },
        -> { client.diagnostic(uri) }
      ]
      requests.each { |request| assert_raises(Sadr::Error) { request.call.await } }
      assert probe(client).is_a?(Array)
      assert client.running?
    end
  end

  def test_invalid_nested_wrapper_structures_fail_only_their_futures
    with_client(env: {"SADR_INVALID_STRUCTURES" => "1"}) do |client|
      uri = client.open(document)
      requests = [
        -> { client.completion(uri, POSITION) },
        -> { client.hover(uri, POSITION) },
        -> { client.signature_help(uri, POSITION) },
        -> { client.document_symbol(uri) },
        -> { client.workspace_symbols("q") },
        -> { client.resolve_completion("label" => "x") },
        -> { client.code_lens(uri) }
      ]
      requests.each { |request| assert_raises(Sadr::Error) { request.call.await } }
      assert probe(client).is_a?(Array)
      assert client.running?
    end
  end

  def test_documents_and_changes_are_validated_at_the_boundary
    with_client do |client|
      assert_raises(Sadr::Error) { client.open(Object.new) }
      assert_raises(Sadr::Error) { client.open(Sadr::Document.new(uri: "", language_id: "ruby", version: 0, text: "x")) }
      uri = client.open(document)
      assert_raises(Sadr::Error) { client.change(uri, 0, [Sadr::ContentChange.new(range: nil, text: "x")]) }
      assert_raises(Sadr::Error) { client.change(uri, 1, []) }
      assert_raises(Sadr::Error) { client.change(uri, 1, [Object.new]) }
    end
  end

  def test_shutdown_and_exit_omit_parameters
    server = Sadr::Testing::FakeServer.new
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start
    client.stop

    lifecycle = server.messages.last(2)
    assert_equal %w[shutdown exit], lifecycle.map { |message| message["method"] }
    refute lifecycle.any? { |message| message.key?("params") }
  end

  def test_configuration_sections_below_a_scalar_are_null
    with_client(configuration: {"ruby" => "x", "a" => {"b" => 1}}) do |client|
      items = [{section: "ruby.lint"}, {section: "a.b"}, {section: "missing.x"}, {}]
      client.request("server_request", method: "workspace/configuration", params: {items: items}).await
      reply = probe(client).find { |message| message["id"] == "server-1" }

      assert_equal [nil, 1, nil, {"ruby" => "x", "a" => {"b" => 1}}], reply["result"]
    end
  end

  def test_a_rejected_semantic_delta_falls_back_to_full_tokens
    requests = []
    server = Sadr::Testing::FakeServer.new(
      capabilities: {"textDocumentSync" => 1, "semanticTokensProvider" => {
        "legend" => {"tokenTypes" => ["variable"], "tokenModifiers" => []}, "full" => {"delta" => true}
      }},
      responses: {
        "textDocument/semanticTokens/full" => lambda { |*|
          requests << :full
          {"resultId" => "1", "data" => [0, 0, 1, 0, 0]}
        },
        "textDocument/semanticTokens/full/delta" => lambda { |*|
          requests << :delta
          {"edits" => [{"start" => 99, "deleteCount" => 1}]}
        }
      }
    )
    client = Sadr::Testing::FakeClient.new(server: server)
    client.start
    uri = client.open(document)
    client.semantic_tokens(uri, version: 0)

    assert_raises(Sadr::Error) { client.semantic_tokens(uri, version: 0) }
    assert_equal 1, client.semantic_tokens(uri, version: 0).length
    assert_equal %i[full delta full], requests
  ensure
    client&.stop
  end

  def test_selection_ranges_nested_past_the_json_default_are_read
    range = {"start" => {"line" => 0, "character" => 0}, "end" => {"line" => 0, "character" => 1}}
    selection = {"range" => range}
    150.times { selection = {"range" => range, "parent" => selection} }
    body = JSON.generate({jsonrpc: "2.0", id: 1, result: [selection]}, max_nesting: 0)
    message = Sadr::Transport.read_message(StringIO.new("Content-Length: #{body.bytesize}\r\n\r\n#{body}"))
    client = Sadr::Testing::FakeClient.new(server: Sadr::Testing::FakeServer.new(
      responses: {"textDocument/selectionRange" => message["result"]}
    ))
    client.start

    assert_equal [selection], client.selection_range(document.uri, [Sadr::Position.new(line: 0, character: 0)]).await
  ensure
    client&.stop
  end

  def test_restart_budget_is_renewed_by_an_explicit_start_and_by_stable_uptime
    client = Sadr::Client.new(command: Sadr::Testing::FakeServer.command)
    client.instance_variable_set(:@restarts, 3)
    client.start(timeout: 5)
    first = client.transport
    client.request("crash")
    wait_until(timeout: 10) { client.running? && !client.transport.equal?(first) }

    second = client.transport
    client.instance_variable_set(:@restarts, 3)
    client.instance_variable_set(:@running_since, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 180)
    client.request("crash")
    wait_until(timeout: 10) { client.running? && !client.transport.equal?(second) }
  ensure
    client&.stop
  end
end
