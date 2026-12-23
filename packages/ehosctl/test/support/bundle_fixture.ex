defmodule Ehosctl.BundleFixture do
  @moduledoc """
  A bundle written as `mix ehos_contract.bundle --output-dir` writes one (eh-os `docs/bundle.md`),
  for the tests of what reads one, and the parts of a multipart body as EHOS reads them.
  """

  @doc """
  Writes `manifest` and `graphs`, each `{name, bytes}` under `graph/`, into `dir`, with the
  `bundle.json` that names them; returns the index's bytes. With `assistant`, the bytes of an
  assistant document, the bundle is `ehos.bundle/v3` and holds it as `ehos.assistant.json`; with
  `ei_export`, the bytes of an export document, it is `ehos.bundle/v4` and holds it as
  `ei_export.json`; without either, `ehos.bundle/v1`.
  """
  @spec write(
          String.t(),
          binary(),
          [{String.t(), binary()}],
          binary() | nil,
          binary() | nil
        ) :: binary()
  def write(dir, manifest, graphs, assistant \\ nil, ei_export \\ nil) do
    File.mkdir_p!(Path.join(dir, "graph"))
    File.write!(Path.join(dir, "ehos.manifest.json"), manifest)

    for {name, bytes} <- graphs, do: File.write!(Path.join([dir, "graph", name]), bytes)

    index =
      %{
        "schema" => "ehos.bundle/v1",
        "manifest" => file("ehos.manifest.json", manifest),
        "graph" => for({name, bytes} <- graphs, do: file("graph/" <> name, bytes))
      }
      |> with_document(dir, {"assistant", "ehos.assistant.json", "ehos.bundle/v3"}, assistant)
      |> with_document(dir, {"ei_export", "ei_export.json", "ehos.bundle/v4"}, ei_export)
      |> JSON.encode!()

    File.write!(Path.join(dir, "bundle.json"), index)
    index
  end

  defp with_document(index, _dir, _named, nil), do: index

  defp with_document(index, dir, {entry, path, schema}, bytes) do
    File.write!(Path.join(dir, path), bytes)
    Map.merge(index, %{"schema" => schema, entry => file(path, bytes)})
  end

  @doc "A file as `bundle.json` names it."
  @spec file(String.t(), binary()) :: map()
  def file(path, bytes),
    do: %{
      "path" => path,
      "bytes" => byte_size(bytes),
      "sha256" => :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
    }

  @doc "The parts of a multipart body, by the boundary its content type names, each a name and bytes."
  @spec parts(map()) :: [{String.t(), binary()}]
  def parts(%{content_type: "multipart/form-data; boundary=" <> boundary, body: body}) do
    ["" | rest] = String.split(body, "--" <> boundary)
    {parts, ["--\r\n"]} = Enum.split(rest, -1)

    for "\r\n" <> part <- parts do
      [headers, bytes] = String.split(part, "\r\n\r\n", parts: 2)
      [_, name] = Regex.run(~r/name="([^"]+)"/, headers)
      {name, String.replace_suffix(bytes, "\r\n", "")}
    end
  end
end
