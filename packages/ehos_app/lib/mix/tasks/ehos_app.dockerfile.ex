defmodule Mix.Tasks.EhosApp.Dockerfile.Docs do
  @moduledoc false

  def short_doc,
    do:
      "Removes the build secret an earlier ehos_app gave the Dockerfile, and fetches Tailwind with curl"

  def example, do: "mix ehos_app.dockerfile"

  def long_doc do
    """
    #{short_doc()}

    `ehos_contract` and `ehos_design` are read from public repositories, so the one step of
    the Dockerfile `mix phx.gen.release --docker` generates that fetches dependencies needs no
    token. Earlier versions of `ehos_app` changed that step to read a GitHub token from the
    build secret `github_token`, while the repositories were private. That step, as any of them
    wrote it, is put back to Phoenix's own, and the build takes no secret. A secret step the
    developer changed is left as it is, with a notice saying what to remove.

    It also fetches Tailwind's executable with curl before `mix assets.setup`, which would
    download it with Erlang's `:httpc`: GitHub's release redirect has passed `:httpc`'s limit on
    a response's headers since 23 October 2026, so the build fails without it
    ([eh-os#973](https://github.com/EmpoweredHouse/eh-os/issues/973)). The version, the target
    and the path are the `tailwind` package's own, and the executable is checked against the
    release's `sha256sums.txt`, which catches a corrupted download, though not a release
    replaced on GitHub, where both files come from. curl is installed beside Phoenix's build
    dependencies.

    `mix ehos_app.install` runs it after `phx.gen.release`. A project with no Dockerfile, and
    one that has these changes already, is left as it is. Where the build dependencies are not
    Phoenix's, the file is left too, and a notice shows the step to write by hand.

    ## Example

    ```sh
    #{example()}
    ```
    """
  end
