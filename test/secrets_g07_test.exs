defmodule WallyWest.SecretsG07Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  setup do
    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    Application.delete_env(:wally_west, :sandbox_fun)

    on_exit(fn ->
      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
      Application.delete_env(:wally_west, :step_user)
    end)

    :ok
  end

  test "segredo env antigo sem type continua injetado como variavel" do
    token = "legacy-env-secret-value-7788"
    assert {:ok, meta} = WallyWest.put_secret("LEGACY_TOKEN", token)
    assert meta["type"] == "env"

    listed =
      json_conn(:get, "/api/v1/secrets", nil)
      |> WallyWest.Router.call(@opts)

    assert listed.status == 200
    body = Jason.decode!(listed.resp_body)
    item = Enum.find(body["data"], &(&1["name"] == "LEGACY_TOKEN"))
    assert item["type"] == "env"
    refute listed.resp_body =~ token

    result =
      WallyWest.Sandbox.run(%{
        commands: ["echo legacy=${LEGACY_TOKEN} file=${WALLY_SECRET_FILE_LEGACY_TOKEN:-none}"],
        timeout_seconds: 15,
        source: nil
      })

    assert result.status == "succeeded"
    refute result.log =~ token
    assert result.log =~ "legacy=[redacted]"
    assert result.log =~ "file=none"
  end

  test "type file cria 0600, o comando le pelo caminho e o arquivo some depois do step" do
    pem =
      "-----BEGIN OPENSSH PRIVATE KEY-----\nG07FILEKEYMATERIAL999\n-----END OPENSSH PRIVATE KEY-----\n"

    marker = Path.join(System.tmp_dir!(), "wally-g07-path-" <> WallyWest.Ids.new())
    on_exit(fn -> File.rm_rf(marker) end)

    resp =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "DEPLOY_PEM",
        "type" => "file",
        "value" => pem
      })
      |> WallyWest.Router.call(@opts)

    assert resp.status == 200
    created = Jason.decode!(resp.resp_body)
    assert created["type"] == "file"
    refute resp.resp_body =~ pem

    result =
      WallyWest.Sandbox.run(%{
        commands: [
          """
          path="$WALLY_SECRET_FILE_DEPLOY_PEM"
          test -n "$path"
          test -f "$path"
          mode=$(stat -c '%a' "$path")
          test "$mode" = "600"
          test -s "$path"
          test -z "${DEPLOY_PEM:-}"
          printf '%s' "$path" > #{marker}
          cat "$path"
          echo file-ok
          """
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert result.status == "succeeded"
    assert result.log =~ "file-ok"
    assert result.log =~ "[redacted]"
    refute result.log =~ "G07FILEKEYMATERIAL999"
    refute result.log =~ pem

    path = File.read!(marker)
    assert path != ""
    refute File.exists?(path)
    refute File.dir?(Path.dirname(path))
  end

  test "arquivo some tambem quando o comando falha" do
    marker = Path.join(System.tmp_dir!(), "wally-g07-fail-" <> WallyWest.Ids.new())
    on_exit(fn -> File.rm_rf(marker) end)

    assert {:ok, _} =
             WallyWest.put_secret("FAIL_PEM", "fail-secret-bytes-xyz", %{"type" => "file"})

    result =
      WallyWest.Sandbox.run(%{
        commands: [
          "printf '%s' \"$WALLY_SECRET_FILE_FAIL_PEM\" > #{marker}; exit 7"
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert result.status == "failed"
    path = File.read!(marker)
    refute File.exists?(path)
  end

  test "SSH_DEPLOY com type ssh_key e aceito e com type env e recusado" do
    refused =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "SSH_DEPLOY",
        "type" => "env",
        "value" => "should-not-store-env-ssh"
      })
      |> WallyWest.Router.call(@opts)

    assert refused.status == 422
    assert Jason.decode!(refused.resp_body)["error"] == "RESERVED_SECRET_NAME"

    omitted =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "SSH_DEPLOY",
        "value" => "should-not-store-default-env"
      })
      |> WallyWest.Router.call(@opts)

    assert omitted.status == 422
    assert Jason.decode!(omitted.resp_body)["error"] == "RESERVED_SECRET_NAME"

    key =
      "-----BEGIN OPENSSH PRIVATE KEY-----\nG07SSHKEYMATERIAL111\n-----END OPENSSH PRIVATE KEY-----\n"

    hosts = "gitlab.example ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItestg07\n"

    accepted =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "SSH_DEPLOY",
        "type" => "ssh_key",
        "value" => key,
        "known_hosts" => hosts
      })
      |> WallyWest.Router.call(@opts)

    assert accepted.status == 200
    body = Jason.decode!(accepted.resp_body)
    assert body["type"] == "ssh_key"
    assert body["known_hosts_configured"] == true
    refute accepted.resp_body =~ key
    refute accepted.resp_body =~ hosts

    marker = Path.join(System.tmp_dir!(), "wally-g07-ssh-" <> WallyWest.Ids.new())
    on_exit(fn -> File.rm_rf(marker) end)

    result =
      WallyWest.Sandbox.run(%{
        commands: [
          """
          test -z "${SSH_DEPLOY:-}"
          test -f "$WALLY_SECRET_FILE_SSH_DEPLOY"
          test -s "$WALLY_SECRET_FILE_SSH_DEPLOY"
          cat "$WALLY_SECRET_FILE_SSH_DEPLOY"
          echo "$GIT_SSH_COMMAND" | grep -q IdentitiesOnly=yes
          echo "$GIT_SSH_COMMAND" | grep -q StrictHostKeyChecking=yes
          echo "$GIT_SSH_COMMAND" | grep -q UserKnownHostsFile
          echo "$GIT_SSH_COMMAND" | grep -qv ssh-keyscan
          printf '%s' "$WALLY_SECRET_FILE_SSH_DEPLOY" > #{marker}
          echo ssh-ok
          """
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert result.status == "succeeded"
    assert result.log =~ "ssh-ok"
    assert result.log =~ "[redacted]"
    refute result.log =~ "G07SSHKEYMATERIAL111"
    refute result.log =~ key

    path = File.read!(marker)
    refute File.exists?(path)
  end

  test "ssh_key sem known_hosts nao inventa ssh-keyscan" do
    key =
      "-----BEGIN OPENSSH PRIVATE KEY-----\nG07NOHOSTSCAN222\n-----END OPENSSH PRIVATE KEY-----\n"

    assert {:ok, meta} =
             WallyWest.put_secret("SSH_NOHOST", key, %{"type" => "ssh_key"})

    assert meta["known_hosts_configured"] == false

    result =
      WallyWest.Sandbox.run(%{
        commands: [
          """
          echo "$GIT_SSH_COMMAND" | grep -q IdentitiesOnly=yes
          echo "$GIT_SSH_COMMAND" | grep -q StrictHostKeyChecking=yes
          echo "$GIT_SSH_COMMAND" | grep -qv UserKnownHostsFile
          echo "$GIT_SSH_COMMAND" | grep -qv ssh-keyscan
          echo nohost-ok
          """
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert result.status == "succeeded"
    assert result.log =~ "nohost-ok"
    refute result.log =~ "G07NOHOSTSCAN222"
  end

  test "tipo invalido retorna INVALID_SECRET_TYPE" do
    resp =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "BAD_TYPE",
        "type" => "token",
        "value" => "abcd"
      })
      |> WallyWest.Router.call(@opts)

    assert resp.status == 422
    assert Jason.decode!(resp.resp_body)["error"] == "INVALID_SECRET_TYPE"
  end

  defp json_conn(:get, path, _body) do
    conn(:get, path)
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end
end
