defmodule WallyWest.Cron do
  @moduledoc """
  Agenda cron de 5 campos com fuso. Sem a lib `crontab` e sem Hex extra.

  O runtime Alpine/OTP desta imagem usa `Calendar.UTCOnlyTimeZoneDatabase`:
  `DateTime.now("America/Sao_Paulo")` devolve `{:error, :utc_only_time_zone_database}`
  e `/usr/share/zoneinfo` não está na imagem. Se uma base IANA existir no
  processo, ela é usada. Sem base, `America/Sao_Paulo` vale UTC-3 o ano
  inteiro (o Brasil não observa horário de verão desde 2019) e `UTC` vale 0.
  Outro fuso sem base IANA é recusado.
  """

  @default_tz "America/Sao_Paulo"
  @sao_paulo_offset_seconds -3 * 3600
  @max_search_minutes 366 * 24 * 60 * 8

  def default_timezone, do: @default_tz

  def parse_schedule(nil), do: {:ok, nil}

  def parse_schedule(raw) when is_map(raw) and not is_struct(raw) do
    cron = field(raw, "cron")
    timezone = field(raw, "timezone") || @default_tz

    with {:ok, _spec} <- parse(cron),
         {:ok, tz} <- timezone_ok(timezone) do
      {:ok, %{cron: String.trim(cron), timezone: tz}}
    else
      _ -> {:error, :invalid_schedule}
    end
  end

  def parse_schedule(_), do: {:error, :invalid_schedule}

  def parse(expr) when is_binary(expr) do
    fields =
      expr
      |> String.trim()
      |> String.split(~r/\s+/, trim: true)

    case fields do
      [minute, hour, dom, month, dow] ->
        with {:ok, minutes} <- parse_field(minute, 0, 59),
             {:ok, hours} <- parse_field(hour, 0, 23),
             {:ok, doms} <- parse_field(dom, 1, 31),
             {:ok, months} <- parse_field(month, 1, 12),
             {:ok, dows} <- parse_dow(dow) do
          {:ok,
           %{
             minutes: minutes,
             hours: hours,
             doms: doms,
             months: months,
             dows: dows,
             dom_star: star_field?(dom),
             dow_star: star_field?(dow)
           }}
        else
          _ -> {:error, :invalid_schedule}
        end

      _ ->
        {:error, :invalid_schedule}
    end
  end

  def parse(_), do: {:error, :invalid_schedule}

  def next_after(schedule, %DateTime{} = utc_now) when is_map(schedule) do
    cron = field(schedule, "cron")
    timezone = field(schedule, "timezone") || @default_tz

    with {:ok, spec} <- parse(cron),
         {:ok, tz} <- timezone_ok(timezone),
         %DateTime{} = next <- search_next(spec, tz, utc_now) do
      next
    else
      _ -> DateTime.add(utc_now, 60, :second)
    end
  end

  def next_after(_, %DateTime{} = utc_now), do: DateTime.add(utc_now, 60, :second)

  def timezone_ok(tz) when is_binary(tz) do
    trimmed = String.trim(tz)

    cond do
      trimmed == "" ->
        {:error, :invalid_schedule}

      trimmed in ["UTC", "Etc/UTC", "GMT", "Etc/GMT"] ->
        {:ok, "UTC"}

      calendar_supports?(trimmed) ->
        {:ok, trimmed}

      trimmed == @default_tz ->
        {:ok, @default_tz}

      true ->
        {:error, :invalid_schedule}
    end
  end

  def timezone_ok(_), do: {:error, :invalid_schedule}

  defp calendar_supports?(tz) do
    case DateTime.now(tz) do
      {:ok, %DateTime{}} -> true
      _ -> false
    end
  end

  defp search_next(spec, tz, utc_now) do
    local = utc_to_local_naive(utc_now, tz)

    start =
      local
      |> NaiveDateTime.truncate(:second)
      |> Map.put(:second, 0)
      |> NaiveDateTime.add(60, :second)

    walk(spec, tz, start, 0)
  end

  defp walk(_spec, _tz, _cursor, step) when step > @max_search_minutes, do: nil

  defp walk(spec, tz, cursor, step) do
    date = NaiveDateTime.to_date(cursor)

    cond do
      not MapSet.member?(spec.months, date.month) ->
        walk(spec, tz, next_month(cursor), step + 1)

      not day_match?(spec, date) ->
        walk(spec, tz, next_day(cursor), step + 1)

      not MapSet.member?(spec.hours, cursor.hour) ->
        walk(spec, tz, next_hour(cursor), step + 1)

      not MapSet.member?(spec.minutes, cursor.minute) ->
        walk(spec, tz, NaiveDateTime.add(cursor, 60, :second), step + 1)

      true ->
        local_naive_to_utc(cursor, tz)
    end
  end

  defp day_match?(spec, date) do
    dom_ok = MapSet.member?(spec.doms, date.day)
    dow = cron_dow(date)
    dow_ok = MapSet.member?(spec.dows, dow) or (dow == 0 and MapSet.member?(spec.dows, 7))

    cond do
      spec.dom_star and spec.dow_star -> true
      spec.dom_star -> dow_ok
      spec.dow_star -> dom_ok
      true -> dom_ok or dow_ok
    end
  end

  defp cron_dow(date) do
    case Date.day_of_week(date) do
      7 -> 0
      n -> n
    end
  end

  defp next_month(cursor) do
    date = NaiveDateTime.to_date(cursor)
    first = Date.beginning_of_month(date) |> Date.add(32) |> Date.beginning_of_month()
    NaiveDateTime.new!(first, ~T[00:00:00])
  end

  defp next_day(cursor) do
    date = NaiveDateTime.to_date(cursor) |> Date.add(1)
    NaiveDateTime.new!(date, ~T[00:00:00])
  end

  defp next_hour(cursor) do
    cursor
    |> Map.put(:minute, 0)
    |> Map.put(:second, 0)
    |> NaiveDateTime.add(3600, :second)
  end

  defp utc_to_local_naive(%DateTime{} = utc, tz) do
    case DateTime.shift_zone(utc, tz) do
      {:ok, local} ->
        DateTime.to_naive(local)

      _ ->
        offset = fallback_offset(tz)
        utc |> DateTime.to_naive() |> NaiveDateTime.add(offset, :second)
    end
  end

  defp local_naive_to_utc(%NaiveDateTime{} = naive, tz) do
    case DateTime.from_naive(naive, tz) do
      {:ok, local} ->
        case DateTime.shift_zone(local, "Etc/UTC") do
          {:ok, utc} -> utc
          _ -> fallback_local_to_utc(naive, tz)
        end

      {:ambiguous, first, _second} ->
        case DateTime.shift_zone(first, "Etc/UTC") do
          {:ok, utc} -> utc
          _ -> fallback_local_to_utc(naive, tz)
        end

      {:gap, _just_before, just_after} ->
        case DateTime.shift_zone(just_after, "Etc/UTC") do
          {:ok, utc} -> utc
          _ -> fallback_local_to_utc(naive, tz)
        end

      _ ->
        fallback_local_to_utc(naive, tz)
    end
  end

  defp fallback_local_to_utc(naive, tz) do
    offset = fallback_offset(tz)

    naive
    |> NaiveDateTime.add(-offset, :second)
    |> DateTime.from_naive!("Etc/UTC")
  end

  defp fallback_offset("UTC"), do: 0
  defp fallback_offset(@default_tz), do: @sao_paulo_offset_seconds
  defp fallback_offset(_), do: 0

  defp parse_dow(raw) do
    case parse_field(raw, 0, 7) do
      {:ok, set} ->
        normalized =
          if MapSet.member?(set, 7) do
            set |> MapSet.put(0) |> MapSet.delete(7)
          else
            set
          end

        {:ok, normalized}

      other ->
        other
    end
  end

  defp parse_field(raw, min, max) when is_binary(raw) do
    parts = String.split(raw, ",", trim: true)

    if parts == [] do
      {:error, :invalid_schedule}
    else
      Enum.reduce_while(parts, {:ok, MapSet.new()}, fn part, {:ok, acc} ->
        case parse_part(String.trim(part), min, max) do
          {:ok, set} -> {:cont, {:ok, MapSet.union(acc, set)}}
          _ -> {:halt, {:error, :invalid_schedule}}
        end
      end)
    end
  end

  defp parse_field(_, _, _), do: {:error, :invalid_schedule}

  defp parse_part("", _min, _max), do: {:error, :invalid_schedule}

  defp parse_part("*", min, max), do: {:ok, range_set(min, max, 1)}

  defp parse_part(part, min, max) do
    case String.split(part, "/") do
      [range] ->
        parse_range_or_num(range, min, max, 1)

      [range, step_raw] ->
        case Integer.parse(step_raw) do
          {step, ""} when step >= 1 -> parse_range_or_num(range, min, max, step)
          _ -> {:error, :invalid_schedule}
        end

      _ ->
        {:error, :invalid_schedule}
    end
  end

  defp parse_range_or_num("*", min, max, step), do: {:ok, range_set(min, max, step)}

  defp parse_range_or_num(raw, min, max, step) do
    case String.split(raw, "-") do
      [num] ->
        case Integer.parse(num) do
          {n, ""} when n >= min and n <= max ->
            if step == 1 do
              {:ok, MapSet.new([n])}
            else
              {:ok, range_set(n, max, step)}
            end

          _ ->
            {:error, :invalid_schedule}
        end

      [from_raw, to_raw] ->
        with {from, ""} <- Integer.parse(from_raw),
             {to, ""} <- Integer.parse(to_raw),
             true <- from >= min and to <= max and from <= to do
          {:ok, range_set(from, to, step)}
        else
          _ -> {:error, :invalid_schedule}
        end

      _ ->
        {:error, :invalid_schedule}
    end
  end

  defp range_set(min, max, step) do
    min
    |> Stream.iterate(&(&1 + step))
    |> Stream.take_while(&(&1 <= max))
    |> MapSet.new()
  end

  defp star_field?(raw) when is_binary(raw), do: String.trim(raw) == "*"
  defp star_field?(_), do: false

  defp field(map, "cron") do
    cond do
      Map.has_key?(map, "cron") -> Map.get(map, "cron")
      Map.has_key?(map, :cron) -> Map.get(map, :cron)
      true -> nil
    end
  end

  defp field(map, "timezone") do
    cond do
      Map.has_key?(map, "timezone") -> Map.get(map, "timezone")
      Map.has_key?(map, :timezone) -> Map.get(map, :timezone)
      true -> nil
    end
  end
end