end

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.EhosApp.Dockerfile do
    @shortdoc "#{__MODULE__.Docs.short_doc()}"
    @moduledoc __MODULE__.Docs.long_doc()

    use Igniter.Mix.Task

    # The step as `phx.gen.release --docker` writes it, from Phoenix 1.7 on.
    @deps_get "RUN mix deps.get --only $MIX_ENV\n"
    @secret "--mount=type=secret,id=github_token"

    # The steps earlier versions wrote while ehos_contract and ehos-tools were private, each of
    # which an upgrade puts back to Phoenix's: 0.38.0 to 0.42's, for `EmpoweredHouse/ehos_contract`
    # and ehos-tools; 0.3.0 to 0.37's, for the library under its old name, `eh_os_contract`, from
    # `EmpoweredHouse/eh-os-contract`, and ehos-tools; and 0.2's, for the library alone.
    @deps_get_with_secret_0_42 """
    # ehos_contract and ehos_design are read from private repositories, with a GitHub token
    # passed as the build secret `github_token`. It reaches this step alone and no layer of
    # the image:
    #
    #     docker build --secret id=github_token,env=GITHUB_TOKEN .
    RUN #{@secret},required=true \\
      GIT_CONFIG_COUNT=2 \\
      GIT_CONFIG_KEY_0="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/ehos_contract.insteadOf" \\
      GIT_CONFIG_VALUE_0="https://github.com/EmpoweredHouse/ehos_contract" \\
      GIT_CONFIG_KEY_1="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/ehos-tools.insteadOf" \\
      GIT_CONFIG_VALUE_1="https://github.com/EmpoweredHouse/ehos-tools" \\
      mix deps.get --only $MIX_ENV
    """
    @deps_get_with_secret_0_37 """
    # eh_os_contract and ehos_design are read from private repositories, with a GitHub token
    # passed as the build secret `github_token`. It reaches this step alone and no layer of
    # the image:
    #
    #     docker build --secret id=github_token,env=GITHUB_TOKEN .
    RUN #{@secret},required=true \\
      GIT_CONFIG_COUNT=2 \\
      GIT_CONFIG_KEY_0="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/eh-os-contract.insteadOf" \\
      GIT_CONFIG_VALUE_0="https://github.com/EmpoweredHouse/eh-os-contract" \\
      GIT_CONFIG_KEY_1="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/ehos-tools.insteadOf" \\
      GIT_CONFIG_VALUE_1="https://github.com/EmpoweredHouse/ehos-tools" \\
      mix deps.get --only $MIX_ENV
    """
    @deps_get_with_secret_0_2 """
    # eh_os_contract is read from a private repository, with a GitHub token passed as the
    # build secret `github_token`. It reaches this step alone and no layer of the image:
    #
    #     docker build --secret id=github_token,env=GITHUB_TOKEN .
    RUN #{@secret},required=true \\
      GIT_CONFIG_COUNT=1 \\
      GIT_CONFIG_KEY_0="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/eh-os-contract.insteadOf" \\
      GIT_CONFIG_VALUE_0="https://github.com/EmpoweredHouse/eh-os-contract" \\
      mix deps.get --only $MIX_ENV
    """

    # The lines as `phx.gen.release --docker` writes them: the build dependencies' end, which
    # Phoenix 1.7 and 1.8 share, and the step that downloads Tailwind and esbuild.
    @build_dependencies "build-essential git \\\n"
    @build_dependencies_with_curl "build-essential git curl ca-certificates \\\n"
    # A line of its own, so that a step the developer commented out is not brought back.
    @assets_setup "\nRUN mix assets.setup\n"

    # sha256sum fails on an empty check file, so a target missing from the sums refuses the
    # build rather than passing it.
    @fetch_tailwind """
    # The tailwind package downloads its executable with Erlang's :httpc, whose 10 KiB limit on
    # a response's headers GitHub's release redirect passes since 23 October 2026, so a build
    # without this layer cached fails (EmpoweredHouse/eh-os#973). curl fetches it instead, for
    # the architecture being built, checked against the release's own sha256sums.txt, into the
    # path the package looks in; `mix assets.setup` then finds it and downloads nothing.
    RUN version="$(mix run --no-start --no-compile -e 'IO.write(Tailwind.configured_version())')" \\
      && target="$(mix run --no-start --no-compile -e 'IO.write(Tailwind.configured_target())')" \\
      && bin="$(mix run --no-start --no-compile -e 'IO.write(Tailwind.bin_path())')" \\
      && base="https://github.com/tailwindlabs/tailwindcss/releases/download/v${version}" \\
      && mkdir -p "$(dirname "$bin")" \\
      && curl -fsSL --retry 3 --retry-all-errors -o "$bin" "$base/tailwindcss-$target" \\
      && curl -fsSL --retry 3 --retry-all-errors -o /tmp/tailwind.sums "$base/sha256sums.txt" \\
      && sed -n "s# ./tailwindcss-$target\\$# $bin#p" /tmp/tailwind.sums > /tmp/tailwind.check \\
      && sha256sum -c /tmp/tailwind.check \\
      && rm /tmp/tailwind.sums /tmp/tailwind.check \\
      && chmod +x "$bin"

    """

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{group: :ehos, example: __MODULE__.Docs.example()}
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      igniter = Igniter.include_existing_file(igniter, "Dockerfile")

      if Igniter.exists?(igniter, "Dockerfile") do
        content = igniter.rewrite |> Rewrite.source!("Dockerfile") |> Rewrite.Source.get(:content)

        igniter
        |> build_secret(content)
        |> fetch_tailwind(content)
      else
        igniter
      end
    end

    # Every copy of a step an earlier version wrote is put back to Phoenix's, so a second run finds
    # none. A secret step left after that is the developer's, found by its mount's options in any
    # order, and gets the notice.
    defp build_secret(igniter, content) do
      replaced =
        Enum.reduce(
          [@deps_get_with_secret_0_42, @deps_get_with_secret_0_37, @deps_get_with_secret_0_2],
          content,
          &String.replace(&2, &1, @deps_get)
        )

      igniter
      |> replace_content(content, replaced)
      |> secret_notice(replaced)
    end

    defp secret_notice(igniter, content) do
      if secret_mount?(content) do
        Igniter.add_notice(igniter, """
        The Dockerfile asks for the build secret github_token, which no version of ehos_app
        wrote in this form, so it was left as it is. ehos_contract and ehos_design are read
        from public repositories, so git needs no token for them, and the CI workflow this
        version writes passes no secret: a step that requires it fails the image build.
        Remove the secret and the GIT_CONFIG_* variables from that step, as Phoenix writes it:

            #{String.trim(@deps_get)}

        If a dependency of your own needs a token, keep the step, and give the image job's
        build step in .github/workflows/ci.yml a repository secret that can only read that
        dependency's repository. Do not give it the job's own token: that token can write
        packages, and the code of every dependency runs in that step.
        """)
      else
        igniter
      end
    end

    # A `--mount` of the build secret `github_token`, among the flags an instruction `RUN`, in any
    # case, gives before its command. The instructions are read as Docker reads them: comment
    # lines dropped, and a line that ends in `\` joined with the next. A comment, the command and
    # its arguments are not read. Each mount's options are read as BuildKit reads them, its quotes
    # removed: keys in any case and order, the secret named by `id`, `src` or `source`, else by the
    # basename of its target. Read word by word, so a long line costs its length.
    defp secret_mount?(content) do
      content
      |> String.split(~r/\r?\n/)
      |> Enum.reject(&String.starts_with?(String.trim_leading(&1), "#"))
      |> Enum.join("\n")
      |> String.replace("\\\n", "")
      |> String.split("\n")
      |> Enum.flat_map(&mounts/1)
      |> Enum.any?(&github_token_secret?(mount_options(&1)))
    end

    defp mounts(line) do
      line
      |> String.split()
      |> Enum.drop_while(&(String.upcase(&1) == "RUN"))
      |> Enum.take_while(&String.starts_with?(&1, "--"))
      |> Enum.flat_map(fn
        "--mount=" <> mount -> [mount]
        _flag -> []
      end)
    end

    defp mount_options(mount) do
      mount
      |> String.replace(["\"", "'"], "")
      |> String.split(",")
      |> Map.new(fn option ->
        [key | value] = String.split(option, "=", parts: 2)
        {String.downcase(key), Enum.join(value)}
      end)
    end

    defp github_token_secret?(%{"type" => type} = options),
      do: String.downcase(type) == "secret" and secret_name(options) == "github_token"

    defp github_token_secret?(_options), do: false

    defp secret_name(options) do
      Enum.find_value(~w(id src source), &options[&1]) ||
        options |> secret_target() |> Path.basename()
    end

    defp secret_target(options), do: Enum.find_value(~w(target dst destination), "", &options[&1])

    defp replace_content(igniter, content, content), do: igniter

    defp replace_content(igniter, _content, replaced) do
      Igniter.update_file(igniter, "Dockerfile", &Rewrite.Source.update(&1, :content, replaced))
    end

    # Only `phx.gen.release`'s own lines are changed. Without `mix assets.setup` there is no
    # Tailwind to fetch; a Dockerfile that reads `Tailwind.bin_path()` fetches it already.
    defp fetch_tailwind(igniter, content) do
      cond do
        content =~ "Tailwind.bin_path()" or not (content =~ @assets_setup) ->
          igniter

        content =~ @build_dependencies ->
          replace_once(igniter, [
            {@build_dependencies, @build_dependencies_with_curl},
            {@assets_setup, "\n" <> @fetch_tailwind <> String.trim_leading(@assets_setup)}
          ])

        true ->
          Igniter.add_notice(igniter, """
          The Dockerfile's build dependencies are not Phoenix's, so Tailwind's fetch was not
          added. Its `mix assets.setup` downloads Tailwind with Erlang's :httpc, which GitHub's
          release redirect refuses. Install curl and ca-certificates in the builder, and fetch
          it before that step:

          #{@fetch_tailwind}
          """)
      end
    end

    # Each pair's first occurrence in the Dockerfile, replaced by its second.
    defp replace_once(igniter, replacements) do
      Igniter.update_file(igniter, "Dockerfile", fn source ->
        Rewrite.Source.update(source, :content, &replaced_once(&1, replacements))
      end)
    end

    defp replaced_once(content, replacements) do
      Enum.reduce(replacements, content, fn {from, to}, content ->
        String.replace(content, from, to, global: false)
      end)
    end
  end
else
  defmodule Mix.Tasks.EhosApp.Dockerfile do
    @shortdoc "#{__MODULE__.Docs.short_doc()} | Install `igniter` to use"
    @moduledoc __MODULE__.Docs.long_doc()

    use Mix.Task

    @impl Mix.Task
    def run(_argv) do
      Mix.shell().error("""
      The task 'ehos_app.dockerfile' requires igniter. Please install igniter and try again.

      For more information, see: https://hexdocs.pm/igniter/readme.html#installing-igniter
      """)

      exit({:shutdown, 1})
    end
  end
end
