defmodule EhosPlatform.K3d.DefinitionTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.K3d.Definition

  doctest Definition
  doctest Cluster

  test "the pinned k3s is a release of the Kubernetes kubectl is pinned to" do
    assert {:ok, kubernetes} = Definition.kubernetes(Definition.k3s())
    assert to_string(kubernetes) == EhosPlatform.Tools.for_program("kubectl").version
  end

  # eh-os D-264: the policy a server's first boot writes, which eh-os's tests hold equal to this.
  test "the audit policy writes no body, and nothing of a refused change of a Secret" do
    policy = YamlElixir.read_from_string!(Definition.audit_policy())

    assert %{"apiVersion" => "audit.k8s.io/v1", "kind" => "Policy", "rules" => [first | rules]} =
             policy

    assert first["level"] == "Metadata"
    assert "ResponseComplete" in first["omitStages"]
    assert Enum.all?([first | rules], &(&1["level"] in ["Metadata", "None"]))
  end

  test "every number of the definition says what it added" do
    assert Definition.lacks(Definition.number()) == []
    assert length(Definition.lacks(0)) == Definition.number()
  end
end
