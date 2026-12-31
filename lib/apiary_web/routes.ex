defmodule ApiaryWeb.Routes do
  @moduledoc """
  The core's routes, as macros a router calls: `ApiaryWeb.Router` calls them and nothing
  else, and an edition's router (`ApiaryWeb.Edition.router/0`) calls them too, with its
  routes in their blocks and beside them.

      use ApiaryWeb, :router
      import ApiaryWeb.Routes

      pipelines()
      public_routes()
      account_routes()
      visitor_routes()
      instance_routes()
      organisation_routes()

  - `pipelines/0`: `:browser`, `:browser_json` (JSON for a signed-in page), `:api`,
    `:docs_admin` (the files of the documentation for instance admins),
    `:contract` (a signed request of the server contract), `:contract_events`,
    `:contract_registration` and `:contract_run_api` (the same, each typing its body and
    held to a bucket of the key's rate limit), `:application_form` (a recent sign-in,
    `ApiaryWeb.RecentSignIn`) and `:path_scope` (the reserved names,
    `ApiaryWeb.ReservedSlugs`), with the plugs of `ApiaryWeb.UserAuth` the routes pipe
    through imported. First, since the others pipe through them.
  - `public_routes/0`: the home page, `/docs`, `/health`, the server contract under
    `/.well-known` and `/v1`, enrolment among it, and, where `:dev_routes` is set, `/dev`.
  - `storybook_routes/0`: the component storybook at `/dev/storybook` (`docs/ui.md`,
    Storybook), where `:dev_routes` is set and the storybook's dependency, a development
    one, is there. `ApiaryWeb.Router` calls it; an edition's router does not, since the
    stories are this checkout's.
  - `account_routes/1`: a signed-in person's pages under `/users` and an invitation's
    continuation, behind sign-in, in the `live_session :require_authenticated_user`.
  - `visitor_routes/1`: registration, log-in, an invitation, a password link and the
    set-up link, for anyone, in the `live_session :current_user`, with the session's
    controller routes.
  - `instance_routes/1`: the Instance level's pages under `/instance`, behind sign-in, in
    the `live_session :instance`; each page checks access itself. Before
    `organisation_routes/1`, whose `/:org` would take `/instance`.
  - `organisation_routes/1`: the organisation's pages under `/:org/…` and a workspace's
    under `/:org/:workspace/…`, in the `live_session :workspace`, with the palette's
    answers (`/:org/jump`, `/:org/:workspace/jump`) and a run's raw log beside them,
    last: `/:org` and `/:org/:workspace` would match every path of one or two segments
    before them. The first segment is never one of `ApiaryWeb.ReservedSlugs.organisation/0`,
    the second of an organisation's never one of `ApiaryWeb.ReservedSlugs.workspace/0`;
    `test/apiary_web/reserved_slugs_test.exs` holds both lists to the router's routes.

  The four route macros that hold a `live_session` take a `do` block, the caller's routes
  in that `live_session`, with its `on_mount` hooks and pipelines: after the core's in
  `:require_authenticated_user`, `:current_user` and `:instance`, and in `:workspace` after the
  organisation's pages and before `/:org/:workspace`, so that an organisation page of
  the caller's is not taken for a workspace. The block is wrapped in
  `scope "/", alias: false`, so it names its modules in full:

      organisation_routes do
        live "/:org/reports", MyEditionWeb.ReportLive, :index
      end

  They also take `except:`, a literal list of the core's paths, written in full, that the
  caller serves with its routes instead (every route at such a path is left out): a
  page whose behaviour differs is the caller's page at the core's path. A path that is not
  one of the macro's raises `ArgumentError`.

      visitor_routes except: ["/users/register"] do
        live "/users/register", MyEditionWeb.RegistrationLive, :new
      end
  """

  # Where a macro's block goes among its routes.
  @block :"$apiary_web_routes_block"

  # The router's calls that define a route at their first argument's path.
  @verbs [:live, :get, :post, :put, :patch, :delete, :forward, :live_dashboard]

  @doc """
  pipelines/0 defines the pipelines the core's routes pipe through, and imports the plugs
  of `ApiaryWeb.UserAuth` they name.
  """
  defmacro pipelines do
    quote do
      import ApiaryWeb.UserAuth,
        only: [
          fetch_current_scope_for_user: 2,
          require_authenticated_user: 2,
          require_authenticated_json: 2,
          fetch_path_scope: 2
        ]

      pipeline :browser do
        plug :accepts, ["html"]
        plug :fetch_session
        plug :fetch_live_flash
        plug :put_root_layout, html: {ApiaryWeb.Layouts, :root}
        plug :protect_from_forgery
        plug :put_secure_browser_headers
        plug :fetch_current_scope_for_user
        plug ApiaryWeb.Lingo
      end

      pipeline :api do
        plug :accepts, ["json"]
      end

      # The files of the documentation for instance admins (`/docs/admin`): the signed-in
      # person, with no `accepts`, since its pages load scripts, styles and fonts. The root
      # layout is the one the usual 404 page has.
      pipeline :docs_admin do
        plug :fetch_session
        plug :put_root_layout, html: {ApiaryWeb.Layouts, :root}
        plug :put_secure_browser_headers
        plug :fetch_current_scope_for_user
      end

      # JSON for a signed-in person's page, such as the palette's answers: the browser's
      # session, cookie and words, without its HTML.
      pipeline :browser_json do
        plug :accepts, ["json"]
        plug :fetch_session
        plug :fetch_live_flash
        plug :put_secure_browser_headers
        plug :fetch_current_scope_for_user
        plug ApiaryWeb.Lingo
      end

      # A request of the server contract, signed with a node's access key: discovery.
      pipeline :contract do
        plug :accepts, ["json"]
        plug ApiaryWeb.Contract.SignedRequest
      end

      # The same, for the events endpoint, which takes a batch and spends the key's bucket
      # of the rate limit.
      pipeline :contract_events do
        plug :accepts, ["json"]

        plug ApiaryWeb.Contract.SignedRequest,
          rate_limit: :events,
          content_type: "application/cloudevents-batch+json"
      end

      # The same, for the run endpoint, which takes a registration, an attach and an
      # outcome, answers a reload, and spends a bucket of the key's own, apart from the
      # events endpoint's.
      pipeline :contract_registration do
        plug :accepts, ["json"]

        plug ApiaryWeb.Contract.SignedRequest,
          rate_limit: :registration,
          content_type: "application/json"
      end

      # The same, for the run API, which also takes the key of a log-in from the terminal,
      # for the run that the key's person has (`ApiaryWeb.Contract.RunApi.Run`).
      pipeline :contract_run_api do
        plug :accepts, ["json"]

        plug ApiaryWeb.Contract.SignedRequest,
          rate_limit: :registration,
          content_type: "application/json",
          with_login: true
      end

      # A request of an adapter, signed with the adapter's access key, as the integration
      # contract has it (`ApiaryWeb.Contract.AdapterRequest`), which spends the key's bucket
      # for adapters. Of the `factory` feature, and left out of the module reference.
      @doc false
      pipeline :contract_adapter do
        plug :accepts, ["json"]
        plug ApiaryWeb.Contract.AdapterRequest
      end

      # A request of a node pool's starter, signed with the pool's access key, as the
      # provisioner contract has it: verified as an adapter's is
      # (`ApiaryWeb.Contract.AdapterRequest`, `kind: :pool`), and spending the key's bucket
      # for node pools. Of the `factory` feature, and left out of the module reference.
      @doc false
      pipeline :contract_pool do
        plug :accepts, ["json"]
        plug ApiaryWeb.Contract.AdapterRequest, kind: :pool
      end

      # A run's diagnostics, the run list and the variable list, signed with a diagnostics
      # key, which no other pipeline takes.
      pipeline :contract_diagnostics do
        plug :accepts, ["json"]
        plug ApiaryWeb.Contract.SignedRequest, kinds: [:diagnostics]
      end

      # A person's set and unset of a variable or a secret, signed with their member key, in
      # a bucket that only member keys spend.
      pipeline :contract_member do
        plug :accepts, ["json"]

        plug ApiaryWeb.Contract.SignedRequest,
          kinds: [:member],
          rate_limit: :member,
          content_type: "application/json"
      end

      # A person's calls from the terminal, with the feature `secrets`: signed with the
      # member key of a log-in from the terminal, and no other. Not `:contract_member`, which
      # is the same but for one answer: with the route's feature off, a signed request here
      # is an unknown path (`ApiaryWeb.Features.Routes`).
      pipeline :contract_login do
        plug :accepts, ["json"]

        plug ApiaryWeb.Contract.SignedRequest,
          kinds: [:member],
          rate_limit: :member,
          content_type: "application/json"
      end

      # First for the organisation's and the workspace's pages: a segment in the place of
      # a slug that can never be one answers as a path the router does not know.
      pipeline :path_scope do
        plug ApiaryWeb.ReservedSlugs
      end

      # The forms of Instance settings › Applications: a recent sign-in before they open.
      pipeline :application_form do
        plug ApiaryWeb.RecentSignIn, :"connected_application.create"
      end
    end
  end

  @doc """
  public_routes/0 defines the routes that answer without sign-in: the home page, the
  documentation, health, the server contract, signing in to a connected application and the
  development routes.
  """
  defmacro public_routes do
    quote do
      # The documentation for instance admins, every guide included, which only a
      # signed-in instance admin reaches; anyone else is answered 404
      # (`ApiaryWeb.DocsController.admin/2`). Before /docs/*path, which would take it.
      scope "/", ApiaryWeb do
        pipe_through :docs_admin

        get "/docs/admin", DocsController, :admin
        get "/docs/admin/*path", DocsController, :admin
      end

      scope "/", ApiaryWeb do
        pipe_through :browser

        get "/", PageController, :home

        # The documentation. The endpoint serves the built files under /docs; these answer
        # /docs itself and what was not found. Public: no authentication.
        get "/docs", DocsController, :index
        get "/docs/*path", DocsController, :missing
      end

      scope "/", ApiaryWeb do
        pipe_through :api

        get "/health", HealthController, :show
      end

      # Signing in to a connected application (`ApiaryWeb.OauthController`,
      # docs/contract/sign-in.md): the page a person comes to with their session, and the
      # four addresses that the application itself asks.
      scope "/oauth", ApiaryWeb do
        pipe_through :browser

        get "/authorize", OauthController, :authorize
      end

      scope "/", ApiaryWeb do
        get "/.well-known/openid-configuration", OauthController, :configuration
        get "/oauth/keys", OauthController, :keys
        post "/oauth/token", OauthController, :token
        post "/oauth/revoke", OauthController, :revoke
      end

      # The private image registry's token route, with the feature `registry`: a
      # run's gateway sets the run's credential on the request, and no pipeline reads more
      # than the controller does (`ApiaryWeb.RegistryTokenController`). Every method but
      # GET is told 405.
      scope "/", ApiaryWeb do
        get "/registry/token", RegistryTokenController, :show
        match :*, "/registry/token", RegistryTokenController, :method_not_allowed
      end

      # The server contract: signed requests, discovery, events, a run's registration,
      # reload, attach and outcome.
      scope "/.well-known", ApiaryWeb.Contract do
        pipe_through :contract

        get "/qory-configuration", ConfigurationController, :show
      end

      # Enrolment: no access key yet, so no signed request; the code and the proof
      # authenticate it (`ApiaryWeb.Contract.EnrolmentController`).
      scope "/.well-known", ApiaryWeb.Contract do
        pipe_through :api

        post "/qory-enrolment", EnrolmentController, :create
      end

      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_events

        post "/events", EventsController, :create
      end

      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_registration

        post "/runs", RegistrationController, :create
        get "/runs/:run_id", RegistrationController, :show
        post "/runs/:run_id/attach", AttachController, :create
        post "/runs/:run_id/outcome", OutcomeController, :create
        # A gateway's report of a run's model keys, with the `factory` and `secrets`
        # features.
        post "/runs/:run_id/model-keys", ModelKeysController, :create
        # The transcript of the paused run a run continues, for its session's resume:
        # under the run endpoint, with the `observability` feature, as `run.url` is.
        get "/runs/:run_id/resume/transcript", TranscriptController, :show
        # A gateway's secrets request, with the `factory` and `secrets` features.
        post "/secrets", SecretsController, :create
      end

      # The run API, a run's reads and writes of its work item and its artifacts through
      # its gateway, with the feature `workflow_model` (`ApiaryWeb.Contract.RunApi.Controller`,
      # docs/contract/run-api.md).
      scope "/v1/runs/:run_id", ApiaryWeb.Contract.RunApi do
        pipe_through :contract_run_api

        get "/work-item", Controller, :work_item
        get "/artifacts", Controller, :index
        get "/artifacts/:version_id/files/:filename", Controller, :file
        post "/artifacts", Controller, :push
        post "/verdict", Controller, :verdict
        post "/pushed-commits", Controller, :pushed_commits
        get "/findings", Controller, :findings
        post "/findings", Controller, :post_findings
        post "/next-session", Controller, :next_session
      end

      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_diagnostics

        # No log of the dispatch: its parameters are the query, which contains run ids.
        get "/runs", RunListController, :index, log: false
        get "/runs/:run_id/diagnostics", DiagnosticsController, :show
        # Nor of this one: its query names the place.
        get "/variables", VariablesController, :index, log: false
      end

      # Nor of these: their query names the place, and their path the name.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_member

        post "/variables/:name/unset", MemberVariablesController, :unset, log: false
        post "/variables/:name", MemberVariablesController, :set, log: false
      end

      # The log-in from the terminal, with the feature `secrets`: no key yet, so no signed
      # request; the password or the emailed code authenticates it.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :api

        post "/login/code", LoginController, :code
        post "/login", LoginController, :create
      end

      # Whose key signed the request, and its name: whether the key works.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_login

        get "/member", MemberController, :show
        # The person takes a work item into a program on their computer.
        post "/work-items/take", MemberWorkItemsController, :take
        post "/work-items/:work_item_id/hand-back", MemberWorkItemsController, :hand_back
        # What the stage waits for: the files to read, and the person's decision.
        get "/work-items/:work_item_id/artifacts/:version_id/files/:filename",
            MemberWorkItemsController,
            :file

        post "/work-items/:work_item_id/decide", MemberWorkItemsController, :decide
        # The run that the person has ended, as their program says.
        post "/runs/:run_id/end", MemberRunController, :end_run
      end

      # An adapter's read of its change feed, after a cursor, its report that it stopped
      # trying to post the comment of one of the feed's entries or to apply a change
      # request, its reply for a change request, and its report that something changed, or
      # ended, at a system it works with.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_adapter

        get "/work-items/changes", ChangesController, :index
        post "/work-items/changes/failed", ChangesFailedController, :create
        post "/work-items/changes/submitted", ChangesSubmittedController, :create
        post "/work-item-events", WorkItemEventsController, :create
      end

      # An adapter's requests: its declaration as it starts, and the secrets it stores in
      # Qory Apiary and reads back.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_adapter

        post "/adapter", AdapterController, :create
        post "/adapter/secrets", AppValuesController, :create
        get "/adapter/secrets", AppValuesController, :show
      end

      # A node pool's starter's requests, with the `factory` feature: its claim of a run
      # waiting for the pool, and, for the dispatch that claim made, that the machine
      # started, the run given back, the log of the machine the starter created and the
      # removal of that machine.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_pool

        post "/pools/claim", PoolClaimController, :create
        post "/dispatches/:dispatch_id/dispatched", DispatchController, :dispatched
        post "/dispatches/:dispatch_id/release", DispatchController, :release
        post "/dispatches/:dispatch_id/machine-log", DispatchController, :machine_log
        post "/dispatches/:dispatch_id/machine-end", DispatchController, :machine_end
      end

      # An adapter's collections: a part of its listing, and one it no longer reaches.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_adapter

        post "/source-collections", SourceCollectionsController, :create
        post "/sources/disconnect", SourcesDisconnectController, :create
      end

      # An adapter's report of a grant of a connection, its read of them all, and its
      # report that the source no longer covers one.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_adapter

        post "/grants", GrantsController, :create
        get "/grants", GrantsController, :index
        post "/grants/end", GrantEndController, :create
      end

      # An adapter's items of a collection, its comments of an item, and the change requests
      # of a collection.
      scope "/v1", ApiaryWeb.Contract do
        pipe_through :contract_adapter

        post "/source-items", SourceItemsController, :create
        post "/source-items/comments", SourceItemCommentsController, :create
        post "/changes-seen", ChangesSeenController, :create
      end

      # LiveDashboard and the Swoosh mailbox preview, in development only. Their scripts
      # and styles carry the request's nonce (`ApiaryWeb.ContentSecurityPolicy`), and they
      # may frame their own pages, as the mailbox frames a message.
      if Application.compile_env(:apiary, :dev_routes) do
        import Phoenix.LiveDashboard.Router

        pipeline :dev_tools do
          plug ApiaryWeb.ContentSecurityPolicy, allow_frames: :self
        end

        scope "/dev" do
          pipe_through [:browser, :dev_tools]

          live_dashboard "/dashboard",
            metrics: ApiaryWeb.Telemetry,
            csp_nonce_assign_key: :csp_nonce

          forward "/mailbox", Plug.Swoosh.MailboxPreview,
            csp_nonce_assign_key: %{script: :csp_nonce, style: :csp_nonce}
        end
      end
    end
  end

  @doc """
  storybook_routes/0 defines the component storybook, `/dev/storybook`, and its assets,
  where `:dev_routes` is set and `phoenix_storybook` is there: a dependency of this
  checkout's in development and test only, so a release, and a project that has the core
  as its dependency, has neither the routes nor any reference to the library.
  """
  defmacro storybook_routes do
    # Decided where the macro expands: in a project without the library, the routes and
    # their import are not there to compile.
    if Code.ensure_loaded?(PhoenixStorybook.Router) do
      quote do
        if Application.compile_env(:apiary, :dev_routes) do
          import PhoenixStorybook.Router

          # The library's own pipeline, and the storybook may frame its own pages (a story
          # in an iframe container); its scripts carry the request's nonce
          # (`ApiaryWeb.ContentSecurityPolicy`).
          pipeline :storybook_browser do
            plug :accepts, ["html"]
            plug :fetch_session
            plug :protect_from_forgery
            plug ApiaryWeb.ContentSecurityPolicy, allow_frames: :self
          end

          scope "/" do
            storybook_assets("/dev/storybook/assets")
          end

          scope "/" do
            live_storybook("/dev/storybook",
              backend_module: ApiaryWeb.Storybook,
              assets_path: "/dev/storybook/assets",
              pipeline: false,
              csp_nonce_assign_key: :csp_nonce
            )
          end
        end
      end
    end
  end

  @doc """
  account_routes/1 defines a signed-in person's pages and an invitation's
  continuation, behind sign-in; the block's routes go into the
  `live_session :require_authenticated_user`, after the core's.
  """
  defmacro account_routes(opts \\ [], block \\ []) do
    routes =
      quote do
        scope "/", ApiaryWeb do
          pipe_through [:browser, :require_authenticated_user]

          get "/invitations/:token/continue", InvitationController, :continue
          # A link that names an organisation's connection to an integration by its
          # public id (`ac_…`), with the `factory` feature, as an adapter gives one: to the
          # integration's page in the connection's organisation, after the return the
          # adapter hands back, when the link carries one.
          get "/integrations/:connection_id", AdapterRedirectController, :show
          # A work item's permanent address, by its public id (`wi_…`), with the `factory`
          # feature, as `Apiary.WorkItems.stable_url/1` returns it: to the work item's
          # page, wherever the work item is when the link is followed.
          get "/work-items/:work_item_id", WorkItemRedirectController, :show
        end

        scope "/", ApiaryWeb do
          pipe_through [:browser, :require_authenticated_user]

          live_session :require_authenticated_user,
            on_mount: [
              {ApiaryWeb.UserAuth, :require_authenticated},
              {ApiaryWeb.UserAuth, :load_organisation}
            ] do
            # A person's settings, one section a page: Account (email, password, deleting the
            # account) and Preferences.
            live "/users/settings", UserLive.Settings, :edit
            live "/users/settings/preferences", UserLive.Settings, :preferences
            # The confirmation of deleting one's own account, in place in Account's danger zone.
            live "/users/settings/delete", UserLive.Settings, :delete
            # Account's computers, with the feature `secrets`: the confirmation of a
            # computer's log-out, in place in their part.
            live "/users/settings/computers/:key_id/log-out",
                 UserLive.Settings,
                 :computer_log_out,
                 metadata: %{feature: :secrets}

            live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
            # A user's organisations: each in use, and those marked for deletion that they
            # own, whose deletion they can cancel there; the page of a user who has none.
            live "/users/organisations", UserLive.Organisations, :index
            unquote(@block)
          end

          post "/users/update-password", UserSessionController, :update_password
        end
      end

    compose(routes, opts, block)
  end

  @doc """
  visitor_routes/1 defines registration, log-in, an invitation's page, a password link's
  and the set-up page, for anyone, and the session's controller routes; the block's
  routes go into the
  `live_session :current_user`, after the core's.
  """
  defmacro visitor_routes(opts \\ [], block \\ []) do
    routes =
      quote do
        scope "/", ApiaryWeb do
          pipe_through [:browser]

          live_session :current_user,
            on_mount: [{ApiaryWeb.UserAuth, :mount_current_scope}] do
            live "/users/register", UserLive.Registration, :new
            live "/users/log-in", UserLive.Login, :new
            live "/users/log-in/:token", UserLive.Confirmation, :new
            live "/invitations/:token", InvitationLive.Accept, :show
            live "/users/password/:token", UserLive.Password, :edit
            live "/setup/:code", SetupLive, :show
            unquote(@block)
          end

          post "/users/log-in", UserSessionController, :create
          delete "/users/log-out", UserSessionController, :delete
          # After an account is deleted: ends the page's own session, signed out already.
          get "/users/account-deleted", UserSessionController, :account_deleted
        end
      end

    compose(routes, opts, block)
  end

  @doc """
  instance_routes/1 defines the Instance level's pages, under `/instance`: what the
  installation as a whole holds, for the instance's admins (`Apiary.Access.instance_admin?/1`)
  and whoever else the edition lets in. There is no organisation in the path; the scope
  carries the workspace the person opened last, as on their account pages, so the sidebar
  stays the one they came from and the Instance's sections open beside it
  (`ApiaryWeb.Layouts`, `place: :instance`). Every page checks access itself. The
  block's routes go into the `live_session :instance`, after the core's. The core's pages
  here are Instance settings › General (`ApiaryWeb.InstanceLive.General`), Instance
  settings › Features (`ApiaryWeb.InstanceLive.Features`), Instance settings › Mail
  (`ApiaryWeb.InstanceLive.Mail`) and its test link (`ApiaryWeb.InstanceMailController`),
  and Instance settings › Configuration
  (`ApiaryWeb.InstanceLive.Configuration`), the instance's settings, some saved there, for
  the instance's admins; `/instance` itself sends on to the first section the person may
  open, and is not found for whoever may open none (`ApiaryWeb.InstanceController`).
  """
  defmacro instance_routes(opts \\ [], block \\ []) do
    routes =
      quote do
        scope "/", ApiaryWeb do
          pipe_through [:browser, :require_authenticated_user]

          # The level itself: sent on to the first of its sections the person may open.
          get "/instance", InstanceController, :show
          # Instance › Mail's test link, which turns mail on for the admin who saved it.
          get "/instance/mail/confirm/:token", InstanceMailController, :turn_on
          # Instance settings › Qory Pool and Qory Gateway's old address, `/instance/nodes`,
          # sent on to where it is now (`ApiaryWeb.MovedController`).
          get "/instance/nodes", MovedController, :show
          get "/instance/nodes/*rest", MovedController, :show
          # Set up, with the `factory` feature: an instance admin starts an adapter's
          # set-up, by its public id (`na_…`), and is sent on to its `setup_url`. A POST,
          # with the session's CSRF token.
          post "/instance/adapters/:adapter_id/setup", AdapterSetupController, :create

          live_session :instance,
            on_mount: [
              {ApiaryWeb.UserAuth, :require_authenticated},
              {ApiaryWeb.UserAuth, :load_organisation}
            ] do
            # Instance › General: the product's name on the instance.
            live "/instance/general", InstanceLive.General, :show
            # Instance › Features: the instance's features, turned on and off.
            live "/instance/features", InstanceLive.Features, :show
            # Instance › Mail: the mail server.
            live "/instance/mail", InstanceLive.Mail, :show
            # The instance's connections, one step a page (`?step=`), for the instance's
            # admins: each adapter, with the `factory` feature, then mail.
            live "/instance/set-up", InstanceLive.SetUp, :show
            # Instance › Configuration: the instance's settings, some saved there.
            live "/instance/configuration", InstanceLive.Configuration, :show

            # Instance settings › Adapters, with the `factory` feature, for the instance's
            # admins: the instance's adapters, with the catalogue on the list; Add for one
            # entry of the catalogue, a separate page, served by the Access key tab's module,
            # which holds the first code Add makes and shows its command; and an adapter's
            # tabs, Overview, Access key (`…/keys`) and Settings, and their acts, by the
            # adapter's public id (`na_…`). Its Access key tab has the acts of a node's Access
            # key tab that an adapter's key takes: no key made in the browser. The fixed path
            # goes first, so that `:adapter_id` never takes it.
            live "/instance/adapters", InstanceLive.Adapters, :index
            live "/instance/adapters/new/:entry", AdapterLive.AccessKey, :new
            live "/instance/adapters/:adapter_id", InstanceLive.Adapter, :overview
            live "/instance/adapters/:adapter_id/keys", AdapterLive.AccessKey, :index

            live "/instance/adapters/:adapter_id/keys/new-code",
                 AdapterLive.AccessKey,
                 :new_code

            live "/instance/adapters/:adapter_id/keys/:key_id/revoke",
                 AdapterLive.AccessKey,
                 :revoke

            live "/instance/adapters/:adapter_id/keys/codes/:code_id/revoke",
                 AdapterLive.AccessKey,
                 :revoke_code

            live "/instance/adapters/:adapter_id/settings", InstanceLive.Adapter, :settings

            live "/instance/adapters/:adapter_id/settings/rename",
                 InstanceLive.Adapter,
                 :rename

            live "/instance/adapters/:adapter_id/settings/remove",
                 InstanceLive.Adapter,
                 :remove

            # Instance settings › Qory Pool and Qory Gateway, with the `factory` feature, for
            # the instance's admins: the instance's pool and gateway, which Qory Apiary makes
            # from its settings, and each one's tabs, Overview, Access key (`…/keys`) and
            # Settings, by its public id. Revoke is the one act on a key: the next code comes
            # from Qory Apiary, never from a person. `/instance/nodes`, the old address,
            # sends on here.
            live "/instance/qory-pool-and-gateway", InstanceLive.Nodes, :index
            live "/instance/qory-pool-and-gateway/:node_id", InstanceLive.Node, :overview
            live "/instance/qory-pool-and-gateway/:node_id/keys", InstanceLive.Node, :access_key

            live "/instance/qory-pool-and-gateway/:node_id/keys/:key_id/revoke",
                 InstanceLive.Node,
                 :revoke

            live "/instance/qory-pool-and-gateway/:node_id/settings", InstanceLive.Node, :settings

            # Instance settings › Applications, for the instance's admins: the applications
            # people open with their account here, Add application (`…/new`), and an
            # application's page with its removal, confirmed in place, by its id. The fixed
            # path goes first, so that `:application_id` never takes it. Each form asks for a
            # recent sign-in before it opens (`ApiaryWeb.RecentSignIn`).
            live "/instance/applications", InstanceLive.Applications, :index

            scope "/instance/applications" do
              pipe_through :application_form

              live "/new", InstanceLive.Applications, :new
              live "/:application_id", InstanceLive.Applications, :show
              live "/:application_id/remove", InstanceLive.Applications, :remove
            end

            # Instance settings › Machine types, with the `factory` feature, for the
            # instance's admins: the machine types runs start on, Add machine type
            # (`…/new`), a type's Edit (`…/:key/edit`) and its Delete, confirmed in its row
            # (`…/:key/delete`), by the type's key. The fixed path goes first, so that `:key`
            # never takes it.
            live "/instance/machine-types", InstanceLive.MachineTypes, :index
            live "/instance/machine-types/new", InstanceLive.MachineTypes, :new
            live "/instance/machine-types/:key/edit", InstanceLive.MachineTypes, :edit
            live "/instance/machine-types/:key/delete", InstanceLive.MachineTypes, :delete

            # Instance settings › Diagnostics keys, with the `observability` feature, for
            # the instance's admins: the keys that read any run's diagnostics, the command
            # that makes one (`…/new-code`), and a key's revocation, confirmed in place.
            live "/instance/diagnostics-keys", InstanceLive.DiagnosticsKeys, :index
            live "/instance/diagnostics-keys/new-code", InstanceLive.DiagnosticsKeys, :new_code

            live "/instance/diagnostics-keys/:key_id/revoke",
                 InstanceLive.DiagnosticsKeys,
                 :revoke

            # Instance settings › Workspace types, with the `workflow_model` feature, for
            # the instance's admins: each workspace type, and the stages a new workspace of
            # one type starts with, edited on the Stages canvas, by the type's key.
            live "/instance/workspace-types", InstanceLive.WorkspaceTypes, :index
            live "/instance/workspace-types/:type", InstanceLive.WorkspaceTypes, :edit

            unquote(@block)
          end
        end
      end

    compose(routes, opts, block)
  end

  @doc """
  organisation_routes/1 defines the organisation's pages and its workspaces', and the
  raw log of a run; the block's routes go into the `live_session :workspace`, after the
  organisation's pages and before the workspace's.
  """
  defmacro organisation_routes(opts \\ [], block \\ []) do
    routes =
      quote do
        # What the palette of the top bar (Search or jump to) finds: JSON, not a page.
        # Before the pages, whose `/:org/:workspace` would take `/:org/jump`.
        scope "/", ApiaryWeb do
          pipe_through [
            :path_scope,
            :browser_json,
            :require_authenticated_json,
            :fetch_path_scope
          ]

          get "/:org/jump", JumpController, :show
          get "/:org/:workspace/jump", JumpController, :show
        end

        # A screen of a mockup of pages, for the frame of the version page, with the
        # `workflow_model` feature: the page itself, sent with the frame's policy in
        # place of the console's. It reads no session and no cookie: the signed token in
        # the path is the person's read of the version
        # (`ApiaryWeb.ArtifactMockupController`). Not a page of the console.
        scope "/", ApiaryWeb do
          pipe_through [:path_scope]

          get "/:org/:workspace/work/:number/artifacts/:version_id/mockup/:token/:page",
              ArtifactMockupController,
              :show
        end

        # The links of the breadcrumb's menus: to a workspace, and to an organisation, in
        # the workspace the person last used there (`-` is no workspace's slug), sent on to
        # the page the reader is on, its list page, its section or the workspace's overview:
        # what that workspace has is its own answer, read when the link is followed. The
        # organisation's first, whose `-` the workspace's `:workspace` would take.
        scope "/", ApiaryWeb do
          pipe_through [:path_scope, :browser, :require_authenticated_user, :fetch_path_scope]

          get "/:org/-/switch/:section", SwitchController, :show
          get "/:org/:workspace/switch/:section", SwitchController, :show
        end

        # The paths of pages that moved, under the settings, out of them or to a new name,
        # sent on to where they are now, so a link someone kept still lands. Before the
        # pages, whose `/:org/:workspace` would take `/:org/members`.
        scope "/", ApiaryWeb do
          pipe_through [:path_scope, :browser]

          get "/:org/activity", MovedController, :show
          get "/:org/settings/audit-log", MovedController, :show
          get "/:org/members", MovedController, :show
          get "/:org/members/*rest", MovedController, :show
          get "/:org/:workspace/settings/retention", MovedController, :show
          get "/:org/:workspace/connections", MovedController, :show
          get "/:org/:workspace/runs/:run_id/connections", MovedController, :show
          get "/:org/:workspace/nodes", MovedController, :show
          get "/:org/:workspace/nodes/*rest", MovedController, :show
        end

        # Install, with the `factory` feature: an owner or an admin connects the
        # organisation to an integration, by its adapter's public id (`na_…`), and is sent
        # on to the adapter's connect address. A POST, with the session's CSRF token.
        scope "/", ApiaryWeb do
          pipe_through [:path_scope, :browser, :require_authenticated_user, :fetch_path_scope]

          post "/:org/settings/integrations/:adapter_id/install",
               AdapterInstallController,
               :create
        end

        scope "/", ApiaryWeb do
          pipe_through [:path_scope, :browser, :require_authenticated_user, :fetch_path_scope]

          live_session :workspace,
            on_mount: [
              {ApiaryWeb.UserAuth, :require_authenticated},
              {ApiaryWeb.UserAuth, :load_path_scope}
            ] do
            # The organisation's own pages. The workspace in the scope is the one the user
            # opened last, while they reach it, else the first they reach; none for a
            # member who reaches no workspace yet.
            scope "/:org" do
              # The organisation's overview: its workspaces and its people.
              live "/", OrganisationLive, :index
              # New workspace: the kind cards for a further workspace, for an owner, each
              # a link to its type's page, whose Create workspace creates it; its steps
              # are pages of the workspace (`/:org/:workspace/set-up/<step>`).
              live "/workspaces/new", WorkspaceSetupLive, :new
              live "/workspaces/new/:type", WorkspaceTypeLive, :show
              # The organisation's audit trail, a page of its sidebar beside the overview,
              # for the readers `audit.read` allows. It was a section of the settings,
              # `/settings/audit-log`, which sends on here (`ApiaryWeb.MovedController`).
              live "/audit-log", ActivityLive, :index
              # Its settings, one section a page, the list of them beside it
              # (`ApiaryWeb.SettingsComponents`). General is the settings' own path.
              live "/settings", SettingsLive, :organisation
              live "/settings/people", MemberLive.Index, :index
              live "/settings/people/invite", MemberLive.Index, :invite
              live "/settings/people/:id/remove", MemberLive.Index, :remove
              # Removing and suspending a membership confirm on the member's row.
              live "/settings/people/:id/suspend", MemberLive.Index, :suspend
              live "/settings/workspaces", SettingsLive, :workspaces
              # The confirmation of deleting a workspace, on its row of the workspaces.
              live "/settings/workspaces/:workspace_id/delete", SettingsLive, :delete_workspace
              # The confirmation of deleting the organisation, in place in General's danger
              # zone, which opens it; the second path opens the same.
              live "/settings/danger", SettingsLive, :danger
              live "/settings/delete", SettingsLive, :delete_organisation
              # The organisation's gateways, which nodes in any of its workspaces can use,
              # where an organisation may have more than one workspace
              # (`ApiaryWeb.NodeComponents.organisation_gateways?/0`): the list, with New
              # gateway a page of its own, and a gateway's page, its tabs and its acts at the
              # paths of a workspace's node's page, under `/gateways/:node_id`.
              live "/gateways", NodeLive.Gateways, :index
              live "/gateways/new", NodeLive.Gateways, :new
              live "/gateways/:node_id", NodeLive.Show, :overview
              live "/gateways/:node_id/settings", NodeLive.Show, :settings
              live "/gateways/:node_id/settings/delete", NodeLive.Show, :delete
              live "/gateways/:node_id/access-key", NodeLive.AccessKey, :index
              live "/gateways/:node_id/access-key/generate", NodeLive.AccessKey, :generate
              live "/gateways/:node_id/access-key/new-code", NodeLive.AccessKey, :new_code

              live "/gateways/:node_id/access-key/keys/:key_id/revoke",
                   NodeLive.AccessKey,
                   :revoke

              live "/gateways/:node_id/access-key/keys/:key_id/forager-file",
                   NodeLive.AccessKey,
                   :forager_file

              live "/gateways/:node_id/access-key/keys/:key_id/generated",
                   NodeLive.AccessKey,
                   :generated

              live "/gateways/:node_id/access-key/codes/:code_id/revoke",
                   NodeLive.AccessKey,
                   :revoke_code

              # Organisation settings › Integrations, with the `factory` feature: the list of
              # the instance's adapters as the organisation's integrations, with Add an
              # integration a separate page, where an owner or an admin connects the
              # organisation to one (Install), and an integration's page in the
              # organisation, its Repositories section, the collections its connection
              # reaches, assigned to workspaces from a menu on the selection, by its
              # adapter's public id (`na_…`). Making, renaming, removing an adapter and its
              # keys are the instance admins', at `/instance/adapters`. The fixed path goes
              # first, so that `:adapter_id` never takes it.
              live "/settings/integrations", AdapterLive.Index, :index
              live "/settings/integrations/new", AdapterLive.Index, :new
              live "/settings/integrations/:adapter_id", AdapterLive.Show, :collections
              # Organisation settings › Model provider keys, with the features `factory` and
              # `secrets`: the list of keys, New model provider key a separate page, and a
              # key's Edit key, by its provider's public id (`con_…`) and the key's row id.
              # The paths of a provider's page and of its Add key, which are gone, open the
              # list. The fixed paths go first.
              live "/settings/model-providers", ProviderLive.Index, :index
              live "/settings/model-providers/new", ProviderLive.Index, :new
              live "/settings/model-providers/:provider_id", ProviderLive.Index, :moved
              live "/settings/model-providers/:provider_id/keys/new", ProviderLive.Index, :moved

              live "/settings/model-providers/:provider_id/keys/:key_id/edit",
                   ProviderLive.Key,
                   :edit
            end

            unquote(@block)

            scope "/:org/:workspace" do
              live "/", WorkspaceLive.Overview, :index
              # The workspace's set-up, a page for each step of the flow, by its id
              # (`Apiary.WorkspaceSetup.flow/0`), in the workspace's sidebar; and the
              # chooser of the steps Work sources and Destinations, with the `factory`
              # feature: which collections of one grant the workspace has, `?grant=<ag_…>`.
              # Connect of those steps lists the adapters to connect, on a page of the step.
              live "/set-up/:step", WorkspaceSetupLive, :step
              live "/set-up/:step/connect", WorkspaceSetupLive, :connect
              live "/set-up/:step/choose", ChooseCollectionsLive, :set_up
              # The record: the runs of the workspace, and where they reached out to (Network
              # access). Every filter is a query parameter.
              live "/runs", RunLive.Index, :index
              live "/network", ConnectionLive.Index, :index
              # The work, with the `factory` feature: the work items, one by its number in
              # the workspace, with its ticket, its Explore and the proposal's edit, its
              # questions and its thread; the Backlog, the tickets it takes in from, and
              # one ticket by its public id (`tk_…`); and the change requests, and the take in
              # of one by its public id (`cr_…`), with the `workflow_model` feature. A work
              # item's Executions tab is the stages canvas for it, with that feature. Add
              # work item adds a work item to a group.
              live "/work", WorkItemLive.Index, :index
              live "/work/:number", WorkItemLive.Show, :open
              live "/work/:number/ticket", WorkItemLive.Show, :ticket
              live "/work/:number/explore", WorkItemLive.Show, :explore
              live "/work/:number/stages/:stage_id", WorkItemLive.Show, :stage
              live "/work/:number/executions", WorkItemLive.Show, :executions
              live "/work/:number/questions", WorkItemLive.Show, :questions
              live "/work/:number/thread", WorkItemLive.Show, :thread
              live "/work/:number/add-work-item", WorkItemLive.AddWorkItem, :new
              # One version of a work item's artifact, with the `workflow_model` feature, by
              # the version's public id (`av_…`).
              live "/work/:number/artifacts/:version_id", ArtifactLive.Show, :show
              live "/backlog", BacklogLive.Index, :index
              live "/backlog/:item_id", BacklogLive.Ticket, :show
              live "/change-requests", ChangeRequestLive.Index, :index

              live "/change-requests/:change_request_id/take-in",
                   ChangeRequestLive.TakeIn,
                   :take_in

              # The targets the workspace's runs changed, and one target's page. `:target_id`
              # is the target's public id (`tg_…`), never its system or its path
              # (`ApiaryWeb.TargetComponents.target_path/3`). Its Overview is the bare
              # address; the Policy tab and that tab's paths follow it
              # (`…/policy/history`, `…/policy/rules/new`).
              live "/targets", TargetLive.Index, :index
              live "/targets/:target_id", TargetLive.Show, :overview
              live "/targets/:target_id/policy", TargetLive.Show, :rules
              live "/targets/:target_id/policy/history", TargetLive.Show, :history
              live "/targets/:target_id/policy/document", TargetLive.Show, :document
              live "/targets/:target_id/policy/versions/:n", TargetLive.Show, :version
              live "/targets/:target_id/policy/versions/:n/export", TargetLive.Show, :export
              live "/targets/:target_id/policy/rules/new", TargetLive.Show, :new_rule
              live "/targets/:target_id/policy/rules/:id/edit", TargetLive.Show, :edit_rule
              # A target's Secrets and variables tab, with the `secrets` feature: the
              # target's secrets and variables on the workspace's page
              # (`SecretLive.Index`), each form a page and each deletion on its row, at a
              # path of its own.
              live "/targets/:target_id/secrets", SecretLive.Index, :secrets
              live "/targets/:target_id/secrets/new", SecretLive.Index, :new_secret
              live "/targets/:target_id/secrets/:id/edit", SecretLive.Index, :edit_secret

              live "/targets/:target_id/secrets/:id/add-value",
                   SecretLive.Index,
                   :add_value

              live "/targets/:target_id/secrets/:id/change-value",
                   SecretLive.Index,
                   :change_value

              live "/targets/:target_id/secrets/:id/values/:value_id/change",
                   SecretLive.Index,
                   :change_value

              live "/targets/:target_id/secrets/:id/values/:value_id/rename",
                   SecretLive.Index,
                   :rename_value

              live "/targets/:target_id/secrets/:id/values/:value_id/delete",
                   SecretLive.Index,
                   :delete_value

              live "/targets/:target_id/secrets/:id/delete", SecretLive.Index, :delete_secret
              live "/targets/:target_id/variables", SecretLive.Index, :variables
              live "/targets/:target_id/variables/new", SecretLive.Index, :new_variable
              live "/targets/:target_id/variables/:id/change", SecretLive.Index, :change_variable
              live "/targets/:target_id/variables/:id/delete", SecretLive.Index, :delete_variable
              # What a target's runs also read, a form page, with the `factory` feature.
              live "/targets/:target_id/also-read", TargetLive.FurtherRepositories, :edit
              # The workspace's machines, pools and gateways (Machines): the list, with New
              # machine, New pool and New gateway each a page of its own, and a node's page, Overview, Access key and
              # Settings, its deletion confirmed in place in Settings, and clearing an
              # instance in place in Overview. `:node_id` is the node's public id; an
              # instance is named by the id of its row in `node_instances`, or, with no row,
              # by an open run's public id (`rn_…`): the page links its newest open run, and
              # the address accepts any open run of that instance. Never by the node's
              # instance id. The sidebar's Machines leads here; `/nodes`, the old address,
              # sends on here (`ApiaryWeb.MovedController`).
              live "/machines", NodeLive.Index, :index
              live "/machines/new", NodeLive.Index, :new
              live "/machines/new-pool", NodeLive.Index, :new_pool
              live "/machines/new-gateway", NodeLive.Index, :new_gateway
              live "/machines/:node_id", NodeLive.Show, :overview
              live "/machines/:node_id/instances/:instance/clear", NodeLive.Show, :clear_instance

              live "/machines/:node_id/runs/:run_id/clear-instance",
                   NodeLive.Show,
                   :clear_instance

              live "/machines/:node_id/settings", NodeLive.Show, :settings
              live "/machines/:node_id/settings/delete", NodeLive.Show, :delete
              # A node's Access key tab: its keys and its outstanding enrolment codes;
              # generating a key in the browser and making a code, each a page of its own; and each act on a key or a code confirmed in place,
              # at a path of its own; an active key's Forager file, and the variables of a
              # key just made in the browser, each a page of its own. A key is named by its
              # key id (`ak_…`), a code by its row's id: never by the code, nor a secret.
              live "/machines/:node_id/access-key", NodeLive.AccessKey, :index
              live "/machines/:node_id/access-key/generate", NodeLive.AccessKey, :generate
              live "/machines/:node_id/access-key/new-code", NodeLive.AccessKey, :new_code

              live "/machines/:node_id/access-key/keys/:key_id/revoke",
                   NodeLive.AccessKey,
                   :revoke

              live "/machines/:node_id/access-key/keys/:key_id/forager-file",
                   NodeLive.AccessKey,
                   :forager_file

              live "/machines/:node_id/access-key/keys/:key_id/generated",
                   NodeLive.AccessKey,
                   :generated

              live "/machines/:node_id/access-key/codes/:code_id/revoke",
                   NodeLive.AccessKey,
                   :revoke_code

              # One run: three tabs of one LiveView, so a tab is a patch. `:run_id` is the
              # run's number; an address with its `public_id`, `rn_…`, is sent on to the
              # number's address.
              # `/details` lands old links to the Details tab: the Timeline with Details
              # open, the address rewritten to the Timeline's.
              live "/runs/:run_id", RunLive.Show, :timeline
              live "/runs/:run_id/terminal", RunLive.Show, :terminal
              live "/runs/:run_id/network", RunLive.Show, :connections
              live "/runs/:run_id/details", RunLive.Show, :details
              # The security policy: the workspace's baseline; a target's view of it is
              # the Policy tab of the target's page. Tabs, filters, the opened change, the
              # compared version and the export page are in the URL. A rule is added and
              # edited on a page of its own (a target's: `…/policy/rules/new`).
              live "/policy", PolicyLive.Show, :rules
              live "/policy/rules/new", PolicyLive.Show, :new_rule
              live "/policy/rules/:id/edit", PolicyLive.Show, :edit_rule
              live "/policy/targets", PolicyLive.Show, :targets
              live "/policy/history", PolicyLive.Show, :history
              live "/policy/document", PolicyLive.Show, :document
              live "/policy/versions/:n", PolicyLive.Show, :version
              live "/policy/versions/:n/export", PolicyLive.Show, :export
              # Its settings, one section a page, as the organisation's.
              live "/settings", SettingsLive, :workspace
              # Who reaches the workspace, read only: membership is the organisation's.
              live "/settings/people", MemberLive.Workspace, :index
              # The model the workspace's runs use, with the features `factory` and
              # `secrets`.
              live "/settings/model", ModelChoiceLive, :edit
              live "/settings/runs", SettingsLive, :runs
              # The cards of what the workspace uses, as the set-up's steps have them, with
              # the `factory` feature: its work sources and its destinations; and the
              # chooser of one grant's collections, `?step=<id>&grant=<ag_…>`, whose Save
              # and Back return to the step's page.
              live "/settings/work-sources", CollectionsLive, :sources
              live "/settings/destinations", CollectionsLive, :destinations
              live "/settings/choose", ChooseCollectionsLive, :settings
              # The workspace's harness: its source, stack and version, with the `factory`
              # feature; with `workflow_model`, also Keep the process at the latest and
              # Update from harness, else the workflow of the workspace's runs.
              live "/settings/harness", HarnessLive, :edit
              # The workspace's artifact types, with the `workflow_model` feature: the list,
              # `?name=<type>` opening Add a type with that name; each form a page, and
              # Delete confirmed on its row. A type is named by its public id (`at_…`).
              live "/settings/artifact-types", ArtifactLive.Types, :index
              live "/settings/artifact-types/new", ArtifactLive.Types, :new
              live "/settings/artifact-types/:type_id/edit", ArtifactLive.Types, :edit
              live "/settings/artifact-types/:type_id/delete", ArtifactLive.Types, :delete
              # The Workflows page: the workspace's stages, with the `factory` feature and
              # the feature `workflow_model`; the Harness page links to it.
              live "/settings/workflows", StagesLive.Index, :edit
              # The stored secrets and the variables, one section of two views, with the
              # `secrets` feature; each form a page and each confirmation on its row, at
              # a path of its own. A secret is named by its public id (`sec_…`), a value by
              # its value id; the one value without a value id is the secret's
              # `change-value`.
              live "/settings/secrets", SecretLive.Index, :secrets
              live "/settings/secrets/new", SecretLive.Index, :new_secret
              live "/settings/secrets/:id/edit", SecretLive.Index, :edit_secret
              live "/settings/secrets/:id/add-value", SecretLive.Index, :add_value
              live "/settings/secrets/:id/change-value", SecretLive.Index, :change_value

              live "/settings/secrets/:id/values/:value_id/change",
                   SecretLive.Index,
                   :change_value

              live "/settings/secrets/:id/values/:value_id/rename",
                   SecretLive.Index,
                   :rename_value

              live "/settings/secrets/:id/values/:value_id/delete",
                   SecretLive.Index,
                   :delete_value

              live "/settings/secrets/:id/lock", SecretLive.Index, :lock_secret
              live "/settings/secrets/:id/unlock", SecretLive.Index, :unlock_secret
              live "/settings/secrets/:id/delete", SecretLive.Index, :delete_secret
              live "/settings/variables", SecretLive.Index, :variables
              live "/settings/variables/new", SecretLive.Index, :new_variable
              live "/settings/variables/:id/change", SecretLive.Index, :change_variable
              live "/settings/variables/:id/lock", SecretLive.Index, :lock_variable
              live "/settings/variables/:id/unlock", SecretLive.Index, :unlock_variable
              live "/settings/variables/:id/delete", SecretLive.Index, :delete_variable
              live "/settings/variables/:id/targets", SecretLive.Index, :variable_targets
              # The runtimes, integrations and services set up in the workspace, and its
              # own service definitions, with the `secrets` feature: the list and its
              # forms; a release asked for, by its id, before it is added; a service
              # definition by its public id (`svc_…`); and one runtime, integration or
              # service by its public id (`con_…`), its tabs and acts after it. The fixed
              # paths go first, so that `:id` never takes them.
              live "/settings/integrations", IntegrationLive.Index, :index
              live "/settings/integrations/add", IntegrationLive.Index, :add_integration
              live "/settings/integrations/new-runtime", IntegrationLive.Index, :new_runtime
              live "/settings/integrations/new-service", IntegrationLive.Index, :new_service

              live "/settings/integrations/releases/:release_id",
                   IntegrationLive.Release,
                   :show

              live "/settings/integrations/definitions/new", IntegrationLive.Definition, :new
              live "/settings/integrations/definitions/:id", IntegrationLive.Definition, :show

              live "/settings/integrations/definitions/:id/edit",
                   IntegrationLive.Definition,
                   :edit

              live "/settings/integrations/definitions/:id/delete",
                   IntegrationLive.Definition,
                   :delete

              live "/settings/integrations/:id", IntegrationLive.Show, :overview
              live "/settings/integrations/:id/targets", IntegrationLive.Show, :targets
              live "/settings/integrations/:id/settings", IntegrationLive.Show, :settings
              live "/settings/integrations/:id/version", IntegrationLive.Show, :version
              live "/settings/integrations/:id/delete", IntegrationLive.Show, :delete
              # The confirmation of deleting this workspace, in place in General's danger
              # zone, which opens it; the second path opens the same.
              live "/settings/danger", SettingsLive, :workspace_danger
              live "/settings/delete", SettingsLive, :delete_this_workspace
            end
          end

          # The raw bytes of a run's log, for the terminal of the run page. Not a page.
          get "/:org/:workspace/runs/:run_id/log", RunLogController, :show

          # The whole output of a run's step as plain text, for Show all on the run page.
          # Not a page.
          get "/:org/:workspace/runs/:run_id/steps/:step/output", StepOutputController, :show

          # A file of a version of a work item's artifact, as an attachment, with the
          # `workflow_model` feature. Not a page.
          get "/:org/:workspace/work/:number/artifacts/:version_id/files/:filename",
              ArtifactFileController,
              :show

          # A run's diagnostics document, for Copy diagnostics on the run page. Not a page.
          get "/:org/:workspace/runs/:run_id/diagnostics", RunDiagnosticsController, :show

          # The workspace's process as a `process.yaml`, as an attachment, for Export
          # process.yaml on the Workflows page, with the `workflow_model` feature. Not a page.
          get "/:org/:workspace/settings/workflows/process.yaml", ProcessExportController, :show

          # A target's policy had a page of its own, by the target row's id; it is the
          # Policy tab of the target's page now, where these send on to.
          get "/:org/:workspace/policy/targets/:target_id", TargetMovedController, :show
          get "/:org/:workspace/policy/targets/:target_id/*rest", TargetMovedController, :show
        end
      end

    compose(routes, opts, block)
  end

  # The core's routes without those `except:` names, and the caller's block where the
  # core's routes mark its place. A `do` block comes apart from the options:
  # `account_routes(except: [...]) do ... end` is
  # `account_routes([except: [...]], [do: ...])`.
  defp compose(routes, opts, block) do
    opts = Keyword.validate!(opts ++ block, [:except, :do])
    except = Keyword.get(opts, :except, [])

    case except -- paths(routes, "/") do
      [] -> :ok
      unknown -> raise ArgumentError, "except: names no route of these: #{inspect(unknown)}"
    end

    routes
    |> keep("/", except)
    |> Macro.prewalk(fn
      @block -> inject(opts[:do])
      node -> node
    end)
  end

  defp inject(nil), do: nil

  defp inject(block) do
    quote do
      scope "/", alias: false do
        unquote(block)
      end
    end
  end

  # The routes as the router defines them, left out when their full path is in `except`:
  # walked through the blocks, scopes (whose paths prefix theirs), live sessions and
  # conditions they sit in.
  defp keep({:__block__, meta, exprs}, prefix, except),
    do: {:__block__, meta, for(expr <- exprs, kept = keep(expr, prefix, except), do: kept)}

  defp keep({:scope, meta, [path | args]}, prefix, except) when is_binary(path),
    do: {:scope, meta, [path | keep_in_do(args, join(prefix, path), except)]}

  defp keep({call, meta, args}, prefix, except)
       when call in [:live_session, :if] and is_list(args),
       do: {call, meta, keep_in_do(args, prefix, except)}

  defp keep({verb, _meta, [path | _]} = route, prefix, except)
       when verb in @verbs and is_binary(path),
       do: if(join(prefix, path) in except, do: nil, else: route)

  defp keep(expr, _prefix, _except), do: expr

  defp keep_in_do(args, prefix, except) do
    Enum.map(args, fn
      [do: body] -> [do: keep(body, prefix, except)]
      arg -> arg
    end)
  end

  # Every full path the routes define.
  defp paths({:__block__, _meta, exprs}, prefix), do: Enum.flat_map(exprs, &paths(&1, prefix))

  defp paths({:scope, _meta, [path | args]}, prefix) when is_binary(path),
    do: paths_in_do(args, join(prefix, path))

  defp paths({call, _meta, args}, prefix) when call in [:live_session, :if] and is_list(args),
    do: paths_in_do(args, prefix)

  defp paths({verb, _meta, [path | _]}, prefix) when verb in @verbs and is_binary(path),
    do: [join(prefix, path)]

  defp paths(_expr, _prefix), do: []

  defp paths_in_do(args, prefix),
    do: for([do: body] <- args, path <- paths(body, prefix), do: path)

  defp join(prefix, path),
    do: "/" <> (String.split(prefix <> "/" <> path, "/", trim: true) |> Enum.join("/"))
end
