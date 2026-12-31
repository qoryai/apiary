# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :apiary, :scopes,
  user: [
    default: true,
    module: Apiary.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :binary_id,
    schema_table: :users,
    test_data_fixture: Apiary.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :apiary,
  ecto_repos: [Apiary.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

# The edition this build is (Apiary.Edition, ApiaryWeb.Edition): the modules under
# lib/apiary_pro and lib/apiary_pro_web, asked at the places an edition adds to the core or
# narrows it. The router mounts the core's routes and adds the edition's. Its static files
# are the core's, in this application's priv/static.
config :apiary, :edition,
  module: ApiaryPro.Edition,
  web: ApiaryProWeb.Edition,
  router: ApiaryProWeb.Router

# Configure the endpoint
config :apiary, ApiaryWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  # The "/live" socket's bound on a fragmented message (`ApiaryWeb.Endpoint`), and how
  # long a stop waits for open requests before it closes their connections, merged with
  # each environment's `http:`. The same 20 s bounds the stop of every listener together
  # (`ApiaryWeb.Endpoint.stop_timeout/1`). An `https:` gets both at boot
  # (`ApiaryWeb.Endpoint.bound_https/1`): one set here would start an https listener on
  # every install that runs the server.
  http: [
    websocket_options: [max_fragmented_message_size: 4_194_304],
    thousand_island_options: [shutdown_timeout: 20_000]
  ],
  render_errors: [
    formats: [html: ApiaryWeb.ErrorHTML, json: ApiaryWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Apiary.PubSub,
  live_view: [signing_salt: "vOrlLKDK"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# The surface speaks a domain's words, never the engine's (docs/lingo.md). Each Gettext
# locale is a domain's catalogue in GNU's `language@domain` form. The default is the
# software domain's, so a render outside a request, a mail or an error page, reads it too.
config :gettext, default_locale: "en@software", plural_forms: ApiaryWeb.Gettext.Plural
config :apiary, ApiaryWeb.Gettext, default_locale: "en@software"

# Dates, times and numbers are formatted from the Unicode CLDR (ApiaryWeb.Cldr,
# ApiaryWeb.Format). Times are stored in UTC and shifted into the reader's zone with the
# tz database compiled into the `tz` package, which also checks a person's time zone:
# nothing is downloaded at runtime.
config :ex_cldr, default_backend: ApiaryWeb.Cldr, json_library: Jason
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :apiary, Apiary.Mailer, adapter: Swoosh.Adapters.Local

# The words of a field's error, which `ui/` shows
config :qory_ui, translate_error: {ApiaryWeb.CoreComponents, :translate_error}

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  apiary: [
    args:
      ~w(js/app.js js/terminal.js js/mermaid.js js/canvas.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/images/* --alias:@=. --alias:react/jsx-runtime=./vendor/flow/react/cjs/react-jsx-runtime.production.js --alias:react=./vendor/flow/react/cjs/react.production.js --alias:react-dom/client=./vendor/flow/react-dom/cjs/react-dom-client.production.js --alias:react-dom=./vendor/flow/react-dom/cjs/react-dom.production.js --alias:scheduler=./vendor/flow/scheduler/cjs/scheduler.production.js),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  apiary: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger. The organisation, workspace and person ids are put into the
# metadata where a request, a LiveView, a contract call or a job begins
# (`Apiary.LogMetadata`), so a log search by any of them finds everything that happened for
# it. Ids only, never a name or an email address.
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :organisation_id, :workspace_id, :user_id]

# Parameters the Phoenix logger masks in development request logs; the lines a LiveView
# logs for its mount, its parameters and its events write every value as [FILTERED]
# (`ApiaryWeb.LiveViewLog`). In production (`config/prod.exs`) the Phoenix logger is
# off, so it writes no request, socket or channel line; the request log writes a
# request's path, a link's token in it replaced (`ApiaryWeb.RequestLog`), and no other
# parameter; and the level, `:info`, leaves out a LiveView's lines. A request's crash
# report can hold parameters, with a secret and a token scrubbed
# (`Apiary.SecretLogFilter`). A parameter whose name holds one of these words is logged
# as [FILTERED]:
# `value` keeps a stored secret's value out of the log, and a variable's; `code` the
# set-up link's code (`Apiary.Setup`); `token` a link's token, which the path of an
# invitation, a log-in link, an email change, a password link and Instance settings ›
# Mail's test link carry; `invitation` an invitation's token, which the sign-up page's
# query carries (`/users/register?invitation=…`); `return` what an integration hands back
# on the link it sends a person to after an install (`/integrations/…?return=…`); `key`
# a model provider's key, which New model provider sends; `assertion` what a connected
# application proves itself with (`POST /oauth/token` and `/oauth/revoke`).
config :phoenix, :filter_parameters, [
  "password",
  "secret",
  "value",
  "code",
  "token",
  "invitation",
  "return",
  "key",
  "assertion"
]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# The events endpoint: batches per second and at once, per access key.
config :apiary, Apiary.Runs.RateLimit, rate: 50, burst: 100

# The run endpoint, registration and reload: requests per second and at once, per access
# key, from a bucket of its own, so a backlog of events never refuses a run its start.
config :apiary, ApiaryWeb.Contract.RegistrationController, rate: 50, burst: 100

# Enrolments a second, and at once, from one address, and with one code once its key is
# proven (`ApiaryWeb.Contract.EnrolmentController`).
config :apiary, ApiaryWeb.Contract.EnrolmentController,
  rate: 1,
  burst: 10,
  code_rate: 1,
  code_burst: 5

# Background work as durable jobs on Postgres; every job is an `Apiary.Job`.
# Two queues, five jobs at a time each. A running job holds a connection of the repo's
# pool (POOL_SIZE, 10 by default) while it queries or holds a transaction, so ten jobs
# that query at once can hold every connection, and requests then wait for one.
# `default` takes every job but the harness walks of explore runs
# (`Apiary.Harnesses.WalkJob`), which wait on adapters' calls and go in `harness`, so a
# slow adapter holds up no other job. A kind of work that needs a separate limit gets a
# separate queue when it is built. Finished, cancelled and discarded jobs are kept for a
# week, so a failure can be read after a weekend, then pruned. A job still executing
# after 30 minutes is taken to be orphaned by a node that stopped, and made available
# again (or discarded when it has no attempts left). The lifeline goes by time alone and
# would start a second run of a job that is only slow, so every job is stopped before
# that: after 25 minutes, or the shorter `timeout:` its module gives `use Apiary.Job`. A
# job whose timeout is not shorter than `rescue_after` does not compile. Work that needs
# longer is split.
# Every job is written to be run twice safely all the same. Scheduling among several nodes
# is by the peer in `oban_peers`, one leader, which alone enqueues the jobs of the
# crontab. The crontab is not set here: `Apiary.Application` builds it when it starts
# Oban, from the core's daily sweeps and the edition's jobs (`Apiary.Edition.crontab/0`).
config :apiary, Oban,
  engine: Oban.Engines.Basic,
  repo: Apiary.Repo,
  queues: [default: 5, harness: 5],
  pruner: [max_age: {7, :days}],
  lifeline: [rescue_after: {30, :minutes}],
  # The endpoint stops before Oban (`Apiary.Application`): a stop takes up to 20 s for
  # open requests (the endpoint's `http:`), then up to 15 s for running jobs. 35 s stays
  # under a stop grace period of 40 s, the least an install sets (guides/upgrading.md).
  shutdown_grace_period: 15_000

# mdex's NIF (Apiary.Sources.Body) on x86_64 Linux: the build without AVX and FMA, which
# a host may lack where the build machine has them. Read at compile time. x86_64 Windows
# and FreeBSD take their legacy build too; arm64, macOS and musl are unchanged.
config :mdex_native, use_legacy_artifacts: true

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
