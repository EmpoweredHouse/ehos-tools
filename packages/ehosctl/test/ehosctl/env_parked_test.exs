defmodule Ehosctl.EnvParkedTest do
  use Ehosctl.SignInCase

  @path "/api/v1/environments/staging"
  @message %{
    "sequence" => 3,
    "consumer" => "office_sledger",
    "application" => "office",
    "event" => "billing.invoice_issued.v1",
    "engine_consumer" => "office.ledger:inbox:invoices",
    "id" => "event-5",
    "published_at" => "2026-12-04T09:00:00Z",
    "parked_at" => "2026-12-04T10:00:00Z",
    "deliveries" => 10,
    "reason" => nil
  }

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  defp environment(parked),
    do: %{
      "environment" => %{
        "name" => "staging",
        "type" => "production",
        "bindings" => [],
        "events_parked" => parked
      }
    }

  defp parked(fields \\ %{}),
    do:
      Map.merge(
        %{
          "count" => 1,
          "full" => false,
          "unseen" => 0,
          "messages" => [@message],
          "lost" => [],
          "requested" => []
        },
        fields
      )

  describe "env parked list" do
    test "lists the parked messages, and --json keeps them", %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, environment(parked()))

      {0, stdout, ""} = ehosctl(["env", "parked", "list", "staging"], opts)

      assert stdout =~ "staging: 1 parked messages"
      assert stdout =~ "office_sledger"
      assert stdout =~ "event-5"

      {0, json, ""} = ehosctl(["env", "parked", "list", "staging", "--json"], opts)

      assert %{"environment" => "staging", "events_parked" => %{"messages" => [message]}} =
               JSON.decode!(json)

      assert message == @message
    end

    test "says when the store is full, a request not done yet, and what was lost", %{
      provider: provider,
      opts: opts
    } do
      requested = [%{"id" => "r-1", "action" => "drop", "consumer" => "office_sledger"}]
      lost = [%{@message | "sequence" => nil}]

      api(
        provider,
        "GET",
        @path,
        200,
        environment(parked(%{"full" => true, "requested" => requested, "lost" => lost}))
      )

      {0, stdout, ""} = ehosctl(["env", "parked", "list", "staging"], opts)

      assert stdout =~ "! The store of parked messages is full."
      assert stdout =~ ~r/event-5 .* drop/
      assert stdout =~ "Lost: the stream dropped these messages"
    end

    test "says an answer it cannot read was not what was asked", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", @path, 200, environment(nil))
      assert {1, "", _stderr} = ehosctl(["env", "parked", "list", "staging"], opts)
    end
  end

  describe "env parked deliver and drop" do
    test "asks for one message, or each one of a consumer", %{provider: provider, opts: opts} do
      request = %{"id" => "r-1", "action" => "deliver", "consumer" => "c", "sequence" => 3}
      api(provider, "POST", @path <> "/parked", 202, %{"request" => request})

      assert ehosctl(["env", "parked", "deliver", "staging", "c", "--sequence", "3"], opts) ==
               {0,
                """
                ✓ Asked to deliver message 3 of c again.
                  The operator does it on its next pass.
                """, ""}

      request = %{"id" => "r-2", "action" => "drop", "consumer" => "c", "sequence" => nil}
      api(provider, "POST", @path <> "/parked", 202, %{"request" => request})

      assert {0, "✓ Asked to drop each parked message of c.\n" <> _rest, ""} =
               ehosctl(["env", "parked", "drop", "staging", "c", "--all"], opts)

      assert json_requests(provider, "POST " <> @path <> "/parked") == [
               posted(%{"action" => "deliver", "consumer" => "c", "sequence" => 3}),
               posted(%{"action" => "drop", "consumer" => "c", "sequence" => nil})
             ]
    end

    test "refuses to guess which messages", %{opts: opts} do
      said =
        "ehosctl: Say which messages: --sequence N for one, as `env parked list` gives it, or --all.\n"

      assert ehosctl(["env", "parked", "drop", "staging", "c"], opts) == {2, "", said}

      assert ehosctl(["env", "parked", "drop", "staging", "c", "--all", "--sequence", "3"], opts) ==
               {2, "", said}

      assert ehosctl(["env", "parked", "drop", "staging", "c", "--sequence", "0"], opts) ==
               {2, "", said}
    end

    test "prints EHOS's refusal in its words", %{provider: provider, opts: opts} do
      api(provider, "POST", @path <> "/parked", 403, %{
        "error" => "forbidden",
        "message" => "You cannot deliver again or drop this message."
      })

      assert ehosctl(["env", "parked", "drop", "staging", "c", "--all"], opts) ==
               {3, "", "ehosctl: You cannot deliver again or drop this message.\n"}
    end
  end

  defp posted(body),
    do: %{path: @path <> "/parked", query: %{}, body: body, content_type: "application/json"}
end
