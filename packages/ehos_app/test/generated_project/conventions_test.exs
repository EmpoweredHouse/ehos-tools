defmodule EhosApp.GeneratedProject.ConventionsTest do
  # The template's `test/conventions_test.exs` tells a contract's read model and query from a stray
  # by the marker ehos_contract gives each of them, and asked for a name the library no longer had
  # (ehos-tools#1402). This holds the template to the release it pins, against a real project:
  # `EhosApp.GeneratedProject.EventsQueueTest` says which one, and how to run it.
  use ExUnit.Case, async: false

  @moduletag :generated_project
  @moduletag :tmp_dir
  @moduletag timeout: 600_000

  # The example contract gets a read model with a table and a query of it.
  @reading """
    read_model :entry_amounts, "Amounts of the entries",
      projects: [:recorded],
      table: "entry_amounts",
      key: :entry_id do
      field :entry_id, :id
      field :amount, :integer
    end

    query :entries_of_amount, "Entries of an amount", reads: :entry_amounts, by: :clerk do
      param :amount, :integer
    end
  end
  """

  test "a read model and a query of a contract may use Ecto.Query", %{tmp_dir: dir} do
    on_exit(fn -> File.rm_rf!(dir) end)
    copy = Path.join(dir, "project")
    {_, 0} = System.cmd("cp", ["-Rp", System.fetch_env!("EHOS_APP_GENERATED_PROJECT"), copy])

    [contract_file] = Path.wildcard(Path.join(copy, "lib/*/contracts/entries.ex"))
    source = File.read!(contract_file)
    [_, contract] = Regex.run(~r/^defmodule (\S+) do/, source)
    File.write!(contract_file, String.replace(source, ~r/^end\s*\z/m, @reading))

    File.write!(Path.join(Path.dirname(contract_file), "entry_amounts.ex"), """
    defmodule #{contract}.EntryAmounts do
      @moduledoc false
      use #{contract}, read_model: :entry_amounts

      import Ecto.Query

      @impl true
      def recorded(event) do
        row = %{entry_id: event.entry_id, amount: event.amount}
        repo().insert_all(Row, [row], on_conflict: :nothing, conflict_target: [:entry_id])
        :ok
      end

      @impl true
      def reset do
        repo().delete_all(from(r in Row))
        :ok
      end

      defp repo, do: EhosContract.Config.fetch!(:repo)
    end

    defmodule #{contract}.EntriesOfAmount do
      @moduledoc false
      use #{contract}, query: :entries_of_amount

      import Ecto.Query

      @impl true
      def entries_of_amount(%{amount: amount}, _ctx) do
        EhosContract.Config.fetch!(:repo).all(from(r in Row, where: r.amount == ^amount))
      end
    end
    """)

    {output, status} =
      System.cmd("mix", ["test", "test/conventions_test.exs"],
        cd: copy,
        stderr_to_stdout: true,
        env: [{"MIX_ENV", "test"}]
      )

    assert status == 0, output
  end
end
