defmodule ApiaryWeb.Stylesheet do
  @moduledoc """
  The console's styles for the tests that read them: the package's (`ui/priv/css`), in the
  order `qory_ui.css` imports them, then `assets/css/app.css`.
  """
  @root Path.expand("../..", __DIR__)

  def read, do: Enum.map_join(files(), "\n", &File.read!/1)

  def files do
    package = Path.join(@root, "ui/priv/css")
    imports = File.read!(Path.join(package, "qory_ui.css"))

    for(
      [name] <- Regex.scan(~r{@import "./([a-z]+.css)"}, imports, capture: :all_but_first),
      do: Path.join(package, name)
    ) ++ [Path.join(@root, "assets/css/app.css")]
  end
end
