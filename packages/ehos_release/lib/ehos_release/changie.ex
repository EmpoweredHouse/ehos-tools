defmodule EhosRelease.Changie do
  @moduledoc """
  changie, as a way out (T-20): the floor of a project's next version, and the release of its
  fragments into its changelog. A caller names an implementation in `opts[:changie]`, and
  `EhosRelease.ChangieImpl` is the default.
  """

  @doc """
  The next version of `project` that its fragments give, changie's `auto` (T-34), or `:none` when
  the project has no fragment.
  """
  @callback next(dir :: Path.t(), project :: String.t()) ::
              {:ok, String.t()} | :none | {:error, String.t()}

  @doc "Batches the fragments of `project` into its version file for `version`, and deletes them."
  @callback batch(dir :: Path.t(), project :: String.t(), version :: String.t()) ::
              :ok | {:error, String.t()}

  @doc "Writes every project's changelog from its version files."
  @callback merge(dir :: Path.t()) :: :ok | {:error, String.t()}

  @doc "The latest version `project` released, from its version files."
  @callback latest(dir :: Path.t(), project :: String.t()) ::
              {:ok, String.t()} | {:error, String.t()}

  @doc """
  Writes the version file of `project` for `version` with `text` first, then its fragments, if
  it has any, and deletes them: the tag project's section when only other projects changed
  (T-38), and the sentence of a project whose requirement the release raised (T-44). `text` goes
  through the header file `header`, a path in the checkout inside the directory of unreleased
  fragments, which changie reads by its name there and deletes.
  """
  @callback batch_with_text(
              dir :: Path.t(),
              project :: String.t(),
              version :: String.t(),
              header :: String.t(),
              text :: String.t()
            ) :: :ok | {:error, String.t()}
end

defmodule EhosRelease.ChangieImpl do
  @moduledoc """
  The `EhosRelease.Changie` that runs changie in the caller's checkout: the one
  `EHOS_RELEASE_CHANGIE` names, where `ehos-release.yml` puts the changie
  `packages/ehos_release/.tool-versions` pins, otherwise the one on the `PATH`. It runs with no
  token in its environment: its templates, which the caller writes, can read the environment.
  """

  @behaviour EhosRelease.Changie

  @impl true
  def next(dir, project) do
    case changie(dir, ["next", "auto", "--project", project]) do
      {:ok, output} -> version(output, project, "changie next")
      {:error, output, _status} -> none_or_error(output, "changie next of #{project}")
    end
  end

  @impl true
  def batch(dir, project, version), do: batch(dir, project, version, [])

  @impl true
  def latest(dir, project) do
    case changie(dir, ["latest", "--project", project]) do
      {:ok, output} -> output |> version(project, "changie latest") |> released(project)
      {:error, _output, _status} -> {:error, "changie latest of #{project} failed"}
    end
  end

  @impl true
  def batch_with_text(dir, project, version, header, text) do
    with :ok <- write_header(dir, header, text) do
      batch(dir, project, version, ["--allow-no-changes", "--header-path", Path.basename(header)])
    end
  end

  defp batch(dir, project, version, flags) do
    case changie(dir, ["batch", version, "--project", project | flags]) do
      {:ok, _output} -> :ok
      {:error, _output, status} -> {:error, "changie batch of #{project} exited with #{status}"}
    end
  end

  # changie answers 0.0.0 for a project with no version file, exiting 0.
  defp released({:ok, "0.0.0"}, project),
    do: {:error, "#{project} has no release, which changie latest reads as 0.0.0"}

  defp released(result, _project), do: result

  defp write_header(dir, header, text) do
    case File.write(Path.join(dir, header), text) do
      :ok -> :ok
      {:error, _reason} -> {:error, "the sentence of the release could not be written"}
    end
  end

  @impl true
  def merge(dir) do
    case changie(dir, ["merge"]) do
      {:ok, _output} -> :ok
      {:error, _output, status} -> {:error, "changie merge exited with #{status}"}
    end
  end

  # changie prints the project's key and its separator, if any, before the version:
  # `shop@0.2.0`, or `shop20.2.0` for `shop2` with none.
  defp version(output, project, what) do
    # The last line: changie writes its warnings, which run/3 reads with its output, before it.
    rest =
      output
      |> String.trim()
      |> String.split("\n")
      |> List.last()
      |> String.trim()
      |> String.replace_prefix(project, "")

    case Regex.run(~r/\A[^0-9]*(\d+\.\d+\.\d+)\z/, rest, capture: :all_but_first) do
      [version] -> {:ok, version}
      nil -> {:error, "#{what} printed no version of #{project}"}
    end
  end

  # No fragment, or no directory of fragments, as a repository with none has after `git clone`.
  defp none_or_error(output, what) do
    if output =~ "no unreleased changes" or output =~ ~r/open \S*unreleased: no such file/,
      do: :none,
      else: {:error, "#{what} failed"}
  end

  defp changie(dir, args) do
    case changie_path() do
      {:ok, changie} -> run(changie, args, dir)
      {:error, reason} -> {:error, "", reason}
    end
  end

  # The workflow names the changie it installed: a mise shim on the PATH would read the version
  # from the caller's checkout, where changie runs, not from this package's `.tool-versions`.
  defp changie_path do
    case System.get_env("EHOS_RELEASE_CHANGIE") do
      path when path in [nil, ""] ->
        found(System.find_executable("changie"), "not found, as changie is not on the PATH")

      path ->
        found(System.find_executable(path), "not found, as EHOS_RELEASE_CHANGIE names no program")
    end
  end

  defp found(nil, reason), do: {:error, reason}
  defp found(path, _reason), do: {:ok, path}

  defp run(changie, args, dir) do
    case System.cmd(changie, args,
           cd: dir,
           stderr_to_stdout: true,
           env: EhosRelease.GitImpl.child_env()
         ) do
      {output, 0} -> {:ok, output}
      {output, status} -> {:error, output, status}
    end
  end
end
