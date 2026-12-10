defmodule Ehosctl.ProjectKey do
  @moduledoc """
  The key a repository's link to an installation is kept under in `config.json` (T-56): the same
  for every worktree and clone of the repository, and never a secret.

  It is the repository's `origin` as `host/path` (`remote/1`), else, for a repository whose
  `origin` is a path on the disk or that has none, the absolute path of git's common directory,
  which every worktree of a repository shares. git is run through `Ehosctl.Runner`.
  """

  @typedoc "A repository's key, as `config.json` keeps it."
  @type t :: String.t()

  @doc """
  The key of the repository `dir` is in, or `:none` when `dir` is in no repository, or git cannot
  be run.
  """
  @spec of(Path.t()) :: {:ok, t()} | :none
  def of(dir) do
    with {:ok, lines} <- git(dir, ["remote", "get-url", "origin"]),
         key when is_binary(key) <- remote(List.last(lines, "")) do
      {:ok, key}
    else
      _no_origin -> common_dir(dir)
    end
  end

  defp common_dir(dir) do
    case path(git(dir, ["rev-parse", "--path-format=absolute", "--git-common-dir"])) do
      nil -> :none
      path -> printable(path)
    end
  end

  # `config.json` refuses a key it cannot show, so a repository in a directory whose name has a
  # control character, or is not UTF-8, has no key, and no link.
  defp printable(path), do: if(Ehosctl.Output.printable?(path), do: {:ok, path}, else: :none)

  @doc """
  The top directory of the worktree `dir` is in, or `nil` when `dir` is in no repository, or git
  cannot be run.
  """
  @spec top(Path.t()) :: Path.t() | nil
  def top(dir) do
    dir |> git(["rev-parse", "--show-toplevel"]) |> path()
  end

  # git prints a path as it is, so a newline in a directory's name cuts it over lines, the last of
  # which can be another repository's path: a path is one line, and absolute, or none. A warning
  # before it leaves none too.
  defp path({:ok, [path]}), do: if(Path.type(path) == :absolute, do: path)
  defp path(_answer), do: nil

  # What git says on stderr stays off the person's terminal: a failure means no key from that
  # source. `Ehosctl.Runner` reads stderr with stdout, so the answer is its lines, a warning git
  # wrote first among them; a URL is the last. Without git, `System.cmd/3` raises an `ErlangError`.
  defp git(dir, args) do
    case Ehosctl.Runner.current().run("git", ["-C", dir | args], []) do
      {output, 0} ->
        {:ok, output |> String.split(["\r\n", "\n"], trim: true) |> Enum.map(&String.trim/1)}

      _failed ->
        :error
    end
  rescue
    _no_git in ErlangError -> :error
  end

  @doc """
  The key of a remote's URL, `host/path`, or `nil` for a URL that is a path on the disk or that
  names no host and path. The scheme, the user, a password or token, the port of SSH, a trailing
  `.git` and `/` are left out, so a clone over SSH and one over HTTPS share it; the host is in
  lower case, and the path is as it is, since some hosts tell its case apart.

      iex> Ehosctl.ProjectKey.remote("git@GitHub.com:Acme/shop.git")
      "github.com/Acme/shop"

      iex> Ehosctl.ProjectKey.remote("https://someone:ghp_secret@github.com/Acme/shop/")
      "github.com/Acme/shop"

      iex> Ehosctl.ProjectKey.remote("ssh://git@gitlab.example.com:2222/team/shop.git")
      "gitlab.example.com/team/shop"

      iex> Ehosctl.ProjectKey.remote("/srv/git/shop.git")
      nil
  """
  @spec remote(String.t()) :: t() | nil
  def remote(url) do
    url
    |> host_and_path()
    |> key()
  end

  defp host_and_path(url) do
    cond do
      String.contains?(url, "://") -> url_parts(URI.new(url))
      scp_like?(url) -> scp_parts(url)
      true -> nil
    end
  end

  defp url_parts({:ok, %URI{scheme: scheme, host: host, port: port, path: path}})
       when scheme in ["https", "http", "ssh", "git", "git+ssh", "ssh+git"] and
              is_binary(host) and host != "" do
    {shown_host(scheme, host, port), path || ""}
  end

  defp url_parts(_other), do: nil

  # A port of HTTP is part of where the repository is; SSH's is how it is reached.
  defp shown_host(scheme, host, port) when scheme in ["https", "http"] do
    if port in [nil, URI.default_port(scheme)], do: host, else: "#{host}:#{port}"
  end

  defp shown_host(_scheme, host, _port), do: host

  # `[user@]host:path`, as git reads it: a colon before any slash, and not a drive letter.
  defp scp_like?(url) do
    case String.split(url, ":", parts: 2) do
      [before, _path] ->
        before != "" and not String.contains?(before, "/") and byte_size(before) > 1

      _no_colon ->
        false
    end
  end

  defp scp_parts(url) do
    [before, path] = String.split(url, ":", parts: 2)
    host = before |> String.split("@") |> List.last()
    {host, path}
  end

  defp key({host, path}) do
    path =
      path
      |> String.trim("/")
      |> String.replace_suffix(".git", "")
      |> String.trim_trailing("/")

    if host != "" and path != "" and Ehosctl.Output.printable?(host <> path),
      do: "#{String.downcase(host)}/#{path}"
  end

  defp key(nil), do: nil
end
