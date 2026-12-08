defmodule EhosApp.Plugins do
  @moduledoc """
  Checks that this machine holds the Claude Code plugins a repository pins, or later ones
  (ehos-tools T-22).

  A repository pins a marketplace by the `ref` of its entry in `extraKnownMarketplaces`, in
  `.claude/settings.json`: eh-os, ehos-tools and ehos_contract pin `ehos-tools` at a tag
  `ehos-dev-vX.Y.Z`, and an application pins `ehos-app` at `ehos-app-vX.Y.Z`. Claude Code applies
  that `ref` only when it adds the marketplace: a machine that already has it keeps the tag it
  added it at, and its sessions load the plugins of that tag, older than the pin, without a word.

  `check/2` compares the pins with what `claude` reports, and says what is behind and the
  commands that move the machine. A machine ahead of a pin passes, with a note: the marketplace
  is one per machine, and repositories move their pins one at a time. The review gate runs the
  check before it records a review and before a pull request (`EhosApp.Review`), and ehos-tools'
  `SessionStart` hook runs it at the start of each session.

  Every name, `ref` and repository the check prints is first held to a plain form, since its
  message reaches an assistant as the commands to run.
  """

  @marketplaces ["plugin", "marketplace", "list", "--json"]
  @plugins ["plugin", "list", "--json"]

  @name ~r/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/
  @plugin_id ~r/\A[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*\z/
  @ref ~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]*\z/
  @location ~r/\A[A-Za-z0-9][A-Za-z0-9._\/:@-]*\z/
  @versioned_ref ~r/\A(?<plugin>.+)-v(?<version>\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)\z/

  @typedoc "`:claude`: the `EhosApp.Claude` to ask, `EhosApp.ClaudeImpl` unless given."
  @type option :: {:claude, module()}

  @doc """
  Returns `{:ok, notes}` when this machine holds each marketplace that `dir`'s
  `.claude/settings.json` pins by `ref`, from the same repository, at that `ref` or at a later
  version of the same tag, and each plugin of it that the settings enable installed for the user
  or for `dir`; the plugin whose name the `ref` carries (`ehos-dev` in `ehos-dev-v0.12.0`) at that
  version or later. `notes` say which marketplaces the machine holds at a later tag than the pin.

  `dir` is the top of a working tree. Returns `{:ok, []}` too when it has no
  `.claude/settings.json`, when it pins no marketplace, and when `claude` is not installed, as in
  CI, where there is nothing to compare.

  Otherwise returns `{:error, message}`: what the machine holds against what the repository pins,
  and the commands that move the machine; or that the settings cannot be read or name a
  marketplace or plugin in a form the check does not print, that `claude` failed or did not
  answer, or that its answer has a shape this check cannot read.
  """
  @spec check(Path.t(), [option()]) :: {:ok, [String.t()]} | {:error, String.t()}
  def check(dir, opts \\ []) do
    claude = Keyword.get(opts, :claude, EhosApp.ClaudeImpl)

    with {:ok, [_ | _] = pins} <- pins(dir),
         {:ok, held} <- ask(claude, @marketplaces, dir),
         {:ok, notes} <- marketplaces_held(pins, held),
         {:ok, installed} <- ask(claude, @plugins, dir),
         :ok <- plugins_installed(pins, installed, dir) do
      {:ok, notes}
    else
      {:ok, []} -> {:ok, []}
      :not_installed -> {:ok, []}
      {:error, message} -> {:error, message}
    end
  end

  defp pins(dir) do
    with {:ok, text} <- read(Path.join([dir, ".claude", "settings.json"])),
         {:ok, settings} <- decode(text) do
      settings |> pins_in() |> plain()
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, text} -> {:ok, text}
      {:error, :enoent} -> {:ok, "{}"}
      {:error, _reason} -> {:error, "cannot read .claude/settings.json"}
    end
  end

  defp decode(text) do
    case JSON.decode(text) do
      {:ok, %{} = settings} -> {:ok, settings}
      _other -> {:error, "cannot read .claude/settings.json: it is not a JSON object"}
    end
  end

  # A marketplace from GitHub (`repo`) or a git URL (`url`) with a `ref`. One from a directory
  # names no `ref` a machine could hold, and is not compared.
  defp pins_in(settings) do
    enabled = enabled(settings["enabledPlugins"])

    for {name, %{"source" => %{"ref" => ref} = source}} <- marketplaces(settings),
        is_binary(ref),
        location = source["repo"] || source["url"],
        is_binary(location) do
      %{
        marketplace: name,
        location: location,
        ref: ref,
        file: is_binary(source["path"]),
        enabled: Enum.filter(enabled, &String.ends_with?(&1, "@" <> name))
      }
    end
  end

  defp marketplaces(%{"extraKnownMarketplaces" => %{} = marketplaces}), do: marketplaces
  defp marketplaces(_settings), do: %{}

  defp enabled(%{} = plugins), do: Enum.sort(for({id, true} <- plugins, do: id))
  defp enabled(_plugins), do: []

  # What the check prints reaches an assistant as commands, so a value from the settings that is
  # not a plain name is refused, and not printed.
  defp plain(pins) do
    if Enum.all?(pins, &plain?/1),
      do: {:ok, pins},
      else:
        {:error,
         "cannot read .claude/settings.json: a marketplace or plugin in it has a name, ref or " <>
           "repository with characters this check does not print"}
  end

  defp plain?(pin) do
    Regex.match?(@name, pin.marketplace) and Regex.match?(@ref, pin.ref) and
      Regex.match?(@location, pin.location) and
      Enum.all?(pin.enabled, &Regex.match?(@plugin_id, &1))
  end

  defp ask(claude, args, dir) do
    case claude.run(args, dir) do
      {:ok, output} ->
        list(JSON.decode(output), args)

      {:error, :not_installed} ->
        :not_installed

      {:error, :timeout} ->
        {:error, "`claude #{Enum.join(args, " ")}` did not answer in time"}

      {:error, {:exit, status}} ->
        {:error, "`claude #{Enum.join(args, " ")}` failed with status #{status}"}
    end
  end

  defp list({:ok, entries}, args) when is_list(entries) do
    if Enum.all?(entries, &is_map/1), do: {:ok, entries}, else: unreadable(args)
  end

  defp list(_decoded, args), do: unreadable(args)

  defp unreadable(args) do
    {:error,
     "`claude #{Enum.join(args, " ")}` answered in a shape this check cannot read. Check the " <>
       "marketplaces and plugins by hand with `claude plugin marketplace list` and `claude plugin list`."}
  end

  defp marketplaces_held(pins, held) do
    compared =
      Enum.map(
        pins,
        &{&1, compare(&1, Enum.find(held, fn entry -> entry["name"] == &1.marketplace end))}
      )

    case for({pin, :behind} <- compared, do: marketplace_message(pin, held)) do
      [] -> {:ok, for({pin, {:ahead, ref}} <- compared, do: ahead_note(pin, ref))}
      messages -> {:error, Enum.join(messages, "\n\n")}
    end
  end

  defp compare(_pin, nil), do: :behind

  defp compare(pin, entry) do
    cond do
      (entry["repo"] || entry["url"]) != pin.location -> :behind
      entry["ref"] == pin.ref -> :same
      later?(entry["ref"], pin.ref) -> {:ahead, entry["ref"]}
      true -> :behind
    end
  end

  # A later version of the same plugin's tag: `ehos-dev-v0.13.0` against `ehos-dev-v0.12.0`.
  defp later?(held, pinned) when is_binary(held) do
    with %{"plugin" => plugin, "version" => held_version} <-
           Regex.named_captures(@versioned_ref, held),
         %{"plugin" => ^plugin, "version" => pinned_version} <-
           Regex.named_captures(@versioned_ref, pinned) do
      compare_versions(held_version, pinned_version) == :gt
    else
      _other -> false
    end
  end

  defp later?(_held, _pinned), do: false

  # A version `Version` cannot read, such as `01.2.0`, is compared as no later than any other.
  defp compare_versions(held, pinned) do
    with {:ok, held} <- Version.parse(held),
         {:ok, pinned} <- Version.parse(pinned) do
      Version.compare(held, pinned)
    else
      :error -> :lt
    end
  end

  # `ref` is a later tag of the pinned one, so it has the plain form `@versioned_ref` reads.
  defp ahead_note(pin, ref) do
    "This machine has the marketplace #{pin.marketplace} at #{ref}, a later tag than " <>
      "#{pin.ref}, which this repository pins. Its sessions load the plugins of #{ref}."
  end

  defp marketplace_message(pin, held) do
    case Enum.find(held, &(&1["name"] == pin.marketplace)) do
      nil ->
        "This machine does not have the marketplace #{pin.marketplace}, which this repository " <>
          "pins at #{pin.ref}. To add it:\n\n" <> steps(pin, 1)

      entry ->
        "This machine has the marketplace #{pin.marketplace} #{held_at(entry)}, and this " <>
          "repository pins it at #{pin.ref} from #{pin.location}. Claude Code loads the plugins " <>
          "of the tag the machine has. A later tag than the pin passes too, so never move the " <>
          "machine to an older tag. To move the machine to the pinned tag:\n\n" <>
          "1. In a directory outside every checkout, run " <>
          "`claude plugin marketplace remove #{pin.marketplace}`. It uninstalls the plugins of " <>
          "the marketplace in every project on this machine. In a checkout, it also deletes the " <>
          "marketplace from the checkout's `.claude/settings.json`.\n" <>
          steps(pin, 2)
    end
  end

  # What `claude` reports goes in the message only in a plain form.
  defp held_at(%{"ref" => ref}) when is_binary(ref) do
    if Regex.match?(@ref, ref), do: "at #{ref}", else: "at another tag"
  end

  defp held_at(_entry), do: "at its default branch"

  defp steps(pin, first) do
    [
      add_step(pin),
      install_step(pin.enabled),
      "Restart Claude Code."
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.with_index(first)
    |> Enum.map_join("\n", fn {step, number} -> "#{number}. #{step}" end)
  end

  # A marketplace read from a file of its repository (`path`), as an application's `ehos-app` is,
  # cannot be added at that file from the command line, which takes a repository and a ref. Claude
  # Code offers to add a marketplace that the settings declare and the machine lacks when a session
  # starts in the checkout, at the declared `ref` and `path`.
  defp add_step(%{file: true}),
    do:
      "Start Claude Code in this checkout, and accept its offer to add the marketplace that " <>
        "`.claude/settings.json` declares."

  defp add_step(pin), do: "Run `claude plugin marketplace add #{pin.location}##{pin.ref}`."

  defp install_step([]), do: nil

  # T-52: installed for the user, a plugin reaches every worktree; disabled for the user, it loads
  # only where a repository's settings enable it.
  defp install_step(enabled) do
    commands =
      enabled
      |> Enum.flat_map(&["`claude plugin install #{&1} --scope user`", disable(&1)])
      |> sentence_list()

    "Run #{commands}. Installed for the user, a plugin reaches every checkout on this machine; " <>
      "disabled for the user, it loads only in a repository that enables it."
  end

  defp sentence_list([only]), do: only

  defp sentence_list(items) do
    {init, [last]} = Enum.split(items, -1)
    Enum.join(init, ", ") <> " and " <> last
  end

  defp disable(id), do: "`claude plugin disable #{id} --scope user`"

  defp plugins_installed(pins, installed, dir) do
    case for(pin <- pins, id <- pin.enabled, fault = fault(pin, id, installed, dir), do: fault) do
      [] -> :ok
      faults -> {:error, Enum.map_join(faults, "\n\n", &plugin_message/1)}
    end
  end

  defp fault(pin, id, installed, dir) do
    installs = loaded_installs(installed, id, dir)
    version = tag_version(pin, id)

    cond do
      installs == [] ->
        {:missing, id}

      version && Enum.all?(installs, &older?(&1["version"], version)) ->
        {:older, id, version, installs}

      true ->
        nil
    end
  end

  # The version the tag names for the plugin of its name: 0.12.0 for `ehos-dev@ehos-tools` and
  # `ehos-dev-v0.12.0`. A plugin the tag does not name, such as `diagram-design`, has none.
  defp tag_version(pin, id) do
    [plugin, _marketplace] = String.split(id, "@", parts: 2)

    case Regex.named_captures(@versioned_ref, pin.ref) do
      %{"plugin" => ^plugin, "version" => version} -> version
      _other -> nil
    end
  end

  # T-52: the installs a session in `dir` loads, for the user or for `dir` itself. An install for
  # another checkout, such as an earlier worktree, does not reach a new one.
  defp loaded_installs(installed, id, dir) do
    for %{"id" => ^id, "version" => version} = install <- installed,
        is_binary(version),
        loaded?(install, dir),
        do: install
  end

  defp loaded?(%{"scope" => scope}, _dir) when scope in ["user", "managed"], do: true

  defp loaded?(%{"projectPath" => path}, dir) when is_binary(path),
    do: Path.expand(path) == Path.expand(dir)

  defp loaded?(_install, _dir), do: false

  defp older?(held, pinned) do
    compare_versions(held, pinned) == :lt
  end

  defp plugin_message({:missing, id}) do
    "This repository enables #{id}, and this machine has no install of it that a session in " <>
      "this checkout loads: an install for another checkout does not count. Run " <>
      "`claude plugin install #{id} --scope user` and #{disable(id)}, then restart Claude Code."
  end

  defp plugin_message({:older, id, version, installs}) do
    versions = installs |> Enum.map(& &1["version"]) |> Enum.uniq()

    "This machine has #{held_text(versions)} of #{id}, and this repository pins " <>
      "#{version}. #{upgrade(id, installs)}, then restart Claude Code."
  end

  defp upgrade(id, installs) do
    if Enum.any?(installs, &(&1["scope"] == "user")),
      do: "Run `claude plugin update #{id} --scope user`",
      else: "Run `claude plugin install #{id} --scope user` and #{disable(id)}"
  end

  defp held_text(versions) do
    if Enum.all?(versions, &Regex.match?(@name, &1)),
      do: "version " <> Enum.join(versions, ", "),
      else: "another version"
  end
end
