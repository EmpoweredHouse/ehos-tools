defmodule EhosBus.ProxyImplTest do
  # Each answer of the proxy and its class (eh-os D-210): 200 is the answer, 4xx raises, 503 and
  # any other 5xx and a lost connection are an error a new try can correct. Against
  # `EhosBus.TestProxy`, which answers a status `fail/4` gives it.
  use ExUnit.Case, async: true

  alias EhosBus.{Options, ProxyImpl, TestProxy}
  alias EhosContract.Bus.Message

  setup do
    {server, url} = TestProxy.start(ack_wait: 100)
    %{url: url, server: server, opts: Options.validate!(url: url, wait_ms: 1_000)}
  end

  test "a published batch is in the proxy's stream, and is fetched and acknowledged",
       %{opts: opts} do
    sent = message("billing.invoice_issued.v1")

    assert ProxyImpl.publish([sent], opts) == :ok

    assert {:ok, [{^sent, ack}]} =
             ProxyImpl.fetch("office.ledger:inbox:invoices", sent.name, opts)

    assert ProxyImpl.ack(ack, opts) == :ok
  end

  test "a fetch with nothing to take answers no message", %{opts: opts} do
    assert ProxyImpl.fetch("office.ledger:inbox:invoices", "billing.nothing.v1", opts) ==
             {:ok, []}
  end

  test "a 4xx raises with the proxy's status, reason and words", %{opts: opts, server: server} do
    TestProxy.fail(server, "/v1/publish", 403, "not_approved")

    error =
      assert_raise EhosBus.Error, fn ->
        ProxyImpl.publish([message("billing.invoice_voided.v1")], opts)
      end

    assert error == %EhosBus.Error{
             status: 403,
             reason: "not_approved",
             message:
               "the bus proxy refused /v1/publish with 403 not_approved: the test proxy says no"
           }
  end

  test "a 4xx on a fetch or an acknowledgement raises too", %{opts: opts, server: server} do
    TestProxy.fail(server, "/v1/fetch", 403, "not_granted")
    TestProxy.fail(server, "/v1/ack", 400, "invalid")

    assert_raise EhosBus.Error, fn -> ProxyImpl.fetch("office.other", "billing.x.v1", opts) end
    assert_raise EhosBus.Error, fn -> ProxyImpl.ack("forged", opts) end
  end

  test "a 503 or another 5xx is an error with its status and reason",
       %{opts: opts, server: server} do
    TestProxy.fail(server, "/v1/publish", 503, "unavailable")
    TestProxy.fail(server, "/v1/fetch", 503, "busy")
    TestProxy.fail(server, "/v1/ack", 502, "bad_gateway")

    assert ProxyImpl.publish([message("billing.invoice_issued.v1")], opts) ==
             {:error, {:proxy, 503, "unavailable"}}

    assert ProxyImpl.fetch("office.ledger:inbox:invoices", "billing.x.v1", opts) ==
             {:error, {:proxy, 503, "busy"}}

    assert ProxyImpl.ack("ack-1", opts) == {:error, {:proxy, 502, "bad_gateway"}}
  end

  test "a redirect is an error with its status, not followed", %{opts: opts, server: server} do
    TestProxy.fail(server, "/v1/publish", 307, "moved")

    assert ProxyImpl.publish([message("billing.invoice_issued.v1")], opts) ==
             {:error, {:proxy, 307, "moved"}}
  end

  test "a proxy that does not answer is an error of the transport" do
    opts = Options.validate!(url: "http://localhost:1", wait_ms: 1_000)

    assert ProxyImpl.publish([message("billing.invoice_issued.v1")], opts) ==
             {:error, {:transport, :econnrefused}}
  end

  test "a payload JSON cannot carry raises before anything is sent", %{opts: opts, server: server} do
    assert_raise Protocol.UndefinedError, fn ->
      ProxyImpl.publish(
        [%{message("billing.invoice_issued.v1") | payload: %{"at" => self()}}],
        opts
      )
    end

    assert TestProxy.batches(server) == []
  end

  defp message(name) do
    id = "#{System.unique_integer([:positive])}/#{name}"
    %Message{id: id, key: id, name: name, correlation_id: "run-1", payload: %{"n" => 1}}
  end
end
