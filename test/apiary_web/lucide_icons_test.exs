defmodule ApiaryWeb.LucideIconsTest do
  @moduledoc """
  The Lucide files in `assets/vendor/lucide/` are the ones the "Lucide" section of
  `assets/vendor/README.md` lists: each file has the sha256 its line gives, and the section
  lists every file there is. Each file is an icon that a domain names
  (`c:Apiary.Lingo.Domain.change_icons/0`), and each Lucide icon a domain names is a file.
  A domain that names icons names one for every state, which `Apiary.Lingo.Domain.change_icon/2`
  reads.
  """
  use ExUnit.Case, async: true

  alias Apiary.Lingo.Domain

  @vendor Path.expand("../../assets/vendor", __DIR__)

  test "each vendored Lucide file has the sum the README gives, and the README lists them all" do
    listed = readme_sums()

    # Six icons and the licence: a section the parse misread would prove nothing.
    assert map_size(listed) == 7

    on_disk =
      Path.wildcard(Path.join(@vendor, "lucide/**/*"))
      |> Enum.reject(&File.dir?/1)
      |> Enum.map(&Path.relative_to(&1, @vendor))
      |> MapSet.new()

    assert on_disk == MapSet.new(Map.keys(listed))

    for {file, sum} <- listed do
      actual =
        :crypto.hash(:sha256, File.read!(Path.join(@vendor, file))) |> Base.encode16(case: :lower)

      assert actual == sum, "#{file} has sha256 #{actual}, the README gives #{sum}"
    end
  end

  test "every domain that names icons names one for each of the seven states" do
    states = [:open, :handed_over, :conflicts, :failing, :behind, :accepted, :closed]

    domains =
      for domain <- Map.values(Domain.domains()),
          function_exported?(Code.ensure_loaded!(domain), :change_icons, 0),
          do: domain

    # The software domain names its set: none found would prove nothing.
    assert Domain.Software in domains

    for domain <- domains do
      icons = domain.change_icons()
      assert Enum.sort(Map.keys(icons)) == Enum.sort(states), inspect(domain)

      for {state, icon} <- icons,
          do:
            assert(
              is_binary(icon) and icon =~ ~r/^(hero|lucide)-[a-z0-9-]+$/,
              inspect({domain, state})
            )
    end
  end

  test "every Lucide icon a domain names has its file, and every file is named by a domain" do
    named =
      for domain <- Map.values(Domain.domains()),
          function_exported?(Code.ensure_loaded!(domain), :change_icons, 0),
          "lucide-" <> name <- Map.values(domain.change_icons()),
          into: MapSet.new(),
          do: name

    files =
      Path.wildcard(Path.join(@vendor, "lucide/icons/*.svg"))
      |> MapSet.new(&Path.basename(&1, ".svg"))

    # The software domain names six: none named would prove nothing.
    assert MapSet.size(named) == 6
    assert named == files
  end

  # The table rows of the README's "Lucide" section: each file, with its sum.
  defp readme_sums do
    [_before, section] =
      String.split(File.read!(Path.join(@vendor, "README.md")), "\n## Lucide ", parts: 2)

    [section | _later] = String.split(section, "\n## ", parts: 2)

    for [_row, file, sum] <-
          Regex.scan(~r/^\| `(lucide\/[^`]+)` \|.*\| `([0-9a-f]{64})` \|$/m, section),
        into: %{},
        do: {file, sum}
  end
end
