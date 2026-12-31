import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :apiary, Apiary.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "apiary_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # The read budgets ask the database for a few hundred MiB in one statement, which a
  # CI machine answers in more than the 15 s default. ExUnit's own limit still holds.
  timeout: 120_000,
  # In the sandbox a test and its pages share one connection, and on a loaded CI machine
  # a checkout waits longer than the defaults allow (about 100 ms). Now it is dropped only
  # after 10 to 15 s.
  queue_target: 5_000,
  queue_interval: 5_000

# The transcript answer reads the chunks through a stub that a test makes fail
# (`ApiaryWeb.TranscriptStub`); elsewhere it is `Apiary.Runs.Transcript`, fixed when the
# controller compiles.
config :apiary, ApiaryWeb.Contract.TranscriptController, transcript: ApiaryWeb.TranscriptStub

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :apiary, ApiaryWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "giGpqWKm7Gc+jLkx/fMtGY31GLJixgd7irXSVlxl2zqhd7NGxckjtkYdU3pBR8I/",
  server: false

# A second domain beside the software one, so the tests see a workspace's domain read
# from its row (`Apiary.Lingo.Domain`). Defined in test/support; no instance has it.
config :apiary, Apiary.Lingo.Domain, test_domains: %{"example" => Apiary.Lingo.Domain.Example}

# The tests' seam for a runtime catalogue of another size than the release's
# (`Apiary.Kinds.Runtimes.put_test_list/1`). No other build compiles it.
config :apiary, Apiary.Kinds.Runtimes, test_seam: true

# The tests' seam for a provider catalogue with a description the release's does not have
# (`Apiary.Kinds.Providers.put_test_list/1`). No other build compiles it.
config :apiary, Apiary.Kinds.Providers, test_seam: true

# The tests' seams for a settings check that stops (`Apiary.Connections.SettingsFit`,
# `Apiary.Integrations.Description`). No other build compiles them.
config :apiary, Apiary.Connections.SettingsFit, test_seam: true
config :apiary, Apiary.Integrations.Description, test_seam: true

# In test we don't send emails
config :apiary, Apiary.Mailer, adapter: Swoosh.Adapters.Test

# Nor through the mail settings an instance admin saves (`Apiary.Mail`), which no node
# keeps a copy of here: each test reads them from its own sandbox.
config :apiary, Apiary.Mail, smtp_adapter: Swoosh.Adapters.Test
config :apiary, Apiary.Mail.Cache, enabled: false
config :apiary, Apiary.Features.Cache, enabled: false

# Nor of the product's name an instance admin sets (`Apiary.ProductName`): each test reads
# it inside the test's database sandbox.
config :apiary, Apiary.ProductName.Cache, enabled: false

# Nor of the settings an instance admin saves in Instance settings › Configuration
# (`Apiary.InstanceConfig`): each test reads them inside the test's database sandbox.
config :apiary, Apiary.InstanceConfig.Cache, enabled: false

# Nor of the support address an instance admin saves (`Apiary.SupportAddress`): each test
# reads it inside the test's database sandbox.
config :apiary, Apiary.SupportAddress.Cache, enabled: false

# A later sign-up may create an organisation, as SIGNUP_ORGANISATIONS set to open allows
# (`Apiary.Edition.sign_up_open?/0`): the suite's instance is set up already
# (test/test_helper.exs), and most tests sign a fresh owner up. The other sign-up settings
# keep their defaults, and a test of one sets it itself; a test that opens other kinds
# unsets the variable and saves the row (`ApiaryPro.SignUpFixtures`).
config :apiary, :sign_up_organisations_setting, "open"

# Who may sign up is read from its row on each call, as a node without its copy reads it
# (`ApiaryPro.SignUp.Cache`), so a test that saves it sees it at once, in its sandbox.
config :apiary, ApiaryPro.SignUp.Cache, enabled: false

# What the test support asks of the edition the suite runs with (`Apiary.EditionKit`):
# the kit of the configured edition, `ApiaryPro.EditionKit`.
config :apiary, Apiary.EditionKit, module: ApiaryPro.EditionKit

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# The development routes (the storybook, LiveDashboard, the mailbox preview) in test too, so
# that ApiaryWeb.ContentSecurityPolicyTest loads their pages under the policy as it loads
# the console's.
config :apiary, dev_routes: true

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# APIARY_ENCRYPTION_SECRET in test: every key the instance uses is derived from it
# (Apiary.KeyDerivation). Not a secret: local databases only.
config :apiary, Apiary.KeyDerivation,
  secret: Base.decode64!("dGVzdDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDA=")

# APIARY_SIGNING_SECRET in test: the seed of the instance's own signing key
# (Apiary.SigningKey), which the tests verify answers under. A fixed 32 bytes of its own,
# never derived from the encryption secret above, and none of the fixture seeds of
# Forager's contract, which the instance refuses. Not a secret.
config :apiary, Apiary.SigningKey, seed: "qory apiary test signing seed 01"

# The entry point of the sealed answer's known-answer tests, which seals with the
# contract's fixture keys (`Apiary.Secrets.Sealing`): compiled in the test build alone.
config :apiary, Apiary.Secrets.Sealing, known_answers: true

# Every enrolment test posts from the same address; the limits' own tests set their own.
config :apiary, ApiaryWeb.Contract.EnrolmentController,
  rate: 1000,
  burst: 100_000,
  code_rate: 1000,
  code_burst: 100_000

