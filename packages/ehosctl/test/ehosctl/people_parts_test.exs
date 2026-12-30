defmodule Ehosctl.PeoplePartsTest do
  # The two parts of a people agreement (eh-os D-259). The commands that send and show them are
  # tested in `Ehosctl.AgreementsTest`, `Ehosctl.TemplateEntriesTest` and `Ehosctl.DeployTest`.
  use ExUnit.Case, async: true

  doctest Ehosctl.PeopleParts
end
