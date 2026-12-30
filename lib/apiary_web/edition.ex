defmodule ApiaryWeb.Edition do
  @moduledoc """
  The web side of the edition (`Apiary.Edition`): what an edition adds to the console's
  pages, named once in the configuration with the router that serves them and the
  application whose static files come first.

      config :apiary, :edition,
        web: MyEditionWeb.Edition,    # this behaviour
        router: MyEditionWeb.Router,  # mounts the core's routes (ApiaryWeb.Routes)
        static_app: :my_edition       # its priv/static served before :apiary's

  The core is an edition too, `ApiaryWeb.Edition.Core`, and the default: no
  navigation entry, count, switcher entry, settings tab, slot content, activity words or
  reserved name beyond the core's. A module that `use`s this one gets the core's answer to
  every callback and overrides the ones it changes.

  As with `Apiary.Edition`, the configuration is read at compile time and every call is
  made at runtime on the module it names, so the core compiles without the edition and
  never names one of its modules. The router is called the same way: the endpoint
  dispatches to `router/0` at runtime (`ApiaryWeb.Endpoint`), and
  `ApiaryWeb.Features.Routes` and `ApiaryWeb.ReservedSlugs` answer with it.

  The callbacks, by where they are asked:

  - **Navigation** (`ApiaryWeb.Layouts`): `c:nav_entries/1`, the sidebar's entries after
    the core's, `c:new_entries/2`, what New offers before the core's,
    `c:switcher_entries/1`, the organisation menu's after its places,
    `c:workspace_switcher_entries/1`, the workspace menu's after its workspaces,
    `c:account_menu_entries/1`, the account menu's after the core's, and
    `c:instance_sections/1`, the Instance level's before the core's, each an
    `ApiaryWeb.Nav.Entry`; `c:nav_sections/0`, the headings of the edition's groups of
    the sidebar; `c:nav_counts/1`, the numbers beside them, merged into
    `ApiaryWeb.UserAuth.nav_counts/1`; `c:switcher_place/1`, which workspaces of a place
    the organisation menu lists under it, and which under another organisation of the
    menu;
    `c:place_scope/2`, which the core does not call.
  - **Readers and refusals**: `c:reader_sentence/2`, what the pages say to a person who
    reads an organisation through the edition's reach (`Apiary.Access.reader/1`);
    `c:refusal_sentence/1`, what a page says of a refusal the edition gave;
    `c:level_refusal_sentence/2`, what a page says of a level the edition refused;
    `c:who_may_sentence/2`, what the pages it lists say of who may take an action, where
    the core's sentence names the levels (`ApiaryWeb.Access.who_may/3`);
    `c:operator_sentence/2`, what a page shows in place of a setting the workspace's
    operator changes.
  - **Pages**: `c:settings_tabs/1`, the sections the organisation's settings add;
    `c:configuration_parts/1`, the parts the edition adds to Instance settings ›
    Configuration, after the core's;
    `c:slot/2`, what the edition renders in a named place of a core page
    (`ApiaryWeb.Extension`); `c:activity_describer/0`, the module that says the
    edition's actions in words on the Activity page; `c:activity_actor/2`, who made an
    entry, in the Activity page's Who column; `c:above_policy_link/1`, where the
    level above a workspace's policy (`c:Apiary.Edition.above_workspace/1`) is read and
    changed, for the policy pages' "View in …" and Network access's "Change in …".
  - **Paths**: `c:reserved_slugs/0`, the names the edition's paths take beyond the
    core's (`ApiaryWeb.ReservedSlugs`).
  - **Documentation**: `c:admin_guides/0`, the edition's guides that only instance admins
    read at `/docs`, beyond the core's (`ApiaryWeb.DocsController.admin_guides/0`).
  - **Gateways and nodes**: `c:gateway_reach_sentence/2`, what the pages of an
    organisation's gateways say of the workspaces whose nodes can use them;
    `c:nodes_managed_by_sentence/1`, what the nodes' pages say of who manages the nodes
    and their access keys, in place of the core's sentence of who may.
  - **Words**: `c:product_name/0`, the product's name where no instance admin set one on
    the button of the Qory Apiary menu and in the menu's names
    (`ApiaryWeb.Layouts.brand_menu/1`, `Apiary.ProductName.button_name/0`), and as the
    form of Instance settings › General, its toast and the Activity page say an empty
    name; page titles, the log-in pages and emails show Qory Apiary there
    (`Apiary.ProductName.name/0`);
    `c:gettext_backend/0`, the Gettext backend of the edition's sentences, beside the
    core's (`ApiaryWeb.Gettext.Backends`); `c:people_sentence/3`, what the People pages
    say of an invitation and of a level (`ApiaryWeb.Access.people_sentence/4`).
  """

  alias Apiary.Accounts.Scope
  alias Apiary.Organisations.{Organisation, Workspace}
  alias ApiaryWeb.Nav.Entry

  @doc """
  The edition's entries of the sidebar, after the core's of the same section, in the
  scope of the page; a link of the breadcrumb's menus asks the same entries of the place
  it leads to (`ApiaryWeb.SwitchController`).
  """
  @callback nav_entries(Scope.t()) :: [Entry.t()]

  @doc """
  The edition's counts beside its entries (`ApiaryWeb.Nav.Entry`'s `count`), merged into
  the core's for a scope with an organisation.
  """
  @callback nav_counts(Scope.t()) :: %{atom => term}

  @doc """
  The edition's entries of New, the top bar's menu and the palette's actions, before the
  core's (`ApiaryWeb.Layouts.new_entries/2`), in the scope of the page and its place: a
  workspace's page, an organisation's page, or the person's. Each entry's `action` is
  asked, of the workspace or the organisation as the entry's `place` says, before it is
  offered.
  """
  @callback new_entries(Scope.t(), place :: :workspace | :organisation | :person) :: [Entry.t()]

  @doc """
  The organisation menu's entries, the breadcrumb's menu of the organisations the person
  reaches, after Your organisations, in the scope of the page.
  """
  @callback switcher_entries(Scope.t()) :: [Entry.t()]

  @doc """
  The workspace menu's entries, the breadcrumb's menu of the organisation's workspaces,
  after its workspaces, in the scope of a workspace's page, such as a way to add one;
  none in the core, which has no page that adds a workspace.
  """
  @callback workspace_switcher_entries(Scope.t()) :: [Entry.t()]

  @doc """
  The edition's entries of the account menu, after the core's of the same group
  (`ApiaryWeb.Layouts.account_menu_entries/1`), in the scope of the page: each an
  `ApiaryWeb.Nav.Entry` whose `section` says its group, `:account` (with Settings and
  Your organisations, the default) or `:instance` (after the theme, before Log out), and
  whose `action`, where it has one, is asked of the organisation before it is offered.
  The Instance level is not the account menu's: its Instance settings is in the Qory
  Apiary menu (`c:instance_sections/1`).
  """
  @callback account_menu_entries(Scope.t()) :: [Entry.t()]

  @doc """
  The edition's sections of the Instance level, before the core's Configuration
  (`ApiaryWeb.Layouts.instance_sections/1`): each an `ApiaryWeb.Nav.Entry` with
  `place: :instance` and a path, a string, only those the scope's person may open. The
  Qory Apiary menu's Instance settings, shown to whoever may open one, leads to the
  first; with two or more they open as the second column of the Instance's pages, under
  the heading Instance settings.
  """
  @callback instance_sections(Scope.t()) :: [Entry.t()]

  @doc """
  The edition's groups of the sidebar, in order, after the core's: each the `section`
  its entries name (`ApiaryWeb.Nav.Entry`) and its heading, translated, or nil for a group
  without one. An entry of a section neither the core nor the edition names goes last,
  without a heading.
  """
  @callback nav_sections() :: [{atom, String.t() | nil}]

  @doc """
  How the organisation menu lists a place (`c:Apiary.Edition.places/1`):
  `{workspaces, elsewhere}`. `workspaces` is the place's workspaces the menu lists under the
  place, or nil to leave the place out. `elsewhere` is its workspaces the menu lists under
  another organisation of the menu instead, each as `{organisation_id, workspace}`, such as
  a workspace that an operator the person belongs to operates. The menu leaves out an
  entry whose `organisation_id` is that of no place it lists.
  """
  @callback switcher_place(place :: term) ::
              {[%Apiary.Organisations.Workspace{}] | nil,
               [{Ecto.UUID.t(), %Apiary.Organisations.Workspace{}}]}

  @doc """
  The scope a place of the edition's (`c:Apiary.Edition.places/1`), or a membership the
  edition's scope carries more of, gives in `workspace`, as
  `Apiary.Organisations.resolve_scope/4` would load it; nil to leave it to the core. The core
  no longer asks for it: the breadcrumb's menus link every workspace through
  `ApiaryWeb.SwitchController`, which reads the destination's scope when the link is
  followed. It stays so that editions which answer it compile.
  """
  @callback place_scope(place :: term, %Workspace{}) :: Scope.t() | nil

  @doc """
  What the pages say to a reader (`Apiary.Access.reader/1`), a person who reads the
  organisation of `scope` through the edition's reach, with no membership there, in a
  role that changes nothing: `:refused`, the sentence of a change a page refuses them. Nil for the
  core's words. The core no longer asks for `:level` (the account menu's line where a
  member's level was); it stays in the type so that editions which answer it compile.
  """
  @callback reader_sentence(:level | :refused, Scope.t()) :: String.t() | nil

  @doc """
  What a page says of a refusal the edition gave, a reason the core does not know, such as
  one of `c:Apiary.Edition.deletion_refusal/2`'s: one sentence, or nil for the page's
  words for a change that could not be made.
  """
  @callback refusal_sentence(reason :: atom) :: String.t() | nil

  @doc """
  What a page says, to the person of `scope` where they are, of a level the edition
  refused to give (`c:Apiary.Edition.level_refusal/4`), its reason `reason`: one sentence,
  or nil for the page's words for a change that could not be made.
  """
  @callback level_refusal_sentence(reason :: atom, Scope.t()) :: String.t() | nil

  @doc """
  What a page says of who may take an action in the organisation of `scope`, to a person
  who is refused it or offered no way to take it, where the core's sentence names the
  levels that may, such as "Only owners and admins add nodes.": one sentence, translated,
  or nil for the core's sentence (`ApiaryWeb.Access.who_may/3`). The scope is the page's, with
  the organisation, the workspace where there is one, the person and how they reach the
  organisation.

  `about` says what the sentence is of:

  - an action of `Apiary.Access` (`Apiary.Access.actions/0`), the one the page refused or
    offers no way to take, such as `:"node.create"`; where a sentence of the core's says
    more than who may, such as which rule a refusal of `:"security_policy.lock"` is of,
    that part stays and the edition's sentence follows it
    (`ApiaryWeb.Access.who_may_after/4`); where it says why after who may, as the refusal
    of a pool to one who may not set its limit (`:"node.set_limit"`) does, the edition's
    sentence comes first and the core's tail follows it
    (`ApiaryWeb.Access.who_may_before/4`);
  - `:workspaces`, the organisation's list of its workspaces, which whoever may rename or
    delete a workspace opens (`Apiary.Organisations.lists_workspaces?/1`);
  - `:people`, the People page's line of what each level does, which in the core names
    what owners and admins manage, and what members do: they see the runs, and change the
    policy's rules that are not locked where a member's role holds
    `:"security_policy.edit"` and its feature is on.

  It is asked for the refusals, and the notices to whoever may not act, of the nodes'
  pages and a node's Access key tab, the workspace set-up's step 2, where a person it has
  no sentence for is sent on to the workspace, the workspace overview's Get the command, the
  organisation's and the workspace's settings, People, stored secrets and variables, and
  integrations; for People's line of what each level does; for the refusal to cancel an
  organisation's deletion on Your organisations; for the security policy's refusals
  (`Apiary.Policy`); for the policy pages' refusals of a click on the mode or a lock; and,
  with `:"security_policy.lock"`, for each sentence that says who may change a locked rule:
  a locked rule's lock on the policy pages, the rule form's refusal, a target's
  Destinations, the lock hint of a connection's Allow or Deny panel and the workspace
  overview's hint on a locked rule. The policy pages' mode row, the workspace overview's
  hint on the mode and the Lock confirm's "Only an owner can unlock." keep the core's
  words.

  A reader (`Apiary.Access.reader/1`) is told `c:reader_sentence/2`'s words instead,
  where a page refuses them a change.
  """
  @callback who_may_sentence(about :: atom, Scope.t()) :: String.t() | nil

  @doc """
  What a page shows in place of the way to take `about`, an action of `Apiary.Access`, in
  the workspace of `scope`, where the workspace's operator takes that action and the
  person of `scope` acts there as a person of the organisation: one sentence, translated,
  such as "Set by your operator, Contoso. Ask them to change it."; nil where the
  person takes the action as `Apiary.Access` allows. The stage panel of Workspace
  settings › Workflows calls it with `:"time_limit.edit"`; where it returns a sentence,
  the panel shows a workflow's time limit with no way to change it, and the sentence
  under it.
  """
  @callback operator_sentence(about :: atom, Scope.t()) :: String.t() | nil

  @doc """
  What the pages of an organisation's gateways say of the workspaces whose nodes and node
  pools can use them, of `organisation`, the gateways' organisation: one sentence,
  translated. `kind` says where it stands:

  - `:intro`, under the heading of the organisation's Gateways page;
  - `:who_can_use`, on an organisation-level gateway's Overview;
  - `:default_row`, the same Overview's line for the gateway that is the organisation's
    default;
  - `:empty`, the body of the Gateways page's empty state, under No gateways yet.

  The core's sentences contain the workspaces' names of `organisation` alone: "Machines and pools
  in any workspace of Acme can use the gateways added here. A workspace can also add
  gateways that only its machines and pools use.", "Machines and pools in any workspace
  of Acme can use it." and "The default gateway for workspaces in Acme that don't set
  one.", and for `:empty`, "Add one so the machines and pools in Acme's workspaces can
  send runs through it."
  """
  @callback gateway_reach_sentence(
              kind :: :intro | :who_can_use | :default_row | :empty,
              organisation :: %Organisation{}
            ) :: String.t()

  @doc """
  What the People pages say, in the organisation of `scope`, for `about`: one sentence,
  translated, with `bindings` interpolated. An edition may give other words for these
  sentences; nil keeps the core's.

  `about` says which sentence:

  - `:invite_by_mail`, the Invite people form's description where the invitation is
    emailed, and `:invite_by_link`, where the person who invites gets a link to send;
    `bindings` holds `workspace`, the workspace's name, and `organisation`, the
    organisation's;
  - `{:level_hint, level}`, the hint beside a level, `:owner`, `:admin` or `:member`,
    where a member's level is changed; `bindings` is empty.
  """
  @callback people_sentence(
              about ::
                :invite_by_mail | :invite_by_link | {:level_hint, :owner | :admin | :member},
              Scope.t(),
              bindings :: map
            ) :: String.t() | nil

  @doc """
  What the nodes' pages say of who manages the nodes, node pools and access keys of
  `organisation`, the page's: one sentence, translated, or nil for the core's sentence, which
  says who may by level ("Only owners and admins add nodes.", "An owner or admin adds
  nodes."). It stands in place of them on a node's page and its Access key tab, where a
  person may not change the node or its keys, and on the empty Nodes list, where they may
  not add one.
  """
  @callback nodes_managed_by_sentence(organisation :: %Organisation{}) :: String.t() | nil

  @doc """
  The sections the edition adds to the organisation's settings, each a separate page, in
  the list beside the settings (`ApiaryWeb.SettingsComponents`), after the core's.
  """
  @callback settings_tabs(Scope.t()) :: [Entry.t()]

  @doc """
  The parts the edition adds to Instance settings › Configuration
  (`ApiaryWeb.InstanceLive.Configuration`), after the core's, in order, for the scope's
  instance admin: each a `Phoenix.LiveComponent`, which the page renders with an `id`,
  `config-part-1` for the first, the page's `current_scope`, and `scope`, the instance
  scope the part asks its instance actions in (`Apiary.Access.instance_scope/1`). Each
  holds its form, its save and what it saves, and is built from `ApiaryWeb.InstanceLive.ConfigurationComponents`.
  """
  @callback configuration_parts(Scope.t()) :: [module]

  @doc """
  What the edition renders in the named slot of a core page, given the slot's assigns
  (`ApiaryWeb.Extension`), or nil for nothing.
  """
  @callback slot(ApiaryWeb.Extension.name(), assigns :: map) ::
              Phoenix.LiveView.Rendered.t() | nil

  @doc "The module that says the edition's actions in words on the Activity page, or nil."
  @callback activity_describer() :: module | nil

  @doc """
  Who made `entry`, as the Activity page's Who column draws it (`ApiaryWeb.Activity.Actor`),
  or nil for the core's words, which `assigns.actor` holds (`t:ApiaryWeb.Activity.Actor.words/0`):
  such as the person and how they reached the organisation, from what the edition wrote
  into the entry's details (`c:Apiary.Edition.audit_details/3`). `assigns`, a function
  component's, which `Phoenix.Component.assign/3` and `~H` take, holds the core's
  words (`actor`), the names the page read (`names`, `Apiary.Audit.names/2`, which name the
  organisation a details key ending in `_id` holds) and the page's scope (`scope`). Asked
  once for each entry when the page lays out the rows it read, so it reads
  nothing: what it says comes from the entry and the names. The column keeps its cell and its
  id around what it renders.
  """
  @callback activity_actor(Apiary.Audit.Entry.t(), assigns :: map) ::
              Phoenix.LiveView.Rendered.t() | nil

  @doc """
  Where the level above the workspace's policy is read and changed, for the scope's
  reader: its `path`; `can_change`, whether the reader may change it there; and
  `new_rule_path`, the full path of the level's New rule page, such as
  `/acme/policy/rules/new`, or nil where it has none. Nil where the edition keeps no such
  level, or the reader may not read it. The core's pages draw the level's rows and lines
  from `Apiary.Policy.Effective`'s `above` and link here. A link that asks the level to
  allow a host leads to `new_rule_path`, with the host as `host` and, as `back`, the path
  of the workspace's page it was followed from (its overview, its Network access or a
  target's, as filtered), for the level's page to offer the way back once it is done; a
  nil `new_rule_path` leaves that link out.
  """
  @callback above_policy_link(Scope.t()) ::
              %{path: String.t(), can_change: boolean, new_rule_path: String.t() | nil} | nil

  @doc """
  The names the edition's paths take beyond the core's: first segments of the
  instance's paths (`instance`) and pages of an organisation (`organisation`).
  """
  @callback reserved_slugs() :: %{
              optional(:instance) => [String.t()],
              optional(:organisation) => [String.t()]
            }

  @doc """
  The edition's guides that only instance admins read at `/docs`, by file name, such as
  `"admin.md"`: beyond the core's, `install.md`, `github.md`, `webhook-proxy.md` and
  `hosting-checklist.md`, which every edition keeps. The list extends the core's and never
  replaces it (`ApiaryWeb.DocsController.admin_guides/0`), so an edition cannot drop one
  of the core's by mistake. `mix docs.all` builds them only into the tree for instance
  admins, served at `/docs/admin`, and leaves them out of the public tree, its sidebar and
  its search; a link to one from a public guide becomes the link's words there.
  The core's list is empty.
  """
  @callback admin_guides() :: [String.t()]

  @doc """
  The product's name, as the edition names it, "Qory Apiary" in the core's: where no
  instance admin set one in Instance settings › General, the name on the button of the
  Qory Apiary menu and in the menu's names (`ApiaryWeb.Layouts.brand_menu/1`,
  `Apiary.ProductName.button_name/0`), and the name the form there, its placeholder and
  hint, its toast and the Activity page give an empty name
  (`Apiary.ProductName.edition_name/0`). Page titles, the log-in pages and emails show
  Qory Apiary where no name is set, in every edition (`Apiary.ProductName.name/0`). A
  name, not a sentence: it is not translated.
  """
  @callback product_name() :: String.t()

  @doc """
  The edition's Gettext backend, whose catalogues hold the sentences of the edition's
  modules, or nil when the edition has none beyond the core's `ApiaryWeb.Gettext`. It is
  built as the core's is (`docs/lingo.md`), with a catalogue for every locale of the
  core's. A sentence the core translates without knowing whose it is, such as a
  changeset's error on a form, is looked up in the core's catalogues, then in the
  edition's (`ApiaryWeb.Gettext.Backends`).
  """
  @callback gettext_backend() :: module | nil

  @callbacks [
    nav_entries: 1,
    nav_counts: 1,
    new_entries: 2,
    switcher_entries: 1,
    workspace_switcher_entries: 1,
    account_menu_entries: 1,
    instance_sections: 1,
    nav_sections: 0,
    switcher_place: 1,
    place_scope: 2,
    reader_sentence: 2,
    level_refusal_sentence: 2,
    refusal_sentence: 1,
    who_may_sentence: 2,
    operator_sentence: 2,
    settings_tabs: 1,
    configuration_parts: 1,
    slot: 2,
    activity_describer: 0,
    activity_actor: 2,
    above_policy_link: 1,
    reserved_slugs: 0,
    admin_guides: 0,
    product_name: 0,
    gettext_backend: 0,
    gateway_reach_sentence: 2,
    nodes_managed_by_sentence: 1,
    people_sentence: 3
  ]

  defmacro __using__(_opts) do
    defaults =
      for {name, arity} <- @callbacks do
        args = Macro.generate_arguments(arity, __MODULE__)

        quote do
          @impl ApiaryWeb.Edition
          def unquote(name)(unquote_splicing(args)),
            do: ApiaryWeb.Edition.Core.unquote(name)(unquote_splicing(args))
        end
      end

    quote do
      @behaviour ApiaryWeb.Edition
      unquote_splicing(defaults)
      defoverridable ApiaryWeb.Edition
    end
  end

  @config Application.compile_env(:apiary, :edition, [])
  @module Keyword.get(@config, :web, ApiaryWeb.Edition.Core)
  @router Keyword.get(@config, :router, ApiaryWeb.Router)
  @static_app Keyword.get(@config, :static_app, :apiary)

  # An edition that is an application of its own compiles after the core, which depends
  # on nothing of it: its module is not there to check a call against yet.
  @compile {:no_warn_undefined, @module}

  @doc "The module that answers for the edition's web side."
  @spec module() :: module
  def module, do: @module

  @doc """
  The router the endpoint dispatches to: the edition's, which mounts the core's routes
  (`ApiaryWeb.Routes`) and adds the edition's routes, or `ApiaryWeb.Router`.
  """
  @spec router() :: module
  def router, do: @router

  @doc """
  The application whose `priv/static` the endpoint serves first, before `:apiary`'s; the
  core's, `:apiary`, when the edition has none.
  """
  @spec static_app() :: atom
  def static_app, do: @static_app

  # One function per callback, which asks the configured module, or a test's stub that
  # answers it (`Apiary.Edition.put_test_stub/1`).
  for {name, arity} <- @callbacks do
    args = Macro.generate_arguments(arity, __MODULE__)
    @doc false
    def unquote(name)(unquote_splicing(args)),
      do:
        Apiary.Edition.answering(unquote(name), unquote(arity), @module).unquote(name)(
          unquote_splicing(args)
        )
  end
end
