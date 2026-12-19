defmodule Apiary.Highlight do
  # Highlight is Qory Apiary's highlight colour, `--q-ring` of the console's stylesheet,
  # read from `assets/css/app.css` when this module compiles, so the colour is written in
  # one place: `light/0` is its light theme's value (`[data-theme="qory"]`) and `dark/0`
  # its dark theme's (`[data-theme="qory-dark"]`). A run's explore inputs carry the light
  # value as `highlight` (`Apiary.Dispatches.Inputs`), and a mockup's frame draws its
  # clickable areas in both (`ApiaryWeb.ArtifactMockupController`). The release's build
  # copies the stylesheet before it compiles (`Dockerfile`).
  @moduledoc false

  @css Path.expand("../../assets/css/app.css", __DIR__)
  @external_resource @css

  [light, dark] =
    for theme <- ~w(qory qory-dark) do
      pattern = ~r/\[data-theme="#{theme}"\]\s*\{[^}]*?--q-ring:\s*([^;]+);/

      case Regex.run(pattern, File.read!(@css)) do
        [_rule, value] -> String.trim(value)
        nil -> raise "#{@css} has no --q-ring in [data-theme=\"#{theme}\"]"
      end
    end

  @light light
  @dark dark

  @doc false
  @spec light() :: String.t()
  def light, do: @light

  @doc false
  @spec dark() :: String.t()
  def dark, do: @dark
end
