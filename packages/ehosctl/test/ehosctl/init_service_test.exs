defmodule Ehosctl.InitServiceTest do
  # `ehosctl init --service NAME` (ehos-tools#917, eh-os D-175): ehos.yaml and the calling
  # workflow in a repository with no Elixir, then `ehosctl verify` there. Not async, through
  # `Ehosctl.SignInCase`: its `ehosctl/2` captures stderr, which every process shares.
  use Ehosctl.SignInCase

  alias Ehosctl.InitService

  doctest InitService

  # What eh-os's `EhosYaml.service_manifest/1` writes from the file `init` writes by default.
  @manifest ~s({"application":"invoice-pdf","ehos_yaml":"ehos.yaml/v8","health":{"live":"/live","port":8081,"ready":"/ready"},"kind":"service","needs":{"compute":{"memory":"256Mi"}},"schema":"ehos.manifest/v9","serves":[{"name":"http","port":8080}]})

  # What EHOS asks of the image of a utility service whose ehos.yaml ehosctl kept.
  @image """
  EHOS runs the image of the service as it is. Make sure that the image:
    - runs as a user that is not root
    - listens on the ports in ehos.yaml, which start at 1024
    - reads its settings from environment variables
    - writes its logs to standard output
  ehosctl writes no Dockerfile. Write one in this directory, in the language of the service.
  """

  @next_verify """

  Next:
    ehosctl verify
  """

  @tag_line "    uses: EmpoweredHouse/ehos-tools/.github/workflows/ehos-service.yml@" <>
              elem(InitService.ref(Ehosctl.version(), Ehosctl.commit(), Ehosctl.release?()), 1)

  setup %{tmp_dir: tmp_dir, opts: opts} do
    service = Path.join(tmp_dir, "invoice-pdf")
    File.mkdir_p!(service)
    File.write!(Path.join(service, "Dockerfile"), "FROM scratch\n")
    %{service: service, opts: Keyword.put(opts, :dir, service)}
  end

  test "writes ehos.yaml and the pipeline into a repository with no Elixir, and verify passes " <>
         "there with the manifest EHOS writes",
       %{service: service, opts: opts} do
    assert {0, stdout, ""} = ehosctl(["init", "--service", "invoice-pdf"], opts)

    assert stdout == written(8080)

    assert File.ls!(service) |> Enum.sort() == [".github", "Dockerfile", "ehos.yaml"]
    assert @tag_line in lines(service, ".github/workflows/ehos.yml")

    assert {0, _stdout, ""} = ehosctl(["verify"], opts)
    assert File.read!(Path.join(service, "_build/ehos.bundle/ehos.manifest.json")) == @manifest
  end

  test "says what EHOS asks of the image, writes no Dockerfile, and names the next step",
       %{service: service, opts: opts} do
    File.rm!(Path.join(service, "Dockerfile"))

    assert ehosctl(["init", "--service", "invoice-pdf", "--port", "9000"], opts) ==
             {0, written(9000), ""}

    refute File.exists?(Path.join(service, "Dockerfile"))
  end

  test "writes each value given with its option", %{service: service, opts: opts} do
    {0, _stdout, ""} =
      ehosctl(
        ~w(init --service invoice-pdf --port 9000 --health-port 9001 --ready /up --live /ok --memory 1Gi),
        opts
      )

    {:ok, service} = Ehosctl.ServiceYaml.read(File.read!(Path.join(service, "ehos.yaml")))

    assert JSON.decode!(service.manifest) == %{
             "schema" => "ehos.manifest/v9",
             "ehos_yaml" => "ehos.yaml/v8",
             "kind" => "service",
             "application" => "invoice-pdf",
             "serves" => [%{"name" => "http", "port" => 9000}],
             "health" => %{"port" => 9001, "ready" => "/up", "live" => "/ok"},
             "needs" => %{"compute" => %{"memory" => "1Gi"}}
           }
  end

  test "asks at a terminal for each value not given, and takes the default for an empty answer",
       %{service: service, opts: opts} do
    answers =
      Agent.start_link(fn -> ["8000\n", "\n", "/healthy\n", "\n", "512Mi\n"] end) |> elem(1)

    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

    stub(Ehosctl.TerminalMock, :gets, fn "" ->
      Agent.get_and_update(answers, fn [answer | rest] -> {answer, rest} end)
    end)

    assert {0, _stdout, stderr} = ehosctl(["init", "--service", "invoice-pdf"], opts)

    assert stderr ==
             "Port of the API [8080]: Port of the health check [8081]: Path that answers when " <>
               "the service is ready [/ready]: Path that answers while the service is alive " <>
               "[/live]: Memory the service needs [256Mi]: "

    {:ok, service} = Ehosctl.ServiceYaml.read(File.read!(Path.join(service, "ehos.yaml")))
    manifest = JSON.decode!(service.manifest)

    assert {manifest["serves"], manifest["health"], manifest["needs"]} ==
             {[%{"name" => "http", "port" => 8000}],
              %{"port" => 8081, "ready" => "/healthy", "live" => "/live"},
              %{"compute" => %{"memory" => "512Mi"}}}
  end

  test "a second run keeps each file, asks nothing for a kept ehos.yaml, and changes nothing",
       %{service: service, opts: opts} do
    {0, _stdout, ""} = ehosctl(["init", "--service", "invoice-pdf"], opts)
    File.write!(Path.join(service, "ehos.yaml"), "kept\n")
    workflow = File.read!(Path.join(service, ".github/workflows/ehos.yml"))
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

    assert ehosctl(["init", "--service", "other", "--port", "9000"], opts) ==
             {0,
              """
              · ehosctl changed nothing: each file existed already.
                ehos.yaml                    existed already, kept as it is
                .github/workflows/ehos.yml   existed already, kept as it is

              """ <> @image <> @next_verify, ""}

    assert File.read!(Path.join(service, "ehos.yaml")) == "kept\n"
    assert File.read!(Path.join(service, ".github/workflows/ehos.yml")) == workflow
  end

  test "writes the pipeline beside a kept ehos.yaml, and checks the name all the same",
       %{service: service, opts: opts} do
    File.write!(Path.join(service, "ehos.yaml"), "kept\n")

    assert ehosctl(["init", "--service", "invoice-pdf"], opts) ==
             {0,
              """
              ✓ ehosctl wrote the missing file of the utility service.
                ehos.yaml                    existed already, kept as it is
                .github/workflows/ehos.yml   written
                Shared workflow              #{shared_said()}

              """ <> @image <> @next_verify, ""}

    File.rm_rf!(Path.join(service, ".github"))

    assert ehosctl(["init", "--service", "Bad_Name"], opts) ==
             {2, "",
              "ehosctl wrote nothing, because EHOS would refuse these values:\n" <>
                "  - NAME: must be lowercase letters, digits and dashes, starting with a letter " <>
                "and not ending with a dash, 63 characters at most\n" <>
                "Give other values, with the options of each.\n"}

    refute File.exists?(Path.join(service, ".github"))
  end

  test "refuses a link at .github, which would take the pipeline out of the repository",
       %{service: service, opts: opts, tmp_dir: tmp_dir} do
    File.mkdir_p!(Path.join(tmp_dir, "elsewhere"))
    File.ln_s!(Path.join(tmp_dir, "elsewhere"), Path.join(service, ".github"))

    assert ehosctl(["init", "--service", "invoice-pdf"], opts) ==
             {2, "",
              "ehosctl: .github is a link. ehosctl writes no file through a link, so that each " <>
                "file stays in this repository. Make .github a directory, or remove it.\n"}

    assert File.ls!(Path.join(tmp_dir, "elsewhere")) == []
    refute File.exists?(Path.join(service, "ehos.yaml"))
  end

  test "says a pipeline it cannot write is not written, and what it wrote before it",
       %{service: service, opts: opts} do
    File.mkdir_p!(Path.join(service, ".github"))
    File.write!(Path.join(service, ".github/workflows"), "a file\n")

    assert ehosctl(["init", "--service", "invoice-pdf"], opts) ==
             {1, "",
              "ehosctl: .github/workflows/ehos.yml: ehosctl cannot write it (not a " <>
                "directory). ehosctl wrote ehos.yaml before it.\n"}
  end

  test "refuses values EHOS would refuse, with EHOS's reasons, and writes nothing",
       %{service: service, opts: opts} do
    assert ehosctl(["init", "--service", "Invoice_PDF", "--port", "80"], opts) ==
             {2, "",
              "ehosctl wrote nothing, because EHOS would refuse these values:\n" <>
                "  - NAME: must be lowercase letters, digits and dashes, starting " <>
                "with a letter and not ending with a dash, 63 characters at most\n" <>
                "  - --port: must be an integer from 1024 to 65535\n" <>
                "Give other values, with the options of each.\n"}

    assert File.ls!(service) == ["Dockerfile"]
  end

  test "refuses the directory of an application", %{service: service, opts: opts} do
    File.write!(Path.join(service, "mix.exs"), "")

    assert ehosctl(["init", "--service", "invoice-pdf"], opts) ==
             {2, "",
              "ehosctl: #{service} holds mix.exs, so it is the directory of an application.\n" <>
                "  ehosctl init --service makes the repository of a utility service, which has " <>
                "no Elixir project.\n" <>
                "What to do:\n" <>
                "  To make an application, run init without --service:\n" <>
                "  ehosctl init NAME\n"}

    refute File.exists?(Path.join(service, "ehos.yaml"))
  end

  # How `init --service` names the pin it wrote: a release's build by its commit, any other by the
  # tag of its version, which a -dev build has not released yet.
  defp shared_said do
    tag = InitService.tag(Ehosctl.version())

    cond do
      Ehosctl.release?() ->
        "#{tag}, at its commit #{Ehosctl.commit()}"

      String.ends_with?(Ehosctl.version(), "-dev") ->
        "#{tag}, by its tag, not released yet: " <> "the pipeline runs once it is"

      true ->
        "#{tag}, by its tag"
    end
  end

  defp lines(dir, path), do: dir |> Path.join(path) |> File.read!() |> String.split("\n")

  # What `init --service` prints when it writes both files, with the API on `port`.
  defp written(port) do
    """
    ✓ ehosctl wrote the files of the utility service.
      ehos.yaml                    written
      .github/workflows/ehos.yml   written
      Shared workflow              #{shared_said()}

    EHOS runs the image of the service as it is. Make sure that the image:
      - runs as a user that is not root
      - listens on the ports in ehos.yaml, which start at 1024 (#{port} and 8081)
      - reads its settings from environment variables
      - writes its logs to standard output
    ehosctl writes no Dockerfile. Write one in this directory, in the language of the service.
    """ <> @next_verify
  end
end
