defmodule Mix.Tasks.ApiaryPro.NoticesTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.ApiaryPro.Notices

  @vendor Path.expand("../../../assets/vendor", __DIR__)

  describe "the vendored folders" do
    @tag :tmp_dir
    test "each folder with a licence file is an entry, with each licence file under its name",
         %{tmp_dir: root} do
      write(root, "one/LICENSE", "One's licence")
      write(root, "one/one.mjs", "code")
      write(root, "one/license.js", "a script named like a licence")
      write(root, "two/inner/LICENSE", "Two's licence")
      write(root, "two/inner/LICENSE-dep.md", "Its dependency's licence")
      write(root, "three/README.md", "no licence here")

      assert [one, two] = Notices.vendored(root)

      assert one =~ "one (vendored in assets/vendor)"
      assert one =~ "LICENSE\n\nOne's licence"
      refute one =~ "code"
      refute one =~ "a script named like a licence"

      assert two =~ "two/inner (vendored in assets/vendor)"
      assert two =~ "LICENSE\n\nTwo's licence"
      assert two =~ "LICENSE-dep.md\n\nIts dependency's licence"
    end

    test "every licence file under assets/vendor is in the notices" do
      files =
        Path.wildcard(Path.join(@vendor, "**/LICENSE*"))
        |> Enum.filter(&File.regular?/1)

      # lucide, mermaid, xterm, and React Flow's four folders with nine files among them.
      assert length(files) == 12

      notices = Notices.notices()

      for file <- files do
        title = Path.relative_to(Path.dirname(file), @vendor) <> " (vendored in assets/vendor)"
        assert notices =~ title, "no entry for #{title}"

        assert notices =~ File.read!(file),
               "#{Path.relative_to(file, @vendor)} is not in the notices"
      end

      assert notices =~ "Copyright (c) 2026 Lucide Icons and Contributors"
    end
  end

  defp write(root, path, text) do
    path = Path.join(root, path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text)
  end
end
