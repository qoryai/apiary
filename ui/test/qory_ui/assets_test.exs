defmodule QoryUI.AssetsTest do
  use ExUnit.Case, async: true

  @priv Path.expand("../../priv", __DIR__)

  test "each font the stylesheet loads is in the package, at the address it is served from" do
    css = File.read!(Path.join(@priv, "css/theme.css"))
    fonts = Regex.scan(~r{url\("/qory_ui/(fonts/[^"]+)"\)}, css, capture: :all_but_first)

    assert length(fonts) == 2
    for [font] <- fonts, do: assert(File.exists?(Path.join([@priv, "static", font])))
    assert File.exists?(Path.join(@priv, "static/fonts/OFL.txt"))
  end

  test "each token the stylesheets read is set in both themes" do
    css = Path.join(@priv, "css/*.css") |> Path.wildcard() |> Enum.map_join(&File.read!/1)
    theme = File.read!(Path.join(@priv, "css/theme.css"))

    # Set on an element beside the rules that read them, not by a theme.
    local = ~w(--q-gutter --q-bar --q-switcher-x)

    read = Regex.scan(~r/var\((--q-[a-z-]+)\)/, css, capture: :all_but_first)

    for token <- Enum.uniq(List.flatten(read)) -- local do
      # The light theme alone has the easings.
      times = if token in ~w(--q-ease-in --q-ease-out), do: 1, else: 3
      assert length(Regex.scan(~r/^\s*#{token}:/m, theme)) == times, token
    end
  end
end
