defmodule Ehosctl.ServerBackup do
  @moduledoc """
  `ehosctl server backup [--installation NAME] [--to KEY…]`: writes an encrypted copy of EHOS's
  own database to `~/.ehos/<name>/backups`, and a JSON file beside it that says what the copy is
  (T-65). Plain `age` opens the copy and `pg_restore` loads it, with no `ehosctl`.

  The dump is made in a pod of the installation (`Ehosctl.BackupPod`) and goes through
  `kubectl exec` into `age` on this computer, never to a disk in plain text. The copy takes its
  name only once it is known whole: the pod's SHA-256 of the dump is that of the bytes that
  arrived, and, with the state passphrase, that of the finished copy opened again. With `--to`,
  `ehosctl` has no private key, so it says that it did not read the copy back.

  Without `--to`, the copy opens with the state passphrase. That passphrase must open the
  installation's state first (`Ehosctl.ServerState`): a mistyped one would make a copy that
  nobody can open.

  It runs under `ehosctl server`, on the platform plane, and holds the installation's Lease
  (`Ehosctl.InstallLease`), so no install changes the database under it. A migration or an image
  of EHOS that changed all the same fails the command. A stop of `ehosctl` (`Ehosctl.Stop`) ends the
  dump, removes the pod and frees the Lease, so it does not keep an upgrade waiting.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Age
  alias Ehosctl.BackupPod
  alias Ehosctl.Failure
  alias Ehosctl.Install
  alias Ehosctl.InstallLease
  alias Ehosctl.Output
  alias Ehosctl.PrivateFile
  alias Ehosctl.Refusal
  alias Ehosctl.Runner
  alias Ehosctl.Stop
  alias EhosPlatform.Server.AuthorizedKeys

  # The format of the JSON file.
  @format 1

  # The longest wait for the next bytes: pg_dump gives none while it waits for a lock.
  @idle 300_000
  # A run knows that it lost the Lease 30 seconds before another can take it.
  @lease_asked_every 5_000

  @no_copy "ehosctl made no backup."

  @impl Ehosctl.Command
  def name, do: :backup

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Write an encrypted copy of EHOS's database to this computer."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Write an encrypted copy of EHOS's own database to ~/.ehos/<NAME>/backups, and check " <>
          "that it arrived whole. The state passphrase opens it, or the SSH keys of --to. The " <>
          "copy does not hold the databases of the applications. It needs the tunnel " <>
          "(ehosctl server tunnel).",
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          help:
            "The installation to copy. By default EHOSCTL_INSTALLATION, else the current " <>
              "installation, else the only server on this computer, else trial."
        ],
        to: [
          long: "--to",
          value_name: "KEY",
          multiple: true,
          help:
            "Encrypt to this ssh-ed25519 public key, a .pub file or its line, instead of the " <>
              "state passphrase. Give it again for each person who may open the copy."
        ]
      ],
      flags: Output.json_flag()
    ]

  @doc "Copies the database of the installation `--installation` names. `opts` are `Ehosctl.Install`'s."
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    # First: a launcher that ended before it is not seen (`Ehosctl.Stop`), and OpenTofu or mise can
    # work for a while before the Lease is taken.
    :ok = Stop.current().arm()
    parsed |> backup(opts) |> ended(parsed.flags[:json] == true)
  end

  defp backup(parsed, opts) do
    with {:ok, keys} <- Age.recipients(parsed.options.to),
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, sealed} <- sealed(keys, name, parsed, opts),
         {:ok, age} <- Age.executable("encrypt the copy"),
         {:ok, dir} <- directory(name, opts),
         :ok <- not_stopped() do
      copy = %{
        name: name,
        dir: dir,
        sealed: sealed,
        age: age,
        platform: Install.platform_options(name, opts)
      }

      InstallLease.held(name, opts, &copied(copy, &1, opts))
    end
  end

  # A stop also fails the step it interrupts, so it is what the command says. One that came once
  # the copy was finished changes nothing: the copy is there.
  defp ended({:ok, _output} = finished, _json?), do: finished

  defp ended(result, json?) do
    if result == Output.stopped() or Stop.stopped?() do
      Output.aside(Output.outcome(:failed, "ehosctl was stopped, and made no backup."), json?)
      Output.stopped()
    else
      result
    end
  end

  defp not_stopped, do: if(Stop.stopped?(), do: Output.stopped(), else: :ok)

  defp sealed([_ | _] = keys, _name, _parsed, _opts), do: {:ok, {:to, keys}}

  defp sealed([], name, parsed, opts) do
    passphrase = Ehosctl.Server.passphrase(name, opts)

    with :ok <- given(passphrase),
         :ok <- opens(name, parsed, Keyword.put(opts, :passphrase, passphrase)),
         do: {:ok, {:passphrase, passphrase}}
  end

  defp given(passphrase) do
    if EhosPlatform.Server.valid_passphrase?(passphrase),
      do: :ok,
      else:
        {:error, :failed,
         Failure.new(@no_copy,
           reason:
             "The copy is encrypted with the state passphrase of this installation, and " <>
               "EHOS_STATE_PASSPHRASE does not hold one of at least 16 characters.",
           advice: "Set EHOS_STATE_PASSPHRASE. " <> to_a_key()
         )}
  end

  defp opens(name, parsed, opts) do
    with {:error, kind, message} <-
           Ehosctl.ServerState.current().check(name, parsed, opts) do
      %{reason: reason, advice: advice} = refusal = failure(message)

      {:error, kind,
       %{
         refusal
         | said: @no_copy,
           reason:
             sentences([
               "ehosctl could not check that the state passphrase opens the state of #{name}.",
               refusal.said,
               reason
             ]),
           advice: advice || to_a_key()
       }}
    end
  end

  defp to_a_key,
    do: "To encrypt the copy to an SSH key instead, give the public key with --to."

  defp failure(%Failure{} = failure), do: failure
  defp failure(said), do: Failure.new(said)

  # `EhosPlatform.Server`'s messages end with no full stop.
  defp sentences(parts) do
    parts
    |> Enum.reject(&is_nil/1)
    |> Enum.map_join(" ", &if(String.ends_with?(&1, [".", "!", "?"]), do: &1, else: &1 <> "."))
  end

  defp directory(name, opts) do
    dir = Path.join([Ehosctl.Server.home(opts), name, "backups"])

    case PrivateFile.make_dir(dir, private: true) do
      :ok ->
        {:ok, dir}

      {:error, :shared} ->
        {:error, :failed,
         Failure.new(@no_copy,
           reason: "Other users of this computer can open #{dir}.",
           advice: "Make the folder yours alone, with mode 0700, then run the command again."
         )}

      {:error, reason} ->
        {:error, :failed, "ehosctl cannot make #{dir}: #{:file.format_error(reason)}."}
    end
  end

  # Under the Lease: what runs is read here, so that nothing changes it before the dump.
  defp copied(copy, lease, opts) do
    with :ok <- copy.dir |> partial() |> partial_removed(lease),
         {:ok, installed} <- Install.what_runs(copy.name, opts),
         :ok <- not_stopped(),
         {:ok, ehos} <- BackupPod.own_database(copy.platform),
         {:ok, postgresql} <- BackupPod.image(copy.platform),
         {:ok, copy} <- copy |> named(installed, ehos, postgresql) |> fresh(),
         do: written(copy, installed, lease)
  end

  # The name has the time to the second, which a clock that was set back repeats: an earlier copy
  # is never replaced.
  # sobelow_skip ["Traversal.FileModule"]
  defp fresh(copy) do
    case Enum.find([copy.file, copy.about], &File.exists?/1) do
      nil ->
        {:ok, copy}

      earlier ->
        {:error, :failed,
         Failure.new(@no_copy,
           reason: "#{earlier} is there already, and ehosctl replaces no earlier copy.",
           advice:
             "Make sure that the clock of this computer is right, then run the command again."
         )}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp written(copy, installed, lease) do
    with {:ok, dumped} <-
           BackupPod.with_pod(
             copy.platform,
             copy.postgresql,
             fn -> held(lease) end,
             &dumped(copy, lease, &1)
           ),
         copy = Map.merge(copy, dumped),
         :ok <- read_back(copy),
         :ok <- not_stopped(),
         {:ok, copy} <- published(copy) do
      warnings = unsettled(installed.last, copy.name) ++ lost(InstallLease.confirm(lease))
      {:ok, %{text: text(copy), json: json(copy, warnings), warnings: warnings}}
    end
  after
    File.rm(copy.part)
  end

  # What `Ehosctl.BackupPod` asks before it goes on. The process that gives the signs of life asks
  # too: no stop comes to that one, and it ends with this one.
  # `check/1` first: it says no 30 seconds before the Lease expires, so no sign is given from then on.
  defp held(lease) do
    with :ok <- not_stopped(), :ok <- kept(lease), do: InstallLease.confirm(lease)
  end

  defp kept(lease),
    do: with({:error, said} <- InstallLease.check(lease), do: {:error, :failed, said})

  # Not `Path.wildcard/1`, which reads a bracket in the path of the home folder as a pattern.
  # sobelow_skip ["Traversal.FileModule"]
  defp partial(dir) do
    case File.ls(dir) do
      {:ok, files} ->
        for file <- files,
            file =~ ~r/\Aehos-.*\.age(\.[0-9a-f]+)?\.part\z/,
            do: Path.join(dir, file)

      {:error, _reason} ->
        []
    end
  end

  defp partial_removed([], _lease), do: :ok

  # Listed first, then the Lease is confirmed: a run that lost it never holds it again, so a yes
  # says that no later backup had started when the files were listed, and none of them is its own.
  # sobelow_skip ["Traversal.FileModule"]
  defp partial_removed(files, lease) do
    with :ok <- InstallLease.confirm(lease), do: Enum.each(files, &File.rm/1)
  end

  defp named(copy, installed, ehos, postgresql) do
    version = version(installed, ehos)
    made_at = Ehosctl.Clock.current().now()
    time = made_at |> DateTime.truncate(:second) |> DateTime.to_iso8601(:basic)
    file = Path.join(copy.dir, "ehos-#{copy.name}-#{version || "unknown"}-#{time}.age")

    Map.merge(copy, %{
      version: version,
      made_at: made_at,
      file: file,
      part: "#{file}.#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}.part",
      about: Path.rootname(file) <> ".json",
      ehos: ehos,
      recorded_digest: installed.digest,
      postgresql: postgresql
    })
  end

  # The version Helm recorded, when the image it recorded is the one that runs: after an upgrade
  # that stopped, another EHOS may have changed the database. It becomes part of a file's name.
  defp version(%{running: %{"version" => version}, digest: digest}, ehos)
       when is_binary(digest) and is_binary(version) do
    if String.ends_with?(ehos, "@" <> digest) and version =~ ~r/\A\d+\.\d+\.\d+[0-9A-Za-z.-]*\z/,
      do: version
  end

  defp version(_installed, _ehos), do: nil

  defp dumped(copy, lease, job) do
    with {:ok, migration} <- BackupPod.migration(copy.platform, job),
         {:ok, dump} <- BackupPod.dump(copy.platform, job),
         :ok <- Output.progress("Copying EHOS's database to this computer"),
         {sink, env} = sealing(copy),
         :ok <- not_stopped(),
         :ok <- kept(lease),
         {:ok, sum} <- dump |> Runner.current().piped(sink, env, under(lease)) |> whole(),
         {:ok, migration_after} <- BackupPod.migration(copy.platform, job),
         {:ok, ehos_after} <- BackupPod.own_database(copy.platform),
         :ok <- unchanged({migration, copy.ehos}, {migration_after, ehos_after}),
         do: {:ok, %{migration: migration, dump_sha256: sum}}
  end

  # The dump ends once this run knows that it lost the Lease, before another run can take it.
  defp under(lease),
    do: [idle: @idle, while: {fn -> InstallLease.check(lease) == :ok end, @lease_asked_every}]

  # A key's line is no secret, so it may be an argument. The passphrase is only in the
  # environment of `age`.
  defp sealing(%{sealed: {:to, keys}} = copy) do
    recipients = Enum.flat_map(keys, fn {type, blob} -> ["-r", "#{type} #{blob}"] end)
    {[copy.age, "-e", "-o", copy.part] ++ recipients, []}
  end

  defp sealing(%{sealed: {:passphrase, passphrase}} = copy),
    do:
      {Age.with_passphrase(copy.age, ["-e", "-o", copy.part], path()),
       [{"AGE_PASSPHRASE", passphrase}]}

  defp path, do: Ehosctl.SystemEnv.current().all()["PATH"] || "/usr/bin:/bin"

  # A sink that fails ends the source too, or leaves it to wait until the time limit, so the sink
  # is asked first. One that the limit stopped has no status.
  defp whole(%{sink: {status, printed}}) when is_integer(status) and status != 0,
    do: stopped("age stopped with status #{status}.", [{"age", printed}])

  defp whole(%{cut: :while}),
    do:
      stopped(
        "This run lost the installation's Lease: it could not renew it in time, and another " <>
          "ehosctl command may run now.",
        []
      )

  defp whole(%{sha256: nil, source: {_status, printed}}),
    do:
      stopped(
        "No data of EHOS's database arrived for #{div(@idle, 60_000)} minutes.",
        [{"kubectl", said(printed)}]
      )

  # With no status, nothing says that `age` wrote the file to its end.
  defp whole(%{sink: {nil, printed}}),
    do: stopped("age did not say that it finished the copy.", [{"age", printed}])

  defp whole(%{source: {status, printed}}) when status != 0,
    do:
      stopped("The dump of EHOS's database stopped before its end.", [{"kubectl", said(printed)}])

  defp whole(%{copier: {status, printed}}) when status != 0,
    do: stopped("tee stopped with status #{status}.", [{"tee", printed}])

  defp whole(%{sha256: sha256, source: {0, printed}}) do
    if BackupPod.sum(printed) == {:ok, sha256},
      do: {:ok, sha256},
      else: stopped("What arrived is not what the pod sent.", [])
  end

  defp stopped(reason, tool_output),
    do:
      {:error, :failed,
       Failure.new(@no_copy,
         reason: reason,
         tool_output: Enum.reject(tool_output, fn {_tool, printed} -> printed == "" end),
         advice: "ehosctl removed the partial copy. Run the command again."
       )}

  # Without the pod's own line, which tells a person nothing.
  defp said(printed), do: Regex.replace(~r/^ehos-sha256 .*\n?/m, printed, "")

  defp unchanged(same, same), do: :ok

  defp unchanged(_before, _after),
    do:
      {:error, :failed,
       Failure.new(@no_copy,
         reason: "Another EHOS started, or it changed the database, while ehosctl copied it.",
         advice: "Wait until the change to EHOS ends, then run the command again."
       )}

  # The finished file, opened with the passphrase: what a restore will read.
  defp read_back(%{sealed: {:to, _keys}}), do: :ok

  defp read_back(%{sealed: {:passphrase, passphrase}} = copy) do
    :ok = Output.progress("Checking that the state passphrase opens the copy")

    opened =
      Runner.current().piped(
        Age.with_passphrase(copy.age, ["-d", copy.part], path()),
        ["cat"],
        [],
        idle: @idle,
        source_env: [{"AGE_PASSPHRASE", passphrase}]
      )

    case opened do
      %{source: {0, _printed}, copier: {0, _}, sink: {0, _}, sha256: sha256}
      when sha256 == copy.dump_sha256 ->
        :ok

      %{source: {_status, printed}} ->
        stopped("The finished copy does not open to what the pod sent.", [{"age", printed}])
    end
  end

  # The JSON last: with it there, the copy is there too.
  # sobelow_skip ["Traversal.FileModule"]
  defp published(copy) do
    with {:ok, sha256} <- file_sha256(copy.part),
         :ok <- not_stopped(),
         :ok <- File.rename(copy.part, copy.file),
         copy = Map.put(copy, :sha256, sha256),
         :ok <- described(copy) do
      {:ok, copy}
    else
      {:error, reason} ->
        {:error, :failed,
         "ehosctl cannot write the backup in #{copy.dir}: #{:file.format_error(reason)}."}

      stopped ->
        stopped
    end
  end

  # A copy with no JSON beside it would look like one of a command that succeeded.
  # sobelow_skip ["Traversal.FileModule"]
  defp described(copy) do
    with {:error, reason} <-
           PrivateFile.write(copy.about, Output.pretty_json(about(copy)) <> "\n") do
      File.rm(copy.file)
      {:error, reason}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp file_sha256(path) do
    with {:ok, _stat} <- File.stat(path) do
      {:ok,
       path
       |> File.stream!(65_536)
       |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
       |> :crypto.hash_final()
       |> Base.encode16(case: :lower)}
    end
  end

  @doc """
  What the JSON file beside a copy holds: the installation, the EHOS that wrote the database, its
  last migration, the image of PostgreSQL, the SHA-256 of the copy and of the dump in it, and what
  opens it. No secret, and nothing of the database's content.
  """
  @spec about(map()) :: map()
  def about(copy),
    do: %{
      "format" => @format,
      "installation" => copy.name,
      "made_at" => DateTime.to_iso8601(copy.made_at),
      "file" => Path.basename(copy.file),
      "sha256" => copy.sha256,
      "dump_sha256" => copy.dump_sha256,
      "opened_by" => opened_by_json(copy.sealed),
      "ehos" => %{
        "version" => copy.version,
        "image" => copy.ehos,
        "recorded_digest" => copy.recorded_digest,
        "migration" => copy.migration
      },
      "postgresql_image" => copy.postgresql,
      "ehosctl" => Ehosctl.version()
    }

  defp opened_by_json({:passphrase, _passphrase}), do: "state_passphrase"

  defp opened_by_json({:to, keys}),
    do:
      Enum.map(keys, &%{"type" => "ssh-ed25519", "fingerprint" => AuthorizedKeys.fingerprint(&1)})

  defp json(copy, warnings),
    do:
      Map.merge(about(copy), %{
        "path" => copy.file,
        "about_path" => copy.about,
        "read_back" => match?({:passphrase, _passphrase}, copy.sealed),
        "warnings" => Output.warnings_json(warnings)
      })

  defp text(copy),
    do:
      Output.lines([
        Output.outcome(:done, "ehosctl wrote a backup of EHOS's database of #{copy.name}."),
        Output.values([
          {"Copy", copy.file},
          {"About it", copy.about},
          {"EHOS", copy.version || "unknown"},
          {"Opened by", opened_by(copy.sealed)}
        ]),
        "",
        checked(copy.sealed),
        "",
        "Move both files to another place than this computer. " <> keep(copy.sealed)
      ])

  defp opened_by({:passphrase, _passphrase}), do: "The state passphrase"

  defp opened_by({:to, keys}),
    do: Enum.map_join(keys, "\n", &"#{AuthorizedKeys.fingerprint(&1)} (ssh-ed25519)")

  defp checked({:passphrase, _passphrase}),
    do: "ehosctl opened the finished copy, and it holds all that the database sent."

  defp checked({:to, _keys}),
    do:
      "All that the database sent arrived. ehosctl did not read the finished copy back, " <>
        "because only the private key opens it. Open it once with that key."

  defp keep({:passphrase, _passphrase}),
    do:
      "Keep the state passphrase as long as you keep the copy: without it, nobody can open " <>
        "the copy."

  defp keep({:to, _keys}),
    do: "Keep the private key as long as you keep the copy: without it, nobody can open the copy."

  defp unsettled(%{status: status, revision: revision}, name)
       when status not in ["deployed", "superseded"],
       do: [
         {"The last change to EHOS on #{name}, revision #{revision} of Helm, is " <>
            "#{Refusal.shown(status)}.", "The copy holds the database as it is now."}
       ]

  defp unsettled(_settled, _name), do: []

  defp lost(:ok), do: []

  # Lost, or the cluster gave no answer: the copy was checked, so neither takes it away.
  defp lost({:error, _kind, _message}),
    do: [
      {"ehosctl could not confirm that it held the installation's Lease until the end, so " <>
         "another ehosctl command may have run.",
       "The version of EHOS and its last migration were the same before and after the copy, so " <>
         "ehosctl keeps it."}
    ]
end
