defmodule Ehosctl.ConventionsTest do
  @moduledoc """
  ehosctl held to T-20 by the repository's `EhosTools.ConventionsCase`: only a behaviour's
  implementation reaches a program, the network, the environment, the home directory, the
  terminal, the clock or a wait.
  """

  use EhosTools.ConventionsCase,
    async: true,
    app: :ehosctl,
    # Runs while Mix compiles ehosctl, before any configuration chooses an implementation: it
    # reads the commit and the build's variables to stamp the version.
    allowed: [Ehosctl.Build]

  # T-60: a person's text is built from `Ehosctl.Output`'s shapes, which the text layer
  # (`Ehosctl.Case.assert_shaped/2`) cannot tell from a hand-padded line. These calls build it by
  # hand: a command inside a sentence, a padded label, a line printed past `Output`.
  @hand_built [{Ehosctl.Output, :offered}, {String, :pad_trailing}, {IO, :puts}]

  # Modules that call them for good, each with its reason.
  @hand_built_for_good %{
    Ehosctl.Application =>
      {[{IO, :puts}], "the last line of a crash, printed when no command answered"},
    Ehosctl.CLI =>
      {[{IO, :puts}, {String, :pad_trailing}],
       "help and the version, and the pins `--version` lists, which are no command's result"},
    Ehosctl.Apps => {[{String, :pad_trailing}], "the rows of an application's capabilities"},
    Ehosctl.Logs => {[{IO, :puts}], "each line as its application wrote it"}
  }

  # Modules that call them today, until the phase of ehos-tools#1754 that moves them: each phase
  # takes off the ones it moves, and the list ends empty.
  @hand_built_until_moved %{
    Ehosctl.Agreements => [{Ehosctl.Output, :offered}],
    Ehosctl.AssistantClients => [{Ehosctl.Output, :offered}],
    Ehosctl.Builds => [{Ehosctl.Output, :offered}],
    Ehosctl.CLI => [{Ehosctl.Output, :offered}],
    Ehosctl.Db => [{IO, :puts}],
    Ehosctl.Deploy => [{Ehosctl.Output, :offered}],
    Ehosctl.Deployments => [{Ehosctl.Output, :offered}],
    Ehosctl.Domains => [{Ehosctl.Output, :offered}],
    Ehosctl.EnvTemplates => [{Ehosctl.Output, :offered}],
    Ehosctl.GitHubAccounts => [{Ehosctl.Output, :offered}],
    Ehosctl.GitHubActions => [{Ehosctl.Output, :offered}],
    Ehosctl.Init => [{Ehosctl.Output, :offered}, {IO, :puts}],
    Ehosctl.Install => [{Ehosctl.Output, :offered}],
    Ehosctl.InstallationLine => [{Ehosctl.Output, :offered}, {IO, :puts}],
    Ehosctl.Installations => [{Ehosctl.Output, :offered}],
    Ehosctl.License => [{Ehosctl.Output, :offered}, {String, :pad_trailing}],
    Ehosctl.Link => [{Ehosctl.Output, :offered}],
    Ehosctl.People => [{IO, :puts}],
    Ehosctl.Promote => [{Ehosctl.Output, :offered}],
    Ehosctl.Resources => [{Ehosctl.Output, :offered}],
    Ehosctl.ResourcesPrepareSql => [{IO, :puts}],
    Ehosctl.RoleBindings => [{IO, :puts}],
    Ehosctl.Server => [{Ehosctl.Output, :offered}],
    Ehosctl.TemplateEntries => [{Ehosctl.Output, :offered}],
    Ehosctl.TemplateServiceEntries => [{Ehosctl.Output, :offered}],
    Ehosctl.Versions => [{Ehosctl.Output, :offered}]
  }

  test "only Ehosctl.Output builds a person's text, but for the modules listed with their reason" do
    {:ok, modules} = :application.get_key(:ehosctl, :modules)
    # This package's `lib/`, wherever the test runs from; not `test/support/`, which `test`
    # compiles into the application too.
    lib = Path.join(Path.dirname(Mix.Project.project_file()), "lib") <> "/"

    found =
      for module <- modules,
          module != Ehosctl.Output,
          String.starts_with?(to_string(module.module_info(:compile)[:source]), lib),
          calls = hand_built(module),
          calls != [],
          into: %{},
          do: {module, calls}

    # None when the beams were compiled at another path: then this test would check nothing.
    assert found != %{}, "no module of ehosctl that builds text is compiled from #{lib}"

    listed =
      @hand_built_for_good
      |> Map.new(fn {module, {calls, _reason}} -> {module, calls} end)
      |> Map.merge(@hand_built_until_moved, fn _module, good, moved ->
        Enum.sort(good ++ moved)
      end)

    assert found == listed
  end

  # Here, since ehosctl is the package that depends on oidcc: elsewhere its modules are undefined.
  test "sees every call into oidcc, by its Elixir and its Erlang modules, a URL built included" do
    {:module, _module, beam, _} =
      defmodule Requests do
        @moduledoc false
        @compile :debug_info

        def token(code, context), do: Oidcc.Token.retrieve(code, context, %{})
        def url(context), do: Oidcc.Authorization.create_redirect_url(context, %{})
        def worker(name), do: Oidcc.ProviderConfiguration.Worker.refresh_jwks(name)
        def top(name), do: Oidcc.retrieve_token("code", name, "id", "secret", %{})
        def erlang(context), do: :oidcc_token.jwt_profile("subject", context, %{}, %{})
        def http(request), do: :oidcc_http_util.request(:post, request, %{topic: []}, %{})
        def another(term), do: OidccLike.read(term)
      end

    assert EhosTools.ConventionsCase.ways_out(beam) == [
             {Oidcc, :retrieve_token},
             {Oidcc.Authorization, :create_redirect_url},
             {Oidcc.ProviderConfiguration.Worker, :refresh_jwks},
             {Oidcc.Token, :retrieve},
             {:oidcc_http_util, :request},
             {:oidcc_token, :jwt_profile}
           ]
  end

  # The calls of `@hand_built` in `module`'s functions, each once and sorted, from the code Elixir
  # expanded: an alias or a pipe already names the module it calls.
  defp hand_built(module) do
    {^module, beam, _path} = :code.get_object_code(module)

    {:ok, {^module, [debug_info: {:debug_info_v1, backend, data}]}} =
      :beam_lib.chunks(beam, [:debug_info])

    {:ok, %{definitions: definitions}} = backend.debug_info(:elixir_v1, module, data, [])

    {_ast, found} =
      definitions
      |> Enum.flat_map(fn {_name_arity, _kind, _meta, clauses} -> clauses end)
      |> Enum.map(fn {_meta, args, guards, body} -> [args, guards, body] end)
      |> Macro.prewalk(MapSet.new(), fn
        {{:., _, [callee, function]}, _, _} = node, found ->
          if {callee, function} in @hand_built,
            do: {node, MapSet.put(found, {callee, function})},
            else: {node, found}

        node, found ->
          {node, found}
      end)

    Enum.sort(found)
  end
end
