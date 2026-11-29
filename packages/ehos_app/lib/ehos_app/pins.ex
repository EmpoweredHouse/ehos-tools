defmodule EhosApp.Pins do
  @moduledoc """
  The commits of eh-os, ehos-tools and ehos_contract that this version of `ehos_app` gives an
  application, read from `priv/pins.json` when `ehos_app` compiles.

  Each entry names a repository, the path in it, the commit, and the version that commit
  releases. The file is data so that ehos_release reads it without running this code, and refuses
  a release of `ehos_app` whose pins no protected tag names (ehos-tools T-34). The code that uses
  a pin takes it from here, and nowhere else keeps the commit.
  """

  @pins_file Path.expand("../../priv/pins.json", __DIR__)
  @external_resource @pins_file
  @pins @pins_file |> File.read!() |> JSON.decode!()

  @typedoc "One entry of `priv/pins.json`."
  @type pin :: %{repository: String.t(), path: String.t(), ref: String.t(), version: String.t()}

  @doc """
  The pin named `name` in `priv/pins.json`. Raises when there is none, or when it lacks a field,
  so a wrong file fails the compile of the module that asks for it.
  """
  @spec fetch!(String.t()) :: pin()
  def fetch!(name) do
    %{"repository" => repository, "path" => path, "ref" => ref, "version" => version} =
      Map.fetch!(@pins, name)

    %{repository: repository, path: path, ref: ref, version: version}
  end
end
