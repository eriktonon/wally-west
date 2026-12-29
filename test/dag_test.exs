defmodule WallyWest.DagTest do
  use ExUnit.Case, async: true

  test "aceita um grafo em ordem e rejeita ciclo, dependência ausente e profundidade" do
    steps = [
      %{
        key: "build",
        name: "Build",
        image: "alpine:3.21",
        commands: ["echo build"],
        needs: ["fmt"],
        timeout_seconds: 30,
        source: nil
      },
      %{
        key: "fmt",
        name: "Fmt",
        image: "alpine:3.21",
        commands: ["echo fmt"],
        needs: [],
        timeout_seconds: 30,
        source: nil
      }
    ]

    assert :ok = WallyWest.Dag.validate(steps)
    assert {:ok, ["fmt", "build"]} = WallyWest.Dag.kahn(steps)

    cycle = [
      %{key: "a", needs: ["b"]},
      %{key: "b", needs: ["a"]}
    ]

    assert {:error, :cycle} = WallyWest.Dag.validate(cycle)

    assert {:error, :unknown_dependency} =
             WallyWest.Dag.validate([%{key: "a", needs: ["missing"]}])

    deep =
      0..16
      |> Enum.map(fn index ->
        needs = if index == 0, do: [], else: ["s#{index - 1}"]
        %{key: "s#{index}", needs: needs}
      end)

    assert {:error, :too_deep} = WallyWest.Dag.validate(deep)
  end

  test "o contrato recusa CI de forge e aceita conector de código" do
    attrs = %{
      "name" => "portal",
      "steps" => [
        %{
          "key" => "echo",
          "name" => "Echo",
          "image" => "alpine:3.21",
          "commands" => ["echo wally"],
          "needs" => [],
          "source" => %{"provider" => "github", "repo" => "acme/aegis", "revision" => "abc"}
        }
      ]
    }

    assert {:ok, %{steps: [%{source: %{provider: "github"}}]}} =
             WallyWest.Contract.parse_pipeline(attrs)

    assert {:error, :invalid_provider} =
             WallyWest.Contract.parse_pipeline(
               put_in(attrs, ["steps", Access.at(0), "source", "provider"], "forge-ci")
             )

    assert {:error, :empty_steps} =
             WallyWest.Contract.parse_pipeline(%{"name" => "vazio", "steps" => []})

    assert {:error, :invalid_trigger} = WallyWest.Contract.parse_trigger(%{"kind" => "gitlab_ci"})
    assert {:ok, %{kind: "manual"}} = WallyWest.Contract.parse_trigger(%{"kind" => "manual"})
  end
end
