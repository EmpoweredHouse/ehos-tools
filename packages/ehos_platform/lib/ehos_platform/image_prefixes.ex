defmodule EhosPlatform.ImagePrefixes do
  @moduledoc """
  Where a pod in an environment may pull its image from (eh-os D-55), the chart's
  `environments.allowedImagePrefixes`, checked before the installer gives them to the chart.

  EHOS's own prefix is always in the list: a binding's grants Job runs EHOS's image in an
  environment (eh-os D-54), and the chart refuses a list without it. The operator adds the
  prefixes of the company's own registries, such as `ghcr.io/client-org/`, where an application
  the template generates in that GitHub organization publishes its image.

  The chart builds an RE2 pattern from the prefixes, which the policy `ehos-environment-images`
  matches each image against, and refuses a prefix that is not of its form. The form here is the
  chart's, with a path required, so a wrong prefix is refused before anything changes, not when
  Helm renders the chart.
  """

  # EHOS's own registry path, where its images are published.
  @ehos "ghcr.io/empoweredhouse/"

  # The chart's own form (eh-os `_helpers.tpl`, `ehos.allowedImagesPattern`): a registry, an
  # optional port, a path, ending in a slash. The chart takes no path too, but a registry alone,
  # such as `ghcr.io/`, would admit the image of every account on it.
  @form ~r/\A[a-z0-9]([a-z0-9._-]*[a-z0-9])?(:[0-9]+)?(\/[a-z0-9._-]+)+\/\z/
  @longest 200

  @doc """
  EHOS's own prefix, which every installation allows.

      iex> EhosPlatform.ImagePrefixes.ehos()
      "ghcr.io/empoweredhouse/"
  """
  @spec ehos() :: String.t()
  def ehos, do: @ehos

  @doc """
  The prefix the chart allows for the images of `owner`, the GitHub organization that owns the
  installation's GitHub App (eh-os D-237), as the chart makes it: the name in lowercase.

      iex> EhosPlatform.ImagePrefixes.owner("Client-Org")
      "ghcr.io/client-org/"
  """
  @spec owner(String.t()) :: String.t()
  def owner(owner), do: "ghcr.io/#{String.downcase(owner)}/"

  @doc """
  The list the chart is given for the `extra` prefixes: EHOS's own first, then each of `extra`
  once.

      iex> EhosPlatform.ImagePrefixes.with_ehos(["ghcr.io/demo-org/", "ghcr.io/empoweredhouse/"])
      ["ghcr.io/empoweredhouse/", "ghcr.io/demo-org/"]

      iex> EhosPlatform.ImagePrefixes.with_ehos(nil)
      ["ghcr.io/empoweredhouse/"]
  """
  @spec with_ehos([String.t()] | nil) :: [String.t()]
  def with_ehos(extra), do: Enum.uniq([@ehos | extra || []])

  @doc """
  The prefixes of `allowed`, a list the chart was given, besides EHOS's own; `nil` when there is
  none, or when `allowed` is not a list of strings, which the next install does not carry.

      iex> EhosPlatform.ImagePrefixes.extra(["ghcr.io/empoweredhouse/", "ghcr.io/demo-org/"])
      ["ghcr.io/demo-org/"]

      iex> EhosPlatform.ImagePrefixes.extra(["ghcr.io/empoweredhouse/"])
      nil
  """
  @spec extra(term()) :: [String.t()] | nil
  def extra([_ | _] = allowed) do
    with true <- Enum.all?(allowed, &is_binary/1),
         [_ | _] = extra <- Enum.uniq(allowed -- [@ehos]) do
      extra
    else
      _none -> nil
    end
  end

  def extra(_none), do: nil

  @doc """
  `:ok` when every prefix of `prefixes` may be allowed, else `{:error, sentence}` for the first
  that may not: one that is not a registry host, with a dot or a port or `localhost`, a path of
  at least one name, and a slash at the end, in lowercase and at most #{@longest} characters.

      iex> EhosPlatform.ImagePrefixes.check(["ghcr.io/demo-org/", "registry.example:5000/team/"])
      :ok

      iex> {:error, message} = EhosPlatform.ImagePrefixes.check(["ghcr.io/demo-org"])
      iex> message =~ ~s("ghcr.io/demo-org" is not an image prefix)
      true

      iex> {:error, message} = EhosPlatform.ImagePrefixes.check(["ghcr.io/"])
      iex> message =~ ~s("ghcr.io/" is not an image prefix)
      true
  """
  @spec check([String.t()]) :: :ok | {:error, String.t()}
  def check(prefixes), do: Enum.find_value(prefixes, :ok, &refused/1)

  defp refused(prefix) do
    if is_binary(prefix) and byte_size(prefix) <= @longest and prefix =~ @form and
         registry?(prefix),
       do: nil,
       else:
         {:error,
          "#{inspect(prefix)} is not an image prefix that can be allowed. Give a registry " <>
            "host and a path, in lowercase, ending in a slash, such as ghcr.io/client-org/. " <>
            "The host has a dot or a port, or is localhost. A prefix has no wildcard and at " <>
            "most #{@longest} characters. Nothing was changed"}
  end

  # A host with neither, such as `client-org/`, is a path on Docker Hub to a container runtime.
  defp registry?(prefix) do
    [host | _path] = String.split(prefix, "/", parts: 2)
    host == "localhost" or String.contains?(host, [".", ":"])
  end
end
