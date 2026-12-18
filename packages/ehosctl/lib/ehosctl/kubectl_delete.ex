defmodule Ehosctl.KubectlDelete do
  @moduledoc """
  The `kubectl` command a person runs to delete an object only while it is still the one ehosctl
  read (T-58): a raw delete whose `DeleteOptions` name the object's uid and version as
  preconditions, given on standard input. Kubernetes refuses it with a conflict once the object
  changed since, so a Lease another run renewed, or a Secret another command wrote, is kept.
  """

  alias EhosPlatform.Shell

  @doc """
  The command: `kubectl` with `kubectl_options`, already quoted, deleting the object at the API
  `path` only while it matches `preconditions`, a map with `"uid"`, `"resourceVersion"` or both.

      iex> Ehosctl.KubectlDelete.command("kubectl --context ehos-acme",
      ...>   "/apis/coordination.k8s.io/v1/namespaces/ehos-system/leases/ehosctl-install",
      ...>   %{"resourceVersion" => "3"})
      "printf '%s' '{\\"apiVersion\\":\\"v1\\",\\"kind\\":\\"DeleteOptions\\"," <>
        "\\"preconditions\\":{\\"resourceVersion\\":\\"3\\"}}' | kubectl --context ehos-acme " <>
        "delete --raw /apis/coordination.k8s.io/v1/namespaces/ehos-system/leases/ehosctl-install -f -"
  """
  @spec command(String.t(), String.t(), %{String.t() => String.t()}) :: String.t()
  def command(kubectl_options, path, preconditions) do
    options =
      Jason.encode!(%{
        "apiVersion" => "v1",
        "kind" => "DeleteOptions",
        "preconditions" => preconditions
      })

    "printf '%s' #{Shell.word(options)} | #{kubectl_options} delete --raw #{Shell.word(path)} -f -"
  end
end