# Every test signs in and opens its links from the same address, and some with the same
# email address; the limits' own tests set their own (ApiaryWeb.AttemptLimitsTest).
config :apiary, ApiaryWeb.AttemptLimits,
  password_address: [rate: 1000, burst: 100_000],
  password_address_total: [rate: 1000, burst: 100_000],
  password_client: [rate: 1000, burst: 100_000],
  link_address: [rate: 1000, burst: 100_000],
  link_address_total: [rate: 1000, burst: 100_000],
  email_client: [rate: 1000, burst: 100_000],
  link_page_client: [rate: 1000, burst: 100_000],
  application_page_client: [rate: 1000, burst: 100_000],
  application_token_client: [rate: 1000, burst: 100_000]

# Projections run in the caller's process, inside its sandbox connection, and the
# lost-run check runs only when a test calls it.
config :apiary, Apiary.Runs.Projector, async: false
config :apiary, Apiary.Runs.Liveness, enabled: false
config :apiary, Apiary.Retention.Scheduler, enabled: false

# The key check at boot would record the test keys outside any test's sandbox; the tests
# of Apiary.KeyCheck call it themselves.
config :apiary, Apiary.KeyCheck, enabled: false

# The set-up link's step at boot would store a code outside any test's sandbox; the tests
# of Apiary.Setup call it themselves.
config :apiary, Apiary.Setup, enabled: false

# The installer of the adapters installed with Qory Apiary would write outside any test's
# sandbox; the tests of Apiary.Adapters.Installer call its pass themselves.
config :apiary, Apiary.Adapters.Installer, enabled: false

# Jobs are inserted and not run: a test performs one itself with `Oban.Testing`, and no
# queue, peer or plugin starts.
config :apiary, Oban, testing: :manual

# No refresh of the Qory harness at boot: the suite's fixture reads and keeps its files
# (`Apiary.QoryHarnessFixture`), and a job inserted at boot would be committed under every
# test.
config :apiary, Apiary.Harnesses.QoryRefresh, at_boot: false

# An integration's release is never fetched over the network in a test: the requests go
# to the `Req.Test` stub of `Apiary.Integrations.Fetch`, and names resolve by the test
# resolver's rule (`Apiary.FetchStub`), which a test may override with its own.
config :apiary, Apiary.Integrations.Fetch,
  resolver: Apiary.FetchStub,
  req_options: [plug: {Req.Test, Apiary.Integrations.Fetch}]

# A public harness repository is never read over the network in a test: its requests go
# to `Apiary.PublicGitStub`, which answers with the `Req.Test` stub of
# `Apiary.Harnesses.PublicGit` a test set (`Apiary.PublicGitServer`), else with the
# fixture repository of the Qory harness at its address (`Apiary.QoryHarnessFixture`),
# else `404`.
config :apiary, Apiary.Harnesses.PublicGit, req_options: [plug: Apiary.PublicGitStub]

# Qory Apiary's calls to an adapter resolve its host by the test resolver's rule too
# (`Apiary.FetchStub`), which a test may replace with a function of the host
# (`resolver:` in the call's options), and go to the `Req.Test` stub of
# `Apiary.Adapters.Calls`.
config :apiary, Apiary.Adapters.Calls,
  resolver: Apiary.FetchStub,
  req_options: [plug: {Req.Test, Apiary.Adapters.Calls}]

# The call that refreshes a model key's sign-in is never made over the network in a test:
# it goes to the `Req.Test` stub of `Apiary.ModelKeys.LoginRefresh`, which a test sets.
config :apiary, Apiary.ModelKeys.LoginRefresh,
  req_options: [plug: {Req.Test, Apiary.ModelKeys.LoginRefresh}]

# The model list of models.dev is never downloaded in a test: the request goes to the
# `Req.Test` stub of `Apiary.ModelChoices.ModelsDev`, which a test sets.
config :apiary, Apiary.ModelChoices.ModelsDev,
  req_options: [plug: {Req.Test, Apiary.ModelChoices.ModelsDev}]

# The calls of a device sign-in are never made over the network in a test: they go to the
# `Req.Test` stub of `Apiary.ModelKeys.LoginDevice`, which a test sets, and the poll is
# every 20 ms. The provider's `oauth_device` is the one a test puts
# (`Apiary.ModelKeys.DeviceSignIn.put_test_device/2`): the vendored description has none.
config :apiary, Apiary.ModelKeys.LoginDevice,
  req_options: [plug: {Req.Test, Apiary.ModelKeys.LoginDevice}]

config :apiary, Apiary.ModelKeys.DeviceSignIn, test_seam: true, interval_ms: 100

# The sweep of sign-ins goes on, in a node's next pass, where its last pass stopped
# (`Apiary.ModelKeys.Login.sweep_due/1`). The position lives in the node, outside the
# database, so tests that run at once would share it: off here, and the test of the position
# turns it on.
config :apiary, Apiary.ModelKeys.Login, sweep_position: false

# An adapter's read of its change feed answers at once when the feed holds nothing new;
# the test of the hold sets the hold it needs.
config :apiary, ApiaryWeb.Contract.ChangesController, hold: 0

# The random bytes of a public id come from a queue a test can fill, to make an id collide
# (`Apiary.PublicIdSource`, in test/support).
config :apiary, Apiary.PublicId, random: Apiary.PublicIdSource

# With the `registry` feature, which the suite turns on with every feature: the
# registry's address, and a signing key made in memory once per node
# (`Apiary.Registry`). The boot's step that makes the instance's registry name would
# write it outside any test's sandbox; each test reads it inside its sandbox.
config :apiary, :registry_setting, "registry.test.example"
config :apiary, Apiary.Registry, generate_key: true
config :apiary, Apiary.Registry.InstanceName, enabled: false
