defmodule Mix.Tasks.EhosApp.Install.Docs do
  @moduledoc false

  def short_doc, do: "Turns a Phoenix project into an application EHOS can govern"

  def example, do: "mix igniter.install ehos_app --example"

  def long_doc do
    """
    #{short_doc()}

    What it adds to the project:

      * `ehos_contract` and `ehos_contract_auth`, wired the way their READMEs prescribe:
        config, their migrations, the contract compiler, and supervision children after the
        repo and Oban (Oban through its own installer)
      * `mix hex.audit` first in the `precommit` alias, through a function in `mix.exs` that
        stops the alias on a retired package or a security advisory in `mix.lock`
      * `ehos_contract.check` in the `precommit` alias, and `ehos_contract.schema --check`
        once the project has a contract or a lock; a new project's `ehos_contract.lock` is
        recorded by the engine after the files are written
      * the health endpoints EHOS probes, on a port of their own
      * signing in on a developer's computer, with no EHOS: `ehos_contract_auth`'s
        development mode turned on in `config/dev.exs` alone, with its stand-ins for people,
        grants and mail, its child, and its page and endpoint forwarded from `/dev` in the
        router's `dev_routes` block
      * `ehos.yaml`, what EHOS is asked for, in the newest version EHOS defines
      * configuration from the variables EHOS gives an application at start
      * `ehos_design`, the EmpoweredHouse design system, as the default look: its layer
        imported in `assets/css/app.css` in place of Phoenix's daisyUI themes, and its fonts
        served by the endpoint. Declined once, by the comment above its import, it is never
        added back
      * a header with the application's name in `Layouts.app/1`, in place of Phoenix's sample
      * a release and a Dockerfile, through `mix phx.gen.release --docker`, which fetches
        Tailwind with curl, and takes no build secret
      * a GitHub Actions workflow: the gates, then the image by digest and the manifest
      * in a new project, `compose.yaml` with the PostgreSQL that development and the tests use,
        which `mix setup` starts, on the port `PGPORT` names, 5435 unless it is set
      * `.tool-versions`, pinning the Erlang and Elixir the project was generated with
      * the agent harness: `AGENTS.md` (Phoenix's own moves to `docs/phoenix.md`), with
        nested ones for the contracts and the web layer, `VISION.md`, `ARCHITECTURE.md`,
        `TESTING.md`, `docs/elixir.md` (how Elixir is written), `docs/planning.md` (the
        application's part of a plan), a `README.md`, `.claude/settings.json` enabling the
        `ehos-core` and `ehos-app` plugins and their skills, `docs/platform-issues.md` (what the application asked of the platform),
        a CodeRabbit configuration, a pull request template, and
        `test/harness_test.exs`, which keeps the docs honest
      * the review gate: a hook in `.claude/settings.json` that refuses to open a pull request
        from a commit `mix ehos_app.review record` has not marked as reviewed, and a workflow,
        `review.yml`, that fails a pull request whose description does not record its review

    ## Running it again

    A project takes a later `ehos_app` by moving its dependency to it and running the installer
    again (ehos-tools T-02). What the project still has as an earlier version wrote it is
    brought to this version's. What the developer changed is theirs and is left as it is, except
    a section between a file's `<!-- ehos_app:<name> -->` and `<!-- /ehos_app:<name> -->`
    markers, which every run rewrites while both markers are there; where that leaves the
    project without something this version needs, a notice or a warning says what to do. A
    second run on a project this version made changes nothing.

    ## When it writes nothing

    It stops with an issue, and writes no file, when the project has no Ecto repo, which the
    contract engine keeps its event log in, and when the developer declines to move
    `ehos_contract` and `ehos_contract_auth` from `main`, or from a commit an earlier version
    pinned, to the release this version is written for.

    ## Example

    ```sh
    #{example()}
    ```

    ## Options

      * `--example` - also generate an example domain and contract, served under `/api`,
        so the tests, `ehos_contract.check` and the manifest have something to read on day
        one, a page at `/entries/new` that records an entry as the person signed in, where the
        router has the `:browser` and `:signed_in` pipelines, does not name `/entries` and the
        project has no `EntryLive` or `Entries` of its own, and a page at `/design-system` that
        shows the design system
      * `--license-holder NAME` - the person or company that holds the copyright of a project
        with no `ehos.yaml` and no `LICENSE`, which the `LICENSE` it gets, the Apache License
        2.0, names. Without it, `LICENSE` has the license's placeholder,
        `[name of copyright owner]`, to replace. A project that has a `LICENSE`, or that the
        installer generated earlier, keeps what it has
    """
  end
