defmodule Ehosctl.Deploy do
  @moduledoc """
  `ehosctl deploy <application> --env E --image <repository>@sha256:… --manifest <file>`: deploys
  an image, by digest, with its application manifest, to an environment, as the console's deploy
  page does (eh-os D-52, D-53,
  [`docs/manifest.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/manifest.md#deploying-with-one)).

  It sends `POST /api/v1/deployments?environment=E&image=…` with the manifest as its body, the bytes
  of the file as they are, since EHOS keeps and digests the manifest as it was sent. The manifest
  must be for `<application>`, or nothing is sent: the name on the command line is what the person
  meant to deploy, and a manifest of another application would deploy that one.

  `--graph <file>`, given once for each graph document of the application, its domains', its
  contracts' and its process modules', sends it with the manifest, as its pipeline writes them
  with `mix ehos_contract.graph --output-dir` (eh-os D-123, D-134, eh-os#785): the body is then
  `multipart/form-data`, the manifest's part first and a part `graph` for each document, each the
  bytes of its file, UTF-8. Before it signs in and sends the request, it says on stderr how many
  documents go with the manifest and how many bytes they are in all, unless under `--json`. EHOS
  takes at most 512 documents, 32 MiB in all and 1 MiB each, and past any of these they are
  refused here, in the words EHOS would answer, and nothing is sent.
  EHOS keeps what it reads of them for the landscape of applications (`ehosctl landscape`), and
  refuses the deployment, with each reason, when one is broken or claims another application's
  facts. Without `--graph` the body is the manifest alone, as before, which an EHOS older than
  eh-os#785 takes too; one that old reads a body with documents as a manifest, and refuses it,
  and one older than eh-os#884 refuses a contract's or a process module's document.

  `ehosctl deploy <application> --env E --build <id | commit>`, or `--build latest --ref <ref>`,
  deploys a build the application's CI registered (eh-os
  [D-146](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0146-a-build-is-a-record-of-its-own-registered-by-ci-with-the-commit-it-came-from-a-deployment-names-a-build-and-a-promotion-s-review-links-to-what-changed.md),
  [`docs/manifest.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/manifest.md#deploying-a-build)):
  `POST /api/v1/deployments?environment=E&application=A&build=…`, with no body, since the build
  holds its image, its manifest and its graph documents. A build is named by its id
  (`ehosctl builds list`), by a commit, or as `latest` of a ref given in full as GitHub's token
  names it (`refs/heads/main`); EHOS takes a commit and `latest` among the builds a pipeline
  registered, never one a person did, which is deployed by its id alone. `--repository owner/name`
  narrows a commit or `latest` to one repository, needed when builds of more than one match. What
  EHOS refuses beside a build, `--image`, `--manifest`, `--bundle`, `--graph`, `--commit`, a `--ref`
  with an id or a commit, is refused here, and so is `--preview`, since EHOS previews a manifest.
  The deployment is named as its build is, and is followed as any other is. An EHOS before
  builds refuses it for the image it lacks.

  `--create-env`, with `--build`, creates the ephemeral environment first when EHOS has none of
  that name, as the console's deploy page does
  ([D-156](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0156-a-person-chooses-which-build-runs-in-an-ephemeral-environment-and-the-template-previews-a-pull-request-only-when-its-repository-turns-previews-on.md)):
  it reads `GET /api/v1/environments/E`, and on EHOS's `not_found` sends
  `POST /api/v1/environments` for an ephemeral environment of the application, from `--template`
  or the installation's default environment template (`Ehosctl.Env.create_ephemeral/5`), without
  its role entries and people agreement with `--no-role-bindings` (eh-os D-161), then the
  deployment. Each is decided and recorded on its own. A pipeline's credential may not read an
  environment, so in a job `--create-env` is refused, with how to create the environment first.
  A refusal at the count names the environments that hold it (`Ehosctl.AtCount`) and deploys
  nothing. When EHOS answers that it deployed nothing, the environment it created stays, and the
  error says so. Under `--json`, the answer, or the error, holds the environment it created as
  `created_environment`. Before it acts on an environment named `<application>-pr-<n>`, `deploy`
  says on stderr, unless under `--json`, that the pipeline of a pull request may deploy over it
  and remove it (`Ehosctl.Env.pull_request_warning/2`).

  `--bundle <dir>` deploys a bundle, as `mix ehos_contract.bundle --output-dir` writes it, in place
  of `--manifest` and `--graph`: its manifest and its graph documents, each checked against the size
  and digest its `bundle.json` gives (`Ehosctl.Bundle`), sent as they would be from their files.
  Its assistant document goes after them, as the part `assistant`, when the installation's EHOS
  reads `ehos.bundle/v3`, and its export document last, as the part `ei_export`, when it reads `v4`
  (`Ehosctl.Bundle.for_installation/3`); otherwise each is left out, with a warning on stderr, or
  under `--json` in the `warnings` of the answer or of the error. An export document that EHOS refuses does not refuse the deployment: no
  view of it then leaves the installation (eh-os D-260).
  Deploying from files stays, for an application built outside CI (D-146).

  `--commit` and `--ref` state where the image came from, sent as the parameters `commit` and
  `ref` only when the person gives them: a checkout's commit has no tie to the image deployed, so
  it is never sent for them (eh-os D-129). Their form is checked as EHOS checks it, their truth by
  no one, and EHOS shows them beside the digest as stated by that person. A pipeline's deployment
  is named by the GitHub run its credential was exchanged for, and what it states is not taken.
  What EHOS answers says where the deployment came from, by its kind (`Ehosctl.Source`).

  It needs `ehos.application.deploy` in the environment, and `ehos.application.register` too when
  the manifest puts another authority in force, or when the assistant document opens to an AI
  assistant a capability that the deployment in force hides (eh-os D-214). A refusal is printed
  in the deploy page's words.

  EHOS answers once the cluster has the deployment's objects, while it is `activating`. `deploy`
  then waits (eh-os#413): it reads the application's deployments in the environment
  (`Ehosctl.Deployments`), after two seconds and then further apart, up to ten seconds, prints
  each state the deployment moves to, and ends when EHOS says it is `active` (exit 0), `failed`,
  with its failure, `superseded`, or `withdrawn` when its ephemeral environment is taken down
  (eh-os D-100) (exit 1, `:failed`), or when ten minutes pass first (exit 5,
  as for anything that may still change: it is said how to look later). A read EHOS did not
  answer is tried again until then; a refusal ends the wait, since EHOS records each one. Against an EHOS older than that
  route it says it cannot follow the deployment there, and exits 0, as it did before. `--no-wait`
  returns at once, as `deploy` did before it waited, and gives `ehosctl apps history` under
  `Next:`, which says whether the deployment became active. Under `--json`, one document at the end: EHOS's
  answer to the deployment, kept to the fields `ehosctl` reads, with its last `state` and
  `failure`, the `outcome` and the `addresses`.

  `ehosctl deploy <application> --env E --manifest <file> --preview`, or `--bundle <dir> --preview`,
  deploys nothing: it prints what the deployment would do, as the deploy page shows it before it
  is confirmed, from `POST /api/v1/deployments/preview?environment=E` (eh-os#373). The body is the
  manifest, and a bundle's assistant document and export document after it, as a deployment sends
  them, without the graph documents, which the preview does not check (eh-os#2048). It takes the
  export document and does not check it either. That is the
  application, and whether EHOS knows it yet; both of the manifest's digests and the version in
  force; what its authority adds and takes away, as `ehosctl apps review` says it
  (`Ehosctl.Review`); whether it also needs `ehos.application.register`; each need's binding;
  the hosts outside the installation it reaches, from an EHOS that says them (eh-os D-135);
  what it changes in sign-in and in reading the company's people; the mail it asks to send
  through EHOS against what the deployments in force there ask, from an EHOS that says it (eh-os
  D-140); the CPU and memory its containers ask for, and whether the environment's quota has room
  for it, from an EHOS that says them (eh-os D-143); what the assistant document opens to an AI
  assistant that the deployment in force hides, which also needs `ehos.application.register`
  (eh-os D-214), from an EHOS that reads the document in a preview; and every reason it would be
  refused. An older EHOS previews the manifest alone and leaves `capabilities_opened` out, which a
  newer one gives as `[]` for a document that opens nothing (eh-os#2264), so when a document was
  sent and the answer leaves it out, a warning says that the deployment checks it. It
  exits 0 when there is none, and 1, `:failed`, with the preview printed, when there is one. The
  preview takes no image, so `--image` is refused with `--preview`.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Bundle
  alias Ehosctl.Config
  alias Ehosctl.Deployments
  alias Ehosctl.Env
  alias Ehosctl.Failure
  alias Ehosctl.HTTP
  alias Ehosctl.Mail
  alias Ehosctl.ManifestFile
  alias Ehosctl.Multipart
  alias Ehosctl.Output
  alias Ehosctl.PeopleParts
  alias Ehosctl.Refusal
  alias Ehosctl.Review
  alias Ehosctl.Source
  alias EhosPlatform.Shell

  require Ehosctl.Api

  @digest ~r/\Asha256:[0-9a-f]{64}\z/

  # EHOS takes at most this many documents with a deployment, and at most this many bytes of them
  # in all (eh-os D-134), and stops reading the body past either; more are refused here, before
  # anything is sent, in the words EHOS answers (`Ehos.Landscape`, `EhosWeb.Plugs.DeploymentParts`).
  @most_graphs 512
  @most_graph_bytes 33_554_432

  @impl Ehosctl.Command
  def name, do: :deploy

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :applications

  @impl Ehosctl.Command
  def summary, do: "Deploy a build to an environment."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Deploy a build, or an image and its application manifest, to an environment, and wait " <>
          "until the deployment is active. With --preview, show what the deployment would do.",
      args: [
        application: [
          value_name: "APPLICATION",
          required: true,
          help: "The name of the application, as its application manifest names it."
        ]
      ],
      options: [
        env: [
          long: "--env",
          value_name: "ENVIRONMENT",
          required: true,
          help: "The environment to deploy to."
        ],
        image: [
          long: "--image",
          value_name: "IMAGE",
          help:
            "The image, by digest: <registry>/<repository>@sha256:<digest>. A deployment " <>
              "needs it, unless you give --build. A preview does not accept it."
        ],
        manifest: [
          long: "--manifest",
          value_name: "FILE",
          help:
            "The JSON file of the application manifest, as it was generated. Give - " <>
              "for stdin. Required unless you give --bundle or --build."
        ],
        bundle: [
          long: "--bundle",
          value_name: "DIR",
          help:
            "The directory of a bundle, as `mix ehos_contract.bundle --output-dir` writes it. " <>
              "It replaces --manifest and --graph. With --preview, EHOS previews its manifest " <>
              "and its assistant document."
        ],
        build: [
          long: "--build",
          value_name: "BUILD",
          help:
            "A build that the pipeline of the application registered: its id from " <>
              "`ehosctl builds list`, a commit, or latest with --ref."
        ],
        template: [
          long: "--template",
          value_name: "TEMPLATE",
          help:
            "With --create-env: the environment template to create the environment from. If " <>
              "you do not give one, EHOS uses the default of the installation."
        ],
        repository: [
          long: "--repository",
          value_name: "OWNER/NAME",
          help:
            "The GitHub repository of the build, with --build and a commit or latest. Required " <>
              "when builds of more than one repository match."
        ],
        commit: [
          long: "--commit",
          value_name: "SHA",
          help:
            "The commit that the image came from, as you state it: 40 or 64 lowercase " <>
              "hexadecimal characters. EHOS shows it beside the digest as your statement. ehosctl " <>
              "never reads it from a checkout."
        ],
        graph: [
          long: "--graph",
          value_name: "FILE",
          multiple: true,
          help:
            "A graph document, as `mix ehos_contract.graph --output-dir` writes it. Give it " <>
              "once for each document, at most #{@most_graphs}. Not accepted with --preview."
        ],
        ref: [
          long: "--ref",
          value_name: "REF",
          help:
            "With --build latest: the full ref of the build, as GitHub names it, such as " <>
              "refs/heads/main. Without --build: the branch or tag that the image came from, " <>
              "as you state it."
        ]
      ],
      flags:
        [
          preview: [
            long: "--preview",
            help:
              "Show what the deployment would do, and each reason that EHOS would refuse it. " <>
                "Deploy nothing."
          ],
          create_env: [
            long: "--create-env",
            help:
              "With --build: if the environment does not exist, create it first as an " <>
                "ephemeral environment of the application. If EHOS refuses the deployment, the " <>
                "environment stays until it expires."
          ],
          no_role_bindings: Env.no_role_bindings_flag("With --create-env: create"),
          no_wait: [
            long: "--no-wait",
            help:
              "Return when EHOS decides the deployment. Do not wait until the deployment is " <>
                "active or fails, which can take up to 10 minutes."
          ]
        ] ++ Output.json_flag()
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], %{options: %{build: build}} = parsed, opts) when is_binary(build),
    do: deploy_build(build, parsed, opts)

  def call([], parsed, opts) do
    application = parsed.args.application
    %{env: env, image: image, commit: commit, ref: ref} = parsed.options
    %{preview: preview?, no_wait: no_wait?, json: json?} = parsed.flags
    graphs = parsed.options[:graph] || []

    with :ok <- not_created(parsed, opts),
         :ok <- image(image, preview?),
         {:ok, stated} <- stated(commit, ref, preview?),
         :ok <- graphs(graphs, preview?),
         {:ok, manifest, where, {documents, _bytes} = read, bundle} <-
           files(parsed.options, graphs, opts),
         :ok <- for_application(manifest, where, application),
         {:ok, trailing, left_out} <- trailing(bundle, opts) do
      if preview? do
        # EHOS's preview does not check the graph documents, so they are not sent (eh-os#2048).
        preview(
          {body(manifest, [], trailing), List.keymember?(trailing, "assistant", 0), left_out},
          {application, env, deploy_command(parsed, opts)},
          json?,
          opts
        )
      else
        sending(read, trailing, json?)
        Output.warnings(left_out, json?)
        warn_pull_request(application, env, json?)
        query = [environment: env, image: image] ++ stated

        deploy(
          body(manifest, documents, trailing),
          {"/api/v1/deployments?" <> URI.encode_query(query), application, env},
          {not no_wait?, json?, beside("warnings", Output.warnings_json(left_out))},
          opts
        )
      end
    end
  end

  # The manifest and the graph documents, from their files or from a bundle (eh-os D-146), which
  # holds both, so it is given in place of them.
  defp files(%{manifest: file, bundle: dir} = options, graphs, opts) do
    cond do
      is_binary(options.repository) ->
        {:error, :invalid,
         "--repository works only with --build: it narrows the builds that a commit or " <>
           "latest names. Give --build, or leave out --repository."}

      is_binary(dir) and (is_binary(file) or graphs != []) ->
        {:error, :invalid,
         "--bundle replaces --manifest and --graph: the bundle holds the application manifest " <>
           "and the graph documents. Give --bundle, or --manifest and --graph."}

      true ->
        read_files(dir, file, graphs, opts)
    end
  end

  defp read_files(dir, _file, _graphs, _opts) when is_binary(dir) do
    with {:ok, bundle} <- Bundle.read(dir),
         do:
           {:ok, bundle.manifest, Refusal.shown(Path.join(dir, "ehos.manifest.json")),
            {bundle.graphs, bundle.graph_bytes}, bundle}
  end

  defp read_files(_dir, file, graphs, opts) when is_binary(file) do
    with {:ok, manifest} <- ManifestFile.read(file, opts),
         {:ok, read} <- documents(graphs, opts),
         do: {:ok, manifest, ManifestFile.where(file), read, nil}
  end

  defp read_files(_dir, _file, _graphs, _opts),
    do:
      {:error, :invalid,
       "Nothing to deploy. Give --build with a build that the pipeline registered, " <>
         "--bundle with the directory of a bundle, or --manifest with --image."}

  # As the image is: the preview does not check the graph documents, so they are refused rather
  # than ignored. A bundle's are left out of the preview, which says it previews the manifest and
  # the assistant document.
  defp graphs([_ | _], true),
    do:
      {:error, :invalid,
       "--preview does not accept --graph: EHOS does not check the graph documents in a " <>
         "preview. Give the graph documents when you deploy."}

  defp graphs(graphs, _preview?) when length(graphs) > @most_graphs,
    do:
      {:error, :invalid,
       "You gave #{length(graphs)} graph documents, and a deployment takes at most " <>
         "#{@most_graphs}. ehosctl sent nothing."}

  # stdin is the manifest's, or nothing's: a document named - would be read after it, and empty.
  defp graphs(graphs, _preview?) do
    if "-" in graphs,
      do:
        {:error, :invalid,
         "--graph takes a file: ehosctl does not read a graph document from stdin, and sent " <>
           "nothing."},
      else: :ok
  end

  # Read one at a time, the bytes summed as they are, so documents past the bound in all are
  # refused without holding more of them than it.
  defp documents(files, opts) do
    opts = Keyword.put(opts, :what, "graph document")

    Enum.reduce_while(files, {:ok, [], 0}, fn file, {:ok, read, bytes} ->
      with {:ok, document} <- ManifestFile.read(file, opts),
           bytes = bytes + byte_size(document),
           :ok <- in_all(bytes) do
        {:cont, {:ok, [document | read], bytes}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, read, bytes} ->
        {:ok, {Enum.reverse(read), bytes}}

      error ->
        error
    end
  end

  # The parts after the graph documents. A bundle's assistant document and its export document go
  # only to an EHOS that reads each (`Ehosctl.Bundle`); a deployment from files carries neither. A
  # deployment sends no index, so a bundle with neither document needs no question.
  defp trailing(nil, _opts), do: {:ok, [], []}
  defp trailing(%{assistant: nil, ei_export: nil}, _opts), do: {:ok, [], []}

  defp trailing(bundle, opts) do
    with {:ok, bundle, left_out} <-
           Bundle.for_installation(bundle, Keyword.fetch!(opts, :installation), opts),
         do: {:ok, Bundle.part(bundle, :assistant) ++ Bundle.part(bundle, :ei_export), left_out}
  end

  # Said once nothing is left to refuse here, before the credential is fetched and the request
  # made, on stderr; not under `--json`, whose stderr holds a refusal's document alone, as
  # `follow/5` says nothing either.
  defp sending(_read, _trailing, true), do: :ok
  defp sending({[], _bytes}, [], false), do: :ok

  defp sending(read, trailing, false) do
    sent = graphs_sent(read) ++ Enum.map(trailing, fn {part, _bytes} -> named(part) end)
    Output.progress("Sending with the application manifest: #{enumerated(sent)}.")
  end

  defp graphs_sent({[], _bytes}), do: []

  defp graphs_sent({documents, bytes}),
    do: ["#{count(length(documents))}, #{bytes} bytes in all"]

  defp named("assistant"), do: "the assistant document"
  defp named("ei_export"), do: "the export document"

  defp enumerated([sent]), do: sent
  defp enumerated(sent), do: Enum.join(Enum.drop(sent, -1), ", ") <> ", and " <> List.last(sent)

  defp in_all(bytes) when bytes > @most_graph_bytes,
    do:
      {:error, :invalid,
       "The graph documents are larger than #{@most_graph_bytes} bytes in all, the most that " <>
         "a deployment takes. ehosctl sent nothing."}

  defp in_all(_bytes), do: :ok

  defp count(1), do: "1 graph document"
  defp count(n), do: "#{n} graph documents"

  # eh-os#785: the manifest alone as before, or with the documents as a multipart body, the
  # manifest's part first, each part the bytes of its file, and `trailing`'s parts last.
  defp body(manifest, [], []), do: {:raw, "application/json", manifest}

  defp body(manifest, documents, trailing),
    do: Multipart.body([{"manifest", manifest} | Enum.map(documents, &{"graph", &1})] ++ trailing)

  # As the image is: the preview does not record where the image came from, so it is refused.
  defp stated(nil, nil, true), do: {:ok, []}

  defp stated(_commit, _ref, true),
    do:
      {:error, :invalid,
       "--preview does not accept --commit or --ref: EHOS does not record them in a " <>
         "preview. Give them when you deploy."}

  defp stated(commit, ref, false), do: Source.stated(commit, ref)

  # EHOS's preview takes no image. An image given with
  # `--preview` would be checked by nothing, and a preview that passed would seem to say it was
  # (the deploy page checks it is pinned by digest before it previews). It is refused rather than
  # ignored, so that what a preview prints is all it checked.
  defp image(nil, false),
    do:
      {:error, :invalid,
       "A deployment needs --image, the image by digest: " <>
         "<registry>/<repository>@sha256:<digest>. To see what the deployment would do " <>
         "without an image, give --preview."}

  defp image(_image, false), do: :ok
  defp image(nil, true), do: :ok

  defp image(_image, true),
    do:
      {:error, :invalid,
       "--preview does not accept --image: EHOS checks the image when you deploy. Remove " <>
         "--image from the preview."}

  # What `--json` gives beside EHOS's answer, and beside the kind and the message of an error: the
  # environment that `--create-env` created for the deployment, and a warning for each document of
  # the bundle that stays out.
  @beside ~w(created_environment warnings)

  defp beside(_key, none) when none in [nil, []], do: %{}
  defp beside(key, value) when key in @beside, do: %{key => value}

  defp deploy(body, {path, application, env}, {wait?, json?, beside}, opts) do
    installation = Keyword.fetch!(opts, :installation)

    sent = Api.answer(installation, :post, path, body, opts)

    case answered(sent, installation, application, env) do
      {:ok, body} when wait? ->
        body |> Map.merge(beside) |> follow(application, env, json?, opts)

      # Not waited for: where to see if it became active comes next.
      {:ok, body} ->
        text =
          Output.lines([
            deployed(body, application, env),
            "",
            Output.next([
              Config.command(
                "ehosctl apps history #{Shell.word(application)} --env #{Shell.word(env)}",
                installation
              )
            ])
          ])

        {:ok, %{text: text, json: Map.merge(body, beside)}}

      error ->
        error
        |> Refusal.with_fields(beside)
        |> created_stays(beside, nothing_deployed?(sent), installation)
    end
  end

  # The environment `--create-env` created is named under `--json` whatever the error. It is said to
  # stay, with how to remove it, only when nothing was deployed there: a deployment that went
  # unanswered, or that a gateway answered, may have been, and one decided and then superseded or
  # failed was, and another may run there now.
  defp created_stays(error, %{"created_environment" => %{"name" => name}}, true, installation),
    do:
      Refusal.added(
        error,
        "\nThe ephemeral environment #{Refusal.shown(name)}, which ehosctl created for the " <>
          "deployment, stays until it expires." <> remove_it(name, installation)
      )

  defp created_stays(error, _beside, _nothing_deployed?, _installation), do: error

  # The name is EHOS's: quoted for a shell, and no command at all where the line would be printed
  # in double quotes, which let a shell expand what the single quotes kept. Only mentioned: what
  # to do about the refusal itself, when EHOS's sentence gives it, comes under it.
  defp remove_it(name, installation),
    do:
      Output.mentioned([
        " ",
        {:command, Config.command("ehosctl env remove #{Shell.word(name)}", installation)},
        " removes it sooner."
      ])

  defp nothing_deployed?({:error, _kind, _message, :sent}), do: false

  defp nothing_deployed?({:ok, %{status: status, body: body}}),
    do:
      not (is_map(body) and is_map_key(body, "deployment")) and
        (status in 400..499 or (status >= 500 and Api.coded?(body)))

  defp nothing_deployed?(_not_sent), do: true

  defp for_application(manifest, where, application) do
    case JSON.decode(manifest) do
      {:ok, %{"application" => ^application}} ->
        :ok

      {:ok, %{"application" => other}} when is_binary(other) ->
        {:error, :invalid,
         "#{where} is the application manifest of #{Refusal.shown(other)}, not of " <>
           "#{Refusal.shown(application)}. ehosctl sent nothing."}

      {:ok, %{"application" => _other}} ->
        {:error, :invalid,
         "#{where} is not an application manifest: its application is not text."}

      {:ok, %{}} ->
        {:error, :invalid,
         "#{where} is not an application manifest: it does not name an application."}

      _other ->
        {:error, :invalid,
         "#{where} is not an application manifest: it does not hold a JSON object."}
    end
  end

  # ehos-tools#364: the answer's fields read, so one a later EHOS adds reaches no script under
  # `--json`, as a history and a preview are kept.
  @answered ~w(deployment image digest authority_digest state source failure build)

  defp answered({:ok, %{status: 201, body: body}}, installation, application, env) do
    if is_map(body) and deployment?(body) do
      {:ok, body |> Map.take(@answered) |> Source.keeping()}
    else
      {:error, kind, message} = Api.unexpected(installation)

      {:error, kind,
       Failure.added(
         message,
         " EHOS answered 201, so it decided the deployment. Open the page of " <>
           "#{Refusal.shown(application)} in the console to see it in #{Refusal.shown(env)}."
       )}
    end
  end

  # A deployment decided and then failed or superseded: the refusal, and which deployment it was.
  defp answered(
         {:ok, %{status: status, body: %{"deployment" => id} = body} = answer},
         installation,
         _app,
         _env
       )
       when status in [409, 502] and is_binary(id) do
    failure =
      if is_binary(body["failure"]), do: " Its failure: #{Refusal.shown(body["failure"])}."

    answer
    |> Api.refusal(installation)
    |> Refusal.added(" Deployment #{Refusal.shown(id)}.#{failure}")
  end

  # eh-os D-146: a build that is not found, or one of several repositories, says how to name it.
  defp answered(
         {:ok, %{status: 404, body: %{"error" => "build_not_found"}} = answer},
         installation,
         application,
         _env
       ) do
    answer
    |> Api.refusal(installation)
    |> Refusal.added(
      Failure.new("",
        advice: "To see the builds of the application, run:",
        to_do: [Config.command("ehosctl builds list #{Shell.word(application)}", installation)]
      )
    )
  end

  # eh-os D-105: production takes a version only by a promotion of a candidate.
  defp answered(
         {:ok, %{status: 409, body: %{"error" => "promotion_required"}} = answer},
         installation,
         application,
         env
       ) do
    app = Refusal.shown(application)

    answer
    |> Api.refusal(installation)
    |> Refusal.added(
      Failure.new(
        " Deploy the version to an ephemeral environment of #{app} first. Then promote it.",
        advice: "To promote it, run:",
        to_do: [
          Config.command(
            "ehosctl promote #{Shell.word(application)} --candidate DEPLOYMENT " <>
              "--env #{Shell.word(env)}",
            installation
          )
        ]
      )
    )
  end

  defp answered(
         {:ok, %{status: 422, body: %{"error" => "repository_required"}} = answer},
         installation,
         _application,
         _env
       ) do
    answer
    |> Api.refusal(installation)
    |> Refusal.added(" Give the repository with --repository owner/name.")
  end

  defp answered({:ok, %{status: 422} = answer}, installation, _application, _env),
    do: ManifestFile.refused(answer, installation)

  # A 5xx with no code of EHOS's own, such as a gateway's timeout, may have come after the
  # deployment was decided.
  defp answered({:ok, %{status: status} = answer}, installation, application, env)
       when status >= 500 do
    refused = Api.refusal(answer, installation)

    if Api.coded?(answer.body),
      do: refused,
      else: Refusal.added(refused, maybe_deployed(application, env))
  end

  defp answered({:ok, answer}, installation, _application, _env),
    do: Api.refusal(answer, installation)

  defp answered({:error, kind, message, :sent}, _installation, application, env),
    do: {:error, kind, Failure.added(message, maybe_deployed(application, env))}

  defp answered(error, _installation, _application, _env), do: error

  defp maybe_deployed(application, env),
    do:
      " EHOS may have deployed it. Before you deploy again, open the page of " <>
        "#{Refusal.shown(application)} in the console and look at #{Refusal.shown(env)}."

  defp deployment?(body),
    do: Enum.all?(~w(deployment image digest authority_digest state), &is_binary(body[&1]))

  # The deployment as EHOS decided it: its outcome, and what it holds as values.
  defp deployed(body, application, env) do
    source = Source.line(body["source"])

    Output.lines([
      Output.outcome(
        :done,
        "EHOS decided a deployment of #{Refusal.shown(application)} to #{Refusal.shown(env)}."
      ),
      Output.values(
        [
          {"Deployment", Refusal.shown(body["deployment"])},
          {"State", Refusal.shown(body["state"])},
          {"Image", Refusal.shown(body["image"])}
        ] ++
          if(is_binary(body["build"]), do: [{"Build", Refusal.shown(body["build"])}], else: []) ++
          if(source, do: [{"Source", source}], else: []) ++
          [
            {"Manifest digest", Refusal.shown(body["digest"])},
            {"Authority digest", Refusal.shown(body["authority_digest"])}
          ]
      )
    ])
  end

  # The deployment as EHOS decided it, then each state it moves to. A read that fails while it
  # waits leaves the deployment standing, and an environment `--create-env` created for it too:
  # `--json` gives beside the error what it gives beside the answer.
  defp follow(body, application, env, json?, opts) do
    installation = Keyword.fetch!(opts, :installation)

    if not json?, do: Output.result(%{text: deployed(body, application, env), json: nil}, false)

    case Deployments.follow(installation, {application, env}, body, json?, opts) do
      code when is_integer(code) -> code
      error -> Refusal.with_fields(error, Map.take(body, @beside))
    end
  end

  ## A build

  # eh-os D-146: a build is named, and deployed with no body, since it holds its image, its
  # manifest and its graph documents. What EHOS would refuse beside it is refused here.
  defp deploy_build(build, parsed, opts) do
    application = parsed.args.application
    %{env: env, ref: ref, repository: repository} = parsed.options
    %{no_wait: no_wait?, json: json?} = parsed.flags

    with :ok <- alone(parsed),
         :ok <- template_created(parsed),
         :ok <- entries_created(parsed),
         {:ok, query} <- built(build, ref, repository, {application, opts}),
         :ok <- warn_pull_request(application, env, json?),
         {:ok, created} <- environment(parsed, opts) do
      query = [environment: env, application: application] ++ query

      deploy(
        :none,
        {"/api/v1/deployments?" <> URI.encode_query(query), application, env},
        {not no_wait?, json?, beside("created_environment", created)},
        opts
      )
    end
  end

  # Not under `--json`, whose stderr holds a refusal's document alone; the template's pipeline,
  # the pull request's own run, deploys with it.
  defp warn_pull_request(_application, _env, true), do: :ok
  defp warn_pull_request(application, env, false), do: Env.warn_pull_request(application, env)

  # eh-os D-156: as the console's deploy page, `--create-env` creates the ephemeral environment
  # first when there is none of that name: two decisions, each refused or recorded on its own.
  # EHOS counts before it checks the name, so whether one exists is read first: at the count, a
  # creation of one that exists is refused as one too many. A person or an agent who may create
  # one may read it; a pipeline's credential may not, and is told how to do without.
  defp environment(%{flags: %{create_env: false}}, _opts), do: {:ok, nil}

  defp environment(%{args: %{application: application}, options: options} = parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)
    env = options.env

    if Api.is_nameless(env) do
      {:error, :invalid, "#{Refusal.shown(env)} is not the name of an environment."}
    else
      installation
      |> Api.answer(:get, "/api/v1/environments/" <> Api.segment(env), nil, opts)
      |> existing(installation, {application, env, creation(parsed), parsed.flags.json}, opts)
    end
  end

  # An environment that exists got what its environment template held when EHOS made it, which
  # `--no-role-bindings` cannot take away: one EHOS says it made with them is refused. EHOS says
  # null for an environment that is not ephemeral, and an EHOS older than D-161 says nothing, so
  # each of those is deployed to; for an ephemeral one of the second, stderr says it is not known.
  defp existing(
         {:ok, %{status: 200, body: %{"environment" => %{"template_entries" => true}}}},
         installation,
         {application, env, {template, false}, _json?},
         _opts
       ),
       do:
         {:error, :invalid,
          Failure.new("ehosctl deployed nothing.",
            reason:
              "EHOS made #{Refusal.shown(env)} with the role entries and the people agreement " <>
                "of its environment template, and --no-role-bindings cannot take them away.",
            advice:
              "Deploy without --no-role-bindings, or deploy to another environment that you " <>
                "create with --no-role-bindings.",
            to_do: [
              Config.command(
                "ehosctl env create ENVIRONMENT --app #{Shell.word(application)}" <>
                  template_option(template) <> " --no-role-bindings",
                installation
              )
            ]
          )}

  defp existing(
         {:ok, %{status: 200, body: %{"environment" => %{"type" => "ephemeral"} = found}}},
         _installation,
         {_application, env, {_template, false}, false},
         _opts
       )
       when not is_map_key(found, "template_entries") do
    Output.warn(
      "EHOS did not say if it made #{Refusal.shown(env)} with the role entries and the people " <>
        "agreement of its environment template.",
      "ehosctl deploys to it: --no-role-bindings applies only to an environment that ehosctl " <>
        "creates."
    )

    {:ok, nil}
  end

  defp existing({:ok, %{status: 200}}, _installation, _creation, _opts), do: {:ok, nil}

  defp existing(
         {:ok, %{status: 404, body: %{"error" => "not_found"}}},
         _installation,
         {application, env, {template, entries?}, json?},
         opts
       ) do
    with {:ok, %{text: text, json: %{"environment" => created}} = output} <-
           Env.create_ephemeral(env, application, template, entries?, [json: json?] ++ opts) do
      # Its outcome, before the deployment's on stdout: on stderr, rendered as each text is, and
      # its warnings after it.
      Output.aside(text, json?)

      Output.warnings(Map.get(output, :warnings, []), json?)

      {:ok, created}
    end
  end

  defp existing(
         {:ok, %{body: %{"error" => "deployment_identity"}} = answer},
         installation,
         {application, env, {template, entries?}, _json?},
         _opts
       ) do
    template = if template, do: " --template #{Shell.word(template)}", else: ""
    template = if entries?, do: template, else: template <> " --no-role-bindings"

    answer
    |> Api.refusal(installation)
    |> Refusal.added(
      Failure.new(
        " --create-env reads the environment first, which a pipeline's credential cannot. In a " <>
          "GitHub Actions job, create the environment if it does not exist, then deploy " <>
          "without --create-env.",
        advice: "If the environment does not exist, create it:",
        to_do: [
          Config.command(
            "ehosctl env create #{Shell.word(env)} --app #{Shell.word(application)}#{template}",
            installation
          )
        ]
      )
    )
  end

  defp existing({:ok, answer}, installation, _creation, _opts),
    do: Api.refusal(answer, installation)

  defp existing({:error, _kind, _message, :sent} = unanswered, _installation, _creation, _opts),
    do: HTTP.unanswered_read(unanswered)

  defp existing(error, _installation, _creation, _opts), do: error

  defp template_created(%{options: %{template: template}, flags: %{create_env: false}})
       when is_binary(template),
       do:
         {:error, :invalid,
          "--template works only with --create-env: it names the environment template of the " <>
            "environment that ehosctl creates. Give --create-env, or remove --template."}

  defp template_created(_parsed), do: :ok

  defp template_option(nil), do: ""
  defp template_option(template), do: " --template #{Shell.word(template)}"

  # What `--create-env` creates the environment from: its environment template, and whether it
  # gets the role entries and the people agreement that the environment template holds.
  defp creation(%{options: options, flags: flags}),
    do: {options.template, not flags.no_role_bindings}

  defp entries_created(%{flags: %{no_role_bindings: true, create_env: false}}),
    do:
      {:error, :invalid,
       "--no-role-bindings works only with --create-env: it applies to the environment that " <>
         "ehosctl creates. Give --create-env, or remove --no-role-bindings."}

  defp entries_created(_parsed), do: :ok

  # As the console offers a new environment only for a build (eh-os D-156).
  defp not_created(%{flags: %{create_env: true}} = parsed, opts) do
    %{options: options, flags: flags} = parsed
    template = template_option(options[:template])
    entries = if flags[:no_role_bindings], do: " --no-role-bindings", else: ""

    {:error, :invalid,
     Failure.new("--create-env works only with --build.",
       advice: "Deploy a build with --build, or create the environment first:",
       to_do: [
         Config.command(
           "ehosctl env create #{Shell.word(options.env)} " <>
             "--app #{Shell.word(parsed.args.application)}#{template}#{entries}",
           Keyword.fetch!(opts, :installation)
         )
       ]
     )}
  end

  defp not_created(parsed, _opts), do: not_created(parsed)

  defp not_created(%{options: %{template: template}}) when is_binary(template),
    do:
      {:error, :invalid,
       "--template works only with --build and --create-env. Remove --template."}

  defp not_created(%{flags: %{no_role_bindings: true}}),
    do:
      {:error, :invalid,
       "--no-role-bindings works only with --build and --create-env. Remove " <>
         "--no-role-bindings."}

  defp not_created(_parsed), do: :ok

  defp alone(parsed) do
    case given(parsed) do
      [] ->
        :ok

      given ->
        {:error, :invalid,
         "--build does not accept #{Enum.join(given, ", ")}: a build holds its own image, " <>
           "application manifest and graph documents. ehosctl sent nothing."}
    end
  end

  defp given(%{options: options, flags: flags}) do
    [
      options.image && "--image",
      options.manifest && "--manifest",
      options.bundle && "--bundle",
      (options[:graph] || []) != [] && "--graph",
      options.commit && "--commit",
      flags.preview && "--preview"
    ]
    |> Enum.filter(&is_binary/1)
  end

  @commit ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/

  # `latest` with its ref in full, as GitHub's token names it; a commit; or a build's id. A
  # repository narrows a commit or `latest`, and an id names one build of its own.
  defp built("latest", nil, _repository, _where),
    do:
      {:error, :invalid,
       "--build latest needs --ref, the full ref of the build, such as refs/heads/main or " <>
         "refs/pull/42/merge."}

  defp built("latest", ref, repository, _where) do
    with {:ok, _stated} <- Source.stated(nil, ref) do
      if String.starts_with?(ref, "refs/"),
        do: {:ok, [build: "latest", ref: ref] ++ repository(repository)},
        else:
          {:error, :invalid,
           "--ref #{Refusal.shown(ref)} is not a full ref. With --build latest, give the ref " <>
             "as GitHub names it, such as refs/heads/#{Refusal.shown(ref)}."}
    end
  end

  defp built(build, ref, repository, where) do
    cond do
      ref != nil ->
        {:error, :invalid,
         "--ref works only with --build latest: a commit or the id of a build names the " <>
           "build without a ref. Remove --ref."}

      Regex.match?(@commit, build) ->
        {:ok, [build: build] ++ repository(repository)}

      repository != nil and Api.uuid?(build) ->
        {:error, :invalid,
         "--repository works only with a commit or latest: the id of a build names one build. " <>
           "Remove --repository."}

      Api.uuid?(build) ->
        {:ok, [build: String.downcase(build)]}

      true ->
        {:error, :invalid,
         Failure.new("--build #{Refusal.shown(build)} does not name a build.",
           reason:
             "--build takes the id of a build, a commit of 40 or 64 lowercase hexadecimal " <>
               "characters, or latest with --ref.",
           advice: "See the ids of the builds:",
           to_do: [builds_list(where)]
         )}
    end
  end

  defp builds_list({application, opts}) do
    Config.command(
      "ehosctl builds list #{Shell.word(application)}",
      Keyword.fetch!(opts, :installation)
    )
  end

  defp repository(nil), do: []
  defp repository(repository), do: [repository: repository]

  ## Previewing

  defp preview({body, assistant_sent?, left_out}, {application, env, command}, json?, opts) do
    installation = Keyword.fetch!(opts, :installation)
    path = "/api/v1/deployments/preview?" <> URI.encode_query(environment: env)

    with {:ok, preview, opened_given?} <-
           installation
           |> Api.answer(:post, path, body, opts)
           |> previewed(installation, application, env)
           |> warned(left_out, json?) do
      # A document left out is said with the others, so `--json` keeps it too.
      warnings = left_out ++ relay(preview) ++ unread(assistant_sent?, opened_given?)

      # Under `--json` the warnings are in the document, as stderr then holds a refusal's alone.
      output = %{
        text: preview_text(preview, command, installation),
        json: Map.put(preview, "warnings", Output.warnings_json(warnings)),
        warnings: warnings
      }

      # A preview with refusals is still printed whole, on stdout, as the deploy page shows it
      # with its reasons: the exit code says the deployment would not be taken.
      case preview["refusals"] do
        [] ->
          {:ok, output}

        _refusals ->
          Output.result(output, json?)
          Output.code(:failed)
      end
    end
  end

  # A refusal prints no preview, so what stays out of the deployment is said with it.
  defp warned({:ok, _preview, _opened_given?} = previewed, _left_out, _json?), do: previewed

  defp warned(error, left_out, json?) do
    Output.warnings(left_out, json?)
    Refusal.with_fields(error, beside("warnings", Output.warnings_json(left_out)))
  end

  # The preview of the application and the environment asked for, and no other.
  defp previewed({:ok, %{status: 200, body: body}}, installation, application, env) do
    # Whether EHOS gave `capabilities_opened`, which `kept/1` gives always.
    if preview?(body, application, env),
      do: {:ok, kept(body), is_map_key(body["diff"], "capabilities_opened")},
      else: Api.unexpected(installation)
  end

  defp previewed({:ok, %{status: 422} = answer}, installation, _application, _env),
    do: ManifestFile.refused(answer, installation)

  defp previewed({:ok, answer}, installation, _application, _env),
    do: Api.refusal(answer, installation)

  # A preview writes nothing, so one that went unanswered did nothing either.
  defp previewed(
         {:error, _kind, _message, :sent} = unanswered,
         _installation,
         _application,
         _env
       ),
       do: HTTP.unanswered_read(unanswered)

  defp previewed(error, _installation, _application, _env), do: error

  defp preview?(
         %{"application" => application, "environment" => env} = preview,
         application,
         env
       ),
       do: decided?(preview) and needs?(preview) and asks?(preview)

  defp preview?(_preview, _application, _env), do: false

  defp decided?(preview),
    do:
      is_boolean(preview["known"]) and digest?(preview["digest"]) and
        digest?(preview["authority_digest"]) and
        (is_nil(preview["in_force"]) or digest?(preview["in_force"])) and
        preview["authority"] in ["changed", "unchanged"] and Review.changes?(preview)

  defp needs?(preview),
    do:
      register?(preview["register"]) and all?(preview["needs"], &need?/1) and
        all?(Map.get(preview, "egress", []), &host?/1) and
        sign_in?(preview["sign_in"]) and people?(preview["people"])

  defp asks?(preview),
    do:
      mail?(preview["mail"]) and mail?(preview["mail_in_force"]) and
        compute?(preview["compute"]) and room?(preview["room"]) and
        all?(preview["refusals"], &is_binary/1)

  defp register?(%{"needed" => needed, "held" => held}),
    do: is_boolean(needed) and is_boolean(held)

  defp register?(_register), do: false

  defp need?(%{"need" => need, "engine" => engine} = asked)
       when is_binary(need) and is_binary(engine),
       do: nil_or_text?(asked["version"]) and binding?(asked)

  defp need?(_need), do: false

  # eh-os D-135: a host outside the installation the manifest names, with its port; absent from
  # an EHOS that predates `needs.egress`, and then none. eh-os D-141: whether it is the
  # installation's mail relay, absent from an EHOS before that, and then not.
  defp host?(%{"host" => host, "port" => port} = egress) when is_binary(host),
    do:
      is_integer(port) and port in 1..65_535 and
        Map.get(egress, "mail_relay", false) in [true, false]

  defp host?(_host), do: false

  # Bound to a resource, or refused with why: one of the two.
  defp binding?(%{"bound" => bound} = need),
    do: is_binary(bound) and not Map.has_key?(need, "refused")

  defp binding?(%{"refused" => why}), do: is_binary(why)
  defp binding?(_need), do: false

  defp sign_in?(nil), do: true

  defp sign_in?(%{"adds" => adds, "applications" => applications}) when is_boolean(adds),
    do: all?(applications, &signs_in?/1)

  defp sign_in?(_sign_in), do: false

  defp signs_in?(%{"name" => name, "new" => new, "agreed" => agreed}),
    do: is_binary(name) and is_boolean(new) and is_boolean(agreed)

  defp signs_in?(_application), do: false

  # One of the two forms eh-os sends, and only it: `--json` keeps the keys read of each.
  @people_fields ~w(adds added list capabilities)

  defp only_people(%{"removes" => true}), do: %{"removes" => true}
  defp only_people(people), do: people && Map.take(people, @people_fields)

  defp people?(nil), do: true
  defp people?(%{"removes" => true} = people), do: not Map.has_key?(people, "adds")

  defp people?(%{"adds" => adds} = people),
    do: is_boolean(adds) and not Map.has_key?(people, "removes") and asked_parts?(people)

  defp people?(_people), do: false

  # eh-os D-259: the two parts it asks for, and those that are new there; none of the three from an
  # EHOS from before them.
  defp asked_parts?(%{"added" => added} = people),
    do: PeopleParts.parts?(people) and all?(added, &(&1 in ["list", "capabilities"]))

  defp asked_parts?(people), do: PeopleParts.none?(people)

  # eh-os D-140: whom the workload writes to and where the answers go, or nil when it asks to send
  # none; absent from an EHOS that predates mail, and then none.
  defp mail?(nil), do: true

  defp mail?(%{"level" => level, "reply_domains" => domains})
       when level in ["internal", "external"],
       do: all?(domains, &is_binary/1)

  defp mail?(_mail), do: false

  # eh-os D-143: the CPU and memory its containers ask for, each a quantity or null for the
  # environment's default, or nil when it names none; absent from an EHOS before that, and then
  # not said.
  defp compute?(nil), do: true

  defp compute?(%{} = compute),
    do: nil_or_text?(compute["cpu"]) and nil_or_text?(compute["memory"])

  defp compute?(_compute), do: false

  # Whether the environment's quota has room for it with a second pod for its rollout, and whose
  # quota that is; absent from an EHOS before eh-os D-143.
  defp room?(nil), do: true
  defp room?(%{"fits" => fits, "whose" => whose}), do: is_boolean(fits) and is_binary(whose)
  defp room?(_room), do: false

  defp digest?(digest), do: is_binary(digest) and Regex.match?(@digest, digest)

  defp all?(list, valid?), do: is_list(list) and Enum.all?(list, valid?)
  defp nil_or_text?(value), do: is_nil(value) or is_binary(value)

  # Kept to the fields read, so nothing else an answer holds reaches a script under `--json`.
  defp kept(preview) do
    sign_in =
      if preview["sign_in"],
        do: %{
          "adds" => preview["sign_in"]["adds"],
          "applications" =>
            Enum.map(preview["sign_in"]["applications"], &Map.take(&1, ~w(name new agreed)))
        }

    preview
    |> Map.take(
      ~w(application known environment digest authority_digest in_force authority refusals)
    )
    |> Map.merge(Review.kept(preview))
    |> put_in(["diff", "capabilities_opened"], opened_names(preview))
    |> Map.merge(%{
      "register" => Map.take(preview["register"], ~w(needed held)),
      "needs" => Enum.map(preview["needs"], &Map.take(&1, ~w(need engine version bound refused))),
      "egress" => Enum.map(Map.get(preview, "egress", []), &only_egress/1),
      "sign_in" => sign_in,
      "people" => only_people(preview["people"]),
      "mail" => only_mail(preview["mail"]),
      "mail_in_force" => only_mail(preview["mail_in_force"]),
      "compute" => preview["compute"] && Map.take(preview["compute"], ~w(cpu memory)),
      "room" => preview["room"] && Map.take(preview["room"], ~w(fits whose))
    })
  end

  # An EHOS before eh-os D-141 did not check for the relay: its hosts carry no mark, and keep none,
  # so a script tells "not checked" from "not the relay".
  defp only_egress(egress), do: Map.take(egress, ~w(host port mail_relay))

  defp only_mail(nil), do: nil
  defp only_mail(mail), do: Map.take(mail, ~w(level reply_domains))

  # The deploy page's words for each part of the preview (eh-os `EhosWeb.DeployLive`).
  # The deployment the preview was for, with the image to give in capitals, which a shell reads
  # as a word: the preview takes none.
  defp deploy_command(%{args: %{application: application}, options: options}, opts) do
    Config.command(
      "ehosctl deploy #{Shell.word(application)} --env #{Shell.word(options.env)} " <>
        "#{files_option(options)} --image IMAGE",
      Keyword.fetch!(opts, :installation)
    )
  end

  defp files_option(%{bundle: dir}) when is_binary(dir), do: "--bundle #{Shell.word(dir)}"
  defp files_option(%{manifest: file}), do: "--manifest #{Shell.word(file)}"

  defp preview_text(preview, command, installation) do
    app = Refusal.shown(preview["application"])
    env = Refusal.shown(preview["environment"])

    outcome =
      if preview["refusals"] == [],
        do:
          Output.outcome(
            :unchanged,
            "What a deployment of #{app} to #{env} would do. ehosctl deployed nothing."
          ),
        else:
          Output.outcome(
            :failed,
            "EHOS would refuse a deployment of #{app} to #{env}. ehosctl deployed nothing."
          )

    sections =
      [
        not preview["known"] &&
          [
            "EHOS does not know #{app} yet. This deployment registers it, with this application " <>
              "manifest as its first version."
          ],
        preview["register"] == %{"needed" => true, "held" => true} &&
          [
            "This deployment #{registers(preview, env)}, so it also needs " <>
              "ehos.application.register there. You hold it."
          ],
        authority(preview, env),
        opened_section(opened_names(preview), env),
        needs(preview["needs"]),
        egress(Map.get(preview, "egress", [])),
        sign_in(preview["sign_in"], app, env),
        people(preview["people"], app, env),
        mail(preview["mail"], preview["mail_in_force"], {app, env, installation}),
        compute(preview["compute"], preview["room"], env),
        refusals(preview["refusals"], command)
      ]
      |> Enum.filter(&is_list/1)
      |> Enum.flat_map(&["", Output.lines(&1)])

    Output.lines([
      outcome,
      Output.values([
        {"Manifest digest", Refusal.shown(preview["digest"])},
        {"Authority digest", Refusal.shown(preview["authority_digest"])},
        {"Current version", Refusal.named(preview["in_force"])}
      ])
      | sections
    ])
  end

  # eh-os D-141: a host that is the installation's mail relay, which the approver should know.
  defp relay(preview) do
    hosts =
      for %{"mail_relay" => true} = host <- Map.get(preview, "egress", []), do: hostport(host)

    case Mail.relay_warning(hosts, Refusal.shown(preview["application"])) do
      nil -> []
      warning -> [warning]
    end
  end

  defp authority(preview, env) do
    case {Review.lines(preview), preview["in_force"]} do
      {[], _in_force} ->
        [
          "This application manifest grants what the current version grants. The deployment " <>
            "changes the authority of no one in #{env}."
        ]

      # With nothing in force, there is nothing for its authority to differ from.
      {_lines, nil} ->
        case Review.named(preview) do
          [] ->
            [
              "No version is current in #{env}, and the authority of this application manifest " <>
                "names no capability and no role."
            ]

          named ->
            [
              "No version is current in #{env}. What the authority of this version adds:"
              | indented(named)
            ]
        end

      {lines, _in_force} ->
        [
          "What its authority adds and removes, compared with the current version:"
          | indented(lines)
        ]
    end
  end

  defp indented(lines), do: Enum.map(lines, &("  " <> &1))

  # eh-os D-214: a deployment needs ehos.application.register when it puts another authority in
  # force, or when its assistant document opens what the deployment in force hides.
  defp registers(preview, env) do
    case {preview["authority"], opened_names(preview)} do
      {"unchanged", [_ | _]} ->
        "opens capabilities to an AI assistant in #{env}"

      {_changed, [_ | _]} ->
        "changes the authority in #{env} and opens capabilities to an AI assistant"

      _authority_alone ->
        "changes the authority in #{env}"
    end
  end

  # Left out by an EHOS that does not read the document in a preview, and when none was sent.
  defp opened_names(preview), do: Map.get(preview["diff"], "capabilities_opened", [])

  # An EHOS that read the document gives `capabilities_opened`, an empty list included
  # (eh-os#2264); one that did not read it leaves the key out, so the person is told that the
  # deployment checks it.
  defp unread(true = _sent?, false = _opened_given?),
    do: [
      {"EHOS did not say what the assistant document opens to an AI assistant.",
       "This version of EHOS does not read the document in a preview. EHOS checks the document when you " <>
         "deploy, and the deployment can also need ehos.application.register."}
    ]

  defp unread(_sent?, _opened_given?), do: []

  defp opened_section([], _env), do: nil

  defp opened_section(names, env),
    do: [
      "This deployment opens these capabilities to an AI assistant in #{env}:",
      "  " <> Enum.map_join(names, ", ", &Refusal.shown/1)
    ]

  defp needs([]), do: nil

  defp needs(needs) do
    rows =
      Enum.map(needs, fn need ->
        %{
          "NEEDS" => Refusal.shown(need["need"]),
          "ASKS FOR" => asks(need),
          "BOUND TO" => bound(need)
        }
      end)

    [Output.table(rows, ["NEEDS", "ASKS FOR", "BOUND TO"])]
  end

  defp egress([]), do: nil

  defp egress(hosts) do
    [
      "Hosts outside the installation it reaches: " <>
        Enum.map_join(hosts, ", ", &hostport/1)
    ]
  end

  defp hostport(host), do: "#{Refusal.shown(host["host"])}:#{host["port"]}"

  defp bound(%{"bound" => bound}), do: Refusal.shown(bound)
  defp bound(%{"refused" => why}), do: "cannot be bound: " <> Refusal.shown(why)

  # A need may ask for no version: its engine alone is shown.
  defp asks(%{"engine" => engine, "version" => version}) when is_binary(version),
    do: "#{Refusal.shown(engine)} #{Refusal.shown(version)}"

  defp asks(%{"engine" => engine}), do: Refusal.shown(engine)

  defp sign_in(nil, _app, _env), do: nil

  defp sign_in(%{"adds" => adds, "applications" => applications}, app, env) do
    added =
      "This deployment signs people in to #{app} through EHOS. Its workload becomes a client " <>
        "of sign-in in #{env}."

    case {adds, applications} do
      {false, []} -> nil
      {false, _applications} -> [calls(applications, env)]
      {true, []} -> [added]
      {true, _applications} -> [added, calls(applications, env)]
    end
  end

  # The applications its pages call, and whether each has agreed to credentials for it.
  defp calls(applications, env) do
    applications
    |> Enum.map(fn other ->
      name = Refusal.shown(other["name"])

      credentials =
        if other["agreed"],
          do: "agreed by its side",
          else: "none until a person who can deploy #{name} in #{env} agrees"

      %{
        "ITS PAGES CALL" => if(other["new"], do: name <> " (new)", else: name),
        "CREDENTIALS FOR IT" => credentials
      }
    end)
    |> Output.table(["ITS PAGES CALL", "CREDENTIALS FOR IT"])
  end

  defp people(nil, _app, _env), do: nil

  # True also of an EHOS from before eh-os D-259, which reads no request of a deployment that asks
  # for the people in parts (`ehos.yaml/v9`).
  defp people(%{"removes" => true}, app, env),
    do: [
      "A deployment of #{app} that runs or starts in #{env} asks to read people of the company. " <>
        "EHOS finds no such request in this one. Once this deployment is active, #{app} cannot " <>
        "read them."
    ]

  # In the deploy page's words (`EhosWeb.DeployLive`).
  defp people(%{"added" => added} = asked, app, env),
    do: [
      "This deployment asks to #{PeopleParts.said(asked)}. #{people_added(added, app, env)} " <>
        "If the ehos.yaml of this deployment says which list it asks for, the application must " <>
        "name the list in each request for one. EHOS gives #{app} a key to identify itself in " <>
        "#{env}. A person who manages people agrees to each part, or to less."
    ]

  defp people(%{"adds" => true}, app, env),
    do: [
      "This deployment asks to read the people of the company. EHOS gives #{app} a key to " <>
        "identify itself in #{env}. #{app} reads the people only after a person who manages " <>
        "people agrees there."
    ]

  defp people(%{"adds" => false}, app, env),
    do: [
      "This deployment asks to read the company's people, as a deployment of #{app} that runs " <>
        "or starts in #{env} does. #{app} reads the people only while a people agreement for " <>
        "it holds there. A people agreement that holds now also covers this deployment."
    ]

  defp people_added([], app, env),
    do:
      "That is not more than #{app} asks in #{env} now. A people agreement that holds there " <>
        "also covers this deployment, in the parts it gives."

  defp people_added(added, _app, env),
    do:
      "New in #{env} with this deployment: #{Enum.map_join(added, " and ", &added_part/1)}. If " <>
        "a people agreement there already covers this, it applies as soon as this deployment is " <>
        "active."

  defp added_part("list"), do: "the list"
  defp added_part("capabilities"), do: "the check"

  # eh-os D-140: what the deployment asks of mail, against the deployments in force there, in the
  # deploy page's words (`EhosWeb.DeployLive`). EHOS sends it, but only as far as the mail
  # agreement for the environment allows, once someone who holds `ehos.mail.manage` gives it.
  # `mail_in_force` is the widest that those deployments ask together, so the words give it to the
  # application, never to one deployment: no single one may ask for all of it.
  defp mail(nil, nil, _place), do: nil

  defp mail(nil, in_force, {app, env, _installation}),
    do: [
      "This deployment asks to send no mail. Now, #{app} asks in #{env} to " <>
        "#{asked(in_force)}. #{mail_counted(app, env)} Once this deployment is active, the " <>
        "workload cannot send mail through EHOS."
    ]

  defp mail(mail, nil, {_app, env, installation}),
    do: [
      Output.mentioned([
        "This deployment asks to #{asked(mail)}. A person who holds ehos.mail.manage agrees " <>
          "in #{env}, on the Installation page or with ",
        {:command, Config.command("ehosctl mail agree", installation)},
        ". The workload sends only as far as that mail agreement allows."
      ])
    ]

  defp mail(mail, in_force, {app, env, _installation}) do
    [
      "This deployment asks to #{asked(mail)}. #{mail_changes(mail, in_force, app, env)} " <>
        "#{mail_counted(app, env)} The mail agreement in #{env} still limits what the " <>
        "workload sends."
    ]
  end

  defp mail_changes(mail, in_force, app, env) do
    asks_now = "what #{app} asks in #{env} now"

    [
      level_change(in_force["level"], mail["level"], asks_now),
      domains_change(
        "It adds replies to",
        mail["reply_domains"] -- in_force["reply_domains"],
        "which #{app} does not ask for in #{env} now"
      ),
      domains_change(
        "It drops replies to",
        in_force["reply_domains"] -- mail["reply_domains"],
        "which #{app} asks for in #{env} now"
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> "That is the same as #{asks_now}."
      changes -> Enum.join(changes, " ")
    end
  end

  defp mail_counted(app, env),
    do: "EHOS counts together what each deployment of #{app} that runs or starts in #{env} asks."

  defp asked(mail), do: "send mail through EHOS " <> Ehosctl.Mail.whom(mail)

  # eh-os D-143: what its containers ask for, and whether the environment has room for it with a
  # second pod for its rollout, in the deploy page's words; why not is among the refusals. Said
  # only by an EHOS that says the room.
  defp compute(_compute, nil, _env), do: nil

  defp compute(compute, %{"fits" => fits, "whose" => whose}, env) do
    asked =
      if compute,
        do:
          "Its containers ask for #{cpu_said(compute["cpu"])} and #{memory_said(compute["memory"])}.",
        else: "Its containers take the defaults of #{env}."

    room =
      if fits,
        do: "It fits #{Refusal.shown(whose)}, with room for its rollout.",
        else: "It does not fit #{Refusal.shown(whose)}, as the refusals below say."

    [asked <> " " <> room]
  end

  defp cpu_said(nil), do: "the environment's default CPU"
  defp cpu_said(cpu), do: "#{Refusal.shown(cpu)} of CPU"

  defp memory_said(nil), do: "the environment's default memory"

  defp memory_said(memory),
    do: "#{Refusal.shown(memory)} of memory, which is also the most each may use"

  defp listed(domains), do: Ehosctl.Mail.listed(domains)

  defp level_change("internal", "external", asks_now),
    do: "That is wider than #{asks_now}: mail only to the people of the company."

  defp level_change("external", "internal", asks_now),
    do: "That is narrower than #{asks_now}: mail to any address."

  defp level_change(_same, _level, _asks_now), do: nil

  defp domains_change(_verb, [], _now), do: nil
  defp domains_change(verb, domains, now), do: "#{verb} #{listed(domains)}, #{now}."

  defp refusals([], command), do: [Output.next([command])]

  defp refusals([reason], _command),
    do: [
      "EHOS would refuse the deployment, for this reason:",
      Output.list([Refusal.shown(reason)])
    ]

  defp refusals(reasons, _command),
    do: [
      "EHOS would refuse the deployment, for these reasons:",
      Output.list(Enum.map(reasons, &Refusal.shown/1))
    ]
end
