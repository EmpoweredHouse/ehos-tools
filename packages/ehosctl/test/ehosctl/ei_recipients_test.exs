defmodule Ehosctl.EiRecipientsTest do
  # `ehosctl ei-recipients` (EmpoweredHouse/ehos_contract#808): the systems outside the installation
  # that read what production applications export, and their keys, at `/api/v1/ei-recipients`.
  use Ehosctl.SignInCase

  import Bitwise
  import Hammox

  @path "/api/v1/ei-recipients"
  @id "0d6f8a52-5c6e-4b8e-9a51-6c1b0f3e2a10"
  @kid "nPzL5s0c7n0o2V4m1S8yqkq3vZ0b8uT6w1xR9dHfJkM"
  @older "Qm3kT8yV1cX6bN0zL4wR7sD2fG5hJ9pA_eUiOoYtB-c"
  # Never on the screen, in `--json` or in an error: the private half of a key.
  @private "the-private-half-of-the-key"

  @key %{
    "kid" => @kid,
    "notAfter" => "2030-04-15T10:00:00Z",
    "addedAt" => "2030-01-15T10:00:00Z"
  }
  @older_key %{
    "kid" => @older,
    "notAfter" => "2030-02-01T09:30:00Z",
    "addedAt" => "2029-02-01T09:30:00Z"
  }
  @recipient %{
    "id" => @id,
    "name" => "Empowered Intelligence",
    "clientId" => "recipient:#{@id}",
    "address" => "https://ei.ehos.example.com/",
    "pseudonymGeneration" => 1,
    "lastEnd" => "2030-04-15T10:00:00Z",
    "keys" => [@key]
  }
  @key_file %{
    "format" => "ehos.ei_key/v1",
    "recipient" => %{"id" => @id, "name" => "Empowered Intelligence"},
    "clientId" => "recipient:#{@id}",
    "tokenEndpoint" => "https://ehos.example.com/oauth/token",
    "roleAddress" => "https://ei.ehos.example.com/",
    "notAfter" => "2030-04-15T10:00:00Z",
    "privateJwk" => %{
      "kty" => "OKP",
      "crv" => "Ed25519",
      "x" => "the-public-half",
      "d" => @private,
      "kid" => @kid
    }
  }

  # EHOS's own sentences, as its API answers them (eh-os `docs/refusals.md`).
  @taken "A recipient has this name already. Give another name, or remove that recipient first."
  @two_keys "This recipient has two live keys already. Remove the key it no longer uses, then " <>
              "add the new key."

  setup %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
    login!(provider, opts)
    stub_now(~U[2030-01-20 08:00:00Z])
    dir = Path.join(tmp_dir, "work")
    File.mkdir_p!(dir)
    # Whatever the umask of who runs the tests.
    File.chmod!(dir, 0o755)

    %{opts: Keyword.put(opts, :dir, dir), key_file: Path.join(dir, "ei-key.json")}
  end

  test "says that an older EHOS has no recipients, and leaves no file", %{
    provider: provider,
    opts: opts
  } do
    api(provider, "GET", "/api/v1", 200, %{
      "component" => "ehos",
      "version" => "0.50.0",
      "produces" => ["ehos.api/v1"],
      "accepts" => [],
      "requires" => %{},
      "routes" => [%{"method" => "GET", "path" => "/api/v1/license"}]
    })

    for {method, argv} <- [
          {"GET", ~w(ei-recipients)},
          {"POST", ~w(ei-recipients add EI --key-file ei-key.json)},
          {"GET", ~w(ei-recipients remove EI --yes)},
          {"GET", ~w(ei-recipients keys add EI --key-file ei-key.json)},
          {"GET", ~w(ei-recipients keys remove EI #{@kid} --yes)}
        ] do
      api(provider, method, @path, 404, %{
        "error" => "no_route",
        "message" =>
          "EHOS's API has no route #{method} #{@path}. GET /api/v1 lists the routes that it has."
      })

      assert {argv, ehosctl(argv, opts)} ==
               {argv,
                {1, "",
                 "ehosctl: #{provider.issuer} runs EHOS 0.50.0, which has no `#{method} " <>
                   "#{@path}`: this command needs a later EHOS. The operator upgrades EHOS to " <>
                   "have it.\n"}}

      assert File.ls!(opts[:dir]) == []
    end
  end

  describe "ei-recipients" do
    test "lists each key of each recipient with its end, and says where the recipients read",
         %{provider: provider, opts: opts} do
      ended = %{@older_key | "notAfter" => "2030-01-02T09:30:00Z"}

      listed(provider, [
        Map.put(@recipient, "keys", [ended, @key]),
        %{@recipient | "id" => "7", "name" => "Quarterly report", "keys" => []}
      ])

      assert ehosctl(~w(ei-recipients), opts) ==
               {0,
                """
                RECIPIENT               KEY                                          ADDED                       ENDS
                Empowered Intelligence  Qm3kT8yV1cX6bN0zL4wR7sD2fG5hJ9pA_eUiOoYtB-c  1 February 2029, 09:30 UTC  ended 2 January 2030, 09:30 UTC
                Empowered Intelligence  nPzL5s0c7n0o2V4m1S8yqkq3vZ0b8uT6w1xR9dHfJkM  15 January 2030, 10:00 UTC  15 April 2030, 10:00 UTC
                Quarterly report        <none>                                       <none>                      <none>

                Quarterly report has no live key. Without an Enterprise license, a new key must end by 15 April 2030, 10:00 UTC.
                The recipients read at https://ei.ehos.example.com/.
                """, ""}
    end

    test "prints EHOS's answer with --json, kept to the fields it reads",
         %{provider: provider, opts: opts} do
      later = Map.merge(@recipient, %{"later" => 1, "keys" => [Map.put(@key, "later", 1)]})
      listed(provider, [later])

      assert {0, json, ""} = ehosctl(~w(ei-recipients --json), opts)
      assert JSON.decode!(json) == %{"recipients" => [@recipient]}
    end

    # EHOS measures a new key by each key that the recipient had, also by one that is not listed any
    # more. The shortest key lives a day.
    test "says of a recipient with no live key how long a new one can live without a license",
         %{provider: provider, opts: opts} do
      ended = %{@older_key | "notAfter" => "2030-01-02T09:30:00Z"}
      until = "Without an Enterprise license, a new key must end by "
      licensed = "To add one, the installation needs an Enterprise license."

      for {keys, last, said} <- [
            {[], "2030-02-01T09:30:00Z", until <> "1 February 2030, 09:30 UTC."},
            {[ended], "2030-01-21T08:00:00Z", until <> "21 January 2030, 08:00 UTC."},
            {[ended], "2030-01-21T07:59:59Z", licensed},
            {[ended], "2030-01-02T09:30:00Z", licensed}
          ] do
        listed(provider, [%{@recipient | "keys" => keys, "lastEnd" => last}])
        assert {0, list, ""} = ehosctl(~w(ei-recipients), opts)

        assert list =~
                 "\n\nEmpowered Intelligence has no live key. #{said}\nThe recipients read at "
      end

      for recipient <- [
            @recipient,
            %{@recipient | "keys" => [], "lastEnd" => nil},
            Map.delete(%{@recipient | "keys" => []}, "lastEnd"),
            # The list, and the removal of a key, need no such time.
            %{@recipient | "keys" => [], "lastEnd" => "soon"}
          ] do
        listed(provider, [recipient])
        assert {0, list, ""} = ehosctl(~w(ei-recipients), opts)
        refute list =~ "no live key"
      end
    end

    # A line break in a name would otherwise print a line that EHOS did not give.
    test "quotes what a terminal acts on in the name of a recipient",
         %{provider: provider, opts: opts} do
      listed(provider, [%{@recipient | "name" => "EI\nThe recipients read at", "keys" => []}])
      assert {0, list, ""} = ehosctl(~w(ei-recipients), opts)

      assert [_columns, row, "", line, _read_at, ""] = String.split(list, "\n")
      assert row =~ ~S("EI\nThe recipients read at"  <none>)
      assert line =~ ~S("EI\nThe recipients read at" has no live key. Without an Enterprise)
    end

    test "says how a recipient gets there when there is none", %{provider: provider, opts: opts} do
      listed(provider, [])

      assert ehosctl(~w(ei-recipients), opts) ==
               {0,
                """
                · No recipients.
                  A recipient shows here when an administrator adds it with `ehosctl ei-recipients add`.
                """, ""}
    end

    test "says that nobody can read where the installation does not run the role",
         %{provider: provider, opts: opts} do
      for recipient <- [%{@recipient | "address" => nil}, Map.delete(@recipient, "address")] do
        listed(provider, [recipient])
        assert {0, said, ""} = ehosctl(~w(ei-recipients), opts)

        assert said =~
                 "\n\nThe installation does not run the role ei, so no recipient can read. The " <>
                   "operator turns the role on with `ehosctl install --version VERSION --ei " <>
                   "--installation local`, or with the chart value ei.enabled. VERSION is the " <>
                   "version of EHOS that runs, which " <>
                   "`ehosctl versions --installation local` shows.\n"
      end
    end

    test "refuses an answer that is not a list of recipients", %{provider: provider, opts: opts} do
      for answer <- [
            %{"recipients" => [Map.delete(@recipient, "keys")]},
            %{"recipients" => [%{@recipient | "keys" => [%{@key | "notAfter" => "soon"}]}]},
            %{"recipients" => [%{@recipient | "id" => ".."}]},
            %{"recipients" => nil},
            %{}
          ] do
        api(provider, "GET", @path, 200, answer)

        assert ehosctl(~w(ei-recipients), opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end

    test "says EHOS's refusal in its words", %{provider: provider, opts: opts} do
      message =
        "Managing the recipients of the ei role needs ehos.ei_recipient.manage. Ask an " <>
          "administrator of EHOS to do it."

      api(provider, "GET", @path, 403, %{"error" => "forbidden", "message" => message})
      assert ehosctl(~w(ei-recipients), opts) == {3, "", "ehosctl: #{message}\n"}
    end
  end

  describe "ei-recipients add" do
    test "writes the key file, readable only by the user, and prints nothing of the private key",
         %{provider: provider, opts: opts, key_file: key_file} do
      test = self()

      FakeProvider.stub_api(provider, "POST", @path, fn _request ->
        # The place of the key file is there, empty and private, before EHOS makes the key.
        send(test, {:before, File.read!(key_file), File.stat!(key_file).mode &&& 0o777})
        {201, @key_file}
      end)

      argv = ["ei-recipients", "add", "Empowered Intelligence", "--key-file", "ei-key.json"]
      added = ehosctl(argv ++ ["--expires-in-days", "90"], opts)

      assert added ==
               {0,
                """
                ✓ Added the recipient Empowered Intelligence with its first key.
                  Key file   ei-key.json
                  Key        nPzL5s0c7n0o2V4m1S8yqkq3vZ0b8uT6w1xR9dHfJkM
                  Ends       15 April 2030, 10:00 UTC
                  Role ei    https://ei.ehos.example.com/

                ! The key file is a password for the person who connects the recipient: with it, a system reads what production applications export, until its key ends.
                  Give it only to that person. Then remove it from this computer. EHOS gives it one time. If you lose it, remove the key and add another one.
                """, ""}

      assert_received {:before, "", 0o600}
      assert JSON.decode!(File.read!(key_file)) == @key_file
      assert (File.stat!(key_file).mode &&& 0o777) == 0o600

      assert json_requests(provider, "POST " <> @path) == [
               json_request(@path, %{"name" => "Empowered Intelligence", "expiresInDays" => 90})
             ]
    end

    test "gives the key and its place with --json, and leaves the days to EHOS",
         %{provider: provider, opts: opts, key_file: key_file} do
      api(provider, "POST", @path, 201, @key_file)

      assert {0, json, ""} =
               ehosctl(~w(ei-recipients add EI --key-file ei-key.json --json), opts)

      assert JSON.decode!(json) == %{
               "recipient" => %{"id" => @id, "name" => "Empowered Intelligence"},
               "kid" => @kid,
               "notAfter" => "2030-04-15T10:00:00Z",
               "roleAddress" => "https://ei.ehos.example.com/",
               "secrets" => [
                 %{
                   "kind" => "ei_key_file",
                   "place" => "ei-key.json",
                   "keeper" => "one_person",
                   "new" => true
                 }
               ]
             }

      assert JSON.decode!(File.read!(key_file)) == @key_file

      assert json_requests(provider, "POST " <> @path) == [
               json_request(@path, %{"name" => "EI"})
             ]
    end

    test "writes over no file and through no link, and asks EHOS for no key then",
         %{provider: provider, opts: opts, key_file: key_file} do
      argv = ~w(ei-recipients add EI --key-file ei-key.json)

      exists =
        "ehosctl: ei-key.json exists. ehosctl writes over no file. EHOS made no key. Give " <>
          "another file with --key-file.\n"

      File.write!(key_file, "mine")
      assert ehosctl(argv, opts) == {2, "", exists}
      assert File.read!(key_file) == "mine"

      File.rm!(key_file)
      File.ln_s!(Path.join(opts[:dir], "elsewhere"), key_file)
      assert ehosctl(argv, opts) == {2, "", exists}

      assert ehosctl(~w(ei-recipients add EI --key-file no-such-folder/ei.json), opts) ==
               {1, "",
                "ehosctl cannot make no-such-folder/ei.json: no such file or directory. " <>
                  "EHOS made no key. Give another file with --key-file.\n"}

      assert File.ls!(opts[:dir]) == ["ei-key.json"]
      assert FakeProvider.requests(provider, "POST " <> @path) == []
    end

    test "makes no file where others can write to its folder, and asks EHOS for no key then",
         %{provider: provider, opts: opts} do
      File.chmod!(opts[:dir], 0o777)

      assert ehosctl(~w(ei-recipients add EI --key-file ei-key.json), opts) ==
               {1, "",
                "ehosctl cannot make ei-key.json: its group or others can write to its folder, " <>
                  "or its disk keeps no permissions, so they could read the key. EHOS made no " <>
                  "key. Give another file with --key-file.\n"}

      assert File.ls!(opts[:dir]) == []
      assert FakeProvider.requests(provider, "POST " <> @path) == []
    end

    test "refuses days that a key cannot have, before anything is sent or made",
         %{provider: provider, opts: opts} do
      for days <- ["0", "366", "-1", "ninety", "1.5", "+7", ""] do
        argv = ~w(ei-recipients add EI --key-file ei-key.json) ++ ["--expires-in-days=#{days}"]
        assert {2, "", stderr} = ehosctl(argv, opts)
        assert stderr =~ "a number of days from 1 to 365", days
      end

      assert File.ls!(opts[:dir]) == []
      assert FakeProvider.requests(provider, "POST " <> @path) == []
    end

    # Another recipient of the name would get other pseudonyms, so the way to a new key is said.
    test "offers another key, that lives as long, where the name is taken",
         %{provider: provider, opts: opts} do
      api(provider, "POST", @path, 409, %{"error" => "taken", "message" => @taken})
      argv = ~w(ei-recipients add EI --key-file ei-key.json)

      for {days, offered} <- [{[], ""}, {~w(--expires-in-days 30), " --expires-in-days 30"}] do
        assert ehosctl(argv ++ days, opts) ==
                 {1, "",
                  """
                  ehosctl: #{@taken}
                  What to do:
                    To give the recipient another key, use `ehosctl ei-recipients keys add`.
                    ehosctl ei-recipients keys add EI --key-file ei-key.json#{offered} --installation local
                  """}
      end

      # A command with a backslash is one no shell reads as another does, so it is not offered.
      assert ehosctl(["ei-recipients", "add", "E\\I", "--key-file", "ei-key.json"], opts) ==
               {1, "",
                """
                ehosctl: #{@taken}
                What to do:
                  To give the recipient another key, use `ehosctl ei-recipients keys add`.
                """}

      assert File.ls!(opts[:dir]) == []
    end

    test "leaves no file where EHOS refuses for want of a license, and says it in its words",
         %{provider: provider, opts: opts} do
      argv = ~w(ei-recipients add EI --key-file ei-key.json)

      message =
        "Export to Empowered Intelligence is an Enterprise feature, and the license in force " <>
          "does not turn it on. Install an Enterprise license that names it on the License page, " <>
          "or with `ehosctl license install <file>`."

      api(provider, "POST", @path, 409, %{
        "error" => "enterprise_required",
        "feature" => "empowered_intelligence_export",
        "state" => "not_licensed",
        "message" => message
      })

      assert ehosctl(argv, opts) == {1, "", "ehosctl: #{message}\n"}
      assert {1, "", json} = ehosctl(argv ++ ["--json"], opts)

      assert JSON.decode!(json) == %{
               "error" => %{
                 "code" => "enterprise_required",
                 "feature" => "empowered_intelligence_export",
                 "state" => "not_licensed",
                 "kind" => "failed",
                 "message" => message
               }
             }

      assert File.ls!(opts[:dir]) == []
    end

    test "says that a key can be lost, where EHOS did not answer or answered something else",
         %{provider: provider, opts: opts} do
      argv = ~w(ei-recipients add EI --key-file ei-key.json)

      lost =
        " EHOS gives a key file one time, so ehosctl cannot get it again. If the list has the " <>
          "new key, remove the key and add another one.\nWhat to do:\n  See the recipients and " <>
          "their keys:\n  ehosctl ei-recipients --installation local\n"

      FakeProvider.stub_api(provider, "POST", @path, fn _request ->
        {:error, :unreachable, "EHOS did not answer.", :sent}
      end)

      assert ehosctl(argv, opts) ==
               {5, "", "ehosctl: EHOS did not answer. EHOS possibly made a key.#{lost}"}

      api(provider, "POST", @path, 502, "upstream unavailable")
      assert {code, "", stderr} = ehosctl(argv, opts)
      assert code != 0
      assert stderr =~ " EHOS possibly made a key.#{lost}"

      # The answer holds a key in a form ehosctl does not read, or its public half alone: nothing of
      # it is printed.
      for answer <- [
            Map.delete(@key_file, "roleAddress"),
            Map.update!(@key_file, "privateJwk", &Map.delete(&1, "d")),
            put_in(@key_file, ["privateJwk", "d"], ""),
            put_in(@key_file, ["privateJwk", "kid"], ""),
            put_in(@key_file, ["recipient", "name"], "")
          ] do
        api(provider, "POST", @path, 201, answer)

        assert ehosctl(argv, opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read. EHOS " <>
                    "said that it made a key.#{lost}"}
      end

      assert File.ls!(opts[:dir]) == []
    end

    test "says that the key exists and how to remove it, when it cannot write the key file",
         %{provider: provider, opts: opts, key_file: key_file} do
      # The place of the file goes while EHOS makes the key.
      FakeProvider.stub_api(provider, "POST", @path, fn _request ->
        File.rm!(key_file)
        {201, @key_file}
      end)

      argv = ["ei-recipients", "add", "Empowered Intelligence", "--key-file", "ei-key.json"]

      assert ehosctl(argv ++ ["--expires-in-days", "30"], opts) ==
               {1, "",
                """
                ehosctl: EHOS made the key #{@kid} for Empowered Intelligence, but ehosctl could not write it to ei-key.json: no such file or directory. EHOS gives a key file one time, so nobody can use this key.
                What to do:
                  Remove this key with `ehosctl ei-recipients keys remove`, then add another one.
                  ehosctl ei-recipients keys remove 'Empowered Intelligence' #{@kid} --installation local
                  ehosctl ei-recipients keys add 'Empowered Intelligence' --key-file ei-key.json --expires-in-days 30 --installation local
                """}

      assert File.ls!(opts[:dir]) == []
    end

    test "says that the file can hold the key, when it cannot be removed",
         %{provider: provider, opts: opts} do
      on_exit(fn -> File.chmod!(opts[:dir], 0o755) end)

      # The folder cannot be looked into once EHOS made the key.
      FakeProvider.stub_api(provider, "POST", @path, fn _request ->
        File.chmod!(opts[:dir], 0o600)
        {201, @key_file}
      end)

      assert {1, "", stderr} = ehosctl(~w(ei-recipients add EI --key-file ei-key.json), opts)

      assert stderr =~
               "but ehosctl could not write it to ei-key.json: permission denied. ehosctl cannot " <>
                 "remove ei-key.json, which can hold the key: permission denied. Remove it.\n"
    end

    test "leaves no file behind an exception or an exit", %{provider: provider, opts: opts} do
      # JSON holds no such name, so asking EHOS raises.
      assert_raise ErlangError, fn ->
        ehosctl(["ei-recipients", "add", <<255>>, "--key-file", "ei-key.json"], opts)
      end

      assert File.ls!(opts[:dir]) == []
      assert FakeProvider.requests(provider, "POST " <> @path) == []

      # As the HTTP client exits when its pool goes.
      FakeProvider.stub_api(provider, "POST", @path, fn _request -> exit(:gone) end)
      assert catch_exit(ehosctl(~w(ei-recipients add EI --key-file ei-key.json), opts)) == :gone
      assert File.ls!(opts[:dir]) == []
    end
  end

  describe "ei-recipients keys add" do
    test "adds a key to the recipient of the name, and says when to remove the older one",
         %{provider: provider, opts: opts, key_file: key_file} do
      listed(provider, [
        %{@recipient | "id" => "7", "name" => "Quarterly report"},
        %{@recipient | "keys" => [@older_key]}
      ])

      api(provider, "POST", "#{@path}/#{@id}/keys", 201, @key_file)

      argv = ["ei-recipients", "keys", "add", "Empowered Intelligence", "--key-file"]

      assert ehosctl(argv ++ ["ei-key.json", "--expires-in-days", "30"], opts) ==
               {0,
                """
                ✓ Added a key to the recipient Empowered Intelligence.
                  Once the recipient reads with it, remove the older key with `ehosctl ei-recipients keys remove 'Empowered Intelligence' #{@older} --installation local`.

                  Key file   ei-key.json
                  Key        nPzL5s0c7n0o2V4m1S8yqkq3vZ0b8uT6w1xR9dHfJkM
                  Ends       15 April 2030, 10:00 UTC
                  Role ei    https://ei.ehos.example.com/

                ! The key file is a password for the person who connects the recipient: with it, a system reads what production applications export, until its key ends.
                  Give it only to that person. Then remove it from this computer. EHOS gives it one time. If you lose it, remove the key and add another one.
                """, ""}

      assert JSON.decode!(File.read!(key_file)) == @key_file

      assert json_requests(provider, "POST #{@path}/#{@id}/keys") == [
               json_request("#{@path}/#{@id}/keys", %{"expiresInDays" => 30})
             ]
    end

    test "names no older key where each one ended, and sends an empty object with no days",
         %{provider: provider, opts: opts} do
      ended = %{@older_key | "notAfter" => "2030-01-20T07:59:59Z"}
      listed(provider, [%{@recipient | "keys" => [ended]}])
      api(provider, "POST", "#{@path}/#{@id}/keys", 201, @key_file)

      argv = ["ei-recipients", "keys", "add", "Empowered Intelligence", "--key-file", "k.json"]

      assert {0, "✓ Added a key to the recipient Empowered Intelligence.\n  Key file " <> _, ""} =
               ehosctl(argv, opts)

      assert json_requests(provider, "POST #{@path}/#{@id}/keys") == [
               json_request("#{@path}/#{@id}/keys", %{})
             ]
    end

    test "makes no file for a recipient that EHOS does not list, and leaves none on a refusal",
         %{provider: provider, opts: opts} do
      listed(provider, [@recipient])

      assert ehosctl(~w(ei-recipients keys add EI --key-file ei-key.json), opts) ==
               {1, "",
                """
                ehosctl: EHOS has no recipient named EI.
                What to do:
                  See the recipients:
                  ehosctl ei-recipients --installation local
                """}

      api(provider, "POST", "#{@path}/#{@id}/keys", 409, %{
        "error" => "two_keys",
        "message" => @two_keys
      })

      argv = ["ei-recipients", "keys", "add", "Empowered Intelligence", "--key-file", "k.json"]

      assert ehosctl(argv, opts) ==
               {1, "",
                """
                ehosctl: #{@two_keys}
                What to do:
                  See the keys:
                  ehosctl ei-recipients --installation local
                """}

      assert File.ls!(opts[:dir]) == []
    end
  end

  describe "ei-recipients remove" do
    test "removes the recipient of the name with --yes, by its id",
         %{provider: provider, opts: opts} do
      listed(provider, [%{@recipient | "id" => "7", "name" => "Quarterly report"}, @recipient])
      api(provider, "DELETE", "#{@path}/#{@id}", 200, Map.put(@recipient, "later", 1))

      argv = ["ei-recipients", "remove", "Empowered Intelligence", "--yes"]

      assert ehosctl(argv, opts) ==
               {0,
                """
                ✓ Removed the recipient Empowered Intelligence and its keys.
                  EHOS refuses its next read.
                """, ""}

      assert {0, json, ""} = ehosctl(argv ++ ["--json"], opts)
      assert JSON.decode!(json) == @recipient
    end

    test "asks first, and removes nothing without a yes", %{provider: provider, opts: opts} do
      listed(provider, [@recipient])
      argv = ["ei-recipients", "remove", "Empowered Intelligence"]
      mock_typed("n\n")

      assert {2, "", stderr} = ehosctl(argv, opts)

      assert stderr =~
               "Remove the recipient Empowered Intelligence and its keys? EHOS refuses its next " <>
                 "read, and you cannot undo this. If you add it again, it gets other pseudonyms, " <>
                 "and the installation needs an Enterprise license."

      assert stderr =~ "You did not confirm, so nothing was removed."

      mock_no_terminal()

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl: Nothing was removed: ehosctl asks before it removes Empowered " <>
                  "Intelligence, and nobody can answer here. Answer on a terminal, or give " <>
                  "--yes.\n"}

      assert FakeProvider.requests(provider, "DELETE #{@path}/#{@id}") == []

      mock_typed("y\n")
      api(provider, "DELETE", "#{@path}/#{@id}", 200, @recipient)
      assert {0, "✓ Removed the recipient Empowered" <> _, _question} = ehosctl(argv, opts)
    end

    test "says where to look when EHOS answers for another recipient",
         %{provider: provider, opts: opts} do
      listed(provider, [@recipient])
      api(provider, "DELETE", "#{@path}/#{@id}", 200, %{@recipient | "id" => "7"})

      assert {1, "", stderr} =
               ehosctl(["ei-recipients", "remove", "Empowered Intelligence", "--yes"], opts)

      assert stderr =~ "It answered that something was done, but not as what was asked."
      assert stderr =~ "\n  ehosctl ei-recipients --installation local\n"
    end
  end

  describe "ei-recipients keys remove" do
    test "removes the key with --yes, and says if the recipient can still read",
         %{provider: provider, opts: opts} do
      listed(provider, [%{@recipient | "keys" => [@older_key, @key]}])
      api(provider, "DELETE", "#{@path}/#{@id}/keys/#{@older}", 200, @older_key)

      argv = ["ei-recipients", "keys", "remove", "Empowered Intelligence", @older, "--yes"]

      assert ehosctl(argv, opts) ==
               {0,
                """
                ✓ Removed the key #{@older} of Empowered Intelligence.
                  EHOS refuses the next read with it. The recipient had another key, which ends on 15 April 2030, 10:00 UTC.
                """, ""}

      assert {0, json, ""} = ehosctl(argv ++ ["--json"], opts)
      assert JSON.decode!(json) == @older_key

      listed(provider, [@recipient])
      api(provider, "DELETE", "#{@path}/#{@id}/keys/#{@kid}", 200, @key)

      assert ehosctl(
               ["ei-recipients", "keys", "remove", "Empowered Intelligence", @kid, "--yes"],
               opts
             ) ==
               {0,
                """
                ✓ Removed the key #{@kid} of Empowered Intelligence.
                  EHOS refuses the next read with it. The recipient had no other key. It cannot read until it has one.
                """, ""}
    end

    test "asks first, and removes nothing without a yes", %{provider: provider, opts: opts} do
      listed(provider, [@recipient])
      argv = ["ei-recipients", "keys", "remove", "Empowered Intelligence", @kid]
      mock_typed("n\n")

      assert {2, "", stderr} = ehosctl(argv, opts)

      assert stderr =~
               "Remove the key #{@kid} of Empowered Intelligence? EHOS refuses the next read " <>
                 "with it, and you cannot undo this. The recipient has no other key, so it " <>
                 "cannot read until you add one."

      assert stderr =~ "You did not confirm, so nothing was removed."
      assert FakeProvider.requests(provider, "DELETE #{@path}/#{@id}/keys/#{@kid}") == []
    end

    # A key's id is a hash in base64url, so 1 in 64 starts with a hyphen. ehosctl offers no command
    # that holds one (`Ehosctl.Output.pastable?/1`), and a person can still give it.
    test "takes the id of a key that starts with a hyphen", %{provider: provider, opts: opts} do
      for kid <- ["-" <> @kid, "--" <> @kid] do
        key = %{@key | "kid" => kid}
        listed(provider, [%{@recipient | "keys" => [key]}])
        api(provider, "DELETE", "#{@path}/#{@id}/keys/#{kid}", 200, key)

        assert {0, "✓ Removed the key " <> _rest, ""} =
                 ehosctl(
                   ["ei-recipients", "keys", "remove", "Empowered Intelligence", kid, "--yes"],
                   opts
                 )
      end
    end

    test "says when the recipient has no such key", %{provider: provider, opts: opts} do
      listed(provider, [@recipient])

      assert ehosctl(
               ["ei-recipients", "keys", "remove", "Empowered Intelligence", @older, "--yes"],
               opts
             ) ==
               {1, "",
                """
                ehosctl: The recipient Empowered Intelligence has no key #{@older}.
                What to do:
                  See the keys:
                  ehosctl ei-recipients --installation local
                """}
    end
  end

  test "names the private key nowhere, whatever EHOS answers with it",
       %{provider: provider, opts: opts, key_file: key_file} do
    argv = ~w(ei-recipients add EI --key-file ei-key.json)

    for {status, answer} <- [
          {201, @key_file},
          {200, @key_file},
          {201, Map.delete(@key_file, "recipient")},
          {201, [@key_file]},
          {409, Map.put(@key_file, "error", "taken")},
          {500, @key_file}
        ],
        json <- [[], ["--json"]] do
      _removed = File.rm(key_file)
      api(provider, "POST", @path, status, answer)
      {_code, stdout, stderr} = ehosctl(argv ++ json, opts)
      refute stdout =~ @private
      refute stderr =~ @private
    end
  end

  defp listed(provider, recipients),
    do: api(provider, "GET", @path, 200, %{"recipients" => recipients})

  defp mock_typed(typed) do
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :gets, fn "" -> typed end)
  end

  # No terminal to ask on, as in a job: nothing is asked.
  defp mock_no_terminal do
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> false end)
    stub(Ehosctl.TerminalMock, :gets, fn _prompt -> flunk("ehosctl asked without a terminal") end)
  end
end
