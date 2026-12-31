import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/apiary start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :apiary, ApiaryWeb.Endpoint, server: true
end

# PUBLIC_URL is the address people and machines use to reach this instance: a scheme, a
# host and, when it has one, a port, for example https://qory.example, or
# http://localhost:4100 for a trial on one machine. Nothing after the host: Forager
# takes a server URL without a path, and over plain http only to the machine it runs on. The
# endpoint derives its `url` from it so `ApiaryWeb.Endpoint.url/0` returns exactly that
# address in links, emails and the discovery document. Returns a keyword list for `url:`,
# or raises with the reason.
parse_public_url = fn value ->
  uri = URI.parse(value)

  cond do
    uri.scheme not in ["http", "https"] ->
      raise """
      environment variable PUBLIC_URL must start with http:// or https://.
      For example: https://qory.example
      """

    uri.host in [nil, ""] ->
      raise """
      environment variable PUBLIC_URL has no host.
      For example: https://qory.example
      """

    uri.path not in [nil, "", "/"] or not is_nil(uri.query) or not is_nil(uri.fragment) or
        not is_nil(uri.userinfo) ->
      raise """
      environment variable PUBLIC_URL must be a scheme and a host, with a port when it has one,
      and nothing after: no path, no query. Forager refuses a server URL that has more.
      For example: https://qory.example
      """

    true ->
      [scheme: uri.scheme, host: uri.host, port: uri.port]
  end
end

# QORY_FEATURES, where set and not blank, sets the features this instance has in place of
# the list an instance admin saves in Instance settings › Features: all, all- and the
# features left out (all-workflow_model), or the features on (observability,security).
# all turns on every feature but the opt-in ones; registry, opt-in, comes on with all
# where QORY_REGISTRY is set. A list turns on only the features in it. Unset or blank,
# the saved list applies, or the default features (as all) where none is saved.
# Read in every environment, so the test suite runs under the value CI gives it.
# `Apiary.Features` checks it at boot and documents what each feature covers and needs.
config :apiary, :features_setting, System.get_env("QORY_FEATURES")

# QORY_INSTALLED_ADAPTERS names the adapters installed with this instance, separated by
# commas (tracker,wiki): each name a lower-case letter, then lower-case letters, digits and
# hyphens, 32 characters at most, none twice. Unset or blank names none. Once the instance
# is set up, Qory Apiary adds an adapter for each name, and, while it has no key in use,
# writes a one-time code for it to QORY_ENROLMENT_DIR as <name>/code, where the adapter
# reads it. Taking a name off removes nothing: the adapter stays until it is removed under
# Instance settings › Adapters. Read in every environment, as QORY_FEATURES is;
# `Apiary.Adapters.Installed.boot!/0` checks it at boot and stops a boot it refuses, a
# list on an instance without the feature adapters belong to included.
config :apiary, :installed_adapters_setting, System.get_env("QORY_INSTALLED_ADAPTERS")

# QORY_ENROLMENT_DIR is the directory those codes are written to, an absolute path,
# /run/qory/enrolment when unset or blank. Qory Apiary makes a folder in it per adapter
# and writes there; each installed adapter mounts only its folder.
config :apiary, :enrolment_dir_setting, System.get_env("QORY_ENROLMENT_DIR")

# QORY_SETUP_CODE_SHA256 is the SHA-256 of the instance's set-up code, 64 hexadecimal
# characters, for an install that makes the code and prints its set-up link. Set, Qory
# Apiary accepts that one code, once, and makes, stores and logs no code; unset or blank,
# every start before set-up logs a set-up link. Read in every environment, as
# QORY_FEATURES is; `Apiary.Setup.preset!/0` checks it at boot and stops a boot it
# refuses.
config :apiary, Apiary.Setup, preset_code_sha256_setting: System.get_env("QORY_SETUP_CODE_SHA256")

# QORY_INSTALLED_POOL and QORY_INSTALLED_GATEWAY name the instance's node pool and gateway,
# which run with this instance: each name as an adapter's is, and different from every
# installed adapter's and from each other. QORY_INSTALLED_GATEWAY_URL is the gateway's
# address, https:// and a host with a port if needed, required with a gateway. Unset or
# blank declares none. Once the instance is set up, Qory Apiary adds each node declared
# and, while it has no key in use, writes a one-time code for it to QORY_ENROLMENT_DIR as
# <name>/code. The pool takes the runs of every workspace with no node pool in use, and
# the gateway serves every organisation. Read in every environment;
# `Apiary.Nodes.Installed.boot!/1` checks them at boot and stops a boot it refuses.
config :apiary, :installed_pool_setting, System.get_env("QORY_INSTALLED_POOL")
config :apiary, :installed_gateway_setting, System.get_env("QORY_INSTALLED_GATEWAY")
config :apiary, :installed_gateway_url_setting, System.get_env("QORY_INSTALLED_GATEWAY_URL")

