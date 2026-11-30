defmodule Mix.Tasks.EhosApp.DockerfileTest do
  use ExUnit.Case, async: true

  import Igniter.Test

  # The lines around the step, as `phx.gen.release --docker` writes them in Phoenix 1.8.
  @phoenix """
  # install mix dependencies
  COPY mix.exs mix.lock ./
  RUN mix deps.get --only $MIX_ENV
  RUN mkdir config
  """

  # The step as ehos_app 0.2 wrote it, before ehos_design.
  @step_0_2 """
  # install mix dependencies
  COPY mix.exs mix.lock ./
  # eh_os_contract is read from a private repository, with a GitHub token passed as the
  # build secret `github_token`. It reaches this step alone and no layer of the image:
  #
  #     docker build --secret id=github_token,env=GITHUB_TOKEN .
  RUN --mount=type=secret,id=github_token,required=true \\
    GIT_CONFIG_COUNT=1 \\
    GIT_CONFIG_KEY_0="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/eh-os-contract.insteadOf" \\
    GIT_CONFIG_VALUE_0="https://github.com/EmpoweredHouse/eh-os-contract" \\
    mix deps.get --only $MIX_ENV
  RUN mkdir config
  """

  # The build dependencies and the assets step, as `phx.gen.release --docker` writes them in
  # Phoenix 1.8 for a project with assets.
  @phoenix_assets """
  # install build dependencies
  RUN apt-get update \\
    && apt-get install -y --no-install-recommends build-essential git \\
    && rm -rf /var/lib/apt/lists/*

  #{@phoenix}
  COPY config/config.exs config/${MIX_ENV}.exs config/
  RUN mix deps.compile

  RUN mix assets.setup

  COPY priv priv
  """

  # The step as 0.38.0 to 0.42 wrote it, fetching the dependencies with the GitHub token from
  # the build secret, for EHOS's two repositories alone, while they were private.
  @secret_step """
  # ehos_contract and ehos_design are read from private repositories, with a GitHub token
  # passed as the build secret `github_token`. It reaches this step alone and no layer of
  # the image:
  #
  #     docker build --secret id=github_token,env=GITHUB_TOKEN .
  RUN --mount=type=secret,id=github_token,required=true \\
    GIT_CONFIG_COUNT=2 \\
    GIT_CONFIG_KEY_0="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/ehos_contract.insteadOf" \\
    GIT_CONFIG_VALUE_0="https://github.com/EmpoweredHouse/ehos_contract" \\
    GIT_CONFIG_KEY_1="url.https://x-access-token:$(cat /run/secrets/github_token)@github.com/EmpoweredHouse/ehos-tools.insteadOf" \\
    GIT_CONFIG_VALUE_1="https://github.com/EmpoweredHouse/ehos-tools" \\
    mix deps.get --only $MIX_ENV
  """

  # The step as 0.3.0 to 0.37 wrote it, for the library under its name before 0.16.0.
  @secret_step_0_37 @secret_step
                    |> String.replace("# ehos_contract and", "# eh_os_contract and")
                    |> String.replace(
                      "EmpoweredHouse/ehos_contract",
                      "EmpoweredHouse/eh-os-contract"
                    )

  # Phoenix's lines around the step, the step given the build secret by 0.38.0 to 0.42.
  @with_secret """
  # install mix dependencies
  COPY mix.exs mix.lock ./
  #{@secret_step}\
  RUN mkdir config
  """

  # The layer that fetches Tailwind with curl, checked against the release's sums.
  @tailwind_fetch """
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

  # Phoenix's Dockerfile for a project with assets, with curl among the build dependencies, and
  # Tailwind fetched before `mix assets.setup`.
  @phoenix_assets_fetched """
  # install build dependencies
  RUN apt-get update \\
    && apt-get install -y --no-install-recommends build-essential git curl ca-certificates \\
    && rm -rf /var/lib/apt/lists/*

  #{@phoenix}
  COPY config/config.exs config/${MIX_ENV}.exs config/
  RUN mix deps.compile

  #{@tailwind_fetch}
  RUN mix assets.setup

  COPY priv priv
  """

  # What the task says of a secret step it did not write.
  @secret_notice """
  The Dockerfile asks for the build secret github_token, which no version of ehos_app
  wrote in this form, so it was left as it is. ehos_contract and ehos_design are read
  from public repositories, so git needs no token for them, and the CI workflow this
  version writes passes no secret: a step that requires it fails the image build.
  Remove the secret and the GIT_CONFIG_* variables from that step, as Phoenix writes it:

      RUN mix deps.get --only $MIX_ENV

  If a dependency of your own needs a token, keep the step, and give the image job's
  build step in .github/workflows/ci.yml a repository secret that can only read that
  dependency's repository. Do not give it the job's own token: that token can write
  packages, and the code of every dependency runs in that step.
  """

  test "leaves Phoenix's step that fetches the dependencies as it is, with no build secret" do
    igniter = with_dockerfile(@phoenix)

    assert_unchanged(igniter)
    assert igniter.notices == []
  end

  test "puts the step 0.38.0 to 0.42 wrote, with the build secret, back to Phoenix's" do
    assert with_dockerfile(@with_secret) |> dockerfile() == @phoenix
  end

  test "puts the step ehos_app 0.2 wrote back to Phoenix's" do
    assert with_dockerfile(@step_0_2) |> dockerfile() == @phoenix
  end

  test "puts the step ehos_app 0.3.0 to 0.37 wrote back to Phoenix's" do
    step = String.replace(@with_secret, @secret_step, @secret_step_0_37)
    assert step != @with_secret
    assert with_dockerfile(step) |> dockerfile() == @phoenix
  end

  test "puts every copy of a step an earlier version wrote back to Phoenix's, in one run, and a second run changes nothing" do
    two_stages = @with_secret <> "FROM builder AS second\n" <> @with_secret
    igniter = with_dockerfile(two_stages)

    assert dockerfile(igniter) == @phoenix <> "FROM builder AS second\n" <> @phoenix
    assert igniter.notices == []

    igniter
    |> apply_igniter!()
    |> Igniter.compose_task("ehos_app.dockerfile", [])
    |> assert_unchanged()
  end

  test "says what to remove from a secret step whose mount names its options in another order" do
    changed =
      String.replace(
        @with_secret,
        "--mount=type=secret,id=github_token,required=true",
        "--mount=type=secret,required=true,id=github_token"
      )

    igniter = with_dockerfile(changed)

    assert_unchanged(igniter)
    assert igniter.notices == [@secret_notice]
  end

  test "says what to remove from a secret step that names the secret by its target alone" do
    changed =
      String.replace(
        @with_secret,
        "--mount=type=secret,id=github_token,required=true",
        "--mount=type=secret,target=/run/secrets/github_token,required=true"
      )

    igniter = with_dockerfile(changed)

    assert_unchanged(igniter)
    assert igniter.notices == [@secret_notice]
  end

  test "says nothing of a secret step that mounts another secret" do
    for mount <- [
          "--mount=type=secret,target=/run/secrets/github_token.txt",
          "--mount=type=secret,id=npm,target=/run/secrets/github_token",
          "--mount=type=cache,target=/github_token",
          "echo hi # --mount=type=secret,id=github_token"
        ] do
      igniter = with_dockerfile(@phoenix <> "RUN #{mount} mix deps.get\n")

      assert {mount, igniter.notices} == {mount, []}
    end
  end

  test "says what to remove from a secret step in capitals, lowercase, quoted, continued on the next line, or named by its source" do
    for run <- [
          "RUN --mount=TYPE=secret,ID=github_token",
          "RUN --mount=type=secret,src=github_token",
          "run --mount=type=secret,id=github_token",
          ~s(RUN --mount=type=secret,id="github_token",required=true),
          "RUN --mount=type=secret,\\\nid=github_token,required=true",
          "RUN --network=default \\\n  # the dependencies\n  --mount=type=secret,id=github_token"
        ] do
      igniter = with_dockerfile(@phoenix <> "#{run} mix deps.get\n")

      assert {run, igniter.notices} == {run, [@secret_notice]}
    end
  end

  test "says nothing of a secret step the developer commented out" do
    commented =
      @phoenix <> "# RUN --mount=type=secret,id=github_token,required=true mix deps.get\n"

    igniter = with_dockerfile(commented)

    assert_unchanged(igniter)
    assert igniter.notices == []
  end

  test "puts an earlier version's step back to Phoenix's beside a secret step of the developer's, and says what to remove" do
    own = String.replace(@with_secret, "are read from private", "are read, private,")
    igniter = with_dockerfile(@with_secret <> "FROM builder AS second\n" <> own)

    assert dockerfile(igniter) == @phoenix <> "FROM builder AS second\n" <> own
    assert igniter.notices == [@secret_notice]
  end

  test "says what to remove from a secret step of the developer's, and leaves it" do
    changed = String.replace(@with_secret, "are read from private", "are read, private,")
    igniter = with_dockerfile(changed)

    assert_unchanged(igniter)

    assert igniter.notices == [@secret_notice]
  end

  test "fetches Tailwind with curl before `mix assets.setup`, checked against the release's sums" do
    assert with_dockerfile(@phoenix_assets) |> dockerfile() == @phoenix_assets_fetched
  end

  test "gives a project's Dockerfile with the build secret Phoenix's step and the fetch" do
    with_secret = String.replace(@phoenix_assets, @phoenix, @with_secret)

    assert with_dockerfile(with_secret) |> dockerfile() == @phoenix_assets_fetched
  end

  test "is idempotent: a second run changes nothing" do
    with_dockerfile(String.replace(@phoenix_assets, @phoenix, @with_secret))
    |> apply_igniter!()
    |> Igniter.compose_task("ehos_app.dockerfile", [])
    |> assert_unchanged()
  end

  test "leaves a `mix assets.setup` the developer commented out alone" do
    commented = String.replace(@phoenix_assets, "RUN mix assets.setup", "# RUN mix assets.setup")

    assert_unchanged(with_dockerfile(commented))
  end

  test "leaves a Dockerfile that fetches Tailwind already alone" do
    fetched =
      String.replace(@phoenix_assets, "RUN mix assets.setup", """
      RUN bin="$(mix run --no-start --no-compile -e 'IO.write(Tailwind.bin_path())')" && curl -o "$bin" ours
      RUN mix assets.setup\
      """)

    assert_unchanged(with_dockerfile(fetched))
  end

  test "leaves a Dockerfile whose build dependencies are not Phoenix's alone, and says what to add" do
    changed =
      String.replace(@phoenix_assets, "build-essential git \\", "build-essential git ours \\")

    igniter = with_dockerfile(changed)

    assert_unchanged(igniter)

    assert igniter.notices == [
             """
             The Dockerfile's build dependencies are not Phoenix's, so Tailwind's fetch was not
             added. Its `mix assets.setup` downloads Tailwind with Erlang's :httpc, which GitHub's
             release redirect refuses. Install curl and ca-certificates in the builder, and fetch
             it before that step:

             #{@tailwind_fetch}

             """
           ]
  end

  test "leaves a Dockerfile without Phoenix's step alone" do
    igniter = with_dockerfile("# changed by the developer\n")

    assert_unchanged(igniter)
    assert igniter.notices == []
  end

  test "does nothing without a Dockerfile" do
    test_project()
    |> Igniter.compose_task("ehos_app.dockerfile", [])
    |> assert_unchanged()
  end

  defp with_dockerfile(content) do
    test_project()
    |> Igniter.create_new_file("Dockerfile", content)
    |> apply_igniter!()
    |> Igniter.compose_task("ehos_app.dockerfile", [])
  end

  # After `apply_igniter!/1`, the test project reads back only `**/*.*`, which leaves out
  # `Dockerfile`; it is in its `test_files`.
  defp dockerfile(igniter) do
    igniter
    |> apply_igniter!()
    |> Map.fetch!(:assigns)
    |> Map.fetch!(:test_files)
    |> Map.fetch!("Dockerfile")
  end
end
