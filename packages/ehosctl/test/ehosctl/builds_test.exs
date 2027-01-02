defmodule Ehosctl.BuildsTest do
  # `ehosctl builds register` and `builds list` (eh-os D-146), against EHOS's API as eh-os
  # `docs/builds-api.md` gives it, and as the console's Builds tab reads it. Not async, through
  # `Ehosctl.SignInCase`: its `ehosctl/2` captures stderr, which every process shares.
  use Ehosctl.SignInCase

  alias Ehosctl.BundleFixture

  @digest String.duplicate("a1", 32)
  @image "ghcr.io/example/ledger@sha256:#{@digest}"
  @manifest ~s({"schema": "ehos.manifest/v3",\n  "application": "ledger"}\n)
  @domain ~s({"schema": "ehos_contract.graph.v1", "kind": "domain", "label": "Księga"}\n)
  @contract ~s({"schema": "ehos_contract.graph.v1", "kind": "contract"}\n)
  @assistant ~s({"schema": "ehos.assistant/v1", "capabilities": []}\n)
  @ei_export ~s({"schema": "ehos.ei_export/v1", "views": []}\n)
  @openapi "openapi: 3.1.0\n"
  @id "0b6f4c1e-6a8e-4f3e-9d61-2c1a7c2f9e10"
  @commit String.duplicate("c0ffee12", 5)
  @builds "/api/v1/applications/ledger/builds"
  # What `builds register` says when the installation's EHOS does not read ehos.bundle/v3.
  @left_out "Its EHOS does not read ehos.bundle/v3, so ehosctl leaves " <>
              "ehos.assistant.json out of what it sends. The application opens nothing to an AI assistant there until " <>
              "the operator upgrades EHOS."
  # What it says when the installation's EHOS does not read ehos.bundle/v4.
  @export_left_out "Its EHOS does not read ehos.bundle/v4, so ehosctl leaves ei_export.json " <>
                     "out of what it sends. No view of the application then leaves the " <>
                     "installation. After the operator upgrades EHOS, send the bundle again."
  # A value with what a shell expands, a quote that ends a word, and a character a terminal acts on.
  @odd "x$(id)'\e"
  # How a build from GitHub's token is printed.
  @source "  Source   from GitHub's token: example/ledger, branch main, commit #{@commit}, " <>
            "run 51001 (attempt 1)"

  setup %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
    login!(provider, opts)
    bundle = Path.join(tmp_dir, "bundle")

    index =
      BundleFixture.write(bundle, @manifest, [
        {"domain.Ledger.json", @domain},
        {"contract.ledger.json", @contract}
      ])

    %{bundle: bundle, index: index, opts: Keyword.put(opts, :dir, tmp_dir)}
  end

  describe "register" do
    test "sends the build, the bundle's index, its manifest and each graph document in order",
         %{provider: provider, opts: opts, bundle: bundle, index: index} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})

      {0, stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

      assert stdout == """
             ✓ Registered build #{@id} of ledger.
               Image    #{@image}
               Stated   nothing

             Next:
               ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
             """

      assert registered(provider) == [[{"build", %{"image" => @image}} | bundle_parts(index)]]
    end

    test "sends a v3 bundle's assistant document after the graph documents, to an EHOS that reads v3",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v3(provider, 200)
      {bundle, index} = assistant_bundle(tmp_dir)

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {0,
                """
                ✓ Registered build #{@id} of ledger.
                  Image    #{@image}
                  Stated   nothing

                Next:
                  ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
                """, ""}

      assert registered(provider) == [
               [{"build", %{"image" => @image}} | bundle_parts(index)] ++
                 [{"assistant", @assistant}]
             ]

      assert_received {:bundle_v3_asked, []}
    end

    test "sends the bundle without its assistant document, under a v1 index, where EHOS answers 404",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v3(provider, 404)
      {bundle, _index} = assistant_bundle(tmp_dir)
      # The index the same bundle has without an assistant document.
      v1 = BundleFixture.write(Path.join(tmp_dir, "v1"), @manifest, assistant_graphs())

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {0,
                """
                ✓ Registered build #{@id} of ledger.
                  Image    #{@image}
                  Stated   nothing

                Next:
                  ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
                """, "! #{left_out_head(provider)}\n  #{@left_out}\n"}

      assert registered(provider) == [[{"build", %{"image" => @image}} | bundle_parts(v1)]]

      {0, stdout, ""} =
        ehosctl(["builds", "register", bundle, "--image", @image, "--json"], opts)

      assert JSON.decode!(stdout)["warnings"] == [
               %{"head" => left_out_head(provider), "explanation" => @left_out}
             ]
    end

    test "sends a v3 bundle with no assistant document as it is where EHOS reads v3, as v1 where not",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      bundle = Path.join(tmp_dir, "v3-bundle")
      v1 = BundleFixture.write(bundle, @manifest, assistant_graphs())
      v3 = JSON.encode!(%{JSON.decode!(v1) | "schema" => "ehos.bundle/v3"})
      File.write!(Path.join(bundle, "bundle.json"), v3)

      for status <- [200, 404] do
        serve_bundle_v3(provider, status)

        assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
                 {0,
                  """
                  ✓ Registered build #{@id} of ledger.
                    Image    #{@image}
                    Stated   nothing

                  Next:
                    ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
                  """, ""}
      end

      assert registered(provider) == [
               [{"build", %{"image" => @image}} | bundle_parts(v3)],
               [{"build", %{"image" => @image}} | bundle_parts(v1)]
             ]
    end

    test "sends a bundle with an OpenAPI file without its assistant document under a v2 index",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v3(provider, 404)
      {bundle, index} = assistant_bundle(tmp_dir)
      openapi = "openapi: 3.1.0\n"
      File.write!(Path.join(bundle, "openapi.yaml"), openapi)
      listing = BundleFixture.file("openapi.yaml", openapi)
      index = JSON.decode!(index)

      File.write!(
        Path.join(bundle, "bundle.json"),
        JSON.encode!(Map.put(index, "openapi", listing))
      )

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {0,
                """
                ✓ Registered build #{@id} of ledger.
                  Image    #{@image}
                  Stated   nothing

                Next:
                  ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
                """, "! #{left_out_head(provider)}\n  #{@left_out}\n"}

      v2 =
        index
        |> Map.delete("assistant")
        |> Map.merge(%{"schema" => "ehos.bundle/v2", "openapi" => listing})
        |> JSON.encode!()

      assert registered(provider) == [
               [{"build", %{"image" => @image}}, {"bundle", v2}] ++
                 tl(bundle_parts(JSON.encode!(index))) ++ [{"openapi", openapi}]
             ]
    end

    test "sends a v4 bundle's export document last, after the assistant document, to an EHOS " <>
           "that reads v4",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v4(provider, 200)
      {bundle, v4} = export_bundle(tmp_dir, @assistant)

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {0, registered_said(), ""}

      assert registered(provider) == [
               [{"build", %{"image" => @image}} | bundle_parts(v4)] ++
                 [{"assistant", @assistant}, {"ei_export", @ei_export}]
             ]

      assert_received {:bundle_v4_asked, []}
    end

    test "sends the bundle without its export document, under a v3 index, where EHOS reads v3 " <>
           "and not v4",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v4(provider, 404)
      serve_bundle_v3(provider, 200)
      {bundle, _v4} = export_bundle(tmp_dir, @assistant)
      # The index the same bundle has without an export document.
      {_dir, v3} = assistant_bundle(tmp_dir)

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {0, registered_said(),
                "! #{export_left_out_head(provider)}\n  #{@export_left_out}\n"}

      assert registered(provider) == [
               [{"build", %{"image" => @image}} | bundle_parts(v3)] ++
                 [{"assistant", @assistant}]
             ]

      assert_received {:bundle_v4_asked, []}
      assert_received {:bundle_v3_asked, []}
    end

    test "sends the bundle without either document, under a v1 index, with a warning for each, " <>
           "where EHOS reads neither v4 nor v3",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v4(provider, 404)
      serve_bundle_v3(provider, 404)
      {bundle, _v4} = export_bundle(tmp_dir, @assistant)
      v1 = BundleFixture.write(Path.join(tmp_dir, "v1"), @manifest, assistant_graphs())

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {0, registered_said(),
                "! #{export_left_out_head(provider)}\n  #{@export_left_out}\n" <>
                  "! #{left_out_head(provider)}\n  #{@left_out}\n"}

      assert registered(provider) == [[{"build", %{"image" => @image}} | bundle_parts(v1)]]

      {0, stdout, ""} =
        ehosctl(["builds", "register", bundle, "--image", @image, "--json"], opts)

      assert JSON.decode!(stdout)["warnings"] == [
               %{"head" => export_left_out_head(provider), "explanation" => @export_left_out},
               %{"head" => left_out_head(provider), "explanation" => @left_out}
             ]
    end

    test "says that the document stays out also when EHOS does not register the build",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      serve_bundle_v4(provider, 404)
      {bundle, _v4} = export_bundle(tmp_dir, nil)
      command = ["builds", "register", bundle, "--image", @image]
      warning = "! #{export_left_out_head(provider)}\n  #{@export_left_out}\n"

      answer(provider, "POST", 409, %{
        "error" => "already_registered",
        "message" => "This run attempt registered another bundle."
      })

      assert ehosctl(command, opts) ==
               {1, "", warning <> "ehosctl: This run attempt registered another bundle.\n"}

      {1, "", stderr} = ehosctl(command ++ ["--json"], opts)

      assert JSON.decode!(stderr) == %{
               "error" => %{
                 "kind" => "failed",
                 "code" => "already_registered",
                 "message" => "This run attempt registered another bundle.",
                 "warnings" => [
                   %{
                     "head" => export_left_out_head(provider),
                     "explanation" => @export_left_out
                   }
                 ]
               }
             }
    end

    test "asks about v3 only for an assistant document, and names the rest of a v4 bundle in " <>
           "the earliest version that holds it",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v4(provider, 404)
      serve_bundle_v3(provider, 503)
      {bundle, v4} = export_bundle(tmp_dir, nil)
      v4 = JSON.decode!(v4)
      with_openapi = add_openapi(v4, bundle)
      rest = Map.delete(with_openapi, "ei_export")

      for index <- [v4, with_openapi, rest] do
        File.write!(Path.join(bundle, "bundle.json"), JSON.encode!(index))
        {0, _stdout, _stderr} = ehosctl(["builds", "register", bundle, "--image", @image], opts)
      end

      v1 = JSON.encode!(%{Map.delete(v4, "ei_export") | "schema" => "ehos.bundle/v1"})
      v2 = JSON.encode!(%{rest | "schema" => "ehos.bundle/v2"})
      build = {"build", %{"image" => @image}}

      assert registered(provider) == [
               [build | bundle_parts(v1)],
               [build | bundle_parts(v2)] ++ [{"openapi", @openapi}],
               [build | bundle_parts(v2)] ++ [{"openapi", @openapi}]
             ]

      refute_received {:bundle_v3_asked, _authorization}
    end

    # EHOS refuses such a bundle: only an application has an export document, and only a utility
    # service an OpenAPI file. It gives that reason only to parts that come in its order.
    test "sends an OpenAPI file after the export document, as EHOS reads them",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v4(provider, 200)
      {bundle, v4} = export_bundle(tmp_dir, nil)
      index = v4 |> JSON.decode!() |> add_openapi(bundle) |> JSON.encode!()
      File.write!(Path.join(bundle, "bundle.json"), index)

      {0, _stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

      assert registered(provider) == [
               [{"build", %{"image" => @image}} | bundle_parts(index)] ++
                 [{"ei_export", @ei_export}, {"openapi", @openapi}]
             ]
    end

    test "sends a v4 bundle that names neither document as it is where EHOS reads v4, and as v1 " <>
           "with no warning where not",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      bundle = Path.join(tmp_dir, "v4-bundle")
      v1 = BundleFixture.write(bundle, @manifest, assistant_graphs())
      v4 = JSON.encode!(%{JSON.decode!(v1) | "schema" => "ehos.bundle/v4"})
      File.write!(Path.join(bundle, "bundle.json"), v4)

      for status <- [200, 404] do
        serve_bundle_v4(provider, status)

        assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
                 {0, registered_said(), ""}
      end

      assert registered(provider) == [
               [{"build", %{"image" => @image}} | bundle_parts(v4)],
               [{"build", %{"image" => @image}} | bundle_parts(v1)]
             ]
    end

    test "sends nothing when EHOS does not say whether it reads v4, or v3 after it",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      {bundle, _v4} = export_bundle(tmp_dir, @assistant)
      register = ["builds", "register", bundle, "--image", @image]
      unavailable = "ehosctl: #{provider.issuer} is unavailable (HTTP 503). Try again later.\n"

      serve_bundle_v4(provider, 503)
      assert ehosctl(register, opts) == {5, "", unavailable}

      serve_bundle_v4(provider, 403)

      assert ehosctl(register, opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} refused the request for " <>
                  "/schemas/ehos.bundle/v4.json (HTTP 403). The schema is public, so ehosctl " <>
                  "sent the request with no credential, and sent nothing else. Ask the operator " <>
                  "to serve /schemas/ to anyone.\n"}

      serve_bundle_v4(provider, 404)
      serve_bundle_v3(provider, 503)
      assert ehosctl(register, opts) == {5, "", unavailable}

      assert registrations(provider) == []
    end

    test "sends nothing when EHOS answers neither 200 nor 404 to whether it reads v3",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      serve_bundle_v3(provider, 503)
      {bundle, _index} = assistant_bundle(tmp_dir)

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {5, "",
                "ehosctl: #{provider.issuer} is unavailable (HTTP 503). Try again later.\n"}

      assert registrations(provider) == []
    end

    test "says that the request for the public schema carried no credential, when refused",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      {bundle, _index} = assistant_bundle(tmp_dir)

      refused =
        &("#{provider.issuer} refused the request for /schemas/ehos.bundle/v3.json (HTTP #{&1}). " <>
            "The schema is public, so ehosctl sent the request with no credential, and sent " <>
            "nothing else. Ask the operator to serve /schemas/ to anyone.")

      for {status, said} <- [
            {401, refused.(401)},
            {403, refused.(403)},
            {307,
             "#{provider.issuer} redirected a request that carries no credential (HTTP 307); " <>
               "ehosctl did not follow"}
          ] do
        serve_bundle_v3(provider, status)

        assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
                 {1, "", "ehosctl: #{said}\n"}
      end

      assert registrations(provider) == []
    end

    test "sends nothing when EHOS does not say whether it reads v3",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      {bundle, _index} = assistant_bundle(tmp_dir)

      Ehosctl.FakeHTTP.stub(provider.http, "GET", "/schemas/ehos.bundle/v3.json", fn _conn ->
        {:error, :unreachable, "#{provider.issuer} did not answer.", :sent}
      end)

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {5, "",
                "ehosctl: #{provider.issuer} did not answer.\nWhat to do:\n  Check the network " <>
                  "connection of this computer, then run the command again.\n"}

      assert registrations(provider) == []
    end

    test "warns with EHOS's reasons when EHOS keeps the build and refuses its export document",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      # EHOS gives each of these reasons alone, and refuses a name with an escape before it says the
      # second. Together they show a list, that an escape in a reason does not reach a terminal, and
      # that the blanks of a key in the document do not put its rest at the start of a row.
      paused = %{
        "state" => "paused",
        "reasons" => [
          "export document: /views/0/title: names note, which is not a field of the view that leaves",
          "export document: /application: is orders\e[2J, and the manifest deploys ledger; a " <>
            "document describes the application it comes with",
          "export document: the document: additional properties are not allowed but found " <>
            "property 'note#{String.duplicate(" \u3000", 30)}- orders: no longer leaves.'"
        ]
      }

      answer(provider, "POST", 201, %{"build" => person_build(%{"ei_export" => paused})})
      serve_bundle_v4(provider, 200)
      {bundle, _v4} = export_bundle(tmp_dir, @assistant)
      command = ["builds", "register", bundle, "--image", @image]
      head = "EHOS refused the export document of the build."

      explanation =
        "The reasons:\n" <>
          "- export document: /views/0/title: names note, which is not a field of the view " <>
          "that leaves\n" <>
          ~S(- "export document: /application: is orders\e[2J, and the manifest deploys ledger; a ) <>
          ~S(document describes the application it comes with") <>
          "\n- export document: the document: additional properties are not allowed but found " <>
          "property 'note - orders: no longer leaves.'" <>
          "\nEHOS registered the build, and you can deploy it. In an environment that runs the " <>
          "build, no view of ledger leaves the installation. Correct what the reasons name, " <>
          "then register a new build."

      assert ehosctl(command, opts) ==
               {0, registered_said(),
                "! #{head}\n  #{String.replace(explanation, "\n", "\n  ")}\n"}

      {0, stdout, ""} = ehosctl(command ++ ["--json"], opts)

      assert JSON.decode!(stdout) == %{
               "build" => person_build(%{"ei_export" => paused}),
               "warnings" => [%{"head" => head, "explanation" => explanation}]
             }
    end

    test "warns of a state of the export document that this ehosctl does not know",
         %{provider: provider, opts: opts, bundle: bundle} do
      head =
        "EHOS gives the export document of the build a state that this ehosctl does not know."

      state = "EHOS registered the build. The state of its export document is partly.\n"
      to_do = "Upgrade ehosctl to read what this state means."

      for {reasons, said} <- [
            {[], state <> to_do},
            {["orders is too large"], state <> "The reasons:\n- orders is too large\n" <> to_do}
          ] do
        build = person_build(%{"ei_export" => %{"state" => "partly", "reasons" => reasons}})
        answer(provider, "POST", 201, %{"build" => build})

        assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
                 {0, registered_said(), "! #{head}\n  #{String.replace(said, "\n", "\n  ")}\n"}
      end
    end

    test "prints nothing of an export document that EHOS takes, or of none, and --json passes on " <>
           "what EHOS gives as it is",
         %{provider: provider, opts: opts, bundle: bundle} do
      command = ["builds", "register", bundle, "--image", @image]

      for state <- ["exported", "none"] do
        build =
          person_build(%{
            "ei_export" => %{"state" => state, "reasons" => [], "later" => "as given"}
          })

        answer(provider, "POST", 201, %{"build" => build})
        assert ehosctl(command, opts) == {0, registered_said(), ""}

        {0, stdout, ""} = ehosctl(command ++ ["--json"], opts)
        assert JSON.decode!(stdout) == %{"build" => build}
      end
    end

    test "says that EHOS registered the build when it cannot read what EHOS says of its export",
         %{provider: provider, opts: opts, bundle: bundle} do
      for export <- ["paused", %{"state" => "paused"}, %{"state" => 1, "reasons" => []}] do
        answer(provider, "POST", 201, %{"build" => person_build(%{"ei_export" => export})})

        {1, "", stderr} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

        assert stderr =~
                 "#{provider.issuer} answered with something ehosctl cannot read. EHOS " <>
                   "answered that it registered the build."
      end
    end

    test "sends a utility service's OpenAPI file last, as its bundle names it, as it is",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build(%{"source" => nil, "ref" => nil})})
      bundle = Path.join(tmp_dir, "service-bundle")
      openapi = %{path: "openapi.yaml", bytes: "openapi: 3.1.0\n"}
      :ok = Ehosctl.Bundle.write(bundle, @manifest, openapi)

      {0, _stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

      assert registered(provider) == [
               [
                 {"build", %{"image" => @image}},
                 {"bundle", Ehosctl.Bundle.index(@manifest, openapi)},
                 {"manifest", @manifest},
                 {"openapi", "openapi: 3.1.0\n"}
               ]
             ]

      [request] = registrations(provider)

      assert request.body =~
               ~s(name="openapi"\r\ncontent-type: application/octet-stream\r\n\r\nopenapi: 3.1.0\n)
    end

    test "says when the installation's EHOS takes no OpenAPI file with a build, and what to do",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      # As an EHOS before it took one refuses the part.
      api(provider, "POST", @builds, 422, %{
        "error" => "invalid",
        "message" => "After its manifest, a build's body holds parts named graph alone."
      })

      api(provider, "GET", "/api/v1", 200, %{
        "component" => "ehos",
        "version" => "0.40.0",
        "produces" => ["ehos.api/v1"],
        "accepts" => ["ehos.bundle/v1"],
        "requires" => %{},
        "routes" => [%{"method" => "POST", "path" => "/api/v1/applications/:name/builds"}]
      })

      bundle = Path.join(tmp_dir, "service-bundle")
      :ok = Ehosctl.Bundle.write(bundle, @manifest, %{path: "openapi.yaml", bytes: "x"})

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {2, "",
                "ehosctl: After its manifest, a build's body holds parts named graph alone. " <>
                  "#{provider.issuer} runs EHOS 0.40.0, which takes no OpenAPI file with a " <>
                  "build. Until the operator upgrades EHOS, remove the OpenAPI file from the " <>
                  "directory of the service and run `ehosctl verify --installation localhost` again.\n"}
    end

    test "leaves EHOS's refusal of a bundle with an OpenAPI file as it is where EHOS takes one",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      api(provider, "POST", @builds, 422, %{
        "error" => "invalid",
        "message" => "The build is refused.",
        "reasons" => ["openapi: is not the one bundle.json names, by its size and SHA-256"]
      })

      api(provider, "GET", "/api/v1", 200, %{
        "component" => "ehos",
        "version" => "0.41.0",
        "produces" => ["ehos.api/v1"],
        "accepts" => ["ehos.bundle/v2"],
        "requires" => %{},
        "routes" => [
          %{"method" => "POST", "path" => "/api/v1/applications/:name/builds"},
          %{"method" => "GET", "path" => "/api/v1/applications/:name/builds/:id/openapi"}
        ]
      })

      bundle = Path.join(tmp_dir, "service-bundle")
      :ok = Ehosctl.Bundle.write(bundle, @manifest, %{path: "openapi.yaml", bytes: "x"})

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {2, "",
                "ehosctl: The build is refused.\n" <>
                  "  - openapi: is not the one bundle.json names, by its size and SHA-256\n"}
    end

    test "outside a GitHub Actions job states nothing, even in a checkout",
         %{provider: provider, opts: opts, bundle: bundle, index: index, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build()})
      git(tmp_dir, ["init", "-q"])
      stub_env(%{"GITHUB_SHA" => @commit, "GITHUB_EVENT_NAME" => "push"})

      {0, stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

      assert stdout == """
             ✓ Registered build #{@id} of ledger.
               Image    #{@image}
             #{@source}
               Stated   nothing

             Next:
               ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
             """

      assert registered(provider) == [[{"build", %{"image" => @image}} | bundle_parts(index)]]
    end

    test "in a GitHub Actions job states what the checkout says, and never a commit or ref",
         %{provider: provider, opts: opts, bundle: bundle, index: index, tmp_dir: tmp_dir} do
      answer(provider, "POST", 201, %{"build" => build()})
      mock_real_runner()
      git(tmp_dir, ["init", "-q", "-b", "main"])
      git(tmp_dir, ["commit", "-q", "--allow-empty", "-m", "Start the ledger"])
      first = git(tmp_dir, ["rev-parse", "HEAD"])
      git(tmp_dir, ["commit", "-q", "--allow-empty", "-m", "Lend a book for longer"])
      sha = git(tmp_dir, ["rev-parse", "HEAD"])

      stub_env(%{
        "GITHUB_ACTIONS" => "true",
        "GITHUB_SHA" => sha,
        "GITHUB_REF" => "refs/heads/main"
      })

      {0, stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

      assert stdout == """
             ✓ Registered build #{@id} of ledger.
               Image    #{@image}
             #{@source}
               Stated   the commit's title, its author, its time, 1 commit before it

             Next:
               ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
             """

      stated = %{
        "title" => "Lend a book for longer",
        "author" => "Ada Lovelace",
        "committed_at" => "2026-10-27T09:30:00Z",
        "commits" => [%{"commit" => first, "title" => "Start the ledger"}]
      }

      assert registered(provider) == [
               [{"build", %{"image" => @image, "stated" => stated}} | bundle_parts(index)]
             ]
    end

    test "says a build this run registered before is the one it gets",
         %{provider: provider, opts: opts, bundle: bundle} do
      answer(provider, "POST", 200, %{"build" => build()})

      {0, stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

      assert stdout == """
             · This run registered build #{@id} of ledger before, with this image and bundle.
               Image    #{@image}
             #{@source}
               Stated   nothing

             Next:
               ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
             """

      {0, stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image, "--json"], opts)
      assert JSON.decode!(stdout) == %{"build" => build()}
    end

    test "leaves out the command to deploy the build when EHOS names it with a character a terminal acts on",
         %{provider: provider, opts: opts, bundle: bundle} do
      answer(provider, "POST", 201, %{"build" => build(%{"id" => @odd, "source" => nil})})

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {0,
                """
                ✓ Registered build "x$(id)'\\e" of ledger.
                  Image    #{@image}
                  Stated   nothing
                """, ""}
    end

    test "leaves out the command to see the builds when the application's name holds a character a terminal acts on",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      bundle = Path.join(tmp_dir, "odd")

      BundleFixture.write(
        bundle,
        JSON.encode!(%{"schema" => "ehos.manifest/v3", "application" => @odd}),
        []
      )

      FakeProvider.stub_api(
        provider,
        "POST",
        "/api/v1/applications/#{Ehosctl.Api.segment(@odd)}/builds",
        fn _ -> {500, %{"message" => "Internal error."}} end
      )

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {5, "", "ehosctl: Internal error. EHOS may have registered the build.\n"}
    end

    test "prints no source EHOS answers of another shape, and keeps only what is stated",
         %{provider: provider, opts: opts, bundle: bundle} do
      source = %{"kind" => "github_run", "run_id" => "\e[2Jrun", "ref" => 1}

      stated = %{
        "title" => "Lend",
        "pull_request" => %{"number" => 7, "extra" => "x"},
        "commits" => [%{"commit" => @commit, "title" => "Start", "extra" => 1}]
      }

      answer(provider, "POST", 201, %{"build" => build(%{"source" => source, "stated" => stated})})

      {0, stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image], opts)

      assert stdout == """
             ✓ Registered build #{@id} of ledger.
               Image    #{@image}
               Stated   nothing

             Next:
               ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation localhost
             """

      {0, stdout, ""} = ehosctl(["builds", "register", bundle, "--image", @image, "--json"], opts)

      assert JSON.decode!(stdout) == %{
               "build" =>
                 build(%{
                   "source" => nil,
                   "stated" => %{
                     "title" => "Lend",
                     "pull_request" => %{"number" => 7},
                     "commits" => [%{"commit" => @commit, "title" => "Start"}]
                   }
                 })
             }
    end

    test "refuses an image not pinned by digest, and a bundle that is not one, before sending",
         %{provider: provider, opts: opts, bundle: bundle, tmp_dir: tmp_dir} do
      assert ehosctl(
               ["builds", "register", bundle, "--image", "ghcr.io/example/ledger:main"],
               opts
             ) ==
               {2, "",
                "ehosctl: --image ghcr.io/example/ledger:main is not pinned by digest. Give it " <>
                  "as <registry>/<repository>@sha256:<64 hexadecimal digits>. ehosctl sent " <>
                  "nothing.\n"}

      assert ehosctl(["builds", "register", tmp_dir, "--image", @image], opts) ==
               {2, "",
                "ehosctl: #{tmp_dir}/bundle.json does not exist. Give the directory of a " <>
                  "bundle. ehosctl sent nothing.\n"}

      assert registrations(provider) == []
    end

    test "prints EHOS's refusal with each reason, and when to try again",
         %{provider: provider, opts: opts, bundle: bundle} do
      answer(provider, "POST", 422, %{
        "error" => "invalid",
        "message" => "The build was refused.",
        "reasons" => ["stated.title: must be 1 to 256 characters"]
      })

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {2, "",
                "ehosctl: The build was refused.\n  - stated.title: must be 1 to 256 characters\n"}

      FakeProvider.stub_api(provider, "POST", @builds, fn _ ->
        {429, [{"retry-after", "12"}],
         %{"error" => "too_many_calls", "message" => "Too many builds of ledger."}}
      end)

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {5, "", "ehosctl: Too many builds of ledger. Try again in 12 seconds.\n"}

      answer(provider, "POST", 409, %{
        "error" => "already_registered",
        "message" => "This run attempt registered another bundle."
      })

      assert ehosctl(["builds", "register", bundle, "--image", @image], opts) ==
               {1, "", "ehosctl: This run attempt registered another bundle.\n"}
    end
  end

  describe "list" do
    test "lists the builds, newest first, with their ref, commit and title",
         %{provider: provider, opts: opts} do
      person =
        build(%{
          "id" => "1c7e0f2a-0000-4000-8000-000000000001",
          "ref" => nil,
          "source" => nil,
          "stated" => %{"commit" => String.duplicate("ab", 20), "ref" => "refs/heads/try"}
        })

      answer(provider, "GET", 200, %{"builds" => [build(), person]})

      {0, stdout, ""} = ehosctl(["builds", "list", "ledger"], opts)

      assert stdout == """
             Builds of ledger, newest first:
             BUILD                                 REGISTERED                  REF                      COMMIT                 TITLE
             #{@id}  27 October 2026, 09:31 UTC  refs/heads/main          c0ffee12c0ff           Lend a book for longer
             1c7e0f2a-0000-4000-8000-000000000001  27 October 2026, 09:31 UTC  refs/heads/try (stated)  abababababab (stated)  <none>

             Next:
               ehosctl deploy ledger --env ENVIRONMENT --build BUILD --installation localhost
             """

      assert FakeProvider.requests(provider, "GET #{@builds}") == [listing(%{})]
    end

    test "leaves out the command to deploy one when the application's name holds a character a terminal acts on",
         %{provider: provider, opts: opts} do
      FakeProvider.stub_api(
        provider,
        "GET",
        "/api/v1/applications/#{Ehosctl.Api.segment(@odd)}/builds",
        fn _ -> {200, %{"builds" => [build()]}} end
      )

      assert ehosctl(["builds", "list", @odd], opts) ==
               {0,
                ~S"""
                Builds of "x$(id)'\e", newest first:
                BUILD                                 REGISTERED                  REF              COMMIT        TITLE
                0b6f4c1e-6a8e-4f3e-9d61-2c1a7c2f9e10  27 October 2026, 09:31 UTC  refs/heads/main  c0ffee12c0ff  Lend a book for longer
                """, ""}
    end

    test "asks for one ref's builds, at most so many, and keeps the fields it reads under --json",
         %{provider: provider, opts: opts} do
      reasons = ["export document: the export document must be a JSON object"]
      build = build(%{"ei_export" => %{"state" => "paused", "reasons" => reasons}})
      answer(provider, "GET", 200, %{"builds" => [Map.put(build, "extra", 1)]})

      {0, stdout, ""} =
        ehosctl(
          ["builds", "list", "ledger", "--ref", "refs/heads/main", "--limit", "5", "--json"],
          opts
        )

      assert JSON.decode!(stdout) == %{"application" => "ledger", "builds" => [build]}

      assert FakeProvider.requests(provider, "GET #{@builds}") == [
               listing(%{"ref" => "refs/heads/main", "limit" => "5"})
             ]

      assert ehosctl(["builds", "list", "ledger", "--limit", "201"], opts) ==
               {2, "", "ehosctl: --limit must be a number of builds from 1 to 200.\n"}
    end

    test "says when there are none, and prints a title as text, never as a direction",
         %{provider: provider, opts: opts} do
      answer(provider, "GET", 200, %{"builds" => []})
      {0, stdout, ""} = ehosctl(["builds", "list", "ledger", "--ref", "refs/heads/main"], opts)

      assert stdout ==
               "· No builds of ledger on refs/heads/main.\n  A build shows here when the pipeline of " <>
                 "the application, or a person, runs `ehosctl builds register`.\n"

      answer(provider, "GET", 200, %{
        "builds" => [build(%{"stated" => %{"title" => "Lend \u202Ea book"}})]
      })

      {0, stdout, ""} = ehosctl(["builds", "list", "ledger"], opts)

      assert stdout == ~S"""
             Builds of ledger, newest first:
             BUILD                                 REGISTERED                  REF              COMMIT        TITLE
             0b6f4c1e-6a8e-4f3e-9d61-2c1a7c2f9e10  27 October 2026, 09:31 UTC  refs/heads/main  c0ffee12c0ff  "Lend \u202Ea book"

             Next:
               ehosctl deploy ledger --env ENVIRONMENT --build BUILD --installation localhost
             """
    end

    test "refuses an answer of another shape, and prints EHOS's refusal",
         %{provider: provider, opts: opts} do
      answer(provider, "GET", 200, %{"builds" => [%{"id" => 1}]})

      assert ehosctl(["builds", "list", "ledger"], opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}

      answer(provider, "GET", 403, %{"error" => "forbidden", "message" => "You may not."})
      assert ehosctl(["builds", "list", "ledger"], opts) == {3, "", "ehosctl: You may not.\n"}
    end
  end

  describe "openapi" do
    test "writes no file under a name EHOS gives that is not the service's own",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      for named <- ["other-openapi.yaml", "../ledger-openapi.yaml", "ledger-openapi.sh"] do
        Process.put(:openapi_named, named)
        serve_openapi(provider, "openapi: 3.1.0\n")

        assert ehosctl(["builds", "openapi", "ledger", @id], opts) ==
                 {1, "",
                  "ehosctl: EHOS did not name the OpenAPI file as ehosctl expects. Give the file " <>
                    "to write with --output FILE.\n"}
      end

      assert File.ls!(tmp_dir) |> Enum.sort() == ["bundle", "config", "state"]
    end

    test "writes a utility service's OpenAPI file as it came, named as EHOS names it",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      serve_openapi(provider, "openapi: 3.1.0\n")

      assert ehosctl(["builds", "openapi", "ledger", @id], opts) ==
               {0,
                "✓ Wrote ledger-openapi.yaml, the OpenAPI file of build #{@id} of ledger, 15 " <>
                  "bytes, as the bundle held it.\n", ""}

      assert File.read!(Path.join(tmp_dir, "ledger-openapi.yaml")) == "openapi: 3.1.0\n"
      assert_received {:openapi_asked, "*/*", "Bearer " <> _token}
    end

    test "writes --output, and writes over no file", %{
      provider: provider,
      opts: opts,
      tmp_dir: tmp
    } do
      serve_openapi(provider, ~s({"openapi": "3.1.0"}))

      {0, _stdout, ""} =
        ehosctl(["builds", "openapi", "ledger", @id, "--output", "api.json"], opts)

      assert File.read!(Path.join(tmp, "api.json")) == ~s({"openapi": "3.1.0"})

      assert ehosctl(["builds", "openapi", "ledger", @id, "--output", "api.json"], opts) ==
               {2, "",
                "ehosctl: api.json exists. ehosctl writes over no file. Remove it, or give another " <>
                  "file with --output FILE.\n"}
    end

    test "prints EHOS's refusal, and refuses an id that is not a build's before it asks",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "#{@builds}/:id/openapi", 404, %{
        "error" => "not_found",
        # As eh-os's `EhosWeb.BuildController.openapi/2` refuses it.
        "message" =>
          "No such application, or no build of it with that id carries an OpenAPI file."
      })

      assert ehosctl(["builds", "openapi", "ledger", @id], opts) ==
               {1, "",
                "ehosctl: No such application, or no build of it with that id carries an OpenAPI " <>
                  "file.\n"}

      assert ehosctl(["builds", "openapi", "ledger", "latest"], opts) ==
               {2, "",
                "ehosctl: latest is not the id of a build.\n" <>
                  "What to do:\n" <>
                  "  See the ids of the builds:\n" <>
                  "  ehosctl builds list ledger --installation localhost\n"}
    end
  end

  # EHOS's answer to the download, the file as it came, as eh-os `docs/builds-api.md` gives it.
  defp serve_openapi(provider, bytes) do
    test = self()

    Ehosctl.FakeHTTP.stub(provider.http, "GET", "#{@builds}/:id/openapi", fn conn ->
      [accept] = Plug.Conn.get_req_header(conn, "accept")
      [authorization] = Plug.Conn.get_req_header(conn, "authorization")
      send(test, {:openapi_asked, accept, authorization})

      conn
      |> Plug.Conn.put_resp_header("content-type", "application/octet-stream")
      |> Plug.Conn.put_resp_header(
        "content-disposition",
        ~s(attachment; filename="#{Process.get(:openapi_named, "ledger-openapi.yaml")}")
      )
      |> Plug.Conn.send_resp(200, bytes)
    end)
  end

  defp build(fields \\ %{}),
    do:
      Map.merge(
        %{
          "id" => @id,
          "image" => @image,
          "image_digest" => "sha256:" <> @digest,
          "manifest_digest" => "sha256:" <> String.duplicate("b2", 32),
          "bundle_digest" => String.duplicate("d4", 32),
          "ref" => "refs/heads/main",
          "source" => %{
            "kind" => "github_run",
            "repository_id" => 123_456,
            "repository" => "example/ledger",
            "ref" => "refs/heads/main",
            "commit" => @commit,
            "event" => "push",
            "workflow" => "example/ledger/.github/workflows/ci.yml@refs/heads/main",
            "run_id" => 51_001,
            "run_attempt" => 1
          },
          "stated" => %{"title" => "Lend a book for longer", "author" => "Ada Lovelace"},
          "registered_at" => "2026-10-27T09:31:02.123456Z",
          "registered_by" => "ada@example.com"
        },
        fields
      )

  # A build with no source, as EHOS answers a person's registration.
  defp person_build(fields),
    do: build(Map.merge(%{"source" => nil, "ref" => nil}, fields))

  defp left_out_head(provider),
    do: "#{provider.issuer} does not take assistant documents yet."

  defp assistant_bundle(tmp_dir) do
    bundle = Path.join(tmp_dir, "assistant-bundle")

    index =
      BundleFixture.write(
        bundle,
        @manifest,
        assistant_graphs(),
        @assistant
      )

    {bundle, index}
  end

  defp assistant_graphs, do: [{"domain.json", @domain}, {"contract.json", @contract}]

  defp export_left_out_head(provider),
    do: "#{provider.issuer} does not take export documents yet."

  # A v4 bundle with an export document, and `assistant` unless it is nil, and its index.
  defp export_bundle(tmp_dir, assistant) do
    bundle = Path.join(tmp_dir, "export-bundle")
    index = BundleFixture.write(bundle, @manifest, assistant_graphs(), assistant, @ei_export)
    {bundle, index}
  end

  # `index`, decoded, with the OpenAPI file it writes into `bundle`.
  defp add_openapi(index, bundle) do
    File.write!(Path.join(bundle, "openapi.yaml"), @openapi)
    Map.put(index, "openapi", BundleFixture.file("openapi.yaml", @openapi))
  end

  # What `builds register` prints of a build with no source, outside a GitHub Actions job.
  defp registered_said do
    """
    ✓ Registered build #{@id} of ledger.
      Image    #{@image}
      Stated   nothing

    Next:
      ehosctl deploy ledger --env ENVIRONMENT --build #{@id} --installation local
    """
  end

  defp answer(provider, method, status, body),
    do: FakeProvider.stub_api(provider, method, @builds, fn _ -> {status, body} end)

  defp listing(query), do: %{path: @builds, query: query, body: "", content_type: nil}

  defp registrations(provider), do: FakeProvider.requests(provider, "POST #{@builds}")

  # Each registration's parts, its build decoded.
  defp registered(provider),
    do:
      for(request <- registrations(provider), do: Enum.map(BundleFixture.parts(request), &part/1))

  defp part({"build", bytes}), do: {"build", JSON.decode!(bytes)}
  defp part(part), do: part

  # The parts a registration of the test's bundle sends after its build.
  defp bundle_parts(index),
    do: [
      {"bundle", index},
      {"manifest", @manifest},
      {"graph", @domain},
      {"graph", @contract}
    ]

  # The checkout is read with the real git.
  defp mock_real_runner, do: stub_with(Ehosctl.RunnerMock, Ehosctl.RunnerImpl)

  defp git(dir, args) do
    {out, 0} =
      System.cmd("git", ["-C", dir | args],
        env: [
          {"GIT_AUTHOR_NAME", "Ada Lovelace"},
          {"GIT_AUTHOR_EMAIL", "ada@example.com"},
          {"GIT_COMMITTER_NAME", "Ada Lovelace"},
          {"GIT_COMMITTER_EMAIL", "ada@example.com"},
          {"GIT_COMMITTER_DATE", "2026-10-27T09:30:00Z"}
        ]
      )

    String.trim(out)
  end
end