# AUDIT_RETENTION_DAYS is how long the audit trail keeps an entry: a number of days from
# 30 to the edition's ceiling (Apiary.Edition.audit_retention_max_days/0, 90 in the core),
# 90 by default. Read in every environment, as QORY_FEATURES is; `Apiary.Audit.boot!/0`
# checks it at boot and stops a boot it refuses, one above the ceiling included. Set and
# not blank, it wins over the value an instance admin saves in Instance settings ›
# Configuration (`Apiary.InstanceConfig`); unset or blank, that value applies, else the
# default.
config :apiary, :audit_retention_setting, System.get_env("AUDIT_RETENTION_DAYS")

# AUDIT_ADDRESS_RETENTION_DAYS is how long an audit entry keeps the address and the client
# it came from: 1 day up to the audit trail's period, 90 by default, or the trail's
# period when that is shorter. Checked with AUDIT_RETENTION_DAYS. Set and not blank, it
# wins over the value an instance admin saves in Instance settings › Configuration
# (`Apiary.InstanceConfig`); unset or blank, that value applies, else the default.
config :apiary,
       :audit_address_retention_setting,
       System.get_env("AUDIT_ADDRESS_RETENTION_DAYS")

# DELETION_GRACE_DAYS is how long a workspace or an organisation marked for deletion is
# kept before it is purged: a number of days from 1 to 90, 30 by default. Read in every
# environment; `Apiary.Deletion.boot!/0` checks it at boot and stops a boot it refuses.
# Set and not blank, it wins over the value an instance admin saves in Instance settings ›
# Configuration (`Apiary.InstanceConfig`); unset or blank, that value applies, else the
# default.
config :apiary, :deletion_grace_setting, System.get_env("DELETION_GRACE_DAYS")

# INVITATIONS_PER_DAY is how many invitations an organisation sends in 24 hours: a whole
# number from 1, 20 by default. `Apiary.Instance.boot!/0` checks it at boot and stops a
# boot it refuses. Set and not blank, it wins over the value an instance admin saves in
# Instance settings › Configuration (`Apiary.InstanceConfig`); unset or blank, that value
# applies, else the default. Not read under test: the suite runs with the default,
# whatever the shell running it has set.
if config_env() != :test do
  config :apiary, :invitations_per_day_setting, System.get_env("INVITATIONS_PER_DAY")
end

# SUPPORT_ADDRESS is where "Contact support" leads on the pages and in the emails people
# in an organisation read: an https address or an email address. `Apiary.SupportAddress.boot!/0`
# checks it at boot and stops a boot it refuses. Set and not blank, it wins over the
# address an instance admin saves in Instance settings › General; unset or blank, that
# address applies, else "Contact support" shows as plain text. Not read under test.
if config_env() != :test do
  config :apiary, :support_address_setting, System.get_env("SUPPORT_ADDRESS")
end

# QORY_LAST_BACKUP_FILE is the path of the file the server's backup writes after each good
# backup: one line, the time in UTC, such as 2026-12-27T02:14:05Z. `Apiary.LastBackup`
# reads it when Instance settings › General opens. Unset, the page shows nothing about
# backups. Not read under test, where the tests set it.
if config_env() != :test do
  config :apiary, :last_backup_file, System.get_env("QORY_LAST_BACKUP_FILE")
end

# APIARY_ACCEPT_SIGNING_FINGERPRINT makes a new signing key the instance's on purpose: the
# fingerprint the boot's key check names as the key's when APIARY_SIGNING_SECRET is not the
# one the machines pinned. `Apiary.KeyCheck` records it at boot when it equals the current
# key's, and any other value changes nothing. It names one key, so it needs no reset. Not
# read under test, where the tests set it.
if config_env() != :test do
  config :apiary,
         :accept_signing_fingerprint_setting,
         System.get_env("APIARY_ACCEPT_SIGNING_FINGERPRINT")
end

