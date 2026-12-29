defmodule WallyWest.SandboxTest do
  use ExUnit.Case, async: true

  test "o ambiente do step não carrega banco de outro produto" do
    env =
      WallyWest.Sandbox.child_env([
        {"PATH", "/usr/bin"},
        {"DATABASE_URL", "postgres://aegis@127.0.0.1/aegis"},
        {"PGPASSWORD", "secret"},
        {"AEGIS_DATABASE_URL", "postgres://aegis_api@db/aegis"},
        {"AEGIS_PQC_KEY_SEED_FILE", "/run/seed"},
        {"WALLY_GITLAB_TOKEN", "glpat-test-token-value"},
        {"GIT_CONFIG_VALUE_0", "Authorization: Basic secret"},
        {"HOME", "/tmp"}
      ])

    keys = Enum.map(env, &elem(&1, 0))
    assert "PATH" in keys
    assert "HOME" in keys
    refute "DATABASE_URL" in keys
    refute "PGPASSWORD" in keys
    refute "AEGIS_DATABASE_URL" in keys
    refute "AEGIS_PQC_KEY_SEED_FILE" in keys
    refute "WALLY_GITLAB_TOKEN" in keys
    refute "GIT_CONFIG_VALUE_0" in keys
  end

  test "token de conector não entra no ambiente do step" do
    env =
      WallyWest.Sandbox.child_env([
        {"PATH", "/bin"},
        {"WALLY_GITLAB_TOKEN", "glpat-test-token-value"},
        {"WALLY_GITHUB_TOKEN", "gh-test-token-value"},
        {"WALLY_AZUREDEVOPS_TOKEN", "az-test-token-value"},
        {"GIT_CONFIG_VALUE_0", "Authorization: Basic glpat-test-token-value"}
      ])

    blob = Enum.map_join(env, " ", fn {key, value} -> key <> "=" <> value end)
    refute blob =~ "glpat-test-token-value"
    refute blob =~ "gh-test-token-value"
    refute blob =~ "az-test-token-value"
  end

  test "conector aberto não roda o comando e não finge clone" do
    result =
      WallyWest.Sandbox.run(
        %{
          commands: ["echo SENTINEL_MUST_NOT_RUN"],
          timeout_seconds: 10,
          image: "alpine:3.21",
          source: %{provider: "gitlab", repo: "acme/app", revision: "abc123def456"}
        },
        env: %{},
        runner: fn _plan -> flunk("clone não deveria rodar") end
      )

    assert result.status == "failed"
    assert result.source_status == "open"
    assert result.error == "CONNECTOR_NOT_CONFIGURED"
    assert result.log == "CONNECTOR_NOT_CONFIGURED"
    refute result.log =~ "SENTINEL_MUST_NOT_RUN"
  end

  test "falha de clone não executa o sh -c e o token fica fora do argv" do
    parent = self()
    token = "glpat-test-token-value"

    result =
      WallyWest.Sandbox.run(
        %{
          commands: ["echo SENTINEL_MUST_NOT_RUN"],
          timeout_seconds: 10,
          image: "alpine:3.21",
          source: %{provider: "gitlab", repo: "acme/sample-service", revision: "abc123def456"}
        },
        env: %{"WALLY_GITLAB_URL" => "http://192.168.10.20", "WALLY_GITLAB_TOKEN" => token},
        runner: fn plan ->
          send(parent, {:plan, plan})
          {:error, "clone skipped " <> token}
        end
      )

    assert_receive {:plan, plan}
    flat = List.flatten(plan.git_invocations ++ plan.step_argv)
    refute Enum.any?(flat, &String.contains?(&1, token))
    assert ["sh", "-c", "echo SENTINEL_MUST_NOT_RUN"] in plan.step_argv
    assert result.status == "failed"
    assert result.source_status == "failed"
    assert result.error == "CLONE_FAILED"
    refute result.log =~ token
    refute result.log =~ "SENTINEL_MUST_NOT_RUN"
    assert result.log =~ "[redacted]"
  end

  test "step sem código executa o comando" do
    result =
      WallyWest.Sandbox.run(%{
        commands: ["echo wally-free"],
        timeout_seconds: 10,
        source: nil
      })

    assert result.status == "succeeded"
    assert result.source_status == nil
    assert result.log =~ "wally-free"
  end
end
