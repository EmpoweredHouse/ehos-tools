defmodule Ehosctl.Local.Push do
  @moduledoc """
  `ehosctl local push IMAGE`: sends an image that this computer's Docker holds to the registry of
  the cluster `ehos-local`, and prints the reference `ehosctl deploy` takes for it, with the
  registry's name inside the cluster and the digest (eh-os D-268). `ehosctl deploy` stays on the
  governed plane and never calls Docker: this command is the platform plane's part.

  The image is named in the registry by `--name`, else by the last part of its repository, and
  tagged `local`. The registry asks for no password, so an image there holds no secret; a
  deployment names it by its digest, so an image another program adds there does not run.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Failure
  alias Ehosctl.Local
  alias Ehosctl.Output

  # As a registry's path component names a repository: lowercase, and separators between.
  @name ~r/\A[a-z0-9]+(?:[._-][a-z0-9]+)*\z/
  @tag "local"

  @impl Ehosctl.Command
  def name, do: :push

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Send an image to the EHOS on this computer."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Send an image that this computer's Docker holds, such as shop:local, to the registry " <>
          "of the cluster ehos-local, and print the reference that ehosctl deploy takes for " <>
          "it, by digest. The registry asks for no password: an image there holds no secret.",
      args: [
        image: [
          value_name: "IMAGE",
          required: true,
          help: "The image in Docker, by name and tag or by id, such as shop:local."
        ]
      ],
      flags: Output.json_flag(),
      options: [
        name: [
          long: "--name",
          value_name: "NAME",
          help:
            "The image's name in the registry, such as shop. By default the last part of " <>
              "IMAGE's repository."
        ]
      ]
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    opts = Local.local_opts(opts)
    image = parsed.args.image

    with {:ok, name} <- named(parsed.options[:name], image),
         {:ok, _docker} <- Local.Docker.check(opts),
         :ok <- present(Local.presence(opts)),
         {:ok, pushed} <- pushed(name, image, opts) do
      {:ok,
       %{text: text(name, pushed), json: %{reference: pushed.reference, digest: pushed.digest}}}
    end
  end

  @doc """
  The name of `image` in the registry: `given`, else the last part of its repository, without its
  tag or digest. `:error`'s refusal says to give `--name` for one that is no registry's name.

      iex> Ehosctl.Local.Push.named(nil, "ghcr.io/acme/shop:local")
      {:ok, "shop"}

      iex> Ehosctl.Local.Push.named(nil, "localhost:5000/shop@sha256:" <> String.duplicate("a", 64))
      {:ok, "shop"}

      iex> Ehosctl.Local.Push.named("ledger", "3f2a9c")
      {:ok, "ledger"}
  """
  @spec named(String.t() | nil, String.t()) ::
          {:ok, String.t()} | {:error, :invalid, Failure.message()}
  def named(nil, image) do
    name =
      image
      |> String.split("@", parts: 2)
      |> hd()
      |> String.split("/")
      |> List.last()
      |> String.split(":", parts: 2)
      |> hd()

    name_checked(name, image)
  end

  def named(given, image), do: name_checked(given, image)

  defp name_checked(name, image) do
    if Regex.match?(@name, name) and Output.printable?(image),
      do: {:ok, name},
      else:
        {:error, :invalid,
         Failure.new(
           "#{Ehosctl.Refusal.shown(name)} is not a name an image has in a registry.",
           reason: "A name has lowercase letters and digits, with ., _ or - between them.",
           advice: "Give the name with --name, such as --name shop."
         )}
  end

  defp present(:present), do: :ok
  defp present({:error, _kind, _message} = error), do: error

  defp present(:absent),
    do:
      {:error, :failed,
       Failure.new("There is no EHOS on this computer.",
         advice: "Start one with:",
         to_do: ["ehosctl local up"]
       )}

  defp pushed(name, image, opts) do
    case Local.k3d(opts).push(
           Local.cluster(opts),
           name,
           image,
           Keyword.put(Local.k3d_options(opts), :tag, @tag)
         ) do
      {:ok, pushed} -> {:ok, pushed}
      {:error, message} -> {:error, :failed, not_pushed(message)}
    end
  end

  # Docker cannot push while the cluster's registry is stopped, as after a restart of Docker.
  defp not_pushed(message),
    do:
      message
      |> Ehosctl.PlatformReport.failure()
      |> Failure.with_to_do(
        "If the image is in Docker, see whether EHOS on this computer runs, and start it:",
        ["ehosctl local status", "ehosctl local start"]
      )

  defp text(name, pushed),
    do:
      Output.lines([
        Output.outcome(:done, "Sent #{name} to the registry of the EHOS on this computer."),
        Output.values([{"Image", pushed.reference}]),
        "",
        Output.next([
          "ehosctl deploy #{name} --env ENV --image #{pushed.reference} --bundle BUNDLE " <>
            "--installation local"
        ])
      ])
end
