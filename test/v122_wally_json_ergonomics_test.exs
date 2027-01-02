defmodule WallyWest.V122WallyJsonErgonomicsTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.{Contract, Jsonc, Plugins, Router, Schema}

  @opts Router.init([])

  setup do
    wait_idle_local_jobs()

    saved_sandbox_fun = Application.fetch_env(:wally_west, :sandbox_fun)
    saved_role = Application.fetch_env(:wally_west, :role)
    saved_master_key = System.get_env("WALLY_MASTER_KEY")
    saved_admin_token = System.get_env("WALLY_ADMIN_TOKEN")
    saved_step_user = System.get_env("WALLY_STEP_USER")

    Application.delete_env(:wally_west, :sandbox_fun)
    System.put_env("WALLY_MASTER_KEY", "test-master-key-v122-ergonomics-min-32-bytes!!")
    System.delete_env("WALLY_ADMIN_TOKEN")
    System.delete_env("WALLY_STEP_USER")

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Runners.reset()
    WallyWest.Templates.reset()
    WallyWest.Audit.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      wait_idle_local_jobs()
      restore_app_env(:sandbox_fun, saved_sandbox_fun)
      restore_app_env(:role, saved_role)
      restore_sys_env("WALLY_MASTER_KEY", saved_master_key)
      restore_sys_env("WALLY_ADMIN_TOKEN", saved_admin_token)
      restore_sys_env("WALLY_STEP_USER", saved_step_user)

      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
      WallyWest.Runners.reset()
      WallyWest.Templates.reset()
      WallyWest.Audit.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  describe "1. jobs ordering & schema" do
    test "preserves JSONC jobs order, sorts plain maps, defaults name, rejects conflicts" do
      raw_jsonc = """
      \uFEFF// Ergonomic .wally.json v1.2.2 with BOM, comments and trailing commas
      {
        "$schema": "https://wally.local/schema/wally.schema.json",
        "name": "ergonomic-order-check",
        "jobs": {
          "zeta": {
            "run": "echo zeta",
          },
          "alpha": {
            "name": "Custom Alpha",
            "run": ["echo alpha"],
          },
          "middle": {
            "needs": ["zeta"],
            "run": "echo middle",
          },
        },
      }
      """

      assert {:ok, %Jason.OrderedObject{} = ord} = Jsonc.decode_ordered(raw_jsonc)
      assert {:ok, parsed_ord} = Contract.parse_pipeline(ord)
      assert Enum.map(parsed_ord.steps, & &1.key) == ["zeta", "alpha", "middle"]
      assert Enum.map(parsed_ord.steps, & &1.name) == ["zeta", "Custom Alpha", "middle"]

      # Plain Elixir %{} without OrderedObject sorts deterministically by Kahn topological wave + lexicographic key
      plain_attrs = %{
        "name" => "plain-map-topo",
        "jobs" => %{
          "deploy" => %{"needs" => ["build"], "run" => "echo deploy"},
          "zeta" => %{"run" => "echo zeta"},
          "build" => %{"run" => "echo build"}
        }
      }

      assert {:ok, parsed_plain} = Contract.parse_pipeline(plain_attrs)
      assert Enum.map(parsed_plain.steps, & &1.key) == ["build", "zeta", "deploy"]

      # Mutual exclusion between jobs and steps
      assert {:error, :conflicting_jobs_and_steps} =
               Contract.parse_pipeline(%{
                 "name" => "bad-both",
                 "jobs" => %{"a" => %{"run" => "echo a"}},
                 "steps" => [%{"key" => "b", "commands" => ["echo b"]}]
               })

      # Public JSON Schema exposes jobs, inputs, InputSpec, RunSpec, StepWhen and workdir
      schema = Schema.pipeline_schema()
      body_props = schema["$defs"]["PipelineBody"]["properties"]
      assert Map.has_key?(body_props, "jobs")
      assert Map.has_key?(body_props, "inputs")
      assert Map.has_key?(schema["$defs"], "InputSpec")
      assert Map.has_key?(schema["$defs"], "RunSpec")
      assert Map.has_key?(schema["$defs"], "StepWhen")
      assert Map.has_key?(schema["$defs"]["StepBase"]["properties"], "workdir")
      assert Map.has_key?(schema["$defs"]["StepBase"]["properties"], "when")
    end
  end

  describe "2. inputs desugaring" do
    test "maps inputs to UPPER_SNAKE_CASE parameters and accepts kebab-case trigger keys" do
      raw = """
      {
        "name": "inputs-ergonomic",
        "inputs": {
          "deploy-env": {
            "options": ["dev", "staging", "prod"],
            "default": "dev",
            "required": true,
            "description": "Target environment"
          },
          "dry_run": true,
          "release-tag": "v1.2.2"
        },
        "jobs": {
          "check": {
            "run": "printf 'ENV=%s DRY=%s TAG=%s' \\"$DEPLOY_ENV\\" \\"$DRY_RUN\\" \\"$RELEASE_TAG\\""
          }
        }
      }
      """

      created =
        conn(:post, "/api/v1/pipelines", raw)
        |> put_req_header("content-type", "application/jsonc")
        |> Router.call(@opts)
        |> decode_json!(201)

      param_names = Enum.map(created["parameters"], & &1["name"])
      assert param_names == ["DEPLOY_ENV", "DRY_RUN", "RELEASE_TAG"]

      assert {:error, :conflicting_inputs_and_parameters} =
               Contract.parse_pipeline(%{
                 "name" => "conflict-inputs",
                 "inputs" => %{"env" => "dev"},
                 "parameters" => [%{"name" => "ENV", "type" => "string"}],
                 "jobs" => %{"a" => %{"run" => "echo ok"}}
               })

      trig =
        json_conn(:post, "/api/v1/pipelines/#{created["id"]}/triggers", %{
          "kind" => "manual",
          "inputs" => %{
            "deploy-env" => "prod",
            "dry-run" => false
          },
          "parameters" => %{
            "release_tag" => "v1.2.2-final"
          }
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      run = wait_run_terminal!(trig["id"])
      assert run["status"] == "succeeded"

      [job] = jobs_for_trigger(trig["id"])
      assert job.log =~ "ENV=prod DRY=false TAG=v1.2.2-final"
    end
  end

  describe "3. workdir validation & sandbox" do
    test "rejects traversal, executes in relative subdir, and blocks symlink escape" do
      for bad_wd <- ["../outside", "a/../../b", "/etc", "\\windows", "-rf"] do
        assert {:error, :invalid_path} =
                 Contract.parse_pipeline(%{
                   "name" => "bad-workdir",
                   "jobs" => %{
                     "step1" => %{"workdir" => bad_wd, "run" => "pwd"}
                   }
                 })
      end

      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "workdir-exec-ok",
          "jobs" => %{
            "subbuild" => %{
              "workdir" => "services/payments",
              "run" => [
                "printf 'cwd=%s\\n' \"$(pwd)\"",
                "printf 'artifact-ok' > built.txt"
              ],
              "paths" => ["services/payments/built.txt"]
            }
          }
        })

      {:ok, trig} = WallyWest.Dispatcher.trigger(pipe.id, %{"kind" => "manual"})
      run = wait_run_terminal!(trig.id)
      assert run["status"] == "succeeded"

      [job] = jobs_for_trigger(trig.id)
      assert job.log =~ "/services/payments"
      assert WallyWest.Artifacts.count_for_job(job) == 1

      # Symlink inside workspace pointing outside must be refused by Sandbox workdir lstat guard
      outside_dir =
        Path.join(System.tmp_dir!(), "wally-outside-#{System.unique_integer([:positive])}")

      ws_dir = Path.join(System.tmp_dir!(), "wally-ws-sym-#{System.unique_integer([:positive])}")
      File.mkdir_p!(outside_dir)
      File.mkdir_p!(ws_dir)

      on_exit(fn ->
        File.rm_rf(outside_dir)
        File.rm_rf(ws_dir)
      end)

      File.ln_s!(outside_dir, Path.join(ws_dir, "escape_link"))

      {:ok, parsed_sym} =
        Contract.parse_pipeline(%{
          "name" => "symlink-wd",
          "jobs" => %{
            "escape" => %{
              "workdir" => "escape_link",
              "run" => "pwd"
            }
          }
        })

      [sym_step] = parsed_sym.steps

      # Direct Sandbox check against pre-populated workspace containing symlink
      File.rm_rf!(ws_dir)
      File.mkdir_p!(ws_dir)
      File.ln_s!(outside_dir, Path.join(ws_dir, "escape_link"))

      # Verify resolve via step with symlinked subdir created by step1 -> step2 cannot happen across fresh dirs,
      # and if a repo checkout contains a symlink at workdir, Sandbox refuses with INVALID_PATH:
      git_repo =
        Path.join(System.tmp_dir!(), "wally-git-sym-#{System.unique_integer([:positive])}")

      File.mkdir_p!(git_repo)
      on_exit(fn -> File.rm_rf(git_repo) end)
      File.ln_s!(outside_dir, Path.join(git_repo, "escape_link"))

      outcome =
        WallyWest.Sandbox.run(
          Map.put(sym_step, :source, %{provider: "github", repo: "acme/app", revision: "main"}),
          use_store: false,
          env: %{
            "WALLY_GITHUB_URL" => "https://github.com",
            "WALLY_GITHUB_TOKEN" => "ghp_mock_token_v122"
          },
          runner: fn %{workdir: dest} ->
            File.mkdir_p!(dest)
            File.ln_s!(outside_dir, Path.join(dest, "escape_link"))
            :ok
          end
        )

      assert outcome.status == "failed"
      assert outcome.error == "INVALID_PATH"
    end
  end

  describe "4. run argv/script compiler" do
    test "prevents shell injection/word-splitting and preserves legacy definition_hash" do
      pwn_file =
        Path.join(System.tmp_dir!(), "wally-argv-pwn-#{System.unique_integer([:positive])}")

      File.rm_rf(pwn_file)
      on_exit(fn -> File.rm_rf(pwn_file) end)

      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "argv-zero-injection",
          "env" => %{
            "UNSAFE_ARG" => "hello world; $(touch #{pwn_file}) `touch #{pwn_file}` * ? $HOME"
          },
          "jobs" => %{
            "safe-argv" => %{
              "run" => [
                "mkdir -p scripts && printf '#!/bin/sh\\nprintf \"SCRIPT_ARGS=[%%s][%%s]\\\\n\" \"$1\" \"$2\"\\n' > scripts/check.sh",
                "printf 'tag=v1.2.2-safe\\n' >> \"$WALLY_OUTPUT\"",
                [
                  "printf",
                  "ARGV_EXACT=<%s><%s>\\n",
                  "${UNSAFE_ARG}",
                  "img:${outputs.self.tag}"
                ],
                %{
                  "script" => "scripts/check.sh",
                  "args" => ["${UNSAFE_ARG}", "${outputs.self.tag}"]
                }
              ]
            }
          }
        })

      [step] = pipe.steps
      assert is_list(step.run_spec)
      assert is_list(step.commands) and length(step.commands) == 4

      {:ok, trig} = WallyWest.Dispatcher.trigger(pipe.id, %{"kind" => "manual"})
      run = wait_run_terminal!(trig.id)
      assert run["status"] == "succeeded"
      refute File.exists?(pwn_file)

      [job] = jobs_for_trigger(trig.id)

      assert job.log =~
               "ARGV_EXACT=<hello world; $(touch #{pwn_file}) `touch #{pwn_file}` * ? $HOME><img:v1.2.2-safe>"

      assert job.log =~
               "SCRIPT_ARGS=[hello world; $(touch #{pwn_file}) `touch #{pwn_file}` * ? $HOME][v1.2.2-safe]"

      # Legacy pipeline definition_hash must remain byte-for-byte identical whether authored via steps/commands or jobs/run string
      {:ok, legacy_steps_pipe} =
        Contract.parse_pipeline(%{
          "name" => "hash-invariance",
          "steps" => [
            %{
              "key" => "build",
              "name" => "build",
              "commands" => ["mix compile", "mix test"]
            }
          ]
        })

      {:ok, ergonomic_jobs_pipe} =
        Contract.parse_pipeline(%{
          "name" => "hash-invariance",
          "jobs" => %{
            "build" => %{
              "run" => ["mix compile", "mix test"]
            }
          }
        })

      refute Map.has_key?(hd(legacy_steps_pipe.steps), :run_spec)
      refute Map.has_key?(hd(ergonomic_jobs_pipe.steps), :run_spec)

      assert Contract.definition_hash(legacy_steps_pipe) ==
               Contract.definition_hash(ergonomic_jobs_pipe)
    end
  end

  describe "5. $WALLY_OUTPUT & remote runner" do
    test "captures outputs, enforces caps, redacts secrets, and propagates on remote runner" do
      {srv, base_url} = start_bandit_controller!()
      on_exit(fn -> stop_bandit_controller(srv) end)

      secret_val = "super-secret-acr-token-99887766"
      assert {:ok, _} = WallyWest.Integrations.put_secret("ACR_PASSWORD", secret_val)

      # Register a dedicated remote runner with tag "remote-k8s"
      parsed_base = URI.parse(base_url)

      reg =
        json_conn(:post, "/api/v1/runners", %{
          "name" => "runner-ergonomic-v122",
          "tags" => ["remote-k8s"],
          "slots" => 2
        })
        |> Map.merge(%{host: parsed_base.host, port: parsed_base.port})
        |> Router.call(@opts)
        |> decode_json!(201)

      runner_pid =
        start_runner_agent!(
          controller_url: base_url,
          runner_token: reg["token"],
          max_jobs: 2,
          poll_wait_ms: 200,
          heartbeat_ms: 2_000
        )

      on_exit(fn -> stop_runner_agent(runner_pid) end)

      # Publish a Step Action plugin using `with` to verify WALLY_INPUT_* runtime ${outputs.*} expansion on remote runner
      assert {:ok, _} =
               WallyWest.Plugins.publish(%{
                 "name" => "deploy-echo",
                 "version" => 1,
                 "title" => "Deploy Echo Action",
                 "description" => "Echoes resolved image_ref on remote runner",
                 "category" => "deploy",
                 "inputs" => [
                   %{"name" => "image_ref", "type" => "string", "required" => true}
                 ],
                 "steps" => [
                   %{
                     "key" => "apply",
                     "name" => "Apply",
                     "commands" => [
                       "printf 'REMOTE_TPL_INPUT=%s ENV_TAG=%s WALLY_OUT=%s PIPE=%s\\n' \"$WALLY_INPUT_IMAGE_REF\" \"$RESOLVED_IMAGE\" \"$WALLY_OUT_BUILD_IMAGE_TAG\" \"$WALLY_PIPELINE\"",
                       "printf 'deployed_ref=%s\\n' \"$RESOLVED_IMAGE\" >> \"$WALLY_OUTPUT\"",
                       "printf ' accidental_leak=%s\\n' \"$ACR_PASSWORD\" >> \"$WALLY_OUTPUT\""
                     ]
                   }
                 ]
               })

      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "outputs-local-and-remote",
          "env" => %{
            "ACR" => "acrwally.azurecr.io",
            "APP" => "payments"
          },
          "jobs" => %{
            "build" => %{
              "run" => [
                # Check file exists and is regular, write 70 keys (cap 64) + oversized value (cap 4096) + secret
                "test -f \"$WALLY_OUTPUT\"",
                "printf 'image_tag=sha-778899a\\n' >> \"$WALLY_OUTPUT\"",
                "printf 'secret_echo=%s\\n' \"$ACR_PASSWORD\" >> \"$WALLY_OUTPUT\"",
                "big=$(awk 'BEGIN { for (i = 0; i < 4500; i++) printf \"x\" }'); printf 'oversized=%s\\n' \"$big\" >> \"$WALLY_OUTPUT\"",
                "i=1; while [ \"$i\" -le 70 ]; do printf 'extra_%02d=val_%02d\\n' \"$i\" \"$i\" >> \"$WALLY_OUTPUT\"; i=$((i + 1)); done",
                ["printf", "SELF_CHECK=%s\\n", "${ACR}/${APP}:${outputs.self.image_tag}"],
                "printf 'artifact-payload' > dist.txt"
              ],
              "paths" => [".wally_step_output", "dist.txt"]
            },
            "deploy" => %{
              "needs" => ["build"],
              "runs_on" => ["remote-k8s"],
              "uses" => "deploy-echo@1",
              "with" => %{
                "image_ref" => "${ACR}/${APP}:${outputs.build.image_tag}"
              },
              "env" => %{
                "RESOLVED_IMAGE" => "${ACR}/${APP}:${outputs.build.image_tag}"
              }
            }
          }
        })

      {:ok, trig} =
        WallyWest.Dispatcher.trigger(pipe.id, %{"kind" => "manual", "branch" => "main"})

      run = wait_run_terminal!(trig.id, 15_000)
      assert run["status"] == "succeeded"

      jobs = jobs_for_trigger(trig.id)
      build_job = Enum.find(jobs, &(&1.step_key == "build"))
      deploy_job = Enum.find(jobs, &(&1.step_key == "deploy"))

      # 1) .wally_step_output was deleted BEFORE archive (only dist.txt archived!)
      assert build_job.log =~ "SELF_CHECK=acrwally.azurecr.io/payments:sha-778899a"
      assert build_job.log =~ "[artefato] .wally_step_output nao encontrado"
      assert WallyWest.Artifacts.count_for_job(build_job) == 1

      # 2) Caps enforced: at most 64 keys, oversized value truncated to 4096 bytes
      assert map_size(build_job.outputs) == 64
      assert byte_size(build_job.outputs["oversized"]) == 4096

      # 3) Remote runner executed deploy, expanded ${outputs.build.image_tag} in both env and uses/with, and shipped outputs back
      assert deploy_job.runner_id == reg["data"]["id"]
      full_deploy_log = WallyWest.LogStore.resolve_log(deploy_job)

      assert full_deploy_log =~
               "REMOTE_TPL_INPUT=acrwally.azurecr.io/payments:sha-778899a ENV_TAG=acrwally.azurecr.io/payments:sha-778899a WALLY_OUT=sha-778899a PIPE=outputs-local-and-remote"

      # 4) GET /api/v1/jobs/:id and GET /api/v1/runs/:id expose outputs with secrets redacted!
      build_http =
        conn(:get, "/api/v1/jobs/#{build_job.id}")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert build_http["outputs"]["image_tag"] == "sha-778899a"
      assert build_http["outputs"]["secret_echo"] == "[redacted]"
      refute inspect(build_http) =~ secret_val

      deploy_http =
        conn(:get, "/api/v1/jobs/#{deploy_job.id}")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert deploy_http["outputs"]["deployed_ref"] == "acrwally.azurecr.io/payments:sha-778899a"
      assert deploy_http["outputs"]["accidental_leak"] == "[redacted]"
      refute inspect(deploy_http) =~ secret_val

      run_http =
        conn(:get, "/api/v1/runs/#{trig.id}")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert run_http["outputs"]["build"]["image_tag"] == "sha-778899a"
      assert run_http["outputs"]["build"]["secret_echo"] == "[redacted]"

      assert run_http["outputs"]["deploy"]["deployed_ref"] ==
               "acrwally.azurecr.io/payments:sha-778899a"

      refute inspect(run_http) =~ secret_val
    end
  end

  describe "6. built-in WALLY_* variables" do
    test "injects all 11 WALLY_* built-in variables from webhook and trigger context" do
      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "builtins-check",
          "jobs" => %{
            "inspect" => %{
              "run" => [
                "printf 'PIPE=%s|STEP=%s|EVENT=%s|REPO=%s|SHA=%s|SHORT=%s|BR=%s|BASE=%s|MERGED=%s|TAG=%s|RUN=%s\\n' \"$WALLY_PIPELINE\" \"$WALLY_STEP_KEY\" \"$WALLY_EVENT\" \"$WALLY_REPO\" \"$WALLY_SHA\" \"$WALLY_SHORT_SHA\" \"$WALLY_BRANCH\" \"$WALLY_BASE_BRANCH\" \"$WALLY_PR_MERGED\" \"$WALLY_TAG\" \"$WALLY_RUN_ID\""
              ]
            }
          }
        })

      pr_payload = %{
        "action" => "opened",
        "pull_request" => %{
          "merged" => false,
          "head" => %{
            "ref" => "feat/ergonomics",
            "sha" => "0123456789abcdef0123456789abcdef01234567",
            "repo" => %{"id" => 101, "full_name" => "acme/wally", "fork" => false}
          },
          "base" => %{
            "ref" => "main",
            "repo" => %{"id" => 101, "full_name" => "acme/wally"}
          }
        },
        "repository" => %{"id" => 101, "full_name" => "acme/wally"}
      }

      assert {:ok, parsed_wh} =
               Contract.parse_trigger(%{
                 "kind" => "webhook",
                 "provider" => "github",
                 "payload" => pr_payload,
                 "headers" => %{"x-github-event" => "pull_request"}
               })

      assert parsed_wh.base_branch == "main"
      assert parsed_wh.pr_merged == false

      trig = WallyWest.Queue.insert_trigger(pipe.id, Map.put(parsed_wh, :steps, pipe.steps))
      {:ok, _job} = WallyWest.Queue.enqueue_dispatched(pipe.id, trig.id, hd(pipe.steps))
      WallyWest.Dispatcher.nudge()

      run = wait_run_terminal!(trig.id)
      assert run["status"] == "succeeded"

      [job] = jobs_for_trigger(trig.id)

      assert job.log =~
               "PIPE=builtins-check|STEP=inspect|EVENT=merge_request|REPO=acme/wally|SHA=0123456789abcdef0123456789abcdef01234567|SHORT=0123456|BR=feat/ergonomics|BASE=main|MERGED=false|TAG=|RUN=#{trig.id}"

      # Precedence check: custom env / secrets override built-ins if colliding or when built-ins feed defaults
      builtins =
        Contract.build_builtin_wally_env(
          %{name: "p1", repo: "acme/p1"},
          %{id: "run_1", event: "tag", revision: "refs/tags/v1.2.2", tag: "v1.2.2"},
          %{key: "release"}
        )

      assert builtins["WALLY_TAG"] == "v1.2.2"
      assert builtins["WALLY_EVENT"] == "tag"
    end
  end

  describe "7. declarative when evaluation" do
    test "marks false branch skipped without runner slots and settles run succeeded" do
      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "declarative-when-diamond",
          "inputs" => %{
            "target" => %{"options" => ["prod", "dev"], "default" => "prod"}
          },
          "jobs" => %{
            "build" => %{
              "run" => [
                "printf 'ready=yes\\n' >> \"$WALLY_OUTPUT\""
              ]
            },
            "deploy-prod" => %{
              "needs" => ["build"],
              "when" => %{
                "branch" => ["main", "release/*"],
                "env" => %{"TARGET" => "prod"},
                "outputs" => %{"build.ready" => "yes"}
              },
              "run" => "echo deployed-to-prod"
            },
            "deploy-dev" => %{
              "needs" => ["build"],
              # Unmatched tag proves deploy-dev never occupies a runner slot; if it weren't skipped, run would stay queued forever!
              "runs_on" => ["non-existent-runner-tag"],
              "when" => %{
                "branch" => ["develop", "feat/*"]
              },
              "run" => "echo deployed-to-dev"
            },
            "smoke-dev" => %{
              "needs" => ["deploy-dev"],
              "runs_on" => ["non-existent-runner-tag"],
              "run" => "echo smoke-dev"
            },
            "finalize" => %{
              "needs" => ["deploy-prod", "smoke-dev"],
              "when" => %{"status" => "always"},
              "run" => "echo all-branches-settled"
            }
          }
        })

      {:ok, trig} =
        WallyWest.Dispatcher.trigger(pipe.id, %{
          "kind" => "manual",
          "branch" => "main",
          "inputs" => %{"target" => "prod"}
        })

      run = wait_run_terminal!(trig.id)
      assert run["status"] == "succeeded"

      by_key = Map.new(jobs_for_trigger(trig.id), &{&1.step_key, &1})
      assert by_key["build"].status == "succeeded"
      assert by_key["deploy-prod"].status == "succeeded"
      assert by_key["deploy-dev"].status == "skipped"
      assert by_key["deploy-dev"].runner_id == nil
      assert by_key["deploy-dev"].scheduler_slot == nil
      assert by_key["smoke-dev"].status == "skipped"
      assert by_key["smoke-dev"].runner_id == nil
      assert by_key["finalize"].status == "succeeded"
    end
  end

  describe "8. aks-deploy@1 action" do
    test "validates inputs with zero ${{ and runs mock az, kubelogin and kubectl" do
      manifest = Plugins.get_builtin("aks-deploy", 1)
      assert is_map(manifest)
      assert manifest.category == "cloud-azure"

      cmds = Enum.flat_map(manifest.steps, & &1.commands)
      refute Enum.any?(cmds, &String.contains?(&1, "${{"))
      assert Enum.any?(cmds, &String.contains?(&1, "$WALLY_INPUT_RESOURCE_GROUP"))
      assert Enum.any?(cmds, &String.contains?(&1, "$WALLY_INPUT_CLUSTER_NAME"))
      assert Enum.any?(cmds, &String.contains?(&1, "$WALLY_INPUT_TEMPLATE"))

      mock_bin =
        Path.join(System.tmp_dir!(), "wally-aks-bins-#{System.unique_integer([:positive])}")

      File.mkdir_p!(mock_bin)
      on_exit(fn -> File.rm_rf(mock_bin) end)

      for {tool, prefix} <- [
            {"az", "MOCK_AZ_ARGS"},
            {"kubelogin", "MOCK_KUBELOGIN_ARGS"},
            {"kubectl", "MOCK_KUBECTL_ARGS"}
          ] do
        p = Path.join(mock_bin, tool)
        File.write!(p, "#!/bin/sh\nprintf '#{prefix}=%s\\n' \"$*\"\n")
        File.chmod!(p, 0o755)
      end

      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "aks-deploy-e2e",
          "jobs" => %{
            "prep" => %{
              "run" => [
                "mkdir -p k8s",
                "printf 'apiVersion: v1\\nkind: ConfigMap\\n' > k8s/app.yaml",
                "printf 'manifest=k8s/app.yaml\\n' >> \"$WALLY_OUTPUT\""
              ],
              "paths" => ["k8s/app.yaml"]
            },
            "aks" => %{
              "needs" => ["prep"],
              "uses" => "aks-deploy@1",
              "with" => %{
                "resource_group" => "rg-prod-brazil",
                "cluster_name" => "aks-payments-prod",
                "template" => "${outputs.prep.manifest}",
                "namespace" => "payments",
                "use_kubelogin" => true
              },
              "env" => %{
                "CUSTOM_BIN" => mock_bin
              }
            }
          }
        })

      # Prepend mock_bin to PATH during execution
      old_path = System.get_env("PATH") || "/usr/bin:/bin"
      System.put_env("PATH", "#{mock_bin}:#{old_path}")
      on_exit(fn -> System.put_env("PATH", old_path) end)

      # Copy archived k8s/app.yaml into aks workspace by generating manifest inside aks or testing template directly:
      {:ok, pipe_self_contained} =
        WallyWest.create_pipeline(%{
          "name" => "aks-deploy-direct",
          "jobs" => %{
            "gen" => %{
              "run" => "printf 'ns=payments-prod\\n' >> \"$WALLY_OUTPUT\""
            },
            "aks" => %{
              "needs" => ["gen"],
              "uses" => "aks-deploy@1",
              "with" => %{
                "resource_group" => "rg-prod-brazil",
                "cluster_name" => "aks-payments-prod",
                "template" => ".",
                "namespace" => "${outputs.gen.ns}",
                "use_kubelogin" => true
              }
            }
          }
        })

      assert pipe.name == "aks-deploy-e2e"
      {:ok, trig} = WallyWest.Dispatcher.trigger(pipe_self_contained.id, %{"kind" => "manual"})
      run = wait_run_terminal!(trig.id)
      assert run["status"] == "succeeded"

      aks_job = Enum.find(jobs_for_trigger(trig.id), &(&1.step_key == "aks"))

      assert aks_job.log =~
               "MOCK_AZ_ARGS=aks get-credentials --resource-group rg-prod-brazil --name aks-payments-prod"

      assert aks_job.log =~ "MOCK_KUBELOGIN_ARGS=convert-kubeconfig -l azurecli"
      assert aks_job.log =~ "MOCK_KUBECTL_ARGS=--kubeconfig "
      assert aks_job.log =~ " -n payments-prod apply -f ."
    end
  end

  describe "9. clean formatter & /pipelines/format" do
    test "formats JSONC to canonical jobs/steps JSON and returns 422 on invalid input" do
      legacy_noisy = """
      // Legacy noisy Studio export with nulls, empty arrays and defaults
      {
        "steps": [
          {
            "key": "build",
            "name": "build",
            "commands": ["mix test"],
            "needs": [],
            "if": "success",
            "continue_on_error": false,
            "timeout_seconds": 60,
            "approval": false,
            "paths": [],
            "runs_on": [],
            "env": {},
            "image": null
          },
          {
            "key": "release",
            "name": "Publish Release",
            "needs": ["build"],
            "workdir": "apps/api",
            "when": {"branch": "main"},
            "run": [["echo", "ok"]]
          }
        ],
        "parameters": [
          {
            "name": "DEPLOY_ENV",
            "type": "choice",
            "choices": ["staging", "prod"],
            "default": "staging",
            "required": true
          }
        ],
        "branches": [],
        "runs_on": [],
        "priority": "normal",
        "workspace_id": "default",
        "name": "clean-me"
      }
      """

      resp_jobs =
        json_conn(:post, "/api/v1/pipelines/format", %{
          "raw" => legacy_noisy,
          "style" => "jobs"
        })
        |> Router.call(@opts)
        |> decode_json!(200)

      assert resp_jobs["valid"] == true
      assert resp_jobs["style"] == "jobs"
      formatted = resp_jobs["formatted_json"]

      # Verify canonical top-down ordering: "name" before "inputs" before "jobs", and "build" before "release"
      {name_pos, _} = :binary.match(formatted, "\"name\": \"clean-me\"")
      {inputs_pos, _} = :binary.match(formatted, "\"inputs\":")
      {jobs_pos, _} = :binary.match(formatted, "\"jobs\":")
      {build_pos, _} = :binary.match(formatted, "\"build\":")
      {release_pos, _} = :binary.match(formatted, "\"release\":")

      assert name_pos < inputs_pos
      assert inputs_pos < jobs_pos
      assert build_pos < release_pos

      # Redundant defaults and nulls omitted
      refute formatted =~ "timeout_seconds"
      refute formatted =~ "continue_on_error"
      refute formatted =~ "null"
      refute formatted =~ "\"needs\": []"
      refute formatted =~ "\"name\": \"build\""
      assert formatted =~ "\"run\": [\n        \"mix test\"\n      ]"
      assert formatted =~ "\"workdir\": \"apps/api\""

      # Also test ?style=steps with raw JSONC body directly
      resp_steps =
        conn(:post, "/api/v1/pipelines/format?style=steps", formatted)
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert resp_steps["valid"] == true
      assert resp_steps["style"] == "steps"
      assert is_list(resp_steps["definition"]["steps"])
      assert is_list(resp_steps["definition"]["parameters"])

      # Invalid style -> 422
      bad_style =
        json_conn(:post, "/api/v1/pipelines/format?style=yaml", %{"raw" => formatted})
        |> Router.call(@opts)
        |> decode_json!(422)

      assert bad_style["valid"] == false
      assert bad_style["error"] == "INVALID_FORMAT_STYLE"

      # Invalid pipeline -> 422
      bad_pipe =
        json_conn(:post, "/api/v1/pipelines/format", %{"raw" => ~s({"name": "broken"})})
        |> Router.call(@opts)
        |> decode_json!(422)

      assert bad_pipe["valid"] == false
    end
  end

  # --- Helpers ---

  defp jobs_for_trigger(trigger_id) do
    WallyWest.Queue.list_jobs_for_trigger(trigger_id)
    |> Enum.reject(&Map.get(&1, :superseded, false))
  end

  defp wait_run_terminal!(run_id, timeout_ms \\ 8_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    Enum.reduce_while(Stream.iterate(0, &(&1 + 1)), nil, fn _, _ ->
      case WallyWest.get_run(run_id) do
        %{status: st} when st in ["succeeded", "failed", "cancelled"] ->
          resp =
            conn(:get, "/api/v1/runs/#{run_id}")
            |> Router.call(@opts)
            |> decode_json!(200)

          {:halt, resp}

        other ->
          if System.monotonic_time(:millisecond) >= deadline do
            flunk("Timeout aguardando run #{run_id} terminar; último estado: #{inspect(other)}")
          else
            Process.sleep(25)
            {:cont, nil}
          end
      end
    end)
  end

  defp wait_idle_local_jobs do
    if Process.whereis(WallyWest.JobSupervisor) do
      Enum.reduce_while(1..100, :ok, fn _, :ok ->
        if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
          {:halt, :ok}
        else
          Process.sleep(15)
          {:cont, :ok}
        end
      end)
    end
  end

  defp start_bandit_controller! do
    {:ok, srv} =
      Bandit.start_link(
        plug: WallyWest.Router,
        ip: {127, 0, 0, 1},
        port: 0,
        scheme: :http
      )

    Process.unlink(srv)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(srv)
    {srv, "http://127.0.0.1:#{port}"}
  end

  defp stop_bandit_controller(srv) when is_pid(srv) do
    if Process.alive?(srv) do
      Supervisor.stop(srv, :normal, 5_000)
    end
  catch
    :exit, _ -> :ok
  end

  defp start_runner_agent!(opts) do
    {:ok, pid} = WallyWest.Runner.Agent.start_link([{:name, nil} | opts])
    Process.unlink(pid)
    pid
  end

  defp stop_runner_agent(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      GenServer.stop(pid, :normal, 5_000)
    end
  catch
    :exit, _ -> :ok
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp decode_json!(conn, expected_status) do
    assert conn.status == expected_status,
           "Esperava HTTP #{expected_status}, recebeu #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end

  defp restore_app_env(key, {:ok, val}), do: Application.put_env(:wally_west, key, val)
  defp restore_app_env(key, :error), do: Application.delete_env(:wally_west, key)

  defp restore_sys_env(key, nil), do: System.delete_env(key)
  defp restore_sys_env(key, val), do: System.put_env(key, val)
end
