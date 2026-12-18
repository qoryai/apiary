# Prints the test files of one part of the suite, one per line, for CI's legs that split
# the suite by time:
#
#     mix test $(elixir scripts/test-part.exs 4)    # part $MIX_TEST_PARTITION of 4
#
# Each file weighs its time in .github/test-timings.tsv, or the median of those times if it
# has none yet. The files are dealt, the heaviest first, each to the part with the least
# time so far, so the parts take about the same time. Every leg computes the same parts.
#
# A time is the milliseconds a file adds to its part's run: a sync module's time, and an
# async module's divided by 4, the modules that ran at once when the times were measured.
# To renew them, time every module in one run of the whole suite with every feature; CI's
# legs print their 30 slowest modules (Apiary.SlowestModules), async ones as they ran.

[parts] = Enum.map(System.argv(), &String.to_integer/1)
part = String.to_integer(System.fetch_env!("MIX_TEST_PARTITION"))
part in 1..parts or raise "MIX_TEST_PARTITION is #{part}, not a part from 1 to #{parts}"

times =
  for line <- File.stream!(".github/test-timings.tsv", :line),
      not String.starts_with?(line, "#"),
      [ms, file] = line |> String.trim_trailing() |> String.split("\t"),
      into: %{},
      do: {file, String.to_integer(ms)}

sorted = times |> Map.values() |> Enum.sort()
median = Enum.at(sorted, div(length(sorted), 2), 0)

parts_files =
  "test/**/*_test.exs"
  |> Path.wildcard()
  |> Enum.map(&{Map.get(times, &1, median), &1})
  |> Enum.sort_by(fn {ms, file} -> {-ms, file} end)
  |> Enum.reduce(List.duplicate({0, []}, parts), fn {ms, file}, acc ->
    {{total, files}, index} =
      acc |> Enum.with_index() |> Enum.min_by(fn {{t, _}, i} -> {t, i} end)

    List.replace_at(acc, index, {total + ms, [file | files]})
  end)

{_, files} = Enum.at(parts_files, part - 1)
files != [] or raise "part #{part} of #{parts} has no test file"
files |> Enum.sort() |> Enum.each(&IO.puts/1)