# TRUSTED_PROXIES names the reverse proxies whose X-Forwarded-For the audit trail believes
# for a request's address: addresses or CIDR ranges separated by commas, none when unset.
# `ApiaryWeb.Origin.boot!/0` checks it at boot and stops a boot it refuses.
config :apiary, :trusted_proxies_setting, System.get_env("TRUSTED_PROXIES")

# An integration is added from a release on github.com, gitlab.com or codeberg.org, or
# from an https address of its description.json; a forge path on any other host is
# refused, since self-hosted forges are not supported. Every fetch of a release, each
# redirect included, reaches public addresses only: a private, loopback, link-local or
# cloud metadata address is refused for every host, and no setting allows one.
#
# INTEGRATION_URL_SOURCES says whether an integration may be added from an https address
# of its description.json, which may be on any host: true (1, yes), the default, or false
# (0, no). An instance open to people the instance admin does not know, such as a cloud
# one, turns it off, so that integrations are added from forges' releases alone; the
# server still follows a release's download links, which its author chooses on GitLab and
# Codeberg, to any public https host. Off, a release already asked for from an address is
# not fetched.
#
# `Apiary.Integrations.Source.boot!/0` checks it at boot and stops a boot it refuses.
# Not read under test: the suite runs with the default, whatever the shell running it has
# set.
if config_env() != :test do
  config :apiary, :integration_url_sources_setting, System.get_env("INTEGRATION_URL_SOURCES")
end

# SSL_CERT_FILE is a PEM file of certificate authorities that adapter calls trust as well
# as the operating system's, for adapters behind a reverse proxy whose certificate a
# private certificate authority signed. Unset or blank adds none. With the `factory`
# feature, `Apiary.Adapters.CallTrust.boot!/0` reads the file at boot and stops a boot
# when the file cannot be read or has no certificate. Not read under test: the suite runs
# without it, whatever the shell running it has set.
if config_env() != :test do
  config :apiary, :ssl_cert_file_setting, System.get_env("SSL_CERT_FILE")
end

# MACHINE_LOG_RETENTION_DAYS is how long a dispatch's machine log is kept after its upload:
# a number of days from 1 to 365, 30 by default. Read in every environment;
# `Apiary.Dispatches.MachineLogs.boot!/0` checks it at boot and stops a boot it refuses.
# Set and not blank, it wins over the value an instance admin saves (`Apiary.InstanceConfig`);
# unset or blank, that value applies, else the default.
config :apiary, :machine_log_retention_setting, System.get_env("MACHINE_LOG_RETENTION_DAYS")

# APIARY_MACHINE_LOGS_DIR is the folder where each dispatch's machine log is kept, one file
# per dispatch, named by its dispatch id (`Apiary.Dispatches.MachineLogStore`). Unset or
# blank, an upload is refused 503 unavailable and nothing is kept, so the node pool's
# starter can send it again once the folder is set. Not read under test: the tests set it.
if config_env() != :test do
  config :apiary, :machine_logs_dir, System.get_env("APIARY_MACHINE_LOGS_DIR")
end

# QORY_HARNESS_URL is the address of the Qory harness's git repository, which a workspace
# of a Qory type starts with and reads at the branch, tag or commit its harness settings
# choose (`Apiary.Harnesses.Qory`): an https address of a repository its host serves to
# anyone. Unset or blank, it is https://github.com/qoryai/harness. Read in every
# environment.
config :apiary, Apiary.Harnesses.Qory,
  url:
    (case String.trim(System.get_env("QORY_HARNESS_URL") || "") do
       "" -> "https://github.com/qoryai/harness"
       url -> url
     end)

# QORY_BUILTIN_HARNESS_URL is the address of the git repository of the built-in harness,
# whose hello example on `main` the run of a test work item composes
# (`Apiary.Harnesses.Builtin`): an https address of a repository its host serves to
# anyone. Unset or blank, it is https://github.com/qoryai/qory. Read in every
# environment.
config :apiary, Apiary.Harnesses.Builtin,
  url:
    (case String.trim(System.get_env("QORY_BUILTIN_HARNESS_URL") || "") do
       "" -> "https://github.com/qoryai/qory"
       url -> url
     end)

