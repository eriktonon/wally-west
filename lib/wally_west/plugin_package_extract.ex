defmodule WallyWest.PluginPackageExtract do
  @moduledoc """
  Extração segura de pacotes `.tgz` de plugins em 3 fases totalmente em memória
  (ADR-119 §4.4, Emendas E-07 e E-08, testes T-15..T-17).
  É PROIBIDO usar `:erl_tar.extract/2` com `{:cwd, dir}`.
  """

  @max_inflate_bytes 21 * 1024 * 1024
  @max_unpacked_bytes 20 * 1024 * 1024
  @max_files 200
  @max_file_bytes 5 * 1024 * 1024
  @max_entry_bytes 2 * 1024 * 1024
  @max_path_length 128
  @max_path_segments 8

  @segment_regex ~r/\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/

  @content_types %{
    ".js" => "text/javascript; charset=utf-8",
    ".css" => "text/css; charset=utf-8",
    ".json" => "application/json",
    ".svg" => "image/svg+xml",
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".webp" => "image/webp",
    ".woff2" => "font/woff2",
    ".txt" => "text/plain; charset=utf-8"
  }

  @secret_patterns [
    ~r/AKIA[0-9A-Z]{16}/,
    ~r/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----/,
    ~r/wally_plg_[0-9a-f]{8}_[A-Za-z0-9_-]{16,}/,
    ~r/\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/
  ]

  def content_type_for_ext(ext), do: Map.get(@content_types, String.downcase(ext))

  @doc """
  Remove diretórios `.staging-*` órfãos em `<data_dir>/plugins/`.
  """
  def sweep_staging(plugins_root) when is_binary(plugins_root) do
    case File.ls(plugins_root) do
      {:ok, entries} ->
        Enum.each(entries, fn name ->
          if String.starts_with?(name, ".staging-") do
            _ = File.rm_rf(Path.join(plugins_root, name))
          end
        end)

        :ok

      _ ->
        :ok
    end
  end

  @doc """
  Inspeciona e valida integralmente um pacote `.tgz` em memória (fases 1..3 + manifesto + assets)
  sem escrever em disco. Retorna `{:ok, %{manifest: manifest, asset_map: asset_map, pkg_sha256: sha}}`
  ou `{:error, code, details}`.
  """
  def inspect_package(tgz_bytes) when is_binary(tgz_bytes) do
    pkg_sha256 = :crypto.hash(:sha256, tgz_bytes) |> Base.encode16(case: :lower)

    with {:ok, tar_bin} <- phase1_safe_gunzip(tgz_bytes),
         {:ok, declared_sizes} <- phase2_validate_tar_table(tar_bin),
         {:ok, files_map} <- phase3_extract_memory(tar_bin, declared_sizes),
         {:ok, manifest} <- validate_manifest_from_files(files_map),
         {:ok, asset_map} <- validate_closed_package_and_contents(manifest, files_map) do
      {:ok, %{manifest: manifest, asset_map: asset_map, pkg_sha256: pkg_sha256}}
    else
      {:error, code, details} -> {:error, code, details}
      {:error, code} -> {:error, code, []}
    end
  end

  @doc """
  Executa as 3 fases:
  1. Inflate limitado com `:zlib.safeInflate/2` até 21 MiB (recusa gzip multi-membro / trailing bytes)
  2. `:erl_tar.table/2` sobre o tar em memória validando TODAS as entradas antes de qualquer I/O
  3. `:erl_tar.extract({:binary, tar}, [:memory])`, validação do manifesto, hashes, conteúdo e
     gravação segura em `staging_dir` (`0700`) com `File.open(..., [:write, :exclusive, :binary])` (`0600`).
  """
  def extract_and_validate(tgz_bytes, pkg_sha256, staging_dir)
      when is_binary(tgz_bytes) and is_binary(pkg_sha256) and is_binary(staging_dir) do
    with {:ok, tar_bin} <- phase1_safe_gunzip(tgz_bytes),
         {:ok, declared_sizes} <- phase2_validate_tar_table(tar_bin),
         {:ok, files_map} <- phase3_extract_memory(tar_bin, declared_sizes),
         {:ok, manifest} <- validate_manifest_from_files(files_map),
         {:ok, asset_map} <- validate_closed_package_and_contents(manifest, files_map),
         :ok <- write_to_staging(staging_dir, files_map, pkg_sha256) do
      {:ok, %{manifest: manifest, asset_map: asset_map}}
    else
      {:error, code, details} ->
        _ = File.rm_rf(staging_dir)
        {:error, code, details}

      {:error, code} ->
        _ = File.rm_rf(staging_dir)
        {:error, code, []}
    end
  end

  # --- Fase 1: Inflate limitado (:zlib.safeInflate/2) ---

  defp phase1_safe_gunzip(tgz_bytes) do
    z = :zlib.open()

    try do
      # windowBits = 31 (15 + 16) habilita decodificação gzip estrita
      :ok = :zlib.inflateInit(z, 31)
      inflate_loop(z, tgz_bytes, [], 0, true)
    rescue
      _ -> {:error, :invalid_package}
    after
      _ =
        try do
          :zlib.inflateEnd(z)
        rescue
          _ -> :ok
        end

      _ =
        try do
          :zlib.close(z)
        rescue
          _ -> :ok
        end
    end
  end

  defp inflate_loop(z, input, chunks, acc_bytes, first?) do
    res =
      if first? do
        :zlib.safeInflate(z, input)
      else
        :zlib.safeInflate(z, [])
      end

    case res do
      {tag, iolist} when tag in [:continue, :more] ->
        bin = IO.iodata_to_binary(iolist)
        next = acc_bytes + byte_size(bin)

        if next > @max_inflate_bytes do
          {:error, :package_unpacked_too_large}
        else
          inflate_loop(z, <<>>, [bin | chunks], next, false)
        end

      {:finished, iolist} ->
        bin = IO.iodata_to_binary(iolist)
        next = acc_bytes + byte_size(bin)

        cond do
          next > @max_inflate_bytes ->
            {:error, :package_unpacked_too_large}

          has_trailing_gzip_bytes?(z, tgz_bytes_unused_check(z)) ->
            {:error, :invalid_package}

          true ->
            {:ok, chunks |> then(&[bin | &1]) |> Enum.reverse() |> IO.iodata_to_binary()}
        end
    end
  end

  defp tgz_bytes_unused_check(z) do
    # Em OTP 27, `:zlib.inflateGetDictionary/1` não retorna unused; verificamos se chamar
    # `:zlib.safeInflate(z, [])` ou reset encontra dados extras. Para detectar gzip multi-membro
    # com precisão, checamos se há segundo membro via novo inflateInit após :finished não é
    # trivial sem byte offset — usamos `:zlib.inflateChunk` não, verificamos assinatura gzip
    # via `:zlib.getBufSize` não. OTP 27 `:zlib.safeInflate/2` consome exatamente 1 membro e
    # retorna {:finished, _}; se tentarmos `:zlib.inflateReset(z)` + `safeInflate(z, [])`,
    # se sobraram bytes no buffer interno do z_stream ele tenta inflar o próximo membro!
    try do
      :ok = :zlib.inflateReset(z)

      case :zlib.safeInflate(z, []) do
        {:finished, []} -> false
        {:more, []} -> false
        {:more, _} -> true
        {:finished, _} -> true
      end
    rescue
      # Erro de data_error indica bytes trailing inválidos após o membro gzip!
      ErlangError -> true
    end
  end

  defp has_trailing_gzip_bytes?(_z, true), do: true
  defp has_trailing_gzip_bytes?(_z, false), do: false

  # --- Fase 2: :erl_tar.table/2 em memória ---

  defp phase2_validate_tar_table(tar_bin) do
    case :erl_tar.table({:binary, tar_bin}, [:verbose]) do
      {:ok, entries} when is_list(entries) ->
        validate_table_entries(entries, %{}, MapSet.new(), 0, 0)

      _ ->
        {:error, :invalid_package}
    end
  end

  defp validate_table_entries([], declared_sizes, _seen_lower, _file_count, _total_size) do
    {:ok, declared_sizes}
  end

  defp validate_table_entries([entry | rest], declared_sizes, seen_lower, file_count, total_size) do
    {raw_name, type, size} = parse_table_entry(entry)

    cond do
      type not in [:regular, :directory] ->
        {:error, :forbidden_entry_type}

      not is_binary(raw_name) or not String.valid?(raw_name) ->
        {:error, :invalid_package}

      true ->
        case validate_tar_path(raw_name, type) do
          {:ok, :root_dir} ->
            validate_table_entries(rest, declared_sizes, seen_lower, file_count, total_size)

          {:ok, clean_path} ->
            lower = String.downcase(clean_path)

            cond do
              MapSet.member?(seen_lower, lower) ->
                {:error, :invalid_package}

              type == :directory ->
                validate_table_entries(
                  rest,
                  declared_sizes,
                  MapSet.put(seen_lower, lower),
                  file_count,
                  total_size
                )

              file_count + 1 > @max_files ->
                {:error, :too_many_files}

              not is_integer(size) or size < 0 or size > @max_file_bytes ->
                {:error, :file_too_large}

              total_size + size > @max_unpacked_bytes ->
                {:error, :package_unpacked_too_large}

              true ->
                validate_table_entries(
                  rest,
                  Map.put(declared_sizes, clean_path, size),
                  MapSet.put(seen_lower, lower),
                  file_count + 1,
                  total_size + size
                )
            end

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp parse_table_entry({name, type, size, _mtime, _mode, _uid, _gid}) do
    bin_name =
      case name do
        n when is_list(n) ->
          try do
            :unicode.characters_to_binary(n)
          rescue
            _ -> nil
          end

        n when is_binary(n) ->
          n

        _ ->
          nil
      end

    {bin_name, type, size}
  end

  defp parse_table_entry(_), do: {nil, :unknown, 0}

  defp validate_tar_path(raw_name, type) do
    cond do
      raw_name == "" ->
        {:error, :invalid_package}

      String.contains?(raw_name, <<0>>) or String.contains?(raw_name, "\\") ->
        {:error, :path_traversal}

      String.starts_with?(raw_name, "/") ->
        {:error, :path_traversal}

      String.starts_with?(raw_name, "./") or raw_name == "." ->
        if type == :directory and raw_name in [".", "./"] do
          {:ok, :root_dir}
        else
          {:error, :path_traversal}
        end

      String.contains?(raw_name, "//") ->
        {:error, :path_traversal}

      true ->
        normalized =
          if type == :directory do
            String.trim_trailing(raw_name, "/")
          else
            raw_name
          end

        cond do
          normalized == "" ->
            {:error, :invalid_package}

          byte_size(normalized) > @max_path_length ->
            {:error, :invalid_package}

          true ->
            segments = String.split(normalized, "/")

            cond do
              length(segments) > @max_path_segments ->
                {:error, :invalid_package}

              Enum.any?(segments, &(&1 in ["", ".", ".."])) ->
                {:error, :path_traversal}

              Enum.any?(segments, &String.starts_with?(&1, ".")) ->
                {:error, :invalid_package}

              not Enum.all?(segments, &Regex.match?(@segment_regex, &1)) ->
                {:error, :invalid_package}

              true ->
                {:ok, Enum.join(segments, "/")}
            end
        end
    end
  end

  # --- Fase 3: :erl_tar.extract({:binary, tar}, [:memory]) ---

  defp phase3_extract_memory(tar_bin, declared_sizes) do
    case :erl_tar.extract({:binary, tar_bin}, [:memory]) do
      {:ok, entries} when is_list(entries) ->
        Enum.reduce_while(entries, {:ok, %{}, 0}, fn {raw_name, content}, {:ok, acc, total} ->
          name = IO.iodata_to_binary(raw_name)

          case Map.fetch(declared_sizes, name) do
            {:ok, decl_size} ->
              actual = byte_size(content)

              cond do
                actual != decl_size ->
                  {:halt, {:error, :invalid_package}}

                actual > @max_file_bytes ->
                  {:halt, {:error, :file_too_large}}

                total + actual > @max_unpacked_bytes ->
                  {:halt, {:error, :package_unpacked_too_large}}

                true ->
                  {:cont, {:ok, Map.put(acc, name, content), total + actual}}
              end

            :error ->
              # Diretórios não retornam conteúdo em :memory, mas se vier algo inesperado, rejeita
              {:halt, {:error, :invalid_package}}
          end
        end)
        |> case do
          {:ok, map, _total} ->
            if map_size(map) == map_size(declared_sizes) do
              {:ok, map}
            else
              {:error, :invalid_package}
            end

          {:error, reason} ->
            {:error, reason}
        end

      _ ->
        {:error, :invalid_package}
    end
  end

  defp validate_manifest_from_files(files_map) do
    case Map.fetch(files_map, "wally-plugin.json") do
      {:ok, raw} ->
        WallyWest.PluginManifest.parse_and_validate(raw)

      :error ->
        {:error, :manifest_invalid,
         [
           %{
             "path" => "$",
             "code" => "missing_manifest",
             "message" => "wally-plugin.json ausente na raiz"
           }
         ]}
    end
  end

  defp validate_closed_package_and_contents(manifest, files_map) do
    non_manifest_files = Map.delete(files_map, "wally-plugin.json")
    expected_assets = expected_asset_hashes(manifest)

    # Verificar se todos os arquivos do pacote constam no manifesto
    unlisted =
      non_manifest_files
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(expected_assets, &1))

    if unlisted != [] do
      {:error, :unlisted_file}
    else
      # Verificar se todos os arquivos listados no manifesto existem e batem SHA-256 + conteúdo
      entry_path = get_in(manifest, ["frontend", "entry"])

      Enum.reduce_while(expected_assets, {:ok, %{}}, fn {path, expected_sha}, {:ok, acc} ->
        case Map.fetch(non_manifest_files, path) do
          :error ->
            {:halt, {:error, :asset_sha256_mismatch}}

          {:ok, content} ->
            actual_sha =
              :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

            cond do
              path == entry_path and byte_size(content) > @max_entry_bytes ->
                {:halt, {:error, :file_too_large}}

              not Plug.Crypto.secure_compare(actual_sha, expected_sha) ->
                {:halt, {:error, :asset_sha256_mismatch}}

              true ->
                case validate_asset_content(path, content) do
                  :ok ->
                    ext = Path.extname(path) |> String.downcase()
                    ct = Map.fetch!(@content_types, ext)

                    {:cont,
                     {:ok,
                      Map.put(acc, path, %{
                        "sha256" => actual_sha,
                        "size" => byte_size(content),
                        "content_type" => ct
                      })}}

                  {:error, reason} ->
                    {:halt, {:error, reason}}
                end
            end
        end
      end)
    end
  end

  defp expected_asset_hashes(%{"frontend" => nil}), do: %{}

  defp expected_asset_hashes(%{"frontend" => f}) when is_map(f) do
    base = %{f["entry"] => f["sha256"]}

    Enum.reduce(f["assets"] || [], base, fn %{"path" => p, "sha256" => sha}, acc ->
      Map.put(acc, p, sha)
    end)
  end

  defp expected_asset_hashes(_), do: %{}

  defp validate_asset_content(path, content) do
    ext = Path.extname(path) |> String.downcase()

    with :ok <- check_ext_content(ext, content),
         :ok <- check_no_secrets(ext, content) do
      :ok
    end
  end

  defp check_ext_content(".svg", content) do
    cond do
      not String.valid?(content) ->
        {:error, :asset_unsafe_content}

      Regex.match?(~r/<script\b|<foreignObject\b|\bon[a-z]+\s*=|javascript:/i, content) ->
        {:error, :asset_unsafe_content}

      true ->
        :ok
    end
  end

  defp check_ext_content(".png", <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>), do: :ok
  defp check_ext_content(".png", _), do: {:error, :asset_unsafe_content}

  defp check_ext_content(".jpg", <<0xFF, 0xD8, 0xFF, _::binary>>), do: :ok
  defp check_ext_content(".jpg", _), do: {:error, :asset_unsafe_content}

  defp check_ext_content(".webp", <<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: :ok
  defp check_ext_content(".webp", _), do: {:error, :asset_unsafe_content}

  defp check_ext_content(".woff2", <<"wOF2", _::binary>>), do: :ok
  defp check_ext_content(".woff2", _), do: {:error, :asset_unsafe_content}

  defp check_ext_content(ext, content) when ext in [".js", ".css", ".json", ".txt"] do
    cond do
      not String.valid?(content) ->
        {:error, :asset_unsafe_content}

      starts_with_lt?(content) ->
        {:error, :asset_unsafe_content}

      true ->
        :ok
    end
  end

  defp check_ext_content(_, _), do: {:error, :invalid_package}

  defp starts_with_lt?(content) do
    stripped =
      content
      |> String.trim_leading(<<0xEF, 0xBB, 0xBF>>)
      |> String.trim_leading()

    String.starts_with?(stripped, "<")
  end

  defp check_no_secrets(ext, content) when ext in [".js", ".css", ".json", ".txt", ".svg"] do
    if Enum.any?(@secret_patterns, &Regex.match?(&1, content)) do
      {:error, :asset_contains_secret}
    else
      :ok
    end
  end

  defp check_no_secrets(_, _), do: :ok

  # --- Gravação segura em staging_dir (0700 / arquivos 0600, :exclusive) ---

  defp write_to_staging(staging_dir, files_map, pkg_sha256) do
    with :ok <- File.mkdir_p(Path.dirname(staging_dir)),
         :ok <- :file.make_dir(staging_dir),
         :ok <- File.chmod(staging_dir, 0o700) do
      write_res =
        Enum.reduce_while(files_map, :ok, fn {rel_path, content}, :ok ->
          segments = String.split(rel_path, "/")
          full_path = Path.join([staging_dir | segments])
          parent_dir = Path.dirname(full_path)

          with :ok <- ensure_private_dirs(staging_dir, parent_dir),
               :ok <- write_exclusive_0600(full_path, content) do
            {:cont, :ok}
          else
            {:error, _} -> {:halt, {:error, :invalid_package}}
          end
        end)

      case write_res do
        :ok ->
          write_exclusive_0600(Path.join(staging_dir, ".pkg.sha256"), pkg_sha256 <> "\n")

        err ->
          err
      end
    else
      _ -> {:error, :invalid_package}
    end
  end

  defp ensure_private_dirs(root, target) when root == target, do: :ok

  defp ensure_private_dirs(root, target) do
    rel = Path.relative_to(target, root)
    segments = String.split(rel, "/", trim: true)

    Enum.reduce_while(segments, {:ok, root}, fn seg, {:ok, acc} ->
      next = Path.join(acc, seg)

      case File.dir?(next) do
        true ->
          {:cont, {:ok, next}}

        false ->
          case :file.make_dir(next) do
            :ok ->
              _ = File.chmod(next, 0o700)
              {:cont, {:ok, next}}

            {:error, :eexist} ->
              {:cont, {:ok, next}}

            {:error, reason} ->
              {:halt, {:error, reason}}
          end
      end
    end)
    |> case do
      {:ok, _} -> :ok
      err -> err
    end
  end

  defp write_exclusive_0600(path, content) do
    case :file.open(path, [:write, :raw, :exclusive, :binary]) do
      {:ok, io} ->
        try do
          :ok = File.chmod(path, 0o600)
          :ok = :file.write(io, content)
        after
          _ = :file.close(io)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end
end
