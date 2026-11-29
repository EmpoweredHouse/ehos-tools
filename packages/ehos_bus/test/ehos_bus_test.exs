defmodule EhosBusTest do
  # What the adapter does beyond `EhosContract.Bus.Suite`: how it splits a batch, what it does with
  # an answer a new try corrects and one it does not, and which options it refuses. Against
  # `EhosBus.TestProxy`.
  use ExUnit.Case, async: true

  alias EhosBus.TestProxy
  alias EhosContract.Bus.Message

  doctest EhosBus.Error

  setup do
    {server, url} = TestProxy.start(ack_wait: 100)
    %{server: server, bus: [url: url, wait_ms: 1_000, retry_after: 20]}
  end

  test "a batch of 250 messages goes to the proxy in requests of 100, 100 and 50",
       %{server: server, bus: bus} do
    assert EhosBus.publish(bus, for(_ <- 1..250, do: message("billing.invoice_issued.v1"))) ==
             :ok

    assert TestProxy.batches(server) == [100, 100, 50]
  end

  test "an empty batch sends nothing", %{server: server, bus: bus} do
    assert EhosBus.publish(bus, []) == :ok
    assert TestProxy.batches(server) == []
  end

  test "a batch stops at the first request a new try can correct, and says why",
       %{server: server, bus: bus} do
    TestProxy.fail(server, "/v1/publish", 503, "unavailable")

    assert EhosBus.publish(bus, for(_ <- 1..150, do: message("billing.invoice_issued.v1"))) ==
             {:error, {:proxy, 503, "unavailable"}}

    assert TestProxy.batches(server) == []
  end

  test "a consumer polls again after an error a new try corrects, and then delivers",
       %{server: server, bus: bus} do
    TestProxy.fail(server, "/v1/fetch", 503, "unavailable", 3)
    sent = message("billing.invoice_issued.v1")
    :ok = EhosBus.publish(bus, [sent])

    start_consumer(bus, "office.ledger:inbox:invoices", [sent.name])

    assert_receive {:delivered, ^sent}, 2_000
  end

  test "a name whose poll is refused waits, and the consumer's other names go on",
       %{server: server, bus: bus} do
    TestProxy.fail(server, "/v1/fetch", 403, "not_granted")
    sent = [message("billing.invoice_issued.v1"), message("billing.invoice_voided.v1")]
    :ok = EhosBus.publish(bus, sent)

    pid = start_consumer(bus, "office.ledger:inbox:invoices", Enum.map(sent, & &1.name))
    ref = Process.monitor(pid)

    assert_receive {:delivered, _message}, 2_000
    refute_receive {:delivered, _message}, 1_500
    refute_received {:DOWN, ^ref, :process, ^pid, _reason}
  end

  test "a message the adapter cannot read is left with the proxy, and the others are delivered",
       %{server: server, bus: bus} do
    good = message("billing.invoice_issued.v1")
    :ok = EhosBus.publish(bus, [good])
    TestProxy.put(server, [%{"id" => "bad", "name" => good.name, "payload" => "not a map"}])
    second = message("billing.invoice_issued.v1")
    :ok = EhosBus.publish(bus, [second])

    start_consumer(bus, "office.ledger:inbox:invoices", [good.name])

    assert_receive {:delivered, ^good}, 2_000
    assert_receive {:delivered, ^second}, 2_000
  end

  test "a message the poller did not ask for leaves it running", %{bus: bus} do
    sent = message("billing.invoice_issued.v1")
    pid = start_consumer(bus, "office.ledger:inbox:invoices", [sent.name])
    [{_id, poller, :worker, _modules}] = Supervisor.which_children(pid)

    send(poller, {:late_reply, make_ref()})
    # Answered once the poller has handled the message before it.
    :sys.get_state(poller, 5_000)
    :ok = EhosBus.publish(bus, [sent])

    assert_receive {:delivered, ^sent}, 2_000
    assert Process.alive?(poller)
  end

  test "a message whose acknowledgement fails comes again", %{server: server, bus: bus} do
    TestProxy.fail(server, "/v1/ack", 503, "unavailable")
    sent = message("billing.invoice_issued.v1")
    :ok = EhosBus.publish(bus, [sent])

    start_consumer(bus, "office.ledger:inbox:invoices", [sent.name])

    assert_receive {:delivered, ^sent}, 2_000
    assert_receive {:delivered, ^sent}, 2_000
  end

  test "a consumer in a long poll stops at once", %{bus: bus} do
    bus = Keyword.put(bus, :wait_ms, 10_000)
    pid = start_consumer(bus, "office.ledger:inbox:invoices", ~w(billing.a.v1 billing.b.v1))
    # Each poller is in its poll by now.
    Process.sleep(200)
    started = System.monotonic_time(:millisecond)

    :ok = Supervisor.stop(pid)

    assert System.monotonic_time(:millisecond) - started < 1_000
  end

  test "a refused acknowledgement leaves the poller running, and the message comes again",
       %{server: server, bus: bus} do
    TestProxy.fail(server, "/v1/ack", 403, "not_granted")
    sent = message("billing.invoice_issued.v1")
    :ok = EhosBus.publish(bus, [sent])
    pid = start_consumer(bus, "office.ledger:inbox:invoices", [sent.name])
    [{_id, poller, :worker, _modules}] = Supervisor.which_children(pid)

    assert_receive {:delivered, ^sent}, 2_000
    assert_receive {:delivered, ^sent}, 2_000
    assert Process.alive?(poller)
  end

  test "a publish whose answer does not come within its timeout is an error",
       %{server: server, bus: bus} do
    TestProxy.stall(server, "/v1/publish", 3_000)
    started = System.monotonic_time(:millisecond)

    assert EhosBus.publish(bus ++ [publish_timeout: 1_000], [message("billing.x.v1")]) ==
             {:error, {:transport, :timeout}}

    assert System.monotonic_time(:millisecond) - started < 2_000
  end

  test "a consumer of two names takes each", %{bus: bus} do
    sent = [message("billing.invoice_issued.v1"), message("billing.invoice_voided.v1")]
    :ok = EhosBus.publish(bus, sent)

    start_consumer(bus, "office.ledger:inbox:invoices", Enum.map(sent, & &1.name))

    for message <- sent, do: assert_receive({:delivered, ^message}, 2_000)
  end

  test "an option out of its bounds, or an address that is not http, is refused at once" do
    assert_raise NimbleOptions.ValidationError, fn ->
      EhosBus.publish([url: "http://proxy:8080", wait_ms: 30_001], [])
    end

    assert_raise NimbleOptions.ValidationError, fn ->
      EhosBus.consumer([url: "nats://proxy:4222"], %{name: "c", names: ["n"], handler: & &1})
    end

    assert_raise NimbleOptions.ValidationError, fn -> EhosBus.publish([], []) end

    assert_raise NimbleOptions.ValidationError, fn ->
      EhosBus.publish([url: "http://proxy:8080", wait_ms: 0], [])
    end

    assert_raise NimbleOptions.ValidationError, fn ->
      EhosBus.publish([url: "http://proxy:8080", publish_timeout: 15_000], [])
    end

    assert_raise NimbleOptions.ValidationError, fn ->
      EhosBus.publish([url: "http://proxy:8080", retry_after: 60_000], [])
    end
  end

  test "the release file names the package, its version and the commit, and no interface" do
    commit = String.duplicate("a", 40)

    assert EhosBus.release(commit) == %{
             "schema" => "ehos.release/v1",
             "component" => "ehos_bus",
             "version" => to_string(Application.spec(:ehos_bus, :vsn)),
             "commit" => commit,
             "produces" => [],
             "accepts" => [],
             "requires" => %{}
           }
  end

  # Starts a consumer that tells the test each message it takes, and acknowledges it.
  defp start_consumer(bus, name, names) do
    test = self()

    handler = fn message ->
      send(test, {:delivered, message})
      :ack
    end

    start_supervised!(EhosBus.consumer(bus, %{name: name, names: names, handler: handler}))
  end

  defp message(name) do
    id = "#{System.unique_integer([:positive])}/#{name}"
    %Message{id: id, key: id, name: name, correlation_id: "run-1", payload: %{"n" => 1}}
  end
end
