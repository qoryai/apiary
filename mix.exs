defmodule Apiary.MixProject do
  use Mix.Project

  def project do
    [
      app: :apiary,
      version: "0.1.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      # Catalogues without line numbers and sorted by msgid, so moving code does not
      # change them and CI can check they are extracted (docs/lingo.md).
      gettext: [write_reference_line_numbers: false, sort_by_msgid: :case_sensitive],
      name: "Qory Apiary",
      docs: docs()
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Apiary.Application, []},
      # xmerl: its SAX parser reads an SVG artifact (Apiary.Artifacts.Format).
      extra_applications: [:logger, :runtime_tools, :xmerl]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment. The component storybook's backend
  # (storybook/storybook.ex, docs/ui.md) is development tooling, compiled in dev and test
  # only, as its dependency is there.
  defp elixirc_paths(:test), do: ["lib", "test/support", "storybook"]
  defp elixirc_paths(:dev), do: ["lib", "storybook"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:bcrypt_elixir, "~> 3.0"},
      {:phoenix, "~> 1.8.18"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      # Background work as durable jobs on Postgres: Apiary.Job. The
      # open-source Oban only; never Oban Pro.
      {:oban, "~> 2.24"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.17"},
      # HTML parsed by the HTML5 algorithm (lexbor, a precompiled NIF): the pages of a
      # mockup version are checked as a browser reads them (Apiary.Artifacts.Mockup).
      {:lazy_html, ">= 0.1.0"},
      {:stream_data, "~> 1.0", only: [:dev, :test]},
      # The OpenID Connect client that the tests sign in to a connected application with
      # (ApiaryWeb.OauthClientTest). Never in a release.
      {:oidcc, "~> 3.9", only: :test},
      # The component storybook at /dev/storybook (docs/ui.md), in development; in test
      # too, where every story is rendered. Never in a release.
      {:phoenix_storybook, "~> 1.5", only: [:dev, :test]},
      {:jsv, "~> 0.29"},
      # YAML, read for harness documents only (Apiary.Harnesses.Reader): yamerl, the parser
      # under yaml_elixir, called directly, so that the reader refuses anchors and aliases
      # from the parser's tokens before any node is built, and refuses a repeated key.
      {:yamerl, "~> 0.10.0"},
      # A ticket's Markdown, parsed, rendered and sanitised (Apiary.Sources.Body): GitHub
      # Flavored Markdown, and an allowlist sanitiser. A precompiled NIF, so no build
      # needs Rust.
      {:mdex, "~> 0.15.0"},
      {:phoenix_live_dashboard, "~> 0.9.1"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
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
       depth: 1},
      {:swoosh, "~> 1.16"},
      {:req, "~> 0.5"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      # Dates, times and numbers as each language writes them, from the Unicode CLDR
      # (ApiaryWeb.Cldr, ApiaryWeb.Format); tz is the IANA time zone database compiled in:
      # a person's time zone is validated and times shifted out of UTC with no download
      # at runtime.
      {:ex_cldr, "~> 2.47"},
      {:ex_cldr_numbers, "~> 2.38"},
      {:ex_cldr_dates_times, "~> 2.25"},
      {:tz, "~> 0.28.4"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.3.0"},
      {:bandit, "~> 1.5"},
      {:logger_json, "~> 7.0"},
      {:gen_smtp, "~> 1.3"},
      # In every environment, the release build included: the image builds the docs it
      # serves at /docs. Never started, so it is not in the release.
      {:ex_doc, "~> 0.38", runtime: false}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      # The migrations, then, in dev, the edition's step after them
      # (`Apiary.Edition.after_migrate/0`, `ApiaryPro.Adoption.run/0`), as a release runs it
      # at boot: a database made before the move becomes one with organisations and
      # tenants. A test database starts empty, and its set-up makes what the step would.
      # `ecto.setup`, `ecto.reset` and `test` migrate through this alias too.
      "ecto.migrate": &migrate/1,
      # The drop of a partitioned test database is registered first, so the database is
      # also dropped after a failed migration or a test helper that raises.
      test: [&drop_test_database_at_exit/1, "ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind apiary", "esbuild apiary"],
      "assets.deploy": [
        "compile",
        "tailwind apiary --minify",
        "esbuild apiary --minify",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        # In a separate VM, still in test: the check recompiles the project, and in this VM
        # that writes protocol consolidation warnings the next run's first compile fails on.
        "cmd env MIX_ENV=test mix gettext.extract --check-up-to-date",
        # In dev, as CI builds the documentation: the test env compiles test/support,
        # whose docs name modules the documentation leaves out.
        "cmd env MIX_ENV=dev mix docs --warnings-as-errors",
        "test"
      ],
      # The documentation is one tree per set of features (Mix.Tasks.Docs.All), so every
      # `mix docs`, CI's and the image's among them, builds all of them.
      docs: "docs.all"
    ]
  end

  # Registers `Apiary.TestDatabase.drop/0` to run as the VM exits, once per VM: the key in
  # `:persistent_term` is the one `Apiary.TestDatabase.drop_at_exit/0` sets and reads. The
  # module is in test/support, which compiles after this step; `ecto.create` compiles it
  # before it creates the database.
  defp drop_test_database_at_exit(_args) do
    key = {Apiary.TestDatabase, :drop_at_exit}

    if not :persistent_term.get(key, false) do
      :persistent_term.put(key, true)

      System.at_exit(fn _status ->
        if Code.ensure_loaded?(Apiary.TestDatabase), do: apply(Apiary.TestDatabase, :drop, [])
      end)
    end
  end

  defp migrate(args) do
    Mix.Task.run("ecto.migrate", args)

    if Mix.env() == :dev do
      {:ok, :ok, _apps} =
        Ecto.Migrator.with_repo(Apiary.Repo, fn _repo -> Apiary.Edition.after_migrate() end)
    end
  end

  # The documentation ships with the application: the guides and the module reference are
  # built into priv/static/docs, which every instance serves at /docs, once per set of
  # features it differs by (`mix docs.all`).
  defp docs do
    [
      main: "quickstart",
      output: "priv/static/docs",
      formatters: ["html"],
      logo: "priv/static/images/logo.svg",
      favicon: "priv/static/favicon.svg",
      api_reference: true,
      # What the CHANGELOG names of code that is gone: shown as code, linked nowhere.
      skip_code_autolink_to: [
        "c:Apiary.Edition.features_of/3",
        "c:Apiary.Edition.serving_organisations/1",
        "c:Apiary.Edition.served_organisations/1",
        "Apiary.Features.of/2",
        "Apiary.Features.on?/2",
        # A function with hidden docs, which `ApiaryWeb.TargetLive.FurtherRepositories` mentions.
        "Apiary.Targets.set_further_repositories/3",
        # Functions with hidden docs, which `Apiary.Outputs` and
        # `ApiaryWeb.PreparationComponents` mention.
        "Apiary.Processes.delivered_entries/1",
        "Apiary.Artifacts.ChangeEntry.refers_to/2",
        "Apiary.OutputVersions.for_run/4",
        # A hidden module, which `Apiary.Runs.Sessions` mentions.
        "Apiary.Stages.StopCause"
      ],
      extras: [
        "guides/quickstart.md",
        "guides/github.md",
        "guides/install.md",
        "guides/webhook-proxy.md",
        "guides/upgrading.md",
        "guides/backup.md",
        "guides/retention.md",
        "guides/hosting-checklist.md",
        "guides/admin.md",
        "guides/nodes.md",
        "guides/security-policy.md",
        "guides/forager-file.md",
        "guides/organisations.md",
        "guides/operators.md",
        "guides/organisation-policy.md",
        "guides/organisation-variables.md",
        "guides/organisation-secrets.md",
        "guides/contract.md",
        "CHANGELOG.md"
      ],
      groups_for_extras: [
        "Start here": ["guides/quickstart.md", "guides/github.md"],
        "Self-hosting": [
          "guides/install.md",
          "guides/webhook-proxy.md",
          "guides/upgrading.md",
          "guides/backup.md",
          "guides/retention.md",
          "guides/hosting-checklist.md",
          "guides/admin.md"
        ],
        "Using Qory Apiary": [
          "guides/nodes.md",
          "guides/security-policy.md",
          "guides/forager-file.md",
          "guides/organisations.md",
          "guides/operators.md",
          "guides/organisation-policy.md",
          "guides/organisation-variables.md",
          "guides/organisation-secrets.md"
        ],
        Reference: ["guides/contract.md", "CHANGELOG.md"]
      ],
      groups_for_modules: [
        "Accounts and organisations": [~r/^Apiary\.Accounts/, ~r/^Apiary\.Organisations/],
        "Access keys": [~r/^Apiary\.AccessKeys/],
        "Keys and integrity": [Apiary.KeyDerivation, Apiary.Integrity, Apiary.PublicId],
        "Secrets and variables": [~r/^Apiary\.Secrets/, ~r/^Apiary\.Variables/],
        "Runs and the record": [~r/^Apiary\.Runs/],
        Domains: [~r/^Apiary\.Lingo\.Domain/],
        "Security policy": [~r/^Apiary\.Policy/],
        Retention: [~r/^Apiary\.Retention/],
        "Server contract": [~r/^Apiary\.Contract/, ~r/^ApiaryWeb\.Contract/],
        Operation: [
          Apiary.Release,
          ~r/^Apiary\.Release\./,
          Apiary.Mail,
          Apiary.Mailer,
          Apiary.Repo,
          Apiary.DatabaseUrl,
          ~r/^Apiary\.Job(\.|$)/,
          Apiary.LogMetadata
        ],
        Console: [~r/^ApiaryWeb/],
        "The edition": [ApiaryPro.Edition, ApiaryProWeb.Edition, ApiaryPro.Release],
        "Tenants and the instance organisation": [
          ~r/^ApiaryPro\.Tenants/,
          ApiaryPro.Adoption,
          ApiaryPro.SignUp,
          ApiaryPro.Organisations
        ],
        "Reach and workspace access": [
          ApiaryPro.Access,
          ApiaryPro.Reach,
          ApiaryPro.Places,
          ~r/^ApiaryPro\.WorkspaceAccess/,
          ApiaryPro.Invitations
        ],
        "Operators and the workspaces they operate": [
          ~r/^ApiaryPro\.Operators/,
          ApiaryPro.OperatedPlace
        ],
        "The organisation's policy": [~r/^ApiaryPro\.OrganisationPolicy/],
        "The organisation's variables": [~r/^ApiaryPro\.OrganisationVariables/],
        "The organisation's secrets": [~r/^ApiaryPro\.OrganisationSecrets/],
        "Suspensions and transfers": [~r/^ApiaryPro\.Suspensions/, ~r/^ApiaryPro\.Transfers/],
        "Features below the instance": [ApiaryPro.Features, ~r/^ApiaryPro\.Grants/],
        "The edition's deletion steps": [~r/^ApiaryPro\.Deletion/],
        "The edition's console": [~r/^ApiaryProWeb/],
        "Mix tasks": [~r/^Mix\.Tasks/]
      ],
      # Read by `mix docs.all`, not by ExDoc: what a tree for an instance without the feature
      # leaves out. A module that says `use ApiaryWeb.Features` needs its feature without
      # being listed (with `any:`, one of its features); a passage of a guide is marked in
      # the guide, `<!-- feature: security -->` to `<!-- /feature -->`. `all` is every
      # feature the documentation differs by (`Apiary.Features.documented/0`).
      features: [
        security: [
          extras: ["guides/security-policy.md"],
          modules: [
            ~r/^Apiary\.Policy/,
            ~r/^ApiaryWeb\.Policy/,
            ApiaryWeb.ConnectionLive.Rules,
            Mix.Tasks.Apiary.Policy.Rerender
          ]
        ],
        # The rerender task needs `secrets` too, and not every feature: the release notes
        # mention `mix apiary.policy.rerender` in a passage marked `secrets`, so each tree
        # with `secrets` has its page.
        secrets: [
          modules: [
            ~r/^Apiary\.Secrets/,
            ~r/^Apiary\.Variables/,
            ~r/^Apiary\.Connections/,
            ~r/^Apiary\.Integrations/,
            Mix.Tasks.Apiary.Policy.Rerender
          ]
        ],
        # Adapters belong to `factory`.
        factory: [extras: ["guides/webhook-proxy.md", "guides/github.md"]],
        # Operators and the workspaces they operate.
        managed_organisations: [
          extras: ["guides/operators.md"],
          modules: [~r/^ApiaryPro\.Operators/, ApiaryPro.OperatedPlace]
        ],
        # The organisation's policy, above its workspaces' security policy.
        organisation_policy: [
          extras: ["guides/organisation-policy.md"],
          modules: [~r/^ApiaryPro\.OrganisationPolicy/, ~r/^ApiaryProWeb\.PolicyLive/]
        ],
        # The organisation's secrets and variables, beside and above its workspaces'.
        organisation_variables: [
          extras: ["guides/organisation-variables.md", "guides/organisation-secrets.md"],
          modules: [~r/^ApiaryPro\.OrganisationVariables/, ~r/^ApiaryPro\.OrganisationSecrets/]
        ],
        # The module reference mentions every feature, the prose of a shared module
        # included, so only an instance with every feature serves it. The tasks the guides
        # send a self-hoster to stay in every tree; their docs mention no feature, and ExDoc
        # warns of a `mix` span whose task a tree leaves out. The release notes are in every
        # tree. The rerender task: see `secrets`.
        all: [
          modules: [~r/^(?!Mix\.Tasks\.Apiary\.(Rebuild|Prune|Policy\.Rerender)$)/]
        ]
      ]
    ]
  end
end
