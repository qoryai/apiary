defmodule Apiary.HighlightTest do
  use ExUnit.Case, async: true

  alias Apiary.Highlight

  test "light and dark are --q-ring of the stylesheet's light and dark themes" do
    css = File.read!(Path.expand("../../assets/css/app.css", __DIR__))

    for {theme, value} <- [{"qory", Highlight.light()}, {"qory-dark", Highlight.dark()}] do
      [_all, rule] = Regex.run(~r/\[data-theme="#{theme}"\]\s*\{([^}]*)\}/, css)
      assert rule =~ "--q-ring: #{value};"
    end

    refute Highlight.light() == Highlight.dark()
  end
end
