defmodule QoryUI.MixProject do
  use Mix.Project

  def project do
    [
      app: :qory_ui,
      version: "0.1.0",
      elixir: "~> 1.17",
      deps: deps(),
      # In this repository the package runs on the versions the application is locked to.
      # As a dependency it takes the using project's: Mix sets both paths.
      deps_path: "../deps",
      lockfile: "../mix.lock",
      gettext: [write_reference_line_numbers: false, sort_by_msgid: :case_sensitive]
    ]
  end

  def application, do: [extra_applications: [:logger]]

  defp deps do
    [
      {:phoenix_live_view, "~> 1.2.17"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2", only: :test},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:daisyui,
       github: "saadeghi/daisyui",
       tag: "v5.5.20",
       sparse: "packages/bundle",
       app: false,
       compile: false,
       depth: 1}
    ]
  end
end
