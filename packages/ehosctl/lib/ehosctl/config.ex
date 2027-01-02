defmodule Ehosctl.Config do
  @moduledoc """
  The installations a person knows, under the names they gave them, and which one is current
  (T-07).

  They are kept in `config.json`, in the first of these that is set:

    1. `$EHOSCTL_CONFIG_DIR`;
    2. `$XDG_CONFIG_HOME/ehosctl`;
    3. `~/.config/ehosctl`, on macOS too, as gh and mise keep theirs.

  The file looks like this, and holds no secret: the sign-in's token is kept apart (T-08).

  ```json
  {
    "version": 1,
    "current": "staging",
    "installations": {
      "local": {"url": "https://ehos.localhost"},
      "staging": {
        "url": "https://ehos.staging.example.com",
        "ca": "-----BEGIN CERTIFICATE-----\nMIIB…\n-----END CERTIFICATE-----\n",
        "sign_in": {
          "subject": "0b9f6c1e-…",
          "email": "grace@example.com",
          "signed_in_at": "2026-10-09T14:02:09Z",
          "expires_at": "2026-10-16T14:02:09Z"
        }
      }
    }
  }
  ```

  `"sign_in"` is who `ehosctl login` signed in, when, and when their seven days end
  (`Ehosctl.Credentials`). `"data_ca"` and `"gateway_ca"` are the CAs of the installation's data
  sessions (`Ehosctl.DataCa`). `"ca"` is the CA `login` was told to trust through `EHOSCTL_CA_FILE`,
  as PEM, which every later command to that installation trusts besides the system's (T-14).

  `"warned"` names the kinds of secret whose warning `ehosctl install` or `upgrade` gave on this
  machine, such as `"openbao_key"` (T-30), never a value.

  `"links"` keeps the installation each repository is linked to, by the repository's key
  (`Ehosctl.ProjectKey`), as `ehosctl link` makes it (T-56):

  ```json
  "links": {"github.com/acme/shop": "staging"}
  ```

  The file says `"version": 2` when it holds a link, and `1` when it holds none, so an `ehosctl`
  that does not know links refuses the file rather than writing it back without them.

  A governed command talks to the installation named by `--installation`, else by
  `EHOSCTL_INSTALLATION`, else the address `EHOSCTL_URL` gives, else the one the repository it runs
  in is linked to, else the current one (`select/4`).

  The installation `local` is the EHOS that `ehosctl local` runs on this computer (eh-os D-268).
  It is never the current one: a sign-in to it does not make it current, `ehosctl installations
  use` refuses it, and a file that names it current is read as one where none is. A command
  reaches it only when `--installation`, `EHOSCTL_INSTALLATION` or the link of a project names it,
  so that a command meant for a company's installation never goes to it unasked.

  Every function that touches the disk takes the directory, so tests and callers decide where;
  `dir/1` is where `ehosctl` itself looks. Every command that changes the file changes it
  through `update/2`, which holds `config.json.lock` beside it, so two commands at once, such as
  two sign-ins to different installations, keep what each changed (ehos-tools#538).
  """

  alias Ehosctl.FileLock
  alias Ehosctl.PrivateFile

  # The file's version with no link, and with one (T-56).
  @version 1
  @linked_version 2

  # What an installation keeps that `ehosctl` trusts, and that belongs to its address: the CA
  # `EHOSCTL_CA_FILE` named (T-14), and the data CA and the gateway CA (`Ehosctl.DataCa`).
  @trusted ["ca", "data_ca", "gateway_ca"]

  # The installation of `ehosctl local` (eh-os D-268).
  @local "local"

  # A name is typed after `--installation`, so it is kept to what a DNS label allows.
  @name ~r/\A[a-z]([a-z0-9-]{0,61}[a-z0-9])?\z/

  defstruct current: nil, installations: %{}, links: %{}

  @typedoc "An installation's name, as a person types it after `--installation`."
  @type name :: String.t()

  @typedoc """
  What is known of an installation: its `"url"`, and whatever a later version of `ehosctl`
  keeps beside it, which is carried through a rewrite untouched.
  """
  @type installation :: %{required(String.t()) => term()}

  @typedoc "A repository's key, as `Ehosctl.ProjectKey` makes it."
  @type project :: String.t()

  @typedoc """
  The installations a person knows, the name of the current one, if any, and the installation each
  repository is linked to.
  """
  @type t :: %__MODULE__{
          current: name() | nil,
          installations: %{name() => installation()},
          links: %{project() => name()}
        }

  @typedoc "Why the configuration could not be read, written or used, as `Ehosctl.Output` reports it."
  @type error :: {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}

  @doc """
  The directory `ehosctl` keeps its configuration in, read from `env` (the process's
  environment by default) and the home directory.

      iex> Ehosctl.Config.dir(%{"EHOSCTL_CONFIG_DIR" => "/tmp/e", "XDG_CONFIG_HOME" => "/x"})
      "/tmp/e"

      iex> Ehosctl.Config.dir(%{"XDG_CONFIG_HOME" => "/x"})
      "/x/ehosctl"

  An empty variable counts as unset, as a shell's `VAR=` means.
  """
  @spec dir(%{String.t() => String.t()}) :: Path.t()
  def dir(env \\ Ehosctl.SystemEnv.current().all()) do
    cond do
      present?(env["EHOSCTL_CONFIG_DIR"]) -> env["EHOSCTL_CONFIG_DIR"]
      present?(env["XDG_CONFIG_HOME"]) -> Path.join(env["XDG_CONFIG_HOME"], "ehosctl")
      true -> Path.join([Ehosctl.OS.current().home(), ".config", "ehosctl"])
    end
  end

  @doc "The configuration file in `dir`."
  @spec path(Path.t()) :: Path.t()
  def path(dir), do: Path.join(dir, "config.json")

  @doc """
  Whether `name` can name an installation: lowercase letters, digits and dashes, starting
  with a letter and ending with a letter or a digit, at most 63 characters, as a DNS label.

      iex> Ehosctl.Config.valid_name?("staging-2")
      true

      iex> Ehosctl.Config.valid_name?("Staging")
      false
  """
  @spec valid_name?(String.t()) :: boolean()
  def valid_name?(name), do: name =~ @name

  @doc """
  Reads the configuration in `dir`. A directory without one holds no installations.

  A file that is not JSON of the shape above (an installation without a `"url"` string, or
  with a control character in it, included), or that a newer `ehosctl` wrote (its
  `"version"` is higher than this one knows), is an error of kind `:failed`: it is never read
  in part, so it is never written back without what this version did not understand.
  """
  @spec read(Path.t()) :: {:ok, t()} | error()
  def read(dir) do
    file = path(dir)

    with {:ok, contents, private?} <- read_file(file),
         {:ok, decoded} <- decode(contents, file) do
      parse(decoded, file, private?)
    end
  end

  @doc """
  Writes `config` to `dir`.

  The file is written whole to a new temporary file beside it, readable only by the user,
  flushed to disk and renamed over the old one, so a command interrupted half way leaves the old
  file rather than half of a new one. It holds no secret, but it says which installations a
  person uses.

  A directory `ehosctl` creates is readable only by the user; one that exists is left as it
  is, since `EHOSCTL_CONFIG_DIR` may name a directory the person uses for more than this. One
  that others can write to is refused: they could put a file or a link where `ehosctl` writes.

  When `config.json` is a symbolic link, as a dotfiles manager makes it, the file it points to
  is rewritten in place, through the link, and the link is kept. That write is not atomic.
  """
  @spec write(t(), Path.t()) :: :ok | error()
  def write(%__MODULE__{} = config, dir) do
    file = path(dir)

    json =
      %{
        "version" => if(config.links == %{}, do: @version, else: @linked_version),
        "current" => config.current,
        "installations" => config.installations
      }
      |> maybe_links(config.links)
      |> JSON.encode!()

    result =
      with :ok <- PrivateFile.make_dir(dir) do
        case File.read_link(file) do
          # The kernel follows the link as `read/1` did, which a path worked out here would not
          # always do (a `..` after a linked directory).
          {:ok, _target} -> through_link(config, file, json)
          {:error, _} -> PrivateFile.write(file, [json, ?\n])
        end
      end

    case result do
      :ok ->
        :ok

      {:error, :shared_ca} ->
        shared_ca(file)

      {:error, :shared} ->
        shared_dir(dir)

      {:error, reason} ->
        {:error, :failed, "#{file}: ehosctl cannot write it (#{:file.format_error(reason)})."}
    end
  end

  @doc """
  Changes the configuration in `dir` by `change`, a function of the one read that returns
  `{:ok, changed}` or an error, holding `config.json.lock` from the read to the write, so a
  change another command makes at the same time is kept rather than written over
  (`Ehosctl.FileLock.with_lock/3`).

  Returns the configuration as it was read and as it was written, or the first error of the read,
  `change` or the write. One `change` left as it was is not written.
  """
  @spec update(Path.t(), (t() -> {:ok, t()} | error())) :: {:ok, t(), t()} | error()
  def update(dir, change) do
    file = path(dir)

    with :ok <- made_dir(dir) do
      FileLock.with_lock(file <> ".lock", "Another ehosctl is changing #{file}.", fn ->
        changed(dir, change)
      end)
    end
  end

  defp changed(dir, change) do
    with {:ok, read} <- read(dir),
         {:ok, written} <- change.(read),
         :ok <- written(read, written, dir),
         do: {:ok, read, written}
  end

  defp maybe_links(json, links) when links == %{}, do: json
  defp maybe_links(json, links), do: Map.put(json, "links", links)

  defp written(same, same, _dir), do: :ok
  defp written(_read, config, dir), do: write(config, dir)

  defp made_dir(dir) do
    case PrivateFile.make_dir(dir) do
      :ok ->
        :ok

      {:error, :shared} ->
        shared_dir(dir)

      {:error, reason} ->
        {:error, :failed, "#{dir}: ehosctl cannot create it (#{:file.format_error(reason)})."}
    end
  end

  defp shared_dir(dir),
    do:
      {:error, :failed,
       "Other people can write to #{dir}, so ehosctl does not keep its configuration " <>
         "there. Make the directory writable only by you."}

  # A linked file keeps its own mode, so a CA is written through a link only to a file `read/1`
  # will take it back from (T-14), rather than one every later command refuses. The data CA and
  # the gateway CA (`Ehosctl.DataCa`) are trusted too.
  defp through_link(config, file, json) do
    ca? = Enum.any?(config.installations, &trusts?/1)

    if ca? and not match?({:ok, _contents, true}, PrivateFile.read(file)),
      do: {:error, :shared_ca},
      else: File.write(file, [json, ?\n])
  end

  defp shared_ca(file) do
    {:error, :failed,
     "#{file} contains a CA that ehosctl trusts, and other people can change the file. " <>
       "Make the file and its directory yours, and writable only by you."}
  end

  defp trusts?({_name, installation}) when is_map(installation),
    do: Enum.any?(@trusted, &is_map_key(installation, &1))

  defp trusts?(_installation), do: false

  @doc """
  The name of the installation that `ehosctl local` runs on this computer, which is never the
  current one (eh-os D-268).

      iex> Ehosctl.Config.local()
      "local"
  """
  @spec local() :: name()
  def local, do: @local

  @doc """
  The address of the EHOS that `ehosctl local` runs on this computer, and of the developer's
  cluster (eh-os D-268).

      iex> Ehosctl.Config.local_url()
      "https://ehos.localhost"
  """
  @spec local_url() :: String.t()
  def local_url, do: "https://ehos.localhost"

  @doc """
  The name of the current installation, or `nil` when none is: `local` is never current, also
  where `config.json` says it is (eh-os D-268).
  """
  @spec current_name(t()) :: name() | nil
  def current_name(%__MODULE__{current: @local}), do: nil
  def current_name(%__MODULE__{current: current}), do: current

  @doc """
  Makes the installation `name` the current one. `local` is refused: a command reaches it only
  when it is named (eh-os D-268).
  """
  @spec make_current(t(), name()) :: {:ok, t()} | error()
  def make_current(%__MODULE__{}, @local),
    do:
      {:error, :invalid,
       Ehosctl.Failure.new(
         "The installation local is never the current one: it is the EHOS that `ehosctl local` " <>
           "runs on this computer, and a command reaches it only when it names it.",
         advice: "Name it with --installation local, or link a project to it:",
         to_do: ["ehosctl link --installation local"]
       )}

  def make_current(%__MODULE__{} = config, name) do
    with :ok <- known(config, name), do: {:ok, %{config | current: name}}
  end

  @doc """
  Forgets what `ehosctl` trusts for the installation `name`: its CA and its data CAs (T-14). Its
  address, its sign-in and the links to it stay. An installation that is not known is left as it
  is.
  """
  @spec forget_trusted(t(), name()) :: t()
  def forget_trusted(%__MODULE__{} = config, name) do
    case config.installations[name] do
      nil ->
        config

      installation ->
        %{
          config
          | installations: Map.put(config.installations, name, Map.drop(installation, @trusted))
        }
    end
  end

  @doc """
  The name of the installation at `url`, if `config` knows one; the first by name if it knows
  several.
  """
  @spec named_at(t(), String.t()) :: name() | nil
  def named_at(%__MODULE__{} = config, url) do
    config.installations
    |> Enum.sort()
    |> Enum.find_value(fn {name, installation} -> if installation["url"] == url, do: name end)
  end

  @doc """
  Puts the installation `name` at `url`, adding it or changing its URL. What else is known of it
  is kept, except its sign-in, its CAs and its warnings given when the URL changes, which were
  another installation's.
  """
  @spec put(t(), name(), String.t()) :: t()
  def put(%__MODULE__{} = config, name, url) do
    installation =
      case config.installations[name] do
        %{"url" => ^url} = installation ->
          installation

        nil ->
          %{"url" => url}

        installation ->
          installation |> Map.drop(["sign_in", "warned" | @trusted]) |> Map.put("url", url)
      end

    %{config | installations: Map.put(config.installations, name, installation)}
  end

  @doc """
  Keeps `sign_in` beside the installation `name`: who signed in, when, and until when (T-08),
  never a token. `nil` removes it.
  """
  @spec put_sign_in(t(), name(), map() | nil) :: t()
  def put_sign_in(%__MODULE__{} = config, name, sign_in) do
    installation = Map.fetch!(config.installations, name)

    installation =
      if sign_in,
        do: Map.put(installation, "sign_in", sign_in),
        else: Map.delete(installation, "sign_in")

    %{config | installations: Map.put(config.installations, name, installation)}
  end

  @doc """
  Whether `ehosctl` warned on this machine of the secret of `kind` of the installation `name`
  (T-30), as `put_warned/3` marks it.
  """
  @spec warned?(t(), name(), atom()) :: boolean()
  def warned?(%__MODULE__{} = config, name, kind) do
    case config.installations[name] do
      %{"warned" => kinds} when is_list(kinds) -> Atom.to_string(kind) in kinds
      _none -> false
    end
  end

  @doc """
  Marks that `ehosctl` warned of the secret of `kind` of the installation `name` (T-30). The mark
  is the kind's name, never a value, so the file still holds no secret.
  """
  @spec put_warned(t(), name(), atom()) :: t()
  def put_warned(%__MODULE__{} = config, name, kind) do
    installation = Map.fetch!(config.installations, name)
    kinds = installation |> Map.get("warned", []) |> List.wrap()
    kinds = Enum.uniq(kinds ++ [Atom.to_string(kind)])

    %{
      config
      | installations: Map.put(config.installations, name, Map.put(installation, "warned", kinds))
    }
  end

  @doc """
  Keeps `pem`, the CA certificates `ehosctl login` was told to trust, beside the installation
  `name` (T-14). `nil` removes it.
  """
  @spec put_ca(t(), name(), String.t() | nil) :: t()
  def put_ca(%__MODULE__{} = config, name, pem) do
    installation = Map.fetch!(config.installations, name)

    installation =
      if pem, do: Map.put(installation, "ca", pem), else: Map.delete(installation, "ca")

    %{config | installations: Map.put(config.installations, name, installation)}
  end

  @doc """
  Keeps `ca`, the data CA (`:data`) or the gateway CA (`:gateway`) as `Ehosctl.DataCa` reads it,
  beside the installation `name`, under `data_ca_key/1`. It stays when the person logs out, and goes
  with the installation or its address.
  """
  @spec put_data_ca(t(), name(), :data | :gateway, %{
          certificate: String.t(),
          key_sha256: String.t()
        }) ::
          t()
  def put_data_ca(%__MODULE__{} = config, name, kind, %{certificate: pem, key_sha256: key_sha256}) do
    installation =
      config.installations
      |> Map.fetch!(name)
      |> Map.put(data_ca_key(kind), %{"certificate" => pem, "key_sha256" => key_sha256})

    %{config | installations: Map.put(config.installations, name, installation)}
  end

  @doc "The key under which `config.json` keeps the data CA (`:data`) or the gateway CA (`:gateway`)."
  @spec data_ca_key(:data | :gateway) :: String.t()
  def data_ca_key(:data), do: "data_ca"
  def data_ca_key(:gateway), do: "gateway_ca"

  @doc """
  The CA kept for the installation `name`, as `{name, pem}`, for a request's `:ca` option
  (`Ehosctl.TLS.request_opts/3`); `nil` when it has none.
  """
  @spec ca({name(), installation()} | nil) :: {name(), String.t()} | nil
  def ca({name, %{"ca" => pem}}), do: {name, pem}
  def ca(_none), do: nil

  @doc """
  `opts` for a command that talks to `installation`: with its kept CA as `:ca`, trusted by every
  request the command makes for it (T-14), and without one when it has none.

      iex> Ehosctl.Config.trusting([timeout: 1], {"staging", %{"url" => "u", "ca" => "pem"}})
      [ca: {"staging", "pem"}, timeout: 1]

      iex> Ehosctl.Config.trusting([ca: {"other", "pem"}], {"local", %{"url" => "u"}})
      []
  """
  @spec trusting(keyword(), {name(), installation()} | nil) :: keyword()
  def trusting(opts, installation) do
    case ca(installation) do
      nil -> Keyword.delete(opts, :ca)
      ca -> Keyword.put(opts, :ca, ca)
    end
  end

  @doc """
  Forgets the installation `name`, and the links to it. When it was the current one, none is
  current afterwards: `ehosctl` never picks another for the person.
  """
  @spec remove(t(), name()) :: {:ok, t()} | error()
  def remove(%__MODULE__{} = config, name) do
    with :ok <- known(config, name) do
      current = if config.current == name, do: nil, else: config.current

      {:ok,
       %{
         config
         | current: current,
           installations: Map.delete(config.installations, name),
           links: Map.reject(config.links, fn {_project, linked} -> linked == name end)
       }}
    end
  end

  @doc """
  Links the repository `project` to the installation `name`, which must be known (T-56). A link it
  had to another installation is replaced. A key that `config.json` could not be read back with,
  empty or with a control character, is refused.
  """
  @spec link(t(), project(), name()) :: {:ok, t()} | error()
  def link(%__MODULE__{} = config, project, name) do
    with :ok <- known(config, name),
         :ok <- keyable(project),
         do: {:ok, %{config | links: Map.put(config.links, project, name)}}
  end

  defp keyable(project) do
    if project?(project),
      do: :ok,
      else:
        {:error, :invalid, "ehosctl cannot keep a link for this repository: its key is not text."}
  end

  defp project?(project), do: project != "" and Ehosctl.Output.printable?(project)

  @doc "Removes the link of the repository `project`, if it has one."
  @spec unlink(t(), project()) :: t()
  def unlink(%__MODULE__{} = config, project),
    do: %{config | links: Map.delete(config.links, project)}

  @doc "The installation the repository `project` is linked to, or `nil`."
  @spec linked(t(), project() | nil) :: name() | nil
  def linked(%__MODULE__{} = config, project), do: config.links[project]

  @doc "The repositories linked to the installation `name`, in order."
  @spec linked_to(t(), name()) :: [project()]
  def linked_to(%__MODULE__{} = config, name) do
    for {project, ^name} <- Enum.sort(config.links), do: project
  end

  @doc """
  The installation a governed command talks to: the one `flag` names (`--installation`),
  else the one `env` names (`EHOSCTL_INSTALLATION`), else the address `EHOSCTL_URL` gives, else
  the one the repository `project` is linked to (T-56), else the current one. A variable wins over
  a link, as a name the person or a job gives for this one command.

  An address from `EHOSCTL_URL` (T-18) is known to no `config.json`: it is returned under the
  name `#{inspect("EHOSCTL_URL")}`, which no kept installation can have, with `"via" =>
  "EHOSCTL_URL"`, and its credentials come from a GitHub Actions job's token
  (`Ehosctl.GitHubActions`), never from a sign-in. It must be `https://host[:port]`.

  With none of them, or a name that is not in `config`, the command cannot talk to any
  installation, which is an error of kind `:not_signed_in`.
  """
  @spec select(t(), name() | nil, %{String.t() => String.t()}, project() | nil) ::
          {:ok, {name(), installation()}} | error()
  def select(
        %__MODULE__{} = config,
        flag,
        env \\ Ehosctl.SystemEnv.current().all(),
        project \\ nil
      ) do
    with {:ok, installation, _from} <- selected(config, flag, env, project),
         do: {:ok, installation}
  end

  @doc """
  `select/4`'s installation, and where it came from, for the line a command prints before it acts
  (`Ehosctl.InstallationLine`, T-52).
  """
  @spec selected(t(), name() | nil, %{String.t() => String.t()}, project() | nil) ::
          {:ok, {name(), installation()}, Ehosctl.InstallationLine.from()} | error()
  def selected(%__MODULE__{} = config, flag, env, project \\ nil) do
    from_env = if present?(env["EHOSCTL_INSTALLATION"]), do: env["EHOSCTL_INSTALLATION"]
    linked = linked(config, project)

    cond do
      flag -> from(named(config, flag), :flag)
      from_env -> from(named(config, from_env), :env)
      present?(env["EHOSCTL_URL"]) -> from(from_url(env["EHOSCTL_URL"]), :url)
      linked -> from(named(config, linked), :project)
      true -> from(current(config), :current)
    end
  end

  defp from({:ok, installation}, from), do: {:ok, installation, from}
  defp from(error, _from), do: error

  # eh-os D-268: a file that names `local` current, from an `ehosctl` before it, is not followed.
  defp current(%__MODULE__{current: @local}),
    do:
      {:error, :not_signed_in,
       Ehosctl.Failure.new("No installation is current.",
         reason:
           "The installation local is never the current one: it is the EHOS on this computer.",
         advice:
           "Name the installation with --installation, such as --installation local, or sign " <>
             "in to another one with ehosctl login."
       )}

  defp current(%__MODULE__{current: nil}),
    do:
      {:error, :not_signed_in,
       Ehosctl.Failure.new("No installation is current.",
         advice: "Sign in to an installation with its address:",
         to_do: ["ehosctl login URL"]
       )}

  defp current(config), do: named(config, config.current)

  defp named(config, name) do
    case Map.fetch(config.installations, name) do
      {:ok, installation} -> {:ok, {name, installation}}
      :error -> {:error, :not_signed_in, unknown(name)}
    end
  end

  @doc """
  The installation's address as `ehosctl` keeps it: an `https` origin, as `ehosctl login` keeps
  it and `EHOSCTL_URL` gives it. A path, a query, a
  fragment or user information is refused, and so is a character a terminal would act on. EHOS
  signs no one in over plain HTTP, so `ehosctl` does not either.

      iex> Ehosctl.Config.origin("https://EHOS.example.com/")
      {:ok, "https://ehos.example.com"}

      iex> {:error, :invalid, _} = Ehosctl.Config.origin("http://localhost:4000")
  """
  @spec origin(String.t()) :: {:ok, String.t()} | {:error, :invalid, Ehosctl.Failure.message()}
  def origin(url) do
    with true <- Ehosctl.Output.printable?(url) and not String.contains?(url, [" ", "\""]),
         {:ok, %URI{scheme: scheme, host: host} = uri} when is_binary(host) and host != "" <-
           URI.new(url),
         true <- scheme in ["https", "http"] and is_nil(uri.userinfo),
         true <- uri.path in [nil, "", "/"] and is_nil(uri.query) and is_nil(uri.fragment) do
      if scheme == "https",
        do:
          {:ok, URI.to_string(%URI{scheme: scheme, host: String.downcase(host), port: uri.port})},
        else:
          {:error, :invalid,
           "#{url} uses plain HTTP, and EHOS signs people in over HTTPS only. Use its https address."}
    else
      _ ->
        {:error, :invalid,
         "#{inspect(url)} is not the address of an installation. An address has the form " <>
           "https://ehos.example.com."}
    end
  end

  # The same address `ehosctl login` would keep for it (`origin/1`).
  defp from_url(url) do
    case origin(url) do
      {:ok, address} ->
        {:ok, {"EHOSCTL_URL", %{"url" => address, "via" => "EHOSCTL_URL"}}}

      {:error, _kind, message} ->
        {:error, :invalid, "EHOSCTL_URL is not valid. " <> message}
    end
  end

  @doc """
  `command` as a person runs it against `installation`, to say what to do: with
  `--installation NAME`, so that it talks to the same installation whichever is current, and as
  it is for the address `EHOSCTL_URL` gives, which has no name.

      iex> Ehosctl.Config.command("ehosctl env show staging", {"office", %{"url" => "https://ehos.example.com"}})
      "ehosctl env show staging --installation office"

  The name goes through `EhosPlatform.Shell.word/1`:

      iex> Ehosctl.Config.command("ehosctl whoami", {"it's", %{"url" => "https://ehos.example.com"}})
      ~S(ehosctl whoami --installation 'it'\\''s')
  """
  @spec command(String.t(), {name(), installation()}) :: String.t()
  def command(command, {name, _installation} = installation),
    do:
      if(from_url?(installation),
        do: command,
        else: "#{command} --installation #{EhosPlatform.Shell.word(name)}"
      )

  @doc "Whether `installation` is the address `EHOSCTL_URL` gives (T-18), not a kept one."
  @spec from_url?({name(), installation()} | nil) :: boolean()
  # Its name is no kept installation's, so a `config.json` cannot make one of them look like it.
  def from_url?({"EHOSCTL_URL", %{"via" => "EHOSCTL_URL"}}), do: true
  def from_url?(_installation), do: false

  @doc """
  The installation a command that also runs without one talks to, as `select/4` chooses it from
  the configuration in `opts[:config_dir]` and the repository in `opts[:here]`
  (`Ehosctl.Here`), or `nil` when none is named, linked or current. One
  named, by `flag` or `EHOSCTL_INSTALLATION` (in the environment, `Ehosctl.SystemEnv`), must be known.
  When `opts[:chosen]` holds what `Ehosctl.CLI` chose, and said on stderr, for this command, it
  is that answer: neither `flag` nor the configuration is read again (T-52).
  """
  @spec chosen(name() | nil, keyword()) :: {:ok, {name(), installation()} | nil} | error()
  def chosen(flag, opts) do
    case Keyword.fetch(opts, :chosen) do
      {:ok, {:ok, _installation_or_nil} = chosen} -> chosen
      :error -> chosen_read(flag, opts)
    end
  end

  defp chosen_read(flag, opts) do
    case chosen_from(flag, opts) do
      {:ok, {installation, _from}} -> {:ok, installation}
      other -> other
    end
  end

  @doc """
  `chosen/2`'s installation, and where it came from, for the line a command prints before it acts
  (`Ehosctl.InstallationLine`, T-52).
  """
  @spec chosen_from(name() | nil, keyword()) ::
          {:ok, {{name(), installation()}, Ehosctl.InstallationLine.from()} | nil} | error()
  def chosen_from(flag, opts) do
    env = Ehosctl.SystemEnv.current().all()
    config_dir = Keyword.get_lazy(opts, :config_dir, fn -> dir(env) end)

    named? =
      flag != nil or present?(env["EHOSCTL_INSTALLATION"]) or present?(env["EHOSCTL_URL"])

    here = Keyword.get_lazy(opts, :here, fn -> Ehosctl.Here.current().here() end)
    project = here.project

    with {:ok, config} <- read(config_dir) do
      case selected(config, flag, env, project) do
        {:ok, installation, from} -> {:ok, {installation, from}}
        {:error, :not_signed_in, _message} when not named? -> {:ok, nil}
        error -> error
      end
    end
  end

  @doc "`:ok` when `config` knows the installation `name`, else the refusal that names it."
  @spec known(t(), name()) :: :ok | error()
  def known(config, name) do
    if Map.has_key?(config.installations, name),
      do: :ok,
      else: {:error, :invalid, unknown(name)}
  end

  defp read_file(file) do
    case PrivateFile.read(file) do
      {:ok, contents, private?} ->
        {:ok, contents, private?}

      {:error, :enoent} ->
        {:ok, nil, true}

      {:error, reason} ->
        {:error, :failed, "#{file}: ehosctl cannot read it (#{:file.format_error(reason)})."}
    end
  end

  defp decode(nil, _file), do: {:ok, nil}

  defp decode(contents, file) do
    case JSON.decode(contents) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> {:error, :failed, "#{file} is not JSON. Correct or remove the file."}
    end
  end

  defp parse(nil, _file, _private?), do: {:ok, %__MODULE__{}}

  defp parse(%{"version" => version}, file, _private?)
       when is_integer(version) and version > @linked_version do
    {:error, :failed,
     "A newer ehosctl wrote #{file} (version #{version}). Install a later version of " <>
       "ehosctl to use it."}
  end

  defp parse(%{"version" => version, "installations" => installations} = decoded, file, private?)
       when version in [@version, @linked_version] and is_map(installations) do
    current = decoded["current"]
    links = Map.get(decoded, "links", %{})

    cond do
      not shaped?(installations, current, links) ->
        malformed(file)

      # T-14: a CA kept here is trusted with the person's sign-ins, so no one else may put one in.
      Enum.any?(installations, &trusts?/1) and not private? ->
        shared_ca(file)

      true ->
        {:ok, %__MODULE__{current: current, installations: installations, links: links}}
    end
  end

  defp parse(_decoded, file, _private?), do: malformed(file)

  # Every installation has a URL, and the URL is printed to a terminal, so a file with a
  # character in it that a terminal would act on is refused rather than printed. A CA is PEM, no
  # larger than the file `EHOSCTL_CA_FILE` may name.
  defp valid?(%{"url" => url} = installation) when is_binary(url) do
    ca = Map.get(installation, "ca", "")
    Ehosctl.Output.printable?(url) and is_binary(ca) and byte_size(ca) <= 1_048_576
  end

  defp valid?(_installation), do: false

  defp shaped?(installations, current, links) do
    Enum.all?(installations, fn {name, value} -> valid_name?(name) and valid?(value) end) and
      (is_nil(current) or is_map_key(installations, current)) and links?(links, installations)
  end

  # A link names an installation the file knows, as `"current"` does, and its key is printed.
  defp links?(links, installations) when is_map(links) do
    Enum.all?(links, fn {project, name} ->
      project?(project) and is_binary(name) and
        is_map_key(installations, name)
    end)
  end

  defp links?(_links, _installations), do: false

  defp malformed(file),
    do:
      {:error, :failed, "#{file} is not a configuration of ehosctl. Correct or remove the file."}

  defp unknown(name) do
    Ehosctl.Failure.new("No installation is named #{inspect(name)}.",
      advice: "See the names, or sign in to a new installation with its address:",
      to_do: ["ehosctl installations list", "ehosctl login URL"]
    )
  end

  defp present?(value), do: value not in [nil, ""]
end
