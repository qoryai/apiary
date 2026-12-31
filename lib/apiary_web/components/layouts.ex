defmodule ApiaryWeb.Layouts do
  @moduledoc """
  Layouts: the application shell (`app/1`) for signed-in pages and the split
  view (`auth/1`) for log-in, registration, invitation and welcome pages. Both name the
  product as this instance does (`Apiary.ProductName`).

  The shell shows one scope at a time, the one the page belongs to: a workspace, an
  organisation or the person. The top bar says where the page is and switches it (the
  breadcrumb and its menus), searches and jumps (the palette), and holds New and the
  account menu; the sidebar holds that scope's pages and nothing else, a page of its
  settings included (`ApiaryWeb.SettingsComponents`). Qory Apiary itself, its mark,
  version, docs and source, is the menu at the sidebar's foot.
  """
  use ApiaryWeb, :html

  alias Apiary.{Access, ConnectedApplications}
  alias ApiaryWeb.Nav.Entry

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  # The sidebar's groups, in order: the scope's first entries without a heading, then each
  # group of a workspace with its heading, and the person's settings under theirs; an
  # edition's groups follow (`c:ApiaryWeb.Edition.nav_sections/0`). `:settings` (the pages
  # of the scope's Settings) and `:foot` (Settings itself) are not groups. The headings are
  # marked for extraction here and translated when the sidebar renders (`nav_text/1`), and
  # so is the name of the first group's navigation.
  @sections [
    home: nil,
    work: gettext_noop("Work"),
    record: gettext_noop("Record"),
    guard: gettext_noop("Guard"),
    account: gettext_noop("Your settings")
  ]

  # How many pinned targets the sidebar lists.
  @pins 7

  # The entries of the sidebar the palette's Go to leaves out, by key: Work's, which the
  # palette does not list yet.
  @off_palette [:work_items, :backlog, :change_requests]

  @doc """
  nav_entries/1 is the navigation of `scope`'s pages, as `ApiaryWeb.Nav.Entry` values:
  the core's, then the edition's (`c:ApiaryWeb.Edition.nav_entries/1`), each after the
  core's of its section. Each names the action its page is for (`Apiary.Access`), nil for
  the entries every member has: the sidebar keeps the ones the reader may take, which
  leaves out those of a feature that is off or hidden from them, and a link of the
  breadcrumb's menus asks
  them where it leads (`switch_target/3`).
  A new entry of the core goes here, not in a page.
  """
  @spec nav_entries(Apiary.Accounts.Scope.t()) :: [Entry.t()]
  def nav_entries(scope), do: core_entries(scope) ++ ApiaryWeb.Edition.nav_entries(scope)

  @doc false
  # change_requests_icon/1 is the icon of the Change requests page, that of a change
  # request handed over in the domain of the scope's workspace: `lucide-git-pull-request`
  # in a software factory, and the outline `hero-paper-airplane` elsewhere.
  def change_requests_icon(scope) do
    case Apiary.Lingo.Domain.change_icon(scope.workspace, :handed_over) do
      {"hero-paper-airplane-micro", _colour} -> "hero-paper-airplane"
      {icon, _colour} -> icon
    end
  end

  defp core_entries(scope) do
    [
      # A workspace's pages.
      %Entry{
        section: :home,
        key: :overview,
        label: gettext("Overview"),
        icon: "hero-squares-2x2",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}" end,
        action: :"run.read"
      },
      # Work, with the `factory` feature: the work items, with how many wait on the reader,
      # the Backlog they are taken in from, and the change requests. Not in the palette's
      # Go to yet (`palette_entries/1`).
      %Entry{
        section: :work,
        key: :work_items,
        label: gettext("Work items"),
        icon: "hero-rectangle-stack",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/work" end,
        action: :"work_item.read",
        count: :waiting_on
      },
      %Entry{
        section: :work,
        key: :backlog,
        label: gettext("Backlog"),
        icon: "hero-inbox-stack",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/backlog" end,
        action: :"work_item.read"
      },
      %Entry{
        section: :work,
        key: :change_requests,
        label: gettext("Change requests"),
        icon: change_requests_icon(scope),
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/change-requests" end,
        action: :"work_item.read"
      },
      %Entry{
        section: :record,
        key: :runs,
        label: gettext("Runs"),
        icon: "hero-play-circle",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/runs" end,
        action: :"run.read"
      },
      %Entry{
        section: :record,
        key: :targets,
        label: gettext("Targets"),
        icon: "hero-folder",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/targets" end,
        action: :"run.read"
      },
      # The machines and pools the runs run on, each with its page.
      %Entry{
        section: :record,
        key: :nodes,
        label: gettext("Machines"),
        icon: "hero-server",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/machines" end,
        action: :"node.read"
      },
      # Guard: what the runs reached and what decided it, then the rules that decide. On an
      # instance without the security policy Network access is the group's one entry, the
      # record of it.
      %Entry{
        section: :guard,
        key: :network,
        label: gettext("Network access"),
        icon: "hero-globe-alt",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/network" end,
        action: :"run.read"
      },
      %Entry{
        section: :guard,
        key: :policy,
        label: gettext("Policy"),
        icon: "hero-shield-check",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/policy" end,
        action: :"security_policy.read"
      },
      %Entry{
        section: :foot,
        key: :settings,
        label: gettext("Workspace settings"),
        icon: "hero-cog-6-tooth",
        path: fn organisation, workspace -> ~p"/#{organisation}/#{workspace}/settings" end
      },
      # An organisation's pages.
      %Entry{
        section: :home,
        key: :organisation_overview,
        label: gettext("Overview"),
        icon: "hero-squares-2x2",
        path: fn organisation, _workspace -> ~p"/#{organisation}" end,
        place: :organisation
      },
      # The audit log is a record the organisation reads, not a setting: an entry of its
      # sidebar beside the overview.
      %Entry{
        section: :home,
        key: :audit_log,
        label: gettext("Audit log"),
        icon: "hero-clipboard-document-list",
        path: fn organisation, _workspace -> ~p"/#{organisation}/audit-log" end,
        place: :organisation,
        action: :"audit.read"
      },
      # The organisation's gateways, which nodes in any of its workspaces can use, where an
      # organisation may have more than one workspace.
      %Entry{
        section: :home,
        key: :gateways,
        label: gettext("Gateways"),
        icon: "hero-arrows-right-left",
        path: fn organisation, _workspace -> ~p"/#{organisation}/gateways" end,
        place: :organisation,
        action: :"node.read",
        filter: fn _scope, _counts -> ApiaryWeb.NodeComponents.organisation_gateways?() end
      },
      %Entry{
        section: :settings,
        key: :members,
        label: gettext("People"),
        icon: "hero-users",
        path: fn organisation, _workspace -> ~p"/#{organisation}/settings/people" end,
        place: :organisation,
        count: :members
      },
      %Entry{
        section: :foot,
        key: :organisation,
        label: gettext("Organisation settings"),
        icon: "hero-cog-6-tooth",
        path: fn organisation, _workspace -> ~p"/#{organisation}/settings" end,
        place: :organisation
      },
      # A person's own pages: their settings, one section a page, and their organisations,
      # under the heading Your settings, for a person has no other pages.
      %Entry{
        section: :account,
        key: :user_settings,
        label: gettext("Account"),
        icon: "hero-user-circle",
        path: ~p"/users/settings",
        place: :person
      },
      %Entry{
        section: :account,
        key: :user_preferences,
        label: gettext("Preferences"),
        icon: "hero-adjustments-horizontal",
        path: ~p"/users/settings/preferences",
        place: :person
      },
      %Entry{
        section: :account,
        key: :user_organisations,
        label: gettext("Organisations"),
        icon: "hero-building-office-2",
        path: ~p"/users/organisations",
        place: :person
      }
    ]
  end

  @doc """
  new_entries/2 is what New offers in `scope` at `place`, a workspace's page, an
  organisation's page or the person's, for the top bar's menu and the palette's actions, as
  `ApiaryWeb.Nav.Entry` values: the edition's first (`c:ApiaryWeb.Edition.new_entries/2`),
  then the core's: on a workspace's page a node, a node pool for one who may set its
  limit too (`node.set_limit`), with the `security` feature a network access rule, and
  with the `secrets` feature an integration, a secret and a variable; on an
  organisation's page a gateway, where the console offers the organisation's
  (`ApiaryWeb.NodeComponents.organisation_gateways?/0`); and everywhere an invitation; of
  them, only what the reader may do there, each entry's action asked of the workspace or
  the organisation as its `place` says.
  """
  @spec new_entries(Apiary.Accounts.Scope.t(), :workspace | :organisation | :person) ::
          [Entry.t()]
  def new_entries(%{organisation: %{} = organisation, workspace: workspace} = scope, place) do
    workspace_entries =
      if place == :workspace && workspace do
        [
          %Entry{
            key: :node,
            label: gettext("New machine"),
            icon: "hero-server",
            path: ~p"/#{organisation}/#{workspace}/machines/new",
            action: :"node.create"
          }
        ] ++
          pool_entries(scope, organisation, workspace) ++
          security_entries(scope, organisation, workspace) ++
          secrets_entries(scope, organisation, workspace)
      else
        []
      end

    organisation_entries =
      if place == :organisation and ApiaryWeb.NodeComponents.organisation_gateways?() do
        [
          %Entry{
            key: :gateway,
            label: gettext("New gateway"),
            icon: "hero-arrows-right-left",
            path: ~p"/#{organisation}/gateways/new",
            place: :organisation,
            action: :"node.create"
          }
        ]
      else
        []
      end

    invite = %Entry{
      key: :invite,
      label: gettext("Invite people"),
      icon: "hero-user-plus",
      path: ~p"/#{organisation}/settings/people/invite",
      place: :organisation,
      action: :"member.invite"
    }

    for %Entry{} = entry <-
          ApiaryWeb.Edition.new_entries(scope, place) ++
            workspace_entries ++ organisation_entries ++ [invite],
        nav_open?(scope, entry.action, subject(entry, scope)),
        do: entry
  end

  def new_entries(_scope, _place), do: []

  # New's entry of a node pool, shown for `node.set_limit` beside the entry's
  # `node.create`, as making a pool needs both (`Apiary.Nodes.create_node/2`).
  defp pool_entries(scope, organisation, workspace) do
    if Access.can?(scope, :"node.set_limit", workspace) do
      [
        %Entry{
          key: :node_pool,
          label: gettext("New pool"),
          icon: "hero-server-stack",
          path: ~p"/#{organisation}/#{workspace}/machines/new-pool",
          action: :"node.create"
        }
      ]
    else
      []
    end
  end

  # New's entry of the `security` feature, which asks `visible?(scope, :security)`: a rule of
  # the workspace's policy, on its New rule page.
  defp security_entries(scope, organisation, workspace) do
    if Apiary.Features.visible?(scope, :security) do
      [
        %Entry{
          key: :rule,
          label: gettext("Network access rule"),
          icon: "hero-shield-check",
          path: ~p"/#{organisation}/#{workspace}/policy/rules/new",
          action: :"security_policy.edit"
        }
      ]
    else
      []
    end
  end

  # New's entries of the `secrets` feature, which ask `visible?(scope, :secrets)`: an
  # integration, a secret and a variable.
  defp secrets_entries(scope, organisation, workspace) do
    if Apiary.Features.visible?(scope, :secrets) do
      [
        # Add integration leads to the cards of Integrations that add one.
        %Entry{
          key: :integration,
          label: gettext("Add integration"),
          icon: "hero-puzzle-piece",
          path: ~p"/#{organisation}/#{workspace}/settings/integrations" <> "#add-part",
          action: :"connection.write"
        },
        %Entry{
          key: :secret,
          label: gettext("New secret"),
          icon: "hero-lock-closed",
          path: ~p"/#{organisation}/#{workspace}/settings/secrets/new",
          action: :"secret.write"
        },
        %Entry{
          key: :variable,
          label: gettext("New variable"),
          icon: "hero-variable",
          path: ~p"/#{organisation}/#{workspace}/settings/variables/new",
          action: :"variable.edit"
        }
      ]
    else
      []
    end
  end

  @doc """
  palette_entries/1 is where the palette's Go to leads in `scope`: every entry of the
  navigation the reader may open there, the workspace's, the organisation's and the
  person's, as `{entry, path}`. The pages of a scope's Settings come with it.
  """
  @spec palette_entries(Apiary.Accounts.Scope.t()) :: [{Entry.t(), String.t()}]
  def palette_entries(scope) do
    for {entry, _path} = found <- open_entries(scope),
        entry.key not in @off_palette,
        do: found
  end

  # Every entry of the navigation the reader may open in `scope`, with where it leads: the
  # palette's, and the ones it leaves out, for where a switch of workspace lands.
  defp open_entries(scope) do
    for %Entry{} = entry <- nav_entries(scope),
        shown?(entry, scope, nil),
        do: {entry, Entry.path(entry, scope.organisation, scope.workspace)}
  end

  @doc """
  instance_sections/1 is the Instance level's sections the scope's person may open, as
  `ApiaryWeb.Nav.Entry` values with `place: :instance`: the core's General, first, then
  Features, the edition's (`c:ApiaryWeb.Edition.instance_sections/1`) after them, and the
  core's Mail and Configuration last; the core's each for an instance admin who may take
  its page's action, asked in their instance scope (`Apiary.Access.instance_scope/1`):
  General `instance.rename` or `instance.support_save`, Features
  `instance.features_save`, Applications `connected_application.create`, Workspace types
  `workspace_type.edit`,
  Adapters, Pool and gateway, and Machine types `instance.read_factory`, Diagnostics keys
  `instance.read_observability`, Mail `instance.mail_save`, Configuration
  `instance.configure`. It
  reads the database, so it is read once with the navigation's counts
  (`ApiaryWeb.UserAuth.nav_counts/1`, as `:instance`), not on every render: the Qory
  Apiary menu's Instance settings leads to the first, and with two or more the Instance's
  pages list them as the second column.
  """
  @spec instance_sections(Apiary.Accounts.Scope.t() | nil) :: [Entry.t()]
  def instance_sections(%{user: %{}} = scope) do
    may? =
      case Access.instance_scope(scope) do
        {:ok, instance} -> &Access.can?(instance, &1, instance.organisation)
        :error -> fn _action -> false end
      end

    general =
      (may?.(:"instance.rename") or may?.(:"instance.support_save")) &&
        %Entry{
          section: :instance,
          key: :general,
          label: gettext("General"),
          icon: "hero-adjustments-horizontal",
          path: ~p"/instance/general",
          place: :instance
        }

    # The instance's features, turned on and off: second, after General.
    features =
      may?.(:"instance.features_save") &&
        %Entry{
          section: :instance,
          key: :features,
          label: gettext("Features"),
          icon: "hero-power",
          path: ~p"/instance/features",
          place: :instance
        }

    mail =
      may?.(:"instance.mail_save") &&
        %Entry{
          section: :instance,
          key: :mail,
          label: gettext("Mail"),
          icon: "hero-envelope",
          path: ~p"/instance/mail",
          place: :instance
        }

    # The instance's adapters, with the `factory` feature, which the instance has or not:
    # an Instance page has no organisation whose people it could be hidden from (`use
    # ApiaryWeb.Features, instance: :factory`), and an instance action asks the instance.
    # After the edition's, before Nodes and Mail.
    adapters =
      may?.(:"instance.read_factory") &&
        %Entry{
          section: :instance,
          key: :adapters,
          label: gettext("Adapters"),
          icon: "hero-puzzle-piece",
          path: ~p"/instance/adapters",
          place: :instance
        }

    # The instance's node pool and gateway, with the `factory` feature, as the adapters.
    nodes =
      may?.(:"instance.read_factory") &&
        %Entry{
          section: :instance,
          key: :nodes,
          label: gettext("Pool and gateway"),
          icon: "hero-server-stack",
          path: ~p"/instance/qory-pool-and-gateway",
          place: :instance
        }

    # The machine types runs start on, with the `factory` feature, as the pool and gateway.
    # After them, before Diagnostics keys.
    machine_types =
      may?.(:"instance.read_factory") &&
        %Entry{
          section: :instance,
          key: :machine_types,
          label: gettext("Machine types"),
          icon: "hero-cpu-chip",
          path: ~p"/instance/machine-types",
          place: :instance
        }

    # The keys that read any run's diagnostics, with the `observability` feature, which the
    # instance has or not, as the adapters. After Nodes, before Mail.
    diagnostics_keys =
      may?.(:"instance.read_observability") &&
        %Entry{
          section: :instance,
          key: :diagnostics_keys,
          label: gettext("Diagnostics keys"),
          icon: "hero-key",
          path: ~p"/instance/diagnostics-keys",
          place: :instance
        }

    # The stages a new workspace of each type starts with, with the `workflow_model`
    # feature, which the instance has or not, as the adapters. After the edition's, before
    # Adapters.
    workspace_types =
      may?.(:"workspace_type.edit") &&
        %Entry{
          section: :instance,
          key: :workspace_types,
          label: gettext("Workspace types"),
          icon: "hero-rectangle-stack",
          path: ~p"/instance/workspace-types",
          place: :instance
        }

    # The applications people open with their account here. After the edition's, before
    # Workspace types.
    applications =
      may?.(:"connected_application.create") &&
        %Entry{
          section: :instance,
          key: :applications,
          label: gettext("Applications"),
          icon: "hero-window",
          path: ~p"/instance/applications",
          place: :instance
        }

    configuration =
      may?.(:"instance.configure") &&
        %Entry{
          section: :instance,
          key: :configuration,
          label: gettext("Configuration"),
          icon: "hero-adjustments-vertical",
          path: ~p"/instance/configuration",
          place: :instance
        }

    for %Entry{} = entry <-
          [general, features] ++
            ApiaryWeb.Edition.instance_sections(scope) ++
            [applications, workspace_types, adapters, nodes, machine_types, diagnostics_keys] ++
            [mail, configuration],
        do: %{entry | place: :instance, section: entry.section || :instance}
  end

  def instance_sections(_scope), do: []

  @doc """
  account_menu_entries/1 is what the account menu lists in `scope`, as
  `ApiaryWeb.Nav.Entry` values in their groups (`section`): `:account`, Settings (the
  person's settings, under "Your personal account") and Your organisations, then the
  edition's (`c:ApiaryWeb.Edition.account_menu_entries/1`, `:account` where it names no
  group); `:instance`, after the theme and before Log out, the edition's alone. The
  Instance level is not the person's: its Instance settings is the Qory Apiary menu's
  (`instance_sections/1`). An entry's action, where it has one, is asked of the
  organisation.
  """
  @spec account_menu_entries(Apiary.Accounts.Scope.t() | nil) :: [Entry.t()]
  def account_menu_entries(scope) do
    organisation = scope_field(scope, :organisation)

    core = [
      %Entry{
        section: :account,
        key: :settings,
        label: gettext("Settings"),
        icon: "hero-user-circle",
        path: ~p"/users/settings",
        place: :person
      },
      %Entry{
        section: :account,
        key: :organisations,
        label: gettext("Your organisations"),
        icon: "hero-building-office-2",
        path: ~p"/users/organisations",
        place: :person
      }
    ]

    edition =
      for %Entry{} = entry <- ApiaryWeb.Edition.account_menu_entries(scope),
          do: %{entry | section: entry.section || :account}

    for %Entry{} = entry <- core ++ edition,
        is_nil(entry.action) or (organisation && nav_open?(scope, entry.action, organisation)),
        do: entry
  end

  @doc """
  The application shell: a 48 px top bar across the window, then the sidebar of the
  page's scope beside the main column.

  The top bar holds, from the left, the breadcrumb (the organisation, the workspace and
  whatever the page adds in its `crumb` slots), whose chevrons open the organisation
  menu and the workspace menu; then
  Search or jump to (the palette), New and the account menu. The sidebar holds the pages
  of the page's scope, which the entry it passes as `nav` belongs to
  (`ApiaryWeb.Nav.Entry`'s `place`): a workspace's, an organisation's or the person's,
  whose pages are their settings. On a workspace's pages its first line is the
  organisation's name, a link up to the organisation's overview; while the workspace's
  set-up is not finished (`ApiaryWeb.SetUpComponents.workspace_set_up/1`, the counts' `set_up`),
  the group Set up follows, with each step of the set-up, a tick on each one done and the
  page's step current (`set_up_step`). At its foot are the scope's settings, named after the
  level (Workspace settings, Organisation settings), the current entry on every page of
  them, then the Qory Apiary menu, which leads first to Instance settings for whoever may
  open a section of the Instance level, and the control that folds the sidebar to icons,
  from 768 px; below that it is a drawer behind the bar's menu button, whose head opens
  the organisation menu and the workspace menu where there are any, as a phone's bar
  names the page alone. A page without a person has no sidebar, and the Qory Apiary menu
  opens from the bar.

  An organisation's page, one with a navigation item (`nav`) of a workspace or an
  organisation, opens with the edition's notices (the `:notices` slot,
  `ApiaryWeb.Extension`): the page beneath says the rest. A person's pages carry none.

  **Two levels.** The sidebar is the level's, a workspace's or an organisation's, on every
  page of the level, its settings included. A page of a level's settings, of Your settings
  or of the Instance opens the level's sections as a second column beside it (`sections`,
  `section`): from 1024 px a column under a heading that names the level and, beneath it,
  the place ("Workspace settings", Main); below it, at every width, that heading is a
  button under the top bar that opens the same links in place (`#settings-disclosure`).
  A level with a single section gets none. The level leaves the page: a settings page's h1
  is its section, and the frame writes the breadcrumb's level and section segments, so the
  page's `crumb` slots hold only what follows the section. A person's page and an
  Instance page keep the sidebar the person came from, the workspace the session
  remembers; with no workspace, the person's sidebar is their sections alone, as one
  column. `aria-current="page"` marks the exact page's entry alone; its parents carry
  `aria-current="true"`: the level's settings at the sidebar's foot while the second column
  lists its sections, and the column's section on a page under it, one that adds `crumb`
  segments or passes `section_current="true"`.

  **Narrowing.** On Runs or Network access narrowed to a target (`narrowed`), both entries
  of the sidebar carry the target to the other list; nothing else does.

      <Layouts.app flash={@flash} current_scope={@current_scope} nav={:runs}>
        <h1>Content</h1>
      </Layouts.app>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :memberships, :list,
    default: [],
    doc:
      "the places the user reaches, for the breadcrumb's menus: their memberships and whatever else the edition lets them reach (`Apiary.Organisations.list_places/1`), with the workspaces of each"

  attr :nav, :atom, default: nil, doc: "the active navigation item"

  attr :place, :atom,
    default: nil,
    values: [nil, :workspace, :organisation, :person, :instance],
    doc:
      "the scope a page that no navigation entry names belongs to (`nav` nil): its sidebar is that scope's, with no entry current. A page of the Instance level passes `:instance`: its sidebar is the one the person came from, and its sections are the second column"

  attr :notices, :boolean,
    default: nil,
    doc:
      "whether the organisation's notices show, the edition's (the `:notices` slot): on every page of a workspace or an organisation, which passes `nav` or `place`, unless given; a person's pages show none"

  attr :counts, :map,
    default: nil,
    doc:
      "%{members: members, alive: runs alive now, mode: the policy's default mode, own_modes: the modes targets set, pins: the pinned targets, `%{id, public_id, system, path, shared}` (`Apiary.Targets.list_pins/2`)}"

  attr :width, :string,
    default: "list",
    values: ~w(list work read),
    doc:
      "list: fluid up to 1680 px; work: fluid, no cap, for a work surface or a list with a rail or a preview beside it; read: a 720 px column, for forms and prose. Every width starts at the same left edge"

  attr :target, :string,
    default: nil,
    doc:
      "the id of the target the page is about: its entry under Pinned, when it is pinned, is the current one"

  attr :sections, :list,
    default: nil,
    doc:
      "the sections of the level's settings the page is one of, as `ApiaryWeb.Nav.Entry` values in their order (`SettingsComponents.sections/2`, read when the page mounts): with two or more they open as the second column beside the sidebar, `section` current. A person's pages and the Instance's need not pass theirs: the frame has them"

  attr :section, :atom,
    default: nil,
    doc: "the key of the page's section in the second column; on a person's page `nav` serves"

  attr :section_path, :string,
    default: nil,
    doc:
      "on a page under a section of a level's settings (one that adds `crumb` segments), where the breadcrumb's section segment leads: the section's path unless given, such as a tab of it"

  attr :section_current, :string,
    default: nil,
    values: [nil, "page", "true"],
    doc:
      "how the second column marks the page's section: `\"page\"` where the page is the section's page, `\"true\"` where it is under it; unless given, `\"true\"` on a page that adds `crumb` segments and `\"page\"` on one that adds none, a tab of the section included"

  attr :narrowed, :map,
    default: nil,
    doc:
      "on Runs and Network access narrowed to the targets of one path or to a typed name, `%{target, system, path}` (`ApiaryWeb.Narrowing.carried/2`): the sidebar's Runs and Network access carry the filters' target as the lists write it, and are named by the path and, only where another system has the path and one target is named, its system. Nil everywhere else"

  attr :sidebar, :boolean,
    default: true,
    doc:
      "false for a page that leads a person through steps of a set-up: the top bar and the page, with no sidebar and no second column"

  attr :set_up_step, :atom,
    default: nil,
    doc:
      "on a page of the workspace's set-up, the id of its step, such as `:model`, current in the sidebar's group Set up"

  slot :crumb,
    doc: "the breadcrumb's segments after the workspace: a target, a record; the last is the page" do
    attr :navigate, :string, doc: "where the segment leads; none for the page itself"

    attr :patch, :string,
      doc:
        "where the segment leads within the page's LiveView, as its tabs do; in place of `navigate`"

    attr :title, :string,
      doc:
        "the whole of a name the segment shows, as its title where the segment is cut; none for fixed words"
  end

  slot :inner_block, required: true

  def app(assigns) do
    scope = assigns.current_scope
    user = scope_field(scope, :user)
    organisation = scope_field(scope, :organisation)
    workspace = scope_field(scope, :workspace)
    entries = if user, do: nav_entries(scope), else: []
    current = Enum.find(entries, &(&1.key == assigns.nav))
    place = place(current, assigns.place, organisation)
    # The sidebar's level: the page's own, or, for a person's own page and an Instance
    # page, the one the person came from.
    level = level(place, organisation, workspace)
    instance = if user, do: instance_list(assigns.counts), else: []
    # Where the Qory Apiary menu's Instance settings leads: the first section of the
    # Instance level the person may open; nil, and no entry, for anyone else.
    instance_path = instance_path(instance, organisation, workspace)

    assigns =
      assigns
      |> assign(:scope, scope)
      |> assign(:user, user)
      |> assign(:sidebar, user != nil and assigns.sidebar)
      |> assign(:organisation, organisation)
      |> assign(:workspace, workspace)
      |> assign(:place, place)
      |> assign(:level, level)
      |> assign(:nav_entries, entries)
      |> assign(:instance, instance)
      |> assign(:instance_path, instance_path)
      |> assign(
        :groups,
        nav_groups(scope, level, assigns.counts, entries, carry(assigns.narrowed, assigns.nav))
      )
      |> assign(:foot, foot(scope, level, entries))
      |> assign(:settings_page, settings_page?(current))
      |> assign(:second, second_column(scope, place, level, entries, instance, assigns))

    assigns =
      assign(
        assigns,
        :trail,
        settings_trail(assigns.foot, assigns.second, assigns.settings_page, assigns)
      )
      |> assign(
        :pins,
        if(level == :workspace, do: pins(assigns.counts, organisation, workspace), else: [])
      )
      |> assign(:show_notices, notices?(assigns.notices, current, assigns.place))
      # On the workspace's pages alone, as the link up: not on a page of another level
      # that shows the workspace's sidebar.
      |> assign(
        :set_up,
        if(level == :workspace and assigns.place == :workspace,
          do: counts_set_up(assigns.counts)
        )
      )
      |> assign(
        :menus,
        if(user, do: menus(scope, assigns.memberships, organisation, workspace, place))
      )

    ~H"""
    <QoryUI.Frame.skip_link />

    <div id="shell" class="min-h-dvh min-w-0 bg-base-100" phx-hook="NavDrawer">
      <.top_bar
        scope={@scope}
        user={@user}
        organisation={@organisation}
        workspace={@workspace}
        memberships={@memberships}
        place={@place}
        nav={@nav}
        nav_entries={@nav_entries}
        crumb={@crumb}
        trail={@trail}
        sidebar={@sidebar}
        instance={@instance}
        instance_path={@instance_path}
        section={@section}
        second={@second}
        menus={@menus}
      />

      <div :if={@sidebar} class="drawer md:drawer-open">
        <input
          id="nav-drawer"
          type="checkbox"
          class="drawer-toggle"
          phx-update="ignore"
          tabindex="-1"
          aria-hidden="true"
        />

        <div class="drawer-side z-50 md:top-12 md:z-20 md:h-[calc(100dvh-3rem)]">
          <label for="nav-drawer" class="drawer-overlay" aria-hidden="true"></label>
          <.sidebar
            place={@level}
            nav={@nav}
            groups={@groups}
            foot={@foot}
            settings_page={@settings_page}
            pins={@pins}
            target={@target}
            counts={@counts}
            second={@second}
            instance_path={@instance_path}
            organisation={@organisation}
            menus={@menus}
            set_up={@set_up}
            set_up_step={@set_up_step}
          />
        </div>

        <div
          id="shell-content"
          class={[
            "drawer-content flex min-h-[calc(100dvh-3rem)] min-w-0 flex-col",
            @second && "q-has-second"
          ]}
          phx-mounted={JS.ignore_attributes(["inert"])}
        >
          <.second_column :if={@second} second={@second} counts={@counts} />
          <QoryUI.Page.content width={@width}>
            <%!-- The notices sit above the page's title, which takes the focus on a live
               navigation: the script describes the title by them (`#shell-notices`), so
               a screen reader reads them. No box of its own: the page's grid is theirs. --%>
            <div :if={@show_notices} id="shell-notices" class="contents">
              <.notices scope={@scope} organisation={@organisation} counts={@counts} />
            </div>
            {render_slot(@inner_block)}
          </QoryUI.Page.content>
        </div>
      </div>

      <div :if={!@sidebar} id="shell-content" class="flex min-w-0 flex-col">
        <QoryUI.Page.content width={@width}>{render_slot(@inner_block)}</QoryUI.Page.content>
      </div>

      <%!-- The palette asks the sidebar's level: on a person's own page or an Instance
           page shown with a workspace's sidebar, that workspace, as the frame shows. --%>
      <.palette :if={@organisation} scope={@scope} place={@level} />
    </div>

    <%!-- One announcer for the copies of a page's many rows, which have none of their own. --%>
    <p id="copy-announcer" class="sr-only" role="status" phx-update="ignore"></p>
    <.flash_group flash={@flash} />
    """
  end

  # Whether the page is one of its scope's Settings: Settings itself, or a page of it
  # (an entry of the section `:settings`, such as People).
  defp settings_page?(%Entry{section: section}), do: section in [:foot, :settings]
  defp settings_page?(nil), do: false

  # The breadcrumb's segments of a page of a level's settings, which the frame writes: the
  # level ("Workspace settings", the sidebar's foot), leading to its General, then the
  # page's section, the page itself or, on a page that adds `crumb` segments, a link to the
  # section (`section_path`, else the section's own path). Nil on any other page.
  defp settings_trail({%Entry{} = entry, path}, second, true, assigns) do
    section =
      case second && Enum.find(second.entries, fn {e, _path} -> e.key == second.current end) do
        {%Entry{label: label}, section_path} ->
          %{label: label, path: assigns.section_path || section_path}

        nil ->
          nil
      end

    %{label: entry.label, path: path, section: section}
  end

  defp settings_trail(_foot, _second, _settings_page, _assigns), do: nil

  # The scope the page belongs to: its entry's; without one the place the page names, else
  # the organisation's when the page has an organisation and the person's when it has
  # none.
  defp place(%Entry{place: place}, _given, _organisation), do: place
  defp place(nil, given, _organisation) when not is_nil(given), do: given
  defp place(nil, nil, %{}), do: :organisation
  defp place(nil, nil, nil), do: :person

  # The sidebar of a person's own page and of an Instance page: the workspace the session
  # remembers, as the person came from; with no workspace, the person's own, their
  # sections alone.
  defp level(place, _organisation, %{}) when place in [:person, :instance], do: :workspace
  defp level(place, _organisation, nil) when place in [:person, :instance], do: :person
  defp level(place, _organisation, _workspace), do: place

  # The Instance's sections the counts carry (`instance_sections/1`, read with them).
  defp instance_list(%{instance: [_ | _] = sections}), do: sections
  defp instance_list(_counts), do: []

  defp instance_path([%Entry{} = first | _], organisation, workspace),
    do: Entry.path(first, organisation, workspace)

  defp instance_path([], _organisation, _workspace), do: nil

  # The second column: the sections of the level's settings the page passed, a person's
  # own sections beside the sidebar they came from, or the Instance's; none for fewer than
  # two. Each kind keeps the DOM ids its list had before the column: `settings-tabs` and
  # `settings-tab-<key>`, `nav-group-account` and `nav-<key>`.
  defp second_column(scope, place, level, entries, instance, assigns) do
    {kind, list} =
      cond do
        place == :person and level != :person ->
          {:person,
           assigns.sections ||
             for(
               %Entry{place: :person, section: :account} = entry <- entries,
               shown?(entry, scope, assigns.counts),
               do: entry
             )}

        place == :instance ->
          {:instance, assigns.sections || instance}

        is_list(assigns.sections) ->
          {:settings, assigns.sections}

        true ->
          {nil, []}
      end

    if match?([_, _ | _], list) do
      organisation = scope_field(scope, :organisation)
      workspace = scope_field(scope, :workspace)

      %{
        kind: kind,
        label: second_label(kind, place),
        place_name: second_place(kind, place, organisation, workspace),
        id: second_id(kind),
        current: assigns.section || assigns.nav,
        # The current section is the page, or, on a page under it that adds its own
        # segments to the breadcrumb (Invite people, Edit secret), the page's parent.
        aria_current:
          assigns.section_current || if(assigns.crumb == [], do: "page", else: "true"),
        entries: for(entry <- list, do: {entry, Entry.path(entry, organisation, workspace)})
      }
    end
  end

  # The second column's heading, which names its navigation: the level's settings.
  defp second_label(:settings, :organisation), do: gettext("Organisation settings")
  defp second_label(:settings, _workspace), do: gettext("Workspace settings")
  defp second_label(:person, _place), do: gettext("Your settings")
  defp second_label(:instance, _place), do: gettext("Instance settings")

  # The place whose settings they are, beneath the heading: the workspace's name, or the
  # organisation's; none for a person's own and the Instance's.
  defp second_place(:settings, :organisation, %{name: name}, _workspace), do: name
  defp second_place(:settings, _place, _organisation, %{name: name}), do: name
  defp second_place(_kind, _place, _organisation, _workspace), do: nil

  defp second_id(:settings), do: "settings-tabs"
  defp second_id(:person), do: "nav-group-account"
  defp second_id(:instance), do: "instance-tabs"

  defp second_link_id(:settings, key), do: "settings-tab-#{key}"
  defp second_link_id(:person, key), do: "nav-#{key}"
  defp second_link_id(:instance, key), do: "instance-tab-#{key}"

  # What the sidebar's Runs and Network access carry on a list narrowed to a target: that
  # target, on Runs and on Network access alone; nothing anywhere else.
  defp carry(%{target: target, path: path} = narrowed, nav)
       when nav in [:runs, :network] and not is_nil(target) and is_binary(path),
       do: narrowed

  defp carry(_narrowed, _nav), do: nil

  # The target's name as the lists write it: its path, its system before it where the path
  # is shared.
  defp narrowed_name(%{system: system, path: path}) when is_binary(system),
    do: "#{system}/#{path}"

  defp narrowed_name(%{path: path}), do: path

  # The list's path with the target, as the lists write it
  # (`Apiary.Runs.Filters.target_params/1`): its ids, or a typed name's query word.
  defp carried_path(path, %{target: target}) do
    path <> "?" <> Plug.Conn.Query.encode(Apiary.Runs.Filters.target_params(target))
  end

  defp carried_label(:runs, name), do: gettext("Runs, narrowed to %{name}", name: name)

  defp carried_label(:network, name),
    do: gettext("Network access, narrowed to %{name}", name: name)

  defp notices?(notices, _current, _place) when is_boolean(notices), do: notices
  defp notices?(nil, %Entry{place: place}, _place), do: place in [:workspace, :organisation]
  defp notices?(nil, nil, given), do: given in [:workspace, :organisation]

  # The bar: 48 px, across the window, above the sidebar. Its left says where the page is,
  # the organisation first, its right what the person may do from anywhere. Without a
  # sidebar, for a page without a person, the Qory Apiary menu opens from its left.
  attr :scope, :any, required: true
  attr :user, :any, required: true
  attr :organisation, :any, required: true
  attr :workspace, :any, required: true
  attr :memberships, :list, required: true
  attr :place, :atom, required: true
  attr :nav, :atom, required: true
  attr :nav_entries, :list, required: true
  attr :crumb, :list, required: true
  attr :trail, :map, required: true
  attr :sidebar, :boolean, required: true
  attr :instance, :list, required: true
  attr :instance_path, :string, required: true
  attr :section, :atom, required: true
  attr :second, :map, required: true
  attr :menus, :map, default: nil

  defp top_bar(assigns) do
    # An Instance page offers what a person's own page does.
    new_place = if assigns.place == :instance, do: :person, else: assigns.place

    assigns =
      assigns
      |> assign(:new_entries, new_entries(assigns.scope, new_place))
      |> assign(:account_entries, account_menu_entries(assigns.scope))
      |> assign(:crumbs, assigns.user && crumbs(assigns))

    ~H"""
    <QoryUI.Frame.top_bar
      crumbs={@crumbs}
      page_base={
        @menus && @menus.workspace && (@menus.organisation_menu? || @menus.workspace_menu?) &&
          ~p"/#{@organisation}/#{@menus.workspace}"
      }
    >
      <:start>
        <button
          :if={@sidebar}
          id="nav-drawer-open"
          type="button"
          data-drawer-open
          class="btn btn-ghost btn-square btn-sm md:hidden"
          aria-label={gettext("Open menu")}
          aria-controls="sidebar"
          aria-expanded="false"
          phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        >
          <.icon name="hero-bars-3" class="size-5" />
        </button>
        <.brand_menu
          :if={!@sidebar}
          version={version()}
          direction="down"
          instance_path={@instance_path}
        />
      </:start>
      <:menu :if={@menus && @menus.organisation_menu?}>
        <.organisation_menu
          organisation={@organisation}
          workspace={@menus.workspace}
          places={@menus.places}
          nav={@nav}
          switcher_entries={@menus.switcher_entries}
        />
      </:menu>
      <:menu :if={@menus && @menus.workspace_menu?}>
        <.workspace_menu
          organisation={@organisation}
          workspace={@menus.workspace}
          workspaces={@menus.workspaces}
          nav={@nav}
          entries={@menus.workspace_entries}
        />
      </:menu>
      <:actions>
        <button
          :if={@organisation}
          id="palette-open"
          type="button"
          class="q-jump"
          data-palette-open
          aria-haspopup="dialog"
          aria-controls="palette"
          aria-keyshortcuts="Meta+K Control+K /"
          aria-label={gettext("Search or jump to")}
        >
          <.icon name="hero-magnifying-glass" class="size-4 flex-none" />
          <span class="q-jump-text">{gettext("Search or jump to…")}</span>
          <kbd class="q-jump-kbd" aria-hidden="true">⌘K</kbd>
        </button>
        <.new_menu :if={@new_entries != []} entries={@new_entries} />
      </:actions>
      <:account :if={@user}>
        <.account_menu
          user={@user}
          organisation={@organisation}
          scope={@scope}
          entries={@account_entries}
        />
      </:account>
    </QoryUI.Frame.top_bar>
    """
  end

  # Where the page is, the segments of `QoryUI.Frame.top_bar/1`: the organisation and the
  # workspace, each a link to its home, and the page's own segments. On a page of an
  # organisation's or a workspace's settings the frame writes the level ("Workspace
  # settings", leading to its General) and the section before them (`settings_trail/4`),
  # and the page adds only what follows the section. The chevron beside the organisation
  # opens the organisation menu, with more than one place to go or an edition's entry after
  # the places; the one beside the workspace opens the workspace menu, with another
  # workspace of the organisation to go to or an edition's entry for it (`menus/5`). A
  # phone's bar names the page alone, or the page and its parent (`phone: :back`), so there
  # the drawer's head opens the two menus (`drawer_place/1`). A person's own page names
  # itself.
  defp crumbs(%{place: :person} = assigns) do
    here = Enum.find(assigns.nav_entries, &(&1.place == :person and &1.key == assigns.nav))

    [%{label: gettext("Your settings"), navigate: ~p"/users/settings"}] ++
      here_crumb(here, assigns) ++ page_crumbs(assigns.crumb)
  end

  # An Instance page: Instance settings, leading to its first section, then the section
  # and what the page adds. With one section, and so no second column whose disclosure
  # names the level on a phone, a phone's bar keeps Instance settings before the section.
  defp crumbs(%{place: :instance} = assigns) do
    here = Enum.find(assigns.instance, &(&1.key == (assigns.section || assigns.nav)))
    keep? = is_nil(assigns.second) and assigns.crumb == []

    [
      %{
        label: gettext("Instance settings"),
        navigate: instance_path(assigns.instance, assigns.organisation, assigns.workspace),
        phone: if(keep?, do: :keep)
      }
    ] ++ here_crumb(here, assigns) ++ page_crumbs(assigns.crumb)
  end

  defp crumbs(%{organisation: nil}), do: []

  defp crumbs(%{organisation: organisation, menus: %{workspace: workspace} = menus} = assigns) do
    [
      %{
        label: organisation.name,
        avatar: true,
        navigate: ~p"/#{organisation}",
        menu: menus.organisation_menu? && "organisation-menu",
        menu_label: gettext("Switch organisation, current: %{name}", name: organisation.name)
      }
    ] ++
      if(workspace,
        do: [
          %{
            label: workspace.name,
            place: true,
            navigate: ~p"/#{organisation}/#{workspace}",
            menu: menus.workspace_menu? && "workspace-menu",
            menu_label: gettext("Switch workspace, current: %{name}", name: workspace.name)
          }
        ],
        else: []
      ) ++ settings_crumbs(assigns.trail, assigns.crumb) ++ page_crumbs(assigns.crumb)
  end

  # The section of Your settings or of the Instance that the page is in.
  defp here_crumb(nil, _assigns), do: []

  defp here_crumb(entry, %{crumb: crumb, organisation: organisation, workspace: workspace}) do
    path = if(crumb != [], do: Entry.path(entry, organisation, workspace))
    [%{label: entry.label, navigate: path, phone: :back}]
  end

  # The level's segments of a page of its settings (`settings_trail/4`): the level, a link
  # to its General, then the section, the page itself unless the page adds segments after
  # it.
  defp settings_crumbs(nil, _crumb), do: []

  defp settings_crumbs(%{section: nil} = trail, crumb) do
    path = if(crumb != [], do: trail.path)
    [%{id: "breadcrumb-settings", label: trail.label, navigate: path, phone: :back}]
  end

  defp settings_crumbs(%{section: section} = trail, crumb) do
    path = if(crumb != [], do: section.path)

    [
      %{id: "breadcrumb-settings", label: trail.label, navigate: trail.path},
      %{id: "breadcrumb-section", label: section.label, navigate: path, phone: :back}
    ]
  end

  # The page's own segments, after where the page is: each a link but the page itself.
  defp page_crumbs(slots) do
    for slot <- slots do
      assigns = %{slot: slot}

      %{
        label: ~H"{render_slot(@slot)}",
        title: slot[:title],
        navigate: slot[:navigate],
        patch: slot[:patch],
        phone: :back
      }
    end
  end

  # The organisation menu, two panels under a search. On the left the organisations the
  # person reaches, by name, under Your organisations. Each is a link to the organisation,
  # which lands in the workspace the person last used there (`switch_organisation_path/2`),
  # and a `›` button that shows its workspaces. On the right the workspaces of the
  # organisation pointed at, by name, then those of other organisations the edition lists
  # under it (`c:ApiaryWeb.Edition.switcher_place/1`) as "workspace · organisation", each a
  # link to that workspace (`switch_workspace_path/3`). The menu opens on the page's
  # organisation where it lists the page's workspace, else on the place that lists it
  # (`open_place/3`); the `Switcher` hook points at it, then at the one under the pointer
  # or with focus. Every place is in the markup. A link loads the page afresh, so the
  # session remembers the workspace for `/`. Last, Your organisations and the edition's
  # entries (`ApiaryWeb.Edition.switcher_entries/1`), such as New organisation.
  # An id made of slugs, which hold only a-z, 0-9 and hyphens, has its fixed words before
  # the slug, never after, and joins an organisation's slug to a workspace's with `_`, so
  # no two are the same (`switch-acme_prod` is never `switch-acme-prod`'s); a workspace
  # listed under another organisation has both slugs (`switch-ops_acme_prod`).
  attr :organisation, :any, required: true
  attr :workspace, :any, required: true
  attr :places, :list, required: true
  attr :nav, :atom, required: true
  attr :switcher_entries, :list, required: true

  defp organisation_menu(assigns) do
    listed = switcher_places(assigns.places)
    open = open_place(listed, assigns.organisation, assigns.workspace)

    items =
      for {%{organisation: %{name: name, slug: slug} = organisation} = place, workspaces} <-
            listed do
        %{
          key: slug,
          id: "switch-#{slug}",
          name: name,
          words: [name, slug],
          href: switch_organisation_path(assigns.nav, organisation),
          current: place.organisation_id == open,
          children:
            for {in_organisation, w} when w != nil <- workspaces do
              %{
                id: switch_id(place, in_organisation, w),
                name: switch_label(place, in_organisation, w),
                words: switch_words(place, in_organisation, w),
                href: switch_workspace_path(assigns.nav, in_organisation, w),
                current: current_workspace?(w, assigns.workspace)
              }
            end
        }
      end

    links = [
      %{
        key: :organisations,
        label: gettext("Your organisations"),
        icon: "hero-building-office-2",
        href: ~p"/users/organisations"
      }
      | menu_links(assigns.switcher_entries, assigns.organisation, assigns.workspace)
    ]

    assigns = assign(assigns, items: items, links: links)

    ~H"""
    <QoryUI.Frame.switcher
      id="organisation-menu"
      items={@items}
      links={@links}
      words={
        %{
          label: gettext("Switch organisation"),
          search: gettext("Find an organisation or workspace"),
          placeholder: gettext("Find an organisation or workspace…"),
          heading: gettext("Your organisations"),
          none: gettext("No organisation or workspace matches."),
          one: gettext("1 organisation matches."),
          other: gettext("%{count} organisations match.", count: "%{count}"),
          show: gettext("Show the workspaces of %{name}", name: "%{name}"),
          children: gettext("Workspaces of %{name}", name: "%{name}"),
          back: gettext("Organisations"),
          empty: gettext("No workspace yet")
        }
      }
    />
    """
  end

  # An edition's entries as links at a menu's foot.
  defp menu_links(entries, organisation, workspace) do
    for entry <- entries do
      %{
        key: entry.key,
        label: entry.label,
        icon: entry.icon,
        navigate: Entry.path(entry, organisation, workspace)
      }
    end
  end

  # The workspace menu: a search on top, then this organisation's workspaces the person
  # reaches, by name, each a link to that workspace at the page the reader is on
  # (`switch_workspace_path/3`); no other organisation's. Last, the edition's entries for
  # it (`ApiaryWeb.Edition.workspace_switcher_entries/1`), such as New workspace.
  attr :organisation, :any, required: true
  attr :workspace, :any, required: true
  attr :workspaces, :list, required: true
  attr :nav, :atom, required: true
  attr :entries, :list, required: true

  defp workspace_menu(assigns) do
    items =
      for w <- assigns.workspaces do
        %{
          key: w.slug,
          name: w.name,
          words: [w.name, w.slug],
          href: switch_workspace_path(assigns.nav, assigns.organisation, w),
          current: current_workspace?(w, assigns.workspace)
        }
      end

    links = menu_links(assigns.entries, assigns.organisation, assigns.workspace)
    assigns = assign(assigns, items: items, links: links)

    ~H"""
    <QoryUI.Frame.switcher
      id="workspace-menu"
      items={@items}
      links={@links}
      words={
        %{
          label: gettext("Switch workspace"),
          search: gettext("Find a workspace"),
          placeholder: gettext("Find a workspace…"),
          heading: gettext("Workspaces of %{name}", name: @organisation.name),
          none: gettext("No workspace matches."),
          one: gettext("1 workspace matches."),
          other: gettext("%{count} workspaces match.", count: "%{count}")
        }
      }
    />
    """
  end

  # The breadcrumb's two menus, on an organisation's or a workspace's page: the organisation
  # menu with more than one place to go or an edition's entry after the places, the
  # workspace menu, on a workspace's page, with another workspace of the organisation or an
  # edition's entry for it. Worked out once for the bar's breadcrumb and the drawer's head.
  # None on a person's own page, an Instance page or a page with no organisation.
  defp menus(_scope, _memberships, _organisation, _workspace, place)
       when place in [:person, :instance],
       do: nil

  defp menus(_scope, _memberships, nil, _workspace, _place), do: nil

  defp menus(scope, memberships, organisation, workspace, place) do
    places = places(memberships)
    switcher_entries = ApiaryWeb.Edition.switcher_entries(scope)
    workspace = if(place == :workspace, do: workspace)
    workspaces = if(workspace, do: workspaces_of(memberships, organisation, workspace))
    workspace_entries = if(workspace, do: ApiaryWeb.Edition.workspace_switcher_entries(scope))

    %{
      organisation_menu?: places != [] and (length(places) > 1 or switcher_entries != []),
      workspace_menu?: workspace != nil and (length(workspaces) > 1 or workspace_entries != []),
      places: places,
      switcher_entries: switcher_entries,
      workspace: workspace,
      workspaces: workspaces,
      workspace_entries: workspace_entries
    }
  end

  # The places by name, each with `{organisation, workspace}` items: its workspaces by name,
  # then those of other organisations `c:ApiaryWeb.Edition.switcher_place/1` puts under it;
  # `{organisation, nil}` for none.
  defp switcher_places(places) do
    listed =
      places
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq_by(& &1.organisation_id)
      |> Enum.map(&{&1, ApiaryWeb.Edition.switcher_place(&1)})

    moved =
      for {place, {_workspaces, elsewhere}} <- listed,
          {organisation_id, workspace} <- elsewhere,
          reduce: %{} do
        moved ->
          item = {place.organisation, workspace}
          Map.update(moved, organisation_id, [item], &[item | &1])
      end

    shown =
      for {place, {workspaces, _elsewhere}} <- listed, workspaces != nil do
        own = by_name(Enum.map(workspaces, &{place.organisation, &1}), &elem(&1, 1))
        others = moved |> Map.get(place.organisation_id, []) |> Enum.sort_by(&elsewhere_order/1)
        items = if(own ++ others == [], do: [{place.organisation, nil}], else: own ++ others)
        {place, items}
      end

    by_name(shown, fn {place, _items} -> place.organisation end)
  end

  defp elsewhere_order({organisation, workspace}),
    do:
      {String.downcase(organisation.name), organisation.slug, String.downcase(workspace.name),
       workspace.slug}

  # The place the menu opens on: the page's organisation where it lists the page's
  # workspace, else the place that lists that workspace, else the page's organisation.
  defp open_place(listed, organisation, workspace) do
    here = Enum.find(listed, fn {place, _items} -> place.organisation_id == organisation.id end)
    host = workspace && Enum.find(listed, &lists?(&1, workspace))

    chosen =
      cond do
        here && (workspace == nil or lists?(here, workspace)) -> here
        host -> host
        true -> here
      end

    with {place, _items} <- chosen, do: place.organisation_id
  end

  defp lists?({_place, items}, workspace),
    do: Enum.any?(items, fn {_organisation, w} -> w && w.id == workspace.id end)

  # A workspace of the place's organisation is named alone; one of another organisation
  # is named with it, and its id and search words have its organisation's slug too.
  defp switch_id(place, %{id: id}, w) when id == place.organisation_id,
    do: "switch-#{place.organisation.slug}_#{w.slug}"

  defp switch_id(place, organisation, w),
    do: "switch-#{place.organisation.slug}_#{organisation.slug}_#{w.slug}"

  defp switch_label(place, %{id: id}, w) when id == place.organisation_id, do: w.name

  defp switch_label(_place, organisation, w),
    do:
      gettext("%{workspace} · %{organisation}",
        workspace: w.name,
        organisation: organisation.name
      )

  defp switch_words(place, %{id: id}, w) when id == place.organisation_id, do: [w.name, w.slug]

  defp switch_words(_place, organisation, w),
    do: [w.name, w.slug, organisation.name, organisation.slug]

  # The workspaces of the organisation the person reaches, by name; the page's own
  # workspace for a reader with no place of it, as the organisation's overview lists them.
  defp workspaces_of(places, organisation, workspace) do
    case Enum.find(places, &(&1.organisation_id == organisation.id)) do
      %{workspaces: [_ | _] = workspaces} -> by_name(workspaces)
      _none -> [workspace]
    end
  end

  defp by_name(list, named \\ & &1),
    do: Enum.sort_by(list, &{String.downcase(named.(&1).name), named.(&1).slug})

  defp current_workspace?(_workspace, nil), do: false
  defp current_workspace?(workspace, current), do: workspace.id == current.id

  # New: what the person may start from here (`new_entries/2`).
  attr :entries, :list, required: true

  defp new_menu(assigns) do
    ~H"""
    <div
      id="new-menu"
      class="dropdown dropdown-end"
      phx-hook="Menu"
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id="new-menu-button"
        type="button"
        class="q-newbtn"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-label={gettext("New")}
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.icon name="hero-plus-micro" class="size-4" />
        <span class="max-md:hidden">{gettext("New")}</span>
        <.icon name="hero-chevron-down-micro" class="size-3.5 text-faint max-md:hidden" />
      </button>
      <ul
        class="menu menu-sm dropdown-content right-0 top-full mt-1.5 w-56"
        role="menu"
        aria-label={gettext("New")}
      >
        <li :for={entry <- @entries} role="none">
          <.link id={"new-menu-#{entry.key}"} navigate={entry.path} role="menuitem" tabindex="-1">
            <.icon name={entry.icon} class="size-4" /> {entry.label}
          </.link>
        </li>
      </ul>
    </div>
    """
  end

  attr :user, :any, required: true
  attr :organisation, :any, required: true
  attr :scope, :any, required: true
  attr :entries, :list, required: true

  # The account menu at the right end of the top bar: who you are, your email over "Your
  # personal account" (an account has no name, only its email), so that Settings under
  # them reads as the account's own; your organisations (and the edition's entries beside
  # them); the theme, set once and kept; the edition's entries of the group `:instance`, if
  # any; log out. What is about Qory Apiary itself, the Instance settings among it, is the
  # brand menu's, at the sidebar's foot.
  defp account_menu(assigns) do
    links =
      for entry <- assigns.entries do
        %{
          section: entry.section,
          key: entry.key,
          label: entry.label,
          icon: entry.icon,
          href: Entry.path(entry, assigns.organisation, assigns.scope.workspace)
        }
      end

    assigns = assign(assigns, :links, links)

    ~H"""
    <QoryUI.Frame.account_menu
      email={@user.email}
      links={Enum.filter(@links, &(&1.section == :account))}
      more_links={Enum.filter(@links, &(&1.section == :instance))}
      log_out={~p"/users/log-out"}
    />
    """
  end

  # Search or jump to: a dialog over the page, opened by the bar's button, ⌘K or /. The
  # `Palette` hook asks the page's scope what matches (`ApiaryWeb.JumpController`) and
  # lists it; every word it shows comes from the server.
  attr :scope, :any, required: true
  attr :place, :atom, required: true

  defp palette(assigns) do
    ~H"""
    <dialog
      id="palette"
      class="q-palette"
      phx-hook="Palette"
      phx-update="ignore"
      aria-label={gettext("Search or jump to")}
      data-url={jump_path(@scope, @place)}
    >
      <div class="q-palette-box">
        <div class="q-palette-search">
          <.icon name="hero-magnifying-glass" class="size-5 flex-none text-faint" />
          <input
            id="palette-input"
            type="text"
            role="combobox"
            autocomplete="off"
            spellcheck="false"
            aria-expanded="true"
            aria-controls="palette-results"
            aria-autocomplete="list"
            aria-label={gettext("Search or jump to")}
            placeholder={gettext("Search or jump to…")}
          />
          <kbd class="q-kbd" aria-hidden="true">esc</kbd>
        </div>
        <div
          id="palette-results"
          class="q-palette-results"
          role="listbox"
          aria-label={gettext("Results")}
        >
        </div>
        <p id="palette-status" class="sr-only" role="status" aria-live="polite"></p>
        <div class="q-palette-foot" aria-hidden="true">
          <span><kbd class="q-kbd">↑</kbd> <kbd class="q-kbd">↓</kbd> {gettext("to move")}</span>
          <span><kbd class="q-kbd">↵</kbd> {gettext("to open")}</span>
          <span class="max-md:hidden">
            {gettext("A run id, a page, a target or a place")}
          </span>
        </div>
      </div>
    </dialog>
    """
  end

  defp jump_path(%{organisation: organisation, workspace: %{} = workspace}, :workspace),
    do: ~p"/#{organisation}/#{workspace}/jump"

  defp jump_path(%{organisation: organisation}, _place), do: ~p"/#{organisation}/jump"

  # The notices of the organisation the page is in: the edition's (`ApiaryWeb.Extension`),
  # given the navigation's counts, which the page read when it loaded, so that a notice
  # needs no read of its own on every render.
  attr :scope, :any, required: true
  attr :organisation, :any, required: true
  attr :counts, :map, default: nil

  defp notices(assigns) do
    ~H"""
    <ApiaryWeb.Extension.slot
      name={:notices}
      scope={@scope}
      organisation={@organisation}
      counts={@counts}
    />
    """
  end

  # The breadcrumb's places in the drawer's head, below 768 px, where the bar names the
  # page alone, shown where either has a menu: the organisation, then the workspace on a
  # workspace's page, each a button that opens its menu where it has one (`menus/5`), else
  # its name. The menus are the bar's: a button closes the drawer (the `NavDrawer` hook)
  # and opens its menu as the sheet under the bar (the `Switcher` hook), and Escape closes
  # the menu and gives the focus to the bar's menu button.
  attr :organisation, :any, required: true
  attr :menus, :map, required: true

  defp drawer_place(assigns) do
    ~H"""
    <div id="drawer-place" class="q-drawer-place md:hidden">
      <.drawer_switch
        :if={@menus.organisation_menu?}
        id="drawer-organisation-menu-button"
        controls="organisation-menu"
        label={gettext("Switch organisation, current: %{name}", name: @organisation.name)}
      >
        <.avatar name={@organisation.name} kind="organisation" size="xs" />
        <span class="truncate" title={@organisation.name}>{@organisation.name}</span>
      </.drawer_switch>
      <span :if={!@menus.organisation_menu?} class="q-drawer-switch" title={@organisation.name}>
        <.avatar name={@organisation.name} kind="organisation" size="xs" />
        <span class="truncate">{@organisation.name}</span>
      </span>
      <span :if={@menus.workspace} class="q-trail-sep" aria-hidden="true">/</span>
      <.drawer_switch
        :if={@menus.workspace_menu?}
        id="drawer-workspace-menu-button"
        controls="workspace-menu"
        label={gettext("Switch workspace, current: %{name}", name: @menus.workspace.name)}
      >
        <span class="truncate" title={@menus.workspace.name}>{@menus.workspace.name}</span>
      </.drawer_switch>
      <span
        :if={@menus.workspace && !@menus.workspace_menu?}
        class="q-drawer-switch"
        title={@menus.workspace.name}
      >
        <span class="truncate">{@menus.workspace.name}</span>
      </span>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :controls, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp drawer_switch(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      class="q-drawer-switch"
      data-switcher-open
      data-switcher-back="nav-drawer-open"
      aria-expanded="false"
      aria-controls={@controls}
      aria-label={@label}
      phx-mounted={JS.ignore_attributes(["aria-expanded"])}
    >
      {render_slot(@inner_block)}
      <.icon name="hero-chevron-up-down-micro" class="q-drawer-switch-chev size-4" />
    </button>
    """
  end

  # The sidebar: the pages of the page's scope, in their groups, each a `<nav>` with its
  # own name; the targets the person pinned, on a workspace's pages. At the foot a link to
  # each connected application, the scope's settings, Workspace settings or Organisation
  # settings, the current entry on every page of them, then the Qory Apiary menu and the
  # control that folds the sidebar to icons. Its head, in the drawer below 768 px, holds the
  # breadcrumb's menus' places where there are any menus (`drawer_place/1`), and the close
  # button.
  attr :place, :atom, required: true
  attr :nav, :atom, required: true
  attr :groups, :list, required: true
  attr :foot, :any, required: true
  attr :settings_page, :boolean, required: true
  attr :pins, :list, required: true
  attr :target, :string, required: true
  attr :counts, :any, required: true
  attr :second, :any, required: true
  attr :instance_path, :string, required: true
  attr :organisation, :any, default: nil
  attr :menus, :map, default: nil
  attr :set_up, :map, default: nil
  attr :set_up_step, :atom, default: nil

  defp sidebar(assigns) do
    assigns = assign(assigns, :version, version())

    ~H"""
    <aside
      id="sidebar"
      aria-label={sidebar_label(@place)}
      class="q-sidebar"
      phx-mounted={JS.ignore_attributes(["role", "aria-modal"])}
    >
      <div class="q-drawer-head">
        <.drawer_place
          :if={@menus && (@menus.organisation_menu? or @menus.workspace_menu?)}
          organisation={@organisation}
          menus={@menus}
        />
        <button
          type="button"
          data-drawer-close
          class="btn btn-ghost btn-square"
          aria-label={gettext("Close menu")}
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>
      </div>

      <div class="q-sidebar-body">
        <%!-- On a workspace's page, the way up to its organisation's overview. --%>
        <.link
          :if={@place == :workspace and @organisation != nil}
          id="nav-up"
          navigate={~p"/#{@organisation}"}
          class="q-nav-item q-nav-up"
          title={@organisation.name}
          phx-mounted={JS.ignore_attributes(["title"])}
        >
          <.icon name="hero-arrow-up" class="q-nav-icon size-[18px]" />
          <span class="q-nav-text">{@organisation.name}</span>
        </.link>

        <.set_up_group :if={@set_up} set_up={@set_up} current={@set_up_step} />

        <nav
          :for={{section, heading, items} <- @groups}
          class="q-nav-group"
          aria-label={group_name(section, heading, items)}
          id={"nav-group-#{section}"}
        >
          <p :if={heading} class="q-nav-heading" aria-hidden="true">{heading}</p>
          <.nav_item
            :for={{entry, path, carried} <- items}
            entry={entry}
            path={path}
            carried={carried}
            current={@nav == entry.key and not Enum.any?(@pins, &(&1.id == @target))}
            counts={@counts}
          />
        </nav>

        <nav
          :if={@pins != []}
          id="nav-group-pinned"
          class="q-nav-group"
          aria-label={gettext("Pinned")}
        >
          <p class="q-nav-heading" aria-hidden="true">{gettext("Pinned")}</p>
          <.link
            :for={pin <- @pins}
            id={"nav-pin-#{pin.id}"}
            navigate={pin.href}
            aria-current={pin.id == @target && "page"}
            class="q-nav-item"
            title={ApiaryWeb.TargetComponents.target_label(pin.system, pin.path, true)}
            phx-mounted={JS.ignore_attributes(["title"])}
          >
            <.icon name="hero-folder" class="q-nav-icon size-[18px]" />
            <span class="q-nav-text q-nav-pin">
              <span :if={pin.shared} class="q-nav-pin-sys"><.external_text text={pin.system} />/</span><.external_text text={
                pin.path
              } />
            </span>
          </.link>
        </nav>
      </div>

      <div class="q-sidebar-foot">
        <%!-- The connected applications, each opened in the page's organisation, in the
             same tab. --%>
        <.link
          :for={application <- applications(@place, @counts)}
          id={"nav-application-#{application.id}"}
          href={ConnectedApplications.link(application, @organisation)}
          title={application.name}
          data-title={application.name}
          class="q-nav-item"
          phx-mounted={JS.ignore_attributes(["title"])}
        >
          <.icon name="hero-window" class="q-nav-icon size-[18px]" />
          <span class="q-nav-text">{application.name}</span>
          <.icon
            name="hero-arrow-top-right-on-square-micro"
            class="q-nav-out ml-auto size-3.5 flex-none text-faint"
          />
        </.link>
        <%!-- The level's settings are current on every page of them; where their sections
             are the second column, the page is the column's entry and this its parent. --%>
        <.nav_item
          :if={@foot}
          entry={elem(@foot, 0)}
          path={elem(@foot, 1)}
          current={@settings_page}
          parent={@second != nil and @second.kind == :settings}
          counts={@counts}
        />
        <div id="brand-foot" class="q-brand-row">
          <.brand_menu version={@version} direction="up" instance_path={@instance_path} />
          <button
            id="sidebar-collapse"
            type="button"
            class="q-collapse tooltip tooltip-right"
            data-sidebar-collapse
            data-tip={gettext("Collapse sidebar")}
            data-label={gettext("Collapse sidebar")}
            data-label-folded={gettext("Expand sidebar")}
            aria-label={gettext("Collapse sidebar")}
            aria-keyshortcuts="["
            phx-mounted={JS.ignore_attributes(["aria-label", "data-tip"])}
          >
            <.icon name="hero-chevron-double-left-micro" class="q-collapse-icon size-4" />
          </button>
        </div>
        <%!-- Beside a name an instance admin set; folded, the menu says it instead. --%>
        <p :if={Apiary.ProductName.powered_by?()} id="powered-by" class="q-brand-powered">
          {gettext("Powered by Qory Apiary")}
        </p>
      </div>
    </aside>
    """
  end

  # The workspace's set-up while it is not finished (`ApiaryWeb.SetUpComponents.workspace_set_up/1`),
  # at the top of its sidebar: "Set up · 3 of 7", then each step of the flow, a link to its
  # page, with a tick once it is done, and the page's step current.
  attr :set_up, :map, required: true
  attr :current, :atom, default: nil

  defp set_up_group(assigns) do
    ~H"""
    <nav id="nav-group-set-up" class="q-nav-group" aria-labelledby="nav-set-up-heading">
      <p id="nav-set-up-heading" class="q-nav-heading">
        {gettext("Set up · %{done} of %{total}", done: @set_up.done, total: @set_up.total)}
      </p>
      <.link
        :for={step <- @set_up.steps}
        id={"nav-set-up-#{step.id}"}
        navigate={step.path}
        aria-current={step.id == @current && "page"}
        class={["q-nav-item q-nav-step", step.done && "is-done"]}
      >
        <span class="q-nav-mark" aria-hidden="true">
          <.icon :if={step.done} name="hero-check-micro" class="size-3" />
        </span>
        <span class="q-nav-text">
          {step.label}<span :if={step.done} class="sr-only">{gettext(", done")}</span>
        </span>
      </.link>
    </nav>
    """
  end

  # The connected applications among the counts, for a workspace's and an organisation's
  # sidebar: a person's has no organisation to open one in.
  defp applications(level, %{applications: applications}) when level != :person, do: applications
  defp applications(_level, _counts), do: []

  # The set-up of the sidebar's workspace among the counts, nil once it is finished.
  defp counts_set_up(%{set_up: %{} = set_up}), do: set_up
  defp counts_set_up(_counts), do: nil

  # The second column (`second_column/6`): from 1024 px a column of the level's sections
  # beside the sidebar, under its heading, which names the level and, beneath it, the
  # place ("Workspace settings", Main) and names the navigation. Below 1024 px the heading
  # is a full-width button under the top bar (`#settings-disclosure`, a disclosure) that
  # opens the same links in place, pushing the page down: not a modal, not sticky. Escape
  # closes it and gives the button the focus back; a choice closes it, and a navigation
  # renders it closed.
  attr :second, :map, required: true
  attr :counts, :any, required: true

  defp second_column(assigns) do
    # Escape, on the button or on a link of the list it opened.
    assigns =
      assign(
        assigns,
        :escape,
        JS.set_attribute({"aria-expanded", "false"}, to: "#settings-disclosure")
        |> JS.focus(to: "#settings-disclosure")
      )

    ~H"""
    <nav id={@second.id} class="q-second" aria-labelledby={"#{@second.id}-heading"}>
      <p class="q-second-heading">
        <span id={"#{@second.id}-heading"} class="q-second-level">{@second.label}</span>
        <span
          :if={@second.place_name}
          id={"#{@second.id}-place"}
          class="q-second-place"
          title={@second.place_name}
        >
          {@second.place_name}
        </span>
      </p>
      <button
        id="settings-disclosure"
        type="button"
        class="q-second-toggle"
        aria-expanded="false"
        aria-controls={"#{@second.id}-list"}
        phx-click={JS.toggle_attribute({"aria-expanded", "true", "false"})}
        phx-keydown={@escape}
        phx-key="Escape"
      >
        <span class="q-second-toggle-text">
          {@second.label}<span :if={@second.place_name} class="q-second-toggle-place"><span aria-hidden="true"> · </span>{@second.place_name}</span>
        </span>
        <.icon name="hero-chevron-down-micro" class="q-second-toggle-i size-4" />
      </button>
      <div id={"#{@second.id}-list"} class="q-second-list">
        <.link
          :for={{entry, path} <- @second.entries}
          id={second_link_id(@second.kind, entry.key)}
          navigate={path}
          aria-current={entry.key == @second.current && @second.aria_current}
          class="q-second-link"
          phx-keydown={@escape}
          phx-key="Escape"
        >
          <span class="q-second-text">{entry.label}</span>
          <span :if={count = second_count(@counts, entry)} class="q-second-n">
            {Format.number(count)}
          </span>
        </.link>
      </div>
    </nav>
    """
  end

  defp second_count(%{} = counts, %Entry{count: key}) when is_atom(key) and not is_nil(key) do
    case Map.get(counts, key) do
      n when is_integer(n) -> n
      _none -> nil
    end
  end

  defp second_count(_counts, _entry), do: nil

  attr :entry, :any, required: true
  attr :path, :string, required: true
  attr :current, :boolean, required: true

  attr :parent, :boolean,
    default: false,
    doc:
      "current as the page's parent, not the page itself: `aria-current=\"true\"`, drawn lighter in the drawer"

  attr :counts, :any, required: true

  attr :carried, :string,
    default: nil,
    doc: "the entry's name where it carries a narrowing, its tooltip and accessible name"

  defp nav_item(assigns) do
    ~H"""
    <.link
      id={"nav-#{@entry.key}"}
      navigate={@path}
      aria-current={@current && if(@parent, do: "true", else: "page")}
      aria-label={@carried}
      title={@carried}
      data-title={@carried}
      class={["q-nav-item", @current && @parent && "q-nav-parent"]}
      phx-mounted={JS.ignore_attributes(["title"])}
    >
      <.icon name={@entry.icon} class="q-nav-icon size-[18px]" />
      <span class="q-nav-text">{@entry.label}</span>
      <span
        :if={@entry.key == :runs && alive_count(@counts) > 0}
        id="nav-runs-alive"
        class="q-nav-count text-info-soft-content"
        title={alive_title(alive_count(@counts))}
      >
        <span class="q-dot q-ripple !size-1.5" aria-hidden="true"></span>
        {Format.number(alive_count(@counts))}
      </span>
      <span
        :if={@entry.key == :policy && policy_mode(@counts)}
        id="nav-policy-mode"
        class="q-nav-count"
        title={policy_mode_title(@counts)}
      >
        {policy_mode(@counts)}
      </span>
      <span
        :if={count = nav_count(@counts, @entry)}
        class="q-nav-count"
        title={nav_count_title(@entry, count)}
      >
        {Format.number(count)}
      </span>
    </.link>
    """
  end

  @doc """
  The product's menu, on the brand: the mark and the product's name on this instance
  (`Apiary.ProductName.button_name/0`: the name an instance admin set, else the
  edition's), cut
  with an ellipsis where it is too long for the sidebar and whole on hover, opening upward
  from the sidebar's foot and downward from the bar when there is no sidebar. It holds
  what is about the product itself, not about the person: first, for whoever may open a
  section of the Instance level (`instance_path`, its first), the instance's settings,
  Instance settings, and a rule; then the docs this instance serves, its changelog with
  the running version (`version`, none when nil) faint at the right, and the source.
  Folded, the sidebar shows the mark alone, still the menu's button.

  Its last line, beside a name set, is "Powered by Qory Apiary"
  (`Apiary.ProductName.powered_by?/0`), plain text: always on the bar, and in the sidebar
  only while it is folded, since the sidebar's foot says it under the menu's row
  otherwise.
  """
  attr :version, :any, required: true
  attr :direction, :string, required: true, values: ~w(up down)
  attr :instance_path, :string, default: nil

  def brand_menu(assigns) do
    assigns =
      assigns
      |> assign(:product, Apiary.ProductName.button_name())
      |> assign(:powered_by, Apiary.ProductName.powered_by?())

    ~H"""
    <QoryUI.Frame.brand_menu name={@product} direction={@direction}>
      <:item
        :if={@instance_path}
        id="brand-menu-instance"
        href={@instance_path}
        icon="hero-server-stack"
      >
        {gettext("Instance settings")}
      </:item>
      <:item :if={@instance_path} separator />
      <:item id="brand-menu-docs" href={~p"/docs"} icon="hero-book-open">{gettext("Docs")}</:item>
      <%!-- Every tree of the documentation has the release notes. --%>
      <:item id="brand-menu-changelog" href={~p"/docs/changelog.html"} icon="hero-list-bullet">
        {gettext("Changelog")}
        <span
          :if={@version}
          id="brand-version"
          class="q-brand-version"
          title={gettext("Version %{version}", version: @version)}
        >
          {@version}
        </span>
      </:item>
      <:item separator />
      <:item
        id="brand-menu-source"
        href="https://github.com/qoryai/apiary"
        icon="hero-code-bracket-micro"
        external
      >
        {gettext("Source on GitHub")}
      </:item>
      <:item :if={@powered_by} separator class="q-brand-powered-item" />
      <:item :if={@powered_by} id="brand-menu-powered" class="q-brand-powered-item">
        <span class="q-brand-powered-text">{gettext("Powered by Qory Apiary")}</span>
      </:item>
    </QoryUI.Frame.brand_menu>
    """
  end

  defp sidebar_label(:workspace), do: gettext("Workspace")
  defp sidebar_label(:organisation), do: gettext("Organisation")
  defp sidebar_label(_person), do: gettext("Your account")

  # The pinned targets, each with the path of its page.
  defp pins(%{pins: pins}, organisation, workspace) when is_list(pins) do
    for pin <- Enum.take(pins, @pins) do
      Map.put(
        pin,
        :href,
        ApiaryWeb.TargetComponents.target_path(organisation, workspace, pin, [])
      )
    end
  end

  defp pins(_counts, _organisation, _workspace), do: []

  # The running version, from the application's spec. Nil before the spec exists
  # (a clean compile), and then the brand menu's Changelog line shows none.
  defp version do
    case Application.spec(:apiary, :vsn) do
      nil -> nil
      vsn -> List.to_string(vsn)
    end
  end

  defp nav_text(msgid), do: Gettext.gettext(ApiaryWeb.Gettext, msgid)

  # Every group of the sidebar, in order, with its heading translated: the core's, the
  # edition's (translated by the edition), then any other section an edition's entry
  # names, without a heading.
  defp sections(entries) do
    core = for {section, heading} <- @sections, do: {section, heading && nav_text(heading)}
    named = core ++ ApiaryWeb.Edition.nav_sections()
    known = Keyword.keys(named) ++ [:settings, :foot, nil]

    others =
      for %Entry{section: section} <- entries,
          section not in known,
          uniq: true,
          do: {section, nil}

    named ++ others
  end

  # The entries of the page's scope the reader may open, by group, with where each leads.
  # A feature that is off or hidden is absent, not disabled: no entry, greyed or otherwise,
  # and so nothing beside it either (Policy's mode word goes with Policy). A group left
  # empty goes too. Without a workspace, for a member added to none yet, a workspace's entries are not
  # there.
  # On a list narrowed to a target (`carry`), Runs and Network access lead to the lists
  # narrowed to it, and say so in their names (`{entry, path, label}`); every other entry
  # leads plainly, its label nil.
  defp nav_groups(scope, place, counts, entries, carry) do
    for {section, heading} <- sections(entries),
        shown =
          for(
            %Entry{section: ^section, place: ^place} = entry <- entries,
            shown?(entry, scope, counts),
            do: carried(entry, entry_path(entry, scope), carry)
          ),
        shown != [],
        do: {section, heading, shown}
  end

  defp carried(%Entry{key: key} = entry, path, %{} = carry) when key in [:runs, :network],
    do: {entry, carried_path(path, carry), carried_label(key, narrowed_name(carry))}

  defp carried(entry, path, _carry), do: {entry, path, nil}

  # A group's navigation is named by its heading; the first group, which has none, is
  # Main, and any other group without a heading takes its first entry's name, so no two
  # navigations of the sidebar share a name.
  defp group_name(_section, heading, _items) when is_binary(heading), do: heading
  defp group_name(:home, nil, _items), do: gettext("Main")
  defp group_name(_section, nil, [{entry, _path, _label} | _]), do: entry.label

  # Settings at the sidebar's foot: the scope's.
  defp foot(scope, place, entries) do
    Enum.find_value(entries, fn
      %Entry{section: :foot, place: ^place} = entry ->
        shown?(entry, scope, nil) && {entry, entry_path(entry, scope)}

      _entry ->
        nil
    end)
  end

  defp entry_path(entry, scope),
    do: Entry.path(entry, scope_field(scope, :organisation), scope_field(scope, :workspace))

  defp shown?(%Entry{place: :person} = entry, scope, counts),
    do: is_nil(entry.filter) or entry.filter.(scope, counts)

  defp shown?(%Entry{place: :workspace}, %{workspace: nil}, _counts), do: false
  defp shown?(%Entry{}, %{organisation: nil}, _counts), do: false

  defp shown?(%Entry{} = entry, scope, counts) do
    (is_nil(entry.filter) or entry.filter.(scope, counts)) and
      nav_open?(scope, entry.action, subject(entry, scope))
  end

  # What an entry's action is asked of: the organisation, for an entry of the
  # organisation's; else the workspace where there is one, else the organisation.
  defp subject(%Entry{place: :organisation}, scope), do: scope.organisation
  defp subject(%Entry{}, scope), do: scope.workspace || scope.organisation

  @doc """
  workspace_landing/1 is where a link to the scope's workspace leads, asked with the
  scope of that workspace. With the `factory` feature, while its set-up is not finished
  (`ApiaryWeb.SetUpComponents.set_up_path/1`), the overview, which lists the set-up's
  steps. Else the first page its sidebar shows the reader there, in the sidebar's order
  (`nav_entries/1`, which an edition adds to), Settings at its foot last. That is the
  overview wherever the reader may open it; where they may not, as where the record is
  off or hidden from them, the next page they may. The overview still where the sidebar
  shows them none.
  """
  @spec workspace_landing(Apiary.Accounts.Scope.t()) :: String.t()
  def workspace_landing(%{organisation: organisation, workspace: %{} = workspace} = scope) do
    if ApiaryWeb.SetUpComponents.set_up_path(scope),
      do: ~p"/#{organisation}/#{workspace}",
      else: first_page(scope, organisation, workspace)
  end

  defp first_page(scope, organisation, workspace) do
    entries = nav_entries(scope)

    first =
      case nav_groups(scope, :workspace, nil, entries, nil) do
        [{_section, _heading, [{_entry, path, _label} | _]} | _] -> path
        [] -> with {_entry, path} <- foot(scope, :workspace, entries), do: path
      end

    first || ~p"/#{organisation}/#{workspace}"
  end

  @doc """
  switch_target/3 is where a menu's link to a workspace leads once followed, asked
  with the scope of that workspace: where the reader may open the workspace's navigation
  entry named `key` there, its feature shown to them there too, `page` when given, the
  path of the reader's page as it is there (`ApiaryWeb.SwitchController`), else the
  entry's page; else the workspace's overview. An entry of an organisation's pages is no workspace's, and
  leads to the overview.
  """
  @spec switch_target(Apiary.Accounts.Scope.t(), String.t(), String.t() | nil) :: String.t()
  def switch_target(scope, key, page \\ nil) do
    found =
      Enum.find(open_entries(scope), fn {entry, _path} ->
        entry.place == :workspace and Atom.to_string(entry.key) == key
      end)

    case found do
      {_entry, path} -> page || path
      nil -> ~p"/#{scope.organisation}/#{scope.workspace}"
    end
  end

  @doc """
  switch_workspace_path/3 is the link of the breadcrumb's menus to `workspace` of
  `organisation`, from a page whose navigation entry is `nav`:
  `GET /:org/:workspace/switch/:section` (`ApiaryWeb.SwitchController`), which lands on
  the reader's page there, given as `?page=` the path after the page's
  `/:org/:workspace`, which the menu adds when it opens; else on the section, else the
  overview. A link from an organisation's page, with no `page`, lands on the overview.
  Without a workspace, for an organisation the person reaches none of, the organisation's
  path, which says so.
  """
  @spec switch_workspace_path(atom | nil, struct, struct | nil) :: String.t()
  def switch_workspace_path(_nav, organisation, nil), do: ~p"/#{organisation}"

  def switch_workspace_path(nav, organisation, workspace),
    do: ~p"/#{organisation}/#{workspace}/switch/#{switch_section(nav)}"

  @doc """
  switch_organisation_path/2 is the organisation menu's link to `organisation`, from a
  page whose navigation entry is `nav`: `GET /:org/-/switch/:section`, which lands in the
  workspace the person last used there (`Apiary.Organisations.resolve_scope/4`), at the
  page as `switch_workspace_path/3`'s link does, `?page=` too; in the organisation's
  path where they reach no workspace.
  """
  @spec switch_organisation_path(atom | nil, struct) :: String.t()
  def switch_organisation_path(nav, organisation),
    do: ~p"/#{organisation}/-/switch/#{switch_section(nav)}"

  defp switch_section(nil), do: :overview
  defp switch_section(nav), do: nav

  defp nav_open?(_scope, nil, _subject), do: true
  defp nav_open?(scope, action, subject), do: Access.can?(scope, action, subject)

  # One place to switch to per workspace each membership reaches, and one for a
  # membership that reaches none yet: `{membership, workspace or nil}`.
  defp places(memberships) do
    for membership <- memberships,
        workspace <- if(membership.workspaces == [], do: [nil], else: membership.workspaces),
        do: {membership, workspace}
  end

  defp nav_count(%{} = counts, %Entry{count: key}) when is_atom(key) and not is_nil(key),
    do: Map.get(counts, key)

  defp nav_count(_counts, _entry), do: nil

  # What a count beside an entry counts, where the number alone does not say: the work
  # items that wait for the reader.
  defp nav_count_title(%Entry{key: :work_items}, count),
    do:
      ngettext("Work items: %{number} waits for you", "Work items: %{number} wait for you", count,
        number: Format.number(count)
      )

  defp nav_count_title(_entry, _count), do: nil

  # The mode in force is a word, not a colour: observe is not a fault. Absent while the
  # workspace has no policy version yet.
  defp policy_mode(%{mode: mode}) when mode in ["observe", "enforce"], do: mode
  defp policy_mode(_counts), do: nil

  defp own_modes(%{own_modes: modes}) when is_list(modes), do: modes
  defp own_modes(_counts), do: []

  # The tag never claims what every run is under: it names the default and how many differ.
  defp policy_mode_title(counts) do
    lead = gettext("The workspace's default mode is %{mode}.", mode: policy_mode(counts))

    lead <> " " <> own_modes_sentence(own_modes(counts))
  end

  defp own_modes_sentence([]), do: gettext("Every target follows it.")
  defp own_modes_sentence(["observe"]), do: gettext("1 target overrides it with observe.")
  defp own_modes_sentence(["enforce"]), do: gettext("1 target overrides it with enforce.")

  defp own_modes_sentence(modes),
    do:
      ngettext(
        "%{number} target overrides it.",
        "%{number} targets override it.",
        length(modes),
        number: Format.number(length(modes))
      )

  defp alive_count(%{alive: n}) when is_integer(n), do: n
  defp alive_count(_counts), do: 0

  defp alive_title(n),
    do:
      ngettext("%{number} run alive now", "%{number} runs alive now", n, number: Format.number(n))

  # A translated sentence with its accented words between asterisks, so the sentence stays
  # whole in the catalogue: "With Qory *you don't have to*." Every part is escaped.
  defp accented(text) do
    ~r/\*[^*]+\*/
    |> Regex.split(text, include_captures: true, trim: true)
    |> Enum.map(fn
      "*" <> _ = part ->
        words =
          part |> String.trim("*") |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

        {:safe, [~s(<span class="text-accent">), words, "</span>"]}

      part ->
        part
    end)
  end

  defp scope_field(nil, _field), do: nil
  defp scope_field(scope, field), do: Map.get(scope, field)

  @doc """
  The split view for log-in, registration, confirmation, invitation and the
  welcome page: a brand panel from 1024 px (a header strip below), and a
  352 px form column with no card around it. Both name the product as this instance
  does (`Apiary.ProductName.name/0`), and under the form, beside a name an instance admin
  set, it says "Powered by Qory Apiary" (`Apiary.ProductName.powered_by?/0`).

      <Layouts.auth flash={@flash}>
        ...
      </Layouts.auth>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_scope, :map, default: nil
  slot :inner_block, required: true

  def auth(assigns) do
    assigns = assign(assigns, :product, Apiary.ProductName.name())

    ~H"""
    <a
      href="#main"
      class="btn btn-sm sr-only focus:not-sr-only focus:fixed focus:left-3 focus:top-3 focus:z-[70]"
    >
      {gettext("Skip to content")}
    </a>

    <div class="grid min-h-dvh lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]">
      <aside
        aria-label={@product}
        class="relative hidden flex-col justify-between gap-8 overflow-hidden border-r border-line bg-base-200 p-8 lg:flex lg:p-10"
      >
        <svg
          class="absolute inset-0 size-full text-base-content opacity-[0.2] [mask-image:radial-gradient(130%_100%_at_0%_100%,#000_10%,transparent_75%)]"
          aria-hidden="true"
        >
          <defs>
            <pattern id="comb" width="24.25" height="42" patternUnits="userSpaceOnUse">
              <path
                d="M12.125 0 24.25 7v14l-12.125 7L0 21V7ZM12.125 28v14"
                fill="none"
                stroke="currentColor"
                stroke-width="1"
              />
            </pattern>
          </defs>
          <rect width="100%" height="100%" fill="url(#comb)" />
        </svg>
        <div class="relative"><.brand size="lg" name={@product} /></div>
        <div class="relative flex min-h-0 flex-1 items-center justify-center py-2">
          <img
            src={~p"/images/qbee-agent.png"}
            alt=""
            width="960"
            height="960"
            class="h-auto w-full max-w-[min(440px,42vh)] select-none drop-shadow-[0_24px_48px_rgba(0,0,0,0.35)]"
            draggable="false"
          />
        </div>
        <div class="relative grid gap-3.5">
          <p class="max-w-[30ch] text-balance text-[26px]/8 font-semibold tracking-[-0.025em]">
            {accented(gettext("Can you trust your agents? With Qory *you don't have to*."))}
          </p>
          <%!-- Before sign-in there is no organisation: the instance's features decide. --%>
          <p :if={Apiary.Features.on?(:security)} class="max-w-[46ch] text-[13px]/5 text-muted">
            {gettext(
              "Every run of a connected machine reports to %{name}: its session, terminal and every connection, with the decision and rule behind it. Open source, so you can check all of that.",
              name: @product
            )}
          </p>
          <p :if={!Apiary.Features.on?(:security)} class="max-w-[46ch] text-[13px]/5 text-muted">
            {gettext(
              "Every session leaves a full record: what it ran, what it printed and where it reached out to. Open source, so you can check all of that."
            )}
          </p>
        </div>
      </aside>

      <div class="relative flex min-h-dvh min-w-0 flex-col bg-base-100">
        <header class="flex h-14 flex-none items-center justify-between border-b border-line px-4 lg:absolute lg:right-5 lg:top-5 lg:h-auto lg:border-0 lg:px-0">
          <.brand class="lg:hidden" name={@product} />
          <.theme_menu />
        </header>
        <main
          id="main"
          tabindex="-1"
          class="flex flex-1 items-start justify-center px-4 pb-12 pt-10 outline-none lg:items-center lg:px-6 lg:py-16"
        >
          <div class="grid w-full max-w-[352px] gap-4">
            {render_slot(@inner_block)}
            <p
              :if={Apiary.ProductName.powered_by?()}
              id="powered-by"
              class="text-[12px]/4 text-faint"
            >
              {gettext("Powered by Qory Apiary")}
            </p>
          </div>
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  The frame of the set-up's pages a person reads signed out: the set-up link, the
  sign-up and an invitation's page. A header strip with the product's mark and name
  (`Apiary.ProductName.name/0`) and the theme menu, then the page, which is the set-up
  frame (`ApiaryWeb.SetUpComponents.frame/1`), and, beside a name an instance admin set,
  "Powered by Qory Apiary" (`Apiary.ProductName.powered_by?/0`) under it.

      <Layouts.set_up flash={@flash}>
        <SetUpComponents.frame steps={@steps}>...</SetUpComponents.frame>
      </Layouts.set_up>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_scope, :map, default: nil
  slot :inner_block, required: true

  def set_up(assigns) do
    assigns = assign(assigns, :product, Apiary.ProductName.name())

    ~H"""
    <a
      href="#main"
      class="btn btn-sm sr-only focus:not-sr-only focus:fixed focus:left-3 focus:top-3 focus:z-[70]"
    >
      {gettext("Skip to content")}
    </a>

    <div class="flex min-h-dvh min-w-0 flex-col bg-base-100">
      <header class="flex h-12 flex-none items-center justify-between border-b border-line px-4">
        <.brand name={@product} />
        <.theme_menu tooltip="tooltip-bottom" />
      </header>
      <main id="main" tabindex="-1" class="min-w-0 flex-1 outline-none">
        <div class="q-page q-page-list">
          <div class="grid grid-cols-[minmax(0,1fr)] gap-6">
            {render_slot(@inner_block)}
            <p
              :if={Apiary.ProductName.powered_by?()}
              id="powered-by"
              class="text-[12px]/4 text-faint"
            >
              {gettext("Powered by Qory Apiary")}
            </p>
          </div>
        </div>
      </main>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  The display heading of an auth page with its one-line description.
  """
  slot :inner_block, required: true
  slot :subtitle

  def auth_heading(assigns) do
    ~H"""
    <div class="grid gap-1.5">
      <h1 class="text-2xl/8 font-semibold tracking-[-0.025em] sm:text-3xl/9">
        {render_slot(@inner_block)}
      </h1>
      <p :if={@subtitle != []} class="text-sm/5 text-muted">{render_slot(@subtitle)}</p>
    </div>
    """
  end
end
