defmodule Apiary.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  # The jobs Oban's cron plugin enqueues, in UTC: once a day, the audit trail's retention
  # sweep (`Apiary.Audit.PruneSweep`), the sweep of invitations expired for 30 days
  # (`Apiary.Organisations.InvitationSweep`), the purge of what was deleted and is past
  # its grace period (`Apiary.Deletion.PurgeSweep`) and the read of the model lists of
  # models.dev (`Apiary.ModelChoices.ModelListJob`); then, every ten minutes, the purge of
  # the request signatures an adapter's replay check no longer needs
  # (`Apiary.Adapters.SeenRequestsPurge`); every five minutes, the read of the newest
  # commit of the Qory harness's `main` (`Apiary.Harnesses.QoryRefresh`); then, every
  # minute, the sweep of the claims of node pools whose lease lapsed
  # (`Apiary.Dispatches.Sweep`) and the pass of the gates whose change requests are all
  # accepted (`Apiary.Stages.AcceptedSweep`); and every six hours, the refresh of the
  # sign-ins of model keys that no run has refreshed for 7 days
  # (`Apiary.ModelKeys.LoginSweep`). The edition's follow (`Apiary.Edition.crontab/0`).
  @crontab [
    {"40 2 * * *", Apiary.Audit.PruneSweep},
    {"50 2 * * *", Apiary.Organisations.InvitationSweep},
    {"20 3 * * *", Apiary.Deletion.PurgeSweep},
    {"50 3 * * *", Apiary.ModelChoices.ModelListJob},
    {"*/10 * * * *", Apiary.Adapters.SeenRequestsPurge},
    {"*/5 * * * *", Apiary.Harnesses.QoryRefresh},
    {"* * * * *", Apiary.Dispatches.Sweep},
    {"* * * * *", Apiary.Stages.AcceptedSweep},
    {"25 */6 * * *", Apiary.ModelKeys.LoginSweep}
  ]

  @doc """
  The time of day, in UTC, a daily job of the core's crontab runs at: `~T[02:40:00]` for
  `Apiary.Audit.PruneSweep`. Read from the crontab, so a page that names the time says
  the one Oban runs the job at.
  """
  @spec daily_at(module) :: Time.t()
  def daily_at(worker) do
    {expression, ^worker} = List.keyfind!(@crontab, worker, 1)
    [minute, hour, "*", "*", "*"] = String.split(expression)
    Time.new!(String.to_integer(hour), String.to_integer(minute), 0)
  end

  @impl true
  def start(_type, _args) do
    # First, so a wrong QORY_FEATURES, or an edition's features that do not add up, stops
    # the boot before anything is started.
    Apiary.Features.boot!()
    # Then the adapters installed with Qory Apiary, which need the features: a malformed
    # QORY_INSTALLED_ADAPTERS, one that names adapters without their feature, or a
    # QORY_ENROLMENT_DIR that is not an absolute path, stops the boot too. The folder of
    # each adapter listed is made now, so that the adapter that mounts it finds it before
    # the instance is set up; a folder that cannot be made is said and stops nothing.
    adapters = Apiary.Adapters.Installed.boot!()
    :ok = Apiary.Adapters.Installed.make_folders()
    # Then the instance's node pool and gateway, declared by QORY_INSTALLED_POOL,
    # QORY_INSTALLED_GATEWAY and QORY_INSTALLED_GATEWAY_URL, checked against the adapters'
    # names, their folders made as the adapters' are.
    Apiary.Nodes.Installed.boot!(adapters)
    :ok = Apiary.Nodes.Installed.make_folders()
    # As early, so a wrong AUDIT_RETENTION_DAYS, DELETION_GRACE_DAYS, INVITATIONS_PER_DAY,
    # TRUSTED_PROXIES, APIARY_SIGNING_SECRET or integration setting stops the boot too, and
    # so does an edition's table or subject the core has already, or a page whose feature
    # is none there is.
    Apiary.SigningKey.boot!()
    Apiary.Audit.boot!()
    Apiary.Deletion.boot!()
    Apiary.Deletion.Tables.boot!()
    Apiary.Instance.boot!()
    # A SUPPORT_ADDRESS that is neither an https address nor an email address stops the
    # boot too.
    Apiary.SupportAddress.boot!()
    # A malformed QORY_SETUP_CODE_SHA256 stops the boot too.
    Apiary.Setup.preset!()
    Apiary.Dispatches.MachineLogs.boot!()
    ApiaryWeb.Origin.boot!()
    Apiary.Integrations.Source.boot!()
    ApiaryWeb.Features.boot!()
    # With the `registry` feature or QORY_REGISTRY set: a missing or malformed
    # QORY_REGISTRY, and a registry signing key that is missing or not a P-256 key, stop
    # the boot too.
    Apiary.Registry.boot!()
    # An SSL_CERT_FILE that cannot be read or has no certificate stops the boot too.
    Apiary.Adapters.CallTrust.boot!()
    # The commit the release was built from, for GET /health.
    Apiary.Revision.boot!()
    # Then the edition's own settings, once the core's are known to be right.
    :ok = Apiary.Edition.boot!()
    # A database connection encrypted without its certificate checked is said once.
    Apiary.DatabaseUrl.boot()
    # A PUBLIC_URL over plain http on a host other than localhost is said once, when the
    # endpoint serves: browsers drop the sign-in cookies there.
    ApiaryWeb.Endpoint.warn_plain_http()
    # Keeps an access key's secret out of log lines; Apiary.SecretLogFilter says what it
    # covers and what it does not.
    Apiary.SecretLogFilter.install()
    # A page's debug lines (its mount, its parameters and its events) with every value
    # `[FILTERED]`, in place of LiveView's.
    ApiaryWeb.LiveViewLog.attach()
    attach_request_log()
    # A job's failure, cancellation or discard is one line, with its organisation and
    # workspace ids and without its arguments.
    Apiary.Job.Log.attach()

    children = children()

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Apiary.Supervisor]

    with {:ok, _pid} = started <- Supervisor.start_link(children, opts) do
      # The pages read the Qory harness's stored files: the first read comes now, not at
      # the cron's next tick.
      :ok = Apiary.Harnesses.QoryRefresh.enqueue_at_boot()
      started
    end
  end

  @doc false
  # The supervisor's children, in the order they start. The edition's processes come once
  # the core's are up and before requests come; the set-up link's step (`Apiary.Setup`),
  # which logs the link until the instance is set up, after them, and just before the
  # endpoint.
  def children do
    [
      ApiaryWeb.Telemetry,
      Apiary.Repo,
      {DNSCluster, query: Application.get_env(:apiary, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Apiary.PubSub},
      {Task.Supervisor, name: Apiary.Runs.TaskSupervisor},
      # Each attempt of a call to an adapter, bounded in time (`Apiary.Adapters.Calls`).
      {Task.Supervisor, name: Apiary.Adapters.Calls.Supervisor},
      # Each call that refreshes a model key's sign-in, bounded in time
      # (`Apiary.ModelKeys.LoginRefresh`).
      {Task.Supervisor, name: Apiary.ModelKeys.LoginRefresh.supervisor()},
      # Each call of a model key's device sign-in, bounded in time
      # (`Apiary.ModelKeys.LoginDevice`), and each sign-in, which belongs to the process of
      # its form (`Apiary.ModelKeys.DeviceSignIn`).
      {Task.Supervisor, name: Apiary.ModelKeys.LoginDevice.supervisor()},
      # At most 200 sign-ins at once: each lives 30 minutes at most and polls no faster than
      # once every 5 seconds (`Apiary.ModelKeys.LoginDevice` reads a shorter interval as 5),
      # so 200 sign-ins make 40 calls a second to the provider at most. A sign-in over the
      # bound does not start, and its form shows a failed sign-in.
      {DynamicSupervisor,
       name: Apiary.ModelKeys.DeviceSignIn.supervisor(), strategy: :one_for_one, max_children: 200},
      # The time of each call to an adapter, later than the one before
      # (`Apiary.Adapters.CallClock`).
      Apiary.Adapters.CallClock,
      Apiary.Runs.RateLimit,
      Apiary.Nodes.Throttle,
      # The files read from public harness repositories, by commit
      # (`Apiary.Harnesses.PublicGit.Cache`).
      Apiary.Harnesses.PublicGit.Cache,
      # What was decoded of the stored files of the Qory harness, by commit
      # (`Apiary.Harnesses.Qory.Memo`).
      Apiary.Harnesses.Qory.Memo,
      # Whether a model provider's saved settings fit the catalogue entry of its kind, by
      # the settings and the entry (`Apiary.Connections.SettingsFit`).
      Apiary.Connections.SettingsFit,
      # The holds of adapters' reads of their change feeds, a few per key
      # (`ApiaryWeb.Contract.ChangesController`).
      {Registry, keys: :unique, name: ApiaryWeb.Contract.ChangesController.Holds},
      # The holds of node pools' claims, a few per key
      # (`ApiaryWeb.Contract.PoolClaimController`).
      {Registry, keys: :unique, name: ApiaryWeb.Contract.PoolClaimController.Holds}
    ] ++
      migrator() ++
      key_check() ++
      features_cache() ++
      Apiary.Registry.InstanceName.children() ++
      mail_cache() ++
      instance_config_cache() ++
      product_name_cache() ++
      support_address_cache() ++
      [
        # The job queue, after the migrator so its tables exist when it
        # starts. `Apiary.Job` is what every job runs inside.
        {Oban, oban()}
      ] ++
      liveness() ++
      retention() ++
      installer() ++
      Apiary.Edition.children() ++
      first_versions() ++
      setup() ++
      [
        # Start to serve requests, typically the last entry
        endpoint(),
        # After the endpoint, so a stop reaches it first: it cuts the requests still open
        # when the endpoint's stop has lasted its limit (`ApiaryWeb.EndpointDeadline`).
        {ApiaryWeb.EndpointDeadline,
         endpoint: ApiaryWeb.Endpoint, timeout: ApiaryWeb.Endpoint.stop_timeout()}
      ]
  end

  # The endpoint, once an `https:` in its configuration has the bound on a fragmented
  # message and the stop's limit that config/config.exs sets for `http:`
  # (`ApiaryWeb.Endpoint.bound_https/1`). Kept in the application's environment, which the
  # endpoint reads as it starts. Without an `https:`, the environment is left as it is.
  defp endpoint do
    config = Application.get_env(:apiary, ApiaryWeb.Endpoint, [])
    bounded = ApiaryWeb.Endpoint.bound_https(config)

    if bounded != config do
      Application.put_env(:apiary, ApiaryWeb.Endpoint, bounded)
    end

    ApiaryWeb.Endpoint
  end

  # Oban's configuration with the crontab built here, the core's and the edition's, so an
  # edition never restates Oban's configuration. Kept in the application's environment as
  # Oban runs with it.
  defp oban do
    config =
      Keyword.put(
        Application.fetch_env!(:apiary, Oban),
        :crontab,
        @crontab ++ Apiary.Edition.crontab()
      )

    Application.put_env(:apiary, Oban, config)
    config
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ApiaryWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Migrations run before the endpoint starts, so a release never serves against a
  # schema it does not know. Production turns this on in config/runtime.exs.
  defp migrator do
    if Application.get_env(:apiary, :migrate_on_boot, false) do
      [Apiary.Release.Migrator]
    else
      []
    end
  end

  # Version 1 of the policy of each workspace that has none, then a render again of every
  # workspace, after the key check, because a render has the hosts of the integrations
  # that reach the workspace, and after the caches and the edition's processes, before the
  # endpoint. Only where the migrator runs: with MIGRATE_ON_BOOT=false, `bin/migrate`
  # writes the versions 1 and renders every workspace again.
  defp first_versions do
    if Application.get_env(:apiary, :migrate_on_boot, false) do
      [Apiary.Release.FirstVersions]
    else
      []
    end
  end

  # The check that the instance runs with the keys it first started with, after the
  # migrator so the columns it reads exist, and before anything serves. It runs with
  # MIGRATE_ON_BOOT=false too. Off in test, where the tests call `Apiary.KeyCheck.check/0`.
  defp key_check do
    if Apiary.KeyCheck.enabled?(), do: [Apiary.KeyCheck], else: []
  end

  # Off in test, where the tests call `Apiary.Setup.boot/0` themselves.
  defp setup do
    if Apiary.Setup.enabled?(), do: [Apiary.Setup], else: []
  end

  # The node's copy of the features in force (`Apiary.Features.Saved`), after the migrator
  # so their columns exist, and before the job queue and the endpoint, which read them. Off
  # in test, where the suite sets the features.
  defp features_cache do
    if Apiary.Features.Cache.enabled?(), do: [Apiary.Features.Cache], else: []
  end

  # The node's copy of the mail settings an instance admin saved, after the migrator so
  # their columns exist, and before anything that sends an email: it says once, then, when
  # no mail is set (`Apiary.Mail.boot/0`). Off in test, where `Apiary.Mail` reads them from
  # each test's sandbox.
  defp mail_cache do
    if Apiary.Mail.Cache.enabled?(), do: [Apiary.Mail.Cache], else: []
  end

  # The node's copy of the settings an instance admin saved in Instance settings ›
  # Configuration, after the migrator so their columns exist, and before anything that
  # reads them: the audit trail's job, a deletion or an invitation. Off in test, where
  # `Apiary.InstanceConfig` reads them from each test's sandbox.
  defp instance_config_cache do
    if Apiary.InstanceConfig.Cache.enabled?(), do: [Apiary.InstanceConfig.Cache], else: []
  end

  # The node's copy of the product's name an instance admin set, after the migrator so its
  # column exists, and before anything that shows a page or sends an email. Off in test,
  # where `Apiary.ProductName` reads it from each test's sandbox.
  defp product_name_cache do
    if Apiary.ProductName.Cache.enabled?(), do: [Apiary.ProductName.Cache], else: []
  end

  # The node's copy of the support address an instance admin saved, after the migrator so
  # its column exists, and before anything that shows a page or sends an email. Off in
  # test, where `Apiary.SupportAddress` reads it from each test's sandbox.
  defp support_address_cache do
    if Apiary.SupportAddress.Cache.enabled?(), do: [Apiary.SupportAddress.Cache], else: []
  end

  # The lost-run check, after the migrator so it never reads a schema it does not know.
  # Off in test, where the tests call `Apiary.Runs.Liveness.check/1` themselves.
  defp liveness do
    if Apiary.Runs.Liveness.enabled?(), do: [Apiary.Runs.Liveness], else: []
  end

  # The installer of the adapters installed with Qory Apiary, after the migrator and the
  # job queue, so the tables it writes exist. It waits until the instance is set up. Off in
  # test, where the tests call `Apiary.Adapters.Installer.pass/0` themselves.
  defp installer do
    if Apiary.Adapters.Installer.enabled?(), do: [Apiary.Adapters.Installer], else: []
  end

  # The daily retention job, after the migrator like the lost-run check. Off in test,
  # where the tests call `Apiary.Retention.prune_all/1` themselves.
  defp retention do
    if Apiary.Retention.Scheduler.enabled?(), do: [Apiary.Retention.Scheduler], else: []
  end

  # One JSON line per request, from the endpoint's `Plug.Telemetry` stop event. The
  # line carries method, path, status, duration, remote ip and user agent; never
  # request headers or bodies. The Phoenix request logger is off in production
  # (config/prod.exs) so each request is logged once. `ApiaryWeb.RequestLog` replaces
  # the bearer token in the paths that carry one before the line is written.
  defp attach_request_log do
    if Application.get_env(:apiary, :json_logs, false) do
      ApiaryWeb.RequestLog.attach()
    end
  end
end
