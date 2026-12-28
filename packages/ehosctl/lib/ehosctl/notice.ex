defmodule Ehosctl.Notice do
  @moduledoc """
  After a command, at most once a day, a line on stderr when a newer `ehosctl` is released, or
  when the installation the command used no longer accepts this one (eh-os D-91, ehos-tools#97).
  On 9 October 2026 two applications were generated with 0.1.1 on the morning 0.2.0 came out,
  and nothing said so.

  After every command, not once a day, it also says that no license is in force, while the
  installation has a license server and no registration waits for its code (T-61). It says so from
  the state it read with `GET /api/v1/license` less than 2 days ago, which it reads again once a
  day and after every `license` command, for the sign-in the command used. Only an administrator
  may read it: a 403 is kept for the sign-in it answered, and nothing is asked again until the next
  sign-in, since EHOS records each refused read. Each sign-in keeps its own state, which a
  403 or a 404 forgets. Saying it from the cache writes nothing.

  At most once a day for each installation, it also says that the installation's Enterprise
  license ends soon or has ended, when an answer the command read carried the header of that
  warning (`Ehosctl.EnterpriseWarning`, eh-os D-247), and names `ehosctl license show` for the
  features. When it said so last is kept as the installation's `enterprise_told_at`.

  It never gets in the way:

    * it stays silent in CI (`CI` set to anything), under `--json`, when stderr is not a
      terminal, when `EHOSCTL_NO_UPDATE_NOTICE` is set, after `versions` and `changelog`,
      which say it themselves, and after a command that was stopped, which must exit soon;
    * it runs after the command has printed, and never changes its output or exit code: any
      error is swallowed;
    * what it knows is kept in `notice.json` in the user's cache directory
      (`:filename.basedir(:user_cache, "ehosctl")`), refreshed at most once a day for each
      source, within two seconds, and written whole or not at all (`Ehosctl.PrivateFile`).
      When it cannot be written, nothing is asked, and only the license is said from what it
      holds. The file is read without trusting it: a part that is not of its shape is dropped
      and asked again;
    * GitHub is asked for `ehosctl`'s newest release, and the installation for `GET /api/v1` and
      `GET /api/v1/license` only with the credential the command left cached: the notice never
      renews a sign-in.

  The cache:

  ```json
  {"version": 1,
   "noticed_at": "2026-10-11T09:00:00Z",
   "ehosctl": {"checked_at": "2026-10-11T09:00:00Z", "newest": "0.2.0"},
   "installations": {"https://ehos.example.com": {"checked_at": "…", "version": "0.5.0",
                     "requires": ">= 0.3.0-dev", "produces": ["ehos.api/v1"],
                     "enterprise_told_at": "2026-10-11T09:00:00Z",
                     "licenses": {"<signed_in_at of a sign-in>": {"checked_at": "…",
                                  "read_at": "…", "state": "unregistered", "server": true,
                                  "pending_until": "…", "forbidden": false}}}}}
  ```
  """

  alias Ehosctl.Acceptance
  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Credentials
  alias Ehosctl.EnterpriseWarning
  alias Ehosctl.GitHub
  alias Ehosctl.HTTP
  alias Ehosctl.PrivateFile

  @day 24 * 3600
  @timeout_ms 2_000
  # T-61: the license warning is said from a state read less than this long ago.
  @license_told_for 2 * @day
  @license_states ~w(unregistered ce ee ee_lapsed)
  @file_name "notice.json"
  @version 1

  # An installation not used for a week is forgotten, so the file does not grow without end.
  @forgotten_after 7 * @day

  @typedoc """
  What the command was: its `command` name, whether it printed JSON (`json?`), whether it was
  stopped (`stopped?`, `Ehosctl.Stop`), and the `installation` it talked to, or `nil`.
  """
  @type context :: %{
          command: atom(),
          json?: boolean(),
          stopped?: boolean(),
          installation: {Config.name(), Config.installation()} | nil
        }

  @doc """
  Prints the notice when one is due, after the command `context` describes. Always `:ok`.

  `opts` may name, for the tests, `:cache_dir`, and what `Ehosctl.GitHub` and `Ehosctl.Credentials`
  take.
  """
  @spec after_command(context(), keyword()) :: :ok
  def after_command(context, opts) do
    env = Ehosctl.SystemEnv.current().all()

    unless silent?(context, env), do: notice(context, opts)
    :ok
  rescue
    _exception -> :ok
  catch
    _kind, _reason -> :ok
  end

  @doc """
  Whether the notice stays silent after the command `context` describes, in `env`.
  """
  @spec silent?(context(), %{String.t() => String.t()}) :: boolean()
  def silent?(context, env) do
    (env["CI"] || "") != "" or Map.has_key?(env, "EHOSCTL_NO_UPDATE_NOTICE") or context.json? or
      context.stopped? or context.command in [:versions, :changelog] or
      not Ehosctl.Terminal.current().error_terminal?()
  end

  defp notice(context, opts) do
    now = Ehosctl.Clock.current().now()
    dir = Keyword.get_lazy(opts, :cache_dir, fn -> :filename.basedir(:user_cache, "ehosctl") end)
    chosen = context.installation

    cache = read(dir)
    stale = stale(cache, context, now)

    # Nothing is asked, and no once-a-day warning said, unless the cache can be written first: a
    # cache directory that cannot keep what was learned would mean asking GitHub, and saying so,
    # after every command.
    pending = enterprise(cache, context, now)

    written? =
      Enum.any?([stale, daily(cache, chosen, now), pending], &(&1 != [])) and
        write(dir, cache) == :ok

    refreshed =
      if written? and stale != [],
        do: refresh(cache, stale, context, now, opts),
        else: cache

    daily = when_written(daily(refreshed, chosen, now), written?)
    enterprise = when_written(pending, written?)

    # T-61: the license warning is said after every command from what is known, writes nothing,
    # and leaves the once-a-day warnings their day.
    Enum.each(
      daily ++ enterprise ++ license_lines(refreshed, context, stale, written?, now),
      &warn/1
    )

    cond do
      daily ++ enterprise != [] -> write(dir, told(refreshed, daily, enterprise, chosen, now))
      written? -> write_if_changed(dir, cache, refreshed)
      true -> :ok
    end
  end

  defp when_written(lines, true = _written?), do: lines
  defp when_written(_lines, false = _written?), do: []

  # The cache once the once-a-day warnings `daily` and `enterprise` are said.
  defp told(cache, daily, enterprise, chosen, now) do
    cache = if daily != [], do: %{cache | noticed_at: now}, else: cache
    if enterprise != [], do: enterprise_told(cache, chosen, now), else: cache
  end

  # eh-os D-247: the warning before the Enterprise license ends, from the header of an answer this
  # command read, at most once a day for each installation. Not after a `license` command, whose
  # `show` prints the warning itself and whose `install` may have just ended it: a later command
  # says it.
  defp enterprise(_cache, %{installation: nil}, _now), do: []

  defp enterprise(cache, %{installation: {name, %{"url" => url}} = chosen} = context, now) do
    with warning when warning != nil <- EnterpriseWarning.take(url),
         false <- context.command == :license,
         false <- recent?(cache.installations[url][:enterprise_told_at], now) do
      [EnterpriseWarning.line(name, warning, Config.command("ehosctl license show", chosen))]
    else
      _none -> []
    end
  end

  defp enterprise_told(cache, {_name, %{"url" => url}}, now) do
    update_in(cache.installations[url], fn entry ->
      Map.put(entry || %{checked_at: now}, :enterprise_told_at, now)
    end)
  end

  defp daily(cache, chosen, now) do
    if due?(cache.noticed_at, now), do: lines(cache, entry(cache, chosen), chosen), else: []
  end

  defp entry(cache, chosen), do: (url = url(chosen)) && cache.installations[url]

  defp url({_name, %{"url" => url}}), do: url
  defp url(nil), do: nil

  # The sources to ask again: each one known for more than a day, and the license of this sign-in
  # also after a `license` command, unless this sign-in may not read it. A sign-in `config.json`
  # does not name is never asked: its 403 could not be kept for it.
  defp stale(cache, %{installation: chosen, command: command}, now) do
    url = url(chosen)
    entry = url && cache.installations[url]
    signed_in_at = signed_in_at(chosen)
    license = entry[:licenses][signed_in_at]

    [
      not checked?(cache.ehosctl, now) && :ehosctl,
      (url != nil and not checked?(entry, now)) && {:installation, url},
      (signed_in_at != nil and license_stale?(license, command, now)) &&
        {:license, url, signed_in_at}
    ]
    |> Enum.filter(& &1)
  end

  # Each sign-in has its own: a 403 is kept for the sign-in it was given to, so a person who may
  # not read the license is asked again only after a new sign-in, since EHOS records each refused
  # read.
  defp license_stale?(nil, _command, _now), do: true
  defp license_stale?(%{forbidden: true}, _command, _now), do: false
  defp license_stale?(_license, :license, _now), do: true
  defp license_stale?(license, _command, now), do: not checked?(license, now)

  defp signed_in_at({_name, %{"sign_in" => %{"signed_in_at" => at}}}) when is_binary(at), do: at
  defp signed_in_at(_chosen), do: nil

  defp due?(nil, _now), do: true
  defp due?(noticed_at, now), do: not recent?(noticed_at, now)

  defp recent?(nil, _now), do: false

  defp recent?(at, now) do
    seconds = DateTime.diff(now, at)
    seconds >= 0 and seconds < @day
  end

  @doc """
  The warnings of the notice from what is known, each its head and its explanation: `ehosctl`'s
  newest release when it is newer than this one, and the installation's `requires` and `produces`
  when they refuse this one.
  """
  @spec lines(map(), map() | nil, {Config.name(), Config.installation()} | nil) ::
          [{String.t(), String.t()}]
  def lines(cache, installation, chosen) do
    own = Ehosctl.version()

    newer =
      case cache.ehosctl do
        %{newest: newest} when is_binary(newest) ->
          if Version.compare(newest, own) == :gt,
            do:
              {"ehosctl #{newest} is released, and this ehosctl is #{own}.",
               "Run `#{Ehosctl.upgrade_command(newest)}`, and `ehosctl changelog ehosctl` to " <>
                 "see what changed."}

        _unknown ->
          nil
      end

    refused =
      with %{produces: produces} <- installation,
           {name, _installation} <- chosen,
           requires = if(installation[:requires], do: %{"ehosctl" => installation[:requires]}),
           described = %{"produces" => produces, "requires" => requires || %{}},
           {:no, why} <- Acceptance.ehosctl(described, own, Ehosctl.Version.accepts()) do
        # The reason names what it is about, "this installation" or "this version of ehosctl",
        # so that it reads after "this ehosctl" and on a row of `ehosctl versions` alike.
        {"#{name} runs EHOS #{installation[:version] || "of a version it did not say"}, which " <>
           "does not accept this ehosctl (#{own}): #{why}.",
         "`ehosctl versions` says whether it accepts the newest release."}
      else
        _accepted -> nil
      end

    Enum.filter([newer, refused], &is_tuple/1)
  end

  defp warn({head, explanation}), do: Ehosctl.Output.warn(head, explanation)

  # T-61: while no license is in force and the installation has a license server, as the console
  # says it, unless a registration waits for its code, which registering again would replace.
  # Not after a `logout`, which ended the sign-in the state was read for, nor from a state due to
  # be read again that could not be, as when the cache cannot be written: after a `license`
  # command, which may have changed it, or once it is a day old.
  defp license_lines(_cache, %{command: :logout}, _stale, _written?, _now), do: []
  defp license_lines(_cache, _context, [_ | _], false, _now), do: []

  defp license_lines(cache, %{installation: chosen}, _stale, _written?, now),
    do: license_lines(cache, chosen, now)

  defp license_lines(_cache, nil, _now), do: []

  # Only from what this sign-in read: another person's sign-in, or none, may not register.
  defp license_lines(cache, {name, %{"url" => url}} = chosen, now) do
    signed_in_at = signed_in_at(chosen)

    with %{state: "unregistered", server: true, read_at: read_at} = license <-
           cache.installations[url][:licenses][signed_in_at],
         true <- told?(read_at, now) and not pending?(license[:pending_until], now) do
      page = String.trim_trailing(url, "/") <> "/installation/license"

      [
        {"No license is in force on #{name}.",
         Ehosctl.Output.mentioned(
           [
             "Run ",
             {:command, Config.command("ehosctl license register", chosen)},
             " to get its Community license, or open #{page}."
           ],
           "Open #{page} to register the installation."
         )}
      ]
    else
      _none -> []
    end
  end

  defp told?(read_at, now) do
    seconds = DateTime.diff(now, read_at)
    seconds >= 0 and seconds < @license_told_for
  end

  defp pending?(nil, _now), do: false
  defp pending?(until, now), do: DateTime.after?(until, now)

  # Each source asked again when what is known of it is older than a day, both at once, and
  # whatever has not answered in two seconds left for another day.
  defp refresh(cache, stale, %{installation: chosen, command: command}, now, opts) do
    opts = Keyword.put(opts, :timeout, @timeout_ms)

    asks =
      Enum.map(stale, fn
        :ehosctl -> {:ehosctl, fn -> newest(opts) end}
        {:installation, _url} = key -> {key, fn -> described(chosen, opts) end}
        {:license, _url, _signed_in_at} = key -> {key, fn -> licensed(chosen, opts) end}
      end)

    tasks = Enum.map(asks, fn {key, ask} -> {key, Task.async(fn -> safely(ask) end)} end)
    answers = Task.yield_many(Enum.map(tasks, &elem(&1, 1)), @timeout_ms)

    tasks
    |> Enum.zip(answers)
    |> Enum.reduce(cache, fn {{key, task}, {task, answer}}, cache ->
      answer =
        case answer do
          {:ok, answer} ->
            answer

          _none ->
            Task.shutdown(task, :brutal_kill)
            :unknown
        end

      put(cache, key, after_license(key, answer, command), now)
    end)
    |> forget_old(now)
  end

  # After a `license` command, a state that cannot be read again may be one the command changed,
  # such as by a registration: it is forgotten, not said.
  defp after_license({:license, _url, _signed_in_at}, :unknown, :license), do: :absent
  defp after_license(_key, answer, _command), do: answer

  defp safely(ask) do
    ask.()
  rescue
    _exception -> :unknown
  catch
    _kind, _reason -> :unknown
  end

  defp checked?(%{checked_at: at}, now), do: recent?(at, now)
  defp checked?(_entry, _now), do: false

  defp newest(opts) do
    case GitHub.releases("ehosctl", opts) do
      {:ok, [newest | _]} -> {:newest, newest.version}
      {:ok, []} -> {:newest, nil}
      {:error, _kind, _message} -> :unknown
    end
  end

  # Only with a credential already cached: a renewal could prompt or take the lock.
  defp described({_name, %{"url" => url}} = chosen, opts) do
    with token when is_binary(token) <- Credentials.cached_credential(chosen, opts),
         {:ok, %{status: 200, body: body}} <-
           HTTP.current().request(:get, url <> "/api/v1", token, nil, opts),
         {:ok, described} <- Api.described(body) do
      {:described, described}
    else
      _unknown -> :unknown
    end
  end

  # Only with a credential already cached, as `described/2`. Its answer is the state, or that this
  # sign-in may not read it (403), or that this EHOS has no license (404).
  defp licensed({_name, %{"url" => url}} = chosen, opts) do
    with token when is_binary(token) <- Credentials.cached_credential(chosen, opts),
         {:ok, %{status: status, body: body}} <-
           HTTP.current().request(:get, url <> "/api/v1/license", token, nil, opts) do
      license_read(status, body)
    else
      _unknown -> :unknown
    end
  end

  defp license_read(200, %{"state" => state} = body) when state in @license_states do
    {:license,
     Map.reject(
       %{
         state: state,
         server: is_binary(body["server"]),
         pending_until: pending_until(body["registration"])
       },
       &is_nil(elem(&1, 1))
     )}
  end

  defp license_read(403, _body), do: :forbidden
  defp license_read(404, _body), do: :absent
  defp license_read(_status, _body), do: :unknown

  defp pending_until(%{"state" => "pending", "expires_at" => at}), do: moment(at)
  defp pending_until(_registration), do: nil

  # What was not learned keeps what was known, and is asked again a day later.
  defp put(cache, :ehosctl, answer, now) do
    newest =
      case answer do
        {:newest, newest} -> newest
        :unknown -> cache.ehosctl[:newest]
      end

    %{cache | ehosctl: %{checked_at: now, newest: newest}}
  end

  defp put(cache, {:installation, url}, answer, now) do
    entry =
      case answer do
        {:described, described} ->
          (cache.installations[url] || %{})
          |> Map.take([:licenses, :enterprise_told_at])
          |> Map.merge(%{
            checked_at: now,
            version: described["version"],
            requires: described["requires"]["ehosctl"],
            produces: described["produces"]
          })

        :unknown ->
          Map.put(cache.installations[url] || %{}, :checked_at, now)
      end

    put_in(cache.installations[url], entry)
  end

  # A 403 or a 404 forgets the state; a state that could not be read is kept, and said for 2 days
  # from when it was read.
  defp put(cache, {:license, url, signed_in_at}, answer, now) do
    license =
      case answer do
        {:license, read} ->
          Map.merge(read, %{checked_at: now, read_at: now})

        :forbidden ->
          %{checked_at: now, forbidden: true}

        :absent ->
          %{checked_at: now}

        :unknown ->
          Map.put(cache.installations[url][:licenses][signed_in_at] || %{}, :checked_at, now)
      end

    update_in(cache.installations[url], fn entry ->
      entry = entry || %{checked_at: now}
      Map.put(entry, :licenses, Map.put(entry[:licenses] || %{}, signed_in_at, license))
    end)
  end

  # An installation, or a sign-in's license, not used for a week is forgotten, so the file does not
  # grow without end.
  defp forget_old(cache, now) do
    kept =
      for {url, %{checked_at: at} = entry} <- cache.installations,
          used?(at, now),
          into: %{},
          do: {url, forget_old_licenses(entry, now)}

    %{cache | installations: kept}
  end

  defp forget_old_licenses(%{licenses: licenses} = entry, now) do
    kept =
      for {at, license} <- licenses, used?(license.checked_at, now), into: %{}, do: {at, license}

    if kept == %{}, do: Map.delete(entry, :licenses), else: %{entry | licenses: kept}
  end

  defp forget_old_licenses(entry, _now), do: entry

  defp used?(at, now), do: DateTime.diff(now, at) < @forgotten_after

  defp empty, do: %{noticed_at: nil, ehosctl: nil, installations: %{}}

  @doc """
  The cache in `dir`, every part of it checked: a part of another shape is dropped, and a file
  that is not the cache at all is read as empty.
  """
  @spec read(Path.t()) :: map()
  def read(dir) do
    path = Path.join(dir, @file_name)

    with {:ok, %{type: :regular, size: size}} when size < 1_048_576 <- File.lstat(path),
         {:ok, contents} <- File.read(path),
         {:ok, %{"version" => @version} = cache} <- JSON.decode(contents) do
      %{
        noticed_at: moment(cache["noticed_at"]),
        ehosctl: ehosctl_entry(cache["ehosctl"]),
        installations:
          case cache["installations"] do
            %{} = installations ->
              for {url, entry} <- installations,
                  is_binary(url),
                  entry = installation_entry(entry),
                  entry != nil,
                  into: %{},
                  do: {url, entry}

            _other ->
              %{}
          end
      }
    else
      _other -> empty()
    end
  end

  defp ehosctl_entry(%{"checked_at" => at} = entry) do
    with %DateTime{} = at <- moment(at),
         newest when is_nil(newest) or is_binary(newest) <- entry["newest"],
         true <- is_nil(newest) or match?({:ok, _}, Version.parse(newest)) do
      %{checked_at: at, newest: newest}
    else
      _other -> nil
    end
  end

  defp ehosctl_entry(_entry), do: nil

  defp installation_entry(%{"checked_at" => at} = entry) do
    with %DateTime{} = at <- moment(at) do
      version = entry["version"]
      requires = entry["requires"]
      produces = entry["produces"]

      if (is_nil(version) or printable?(version)) and (is_nil(requires) or printable?(requires)) and
           (is_nil(produces) or (is_list(produces) and Enum.all?(produces, &printable?/1))) do
        %{
          checked_at: at,
          version: version,
          requires: requires,
          produces: produces,
          licenses: licenses_entry(entry["licenses"]),
          enterprise_told_at: moment(entry["enterprise_told_at"])
        }
        |> Map.reject(&is_nil(elem(&1, 1)))
      end
    end
  end

  defp installation_entry(_entry), do: nil

  defp licenses_entry(%{} = licenses) do
    kept =
      for {at, license} <- licenses,
          printable?(at),
          license = license_entry(license),
          license != nil,
          into: %{},
          do: {at, license}

    if kept != %{}, do: kept
  end

  defp licenses_entry(_licenses), do: nil

  defp license_entry(%{"checked_at" => at} = license) do
    with %DateTime{} = at <- moment(at) do
      %{
        checked_at: at,
        read_at: moment(license["read_at"]),
        state: if(license["state"] in @license_states, do: license["state"]),
        server: if(is_boolean(license["server"]), do: license["server"]),
        pending_until: moment(license["pending_until"]),
        forbidden: if(license["forbidden"] == true, do: true)
      }
      |> Map.reject(&is_nil(elem(&1, 1)))
    end
  end

  defp license_entry(_license), do: nil

  defp printable?(text), do: is_binary(text) and Ehosctl.Output.printable?(text)

  defp moment(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _offset} -> at
      _error -> nil
    end
  end

  defp moment(_value), do: nil

  defp write_if_changed(_dir, cache, cache), do: :ok
  defp write_if_changed(dir, _cache, refreshed), do: write(dir, refreshed)

  defp write(dir, cache) do
    contents = %{
      "version" => @version,
      "noticed_at" => cache.noticed_at && DateTime.to_iso8601(cache.noticed_at),
      "ehosctl" =>
        cache.ehosctl &&
          %{
            "checked_at" => DateTime.to_iso8601(cache.ehosctl.checked_at),
            "newest" => cache.ehosctl.newest
          },
      "installations" =>
        Map.new(cache.installations, fn {url, entry} -> {url, json_entry(entry)} end)
    }

    with :ok <- PrivateFile.make_dir(dir),
         do: PrivateFile.write(Path.join(dir, @file_name), JSON.encode!(contents))
  end

  defp json_entry(entry),
    do: Map.new(entry, fn {key, value} -> {to_string(key), json_value(value)} end)

  defp json_value(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp json_value(%{} = map), do: json_entry(map)
  defp json_value(value), do: value
end
