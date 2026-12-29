defmodule WallyWest.ScmTest do
  use ExUnit.Case, async: true

  @token "glpat-test-token-value"

  test "normaliza webhook de github, bitbucket e gitlab sem arquivo de CI" do
    assert {:ok, %{provider: "github", repo: "acme/app", revision: "aaa"}} =
             WallyWest.Scm.normalize("github", %{
               "repository" => %{"full_name" => "acme/app"},
               "after" => "aaa"
             })

    assert {:ok, %{provider: "bitbucket", repo: "acme/app", revision: "bbb"}} =
             WallyWest.Scm.normalize("bitbucket", %{
               "repository" => %{"full_name" => "acme/app"},
               "push" => %{"changes" => [%{"new" => %{"hash" => "bbb"}}]}
             })

    assert {:ok, %{provider: "gitlab", repo: "acme/app", revision: "ccc"}} =
             WallyWest.Scm.normalize("gitlab", %{
               "project" => %{"path_with_namespace" => "acme/app"},
               "checkout_sha" => "ccc"
             })

    assert {:error, :invalid_provider} = WallyWest.Scm.normalize("jenkins", %{})
  end

  test "fixtures de gitlab, github e azure devops" do
    gitlab = fixture("gitlab_push.json")

    assert {:ok,
            %{
              provider: "gitlab",
              repo: "acme/sample-service",
              revision: "0123456789abcdef0123456789abcdef01234567"
            }} =
             WallyWest.Scm.normalize("gitlab", gitlab)

    github = fixture("github_push.json")

    assert {:ok,
            %{
              provider: "github",
              repo: "acme/web",
              revision: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
            }} =
             WallyWest.Scm.normalize("github", github)

    azure = fixture("azuredevops_push.json")

    assert {:ok,
            %{
              provider: "azuredevops",
              repo: "Fabrikam/Fabrikam-Fiber-Git",
              revision: "be67f8871a4d2c75f13a51c1d3c30ac0d74d4ef4"
            }} =
             WallyWest.Scm.normalize("azuredevops", azure)

    refupdate = fixture("azuredevops_refupdate.json")

    assert {:ok,
            %{
              provider: "azuredevops",
              repo: "Fabrikam-Fiber-Git",
              revision: "cccccccccccccccccccccccccccccccccccccccc"
            }} =
             WallyWest.Scm.normalize("azuredevops", refupdate)
  end

  test "conectores sem URL ou token ficam open" do
    assert WallyWest.Scm.connector_status(%{}) == %{
             "gitlab" => "open",
             "github" => "open",
             "azuredevops" => "open",
             "bitbucket" => "open"
           }

    poisoned = %{
      "WALLY_GITLAB_URL" => "http://user:secret@192.168.10.20",
      "WALLY_GITLAB_TOKEN" => @token
    }

    assert WallyWest.Scm.connector_status(poisoned)["gitlab"] == "open"

    configured = %{
      "WALLY_GITLAB_URL" => "http://192.168.10.20",
      "WALLY_GITLAB_TOKEN" => @token,
      "WALLY_GITHUB_TOKEN" => "gh-test-token-value",
      "WALLY_AZUREDEVOPS_URL" => "https://dev.azure.com/contoso",
      "WALLY_AZUREDEVOPS_TOKEN" => "az-test-token-value",
      "WALLY_BITBUCKET_TOKEN" => "bb-test-token-value"
    }

    assert WallyWest.Scm.connector_status(configured) == %{
             "gitlab" => "configured",
             "github" => "configured",
             "azuredevops" => "configured",
             "bitbucket" => "configured"
           }
  end

  test "plano de clone não coloca o token no argv de sh -c e não chama a rede" do
    source = %{provider: "gitlab", repo: "acme/sample-service", revision: "abc123def456"}
    env = %{"WALLY_GITLAB_URL" => "http://192.168.10.20/", "WALLY_GITLAB_TOKEN" => @token}

    assert {:ok, plan} = WallyWest.Scm.checkout_plan(source, env, ["echo hello"], 30)

    flat_git = List.flatten(plan.git_invocations)
    flat_step = List.flatten(plan.step_argv)

    assert ["sh", "-c", "echo hello"] in plan.step_argv
    launcher = WallyWest.Scm.git_process_argv(hd(plan.git_invocations))
    refute Enum.any?(launcher, &String.contains?(&1, @token))
    assert "exec git \"$@\" </dev/null" in launcher
    assert "http://192.168.10.20/acme/sample-service.git" in flat_git
    refute Enum.any?(flat_git, &String.contains?(&1, @token))
    refute Enum.any?(flat_step, &String.contains?(&1, @token))
    refute plan.url =~ @token
    refute Enum.any?(plan.git_invocations, fn args -> "sh" in args end)

    header = header_of(plan)
    assert header =~ "Authorization: Basic "
    assert decoded_header(header) =~ @token
  end

  test "plano github e azure devops também deixa o token fora do sh -c" do
    github = %{provider: "github", repo: "acme/app", revision: "abc123def456"}

    assert {:ok, github_plan} =
             WallyWest.Scm.checkout_plan(github, %{"WALLY_GITHUB_TOKEN" => @token}, ["make test"])

    assert "https://github.com/acme/app.git" in List.flatten(github_plan.git_invocations)
    refute Enum.any?(List.flatten(github_plan.step_argv), &String.contains?(&1, @token))
    refute Enum.any?(List.flatten(github_plan.git_invocations), &String.contains?(&1, @token))

    azure = %{
      provider: "azuredevops",
      repo: "Fabrikam/Fabrikam-Fiber-Git",
      revision: "abc123def456"
    }

    env = %{
      "WALLY_AZUREDEVOPS_URL" => "https://dev.azure.com/contoso",
      "WALLY_AZUREDEVOPS_TOKEN" => @token
    }

    assert {:ok, azure_plan} = WallyWest.Scm.checkout_plan(azure, env, ["echo azure"])

    assert "https://dev.azure.com/contoso/Fabrikam/_git/Fabrikam-Fiber-Git" in List.flatten(
             azure_plan.git_invocations
           )

    refute Enum.any?(
             List.flatten(azure_plan.step_argv ++ azure_plan.git_invocations),
             &String.contains?(&1, @token)
           )
  end

  test "sem token o materialize não executa o runner" do
    source = %{provider: "github", repo: "acme/app", revision: "abc123def456"}
    parent = self()

    assert {:error, :connector_not_configured} =
             WallyWest.Scm.materialize(source,
               env: %{},
               commands: ["echo SENTINEL"],
               runner: fn _plan ->
                 send(parent, :ran)
                 :ok
               end
             )

    refute_received :ran
  end

  defp fixture(name) do
    Path.expand("fixtures/#{name}", __DIR__)
    |> File.read!()
    |> Jason.decode!()
  end

  defp header_of(plan) do
    Enum.find_value(plan.git_env, fn
      {"GIT_CONFIG_VALUE_0", value} -> value
      _ -> nil
    end)
  end

  defp decoded_header("Authorization: Basic " <> encoded) do
    case Base.decode64(encoded) do
      {:ok, decoded} -> decoded
      :error -> ""
    end
  end
end
