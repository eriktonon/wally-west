defmodule WallyWest.CacheG03Test do
  use ExUnit.Case, async: false

  @token "glpat-test-token-value"

  setup do
    cache_dir = Path.join(System.tmp_dir!(), "wally-g03-cache-" <> WallyWest.Ids.new())
    object_dir = Path.join(System.tmp_dir!(), "wally-g03-scm-" <> WallyWest.Ids.new())
    previous_cache = Application.get_env(:wally_west, :cache_dir)
    previous_max = Application.get_env(:wally_west, :cache_max_bytes)
    previous_objects = Application.get_env(:wally_west, :scm_object_dir)

    Application.put_env(:wally_west, :cache_dir, cache_dir)
    Application.put_env(:wally_west, :scm_object_dir, object_dir)
    File.mkdir_p!(cache_dir)

    on_exit(fn ->
      restore_env(:cache_dir, previous_cache)
      restore_env(:cache_max_bytes, previous_max)
      restore_env(:scm_object_dir, previous_objects)
      File.rm_rf(cache_dir)
      File.rm_rf(object_dir)
    end)

    {:ok, cache_dir: cache_dir, object_dir: object_dir}
  end

  test "step sem cache não muda métrica nem o log" do
    hits = counter("wally_cache_hits_total")
    misses = counter("wally_cache_misses_total")

    result =
      WallyWest.Sandbox.run(%{
        commands: ["echo wally-plain"],
        timeout_seconds: 10,
        source: nil
      })

    assert result.status == "succeeded"
    assert result.log =~ "wally-plain"
    refute result.log =~ "[cache]"
    assert counter("wally_cache_hits_total") == hits
    assert counter("wally_cache_misses_total") == misses
  end

  test "mesmo lockfile restaura; lockfile diferente e outra pipeline são miss" do
    hits = counter("wally_cache_hits_total")
    misses = counter("wally_cache_misses_total")
    step = cache_step()
    first = workdir("lock-v1")
    write_tree(first, "payload-v1")

    assert {:miss, :absent_entry} = WallyWest.Cache.restore(step, first, "pipe-a")
    assert :ok = WallyWest.Cache.save(step, first, "pipe-a")
    assert counter("wally_cache_misses_total") == misses + 1
    assert counter("wally_cache_hits_total") == hits

    second = workdir("lock-v1")
    File.rm_rf(Path.join(second, "node_modules"))
    assert {:hit, _hash} = WallyWest.Cache.restore(step, second, "pipe-a")
    assert File.read!(Path.join(second, "node_modules/pkg/index.js")) == "payload-v1"
    assert counter("wally_cache_hits_total") == hits + 1
    assert counter("wally_cache_misses_total") == misses + 1

    changed = workdir("lock-v2")
    assert {:miss, :absent_entry} = WallyWest.Cache.restore(step, changed, "pipe-a")
    refute File.exists?(Path.join(changed, "node_modules/pkg/index.js"))

    other = workdir("lock-v1")
    assert {:miss, :absent_entry} = WallyWest.Cache.restore(step, other, "pipe-b")
    refute File.exists?(Path.join(other, "node_modules/pkg/index.js"))
  end

  test "arquivo de chave ausente é miss e não grava" do
    step = cache_step()
    dir = Path.join(System.tmp_dir!(), "wally-g03-nokey-" <> WallyWest.Ids.new())
    File.mkdir_p!(dir)
    File.mkdir_p!(Path.join(dir, "node_modules/pkg"))
    File.write!(Path.join(dir, "node_modules/pkg/index.js"), "orphan")

    assert {:miss, :absent_key} = WallyWest.Cache.restore(step, dir, "pipe-a")
    assert :miss = WallyWest.Cache.save(step, dir, "pipe-a")
    assert File.ls!(WallyWest.Cache.base_dir()) == []
  end

  test "symlink para fora do workspace é recusado" do
    parent = Path.join(System.tmp_dir!(), "wally-g03-link-" <> WallyWest.Ids.new())
    outside = Path.join(parent, "outside")
    work = Path.join(parent, "work")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "secret.txt"), "TOP-SECRET-G03")
    File.mkdir_p!(work)
    File.write!(Path.join(work, "package-lock.json"), "lock-v1")
    File.ln_s!(outside, Path.join(work, "node_modules"))

    assert {:error, :symlink_escape} =
             WallyWest.Cache.save(cache_step(), work, "pipe-a")

    refute tree_contains?(WallyWest.Cache.base_dir(), "TOP-SECRET-G03")
    assert File.read!(Path.join(outside, "secret.txt")) == "TOP-SECRET-G03"

    {:ok, hash} = WallyWest.Cache.key_digest(work, ["package-lock.json"], "pipe-a")
    entry = Path.join([WallyWest.Cache.base_dir(), "pipe-a", hash])
    File.mkdir_p!(Path.join(entry, "node_modules"))
    File.ln_s!("/etc/passwd", Path.join(entry, "node_modules/passwd"))
    File.write!(Path.join(entry, ".wally-ready"), "ok")
    clean = workdir("lock-v1")

    assert {:error, :symlink_escape} = WallyWest.Cache.restore(cache_step(), clean, "pipe-a")
    refute File.exists?(Path.join(clean, "node_modules/passwd"))
  end

  test "teto global remove o mais antigo e não apaga outra pipeline para caber um cache grande demais" do
    Application.put_env(:wally_west, :cache_max_bytes, 100)
    small = cache_step()

    first = workdir("lock-a")
    write_bytes(first, 60)
    assert :ok = WallyWest.Cache.save(small, first, "pipe-old")
    old_entry = lone_entry("pipe-old")
    assert :ok = File.touch(old_entry, {{2020, 1, 1}, {0, 0, 0}})

    second = workdir("lock-b")
    write_bytes(second, 60)
    assert :ok = WallyWest.Cache.save(small, second, "pipe-new")
    refute File.exists?(old_entry)
    assert File.dir?(lone_entry("pipe-new"))

    huge = workdir("lock-huge")
    write_bytes(huge, 400)
    assert :dropped = WallyWest.Cache.save(small, huge, "pipe-huge")
    assert File.dir?(lone_entry("pipe-new"))
    refute File.dir?(Path.join(WallyWest.Cache.base_dir(), "pipe-huge"))
  end

  test "contrato, OpenAPI e o guia publicam cache; path ilegal continua INVALID_PATH" do
    base = pipeline_attrs(nil)

    cached =
      pipeline_attrs(%{
        "key_files" => [" package-lock.json "],
        "paths" => ["node_modules", ".npm"]
      })

    assert {:ok, plain} = WallyWest.Contract.parse_pipeline(base)
    assert {:ok, with_cache} = WallyWest.Contract.parse_pipeline(cached)
    refute Map.has_key?(hd(plain.steps), :cache)

    assert hd(with_cache.steps).cache == %{
             key_files: ["package-lock.json"],
             paths: ["node_modules", ".npm"]
           }

    assert WallyWest.Contract.definition_hash(plain) !=
             WallyWest.Contract.definition_hash(with_cache)

    assert {:error, :invalid_path} =
             WallyWest.Contract.parse_pipeline(
               pipeline_attrs(%{"key_files" => ["../x"], "paths" => ["a"]})
             )

    assert {:error, :invalid_path} =
             WallyWest.Contract.parse_pipeline(
               pipeline_attrs(%{"key_files" => ["package-lock.json"], "paths" => ["/etc/passwd"]})
             )

    spec = WallyWest.openapi_spec()

    assert get_in(spec, [
             "components",
             "schemas",
             "PipelineStep",
             "properties",
             "cache",
             "required"
           ]) == ["key_files", "paths"]

    guide = File.read!("docs/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md")
    assert guide =~ "wally_cache_hits_total"
    assert guide =~ "WALLY_CACHE_DIR"
    checkout = File.read!("docs/03-guia-de-steps-e-dag/02-step-checkout-scm.md")
    assert checkout =~ "git clone --no-hardlinks"
    body = WallyWest.Metrics.render()
    assert body =~ "wally_cache_hits_total "
    assert body =~ "wally_cache_misses_total "
  end

  test "segunda execução do sandbox restaura sem contar miss de novo" do
    misses = counter("wally_cache_misses_total")
    hits = counter("wally_cache_hits_total")
    step = sandbox_step("pipe-sandbox")

    first = WallyWest.Sandbox.run(step, runner: &seed_checkout/1, env: gitlab_env())
    assert first.status == "succeeded"
    assert first.log =~ "[cache] miss"
    assert first.log =~ "[cache] gravado"
    assert first.log =~ ~r/(?m)^MISS$/
    assert counter("wally_cache_misses_total") == misses + 1

    second = WallyWest.Sandbox.run(step, runner: &seed_checkout/1, env: gitlab_env())
    assert second.status == "succeeded"
    assert second.log =~ "[cache] hit"
    assert second.log =~ ~r/(?m)^HIT$/
    refute second.log =~ ~r/(?m)^MISS$/
    refute second.log =~ "[cache] miss"
    assert counter("wally_cache_hits_total") == hits + 1
    assert counter("wally_cache_misses_total") == misses + 1
  end

  test "segundo checkout da mesma run não faz fetch; outra run faz" do
    parent = self()

    runner = fn plan ->
      send(
        parent,
        {:plan, plan.phase, List.flatten(plan.git_invocations), plan.git_env, plan.workdir}
      )

      if plan.phase == :populate do
        File.mkdir_p!(plan.workdir)
      end

      :ok
    end

    opts = [
      env: gitlab_env(),
      commands: ["echo ok"],
      runner: runner,
      run_id: "run-g03-one"
    ]

    source = %{provider: "gitlab", repo: "acme/app", revision: "abc123def456"}
    assert {:ok, first} = WallyWest.Scm.materialize(source, opts)
    assert {:ok, second} = WallyWest.Scm.materialize(source, opts)
    assert first.workdir != second.workdir

    assert_receive {:plan, :populate, populate_args, _env, _dir}
    assert "fetch" in populate_args
    assert_receive {:plan, :reuse, first_clone, first_env, _}
    assert "clone" in first_clone
    assert "--no-hardlinks" in first_clone
    refute "fetch" in first_clone

    refute Enum.any?(first_env, fn {_key, value} ->
             is_binary(value) and String.contains?(value, @token)
           end)

    assert_receive {:plan, :reuse, second_clone, _env, _}
    refute "fetch" in second_clone
    refute Enum.any?(second_clone, &String.contains?(&1, "192.168.10.20"))

    assert {:ok, _} =
             WallyWest.Scm.materialize(source, Keyword.put(opts, :run_id, "run-g03-two"))

    assert_receive {:plan, :populate, again, _, _}
    assert "fetch" in again
  end

  test "dois checkouts paralelos da mesma run compartilham um fetch" do
    parent = self()

    runner = fn plan ->
      send(parent, {:phase, plan.phase})

      if plan.phase == :populate do
        File.mkdir_p!(plan.workdir)
        Process.sleep(40)
      end

      :ok
    end

    source = %{provider: "gitlab", repo: "acme/app", revision: "abc123def456"}

    opts = [
      env: gitlab_env(),
      commands: ["echo ok"],
      runner: runner,
      run_id: "run-g03-parallel"
    ]

    left = Task.async(fn -> WallyWest.Scm.materialize(source, opts) end)
    right = Task.async(fn -> WallyWest.Scm.materialize(source, opts) end)
    assert {:ok, _} = Task.await(left)
    assert {:ok, _} = Task.await(right)
    phases = collect_phases([])
    assert Enum.count(phases, &(&1 == :populate)) == 1
    assert Enum.count(phases, &(&1 == :reuse)) == 2
  end

  test "git clone --no-hardlinks copia o espelho sem falar com a rede" do
    git = System.find_executable("git")
    assert is_binary(git)
    root = Path.join(System.tmp_dir!(), "wally-g03-git-" <> WallyWest.Ids.new())
    src = Path.join(root, "src")
    dst = Path.join(root, "dst")
    File.mkdir_p!(src)

    assert {_, 0} = System.cmd(git, ["init", "--quiet", src])
    assert {_, 0} = System.cmd(git, ["-C", src, "config", "user.email", "wally@example.com"])
    assert {_, 0} = System.cmd(git, ["-C", src, "config", "user.name", "wally"])
    File.write!(Path.join(src, "README"), "v1\n")
    assert {_, 0} = System.cmd(git, ["-C", src, "add", "README"])
    assert {_, 0} = System.cmd(git, ["-C", src, "commit", "-m", "init"])

    assert :ok =
             WallyWest.Scm.run_git(%{
               git_invocations: [["clone", "--no-hardlinks", src, dst]],
               git_env: [
                 {"PATH", System.get_env("PATH")},
                 {"HOME", root},
                 {"GIT_TERMINAL_PROMPT", "0"}
               ],
               workdir: dst,
               timeout_seconds: 30
             })

    assert File.read!(Path.join(dst, "README")) == "v1\n"
    {remote, 0} = System.cmd(git, ["-C", dst, "remote", "-v"])
    assert remote =~ src
    refute remote =~ "://"
  end

  test "o sandbox da run repassa o trigger e o segundo step não busca na rede" do
    pipeline =
      WallyWest.create_pipeline(%{
        "name" => "g03-checkout-#{System.unique_integer([:positive])}",
        "steps" => [
          %{
            "key" => "one",
            "name" => "One",
            "commands" => ["echo one"],
            "needs" => [],
            "source" => %{
              "provider" => "gitlab",
              "repo" => "acme/app",
              "revision" => "abc123def456"
            }
          },
          %{
            "key" => "two",
            "name" => "Two",
            "commands" => ["echo two"],
            "needs" => ["one"],
            "source" => %{
              "provider" => "gitlab",
              "repo" => "acme/app",
              "revision" => "abc123def456"
            }
          }
        ]
      })

    assert {:ok, pipeline} = pipeline

    trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    on_exit(fn -> WallyWest.delete_pipeline(pipeline.id) end)

    parent = self()

    runner = fn plan ->
      send(parent, {:job_plan, plan.phase, List.flatten(plan.git_invocations)})
      if plan.phase == :populate, do: File.mkdir_p!(plan.workdir)
      :ok
    end

    Enum.each(pipeline.steps, fn step ->
      job = WallyWest.Queue.enqueue(pipeline, trigger, step)

      WallyWest.Queue.finish(job.id, %{
        status: "succeeded",
        exit_code: 0,
        log: "",
        error: nil,
        source_status: nil
      })

      result = WallyWest.Sandbox.run(job, env: gitlab_env(), runner: runner)
      assert result.status == "succeeded"
      assert result.source_status == "cloned"
    end)

    assert_receive {:job_plan, :populate, args}
    assert "fetch" in args
    assert_receive {:job_plan, :reuse, _}
    assert_receive {:job_plan, :reuse, second}
    refute "fetch" in second
    refute_receive {:job_plan, :populate, _}
  end

  defp pipeline_attrs(cache) do
    step = %{
      "key" => "build",
      "name" => "Build",
      "commands" => ["echo ok"],
      "needs" => []
    }

    step = if cache, do: Map.put(step, "cache", cache), else: step
    %{"name" => "g03", "steps" => [step]}
  end

  defp cache_step do
    %{
      commands: ["echo ok"],
      cache: %{key_files: ["package-lock.json"], paths: ["node_modules"]}
    }
  end

  defp sandbox_step(pipeline_id) do
    %{
      commands: [
        "if [ -f node_modules/pkg/index.js ]; then echo HIT; else echo MISS; mkdir -p node_modules/pkg; echo payload > node_modules/pkg/index.js; fi"
      ],
      timeout_seconds: 20,
      pipeline_id: pipeline_id,
      cache: %{key_files: ["package-lock.json"], paths: ["node_modules"]},
      source: %{provider: "gitlab", repo: "acme/app", revision: "abc123def456"}
    }
  end

  defp seed_checkout(plan) do
    File.mkdir_p!(plan.workdir)
    File.write!(Path.join(plan.workdir, "package-lock.json"), "lock-v1")
    :ok
  end

  defp gitlab_env do
    %{"WALLY_GITLAB_URL" => "http://192.168.10.20", "WALLY_GITLAB_TOKEN" => @token}
  end

  defp workdir(lock) do
    dir = Path.join(System.tmp_dir!(), "wally-g03-work-" <> WallyWest.Ids.new())
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "package-lock.json"), lock)
    dir
  end

  defp write_tree(dir, payload) do
    File.mkdir_p!(Path.join(dir, "node_modules/pkg"))
    File.write!(Path.join(dir, "node_modules/pkg/index.js"), payload)
  end

  defp write_bytes(dir, size) do
    File.mkdir_p!(Path.join(dir, "node_modules"))
    File.write!(Path.join(dir, "node_modules/blob.bin"), :binary.copy("a", size))
  end

  defp lone_entry(pipeline_id) do
    pipe = Path.join(WallyWest.Cache.base_dir(), pipeline_id)
    [hash] = File.ls!(pipe)
    Path.join(pipe, hash)
  end

  defp tree_contains?(root, needle) do
    case File.ls(root) do
      {:ok, entries} ->
        Enum.any?(entries, fn entry ->
          path = Path.join(root, entry)

          case File.lstat(path) do
            {:ok, %File.Stat{type: :directory}} ->
              tree_contains?(path, needle)

            {:ok, %File.Stat{type: :regular}} ->
              File.read!(path) =~ needle

            _ ->
              false
          end
        end)

      _ ->
        false
    end
  end

  defp counter(name) do
    body = WallyWest.Metrics.render()
    [_, value] = Regex.run(~r/#{Regex.escape(name)} (\d+)/, body)
    String.to_integer(value)
  end

  defp collect_phases(acc) do
    receive do
      {:phase, phase} -> collect_phases([phase | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp restore_env(key, nil), do: Application.delete_env(:wally_west, key)
  defp restore_env(key, value), do: Application.put_env(:wally_west, key, value)
end
