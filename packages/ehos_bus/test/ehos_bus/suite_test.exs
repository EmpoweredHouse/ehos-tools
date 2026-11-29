defmodule EhosBus.SuiteTest do
  # `EhosContract.Bus.Suite` through the adapter, over HTTP, against `EhosBus.TestProxy`, which
  # serves the proxy's interface from memory (eh-os D-206's confirmation). A poll of 1 second and an
  # acknowledgement wait of 300 ms bring a message back within the suite's 5 seconds; with a real
  # proxy they are 30 seconds each, which eh-os's Cluster job runs with.
  use ExUnit.Case, async: false

  use EhosContract.Bus.Suite,
    bus:
      {EhosBus, url: EhosBus.TestProxy.url(EhosBus.SuiteProxy), wait_ms: 1_000, retry_after: 50}
end
