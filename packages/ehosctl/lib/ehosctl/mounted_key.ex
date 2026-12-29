defmodule Ehosctl.MountedKey do
  @moduledoc """
  The key that OpenBao's pod holds as a file on the server, for `ehosctl server restore-keys`
  (T-66). When OpenBao's Secret was deleted, that file can be the last copy of the key, and a new
  Secret writes over it.

  The kubelet keeps the file in memory (tmpfs), under a directory that only root reads, so both
  scripts here run with `sudo` over SSH, as the installation administrator. The key never leaves the
  server: `hashes/1` brings back its SHA-256, and `keep/3` has the server's own `kubectl` put the
  file in a Secret.
  """

  alias EhosPlatform.Server

  # A connection of its own: one that an SSH control master of the operator holds can hang with no
  # limit (eh-os#291), and `keep/3` runs while the installation's Lease stops every other command.
  @own_connection [fresh: true]

  # Fixed scripts. sh has no pipefail, so each step's status is read on its own, and the last line
  # says that the script came to its end.
  @hashes_script ~S"""
  sudo -n true || exit 3
  uids=$(sudo -n k3s kubectl get pods --request-timeout=30s -n ehos-system -l app.kubernetes.io/name=ehos,app.kubernetes.io/component=openbao -o 'jsonpath={range .items[*]}{.metadata.uid}{"\n"}{end}') || exit 4
  for uid in $uids; do
    dir="/var/lib/kubelet/pods/$uid/volumes/kubernetes.io~secret/seal"
    for field in current previous; do
      sudo -n test -f "$dir/$field" || continue
      sum=$(sudo -n sha256sum "$dir/$field") || exit 5
      echo "mounted $uid $field ${sum%% *}"
    done
  done
  echo "mounted end"
  """

  # The pod's uid and the name of the new Secret come on standard input.
  @keep_script ~S"""
  read -r uid name || exit 3
  dir="/var/lib/kubelet/pods/$uid/volumes/kubernetes.io~secret/seal"
  set -- "--from-file=current=$dir/current"
  if sudo -n test -f "$dir/previous"; then set -- "$@" "--from-file=previous=$dir/previous"; fi
  sudo -n k3s kubectl create secret generic "$name" -n ehos-system --request-timeout=30s --field-manager=ehosctl-restore-keys "$@" >/dev/null 2>&1
  """

  @typedoc "The files of one pod: its uid, and the SHA-256 of each field that is mounted."
  @type t :: %{uid: String.t(), hashes: %{String.t() => String.t()}}

  @doc """
  The key that each pod of OpenBao has mounted, as hashes, or an error when the server does not say.
  `opts` are what `EhosPlatform.Server.connect/1` takes.
  """
  @spec hashes(keyword()) :: {:ok, [t()]} | {:error, :unread}
  def hashes(opts) do
    with {:ok, server, address} <- Server.connect(opts),
         {output, 0} <- Server.on_server(server, address, @hashes_script, @own_connection),
         true <- output =~ ~r/^mounted end$/m do
      {:ok, mounted(output)}
    else
      _unread -> {:error, :unread}
    end
  end

  defp mounted(output) do
    ~r/^mounted ([0-9a-f-]{36}) (current|previous) ([0-9a-f]{64})$/m
    |> Regex.scan(output, capture: :all_but_first)
    |> Enum.group_by(&hd/1, fn [_uid, field, hash] -> {field, hash} end)
    |> Enum.map(fn {uid, fields} -> %{uid: uid, hashes: Map.new(fields)} end)
  end

  @doc """
  Puts the files of the pod `uid` in the Secret `name`, on the server. It returns `:ok` also when
  that failed, as when the Secret is there: the caller reads the Secret back
  (`Ehosctl.KeySecret.holds/3`), which alone says that the key is kept.
  """
  @spec keep(keyword(), String.t(), String.t()) :: :ok
  def keep(opts, uid, name) do
    with {:ok, server, address} <- Server.connect(opts),
         do:
           Server.on_server(
             server,
             address,
             @keep_script,
             [input: "#{uid} #{name}\n"] ++ @own_connection
           )

    :ok
  end
end
