defmodule EhosPlatform.Tools do
  @moduledoc """
  The programs this package runs whose version matters, and the versions EHOS is tested with
  (eh-os D-92, ehos-tools T-13): the ones eh-os's `.tool-versions` pins, which its Cluster job
  installs with. A caller that can choose its tools, as `ehosctl` does through mise, runs these.

  OpenTofu writes a server's state in its own version's format and refuses a newer one, so every
  machine that runs `ehosctl server` for an installation runs the same OpenTofu.

  `age`, which `ehosctl server export` and `import` run to encrypt an installation's copy to the
  person who takes it (T-45), and `ehosctl server backup` to encrypt a copy of EHOS's database, is
  pinned beside them, apart from `all/0`: no command of this package runs it, and `ehosctl server
  up` does not need it.

  `ssh`, `sh` and `gh` are the system's, at whatever version it has.
  """

  @tools [
    %{tool: "opentofu", program: "tofu", version: "1.13.1"},
    %{tool: "helm", program: "helm", version: "4.3.0"},
    %{tool: "kubectl", program: "kubectl", version: "1.37.1"}
  ]

  @age %{tool: "age", program: "age", version: "1.3.2"}

  @typedoc "A pinned tool: its name to mise, the program it gives, and its version."
  @type t :: %{tool: String.t(), program: String.t(), version: String.t()}

  @doc """
  Every pinned tool.

      iex> Enum.map(EhosPlatform.Tools.all(), & &1.program)
      ["tofu", "helm", "kubectl"]
  """
  @spec all() :: [t()]
  def all, do: @tools

  @doc """
  The pinned `age`, which encrypts and opens the copy of an installation that one installation
  administrator hands another (T-45).

      iex> EhosPlatform.Tools.age()
      %{tool: "age", program: "age", version: "1.3.2"}
  """
  @spec age() :: t()
  def age, do: @age

  @doc """
  The pinned tool that gives `program`, or `nil` for one that is the system's.

      iex> EhosPlatform.Tools.for_program("tofu")
      %{tool: "opentofu", program: "tofu", version: "1.13.1"}

      iex> EhosPlatform.Tools.for_program("age")
      %{tool: "age", program: "age", version: "1.3.2"}

      iex> EhosPlatform.Tools.for_program("ssh")
      nil
  """
  @spec for_program(String.t()) :: t() | nil
  def for_program(program), do: Enum.find([@age | @tools], &(&1.program == program))
end
