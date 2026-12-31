defmodule WallyWest.Audit do
  @moduledoc """
  Trilha append-only de mudanças de configuração. Cada evento vira uma linha
  JSON em `audit.jsonl` no mesmo diretório do DETS da fila. O arquivo não é
  reescrito a cada evento e não entra no DETS de pipelines.
  """

  use GenServer

  @default_limit 50
  @max_limit 200
  @default_max_bytes 10 * 1024 * 1024
  @max_tail_window_bytes 10 * 1024 * 1024

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def path do
    case Application.get_env(:wally_west, :audit_path) do
      custom when is_binary(custom) and custom != "" ->
        custom

      _ ->
        Path.join(data_dir(), "audit.jsonl")
    end
  end

  def data_dir do
    store = Application.get_env(:wally_west, :store_path)

    if is_binary(store) and store != "" do
      Path.dirname(store)
    else
      "tmp"
    end
  end

  def actor_from_ctx(ctx) do
    identity = WallyWest.Gate.identity(ctx)
    id = blank_to_nil(identity.principal_id)
    email = blank_to_nil(identity.email)

    cond do
      is_nil(id) and is_nil(email) ->
        "system"

      true ->
        %{}
        |> maybe_put("id", id)
        |> maybe_put("email", email)
    end
  end

  def record(actor, action, resource, resource_id, before_hash, after_hash) do
    if Process.whereis(__MODULE__) do
      GenServer.call(
        __MODULE__,
        {:record, actor, action, resource, resource_id, before_hash, after_hash}
      )
    else
      :ok
    end
  end

  def list(params \\ %{}, opts \\ []) when is_map(params) and is_list(opts) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:list, params, opts})
    else
      {:ok, []}
    end
  end

  def max_bytes do
    case Application.get_env(:wally_west, :audit_max_bytes) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_max_bytes
    end
  end

  def rotated_path(base \\ path()) when is_binary(base), do: base <> ".1"

  def reset do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :reset)
    else
      :ok
    end
  end

  def pipeline_hash(pipeline) when is_map(pipeline) do
    hash = Map.get(pipeline, :definition_hash) || Map.get(pipeline, "definition_hash")

    if is_binary(hash) and hash != "" do
      hash
    else
      WallyWest.Contract.definition_hash(pipeline)
    end
  end

  def pipeline_hash(_), do: nil

  def bind_hash(pipeline) when is_map(pipeline) do
    base = %{
      "definition_hash" => pipeline_hash(pipeline),
      "origin" => stringify(Map.get(pipeline, :origin) || Map.get(pipeline, "origin")),
      "provider" => Map.get(pipeline, :provider) || Map.get(pipeline, "provider"),
      "repo" => Map.get(pipeline, :repo) || Map.get(pipeline, "repo")
    }

    file_path = Map.get(pipeline, :file_path) || Map.get(pipeline, "file_path")

    payload =
      if is_binary(file_path) and file_path not in ["", ".wally.json"] do
        Map.put(base, "file_path", file_path)
      else
        base
      end

    WallyWest.Contract.canonical_hash(payload)
  end

  def bind_hash(_), do: nil

  def secret_hash(nil), do: nil

  def secret_hash(meta) when is_map(meta) do
    WallyWest.Contract.canonical_hash(%{
      "branches" => Map.get(meta, "branches") || Map.get(meta, :branches) || [],
      "name" => Map.get(meta, "name") || Map.get(meta, :name),
      "pipelines" => Map.get(meta, "pipelines") || Map.get(meta, :pipelines) || [],
      "sha256_prefix" => Map.get(meta, "sha256_prefix") || Map.get(meta, :sha256_prefix),
      "type" => Map.get(meta, "type") || Map.get(meta, :type)
    })
  end

  def secret_hash(_), do: nil

  def public_hash(nil), do: nil

  def public_hash(meta) when is_map(meta) do
    meta
    |> stringify_keys()
    |> Map.drop([
      "token",
      "webhook_secret",
      "url",
      "signing_secret",
      "value",
      "secret",
      "client_secret"
    ])
    |> WallyWest.Contract.canonical_hash()
  end

  def public_hash(_), do: nil

  @impl true
  def init(:ok) do
    unless WallyWest.Storage.postgres?() do
      ensure_file()
    end

    {:ok, %{}}
  end

  @impl true
  def handle_call(
        {:record, actor, action, resource, resource_id, before_hash, after_hash},
        _from,
        state
      ) do
    event = %{
      "at" => utc_iso(),
      "actor" => normalize_actor(actor),
      "action" => to_string(action),
      "resource" => to_string(resource),
      "resource_id" => resource_id_to_string(resource_id),
      "before_hash" => hash_or_nil(before_hash),
      "after_hash" => hash_or_nil(after_hash)
    }

    if WallyWest.Storage.postgres?() do
      _ = WallyWest.Storage.Postgres.insert_audit_event(event)
    else
      :ok = append_line(event)
    end

    {:reply, :ok, state}
  end

  def handle_call({:list, params, opts}, _from, state) do
    events =
      if WallyWest.Storage.postgres?() do
        read_filtered_postgres(params, opts)
      else
        read_filtered(params, opts)
      end

    {:reply, {:ok, events}, state}
  end

  def handle_call(:reset, _from, state) do
    if WallyWest.Storage.postgres?() do
      if Code.ensure_loaded?(WallyWest.Storage.Postgres) and
           function_exported?(WallyWest.Storage.Postgres, :clear_audit_events, 0) do
        _ = apply(WallyWest.Storage.Postgres, :clear_audit_events, [])
      end

      _ = WallyWest.ColdArchive.reset()
      {:reply, :ok, state}
    else
      file = path()
      _ = File.rm(file)
      _ = File.rm(rotated_path(file))
      _ = WallyWest.ColdArchive.reset()
      ensure_file()
      {:reply, :ok, state}
    end
  end

  defp read_filtered_postgres(params, opts) do
    limit = parse_limit(param(params, "limit"))

    auth_filter =
      case Keyword.get(opts, :filter) do
        fun when is_function(fun, 1) -> fun
        _ -> fn _ -> true end
      end

    rows =
      case WallyWest.Storage.Postgres.list_audit_events(params, opts) do
        {:ok, list} when is_list(list) -> list
        list when is_list(list) -> list
        _ -> []
      end

    rows
    |> Enum.filter(auth_filter)
    |> Enum.take(limit)
  end

  defp append_line(event) do
    ensure_file()
    line = Jason.encode!(event) <> "\n"
    file = path()
    maybe_rotate(file, byte_size(line))

    case File.open(file, [:append, :utf8]) do
      {:ok, io} ->
        _ = :file.write(io, line)
        _ = :file.sync(io)
        _ = File.close(io)
        _ = File.chmod(file, 0o600)
        :ok

      {:error, _} ->
        :ok
    end
  end

  defp maybe_rotate(file, incoming_bytes) do
    cap = max_bytes()

    case File.stat(file) do
      {:ok, %File.Stat{type: :regular, size: size}}
      when size > 0 and size + incoming_bytes > cap ->
        rot = rotated_path(file)
        cold_active? = WallyWest.TieredStorage.cold_archive_enabled?()

        if cold_active? and File.regular?(rot) do
          _ = WallyWest.ColdArchive.archive_audit_segment(rot)
        end

        _ = File.rm(rot)

        case File.rename(file, rot) do
          :ok ->
            _ = File.chmod(rot, 0o600)

            if cold_active? do
              _ = WallyWest.ColdArchive.archive_audit_segment(rot)
            end

            ensure_file()

          {:error, _} ->
            :ok
        end

      _ ->
        :ok
    end
  end

  defp read_filtered(params, opts) do
    resource = blank_to_nil(param(params, "resource"))
    resource_id = blank_to_nil(param(params, "resource_id"))
    actor = blank_to_nil(param(params, "actor"))
    limit = parse_limit(param(params, "limit"))

    auth_filter =
      case Keyword.get(opts, :filter) do
        fun when is_function(fun, 1) -> fun
        _ -> fn _ -> true end
      end

    predicate = fn event ->
      match_field?(event["resource"], resource) and
        match_field?(event["resource_id"], resource_id) and
        actor_match?(event["actor"], actor) and
        auth_filter.(event)
    end

    file = path()
    window = min(max(max_bytes(), 65_536), @max_tail_window_bytes)
    primary = collect_from_file(file, window, predicate, limit, [])

    if length(primary) >= limit do
      primary
    else
      remaining = limit - length(primary)
      collect_from_file(rotated_path(file), window, predicate, remaining, primary)
    end
  end

  defp collect_from_file(_file, _max_bytes, _predicate, remaining, acc) when remaining <= 0 do
    acc
  end

  defp collect_from_file(file, max_bytes, predicate, remaining, acc) do
    lines = read_tail_lines(file, max_bytes)

    {matched, _left} =
      lines
      |> Enum.reverse()
      |> Enum.reduce_while({[], remaining}, fn line, {found, left} ->
        case decode_one(line) do
          {:ok, event} ->
            if predicate.(event) do
              next_found = [event | found]

              if left - 1 <= 0 do
                {:halt, {next_found, 0}}
              else
                {:cont, {next_found, left - 1}}
              end
            else
              {:cont, {found, left}}
            end

          :error ->
            {:cont, {found, left}}
        end
      end)

    acc ++ Enum.reverse(matched)
  end

  defp read_tail_lines(file, max_bytes) when is_binary(file) and is_integer(max_bytes) do
    case File.stat(file) do
      {:ok, %File.Stat{type: :regular, size: size}} when size > 0 ->
        case :file.open(file, [:read, :raw, :binary]) do
          {:ok, io} ->
            try do
              if size <= max_bytes do
                case :file.pread(io, 0, size) do
                  {:ok, chunk} -> String.split(chunk, "\n", trim: true)
                  _ -> []
                end
              else
                start = max(size - max_bytes - 1, 0)
                len = size - start

                case :file.pread(io, start, len) do
                  {:ok, chunk} ->
                    trimmed =
                      if start > 0 do
                        case :binary.split(chunk, "\n") do
                          [_partial, rest] -> rest
                          _ -> ""
                        end
                      else
                        chunk
                      end

                    String.split(trimmed, "\n", trim: true)

                  _ ->
                    []
                end
              end
            after
              _ = :file.close(io)
            end

          _ ->
            []
        end

      _ ->
        []
    end
  end

  defp decode_one(line) do
    case Jason.decode(line) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> :error
    end
  end

  defp match_field?(_value, nil), do: true
  defp match_field?(value, wanted), do: to_string(value || "") == wanted

  defp actor_match?(_actor, nil), do: true
  defp actor_match?(actor, wanted) when is_binary(actor), do: actor == wanted

  defp actor_match?(actor, wanted) when is_map(actor) do
    id = actor["id"] || actor[:id]
    email = actor["email"] || actor[:email]
    wanted == id or wanted == email
  end

  defp actor_match?(_, _), do: false

  defp parse_limit(nil), do: @default_limit
  defp parse_limit(""), do: @default_limit

  defp parse_limit(raw) when is_integer(raw) and raw >= 1, do: min(raw, @max_limit)
  defp parse_limit(raw) when is_integer(raw), do: @default_limit

  defp parse_limit(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} when n >= 1 -> min(n, @max_limit)
      _ -> @default_limit
    end
  end

  defp parse_limit(_), do: @default_limit

  defp ensure_file do
    file = path()
    dir = Path.dirname(file)
    _ = File.mkdir_p(dir)

    unless File.exists?(file) do
      case File.write(file, "") do
        :ok -> _ = File.chmod(file, 0o600)
        {:error, _} -> :ok
      end
    end

    :ok
  end

  defp utc_iso do
    WallyWest.Clock.utc_now()
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp normalize_actor("system"), do: "system"
  defp normalize_actor(:system), do: "system"
  defp normalize_actor(nil), do: "system"

  defp normalize_actor(actor) when is_map(actor) do
    id = blank_to_nil(actor["id"] || actor[:id] || actor["principal_id"] || actor[:principal_id])
    email = blank_to_nil(actor["email"] || actor[:email])

    cond do
      is_nil(id) and is_nil(email) -> "system"
      true -> %{} |> maybe_put("id", id) |> maybe_put("email", email)
    end
  end

  defp normalize_actor(_), do: "system"

  defp hash_or_nil(hash) when is_binary(hash) and hash != "", do: hash
  defp hash_or_nil(_), do: nil

  defp resource_id_to_string(nil), do: ""
  defp resource_id_to_string(id), do: to_string(id)

  defp stringify(nil), do: nil
  defp stringify(value) when is_atom(value), do: Atom.to_string(value)
  defp stringify(value) when is_binary(value), do: value
  defp stringify(value), do: to_string(value)

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), stringify_value(value)} end)
  end

  defp stringify_value(%DateTime{} = value), do: DateTime.to_iso8601(value)

  defp stringify_value(value) when is_map(value) and not is_struct(value),
    do: stringify_keys(value)

  defp stringify_value(value) when is_list(value), do: Enum.map(value, &stringify_value/1)

  defp stringify_value(value) when is_atom(value) and value not in [true, false, nil],
    do: Atom.to_string(value)

  defp stringify_value(value), do: value

  defp param(params, key) when is_binary(key) do
    Map.get(params, key)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank_to_nil(value), do: value
end