# QORY_ARTIFACTS_DIR is the folder where the content of artifacts is kept, one file per
# content, named by its SHA-256 digest (`Apiary.Artifacts.Store.Volume`). Unset or blank,
# it is /var/lib/apiary/artifacts in a release, beside the keys in /var/lib/apiary/keys,
# and tmp/artifacts under the checkout in development. Not read under test: the tests set
# it.
if config_env() != :test do
  config :apiary,
         :artifacts_dir,
         (case System.get_env("QORY_ARTIFACTS_DIR") do
            blank when blank in [nil, ""] ->
              if config_env() == :prod,
                do: "/var/lib/apiary/artifacts",
                else: Path.expand("tmp/artifacts")

            dir ->
              dir
          end)
end

# QORY_REGISTRY is the private image registry's address, with the feature registry,
# which all turns on where QORY_REGISTRY is set: a host and an optional port, with no
# scheme or path, for example registry.qory.example. Its signing key is
# registry-token.key in APIARY_KEYS_DIR (/var/lib/apiary/keys unset), which bin/keys
# writes when QORY_REGISTRY is set.
# `Apiary.Registry.boot!/0` checks both at boot where the feature is on, and stops a boot
# without them. Not read under test: config/test.exs sets them.
if config_env() != :test do
  config :apiary, :registry_setting, System.get_env("QORY_REGISTRY")

  config :apiary, Apiary.Registry,
    key_file:
      Path.join(
        case System.get_env("APIARY_KEYS_DIR") do
          blank when blank in [nil, ""] -> "/var/lib/apiary/keys"
          dir -> dir
        end,
        "registry-token.key"
      )
end

# SIGNUP_ORGANISATIONS and SIGNUP_OPERATORS say whether someone without an invitation may
# sign up, and whether someone signed in may create another organisation, of each kind:
# `open` or `closed` (guides/admin.md). An instance admin saves both on Instance
# settings › Configuration, applied at once; a variable set and not empty overrides the
# page, and unset or empty leaves it to the page, closed until saved (`ApiaryPro.SignUp`).
# The boot (`Apiary.Edition.boot!/0`, `ApiaryPro.SignUp.boot!/0`) checks them and stops
# on a value it cannot use; the instance's set-up, by its set-up link (`Apiary.Setup`),
# makes the instance organisation whatever they say. Not read under test: the suite's
# values are config/test.exs's, whatever the shell running it has set.
if config_env() != :test do
  config :apiary, :sign_up_organisations_setting, System.get_env("SIGNUP_ORGANISATIONS")
  config :apiary, :sign_up_operators_setting, System.get_env("SIGNUP_OPERATORS")
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :apiary, ApiaryWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/apiary_web/router\.ex$"E,
        ~r"lib/apiary_web/(controllers|live|components)/.*\.(ex|heex)$"E,
        # The edition's router, pages and components, and its Gettext translations
        ~r"lib/apiary_pro_web/.*\.(ex|heex)$"E,
        ~r"lib/apiary_pro_web\.ex$"E,
        ~r"priv/gettext_pro/.*\.po$"E,
        # The component storybook's stories
        ~r"storybook/.*\.exs$"E
      ]
    ]

  # DATABASE_URL, when set in the untracked mise.local.toml, replaces dev.exs's database.
  if database_url = System.get_env("DATABASE_URL") do
    config :apiary, Apiary.Repo, url: database_url
  end

  # The host links are generated for. A local reverse proxy may serve the dev server
  # under another name: set PHX_HOST (or a full PUBLIC_URL) in mise.local.toml or the
  # shell, so that name stays out of tracked files.
  dev_url =
    case System.get_env("PUBLIC_URL") do
      nil -> [host: System.get_env("PHX_HOST") || "localhost"]
      public_url -> parse_public_url.(public_url)
    end

  config :apiary, ApiaryWeb.Endpoint, url: dev_url
end

