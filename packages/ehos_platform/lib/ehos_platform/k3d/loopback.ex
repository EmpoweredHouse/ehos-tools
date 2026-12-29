defmodule EhosPlatform.K3d.Loopback do
  @moduledoc """
  Asking this computer's 127.0.0.1 whether a TCP port is taken, as a way out (T-20):
  `EhosPlatform.K3d.Ports` reaches the network only through this behaviour, so its tests say what
  the computer answers. A caller names an implementation in `opts[:loopback]`, and
  `EhosPlatform.K3d.LoopbackImpl`, which opens sockets, is the default.
  """

  @doc """
  Listens on `port` at 127.0.0.1, without taking it from a listener that has it, and stops again:
  `:ok` when it could, else the reason, such as `:eaddrinuse`, or `:eacces` for a port this user
  may not listen on.
  """
  @callback listen(port :: :inet.port_number()) ::
              :ok | {:error, :inet.posix() | :system_limit}

  @doc """
  Connects to `port` at 127.0.0.1 and closes the connection: `:ok` when something answered, else
  the reason, such as `:econnrefused` when nothing listens, or `:timeout`.
  """
  @callback connect(port :: :inet.port_number()) :: :ok | {:error, atom()}
end

defmodule EhosPlatform.K3d.LoopbackImpl do
  @moduledoc "The `EhosPlatform.K3d.Loopback` that opens sockets at 127.0.0.1 with `:gen_tcp`."

  @behaviour EhosPlatform.K3d.Loopback

  @loopback {127, 0, 0, 1}

  # Loopback answers in well under a millisecond; this only bounds a probe that nothing answers.
  @probe_timeout 250

  # `reuseaddr: false`, so a listener on every address, IPv6's included where it takes IPv4's,
  # makes the port taken here too.
  @impl true
  def listen(port) do
    with {:ok, socket} <- :gen_tcp.listen(port, [:inet, ip: @loopback, reuseaddr: false]),
         do: :gen_tcp.close(socket)
  end

  @impl true
  def connect(port) do
    with {:ok, socket} <-
           :gen_tcp.connect(@loopback, port, [:inet, active: false], @probe_timeout),
         do: :gen_tcp.close(socket)
  end
end