end

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.EhosApp.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()}"
    @moduledoc __MODULE__.Docs.long_doc()

    use Igniter.Mix.Task

    alias EhosApp.Toolchain

    require Igniter.Code.Function

    # T-11: both packages are pinned to ehos_contract's release by the commit its tag names, not
    # the tag, which nothing here stops being moved, and a later release reaches a project with a
    # release of ehos_app. Until 0.16.0 the library was `eh_os_contract`, in
    # `EmpoweredHouse/eh-os-contract`, which GitHub forwards to `EmpoweredHouse/ehos_contract`.
    # `test/ehos_contract_release_test.exs` holds the commit to the tag.
    # They are not on Hex, and Igniter's `pkg@github:` spec has no `sparse:`, so the installer
    # adds them rather than the `igniter.new` command line. `ehos_contract_auth` names the engine
    # by git without a ref, so the engine is overridden to the same one. The requirements are
    # checked against each package's own `mix.exs` when the project compiles (not by
    # `deps.get`).
    # The commit and its release are data in `priv/pins.json` (`EhosApp.Pins`, T-34).
    @ehos_contract_pin EhosApp.Pins.fetch!("ehos_contract")
    @ehos_contract_release "v" <> @ehos_contract_pin.version
    @ehos_contract_ref @ehos_contract_pin.ref
    # The first commit with the browser-session Plug that signs people in through EHOS
    # (https://github.com/EmpoweredHouse/ehos_contract/issues/78), under the old name: what a
    # project on a commit of its own needs at least.
    @ehos_contract_minimum "da9f56f3da4f1d5737bf0b5fc917254b7b2a6dfb"
    # The commits earlier versions of ehos_app pinned: ehos_contract's release 0.22.0, which 0.46.0
    # to 0.48.0 pinned; its release 0.21.0, which 0.43.0 to 0.45.0 pinned; its release 0.20.0,
    # which `main` pinned before 0.43.0's release; its release 0.19.0, which 0.42.0 pinned; its
    # release 0.18.0, which 0.40.0 and 0.41.0 pinned; its release 0.17.0, which 0.39.0 pinned; its release 0.16.0,
    # which 0.38.0 pinned; and, of `eh_os_contract`, the old name, its release 0.15.1, which 0.37.1
    # pinned; its release 0.15.0, which 0.37.0 pinned; its release 0.14.3, which 0.35.0 and 0.36.0
    # pinned; its release 0.14.2, which 0.34.0 pinned; its release 0.14.1, which 0.34.0-dev pinned
    # before its release; its release 0.14.0, which 0.33.0 pinned; its release 0.13.1, which 0.27.0
    # to 0.32.0 pinned; its release 0.12.0, which 0.22.0 to 0.26.0 pinned; its release 0.10.0, which
    # 0.21.0 pinned; its release 0.9.1, which 0.20.0 pinned; its release 0.9.0, which 0.19.0 pinned;
    # its release 0.7.0, which 0.16.0 to 0.18.0 pinned; its release 0.6.0, which 0.15.0 pinned; its
    # release 0.3.0, which 0.7.0 to 0.14.0 pinned; ehos_app 0.3.0's and 0.4.0's; the one before
    # 0.2.0; and 0.2's. A project on one of them, or on `main`, which 0.5.0 to 0.6.1 followed
    # (T-05), is moved to the release; a project on any other commit or branch chose it, and keeps
    # it.
    @earlier_ehos_contract_refs [
      "18bcf1f5897f4f4ec592b31ff8793edf5969b5b9",
      "49fc60a048cbb48779c08ce61452a46178d03161",
      "cb7d90d9cac62209848a1c4b98166e789e415a17",
      "3b6bf859106c456a737840b2a5e1cb02b868e2ae",
      "aa9f396472f1208c5d6009c1818d135339a9c694",
      "a4bc6c9e4d519ec725dba34e3e8e25fc80010a55",
      "9ed76758c3b67105a3068062fba678e0ff09c34f",
      "b4e5a82e17e19588bb6b312e5b154c24254632ea",
      "be5b4b7c1883198ffc46c8d715b2a043ee3d01ca",
      "c0241f035f23589fc8c9d87dbf3bdabb3c569927",
      "c287a3ae0422a67cc50ad1f94ddd711714087548",
      "7ca579a0f6efaad6f0aea2af2dfd2fae7f92557f",
      "412f0cfac338a417c6868cd842d4e0d70adbe16b",
      "3fab6550dc42664113cfb2a5ce9d907c8f9f4105",
      "190105d1fe87a7418cd1b92eadd29dba27edb3b3",
      "eb39d9903e48fc48a1504ceafdcf3aa27b222857",
      "ad4a7befc97b4902a1fda3959ce9ac20e4470bd9",
      "00cc0626828b5dc499932593c29689f3c259f5f2",
      "ad9b2b060e8c3583fd9b2a2b15ba14244c70e583",
      "01ef7aae7cee04b3d76bcfc4696b4084be77cb1a",
      "3304f355eb5d73058fa8fcf61813f9c0547f9fc6",
      "da9f56f3da4f1d5737bf0b5fc917254b7b2a6dfb",
      "6df5bc7880bfecc4348ea33fdb080eeb4fdb7a4a",
      "50eb7711c3235325834535d7d24239855c0e63d8"
    ]
    # The requirements are EhosApp.requires/0's, which a release's `release.json` says too.
    @ehos_contract {:ehos_contract, Map.fetch!(EhosApp.requires(), "ehos_contract"),
                    github: "EmpoweredHouse/ehos_contract",
                    sparse: "packages/ehos_contract",
                    ref: @ehos_contract_ref,
                    override: true}
    @ehos_contract_auth {:ehos_contract_auth,
                         Map.fetch!(EhosApp.requires(), "ehos_contract_auth"),
                         github: "EmpoweredHouse/ehos_contract",
                         sparse: "packages/ehos_contract_auth",
                         ref: @ehos_contract_ref}

    # Where the contract DSL reference is inside the generated project. A `sparse:` git
    # dependency keeps its subdirectory under `deps/<name>/`, so the path follows it.
    @contract_docs Path.join([
                     "deps",
                     "ehos_contract",
                     @ehos_contract |> elem(2) |> Keyword.fetch!(:sparse),
                     "docs",
                     "contract.md"
                   ])

    # The words of the contract language that the templates write without parentheses, as
    # ehos_contract's `.formatter.exs` exports them. In a new project that file is not fetched yet
    # when the templates are formatted, and `mix format` never takes parentheses away again.
    @contract_words [
      actor: 3,
      actor: 4,
      command: 3,
      event: 2,
      field: 2,
      identity: 1,
      publish: 2,
      subdomain: 3,
      term: 2
    ]

    # The record of every event's fields the engine keeps beside `mix.lock`.
    @schema_lock "ehos_contract.lock"

    # What a browser asks of a cookie so named: Secure, the path `/`, and no domain.
    @host_prefix "__Host-"

    # `@session_options` where it is read, as `bare/1` gives it.
    @read_session_options {:@, [], [{:session_options, [], nil}]}

    # The ports the endpoints listen on and `ehos.yaml` declares. EHOS gives no `PORT`: it
    # reads these from `ehos.yaml` (eh-os D-56), so both come from here.
    @web_port 4000
    @health_port 4001

    # The port of a new project's development PostgreSQL, which `PGPORT` overrides (T-26): not
    # 5432, often a PostgreSQL of the developer's own, nor ehos_contract's 5433 or eh-os's 5434.
    @database_port 5435
    # The step of `mix setup` that starts it, from `compose.yaml`, before `ecto.setup`.
    @compose_up "cmd docker compose up --detach --wait"
    # The names `docker compose` reads a project's file from.
    @compose_files ~w(compose.yaml compose.yml docker-compose.yaml docker-compose.yml)

    # How many of the engine's jobs Oban runs at once, as ehos_contract's getting-started.md
    # configures its queue `:events`.
    @events_queue_limit 10

    # Where the other parts' docs are inside the generated project. `ehos_app` itself is a
    # `sparse:` git dependency of `packages/ehos_app` (`Ehosctl.Template`), in `:dev` only.
    @auth_readme Path.join([
                   "deps",
                   "ehos_contract_auth",
                   @ehos_contract_auth |> elem(2) |> Keyword.fetch!(:sparse),
                   "README.md"
                 ])
    @ehos_app_readme "deps/ehos_app/packages/ehos_app/README.md"

    # Where an editor finds the schema of `ehos.yaml`: in `ehos_contract_auth`, which carries
    # every version EHOS defines, unchanged, and checks the file against it when it generates
    # the manifest. The project carries no copy, so a later version arrives with the release of
    # ehos_contract a later `ehos_app` pins, and the comment names the version the file is in.
    @ehos_yaml_schemas Path.join([
                         "deps",
                         "ehos_contract_auth",
                         @ehos_contract_auth |> elem(2) |> Keyword.fetch!(:sparse),
                         "priv",
                         "schemas",
                         "ehos.yaml"
                       ])

    # The copies of EHOS's schema 0.2.0 to 0.8.1 wrote into `.ehos/`, by the SHA-256 of each:
    # EHOS never changes a released version, so a copy that is not one of these was changed
    # in the project, and stays.
    @ehos_yaml_schema_copies %{
      ".ehos/ehos.yaml.v1.json" =>
        "5dd7ad3491607ea9c8566740c7b7e182923b098dfee219c0be3f2372e36b515b",
      ".ehos/ehos.yaml.v2.json" =>
        "de533072d4c617aee4dfdaee71cf736feed2939a7446e8a52ee8d96879788c38"
    }

    # The EmpoweredHouse design system, the application's default look (eh-os D-72). It is
    # not on Hex, and lives in a subdirectory of ehos-tools, hence `sparse:`. Pinned to the
    # commit an `ehos_design-vX.Y.Z` tag names, in `priv/pins.json` (`EhosApp.Pins`, T-34), rather
    # than to the tag, which nothing stops being moved, as ehos_contract is (T-11). The
    # requirement is checked against the package's own `mix.exs` when the project compiles (not
    # by `deps.get`), so a commit of another minor version fails there.
    @ehos_design_release EhosApp.requires()
                         |> Map.fetch!("ehos_design")
                         |> String.trim_leading("~> ")
    @ehos_design_ref EhosApp.Pins.fetch!("ehos_design").ref
    @ehos_design {:ehos_design, Map.fetch!(EhosApp.requires(), "ehos_design"),
                  github: "EmpoweredHouse/ehos-tools",
                  sparse: "packages/ehos_design",
                  ref: @ehos_design_ref}
    # The commits earlier versions of ehos_app pinned, each with the requirement written beside
    # it: `ehos_design-v0.6.0`'s, which 0.31.0 to 0.48.0 pinned, `ehos_design-v0.5.0`'s, which
    # 0.24.0 to 0.30.0 pinned, `ehos_design-v0.2.0`'s, which 0.6.0 to 0.23.0 pinned, and
    # `ehos_design-v0.1.0`'s, which 0.3.0 to 0.5.0 pinned. A project
    # on one of them, written as they wrote it, is moved to this version's; one on any other
    # source chose it, and keeps it. A version that moves `@ehos_design_ref` adds the one it
    # replaces here.
    @earlier_ehos_design %{
      "517ac921fd7f12c0bff5f55ddfd80d6fe7fea5dc" => "~> 0.6.0",
      "8b2de14f3c6f7768c5ddb9f74f0595ec44acddd0" => "~> 0.5.0",
      "ca48a79808e1a05a07bd4c0794cd535eb6cf9eb6" => "~> 0.2.0",
      "a65b9c86d920b5566f1c085b2286a44da77505c9" => "~> 0.1.0"
    }
    # 0.1.0's, whose projects ehos_app 0.3.0 to 0.5.0 gave neither the components' templates as a
    # source for Tailwind nor their hooks, which 0.2.0 and later need.
    @ehos_design_without_assets "a65b9c86d920b5566f1c085b2286a44da77505c9"

    # The application's adapter to its bus proxy (eh-os D-206, D-210), from ehos-tools' subdirectory
    # like the design system, and pinned the same way, to the commit an `ehos_bus-vX.Y.Z` tag
    # names, in `priv/pins.json`.
    @ehos_bus {:ehos_bus, Map.fetch!(EhosApp.requires(), "ehos_bus"),
               github: "EmpoweredHouse/ehos-tools",
               sparse: "packages/ehos_bus",
               ref: EhosApp.Pins.fetch!("ehos_bus").ref}

    # Where the design system is inside the generated project. A `sparse:` git dependency
    # keeps its subdirectory under `deps/<name>/`, so the path follows it.
    @design_system Path.join([
                     "deps",
                     "ehos_design",
                     @ehos_design |> elem(2) |> Keyword.fetch!(:sparse)
                   ])

    # Where `assets/css/app.css` imports the design system's layer from, relative to itself.
    @design_system_css Path.join(["..", "..", @design_system, "priv", "css", "ehos_design.css"])

    # Where Tailwind reads the design system's components' templates from, for the utilities
    # they use (eh-os D-86), relative to `assets/css/app.css`.
    @design_system_lib Path.join(["..", "..", @design_system, "lib"])

    # The skills reach the project as Claude Code plugins, which `.claude/settings.json` enables,
    # each from its repository's marketplace at the tag of its release (T-15), so an upgrade of a
    # plugin reaches every project through one line: `ehos-app`, the template's own skills, from
    # ehos-tools, and `ehos-contract`, the skills for writing contracts, from ehos_contract.
    # `ehos-app` comes from a marketplace of its own name, `ehos-app`, which ehos-tools publishes
    # from the file at `path:` beside its `ehos-tools` marketplace (T-16): Claude Code keeps one
    # copy of a marketplace per name for a user, and EHOS's own repositories pin `ehos-tools` at
    # another tag. `former:` is how an earlier version wrote a plugin, which an upgrade renames:
    # 0.9 named `ehos-app`'s marketplace `ehos-tools`, and up to 0.37 the contract's plugin was
    # `eh-os-contract`, from the marketplace of that name in `EmpoweredHouse/eh-os-contract`, at
    # tags `eh-os-contract-plugin-v*`. A test holds `ehos-app`'s tag to the version in
    # `plugins/ehos-app/.claude-plugin/plugin.json`, and another, with the network,
    # `ehos-contract`'s tag to the commit named here: settings take a tag, never a commit
    # (ehos-tools#134), so a moved tag is caught in CI. The skills there describe the engine
    # `@ehos_contract_release` pins: a later plugin tag is taken with the release of ehos_contract
    # its skills were written for.
    @plugin "ehos-app"
    @plugins EhosApp.PluginPins.all()

    # The skills 0.3.0 to 0.8.1 copied into `.agents/skills/` and linked from `.claude/skills/`,
    # each file by the SHA-256 of every version of it they wrote. A copy that is still one of
    # them is the template's, and is removed now that the plugin carries the skills; one the
    # developer changed, and any file of their own beside it, is theirs, and stays.
    @released_skills %{
      # Released with no newline at its end, and written into a project with one.
      "elixir-anti-patterns-review/LICENSE" => [
        "59899c6091b540582ed617e8eeaac4919dc985ccfc35459ee9752b699be5205b",
        "a6cba85bc92e0cff7a450b1d873c0eaa2e9fc96bf472df0247a26bec77bf3ff9"
      ],
      "elixir-anti-patterns-review/SKILL.md" => [
        "d045321a33780d408cc2a69369977a814e7abebd61cb632342d8479f3b7e7d90"
      ],
      "elixir-anti-patterns-review/references/code.md" => [
        "c506ce81ad73a29f2b60a9d022ebf5c9c4d65c652b7168ef7ee57fdc6a7ee113"
      ],
      "elixir-anti-patterns-review/references/design.md" => [
        "6736bb359a8ceab88d178af3c307a2a211baa5c9267961098c65bea0cb1dec78"
      ],
      "elixir-anti-patterns-review/references/macros.md" => [
        "3662dfbaff0e049df5cae3e9b7f60af9a835410f95414a6665aead7ba9eaba63"
      ],
      "elixir-anti-patterns-review/references/process.md" => [
        "58479e403cbda52fa4eb7d3cc050c7726767dbd5249882b5ccaee2f1cd98a067"
      ],
      "plan/SKILL.md" => ["43aba2b02ad2b84c08a05946fff84e490a56909dbf031126555ecb2a9e8d2c94"],
      "review/SKILL.md" => ["cac936bfff7fc1abc17f7803bb53fbeea816492bae0cda554f4039775359691c"],
      "review/references/checklist.md" => [
        "e745d44926d72e8d922508c6a18386862c12cd70257531fb37e44ae98f80a334"
      ],
      "ship/SKILL.md" => [
        "ad1778acc80989d28c1b6eef6a885a910809f32a121b0a914f25e625b154effd",
        "be5c943a078ffdfbc94ec871dbaf8f8a2d35ef7c23c3c319aaab226255cc2712"
      ]
    }

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{
        group: :ehos,
        example: __MODULE__.Docs.example(),
        # Oban ships its own installer. Composing it keeps its config, migration and
        # supervision child Oban's to change, rather than a copy of them here.
        installs: [{:oban, "~> 2.20"}],
        schema: [example: :boolean, license_holder: :string],
        defaults: [example: false]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      # The repo is discovered rather than assumed to be `<App>.Repo`: on an existing
      # project it may be called anything, and a guessed name would configure the engine
      # with a module that does not exist and crash the application at boot.
      case Igniter.Libs.Ecto.select_repo(igniter,
             label: "Which repo should the contract engine use?"
           ) do
        {igniter, nil} ->
          Igniter.add_issue(igniter, """
          No Ecto repo found. ehos_app needs one: the contract engine keeps its event log
          in the application's database. Generate the project with a database, or add a repo,
          and run the installer again.
          """)

        {igniter, repo} ->
          install(igniter, repo)
      end
    end

    @doc """
    The release of ehos_contract the installer pins `ehos_contract` and `ehos_contract_auth`
    to: its tag, and the commit that tag names, which is what the project's `mix.exs` gets, since
    a tag can be moved (ehos-tools T-11). A test with the network holds the two together.
    """
    @spec ehos_contract_release() :: %{tag: String.t(), commit: String.t()}
    def ehos_contract_release, do: %{tag: @ehos_contract_release, commit: @ehos_contract_ref}

    @doc """
    Where, relative to the project's root, the reference of the contract DSL is once the
    project's dependencies are fetched, which the docs and the example contract the installer
    writes point at.

        iex> Mix.Tasks.EhosApp.Install.contract_docs()
        "deps/ehos_contract/packages/ehos_contract/docs/contract.md"
    """
    @spec contract_docs() :: String.t()
    def contract_docs, do: @contract_docs

    @doc """
    Where, relative to the project's root, `ehos_design` is once the project's dependencies are
    fetched: `assets/css/app.css` imports its layer, and Tailwind reads its components, from
    there.

        iex> Mix.Tasks.EhosApp.Install.design_system()
        "deps/ehos_design/packages/ehos_design"
    """
    @spec design_system() :: String.t()
    def design_system, do: @design_system

    @doc """
    The ports the project's web endpoint and its health endpoints listen on, which its
    `ehos.yaml` declares: EHOS gives an application no `PORT`, and reads them from there
    (eh-os D-56).

        iex> Mix.Tasks.EhosApp.Install.ports()
        %{web: 4000, health: 4001}
    """
    @spec ports() :: %{web: pos_integer(), health: pos_integer()}
    def ports, do: %{web: @web_port, health: @health_port}

    @doc """
    Where, relative to the project's root, the JSON Schema of a version of `ehos.yaml` is once
    the project's dependencies are fetched, `version` being the part after the slash: `"v7"` for
    `ehos.yaml/v7`. `ehos_contract_auth` carries every version EHOS defines, and the comment at
    the top of `ehos.yaml` points an editor at this path. A version it does not carry gives a
    path to no file.

        iex> Mix.Tasks.EhosApp.Install.ehos_yaml_schema("v7")
        "deps/ehos_contract_auth/packages/ehos_contract_auth/priv/schemas/ehos.yaml/v7.json"
    """
    @spec ehos_yaml_schema(String.t()) :: String.t()
    def ehos_yaml_schema(version), do: Path.join(@ehos_yaml_schemas, version <> ".json")

    @doc """
    The application's name in EHOS, which is its contract domain's name: the OTP
    application's name with dashes, since EHOS allows no underscore in it.

        iex> Mix.Tasks.EhosApp.Install.ehos_name(:my_shop)
        "my-shop"
    """
    @spec ehos_name(atom()) :: String.t()
    def ehos_name(app), do: app |> to_string() |> String.replace("_", "-")

    defp install(igniter, repo) do
      igniter = former_library(igniter)
      app = Igniter.Project.Application.app_name(igniter)
      web = Igniter.Libs.Phoenix.web_module(igniter)
      health = Module.concat(web, Health)
      endpoint = Module.concat(web, Endpoint)
      seed = Igniter.Project.Module.module_name(igniter, "Seed")
      name = ehos_name(app)

      # Read before the dependencies are raised or a migration generated.
      pins = contract_pins(igniter)
      upgrade? = verifier_behind?(igniter, repo)
      engine_behind? = engine_behind?(igniter, repo)
      # Every version of the installer wrote `ehos.yaml`: a project with one was made before.
      generated? = Igniter.exists?(igniter, "ehos.yaml")
      # A new project: phx.new's, untouched. Anything else has code of its own, which a check
      # that asks something of code may already fail.
      fresh? = not generated? and phoenix_home?(igniter, app)
      # The development mode is ehos_contract_auth's from the release this version pins: a
      # project on a commit of its own may not have it.
      development? = pins.ehos_contract_auth != :other

      igniter
      |> contract_deps(pins)
      |> installer_for_development_only()
      |> contract_compiler()
      # Before any template with a contract in it is written.
      |> contract_formatter(generated?)
      |> boundary_setup(fresh?)
      |> Igniter.Project.Config.configure_new("config.exs", :ehos_contract, [:applications], [
        app
      ])
      |> Igniter.Project.Config.configure_new("config.exs", :ehos_contract, [:repo], repo)
      |> Igniter.Project.Config.configure_new(
        "config.exs",
        :ehos_contract,
        [:authorizer],
        EhosContract.Auth
      )
      |> Igniter.Project.Config.configure_new(
        "config.exs",
        app,
        [endpoint, :http, :port],
        @web_port
      )
      # HTTP/1.1 alone, as EHOS serves (eh-os#492): TLS ends at EHOS's ingress, which speaks
      # HTTP/1.1 to the pod, and Bandit's HTTP/2 stack has an advisory with no fix yet
      # (EEF-CVE-2026-105659), which a pod beside it could otherwise reach as h2c.
      |> Igniter.Project.Config.configure_new(
        "config.exs",
        app,
        [endpoint, :http, :http_2_options],
        enabled: false
      )
      |> Igniter.Project.Config.configure_new("config.exs", app, [health, :port], @health_port)
      |> auth_config("dev.exs", "https://ehos.localhost", "#{name}/dev")
      |> development_sign_in(development?)
      |> auth_config("test.exs", "https://ehos.test", "#{name}/test")
      |> Igniter.Project.Config.configure_new("test.exs", :ehos_contract_auth, [:pin_keys], true)
      |> Igniter.Project.Config.configure_new(
        "test.exs",
        :ehos_contract,
        [:subscriptions],
        :manual
      )
      |> Igniter.Project.Config.configure_new("test.exs", app, [health, :server], false)
      |> runtime_config(app, repo, pins)
      |> postgrex()
      |> bus(pins)
      |> allow_seed(pins)
      |> telemetry(app, repo)
      |> log_redaction()
      |> migrations(repo, upgrade?, engine_behind?)
      |> oban_prefix(app)
      |> oban_events_queue(app)
      # At boot the engine writes the deployment row through the repo and reads the
      # handlers Oban runs, so it starts after both; the key store reads its table through
      # the engine's repo; and nothing is probed ready before both are up.
      |> Igniter.Project.Application.add_new_child(EhosContract, after: [repo, Oban])
      |> Igniter.Project.Application.add_new_child(health, after: [EhosContract])
      |> Igniter.Project.Application.add_new_child(
        {EhosContract.Auth,
         {:code, quote(do: Application.get_env(unquote(app), EhosContract.Auth, []))}},
        after: [EhosContract]
      )
      |> sign_in(app, web, endpoint, development?)
      |> bus_child(pins, repo)
      |> without_phoenix_title(app)
      |> layout_header(web)
      |> endpoint_last(endpoint)
      |> Igniter.Project.TaskAliases.add_alias(:precommit, "ehos_contract.check",
        if_exists: :append
      )
      |> dependency_audit()
      |> test_warnings(fresh?)
      |> development_database(app, repo, fresh?)
      |> create_module(health, "health.ex", module: health, app: app)
      |> create_test(health, "health_test.exs", module: health)
      |> write_template("ehos.yaml", "ehos.yaml",
        web_port: @web_port,
        health_port: @health_port,
        version: EhosApp.ehos_yaml_version(),
        schema: current_schema(),
        app: app,
        seed: inspect(seed)
      )
      |> older_ehos_yaml()
      |> then(fn igniter ->
        # A new project's ehos.yaml names the seed, as one moved from v3 does; any other is the
        # developer's, and gets no module nothing runs, nor one they removed.
        if generated?,
          do: ehos_yaml_current(igniter, app, seed, repo, pins.ehos_contract_auth != :other),
          else: seed(igniter, seed, app, repo, igniter.args.options[:example] == true, true)
      end)
      |> retire_schema_copies()
      |> write_template("rel_env.sh", "rel/env.sh.eex", [])
      |> license(generated?, igniter.args.options[:license_holder])
      |> ci_workflow()
      |> tool_versions()
      |> design_system(app, endpoint)
      # Before the harness, whose docs name the clock where the project has it.
      # The drain's clock is a setting of ehos_contract's release this version pins: a project
      # on a commit of its own may not have it.
      |> elixir_tools(app, web, repo, fresh?, pins.ehos_contract != :other)
      |> conventions_marker()
      |> callback_docs(app, fresh?)
      |> harness(app, web, igniter.args.options[:example])
      |> example(igniter.args.options[:example], app, web)
      |> boundaries(web, repo)
      |> release()
      |> schema_lock(generated? or pins.ehos_contract != :none)
      # Last among precommit's steps, after the contract's checks, which the steps above add; only
      # where this run added Credo, which only a new project with no mocks module of its own gets.
      |> then(
        &if(&1.assigns[:ehos_app_credo?],
          do: Igniter.Project.TaskAliases.add_alias(&1, :precommit, "credo", if_exists: :append),
          else: &1
        )
      )
      |> then(&Igniter.add_notice(&1, ready_notice(compose_database?(&1))))
    end

    # A new project's `mix setup` starts its database from `compose.yaml`; any other names its own.
    defp ready_notice(compose_database?) do
      start =
        if compose_database?,
          do: "Start Docker, then:\n\n    mix setup",
          else: "Start a database, then:\n\n    mix ecto.setup"

      """
      EHOS: the project is ready. #{start}
          mix precommit

      ehos_contract and ehos_design are read from public repositories, so the CI and review
      workflows and the Dockerfile this version writes need no secret for them.
      """
    end

    # `mix hex.audit` fails on a retired package or a security advisory in `mix.lock`, which
    # `mix deps.get` only prints (ehos-tools#507). Run as a task of the alias it would neither
    # run nor stop: after `compile`, which prunes the code paths that are not the project's,
    # Hex's archive among them (Elixir 1.20's `Mix.Tasks.Compile.All`), it is not found; and
    # Hex reports a finding by the status the VM halts with, not by raising, so every step
    # after it still runs and the alias ends green below the finding. So it runs first, as a
    # process of its own, from a function `mix.exs` defines. A plain "hex.audit" a project put
    # in the alias is replaced by it; a `hex_audit/1` the project defined, private or public, is
    # its own.
    @hex_audit Sourceror.parse_string!("&hex_audit/1")

    @hex_audit_function """
    # `mix hex.audit`, first in `precommit`, as a process of its own: run as a task of the alias,
    # it is not found after `compile`, and a finding does not stop the steps after it. Hex before
    # 2.6 passed an audit whose registry fetch failed, without checking the package, and before 2.5
    # audited retirements alone. The environment is passed on, since `preferred_envs` sets the
    # alias's but does not export it.
    defp hex_audit(_args) do
      Application.load(:hex)
      hex = to_string(Application.spec(:hex, :vsn) || "0.0.0")

      if Version.match?(hex, "< 2.6.0") do
        Mix.raise("mix hex.audit needs Hex 2.6.0 or later, and this is \#{hex}: run mix local.hex --force")
      end

      case Mix.shell().cmd("mix hex.audit", env: [{"MIX_ENV", to_string(Mix.env())}]) do
        0 ->
          :ok

        status ->
          Mix.raise("mix hex.audit exited with \#{status}: see TESTING.md, Dependency advisories",
            exit_status: status
          )
      end
    end
    """

    # The copy 0.22.0 to 0.24.0 wrote, which accepted Hex 2.5.1 (ehos-tools#537). One the
    # developer has not changed is replaced by the one above; one they changed is theirs, with a
    # notice.
    @hex_audit_function_2_5 """
    # `mix hex.audit`, first in `precommit`, as a process of its own: run as a task of the alias,
    # it is not found after `compile`, and a finding does not stop the steps after it. Hex before
    # 2.5 audits retirements alone, and passes a lock with advisories; 2.5.0 cannot acknowledge
    # one. The environment is passed on, since `preferred_envs` sets the alias's but does not
    # export it.
    defp hex_audit(_args) do
      Application.load(:hex)
      hex = to_string(Application.spec(:hex, :vsn) || "0.0.0")

      if Version.match?(hex, "< 2.5.1") do
        Mix.raise("mix hex.audit needs Hex 2.5.1 or later for advisories, and this is \#{hex}: run mix local.hex --force")
      end

      case Mix.shell().cmd("mix hex.audit", env: [{"MIX_ENV", to_string(Mix.env())}]) do
        0 ->
          :ok

        status ->
          Mix.raise("mix hex.audit exited with \#{status}: see TESTING.md, Dependency advisories",
            exit_status: status
          )
      end
    end
    """

    defp dependency_audit(igniter) do
      igniter
      |> Igniter.Project.TaskAliases.modify_existing_alias(:precommit, &audited_first/1)
      |> Igniter.update_elixir_file("mix.exs", &with_hex_audit/1)
      |> hex_floor_notice()
    end

    # A `hex_audit/1` the developer changed keeps what they wrote; where it still accepts the Hex
    # an earlier version did, they are told to raise it.
    defp hex_floor_notice(igniter) do
      if file_content(igniter, "mix.exs") =~ ~s[Version.match?(hex, "< 2.5.1")],
        do:
          Igniter.add_notice(igniter, """
          hex_audit/1 in mix.exs accepts Hex 2.5.1, whose mix hex.audit passes when it cannot
          fetch a package's registry entry, without checking it. Raise its check to
          Version.match?(hex, "< 2.6.0"), and run mix local.hex --force.
          """),
        else: igniter
    end

    # The tests compile with warnings as errors in `precommit` too, as `compile` does: a test
    # that warns (an unused variable, a deprecated call) fails the gate rather than scrolling
    # past. A plain "test" step is replaced; one with options of the project's own is kept.
    defp test_warnings(igniter, fresh?) do
      before = file_content(igniter, "mix.exs")

      igniter =
        Igniter.Project.TaskAliases.modify_existing_alias(igniter, :precommit, fn zipper ->
          zipper = Igniter.Code.Common.maybe_move_to_single_child_block(zipper)
          {:ok, test_step_warnings(zipper, Igniter.Code.List.list?(zipper))}
        end)

      if fresh? or file_content(igniter, "mix.exs") == before,
        do: igniter,
        else:
          Igniter.add_notice(igniter, """
          mix precommit now runs test --warnings-as-errors, so a test that compiles with a
          warning fails it, as code does: run it, and fix what it reports.
          """)
    end

    # T-26: a new project starts its development PostgreSQL with Docker Compose, on a port of its
    # own that `PGPORT` overrides, and `mix setup` starts it. Any other project keeps its
    # configuration and its `setup`: its `config/dev.exs` is the developer's, and may name a
    # PostgreSQL of their own. So does a new one with a Compose file already, which `docker
    # compose` would read in place of the one written here, or beside it.
    defp development_database(igniter, app, repo, fresh?) do
      if fresh? and not Enum.any?(@compose_files, &Igniter.exists?(igniter, &1)),
        do: compose_database(igniter, app, repo),
        else: igniter
    end

    defp compose_database(igniter, app, repo) do
      port =
        {:code,
         Sourceror.parse_string!(
           ~s|String.to_integer(System.get_env("PGPORT", "#{@database_port}"))|
         )}

      igniter
      |> write_template("compose.yaml", "compose.yaml", port: @database_port)
      |> Igniter.Project.Config.configure_new("dev.exs", app, [repo, :port], port)
      |> Igniter.Project.Config.configure_new("test.exs", app, [repo, :port], port)
      |> Igniter.Project.TaskAliases.modify_existing_alias(:setup, &database_before_ecto/1)
    end

    defp database_before_ecto(zipper) do
      case Igniter.Code.List.move_to_list_item(
             zipper,
             &(Sourceror.to_string(&1.node) == ~s("ecto.setup"))
           ) do
        {:ok, ecto} -> {:ok, Sourceror.Zipper.insert_left(ecto, compose_up_step())}
        :error -> :error
      end
    end

    defp compose_up_step, do: Sourceror.parse_string!(inspect(@compose_up))

    # What the docs say of the database follows `mix setup`, which a new project's starts from
    # `compose.yaml`, and which a developer may change.
    defp compose_database?(igniter) do
      Igniter.exists?(igniter, "compose.yaml") and @compose_up in setup_steps(igniter)
    end

    # The steps of the `setup` alias, read as code: a step in a comment is none. A `mix.exs` that
    # does not parse has none either, and the docs then name no database the project starts.
    defp setup_steps(igniter) do
      case Code.string_to_quoted(file_content(igniter, "mix.exs"), emit_warnings: false) do
        {:ok, ast} -> ast |> Macro.prewalk(nil, &setup_alias/2) |> elem(1) |> List.wrap()
        {:error, _} -> []
      end
    end

    # The first `setup:` list in the source: `aliases/0`'s, in a `mix.exs` Phoenix wrote.
    defp setup_alias({:setup, steps} = node, nil) when is_list(steps), do: {node, steps}
    defp setup_alias(node, steps), do: {node, steps}

    defp test_step_warnings(zipper, false = _list?), do: zipper

    defp test_step_warnings(zipper, true) do
      case Igniter.Code.List.replace_in_list(
             zipper,
             &(Sourceror.to_string(&1.node) == ~s("test")),
             Sourceror.parse_string!(~s("test --warnings-as-errors"))
           ) do
        {:ok, replaced} -> replaced
        :error -> zipper
      end
    end

    # Compared as source: Igniter's `nodes_equal?/2` does not match a parsed capture with the
    # one in the file, which would add it again on every run.
    defp audited_first(zipper) do
      zipper = Igniter.Code.Common.maybe_move_to_single_child_block(zipper)
      audited_first(zipper, Igniter.Code.List.list?(zipper) and audits(zipper.node))
    end

    # The function first and no other audit already; or not a list, which the contract check's
    # step makes it.
    defp audited_first(_zipper, at) when at in [[{0, "&hex_audit/1"}], false], do: :error

    defp audited_first(zipper, _at) do
      with {:ok, zipper} <- Igniter.Code.List.remove_from_list(zipper, &audit?/1),
           do: Igniter.Code.List.prepend_to_list(zipper, @hex_audit)
    end

    # Where the alias runs an audit, and which: the function or a plain task.
    defp audits(steps) do
      for {step, i} <- Enum.with_index(steps), audit?(step), do: {i, Sourceror.to_string(step)}
    end

    defp audit?(%Sourceror.Zipper{node: node}), do: audit?(node)
    defp audit?(node), do: Sourceror.to_string(node) in [~s("hex.audit"), "&hex_audit/1"]

    defp with_hex_audit(zipper) do
      with :error <- earlier_hex_audit(zipper),
           :error <- Igniter.Code.Function.move_to_defp(zipper, :hex_audit, 1),
           :error <- Igniter.Code.Function.move_to_def(zipper, :hex_audit, 1),
           {:ok, zipper} <- Igniter.Code.Module.move_to_defmodule(zipper),
           {:ok, zipper} <- Igniter.Code.Common.move_to_do_block(zipper) do
        {:ok, Igniter.Code.Common.add_code(zipper, @hex_audit_function)}
      else
        {:replaced, zipper} ->
          {:ok, zipper}

        {:ok, _defined} ->
          {:ok, zipper}

        :error ->
          {:warning,
           """
           mix.exs defines no module, so `hex_audit/1`, which `precommit` runs first, was not
           added to it. Define it as TESTING.md, "Dependency advisories", says.
           """}
      end
    end

    # `{:replaced, zipper}` with the earlier copy replaced, where `mix.exs` holds it as written;
    # `:error` otherwise, for `with_hex_audit/1` to go on.
    defp earlier_hex_audit(zipper) do
      with {:ok, body} <- Igniter.Code.Function.move_to_defp(zipper, :hex_audit, 1),
           true <- Sourceror.to_string(body.node) == hex_audit_body(@hex_audit_function_2_5),
           %Sourceror.Zipper{} = defp <- defp_of(body) do
        {:replaced, Sourceror.Zipper.replace(defp, Sourceror.parse_string!(@hex_audit_function))}
      else
        _ -> :error
      end
    end

    # The body of the one function `source` defines, as source, which a defp's zipper is moved to.
    defp hex_audit_body(source) do
      {:ok, body} =
        source
        |> Sourceror.parse_string!()
        |> Sourceror.Zipper.zip()
        |> Igniter.Code.Function.move_to_defp(:hex_audit, 1)

      Sourceror.to_string(body.node)
    end

    # The `defp` whose body `zipper` is: its leading comment goes with it when it is replaced.
    defp defp_of(nil), do: nil
    defp defp_of(%{node: {:defp, _, _}} = zipper), do: zipper
    defp defp_of(zipper), do: defp_of(Sourceror.Zipper.up(zipper))

    defp auth_config(igniter, file, issuer, audience) do
      igniter
      |> Igniter.Project.Config.configure_new(file, :ehos_contract_auth, [:issuer], issuer)
      |> Igniter.Project.Config.configure_new(file, :ehos_contract_auth, [:audience], audience)
    end

    # eh-os D-166: on a developer's computer the application signs a person in itself, with a key
    # the mode makes at start, and a release refuses the mode. The switch is in config/dev.exs
    # alone, with the stand-ins for EHOS's people, grants and mail (its property 7). Not on a
    # commit of ehos_contract_auth the project chose, which may not have the mode: its child
    # would not start, and its router not compile. `kept_warning/2` says so.
    defp development_sign_in(igniter, false), do: igniter

    defp development_sign_in(igniter, true) do
      [
        development: true,
        people_directory: EhosContract.Auth.People.Directory.Static,
        granter: EhosContract.Auth.Grants.Local,
        mail_sender: EhosContract.Auth.Mail.Local
      ]
      |> Enum.reduce(igniter, fn {key, value}, igniter ->
        Igniter.Project.Config.configure_new(
          igniter,
          "dev.exs",
          :ehos_contract_auth,
          [key],
          value
        )
      end)
    end

    # `igniter.new --install` adds this package to the project it installs into. Nothing in
    # it runs in the application: it is needed only to run the installer again, which is how
    # a project takes a later version (ehos-tools T-02), so CI and the image never fetch it.
    defp installer_for_development_only(igniter) do
      if Igniter.Project.Deps.has_dep?(igniter, :ehos_app) do
        igniter
        |> Igniter.Project.Deps.set_dep_option(:ehos_app, :only, :dev)
        |> Igniter.Project.Deps.set_dep_option(:ehos_app, :runtime, false)
      else
        igniter
      end
    end

    # The rules between a contract, its domain and its siblings record no compile
    # dependency, so the engine checks them as a Mix compiler after Elixir's.
    defp contract_compiler(igniter) do
      Igniter.Project.MixProject.update(igniter, :project, [:compilers], fn
        nil ->
          {:ok, {:code, quote(do: Mix.compilers() ++ [:ehos_contract])}}

        zipper ->
          compilers = Sourceror.Zipper.node(zipper)

          if Sourceror.to_string(compilers) =~ ":ehos_contract" do
            {:ok, zipper}
          else
            {:ok, {:code, append_compiler(compilers)}}
          end
      end)
    end

    # `++` is right-associative, so the compiler goes at the end of its rightmost operand:
    # `[:phoenix_live_view] ++ Mix.compilers() ++ [:ehos_contract]`, without parentheses.
    defp append_compiler({:++, meta, [left, right]}),
      do: {:++, meta, [left, append_compiler(right)]}

    defp append_compiler(compilers), do: quote(do: unquote(compilers) ++ [:ehos_contract])

    # Boundary holds the areas apart at compile time: the web reaches only what the
    # application's root exports, and each context only the siblings it lists. A new project,
    # one still on Phoenix's welcome page byte for byte, is given it, its compiler first;
    # `boundaries/3` places the declarations once the run has written the modules they name.
    # Any other project, made before or a Phoenix project of its own, is told how to adopt it
    # instead, since its code may already cross what the boundaries would forbid. A project
    # that has Boundary already keeps its own declarations, and the templates declare theirs.
    @boundary_deps [{:boundary, "~> 0.12", runtime: false}]

    defp boundary_setup(igniter, fresh?) do
      cond do
        Igniter.Project.Deps.has_dep?(igniter, :boundary) ->
          Igniter.assign(igniter, :ehos_app_boundary_own?, true)

        not fresh? ->
          Igniter.add_notice(igniter, """
          docs/elixir.md's areas are held by Boundary in a new project: the web reaches only
          what the application's root module exports, and each context only the siblings it
          lists. The installer does not add it to a project with code of its own, which may
          already cross them; to adopt it, add {:boundary, "~> 0.12", runtime: false}, put
          :boundary first in the project's compilers, and `use Boundary` in the root, web,
          application and repo modules as the `ehos-app:elixir` skill shows, then fix what
          `mix compile --warnings-as-errors` reports.
          """)

        true ->
          boundary(igniter)
      end
    end

    defp boundary(igniter) do
      igniter
      |> add_deps(@boundary_deps)
      |> Igniter.Project.MixProject.update(:project, [:compilers], fn
        nil ->
          {:ok, {:code, quote(do: [:boundary] ++ Mix.compilers())}}

        zipper ->
          compilers = zipper |> Sourceror.Zipper.node() |> Sourceror.to_string()

          cond do
            compilers =~ ":boundary" ->
              {:ok, zipper}

            String.starts_with?(compilers, "[") ->
              {:ok, {:code, "[:boundary, " <> String.slice(compilers, 1..-1//1)}}

            true ->
              {:ok, {:code, "[:boundary] ++ " <> compilers}}
          end
      end)
      |> Igniter.assign(:ehos_app_boundary?, true)
    end

    # The root exports what the application and the web call of it, the web its endpoint, and
    # the application, which starts both, is a boundary of its own above them. The repo is a
    # sub-boundary, so the web cannot reach it and a context lists it to; `ConnCase` is
    # outside every boundary, since a test's case sets up what the data's case does. A module
    # the run cannot find, or that already uses Boundary, is left as it is, with a notice for
    # the former.
    defp boundaries(igniter, web, repo) do
      if igniter.assigns[:ehos_app_boundary?] do
        prefix = Igniter.Project.Module.module_name_prefix(igniter)

        exports =
          [
            igniter.assigns[:ehos_app_access?] && "Access",
            # The example's context, which its page calls.
            igniter.assigns[:ehos_app_entries?] && "Entries",
            "LogRedaction"
          ]
          |> Enum.filter(& &1)
          |> Enum.join(", ")

        [
          {prefix, "use Boundary, deps: [], exports: [#{exports}]", :after_use},
          {web, "use Boundary, deps: [#{inspect(prefix)}], exports: [Endpoint]", :after_use},
          {Module.concat(prefix, Application),
           "use Boundary, top_level?: true, deps: [#{inspect(prefix)}, #{inspect(web)}]",
           :after_use},
          {repo, "use Boundary", :after_use},
          # Before the case's own `use`, which the run has put its setup after.
          {Module.concat(web, ConnCase),
           "# Outside every boundary: a test's case sets up what the data's case does.\n" <>
             "use Boundary, top_level?: true, check: [in: false, out: false]", :first}
        ]
        |> Enum.reduce(igniter, fn {module, line, at}, igniter ->
          use_boundary(igniter, module, line, at)
        end)
      else
        igniter
      end
    end

    defp use_boundary(igniter, module, line, at) do
      case Igniter.Project.Module.find_and_update_module(
             igniter,
             module,
             &put_use_boundary(&1, line, at)
           ) do
        {:ok, igniter} ->
          igniter

        {:error, igniter} ->
          Igniter.add_notice(igniter, """
          #{inspect(module)} was not found, so it does not declare its boundary. Add to it:

              #{line}
          """)
      end
    end

    # After the module's own `use`s, or its moduledoc, or first; once. Never before a `use`
    # (Igniter finds a repo by the first `use` in its module, as other installers do theirs),
    # unless `at` is `:first`, which goes after the moduledoc.
    defp put_use_boundary(zipper, line, at) do
      body = Sourceror.Zipper.node(zipper)

      nodes =
        case body do
          {:__block__, _, nodes} when is_list(nodes) -> nodes
          _ -> [body]
        end

      uses = if at == :after_use, do: last_index(nodes, &match?({:use, _, _}, &1))
      moduledoc = last_index(nodes, &match?({:@, _, [{:moduledoc, _, _}]}, &1))

      cond do
        Enum.any?(nodes, &boundary_use?/1) ->
          {:ok, zipper}

        nodes == [] ->
          {:ok, Sourceror.Zipper.replace(zipper, Sourceror.parse_string!(line))}

        uses != nil ->
          {:ok, add_after(zipper, nodes, uses, line)}

        moduledoc != nil ->
          {:ok, add_after(zipper, nodes, moduledoc, line)}

        true ->
          {:ok,
           Igniter.Code.Common.add_code(nth_child(zipper, nodes, 0), line, placement: :before)}
      end
    end

    # A `use Boundary` the module declares, read as code: one a moduledoc mentions is not.
    defp boundary_use?({:use, _, [{:__aliases__, _, [:Boundary]} | _]}), do: true
    defp boundary_use?(_node), do: false

    defp add_after(zipper, nodes, at, line),
      do: Igniter.Code.Common.add_code(nth_child(zipper, nodes, at), line, placement: :after)

    defp last_index(nodes, fun) do
      nodes
      |> Enum.with_index()
      |> Enum.filter(&fun.(elem(&1, 0)))
      |> List.last()
      |> then(&(&1 && elem(&1, 1)))
    end

    # A single expression is the body itself; a block's nth expression is reached from its first.
    defp nth_child(zipper, [_], 0), do: zipper

    defp nth_child(zipper, _nodes, at),
      do:
        Enum.reduce(1..at//1, Sourceror.Zipper.down(zipper), fn _, z ->
          Sourceror.Zipper.right(z)
        end)

    defp runtime_config(igniter, app, repo, pins) do
      path = "config/runtime.exs"

      if Igniter.exists?(igniter, path) do
        igniter
        |> drop_port(path)
        |> ehos_runtime(path, "EHOS_ISSUER", render("runtime_prod.exs", app: app, repo: repo))
        |> ehos_runtime(
          path,
          "DATABASE_CHANNEL_BINDING",
          render("runtime_channel_binding.exs", app: app, repo: repo)
        )
        |> runtime_bus(path, pins)
        |> ehos_runtime(
          path,
          ["EHOS_SIGN_IN_APPLICATIONS", "EHOS_CLIENT_ID"],
          render("runtime_sign_in.exs", app: app)
        )
        |> sign_in_limit(path)
        |> sign_in_condition(path)
      else
        Igniter.add_warning(igniter, """
        config/runtime.exs was not found, so the application is not configured from the
        variables EHOS gives it at start. Add the block in
        #{Path.join(:code.priv_dir(:ehos_app), "templates/ehos_app.install/runtime_prod.exs.eex")}
        to its `config_env() == :prod` section.
        """)
      end
    end

    # Postgrex 0.23.1 brought `channel_binding`, which config/runtime.exs sets. An earlier Postgrex
    # takes the option without a word and logs in at its own default, which sends the password to
    # a server that asks for it in clear. A requirement that allows such a version, Phoenix's
    # `">= 0.0.0"` among them, is raised, keeping the dependency's options. A declaration the
    # installer cannot read as literals (a module attribute, a deps list it does not find) is
    # left as it is and said, since writing over it could lose what the developer meant.
    @postgrex_floor "0.23.1"

    defp postgrex(igniter) do
      case Igniter.Project.Deps.get_dep(igniter, :postgrex) do
        {:ok, nil} ->
          Igniter.Project.Deps.add_dep(igniter, {:postgrex, ">= #{@postgrex_floor}"})

        {:ok, dep} ->
          require_postgrex_floor(igniter, Code.string_to_quoted(dep, emit_warnings: false))

        _unread ->
          postgrex_unread(igniter)
      end
    end

    defp require_postgrex_floor(igniter, {:ok, {:postgrex, requirement}})
         when is_binary(requirement),
         do: require_postgrex_floor(igniter, requirement, [])

    defp require_postgrex_floor(igniter, {:ok, {:{}, _, [:postgrex, requirement, opts]}})
         when is_binary(requirement) and is_list(opts),
         do: require_postgrex_floor(igniter, requirement, opts)

    defp require_postgrex_floor(igniter, _unread), do: postgrex_unread(igniter)

    # Options the installer would have to write back are read only when the requirement is raised:
    # one already at the floor stays as it is, whatever its options.
    defp require_postgrex_floor(igniter, requirement, opts) do
      cond do
        floor_met?(requirement) ->
          igniter

        not Macro.quoted_literal?(opts) ->
          postgrex_unread(igniter)

        opts == [] ->
          Igniter.Project.Deps.add_dep(igniter, {:postgrex, ">= #{@postgrex_floor}"}, yes?: true)

        true ->
          Igniter.Project.Deps.add_dep(igniter, {:postgrex, ">= #{@postgrex_floor}", opts},
            yes?: true
          )
      end
    end

    defp postgrex_unread(igniter) do
      Igniter.add_warning(igniter, """
      The installer could not read Postgrex's dependency in mix.exs, so it was left as it is.
      Require `">= #{@postgrex_floor}"` or later: an earlier Postgrex ignores the channel binding
      that config/runtime.exs sets, and sends the database password to a server that asks for
      it in clear. A git or path dependency needs a source at #{@postgrex_floor} or later. A
      requirement that already allows nothing earlier needs no change.
      """)
    end

    # Whether every version `requirement` allows is the floor or later. A requirement is
    # clauses joined by `and` and `or`, so the earliest version one allows is one it names, the
    # patch after one it names, or `0.0.0`: if none of those below the floor matches, none does.
    defp floor_met?(requirement) do
      case Version.parse_requirement(requirement) do
        {:ok, parsed} ->
          requirement
          |> below_floor()
          |> Enum.all?(&(not Version.match?(&1, parsed)))

        :error ->
          false
      end
    end

    defp below_floor(requirement) do
      floor = Version.parse!(@postgrex_floor)

      ~r/\d+\.\d+(?:\.\d+)?/
      |> Regex.scan(requirement)
      |> Enum.flat_map(fn [named] ->
        version = Version.parse!(if named =~ ~r/^\d+\.\d+$/, do: named <> ".0", else: named)
        [version, %{version | patch: version.patch + 1}]
      end)
      |> then(&[Version.parse!("0.0.0") | &1])
      |> Enum.filter(&(Version.compare(&1, floor) == :lt))
    end

    # A project kept on a commit of its own ehos_contract gets no ehos_bus, so no bus it lacks.
    defp runtime_bus(igniter, _path, %{ehos_contract: :other}), do: igniter

    defp runtime_bus(igniter, path, _pins),
      do: ehos_runtime(igniter, path, "EHOS_BUS_URL", render("runtime_bus.exs", []))

    # eh-os D-206: the application publishes and takes integration events through the bus proxy
    # EHOS gives it as `EHOS_BUS_URL`, with ehos_bus's adapter, which `config/runtime.exs` names
    # where the address is given. In development and the tests, ehos_contract's bus in memory,
    # which the application starts before the engine; in production without the address there is
    # no bus, and a relay waits at its position rather than lose what it would publish.
    #
    # Only where the project is on ehos_contract's release or a commit of it this version knows:
    # one kept on a commit of its own may be older than the bus, which the warning about the kept
    # commit says.
    defp bus(igniter, %{ehos_contract: :other}), do: igniter

    defp bus(igniter, _pins) do
      igniter
      |> bus_dep()
      |> Igniter.Project.Config.configure_new(
        "dev.exs",
        :ehos_contract,
        [:bus],
        {EhosContract.Bus.Local, []}
      )
      |> Igniter.Project.Config.configure_new(
        "test.exs",
        :ehos_contract,
        [:bus],
        {EhosContract.Bus.Local, []}
      )
    end

    # ehos_contract accepts the domain's seed actor only in the seed run EHOS starts, or where the
    # configuration allows it under Mix in :dev or :test (eh-os D-221): `mix ecto.setup`, the
    # seed's test and a run by hand. Never in config/config.exs, which production imports. Not
    # for a project kept on a commit of its own, which may be older than the key: an unknown key
    # stops the engine.
    defp allow_seed(igniter, %{ehos_contract: :other}), do: igniter

    defp allow_seed(igniter, _pins) do
      igniter
      |> Igniter.Project.Config.configure_new("dev.exs", :ehos_contract, [:allow_seed], true)
      |> Igniter.Project.Config.configure_new("test.exs", :ehos_contract, [:allow_seed], true)
    end

    # The child that starts the bus in memory where the configuration names it, and nothing in
    # production; just before the engine, whose inboxes subscribe at boot, wherever the developer
    # put the engine.
    defp bus_child(igniter, %{ehos_contract: :other}, _repo), do: igniter

    defp bus_child(igniter, _pins, repo) do
      module = Igniter.Project.Module.module_name(igniter, "InMemoryBus")

      igniter
      |> create_module(module, "in_memory_bus.ex", module: module)
      |> Igniter.Project.Application.add_new_child(module, after: [repo, Oban])
      |> before_engine(module)
    end

    defp before_engine(igniter, module) do
      case Igniter.Project.Application.app_module(igniter) do
        nil ->
          igniter

        app ->
          app = with {app, _} <- app, do: app

          Igniter.Project.Module.find_and_update_module!(
            igniter,
            app,
            &with_before_engine(&1, module)
          )
      end
    end

    defp with_before_engine(zipper, module) do
      engine = quote(do: EhosContract)

      with {:ok, zipper} <- children(zipper),
           list = Igniter.Code.Common.maybe_move_to_single_child_block(zipper),
           [_ | _] = items <- Sourceror.Zipper.node(list),
           at when is_integer(at) <- Enum.find_index(items, &endpoint?(&1, module)),
           engine_at when is_integer(engine_at) <- Enum.find_index(items, &endpoint?(&1, engine)),
           true <- at > engine_at,
           {:ok, list} <- Igniter.Code.List.remove_index(list, at),
           {:ok, engine_child} <-
             Igniter.Code.List.move_to_list_item(
               list,
               &endpoint?(Sourceror.Zipper.node(&1), engine)
             ) do
        # The node itself, so the comments above it and its spelling go with it.
        {:ok, Sourceror.Zipper.insert_left(engine_child, Enum.at(items, at))}
      else
        _ -> {:ok, zipper}
      end
    end

    # A version the developer chose is theirs: the dependency is added only when missing.
    defp bus_dep(igniter) do
      if Igniter.Project.Deps.has_dep?(igniter, :ehos_bus),
        do: igniter,
        else: Igniter.Project.Deps.add_dep(igniter, @ehos_bus)
    end

    # eh-os D-93 (Stage 15, eh-os#485): each line one JSON object, as EHOS writes its own, with the
    # request, its trace and its span, and the business work's correlation, which the engine puts
    # in the Logger's metadata (ehos_contract#298); and the application's traces sent over OTLP
    # to the collector EHOS names, and nowhere when it names none, as on a laptop and in CI.
    # Phoenix 1.8 serves through Bandit, whose instrumentation gives a request the span Phoenix's
    # and Ecto's hang from.
    @logging_deps [{:logger_json, "~> 7.0"}]
    @tracing_deps [
      # Before the SDK, which looks for its exporter when it starts.
      {:opentelemetry_exporter, "~> 1.11"},
      {:opentelemetry, "~> 1.7"},
      {:opentelemetry_api, "~> 1.5"},
      # A 0.x minor may change `setup/1`'s options.
      {:opentelemetry_bandit, "~> 0.3.0"},
      {:opentelemetry_phoenix, "~> 2.0"},
      {:opentelemetry_ecto, "~> 1.2"}
    ]

    # What a line's metadata never shows, whatever code put it there.
    @redacted_keys ~w(password secret token authorization cookie)

    @doc """
    The packages the installer adds to the project's `mix.exs` for its logs and traces (eh-os
    D-93), each with the requirement it writes: the JSON logger first, then OpenTelemetry's.
    """
    @spec telemetry_deps() :: [{atom(), String.t()}]
    def telemetry_deps, do: @logging_deps ++ @tracing_deps

    # The line the installer puts above its tracing calls in `start/2`, by which a later run knows
    # the tracing for its own.
    @tracing_marker "# eh-os D-93: a trace of each request and query, sent where EHOS says, if it says."

    # A project that already chose how it logs, or traces, keeps that choice whole: what it has is
    # read before anything is added, and the run adds the other part alone, saying what it left.
    # What an earlier run of the installer set up is not such a choice, and is set up again.
    defp telemetry(igniter, app, repo) do
      {igniter, formatters} = logger_formatters(igniter)

      own_logging? =
        Enum.any?(formatters, &(&1 != {"config/prod.exs", LoggerJSON.Formatters.Elastic})) or
          (formatters == [] and Igniter.Project.Deps.has_dep?(igniter, :logger_json))

      application = application_source(igniter)

      # Bandit's instrumentation set up by the project counts as its tracing too, even without the
      # SDK: setting the rest up beside it would leave its call as it is, taking a caller's trace.
      own_tracing? =
        (Igniter.Project.Deps.has_dep?(igniter, :opentelemetry) or
           calls?(application, OpentelemetryBandit, :setup)) and
          not (application =~ @tracing_marker)

      igniter
      |> then(&if(own_logging?, do: logging_notice(&1), else: json_logging(&1)))
      |> then(&if(own_tracing?, do: tracing_notice(&1), else: tracing(&1, app, repo)))
    end

    # Each formatter of the default handler a config file names, wherever in it: at the top or in
    # a block, such as runtime.exs's `if config_env() == :prod do`. Read as code, so a comment
    # naming one counts for nothing. A formatter named by a module alone, or by a variable, is
    # `nil`, which is still the project's own.
    defp logger_formatters(igniter) do
      ~w(config/config.exs config/prod.exs config/runtime.exs)
      |> Enum.filter(&Igniter.exists?(igniter, &1))
      |> Enum.reduce({igniter, []}, fn path, {igniter, found} ->
        igniter = Igniter.include_existing_file(igniter, path)

        formatters =
          case Code.string_to_quoted(file_content(igniter, path), emit_warnings: false) do
            {:ok, ast} -> ast |> configured_formatters() |> Enum.map(&{path, &1})
            {:error, _} -> []
          end

        {igniter, found ++ formatters}
      end)
    end

    defp configured_formatters(ast) do
      {_, found} =
        Macro.prewalk(ast, [], fn
          {:config, _, [:logger, :default_handler, options]} = node, found ->
            {node, formatter(options, found)}

          {:config, _, [:logger, options]} = node, found when is_list(options) ->
            if Keyword.keyword?(options) and Keyword.has_key?(options, :default_handler),
              do: {node, formatter(options[:default_handler], found)},
              else: {node, found}

          node, found ->
            {node, found}
        end)

      found
    end

    # Options the code computes, such as a variable, may name a formatter, so they count as one
    # of the project's own.
    defp formatter(options, found) when not is_list(options), do: [nil | found]

    defp formatter(options, found) do
      if Keyword.keyword?(options) and Keyword.has_key?(options, :formatter),
        do: [formatter_module(options[:formatter]) | found],
        else: found
    end

    defp formatter_module({{:__aliases__, _, parts}, _}) do
      if Enum.all?(parts, &is_atom/1), do: Module.concat(parts)
    end

    defp formatter_module(_other), do: nil

    defp application_source(igniter) do
      with app when not is_nil(app) <- Igniter.Project.Application.app_module(igniter),
           module = with({module, _} <- app, do: module),
           {:ok, {_igniter, source, _zipper}} <-
             Igniter.Project.Module.find_module(igniter, module) do
        Rewrite.Source.get(source, :content)
      else
        _ -> ""
      end
    end

    defp json_logging(igniter) do
      igniter
      |> add_deps(@logging_deps)
      |> Igniter.Project.Config.configure_new(
        "prod.exs",
        :logger,
        [:default_handler, :formatter],
        # Parsed from text: Igniter writes a quoted tuple that holds a keyword list wrongly.
        {:code,
         Sourceror.parse_string!("""
         {LoggerJSON.Formatters.Elastic,
          metadata: [:request_id, :correlation_id],
          redactors: [{LoggerJSON.Redactors.RedactKeys, #{inspect(@redacted_keys)}}]}
         """)}
      )
    end

    defp tracing(igniter, app, repo) do
      igniter
      |> add_deps(@tracing_deps)
      |> Igniter.Project.Config.configure_new(
        "config.exs",
        :opentelemetry,
        [:traces_exporter],
        :none
      )
      |> then(fn igniter ->
        if Igniter.exists?(igniter, "config/runtime.exs") do
          ehos_runtime(
            igniter,
            "config/runtime.exs",
            "OTEL_EXPORTER_OTLP_ENDPOINT",
            render("runtime_traces.exs", [])
          )
        else
          Igniter.add_warning(igniter, """
          config/runtime.exs was not found, so the application sends no traces, even where EHOS
          names a collector. Add this block to its `config_env() == :prod` section:

          #{render("runtime_traces.exs", [])}
          """)
        end
      end)
      |> instrumented(repo)
      |> sdk_temporary(app)
    end

    # Each prepended, so they end in the order given.
    defp add_deps(igniter, deps) do
      yes? = igniter.args.options[:yes]

      deps
      |> Enum.reverse()
      |> Enum.reduce(igniter, &Igniter.Project.Deps.add_dep(&2, &1, on_exists: :skip, yes?: yes?))
    end

    defp logging_notice(igniter) do
      Igniter.add_notice(igniter, """
      EHOS: the project already chose how it logs, so its logging was left as it is. For EHOS's
      console and `ehosctl logs` to show a line's level and fields, log one JSON object a line in
      production, for instance with logger_json's formatter in config/prod.exs:

          config :logger, :default_handler,
            formatter:
              {LoggerJSON.Formatters.Elastic,
               metadata: [:request_id, :correlation_id],
               redactors: [{LoggerJSON.Redactors.RedactKeys, #{inspect(@redacted_keys)}}]}
      """)
    end

    defp tracing_notice(igniter) do
      Igniter.add_notice(igniter, """
      EHOS: the project already has `opentelemetry`, so its tracing was left as it is. For EHOS
      to take its traces:

      - export them over OTLP only when OTEL_EXPORTER_OTLP_ENDPOINT is set, which EHOS sets to
        its collector's address: `traces_exporter: :none` in config/config.exs, and
        `config :opentelemetry, traces_exporter: :otlp` in config/runtime.exs when it is set;
      - take no caller's trace as a request's parent: OpentelemetryBandit.setup(public_endpoint: true),
        or the same option of the instrumentation the project serves through.
      """)
    end

    # The instrumentations attach to telemetry events before anything emits them, at the top of
    # the application's `start/2`. Bandit's takes no trace a caller sends as its parent: a
    # `traceparent` from the internet would otherwise put a trace id of the caller's choosing on
    # the application's lines.
    defp instrumented(igniter, repo) do
      prefix = repo |> Module.split() |> Enum.map(&String.to_atom(Macro.underscore(&1)))

      setup = """
      #{@tracing_marker}
      OpentelemetryBandit.setup(public_endpoint: true)
      OpentelemetryPhoenix.setup(adapter: :bandit)
      OpentelemetryEcto.setup(#{inspect(prefix)})
      """

      at_start(igniter, OpentelemetryBandit, :setup, setup)
    end

    # Whether the code calls `module.fun`: read as code, so a comment naming it counts for nothing.
    defp calls?(code, module, fun) do
      parts = module |> Module.split() |> Enum.map(&String.to_atom/1)

      quoted =
        case Code.string_to_quoted(code, emit_warnings: false) do
          {:ok, quoted} -> quoted
          {:error, _} -> nil
        end

      {_, found?} =
        Macro.prewalk(quoted, false, fn
          {{:., _, [{:__aliases__, _, ^parts}, ^fun]}, _, _} = node, _found? -> {node, true}
          node, found? -> {node, found?}
        end)

      found?
    end

    # ehos-tools#234: what a crashed process held stays out of its report, which whoever may read
    # the application's logs in EHOS reads: its state and last message inspected as `%{...}`, and a
    # filter, put first at the top of `start/2`, that leaves a stack frame its arity in place of
    # its arguments.
    defp log_redaction(igniter) do
      module = Module.concat(Igniter.Project.Module.module_name_prefix(igniter), LogRedaction)

      igniter
      |> create_module(module, "log_redaction.ex", module: module)
      |> create_test(module, "log_redaction_test.exs", module: module)
      |> Igniter.Project.Config.configure_new(
        "config.exs",
        :logger,
        [:translator_inspect_opts],
        limit: 0,
        printable_limit: 0
      )
      |> at_start(module, :install, """
      # #{inspect(module)}: a crashed process's report keeps out what it held.
      #{inspect(module)}.install()
      """)
    end

    # `code` at the top of the application's `start/2`, unless it already calls `module.fun`.
    defp at_start(igniter, module, fun, code) do
      case Igniter.Project.Application.app_module(igniter) do
        nil ->
          igniter

        app ->
          app = with {app_module, _} <- app, do: app_module

          Igniter.Project.Module.find_and_update_module!(
            igniter,
            app,
            &start_with(&1, module, fun, code)
          )
      end
    end

    defp start_with(zipper, module, fun, code) do
      with {:ok, start} <- Igniter.Code.Function.move_to_def(zipper, :start, 2),
           false <-
             start |> Sourceror.Zipper.node() |> Sourceror.to_string() |> calls?(module, fun) do
        {:ok, Igniter.Code.Common.add_code(first_expression(start), code, placement: :before)}
      else
        _ -> {:ok, zipper}
      end
    end

    defp first_expression(start) do
      case Sourceror.Zipper.node(start) do
        {:__block__, _, [_ | _]} -> Sourceror.Zipper.down(start)
        _single -> start
      end
    end

    # The SDK started `:temporary`, as its documentation advises: if it stops, the application
    # serves on without its traces, rather than the release stopping with it (eh-os FM-10). Only
    # in the release named after the application, and only when the project names no other: a
    # second release would make `mix release` ask which one.
    defp sdk_temporary(igniter, app) do
      Igniter.Project.MixProject.update(igniter, :project, [:releases], fn
        nil ->
          {:ok, {:code, quote(do: [{unquote(app), [applications: [opentelemetry: :temporary]]}])}}

        releases ->
          {:ok, sdk_temporary_in(releases, app)}
      end)
    end

    # What the release already says of the SDK stays. Options the code computes, such as
    # `[app: release_options()]`, cannot be written into, and stay as they are.
    defp sdk_temporary_in(releases, app) do
      with true <- Igniter.Code.Keyword.keyword_has_path?(releases, [app]),
           {:ok, releases} <-
             Igniter.Code.Keyword.put_in_keyword(
               releases,
               [app, :applications, :opentelemetry],
               :temporary,
               &{:ok, &1}
             ) do
        releases
      else
        _ -> releases
      end
    end

    # Phoenix 1.8 reads the endpoint's port from `PORT` in every environment. EHOS gives
    # none, and the port is the one `ehos.yaml` declares, set in config.exs.
    defp drop_port(igniter, path) do
      Igniter.update_elixir_file(igniter, path, fn zipper ->
        case Igniter.Code.Function.move_to_function_call(zipper, :config, 3, &reads_port?/1) do
          {:ok, call} ->
            {:ok, Sourceror.Zipper.remove(call)}

          :error ->
            port_warning(zipper)
        end
      end)
    end

    defp port_warning(zipper) do
      if Sourceror.to_string(Sourceror.Zipper.root(zipper)) =~ ~s|"PORT"|,
        do:
          {:warning,
           "config/runtime.exs reads `PORT`, which EHOS does not set: the endpoint " <>
             "listens on port #{@web_port}, the port `ehos.yaml` declares."},
        else: {:ok, zipper}
    end

    defp reads_port?(zipper) do
      zipper |> Sourceror.Zipper.node() |> Sourceror.to_string() =~ ~s|System.get_env("PORT"|
    end

    # A block goes in once: `markers`, variables it reads, say it is there, read as code; any one
    # of them is enough. The sign-in block's are both the variable it is keyed on and the client
    # an earlier version keyed it on, so a block the developer changed or removed, beside code of
    # their own that reads the client, is not added again.
    defp ehos_runtime(igniter, path, markers, block) do
      Igniter.update_elixir_file(igniter, path, fn zipper ->
        root = Sourceror.Zipper.root(zipper)

        if Enum.any?(List.wrap(markers), &names?(root, &1)),
          do: {:ok, zipper},
          else: in_prod_block(zipper, block)
      end)
    end

    defp in_prod_block(zipper, block) do
      zipper
      |> Igniter.Code.Common.move_to_cursor_match_in_scope([
        "if config_env() == :prod do\n  __cursor__()\nend"
      ])
      |> case do
        {:ok, zipper} ->
          {:ok,
           zipper
           |> Sourceror.Zipper.rightmost()
           |> Igniter.Code.Common.add_code(block, placement: :after)}

        :error ->
          {:warning,
           "config/runtime.exs has no `config_env() == :prod` block, so the " <>
             "application is not configured from the variables EHOS gives it:\n\n" <> block}
      end
    end

    # ehos_contract_auth 0.4.0 ends a session when EHOS ends the person's, from the limit EHOS
    # gives as `EHOS_SIGN_IN_ABSOLUTE` (eh-os D-113); without it, a session lasts twelve hours
    # whatever the installation sets. A new project's block reads it. One an earlier version
    # wrote is the developer's code by now, so the line is said rather than added.
    defp sign_in_limit(igniter, path) do
      with {:ok, source} <- Rewrite.source(igniter.rewrite, path),
           ast = source |> Rewrite.Source.get(:content) |> Sourceror.parse_string!(),
           true <-
             names?(ast, "EHOS_SIGN_IN_APPLICATIONS") and not names?(ast, "EHOS_SIGN_IN_ABSOLUTE") do
        Igniter.add_notice(igniter, """
        #{path} signs people in without `absolute_limit`, so a session lasts twelve hours
        whatever EHOS's installation sets (eh-os D-113). Add it to the `sign_in:` list there, as
        #{@auth_readme} says:

            absolute_limit: String.to_integer(System.get_env("EHOS_SIGN_IN_ABSOLUTE", "43200"))
        """)
      else
        _ -> igniter
      end
    end

    # EHOS gives `EHOS_CLIENT_ID` to a workload that reads the people (eh-os D-81) or sends mail
    # (eh-os D-140) as well as to one that signs people in, and `EHOS_SIGN_IN_APPLICATIONS` only to
    # the last. A block an earlier version wrote signs people in wherever the first is given; it
    # is the developer's code by now, so the condition is said rather than changed.
    defp sign_in_condition(igniter, path) do
      with {:ok, source} <- Rewrite.source(igniter.rewrite, path),
           zipper =
             source
             |> Rewrite.Source.get(:content)
             |> Sourceror.parse_string!()
             |> Sourceror.Zipper.zip(),
           {:ok, _call} <-
             Igniter.Code.Function.move_to_function_call(zipper, :if, 2, &signs_in_on_client?/1) do
        Igniter.add_notice(igniter, """
        #{path} signs people in wherever EHOS gives `EHOS_CLIENT_ID`, which it gives as well to
        an application that reads the people or sends mail without declaring `sign_in` in
        ehos.yaml. Such an application would start signing people in. Make the block's condition
        the variable EHOS gives only with `sign_in`:

            if ehos_sign_in_applications = System.get_env("EHOS_SIGN_IN_APPLICATIONS") do

        with `client_id: System.fetch_env!("EHOS_CLIENT_ID")` and
        `applications: Jason.decode!(ehos_sign_in_applications)` in its `sign_in:` list.
        """)
      else
        _ -> igniter
      end
    end

    # An `if` whose condition reads `EHOS_CLIENT_ID` but not `EHOS_SIGN_IN_APPLICATIONS`, and
    # which configures `sign_in:`, read as code. The whole call is read, since its body alone does
    # not parse.
    defp signs_in_on_client?(call) do
      Igniter.Code.Function.argument_matches_predicate?(call, 0, fn condition ->
        condition = Sourceror.Zipper.node(condition)
        names?(condition, "EHOS_CLIENT_ID") and not names?(condition, "EHOS_SIGN_IN_APPLICATIONS")
      end) and call |> Sourceror.Zipper.node() |> configures?(:sign_in)
    end

    # Whether the code holds the keyword `key`, as `config :ehos_contract_auth, sign_in: […]` does.
    defp configures?(ast, key) do
      {:ok, quoted} = ast |> Sourceror.to_string() |> Code.string_to_quoted(emit_warnings: false)

      {_, found?} =
        Macro.prewalk(quoted, false, fn
          {^key, _value} = node, _found? -> {node, true}
          node, found? -> {node, found?}
        end)

      found?
    end

    # Whether the code holds the string `name`, as `System.get_env("NAME")` does: read as code, so
    # a comment naming it counts for nothing.
    defp names?(ast, name) do
      {:ok, quoted} = ast |> Sourceror.to_string() |> Code.string_to_quoted(emit_warnings: false)

      {_, found?} =
        Macro.prewalk(quoted, false, fn
          ^name = node, _found? -> {node, true}
          node, found? -> {node, found?}
        end)

      found?
    end

    # The verifier's tables at version 5, which records the client of each decision and who acted
    # for its subject (ehos_contract_auth 0.22.0); version 4 renamed them from
    # `eh_os_contract_auth_*` (0.17.0). A new project's migration names it, so a later version of
    # the package adds a migration of its own, as the package prescribes. A project whose
    # migration went to an earlier version, or to whichever was current when it ran (`up()`, as
    # 0.2 wrote it), adds one for version 5.
    @verifier_version 5
    # The release that brought version 5: a verifier on a commit before it refuses that migration.
    @verifier_version_release "v0.22.0"

    # The engine's tables at version 8, which records on each command's row the client of the call
    # and who acted for its subject (ehos_contract 0.22.0). Version 7 renamed them from
    # `eh_os_contract_*` and rewrote the engine's own events and Oban's jobs to the new name
    # (ehos_contract 0.16.0). Version 6 brought the trigger that wakes the subscription runners
    # when an append commits (https://github.com/EmpoweredHouse/ehos_contract/issues/635). A new
    # project's migration names version 8, as the verifier's names its own; one that migrated
    # them before, to an earlier version or with `up()` as earlier versions wrote it, adds a
    # migration for version 8, as the package prescribes. The trigger notifies through Oban's
    # Postgres notifier on the channel of the log's schema, which is Oban's prefix here: the schema
    # EHOS gives the application in production (`runtime.exs`), and `public` in development and
    # tests.
    @engine_version 8
    # The release that brought version 8: an engine on a commit before it refuses those tables.
    @engine_version_release "v0.22.0"

    defp migrations(igniter, repo, upgrade?, engine_behind?) do
      igniter
      |> migration(
        repo,
        "add_ehos_contract",
        "EhosContract.Migrations",
        "version: #{@engine_version}",
        ""
      )
      |> then(fn igniter ->
        if engine_behind?,
          do:
            migration(
              igniter,
              repo,
              "upgrade_ehos_contract_to_v#{@engine_version}",
              "EhosContract.Migrations",
              "version: #{@engine_version}",
              "version: #{@engine_version}"
            ),
          else: igniter
      end)
      |> migration(
        repo,
        "add_ehos_contract_auth",
        "EhosContract.Auth.Migrations",
        "version: #{@verifier_version}",
        ""
      )
      |> then(fn igniter ->
        if upgrade?,
          do:
            migration(
              igniter,
              repo,
              "upgrade_ehos_contract_auth_to_v#{@verifier_version}",
              "EhosContract.Auth.Migrations",
              "version: #{@verifier_version}",
              "version: #{@verifier_version}"
            ),
          else: igniter
      end)
    end

    # A migration an earlier version wrote under the library's name before 0.16.0 is the same
    # migration: its file keeps its name (`former_library/1`).
    defp migration(igniter, repo, "add_" <> _ = name, module, up_args, down_args) do
      former = String.replace(name, "ehos_contract", "eh_os_contract")

      if Enum.any?(migration_sources(igniter, repo), fn {path, _} ->
           String.ends_with?(path, "_#{former}.exs")
         end),
         do: igniter,
         else: gen_migration(igniter, repo, name, module, up_args, down_args)
    end

    defp migration(igniter, repo, name, module, up_args, down_args),
      do: gen_migration(igniter, repo, name, module, up_args, down_args)

    defp gen_migration(igniter, repo, name, module, up_args, down_args) do
      Igniter.Libs.Ecto.gen_migration(igniter, repo, name,
        body: """
        def up, do: #{module}.up(#{up_args})

        def down, do: #{module}.down(#{down_args})
        """,
        timestamp: migration_timestamp(igniter),
        on_exists: :skip
      )
    end

    # Oban's installer runs first and generates its migration in the same second, and
    # Ecto refuses two migrations with one version. The engine's jobs run on Oban's
    # tables, so its migration goes strictly after the newest one there is.
    defp migration_timestamp(igniter) do
      latest =
        igniter
        |> Igniter.include_glob("priv/*/migrations/*.exs")
        |> Map.fetch!(:rewrite)
        |> Enum.map(&Rewrite.Source.get(&1, :path))
        |> Enum.flat_map(&migration_version/1)
        |> Enum.max(NaiveDateTime, fn -> nil end)

      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      if latest && NaiveDateTime.compare(latest, now) != :lt do
        latest |> NaiveDateTime.add(1) |> Calendar.strftime("%Y%m%d%H%M%S")
      else
        Calendar.strftime(now, "%Y%m%d%H%M%S")
      end
    end

    defp migration_version(path) do
      with <<y::binary-4, mo::binary-2, d::binary-2, h::binary-2, mi::binary-2, s::binary-2, "_",
             _::binary>> <- Path.basename(path),
           {:ok, version} <- NaiveDateTime.from_iso8601("#{y}-#{mo}-#{d}T#{h}:#{mi}:#{s}") do
        [version]
      else
        _ -> []
      end
    end

    # The engine puts the jobs of an effect delivered `:at_least_once` and of a process
    # manager's timer in Oban's queue `:events`, and Oban's installer writes
    # `queues: [default: 10]` alone: without `:events`, those jobs wait in their table and
    # never run (ehos_contract's getting-started.md). The queue joins the list of queues of
    # the one `config <app>, Oban, ...` call config.exs makes, at the top of the file, as Oban's
    # installer writes it, and a limit the developer gave it stays. Any other layout is the
    # developer's, and is left as it is, with what to add: no queues, or one not written
    # `name: limit`, or Oban configured by more than one call, as a tuple or in a block, where
    # the installer cannot tell which queues apply. Only config.exs is read: a `queues:` in
    # another file is the developer's.
    defp oban_events_queue(igniter, app) do
      {igniter, calls, top_level} = oban_config_calls(igniter, app)
      one_call? = calls == [:keyword] and top_level == [:keyword]

      cond do
        one_call? and
            Igniter.Project.Config.configures_key?(igniter, "config.exs", app, [Oban, :queues]) ->
          Igniter.Project.Config.configure(
            igniter,
            "config.exs",
            app,
            [Oban, :queues],
            [events: @events_queue_limit],
            updater: &events_queue(&1, app)
          )
          |> events_queue_test(app)

        one_call? ->
          Igniter.add_warning(igniter, events_queue_warning(app, :queues))

        calls != [] ->
          Igniter.add_warning(igniter, events_queue_warning(app, :layout))

        Igniter.Project.Deps.has_dep?(igniter, :oban) ->
          Igniter.add_warning(igniter, events_queue_warning(app, :none))

        true ->
          igniter
      end
    end

    # The test that holds the queue in config.exs's one call that configures Oban, which
    # `EhosContract.Testing.drain/1` hides from every other test, since it runs the queue
    # itself (#424). Written once, where that call gives the queue, in a project made before too:
    # elsewhere the installer has said why and what to add, and a test would fail for it. Like
    # test/callback_docs_test.exs, a run after the developer removed it writes it again.
    defp events_queue_test(igniter, app) do
      if Igniter.Project.Config.configures_key?(igniter, "config.exs", app, [
           Oban,
           :queues,
           :events
         ]),
         do:
           write_template(igniter, "events_queue_test.exs", "test/events_queue_test.exs",
             app: app
           ),
         else: igniter
    end

    # The calls in config.exs that configure Oban for the application, read as code: `:keyword`
    # for `config <app>, Oban, ...`, `:tuple` for `config <app>, [{Oban, ...}]`. The first list
    # holds those anywhere in the file, the second those at its top. A file that does not parse
    # counts as two calls, so nothing is added to it.
    defp oban_config_calls(igniter, app) do
      path = "config/config.exs"

      with true <- Igniter.exists?(igniter, path),
           igniter = Igniter.include_existing_file(igniter, path),
           {:ok, ast} <- Code.string_to_quoted(file_content(igniter, path), emit_warnings: false) do
        {_, calls} = Macro.prewalk(ast, [], &oban_config_call(&1, &2, app))

        top_level =
          Enum.flat_map(top_level_forms(ast), &(&1 |> oban_config_call([], app) |> elem(1)))

        {igniter, calls, top_level}
      else
        false -> {igniter, [], []}
        {:error, _} -> {Igniter.include_existing_file(igniter, path), [:keyword, :keyword], []}
      end
    end

    defp top_level_forms({:__block__, _, forms}), do: forms
    defp top_level_forms(form), do: [form]

    # `Oban` as an alias, or as the atom `:"Elixir.Oban"` names.
    defp oban_config_call({:config, _, [app, {:__aliases__, _, [:Oban]}, _]} = node, calls, app),
      do: {node, [:keyword | calls]}

    defp oban_config_call({:config, _, [app, Oban, _]} = node, calls, app),
      do: {node, [:keyword | calls]}

    defp oban_config_call({:config, _, [app, options]} = node, calls, app) when is_list(options),
      do: {node, for({module, _} <- options, oban?(module), do: :tuple) ++ calls}

    defp oban_config_call(node, calls, _app), do: {node, calls}

    defp oban?({:__aliases__, _, [:Oban]}), do: true
    defp oban?(Oban), do: true
    defp oban?(_), do: false

    defp events_queue(zipper, app) do
      if literal_queues?(zipper),
        do: Igniter.Code.Keyword.set_keyword_key(zipper, :events, @events_queue_limit),
        else: {:warning, events_queue_warning(app, :queues)}
    end

    # A list with a queue in it, each written `name: limit`, as Oban's installer writes it. A
    # queue named by an expression, or a list built some other way, is the developer's.
    defp literal_queues?(zipper) do
      case zipper
           |> Igniter.Code.Common.maybe_move_to_single_child_block()
           |> Sourceror.Zipper.node() do
        [_ | _] = queues ->
          Enum.all?(queues, &match?({{:__block__, _, [name]}, _} when is_atom(name), &1))

        _ ->
          false
      end
    end

    defp events_queue_warning(app, reason) do
      events_queue_reason(app, reason) <>
        """
        If no configuration that applies runs the queue `:events`, the jobs of effects delivered
        `:at_least_once` and of process managers' timers never run: have Oban run it, as
        `events: #{@events_queue_limit}` among its queues.
        """
    end

    defp events_queue_reason(app, :queues) do
      """
      The engine's queue `:events` was not added to Oban's configuration: the call
      `config #{inspect(app)}, Oban`
      in config/config.exs has no list of queues each written `name: limit`.
      """
    end

    defp events_queue_reason(_app, :layout) do
      """
      The engine's queue `:events` was not added to Oban's configuration: config/config.exs
      configures Oban in more than one call, as a tuple or in a block, so the installer cannot
      tell which queues apply.
      """
    end

    defp events_queue_reason(_app, :none) do
      """
      The engine's queue `:events` was not added to Oban's configuration: config/config.exs does
      not configure Oban.
      """
    end

    # Oban's migration names `public` in every statement unless given a prefix, and its
    # installer takes none. EHOS gives the application a schema of its own, which its owner
    # may use but not create (eh-os D-54), so the migration puts Oban's tables where Oban's
    # configuration will look for them.
    defp oban_prefix(igniter, app) do
      igniter = Igniter.include_glob(igniter, "priv/*/migrations/*_add_oban.exs")

      igniter.rewrite
      |> Enum.map(&Rewrite.Source.get(&1, :path))
      |> Enum.filter(&String.ends_with?(&1, "_add_oban.exs"))
      |> Enum.reduce(igniter, &prefix_oban_migration(&2, &1, app))
    end

    defp prefix_oban_migration(igniter, path, app) do
      content = igniter.rewrite |> Rewrite.source!(path) |> Rewrite.Source.get(:content)

      cond do
        content =~ "oban_prefix" ->
          igniter

        content =~ "Oban.Migration.up()" and content =~ "Oban.Migration.down(version: 1)" ->
          Igniter.update_file(igniter, path, fn source ->
            Rewrite.Source.update(source, :content, &with_oban_prefix(&1, app))
          end)

        true ->
          Igniter.add_warning(igniter, """
          #{path} is not the migration Oban's installer writes, so it was left alone. Oban's
          tables must go in the schema EHOS gives the application: pass
          `prefix: Application.fetch_env!(#{inspect(app)}, Oban)[:prefix] || "public"` and
          `create_schema: false` to `Oban.Migration.up/1` and `down/1`.
          """)
      end
    end

    defp with_oban_prefix(content, app) do
      content
      |> String.replace(
        "Oban.Migration.up()",
        "Oban.Migration.up(prefix: oban_prefix(), create_schema: false)"
      )
      |> String.replace(
        "Oban.Migration.down(version: 1)",
        "Oban.Migration.down(prefix: oban_prefix(), version: 1)"
      )
      |> String.replace(~r/\nend\s*\z/, """


        # Where Oban's configuration looks for its tables: the schema EHOS gives the
        # application, which exists already and which its owner may not create.
        defp oban_prefix, do: Application.fetch_env!(#{inspect(app)}, Oban)[:prefix] || "public"
      end
      """)
    end

    # The workflow as each earlier version wrote it, by SHA-256: one for each file in
    # test/fixtures/ci_workflows/, which is named by the first version that wrote it. The template
    # takes no assigns, so a version wrote the same bytes into every project. A change to
    # `ci.yml.eex` adds the hash of the workflow the last release wrote here, and that file to
    # test/fixtures/ci_workflows/; after an `ehosctl` release, `ehosctl-pin.yml` does it (T-51).
    @earlier_ci_workflows [
      "4c1a95dfe62e3d2f429b260416d4b4e2b3266de0281ee351bf514f04c6320743",
      "0f26900d5726a2c9510365b943ac4246e57b81d80ac57dd434901bcd47733c61",
      "a337aee941927815d00b6ec4ab5a9e9b2420c4ecf9f16e850eaa4bbce2c8c96b",
      "e6f929d1710235d21f2bed3e3ff9a23cdd0a5dec1dc91b8d3eacc7359d16cad9",
      "c29bbb2630ad1b77dc173d1474b85bb014fe7ea6d0e69b0d5132120c4291d7e0",
      "6c1b9402a89d7b42a210d86ecb56cea0878d00592c48de74e4bce002bb63c3e5",
      "74bf8da3f096b1568ba559a25b8cd437158242b6b8f5edf843ee1049469fba9c",
      "766daa369320dcefd1224c37a85c87db2ec1b44aa5ec34899c0ec3bb1125c6c2",
      "a871cae57fa84413671b92939b58dc39344ba36c52f5c7028ef2a29b6d6162f2",
      "22c63221a445ed24f87bdf0bda35d0776d9297f073a221bf8da6984689d2e8e6",
      "ffba821598256b9b22d90a2810dfa14533a577246cb50a5ec97f5b138ec4d015",
      "4f41977ec707ace0c5dda8c0caa3b91caf028c05c44dddcdb64d4eca2fc5f0f2",
      "ce9d57c85b5d5c6869ac92053559419134e101911a76f09e89fa6ca9e6325125",
      "74f5aa3a3a11f825d49823fa7a094e894635b4a41f9cdff6a4e1f0d376bf1407",
      "7ff5c3b9360d8b9b91c8db7003524dabe4caf07d16adb9d42961b20c8249130a",
      "3a57f0a5d0f8c904a8f8648362a7ba8b8b69527f3fe6c0b8a48f123b3e8ed30f",
      "72e66c49f3fd4c3a74d3f39962b8d93ab2f9318360e37badda0e432797493cab",
      "b6959cd51e9b07be701c20b478ed9fa853010618d99fa3a87c1bcab6a71391d7",
      "aab4f77d7f33fde7ec18b5d15fa8c5010f14c81acf0bfe548e205712362a0674",
      "930a73414d5dc44500fef7d2e44526da5b52cadf79b0acf679a8e5b13492ccc7",
      "86a7a8f65ede9d7f219badb080ff2ec289ff5cc1bc82c989ab6f9a9b1a24e5cf",
      "f6694fac193931578c5179bd36ab72a662c6d59645330467512f726c20fc34c1",
      "be51a8e71b18dac77487f0aae081e7ec089de943aa10b5584ad500333b043fc5",
      "5437597fcdbdb96d546967f9eecae5609b905fe43281826bba872d7f9f08e912",
      "75050d06b9613c5d62fcbb28aabb90cd8b9e56f130f7ecca5a8f01783fe7c776",
      "9be6f413b92806f01b94afa7345a4a6f923bb9bb3fec2d098048222a9dbb507a",
      "68cf90ef981db97d0ea5f83e4ff935c19c5925c9132c504d703ba6fc2b9de761",
      "c137d8f4ea845a583d03e25ef274e9d9fb33bed3d0d6f44a073229265f9afbb0",
      "4925f4e569b6a8b889e80f92d7a8eea909db58c35a3498d3c9a217f53bc6b095",
      "5934644d52af48cb95bb3b27515ba696a7aca20a94587ca87b328e6775ac42fc",
      "3db71b1d1746e2092fedda4bf7da07d257426cca8cd191bbeafd97a20fdb879c",
      "98259dd8daf29a60da4ecca2e1c049f959bed594eae2b617a41ff48cdccfa94e",
      "932a2e9667dce8c614a1e121481c9d8acf3f5428eaf025bec9e8b42d96c89716",
      "f2c7ff18ff7ae0e51abf37e59f83aea6d218b3adecb217f855b38770bacfd549",
      "5464e8311c960d6bdf0b5f58fea78ebb201f128a0f8ba51a97a70aa9d4fa63b6",
      "93dd9d4f4d1cfc3ad9ad6f30575aab77ebe92095b3845e5b933340b0501f4a61",
      "b956c46481310774e1b8ab365055f89132ebe0ed76ba0891dc3872451aebba37",
      "d871e08980b4a6c9c6aae5b60243a850bbf800147584e4e86e7411f76aef0180"
    ]

    # The review workflow likewise: a change to `review.yml.eex` adds the hash of the one the last
    # release wrote here, and that file to test/fixtures/review_workflows/.
    @earlier_review_workflows [
      "17e9c7792eb41807a3c1d727b566a95c007de4eaa5d2659f487fbce0d0820899",
      "ac9ca777205789565f70419241fa439c3ffa8ed7d3ac99eac84674f75f61c1f3",
      "bb7533f5f8965eabe5b502c9297699faec1865f4c1bfcb9b65a921abcdc5c8a2",
      "b6a32e12096e9a8763b9deb711a4ed1657f52d608f4265872eb3368433fe8f08"
    ]

    defp ci_workflow(igniter), do: workflow(igniter, "ci.yml", @earlier_ci_workflows)

    defp review_workflow(igniter), do: workflow(igniter, "review.yml", @earlier_review_workflows)

    @review_workflow_secrets_notice """
    .github/workflows/review.yml is the project's own, and still reads ehos_contract and
    ehos-tools with a token of the GitHub App that the secrets EHOS_CI_APP_ID and
    EHOS_CI_APP_PRIVATE_KEY name. Both repositories are public now. Remove its step "Check
    the App's secrets are set", its step `private-deps`, and the `env` of its step
    `mix deps.get`. When no workflow of the repository names the two secrets, delete them.
    """

    @replaced_review_workflow_secrets_notice """
    .github/workflows/review.yml no longer reads the secrets EHOS_CI_APP_ID and
    EHOS_CI_APP_PRIVATE_KEY of a GitHub App: ehos_contract and ehos-tools are public. When no
    workflow of the repository names the two secrets, delete them.
    """

    # The review workflow an earlier version wrote read ehos_contract and ehos-tools with a token
    # of the GitHub App they needed while they were private. It runs before `review_workflow/1`,
    # which replaces one still as that version wrote it: then the App's secrets are what is left
    # to remove. One the developer changed, or a linked one, stays, so the notice says what to
    # remove from it first.
    defp review_workflow_secrets(igniter) do
      path = ".github/workflows/review.yml"
      igniter = Igniter.include_existing_file(igniter, path)
      content = file_content(igniter, path)

      cond do
        not String.contains?(content, "EHOS_CI_APP_ID") ->
          igniter

        sha256(content) in @earlier_review_workflows and not linked?(path) ->
          Igniter.add_notice(igniter, @replaced_review_workflow_secrets_notice)

        true ->
          Igniter.add_notice(igniter, @review_workflow_secrets_notice)
      end
    end

    # A workflow is the developer's once they change it. One that is still, byte for byte,
    # what an earlier version wrote was never changed, so it is replaced by this version's
    # (T-02); 0.2's CI read ehos_contract alone and checked the lock against half its
    # dependencies (ehos-tools#38). One the developer changed is left, with the diff to this
    # version's.
    defp workflow(igniter, name, earlier) do
      path = ".github/workflows/#{name}"
      workflow = render(name, [])
      igniter = Igniter.include_existing_file(igniter, path)
      content = file_content(igniter, path)

      cond do
        not Igniter.exists?(igniter, path) and linked?(path) ->
          unwritten_linked(igniter, path)

        not Igniter.exists?(igniter, path) ->
          Igniter.create_new_file(igniter, path, workflow)

        content == workflow ->
          igniter

        sha256(content) in earlier and linked?(path) ->
          left_linked(igniter, path, "an earlier version of ehos_app")

        sha256(content) in earlier ->
          Igniter.update_file(igniter, path, &Rewrite.Source.update(&1, :content, workflow))

        # `TextDiff` comes with Igniter, through Rewrite, and Igniter prints its own diffs with it.
        true ->
          Igniter.add_notice(igniter, """
          #{path} is not what any version of ehos_app wrote, so it is the project's own and
          was left as it is. This is how it differs from what this version writes (- yours,
          + this version's); take what applies:

          #{TextDiff.format(content, workflow, color: false, line_numbers: false)}
          """)
      end
    end

    defp sha256(content), do: :sha256 |> :crypto.hash(content) |> Base.encode16(case: :lower)

    # A file reached through a symbolic link, the file itself or a directory above it, is not the
    # project's alone: Igniter reads and writes through the link (`File.write/2` follows it), so
    # replacing it would change a file of another checkout, and creating it, where the link points
    # to nothing or to a directory without it, would add one there. A file the installer replaces
    # because it is still what a generator wrote, or creates, is left as it is when linked, with
    # a notice; a second run leaves it too. A link to nothing reads as no file to Igniter, which
    # follows it, and as a link to `File.lstat/1`.
    defp linked?(path),
      do: match?({:ok, %{type: :symlink}}, File.lstat(path)) or through_link?(path)

    defp left_linked(igniter, path, written_by) do
      Igniter.add_notice(igniter, """
      #{path} is still as #{written_by} wrote it, but it is reached through a
      symbolic link, so the installer did not replace it: the file the link points to can be
      another checkout's. To take this version's file, replace the link with a copy of what it
      points to, then run `mix ehos_app.install` again.
      """)
    end

    defp unwritten_linked(igniter, path) do
      Igniter.add_notice(igniter, """
      #{path} was not written: it is reached through a symbolic link, so the file would be
      written where the link points, which can be another checkout. To have this version's
      file, remove a link at the file, or replace a linked directory above it with a directory
      of the project's own, then run `mix ehos_app.install` again.
      """)
    end

    # `.tool-versions` rather than `mise.toml`: mise reads both, asdf only this one, and
    # a pin a developer's version manager ignores is not a pin.
    defp tool_versions(igniter) do
      case Toolchain.current() do
        {:ok, toolchain} ->
          write_template(igniter, "tool-versions", ".tool-versions", toolchain)

        :error ->
          Igniter.add_warning(igniter, """
          .tool-versions was not written: the full Erlang version of the running
          installation could not be read. Add it by hand, naming the Erlang and Elixir
          versions the project should use.
          """)
      end
    end

    # A task, not a patch: the release and the Dockerfile stay whatever the project's own
    # Phoenix version generates, which is what `fly launch` relies on as well. Only when
    # there is no Dockerfile yet: `phx.gen.release` would otherwise offer to overwrite one
    # the developer has since changed, and a second run of this installer must change
    # nothing. The Dockerfile it writes is then given the build secret and Tailwind's fetch
    # by a second task, since it does not exist until the first has run.
    defp release(igniter) do
      if Igniter.exists?(igniter, "Dockerfile") do
        Igniter.compose_task(igniter, "ehos_app.dockerfile")
      else
        igniter
        |> Igniter.add_task("phx.gen.release", ["--docker"])
        |> Igniter.add_task("ehos_app.dockerfile", ["--yes"])
      end
    end

    # ehos_contract 0.7.0's `ehos_contract.lock` records every event's fields, and
    # `mix ehos_contract.schema --check` fails on a change old rows would not read
    # (ehos-tools#274). The lock is worth something only when it is recorded before any event
    # changes, and `--check` fails while there is none, so a new project's is recorded by the engine
    # once the files are written, rather than by its first `mix precommit`. A project that had the
    # engine before this run, one an earlier version made or one that added it by hand, is told to
    # record it instead: the task compiles the project, whose contracts may not compile on this
    # engine yet, and a task that fails ends the run before Igniter prints its notices. So the
    # task records only contracts this run wrote. A lock already there is the project's, and is
    # never recorded over. The engine refuses to record a project with no contract, which then
    # gets neither until a run finds one.
    defp schema_lock(igniter, earlier?) do
      if Igniter.exists?(igniter, @schema_lock) or @schema_lock in Map.values(igniter.moves) do
        add_schema_check(igniter)
      else
        case contracts?(igniter) do
          {igniter, false} ->
            Igniter.add_notice(igniter, """
            No module under lib/ uses EhosContract.Contract, so the project keeps no
            ehos_contract.lock, and `mix precommit` does not run
            `mix ehos_contract.schema --check`. Once it has a contract, before any of its events
            changes, run `mix ehos_contract.schema`, commit ehos_contract.lock, and run the
            installer again: it adds the check.
            """)

          {igniter, true} when earlier? ->
            igniter
            |> add_schema_check()
            |> Igniter.add_notice("""
            ehos_contract.lock records every event's fields, and `mix precommit` now runs
            `mix ehos_contract.schema --check`, which fails until the project has one. Once the
            project compiles, run `mix ehos_contract.schema` and commit ehos_contract.lock,
            before any event changes.
            """)

          {igniter, true} ->
            igniter
            |> add_schema_check()
            |> Igniter.add_task("ehos_contract.schema")
        end
      end
    end

    # Whether a module under `lib/` uses `EhosContract.Contract`: the contracts the engine finds
    # in every environment, since `test/support` is compiled in the test one alone. `glob` narrows
    # where it looks, for a run that asks before it has read the project's other files.
    defp contracts?(igniter, glob \\ "lib/**/*.ex") do
      igniter = Igniter.include_glob(igniter, glob)
      pattern = glob |> GlobEx.compile!()

      found? =
        igniter.rewrite
        |> Rewrite.sources()
        |> Enum.filter(&GlobEx.match?(pattern, Rewrite.Source.get(&1, :path)))
        |> Enum.any?(&defines_contract?/1)

      {igniter, found?}
    end

    defp defines_contract?(source) do
      source
      |> Rewrite.Source.get(:quoted)
      |> Sourceror.Zipper.zip()
      |> Sourceror.Zipper.traverse_while(false, fn zipper, false ->
        if contract?(zipper), do: {:halt, zipper, true}, else: {:cont, zipper, false}
      end)
      |> elem(1)
    end

    defp contract?(zipper) do
      with {:defmodule, _, [_, _]} <- zipper.node,
           {:ok, body} <- Igniter.Code.Common.move_to_do_block(zipper),
           {:ok, _use} <- Igniter.Code.Module.move_to_use(body, EhosContract.Contract) do
        true
      else
        _ -> false
      end
    end

    defp add_schema_check(igniter) do
      Igniter.Project.TaskAliases.add_alias(igniter, :precommit, "ehos_contract.schema --check",
        if_exists: :append
      )
    end

    # Where `config/test.exs` names the clock of ehos_contract's drain (`drain_clock/3`).
    @drain_clock [EhosContract.Testing, :now]

    # `mix format` leaves a contract without parentheses once `.formatter.exs` imports the words
    # ehos_contract exports (ehos-tools#1931). The list is read evaluated, so a project that
    # names the library in any form is left as it is. No other package of EHOS's that a project
    # gets exports a rule.
    defp contract_formatter(igniter, generated?) do
      igniter = Igniter.include_existing_file(igniter, ".formatter.exs")

      cond do
        # The developer removed it, so it is not brought back.
        not Igniter.exists?(igniter, ".formatter.exs") -> contract_words(igniter)
        :ehos_contract in imported_deps(igniter) -> contract_words(igniter)
        true -> igniter |> import_contract() |> contract_words_imported(generated?)
      end
    end

    # Igniter formats every file it has read when it changes `.formatter.exs`, the developer's
    # included, and that one also when it adds nothing to it. So only its warnings are taken from
    # what it answers, and the file when the import is in it.
    defp import_contract(igniter) do
      imported = Igniter.Project.Formatter.import_dep(igniter, :ehos_contract)
      igniter = %{igniter | warnings: imported.warnings}

      if :ehos_contract in imported_deps(imported) do
        formatter = Rewrite.source!(imported.rewrite, ".formatter.exs")
        %{igniter | rewrite: Rewrite.update!(igniter.rewrite, formatter)}
      else
        igniter
      end
    end

    # Igniter adds to a literal list alone. On any other form it leaves the file as it is and warns
    # to add the entry by hand, and the project's `mix format` still adds the parentheses.
    defp contract_words_imported(igniter, generated?) do
      if :ehos_contract in imported_deps(igniter),
        do: igniter |> contract_words() |> contract_formatter_notice(generated?),
        else: igniter
    end

    # Evaluated as Mix evaluates it, and as Igniter does for each run. Not through
    # `Rewrite.DotFormatter.read/2`, which answers an error while a plugin the file names is not
    # compiled.
    defp imported_deps(igniter) do
      {options, _binding} = igniter |> file_content(".formatter.exs") |> Code.eval_string()
      if Keyword.keyword?(options), do: List.wrap(options[:import_deps]), else: []
    end

    defp contract_words(igniter) do
      dot_formatter = Rewrite.dot_formatter(igniter.rewrite)
      words = Enum.uniq(List.wrap(dot_formatter.locals_without_parens) ++ @contract_words)

      rewrite =
        Rewrite.dot_formatter(igniter.rewrite, %{dot_formatter | locals_without_parens: words})

      %{igniter | rewrite: rewrite}
    end

    defp contract_formatter_notice(igniter, false), do: igniter

    defp contract_formatter_notice(igniter, true) do
      Igniter.add_notice(igniter, """
      mix format no longer adds parentheses to the words of a contract, such as command and event:
      .formatter.exs now has :ehos_contract in import_deps. It keeps the parentheses it added
      before. To write a contract as ehos_contract's docs do, remove them by hand.
      """)
    end

    # The agent harness. A seed is written once and then the developer's; a managed section,
    # between two markers, is rewritten by every run, so what EHOS requires reaches an
    # application through an upgrade.
    defp harness(igniter, app, web, example?) do
      {igniter, moved?} = move_phoenix_rules(igniter)
      phoenix_rules? = Igniter.exists?(igniter, "docs/phoenix.md")
      {igniter, design_system, _content} = design_system_state(igniter)
      # What the sections say of the access page follows the page, which a project keeps or
      # removes, and which only a project whose home page was Phoenix's was given.
      {access_page?, igniter} =
        Igniter.Project.Module.module_exists(igniter, Module.concat(web, AccessController))

      {entry_page?, igniter} = entry_page?(igniter, web, example?)

      assigns = [
        app: app,
        module: inspect(Igniter.Project.Module.module_name_prefix(igniter)),
        web: inspect(web),
        # A managed section is rendered on every run, and a seed again on an upgrade, and a later
        # run has no `--example`: what they say of the example follows its contract and its
        # test, which a project keeps or removes.
        example: example?(igniter, example?),
        example_api_test: example_api_test(igniter, web, example?),
        phoenix_rules: phoenix_rules?,
        contract_docs: @contract_docs,
        contract_dir: Path.dirname(@contract_docs),
        auth_readme: @auth_readme,
        ehos_app_readme: @ehos_app_readme,
        design_system: @design_system,
        design_system_declined: design_system == :declined,
        # `:absent` once the installer has run: `app.css` had no Tailwind import to put it after.
        design_system_imported: design_system == :installed,
        # A project that declined it may have removed the dependency too.
        design_system_dep: Igniter.Project.Deps.has_dep?(igniter, :ehos_design),
        # The README names a LICENSE only where there is one: the installer writes it in a new
        # project alone, and a project may have its own, under any terms.
        license: Igniter.exists?(igniter, "LICENSE"),
        web_port: @web_port,
        health_port: @health_port,
        compose_database: compose_database?(igniter),
        database_port: @database_port,
        ehos_name: ehos_name(app),
        seed: Igniter.Project.Module.module_name(igniter, "Seed"),
        access_page: access_page?,
        # The development sign-in, where config/dev.exs has its switch, on or off: a project kept
        # on a commit of ehos_contract_auth of its own was not given it.
        development:
          Igniter.Project.Config.configures_key?(
            igniter,
            "dev.exs",
            :ehos_contract_auth,
            :development
          ),
        entry_page: entry_page?,
        # What the docs name of the test tools, where the project has them as the template
        # wrote them: an earlier project gets none of the three.
        clock: mocks_declare_clock?(igniter),
        # What TESTING.md says of the drain's clock follows config/test.exs, which a project on
        # a commit of ehos_contract of its own is not given.
        drain_clock: drain_clock_named?(igniter),
        credo: Igniter.Project.Deps.has_dep?(igniter, :credo),
        conventions: Igniter.exists?(igniter, "test/conventions_test.exs"),
        # A test an earlier version wrote holds the rule on tables alone.
        flow: conventions_list?(igniter, :older_flow),
        strict: strict_credo?(igniter),
        callback_docs: Igniter.exists?(igniter, "test/callback_docs_test.exs"),
        events_queue: Igniter.exists?(igniter, "test/events_queue_test.exs"),
        boundary: Igniter.Project.Deps.has_dep?(igniter, :boundary)
      ]

      igniter
      |> managed("AGENTS.md", "agents", "agents.md", assigns,
        generated?: &(moved? and phoenix?(&1)),
        seed_section_alone?: true
      )
      |> phoenix_rules_notice(app)
      |> where_to_read_notices()
      |> write_rendered("CLAUDE.md", "@AGENTS.md\n")
      |> managed("lib/#{app}/contracts/AGENTS.md", "contracts", "contracts_agents.md", assigns)
      |> write_rendered("lib/#{app}/contracts/CLAUDE.md", "@AGENTS.md\n")
      |> managed("lib/#{app}_web/AGENTS.md", "web", "web_agents.md", assigns)
      |> write_rendered("lib/#{app}_web/CLAUDE.md", "@AGENTS.md\n")
      |> managed("VISION.md", "vision", "vision.md", assigns)
      |> managed("README.md", "readme", "readme.md", assigns, generated?: &phoenix_readme?/1)
      |> managed_on_top("ARCHITECTURE.md", "architecture", assigns)
      |> managed_on_top("TESTING.md", "testing", assigns)
      |> managed("DEVELOPMENT.md", "development", "development.md", assigns)
      |> managed("docs/elixir.md", "elixir", "elixir.md", assigns)
      |> managed("docs/planning.md", "planning", "planning.md", assigns)
      |> pull_request_template()
      |> review_workflow_secrets()
      |> review_workflow()
      |> copy_file("priv/templates/ehos_app.install/coderabbit.yaml", ".coderabbit.yaml")
      |> copy_file(
        "priv/templates/ehos_app.install/platform_issues.md",
        "docs/platform-issues.md"
      )
      |> platform_issues_retro()
      # A module of its own name, so that Igniter's module location keeps it at the root of test/.
      |> write_template("harness_test.exs", "test/harness_test.exs", module: HarnessTest)
      |> retire_skills()
      |> claude_settings()
      |> codex_settings()
      |> ignore_plans()
    end

    # The pull request template as earlier versions wrote it, by SHA-256: 0.3.0 to 0.14.0, then
    # 0.15.0 to 0.21.0, then 0.22.0 to 0.27.0, then 0.28.0 to 0.46.0, then 0.47.0 to 0.52.0. It
    # takes no assigns, so every project got the same bytes. Since 0.28.0 it is the one every EHOS
    # repository shares, a copy of the `pull-request` skill's (ehos-tools#763).
    @earlier_pull_request_templates [
      "76b40653afb893f7db4876c5f8c224e8d03852c83b3a6fb73e6a7074f7793f8b",
      "6018270c7658e8aca944491e981079c9f490d510449153144ddb0ddb4dc94531",
      "f1cd8d75b856f64fc4c50ff9ccdebb7ae9029afe6d76c5f2206ff9878bf3d39a",
      "911e4173819c441bfaf8b09b7ccd72a1e33f3165bbed1a311346acf8a891b636",
      "ec0875b63c4c0ee5ab99502b1f5a9b2b45f99b129bb7de0deece9cdd0a1e5fbf"
    ]

    # The template is the developer's once they change it. One still as an earlier version wrote
    # it is replaced, so that it has the `## Review` section the `review` workflow asks for; one
    # the developer changed that has none is left, with a notice.
    defp pull_request_template(igniter) do
      path = ".github/pull_request_template.md"
      template = render("pull_request_template.md", [])
      igniter = Igniter.include_existing_file(igniter, path)
      content = file_content(igniter, path)

      cond do
        not Igniter.exists?(igniter, path) and linked?(path) ->
          unwritten_linked(igniter, path)

        not Igniter.exists?(igniter, path) ->
          Igniter.create_new_file(igniter, path, template)

        sha256(content) in @earlier_pull_request_templates and linked?(path) ->
          left_linked(igniter, path, "an earlier version of ehos_app")

        sha256(content) in @earlier_pull_request_templates ->
          Igniter.update_file(igniter, path, &Rewrite.Source.update(&1, :content, template))

        # Read as the workflow reads a description: a heading in a comment is not the section.
        not EhosApp.Review.review_section?(content) ->
          Igniter.add_notice(igniter, """
          #{path} is the project's own, and has no `## Review` section. The review workflow,
          .github/workflows/review.yml, fails a pull request whose description has none, so add
          one at its end, after every other section:

          ## Review

          <!-- What each of the two reviews of the pre-pr-review skill found, with the skills each invoked,
          and what became of each finding: fixed, no change needed (why), or a follow-up issue. Or that the
          change is documentation alone. CI's `review section` check fails while this section is empty.
          In a public repository, a defect that may be a security one is not written here, or in an issue,
          until its fix is released: report it privately to the repository that owns it. An assistant sends
          that report only on the user's go. A defect that only this change had, and that it no longer has,
          is written here as usual. -->
          """)

        true ->
          igniter
      end
    end

    # The line of Phoenix's rules that calls an append a prepend: `at: -1` is the default of
    # `stream/4`, which appends, and `at: 0` prepends (ehos-tools#1930).
    @phoenix_prepend "prepend to stream - `stream(socket, :messages, [new_msg], at: -1)`"
    @prepend "prepend to stream - `stream(socket, :messages, [new_msg], at: 0)`"

    # Phoenix 1.8 writes its rules for agents into `AGENTS.md`, about 450 lines of them. They
    # move to `docs/phoenix.md` as Phoenix wrote them but for the line above, so that the root
    # file stays short and points to them. An earlier version moved that line too, so a file that
    # is there is corrected while it has it. Returns whether the rules were moved.
    defp move_phoenix_rules(igniter) do
      igniter = Igniter.include_existing_file(igniter, "AGENTS.md")

      with false <- Igniter.exists?(igniter, "docs/phoenix.md"),
           {:ok, source} <- Rewrite.source(igniter.rewrite, "AGENTS.md"),
           content = Rewrite.Source.get(source, :content),
           true <- phoenix?(content) do
        {Igniter.create_new_file(igniter, "docs/phoenix.md", with_prepend(content)), true}
      else
        _ -> {correct_prepend(igniter), false}
      end
    end

    defp correct_prepend(igniter) do
      path = "docs/phoenix.md"
      igniter = Igniter.include_existing_file(igniter, path)

      case {file_content(igniter, path) =~ @phoenix_prepend, linked?(path)} do
        {false, _linked?} ->
          igniter

        {true, false} ->
          Igniter.update_file(igniter, path, fn source ->
            Rewrite.Source.update(source, :content, &with_prepend/1)
          end)

        {true, true} ->
          Igniter.add_notice(igniter, """
          #{path} calls `stream(…, at: -1)` a prepend, and it appends. The file is reached through a
          symbolic link, so the installer did not change it: write `at: 0` on that line of the file
          the link points to.
          """)
      end
    end

    defp with_prepend(content), do: String.replace(content, @phoenix_prepend, @prepend)

    # A project from ehos_app 0.2 has the EHOS section on top of Phoenix's rules, and the rest
    # of that file may be the developer's by now, so the rules are left where they are.
    defp phoenix_rules_notice(igniter, app) do
      with {:ok, source} <- Rewrite.source(igniter.rewrite, "AGENTS.md"),
           content = Rewrite.Source.get(source, :content),
           true <-
             content =~ "<!-- ehos_app:agents -->" and content =~ "<!-- usage-rules-start -->",
           false <- Igniter.exists?(igniter, "docs/phoenix.md") do
        Igniter.add_notice(igniter, """
        AGENTS.md still holds the rules Phoenix wrote into it, below the EHOS section, and
        test/harness_test.exs holds AGENTS.md to 200 lines. Move them, from "This is a web
        application written using the Phoenix web framework." to <!-- usage-rules-end -->, into
        docs/phoenix.md, then run the installer again: lib/#{app}_web/AGENTS.md will point there,
        and an AGENTS.md left with the EHOS section alone gets the application's part below it.
        """)
      else
        _ -> igniter
      end
    end

    # The test that holds docs/elixir.md's `@doc` on every `@callback` (T-20), written once, in a
    # project made before too: it fails only where a callback says nothing, which a line of
    # `@doc` fixes, so the run says so instead of leaving it out.
    defp callback_docs(igniter, app, fresh?) do
      path = "test/callback_docs_test.exs"

      cond do
        Igniter.exists?(igniter, path) ->
          igniter

        not fresh? ->
          igniter
          |> write_template("callback_docs_test.exs", path, app: app)
          |> Igniter.add_notice("""
          test/callback_docs_test.exs now holds docs/elixir.md's rule that every @callback of the
          application's behaviours has a @doc: run mix test, and give each callback it lists one
          saying what it does, what it answers and how it fails.
          """)

        true ->
          write_template(igniter, "callback_docs_test.exs", path, app: app)
      end
    end

    # The test tools docs/elixir.md's rules assume (ehos-tools#504). Hammox and ExMachina, the
    # mocks and factories modules and the cases' calls to them change nothing an application
    # already does, so a project that has no `test/support/mocks.ex` yet gets them, once: one
    # with a mocks module of its own keeps its way, and what a developer removed later is not
    # brought back. Credo, the conventions test and the clock ask something of the code, so
    # they are a new project's (`fresh?` in `install/2`): any other gets a notice instead, since
    # its first `mix precommit` would fail on what its code already is.
    @hammox {:hammox, "~> 1.0", only: :test}
    @test_deps [@hammox, {:ex_machina, "~> 2.8", only: :test}]
    @lint_deps [{:credo, "~> 1.7", only: [:dev, :test], runtime: false}]

    defp elixir_tools(igniter, app, web, repo, fresh?, drain_clock?) do
      module = Igniter.Project.Module.module_name_prefix(igniter)
      mocks = Module.concat(module, Mocks)
      factories = Module.concat(module, Factories)

      access? = igniter.assigns[:ehos_app_access?] == true

      if Igniter.exists?(igniter, "test/support/mocks.ex") do
        igniter
        |> then(
          &if(access?, do: &1 |> add_deps([@hammox]) |> access_mock(module, mocks), else: &1)
        )
        |> drain_clock(module, drain_clock?)
        |> lint_notice()
      else
        # The clock is a new project's, and only where it has none of its own.
        clock? = fresh? and not Igniter.exists?(igniter, "lib/#{app}/clock.ex")

        igniter
        |> add_deps(@test_deps)
        |> write_template("mocks.ex", "test/support/mocks.ex",
          module: inspect(module),
          clock: clock?,
          access: access?
        )
        |> write_template("factories.ex", "test/support/factories.ex",
          module: inspect(module),
          repo: inspect(repo)
        )
        |> case_hooks(Module.concat(module, DataCase), mocks, factories)
        |> case_hooks(Module.concat(web, ConnCase), mocks, factories)
        |> then(&if(clock?, do: clock(&1, app, module, drain_clock?), else: &1))
        |> drain_clock(module, drain_clock?)
        |> then(&if(fresh?, do: lint(&1, web), else: lint_notice(&1)))
      end
    end

    # A project made before, whose mocks module the template wrote or the developer did, and
    # which this run gave the access page: its mock goes at the module's end, once. One whose
    # module cannot be found is told what to add.
    defp access_mock(igniter, module, mocks) do
      access_mock = Module.concat(module, AccessMock)

      line =
        "Hammox.defmock(#{inspect(access_mock)}, for: #{inspect(Module.concat(module, Access))})"

      igniter
      |> Igniter.Project.Module.find_and_update_module(
        mocks,
        &{:ok, Igniter.Code.Common.add_code(&1, line)}
      )
      |> case do
        {:ok, igniter} ->
          igniter

        {:error, igniter} ->
          Igniter.add_notice(igniter, """
          The access page reads #{inspect(Module.concat(module, Access))}, which config/test.exs
          names #{inspect(access_mock)} in tests, but test/support/mocks.ex defines no
          #{inspect(mocks)} to declare it in. Declare it where the project's mocks are:

              #{line}
          """)
      end
    end

    defp clock(igniter, app, module, drain_clock?) do
      clock = Module.concat(module, Clock)

      igniter
      |> create_module(clock, "clock.ex",
        module: inspect(module),
        drain_clock: drain_clock?,
        app: app,
        boundary:
          igniter.assigns[:ehos_app_boundary?] == true or
            igniter.assigns[:ehos_app_boundary_own?] == true
      )
      |> create_test(clock, "clock_test.exs", module: inspect(module))
      |> Igniter.Project.Config.configure_new(
        "config.exs",
        app,
        [clock, :impl],
        Module.concat(module, ClockImpl)
      )
      |> Igniter.Project.Config.configure_new(
        "test.exs",
        app,
        [clock, :impl],
        Module.concat(module, ClockMock)
      )
    end

    defp lint(igniter, web) do
      {igniter, older_flow} = phoenix_flow(igniter, web)

      igniter
      |> add_deps(@lint_deps)
      |> copy_file("priv/templates/ehos_app.install/credo.exs", ".credo.exs")
      # A module of its own name, as HarnessTest is, so that Igniter keeps it at test/'s root.
      |> write_template("conventions_test.exs", "test/conventions_test.exs",
        older_flow: older_flow
      )
      |> Igniter.assign(:ehos_app_credo?, true)
    end

    # The components `phx.new` writes, while they have a `with` of one step. The folder has the
    # application's name and the module the one `--module` gives, so the module says where it is.
    defp phoenix_flow(igniter, web) do
      case Igniter.Project.Module.find_module(igniter, Module.concat(web, CoreComponents)) do
        {:ok, {igniter, source, _zipper}} ->
          path = Rewrite.Source.get(source, :path)
          {igniter, if(one_step_with?(quoted_file(igniter, path)), do: [path], else: [])}

        {:error, igniter} ->
          {igniter, []}
      end
    end

    # Counted as the conventions test counts it.
    defp one_step_with?(quoted) do
      quoted
      |> Macro.prewalker()
      |> Enum.any?(fn
        {:with, _, [_ | _] = args} -> Enum.count(args, &match?({:<-, _, _}, &1)) < 2
        _node -> false
      end)
    end

    # Credo's configuration as each earlier version wrote it, by SHA-256: 0.22.0 to 0.52.0. A
    # change to `credo.exs` adds the hash of the one the last release wrote.
    @earlier_credo ["8379a7019c163bb5fa2bca74ac2aac9d1af1ef4fb4edd4eae31666aa2276b199"]

    # The template brings these to a new project alone, so for any other this is how it is
    # adopted, when the team chooses: not a fork of something an upgrade would bring.
    defp lint_notice(igniter) do
      cond do
        not Igniter.Project.Deps.has_dep?(igniter, :credo) ->
          Igniter.add_notice(igniter, """
          docs/elixir.md's rules are held by Credo and test/conventions_test.exs in a new project.
          Neither was added here: the installer adds them only where it finds Phoenix's welcome
          page untouched, no ehos.yaml and no test/support/mocks.ex, since other code may already
          break them. To adopt them, add {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
          append "credo" to the precommit alias, and fix what `mix credo` finds. ehosctl verify
          runs Credo, from 0.28.0, once mix.lock has it. The two files are in ehos_app's
          priv/templates/ehos_app.install/ (credo.exs and conventions_test.exs.eex, as
          test/conventions_test.exs): list in the test the modules that already use Ecto.Query
          outside a table's owner and, in place of its <%= %> tag, the files that already break its
          rules on control flow, or [].
          """)

        sha256(read_file(igniter, ".credo.exs")) in @earlier_credo ->
          Igniter.add_notice(igniter, """
          .credo.exs is as an earlier version of ehos_app wrote it, and was left as it is. This
          version's is strict and has more checks, and its test/conventions_test.exs also holds
          docs/elixir.md's rules on control flow; the project's code may already break either. To
          adopt them, take both files from ehos_app's priv/templates/ehos_app.install/
          (credo.exs, and conventions_test.exs.eex as test/conventions_test.exs), keep what the
          project's test lists, fix what `mix credo` finds, and list in the test's @older_flow, in
          place of its <%= %> tag, the files that already break the rules on control flow, or [].
          """)

        conventions_list?(igniter, :own_tables) and not conventions_list?(igniter, :older_flow) ->
          Igniter.add_notice(igniter, """
          test/conventions_test.exs is as an earlier version of ehos_app wrote it, and was left as
          it is. This version's also holds docs/elixir.md's rules on control flow, which the
          project's code may already break. To adopt them, take conventions_test.exs.eex from
          ehos_app's priv/templates/ehos_app.install/ as test/conventions_test.exs, keep what the
          project's test lists, and list in its @older_flow, in place of its <%= %> tag, the files
          that already break the rules, or [].
          """)

        true ->
          igniter
      end
    end

    # Whether the project's conventions test sets the list `name`, which the template's alone does.
    # One an earlier version wrote has `@own_tables` and no `@older_flow`.
    defp conventions_list?(igniter, name) do
      igniter
      |> quoted_file("test/conventions_test.exs")
      |> Macro.prewalker()
      |> Enum.any?(&match?({:@, _, [{^name, _, [_value]}]}, &1))
    end

    # Whether the configuration that Credo takes when a command names none is strict.
    defp strict_credo?(igniter) do
      igniter
      |> quoted_file(".credo.exs")
      |> Macro.prewalker()
      |> Enum.any?(fn
        {:%{}, _, fields} -> {:name, "default"} in fields and {:strict, true} in fields
        _node -> false
      end)
    end

    # The case calls `setup_mocks/1` for every test and imports the factories, each once, read as
    # code. A case with a factory module of its own imported gets no second one; a case reshaped
    # so that either cannot be placed is left alone, with a notice.
    defp case_hooks(igniter, case_module, mocks, factories) do
      setup = "setup {#{inspect(mocks)}, :setup_mocks}"
      import = "import #{inspect(factories)}"
      has_setup? = &mentions?(&1, mocks, :setup_mocks)

      case quoted_module(igniter, case_module) do
        {igniter, nil} ->
          case_notice(igniter, case_module, [setup, import], :missing)

        {igniter, quoted} ->
          {igniter, unplaced} =
            {igniter, []}
            |> hook(
              case_module,
              has_setup?.(quoted),
              &setup_mocks_call(&1, setup),
              has_setup?,
              setup
            )
            |> hook(
              case_module,
              imports_factories?(quoted),
              &add_to_using(&1, import),
              &imports_factories?/1,
              import
            )

          if unplaced == [],
            do: igniter,
            else: case_notice(igniter, case_module, Enum.reverse(unplaced), :reshaped)
      end
    end

    # Placed unless it is there already, then read back as code; what did not land is returned.
    defp hook(acc, _case_module, true = _present?, _edit, _there?, _line), do: acc

    defp hook({igniter, unplaced}, case_module, false, edit, there?, line) do
      igniter = Igniter.Project.Module.find_and_update_module!(igniter, case_module, edit)

      case quoted_module(igniter, case_module) do
        {igniter, quoted} when quoted != nil ->
          if there?.(quoted), do: {igniter, unplaced}, else: {igniter, [line | unplaced]}

        {igniter, nil} ->
          {igniter, [line | unplaced]}
      end
    end

    # The module as plain Elixir AST, in which a two-tuple and an atom are themselves.
    defp quoted_module(igniter, module) do
      case Igniter.Project.Module.find_module(igniter, module) do
        {:ok, {igniter, _source, zipper}} ->
          {igniter,
           zipper
           |> Sourceror.Zipper.node()
           |> Sourceror.to_string()
           |> Code.string_to_quoted!(emit_warnings: false)}

        {:error, igniter} ->
          {igniter, nil}
      end
    end

    @data_case "test/support/data_case.ex"

    # The engine's drain runs the timers due by now, which is the real time unless a test says
    # otherwise: a story a test fixed in the past would fire its timers as the days pass
    # (ehos-tools#1166). `EhosContract.Testing`'s `now:` gives the drain the application's clock,
    # which `setup_mocks/1` stubs with the real one and a test that fixes the time stubs itself;
    # the engine checks at start that the function is loaded, which `test/support/mocks.ex` is.
    # Only where the mocks declare the template's clock.
    # A project kept on a source or a commit of its own (`false`) gets no line, since its engine
    # may not read it, and is told what it left (ehos-tools#1207).
    defp drain_clock(igniter, module, false) do
      if mocks_declare_clock?(igniter) and not drain_clock_named?(igniter),
        do: drain_left(igniter, module),
        else: igniter
    end

    defp drain_clock(igniter, module, true) do
      if mocks_declare_clock?(igniter) do
        named? = drain_clock_named?(igniter)

        igniter
        |> Igniter.Project.Config.configure_new(
          "test.exs",
          :ehos_contract,
          @drain_clock,
          {Module.concat(module, ClockMock), :now, []}
        )
        |> then(&if(named? or not data_case_drains?(&1), do: &1, else: drain_notice(&1, module)))
      else
        igniter
      end
    end

    defp drain_clock_named?(igniter),
      do:
        Igniter.Project.Config.configures_key?(igniter, "test.exs", :ehos_contract, @drain_clock)

    defp drain_left(igniter, module) do
      Igniter.add_warning(igniter, """
      config/test.exs does not name #{inspect(module)}.ClockMock as the clock of ehos_contract's
      drain, because ehos_contract is on a source or a commit that this ehos_app does not know.
      Until config/test.exs names it, a drain with no `at:`, outside EhosContract.Clock.at/2, runs
      the timers due at the real time. ehos_contract reads the setting from v0.18.0. On a source or a commit
      from v0.18.0 on, add this line to config/test.exs, or move the project to the release this
      ehos_app pins, #{@ehos_contract_release}, and run the installer again:

          config :ehos_contract, EhosContract.Testing, now: {#{inspect(module)}.ClockMock, :now, []}
      """)
    end

    # A project 0.39.0 made has `drain/1` in DataCase, which ran the drain at the clock before
    # ehos_contract could. Its tests call it, so it stays; the run that names the clock says, once,
    # that it may go.
    defp drain_notice(igniter, module) do
      Igniter.add_notice(igniter, """
      config/test.exs now names #{inspect(module)}.ClockMock as the clock of ehos_contract's
      drain, so EhosContract.Testing.drain/1 runs the timers at the time it gives.
      #{inspect(Module.concat(module, DataCase))} defines drain/1. If it is the one ehos_app
      0.39.0 wrote, which drains at the same clock, it is no longer needed: a test can drain with
      EhosContract.Testing.drain/1, with `at:` for a later time, and drain/1 can then go.
      """)
    end

    defp drains?(quoted) do
      {_, found?} =
        Macro.prewalk(quoted, false, fn
          {:def, _, [{:drain, _, _} | _]} = node, _found? -> {node, true}
          {:def, _, [{:when, _, [{:drain, _, _} | _]} | _]} = node, _found? -> {node, true}
          node, found? -> {node, found?}
        end)

      found?
    end

    defp setup_mocks_call(zipper, setup) do
      case Igniter.Code.Function.move_to_function_call_in_current_scope(
             zipper,
             :use,
             [1, 2],
             &Igniter.Code.Function.argument_equals?(&1, 0, ExUnit.CaseTemplate)
           ) do
        {:ok, use} -> {:ok, Igniter.Code.Common.add_code(use, setup, placement: :after)}
        _ -> {:ok, zipper}
      end
    end

    defp add_to_using(zipper, import) do
      with {:ok, using} <-
             Igniter.Code.Function.move_to_function_call_in_current_scope(zipper, :using, [1, 2]),
           {:ok, body} <- Igniter.Code.Common.move_to_do_block(using),
           {:ok, quote} <- Igniter.Code.Function.move_to_function_call(body, :quote, [1, 2]),
           {:ok, quoted} <- Igniter.Code.Common.move_to_do_block(quote) do
        {:ok, Igniter.Code.Common.add_code(quoted, import)}
      else
        _ -> {:ok, zipper}
      end
    end

    # `{Mocks, :setup_mocks}` as a setup, or `Mocks.setup_mocks(tags)` in one, by its full name.
    defp mentions?(quoted, module, fun) do
      parts = module |> Module.split() |> Enum.map(&String.to_atom/1)

      {_, found?} =
        Macro.prewalk(quoted, false, fn
          {{:__aliases__, _, ^parts}, ^fun} = node, _found? -> {node, true}
          {{:., _, [{:__aliases__, _, ^parts}, ^fun]}, _, _} = node, _found? -> {node, true}
          node, found? -> {node, found?}
        end)

      found?
    end

    # An import, in what `using` gives a test, of a module named as ExMachina's are, `Factory` or
    # `Factories`: one in the case's own body serves its helpers, not the tests.
    defp imports_factories?(quoted) do
      {_, found?} =
        Macro.prewalk(using(quoted), false, fn
          {:import, _, [{:__aliases__, _, parts} | _]} = node, found? ->
            {node, found? or to_string(List.last(parts)) in ["Factory", "Factories"]}

          node, found? ->
            {node, found?}
        end)

      found?
    end

    # The case's `using`, or `nil` where it has none.
    defp using(quoted) do
      {_, using} =
        Macro.prewalk(quoted, nil, fn
          {:using, _, _} = node, nil -> {node, node}
          node, acc -> {node, acc}
        end)

      using
    end

    defp case_notice(igniter, case_module, lines, why) do
      subject =
        if why == :missing,
          do: "The project has no #{inspect(case_module)}",
          else: "#{inspect(case_module)} is not as Phoenix wrote it"

      Igniter.add_notice(igniter, """
      #{subject}, so the installer placed none of the lines below.
      For the mocks and factories TESTING.md describes, a test case carries each once:

      #{Enum.map_join(lines, "\n\n", &("    # " <> where(&1) <> "\n    " <> &1))}
      """)
    end

    defp where("setup " <> _), do: "after `use ExUnit.CaseTemplate`"
    defp where("import " <> _), do: "inside the quote of `using`"

    # Read from the project, not only from what this run wrote: a later run skips the tools, and
    # has not read the file otherwise. Read as code, since it decides a line of config/test.exs
    # that the engine refuses to start on when the mock is not there: a comment, or the mock of
    # another clock, is not the template's.
    defp mocks_declare_clock?(igniter) do
      prefix = Igniter.Project.Module.module_name_prefix(igniter)
      mock = Module.concat(prefix, ClockMock)
      clock = Module.concat(prefix, Clock)

      {_, found?} =
        igniter
        |> quoted_file("test/support/mocks.ex")
        |> Macro.prewalk(false, fn
          {{:., _, [{:__aliases__, _, [:Hammox]}, :defmock]}, _, [{:__aliases__, _, parts}, opts]} =
              node,
          found?
          when is_list(opts) ->
            {node, found? or (Module.concat(parts) == mock and for_module(opts) == clock)}

          node, found? ->
            {node, found?}
        end)

      found?
    end

    defp for_module(opts) do
      case Keyword.get(opts, :for) do
        {:__aliases__, _, parts} -> Module.concat(parts)
        _other -> nil
      end
    end

    # Whether the project's `DataCase` defines `drain/1`, as 0.39.0 wrote it.
    # Read by its path, as Phoenix writes it, rather than found by its module: finding a module
    # globs the project.
    defp data_case_drains?(igniter), do: drains?(quoted_file(igniter, @data_case))

    # The file at `path` as plain Elixir AST, or `nil` where it is missing or does not parse. The
    # parser raises on text that is not UTF-8, so such a file is not given to it.
    defp quoted_file(igniter, path) do
      text = read_file(igniter, path)
      if String.valid?(text), do: quoted_text(text)
    end

    defp quoted_text(text) do
      case Code.string_to_quoted(text, emit_warnings: false) do
        {:ok, quoted} -> quoted
        {:error, _} -> nil
      end
    end

    # The docs a later version added to the seed's "Where to read", each with the notice that says
    # to add its row.
    @where_to_read [
      {"docs/elixir.md",
       """
       docs/elixir.md says how this application's Elixir and tests are written, and AGENTS.md's
       section asks for it before writing any. Add it to AGENTS.md's "Where to read", below
       the section:

           | Writing Elixir and its tests | [docs/elixir.md](docs/elixir.md) |
       """},
      {"docs/planning.md",
       """
       docs/planning.md is this application's part of a plan, which /ehos-core:plan reads, and
       AGENTS.md's section names it. Add it to AGENTS.md's "Where to read", below the section:

           | Planning a change beyond a small fix | [docs/planning.md](docs/planning.md) |
       """},
      {"docs/platform-issues.md",
       """
       docs/platform-issues.md lists what this application asked of the platform, and AGENTS.md's
       section has /ehos-core:retro keep it. Add it to AGENTS.md's "Where to read", below the
       section:

           | What this application asked of the platform, and what changes here once it is fixed | [docs/platform-issues.md](docs/platform-issues.md) |
       """}
    ]

    # AGENTS.md's part below the section is the application's once written, so a project from an
    # earlier version gets no row for a doc a later version added to its "Where to read": it is told
    # to add one. Only a row under the seed's heading counts: the section names each doc too, and
    # the application's own text may name one without listing it. A project that renamed the
    # heading is told on each run.
    defp where_to_read_notices(igniter) do
      own = igniter |> file_content("AGENTS.md") |> String.replace(section_pattern("agents"), "")
      rows = where_to_read(own)

      @where_to_read
      |> Enum.reject(fn {doc, _notice} -> own == "" or String.contains?(rows, doc) end)
      |> Enum.reduce(igniter, fn {_doc, notice}, igniter ->
        Igniter.add_notice(igniter, notice)
      end)
    end

    # The "Where to read" part of the application's AGENTS.md, up to its next heading, or nothing.
    defp where_to_read(own) do
      case Regex.run(~r/^## Where to read[ \t]*\r?\n.*?(?=^##? |\z)/ms, own) do
        [part] -> part
        nil -> ""
      end
    end

    # The README `phx.new` writes, and nothing else, is replaced by the seed: its title, then
    # word for word the rest of Phoenix 1.8's template, copied into `phoenix_readme_body.md`,
    # with line endings and trailing spaces not counted. A README with any line of the
    # developer's in it, even one appended to Phoenix's, gets the section on top instead.
    @phoenix_readme_body "priv/templates/ehos_app.install/phoenix_readme_body.md"

    defp phoenix_readme?(content) do
      case content |> plain_lines() |> String.split("\n", parts: 2) do
        ["# " <> _title, body] ->
          body ==
            :ehos_app
            |> Application.app_dir(@phoenix_readme_body)
            |> File.read!()
            |> plain_lines()

        _other ->
          false
      end
    end

    defp plain_lines(text) do
      text
      |> String.replace(~r/[ \t]+(?=\r?\n|\z)/, "")
      |> String.replace("\r\n", "\n")
      |> String.trim_trailing()
    end

    defp phoenix?(content) do
      content =~ "<!-- usage-rules-start -->" and not (content =~ "<!-- ehos_app:agents -->")
    end

    # ARCHITECTURE.md and TESTING.md were the developer's once written before 0.9.0, which made
    # what the template knows a section of each. A file still as an earlier version wrote it is
    # replaced by the seed, as a new project gets it; any other earlier file gets the section on
    # top, and is told which of its parts the section now says.
    defp managed_on_top(igniter, path, name, assigns) do
      content =
        if Igniter.exists?(igniter, path),
          do: igniter |> Igniter.include_existing_file(path) |> file_content(path)

      earlier? = is_binary(content) and not String.contains?(content, "<!-- ehos_app:#{name} -->")

      # 0.9 put the section on top of such a file, so what is below it is compared too.
      untouched? =
        is_binary(content) and
          content
          |> String.replace(section_pattern(name), "", global: false)
          |> earlier_seed?(name, assigns)

      igniter =
        managed(igniter, path, name, String.downcase(path), assigns,
          generated?: fn _content -> untouched? end
        )

      if earlier? and not untouched?,
        do:
          Igniter.add_notice(igniter, """
          #{path} has a section of the template's on top now, between the markers
          <!-- ehos_app:#{name} --> and <!-- /ehos_app:#{name} -->, which an upgrade rewrites.
          The parts below it that an earlier version wrote say the same, or what is no longer so
          (a copy of the schema in .ehos/, unnamespaced skills in .agents/skills/), and can be deleted: keep
          only what is this application's own. AGENTS.md's part below its section may name those
          two as well.
          """),
        else: igniter
    end

    # The ARCHITECTURE.md and TESTING.md 0.3.0 to 0.8.1 wrote, each version of each template as
    # it was released, under `earlier/`. They were rendered with the project's names, so a file
    # is compared with each rendered for this project, with and without the example, since a
    # later run cannot tell whether the first had `--example`; line endings and trailing spaces
    # are not counted.
    @earlier_seeds %{
      "architecture" => ["0.3.0", "0.5.0", "0.7.0"],
      "testing" => ["0.3.0", "0.8.0"]
    }

    defp earlier_seed?(content, name, assigns) do
      content = content |> plain_lines() |> String.trim_leading()

      Enum.any?(Map.fetch!(@earlier_seeds, name), fn version ->
        Enum.any?([true, false], fn example ->
          "earlier/#{name}-#{version}.md"
          |> render(Keyword.put(assigns, :example, example))
          |> plain_lines() == content
        end)
      end)
    end

    defp section_pattern(name),
      do: Regex.compile!("<!-- ehos_app:#{name} -->.*?<!-- /ehos_app:#{name} -->\\n?", "s")

    # A file the installer keeps a section of, between `<!-- ehos_app:<name> -->` markers. With
    # no file, the seed, which holds the section. A section from an earlier version is replaced
    # in place. With `seed_section_alone?`, a file that holds the section and nothing else gets
    # the seed, as a new project does: the root `AGENTS.md` ehos_app 0.2 wrote was the section
    # alone once Phoenix's rules moved out, and the part below it never arrived. Only there: in
    # another file, a section alone is what the developer left. A start marker without its end
    # means the developer has edited the section, so it is left alone rather than added a
    # second time. A file `generated?` recognises as one a generator wrote and nobody changed
    # since, Phoenix or an earlier version of this installer, is replaced by the seed, whatever
    # sections it holds; any other file gets the section on top.
    defp managed(igniter, path, name, template, assigns, opts \\ []) do
      generated? = Keyword.get(opts, :generated?, fn _ -> false end)
      seed_section_alone? = Keyword.get(opts, :seed_section_alone?, false)
      section = render("#{name}_section.md", assigns)
      seed = render(template, Keyword.put(assigns, :section, section))
      start = "<!-- ehos_app:#{name} -->"
      pattern = section_pattern(name)

      parts = %{
        seed: seed,
        section: section,
        start: start,
        pattern: pattern,
        generated?: generated?,
        seed_section_alone?: seed_section_alone?
      }

      Igniter.create_or_update_file(igniter, path, seed, fn source ->
        Rewrite.Source.update(source, :content, &managed_content(&1, parts))
      end)
    end

    defp managed_content(content, %{seed: seed, section: section, pattern: pattern} = parts) do
      cond do
        parts.generated?.(content) ->
          seed

        parts.seed_section_alone? and content =~ pattern and
            String.trim(String.replace(content, pattern, "")) == "" ->
          seed

        content =~ pattern ->
          String.replace(content, pattern, fn _ -> section end, global: false)

        String.contains?(content, parts.start) ->
          content

        true ->
          section <> "\n" <> content
      end
    end

    @doc """
    The template's own Claude Code plugin, `ehos-app`, as `plugins/0` describes it: the one whose
    skills are the template's, from the marketplace of its own name (ehos-tools T-15, T-16).
    """
    @spec plugin() :: map()
    def plugin, do: Enum.find(@plugins, &(&1.name == @plugin))

    @doc """
    Every plugin the project's `.claude/settings.json` enables, as a map: its
    `:name`, its `:marketplace`, the GitHub `:repo` that publishes it, the `:version` pinned and
    its `:ref`, the tag of its marketplace, the `:commit` Codex pins, and `:former`, the `:name`,
    `:marketplace`, `:repo` and `:tag` an earlier version wrote, which an upgrade renames.
    `ehos-app`'s, and `ehos-core`'s, which comes from `ehos-app`'s marketplace at its tag and
    commit (T-33), also have the `:path` of that marketplace's file, and `ehos-core` is
    `:optional`, which a developer may turn off. Each plugin's commit is the one its tag names,
    which a test with the network checks.
    """
    @spec plugins() :: [map()]
    def plugins, do: @plugins

    defp codex_settings(igniter) do
      path = ".codex/config.toml"
      config = EhosApp.CodexPlugins.config()

      if Igniter.exists?(igniter, path) do
        igniter = Igniter.include_existing_file(igniter, path)

        migrate_codex_settings(igniter, path, file_content(igniter, path), config)
      else
        Igniter.create_new_file(igniter, path, config)
      end
    end

    defp migrate_codex_settings(igniter, _path, config, config), do: igniter

    defp migrate_codex_settings(igniter, path, content, config) do
      case EhosApp.CodexMigration.migrate(content) do
        {:ok, revised} ->
          Igniter.update_file(igniter, path, &Rewrite.Source.update(&1, :content, revised))

        :manual ->
          codex_settings_notice(igniter, config)
      end
    end

    defp codex_settings_notice(igniter, config) do
      Igniter.add_notice(igniter, """
      Kept .codex/config.toml. Merge the current marketplace pins and plugin settings below
      into it, preserving your other settings, before running mix ehos_app.codex.setup:

      #{config}
      """)
    end

    # Enables the plugins in the project's Claude Code settings, each from its marketplace at the
    # plugin's tag, and sets up the review gate's hook. Settings of the developer's own are kept,
    # key by key and in their order: only the marketplaces' entries, the plugins' and the hook are
    # added. A marketplace an earlier version pinned to an older tag of its plugin moves to this
    # one; one pinned to anything else, and a plugin the developer turned off, are theirs. A
    # plugin's marketplace under the name an earlier version gave it, at a tag that version
    # pinned, takes the new name in its place, and the plugin's entry with it.
    defp claude_settings(igniter) do
      path = ".claude/settings.json"

      if Igniter.exists?(igniter, path) do
        igniter = Igniter.include_existing_file(igniter, path)
        content = file_content(igniter, path)

        with {:ok, %Jason.OrderedObject{} = original} <-
               Jason.decode(content, objects: :ordered_objects),
             {settings, kept} when is_map(settings) <- with_template(original) do
          kept
          |> Enum.reduce(igniter, &Igniter.add_notice(&2, &1))
          |> settings_written(path, original, settings, content)
        else
          _ ->
            Igniter.add_warning(igniter, """
            #{path} is not JSON the installer can read: an object, whose
            extraKnownMarketplaces, each marketplace there, its source, and enabledPlugins are
            objects too, and whose hooks are an object whose PreToolUse is a list of objects. The
            installer left it alone, so the plugins #{plugin_names(Enum.map(@plugins, & &1.name))}
            are not enabled and the review gate is not set up. Add to it:

            #{object([]) |> with_template() |> elem(0) |> encode_settings()}
            """)
        end
      else
        {settings, []} = with_template(object([]))
        Igniter.create_new_file(igniter, path, encode_settings(settings))
      end
    end

    defp settings_written(igniter, _path, settings, settings, _content), do: igniter

    defp settings_written(igniter, path, _original, settings, content) do
      Igniter.update_file(
        igniter,
        path,
        &Rewrite.Source.update(&1, :content, encode_settings(settings, content))
      )
    end

    # The settings with the plugins and the review gate's hook.
    defp with_template(settings) do
      with {settings, kept} when is_map(settings) <- with_plugins(settings),
           %Jason.OrderedObject{} = settings <- with_review_gate(settings) do
        {without_users_copy(settings), kept}
      end
    end

    # T-59: ehos-tools' README installs `ehos-app` for the user from the `ehos-tools` marketplace,
    # and Claude Code merges `enabledPlugins` key by key with the project's value last, so this
    # entry keeps that copy from loading beside the pinned `ehos-app@ehos-app`. An entry of the
    # developer's for the same id, as T-16's fork of theirs, stays as they wrote it.
    @users_copy "#{@plugin}@ehos-tools"
    defp without_users_copy(settings) do
      plugins = settings["enabledPlugins"]

      if plugins[@users_copy] == nil,
        do: put(settings, "enabledPlugins", put(plugins, @users_copy, false)),
        else: settings
    end

    # The review gate (`mix ehos_app.review gate`, T-17), as a PreToolUse hook on Bash.
    # Most commands do not name gh's pull request commands, so the shell lets them through
    # before Mix starts; the gate reads the rest. `ehos_app` is a dependency in `:dev` alone,
    # hence `MIX_ENV=dev`. Exit status 2 is the gate's refusal; any other but 0 means it could not
    # run (the dependencies not fetched yet, say), and refuses too, since a gate that fails open
    # stops nothing. The one way it fails open is Claude Code's timeout, past which the command
    # runs: the first gate in a checkout compiles every development dependency before the task
    # exists, which can take minutes, hence ten of them. A release that changes this hook will
    # have to tell an earlier version's, which `runs_review_gate?/1` now keeps as the developer's,
    # from one the developer wrote, by its command, as `@earlier_ci_workflows` does a workflow.
    @review_gate "mix ehos_app.review gate"
    @review_gate_hook %Jason.OrderedObject{
      values: [
        {"type", "command"},
        {"command",
         "input=$(cat) || { echo 'The review gate could not read the hook input, so the command is refused.' >&2; exit 2; }; " <>
           ~s(case "$input" in *gh*pr*create*|*gh*pr*new*\) ;; *\) exit 0 ;; esac; ) <>
           ~s(cd "$CLAUDE_PROJECT_DIR" && printf '%s' "$input" | MIX_ENV=dev #{@review_gate}; rc=$?; ) <>
           ~s(if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then exit "$rc"; fi; ) <>
           "echo 'The review gate (MIX_ENV=dev #{@review_gate}) failed to run, so the pull request is refused. Fix the error above and try again.' >&2; exit 2"},
        {"timeout", 600},
        {"statusMessage", "Checking that this change was reviewed"}
      ]
    }

    @doc """
    The Claude Code `PreToolUse` hook the installer adds to the project's `.claude/settings.json`,
    in the order its keys are written: for a Bash command that names `gh`, `pr` and `create` or
    `new`, it runs `MIX_ENV=dev mix ehos_app.review gate` in the project, which refuses a pull
    request from a commit not marked as reviewed (`EhosApp.Review.gate/2`). It refuses the
    command too when the gate cannot read the hook's input or fails to run, with one exception:
    past the hook's `timeout`, 600 seconds, Claude Code runs the command without its answer.
    """
    @spec review_gate_hook() :: Jason.OrderedObject.t()
    def review_gate_hook, do: @review_gate_hook

    # Adds the hook, unless a PreToolUse hook already runs the gate: the template's, or one the
    # developer wrote around it, which is theirs. `{:error, :shape}` when `hooks` is not an object,
    # or its PreToolUse not a list of objects.
    defp with_review_gate(settings) do
      hooks = with nil <- settings["hooks"], do: object([])
      pre_tool_use = object?(hooks) && with(nil <- hooks["PreToolUse"], do: [])

      cond do
        not is_list(pre_tool_use) or not Enum.all?(pre_tool_use, &object?/1) ->
          {:error, :shape}

        Enum.any?(pre_tool_use, &runs_review_gate?/1) ->
          settings

        true ->
          entry = object(matcher: "Bash", hooks: [@review_gate_hook])
          put(settings, "hooks", put(hooks, "PreToolUse", pre_tool_use ++ [entry]))
      end
    end

    defp runs_review_gate?(entry) do
      is_list(entry["hooks"]) and
        Enum.any?(entry["hooks"], fn hook ->
          object?(hook) and is_binary(hook["command"]) and
            String.contains?(hook["command"], @review_gate)
        end)
    end

    # The settings with every marketplace and plugin, and a notice for each marketplace of the
    # developer's that was kept; `{:error, :shape}` when a part the installer reads is not an
    # object.
    defp with_plugins(settings) do
      EhosApp.PluginPins.by_marketplace()
      |> Enum.reduce_while({settings, []}, fn [plugin | others], {settings, kept} ->
        case with_plugin(settings, plugin) do
          {:error, :shape} ->
            {:halt, {:error, :shape}}

          {next, notices} ->
            on? =
              next["enabledPlugins"]["#{plugin.name}@#{plugin.marketplace}"] != false or
                not declined?(settings, plugin)

            companions = Enum.reduce(others, next, &with_companion(&2, &1, plugin, on?))
            {:cont, {companions, kept ++ notices}}
        end
      end)
    end

    # A plugin from another plugin's marketplace, as `ehos-core` from `ehos-app`'s (T-33): the
    # first plugin has set the marketplace up, so only its entry is added, after that plugin's.
    # It is off where the first plugin stays off because the developer had turned it off, since
    # `ehos-core` took over part of its skills (`plan`, `retro`), and on otherwise, also where
    # the installer turned the first plugin off for a fork of the developer's. An entry of the
    # developer's stays as it is.
    defp with_companion(settings, plugin, first, on?) do
      key = "#{plugin.name}@#{plugin.marketplace}"
      plugins = settings["enabledPlugins"]

      if plugins[key] == nil,
        do:
          put(
            settings,
            "enabledPlugins",
            put_after(plugins, "#{first.name}@#{first.marketplace}", key, on?)
          ),
        else: settings
    end

    # Whether the developer's settings, before this run, turn the plugin off, under its
    # marketplace or its former one. Off under its marketplace and on under the former one, whose
    # marketplace is still there and readable, is what an earlier run wrote for a fork of the
    # developer's, not a decline; an entry left under the former name with no such marketplace is
    # no fork.
    defp declined?(settings, plugin) do
      plugins = settings["enabledPlugins"]
      former = former_key(plugin) && plugins[former_key(plugin)]

      object?(plugins) and
        ((plugins["#{plugin.name}@#{plugin.marketplace}"] == false and
            not (former == true and former_marketplace?(settings, plugin))) or
           former_off?(settings, plugin))
    end

    defp former_marketplace?(settings, %{former: former}) do
      marketplaces = settings["extraKnownMarketplaces"]
      object?(marketplaces) and readable_marketplace?(marketplaces[former.marketplace])
    end

    # The plugin turned off under its former name. `ehos-app@ehos-tools`, off, is also what the
    # installer writes to keep the README's copy for the user out of the project (T-59), so for
    # that id alone it counts as 0.9's decline only while the marketplace `ehos-tools` is there.
    defp former_off?(settings, plugin) do
      key = former_key(plugin)

      key != nil and settings["enabledPlugins"][key] == false and
        (key != @users_copy or former_marketplace?(settings, plugin))
    end

    defp plugin_names([name]), do: name

    defp plugin_names(names),
      do: Enum.join(Enum.drop(names, -1), ", ") <> " and " <> List.last(names)

    # The plugins the template enables from a marketplace, as `name@marketplace`.
    defp enabled_from(marketplace),
      do: for(%{marketplace: ^marketplace} = p <- @plugins, do: "#{p.name}@#{marketplace}")

    defp with_plugin(settings, plugin) do
      {settings, moved} = former(settings, plugin)
      marketplaces = with nil <- settings["extraKnownMarketplaces"], do: object([])
      plugins = with nil <- settings["enabledPlugins"], do: object([])
      existing = object?(marketplaces) && marketplaces[plugin.marketplace]

      cond do
        not object?(marketplaces) or not object?(plugins) ->
          {:error, :shape}

        existing != nil and not readable_marketplace?(existing) ->
          {:error, :shape}

        true ->
          {marketplace, kept} = marketplace(existing, plugin)
          key = "#{plugin.name}@#{plugin.marketplace}"
          # A plugin the developer turned off under its former marketplace stays off.
          off? = former_off?(settings, plugin)
          plugins = if plugins[key] == nil, do: put(plugins, key, !off?), else: plugins

          settings =
            settings
            |> put("extraKnownMarketplaces", put(marketplaces, plugin.marketplace, marketplace))
            |> put("enabledPlugins", plugins)

          {settings, Enum.reject([moved, kept], &is_nil/1)}
      end
    end

    # The plugin's marketplace under the name an earlier version gave it, `former:`. One on the
    # repository and at a tag of the plugin as that version wrote it, no later than this one's,
    # is the template's: it takes the new name in its place, with the plugin's repository and
    # tag, or goes where the template's marketplace already has that name, and the plugin's
    # entry moves with it, to the plugin's name. Where another plugin is enabled from it, it stays for that one
    # and the plugin's entry alone moves; where a marketplace of the developer's has the new name,
    # both are theirs. Any other under the former name is the developer's, and stays.
    # Returns the settings and a notice, or nil.
    defp former(settings, %{former: former} = plugin) do
      marketplaces = settings["extraKnownMarketplaces"]
      plugins = with nil <- settings["enabledPlugins"], do: object([])
      existing = object?(marketplaces) && marketplaces[former.marketplace]
      target = object?(marketplaces) && marketplaces[plugin.marketplace]
      from = former_key(plugin)
      to = "#{plugin.name}@#{plugin.marketplace}"

      cond do
        not object?(plugins) or not readable_marketplace?(existing) ->
          {settings, nil}

        not template_marketplace?(existing, %{plugin | repo: former.repo, tag: former.tag}) ->
          developers_former(settings, plugins, existing, from, to)

        true ->
          templates_former(settings, plugins, target, plugin)
      end
    end

    defp former(settings, _plugin), do: {settings, nil}

    # The plugin's entry in `enabledPlugins` as an earlier version wrote it, or nil.
    defp former_key(%{former: former}), do: "#{former.name}@#{former.marketplace}"
    defp former_key(_plugin), do: nil

    # The template's marketplace under the former name, and the plugin's entry from it.
    defp templates_former(settings, plugins, target, %{former: %{marketplace: former}} = plugin) do
      marketplaces = settings["extraKnownMarketplaces"]
      from = former_key(plugin)
      to = "#{plugin.name}@#{plugin.marketplace}"

      cond do
        # A marketplace of the developer's under the new name: theirs to reconcile.
        target != nil and
            not (readable_marketplace?(target) and template_marketplace?(target, plugin)) ->
          {settings, nil}

        enabled_from?(plugins, former, from) ->
          {put(settings, "enabledPlugins", move(plugins, from, to)), nil}

        target == nil ->
          source =
            marketplaces[former]["source"]
            |> put("repo", plugin.repo)
            |> put("ref", plugin.ref)

          marketplaces =
            marketplaces
            |> rename(former, plugin.marketplace)
            |> put(plugin.marketplace, put(marketplaces[former], "source", source))

          {settings
           |> put("extraKnownMarketplaces", marketplaces)
           |> put("enabledPlugins", move(plugins, from, to)), nil}

        true ->
          {settings
           |> put("extraKnownMarketplaces", delete(marketplaces, former))
           |> put("enabledPlugins", move(plugins, from, to)), nil}
      end
    end

    # Whether a plugin other than this one is enabled from the marketplace.
    defp enabled_from?(plugins, marketplace, except) do
      Enum.any?(plugins.values, fn {key, value} ->
        key != except and value == true and String.ends_with?(key, "@" <> marketplace)
      end)
    end

    # A plugin enabled from the developer's own marketplace under the former name is not enabled a
    # second time from the template's.
    defp developers_former(settings, plugins, existing, from, to) do
      if plugins[from] == true and plugins[to] == nil do
        source = existing["source"]

        {put(settings, "enabledPlugins", put(plugins, to, false)),
         """
         .claude/settings.json enables #{from}, from
         #{source["repo"] || source["url"] || "another source"} at #{source["ref"] || "no ref"},
         which is not the template's, so the installer kept it and turned #{to} off. To take the
         template's plugin, turn #{to} on and remove #{from}.
         """}
      else
        {settings, nil}
      end
    end

    defp template_marketplace?(existing, plugin) do
      ref = existing["source"]["ref"]
      ours?(existing, plugin) and (ref == plugin.ref or earlier_plugin?(ref, plugin))
    end

    # An object whose source is an object, and whose strings the installer reads are strings.
    defp readable_marketplace?(existing) do
      source = object?(existing) && existing["source"]

      object?(source) and
        Enum.all?(
          ["source", "repo", "url", "ref", "path"],
          &(source[&1] == nil or is_binary(source[&1]))
        )
    end

    defp ours?(existing, plugin) do
      source = existing["source"]

      source["source"] == "github" and
        String.downcase(source["repo"] || "") == String.downcase(plugin.repo)
    end

    defp marketplace(nil, plugin),
      do:
        {object(
           source:
             object(
               [source: "github", repo: plugin.repo, ref: plugin.ref] ++
                 if(plugin[:path], do: [path: plugin.path], else: [])
             )
         ), nil}

    # A marketplace on the plugin's repository at an earlier release of it is the template's,
    # and moves to this one. Any other, a later release or a fork included, is the developer's.
    defp marketplace(existing, plugin) do
      source = existing["source"]
      ref = source["ref"]

      # A `path` is set only where there was none: the marketplace 0.9 named `ehos-tools`. A
      # version that moves `path:` counts the one before as the template's, as it does tags.
      if template_marketplace?(existing, plugin) do
        source = put(source, "ref", plugin.ref)

        source =
          if plugin[:path] && source["path"] == nil,
            do: put(source, "path", plugin.path),
            else: source

        {put(existing, "source", source), nil}
      else
        {existing,
         """
         .claude/settings.json names the marketplace #{plugin.marketplace} as
         #{source["repo"] || source["url"] || "another source"} at #{ref || "no ref"}, which is
         not an earlier release of the #{plugin.name} plugin from #{plugin.repo}, so the
         installer kept it: #{kept_plugins(plugin.marketplace)} from there.#{kept_publishes(plugin.marketplace)}
         This version of ehos_app pins #{plugin.ref}.
         """}
      end
    end

    defp kept_plugins(marketplace) do
      case enabled_from(marketplace) do
        [id] -> "#{id}, where it is enabled, comes"
        ids -> "#{plugin_names(ids)}, where they are enabled, come"
      end
    end

    # Where the template takes more than one plugin from the kept marketplace: a fork of the
    # developer's may not have `ehos-core`, which the run may have enabled there.
    defp kept_publishes(marketplace) do
      case enabled_from(marketplace) do
        [_id] -> ""
        _ids -> "\nThat source has to publish each of them that is enabled."
      end
    end

    defp earlier_plugin?(ref, %{tag: tag, version: pinned}) when is_binary(ref) do
      with true <- String.starts_with?(ref, tag),
           {:ok, version} <- ref |> String.replace_prefix(tag, "") |> Version.parse() do
        Version.compare(version, Version.parse!(pinned)) == :lt
      else
        _ -> false
      end
    end

    defp earlier_plugin?(_ref, _plugin), do: false

    defp object?(value), do: match?(%Jason.OrderedObject{}, value)

    # Sets a key of an ordered object, in its place if it has one and else at the end.
    defp put(%Jason.OrderedObject{values: values} = object, key, value) do
      if List.keymember?(values, key, 0),
        do: %{object | values: List.keystore(values, key, 0, {key, value})},
        else: %{object | values: values ++ [{key, value}]}
    end

    # Moves a plugin's entry to its new key, in its place; where the new key is already there, the
    # old one goes, and the plugin stays on if it was on under either.
    defp move(%Jason.OrderedObject{values: values} = object, from, to) do
      cond do
        not List.keymember?(values, to, 0) -> rename(object, from, to)
        object[from] == true -> object |> put(to, true) |> delete(from)
        true -> delete(object, from)
      end
    end

    # Adds a key right after another, or at the end where that one is not there.
    defp put_after(%Jason.OrderedObject{values: values} = object, after_key, key, value) do
      case Enum.find_index(values, &(elem(&1, 0) == after_key)) do
        nil -> put(object, key, value)
        index -> %{object | values: List.insert_at(values, index + 1, {key, value})}
      end
    end

    defp delete(%Jason.OrderedObject{values: values} = object, key),
      do: %{object | values: List.keydelete(values, key, 0)}

    # Renames a key of an ordered object in its place, while the new one is not taken.
    defp rename(%Jason.OrderedObject{values: values} = object, from, to) do
      if List.keymember?(values, to, 0),
        do: object,
        else: %{
          object
          | values:
              Enum.map(values, fn {key, value} -> {if(key == from, do: to, else: key), value} end)
        }
    end

    defp object(pairs),
      do: %Jason.OrderedObject{
        values: Enum.map(pairs, fn {key, value} -> {to_string(key), value} end)
      }

    defp encode_settings(settings), do: Jason.encode!(settings, pretty: true) <> "\n"

    # Settings of the developer's, written the way their file was: its indent, its line ends, and
    # whether it ends with one. No library edits JSON in place in Elixir, so a file is encoded
    # again; what else of its layout differs from Jason's printer (an array kept on one line,
    # say) is lost, once, when the installer has something to add.
    defp encode_settings(settings, previous) do
      newline = if previous =~ "\r\n", do: "\r\n", else: "\n"

      indent =
        case Regex.run(~r/\A[^\n]*\r?\n([ \t]+)\S/, previous) do
          [_, indent] -> indent
          nil -> "  "
        end

      encoded = Jason.encode!(settings, pretty: [indent: indent, line_separator: newline])

      if previous =~ ~r/\r?\n\z/, do: encoded <> newline, else: encoded
    end

    # The skills 0.3.0 to 0.8.1 copied into `.agents/skills/` are the plugin's now. A copy still
    # as a release wrote it is removed; the links to it in `.claude/skills/` are removed by a
    # task, since Igniter sees a linked directory as the files in it and cannot remove a link.
    # Scheduled only when a copy is removed: a second run schedules nothing.
    defp retire_skills(igniter) do
      {igniter, removed, kept} =
        Enum.reduce(@released_skills, {igniter, MapSet.new(), []}, fn {file, hashes},
                                                                      {igniter, removed, kept} ->
          path = Path.join(".agents/skills", file)
          [skill | _] = Path.split(file)

          igniter =
            if Igniter.exists?(igniter, path),
              do: Igniter.include_existing_file(igniter, path),
              else: igniter

          cond do
            not Igniter.exists?(igniter, path) ->
              {igniter, removed, kept}

            # Through a link, the file is another directory's, which other projects may share.
            through_link?(path) ->
              {igniter, removed, [path | kept]}

            sha256(file_content(igniter, path)) in hashes ->
              {Igniter.rm(igniter, path), MapSet.put(removed, skill), kept}

            true ->
              {igniter, removed, [path | kept]}
          end
        end)

      igniter =
        case Enum.sort(kept) do
          [] ->
            igniter

          kept ->
            Igniter.add_notice(igniter, """
            The skills are the plugins' now, which .claude/settings.json enables:
            /ehos-core:plan, /#{@plugin}:ship, /#{@plugin}:review and
            /#{@plugin}:elixir-anti-patterns-review. The installer removed the copies an earlier
            version wrote, and kept these, which were changed since or are reached through a link
            to a directory other projects may share:

            #{Enum.map_join(kept, "\n", &"  * #{&1}")}

            Delete them to use the plugin's, or keep them as skills of the project's own.
            """)
        end

      if Enum.empty?(removed),
        do: igniter,
        else: Igniter.add_task(igniter, "ehos_app.unlink_skills")
    end

    # Apache-2.0, as ehos-tools and ehos_contract are, for a new project alone: one with a
    # LICENSE of its own keeps it, and one generated earlier without any is not licensed by an
    # upgrade. The holder is the one `--license-holder` names; without it, the placeholder of the
    # license's appendix, so that no application is licensed in someone else's name.
    @license_placeholder "[name of copyright owner]"

    defp license(igniter, generated?, holder) do
      holder = license_holder(holder)

      cond do
        generated? or Igniter.exists?(igniter, "LICENSE") ->
          igniter

        String.contains?(holder, ["\n", "\r"]) ->
          Igniter.add_issue(
            igniter,
            "--license-holder is the name of the copyright holder, on one line. Give it without a line break."
          )

        true ->
          igniter
          |> write_template("license", "LICENSE",
            year: Date.utc_today().year,
            owner: license_owner(holder)
          )
          |> Igniter.add_notice(license_notice(holder))
      end
    end

    defp license_holder(nil), do: ""
    defp license_holder(holder), do: String.trim(holder)

    defp license_owner(""), do: @license_placeholder
    defp license_owner(holder), do: holder

    defp license_notice(""),
      do: """
      LICENSE is the Apache License 2.0, with no copyright holder yet. Before the first push, replace
      #{@license_placeholder} in it with the person or company that owns the application. If the
      application takes other terms, replace LICENSE.
      """

    defp license_notice(holder),
      do: """
      LICENSE is the Apache License 2.0, with #{holder} as the copyright holder.
      If the application takes other terms, change LICENSE before the first push.
      """

    # Whether the example's contract and its implementation, which `AGENTS.md` names, are there,
    # or this run writes them.
    defp example?(igniter, example?) do
      example? == true or
        Enum.all?(["Contracts.Entries", "Entries.Entry"], fn name ->
          module = Igniter.Project.Module.module_name(igniter, name)
          Igniter.exists?(igniter, Igniter.Project.Module.proper_location(igniter, module))
        end)
    end

    # Whether the project has the example's page that issues a command, wherever it is, or this
    # run writes it, as `entry_page/5` decides. A router is asked for only on a run that may
    # write it.
    defp entry_page?(igniter, web, example?) do
      case entry_live(igniter, web) do
        {:example, igniter} ->
          {true, igniter}

        {_own_or_none, igniter} when example? != true ->
          {false, igniter}

        {_own_or_none, igniter} ->
          igniter |> Igniter.Libs.Phoenix.select_router() |> entry_page_written?(web)
      end
    end

    defp entry_page_written?({igniter, nil}, _web), do: {false, igniter}

    defp entry_page_written?({igniter, router}, web) do
      {state, igniter} = entry_page_state(igniter, router, web)
      {state == :write, igniter}
    end

    # Where the example's API test is, while there is one or this run writes it; else nil.
    defp example_api_test(igniter, web, example?) do
      path =
        Igniter.Project.Module.proper_location(igniter, Module.concat(web, EntriesApiTest), :test)

      if example? == true or Igniter.exists?(igniter, path), do: path
    end

    defp through_link?(path) do
      path
      |> Path.dirname()
      |> Path.split()
      |> Enum.scan(&Path.join(&2, &1))
      |> Enum.any?(&match?({:ok, %{type: :symlink}}, File.lstat(&1)))
    end

    defp ignore_plans(igniter) do
      Igniter.create_or_update_file(igniter, ".gitignore", "/.plans/\n", fn source ->
        Rewrite.Source.update(source, :content, &with_plans_ignored/1)
      end)
    end

    defp with_plans_ignored(content) do
      if content =~ ~r{^/?\.plans/?$}m,
        do: content,
        else:
          String.trim_trailing(content) <>
            "\n\n# Working plans, which are history, not current truth.\n/.plans/\n"
    end

    # Igniter puts a child after the one that follows its last `after:` match, and in a project
    # `phx.new` generates, the endpoint follows `EhosContract`: the key store, the health
    # endpoints and the sign-in's client would start after it, and requests be served before
    # they are up. The endpoint goes last. A list of another shape is left alone.
    defp endpoint_last(igniter, endpoint) do
      case Igniter.Project.Application.app_module(igniter) do
        nil ->
          igniter

        app ->
          app = with {module, _} <- app, do: module

          Igniter.Project.Module.find_and_update_module!(
            igniter,
            app,
            &with_endpoint_last(&1, endpoint)
          )
      end
    end

    defp with_endpoint_last(zipper, endpoint) do
      with {:ok, zipper} <- children(zipper),
           list = Igniter.Code.Common.maybe_move_to_single_child_block(zipper),
           [_ | _] = items <- Sourceror.Zipper.node(list),
           index when is_integer(index) <- Enum.find_index(items, &endpoint?(&1, endpoint)),
           true <- index < length(items) - 1,
           {:ok, list} <- Igniter.Code.List.remove_index(list, index) do
        # The node itself, so the comments above it and its spelling go with it.
        Igniter.Code.List.append_to_list(list, Enum.at(items, index))
      else
        _ -> {:ok, zipper}
      end
    end

    # The endpoint as a child: its module, or a tuple of its module and options.
    defp endpoint?(node, endpoint) do
      zipper = Sourceror.Zipper.zip(node)

      module =
        if Igniter.Code.Tuple.tuple?(zipper) do
          case Igniter.Code.Tuple.tuple_elem(zipper, 0) do
            {:ok, element} -> element
            :error -> nil
          end
        else
          zipper
        end

      module != nil and Igniter.Code.Common.nodes_equal?(module, endpoint)
    end

    defp children(zipper) do
      with {:ok, zipper} <- Igniter.Code.Function.move_to_def(zipper, :start, 2),
           {:ok, zipper} <-
             Igniter.Code.Function.move_to_function_call_in_current_scope(
               zipper,
               :=,
               [2],
               fn call ->
                 Igniter.Code.Function.argument_matches_pattern?(
                   call,
                   0,
                   {:children, _, context} when is_atom(context)
                 ) && Igniter.Code.Function.argument_matches_pattern?(call, 1, v when is_list(v))
               end
             ) do
        Igniter.Code.Function.move_to_nth_argument(zipper, 1)
      end
    end

    # Until 0.16.0 the contract library was `eh_os_contract`, from `EmpoweredHouse/eh-os-contract`
    # (https://github.com/EmpoweredHouse/ehos_contract/issues/428), and a project an earlier
    # version generated names it so: in `mix.exs`, its config, code, tests and migrations, and
    # its schema lock. Where each package it has is on a commit an earlier version pinned, or on
    # `main`, the project moves to the new name, as the library's changelog for 0.16.0 says, before
    # the rest of the run reads it; the move of the pins (`contract_deps/2`) then takes it to the
    # release, and the migrations to its tables' versions. A migration keeps its file's name. On
    # a commit of the developer's own, which may not have the new name, nothing is written.
    @former_deps [:eh_os_contract, :eh_os_contract_auth]
    @former_names [
      {"EmpoweredHouse/eh-os-contract", "EmpoweredHouse/ehos_contract"},
      {"repositories: eh-os-contract,", "repositories: ehos_contract,"},
      {"App that reads eh-os-contract and", "App that reads ehos_contract and"},
      {"EhOsContract", "EhosContract"},
      {"eh_os_contract", "ehos_contract"},
      {"EH_OS_CONTRACT", "EHOS_CONTRACT"},
      {"--eh-os-contract-", "--ehos-contract-"}
    ]
    @former_globs ~w(mix.exs .formatter.exs ehos.yaml config/**/*.exs lib/**/*.ex lib/**/*.exs
                     lib/**/*.heex test/**/*.ex test/**/*.exs priv/*/migrations/*.exs
                     priv/*/seeds.exs assets/css/**/*.css)
    @former_schema_lock "eh_os_contract.lock"
    @former_review_workflow ".github/workflows/review.yml"

    defp former_library(igniter) do
      former =
        for name <- @former_deps,
            {:ok, dep} <- [Igniter.Project.Deps.get_dep(igniter, name)],
            is_binary(dep),
            do: {name, dep |> dep_opts() |> earlier?()}

      cond do
        former == [] ->
          igniter |> former_review_workflow() |> former_schema_lock()

        Enum.all?(former, &elem(&1, 1)) ->
          igniter |> renamed() |> former_review_workflow() |> former_schema_lock()

        true ->
          Igniter.add_issue(igniter, """
          #{Enum.map_join(former, " and ", &elem(&1, 0))} in mix.exs: the contract
          library under its name before 0.16.0, on a source or a commit this version of ehos_app
          does not know, so nothing was changed. This ehos_app installs it as ehos_contract, from
          EmpoweredHouse/ehos_contract. Move the project to the new name as ehos_contract's
          CHANGELOG.md says for 0.16.0, or put the packages on a commit an earlier ehos_app
          pinned, then run the installer again.
          """)
      end
    end

    defp renamed(igniter) do
      igniter = Enum.reduce(@former_globs, igniter, &Igniter.include_glob(&2, &1))

      paths =
        for source <- igniter.rewrite,
            path = Rewrite.Source.get(source, :path),
            former_glob?(path),
            content = Rewrite.Source.get(source, :content),
            Enum.any?(@former_names, fn {from, _to} -> String.contains?(content, from) end),
            do: path

      igniter =
        Enum.reduce(paths, igniter, fn path, igniter ->
          Igniter.update_file(igniter, path, fn source ->
            Rewrite.Source.update(source, :content, &renamed_text/1)
          end)
        end)

      Igniter.add_notice(igniter, """
      The contract library is ehos_contract from 0.16.0, no longer eh_os_contract: the
      installer renamed it in #{Enum.join(Enum.sort(paths), ", ")}, as ehos_contract's
      CHANGELOG.md says for 0.16.0. A file of another kind that names it is yours to change.
      Where EH_OS_CONTRACT_KEK was set, set EHOS_CONTRACT_KEK to the same value: with another
      key, the application cannot read the data it encrypted. People signed in to the
      application sign in once more.
      """)
    end

    # The review workflow of an earlier version, once the developer changed it: its token reaches
    # the repository under its old name alone, so on the new name its `deps.get` fails. Renamed
    # also in a project the developer moved to the new name by hand. One still as that version
    # wrote it is `review_workflow/1`'s to replace.
    defp former_review_workflow(igniter) do
      igniter = Igniter.include_existing_file(igniter, @former_review_workflow, required?: false)

      content = file_content(igniter, @former_review_workflow)

      if content =~ "EmpoweredHouse/eh-os-contract" and
           sha256(content) not in @earlier_review_workflows do
        igniter
        |> Igniter.update_file(@former_review_workflow, fn source ->
          Rewrite.Source.update(source, :content, &renamed_text/1)
        end)
        |> Igniter.add_notice("""
        #{@former_review_workflow} gives its token to ehos_contract, the contract library's
        repository since it was renamed from eh-os-contract.
        """)
      else
        igniter
      end
    end

    # docs/platform-issues.md is the developer's once written, but the sentence that names who keeps
    # it named `ehos-app`'s retro, which ehos-app 0.16.0 no longer has (ehos-tools#1518). Only that
    # sentence, as the installer wrote it, changes, and not through a symbolic link, whose target
    # can be another checkout's. Where the file still names the skill, a notice says so. A real
    # upgrade has not read the file yet, so it is read first.
    @former_platform_issues_retro "`/ehos-app:retro` keeps it."

    defp platform_issues_retro(igniter) do
      path = "docs/platform-issues.md"
      igniter = Igniter.include_existing_file(igniter, path)
      content = file_content(igniter, path)

      revised =
        if linked?(path),
          do: content,
          else:
            String.replace(content, @former_platform_issues_retro, "`/ehos-core:retro` keeps it.")

      igniter
      |> revised_file(path, content, revised)
      |> retro_notice(path, String.contains?(revised, "ehos-app:retro"))
    end

    defp revised_file(igniter, _path, content, content), do: igniter

    defp revised_file(igniter, path, _content, revised),
      do: Igniter.update_file(igniter, path, &Rewrite.Source.update(&1, :content, revised))

    defp retro_notice(igniter, _path, false), do: igniter

    defp retro_notice(igniter, path, true) do
      Igniter.add_notice(igniter, """
      #{path} names `/ehos-app:retro`, a skill the ehos-app plugin no longer has. Name
      `/ehos-core:retro` in its place: it keeps that file now.
      """)
    end

    # test/conventions_test.exs is the developer's once written, but it asked each module for the
    # marker of a contract's part under its name before ehos_contract 0.16.0, which no module
    # has: every read model and query that uses Ecto.Query was a stray (ehos-tools#1402). Only that
    # name changes, and only where it is code, so the developer's lists, comments and strings
    # stay. Not through a symbolic link, whose target can be another checkout's.
    @former_marker :__eh_os_implementation__
    @marker :__ehos_implementation__

    defp conventions_marker(igniter) do
      path = "test/conventions_test.exs"
      igniter = Igniter.include_existing_file(igniter, path)
      content = file_content(igniter, path)

      case {former_markers(content), linked?(path)} do
        {[], _linked?} ->
          igniter

        {_places, true} ->
          Igniter.add_notice(igniter, """
          #{path} asks for `#{@former_marker}/0`, which ehos_contract names
          `#{@marker}/0` since 0.16.0, so it takes each read model and query that uses
          Ecto.Query for a stray. The file is reached through a symbolic link, so the installer
          did not change it: change the name in the file the link points to.
          """)

        {places, false} ->
          revised_file(igniter, path, content, rename_marker(content, places))
      end
    end

    # Where the code has the name, as an atom or a call, by line and column. A file that does not
    # parse never gets here: Igniter raises when it reads one.
    defp former_markers(content) do
      {_quoted, places} =
        content
        |> Code.string_to_quoted!(
          columns: true,
          emit_warnings: false,
          literal_encoder: &{:ok, {:__block__, &2, [&1]}}
        )
        |> Macro.prewalk([], &{&1, former_marker(&1) ++ &2})

      places
    end

    defp former_marker({:__block__, meta, [@former_marker]}),
      do: [{meta[:line], meta[:column]}]

    defp former_marker({{:., _, [_module, @former_marker]}, meta, _args}),
      do: [{meta[:line], meta[:column]}]

    defp former_marker({@former_marker, meta, _args}), do: [{meta[:line], meta[:column]}]
    defp former_marker(_node), do: []

    # An atom's column is its colon's, so the name is the first one from the column on.
    defp rename_marker(content, places) do
      lines = String.split(content, "\n")

      places
      |> Enum.uniq()
      |> Enum.sort(:desc)
      |> Enum.reduce(lines, fn {line, column}, lines ->
        List.update_at(lines, line - 1, fn text ->
          {before, rest} = String.split_at(text, column - 1)

          before <>
            String.replace(rest, to_string(@former_marker), to_string(@marker), global: false)
        end)
      end)
      |> Enum.join("\n")
    end

    # The schema lock under the library's name before 0.16.0 holds the fields old rows were
    # written with, so it moves to the new name rather than a new lock being recorded: also in a
    # project the developer moved to the new name by hand. One that has both keeps both.
    defp former_schema_lock(igniter) do
      if Igniter.exists?(igniter, @former_schema_lock) and
           not Igniter.exists?(igniter, @schema_lock) do
        igniter
        |> Igniter.move_file(@former_schema_lock, @schema_lock)
        |> Igniter.add_notice("""
        #{@former_schema_lock} is #{@schema_lock}, the contract library's name for it from
        0.16.0. It keeps every event's fields as they were recorded.
        """)
      else
        igniter
      end
    end

    defp renamed_text(content) do
      Enum.reduce(@former_names, content, fn {from, to}, content ->
        String.replace(content, from, to)
      end)
    end

    defp former_glob?(path) do
      path in ["mix.exs", ".formatter.exs", "ehos.yaml"] or
        (String.starts_with?(path, ["config/", "lib/", "test/"]) and
           Path.extname(path) in [".ex", ".exs", ".heex"]) or
        path =~ ~r{\Apriv/[^/]+/(migrations/[^/]+|seeds)\.exs\z} or
        (String.starts_with?(path, "assets/css/") and Path.extname(path) == ".css")
    end

    # Which commit of ehos_contract each package is on: none yet, the release this version
    # pins, `main` or a commit an earlier version wrote, or another the project chose, a path or
    # another branch included.
    defp contract_pins(igniter) do
      Map.new([:ehos_contract, :ehos_contract_auth], &{&1, contract_pin(igniter, &1)})
    end

    defp contract_pin(igniter, name) do
      case Igniter.Project.Deps.get_dep(igniter, name) do
        {:ok, dep} when is_binary(dep) ->
          opts = dep_opts(dep)

          cond do
            on_release?(opts) -> :current
            earlier?(opts) -> :earlier
            true -> :other
          end

        _none ->
          :none
      end
    end

    # A package on `main` or an earlier commit is asked before it is moved to the release, unless
    # `--yes`.
    # One on another commit keeps it: it may be later than any this version knows. Declined,
    # the move would leave the rest written against a commit without the verifier's version 3
    # or the sign-in's modules, so nothing is written.
    defp contract_deps(igniter, pins) do
      yes? = igniter.args.options[:yes]
      deps = [@ehos_contract, @ehos_contract_auth]
      {kept, moved} = Enum.split_with(deps, &(pins[elem(&1, 0)] == :other))

      igniter =
        Enum.reduce(moved, igniter, &Igniter.Project.Deps.add_dep(&2, &1, yes?: yes?))

      declined = Enum.reject(moved, &pinned_here?(igniter, elem(&1, 0)))
      from_commit = Enum.filter(moved, &(pins[elem(&1, 0)] == :earlier))

      if declined != [] do
        Igniter.add_issue(igniter, """
        #{names(declined)} not moved to ehos_contract's release #{@ehos_contract_release},
        which this ehos_app is written for, so nothing was changed. Run the installer again and
        accept the move, or pass --yes.
        """)
      else
        igniter
        |> then(&if(kept == [], do: &1, else: kept_warning(&1, kept)))
        |> then(&if(from_commit == [], do: &1, else: moved_notice(&1, from_commit)))
      end
    end

    defp kept_warning(igniter, kept) do
      left =
        Enum.join([
          engine_left(kept),
          verifier_left(kept),
          development_left(igniter, kept),
          bus_left(igniter, kept),
          seed_left(igniter, kept)
        ])

      Igniter.add_warning(igniter, """
      #{names(kept)} on a source or a commit of ehos_contract that this version of ehos_app
      does not know, so it was left as it is. This ehos_app is written for ehos_contract's
      release #{@ehos_contract_release} (#{@ehos_contract_ref}); signing people in through
      EHOS needs #{@ehos_contract_minimum} or a later commit.#{left}
      """)
    end

    # The engine's migrations go to `@engine_version` whatever commit the project keeps, which
    # may be a later one: an earlier engine refuses that version when it migrates or starts.
    defp engine_left(kept) do
      if List.keymember?(kept, :ehos_contract, 0) do
        """

        The engine's migrations go to version #{@engine_version} of its tables, which needs
        ehos_contract #{@engine_version_release} or a later commit: an earlier engine refuses it.\
        """
      end
    end

    # The verifier's migrations go to `@verifier_version` whatever commit the project keeps, as
    # the engine's do: an earlier verifier fails that migration.
    defp verifier_left(kept) do
      if List.keymember?(kept, :ehos_contract_auth, 0) do
        """

        The verifier's migrations go to version #{@verifier_version} of its tables, which needs
        ehos_contract_auth #{@verifier_version_release} or a later commit: an earlier verifier fails it.\
        """
      end
    end

    # Only where the project does not have it already, from a run on the release.
    defp bus_left(igniter, kept) do
      if List.keymember?(kept, :ehos_contract, 0) and
           not Igniter.Project.Deps.has_dep?(igniter, :ehos_bus) do
        """

        Events between applications were not set up: ehos_bus, the adapter to the bus proxy EHOS
        gives in production, and the bus in memory in development and the tests. Run the
        installer again once the project is on ehos_contract's release.\
        """
      end
    end

    # An engine from 0.23.0 refuses the seed under Mix without the line, and one before it stops
    # on the unknown key, so the run cannot tell which a commit of the project's own needs.
    defp seed_left(igniter, kept) do
      if List.keymember?(kept, :ehos_contract, 0) and
           not Igniter.Project.Config.configures_key?(
             igniter,
             "dev.exs",
             :ehos_contract,
             :allow_seed
           ) do
        """

        The seed was not allowed in development and the tests: from ehos_contract's release
        v0.23.0, the engine refuses it there without `config :ehos_contract, allow_seed: true` in
        config/dev.exs and config/test.exs. Add the line once the project is on that release, or
        run the installer again then.\
        """
      end
    end

    # Only where the project does not have it already, from a run on the release.
    defp development_left(igniter, kept) do
      if List.keymember?(kept, :ehos_contract_auth, 0) and
           not Igniter.Project.Config.configures_key?(
             igniter,
             "dev.exs",
             :ehos_contract_auth,
             :development
           ) do
        """

        The development sign-in, which ehos_contract_auth has from that release, was not added:
        once the project is on that release, run the installer again, or add the mode as
        ehos_contract_auth's docs/development.md says.\
        """
      end
    end

    # Mix keeps a locked commit only while the lock's options match `mix.exs`, so the new `ref:`
    # makes the next `deps.get` take the release's commit.
    defp moved_notice(igniter, moved) do
      Igniter.add_notice(igniter, """
      #{names(moved)} moved from ehos_contract's main, or the commit an earlier ehos_app
      pinned, to its release #{@ehos_contract_release}, commit #{@ehos_contract_ref}
      (ehos-tools' T-11). The next `mix deps.get` takes that commit into mix.lock, which may be
      older than the one main had locked: read the diff of mix.lock before committing it.

      From 0.3.0, ehos_contract's 0.4.0 to 0.7.0 change what a project must do (their release
      notes say how): the engine's tables move to version 4, and the release before them must be
      stopped before they move, since it does not refuse the newer tables; every contract's
      version moves once, and read models are marked stale; a contract's own `process`, stage
      groups and `terminal:` no longer compile, and a run is a module of its own,
      `use EhosContract.Process`; a duration longer than 100 years no longer compiles; and
      ehos_contract.lock holds every event's fields, recorded before any event changes.

      ehos_contract's 0.14.0, 0.15.0 and 0.16.0 change what a project must do; their release
      notes list each change. Among them: the engine's tables move to version 7, through a
      migration this run adds where none goes there yet, and the engine does not start before it
      runs; a release on an earlier ehos_contract does not start on version 7
      either, so stop it before the migration runs, and to go back to it, roll the migration back
      with the new release first; an append wakes the subscriptions when it commits, through
      Oban's Postgres notifier on Oban's prefix, and otherwise waits for their poll, now every 30
      seconds, so a project that gave Oban another notifier or prefix, or whose schema's name is
      44 bytes or longer, gives the `EhosContract` child in application.ex a lower
      `subscription_poll:`;
      `EhosContract.Plug` refuses a command or a recorded event that is not JSON, so a test or a
      caller of `/api` sends `content-type: application/json`, which the example's test of `/api`
      that an earlier ehos_app wrote with --example does not; and a project with personal data
      reads the changes to the rewrap and to a data key that does not unwrap at boot. Nothing
      asks it, but `EhosContract.call/3` now reads a form's params with `form: true`, so a
      context need not convert a form's text by hand
      (deps/ehos_contract/packages/ehos_contract/docs/forms.md).

      ehos_contract's 0.18.0 changes what a project must do too: a query's param that a query
      string cannot carry, such as a list of values made of fields, no longer compiles; and the
      engine does not start with a key in `config :ehos_contract` that looks like a misspelling
      of `EhosContract.Testing`.

      ehos_contract's 0.19.0 changes what a project must do too: the library builds the name of a
      published event from the domain's name, the publication and its version, so a `publish`
      that names itself with `as:` and a `subscribe` named by a string no longer compile;
      ehos_contract.lock records each publication's fields beside the events, so run
      `mix ehos_contract.schema` once the project compiles and commit the file; and the manifest
      of a project whose contracts publish an event, or subscribe to one that a policy handles,
      is `ehos.manifest/v10`, which EHOS 0.33.0 and later deploy.

      ehos_contract's 0.20.0 asks nothing of a project. It lets a project open its capabilities
      to an AI assistant. Each capability stays hidden until its contract or the domain
      implements `EhosContract.Assistant`, and `mix ehos_contract.check` gives a notice until
      then. The domain of a new project opens them all. To open them in this project, read "Open
      a capability to an AI assistant" in deps/ehos_contract/packages/ehos_contract/docs/contract.md.

      ehos_contract's 0.21.0 changes the bundle: `mix ehos_contract.bundle` writes
      `ehos.bundle/v3`, with the assistant document `ehos.assistant.json`, and only for the
      domain that the manifest names. `ehosctl` reads it from 0.61.0, and the CI workflow of this
      ehos_app installs one that does. If this run left your workflow as it is, move its
      `ehosctl` to 0.61.0 or later. An EHOS that does not read `ehos.bundle/v3` gets the build
      without the document. Code that calls `EhosContract.Auth.Bundle.index/3` calls `index/4` now.

      ehos_contract's 0.22.0 records the client of each call, and who acted for its subject, in
      the metadata of each event the call appends and on its command's row. The engine's tables
      move to version #{@engine_version} and the verifier's to version #{@verifier_version}, through the migrations this run
      adds where none goes there yet. Run them before the release starts, which it does not do on
      older tables, and stop a release on an earlier ehos_contract before they run, since it does
      not start on version #{@engine_version} either. `EhosContract.Actor.credential/4` raises on a subject that
      is not UTF-8, holds a NUL or is longer than 255 bytes, and `EhosContract.Auth.verify/2`
      refuses such a credential.

      ehos_contract's 0.23.0 accepts the domain's seed actor only in the seed run that EHOS
      marks from its release after 0.41.0, or under Mix in `:dev` or `:test` where
      `config :ehos_contract, allow_seed: true` allows it. This run adds that line to
      config/dev.exs and config/test.exs; never move it to config/config.exs. On an EHOS that
      does not mark the seed run, the seed fails and an ephemeral environment does not start.
      The seed's `records:` can list an event that only an outside system sends:
      /ehos-app:sample-data says how.
      """)
      |> contracts_before_processes()
      |> self_named_publications()
    end

    # A contract that still declares its own `process` or an event `terminal:`, which
    # ehos_contract 0.4.0 and later refuse to compile: the developer's to change, so it is said
    # rather than edited.
    defp contracts_before_processes(igniter) do
      igniter = Igniter.include_glob(igniter, "lib/*/contracts/**/*.ex")

      old =
        for source <- igniter.rewrite,
            path = Rewrite.Source.get(source, :path),
            path =~ ~r{^lib/[^/]+/contracts/},
            content = Rewrite.Source.get(source, :content),
            content =~ ~r/^\s*process\s+:\w+/m or content =~ ~r/\bterminal:\s*true\b/,
            do: path

      if old == [],
        do: igniter,
        else:
          Igniter.add_warning(igniter, """
          #{Enum.join(Enum.sort(old), ", ")} declares a `process` of its own or an event
          `terminal:`, which ehos_contract #{@ehos_contract_release} refuses to compile. Remove
          them, and write the run as a module of its own, `use EhosContract.Process`, as
          deps/ehos_contract/packages/ehos_contract/docs/process.md says.
          """)
    end

    # A `publish` that names itself with `as:`, as the example an earlier ehos_app wrote with
    # --example does, or a `subscribe` named by a string: ehos_contract 0.19.0 refuses both. The
    # built name differs from the one the project published, so its subscribers and its relay
    # move with it, which is the developer's to plan: it is said rather than edited.
    defp self_named_publications(igniter) do
      igniter = Igniter.include_glob(igniter, "lib/**/*.ex")

      old =
        for source <- igniter.rewrite,
            path = Rewrite.Source.get(source, :path),
            String.starts_with?(path, "lib/"),
            source |> Rewrite.Source.get(:content) |> names_publication?(),
            do: path

      if old == [],
        do: igniter,
        else:
          Igniter.add_warning(igniter, """
          #{Enum.join(Enum.sort(old), ", ")}: a `publish` with `as:` or a `subscribe` named by a
          string, which ehos_contract #{@ehos_contract_release} refuses to compile. Take `as:`
          out: the library names the event `<domain>.<publication>.v<version>`, so
          `publish :entry_recorded` publishes `<domain>.entry_recorded.v1`. Subscribe as
          `subscribe {:<domain>, :entry_recorded, 1}`, with a domain name that has a dash
          quoted, `{:"my-shop", :entry_recorded, 1}`. A name that changes moves the publisher
          and its subscribers together, and the relay of a renamed publication starts at the
          head of the log, so let the old relay publish what it holds before you deploy;
          ehos_contract's CHANGELOG.md for 0.19.0 says how.
          """)
    end

    # Only a file that uses EhosContract.Contract by that name counts: a `subscribe("topic")` of
    # PubSub's elsewhere in `lib/` is not the contract's. A contract that reaches the DSL through
    # an alias or a macro of the project's, or a `subscribe` named by an attribute, is missed, and
    # another module in a contract's file is taken for it: the warning only gets ahead of the
    # compiler, whose error names the line either way.
    defp names_publication?(content) do
      case Code.string_to_quoted(content, emit_warnings: false) do
        {:ok, ast} -> ast |> Macro.prewalk(%{}, &named_publication/2) |> elem(1) |> both?()
        {:error, _unparsed} -> false
      end
    end

    defp both?(%{contract: true, named: true}), do: true
    defp both?(_found), do: false

    defp named_publication(
           {:use, _meta, [{:__aliases__, _, [:EhosContract, :Contract]} | _opts]} = node,
           found
         ),
         do: {node, Map.put(found, :contract, true)}

    # Options and a `do` block given together are two arguments.
    defp named_publication({:publish, _meta, [_name | args]} = node, found) do
      named? = Enum.any?(args, &(is_list(&1) and self_named?(&1)))
      {node, if(named?, do: Map.put(found, :named, true), else: found)}
    end

    defp named_publication({:subscribe, _meta, [name | _rest]} = node, found),
      do: {node, if(string?(name), do: Map.put(found, :named, true), else: found)}

    defp named_publication(node, found), do: {node, found}

    # `as:` among the options, or `as "..."` in a `do` block, which Spark takes too.
    defp self_named?(opts) do
      Keyword.has_key?(opts, :as) or
        opts |> Keyword.get(:do) |> Macro.prewalk(false, &as_call/2) |> elem(1)
    end

    defp as_call({:as, _meta, [_name]} = node, _found?), do: {node, true}
    defp as_call(node, found?), do: {node, found?}

    # A literal, an interpolated or concatenated string, or a string sigil: what the old
    # `subscribe` took.
    defp string?(name) when is_binary(name), do: true
    defp string?({:<<>>, _meta, _parts}), do: true
    defp string?({:<>, _meta, _parts}), do: true
    defp string?({sigil, _meta, _args}) when sigil in [:sigil_s, :sigil_S], do: true
    defp string?(_name), do: false

    defp names(deps) do
      case Enum.map(deps, &elem(&1, 0)) do
        [one] -> "#{one} was"
        many -> Enum.join(many, " and ") <> " were"
      end
    end

    defp pinned_here?(igniter, name) do
      case Igniter.Project.Deps.get_dep(igniter, name) do
        {:ok, dep} when is_binary(dep) -> dep |> dep_opts() |> on_release?()
        _none -> false
      end
    end

    # A dependency's options, read as code from its text in `mix.exs`: a literal keyword list
    # last in the tuple, or none. A substring match would take a fork named
    # `ehos_contract-fork`, or a comment, for ehos_contract.
    defp dep_opts(dep) do
      case Code.string_to_quoted(dep, emit_warnings: false) do
        {:ok, {_name, opts}} when is_list(opts) -> literal_opts(opts)
        {:ok, {:{}, _, [_name, _requirement, opts]}} when is_list(opts) -> literal_opts(opts)
        _other -> []
      end
    end

    defp literal_opts(opts) do
      if Keyword.keyword?(opts), do: Enum.filter(opts, fn {_, v} -> is_binary(v) end), else: []
    end

    # By `github:`, or by a `git:` URL over HTTPS or SSH, with `.git` or without; under the
    # repository's name or the one it had before 0.16.0, which GitHub forwards.
    defp ehos_contract?(opts) do
      String.downcase(opts[:github] || "") in ~w(empoweredhouse/ehos_contract empoweredhouse/eh-os-contract) or
        (opts[:git] || "") =~
          ~r{\A(git@github\.com:|https://github\.com/)EmpoweredHouse/(ehos_contract|eh-os-contract)(\.git)?\z}i
    end

    defp on_release?(opts), do: ehos_contract?(opts) and opts[:ref] == @ehos_contract_ref

    defp earlier?(opts) do
      ehos_contract?(opts) and
        (opts[:branch] == "main" or opts[:ref] in @earlier_ehos_contract_refs)
    end

    # Whether the project migrated the engine's tables before this run, and none of its
    # migrations goes to `@engine_version` yet: read as `verifier_behind?/2` reads the verifier's.
    defp engine_behind?(igniter, repo) do
      sources = migration_sources(igniter, repo)

      Enum.any?(sources, fn {path, _} ->
        String.ends_with?(path, ["_add_ehos_contract.exs", "_add_eh_os_contract.exs"])
      end) and
        not Enum.any?(sources, fn {_path, content} ->
          migrates_to?(content, [:EhosContract, :Migrations], @engine_version)
        end)
    end

    defp migration_sources(igniter, repo) do
      dir = "priv/#{repo |> Module.split() |> List.last() |> Macro.underscore()}/migrations/"
      igniter = Igniter.include_glob(igniter, dir <> "*.exs")

      for source <- igniter.rewrite,
          path = Rewrite.Source.get(source, :path),
          String.starts_with?(path, dir),
          do: {path, Rewrite.Source.get(source, :content)}
    end

    # Whether the project migrated the verifier's tables before this run, in the chosen repo's
    # migrations, and none of its migrations goes to this version's yet. A comment naming the
    # call is not a migration that makes it.
    defp verifier_behind?(igniter, repo) do
      sources = migration_sources(igniter, repo)

      Enum.any?(sources, fn {path, _} ->
        String.ends_with?(path, ["_add_ehos_contract_auth.exs", "_add_eh_os_contract_auth.exs"])
      end) and
        not Enum.any?(sources, fn {_path, content} ->
          migrates_to?(content, [:EhosContract, :Auth, :Migrations], @verifier_version)
        end)
    end

    # Whether a migration calls `module.up/1` with `version`, read as code: however it is laid
    # out, and never from a comment. A call through an alias or a pipe is not recognised, which
    # adds an upgrade migration that does nothing, since `up/1` leaves a database already at the
    # version alone. One that does not parse calls nothing.
    defp migrates_to?(content, module, version) do
      case Code.string_to_quoted(content, emit_warnings: false) do
        {:ok, quoted} ->
          quoted
          |> Macro.prewalk(false, fn
            {{:., _, [{:__aliases__, _, ^module}, :up]}, _, [opts]} = node, found ->
              {node, found or (Keyword.keyword?(opts) and opts[:version] == version)}

            node, found ->
              {node, found}
          end)
          |> elem(1)

        {:error, _} ->
          false
      end
    end

    # `ehos.yaml` is written once and then the developer's, so one from an earlier version
    # is left as it is, and the developer told what signing people in needs of it.
    # 0.2.0 to 0.8.1 wrote a copy of the schema into `.ehos/` and pointed `ehos.yaml`'s comment
    # at it. A copy that is still EHOS's is removed, and the comment that names it points at the
    # same version in `ehos_contract_auth` instead; the file's `schema:` is the developer's, and
    # is not moved. A copy that was changed stays, and so does the comment. A comment that names a
    # copy already gone is pointed past it too, and once no copy is left the header that described
    # one is this version's: 0.9 removed the copies, and left the comment of a file with CRLF line
    # ends, and every file's header, as they were.
    defp retire_schema_copies(igniter) do
      @ehos_yaml_schema_copies
      |> Enum.reduce(igniter, &retire_schema_copy/2)
      |> current_header()
    end

    defp retire_schema_copy({copy, hash}, igniter) do
      cond do
        Igniter.exists?(igniter, copy) ->
          igniter = Igniter.include_existing_file(igniter, copy)

          if sha256(file_content(igniter, copy)) == hash,
            do: igniter |> Igniter.rm(copy) |> point_at_dependency(copy),
            else: igniter

        String.contains?(file_content(igniter, "ehos.yaml"), copy) ->
          point_at_dependency(igniter, copy)

        true ->
          igniter
      end
    end

    defp current_header(igniter) do
      if Igniter.exists?(igniter, "ehos.yaml") and
           not Enum.any?(Map.keys(@ehos_yaml_schema_copies), &Igniter.exists?(igniter, &1)) do
        Igniter.update_file(igniter, "ehos.yaml", fn source ->
          Rewrite.Source.update(source, :content, &with_current_header/1)
        end)
      else
        igniter
      end
    end

    # The schema of the version of `ehos.yaml` this installer writes.
    defp current_schema,
      do: EhosApp.ehos_yaml_version() |> String.split("/") |> List.last() |> ehos_yaml_schema()

    # The comment 0.2.0 to 0.8.1 wrote on top of `ehos.yaml`, which names the copy in `.ehos/`.
    # Once the copy is gone it becomes the one this version writes, while it is still word for
    # word that comment.
    @ehos_yaml_header_08 """
    # What this application needs from EHOS in order to run, and nothing about how EHOS provides
    # it. EHOS defines this format: the schema beside it, in .ehos/, is a copy of the one it
    # publishes, and https://github.com/empoweredhouse/eh-os/blob/main/docs/ehos-yaml.md explains
    # every field. The application's name is its contract domain's, so it is not written here.
    """

    defp point_at_dependency(igniter, copy) do
      "ehos.yaml." <> file = Path.basename(copy)
      schema = file |> Path.rootname() |> ehos_yaml_schema()

      if Igniter.exists?(igniter, "ehos.yaml") do
        igniter =
          Igniter.update_file(igniter, "ehos.yaml", fn source ->
            Rewrite.Source.update(source, :content, &point_at(&1, copy, schema))
          end)

        if String.contains?(file_content(igniter, "ehos.yaml"), copy),
          do:
            Igniter.add_warning(igniter, """
            ehos.yaml names #{copy}, a copy of EHOS's schema an earlier version wrote, which is
            gone. An editor finds the same schema at #{schema}: point the comment
            `# yaml-language-server: $schema=` there.
            """),
          else: igniter
      else
        igniter
      end
    end

    defp point_at(content, copy, schema) do
      comment = ~r/^(# yaml-language-server: \$schema=)#{Regex.escape(copy)}(\r?)$/m
      Regex.replace(comment, content, "\\1#{schema}\\2")
    end

    defp with_current_header(content) do
      newline = if content =~ "\r\n", do: "\r\n", else: "\n"
      old_header = String.replace(@ehos_yaml_header_08, "\n", newline)

      new_header =
        "ehos.yaml"
        |> render(
          web_port: @web_port,
          health_port: @health_port,
          version: "",
          schema: "",
          app: "",
          seed: ""
        )
        |> String.split("# yaml-language-server:", parts: 2)
        |> hd()
        |> String.replace("\n", newline)

      String.replace(content, old_header, new_header, global: false)
    end

    defp older_ehos_yaml(igniter) do
      igniter = Igniter.include_existing_file(igniter, "ehos.yaml")

      with {:ok, source} <- Rewrite.source(igniter.rewrite, "ehos.yaml"),
           content = Rewrite.Source.get(source, :content),
           false <- content =~ ~r/^sign_in:/m do
        Igniter.add_warning(igniter, """
        ehos.yaml declares no `sign_in`, so EHOS gives the application nothing to sign people in
        with: it starts, and signs nobody in to its pages. To sign people in, make it
        `schema: #{EhosApp.ehos_yaml_version()}`, point its schema comment at
        #{current_schema()},
        and add `sign_in: {}` beside `serves:`.
        """)
      else
        _ -> igniter
      end
    end

    # An `ehos.yaml/v3` to `v6` moves to the version this installer writes, v7, which may say the
    # CPU and memory the workload asks for (eh-os D-143): its `schema:` and the schema comment's
    # version. Each later version only added keys, so the file means what it meant. A v3 also
    # gets v4's seed beside `migrate:` when the file names none (eh-os D-98), written there only
    # after a `migrate:` whose value is one flow sequence on its line, the form every version
    # wrote. Every other key and comment stays as the developer left it, and a file whose
    # `migrate:` has another form is told how to add the seed. An older version is
    # `older_ehos_yaml/1`'s to warn of. A file is moved back to v7 at every run, as the template
    # writes it (eh-os D-143). With `ehos_contract_auth` on a source of the project's own, which
    # may carry no v7 schema, so that its manifest task could not read the file, a v3 moves to v4
    # with its seed, as before v7, and a v4 to v6 stays; the developer is told.
    defp ehos_yaml_current(igniter, app, seed, repo, move?) do
      igniter = Igniter.include_existing_file(igniter, "ehos.yaml")
      line = ~s|seed: [/app/bin/#{app}, eval, "#{inspect(seed)}.run()"]|
      migrate = ~r/^([ \t]+)(migrate:[ \t]*\[[^\]\r\n]*\][ \t]*(?:#[^\r\n]*)?)(\r?\n|\z)/m

      with {:ok, source} <- Rewrite.source(igniter.rewrite, "ehos.yaml"),
           content = Rewrite.Source.get(source, :content),
           [_line, from] <-
             Regex.run(~r/^schema: ehos\.yaml\/(v[3-6])(?=[ \t]*(?:#[^\r\n]*)?\r?$)/m, content),
           true <- move? or from == "v3" or kept_ehos_yaml(igniter, from) do
        {current, deploy} =
          if move?, do: {EhosApp.ehos_yaml_version(), "0.21"}, else: {"ehos.yaml/v4", "0.9"}

        "ehos.yaml/" <> current_file = current
        seeded? = from != "v3" or content =~ ~r/^[ \t]+seed:/m

        move = %{
          from: from,
          current: current,
          current_file: current_file,
          adds?: not seeded? and content =~ migrate,
          migrate: migrate,
          line: line,
          content: content,
          now: "ehos.yaml is #{current} now, which EHOS #{deploy} and later deploy",
          seed: seed,
          app: app,
          repo: repo
        }

        igniter
        |> Igniter.update_file(
          "ehos.yaml",
          &Rewrite.Source.update(&1, :content, moved_ehos_yaml(move))
        )
        |> ehos_yaml_notice(move)
      else
        {:kept, igniter} -> igniter
        _ -> igniter
      end
    end

    defp moved_ehos_yaml(%{content: content, from: from} = move) do
      content
      # The `schema:` line and the editor's schema comment alone, each the first of its
      # kind: a `$schema=` the developer wrote anywhere else is theirs. The comment's path is
      # matched lazily within its line, so a long line costs no more than its length.
      |> String.replace(
        ~r/^schema: ehos\.yaml\/#{from}(?=[ \t]*(?:#[^\r\n]*)?\r?$)/m,
        "schema: " <> move.current,
        global: false
      )
      |> String.replace(
        ~r/^(#[ \t]*yaml-language-server:[ \t]*\$schema=\S*?ehos\.yaml\/)#{from}\.json(?=[ \t]*\r?$)/m,
        "\\1#{move.current_file}.json",
        global: false
      )
      |> with_seed(move)
    end

    defp with_seed(content, %{adds?: false}), do: content

    defp with_seed(content, move) do
      Regex.replace(move.migrate, content, &seed_after(&1, &2, &3, &4, move.line), global: false)
    end

    defp seed_after(_all, indent, key, newline, line) do
      ends = if newline == "", do: "\n", else: newline
      indent <> key <> ends <> indent <> line <> newline
    end

    defp ehos_yaml_notice(igniter, move) do
      cond do
        move.from != "v3" ->
          Igniter.add_notice(igniter, """
          #{move.now}; nothing else
          in it changed. It may now say the CPU and memory the workload asks for under
          `needs.compute`.
          """)

        move.adds? ->
          igniter
          |> seed(move.seed, move.app, move.repo, false, false)
          |> Igniter.add_notice("""
          #{move.now}, and names
          `needs.database.seed`: #{inspect(move.seed)}.run/0, which runs priv/repo/seeds.exs in an
          ephemeral environment of EHOS only. /ehos-app:sample-data gives a seed the steps
          that record business facts through the contracts, and its test.
          """)

        move.content =~ ~r/^[ \t]+seed:/m ->
          Igniter.add_notice(igniter, """
          #{move.now}; its `seed:` is kept as it is.
          """)

        true ->
          Igniter.add_warning(igniter, """
          #{move.now}, but
          names no seed, since its `migrate:` is not one sequence on one line. To seed its
          previews, add under `needs.database`: #{move.line}, and that module, as ehos_app's
          priv/templates/ehos_app.install/seed.ex.eex writes it; a later run writes neither.
          """)
      end
    end

    defp kept_ehos_yaml(igniter, from) do
      {:kept,
       Igniter.add_warning(igniter, """
       ehos.yaml stays ehos.yaml/#{from}: ehos_contract_auth is on a source or a commit of
       ehos_contract this ehos_app does not know, which may carry no schema of
       #{EhosApp.ehos_yaml_version()}. Once it does, from ehos_contract's release
       #{@ehos_contract_release}, make it `schema: #{EhosApp.ehos_yaml_version()}` and point its
       schema comment at #{current_schema()} to say the CPU and memory the workload asks for
       under `needs.compute`, which only EHOS 0.21 and later deploy.
       """)}
    end

    # People sign in to the application's pages through EHOS (eh-os D-64), as
    # `ehos_contract_auth`'s README prescribes: the client, started where it is configured;
    # an encrypted session, which holds the sign-in's state, nonce and PKCE verifier between
    # the redirect and the callback; the routes that sign in and out, behind the browser's
    # session and CSRF protection; a pipeline for the pages that need a person; and a way in
    # and out at the top of the root layout, on every page.
    defp sign_in(igniter, app, web, endpoint, development?) do
      module = Igniter.Project.Module.module_name(igniter, "SignIn")

      igniter
      |> create_module(module, "sign_in.ex", module: module)
      |> Igniter.Project.Application.add_new_child(
        {module,
         {:code, quote(do: Application.get_env(unquote(app), EhosContract.Auth.SignIn, []))}},
        after: [EhosContract.Auth]
      )
      |> development_child(module, development?)
      |> sign_in_pages(app, web, endpoint, development?)
    end

    # In every environment: without config/dev.exs's switch the child answers `:ignore`. The
    # address is the one the mode prints its page with, on the port `ehos.yaml` declares.
    defp development_child(igniter, _sign_in, false), do: igniter

    defp development_child(igniter, sign_in, true) do
      Igniter.Project.Application.add_new_child(
        igniter,
        {EhosContract.Auth.Development, [url: "http://localhost:#{@web_port}"]},
        after: [EhosContract.Auth, sign_in]
      )
    end

    # Only where the project serves pages: an endpoint, and a router whose `:browser`
    # pipeline fetches the session and protects from forgery. An API alone has neither.
    defp sign_in_pages(igniter, app, web, endpoint, development?) do
      {endpoint?, igniter} = Igniter.Project.Module.module_exists(igniter, endpoint)
      {igniter, router} = Igniter.Libs.Phoenix.select_router(igniter)
      {igniter, browser?} = browser_pipeline(igniter, router)

      if endpoint? and browser? do
        components = Module.concat(web, SignInComponents)
        # The way in and out is put on the root layout once, with its module: where the
        # developer moves it since is theirs.
        {placed?, igniter} = Igniter.Project.Module.module_exists(igniter, components)

        igniter
        |> encrypted_session(app, endpoint)
        |> host_session(app, endpoint)
        |> sign_in_routes(router)
        |> development_routes(router, development?)
        |> sign_in_components(placed?, components, web)
        |> sign_in_placement(web, components, placed?)
        |> home_and_access(app, web, router)
        |> create_test(Module.concat(web, SignIn), "sign_in_test.exs",
          module: Module.concat(web, SignInTest),
          conn_case: Module.concat(web, ConnCase),
          layouts: Module.concat(web, Layouts),
          components: components,
          router: router,
          app: app
        )
      else
        Igniter.add_warning(igniter, """
        No Phoenix endpoint and router with a `:browser` pipeline were found, so nothing serves
        the pages people sign in to through EHOS. ehos_contract_auth's README, "Signing
        people in", says what to add; until then, remove `sign_in` from ehos.yaml, which asks
        EHOS for a client the application cannot use.
        """)
      end
    end

    defp browser_pipeline(igniter, nil), do: {igniter, false}

    defp browser_pipeline(igniter, router),
      do: Igniter.Libs.Phoenix.has_pipeline(igniter, router, :browser)

    # The cookie is Secure in production itself, where the address is HTTPS, rather than only when
    # `force_ssl` has rewritten the scheme from a proxy's header. Like `force_ssl`, the setting is
    # read at compile time, from config/prod.exs.
    defp encrypted_session(igniter, app, endpoint) do
      igniter
      |> Igniter.Project.Config.configure_new("prod.exs", app, [endpoint, :secure_session], true)
      |> Igniter.Project.Module.find_and_update_module!(endpoint, fn zipper ->
        with {:ok, zipper} <- Igniter.Code.Common.move_to(zipper, &session_options?/1),
             {:ok, zipper} <- attribute_value(zipper),
             {:ok, zipper} <- encryption_salt(zipper),
             {:ok, zipper} <- secure_cookie(zipper, app) do
          {:ok, zipper}
        else
          _ ->
            {:warning,
             "#{inspect(endpoint)} has no `@session_options` list, so its cookie session was " <>
               "not encrypted. Give `Plug.Session` an `encryption_salt:`: signing in keeps " <>
               "its state, nonce and PKCE verifier there."}
        end
      end)
    end

    # A `secure:` already there is the project's, and stays, but for a literal `false`, which would
    # send the cookie over plain http in production too: it gets the production setting.
    defp secure_cookie(zipper, app) do
      secure = secure_setting(app)
      code = Macro.to_string(secure)

      Igniter.Code.Keyword.set_keyword_key(zipper, :secure, secure, fn value ->
        case Sourceror.Zipper.node(value) do
          {:__block__, _meta, [false]} -> {:ok, Igniter.Code.Common.replace_code(value, code)}
          false -> {:ok, Igniter.Code.Common.replace_code(value, code)}
          _theirs -> {:ok, value}
        end
      end)
    end

    defp secure_setting(app),
      do: quote(do: Application.compile_env(unquote(app), [__MODULE__, :secure_session], false))

    # Every application of an installation is under the installation's host, so another one can set
    # a cookie of this one's name with that host as its `Domain`, and a person then works in a
    # session of its choosing (ehos-tools#856). A browser takes a cookie named `__Host-` only when
    # it is Secure, has the path `/` and no domain, and drops any other, which would leave nobody
    # able to sign in. So the name follows the setting that makes the cookie Secure, and a cookie
    # that may not meet the rest, or that something may read by its old name, keeps its name, with
    # a warning.
    defp host_session(igniter, app, endpoint) do
      production = production_setting(igniter, app, endpoint)

      Igniter.Project.Module.find_and_update_module!(igniter, endpoint, fn zipper ->
        code = bare(Sourceror.Zipper.node(zipper))

        with {:ok, list} <- Igniter.Code.Common.move_to(zipper, &session_options?/1),
             {:ok, list} <- attribute_value(list),
             options = bare(Sourceror.Zipper.node(list)),
             true <- Keyword.keyword?(options) do
          host_key(list, options, host_problem(options, code, app, production), app, endpoint)
        else
          _no_list -> unread_name(zipper, host_name?(code), endpoint)
        end
      end)
    end

    # The developer's name for the cookie, after `__Host-` where the setting makes it Secure. A name
    # the project computes, and one with the prefix on a cookie that is always Secure, need nothing.
    defp host_key(zipper, options, nil, app, _endpoint) do
      if is_binary(options[:key]) and not (host_name?(options[:key]) and options[:secure] == true) do
        name = String.replace_prefix(options[:key], @host_prefix, "")
        secure = secure_setting(app)

        code =
          quote(do: if(unquote(secure), do: unquote(@host_prefix <> name), else: unquote(name)))

        Igniter.Code.Keyword.set_keyword_key(
          zipper,
          :key,
          code,
          &{:ok, Igniter.Code.Common.replace_code(&1, Macro.to_string(code))}
        )
      else
        {:ok, zipper}
      end
    end

    defp host_key(_zipper, options, {reason, consequence, fix}, _app, endpoint) do
      {name, consequence} =
        cond do
          host_name?(options[:key]) ->
            {"starts with `__Host-`, but", consequence}

          is_binary(options[:key]) ->
            {"does not start with `__Host-`, because",
             "Another application of the installation can set the cookie."}

          true ->
            {"may not start with `__Host-`, because",
             "Without the prefix, another application of the installation can set the cookie."}
        end

      {:warning,
       """
       The name of the session cookie of #{inspect(endpoint)} #{name}
       #{reason}. #{consequence}
       #{fix}, then run the installer again.
       """}
    end

    # The project names the cookie itself, in code the installer does not read.
    defp unread_name(zipper, true, _endpoint), do: {:ok, zipper}

    defp unread_name(_zipper, false, endpoint) do
      {:warning,
       """
       The installer cannot read or write the name of the session cookie of #{inspect(endpoint)},
       because `@session_options` is not a list written there, and nothing there names a cookie with
       `__Host-`. Without that prefix, another application of the installation can set the cookie.
       Write `@session_options` as a list with a `key:`, and give it to `Plug.Session` and to the
       `session:` of each socket, then run the installer again.
       """}
    end

    # The first thing that keeps the cookie from the prefix: the reason, what follows where the name
    # has the prefix already, and what to do. `nil` where nothing does. A `key:` that the project
    # computes with the prefix is its own answer to where the cookie is Secure.
    defp host_problem(options, endpoint, app, production) do
      (option_problems(options, app, production) ++ use_problems(endpoint))
      |> Enum.find_value(fn {problem?, reason, consequence, fix} ->
        if problem?, do: {reason, consequence, fix}
      end)
    end

    defp option_problems(options, app, production) do
      setting = bare(secure_setting(app))
      {key, secure} = {options[:key], options[:secure]}
      installers? = match?({:if, _, [^setting | _]}, key)
      theirs? = host_name?(key) and not is_binary(key) and not installers?
      dropped = "A browser drops such a cookie, so nobody can sign in."

      [
        {options[:domain] != nil, "`@session_options` sets `domain:`", dropped,
         "Remove `domain:`"},
        {Keyword.get(options, :path, "/") != "/",
         "`@session_options` sets a `path:` other than `\"/\"`", dropped, "Remove `path:`"},
        {extra_problem?(options[:extra]),
         "`@session_options` sets an `extra:` that can hold a domain or a path",
         "A browser drops the cookie if it does, and then nobody can sign in.",
         "Write an `extra:` without them"},
        {secure not in [true, setting] and not theirs?,
         "`@session_options` has a `secure:` of the project's own",
         "Where that is not `true`, a browser drops the cookie, and nobody can sign in.",
         "Set `secure: #{Macro.to_string(secure_setting(app))}`"},
        {not is_binary(key) and not host_name?(key),
         "the `key:` of `@session_options` is not a string", nil, "Write the name as a string"},
        {production != true and
           (secure == setting or installers? or not host_name?(key)),
         "`secure_session:` in `config/prod.exs` is not `true`",
         if(installers?,
           do:
             "Production then uses the name without it, and another application can set the cookie.",
           else: "The cookie is then not `Secure` in production, and a browser drops it."
         ), "Set `secure_session: true` there"}
      ]
    end

    # `extra:` goes into the header as it is written.
    defp extra_problem?(nil), do: false
    defp extra_problem?(extra) when is_binary(extra), do: extra =~ ~r/domain|path/i
    defp extra_problem?(_code), do: true

    # What else in the endpoint writes the cookie or reads it.
    defp use_problems(endpoint) do
      [
        {count(endpoint, &match?({:@, _, [{:session_options, _, [_]}]}, &1)) > 1,
         "`@session_options` is defined more than once",
         "`Plug.Session` or a socket may use another name.", "Define it once"},
        {not session_options_plugged?(endpoint),
         "`Plug.Session` does not take `@session_options` as it is",
         "The plug may set another cookie, without the prefix.",
         "Write `plug Plug.Session, @session_options`"},
        {count(endpoint, &(socket?(&1) and not session_options_socket?(&1))) > 0,
         "a `socket` does not show that it reads the session with `@session_options`",
         "LiveView has no session if the socket reads a cookie of another name.",
         "Write `connect_info: [session: @session_options]` in each `socket`"}
      ]
    end

    # `secure_session:` of the endpoint as prod.exs sets it last; `true`, which
    # `encrypted_session/3` writes, where it is set in no form read here. The file is beside the
    # project's `config_path:`, where Igniter wrote it: an umbrella's child has it at the root.
    defp production_setting(igniter, app, endpoint) do
      endpoint = endpoint |> inspect() |> Code.string_to_quoted!() |> bare()
      config = igniter |> Igniter.Project.Application.config_path() |> Path.dirname()

      {_config, settings} =
        igniter.rewrite
        |> Rewrite.source!(Path.join(config, "prod.exs"))
        |> Rewrite.Source.get(:quoted)
        |> bare()
        |> Macro.prewalk([], fn
          {:config, _, [^app, ^endpoint, options]} = node, found ->
            {node, [{endpoint, options} | found]}

          {:config, _, [^app, options]} = node, found when is_list(options) ->
            {node, Enum.reverse(options) ++ found}

          node, found ->
            {node, found}
        end)

      values =
        for {^endpoint, options} when is_list(options) <- settings,
            {:secure_session, value} <- options,
            do: value

      List.first(values, true)
    end

    # A name with the prefix, or code that writes one, as `host_key/3` does.
    defp host_name?(key) do
      {_key, found?} =
        Macro.prewalk(key, false, fn node, found? ->
          {node, found? or (is_binary(node) and String.starts_with?(node, @host_prefix))}
        end)

      found?
    end

    defp session_options_plugged?(endpoint) do
      plug = {:plug, [], [{:__aliases__, [], [:Plug, :Session]}, @read_session_options]}
      plugs = count(endpoint, &match?({:plug, _, [{:__aliases__, _, [:Plug, :Session]} | _]}, &1))

      plugs > 0 and plugs == count(endpoint, &(&1 == plug))
    end

    defp socket?(node), do: match?({:socket, _, [_path, _socket | _]}, node)

    # Whether each transport of a `socket` is written out, and reads no session but by
    # `@session_options`.
    defp session_options_socket?({:socket, _, [_path, _socket]}), do: true

    defp session_options_socket?({:socket, _, [_path, _socket, options]}) do
      Keyword.keyword?(options) and
        Enum.all?([options[:websocket], options[:longpoll]], &session_options_transport?/1)
    end

    defp session_options_transport?(switch) when is_boolean(switch) or is_nil(switch), do: true

    defp session_options_transport?(options) do
      Keyword.keyword?(options) and is_list(options[:connect_info] || []) and
        Enum.all?(options[:connect_info] || [], fn
          {:session, session} -> session == @read_session_options
          {name, _value} when is_atom(name) -> true
          name -> is_atom(name)
        end)
    end

    defp count(code, fun) do
      {_code, count} =
        Macro.prewalk(code, 0, fn node, count ->
          {node, if(fun.(node), do: count + 1, else: count)}
        end)

      count
    end

    # Code with neither its metadata nor the blocks Sourceror wraps its literals in, to compare.
    defp bare(code) do
      Macro.postwalk(code, fn
        {:__block__, _meta, [node]} -> node
        {name, _meta, context} when is_atom(context) -> {name, [], nil}
        {name, _meta, args} -> {name, [], args}
        node -> node
      end)
    end

    # A salt already there is the project's, and stays.
    defp encryption_salt(zipper),
      do: Igniter.Code.Keyword.set_keyword_key(zipper, :encryption_salt, salt(), &{:ok, &1})

    defp session_options?(zipper),
      do: match?({:@, _, [{:session_options, _, _}]}, Sourceror.Zipper.node(zipper))

    # From `@name value` to `value`.
    defp attribute_value(zipper) do
      with %Sourceror.Zipper{} = zipper <- Sourceror.Zipper.down(zipper),
           %Sourceror.Zipper{} = zipper <- Sourceror.Zipper.down(zipper) do
        {:ok, zipper}
      else
        nil -> :error
      end
    end

    # As Phoenix makes its signing salt.
    defp salt, do: 8 |> :crypto.strong_rand_bytes() |> Base.encode64() |> binary_part(0, 8)

    defp sign_in_routes(igniter, router) do
      {:ok, {igniter, source, _zipper}} = Igniter.Project.Module.find_module(igniter, router)
      content = Rewrite.Source.get(source, :content)

      igniter
      |> then(fn igniter ->
        if content =~ "EhosContract.Auth.SignIn.Router",
          do: igniter,
          else:
            Igniter.Libs.Phoenix.add_scope(
              igniter,
              "/auth",
              """
              pipe_through :browser

              forward "/ehos", EhosContract.Auth.SignIn.Router
              """,
              router: router
            )
      end)
      |> then(fn igniter ->
        if content =~ "EhosContract.Auth.Session",
          do: igniter,
          else:
            Igniter.Libs.Phoenix.add_pipeline(
              igniter,
              :signed_in,
              "plug EhosContract.Auth.Session",
              router: router
            )
      end)
    end

    @development_forward ~s|forward "/dev", EhosContract.Auth.Development.Router|

    # The development sign-in page and the terminal's endpoint, last in the block Phoenix compiles
    # in development alone: the router answers every `/dev` path that reaches it, so the block's
    # own `/dev` routes, the dashboard and the mailbox, go before it. Outside any pipeline, since
    # it fetches the session, checks its tokens and parses the body itself.
    defp development_routes(igniter, _router, false), do: igniter

    defp development_routes(igniter, router, true) do
      {:ok, {igniter, _source, zipper}} = Igniter.Project.Module.find_module(igniter, router)

      # As code, so a forward through an alias counts, and one in a comment does not.
      forwarded? =
        match?(
          {:ok, _},
          Igniter.Code.Function.move_to_function_call(
            zipper,
            :forward,
            [2, 3, 4],
            &Igniter.Code.Function.argument_equals?(&1, 1, EhosContract.Auth.Development.Router)
          )
        )

      if forwarded? do
        igniter
      else
        Igniter.Project.Module.find_and_update_module!(
          igniter,
          router,
          &with_development_forward(&1, router)
        )
      end
    end

    defp with_development_forward(zipper, router) do
      with {:ok, zipper} <- Igniter.Code.Common.move_to(zipper, &dev_routes?/1),
           {:ok, body} <- Igniter.Code.Common.move_to_do_block(zipper) do
        {:ok,
         body
         |> Igniter.Code.Common.maybe_move_to_block()
         |> Sourceror.Zipper.rightmost()
         |> Igniter.Code.Common.add_code(@development_forward, placement: :after)}
      else
        :error ->
          {:warning,
           "#{inspect(router)} has no `if Application.compile_env(_, :dev_routes)` block, so " <>
             "the development sign-in was not added. Add it last in the block Phoenix " <>
             "compiles in development alone, outside any pipeline:\n\n    " <>
             @development_forward}
      end
    end

    defp dev_routes?(%Sourceror.Zipper{node: {:if, _, [condition, _]}}),
      do: Sourceror.to_string(condition) =~ ~r/compile_env\(.*:dev_routes\)/

    defp dev_routes?(_zipper), do: false

    defp sign_in_components(igniter, true, _components, _web), do: igniter

    defp sign_in_components(igniter, false, components, web) do
      create_module(igniter, components, "sign_in_components.ex", module: components, web: web)
    end

    # The way in and out is at the top of the root layout's body, where Phoenix's own
    # `phx.gen.auth` puts its menu: every page renders that layout with the request's conn, a
    # LiveView's included, and a LiveView's own layout has none. 0.4 put it on Phoenix's home
    # page, which an application's first page of its own replaces, and the link with it
    # (ehos-tools#37). A home page with the line 0.4 wrote, where 0.4 wrote it, has it moved; one
    # the developer has moved stays where it is. A root that is not Phoenix's is the developer's:
    # they are told what to put on it.
    defp sign_in_placement(igniter, web, components, placed?) do
      dir = Path.join("lib", Macro.underscore(inspect(web)))
      home = Path.join(dir, "controllers/page_html/home.html.heex")
      root = Path.join(dir, "components/layouts/root.html.heex")
      call = "<#{inspect(components)}.sign_in_or_out conn={@conn} />"
      flash = "<Layouts.flash_group flash={@flash} />\n"

      igniter =
        igniter |> Igniter.include_existing_file(home) |> Igniter.include_existing_file(root)

      on_home? = file_content(igniter, home) =~ on_home(flash, call)
      root_content = file_content(igniter, root)
      # A call in a comment renders nothing: the root holds the way in and out only outside one,
      # HEEx's, HTML's or EEx's older `<%# %>`.
      active_root = Regex.replace(~r/<%!--.*?--%>|<!--.*?-->|<%#.*?%>/s, root_content, "")

      cond do
        placed? and not on_home? ->
          igniter

        # The root holds it already, put there by hand: 0.4's line on the home page would make
        # that page render two of it.
        active_root =~ call ->
          off_home(igniter, on_home?, home, flash, call, components)

        # The developer commented it out on the root: what they turned off is not brought back,
        # and the home page keeps the only way in and out there is.
        root_content =~ call ->
          commented_out_on_root(igniter, on_home?, home, root, call)

        root_content =~ root_body() ->
          igniter
          |> Igniter.update_file(root, &Rewrite.Source.update(&1, :content, on_root(&1, call)))
          |> off_home(on_home?, home, flash, call, components)

        placed? ->
          Igniter.add_notice(igniter, """
          The way in and out is still on #{home}, which the application's first page of its
          own replaces. Move `#{call}` to the top of the root layout's <body>, which every
          page renders, a LiveView's included.
          """)

        true ->
          Igniter.add_notice(igniter, """
          Put `#{call}` at the top of the root layout's <body>: it offers a visitor to sign
          in through EHOS, and a signed-in person to sign out, on every page.
          """)
      end
    end

    defp commented_out_on_root(igniter, false, _home, _root, _call), do: igniter

    defp commented_out_on_root(igniter, true, home, root, call) do
      Igniter.add_notice(igniter, """
      The way in and out is on #{home}, and commented out on #{root}, so both were left as
      they are. An application's first page of its own replaces the home page, and the
      link with it: uncomment `#{call}` on #{root}, and the next run takes it off
      #{home}.
      """)
    end

    defp off_home(igniter, false, _home, _flash, _call, _components), do: igniter

    defp off_home(igniter, true, home, flash, call, components),
      do: sign_in_off_home(igniter, home, flash, call, components)

    defp on_root(source, call) do
      source
      |> Rewrite.Source.get(:content)
      |> String.replace(root_body(), "\\0\\1  #{call}\\2", global: false)
    end

    # The line 0.4 wrote under the home page's flash group, in the page's own line endings.
    defp on_home(flash, call) do
      ~r/(#{Regex.escape(String.trim_trailing(flash))}\r?\n)#{Regex.escape(call)}\r?\n/
    end

    # Phoenix's welcome page, as `phx.new` writes it, by the SHA-256 of its bytes with LF line
    # endings: the page every `phx_new` from 1.8.14, `ehosctl`'s first pin, to 1.8.18 writes
    # (and what `Igniter.Test.phx_test_project/1` writes). It names no application, so every project
    # `ehosctl init` makes gets the same bytes; `phx.new` with other options may not. A page that
    # is not one of these is the developer's, and stays. A later `phx_new` pin adds its page's
    # hash here: until then its welcome page is left with a notice, which says so, and a project
    # it makes is not read as new (`fresh?` in `install/2`), so it is not given Boundary, Credo,
    # the conventions test or the clock either.
    @phoenix_home_pages ["c570aada5253aa7eaa49f26420ab3b573017169d367ced7516f23af34c758f0f"]
    @phoenix_tagline "Peace of mind from prototype to production"

    # An application opens on a page of its own rather than Phoenix's welcome page (ehos-tools#198):
    # its name, what it is, and a way to the page that shows a signed-in person their access, which
    # sits behind `:signed_in`, so a visitor is sent to sign in through EHOS and comes back to
    # it. Only while the home page is still Phoenix's, byte for byte, as a CI workflow is
    # replaced only while it is an earlier version's: that is a new project, or one from an
    # earlier version whose home page nobody has touched. Once replaced, the home page is not
    # Phoenix's any more, so a later run changes nothing, and a page the developer deletes is
    # not brought back. The access page is written with it, each file once, at `/access`, with
    # `<App>.Access`, the behaviour that says what the person may do, mocked in tests (T-20). A
    # project with an `AccessController`, `AccessHTML` or `<App>.Access` of its own, or a route at
    # `/access` already, keeps Phoenix's page: the new one links to `~p"/access"`, which must be
    # this page.
    defp home_and_access(igniter, app, web, router) do
      home = "lib/#{app}_web/controllers/page_html/home.html.heex"
      igniter = Igniter.include_existing_file(igniter, home)
      content = file_content(igniter, home)

      cond do
        phoenix_home?(igniter, app) and linked?(home) ->
          left_linked(igniter, home, "Phoenix")

        phoenix_home?(igniter, app) ->
          home_and_access(igniter, app, web, router, home, content)

        content =~ @phoenix_tagline ->
          Igniter.add_notice(igniter, """
          #{home} still says "#{@phoenix_tagline}", but is not the Phoenix welcome page
          this version of ehos_app recognises, so it was left as it is. Give the application's
          home page its own content; ehos_app's CHANGELOG says how to add the access page a new
          project links to from there.
          """)

        true ->
          igniter
      end
    end

    # Phoenix's welcome page, byte for byte: a project phx.new made and nobody has touched.
    defp phoenix_home?(igniter, app) do
      home = "lib/#{app}_web/controllers/page_html/home.html.heex"
      igniter = Igniter.include_existing_file(igniter, home)
      content = file_content(igniter, home)
      sha256(String.replace(content, "\r\n", "\n")) in @phoenix_home_pages
    end

    defp home_and_access(igniter, app, web, router, home, content) do
      access = Module.concat(web, AccessController)
      access_html = Module.concat(web, AccessHTML)
      prefix = Igniter.Project.Module.module_name_prefix(igniter)
      behaviour = Module.concat(prefix, Access)
      {igniter, signed_in?} = Igniter.Libs.Phoenix.has_pipeline(igniter, router, :signed_in)
      {access?, igniter} = Igniter.Project.Module.module_exists(igniter, access)
      {access_html?, igniter} = Igniter.Project.Module.module_exists(igniter, access_html)
      {behaviour?, igniter} = Igniter.Project.Module.module_exists(igniter, behaviour)
      {igniter, taken?} = path_taken?(igniter, router, ["/access"])

      cond do
        not signed_in? ->
          Igniter.add_notice(igniter, """
          #{home} is still Phoenix's welcome page. It was left as it is because the router has
          no `:signed_in` pipeline, which the page that replaces it links to. Add
          `pipeline :signed_in do plug EhosContract.Auth.Session end` to the router and run the
          installer again.
          """)

        access? or access_html? or behaviour? or taken? ->
          Igniter.add_notice(igniter, """
          #{home} is still Phoenix's welcome page. It was left as it is because the project
          already has #{inspect(access)}, #{inspect(access_html)}, #{inspect(behaviour)} or a
          route at /access, which the page that replaces it would need for its own. Give the
          application's home page its own content.
          """)

        true ->
          name = inspect(prefix)

          boundary? =
            igniter.assigns[:ehos_app_boundary?] == true or
              igniter.assigns[:ehos_app_boundary_own?] == true

          assigns = [
            web: web,
            name: name,
            ehos_name: ehos_name(app),
            app: app,
            boundary: boundary?
          ]

          page = render("home.html.heex", assigns)
          # In the page's own line endings.
          page = if content =~ "\r\n", do: String.replace(page, "\n", "\r\n"), else: page

          igniter
          |> Igniter.update_file(home, &Rewrite.Source.update(&1, :content, page))
          |> phoenix_home_test(app, web)
          # Where Igniter puts a module, as it does `SignIn`: a project generated by `igniter.new`
          # moves a module written elsewhere there when the run is applied. So the page's
          # template is inside `AccessHTML`, which `embed_templates` would look for beside it.
          |> create_module(access, "access_controller.ex", Keyword.put(assigns, :module, access))
          |> create_module(
            access_html,
            "access_html.ex",
            Keyword.merge(assigns, module: access_html, frame: access_frame?(igniter))
          )
          |> create_test(
            access,
            "access_controller_test.exs",
            Keyword.merge(assigns,
              module: Module.concat(web, AccessControllerTest),
              conn_case: Module.concat(web, ConnCase)
            )
          )
          |> access_route(router, web)
          |> access_behaviour(prefix, behaviour, assigns)
      end
    end

    # What the access page shows is `<App>.Access`'s to say: a behaviour, chosen in the
    # configuration, with its own test. Its mock is declared where the project's mocks are, by
    # `elixir_tools/5`, which runs after this and reads the assign.
    defp access_behaviour(igniter, prefix, behaviour, assigns) do
      igniter
      |> create_module(behaviour, "access.ex", assigns)
      |> create_test(behaviour, "access_test.exs", assigns)
      |> Igniter.Project.Config.configure_new(
        "config.exs",
        assigns[:app],
        [behaviour, :impl],
        Module.concat(prefix, AccessImpl)
      )
      |> Igniter.Project.Config.configure_new(
        "test.exs",
        assigns[:app],
        [behaviour, :impl],
        Module.concat(prefix, AccessMock)
      )
      |> Igniter.assign(:ehos_app_access?, true)
      |> then(
        &if(&1.assigns[:ehos_app_boundary_own?], do: export_access_notice(&1, prefix), else: &1)
      )
    end

    # The project's boundaries are its own: the run does not edit its root's exports.
    defp export_access_notice(igniter, prefix) do
      Igniter.add_notice(igniter, """
      The access page calls #{inspect(prefix)}.Access, a boundary of its own, which the web can
      reach only once #{inspect(prefix)}'s `use Boundary` lists Access in its exports. Add it there.
      """)
    end

    # Phoenix's test of its welcome page asserts its tagline, so it goes with the page. One the
    # developer has changed stays, with a notice.
    defp phoenix_home_test(igniter, app, web) do
      path = "test/#{app}_web/controllers/page_controller_test.exs"
      igniter = Igniter.include_existing_file(igniter, path)
      content = file_content(igniter, path)

      phoenix = """
      defmodule #{inspect(web)}.PageControllerTest do
        use #{inspect(web)}.ConnCase

        test "GET /", %{conn: conn} do
          conn = get(conn, ~p"/")
          assert html_response(conn, 200) =~ "Peace of mind from prototype to production"
        end
      end
      """

      ours =
        render("page_controller_test.exs",
          module: Module.concat(web, PageControllerTest),
          conn_case: Module.concat(web, ConnCase)
        )

      cond do
        plain_lines(content) == plain_lines(phoenix) ->
          Igniter.update_file(igniter, path, &Rewrite.Source.update(&1, :content, ours))

        content =~ @phoenix_tagline ->
          Igniter.add_notice(igniter, """
          The home page is the application's own now, and #{path} still looks for Phoenix's
          welcome page: assert what the new page shows instead, as a new project's test does.
          """)

        true ->
          igniter
      end
    end

    # Whether the router serves anything at one of `paths` already: a scope or a route whose path
    # is that literal, read as code, so a comment does not count. A router that does not parse is
    # taken as serving it, and left alone.
    defp path_taken?(igniter, router, paths) do
      {:ok, {igniter, source, _zipper}} = Igniter.Project.Module.find_module(igniter, router)

      taken? =
        case Code.string_to_quoted(Rewrite.Source.get(source, :content), emit_warnings: false) do
          {:ok, quoted} ->
            quoted
            |> Macro.prewalk(false, fn
              {call, _, [path | _]} = node, found when is_atom(call) and is_binary(path) ->
                {node, found or path in paths}

              node, found ->
                {node, found}
            end)
            |> elem(1)

          {:error, _} ->
            true
        end

      {igniter, taken?}
    end

    # A scope of its own path: a later `append_to_scope/4` for "/" and `:browser`, the design
    # system's page for one, takes the first scope that pipes through `:browser`, and would put
    # its route behind `:signed_in` too.
    defp access_route(igniter, router, web) do
      Igniter.Libs.Phoenix.add_scope(
        igniter,
        "/access",
        """
        pipe_through [:browser, :signed_in]

        get "/", AccessController, :show
        """,
        arg2: web,
        router: router
      )
    end

    # The tab's title names the application alone: Phoenix's root layout adds " · Phoenix
    # Framework" to every page's. Only that literal goes; a suffix of the application's own stays.
    defp without_phoenix_title(igniter, app) do
      # `phx.new` names the folder after the application, whatever `--module` names the modules.
      root = "lib/#{app}_web/components/layouts/root.html.heex"

      igniter = Igniter.include_existing_file(igniter, root)

      if file_content(igniter, root) =~ phoenix_title_suffix() do
        Igniter.update_file(igniter, root, fn source ->
          Rewrite.Source.update(source, :content, &String.replace(&1, phoenix_title_suffix(), ""))
        end)
      else
        igniter
      end
    end

    defp phoenix_title_suffix, do: ~r/[ \t]+suffix=" · Phoenix Framework"/

    # The header of `Layouts.app/1` as `phx.new` writes it, by the SHA-256 of its text, from
    # `<header` to `</header>` with LF line endings: `phx_new` 1.8.14 and 1.8.15 wrote the first,
    # and 1.8.16 to 1.8.18 the second. It names no application, so every project `ehosctl init`
    # makes gets the same text; `phx.new` with other options may not. A later `phx_new` pin that
    # changes it adds its hash here.
    @phoenix_headers [
      "d3e69c92e0dc8994d6255d5b84948b6dc2fde72bad170c11051d281cb300a464",
      "c095f0550c1902deeba49b2285f8f59b3984999d8ccfc01b63b7fd48ec2c8c54"
    ]
    @phoenix_site ~s|<a href="https://phoenixframework.org/"|

    # The logo that `phx.new` writes and its header shows, by the SHA-256 of its text with LF line
    # endings: each of those versions wrote the same. A later pin that changes it adds its hash
    # here. The file itself stays, since a page of the application may show it.
    @phoenix_logo "priv/static/images/logo.svg"
    @phoenix_logos ["a730517dbca12868ac89a0711edfef20cb65e2801d1ac7063338d04a98457f0f"]

    # The header of `Layouts.app/1`, on each page that uses it, is a sample in a new project:
    # Phoenix's logo and version, and links to its site. The application's names it, and keeps the
    # theme toggle. Only while the header is still Phoenix's, byte for byte, as with the home page,
    # so a later run changes nothing. One around a logo of the application's own is the
    # developer's already.
    defp layout_header(igniter, web) do
      case Igniter.Project.Module.find_module(igniter, Module.concat(web, Layouts)) do
        {:ok, {igniter, source, _zipper}} ->
          path = Rewrite.Source.get(source, :path)
          layout_header(igniter, path, phoenix_site_header(Rewrite.Source.get(source, :content)))

        {:error, igniter} ->
          igniter
      end
    end

    defp layout_header(igniter, _path, nil), do: igniter

    defp layout_header(igniter, path, {_clause, header} = found) do
      {own_logo?, igniter} = own_logo?(igniter)

      cond do
        sha256(lf(header)) not in @phoenix_headers ->
          left_header(igniter, path, "it is not one that this version of ehos_app recognises")

        linked?(path) ->
          left_linked(igniter, "The header in #{path}", "Phoenix")

        own_logo? ->
          left_header(igniter, path, "#{@phoenix_logo} is the application's own logo")

        true ->
          own_header(igniter, path, found)
      end
    end

    # The header of `app/1` that links to Phoenix's site, with the text of the clause it is in, or
    # `nil`. It is the first header of its clause, whatever comes before it. A header of another
    # function is not on the pages that use `app/1`.
    defp phoenix_site_header(content) do
      Enum.find_value(app_clauses(content), fn clause ->
        with [_before, rest] <- String.split(clause, "<header", parts: 2),
             [inside, _after] <- String.split(rest, "</header>", parts: 2),
             true <- String.contains?(inside, @phoenix_site) do
          {clause, "<header" <> inside <> "</header>"}
        else
          _no_header_of_phoenix -> nil
        end
      end)
    end

    # The text of each clause of `app/1` with a `do` block, by the lines the parser gives it.
    # Igniter found the module in this text, so it parses.
    defp app_clauses(content) do
      lines = String.split(content, "\n")

      {_ast, clauses} =
        content
        |> Code.string_to_quoted!(emit_warnings: false, token_metadata: true)
        |> Macro.prewalk([], fn
          {:def, meta, [head | _body]} = definition, clauses ->
            {definition, if(meta[:end] && app?(head), do: [meta | clauses], else: clauses)}

          node, clauses ->
            {node, clauses}
        end)

      for meta <- Enum.reverse(clauses) do
        lines |> Enum.slice((meta[:line] - 1)..(meta[:end][:line] - 1)//1) |> Enum.join("\n")
      end
    end

    defp app?({:when, _meta, [head, _guard]}), do: app?(head)
    defp app?(head), do: match?({:app, _meta, [_assigns]}, head)

    defp own_logo?(igniter) do
      igniter = Igniter.include_existing_file(igniter, @phoenix_logo)
      logo = file_content(igniter, @phoenix_logo)
      {logo != "" and sha256(lf(logo)) not in @phoenix_logos, igniter}
    end

    # In the file's own line endings.
    defp own_header(igniter, path, {clause, phoenix}) do
      name = inspect(Igniter.Project.Module.module_name_prefix(igniter))
      header = "layout_header.html.heex" |> render(name: name) |> String.trim()
      header = if phoenix =~ "\r\n", do: String.replace(header, "\n", "\r\n"), else: header
      own = String.replace(clause, phoenix, header, global: false)

      Igniter.update_file(igniter, path, fn source ->
        Rewrite.Source.update(source, :content, &String.replace(&1, clause, own, global: false))
      end)
    end

    defp left_header(igniter, path, why) do
      Igniter.add_notice(igniter, """
      #{path} still links to Phoenix's site in the header of `Layouts.app/1`.
      The installer did not replace the header: #{why}.
      Give it the application's name, and remove what is Phoenix's: each page that uses
      `Layouts.app/1` shows it.
      """)
    end

    defp lf(content), do: String.replace(content, "\r\n", "\n")

    # `<body>` as Phoenix writes it, in the layout's own line endings. A function, not a
    # module attribute: a compiled regex cannot be stored in one under OTP 28.
    defp root_body, do: ~r/^([ \t]*)<body[^>]*>(\r?\n)/m

    # Off the home page, and out of the corner 0.4 fixed it in, which on the root layout
    # would cover the header of Phoenix's `Layouts.app`.
    defp sign_in_off_home(igniter, home, flash, call, components) do
      # Wherever the developer keeps the module, which may not be its default file.
      {igniter, component} =
        case Igniter.Project.Module.find_module(igniter, components) do
          {:ok, {igniter, source, _zipper}} -> {igniter, Rewrite.Source.get(source, :path)}
          {:error, igniter} -> {igniter, nil}
        end

      igniter
      |> Igniter.update_file(home, fn source ->
        Rewrite.Source.update(
          source,
          :content,
          &Regex.replace(on_home(flash, call), &1, fn _line, flash_line -> flash_line end,
            global: false
          )
        )
      end)
      |> then(&if(component, do: corner_off(&1, component), else: &1))
    end

    # 0.4's component, as Igniter formatted it or not, is given what a new one has: the guard
    # for a conn whose session was never fetched, where `get_session/2` raises, which on the root
    # layout is an error page rendered with it; and a bar in the page's flow for the corner it
    # was fixed in, which would cover the header of `Layouts.app`. A component whose assign the
    # developer has changed gets no guard, its div no condition, and a notice saying what to add.
    defp corner_off(igniter, component) do
      content = file_content(igniter, component)

      newline = if content =~ "\r\n", do: "\r\n", else: "\n"

      guarded =
        Regex.replace(
          unguarded_assign(),
          content,
          fn _assign, indent -> guarded_assign(indent, newline) end,
          global: false
        )

      # The div reads `@session?` only where something assigns it, the guard this run added or
      # the developer's own, or every page would raise.
      assigned? = guarded != content or assigns_session?(content)
      condition = if assigned?, do: ":if={@session?} ", else: ""

      updated =
        String.replace(
          guarded,
          ~s|<div id="sign-in-or-out" class="fixed top-4 right-4 z-10">|,
          ~s|<div #{condition}id="sign-in-or-out" class="relative z-10 flex justify-end px-4 py-2 sm:px-6 lg:px-8">|
        )

      igniter =
        if updated == content,
          do: igniter,
          else:
            Igniter.update_file(
              igniter,
              component,
              &Rewrite.Source.update(&1, :content, updated)
            )

      if updated =~ ":plug_session" or not (updated =~ "get_session") do
        igniter
      else
        Igniter.add_notice(igniter, """
        #{component} calls `get_session/2`, which raises on a conn whose session was never
        fetched, and it was changed since 0.4 wrote it, so no guard was added. On the root
        layout it is rendered on every page, so if the project renders error pages with the
        root layout, guard it as a new project's component does:
        `Map.has_key?(assigns.conn.private, :plug_session)` first.
        """)
      end
    end

    # Whether `sign_in_or_out/1` itself assigns `session?`, read as code: another function of
    # the module doing so does not make it an assign this one's template has. A file that does
    # not parse assigns nothing.
    defp assigns_session?(content) do
      case Code.string_to_quoted(content, emit_warnings: false) do
        {:ok, quoted} ->
          quoted
          |> Macro.prewalk(false, fn
            {:def, _, [{:sign_in_or_out, _, _} | _]} = node, found ->
              {node, found or assigns_session_in?(node)}

            node, found ->
              {node, found}
          end)
          |> elem(1)

        {:error, _} ->
          false
      end
    end

    # `assign(assigns, :session?, …)`, `assign(:session?, …)` in a pipe, or `session?:` in a
    # keyword list given to `assign`: `:session?` as the key, never as a value.
    defp assigns_session_in?(function) do
      function
      |> Macro.prewalk(false, fn
        {:assign, _, args} = node, found when is_list(args) ->
          {node, found or assigns_session_key?(args)}

        node, found ->
          {node, found}
      end)
      |> elem(1)
    end

    defp assigns_session_key?([_assigns, :session?, _value]), do: true
    defp assigns_session_key?([:session?, _value]), do: true

    defp assigns_session_key?([_assigns, keyword]) when is_list(keyword),
      do: session_key?(keyword)

    defp assigns_session_key?([keyword]) when is_list(keyword), do: session_key?(keyword)
    defp assigns_session_key?(_args), do: false

    defp session_key?(keyword),
      do: Keyword.keyword?(keyword) and Keyword.has_key?(keyword, :session?)

    defp unguarded_assign do
      ~r/^([ \t]*)assigns =\s*assign\(\s*assigns,\s*:signed_in\?,\s*Plug\.Conn\.get_session\(assigns\.conn, Session\.session_key\(\)\) != nil\s*\)/m
    end

    defp guarded_assign(indent, newline) do
      Enum.map_join(
        [
          "# `get_session/2` raises on a conn whose session was never fetched.",
          "session? = Map.has_key?(assigns.conn.private, :plug_session)",
          "",
          "assigns =",
          "  assigns",
          "  |> assign(:session?, session?)",
          "  |> assign(",
          "    :signed_in?,",
          "    session? and Plug.Conn.get_session(assigns.conn, Session.session_key()) != nil",
          "  )"
        ],
        newline,
        fn
          "" -> ""
          line -> indent <> line
        end
      )
      |> String.trim_leading()
      |> then(&(indent <> &1))
    end

    # The seed EHOS runs in an ephemeral environment (eh-os D-98): the module, the configuration
    # it reads, and its call in `priv/repo/seeds.exs`, written with the module or not at all,
    # wherever a seed the developer has lives, since it is theirs. The example's steps only where
    # this run writes the example, whose domain declares `:sample_data` (ehos-tools#476). Its test
    # only where `test?` and `lib/<app>/contracts/` has no contract yet, the example's written after:
    # a contract it has may have commands no step issues, which the test would fail on.
    defp seed(igniter, seed, app, repo, example?, test?) do
      {exists?, igniter} = Igniter.Project.Module.module_exists(igniter, seed)
      # Where the template's AGENTS.md has a contract written: reading every file this early
      # makes the rest of the run slower (ehos-tools#662).
      {igniter, contracts?} = contracts?(igniter, "lib/*/contracts/**/*.ex")
      test? = test? and not contracts?

      if exists? do
        igniter
      else
        assigns = [
          module: seed,
          app: app,
          repo: repo,
          example: example?,
          contract: Igniter.Project.Module.module_name(igniter, "Contracts.Entries"),
          data_case: Igniter.Project.Module.module_name(igniter, "DataCase")
        ]

        igniter
        |> create_module(seed, "seed.ex", assigns)
        |> then(&if(test?, do: create_test(&1, seed, "seed_test.exs", assigns), else: &1))
        |> Igniter.Project.Config.configure_new(
          "config.exs",
          app,
          [seed, :production_environments],
          ["production"]
        )
        |> Igniter.Project.Config.configure_new(
          "runtime.exs",
          app,
          [seed, :profile],
          {:code, Sourceror.parse_string!(~s|System.get_env("EHOS_SEED_PROFILE")|)}
        )
        |> Igniter.Project.Config.configure_new(
          "runtime.exs",
          app,
          [seed, :environment],
          {:code, Sourceror.parse_string!(~s|System.get_env("EHOS_ENVIRONMENT")|)}
        )
        |> seeds_script(seed)
      end
    end

    # `phx.new`'s `priv/repo/seeds.exs` holds comments alone, so the seed's call goes under them,
    # for `mix ecto.setup` and EHOS alike; a script with code of its own is the developer's.
    defp seeds_script(igniter, seed) do
      path = "priv/repo/seeds.exs"
      call = "#{inspect(seed)}.add(#{inspect(seed)}.profile())\n"

      if Igniter.exists?(igniter, path) do
        igniter = Igniter.include_existing_file(igniter, path)
        seeds_call(igniter, path, call, comments_only?(file_content(igniter, path)))
      else
        Igniter.create_new_file(igniter, path, call)
      end
    end

    defp seeds_call(igniter, path, call, true = _comments_only?) do
      Igniter.update_file(
        igniter,
        path,
        &Rewrite.Source.update(&1, :content, fn content ->
          String.trim_trailing(content) <> "\n\n" <> call
        end)
      )
    end

    defp seeds_call(igniter, path, call, false = _comments_only?) do
      Igniter.add_notice(igniter, """
      #{path} has code of its own, so it was left alone. For the seed to record the
      sample data of `EHOS_SEED_PROFILE`, add to it: #{String.trim(call)}
      """)
    end

    defp comments_only?(content) do
      content
      |> String.split("\n")
      |> Enum.all?(&(String.trim(&1) == "" or String.starts_with?(String.trim(&1), "#")))
    end

    # From the project where this run has not read it, and `""` where there is none. Read as text:
    # as Elixir, a file that does not parse would raise, and end the run with no word on which.
    defp read_file(igniter, path) do
      if Igniter.exists?(igniter, path),
        do:
          igniter
          |> Igniter.include_existing_file(path, source_handler: Rewrite.Source)
          |> file_content(path),
        else: ""
    end

    defp file_content(igniter, path) do
      case Rewrite.source(igniter.rewrite, path) do
        {:ok, source} -> Rewrite.Source.get(source, :content)
        {:error, _} -> ""
      end
    end

    # A domain named as the application is in EHOS, one contract on it, its implementation,
    # its route behind the credential check, and the tests that pin both.
    defp example(igniter, true, app, web) do
      name = ehos_name(app)
      domain = Igniter.Project.Module.module_name(igniter, "Domain")
      contract = Igniter.Project.Module.module_name(igniter, "Contracts.Entries")
      entry = Igniter.Project.Module.module_name(igniter, "Entries.Entry")
      {igniter, router} = Igniter.Libs.Phoenix.select_router(igniter)

      igniter
      |> create_module(domain, "domain.ex",
        module: domain,
        name: String.to_atom(name),
        contract_docs: @contract_docs,
        seed: inspect(Igniter.Project.Module.module_name(igniter, "Seed"))
      )
      |> create_module(contract, "entries_contract.ex",
        module: contract,
        domain: domain,
        contract_docs: @contract_docs,
        id: "#{name}.entries",
        name: name,
        domain_name: String.to_atom(name)
      )
      |> create_module(entry, "entry.ex", module: entry, contract: contract)
      |> create_test(Module.concat(web, EntriesApi), "entries_test.exs",
        module: Module.concat(web, EntriesApiTest),
        conn_case: Module.concat(web, ConnCase),
        contract: contract,
        name: name
      )
      |> commands_route(router, contract)
      |> design_system_page(router, app, web)
      |> entry_page(router, app, web, contract)
    end

    defp example(igniter, _, _app, _web), do: igniter

    # The pattern of a page that issues a command as the person signed in (ehos-tools#700): a
    # context that calls `EhosContract.call/3` with the person's actor, a LiveView behind
    # `:signed_in` that asks for the actor on each submit, and a test that signs in. Only where
    # the router has the pipelines the route sits behind, `:browser` and `:signed_in`, which the
    # run gives a project with a browser pipeline. Each file is written once, and the route added
    # once: a module or a route that exists is the developer's. A project with an `EntryLive` or
    # an `<App>.Entries` of its own, or whose router names `/entries`, gets none of it, with a
    # notice.
    defp entry_page(igniter, nil, _app, _web, _contract), do: igniter

    defp entry_page(igniter, router, app, web, contract) do
      case entry_page_state(igniter, router, web) do
        {:exists, igniter} -> entry_route(igniter, router, web)
        {:write, igniter} -> write_entry_page(igniter, router, app, web, contract)
        {:taken, igniter} -> entries_taken_notice(igniter, web)
        {:path_taken, igniter} -> entries_path_notice(igniter)
        {:none, igniter} -> igniter
      end
    end

    # `:none` without the pipelines the page sits behind, whether or not the project has it, so
    # no route goes through a pipeline the router lacks; `:exists` once the project has the page,
    # wherever it is; `:taken` where the project has a page or a context of the page's names of
    # its own; `:path_taken` where the router names `/entries` already; `:write` where the run
    # can write it.
    defp entry_page_state(igniter, router, web) do
      context = Igniter.Project.Module.module_name(igniter, "Entries")
      {live, igniter} = entry_live(igniter, web)
      {context?, igniter} = Igniter.Project.Module.module_exists(igniter, context)
      {igniter, path_taken?} = path_taken?(igniter, router, ["/entries", "/entries/new"])
      {igniter, browser?} = Igniter.Libs.Phoenix.has_pipeline(igniter, router, :browser)
      {igniter, signed_in?} = Igniter.Libs.Phoenix.has_pipeline(igniter, router, :signed_in)

      cond do
        not (browser? and signed_in?) -> {:none, igniter}
        live == :example -> {:exists, igniter}
        live == :own or context? -> {:taken, igniter}
        path_taken? -> {:path_taken, igniter}
        true -> {:write, igniter}
      end
    end

    # What `<Web>.EntryLive` is: `:example` where it calls the example's context, as the page the
    # template writes does, wherever the developer moved it; `:own` where it is a page of the
    # project's own of that name; `:none` without one.
    defp entry_live(igniter, web) do
      case Igniter.Project.Module.find_module(igniter, Module.concat(web, EntryLive)) do
        {:ok, {igniter, source, _zipper}} ->
          {if(calls_record_entry?(source), do: :example, else: :own), igniter}

        {:error, igniter} ->
          {:none, igniter}
      end
    end

    # Whether the source calls `Entries.record_entry/3`, or `/2` as the page earlier versions
    # wrote did, read as code, so a comment does not count. A file that does not parse is taken
    # as the project's own, and left alone.
    defp calls_record_entry?(source) do
      case Code.string_to_quoted(Rewrite.Source.get(source, :content), emit_warnings: false) do
        {:ok, quoted} ->
          quoted
          |> Macro.prewalk(false, fn
            {{:., _, [{:__aliases__, _, [:Entries]}, :record_entry]}, _, args} = node, _
            when length(args) in [2, 3] ->
              {node, true}

            node, found ->
              {node, found}
          end)
          |> elem(1)

        {:error, _} ->
          false
      end
    end

    defp write_entry_page(igniter, router, app, web, contract) do
      context = Igniter.Project.Module.module_name(igniter, "Entries")
      live = Module.concat(web, EntryLive)
      name = ehos_name(app)

      assigns = [
        web: web,
        context: context,
        contract: contract,
        live: live,
        name: name,
        contract_dir: Path.dirname(@contract_docs),
        # Where the run declared the boundaries; a project's own may not export the context.
        boundary: igniter.assigns[:ehos_app_boundary?] == true
      ]

      igniter
      |> create_module(context, "entries.ex", Keyword.put(assigns, :module, context))
      |> write_template(
        "entry_live.ex",
        "lib/#{app}_web/live/entry_live.ex",
        Keyword.put(assigns, :module, live)
      )
      |> write_template(
        "entry_live_test.exs",
        "test/#{app}_web/live/entry_live_test.exs",
        module: Module.concat(web, EntryLiveTest),
        conn_case: Module.concat(web, ConnCase),
        repo: Igniter.Project.Module.module_name(igniter, "Repo"),
        name: name
      )
      |> entry_route(router, web)
      |> Igniter.assign(:ehos_app_entries?, true)
      |> then(
        &if(&1.assigns[:ehos_app_boundary_own?], do: export_entries_notice(&1, context), else: &1)
      )
    end

    # The project's boundaries are its own: the run does not edit its root's exports.
    defp export_entries_notice(igniter, context) do
      prefix = Igniter.Project.Module.module_name_prefix(igniter)

      Igniter.add_notice(igniter, """
      The page that records an entry calls #{inspect(context)}, which the web can reach only once
      #{inspect(prefix)}'s `use Boundary` lists Entries in its exports. Add it there.
      """)
    end

    defp entries_taken_notice(igniter, web) do
      live = Module.concat(web, EntryLive)
      context = Igniter.Project.Module.module_name(igniter, "Entries")

      {found, igniter} =
        case entry_live(igniter, web) do
          {:own, igniter} ->
            {"a page #{inspect(live)} of its own", igniter}

          {_none, igniter} ->
            {"a module #{inspect(context)} and no page #{inspect(live)}", igniter}
        end

      Igniter.add_notice(igniter, """
      The project has #{found}, so the example's page that records an entry was not written.
      """)
    end

    defp entries_path_notice(igniter) do
      Igniter.add_notice(igniter, """
      The router names /entries already, or could not be read, so the example's page that records
      an entry, which it would serve at /entries/new, was not written.
      """)
    end

    # A route to the page at any path is the developer's, as the design system's page's is.
    defp entry_route(igniter, router, web) do
      {routed?, igniter} = live_routed?(igniter, router, "EntryLive")

      if routed? do
        igniter
      else
        # A scope of its own path, as the access page's, so a later route for "/" stays public.
        Igniter.Libs.Phoenix.add_scope(
          igniter,
          "/entries",
          """
          pipe_through [:browser, :signed_in]

          live "/new", EntryLive
          """,
          arg2: web,
          router: router
        )
      end
    end

    # Whether the router routes a LiveView named `name` at any path, outside a comment.
    defp live_routed?(igniter, router, name) do
      {:ok, {igniter, source, _zipper}} = Igniter.Project.Module.find_module(igniter, router)

      routed? =
        source
        |> Rewrite.Source.get(:content)
        |> String.split("\n")
        |> Enum.reject(&String.starts_with?(String.trim_leading(&1), "#"))
        # The module itself, not one under it: `EntryLive.Form` is no route to `EntryLive`.
        |> Enum.any?(&(&1 =~ ~r/\blive\(?\s*"[^"]*",\s*(?:\w+\.)*#{name}\b(?!\.)/))

      {routed?, igniter}
    end

    defp commands_route(igniter, nil, _contract), do: igniter

    defp commands_route(igniter, router, contract) do
      {:ok, {igniter, source, _zipper}} = Igniter.Project.Module.find_module(igniter, router)

      if Rewrite.Source.get(source, :content) =~ "EhosContract.Plug" do
        igniter
      else
        igniter
        |> Igniter.Libs.Phoenix.add_pipeline(
          :commands,
          """
          plug :accepts, ["json"]
          plug EhosContract.Auth.Plug
          """,
          router: router
        )
        |> Igniter.Libs.Phoenix.add_scope(
          "/api",
          """
          pipe_through :commands

          forward "/", EhosContract.Plug, contracts: [#{inspect(contract)}]
          """,
          router: router
        )
      end
    end

    @app_css "assets/css/app.css"
    @design_system_marker "ehos_app:design-system"
    @own_styles_marker "ehos_app:own-styles"

    # Whether the project has the design system: `:absent` before the first run, `:installed`
    # while app.css imports it, in a line no comment hides, and `:declined` once the import is
    # gone and either marker the installer wrote is still there: the one above the import, which
    # the comment asks the developer to keep, or the one on the application's own section, which
    # stays when the import goes with its comment. A declined design system is never brought
    # back, and nothing of it is touched again.
    defp design_system_state(igniter) do
      igniter = Igniter.include_existing_file(igniter, @app_css)

      content =
        if Igniter.exists?(igniter, @app_css),
          do: igniter.rewrite |> Rewrite.source!(@app_css) |> Rewrite.Source.get(:content),
          else: ""

      uncommented = String.replace(content, ~r{/\*.*?\*/}s, "")

      state =
        cond do
          uncommented =~ ~r/^\s*@import\s+"[^"]*ehos_design\.css"/m -> :installed
          content =~ @design_system_marker or content =~ @own_styles_marker -> :declined
          true -> :absent
        end

      {igniter, state, content}
    end

    defp design_system(igniter, app, endpoint) do
      case design_system_state(igniter) do
        {igniter, :declined, _content} ->
          igniter

        {igniter, state, content} ->
          # Hooks only with the version this run adds: one the project pinned may have none.
          pin = design_system_pin(igniter)
          from = design_system_ref(igniter)
          igniter = design_system_dep(igniter, pin)

          moved = design_system_move(igniter, pin, from)

          igniter
          |> design_system_styles(state, content)
          |> design_system_fonts(endpoint)
          |> design_system_first_install(state, app, pin != :none)
          |> design_system_icon(app, endpoint)
          |> design_system_moved(moved)
      end
    end

    # Whether the page of `/access` takes ehos_design's frame of a page that shows one thing,
    # which its release 0.8.0 added. It is written before `design_system/3` runs, so it reads
    # the project as the run found it: the design system kept, and on this version's commit or
    # added by this run. A project that declined it may have removed the dependency, and one on a
    # source of its own may have no frame. One on an earlier commit is moved only later in the
    # run, if the developer accepts: its page keeps Phoenix's `<.header>` too.
    defp access_frame?(igniter) do
      {igniter, state, _content} = design_system_state(igniter)
      state != :declined and design_system_pin(igniter) in [:none, :current]
    end

    # What became of an earlier version's commit: moved from it, the move declined, or kept as
    # the project's own; `nil` for any other pin.
    defp design_system_move(igniter, :earlier, from) do
      if design_system_pin(igniter) == :current, do: {:moved, from}, else: :declined
    end

    defp design_system_move(_igniter, :earlier_own, from), do: {:kept, from}
    defp design_system_move(_igniter, _pin, _from), do: nil

    # Which `ehos_design` the project has: none yet, the commit this version pins, the commit an
    # earlier version pinned, written as it wrote it, or another source the project chose: a
    # path, a tag, a `git:` URL, or an option of its own beside an earlier commit
    # (`override:`, `only:`), which the move would drop.
    defp design_system_pin(igniter) do
      case Igniter.Project.Deps.get_dep(igniter, :ehos_design) do
        {:ok, dep} when is_binary(dep) -> design_system_pin(dep, dep_opts(dep))
        _none -> :none
      end
    end

    defp design_system_pin(dep, opts) do
      cond do
        not ehos_design?(opts) -> :other
        opts[:ref] == @ehos_design_ref -> :current
        as_written?(dep, @earlier_ehos_design[opts[:ref]]) -> :earlier
        Map.has_key?(@earlier_ehos_design, opts[:ref]) -> :earlier_own
        true -> :other
      end
    end

    defp design_system_ref(igniter) do
      case Igniter.Project.Deps.get_dep(igniter, :ehos_design) do
        {:ok, dep} when is_binary(dep) -> dep_opts(dep)[:ref]
        _none -> nil
      end
    end

    defp ehos_design?(opts) do
      String.downcase(opts[:github] || "") == "empoweredhouse/ehos-tools" and
        opts[:sparse] == "packages/ehos_design"
    end

    # With exactly the requirement and the options an earlier version wrote, read as code.
    defp as_written?(_dep, nil), do: false

    defp as_written?(dep, requirement) do
      case Code.string_to_quoted(dep, emit_warnings: false) do
        {:ok, {:{}, _, [_name, ^requirement, opts]}} when is_list(opts) ->
          Keyword.keyword?(opts) and Enum.sort(Keyword.keys(opts)) == [:github, :ref, :sparse]

        _other ->
          false
      end
    end

    # A project moved from 0.1.0's commit gets what the versions since need of its stylesheet
    # and script, which it was never given: the components' templates as a source for Tailwind
    # and their hooks. One moved from 0.2.0's was given both, so one it lacks was removed, and
    # stays removed. A declined move changes neither.
    defp design_system_moved(igniter, {:moved, from}) do
      igniter =
        case {from, design_system_state(igniter)} do
          {@ehos_design_without_assets, {igniter, :installed, content}} ->
            igniter |> design_system_source(content) |> design_system_hooks()

          {_from, {igniter, _state, _content}} ->
            igniter
        end

      Igniter.add_notice(igniter, """
      ehos_design moved from the commit an earlier ehos_app pinned to its release
      #{@ehos_design_release}, commit #{@ehos_design_ref}. The next `mix deps.get` takes it into
      mix.lock with premailex and Floki, which it depends on from 0.4.0: commit mix.lock with it,
      and drop `only: :test` from a Floki of the project's own. From 0.3.0, a module that imports
      EhosDesign.Components beside a `badge/1` of its own no longer compiles where it calls
      `<.badge>`: remove the project's own, or import the components with `except: [badge: 1]`.
      daisyUI's `.badge` takes the design system's look: `badge-success` is the live badge, and
      every other colour and size the neutral one. From 0.6.0, ehos_design serves the
      EmpoweredHouse icon. While the project has Phoenix's favicon.ico, the installer links the
      icon in the root layout and removes that file; the notices of this run say if it could
      not. From 0.8.0, a module that imports EhosDesign.Components and defines or imports
      another `object_header/1`, `object_tabs/1` or `table_card/1` no longer compiles where it
      calls it: remove one of the two, or import the components with `except:`, such as
      `except: [table_card: 1]`. The package's CHANGELOG.md, in #{@design_system}/, says what else changed.
      """)
    end

    defp design_system_moved(igniter, :declined) do
      Igniter.add_warning(igniter, """
      ehos_design was not moved from the commit an earlier ehos_app pinned to its release
      #{@ehos_design_release}, which this ehos_app is written for. Run the installer again and
      accept the move, or pass --yes.
      """)
    end

    defp design_system_moved(igniter, {:kept, from}) do
      Igniter.add_warning(igniter, """
      ehos_design is on the commit an earlier ehos_app pinned, with a requirement or an option of
      the project's own, so it was left as it is. This ehos_app is written for its release
      #{@ehos_design_release}, commit #{@ehos_design_ref}: move the `ref:` and the requirement
      by hand, keeping the rest.#{if from == @ehos_design_without_assets, do: without_assets_hint()}
      """)
    end

    defp design_system_moved(igniter, nil), do: igniter

    # After Phoenix's own source, as a first install writes it.
    defp design_system_source(igniter, content) do
      line = ~s|@source "#{@design_system_lib}";|

      cond do
        content =~ line ->
          igniter

        content =~ phoenix_lib_source() ->
          Igniter.update_file(
            igniter,
            @app_css,
            &Rewrite.Source.update(&1, :content, fn css -> with_source(css, line) end)
          )

        true ->
          source_notice(igniter, content)
      end
    end

    defp with_source(css, line),
      do: String.replace(css, phoenix_lib_source(), &(&1 <> line <> line_end(&1)), global: false)

    # Only when this run imported the layer: a stylesheet without Tailwind's import is left
    # alone, and fonts it never uses would be preloaded on every page, and come back on every
    # run.
    defp design_system_first_install(igniter, state, app, had_dep?) do
      case {state, design_system_state(igniter)} do
        {:absent, {igniter, :installed, _content}} ->
          igniter = design_system_preload(igniter, app)
          if had_dep?, do: igniter, else: design_system_hooks(igniter)

        {_state, {igniter, _now, _content}} ->
          igniter
      end
    end

    # The two faces nearly every page sets its text in, asked for before the stylesheet is
    # parsed, so that a first visit does not lay text out in the fallback and then reflow it.
    # Only when the design system is first installed: a run on a project that has it leaves
    # the root layout alone, so links the developer removed do not come back. Written as
    # Phoenix's HEEx formatter writes them, so the project's `mix format --check-formatted`
    # passes.
    @font_preloads """
    <link
      rel="preload"
      href="/ehos_design/fonts/albert-sans-latin-400-normal.woff2"
      as="font"
      type="font/woff2"
      crossorigin
    />
    <link
      rel="preload"
      href="/ehos_design/fonts/albert-sans-latin-500-normal.woff2"
      as="font"
      type="font/woff2"
      crossorigin
    />
    """

    defp design_system_preload(igniter, app) do
      root = "lib/#{app}_web/components/layouts/root.html.heex"

      stylesheet =
        ~r/^([ \t]*)<link phx-track-static rel="stylesheet" href=\{~p"\/assets\/css\/app\.css"\}/m

      igniter = Igniter.include_existing_file(igniter, root)

      with true <- Igniter.exists?(igniter, root),
           {:ok, source} <- Rewrite.source(igniter.rewrite, root),
           content = Rewrite.Source.get(source, :content),
           false <- content =~ "ehos_design/fonts/",
           [_line, indent] <- Regex.run(stylesheet, content) do
        preloads = @font_preloads |> String.split("\n", trim: true) |> Enum.map(&(indent <> &1))

        Igniter.update_file(igniter, root, fn source ->
          Rewrite.Source.update(source, :content, &with_preloads(&1, stylesheet, preloads))
        end)
      else
        true ->
          igniter

        _no_layout ->
          Igniter.add_notice(igniter, """
          #{root} was not found, or has no stylesheet link where Phoenix writes it, so the
          design system's fonts are not preloaded. To preload them, add to its <head>, before
          the stylesheet:

          #{@font_preloads}
          """)
      end
    end

    # In the layout's own line endings, CRLF included.
    defp with_preloads(content, stylesheet, preloads) do
      newline = if content =~ "\r\n", do: "\r\n", else: "\n"

      String.replace(content, stylesheet, Enum.join(preloads, newline) <> newline <> "\\0",
        global: false
      )
    end

    # eh-os D-157: the EmpoweredHouse icon, which the endpoint's Plug.Static for ehos_design
    # serves beside the fonts, in place of the one Phoenix puts in priv/static/. Once: while
    # Phoenix's favicon.ico is still there, which holds for a new project and for one made before
    # this version, however its pin was moved, and stops once the run that links the icon removes
    # it; so what the developer removes after that stays removed. The plug's headers on every run,
    # since they protect the application: a plug with `headers:` of its own, an empty map
    # included, keeps them. Only on the version this ehos_app pins, with the layer imported: an
    # earlier one has no icon to serve, and a stylesheet that does not import the layer is the
    # developer's own.
    defp design_system_icon(igniter, app, endpoint) do
      case {design_system_pin(igniter), design_system_state(igniter)} do
        {:current, {igniter, :installed, _content}} ->
          igniter
          |> phoenix_icon_links(app)
          |> icon_headers(endpoint)

        {_pin, {igniter, _state, _content}} ->
          igniter
      end
    end

    defp phoenix_icon_links(igniter, app) do
      case phoenix_icon(igniter) do
        {:phoenix, igniter} -> igniter |> icon_links(app) |> without_phoenix_icon(app)
        {_own_or_none, igniter} -> igniter
      end
    end

    # Written as Phoenix's HEEx formatter writes them. Not when the root layout names an icon:
    # it is the application's own. `{:linked, igniter}` when the run adds them,
    # `{:unlinked, igniter}` otherwise.
    @icon_links """
    <link rel="icon" href="/ehos_design/icons/favicon.ico" sizes="32x32" />
    <link rel="icon" href="/ehos_design/icons/favicon.svg" type="image/svg+xml" />
    <link rel="apple-touch-icon" href="/ehos_design/icons/apple-touch-icon.png" />
    """

    defp icon_links(igniter, app) do
      root = "lib/#{app}_web/components/layouts/root.html.heex"

      stylesheet =
        ~r/^([ \t]*)<link phx-track-static rel="stylesheet" href=\{~p"\/assets\/css\/app\.css"\}/m

      igniter = Igniter.include_existing_file(igniter, root)

      with true <- Igniter.exists?(igniter, root),
           {:ok, source} <- Rewrite.source(igniter.rewrite, root),
           content = Rewrite.Source.get(source, :content),
           false <- content =~ ~r/rel="(?:shortcut )?icon"|rel="apple-touch-icon"/,
           [_line, indent] <- Regex.run(stylesheet, content) do
        links = @icon_links |> String.split("\n", trim: true) |> Enum.map(&(indent <> &1))

        {:linked,
         Igniter.update_file(igniter, root, fn source ->
           Rewrite.Source.update(source, :content, &with_preloads(&1, stylesheet, links))
         end)}
      else
        true ->
          {:unlinked, igniter}

        _no_layout ->
          {:unlinked,
           Igniter.add_notice(igniter, """
           #{root} was not found, or has no stylesheet link where Phoenix writes it, so the
           EmpoweredHouse icon is not linked, and Phoenix's priv/static/favicon.ico stays. To show
           it in the browser tab, add to its <head>:

           #{@icon_links}
           and remove priv/static/favicon.ico and its name in `static_paths/0`.
           """)}
      end
    end

    # What a browser that opens a file of the design system as a page may do: nothing.
    @design_static_csp "default-src 'none'; style-src 'unsafe-inline'; sandbox"

    # The SHA-256 of the favicon.ico phx.new writes. A file with any other content is the
    # application's own icon, and stays, with its name in `static_paths/0`.
    @phoenix_icon "priv/static/favicon.ico"
    @phoenix_icon_sha256 "01723aeae3ce3b5195a8f42e3eb6e9018a8c08b7acda4ed382b31341811f0a8a"

    defp phoenix_icon(igniter) do
      igniter = Igniter.include_existing_file(igniter, @phoenix_icon)

      with true <- Igniter.exists?(igniter, @phoenix_icon),
           {:ok, source} <- Rewrite.source(igniter.rewrite, @phoenix_icon) do
        if sha256(Rewrite.Source.get(source, :content)) == @phoenix_icon_sha256,
          do: {:phoenix, igniter},
          else: {:own, igniter}
      else
        _none -> {:none, igniter}
      end
    end

    # Only once the layout links the design system's icon: a layout it could not change keeps
    # the one a browser finds at /favicon.ico. A layout that names an icon of its own keeps
    # Phoenix's file too, which it does not show.
    defp without_phoenix_icon({:linked, igniter}, app),
      do: without_icon_path(igniter, "lib/#{app}_web.ex")

    defp without_phoenix_icon({:unlinked, igniter}, _app), do: igniter

    # `favicon.ico` out of the `~w(...)` that phx.new writes for `static_paths/0`, and the file
    # with it, so that no address still names the file. Neither when `static_paths/0` is written
    # another way: the endpoint's Plug.Static, with `raise_on_missing_only`, raises in development
    # for a name in it whose file is gone.
    defp without_icon_path(igniter, web) do
      igniter = Igniter.include_existing_file(igniter, web)

      with true <- Igniter.exists?(igniter, web),
           {:ok, source} <- Rewrite.source(igniter.rewrite, web),
           content = Rewrite.Source.get(source, :content),
           without = without_icon_name(content),
           true <- without != content do
        igniter
        |> Igniter.update_file(web, &Rewrite.Source.update(&1, :content, fn _ -> without end))
        |> Igniter.rm(@phoenix_icon)
      else
        _not_phoenix ->
          Igniter.add_notice(igniter, """
          #{web} has no `def static_paths, do: ~w(...)` that names favicon.ico as Phoenix writes
          it, so Phoenix's #{@phoenix_icon} stays. The root layout now links the EmpoweredHouse
          icon: remove that file and its name in `static_paths/0`, so that no address serves it.
          """)
      end
    end

    defp without_icon_name(content) do
      Regex.replace(~r/(def static_paths, do: ~w\([^)]*?) ?\bfavicon\.ico\b/, content, "\\1",
        global: false
      )
    end

    # The headers @serve_fonts gives the Plug.Static for ehos_design, added to one an earlier
    # version wrote without them. A plug with headers of the developer's own keeps them.
    defp icon_headers(igniter, endpoint) do
      case Igniter.Project.Module.find_module(igniter, endpoint) do
        {:ok, {igniter, _source, _zipper}} ->
          Igniter.Project.Module.find_and_update_module!(igniter, endpoint, &with_icon_headers/1)

        {:error, igniter} ->
          igniter
      end
    end

    @design_static_headers ~s|%{"x-content-type-options" => "nosniff", | <>
                             ~s|"content-security-policy" => "#{@design_static_csp}"}|

    defp with_icon_headers(zipper) do
      case Igniter.Code.Function.move_to_function_call_in_current_scope(
             zipper,
             :plug,
             2,
             &(Igniter.Code.Function.argument_equals?(&1, 0, Plug.Static) and
                 Sourceror.to_string(&1.node) =~ "from: {:ehos_design")
           ) do
        {:ok, zipper} ->
          Igniter.Code.Function.update_nth_argument(zipper, 1, &with_static_headers/1)

        :error ->
          {:ok, zipper}
      end
    end

    defp with_static_headers(options) do
      case Igniter.Code.Keyword.get_key(options, :headers) do
        {:ok, _own} ->
          {:ok, options}

        :error ->
          Igniter.Code.Keyword.set_keyword_key(
            options,
            :headers,
            Code.string_to_quoted!(@design_static_headers)
          )
      end
    end

    @app_js "assets/js/app.js"
    @design_hooks_import ~s|import {hooks as designHooks} from "phoenix-colocated/ehos_design"\n|

    # The design system's components keep their keyboard in a colocated hook (eh-os D-86), which
    # the LiveSocket must be given beside the application's own: an import of the package's
    # hooks after Phoenix's import of the application's, and their spread after the
    # application's in `hooks:`. Only when this run installs the design system, as the font
    # preloads are: a project that has it already keeps the version it pinned, which may have no
    # hooks to import, and its script is its own. A script that is not Phoenix's is left alone,
    # with what to add, said once.
    defp design_system_hooks(igniter) do
      igniter = Igniter.include_existing_file(igniter, @app_js)

      with true <- Igniter.exists?(igniter, @app_js),
           {:ok, source} <- Rewrite.source(igniter.rewrite, @app_js),
           content = Rewrite.Source.get(source, :content),
           false <- content =~ "phoenix-colocated/ehos_design",
           [import] <- Regex.run(colocated_import(), content),
           true <- content =~ colocated_spread() do
        hooks = String.trim_trailing(@design_hooks_import) <> line_end(import)

        Igniter.update_file(igniter, @app_js, fn source ->
          Rewrite.Source.update(source, :content, &with_design_hooks(&1, import, hooks))
        end)
      else
        true ->
          igniter

        _not_phoenix ->
          Igniter.add_notice(igniter, """
          #{@app_js} was not found, or has no import of Phoenix's colocated hooks or no `hooks:`
          that spreads them, so the design system's components' hooks were not added. Their
          keyboard needs them, beside the application's:

          #{String.trim(@design_hooks_import)}

          and `...designHooks` in the LiveSocket's `hooks:`.
          """)
      end
    end

    # What a project on 0.1.0's commit adds by hand when it moves: a later run finds the pin
    # current, and adds neither.
    defp without_assets_hint do
      " 0.1.0's projects were not given the components' templates as a source for Tailwind " <>
        ~s|or their hooks: add `@source "#{@design_system_lib}";` after Phoenix's own in | <>
        "#{@app_css}, and `#{String.trim(@design_hooks_import)}` with `...designHooks` in " <>
        "the LiveSocket's `hooks:` in #{@app_js}."
    end

    defp with_design_hooks(content, import, hooks) do
      content
      |> String.replace(import, import <> hooks, global: false)
      |> String.replace(colocated_spread(), "\\0, ...designHooks", global: false)
    end

    # In the script's own line endings, CRLF included, and however `hooks:` is laid out.
    defp colocated_import,
      do: ~r/^import \{hooks as colocatedHooks\} from "phoenix-colocated\/[a-z0-9_]+";?\r?\n/m

    defp colocated_spread, do: ~r/hooks:\s*\{\s*\.\.\.colocatedHooks\b/

    # Phoenix 1.8's source for the application's own templates, in app.css.
    defp phoenix_lib_source, do: ~r/^@source "\.\.\/\.\.\/lib\/[a-z0-9_]+";\r?\n/m

    defp line_end(line), do: if(String.ends_with?(line, "\r\n"), do: "\r\n", else: "\n")

    # A version the developer has moved to is theirs: the dependency is added when missing, and
    # moved only from a commit an earlier version pinned.
    # Moving one asks first, unless `--yes`, as ehos_contract's move does.
    defp design_system_dep(igniter, :none),
      do: Igniter.Project.Deps.add_dep(igniter, @ehos_design)

    defp design_system_dep(igniter, :earlier),
      do: Igniter.Project.Deps.add_dep(igniter, @ehos_design, yes?: igniter.args.options[:yes])

    defp design_system_dep(igniter, _pin), do: igniter

    # The design system's layer goes right after Tailwind, and Phoenix's two daisyUI themes go:
    # they would set daisyUI's colours on `data-theme`, over the theme the layer writes from the
    # tokens. A stylesheet that is not Phoenix's is left alone, with what to add.
    defp design_system_styles(igniter, :installed, _content), do: igniter

    defp design_system_styles(igniter, :absent, content) do
      if content =~ tailwind_import() do
        styled = with_design_system(content)

        igniter
        |> Igniter.update_file(@app_css, &Rewrite.Source.update(&1, :content, fn _ -> styled end))
        |> theme_notice(styled)
        |> source_notice(styled)
      else
        Igniter.add_warning(igniter, design_system_warning(@app_css))
      end
    end

    # Regexes are functions, not module attributes: OTP 28 cannot store a compiled one there.
    defp tailwind_import, do: ~r/^@import "tailwindcss"[^\n]*\n/m

    # Phoenix 1.8 writes a comment on the theme plugin, then a theme named "dark" and one named
    # "light", from `../vendor/daisyui-theme` or, in later releases, from the `daisyui`
    # dependency. A block is removed only while it holds Phoenix's own colours: one the
    # developer has tuned is theirs, and is left, with a notice.
    defp phoenix_theme_comment, do: ~r{/\* daisyUI theme plugin\..*?\*/\n}s

    defp daisyui_theme,
      do: ~r/@plugin "[^"\n]*daisyui-theme" \{\n  name: "(?:dark|light)";\n.*?\n\}\n\n?/s

    # Every colour and size of Phoenix's two themes, as phx_new 1.8 writes them. A theme is
    # Phoenix's while it holds all of them; one changed value makes it the developer's.
    @phoenix_themes %{
      "dark" => [
        "--color-base-100: oklch(30.33% 0.016 252.42);",
        "--color-base-200: oklch(25.26% 0.014 253.1);",
        "--color-base-300: oklch(20.15% 0.012 254.09);",
        "--color-base-content: oklch(97.807% 0.029 256.847);",
        "--color-primary: oklch(58% 0.233 277.117);",
        "--color-primary-content: oklch(96% 0.018 272.314);",
        "--color-secondary: oklch(58% 0.233 277.117);",
        "--color-secondary-content: oklch(96% 0.018 272.314);",
        "--color-accent: oklch(60% 0.25 292.717);",
        "--color-accent-content: oklch(96% 0.016 293.756);",
        "--color-neutral: oklch(37% 0.044 257.287);",
        "--color-neutral-content: oklch(98% 0.003 247.858);",
        "--color-info: oklch(58% 0.158 241.966);",
        "--color-info-content: oklch(97% 0.013 236.62);",
        "--color-success: oklch(60% 0.118 184.704);",
        "--color-success-content: oklch(98% 0.014 180.72);",
        "--color-warning: oklch(66% 0.179 58.318);",
        "--color-warning-content: oklch(98% 0.022 95.277);",
        "--color-error: oklch(58% 0.253 17.585);",
        "--color-error-content: oklch(96% 0.015 12.422);",
        "--radius-selector: 0.25rem;",
        "--radius-field: 0.25rem;",
        "--radius-box: 0.5rem;",
        "--size-selector: 0.21875rem;",
        "--size-field: 0.21875rem;",
        "--border: 1.5px;",
        "--depth: 1;",
        "--noise: 0;"
      ],
      "light" => [
        "--color-base-100: oklch(98% 0 0);",
        "--color-base-200: oklch(96% 0.001 286.375);",
        "--color-base-300: oklch(92% 0.004 286.32);",
        "--color-base-content: oklch(21% 0.006 285.885);",
        "--color-primary: oklch(70% 0.213 47.604);",
        "--color-primary-content: oklch(98% 0.016 73.684);",
        "--color-secondary: oklch(55% 0.027 264.364);",
        "--color-secondary-content: oklch(98% 0.002 247.839);",
        "--color-accent: oklch(0% 0 0);",
        "--color-accent-content: oklch(100% 0 0);",
        "--color-neutral: oklch(44% 0.017 285.786);",
        "--color-neutral-content: oklch(98% 0 0);",
        "--color-info: oklch(62% 0.214 259.815);",
        "--color-info-content: oklch(97% 0.014 254.604);",
        "--color-success: oklch(70% 0.14 182.503);",
        "--color-success-content: oklch(98% 0.014 180.72);",
        "--color-warning: oklch(66% 0.179 58.318);",
        "--color-warning-content: oklch(98% 0.022 95.277);",
        "--color-error: oklch(58% 0.253 17.585);",
        "--color-error-content: oklch(96% 0.015 12.422);",
        "--radius-selector: 0.25rem;",
        "--radius-field: 0.25rem;",
        "--radius-box: 0.5rem;",
        "--size-selector: 0.21875rem;",
        "--size-field: 0.21875rem;",
        "--border: 1.5px;",
        "--depth: 1;",
        "--noise: 0;"
      ]
    }

    defp phoenix_theme?(block) do
      case Regex.run(~r/name: "(dark|light)";/, block, capture: :all_but_first) do
        [name] -> declarations(block) == Map.fetch!(@phoenix_themes, name)
        _ -> false
      end
    end

    defp declarations(block) do
      block
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&String.starts_with?(&1, "--"))
    end

    defp with_design_system(content) do
      content
      |> String.replace(phoenix_theme_comment(), "")
      |> String.replace(daisyui_theme(), fn block ->
        if phoenix_theme?(block), do: "", else: block
      end)
      |> String.replace(
        tailwind_import(),
        fn import ->
          import <>
            render("design_system.css",
              design_system_css: @design_system_css,
              marker: @design_system_marker
            )
        end,
        global: false
      )
      # After Phoenix's own sources, not right after the import: no rule may come before
      # Phoenix's second `@import`.
      |> String.replace(
        phoenix_lib_source(),
        fn source -> source <> ~s|@source "#{@design_system_lib}";| <> line_end(source) end,
        global: false
      )
      |> String.trim_trailing()
      |> Kernel.<>("\n\n" <> render("design_system_own.css", marker: @own_styles_marker))
    end

    # The components' templates are a source only after Phoenix's own; a stylesheet without
    # Phoenix's line is told what to add.
    defp source_notice(igniter, styled) do
      if styled =~ ~s|@source "#{@design_system_lib}";|,
        do: igniter,
        else:
          Igniter.add_notice(igniter, """
          #{@app_css} has no `@source` of Phoenix's for the application's templates, so the design
          system's components' templates were not named as a source for Tailwind. Their
          utilities need it, after the stylesheet's other sources:

              @source "#{@design_system_lib}";
          """)
    end

    defp theme_notice(igniter, styled) do
      if styled =~ "daisyui-theme" do
        Igniter.add_notice(igniter, """
        #{@app_css} keeps a daisyUI theme of the project's own, which sets daisyUI's colours over
        the design system's. Remove it to take the design system's look, or keep it, and the
        design system's tokens and fonts, under it.
        """)
      else
        igniter
      end
    end

    defp design_system_warning(path) do
      """
      The installer found no line in #{path} starting `@import "tailwindcss"` to put the
      design system's import after, so the design system was not imported. To use it, import
      its layer after Tailwind's, keep daisyUI's own themes off, and remove any daisyui-theme:

          @import "#{@design_system_css}";

      #{@design_system}/README.md says more.
      """
    end

    # The fonts the layer names, served by the application from the package: the page loads
    # nothing from another origin.
    defp design_system_fonts(igniter, endpoint) do
      case Igniter.Project.Module.find_module(igniter, endpoint) do
        {:ok, {igniter, source, _zipper}} ->
          if Rewrite.Source.get(source, :content) =~ "from: {:ehos_design" do
            igniter
          else
            Igniter.Project.Module.find_and_update_module!(igniter, endpoint, &serve_fonts/1)
          end

        {:error, igniter} ->
          Igniter.add_warning(igniter, fonts_warning(endpoint))
      end
    end

    @serve_fonts """
    # The design system's fonts, which assets/css/app.css names under /ehos_design/fonts/, and the
    # EmpoweredHouse icon, which the root layout names under /ehos_design/icons/. Their paths carry
    # no version, so they are cached for a day and then revalidated. The icon's SVG is served from
    # this application's origin, so a browser that opens it as a page neither guesses another type
    # nor runs anything in it.
    plug Plug.Static,
      at: "/",
      from: {:ehos_design, "priv/static"},
      gzip: false,
      only: ~w(ehos_design),
      cache_control_for_etags: "public, max-age=86400",
      headers: %{
        "x-content-type-options" => "nosniff",
        "content-security-policy" => "#{@design_static_csp}"
      }
    """

    defp serve_fonts(zipper) do
      case Igniter.Code.Function.move_to_function_call_in_current_scope(
             zipper,
             :plug,
             2,
             &Igniter.Code.Function.argument_equals?(&1, 0, Plug.Static)
           ) do
        {:ok, zipper} ->
          {:ok, Igniter.Code.Common.add_code(zipper, @serve_fonts, placement: :after)}

        :error ->
          {:warning, "The endpoint has no `plug Plug.Static`. Add:\n\n" <> @serve_fonts}
      end
    end

    defp fonts_warning(endpoint) do
      "#{inspect(endpoint)} was not found, so the design system's fonts are not served. Add " <>
        "to the endpoint:\n\n" <> @serve_fonts
    end

    # A page that shows the design system, in the browser pipeline Phoenix generates, where
    # Phoenix puts a LiveView: `lib/<app>_web/live/`, whether or not the project has Igniter's
    # Phoenix extension, which `proper_location/2` would need to choose that folder. Written once:
    # a module that exists, wherever it is, is the developer's.
    defp design_system_page(igniter, nil, _app, _web), do: igniter

    defp design_system_page(igniter, router, app, web) do
      live = Module.concat(web, DesignSystemLive)
      {exists?, igniter} = Igniter.Project.Module.module_exists(igniter, live)

      case design_system_state(igniter) do
        {igniter, :declined, _content} ->
          igniter

        {igniter, _state, _content} when exists? ->
          design_system_route(igniter, router, web)

        {igniter, _state, _content} ->
          igniter
          |> write_template(
            "design_system_live.ex",
            "lib/#{app}_web/live/design_system_live.ex",
            module: live,
            web: web
          )
          |> write_template(
            "design_system_live_test.exs",
            "test/#{app}_web/live/design_system_live_test.exs",
            module: Module.concat(web, DesignSystemLiveTest),
            conn_case: Module.concat(web, ConnCase)
          )
          |> design_system_route(router, web)
      end
    end

    # A route to the page at any path is the developer's, and is kept; a mention of the module
    # elsewhere, in a comment say, is not a route.
    defp design_system_route(igniter, router, web) do
      {routed?, igniter} = live_routed?(igniter, router, "DesignSystemLive")

      if routed? do
        igniter
      else
        Igniter.Libs.Phoenix.append_to_scope(
          igniter,
          "/",
          ~s|live "/design-system", DesignSystemLive|,
          arg2: web,
          with_pipelines: [:browser],
          router: router
        )
      end
    end

    defp create_module(igniter, module, template, assigns) do
      path = Igniter.Project.Module.proper_location(igniter, module)
      write_rendered(igniter, path, render(template, assigns))
    end

    defp create_test(igniter, module, template, assigns) do
      path = Igniter.Project.Module.proper_location(igniter, module, :test)
      write_rendered(igniter, path, render(template, assigns))
    end

    defp write_template(igniter, template, target, assigns) do
      write_rendered(igniter, target, render(template, assigns))
    end

    # A file that exists is the developer's, and is left out before anything is created.
    # `create_new_file/4` with `on_exists: :skip` is not enough: for a file Igniter has not read
    # yet, it reads it, puts the new content over it, and writes that.
    defp write_rendered(igniter, target, content) do
      if Igniter.exists?(igniter, target),
        do: igniter,
        else: Igniter.create_new_file(igniter, target, content)
    end

    defp copy_file(igniter, source, target) do
      write_rendered(igniter, target, :ehos_app |> Application.app_dir(source) |> File.read!())
    end

    defp render(template, assigns) do
      :ehos_app
      |> Application.app_dir(Path.join("priv/templates/ehos_app.install", template <> ".eex"))
      |> EEx.eval_file(assigns: assigns)
    end
  end
else
  defmodule Mix.Tasks.EhosApp.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()} | Install `igniter` to use"
    @moduledoc __MODULE__.Docs.long_doc()

    use Mix.Task

    @impl Mix.Task
    def run(_argv) do
      Mix.shell().error("""
      The task 'ehos_app.install' requires igniter. Please install igniter and try again.

      For more information, see: https://hexdocs.pm/igniter/readme.html#installing-igniter
      """)

      exit({:shutdown, 1})
    end
  end
end
