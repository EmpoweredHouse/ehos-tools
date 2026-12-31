defmodule Ehosctl.DbConnectTest do
  use Ehosctl.SignInCase

  alias Ehosctl.TestCA

  doctest Ehosctl.DataSession

  @now ~U[2026-10-28 12:00:00Z]
  @id "6f1c2a9e-5b7d-4c1e-9a2f-3d4e5f6a7b8c"
  @sessions "/api/v1/applications/ledger/environments/staging/sessions"
  @psql "/usr/local/bin/psql"
  @sleep "/bin/sleep"

  setup %{provider: provider, opts: opts} do
    stub_now(@now)
    FakeProvider.put_id_token_claims(provider, %{"auth_time" => DateTime.to_unix(@now)})

    data = ca("Data CA")
    gateway = ca("Gateway CA")

    api(provider, "GET", "/api/v1/data-ca", 200, %{
      "dataCa" => given(data),
      "gatewayCa" => given(gateway)
    })

    login!(provider, opts)

    stub(Ehosctl.OSMock, :find_executable, fn
      "psql" -> @psql
      "sleep" -> @sleep
    end)

    # A process that stands for the listener the tunnel's client starts.
    listener = spawn(fn -> Process.sleep(:infinity) end)
    stub(Ehosctl.TunnelMock, :port, fn ^listener -> 54_321 end)
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TunnelMock, :close, fn ^listener -> :ok end)
    api(provider, "DELETE", "/api/v1/sessions/#{@id}", 200, %{"session" => %{"id" => @id}})

    %{data: data, gateway: gateway, host: URI.parse(provider.issuer).host, listener: listener}
  end

  describe "db connect" do
    # The runner ends psql on a stop and leaves the stop for the command (`Ehosctl.Runner`).
    test "ends the session and exits 143 when stopped while psql runs", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      test = self()

      expect(Ehosctl.RunnerMock, :foreground, fn @psql, [], env ->
        files = env |> Map.new() |> Map.take(["PGPASSFILE", "PGSSLROOTCERT"]) |> Map.values()
        send(test, {:files, files})
        send(self(), {Ehosctl.Stop, :stopped})
        15
      end)

      {code, "", stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)
      assert_received {:files, files}

      assert {code, String.ends_with?(stderr, "✓ Ended the data session #{@id}.\n")} ==
               {143, true}

      assert Enum.map(files, &File.exists?/1) == [false, false]
      assert length(FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")) == 1
    end

    # psql ended on its own, and the stop came while ehosctl closed the tunnel and ended the session.
    test "exits 143 when stopped while it ends the session", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      expect(Ehosctl.RunnerMock, :foreground, fn @psql, [], _env -> 0 end)

      expect(Ehosctl.TunnelMock, :close, fn ^listener ->
        send(self(), {Ehosctl.Stop, :stopped})
        :ok
      end)

      {code, "", stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)

      assert {code, String.ends_with?(stderr, "✓ Ended the data session #{@id}.\n")} ==
               {143, true}

      assert length(FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")) == 1
    end

    test "opens a session with a verifier and a key, runs psql through the tunnel, and ends it",
         %{
           provider: provider,
           opts: opts,
           data: data,
           gateway: gateway,
           host: host,
           listener: listener
         } do
      answer_session(provider, session(host, data, gateway))
      test = self()

      expect(Ehosctl.TunnelMock, :listen, fn listen ->
        send(test, {:listen, listen})
        {:ok, listener}
      end)

      expect(Ehosctl.RunnerMock, :foreground, fn @psql, [], env ->
        # What psql reads while it runs: the password file and the data CA.
        env = Map.new(env)
        send(test, {:psql, env, File.read!(env["PGPASSFILE"]), File.read!(env["PGSSLROOTCERT"])})
        0
      end)

      {code, stdout, stderr} =
        ehosctl(["db", "connect", "ledger", "--env", "staging", "--ttl", "30m"], opts)

      assert {code, stdout} == {0, ""}

      assert stderr ==
               "✓ Opened the data session #{@id} on ledger in staging, to read, until 28 " <>
                 "October 2026, 13:00 UTC. psql starts.\n✓ Ended the data session #{@id}.\n"

      [%{body: body}] = json_requests(provider, "POST #{@sessions}")
      assert Map.keys(body) == ["level", "publicKey", "ttl", "verifier"]
      assert %{"level" => "read", "ttl" => 1800} = body
      assert body["verifier"] =~ ~r/\ASCRAM-SHA-256\$4096:/

      assert_received {:listen, listen}
      assert listen[:url] == "wss://data.#{host}/v1/sessions/#{@id}/tunnel"
      assert EhosTunnel.Key.public_key(listen[:key]) == body["publicKey"]
      assert listen[:cacerts] == [der(gateway)]
      assert Keyword.keys(listen) == [:url, :key, :cacerts, :on_event]

      assert_received {:psql, env, passfile, root_cert}

      [line_host, "54321", "apps", "ehos_s_abc", password] =
        passfile |> String.trim() |> String.split(":")

      assert line_host == "ehos-ledger-rw.ehos-data.svc"
      assert password =~ ~r/\A[A-Za-z0-9_-]{43}\z/
      refute JSON.encode!(body) =~ password
      assert root_cert == data.certificate

      assert Map.drop(env, ["PGPASSFILE", "PGSSLROOTCERT"]) == %{
               "PGHOST" => "ehos-ledger-rw.ehos-data.svc",
               "PGHOSTADDR" => "127.0.0.1",
               "PGPORT" => "54321",
               "PGDATABASE" => "apps",
               "PGUSER" => "ehos_s_abc",
               "PGSSLMODE" => "verify-full",
               "PGCHANNELBINDING" => "require",
               "PGREQUIREAUTH" => "scram-sha-256",
               "PGAPPNAME" => "ehosctl db connect",
               "PGOPTIONS" =>
                 "-c statement_timeout=5min -c lock_timeout=5s " <>
                   "-c idle_in_transaction_session_timeout=1min",
               "PGPASSWORD" => nil,
               "PGSERVICE" => nil,
               "PGSERVICEFILE" => nil,
               "PGSSLCERT" => nil,
               "PGSSLKEY" => nil,
               "PGSSLCRL" => nil,
               "PGSSLCRLDIR" => nil,
               "PGSSLNEGOTIATION" => nil,
               "PGTARGETSESSIONATTRS" => nil,
               "PGCONNECT_TIMEOUT" => nil,
               "PGGSSENCMODE" => nil,
               "PGSSLMINPROTOCOLVERSION" => nil
             }

      # The files are gone, and the session ended at EHOS.
      refute File.exists?(env["PGPASSFILE"])
      refute File.exists?(env["PGSSLROOTCERT"])
      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
    end

    test "says when the session had already ended, and when ehosctl could not end it", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      opened =
        "✓ Opened the data session #{@id} on ledger in staging, to read, until 28 October " <>
          "2026, 13:00 UTC. psql starts.\n"

      stub(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      stub(Ehosctl.RunnerMock, :foreground, fn @psql, [], _env -> 0 end)
      answer_session(provider, session(host, data, gateway))

      api(provider, "DELETE", "/api/v1/sessions/#{@id}", 409, %{"error" => "already_ended"})

      assert ehosctl(["db", "connect", "ledger", "--env", "staging", "--ttl", "30m"], opts) ==
               {0, "", opened <> "· The data session #{@id} had already ended.\n"}

      api(provider, "DELETE", "/api/v1/sessions/#{@id}", 503, %{"error" => "unavailable"})

      assert ehosctl(["db", "connect", "ledger", "--env", "staging", "--ttl", "30m"], opts) ==
               {0, "",
                opened <>
                  "! ehosctl could not end the data session #{@id}. EHOS ends it at its time in " <>
                  "any case.\n  To end it, run:\n    ehosctl db end #{@id} --installation localhost\n"}
    end

    test "starts psql in the schema EHOS names, quoted as an identifier", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, schemed(session(host, data, gateway), "Ledger.Q1"))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      test = self()

      expect(Ehosctl.RunnerMock, :foreground, fn @psql, [], env ->
        send(test, {:options, Map.new(env)["PGOPTIONS"]})
        0
      end)

      assert {0, "", _stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)

      assert_received {:options, options}

      assert options ==
               "-c statement_timeout=5min -c lock_timeout=5s " <>
                 ~s(-c idle_in_transaction_session_timeout=1min -c search_path="Ledger.Q1")
    end

    test "exits as psql exits, and opens a session that writes with --write", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      expect(Ehosctl.RunnerMock, :foreground, fn @psql, [], _env -> 2 end)

      {code, _stdout, stderr} =
        ehosctl(["db", "connect", "ledger", "--env", "staging", "--write"], opts)

      assert code == 2
      assert stderr =~ "to write"
      [%{body: body}] = json_requests(provider, "POST #{@sessions}")
      assert body["level"] == "write"
      refute Map.has_key?(body, "ttl")
    end

    test "ends a session whose answer names another gateway CA, and starts no psql", %{
      provider: provider,
      opts: opts,
      data: data,
      host: host
    } do
      answer_session(provider, session(host, data, ca("Gateway CA of someone else")))

      assert ehosctl(["db", "connect", "ledger", "--env", "staging"], opts) ==
               {1, "",
                "ehosctl: localhost gives a gateway CA with another key than the one ehosctl " <>
                  "keeps. ehosctl does not trust it, and refuses data sessions that use it.\n" <>
                  "What to do:\n" <>
                  "  If your installation's administrator told you that the key changed, and " <>
                  "gave you its fingerprint, run:\n" <>
                  "  ehosctl db trust-ca FINGERPRINT --installation localhost\n"}

      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
    end

    test "closes the listener and ends the session when the password file cannot be written", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      expect(Ehosctl.TunnelMock, :close, fn ^listener -> :ok end)
      dir = Ehosctl.SessionFiles.dir(opts[:state_dir])
      File.mkdir_p!(dir)
      File.chmod!(dir, 0o755)

      {1, "", stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)

      assert stderr =~ "so ehosctl does not keep the password of a data session there"
      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
    end

    test "ends the session when psql cannot be started", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)

      expect(Ehosctl.RunnerMock, :foreground, fn @psql, [], _env ->
        raise ErlangError, original: :enoent
      end)

      assert_raise ErlangError, fn ->
        ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)
      end

      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
      assert File.ls!(Ehosctl.SessionFiles.dir(opts[:state_dir])) == []
    end

    test "ends a session whose answer gives a CA that is not one certificate", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host
    } do
      two = %{data | certificate: data.certificate <> gateway.certificate}
      answer_session(provider, session(host, two, gateway))

      assert ehosctl(["db", "connect", "ledger", "--env", "staging"], opts) ==
               {1, "",
                "ehosctl: localhost gave a data CA that is not one certificate with its own " <>
                  "fingerprint, so ehosctl does not trust it.\n"}

      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
    end

    test "ends a session whose answer EHOS gave in another shape", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host
    } do
      answer_session(provider, %{session(host, data, gateway) | "expires_at" => 1_801_224_000})

      {code, "", stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)

      assert code == 1
      assert stderr =~ "answered with something ehosctl cannot read"
      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
    end

    test "ends a session whose answer names a schema that is not one name", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host
    } do
      answer_session(provider, schemed(session(host, data, gateway), ["ledger"]))

      {code, "", stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)

      assert code == 1
      assert stderr =~ "answered with something ehosctl cannot read"
      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
    end

    # The tunnel puts these words into a libpq string and a JDBC URL without quotes; a space, a
    # quote or an `&` would add a setting there, such as `sslmode=disable`.
    test "ends a session whose answer names a word a connection string cannot hold", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host
    } do
      for {field, word} <- [
            {"host", "ehos-ledger-rw sslmode=disable"},
            {"name", "apps&sslmode=disable"},
            {"user", "ehos_s_abc'"},
            {"schema", "Ledger Staging"}
          ] do
        answer_session(provider, put_in(session(host, data, gateway), ["database", field], word))

        {code, "", stderr} =
          ehosctl(["db", "tunnel", "ledger", "--env", "staging", "--json"], opts)

        assert {field, code, stderr =~ "answered with something ehosctl cannot read"} ==
                 {field, 1, true}
      end

      assert length(FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")) == 4
    end

    test "says how to end a session it refused, when EHOS does not end it", %{
      provider: provider,
      opts: opts,
      data: data,
      host: host
    } do
      answer_session(provider, session(host, data, ca("Gateway CA of someone else")))

      api(provider, "DELETE", "/api/v1/sessions/#{@id}", 503, %{
        "error" => "ehos_unavailable",
        "message" => "EHOS cannot answer now. Try again later."
      })

      {1, "", stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)

      # The command that takes the new key comes first; the one that ends the session is named.
      assert String.ends_with?(
               stderr,
               "use it. ehosctl could not end the data session #{@id}. EHOS ends it at its " <>
                 "time in any case. To end it, run: " <>
                 "`ehosctl db end #{@id} --installation localhost`.\nWhat to do:\n" <>
                 "  If your installation's administrator told you that the key changed, and " <>
                 "gave you its fingerprint, run:\n" <>
                 "  ehosctl db trust-ca FINGERPRINT --installation localhost\n"
             )
    end

    test "says how to end a session it could not listen for, when EHOS does not end it", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host
    } do
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:error, :eaddrinuse} end)

      api(provider, "DELETE", "/api/v1/sessions/#{@id}", 503, %{
        "error" => "ehos_unavailable",
        "message" => "EHOS cannot answer now. Try again later."
      })

      {1, "", stderr} = ehosctl(["db", "connect", "ledger", "--env", "staging"], opts)

      assert String.ends_with?(
               stderr,
               "ehosctl cannot listen on the loopback address for the data session " <>
                 "(address already in use). ehosctl could not end the data session #{@id}. " <>
                 "EHOS ends it at its time in any case.\nWhat to do:\n  To end it, run:\n" <>
                 "  ehosctl db end #{@id} --installation localhost\n"
             )
    end

    test "ends a session whose tunnel is not the installation's data gateway", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host
    } do
      session =
        put_in(
          session(host, data, gateway),
          ["tunnel", "url"],
          "wss://elsewhere.example.com/v1/sessions/#{@id}/tunnel"
        )

      answer_session(provider, session)

      assert ehosctl(["db", "connect", "ledger", "--env", "staging"], opts) ==
               {1, "",
                "ehosctl: EHOS gave a tunnel that is not the data gateway of the installation, " <>
                  "at data.#{host}. ehosctl does not use it.\n"}

      assert [_delete] = FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")
    end

    # eh-os D-170: EHOS opens no data session on a database outside the installation, and its
    # refusal names the groups to ask that database's administrator for; ehosctl links the guide
    # that says how the administrator gives that way.
    test "says a database outside the installation's refusal, in connect and tunnel",
         %{provider: provider, opts: opts} do
      said =
        "The database of ledger in staging is outside the installation, and EHOS opens no " <>
          "data session there. Ask the administrator of that database to make a role of your " <>
          "own a member of ehos_ledger_staging_read to read, or of ehos_ledger_staging_write " <>
          "to write, through its provider."

      api(provider, "POST", @sessions, 409, %{
        "error" => "outside_installation",
        "message" => said
      })

      guide =
        "The guide for the installation administrator says how to give a person a way to " <>
          "that data: https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md" <>
          "#give-a-person-a-way-to-an-applications-data-on-a-database-outside-the-installation"

      for command <- ["connect", "tunnel"] do
        assert ehosctl(["db", command, "ledger", "--env", "staging"], opts) ==
                 {1, "", "ehosctl: #{said}\n#{guide}\n"}
      end
    end

    test "says EHOS's refusal, and opens nothing", %{provider: provider, opts: opts} do
      api(provider, "POST", @sessions, 409, %{
        "error" => "too_many_sessions",
        "message" => "You opened 10 data sessions in the last hour. Try again later."
      })

      assert ehosctl(["db", "connect", "ledger", "--env", "staging"], opts) ==
               {1, "",
                "ehosctl: You opened 10 data sessions in the last hour. Try again later.\n"}
    end

    # eh-os D-203: in production, a session ends no later than the role binding it is held
    # through, 10 seconds before it.
    test "says that its role binding sets the end of a session, in connect and tunnel", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      # EHOS says it only in a production environment.
      session =
        Map.merge(session(host, data, gateway), %{
          "environment" => "production",
          "expires_at" => "2026-10-28T12:39:50Z",
          "ends_with_role_binding" => true
        })

      api(
        provider,
        "POST",
        "/api/v1/applications/ledger/environments/production/sessions",
        201,
        %{
          "session" => session
        }
      )

      stub(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      stub(Ehosctl.RunnerMock, :foreground, fn _program, _args, _env -> 0 end)

      said =
        "Opened the data session #{@id} on ledger in production, to read, until 28 October " <>
          "2026, 12:39 UTC. Your role binding there sets this end: the data session ends " <>
          "shortly before the role binding ends. If a person who manages role bindings there " <>
          "extends the role binding, a new data session can last longer."

      assert ehosctl(["db", "connect", "ledger", "--env", "production"], opts) ==
               {0, "", "✓ " <> said <> " psql starts.\n✓ Ended the data session #{@id}.\n"}

      {0, stdout, _stderr} = ehosctl(["db", "tunnel", "ledger", "--env", "production"], opts)

      assert [
               "✓ Opened the data session #{@id} on ledger in production, to read, until 28 " <>
                 "October 2026, 12:39 UTC.",
               "  Your role binding there sets this end: the data session ends shortly before " <>
                 "the role binding ends. If a person who manages role bindings there extends " <>
                 "the role binding, a new data session can last longer.",
               ""
               | _connection
             ] = String.split(stdout, "\n")
    end

    test "says EHOS's refusal when the role binding ends in less than a minute, and opens nothing",
         %{provider: provider, opts: opts} do
      said =
        "Your role binding there ends at 2026-10-28T12:00:40Z, in less than a minute, so EHOS " <>
          "opens no data session. Ask a person who manages role bindings there to extend it."

      api(
        provider,
        "POST",
        "/api/v1/applications/ledger/environments/production/sessions",
        409,
        %{
          "error" => "binding_ends",
          "message" => said
        }
      )

      # The moment as ehosctl shows each one.
      shown =
        "Your role binding there ends at 28 October 2026, 12:00 UTC, in less than a minute, so " <>
          "EHOS opens no data session. Ask a person who manages role bindings there to extend it."

      for command <- ["connect", "tunnel"] do
        assert ehosctl(["db", command, "ledger", "--env", "production"], opts) ==
                 {1, "", "ehosctl: #{shown}\n"}
      end
    end

    test "needs psql, a terminal, a kept CA and a duration, before it asks EHOS", %{
      provider: provider,
      opts: opts
    } do
      stub(Ehosctl.OSMock, :find_executable, fn _name -> nil end)

      assert ehosctl(["db", "connect", "ledger", "--env", "staging"], opts) ==
               {1, "",
                "ehosctl needs psql, the client of PostgreSQL, version 16 or later, to connect.\n" <>
                  "What to do:\n" <>
                  "  Install psql, or connect another client through a tunnel:\n" <>
                  "  ehosctl db tunnel ledger --env staging --installation localhost\n"}

      assert ehosctl(["db", "connect", "ledger", "--env", "staging", "--ttl", "30s"], opts) ==
               {2, "", "ehosctl: --ttl 30s is less than 1 minute. Give 1m or more.\n"}

      assert ehosctl(["db", "connect", "ledger", "--env", "staging", "--ttl", "soon"], opts) ==
               {2, "",
                "ehosctl: --ttl soon is not a duration. Give a number and a unit, such as 30m " <>
                  "or 2h.\n"}

      stub(Ehosctl.OSMock, :find_executable, fn _name -> @psql end)
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)

      assert ehosctl(["db", "connect", "ledger", "--env", "staging"], opts) ==
               {2, "",
                "ehosctl starts psql on your terminal to connect, and finds none.\n" <>
                  "What to do:\n" <>
                  "  Connect another client through a tunnel:\n" <>
                  "  ehosctl db tunnel ledger --env staging --installation localhost\n"}

      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)

      {:ok, _read, _written} =
        Config.update(opts[:config_dir], fn config ->
          {:ok, update_in(config.installations["localhost"], &Map.delete(&1, "data_ca"))}
        end)

      assert ehosctl(["db", "connect", "ledger", "--env", "staging"], opts) ==
               {1, "",
                "ehosctl keeps no data CA for localhost, so it cannot check a data session there.\n" <>
                  "  If the installation runs no data gateway, it opens no data session.\n" <>
                  "What to do:\n" <>
                  "  Sign in again, which keeps the CA:\n" <>
                  "  ehosctl login --installation localhost\n"}

      assert FakeProvider.requests(provider, "POST #{@sessions}") == []
    end
  end

  # T-18: in a GitHub Actions job the installation is `EHOSCTL_URL`, which no `--installation`
  # names and nobody signs in to.
  test "does not offer to sign in to the installation that EHOSCTL_URL gives", %{opts: opts} do
    url = {"EHOSCTL_URL", %{"url" => "https://ehos.ci.example", "via" => "EHOSCTL_URL"}}

    assert {:error, :failed, %Ehosctl.Failure{} = failure} =
             Ehosctl.DataSession.open(url, "ledger", "staging", "read", nil, opts)

    assert Ehosctl.Failure.sentence(failure) ==
             "EHOSCTL_URL names an installation that ehosctl keeps nothing for. " <>
               "Unset EHOSCTL_URL, and sign in with the address of the installation: " <>
               "`ehosctl login URL`."
  end

  describe "db tunnel" do
    test "prints the connection, waits at the terminal until Ctrl-C, and ends the session", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, schemed(session(host, data, gateway), "Ledger_Staging"))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      test = self()

      expect(Ehosctl.RunnerMock, :foreground, fn @sleep, ["3600"], [] ->
        send(test, :waited)
        130
      end)

      {code, stdout, stderr} = ehosctl(["db", "tunnel", "ledger", "--env", "staging"], opts)

      assert code == 0
      assert_received :waited

      # A terminal shows the announcement of the installation, then the end of the session: the
      # password stays in the password file, never on a screen that a recording or a share shows
      # (ehos-tools#1014).
      [_installation, "", "\e[32m✓\e[0m Ended the data session " <> _ended, ""] =
        String.split(stderr, "\n")

      [_all, passfile] = Regex.run(~r/Password +in the password file (\S+)/, stdout)
      [_all, root_cert] = Regex.run(~r/CA +(\S+)/, stdout)

      assert stdout ==
               """
               ✓ Opened the data session #{@id} on ledger in staging, to read, until 28 October 2026, 13:00 UTC.

               Connect a database client to it with these values
               Host       ehos-ledger-rw.ehos-data.svc
               Address    127.0.0.1
               Port       54321
               Database   apps
               User       ehos_s_abc
               Password   in the password file #{passfile}
               CA         #{root_cert}
               Schema     Ledger_Staging
               Options    -c statement_timeout=5min -c lock_timeout=5s -c idle_in_transaction_session_timeout=1min -c search_path="Ledger_Staging"

               libpq      host=ehos-ledger-rw.ehos-data.svc hostaddr=127.0.0.1 port=54321 dbname=apps user=ehos_s_abc sslmode=verify-full sslrootcert='#{root_cert}' passfile='#{passfile}' channel_binding=require options='-c statement_timeout=5min -c lock_timeout=5s -c idle_in_transaction_session_timeout=1min -c search_path="Ledger_Staging"'
               JDBC       jdbc:postgresql://127.0.0.1:54321/apps?user=ehos_s_abc&sslmode=verify-ca&sslrootcert=#{URI.encode_www_form(root_cert)}&channelBinding=require&currentSchema=%22Ledger_Staging%22

               The client must verify the server against the CA and require channel binding: libpq 13 or later, pgjdbc 42.7.12 or later. libpq also checks the host. A client that cannot give the host apart from the address, such as JDBC, checks the CA alone (verify-ca). Give it the options too.

               Press Ctrl-C to end the data session. Without a terminal, it lasts until its end.
               """

      refute File.exists?(root_cert)
    end

    test "without a terminal, and with no word from a tunnel, waits until the session's time", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      # A second before the session's end: the wait lasts that second.
      stub_now(~U[2026-10-28 12:59:59Z])
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)

      {microseconds, {0, _stdout, stderr}} =
        :timer.tc(fn -> ehosctl(["db", "tunnel", "ledger", "--env", "staging"], opts) end)

      assert stderr == "✓ Ended the data session #{@id}.\n"
      assert microseconds in 1_000_000..4_000_000
    end

    test "without a terminal, prints no password, and waits until the session ends", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      # The gateway closes a tunnel because the session was ended, before an hour is up.
      expect(Ehosctl.TunnelMock, :listen, fn listen ->
        listen[:on_event].({:closed, self(), %{code: 4001, end_reason: :revoked}})
        {:ok, listener}
      end)

      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)

      {0, stdout, stderr} = ehosctl(["db", "tunnel", "ledger", "--env", "staging"], opts)

      assert stderr ==
               "ehosctl: The data gateway closed a connection: you no longer hold a role that " <>
                 "gives this data session, so EHOS ended it.\n✓ Ended the data session #{@id}.\n"

      # The output goes to a file or a log: it names the password file, not the password.
      [_all, passfile] = Regex.run(~r/Password +in the password file (\S+)/, stdout)
      assert passfile =~ ~r/data-sessions\/\d+-\d+-#{@id}\.pgpass\z/

      # An EHOS older than 0.32 names no schema: the lines name none either.
      refute stdout =~ ~r/Schema|search_path|currentSchema/
    end

    test "at a terminal, ends the session and exits 143 when stopped while it waits", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      stub(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)

      stop = fn _program, _args, [] ->
        send(self(), {Ehosctl.Stop, :stopped})
        15
      end

      stub(Ehosctl.RunnerMock, :foreground, stop)
      stub(Ehosctl.RunnerMock, :foreground_on_stderr, stop)

      for json <- [[], ["--json"]] do
        {code, _stdout, stderr} =
          ehosctl(["db", "tunnel", "ledger", "--env", "staging" | json], opts)

        assert {json, code, stderr} == {json, 143, "✓ Ended the data session #{@id}.\n"}
      end

      assert length(FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")) == 2
    end

    # A script that started `db tunnel &` stops it with `kill $!`, or a process manager with
    # SIGTERM: either reaches `ehosctl` as a stop, here twice, as a repeated `kill` sends it.
    test "without a terminal, ends the session and exits 143 when stopped while it waits", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      expect(Ehosctl.TunnelMock, :close, fn ^listener -> :ok end)
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
      expect(Ehosctl.StopMock, :arm, fn -> stop_in_wait(self(), 2) end)

      {code, stdout, stderr} = ehosctl(["db", "tunnel", "ledger", "--env", "staging"], opts)
      [_all, passfile] = Regex.run(~r/Password +in the password file (\S+)/, stdout)
      [_all, root_cert] = Regex.run(~r/CA +(\S+)/, stdout)

      assert {code, stderr} == {143, "✓ Ended the data session #{@id}.\n"}
      assert {File.exists?(passfile), File.exists?(root_cert)} == {false, false}
      assert length(FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")) == 1
    end

    # Stopped after EHOS opened the session, before its wait: the session is ended at once, with no
    # document for a script to read, since it no longer opens anything.
    test "ends a session stopped before its wait, and prints none of its values", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, session(host, data, gateway))
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)

      expect(Ehosctl.TunnelMock, :listen, fn _listen ->
        send(self(), {Ehosctl.Stop, :stopped})
        {:ok, listener}
      end)

      assert ehosctl(["db", "tunnel", "ledger", "--env", "staging", "--json"], opts) ==
               {143, "", "✓ Ended the data session #{@id}.\n"}

      assert length(FakeProvider.requests(provider, "DELETE /api/v1/sessions/#{@id}")) == 1
    end

    # Stopped before EHOS was asked for a session: none is opened.
    test "opens no session when stopped before it asks EHOS for one", %{
      provider: provider,
      opts: opts
    } do
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)

      expect(Ehosctl.StopMock, :arm, fn ->
        send(self(), {Ehosctl.Stop, :stopped})
        :ok
      end)

      assert ehosctl(["db", "tunnel", "ledger", "--env", "staging", "--json"], opts) ==
               {143, "", ""}

      assert FakeProvider.requests(provider, "POST #{@sessions}") == []
    end

    test "with --json, prints the values as one JSON document, then waits", %{
      provider: provider,
      opts: opts,
      data: data,
      gateway: gateway,
      host: host,
      listener: listener
    } do
      answer_session(provider, schemed(session(host, data, gateway), "Ledger_Staging"))
      expect(Ehosctl.TunnelMock, :listen, fn _listen -> {:ok, listener} end)
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      test = self()

      # The document is whole on stdout when the wait starts, and all that the wait's terminal
      # shows goes to stderr.
      expect(Ehosctl.RunnerMock, :foreground_on_stderr, fn @sleep, ["3600"], [] ->
        {_input, printed} = StringIO.contents(Process.group_leader())
        send(test, {:printed_before_the_wait, printed})
        130
      end)

      {0, stdout, stderr} =
        ehosctl(["db", "tunnel", "ledger", "--env", "staging", "--json"], opts)

      assert %{"connection" => connection} = document = JSON.decode!(stdout)
      %{"passfile" => passfile, "ca" => root_cert} = connection
      assert passfile =~ ~r/data-sessions\/\d+-\d+-#{@id}\.pgpass\z/

      options =
        "-c statement_timeout=5min -c lock_timeout=5s -c idle_in_transaction_session_timeout=1min " <>
          ~s(-c search_path="Ledger_Staging")

      assert document == %{
               "session" => %{
                 "id" => @id,
                 "application" => "ledger",
                 "environment" => "staging",
                 "level" => "read",
                 "expires_at" => "2026-10-28T13:00:00Z",
                 "ends_with_role_binding" => false
               },
               "connection" => %{
                 "host" => "ehos-ledger-rw.ehos-data.svc",
                 "address" => "127.0.0.1",
                 "port" => 54_321,
                 "database" => "apps",
                 "user" => "ehos_s_abc",
                 "passfile" => passfile,
                 "ca" => root_cert,
                 "schema" => "Ledger_Staging",
                 "options" => options,
                 "libpq" =>
                   "host=ehos-ledger-rw.ehos-data.svc hostaddr=127.0.0.1 port=54321 dbname=apps " <>
                     "user=ehos_s_abc sslmode=verify-full sslrootcert='#{root_cert}' " <>
                     "passfile='#{passfile}' channel_binding=require options='#{options}'",
                 "jdbc" =>
                   "jdbc:postgresql://127.0.0.1:54321/apps?user=ehos_s_abc&sslmode=verify-ca" <>
                     "&sslrootcert=#{URI.encode_www_form(root_cert)}&channelBinding=require" <>
                     "&currentSchema=%22Ledger_Staging%22"
               }
             }

      assert_received {:printed_before_the_wait, ^stdout}
      assert stderr == "\e[32m✓\e[0m Ended the data session #{@id}.\n"
    end
  end

  describe "the events of a tunnel" do
    test "each one that a person must know is said" do
      host = "data.ehos.example.com"

      said =
        for event <- [
              {:open, self()},
              {:ended, self()},
              {:refused, self(), %{status: 403}},
              {:refused, self(), %{status: 409, end_reason: :expired}},
              {:refused, self(), %{status: 429}},
              {:refused, self(), %{status: 502}},
              {:refused, self(), %{status: 503}},
              {:closed, self(), %{code: 4001, end_reason: :revoked}},
              {:closed, self(), %{code: 4001, end_reason: :deployment}},
              {:closed, self(), %{code: 1001}},
              {:failed, self(), :timeout},
              {:failed, self(), %Mint.TransportError{reason: :econnrefused}}
            ],
            do: Ehosctl.DataSession.said(event, host)

      assert said == [
               nil,
               nil,
               "The data gateway refused a connection: the data session does not exist, or it " <>
                 "is not the session of this key.",
               "The data gateway refused a connection: the data session expired. Open a new one.",
               "The data gateway refused a connection: the data session has 3 connections " <>
                 "open, or the gateway is full. Close a connection, then try again.",
               "The data gateway cannot reach the database. Try again later.",
               "The data gateway opens no new connection, because EHOS does not answer it now. " <>
                 "Connections that are open stay open. Try again later.",
               "The data gateway closed a connection: you no longer hold a role that gives " <>
                 "this data session, so EHOS ended it.",
               "The data gateway closed a connection: a deployment of the application ended " <>
                 "the data session. Open a new one.",
               "The data gateway restarted and closed a connection. Connect again.",
               "The data gateway at data.ehos.example.com did not answer in time. Try again later.",
               "ehosctl could not reach the data gateway at data.ehos.example.com: connection refused"
             ]
    end
  end

  # EHOS 0.32 and later name the schema of the application's binding.
  defp schemed(session, schema),
    do: put_in(session, ["database", "schema"], schema)

  defp answer_session(provider, session),
    do: api(provider, "POST", @sessions, 201, %{"session" => session})

  defp session(host, data, gateway),
    do: %{
      "id" => @id,
      "application" => "ledger",
      "environment" => "staging",
      "level" => "read",
      "role" => "ehos_s_abc",
      "state" => "open",
      "opened_at" => "2026-10-28T12:00:00Z",
      "expires_at" => "2026-10-28T13:00:00Z",
      "ended_at" => nil,
      "end_reason" => nil,
      "tunnel" => %{
        "url" => "wss://data.#{host}/v1/sessions/#{@id}/tunnel",
        "protocol" => "ehos-tunnel.v1"
      },
      "database" => %{
        "host" => "ehos-ledger-rw.ehos-data.svc",
        "port" => 5432,
        "name" => "apps",
        "user" => "ehos_s_abc"
      },
      "dataCa" => given(data),
      "gatewayCa" => given(gateway)
    }

  defp ca(name) do
    pem = TestCA.certificate(name, :public_key.generate_key({:namedCurve, :secp256r1}))
    {:ok, key_sha256} = Ehosctl.DataCa.fingerprint(pem)
    %{certificate: pem, key_sha256: key_sha256}
  end

  defp der(%{certificate: pem}) do
    [{:Certificate, der, :not_encrypted}] = :public_key.pem_decode(pem)
    der
  end

  defp given(%{certificate: pem, key_sha256: key_sha256}),
    do: %{"certificate" => pem, "keySha256" => key_sha256}

  # Stops `command` `times` times once it waits for the session's end, the wait with no terminal.
  defp stop_in_wait(command, times) do
    spawn(fn ->
      waiting(command)
      for _time <- 1..times, do: send(command, {Ehosctl.Stop, :stopped})
    end)

    :ok
  end

  # Ends also once the command has, so that a command that never waits leaves no poller behind.
  defp waiting(command) do
    case Process.info(command, :current_function) do
      {:current_function, {Ehosctl.Db, :wait, 5}} ->
        :ok

      nil ->
        :ok

      _elsewhere ->
        Process.sleep(10)
        waiting(command)
    end
  end
end