if config_env() == :prod do
  # The keys bin/keys generates at first start, in $APIARY_KEYS_DIR/apiary.env
  # (Apiary.KeysFile): SECRET_KEY_BASE, APIARY_ENCRYPTION_SECRET, APIARY_SIGNING_SECRET and
  # DATABASE_PASSWORD. key_env gives each from the environment, or from the file where the
  # environment does not set it: the environment always wins.
  keys_file = Apiary.KeysFile.read(System.get_env("APIARY_KEYS_DIR"))
  key_env = &Apiary.KeysFile.get(keys_file, &1)

  # APIARY_ENCRYPTION_SECRET and APIARY_SIGNING_SECRET are 32 bytes, in base64 (44
  # characters, as openssl rand -base64 32 prints them) or in hex (64 characters, either
  # case). Both forms are decoded to the bytes, and only the bytes are used and compared.
  # nil for anything else.
  decode_key = fn value ->
    decoded =
      if byte_size(value) == 64,
        do: Base.decode16(value, case: :mixed),
        else: Base.decode64(value)

    with {:ok, <<_::binary-size(32)>> = key} <- decoded, do: key, else: (_ -> nil)
  end

  # ## Database

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: postgres://USER:PASS@HOST/DATABASE
      """

  # The password when DATABASE_URL carries none, from the environment or the keys file.
  database_password = key_env.("DATABASE_PASSWORD")

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # The URL, TLS as its sslmode and sslrootcert say, and the password (Apiary.DatabaseUrl).
  repo_options = Apiary.DatabaseUrl.repo_options(database_url, database_password)

  config :apiary, Apiary.Repo, repo_options

  config :apiary, Apiary.Repo,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # Pending migrations run at boot, before the endpoint serves (an upgrade is a
  # restart). MIGRATE_ON_BOOT=false leaves them to `bin/migrate`.
  config :apiary, migrate_on_boot: System.get_env("MIGRATE_ON_BOOT", "true") not in ~w(false 0 no)

  # ## Secrets

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    key_env.("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      With compose.yaml, the service keys generates it at first start, in /var/lib/apiary/keys/apiary.env.
      """

  # APIARY_ENCRYPTION_SECRET is what every key the instance uses is derived from
  # (Apiary.KeyDerivation): the stored values' and the integrity codes'. Changing it makes every stored secret unreadable, so keep
  # it with the database backups.
  encryption_secret =
    case key_env.("APIARY_ENCRYPTION_SECRET") do
      nil ->
        raise """
        environment variable APIARY_ENCRYPTION_SECRET is missing.
        It is 32 random bytes in base64. Generate one with: openssl rand -base64 32
        With compose.yaml, the service keys generates it at first start, in /var/lib/apiary/keys/apiary.env.
        """

      value ->
        decode_key.(value) ||
          raise """
          environment variable APIARY_ENCRYPTION_SECRET is not 32 bytes in base64 (44 characters) or in hex (64 characters).
          Generate one with: openssl rand -base64 32
          """
    end

  config :apiary, Apiary.KeyDerivation, secret: encryption_secret

  # APIARY_SIGNING_SECRET is the seed of the instance's Ed25519 signing key
  # (Apiary.SigningKey): it signs every answer to a gateway, and every machine pins its
  # public key as apiary_public_key. It is a separate secret, never derived from
  # APIARY_ENCRYPTION_SECRET, and has no fallback. Changing it means pinning every machine
  # again, so keep it with APIARY_ENCRYPTION_SECRET. Refused here: the same bytes as
  # APIARY_ENCRYPTION_SECRET, and the dev and test seeds config/dev.exs and
  # config/test.exs publish; `Apiary.SigningKey.boot!/0` refuses the fixture seeds of
  # Forager's contract. Every comparison is in constant time, and no message here carries a
  # value.
  signing_seed =
    case key_env.("APIARY_SIGNING_SECRET") do
      nil ->
        raise """
        environment variable APIARY_SIGNING_SECRET is missing.
        It is 32 random bytes in base64, generated apart from APIARY_ENCRYPTION_SECRET.
        Generate one with: openssl rand -base64 32
        With compose.yaml, the service keys generates it at first start, in /var/lib/apiary/keys/apiary.env.
        """

      value ->
        decode_key.(value) ||
          raise """
          environment variable APIARY_SIGNING_SECRET is not 32 bytes in base64 (44 characters) or in hex (64 characters).
          Generate one with: openssl rand -base64 32
          """
    end

  if :crypto.hash_equals(signing_seed, encryption_secret) do
    raise """
    environment variable APIARY_SIGNING_SECRET is the same value as APIARY_ENCRYPTION_SECRET.
    It must be a separate secret. Generate one with: openssl rand -base64 32
    """
  end

  # The seeds config/dev.exs and config/test.exs set, public in this repository. Every
  # comparison runs, so the time taken says nothing about which one matched.
  published_seed? =
    Enum.reduce(
      ["qory apiary dev signing seed 001", "qory apiary test signing seed 01"],
      false,
      fn published, matched -> :crypto.hash_equals(signing_seed, published) or matched end
    )

  if published_seed? do
    raise """
    environment variable APIARY_SIGNING_SECRET is the development or test seed this repository publishes.
    Generate one with: openssl rand -base64 32
    """
  end

  config :apiary, Apiary.SigningKey, seed: signing_seed

  # ## Public address and HTTP

  public_url =
    System.get_env("PUBLIC_URL") ||
      (System.get_env("PHX_HOST") && "https://#{System.get_env("PHX_HOST")}") ||
      raise """
      environment variable PUBLIC_URL is missing.
      It is the address of this instance, for example: https://qory.example
      """

  url = parse_public_url.(public_url)
  public_host = Keyword.fetch!(url, :host)

  config :apiary, :public_url_scheme, Keyword.fetch!(url, :scheme)

  config :apiary, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :apiary, ApiaryWeb.Endpoint,
    url: url,
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: String.to_integer(System.get_env("PORT") || "4100")
    ],
    secret_key_base: secret_key_base

  # TLS is expected to be terminated by a reverse proxy in front of PORT. To serve TLS
  # from the release itself, add an `https:` key here; see `Plug.SSL.configure/1`.

  # ## Mail

  # Every email is sent from MAIL_FROM; `Apiary.Mailer.from/0` reads it.
  config :apiary, :mail_from, System.get_env("MAIL_FROM") || "qory@#{public_host}"

  # An empty SMTP_RELAY (the line left blank in .env) is an unset one.
  smtp_relay =
    case System.get_env("SMTP_RELAY") do
      nil -> nil
      value -> if String.trim(value) == "", do: nil, else: String.trim(value)
    end

  case smtp_relay do
    nil ->
      # No relay: Qory Apiary starts, and sends no email (`Apiary.Mail.source/0` is
      # `:none`, and the boot says so in one line). The adapter is unset, so the one
      # config/config.exs names for development is not used.
      config :apiary, Apiary.Mailer, adapter: nil

    relay ->
      smtp_port = String.to_integer(System.get_env("SMTP_PORT") || "587")

      smtp_tls =
        case System.get_env("SMTP_TLS") || "always" do
          "always" -> :always
          "if_available" -> :if_available
          "never" -> :never
          _ -> raise "environment variable SMTP_TLS must be always, if_available or never"
        end

      # An empty SMTP_USERNAME (the line left blank in .env) is an unset one: no
      # authentication, not authentication as nobody.
      smtp_username =
        case System.get_env("SMTP_USERNAME") do
          nil -> nil
          value -> if String.trim(value) == "", do: nil, else: value
        end

      # Port 465 means implicit TLS on connect; every other port uses STARTTLS as
      # SMTP_TLS says. TLS checks the relay's certificate against the system's
      # certificate authorities and the relay's name, and the relay is the host
      # connected to, as for the settings saved in Instance settings › Mail
      # (`Apiary.Mail.TLS.smtp_options/2`).
      implicit_tls = smtp_port == 465

      # The username and password only with a username: the adapter refuses either as nil.
      credentials =
        if smtp_username,
          do: [username: smtp_username, password: System.get_env("SMTP_PASSWORD") || ""],
          else: []

      mailer =
        [
          adapter: Swoosh.Adapters.SMTP,
          relay: relay,
          port: smtp_port,
          auth: if(smtp_username, do: :always, else: :never),
          ssl: implicit_tls,
          tls: if(implicit_tls, do: :never, else: smtp_tls),
          retries: 2
        ] ++ credentials

      config :apiary, Apiary.Mailer, mailer ++ Apiary.Mail.TLS.smtp_options(relay, implicit_tls)
  end

  # ## Logs

  # One JSON object per line on stdout, for any log shipper. Metadata is an explicit
  # list so nothing unexpected (and never a header or a body) reaches the log.
  config :apiary, json_logs: true

  config :logger, :default_handler,
    formatter:
      LoggerJSON.Formatters.Basic.new(
        metadata: [
          :request_id,
          :organisation_id,
          :workspace_id,
          :user_id,
          :duration_us,
          :application,
          :domain,
          :mfa,
          :module,
          :function,
          :file,
          :line,
          :pid,
          :crash_reason,
          :initial_call,
          :registered_name
        ]
      ),
    # No burst limit: past 500 events a second the handler would drop the rest unseen, and a
    # first boot's migrations log more than that just before the set-up link. A burst makes
    # the code logging it wait instead; the queue limits stay, and say when they drop
    # events.
    config: [burst_limit_enable: false]
end
