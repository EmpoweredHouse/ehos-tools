defmodule Bench.Clock do
  @moduledoc """
  The time a call to `claude` takes, as a way out, so that a test can say how long it took (T-20).
  `claude -p` reports a `duration_ms` that leaves out its subagents, so a run measures its calls
  itself.
  """

  @doc "Milliseconds of a monotonic clock: only the difference of two readings means anything."
  @callback monotonic_ms() :: integer()
end

defmodule Bench.ClockImpl do
  @moduledoc false
  @behaviour Bench.Clock

  @impl true
  def monotonic_ms, do: System.monotonic_time(:millisecond)
end
