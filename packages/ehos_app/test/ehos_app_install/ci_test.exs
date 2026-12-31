defmodule Mix.Tasks.EhosApp.InstallTest.CI do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  # Each workflow an earlier version wrote, by the first version that wrote it, as
  # test/fixtures/ci_workflows/<version>.yml.
  @earlier_workflows ~w(0.2.0 0.2.1 0.3.0 0.5.0 0.6.1 0.8.0 0.15.0 0.16.0 0.17.0 0.18.0 0.19.0
                        0.22.0 0.23.0 0.25.0 0.26.0 0.28.0 0.29.0 0.30.0 0.31.0 0.32.0 0.34.0
                        0.35.0 0.36.0 0.37.0 0.38.0 0.39.0 0.40.0 0.41.0
                        0.42.0 0.43.0 0.44.0 0.45.0 0.46.0 0.47.0 0.49.0 0.50.0 0.51.0 0.52.0)

  # The review workflows likewise, as test/fixtures/review_workflows/<version>.yml.
  @earlier_review_workflows ~w(0.15.0 0.38.0 0.42.0 0.43.0)

  @template "priv/templates/ehos_app.install/ci.yml.eex"
  @review_template "priv/templates/ehos_app.install/review.yml.eex"

  # The check job's steps, each by its name, else its id, its action, its command or the step it
  # waits for.
  @check_steps [
    "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
    "postgres",
    "jdx/mise-action@a5ec3d509d64a7ab52a24d42140b1d69468bb72d",
    "Install ehosctl",
    "cache",
    "mix local.hex --force",
    "mix deps.get",
    "Check ehosctl is ${{ env.PINNED_EHOSCTL_VERSION }}'s binary",
    {:wait, "postgres"},
    "mise exec -- ehosctl verify",
    "actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9",
    "Check ehosctl verify wrote the bundle",
    "actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9"
  ]

  # The check job's fetch of the test environment's dependencies, from public repositories, with
  # no token.
  @deps_get ~S'''
  name: mix deps.get
  run: mix deps.get --only test --check-locked
  '''

  describe "CI" do
    # ehos-tools#1326: a tag can be moved by the action's owner, a commit cannot. The tag stays
    # in a comment beside it, for whoever reads or moves the pin.
    test "uses every action of another repository by a commit, with its tag beside it" do
      installed = installed()

      unpinned =
        for path <- ~w(.github/workflows/ci.yml .github/workflows/review.yml),
            line <- installed |> content(path) |> String.split("\n"),
            line =~ ~r/^\s*(- )?uses: /,
            not (line =~ ~r/uses: [\w.-]+\/[\w.\/-]+@[0-9a-f]{40} # v\d[\w.]*$/),
            do: {path, String.trim(line)}

      assert unpinned == []
    end

    test "gates the project with ehosctl verify, and builds the image by digest beside it" do
      workflow = workflow()
      check = workflow["jobs"]["check"]["steps"]

      # The gates are `ehosctl verify`'s alone, not listed again here, where they could drift
      # from what a developer runs; the `ehosctl` it pins runs the schema check too. The
      # dependencies are fetched first, so `verify`'s own fetch finds them.
      assert outline(check) == @check_steps

      assert step(check, "run", "mise exec -- ehosctl verify") == %{
               "run" => "mise exec -- ehosctl verify"
             }

      # PostgreSQL starts beside the steps that do not need it, and the gates wait for it.
      assert step(check, "id", "postgres") ==
               yaml(~S'''
               id: postgres
               uses: ikalnytskyi/action-setup-postgres@c4dda34aae1c821e3a771b68b73b13af3198a7ee # v8
               background: true
               ''')

      # The bundle `verify` writes, the manifest and every graph document with `bundle.json`
      # (eh-os D-146), is the artifact, and nothing beside it. With an `ehos_contract` before
      # its bundle task, `verify` writes the manifest alone, and the job stops there, saying why,
      # rather than uploading a manifest EHOS cannot register as a build (ehos-tools#520).
      assert step(check, "name", "Check ehosctl verify wrote the bundle") ==
               yaml(~S'''
               name: Check ehosctl verify wrote the bundle
               run: |
                 if [ ! -f _build/ehos.bundle/bundle.json ]; then
                   echo "::error::ehosctl verify wrote no bundle into _build/ehos.bundle/: this project's ehos_contract has no mix ehos_contract.bundle, which ehos_contract has from v0.12.0. Running mix ehos_app.install again moves a pin an earlier ehos_app wrote; move one of your own by hand."
                   exit 1
                 fi
               ''')

      assert step(
               check,
               "uses",
               "actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9"
             ) ==
               yaml(~S'''
               uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
               with:
                 name: ehos-bundle
                 path: _build/ehos.bundle
                 if-no-files-found: error
               ''')

      image = workflow["jobs"]["image"]

      # Beside `check`, so a pull request waits for the longer of the two, not for their sum
      # (ehos-tools#1546). Without `needs`, the job carries `check`'s condition itself.
      assert Map.take(image, ["needs", "if", "permissions"]) == %{
               "if" => workflow["jobs"]["check"]["if"],
               "permissions" => %{"contents" => "read", "packages" => "write"}
             }

      assert step(image["steps"], "id", "build") ==
               yaml(~S'''
               id: build
               uses: docker/build-push-action@c3c9e263c25d99ce0380d002d59b67737d91b0dc # v7.4.0
               with:
                 context: .
                 platforms: ${{ matrix.platform }}
                 labels: ${{ steps.meta.outputs.labels }}
                 outputs: type=image,name=${{ steps.name.outputs.image }},push-by-digest=true,name-canonical=true,push=${{ (github.event_name == 'push' || (github.event.pull_request.head.repo.full_name == github.repository && !endsWith(github.actor, '[bot]') && vars.EHOSCTL_URL != '')) }}
               ''')

      publish = workflow["jobs"]["publish"]

      # Nothing is tagged, published or registered until the gates and both images passed.
      assert Map.take(publish, ["needs", "permissions"]) == %{
               "needs" => ["check", "image"],
               "permissions" => %{
                 "contents" => "read",
                 "packages" => "write",
                 "id-token" => "write"
               }
             }

      assert step(publish["steps"], "id", "index") ==
               yaml(~S'''
               if: steps.installation.outputs.publishes == 'true'
               id: index
               working-directory: digests
               env:
                 IMAGE: ${{ steps.name.outputs.image }}
                 TAG: ${{ steps.meta.outputs.version }}
               run: |
                 sources=()
                 for digest in *; do sources+=("$IMAGE@sha256:$digest"); done
                 docker buildx imagetools create --tag "$IMAGE:$TAG" "${sources[@]}"
                 digest=$(docker buildx imagetools inspect "$IMAGE:$TAG" --format '{{json .Manifest}}' | jq -r .digest)
                 echo "digest=$digest" >> "$GITHUB_OUTPUT"
               ''')

      assert step(publish["steps"], "run", ~S|echo "${IMAGE}@${DIGEST}" > ehos-deployment/image|) ==
               yaml(~S'''
               if: steps.installation.outputs.publishes == 'true'
               env:
                 IMAGE: ${{ steps.name.outputs.image }}
                 DIGEST: ${{ steps.index.outputs.digest }}
               run: echo "${IMAGE}@${DIGEST}" > ehos-deployment/image
               ''')
    end

    # ehos_contract and ehos-tools are public, so no step mints a token of the GitHub App that
    # read them while they were private, and no job needs a secret: Dependabot's pull requests
    # and a fork's run CI as the repository's own do.
    test "reads ehos_contract, ehos-tools and ehosctl's release with no secret" do
      workflow = File.read!(@template)
      jobs = workflow()["jobs"]

      refute workflow =~ "secrets."
      refute workflow =~ ~r/^\s+secrets:/m
      refute workflow =~ ~r/secret-(envs|files):/
      refute workflow =~ "toJSON(secrets"
      refute workflow =~ "secrets["
      refute workflow =~ ~r/(?<!persist_)github_token/
      refute workflow =~ "create-github-app-token"
      refute workflow =~ "insteadOf"
      assert step(jobs["check"]["steps"], "name", "mix deps.get") == yaml(@deps_get)
    end

    # git needs no credential after a checkout, so none keeps the job's token in `.git/config`,
    # where the code of a dependency, or of the image's build, could read it.
    test "keeps the job's token out of every checkout" do
      checkouts =
        for {name, job} <- workflow()["jobs"],
            step <- job["steps"],
            String.starts_with?(step["uses"] || "", "actions/checkout@"),
            do: {name, step["with"]["persist-credentials"]}

      assert checkouts != []
      assert Enum.reject(checkouts, &match?({_job, false}, &1)) == []
    end

    # mise needs the job's token to download the toolchain, and a private repository's source can
    # be read with it, so it reaches no step that runs a dependency's code (ehos-tools#118):
    # mise-action keeps it to itself, and only "Install ehosctl" is given it again. mise is
    # pinned too, so a new release of it changes no application's CI by itself.
    test "pins mise, and gives its token to no step after the toolchain's but ehosctl's install" do
      installed = installed()
      paths = ~w(.github/workflows/ci.yml .github/workflows/review.yml)

      steps =
        for path <- paths,
            {_, job} <-
              installed |> content(path) |> YamlElixir.read_from_string!() |> Map.get("jobs"),
            step <- job["steps"],
            do: step

      assert for(%{"uses" => "jdx/mise-action@" <> _} = step <- steps, do: step["with"]) ==
               List.duplicate(%{"version" => "2026.12.19", "persist_github_token" => false}, 3)

      # Wherever a workflow could set it: an `env:` of any level, or a line of a script.
      named =
        for path <- paths,
            line <- installed |> content(path) |> String.split("\n"),
            line =~ ~r/^[^#]*MISE_GITHUB_TOKEN/,
            do: {path, String.trim(line)}

      assert named == [{hd(paths), "MISE_GITHUB_TOKEN: ${{ github.token }}"}]
      assert step(steps, "name", "Install ehosctl")["env"] |> Map.keys() == ["MISE_GITHUB_TOKEN"]
    end

    # mise installs `ehosctl` from ehos-tools' releases, checking their public attestations first
    # with the job's token, which may only read the contents of the application's repository
    # (ehos-tools#1323). The step that installs is the one that hands mise the token,
    # and it comes before any dependency's code runs. The binary
    # runs only once it is checked against the SHA-256 its release published, since a release's
    # asset can be replaced under the same tag.
    test "installs the released ehosctl with mise, with the job's read-only token, and checks it" do
      check = workflow()["jobs"]["check"]
      steps = check["steps"]

      assert check["permissions"] == %{"contents" => "read"}

      install = step(steps, "name", "Install ehosctl")

      assert install ==
               yaml(~S'''
               name: Install ehosctl
               env:
                 MISE_GITHUB_TOKEN: ${{ github.token }}
               run: mise use -g "github:EmpoweredHouse/ehos-tools@$PINNED_EHOSCTL_VERSION"
               ''')

      assert for(step <- steps, inspect(step) =~ "github.token", do: step) == [install]

      assert for(step <- steps, Map.has_key?(step["env"] || %{}, "MISE_GITHUB_TOKEN"), do: step) ==
               [install]

      assert step(steps, "name", "Check ehosctl is ${{ env.PINNED_EHOSCTL_VERSION }}'s binary") ==
               yaml(~S'''
               name: Check ehosctl is ${{ env.PINNED_EHOSCTL_VERSION }}'s binary
               run: |
                 echo "$PINNED_EHOSCTL_SHA256  $(mise which ehosctl)" |
                   sha256sum --check --strict -
               ''')

      assert outline(steps) == @check_steps
    end

    # The workflow names the `ehosctl` it runs once, so a later `ehos_app` moves every job to a
    # later one by two values: each install reads the release `PINNED_EHOSCTL_VERSION` names, each
    # check the SHA-256 `PINNED_EHOSCTL_SHA256` names, and no job or step sets either of its own,
    # so no job can run another `ehosctl`.
    test "names the ehosctl every job runs, and its SHA-256, once" do
      text = content(installed(), ".github/workflows/ci.yml")
      workflow = YamlElixir.read_from_string!(text)
      %{"PINNED_EHOSCTL_VERSION" => version, "PINNED_EHOSCTL_SHA256" => sha256} = workflow["env"]

      assert Map.keys(workflow["env"]) == ["PINNED_EHOSCTL_SHA256", "PINNED_EHOSCTL_VERSION"]
      assert {:ok, %Version{pre: []}} = Version.parse(to_string(version))
      assert sha256 =~ ~r/\A[0-9a-f]{64}\z/
      assert {occurrences(text, version), occurrences(text, sha256)} == {1, 1}

      steps = for {_, job} <- workflow["jobs"], step <- job["steps"], do: step

      envs =
        Enum.map(workflow["jobs"], fn {_, job} -> job["env"] end) ++ Enum.map(steps, & &1["env"])

      runs = for step <- steps, step["run"], do: step["run"]

      # Neither in an `env:` of a job or a step, nor through `$GITHUB_ENV` or a command's prefix.
      assert for(env <- envs, env, key <- Map.keys(env), key =~ "PINNED_EHOSCTL", do: key) == []
      assert for(run <- runs, run =~ ~r/PINNED_EHOSCTL_\w*=/, do: run) == []

      ehosctl =
        Enum.filter(
          runs,
          &(&1 =~
              ~r{ehos-tools@|EmpoweredHouse/ehos-tools/releases|(-R|--repo) EmpoweredHouse/ehos-tools})
        )

      checks = Enum.filter(runs, &(&1 =~ "sha256sum" and &1 =~ "ehosctl"))

      assert {Enum.map(
                ehosctl,
                &(&1 =~
                    ~r/ehos-tools@\$PINNED_EHOSCTL_VERSION\b|download "v\$PINNED_EHOSCTL_VERSION"/)
              ), Enum.map(checks, &(&1 =~ ~S|echo "$PINNED_EHOSCTL_SHA256 |))} ==
               {[true, true, true, true], [true, true, true, true]}
    end

    # `mix deps.get` prints a package's advisories and exits 0 (ehos-tools#507). `ehosctl verify`
    # audits them from 0.29.0 on, and the job pins a later one, so no step of its own does it
    # twice.
    test "fails on a retired or vulnerable package through ehosctl verify alone" do
      steps = workflow()["jobs"]["check"]["steps"]

      assert outline(steps) == @check_steps
      assert for(step <- steps, inspect(step) =~ "hex.audit", do: step) == []
    end

    # An image for amd64 alone does not start on Apple silicon, where Erlang/OTP fails under
    # x86-64 emulation, nor on an arm64 cluster.
    test "builds the image natively for amd64 and arm64, and deploys one index over both" do
      image = workflow()["jobs"]["image"]

      assert Map.take(image, ["strategy", "runs-on"]) == %{
               "strategy" => %{
                 "matrix" => %{
                   "include" => [
                     %{
                       "runner" => "ubuntu-24.04",
                       "platform" => "linux/amd64",
                       "arch" => "amd64"
                     },
                     %{
                       "runner" => "ubuntu-24.04-arm",
                       "platform" => "linux/arm64",
                       "arch" => "arm64"
                     }
                   ]
                 }
               },
               "runs-on" => "${{ matrix.runner }}"
             }
    end

    # A pull request reads its own caches and its base branch's, never another pull request's: a
    # copy each one saved filled the repository's 10 GB, and GitHub evicted the ones CI builds with
    # (ehos-tools#1547).
    test "restores what it compiled in every run, and saves it from a push alone" do
      steps = workflow()["jobs"]["check"]["steps"]

      assert step(steps, "id", "cache") ==
               yaml(~S'''
               id: cache
               uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
               with:
                 path: |
                   deps
                   _build
                 key: check-${{ hashFiles('.tool-versions') }}-${{ hashFiles('mix.exs') }}-${{ hashFiles('mix.lock') }}-${{ hashFiles('config/config.exs', 'config/test.exs') }}
                 restore-keys: |
                   check-${{ hashFiles('.tool-versions') }}-${{ hashFiles('mix.exs') }}-${{ hashFiles('mix.lock') }}-
                   check-${{ hashFiles('.tool-versions') }}-${{ hashFiles('mix.exs') }}-
               ''')

      assert step(steps, "uses", "actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9") ==
               yaml(~S'''
               if: github.event_name == 'push' && steps.cache.outputs.cache-hit != 'true'
               uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
               with:
                 path: |
                   deps
                   _build
                 key: check-${{ hashFiles('.tool-versions') }}-${{ hashFiles('mix.exs') }}-${{ hashFiles('mix.lock') }}-${{ hashFiles('config/config.exs', 'config/test.exs') }}
               ''')
    end

    # Mix does not compile again what a compiler added to `mix.exs` has not seen. On the `_build` of
    # another `mix.exs`, Boundary takes each such module for unknown, and fails a sound project
    # (ehos-tools#456).
    test "restores no build of another mix.exs into the job that compiles the project" do
      cache = step(workflow()["jobs"]["check"]["steps"], "id", "cache")["with"]
      keys = [cache["key"] | String.split(cache["restore-keys"], "\n", trim: true)]

      assert Enum.reject(keys, &(&1 =~ "${{ hashFiles('mix.exs') }}-")) == []
    end

    # GitHub re-runs a run's jobs up to 30 days after it, and a re-run of `check` or of `publish`
    # alone reads the digests an earlier attempt of `image` uploaded (ehos-tools#1548).
    test "keeps each platform's digest for as long as GitHub re-runs a job" do
      upload =
        Enum.find(
          workflow()["jobs"]["image"]["steps"],
          &(&1["with"]["name"] == "digests-${{ matrix.arch }}")
        )

      assert upload["with"] == %{
               "name" => "digests-${{ matrix.arch }}",
               "path" => "digests/*",
               "if-no-files-found" => "error",
               "retention-days" => 30
             }
    end

    # The step as a runner runs it, with the digests `image` left: an index made of one would name
    # one architecture, and EHOS would register it (ehos-tools#1548).
    @tag :tmp_dir
    test "publishes no index without a digest for each platform it builds", %{tmp_dir: dir} do
      jobs = workflow()["jobs"]

      script =
        step(jobs["publish"]["steps"], "name", "Check both platforms' digests are here")["run"]

      platforms = length(jobs["image"]["strategy"]["matrix"]["include"])

      run = fn count ->
        digests = Path.join(dir, "digests")
        File.rm_rf!(digests)
        if count > 0, do: File.mkdir_p!(digests)
        for n <- 1..count//1, do: File.touch!(Path.join(digests, "digest#{n}"))

        "bash"
        |> System.cmd(["--noprofile", "--norc", "-eo", "pipefail", "-c", script], cd: dir)
        |> elem(1)
      end

      assert Map.new(0..3, &{&1, run.(&1)}) ==
               Map.new(0..3, &{&1, if(&1 == platforms, do: 0, else: 1)})
    end

    # With the test environment's dependencies alone, `deps.unlock --check-unused` reports the
    # children of dev-only ones as unused, and fails every run.
    test "fetches the test environment's dependencies alone, and checks nothing that needs the rest" do
      steps = workflow()["jobs"]["check"]["steps"]

      assert step(steps, "name", "mix deps.get") == yaml(@deps_get)
      assert outline(steps) == @check_steps
    end

    # A pull request of the repository gets a preview of its own on EHOS, with no stored secret
    # (eh-os D-110, ehos-tools T-18, ehos-tools#266); a fork's and a bot's get none, and the
    # environment goes when the pull request closes.
    test "deploys a pull request of the repository to an ephemeral environment of its own, links it, and removes it when it closes" do
      workflow = workflow()
      jobs = workflow["jobs"]

      assert workflow["on"]["pull_request"] == %{
               "types" => ["opened", "synchronize", "reopened", "closed"]
             }

      # One group per pull request, whose closing waits for its run rather than cancelling it: a
      # merged pull request's closing runs on the base branch's ref, which every one shares.
      assert workflow["concurrency"] == %{
               "group" => "ci-${{ github.event.pull_request.number || github.ref }}",
               "cancel-in-progress" =>
                 "${{ github.event_name == 'pull_request' && github.event.action != 'closed' }}"
             }

      assert jobs["check"]["if"] == "github.event.action != 'closed'"

      # A pull request of the repository pushes its image and publishes it, as `main` does, where
      # the repository names its installation.
      assert step(jobs["image"]["steps"], "id", "build")["with"]["outputs"] ==
               "type=image,name=${{ steps.name.outputs.image }},push-by-digest=true,name-canonical=true," <>
                 "push=${{ (github.event_name == 'push' || (github.event.pull_request.head.repo.full_name == github.repository && !endsWith(github.actor, '[bot]') && vars.EHOSCTL_URL != '')) }}"

      assert jobs["publish"]["if"] ==
               "(github.event_name == 'push' || (github.event.pull_request.head.repo.full_name == github.repository && !endsWith(github.actor, '[bot]')))"

      # A pull request is previewed only where the repository turns previews on, and its closing
      # removes a preview only there (eh-os D-156): each condition holds the variable among the
      # terms it joins with `&&`; the whole conditions below hold that no `||` is around it.
      for job <- ["preview", "preview-remove"] do
        assert "vars.EHOS_PREVIEWS == 'true'" in String.split(jobs[job]["if"], ~r/\s*&&\s*/),
               "#{job} can run without vars.EHOS_PREVIEWS == 'true': #{jobs[job]["if"]}"
      end

      # The actions a job that may ask for a token EHOS accepts runs are pinned by commit.
      assert Map.new(["publish", "preview", "preview-remove"], fn job ->
               {job, for(%{"uses" => uses} <- jobs[job]["steps"], do: uses)}
             end) == %{
               "publish" => [
                 "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
                 "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333",
                 "docker/setup-buildx-action@f87e5991a6d7451dcb8d9637bfbc97413f497069",
                 "docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550",
                 "docker/metadata-action@dc802804100637a589fabce1cb79ff13a1411302",
                 "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333",
                 "actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9"
               ],
               "preview" => [],
               "preview-remove" => []
             }

      # The installation is two repository variables, not secrets. Without one `preview` does not
      # run, and `publish` says how to name one. The binary runs only once its SHA-256 is the one
      # `PINNED_EHOSCTL_SHA256` names. A refusal at the count passes, with a warning and a comment
      # under a marker that names no environment, so `preview-remove` removes nothing for it.
      assert jobs["preview"] ==
               yaml(~S'''
               needs: publish
               if: >-
                 github.event_name == 'pull_request' && github.event.action != 'closed' &&
                 github.event.pull_request.head.repo.full_name == github.repository &&
                 !endsWith(github.actor, '[bot]') &&
                 needs.publish.result == 'success' && vars.EHOSCTL_URL != '' && vars.EHOS_PREVIEWS == 'true'
               runs-on: ubuntu-24.04
               permissions:
                 contents: read
                 id-token: write
                 pull-requests: write
               env:
                 EHOSCTL_URL: ${{ vars.EHOSCTL_URL }}
                 EHOSCTL_CA_PEM: ${{ vars.EHOSCTL_CA_PEM }}
                 PULL_REQUEST: ${{ github.event.pull_request.number }}
                 HEAD: ${{ github.event.pull_request.head.sha }}
                 APPLICATION: ${{ needs.publish.outputs.application }}
                 BUILD: ${{ needs.publish.outputs.build }}
               defaults:
                 run:
                   shell: bash
               steps:
                 - id: installation
                   name: The installation
                   run: |
                     if [ -n "$EHOSCTL_CA_PEM" ]; then
                       printf '%s\n' "$EHOSCTL_CA_PEM" > "$RUNNER_TEMP/ehos-ca.pem"
                       echo "EHOSCTL_CA_FILE=$RUNNER_TEMP/ehos-ca.pem" >> "$GITHUB_ENV"
                     fi
                 - name: Install ehosctl ${{ env.PINNED_EHOSCTL_VERSION }}
                   env:
                     GH_TOKEN: ${{ github.token }}
                   run: |
                     gh release download "v$PINNED_EHOSCTL_VERSION" --repo EmpoweredHouse/ehos-tools --pattern ehosctl_linux_x64 --dir "$RUNNER_TEMP"
                     echo "$PINNED_EHOSCTL_SHA256  $RUNNER_TEMP/ehosctl_linux_x64" | sha256sum --check --strict -
                     install -m 0755 "$RUNNER_TEMP/ehosctl_linux_x64" /usr/local/bin/ehosctl
                     ehosctl --version
                 - id: environment
                   name: Make or extend the environment
                   run: |
                     if ! [[ "$APPLICATION" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]]; then
                       echo "::error::The manifest names no application that is a DNS label: '$APPLICATION'"
                       exit 1
                     fi
                     if [ -z "$BUILD" ]; then
                       echo "::error::publish registered no build in this run, so there is nothing to deploy."
                       exit 1
                     fi
                     environment="$APPLICATION-pr-$PULL_REQUEST"
                     echo "ENVIRONMENT=$environment" >> "$GITHUB_ENV"
                     # `extend` on every push but the first, where it finds none, and `create` then.
                     if ehosctl env extend "$environment" --app "$APPLICATION" --ttl 8h 2> extend.err; then
                       exit 0
                     fi
                     cat extend.err
                     code=0
                     ehosctl env create "$environment" --app "$APPLICATION" --ttl 8h --json 2> create.err || code=$?
                     if [ "$code" = 1 ] &&
                          jq -Rne '[inputs | fromjson? | .error?.code? | strings] | any(. == "too_many_for_application" or . == "too_many_ephemeral")' create.err > /dev/null; then
                       echo "::warning::No preview: the application or the installation has as many ephemeral environments as EHOS allows. The comment on the pull request says how to deploy this build by hand."
                       echo "full=true" >> "$GITHUB_OUTPUT"
                       exit 0
                     fi
                     cat create.err
                     exit "$code"
                 - if: steps.environment.outputs.full == 'true'
                   name: Say on the pull request that there is no room for a preview
                   env:
                     GH_TOKEN: ${{ github.token }}
                   run: |
                     comments="repos/$GITHUB_REPOSITORY/issues/$PULL_REQUEST/comments"
                     filter='.[] | select(.user.login == "github-actions[bot]")'
                     filter="$filter | select(.body | startswith(\"<!-- ehos-preview \")) | .id"
                     id=$(gh api --paginate "$comments" --jq "$filter" | sed -n 1p)
                     marker="<!-- ehos-preview -->"
                     if [ -n "$id" ]; then
                       first=$(gh api "repos/$GITHUB_REPOSITORY/issues/comments/$id" --jq .body | sed -n 1p)
                       if [ "$first" = "<!-- ehos-preview $ENVIRONMENT $APPLICATION -->" ]; then
                         marker="$first"
                       fi
                     fi
                     said="**Preview:** none for $HEAD: the application or the installation has as many ephemeral environments as EHOS allows. To try this build, open $APPLICATION's **Builds** in EHOS's console at $EHOSCTL_URL and deploy it to an ephemeral environment there, or remove one nobody needs, or run \`ehosctl deploy $APPLICATION --env <environment> --build $BUILD\`. While the pull request is open, each push tries again."
                     body=$(printf '%s\n%s\n' "$marker" "$said")
                     if [ -n "$id" ]; then
                       gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$id" -f body="$body" > /dev/null
                     else
                       gh api --method POST "$comments" -f body="$body" > /dev/null
                     fi
                 - if: steps.environment.outcome == 'success' && steps.environment.outputs.full != 'true'
                   id: comment
                   name: Say on the pull request that the preview is being deployed
                   env:
                     GH_TOKEN: ${{ github.token }}
                   run: |
                     comments="repos/$GITHUB_REPOSITORY/issues/$PULL_REQUEST/comments"
                     filter='.[] | select(.user.login == "github-actions[bot]")'
                     filter="$filter | select(.body | startswith(\"<!-- ehos-preview \")) | .id"
                     id=$(gh api --paginate "$comments" --jq "$filter" | sed -n 1p)
                     body=$(printf '<!-- ehos-preview %s %s -->\n**Preview:** deploying %s to the ephemeral environment `%s`…\n' \
                       "$ENVIRONMENT" "$APPLICATION" "$HEAD" "$ENVIRONMENT")
                     if [ -n "$id" ]; then
                       gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$id" -f body="$body" > /dev/null
                     else
                       id=$(gh api --method POST "$comments" -f body="$body" --jq .id)
                     fi
                     echo "id=$id" >> "$GITHUB_OUTPUT"
                 - if: steps.environment.outcome == 'success' && steps.environment.outputs.full != 'true'
                   id: deploy
                   name: Deploy the candidate
                   run: |
                     code=0
                     ehosctl deploy "$APPLICATION" --env "$ENVIRONMENT" --json --build "$BUILD" > deployment.json || code=$?
                     cat deployment.json
                     echo "address=$(jq -r '.addresses[0] // empty' deployment.json 2> /dev/null)" >> "$GITHUB_OUTPUT"
                     echo "outcome=$(jq -r '.outcome // empty' deployment.json 2> /dev/null)" >> "$GITHUB_OUTPUT"
                     exit "$code"
                 - if: always() && steps.comment.outcome == 'success'
                   name: Link the preview on the pull request
                   env:
                     GH_TOKEN: ${{ github.token }}
                     ID: ${{ steps.comment.outputs.id }}
                     ADDRESS: ${{ steps.deploy.outputs.address }}
                     OUTCOME: ${{ steps.deploy.outputs.outcome }}
                   run: |
                     if [ "$OUTCOME" = active ]; then
                       said="**Preview:** ${ADDRESS:-active, not served at an address}, in the ephemeral environment \`$ENVIRONMENT\`, from $HEAD."
                     elif [ "$OUTCOME" = not_followed ]; then
                       said="**Preview:** $HEAD was deployed to \`$ENVIRONMENT\`; whether it became active is on the application's page in EHOS's console."
                     else
                       said="**Preview:** the deployment of $HEAD to \`$ENVIRONMENT\` did not become active (${OUTCOME:-no outcome}); the run's log says why."
                     fi
                     body=$(printf '<!-- ehos-preview %s %s -->\n%s It expires eight hours after the last push, if closing this pull request has not removed it first.\n' \
                       "$ENVIRONMENT" "$APPLICATION" "$said")
                     gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$ID" -f body="$body" > /dev/null
               ''')

      # Only the bot's own comment, naming this pull request's environment, says what to remove.
      # Once the environment is removed, the preview's comment says so, and no longer links an
      # address nothing answers (ehos-tools#295). It keeps its marker, for a pull request opened
      # again. Also when the removal failed or never ran, as for a preview that expired first: it
      # then says it expires by itself. A merge's closing run is on the base branch's ref, for
      # which EHOS gives no credential to remove a preview (eh-os#672): it tries nothing that
      # needs one, and says the preview was kept, before anything about a removal.
      assert jobs["preview-remove"] ==
               yaml(~S'''
               if: >-
                 github.event_name == 'pull_request' && github.event.action == 'closed' &&
                 github.event.pull_request.head.repo.full_name == github.repository &&
                 !endsWith(github.actor, '[bot]') && vars.EHOSCTL_URL != '' && vars.EHOS_PREVIEWS == 'true'
               runs-on: ubuntu-24.04
               permissions:
                 contents: read
                 id-token: write
                 pull-requests: write
               env:
                 EHOSCTL_URL: ${{ vars.EHOSCTL_URL }}
                 EHOSCTL_CA_PEM: ${{ vars.EHOSCTL_CA_PEM }}
                 PULL_REQUEST: ${{ github.event.pull_request.number }}
               defaults:
                 run:
                   shell: bash
               steps:
                 - id: preview
                   name: The preview's environment
                   env:
                     GH_TOKEN: ${{ github.token }}
                   run: |
                     filter='.[] | select(.user.login == "github-actions[bot]")'
                     filter="$filter | select(.body | startswith(\"<!-- ehos-preview \"))"
                     filter="$filter | \"\\(.id) \\(.body)\""
                     marker=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$PULL_REQUEST/comments" \
                       --jq "$filter" | sed -n 1p)
                     read -r comment _ _ environment application _ <<< "$marker"
                     if [ -n "$environment" ] && [ "$environment" = "$application-pr-$PULL_REQUEST" ] &&
                          [[ "$application" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]] && [[ "$comment" =~ ^[0-9]+$ ]]; then
                       echo "environment=$environment" >> "$GITHUB_OUTPUT"
                       echo "application=$application" >> "$GITHUB_OUTPUT"
                       echo "comment=$comment" >> "$GITHUB_OUTPUT"
                     fi
                     if [ -n "$EHOSCTL_CA_PEM" ]; then
                       printf '%s\n' "$EHOSCTL_CA_PEM" > "$RUNNER_TEMP/ehos-ca.pem"
                       echo "EHOSCTL_CA_FILE=$RUNNER_TEMP/ehos-ca.pem" >> "$GITHUB_ENV"
                     fi
                 - if: steps.preview.outputs.environment != '' && !github.event.pull_request.merged
                   name: Install ehosctl ${{ env.PINNED_EHOSCTL_VERSION }}
                   env:
                     GH_TOKEN: ${{ github.token }}
                   run: |
                     gh release download "v$PINNED_EHOSCTL_VERSION" --repo EmpoweredHouse/ehos-tools --pattern ehosctl_linux_x64 --dir "$RUNNER_TEMP"
                     echo "$PINNED_EHOSCTL_SHA256  $RUNNER_TEMP/ehosctl_linux_x64" | sha256sum --check --strict -
                     install -m 0755 "$RUNNER_TEMP/ehosctl_linux_x64" /usr/local/bin/ehosctl
                     ehosctl --version
                 - if: steps.preview.outputs.environment != '' && !github.event.pull_request.merged
                   id: remove
                   name: Remove the environment
                   env:
                     ENVIRONMENT: ${{ steps.preview.outputs.environment }}
                     APPLICATION: ${{ steps.preview.outputs.application }}
                   run: ehosctl env remove "$ENVIRONMENT" --app "$APPLICATION" --confirm "$ENVIRONMENT"
                 - if: always() && steps.preview.outputs.environment != ''
                   name: Say on the pull request what became of the preview
                   env:
                     GH_TOKEN: ${{ github.token }}
                     ENVIRONMENT: ${{ steps.preview.outputs.environment }}
                     APPLICATION: ${{ steps.preview.outputs.application }}
                     ID: ${{ steps.preview.outputs.comment }}
                     MERGED: ${{ github.event.pull_request.merged }}
                     REMOVED: ${{ steps.remove.outcome }}
                   run: |
                     if [ "$MERGED" = true ]; then
                       said="**Preview:** kept when this pull request was merged, on $(date -u +%Y-%m-%d): CI removes no merged pull request's preview. The ephemeral environment \`$ENVIRONMENT\` expires by itself eight hours after the last push, if it has not already, unless someone removes it first with \`ehosctl env remove\`."
                     elif [ "$REMOVED" = success ]; then
                       said="**Preview:** removed with the ephemeral environment \`$ENVIRONMENT\` when this pull request closed, on $(date -u +%Y-%m-%d)."
                     else
                       said="**Preview:** not removed when this pull request closed, on $(date -u +%Y-%m-%d); the run's log says why. The ephemeral environment \`$ENVIRONMENT\` expires by itself eight hours after the last push, if it has not already."
                     fi
                     body=$(printf '<!-- ehos-preview %s %s -->\n%s\n' "$ENVIRONMENT" "$APPLICATION" "$said")
                     gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$ID" -f body="$body" > /dev/null
               ''')
    end

    # Every build `publish` pushes, on `main` and on a pull request, is registered with EHOS with
    # the commit it came from, and a pull request's preview is that build (eh-os D-146,
    # ehos-tools#554).
    test "registers each build it publishes, and deploys the pull request's preview from it" do
      workflow = workflow()

      assert workflow["on"]["push"] == %{"branches" => ["main"]}

      # `ehosctl builds register` reads 100 commits before the one built: a pull request's is
      # GitHub's test merge, one above its head (ehos-tools#498). The checkout comes first, since it
      # empties a workspace that is not a repository, and leaves no token behind. The build is
      # registered after the index is pushed and `ehos-deployment` published, so a refusal leaves
      # the artifact as it was, and only where the repository names its installation. The id
      # reaches `$GITHUB_OUTPUT` and `preview` only in its form: `jq` prints `null` for a missing
      # one. EHOS refusing the token on a push leaves `main` as it was before builds, and names the
      # likeliest cause first, an account not linked yet, with `ehosctl github link` to link it
      # (#595, #1581); then how to add the ref, keeping the trust's others, once the ref
      # is protected. A refused registration, a pull request's refusal and any other failure fail
      # the job.
      assert workflow["jobs"]["publish"] ==
               yaml(~S'''
               needs: [check, image]
               if: (github.event_name == 'push' || (github.event.pull_request.head.repo.full_name == github.repository && !endsWith(github.actor, '[bot]')))
               runs-on: ubuntu-24.04
               permissions:
                 contents: read
                 packages: write
                 id-token: write
               env:
                 EHOSCTL_URL: ${{ vars.EHOSCTL_URL }}
                 EHOSCTL_CA_PEM: ${{ vars.EHOSCTL_CA_PEM }}
               outputs:
                 application: ${{ steps.register.outputs.application }}
                 build: ${{ steps.register.outputs.build }}
               defaults:
                 run:
                   shell: bash
               steps:
                 - id: installation
                   name: The installation
                   run: |
                     if [ -z "$EHOSCTL_URL" ]; then
                       {
                         echo "No build registered: this repository names no EHOS installation. Register the application"
                         echo "there once, with \`ehosctl apps register <manifest>\` and \`ehos.application.register\` on the"
                         echo "platform, and trust this repository: \`ehosctl trusts add --app <application> --repo"
                         echo "${GITHUB_REPOSITORY} --ref 'refs/pull/*/merge'\`. Then set the repository variable"
                         echo "\`EHOSCTL_URL\` to its address, and \`EHOSCTL_CA_PEM\` to its CA certificate if it has its"
                         echo "own. DEVELOPMENT.md, \"Registering builds with EHOS\", has the commands."
                       } >> "$GITHUB_STEP_SUMMARY"
                     fi
                     if [ -n "$EHOSCTL_URL" ] || [ "$GITHUB_EVENT_NAME" = push ]; then
                       echo "publishes=true" >> "$GITHUB_OUTPUT"
                     fi
                 - if: steps.installation.outputs.publishes == 'true'
                   uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
                   with:
                     fetch-depth: ${{ github.event_name == 'pull_request' && 102 || 101 }}
                     persist-credentials: false
                 - if: steps.installation.outputs.publishes == 'true'
                   id: name
                   run: echo "image=ghcr.io/${GITHUB_REPOSITORY,,}" >> "$GITHUB_OUTPUT"
                 - if: steps.installation.outputs.publishes == 'true'
                   uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
                   with:
                     pattern: digests-*
                     path: digests
                     merge-multiple: true
                 - if: steps.installation.outputs.publishes == 'true'
                   name: Check both platforms' digests are here
                   run: |
                     shopt -s nullglob
                     digests=(digests/*)
                     if [ "${#digests[@]}" != 2 ]; then
                       echo "::error::${#digests[@]} of the 2 platforms' image digests are here, so there is no index to publish. Re-run all jobs of this run, which builds both images again."
                       exit 1
                     fi
                 - if: steps.installation.outputs.publishes == 'true'
                   uses: docker/setup-buildx-action@f87e5991a6d7451dcb8d9637bfbc97413f497069 # v4.4.1
                   with:
                     driver: docker
                 - if: steps.installation.outputs.publishes == 'true'
                   uses: docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550 # v4.8.0
                   with:
                     registry: ghcr.io
                     username: ${{ github.actor }}
                     password: ${{ github.token }}
                 - if: steps.installation.outputs.publishes == 'true'
                   id: meta
                   uses: docker/metadata-action@dc802804100637a589fabce1cb79ff13a1411302 # v6.2.0
                   with:
                     images: ${{ steps.name.outputs.image }}
                     tags: type=sha,format=long
                 - if: steps.installation.outputs.publishes == 'true'
                   id: index
                   working-directory: digests
                   env:
                     IMAGE: ${{ steps.name.outputs.image }}
                     TAG: ${{ steps.meta.outputs.version }}
                   run: |
                     sources=()
                     for digest in *; do sources+=("$IMAGE@sha256:$digest"); done
                     docker buildx imagetools create --tag "$IMAGE:$TAG" "${sources[@]}"
                     digest=$(docker buildx imagetools inspect "$IMAGE:$TAG" --format '{{json .Manifest}}' | jq -r .digest)
                     echo "digest=$digest" >> "$GITHUB_OUTPUT"
                 - if: steps.installation.outputs.publishes == 'true'
                   uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
                   with:
                     name: ehos-bundle
                     path: ehos-deployment/ehos.bundle
                 - if: steps.installation.outputs.publishes == 'true'
                   env:
                     IMAGE: ${{ steps.name.outputs.image }}
                     DIGEST: ${{ steps.index.outputs.digest }}
                   run: echo "${IMAGE}@${DIGEST}" > ehos-deployment/image
                 - if: steps.installation.outputs.publishes == 'true'
                   uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
                   with:
                     name: ehos-deployment
                     path: ehos-deployment
                     if-no-files-found: error
                 - if: vars.EHOSCTL_URL != ''
                   name: Install ehosctl ${{ env.PINNED_EHOSCTL_VERSION }}
                   env:
                     GH_TOKEN: ${{ github.token }}
                   run: |
                     gh release download "v$PINNED_EHOSCTL_VERSION" --repo EmpoweredHouse/ehos-tools --pattern ehosctl_linux_x64 --dir "$RUNNER_TEMP"
                     echo "$PINNED_EHOSCTL_SHA256  $RUNNER_TEMP/ehosctl_linux_x64" | sha256sum --check --strict -
                     install -m 0755 "$RUNNER_TEMP/ehosctl_linux_x64" /usr/local/bin/ehosctl
                     ehosctl --version
                 - if: vars.EHOSCTL_URL != ''
                   id: register
                   name: Register the build
                   env:
                     IMAGE: ${{ steps.name.outputs.image }}
                     DIGEST: ${{ steps.index.outputs.digest }}
                   run: |
                     application=$(jq -r '.application // empty' ehos-deployment/ehos.bundle/ehos.manifest.json)
                     if ! [[ "$application" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]]; then
                       echo "::error::The manifest names no application that is a DNS label: '$application'"
                       exit 1
                     fi
                     echo "application=$application" >> "$GITHUB_OUTPUT"
                     if [ -n "$EHOSCTL_CA_PEM" ]; then
                       printf '%s\n' "$EHOSCTL_CA_PEM" > "$RUNNER_TEMP/ehos-ca.pem"
                       export EHOSCTL_CA_FILE="$RUNNER_TEMP/ehos-ca.pem"
                     fi
                     code=0
                     ehosctl builds register ehos-deployment/ehos.bundle --image "$IMAGE@$DIGEST" --json > "$RUNNER_TEMP/build.json" 2> "$RUNNER_TEMP/register.err" || code=$?
                     cat "$RUNNER_TEMP/build.json" "$RUNNER_TEMP/register.err"
                     if [ "$code" = 0 ]; then
                       build=$(jq -r '.build.id // empty' "$RUNNER_TEMP/build.json")
                       if ! [[ "$build" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$ ]]; then
                         echo "::error::EHOS answered with no build id this workflow can use."
                         exit 1
                       fi
                       echo "build=$build" >> "$GITHUB_OUTPUT"
                     elif [ "$code" = 3 ] && [ "$GITHUB_EVENT_NAME" = push ] &&
                          jq -e '.error.message | test("^\\S+ refused this job.s GitHub Actions token\\. ")' "$RUNNER_TEMP/register.err" > /dev/null 2>&1; then
                       echo "::warning::EHOS refused this job's token, so no build was registered. Most likely the GitHub account that started the run is not linked to a person in EHOS yet; otherwise the trust does not accept $GITHUB_REF. The run's summary says what to do for each."
                       {
                         echo "No build registered: EHOS refused this job's token. The publish job's \"Register the build\""
                         echo "step lists every cause; the two likeliest, most likely first:"
                         echo
                         echo "1. The GitHub account that started this run is not linked to a person in EHOS yet. Its person runs"
                         echo "   \`ehosctl github link\` and signs in with GitHub as that account. Then re-run all jobs of this run, if"
                         echo "   nothing has reached \`$GITHUB_REF\` since: a later run registers a build of its own."
                         echo "2. The trust is made for pull requests alone, and does not accept \`$GITHUB_REF\`. To have it"
                         echo "   accept \`$GITHUB_REF\`, first protect the ref with a ruleset that lets nothing onto it but a"
                         echo "   merged pull request, with no one allowed to bypass it: a run on it reaches every preview of"
                         echo "   the application, and the trust cannot require the ref to be protected while it accepts pull"
                         echo "   requests. Then someone holding \`ehos.role_binding.manage\` and \`ehos.application.deploy\`"
                         echo "   on $application runs \`ehosctl trusts list --app $application\`, and, one right after the"
                         echo "   other, \`ehosctl trusts remove <trust> --app $application\` and \`ehosctl trusts add --app"
                         echo "   $application --repo ${GITHUB_REPOSITORY} --ref 'refs/pull/*/merge' --ref $GITHUB_REF\`, with"
                         echo "   every other ref, quoted, and every \`--environment\` or \`--workflow\` the list shows. EHOS"
                         echo "   then warns that the trust accepts a branch beside pull requests: the ruleset is the answer"
                         echo "   to that warning."
                         echo
                         echo "\`ehos-deployment\` is published either way."
                       } >> "$GITHUB_STEP_SUMMARY"
                     else
                       exit "$code"
                     fi
               ''')

      preview = workflow["jobs"]["preview"]

      assert Map.take(preview["env"], ["APPLICATION", "BUILD"]) == %{
               "APPLICATION" => "${{ needs.publish.outputs.application }}",
               "BUILD" => "${{ needs.publish.outputs.build }}"
             }

      # No download of `ehos-deployment`: the build EHOS registered is what is deployed.
      assert outline(preview["steps"]) == [
               "The installation",
               "Install ehosctl ${{ env.PINNED_EHOSCTL_VERSION }}",
               "Make or extend the environment",
               "Say on the pull request that there is no room for a preview",
               "Say on the pull request that the preview is being deployed",
               "Deploy the candidate",
               "Link the preview on the pull request"
             ]

      assert step(preview["steps"], "id", "deploy") ==
               yaml(~S'''
               if: steps.environment.outcome == 'success' && steps.environment.outputs.full != 'true'
               id: deploy
               name: Deploy the candidate
               run: |
                 code=0
                 ehosctl deploy "$APPLICATION" --env "$ENVIRONMENT" --json --build "$BUILD" > deployment.json || code=$?
                 cat deployment.json
                 echo "address=$(jq -r '.addresses[0] // empty' deployment.json 2> /dev/null)" >> "$GITHUB_OUTPUT"
                 echo "outcome=$(jq -r '.outcome // empty' deployment.json 2> /dev/null)" >> "$GITHUB_OUTPUT"
                 exit "$code"
               ''')
    end

    # The step as a runner runs it, with GitHub's `bash -eo pipefail`, against an `ehosctl` whose
    # `extend` exits as given and whose `create` EHOS refuses with the code and sentence given, as
    # the pinned `ehosctl` prints them under `--json` (ehos-tools#781), after a line that is not
    # JSON and one that is JSON but no object where `NOISE` is set. The two codes at the count
    # pass with `full`, whatever `extend` answered and whatever the sentence says; another refusal,
    # of the same exit code, is printed and fails the job (eh-os D-156), and so does the sentence
    # at the count without its code, as an `ehosctl` before 0.36.0 printed it. At the count the
    # log holds nothing of what EHOS said, neither its sentence nor the environments `ehosctl`
    # lists beside the code.
    @tag :tmp_dir
    test "passes a preview at the application's or the installation's count, and fails any other refusal",
         %{tmp_dir: dir} do
      assert System.find_executable("jq"), "this test runs the step's jq, which is not installed"
      script = step(workflow()["jobs"]["preview"]["steps"], "id", "environment")["run"]

      File.write!(Path.join(dir, "ehosctl"), ~S"""
      #!/usr/bin/env bash
      if [ "$2" = extend ]; then
        echo "ehosctl: No ephemeral environment named $3." >&2
        exit "$EXTEND"
      fi
      touch created
      if [ -n "$NOISE" ]; then printf 'not EHOS\n7\n' >&2; fi
      jq -nc --arg code "$CODE" --arg message "$REFUSAL" \
        '{error: ({kind: "failed", message: $message} + if $code == "" then {} else {code: $code} end
          + if ($code | startswith("too_many")) then {cap: 3, environments: [{name: "other-pr-2", application: "shop"}], more: 0} else {} end)}' >&2
      exit 1
      """)

      File.chmod!(Path.join(dir, "ehosctl"), 0o755)

      run = fn {code, refusal}, env ->
        output = Path.join(dir, "output")
        File.write!(output, "")
        File.rm_rf!(Path.join(dir, "created"))

        {log, status} =
          System.cmd("bash", ["--noprofile", "--norc", "-eo", "pipefail", "-c", script],
            cd: dir,
            stderr_to_stdout: true,
            env:
              [
                {"PATH", dir <> ":" <> System.get_env("PATH")},
                {"APPLICATION", "shop"},
                {"BUILD", "b-1"},
                {"PULL_REQUEST", "7"},
                {"CODE", code},
                {"REFUSAL", refusal},
                {"EXTEND", "1"},
                {"NOISE", ""},
                {"GITHUB_OUTPUT", output},
                {"GITHUB_ENV", Path.join(dir, "env")}
              ] ++ env
          )

        {status, File.read!(output), log =~ "::warning::No preview:",
         log =~ refusal or log =~ "other-pr-2", File.exists?(Path.join(dir, "created"))}
      end

      sentence =
        "This application has the maximum number of ephemeral environments: 3. Remove one, " <>
          "then try again. It has: other-pr-2, other-pr-3, other-try."

      at_application = {"too_many_for_application", sentence}
      # Whatever EHOS says, the code decides.
      at_installation = {"too_many_ephemeral", "No room for another one."}

      assert run.(at_application, []) == {0, "full=true\n", true, false, true}
      assert run.(at_installation, [{"NOISE", "1"}]) == {0, "full=true\n", true, false, true}

      assert run.({"no_template", "No environment template named default."}, []) ==
               {1, "", false, true, true}

      assert run.({"", sentence}, []) == {1, "", false, true, true}

      assert run.(at_application, [{"EXTEND", "5"}]) == {0, "full=true\n", true, false, true}
    end

    # The comment step at the count, against a `gh` that answers with the comment given, or none.
    # A comment that names this pull request's own environment keeps naming it, since EHOS counts
    # before it checks the name and the environment may still exist; `preview-remove` then still
    # removes it. Any other comment, or none, gets the marker that names no environment.
    @tag :tmp_dir
    test "keeps the name of the pull request's own environment in the comment at the count",
         %{tmp_dir: dir} do
      script =
        step(
          workflow()["jobs"]["preview"]["steps"],
          "name",
          "Say on the pull request that there is no room for a preview"
        )["run"]

      File.write!(Path.join(dir, "gh"), ~S"""
      #!/usr/bin/env bash
      case "$*" in
        *--paginate*) if [ -n "$COMMENT" ]; then echo 42; fi ;;
        *"--method"*)
          echo "$3" > method
          for arg; do case "$arg" in body=*) printf '%s' "${arg#body=}" > sent ;; esac; done ;;
        *) printf '%s\n' "$COMMENT" ;;
      esac
      """)

      File.chmod!(Path.join(dir, "gh"), 0o755)

      run = fn comment ->
        {_, 0} =
          System.cmd("bash", ["--noprofile", "--norc", "-eo", "pipefail", "-c", script],
            cd: dir,
            env: [
              {"PATH", dir <> ":" <> System.get_env("PATH")},
              {"COMMENT", comment},
              {"GITHUB_REPOSITORY", "acme/shop"},
              {"PULL_REQUEST", "7"},
              {"ENVIRONMENT", "shop-pr-7"},
              {"APPLICATION", "shop"},
              {"BUILD", "b-1"},
              {"HEAD", "abc123"},
              {"EHOSCTL_URL", "https://ehos.example.com"}
            ]
          )

        {dir |> Path.join("method") |> File.read!() |> String.trim(),
         dir |> Path.join("sent") |> File.read!() |> String.split("\n") |> hd()}
      end

      assert run.("<!-- ehos-preview shop-pr-7 shop -->\n**Preview:** https://shop-pr-7.example") ==
               {"PATCH", "<!-- ehos-preview shop-pr-7 shop -->"}

      assert run.("<!-- ehos-preview -->\n**Preview:** none") ==
               {"PATCH", "<!-- ehos-preview -->"}

      assert run.("<!-- ehos-preview other-pr-7 other -->\n**Preview:** elsewhere") ==
               {"PATCH", "<!-- ehos-preview -->"}

      assert run.("") == {"POST", "<!-- ehos-preview -->"}
    end

    # A workflow of its own, so that editing the description reruns this job alone (ehos-tools#229).
    # `ehos_app` is a dependency in `:dev` alone. The description comes in through the
    # environment, never the script's text. A push saves the dependencies' build, which every pull
    # request restores and none saves (ehos-tools#1547).
    test "checks in a workflow of its own, rerun when the description is edited, that the pull request records its review" do
      assert workflow(".github/workflows/review.yml") ==
               yaml(~S'''
               name: Review

               on:
                 pull_request:
                   types: [opened, edited, reopened, synchronize]
                 push:
                   branches: [main]

               permissions:
                 contents: read

               concurrency:
                 group: review-${{ github.ref }}
                 cancel-in-progress: true

               jobs:
                 review-section:
                   name: review section
                   if: github.event_name == 'pull_request' && github.event.pull_request.user.login != 'dependabot[bot]'
                   runs-on: ubuntu-24.04
                   timeout-minutes: 15
                   env:
                     MIX_ENV: dev
                   steps:
                     - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
                       with:
                         persist-credentials: false
                     - uses: jdx/mise-action@a5ec3d509d64a7ab52a24d42140b1d69468bb72d # v5.7.1
                       with:
                         version: 2026.12.19
                         persist_github_token: false
                     - uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
                       with:
                         path: |
                           deps
                           _build
                         key: review-${{ hashFiles('.tool-versions') }}-${{ hashFiles('mix.lock') }}
                         restore-keys: review-${{ hashFiles('.tool-versions') }}-
                     - run: mix local.hex --force --if-missing
                     - name: mix deps.get
                       run: mix deps.get --only dev --check-locked
                     - run: mix ehos_app.review pull_request
                       env:
                         PULL_REQUEST_BODY: ${{ github.event.pull_request.body }}

                 dependencies:
                   if: github.event_name == 'push'
                   runs-on: ubuntu-24.04
                   timeout-minutes: 15
                   env:
                     MIX_ENV: dev
                   steps:
                     - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
                       with:
                         persist-credentials: false
                     - id: cache
                       uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
                       with:
                         path: |
                           deps
                           _build
                         key: review-${{ hashFiles('.tool-versions') }}-${{ hashFiles('mix.lock') }}
                         lookup-only: true
                     - if: steps.cache.outputs.cache-hit != 'true'
                       uses: jdx/mise-action@a5ec3d509d64a7ab52a24d42140b1d69468bb72d # v5.7.1
                       with:
                         version: 2026.12.19
                         persist_github_token: false
                     - if: steps.cache.outputs.cache-hit != 'true'
                       name: Fetch and compile the development dependencies
                       run: |
                         mix local.hex --force --if-missing
                         mix deps.get --only dev --check-locked
                         mix deps.compile
                     - if: steps.cache.outputs.cache-hit != 'true'
                       uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
                       with:
                         path: |
                           deps
                           _build
                         key: review-${{ hashFiles('.tool-versions') }}-${{ hashFiles('mix.lock') }}
               ''')
    end

    # A review workflow the developer changed is theirs: it stays, and the run says how it differs
    # from this version's, and what to remove before the App's secrets go. One that names no
    # secret gets no notice of them.
    test "leaves a changed review workflow that reads the App's secrets, and says what to remove" do
      changed =
        "test/fixtures/review_workflows/0.38.0.yml"
        |> File.read!()
        |> String.replace("timeout-minutes: 15", "timeout-minutes: 30")

      igniter =
        phx_test_project()
        |> Igniter.create_new_file(".github/workflows/review.yml", changed)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])

      assert [differs, secrets] =
               igniter.notices
               |> Enum.filter(&String.starts_with?(&1, ".github/workflows/review.yml"))
               |> Enum.sort()

      assert differs =~ "review.yml is not what any version of ehos_app wrote"
      assert differs =~ ~r/- \|\s+timeout-minutes: 30\n/
      assert differs =~ ~r/\+ \|\s+persist_github_token: false\n/

      assert secrets == """
             .github/workflows/review.yml is the project's own, and still reads ehos_contract and
             ehos-tools with a token of the GitHub App that the secrets EHOS_CI_APP_ID and
             EHOS_CI_APP_PRIVATE_KEY name. Both repositories are public now. Remove its step "Check
             the App's secrets are set", its step `private-deps`, and the `env` of its step
             `mix deps.get`. When no workflow of the repository names the two secrets, delete them.
             """

      assert igniter |> apply_igniter!() |> content(".github/workflows/review.yml") == changed

      assert install().notices
             |> Enum.filter(&String.starts_with?(&1, ".github/workflows/review.yml")) == []
    end

    # Replaced, so nothing is left to remove from it: only the App's secrets are.
    test "says that the App's secrets can go once it replaces the review workflow that read them" do
      for version <- ~w(0.15.0 0.38.0) do
        igniter =
          phx_test_project()
          |> Igniter.create_new_file(
            ".github/workflows/review.yml",
            File.read!(fixture("review", version))
          )
          |> apply_igniter!()
          |> Igniter.compose_task("ehos_app.install", [])

        assert Enum.filter(igniter.notices, &(&1 =~ ".github/workflows/review.yml")) == [
                 """
                 .github/workflows/review.yml no longer reads the secrets EHOS_CI_APP_ID and
                 EHOS_CI_APP_PRIVATE_KEY of a GitHub App: ehos_contract and ehos-tools are public. When no
                 workflow of the repository names the two secrets, delete them.
                 """
               ]
      end
    end

    # Each as that version wrote it, copied from its tag: neither template takes assigns.
    for {name, versions} <- [{"ci", @earlier_workflows}, {"review", @earlier_review_workflows}],
        version <- versions do
      test "replaces the #{name} workflow #{version} wrote, untouched since, with this version's" do
        path = ".github/workflows/#{unquote(name)}.yml"
        earlier = File.read!(fixture(unquote(name), unquote(version)))

        upgraded =
          phx_test_project()
          |> Igniter.create_new_file(path, earlier)
          |> apply_igniter!()
          |> Igniter.compose_task("ehos_app.install", [])
          |> apply_igniter!()

        assert content(upgraded, path) == content(installed(), path)

        upgraded
        |> Igniter.compose_task("ehos_app.install", [])
        |> assert_unchanged()
      end
    end

    # A change to `ci.yml.eex` or `review.yml.eex` leaves the workflow the last release wrote in
    # projects that were never upgraded, and nothing else lists it: this fails in the pull request
    # that makes the change until that workflow has its fixture above, and its hash in
    # `@earlier_ci_workflows` or `@earlier_review_workflows`, which the tests above hold. Every
    # release up to this version counts, since a project it made is upgraded by this version too,
    # and `main` keeps the version last released, whose tag this branch's change to the workflow
    # must also list; a later version, a pre-release or a tag that is no version does not. A patch
    # to an older minor, released from a branch of its own, is held here once its tag is pushed: a
    # change it made to the workflow fails every later branch's check until its fixture is brought
    # there.
    test "every workflow an earlier version wrote is one it replaces, or this version's" do
      current = Version.parse!(Mix.Project.config()[:version])

      # Reads this repository's tags, which CI's checkout fetches whole for this.
      {tags, status} = git(["tag", "--list", "ehos_app-v*"])
      assert status == 0, "git cannot list the tags here (not a git checkout of ehos-tools?)"

      earlier =
        for "ehos_app-v" <> tag <- String.split(tags),
            {:ok, %Version{pre: []} = version} <- [Version.parse(tag)],
            Version.compare(version, current) != :gt,
            do: tag

      assert earlier != [], "no ehos_app-v* tag here (not a full git checkout of ehos-tools?)"

      # The review workflow came with 0.15.0.
      reviewed = Enum.reject(earlier, &(Version.compare(&1, "0.15.0") == :lt))

      ci = unlisted("ci", @template, @earlier_workflows, earlier)
      review = unlisted("review", @review_template, @earlier_review_workflows, reviewed)

      assert ci == [],
             "the CI workflow ehos_app #{Enum.join(ci, ", ")} wrote is not one this version " <>
               "replaces: add it to test/fixtures/ci_workflows/ as <version>.yml, its version " <>
               "to @earlier_workflows here, and its SHA-256 to the installer's " <>
               "@earlier_ci_workflows"

      assert review == [],
             "the review workflow ehos_app #{Enum.join(review, ", ")} wrote is not one this " <>
               "version replaces: add it to test/fixtures/review_workflows/ as <version>.yml, " <>
               "its version to @earlier_review_workflows here, and its SHA-256 to the " <>
               "installer's @earlier_review_workflows"
    end

    # This version's workflow, with the lock check of the dependencies' fetch dropped and a step
    # added: the diff shows both what the developer has and what this version writes.
    test "leaves a workflow the developer changed, with the diff to this version's" do
      changed =
        installed()
        |> content(".github/workflows/ci.yml")
        |> String.replace(
          "mix deps.get --only test --check-locked",
          "mix deps.get --only test",
          global: false
        )
        |> Kernel.<>("      - run: mix dialyzer\n")

      igniter =
        phx_test_project()
        |> Igniter.create_new_file(".github/workflows/ci.yml", changed)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])

      assert Enum.filter(igniter.notices, &String.starts_with?(&1, ".github/workflows/ci.yml")) ==
               [
                 ~S'''
                 .github/workflows/ci.yml is not what any version of ehos_app wrote, so it is the project's own and
                 was left as it is. This is how it differs from what this version writes (- yours,
                 + this version's); take what applies:

                 ...|
                    |      # what the lock committed.
                    |      - name: mix deps.get
                  - |        run: mix deps.get --only test
                  + |        run: mix deps.get --only test --check-locked
                    |      # The one installed above runs only if it is the binary `PINNED_EHOSCTL_SHA256` names.
                    |      - name: Check ehosctl is ${{ env.PINNED_EHOSCTL_VERSION }}'s binary
                 ...|
                    |          body=$(printf '<!-- ehos-preview %s %s -->\n%s\n' "$ENVIRONMENT" "$APPLICATION" "$said")
                    |          gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$ID" -f body="$body" > /dev/null
                  - |      - run: mix dialyzer

                 '''
               ]

      assert igniter |> apply_igniter!() |> content(".github/workflows/ci.yml") == changed
    end

    # The newest workflow a release wrote, changed by one line: its hash no longer matches, so it
    # is the developer's, and the upgrade keeps it byte for byte.
    test "leaves the workflow the last release wrote once the developer changed it" do
      changed =
        @earlier_workflows
        |> List.last()
        |> then(&fixture("ci", &1))
        |> File.read!()
        |> String.replace(
          "mix deps.get --only test --check-locked",
          "mix deps.get --only test",
          global: false
        )

      igniter =
        phx_test_project()
        |> Igniter.create_new_file(".github/workflows/ci.yml", changed)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])

      assert Enum.any?(igniter.notices, &String.starts_with?(&1, ".github/workflows/ci.yml"))
      assert igniter |> apply_igniter!() |> content(".github/workflows/ci.yml") == changed
    end
  end

  defp workflow(path \\ ".github/workflows/ci.yml"),
    do: installed() |> content(path) |> YamlElixir.read_from_string!()

  defp yaml(text), do: YamlElixir.read_from_string!(text)

  defp fixture(name, version), do: "test/fixtures/#{name}_workflows/#{version}.yml"

  # The versions among `tags` whose workflow is neither the template's nor a fixture's.
  defp unlisted(name, template, versions, tags) do
    replaced = [File.read!(template) | Enum.map(versions, &File.read!(fixture(name, &1)))]

    Enum.reject(tags, fn tag ->
      {workflow, status} = git(["show", "ehos_app-v#{tag}:packages/ehos_app/#{template}"])
      assert status == 0, "no #{template} at the tag ehos_app-v#{tag}"
      workflow in replaced
    end)
  end

  # What git says on stderr stays out of the content the tests compare.
  defp git(args), do: System.cmd("git", args)

  # How often `value` stands in `text` on its own, `v0.31.0` and a sentence's `0.31.0.` among them,
  # but not inside a longer version or hash, as `10.31.0`, `0.31.01` or `0.31.0.1`.
  defp occurrences(text, value),
    do:
      length(Regex.scan(~r/(?<![0-9a-f.])#{Regex.escape(to_string(value))}(?!\.?[0-9a-f])/, text))

  # The first step whose `key` is `value`.
  defp step(steps, key, value), do: Enum.find(steps, &(&1[key] == value))

  # Each step by its name, else its id, its action, its command or the step it waits for, in order.
  defp outline(steps) do
    Enum.map(
      steps,
      &(&1["name"] || &1["id"] || &1["uses"] || &1["run"] || {:wait, &1["wait"]})
    )
  end
end
