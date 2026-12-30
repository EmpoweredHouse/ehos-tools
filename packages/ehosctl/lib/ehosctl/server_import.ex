defmodule Ehosctl.ServerImport do
  @moduledoc """
  `ehosctl server import FILE`: opens a file that `ehosctl server export` or `ehosctl server
  recovery-kit` wrote, with the person's
  SSH key for the installation or with its passphrase, and puts the copy in `~/.ehos/<name>/`
  (T-45). A copy that `export --hand-over` wrote owns the state; any other is marked as a copy, in
  which `up` and `down` refuse. `age` opens the file at the person's terminal, so that it can ask for a passphrase. The
  copy is `Ehosctl.InstallationCopy`'s. Of a recovery kit, it puts the copy there alone: it writes
  no key, says that the file holds them, and gives no advice to remove it (T-64).

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the local plane: it contacts
  nothing. It refuses an installation of the same name on this computer unless `--force`, which
  keeps the one there under another name. The copy is written beside its place and takes its name
  only once it is whole. The copy records the key this computer logs in with, and not the exporter
  as the administrator it acts as: the first `ehosctl server tunnel` finds who this one is. It
  puts the copy in place under the installation's lock (`Ehosctl.Server.with_lock/3`, T-54), and
  refuses while another command holds it.

  It never writes over another passphrase that the keychain has for the name: it keeps that one
  apart first, under a name of its own, also when no folder of the installation is there.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.InstallationCopy
  alias Ehosctl.NamedPipe
  alias Ehosctl.Output
  alias EhosPlatform.Shell

  @header "age-encryption.org/v1\n"

  # What `installation.json` holds of the installation administrator a computer acts as, which in a
  # copy is the exporter (`EhosPlatform.Server`, eh-os D-199).
  @administrator ["administrator", "administrator_id", "administrator_key"]

  @impl Ehosctl.Command
  def name, do: :import

  @impl Ehosctl.Command
  def plane, do: :local

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Put a copy of an installation from another administrator on this computer."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Open a file that ehosctl server export or ehosctl server recovery-kit wrote, with your " <>
          "SSH key or its passphrase, and put the copy of the installation in ~/.ehos. Of a " <>
          "recovery kit, it writes no key. ehosctl contacts nothing.",
      args: [
        file: [
          value_name: "FILE",
          required: true,
          help: "The file that the other administrator sent, or the recovery kit."
        ]
      ],
      options: [
        ssh_key: [
          long: "--ssh-key",
          value_name: "PATH",
          multiple: true,
          help:
            "The private key that opens the file. By default each ~/.ssh/ehos_<NAME>_admin " <>
              "that ehosctl server admin key made."
        ]
      ],
      flags:
        [
          force: [
            long: "--force",
            help:
              "Import an installation that this computer has already. ehosctl keeps the one " <>
                "there under another name."
          ]
        ] ++ Output.json_flag()
    ]

  @doc """
  Imports the copy in the file `FILE` names. `opts` may name `:home` (`~/.ehos`), as for
  `Ehosctl.Server`.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    file = parsed.args.file
    home = Ehosctl.Server.home(opts)

    with {:ok, sealed} <- sealed(file),
         {:ok, identities} <- identities(sealed, parsed.options.ssh_key),
         {:ok, age} <- Ehosctl.Age.executable("open the file"),
         {:ok, manifest, entries} <- opened(age, file, identities) do
      opened = %{
        manifest: manifest,
        entries: entries,
        sealed: sealed,
        identities: identities,
        file: file,
        age: age,
        home: home
      }

      # T-54: the copy takes its name under the installation's lock, from the check that the name
      # is free to the passphrase in the keychain, so that no `up`, `down`, `adopt`, `tunnel`,
      # hand-over or other import of the name runs in between. The name is known only once age has
      # opened the file, at the terminal: that wait is never under the lock.
      Ehosctl.Server.with_lock(home, manifest["installation"], fn -> imported(opened, parsed) end)
    end
  end

  defp imported(%{manifest: manifest, entries: entries, home: home} = opened, parsed) do
    with {:ok, kept, previous} <- room(home, manifest, parsed.flags.force),
         owner? = manifest["owner"] == true,
         name = manifest["installation"],
         key = receiver_key(parsed.options.ssh_key, opened.sealed, opened.identities, name),
         :ok <- placed(home, name, marked(entries, owner?, key), {kept, previous}) do
      {previous, kept_passphrase} = kept_passphrase(previous, manifest)

      imported = %{
        name: name,
        kit?: InstallationCopy.kit?(manifest),
        owner?: owner?,
        identities: opened.identities,
        key: key,
        kept_passphrase: kept_passphrase,
        previous: previous,
        file: opened.file,
        age: opened.age,
        home: home,
        kept: kept,
        exported_by: printable(manifest["exported_by"]),
        exported_at: printable(manifest["exported_at"]),
        place: recorded(entries, "installation.json")
      }

      {:ok, %{text: text(imported), json: json(imported)}}
    end
  end

  # Whether the file opens with a key or with a passphrase: age writes a passphrase's stanza,
  # `scrypt`, alone in the header.
  # sobelow_skip ["Traversal.FileModule"]
  defp sealed(file) do
    case File.open(file, [:read, :binary], &IO.binread(&1, 4096)) do
      {:ok, @header <> header} ->
        if String.contains?(header, "-> scrypt "), do: {:ok, :passphrase}, else: {:ok, :keys}

      {:ok, _other} ->
        {:error, :invalid,
         "#{file} is not a file that `ehosctl server export` or `ehosctl server recovery-kit` " <>
           "wrote: it is not an age file."}

      {:error, reason} ->
        {:error, :invalid, "ehosctl cannot read #{file}: #{:file.format_error(reason)}."}
    end
  end

  defp identities(:passphrase, _given), do: {:ok, []}
  defp identities(:keys, [_ | _] = given), do: {:ok, Enum.map(given, &Path.expand/1)}

  defp identities(:keys, []) do
    ssh = Path.join(Ehosctl.OS.current().home(), ".ssh")

    case ssh |> Path.join("ehos_*_admin") |> Path.wildcard() |> Enum.sort() do
      [] ->
        {:error, :failed,
         Ehosctl.Failure.new(
           "ehosctl finds no key to open the file: ~/.ssh has no ehos_<NAME>_admin.",
           advice:
             "Give the key with --ssh-key. If you have none, make one, send its public key to " <>
               "the other administrator, and ask them to export the installation to it:",
           to_do: ["ehosctl server admin key --installation NAME"]
         )}

      keys ->
        {:ok, keys}
    end
  end

  # age runs at the terminal, so that it can ask for the file's passphrase or the key's own. It
  # writes what it opened to a pipe, which `ehosctl` reads into memory.
  defp opened(age, file, identities) do
    keys = Enum.flat_map(identities, &["-i", &1])

    read =
      NamedPipe.read(InstallationCopy.max_packed_bytes(), fn pipe ->
        Ehosctl.Runner.current().foreground(age, ["-d", "-o", pipe] ++ keys ++ [file], [])
      end)

    case read do
      {:ok, 0, {:ok, packed}} ->
        unpacked(InstallationCopy.unpack(packed))

      {:ok, 0, {:error, :too_large}} ->
        unpacked(InstallationCopy.too_large())

      {:ok, 0, {:error, reason}} ->
        not_read(reason)

      {:ok, status, _read} ->
        not_opened(status, identities)

      {:error, message} ->
        {:error, :failed, Ehosctl.Failure.added(message, " ehosctl imported nothing.")}
    end
  end

  defp unpacked({:ok, manifest, entries}), do: {:ok, manifest, entries}

  defp unpacked({:error, message}),
    do: {:error, :failed, message <> " ehosctl imported nothing."}

  defp not_read(reason),
    do:
      {:error, :failed,
       "ehosctl cannot read what age opened: #{:file.format_error(reason)}. ehosctl imported " <>
         "nothing."}

  defp not_opened(status, []),
    do:
      {:error, :failed,
       "age stopped with status #{status}: the file did not open. Check the passphrase with the " <>
         "person who sent it. ehosctl imported nothing."}

  defp not_opened(status, identities),
    do:
      {:error, :failed,
       Ehosctl.Failure.new(
         "age stopped with status #{status}: no key opened the file. ehosctl imported nothing.",
         reason:
           "ehosctl tried #{Enum.map_join(identities, ", ", &shown/1)}. The file is encrypted " <>
             "to the key that the other administrator gave to --to.",
         advice:
           "Give the key with --ssh-key, or send the other administrator the public key that this prints:",
         to_do: ["ehosctl server admin key --installation NAME"]
       )}

  # The name comes from the file, so `--installation`, which names a server elsewhere, cannot help.
  defp local_archive,
    do:
      Ehosctl.Failure.new("The file holds a server named local, which ehosctl cannot import.",
        reason:
          "The installation local is the EHOS that `ehosctl local` runs on this computer, " <>
            "and the server would take its folder. ehosctl changed nothing.",
        advice:
          "Keep the file. ehosctl does not yet import a server under another name: " <>
            "https://github.com/EmpoweredHouse/ehos-tools/issues/1957"
      )

  # An installation of the same name is refused, or with `--force` moved aside, never written over.
  # sobelow_skip ["Traversal.FileModule"]
  defp room(home, %{"installation" => name} = manifest, force?) do
    target = Path.join(home, name)

    cond do
      # eh-os D-268: `local` is the EHOS of `ehosctl local`, which `--force` would move aside.
      name == Ehosctl.Config.local() ->
        {:error, :invalid, local_archive()}

      not File.exists?(target) ->
        {:ok, nil, :none}

      force? ->
        aside(target, manifest)

      true ->
        {:error, :invalid,
         Ehosctl.Failure.new(
           "This computer has the installation #{name} already, in #{shown(target)}. ehosctl " <>
             "imported nothing.",
           advice:
             "If the copy in the file replaces it, run the command again with --force. ehosctl " <>
               "keeps the one there under another name."
         )}
    end
  end

  # The passphrase of the installation there is kept under the name of the folder it moves to
  # before the folder moves: once the folder has moved, an import of an earlier `ehosctl` finds the
  # name free, and would write over the only copy of that passphrase (ehos-tools#1389).
  defp aside(target, manifest) do
    kept = before_import(target)

    with :ok <- reserved(kept),
         {:ok, previous} <- kept_or_released(previous_passphrase(manifest, kept), kept),
         :ok <- moved(target, kept),
         do: {:ok, kept, previous}
  end

  defp before_import(name) do
    stamp = Ehosctl.Clock.current().now() |> DateTime.to_unix() |> Integer.to_string()
    "#{name}.before-import-#{stamp}"
  end

  # Two imports with --force in one second give the same name: the second would write over the
  # passphrase the first kept there. An empty directory reserves the name, as `mkdir` creates it
  # only once, before the keychain is written; the folder is renamed over it.
  # sobelow_skip ["Traversal.FileModule"]
  defp reserved(kept) do
    case File.mkdir(kept) do
      :ok ->
        :ok

      {:error, :eexist} ->
        {:error, :failed,
         "ehosctl cannot move the installation there aside: #{kept} exists. Wait 1 second, " <>
           "and run the command again. ehosctl moved nothing and imported nothing."}

      {:error, reason} ->
        {:error, :failed, "ehosctl cannot make #{kept}: #{:file.format_error(reason)}."}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp kept_or_released({:ok, previous}, _kept), do: {:ok, previous}

  defp kept_or_released(refused, kept) do
    _released = File.rmdir(kept)
    refused
  end

  defp moved(target, kept) do
    case Ehosctl.FileSystem.current().rename(target, kept) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, :failed, "ehosctl cannot move #{target}: #{:file.format_error(reason)}."}
    end
  end

  # A failure after `--force` moved the installation there aside puts it back.
  # sobelow_skip ["Traversal.FileModule"]
  defp placed(home, name, entries, aside) do
    target = Path.join(home, name)
    staging = Path.join(home, ".import-#{name}-#{System.unique_integer([:positive])}")

    with :ok <- Ehosctl.PrivateFile.make_dir(home),
         :ok <- File.mkdir(staging),
         :ok <- File.chmod(staging, 0o700),
         :ok <- write_all(staging, entries),
         :ok <- File.rename(staging, target) do
      :ok
    else
      {:error, reason} ->
        File.rm_rf(staging)

        {:error, :failed,
         put_back(
           aside,
           target,
           "ehosctl cannot write #{target}: #{why(reason)}. It imported nothing."
         )}
    end
  end

  defp put_back({nil, _previous}, _target, said), do: said

  defp put_back({kept, previous}, target, said) do
    case Ehosctl.FileSystem.current().rename(kept, target) do
      :ok ->
        back_said(
          previous,
          Path.basename(target),
          said <> " The installation that was there is in its place again."
        )

      {:error, reason} ->
        not_back_said(
          previous,
          said <>
            " The installation that was there is in #{shown(kept)}. ehosctl cannot move it " <>
            "back to #{shown(target)}: #{why(reason)}. Move it back when nothing else is there."
        )
    end
  end

  # The passphrase kept apart is a copy while the keychain keeps the same one under the
  # installation's own name, which this import did not reach. An import of an `ehosctl` that holds
  # no lock (T-54) can have written there meanwhile, so the two are read again: only a true copy is
  # offered to remove (ehos-tools#1454). The read narrows that window and does not close it.
  defp back_said({:moved, as}, name, said) do
    store = Ehosctl.StatePassphrase.current()
    copy_said(as, name, said, same?(store.get(as), store.get(name)))
  end

  defp back_said(:none, _name, said), do: said

  defp same?({:ok, passphrase}, {:ok, passphrase}), do: true
  defp same?(_kept, _named), do: false

  # Nothing reads the copy, and no ehosctl command removes it.
  defp copy_said(as, _name, said, true) do
    store = Ehosctl.StatePassphrase.current()

    to_do(
      said <>
        " A copy of the state passphrase for its name stays in #{store.where()} as " <>
        "#{as}, which nothing reads.",
      "Remove that copy:",
      store.commands(as),
      :remove
    )
  end

  # The name holds another passphrase, or did not answer: ehosctl server reads that item, so the
  # one kept apart may be the only passphrase that opens this installation.
  defp copy_said(as, name, said, false) do
    store = Ehosctl.StatePassphrase.current()

    to_do(
      said <>
        " The state passphrase that the keychain had for its name is in #{store.where()} as " <>
        "#{as}. ehosctl could not read the same passphrase " <>
        "under the name #{name}, which `ehosctl server` reads. Keep it. If " <>
        "`ehosctl server` cannot open the installation, set EHOS_STATE_PASSPHRASE to it.",
      "This prints it:",
      store.commands(as),
      :read
    )
  end

  # The rename back failed, most often because something took the name, such as an import of an
  # `ehosctl` that holds no lock, which then writes its own passphrase under it: the item kept
  # apart may be the only copy left.
  defp not_back_said({:moved, as}, said) do
    store = Ehosctl.StatePassphrase.current()

    to_do(
      said <>
        " The state passphrase that the keychain had for its name is in #{store.where()} as " <>
        "#{as} too. Keep it until " <>
        "`ehosctl server` opens the installation in its place again with EHOS_STATE_PASSPHRASE " <>
        "not set. If `ehosctl server` cannot open it there, set EHOS_STATE_PASSPHRASE to it.",
      "This prints it:",
      store.commands(as),
      :read
    )
  end

  defp not_back_said(:none, said), do: said

  # `Ehosctl.Failure` leaves out a command that is not pastable, with the advice that introduced it.
  defp to_do(said, advice, %{} = commands, command),
    do: Ehosctl.Failure.with_to_do(said, advice, [Map.fetch!(commands, command)])

  defp to_do(said, _advice, nil, _command), do: said

  # Every directory is the owner's alone, and every file readable by the owner alone.
  # sobelow_skip ["Traversal.FileModule"]
  defp write_all(staging, entries) do
    Enum.reduce_while(entries, :ok, fn {path, contents}, :ok ->
      file = Path.join(staging, path)

      with :ok <- private_dirs(staging, Path.dirname(path)),
           :ok <- File.write(file, contents, [:exclusive]),
           :ok <- File.chmod(file, 0o600) do
        {:cont, :ok}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp private_dirs(_staging, "."), do: :ok

  defp private_dirs(staging, dir) do
    with :ok <- private_dirs(staging, Path.dirname(dir)),
         do: private_dir(Path.join(staging, dir))
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp private_dir(path) do
    case File.mkdir(path) do
      :ok -> File.chmod(path, 0o700)
      {:error, :eexist} -> :ok
      error -> error
    end
  end

  defp why(:shared), do: "other users can write to it"
  defp why(reason), do: to_string(:file.format_error(reason))

  # The key this computer logs in with: the one key that `--ssh-key` gave or that opened the file
  # from `~/.ssh`, else the installation's own key when it is among them, or in `~/.ssh` for a file
  # sealed with a passphrase. It is `{:ask, shown}` when it is not known, with what the next
  # commands name in its place: of several keys, age does not say which one opened the file. A key
  # is recorded only when `EhosPlatform.Server` takes its path back, and, when age did not open
  # the file with it, only when it is a file here (ehos-tools#1519).
  defp receiver_key([_ | _] = given, sealed, _identities, name),
    do: given |> Enum.map(&Path.expand/1) |> one_key(name) |> kept_key(sealed)

  defp receiver_key([], :keys, found, name), do: found |> one_key(name) |> kept_key(:keys)

  defp receiver_key([], :passphrase, [], name) do
    own = Path.join([Ehosctl.OS.current().home(), ".ssh", own_key(name)])

    if File.regular?(own),
      do: {:recorded, Ehosctl.ServerAdminKey.path(name)},
      else: {:ask, Ehosctl.ServerAdminKey.path(name)}
  end

  defp one_key([key], _name), do: key
  defp one_key(keys, name), do: Enum.find(keys, &(Path.basename(&1) == own_key(name)))

  defp kept_key(nil, _sealed), do: {:ask, "KEY"}

  defp kept_key(key, sealed) do
    if Shell.printable?(key) and (sealed == :keys or File.regular?(key)),
      do: {:recorded, shown(key)},
      else: {:ask, "KEY"}
  end

  defp own_key(name), do: "ehos_#{name}_admin"

  # T-45: a copy does not own the state, so `up` and `down` refuse in it; a copy that a hand-over
  # wrote owns it. A copy whose manifest does not say is a copy. Either records this computer's
  # key in place of the exporter's, and none of the exporter's administrator.
  defp marked(entries, owner?, key) do
    case List.keyfind(entries, "installation.json", 0) do
      {path, contents} ->
        List.keyreplace(entries, path, 0, {path, receivers(contents, owner?, key)})

      nil ->
        unrecorded(entries, owner?, key)
    end
  end

  # An installation made before `installation.json` has none: `EhosPlatform.Server` reads it as
  # Oracle Cloud's from its variables and its state. A copy of it records that place, with the
  # mark and the key.
  defp unrecorded(entries, owner?, key) do
    vars = recorded(entries, "server.tfvars.json")

    if List.keymember?(entries, "terraform.tfstate", 0) and Map.has_key?(vars, "tenancy_ocid"),
      do: [{"installation.json", oci_copy(vars, owner?, key)} | entries],
      else: entries
  end

  defp oci_copy(vars, owner?, key),
    do:
      :oci
      |> EhosPlatform.Server.Provider.place(vars)
      |> receivers_place(owner?, key)
      |> JSON.encode!()

  # A record that cannot be read stays as it is: every command refuses it and says to restore it.
  defp receivers(contents, owner?, key) do
    case JSON.decode(contents) do
      {:ok, %{} = place} -> place |> receivers_place(owner?, key) |> JSON.encode!()
      _unread -> contents
    end
  end

  defp receivers_place(place, owner?, key) do
    place
    |> Map.drop(["owner", "handed_over", "ssh_key" | @administrator])
    |> owner(owner?)
    |> ssh_key(key)
  end

  defp owner(place, true), do: place
  defp owner(place, false), do: Map.put(place, "owner", false)

  defp ssh_key(place, {:recorded, key}), do: Map.put(place, "ssh_key", key)
  defp ssh_key(place, {:ask, _shown}), do: place

  defp recorded(entries, file) do
    with {_path, contents} <- List.keyfind(entries, file, 0),
         {:ok, %{} = map} <- JSON.decode(contents) do
      map
    else
      _none -> %{}
    end
  end

  # The installation that `--force` moves aside may have its passphrase in the keychain alone,
  # under the name the copy takes: it is kept under the name of the folder it moves to. If the
  # keychain cannot keep it, or does not answer `get`, nothing moves: an import stopped after the
  # move would leave the folder without the name its passphrase is under. Kept also when it is the
  # copy's: an import stopped between the move and the copy's write leaves the name free, and an
  # import of an earlier `ehosctl` would write over it.
  defp previous_passphrase(%{"installation" => name}, kept) do
    store = Ehosctl.StatePassphrase.current()

    case store.get(name) do
      {:ok, previous} ->
        as = Path.basename(kept)

        with {:error, message} <- kept_apart(store, previous, as),
             do: not_kept_apart(name, message)

      :none ->
        {:ok, :none}

      {:error, message} ->
        {:error, :failed,
         "ehosctl cannot read the keychain, which may keep the state passphrase of the " <>
           "installation #{name} that is on this computer: #{message}. ehosctl moved nothing " <>
           "and imported nothing. Unlock the keychain, and run the command again."}
    end
  end

  # An item already under `as` belongs to a folder moved there before, which was then removed:
  # it is never written over.
  defp kept_apart(store, previous, as) do
    case store.get(as) do
      :none -> put_apart(store, previous, as)
      {:ok, _earlier} -> {:error, "it keeps a passphrase as #{as} already"}
      {:error, message} -> {:error, message}
    end
  end

  defp put_apart(store, previous, as),
    do: with(:ok <- store.put(as, previous), do: {:ok, {:moved, as}})

  defp not_kept_apart(name, message),
    do:
      {:error, :failed,
       "The keychain keeps a state passphrase for the name #{name}, and ehosctl cannot " <>
         "keep it apart: #{message}. ehosctl moved nothing and imported nothing."}

  # T-45: the passphrase goes to the system's keychain, where `ehosctl server` reads it. It answers
  # with the earlier passphrase that the keychain keeps apart, if any.
  defp kept_passphrase(previous, %{"installation" => name, "state_passphrase" => passphrase})
       when is_binary(passphrase) and passphrase != "" do
    case earlier_passphrase(previous, name, passphrase) do
      {:kept, earlier} -> {earlier, {:ok, Ehosctl.StatePassphrase.current().where(), earlier}}
      {:ok, earlier} -> {earlier, put_passphrase(earlier, name, passphrase)}
      {:error, earlier, why} -> {earlier, {:error, why}}
    end
  end

  defp kept_passphrase(previous, _manifest),
    do: {previous, {:absent, "The copy holds no state passphrase."}}

  # `--force` kept the earlier one apart before the folder moved. With no folder moved aside, the
  # keychain can still have a passphrase for the name, of a folder that was removed or moved by hand.
  # It may be the only copy, so `put` replaces it only once it is kept apart. The copy is in its
  # place already: a keychain that does not answer, as on a Linux computer with no session, does not
  # stop the import. A name that holds the copy's passphrase already, or that cannot be read, is not
  # written: if that write failed, ehosctl would say to remove the passphrase that opens the copy.
  defp earlier_passphrase({:moved, _as} = previous, name, passphrase) do
    case Ehosctl.StatePassphrase.current().get(name) do
      {:ok, ^passphrase} -> {:kept, previous}
      {:error, message} -> {:error, previous, not_read_said(name, message)}
      _another_or_none -> {:ok, previous}
    end
  end

  defp earlier_passphrase(:none, name, passphrase) do
    store = Ehosctl.StatePassphrase.current()

    case store.get(name) do
      :none -> {:ok, :none}
      {:ok, ^passphrase} -> {:kept, :none}
      {:ok, earlier} -> earlier_apart(store, name, earlier)
      {:error, message} -> {:error, :none, not_read_said(name, message)}
    end
  end

  defp earlier_apart(store, name, earlier) do
    case kept_apart(store, earlier, before_import(name)) do
      {:ok, {:moved, as}} -> {:ok, {:earlier, as}}
      {:error, message} -> {:error, :none, not_replaced_said(name, message)}
    end
  end

  defp not_read_said(name, message),
    do:
      "ehosctl cannot read whether the keychain keeps an earlier passphrase for the name " <>
        "#{name}: #{message}. ehosctl wrote nothing there. If the keychain keeps one, keep it while " <>
        "a folder that you moved, or a backup of its database, can need it."

  defp not_replaced_said(name, message),
    do:
      "The keychain keeps another passphrase for the name #{name}, and ehosctl cannot keep it " <>
        "apart: #{message}. ehosctl did not write over it. That passphrase does not open this " <>
        "copy. Keep it while a folder that you moved, or a backup of its database, can need it."

  defp put_passphrase(earlier, name, passphrase) do
    store = Ehosctl.StatePassphrase.current()

    case store.put(name, passphrase) do
      :ok ->
        {:ok, store.where(), earlier}

      {:error, :none} ->
        {:error, "This computer has no keychain that ehosctl can use."}

      {:error, message} ->
        not_put(earlier, name, "ehosctl could not keep it: #{message}.")
    end
  end

  # The keychain still holds the earlier passphrase under the name of this copy. That one is kept
  # under another name too, so the item under `name` is only a copy of it: `stale_said/1` offers to
  # remove it.
  defp not_put(:none, _name, why), do: {:error, why}

  defp not_put({_moved_or_earlier, _as}, name, why),
    do:
      {:stale,
       "#{why} The keychain still holds the earlier passphrase for the name #{name}, which does " <>
         "not open this copy."}

  # The sender writes the manifest: a value with a character a terminal would act on, such as an
  # escape sequence, is not known rather than shown (ehos-tools#1392).
  defp printable(value) when value in [nil, ""], do: nil

  defp printable(value) when is_binary(value),
    do: if(Output.printable?(value), do: value, else: :not_known)

  defp printable(_value), do: :not_known

  defp exported_by_text(nil), do: Output.none()
  defp exported_by_text(:not_known), do: "not known"
  defp exported_by_text(name), do: name

  defp exported_at_text(:not_known), do: "not known"
  defp exported_at_text(at), do: Output.date(at)

  defp owner_said(name) when is_binary(name), do: name
  defp owner_said(_not_known), do: "the person who exported it"

  defp known(:not_known), do: nil
  defp known(value), do: value

  defp shown(path) do
    home = Ehosctl.OS.current().home()
    EhosPlatform.Server.portable_path(path, home)
  end

  @doc """
  The words of the import: where the copy is, and the commands that make this computer able to
  reach the server.
  """
  @spec text(map()) :: Output.text()
  def text(imported) do
    n = Shell.word(imported.name)
    key = imported.key

    Output.lines(
      [
        Output.outcome(:done, "ehosctl imported the installation #{imported.name}."),
        Output.values(
          [
            {"Directory", shown(Path.join(imported.home, imported.name))},
            {"Exported by", exported_by_text(imported.exported_by)},
            {"Exported", exported_at_text(imported.exported_at)}
          ] ++ kept_value(imported.kept) ++ passphrase_value(imported.kept_passphrase)
        )
      ] ++
        Enum.flat_map(
          passphrase_warning(imported) ++
            moved_said(imported) ++
            reach(imported, n, key) ++
            key_said(key, imported) ++
            [
              Output.commands(
                Output.mentioned([
                  "Add the installation to ehosctl. If the cluster pulls with the token of a " <>
                    "machine account, set it as GHCR_TOKEN. VERSION is the version of EHOS that runs. ",
                  {:command, "ehosctl versions --installation #{n}"},
                  " shows it:"
                ]),
                [
                  "ehosctl install --installation #{n} --version VERSION",
                  "ehosctl login --installation #{n}"
                ]
              ),
              file_said(imported)
            ],
          # Each part apart: a warning, a sentence, a sentence with its commands.
          &["", &1]
        )
    )
  end

  # A recovery kit is the company's only copy of the keys outside the server.
  defp file_said(%{kit?: true} = imported),
    do:
      Output.warning(
        "Keep the file #{imported.file}. It is a recovery kit, and holds the keys of the installation.",
        "ehosctl wrote no key to this computer or to the cluster. The file holds OpenBao's key " <>
          "and the key of second factors. If the server is lost, the company that owns the " <>
          "installation needs them to restore the data."
      )

  defp file_said(imported),
    do:
      Output.commands(remove_said(imported.kept_passphrase), [
        "rm #{Shell.word(imported.file)}"
      ])

  defp reach(%{owner?: true} = imported, n, key),
    do: [
      Output.commands(
        "You own the state now. Only the owner of the state runs `ehosctl server up` and " <>
          "`ehosctl server down`, " <>
          "and changes the addresses that SSH admits. Admit the public addresses of this " <>
          "computer under your name, and write a kubeconfig with a certificate of your own." <>
          account_said(imported.place),
        [
          "ehosctl server allow --installation #{n}#{account(imported.place)}",
          tunnel(n, key)
        ]
      )
    ]

  # The owner admits the address of a copy's administrator with their own `up`; this copy runs
  # neither `up` nor `down`.
  defp reach(imported, n, key),
    do: [
      "This is a copy: #{owner_said(imported.exported_by)} owns the state, " <>
        "and runs `ehosctl server up` and `ehosctl server down`.",
      Output.commands(
        "Send them your public IPv4 address, for their `ehosctl server allow` to admit it on SSH " <>
          "under your name. If they have not " <>
          "added you as an installation administrator, send them the public key that this " <>
          "prints too:",
        ["ehosctl server admin key --installation #{n}"]
      ),
      Output.commands("Then write a kubeconfig with a certificate of your own:", [
        tunnel(n, key)
      ])
    ]

  # The copy records the key, so the next commands need no `--ssh-key` but when it is not known.
  defp tunnel(n, {:recorded, _key}), do: "ehosctl server tunnel --installation #{n}"

  defp tunnel(n, {:ask, key}),
    do: "ehosctl server tunnel --installation #{n} --ssh-key #{key}"

  defp key_said({:ask, "KEY"}, %{identities: []}),
    do: ["KEY is the private key that the server admits."]

  defp key_said({:ask, "KEY"}, imported),
    do: [
      "KEY is the private key that the server admits: one of " <>
        "#{Enum.map_join(imported.identities, ", ", &shown/1)}."
    ]

  defp key_said(_key, _imported), do: []

  defp passphrase_value({:ok, where, :none}), do: [{"State passphrase", "Kept in #{where}"}]

  defp passphrase_value({:ok, where, {_moved_or_earlier, as}}),
    do: [
      {"State passphrase", "Kept in #{where}"},
      {"Earlier passphrase", "In #{where}, as #{as}"}
    ]

  defp passphrase_value({_not_kept, _why}), do: []

  # The keychain had this passphrase for the name, and ehosctl cannot tell which folder it opens. It
  # can be of the installation that `--force` moved aside, or the only one of a folder that was moved
  # by hand before, so the advice never says to remove it with the moved folder alone. No
  # `--installation` reaches the name it is kept under: the system's tool reads it, and removes it,
  # since nothing else does (ehos-tools#1389, ehos-tools#1451). Said whether or not the copy's
  # passphrase was kept, since only these lines say where it is.
  defp moved_said(%{previous: {:moved, as}}),
    do: kept_apart_said(Ehosctl.StatePassphrase.current().commands(as))

  defp moved_said(%{previous: {:earlier, as}, name: name}),
    do: earlier_said(name, as, Ehosctl.StatePassphrase.current().commands(as))

  defp moved_said(%{previous: :none}), do: []

  defp earlier_said(name, as, commands) do
    said =
      "The keychain had another state passphrase for the name #{name}. ehosctl kept it apart as " <>
        "#{as}. A folder that you moved, or a copy of that installation or a backup of its " <>
        "database, can need it."

    if commands && Output.pastable?(commands.read),
      do: [
        Output.commands(said <> " This prints it:", [commands.read]),
        Output.commands("If nothing needs that passphrase, remove it:", [commands.remove])
      ],
      else: [said <> " If nothing needs that passphrase, remove it."]
  end

  defp kept_apart_said(%{read: read} = commands),
    do: kept_apart_said(commands, Output.pastable?(read))

  defp kept_apart_said(nil), do: kept_apart_said(nil, false)

  # Both commands name the same item, so either both can be pasted or neither can.
  defp kept_apart_said(%{read: read, remove: remove}, true),
    do: [
      Output.commands(
        "If you put the installation that was there back in its place, set " <>
          "EHOS_STATE_PASSPHRASE to the passphrase that was kept apart. It can be of another " <>
          "folder that you moved before. This prints it:",
        [read]
      ),
      Output.commands(
        "If you remove the folder that was moved, and no other folder, copy or backup of its " <>
          "database needs that passphrase, remove the passphrase too:",
        [remove]
      )
    ]

  # A guard: the moved name is a valid installation name with a suffix, so its commands can always
  # be pasted, and a computer with no keychain tool keeps nothing apart. If neither holds, the
  # advice stays without the commands.
  defp kept_apart_said(_commands, false),
    do: [
      "If you put the installation that was there back in its place, set " <>
        "EHOS_STATE_PASSPHRASE to the passphrase that was kept apart. It can be of another " <>
        "folder that you moved before. If you remove the folder that was moved, and no other " <>
        "folder, copy or backup of its database needs that passphrase, remove the passphrase too."
    ]

  defp passphrase_warning(%{kept_passphrase: {:ok, _where, _previous}}), do: []

  # The file has no passphrase to read, so only the person who exported it can give it
  # (ehos-tools#1866).
  defp passphrase_warning(%{kept_passphrase: {:absent, why}, name: name}),
    do: [
      Output.warning(
        why,
        "Ask the person who exported it for the passphrase, and set it as EHOS_STATE_PASSPHRASE " <>
          "for the commands of `ehosctl server`. Put it in your password manager. If the variable " <>
          "is not set, `ehosctl server` uses the passphrase that the keychain has for the name " <>
          "#{name}, if there is one. It can be of another folder."
      )
    ]

  # The person reads the passphrase from the file themself, at their terminal, and keeps it, with
  # the keys that opened it here: those that `--ssh-key` gave, or each `~/.ssh/ehos_<NAME>_admin`,
  # and the age that opened it, which needs neither mise nor the network again.
  defp passphrase_warning(%{kept_passphrase: {_not_kept, why}} = imported) do
    identity = Enum.map_join(imported.identities, &" -i #{Shell.word(&1)}")

    [
      Output.warning(
        "The state passphrase is not kept on this computer.",
        "#{why} Read the passphrase of the copy from the file, and set it as " <>
          "EHOS_STATE_PASSPHRASE for the commands of `ehosctl server`. Put it in your password manager."
      ),
      Output.commands("This prints the manifest of the copy, which holds state_passphrase:", [
        "#{Shell.word(imported.age)} -d#{identity} #{Shell.word(imported.file)} | " <>
          "tar -xzOf - #{InstallationCopy.manifest_name()}"
      ])
      | stale_said(imported)
    ]
  end

  defp stale_said(%{kept_passphrase: {:stale, _why}, name: name}) do
    case Ehosctl.StatePassphrase.current().commands(name) do
      %{remove: remove} ->
        [
          Output.commands(
            "#{Ehosctl.Server.removes_by_name(name)} Remove the earlier passphrase from the name " <>
              "#{name}, so that `ehosctl server` does not read it:",
            [remove]
          )
        ]

      nil ->
        []
    end
  end

  defp stale_said(_imported), do: []

  defp remove_said({:ok, _where, _previous}), do: "Remove the file that you imported:"
  defp remove_said({:absent, _why}), do: "Remove the file that you imported:"

  defp remove_said(_not_kept),
    do: "Once you keep the passphrase, remove the file that you imported:"

  defp kept_value(nil), do: []
  defp kept_value(kept), do: [{"Kept", shown(kept)}]

  # `allow` uses the AWS profile or the clouds.yaml entry that the other administrator recorded,
  # unless it is given another.
  defp account(%{"provider" => "aws"}), do: " --aws-profile PROFILE"
  defp account(%{"provider" => "ovh"}), do: " --os-cloud ENTRY"
  defp account(_place), do: ""

  defp account_said(%{"provider" => "aws"}), do: " PROFILE is your own AWS profile."
  defp account_said(%{"provider" => "ovh"}), do: " ENTRY is your own entry in clouds.yaml."
  defp account_said(_place), do: ""

  @doc """
  What `--json` prints: the installation, whether the file is a recovery kit, where it is, the directory kept aside, who exported it
  and when, and the names under which the keychain keeps passphrases. It holds no secret.
  """
  @spec json(map()) :: map()
  def json(imported),
    do: %{
      "installation" => imported.name,
      "owner" => imported.owner?,
      "recovery_kit" => imported.kit?,
      "directory" => Path.join(imported.home, imported.name),
      "kept" => imported.kept,
      "exported_by" => known(imported.exported_by),
      "exported_at" => known(imported.exported_at),
      "state_passphrase_kept_in" => kept_in(imported.kept_passphrase),
      "kept_state_passphrase_as" => kept_as(imported.previous)
    }

  # The keychain account that keeps the earlier passphrase apart, with `--force` or without, as
  # data: a script finds or removes the item with it (ehos-tools#1455).
  defp kept_as({_moved_or_earlier, as}), do: as
  defp kept_as(:none), do: nil

  defp kept_in({:ok, where, _previous}), do: where
  defp kept_in(_not_kept), do: nil
end
