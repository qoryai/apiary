defmodule ApiaryWeb.ModelProviderKeysTest do
  # Organisation settings › Model provider keys (`ApiaryWeb.ProviderLive.Index`): one row
  # per key with its provider, its workspaces and its state; New model provider key with
  # Workspaces, also with one workspace; Remove with its confirmation in the row;
  # the paths of the provider's page and of Add key, which are gone, open the list.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures

  alias Apiary.{Connections, ModelChoicesFixtures, Repo}
  alias Apiary.Connections.Connection
  alias Apiary.ModelChoices.ModelChoice
  alias Apiary.Secrets.{Secret, Value}

  @moduletag needs: [:factory, :secrets]

  # A stub of `Apiary.Edition` where admins reach only the workspaces the test names
  # (`Apiary.EditionStubs.MembersReachNamed.put/1`); owners reach every workspace.
  defmodule AdminsReachNamed do
    alias Apiary.EditionStubs.MembersReachNamed

    defdelegate limits, to: MembersReachNamed
    def every_workspace_levels, do: [:owner]
    defdelegate reached_workspaces(query, scope), to: MembersReachNamed
    defdelegate reaches_workspace?(scope, workspace_id, opts), to: MembersReachNamed
  end

  @key "sk-ant-keys-page-0123456789abcdef"
  # The identity line of a key with the value @key: the name of a key without a label.
  @line "Claude subscription token · …cdef"

  setup :register_and_log_in_user

  defp list_path(scope), do: ~p"/#{scope.organisation}/settings/model-providers"
  defp new_path(scope), do: ~p"/#{scope.organisation}/settings/model-providers/new"

  defp edit_path(scope, provider, row_id),
    do: "#{list_path(scope)}/#{provider.public_id}/keys/#{row_id}/edit"

  defp add!(scope, reach) do
    {:ok, provider, value_id} =
      Connections.add_key(
        scope,
        Map.merge(%{"provider" => "claude-subscription", "value" => @key}, reach)
      )

    {provider, row(provider, value_id)}
  end

  defp every, do: %{"applies_to" => "all"}

  defp only(workspaces),
    do: %{"applies_to" => "selected", "workspace_ids" => Enum.map(workspaces, & &1.id)}

  defp row(provider, value_id),
    do: Repo.get_by!(Value, secret_id: provider.secret_id, value_id: value_id).id

  defp member_conn(scope, level) do
    %{user: user} = member_fixture(scope, level)
    log_in_user(build_conn(), user)
  end

  # The text of the element `selector` selects, its whitespace collapsed.
  defp text(lv, selector) do
    lv
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  # Whether the page `html` of Edit key, of a provider with Use up to, has New value,
  # Workspaces (`workspaces`, its marker), Resets, Pause for and Use up to in that order.
  defp in_order?(html, workspaces) do
    markers = [
      ~s{id="key-value-},
      workspaces,
      ~s{id="key_reset_day-resets"},
      ~s{id="key_pause_number-pause"},
      ~s{id="key_use_up_to-use-up-to"}
    ]

    positions =
      for marker <- markers do
        {index, _length} = :binary.match(html, marker)
        index
      end

    positions == Enum.sort(positions)
  end

  # Northwind's case: a key for every workspace and a key for Checkout, the scope's
  # workspace; Storefront beside it.
  defp northwind(scope) do
    storefront = workspace_fixture(scope.organisation, "Storefront")
    {every, first} = add!(scope, every())
    {checkout, second} = add!(scope, only([scope.workspace]))
    %{storefront: storefront, every: every, checkout: checkout, first: first, second: second}
  end

  describe "the list" do
    test "has one row per key: Key, Provider, Workspaces, State, Edit and Remove", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, lv, html} = live(conn, list_path(scope))

      assert has_element?(lv, "h1", "Model provider keys")
      assert page_title(lv) =~ "Model provider keys · Organisation settings"
      assert has_element?(lv, "#settings-tab-model_providers", "Model provider keys")

      assert has_element?(
               lv,
               ~s{a#new-model-provider[href="#{new_path(scope)}"]},
               "New model provider key"
             )

      assert text(lv, "#key-#{nw.first}-name") == @line
      refute has_element?(lv, "#key-#{nw.first}-identity")
      # No value ID shows: the rows' ids, which have a row id after "key-", are not text.
      refute text(lv, "#providers") =~ ~r/\bkey-\d+\b/
      assert text(lv, "#key-#{nw.first}-provider") == "Claude subscription token"
      assert text(lv, "#key-#{nw.first}-workspaces") == "Every workspace"
      assert text(lv, "#key-#{nw.first}-state") == "Available"
      assert text(lv, "#key-#{nw.second}-name") == @line
      assert text(lv, "#key-#{nw.second}-workspaces") == scope.workspace.name

      edit =
        "#{list_path(scope)}/#{nw.checkout.public_id}/keys/#{nw.second}/edit"

      assert has_element?(lv, ~s{a#key-#{nw.second}-name[href="#{edit}"]})
      assert has_element?(lv, ~s{a#key-#{nw.second}-edit[href="#{edit}"]}, "Edit")
      assert has_element?(lv, "button#key-#{nw.second}-remove", "Remove")

      # The rows in the order the keys were added.
      assert Regex.scan(~r/id="key-([0-9a-f-]{36})"/, html, capture: :all_but_first) ==
               [[nw.first], [nw.second]]

      refute html =~ @key
    end

    test "where the table is narrow, a row has the key and its state, then the provider and the workspaces",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, lv, _html} = live(conn, list_path(scope))

      row = "#key-#{nw.second}"
      assert has_element?(lv, "#{row} .q-to-sm #{row}-narrow-state", "Available")

      assert has_element?(
               lv,
               "#{row} div.q-to-sm",
               "Claude subscription token · #{scope.workspace.name}"
             )

      assert has_element?(lv, "#{row} .q-to-sm #{row}-narrow-edit", "Edit")
      assert has_element?(lv, "#{row} .q-to-sm #{row}-narrow-remove", "Remove")

      for column <- ~w(provider workspaces state) do
        assert has_element?(lv, "#{row} td.q-from-sm ##{"key-#{nw.second}"}-#{column}")
      end
    end

    test "where the table is narrow, a key with a name has its provider once, in its identity line",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)
      Repo.update_all(from(v in Value, where: v.id == ^nw.first), set: [label: "Night runs"])

      {:ok, lv, _html} = live(conn, list_path(scope))

      assert text(lv, "#key-#{nw.first}-identity") == @line
      assert text(lv, "#key-#{nw.first}-narrow-line") == "Every workspace"

      assert text(lv, "#key-#{nw.second}-narrow-line") ==
               "Claude subscription token · #{scope.workspace.name}"
    end

    test "shows up to three workspaces, then the first two and how many more", ctx do
      %{conn: conn, scope: scope} = ctx

      [b, c, d, e] =
        for name <- ~w(Billing Catalog Docs Events),
            do: workspace_fixture(scope.organisation, name)

      {_three, three} = add!(scope, only([scope.workspace, b, c]))
      {five_provider, five} = add!(scope, only([scope.workspace, b, c, d, e]))

      {:ok, lv, _html} = live(conn, list_path(scope))

      names = Enum.sort_by([scope.workspace.name, "Billing", "Catalog"], &String.downcase/1)
      assert text(lv, "#key-#{three}-workspaces") == Enum.join(names, ", ")

      [first, second | _] =
        Enum.sort_by([scope.workspace.name | ~w(Billing Catalog Docs Events)], &String.downcase/1)

      assert text(lv, "#key-#{five}-workspaces") == "#{first}, #{second} and 3 more"

      # Edit key ticks the same workspaces.
      {:ok, edit, _html} = live(conn, edit_path(scope, five_provider, five))

      for id <- Connections.workspace_ids_of(five_provider),
          do: assert(has_element?(edit, "#key-workspace-#{id}[checked]"))
    end

    test "with none, shows how to start", %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, list_path(scope))

      assert has_element?(lv, "h2, h3, p", "No model provider key yet")
      assert has_element?(lv, "#providers-none", "Add a model provider key, so agents can run.")
    end

    test "a member reads the keys without New, Edit and Remove", ctx do
      %{scope: scope} = ctx
      nw = northwind(scope)
      conn = member_conn(scope, :member)

      {:ok, lv, _html} = live(conn, list_path(scope))

      assert text(lv, "#key-#{nw.first}-name") == @line
      refute has_element?(lv, "#new-model-provider")
      refute has_element?(lv, "#key-#{nw.first}-edit")
      refute has_element?(lv, "#key-#{nw.first}-remove")
      assert has_element?(lv, "#providers-who", "Only owners and admins add model provider keys.")
      assert_raise ApiaryWeb.NotFound, fn -> live(conn, new_path(scope)) end
    end

    test "a member's create and remove_key events, sent by hand, change nothing", ctx do
      %{scope: scope} = ctx
      nw = northwind(scope)
      {:ok, lv, _html} = live(member_conn(scope, :member), list_path(scope))

      render_hook(lv, "create", %{
        "provider" => %{"provider" => "claude-subscription", "key" => @key, "reach" => "all"}
      })

      render_hook(lv, "remove_key", %{"id" => nw.first})

      assert {:ok, [_, _]} = Connections.list_providers(scope)
      assert Repo.get_by(Value, id: nw.first)

      assert Repo.aggregate(from(v in Value, where: v.secret_id == ^nw.every.secret_id), :count) ==
               1
    end

    test "the paths of a provider's page and of its Add key open the list", ctx do
      %{conn: conn, scope: scope} = ctx
      {provider, _row} = add!(scope, every())
      list = list_path(scope)

      for path <- ["#{list}/#{provider.public_id}", "#{list}/#{provider.public_id}/keys/new"] do
        assert {:error, {:live_redirect, %{to: ^list}}} = live(conn, path)
      end
    end
  end

  describe "New model provider key" do
    test "with one workspace, has Workspaces with that workspace ticked, and adds the key for it",
         ctx do
      %{conn: conn, scope: scope} = ctx
      {:ok, lv, _html} = live(conn, new_path(scope))

      assert has_element?(lv, "h1", "New model provider key")
      assert has_element?(lv, "#new-provider-form")
      assert has_element?(lv, "fieldset#new-provider-workspaces")
      assert has_element?(lv, "#new-provider-reach-selected[checked]")
      assert has_element?(lv, "#new-provider-workspace-#{scope.workspace.id}[checked]")
      assert render(lv) =~ "About model provider keys"

      for id <- ~w(reset_day pause_number),
          do: assert(has_element?(lv, "#provider_#{id}"))

      {:ok, list, _html} =
        lv
        |> form("#new-provider-form",
          provider: %{
            provider: "claude-subscription",
            key: @key,
            pause_number: "2",
            pause_unit: "hours"
          }
        )
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert render(list) =~ "#{@line} is added."

      assert {:ok, [provider]} = Connections.list_providers(scope)
      assert Connections.workspace_ids_of(provider) == [scope.workspace.id]
      assert Repo.get!(Secret, provider.secret_id).workspace_id == scope.workspace.id
      assert Apiary.ModelKeys.setting(row(provider, "key-1")).pause_seconds == 7200
    end

    test "with several workspaces, has Workspaces, this workspace ticked", ctx do
      %{conn: conn, scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")
      {:ok, lv, _html} = live(conn, new_path(scope))

      assert has_element?(lv, "#new-provider-workspaces legend", "Workspaces")

      assert has_element?(
               lv,
               "#new-provider-workspaces label",
               "Every workspace in #{scope.organisation.name}"
             )

      assert has_element?(lv, "#new-provider-reach-selected[checked]")
      assert has_element?(lv, "#new-provider-workspaces label", "Only these workspaces")
      assert has_element?(lv, "#new-provider-workspace-#{scope.workspace.id}[checked]")
      assert has_element?(lv, "#new-provider-workspace-#{storefront.id}")
      refute has_element?(lv, "#new-provider-workspace-#{storefront.id}[checked]")
    end

    test "an admin who does not reach every workspace ticks the workspaces they reach", ctx do
      %{scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")
      billing = workspace_fixture(scope.organisation, "Billing")

      :ok = Apiary.Edition.put_test_stub(AdminsReachNamed)
      Apiary.EditionStubs.MembersReachNamed.put([scope.workspace.id, billing.id])
      conn = member_conn(scope, :admin)

      {:ok, lv, _html} = live(conn, new_path(scope))

      assert text(lv, "#new-provider-workspaces") ==
               Enum.join(["Workspaces" | Enum.sort(["Billing", scope.workspace.name])], " ")

      refute has_element?(lv, "#new-provider-workspaces input[type=radio]")
      refute has_element?(lv, "#new-provider-workspace-#{storefront.id}")

      # Also after every workspace was chosen, as by an owner who is an admin since.
      lv
      |> element("#new-provider-form")
      |> render_change(%{"provider" => %{"provider" => "claude-subscription", "reach" => "all"}})

      assert has_element?(lv, "#new-provider-workspace-#{billing.id}")

      # With none ticked, the save says so, and the field stays.
      lv
      |> form("#new-provider-form",
        provider: %{provider: "claude-subscription", key: @key, workspace_ids: []}
      )
      |> render_submit()

      assert has_element?(lv, "#new-provider-workspaces-error", "Choose at least one workspace.")

      {:ok, _list, _html} =
        lv
        |> form("#new-provider-form",
          provider: %{provider: "claude-subscription", key: @key, workspace_ids: [billing.id]}
        )
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert {:ok, [provider]} = Connections.list_providers(scope)
      assert Connections.workspace_ids_of(provider) == [billing.id]
    end

    # A browser sends the workspaces a person has not touched as `_unused_workspace_ids`, a
    # list: the change of provider is read all the same.
    test "a change of provider with Workspaces untouched shows that provider", ctx do
      %{conn: conn, scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")
      {:ok, lv, _html} = live(conn, new_path(scope))

      lv
      |> element("#new-provider-form")
      |> render_change(%{
        "_target" => ["provider", "provider"],
        "provider" => %{
          "provider" => "claude-subscription",
          "reach" => "selected",
          "workspace_ids" => ["", scope.workspace.id],
          "_unused_workspace_ids" => ["", storefront.id]
        }
      })

      assert has_element?(lv, "#new-provider-get-key-command", "claude setup-token")
    end

    test "adds a key for the workspaces ticked, or for every workspace", ctx do
      %{conn: conn, scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")
      {:ok, lv, _html} = live(conn, new_path(scope))

      lv
      |> form("#new-provider-form",
        provider: %{
          provider: "claude-subscription",
          key: @key,
          reach: "selected",
          workspace_ids: [scope.workspace.id, storefront.id]
        }
      )
      |> render_submit()

      assert {:ok, [both]} = Connections.list_providers(scope)

      assert Enum.sort(Connections.workspace_ids_of(both)) ==
               Enum.sort([scope.workspace.id, storefront.id])

      {:ok, lv, _html} = live(conn, new_path(scope))

      {:ok, list, _html} =
        lv
        |> form("#new-provider-form",
          provider: %{provider: "claude-subscription", key: @key, reach: "all"}
        )
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert render(list) =~ "#{@line} is added."
      {:ok, providers} = Connections.list_providers(scope)
      assert Enum.any?(providers, &(&1.applies_to == "all"))
    end

    test "a Key of only whitespace and Resets half set show both errors, and add nothing",
         ctx do
      %{conn: conn, scope: scope} = ctx
      {:ok, lv, _html} = live(conn, new_path(scope))

      lv
      |> form("#new-provider-form",
        provider: %{provider: "claude-subscription", key: "  ", reset_time: "09:00"}
      )
      |> render_submit()

      assert has_element?(lv, "#provider_reset_day-resets-error")
      assert has_element?(lv, "#new-provider-key-1-error", "can't be blank")
      assert {:ok, []} = Connections.list_providers(scope)
    end

    test "Only these workspaces with none ticked shows Choose at least one workspace, and adds nothing",
         ctx do
      %{conn: conn, scope: scope} = ctx
      workspace_fixture(scope.organisation, "Storefront")
      {:ok, lv, _html} = live(conn, new_path(scope))

      lv
      |> form("#new-provider-form",
        provider: %{
          provider: "claude-subscription",
          key: @key,
          reach: "selected",
          workspace_ids: []
        }
      )
      |> render_submit()

      assert has_element?(lv, "#new-provider-workspaces-error", "Choose at least one workspace.")
      assert {:ok, []} = Connections.list_providers(scope)
    end

    test "a key added to Northwind's case goes to the provider for every workspace as key-3",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)
      {:ok, lv, _html} = live(conn, new_path(scope))

      {:ok, lv, _html} =
        lv
        |> form("#new-provider-form",
          provider: %{provider: "claude-subscription", key: @key, reach: "all"}
        )
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert render(lv) =~ "#{@line} is added."
      third = row(nw.every, "key-3")
      assert text(lv, "#key-#{third}-workspaces") == "Every workspace"
      assert {:ok, [_, _]} = Connections.list_providers(scope)
    end
  end

  describe "Remove" do
    test "turns the row into its confirmation, and Cancel keeps the key", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)
      {:ok, lv, _html} = live(conn, list_path(scope))

      lv |> element("#key-#{nw.second}-remove") |> render_click()

      confirm = "#key-#{nw.second}-confirm"
      assert text(lv, "#{confirm}-question") == "Remove #{@line}?"
      assert text(lv, "#{confirm}-sub") == "Runs in #{scope.workspace.name} stop using it."
      assert has_element?(lv, "#key-#{nw.second}-remove-confirm", "Remove key")

      lv |> element("#{confirm}-cancel") |> render_click()
      refute has_element?(lv, confirm)
      assert has_element?(lv, "#key-#{nw.second}-name")
    end

    test "Remove key removes a key; the default key passes to another key", ctx do
      %{conn: conn, scope: scope} = ctx
      {provider, first} = add!(scope, every())
      {_provider, second} = add!(scope, every())
      {:ok, lv, _html} = live(conn, list_path(scope))

      lv |> element("#key-#{first}-remove") |> render_click()
      assert text(lv, "#key-#{first}-confirm-sub") == "Runs in every workspace stop using it."
      lv |> element("#key-#{first}-remove-confirm") |> render_click()

      refute has_element?(lv, "#key-#{first}-name")
      assert has_element?(lv, "#key-#{second}-name")
      assert Repo.get!(Connection, provider.id).default_value_id == "key-2"
    end

    test "the last key of a provider moves its model choice to another provider of the group",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, choice} =
        ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: nw.every.public_id})

      {:ok, lv, _html} = live(conn, list_path(scope))
      lv |> element("#key-#{nw.first}-remove") |> render_click()
      lv |> element("#key-#{nw.first}-remove-confirm") |> render_click()

      refute has_element?(lv, "#key-#{nw.first}-name")
      refute has_element?(lv, "#keys-refusal")
      assert Repo.get!(ModelChoice, choice.id).connection_id == nw.checkout.id
    end

    test "the last key of the group for a choice's workspace is refused, with what to do", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: nw.checkout.public_id})

      # The key for every workspace goes first; the Checkout key is then the last.
      {:ok, _} = Connections.remove_key(scope, nw.every, nw.first)

      {:ok, lv, _html} = live(conn, list_path(scope))
      lv |> element("#key-#{nw.second}-remove") |> render_click()
      lv |> element("#key-#{nw.second}-remove-confirm") |> render_click()

      assert text(lv, "#keys-refusal") ==
               "Add another key, or choose another provider in Workspace settings › Model, " <>
                 "then remove #{@line}. It is the last Claude subscription token key for " <>
                 "#{scope.workspace.name}."

      assert has_element?(lv, "#key-#{nw.second}-name")
    end

    test "the last key of the group for the organisation's default is refused, with what to do",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(scope, :organisation, %{provider: nw.every.public_id})

      {:ok, lv, _html} = live(conn, list_path(scope))
      lv |> element("#key-#{nw.first}-remove") |> render_click()
      lv |> element("#key-#{nw.first}-remove-confirm") |> render_click()

      assert text(lv, "#keys-refusal") ==
               "Add another key for every workspace in #{scope.organisation.name}, then remove " <>
                 "#{@line}. The organisation's default model uses Claude subscription token."

      assert has_element?(lv, "#key-#{nw.first}-name")
    end
  end

  describe "Edit key's Workspaces" do
    test "with one workspace, has the field, as the key has it", ctx do
      %{conn: conn, scope: scope} = ctx
      {provider, key} = add!(scope, only([scope.workspace]))

      {:ok, lv, _html} = live(conn, edit_path(scope, provider, key))

      assert has_element?(lv, "#key-workspaces legend", "Workspaces")
      assert has_element?(lv, "#key-reach-selected[checked]")
      assert has_element?(lv, "#key-workspace-#{scope.workspace.id}[checked]")
    end

    test "with one workspace, Save moves the key to every workspace and back", ctx do
      %{conn: conn, scope: scope} = ctx
      {checkout, row_id} = add!(scope, only([scope.workspace]))

      {:ok, lv, _html} = live(conn, edit_path(scope, checkout, row_id))

      {:ok, list, _html} =
        lv
        |> form("#key-form", key: %{reach: "all"})
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert render(list) =~ "is saved."
      assert {:ok, [every]} = Connections.list_providers(scope)
      assert every.applies_to == "all"
      moved = Repo.get_by!(Value, secret_id: every.secret_id, value_id: "key-1")
      assert text(list, "#key-#{moved.id}-workspaces") == "Every workspace"

      {:ok, lv, _html} = live(conn, edit_path(scope, every, moved.id))
      assert has_element?(lv, "#key-reach-all[checked]")

      # Only these workspaces shows the list of checkboxes.
      lv
      |> element("#key-form")
      |> render_change(%{"key" => %{"reach" => "selected", "workspace_ids" => [""]}})

      {:ok, list, _html} =
        lv
        |> form("#key-form", key: %{reach: "selected", workspace_ids: [scope.workspace.id]})
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert {:ok, [back]} = Connections.list_providers(scope)
      assert back.applies_to == "selected"
      assert Connections.workspace_ids_of(back) == [scope.workspace.id]
      moved = Repo.get_by!(Value, secret_id: back.secret_id, value_id: "key-1")
      assert text(list, "#key-#{moved.id}-workspaces") == scope.workspace.name
    end

    test "with one workspace, a move that Remove's rules stop is refused", ctx do
      %{conn: conn, scope: scope} = ctx

      # A run uses the one key of the workspace's provider.
      {checkout, checkout_row} = add!(scope, only([scope.workspace]))
      run = Apiary.RunEventsFixtures.run_fixture(scope)

      Apiary.ModelKeysFixtures.run_keys!(run, [
        %{provider: checkout, secret_value_id: checkout_row}
      ])

      {:ok, lv, _html} = live(conn, edit_path(scope, checkout, checkout_row))
      lv |> form("#key-form", key: %{reach: "all"}) |> render_submit()

      assert text(lv, "#key-refusal") ==
               "Wait until the runs that use #{@line} end, then change its workspaces."

      assert Repo.get!(Value, checkout_row).secret_id == checkout.secret_id

      # The organisation's default uses the provider of the one key for every workspace.
      {every, every_row} = add!(scope, every())

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(scope, :organisation, %{provider: every.public_id})

      {:ok, lv, _html} = live(conn, edit_path(scope, every, every_row))

      lv
      |> element("#key-form")
      |> render_change(%{"key" => %{"reach" => "selected", "workspace_ids" => [""]}})

      lv
      |> form("#key-form", key: %{reach: "selected", workspace_ids: [scope.workspace.id]})
      |> render_submit()

      assert text(lv, "#key-refusal") ==
               "Add another key for every workspace in #{scope.organisation.name}, then " <>
                 "change the workspaces of #{@line}. The organisation's default model uses " <>
                 "Claude subscription token."

      assert Repo.get!(Value, every_row).secret_id == every.secret_id
    end

    test "with two workspaces, has the field of New model provider key, as the key has it",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.every, nw.first))

      assert has_element?(lv, "#key-workspaces legend", "Workspaces")

      assert has_element?(
               lv,
               "#key-workspaces label",
               "Every workspace in #{scope.organisation.name}"
             )

      assert has_element?(lv, "#key-reach-all[checked]")
      refute has_element?(lv, "#key-workspace-list")

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.checkout, nw.second))
      assert has_element?(lv, "#key-reach-selected[checked]")
      assert has_element?(lv, "#key-workspace-#{scope.workspace.id}[checked]")
      refute has_element?(lv, "#key-workspace-#{nw.storefront.id}[checked]")

      # Every workspace hides the list of checkboxes.
      lv
      |> element("#key-form")
      |> render_change(%{"key" => %{"reach" => "all", "workspace_ids" => [""]}})

      refute has_element?(lv, "#key-workspace-list")
    end

    test "the fields are Name, New value, Workspaces, Resets, Pause for and Use up to, in that order",
         ctx do
      %{conn: conn, scope: scope} = ctx

      {checkout, row_id} = add!(scope, only([scope.workspace]))
      {:ok, lv, html} = live(conn, edit_path(scope, checkout, row_id))
      assert has_element?(lv, "#key-form label[for=key-name]", "Name")
      assert has_element?(lv, "fieldset#key-workspaces")
      assert in_order?(html, ~s{id="key-workspaces"})
      {name_at, _length} = :binary.match(html, ~s{id="key-name"})
      {value_at, _length} = :binary.match(html, ~s{id="key-value-})
      assert name_at < value_at
    end

    test "Save with other workspaces moves the key, its settings kept", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)
      {_every, third} = add!(scope, every())
      value = Repo.get!(Value, third)

      {:ok, _} =
        Apiary.ModelKeysFixtures.put_key_setting(scope, value, %{"pause_seconds" => 7200})

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.every, third))

      # Only these workspaces shows the list of checkboxes.
      lv
      |> element("#key-form")
      |> render_change(%{"key" => %{"reach" => "selected", "workspace_ids" => [""]}})

      {:ok, list, _html} =
        lv
        |> form("#key-form",
          key: %{reach: "selected", workspace_ids: [scope.workspace.id], pause_number: "2"}
        )
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert render(list) =~ "#{@line} is saved."

      # key-3 joins key-2 in the provider for Checkout.
      assert Repo.all(
               from v in Value,
                 where: v.secret_id == ^nw.checkout.secret_id,
                 order_by: v.value_id,
                 select: v.value_id
             ) == ["key-2", "key-3"]

      moved = Repo.get_by!(Value, secret_id: nw.checkout.secret_id, value_id: "key-3")
      assert Apiary.ModelKeys.setting(moved.id).pause_seconds == 7200
      assert text(list, "#key-#{moved.id}-workspaces") == scope.workspace.name
    end

    test "one Save that changes the name and the workspaces moves the key with its new name",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)
      {_every, third} = add!(scope, every())

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.every, third))

      # Only these workspaces shows the list of checkboxes.
      lv
      |> element("#key-form")
      |> render_change(%{"key" => %{"reach" => "selected", "workspace_ids" => [""]}})

      {:ok, list, _html} =
        lv
        |> form("#key-form",
          key: %{name: "Night runs", reach: "selected", workspace_ids: [scope.workspace.id]}
        )
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert render(list) =~ "Night runs is saved."
      moved = Repo.get_by!(Value, secret_id: nw.checkout.secret_id, value_id: "key-3")
      assert moved.label == "Night runs"
      assert text(list, "#key-#{moved.id}-name") == "Night runs"
      assert text(list, "#key-#{moved.id}-workspaces") == scope.workspace.name
    end

    test "a move that Remove's rules stop shows Remove's sentence and keeps the key", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: nw.checkout.public_id})

      {:ok, _} = Connections.remove_key(scope, nw.every, nw.first)

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.checkout, nw.second))

      lv
      |> form("#key-form", key: %{reach: "selected", workspace_ids: [nw.storefront.id]})
      |> render_submit()

      assert text(lv, "#key-refusal") ==
               "Add another key, or choose another provider in Workspace settings › Model, " <>
                 "then change the workspaces of #{@line}. It is the last Claude subscription " <>
                 "token key for #{scope.workspace.name}."

      assert Repo.get!(Value, nw.second).secret_id == nw.checkout.secret_id
    end

    test "a move of the last key of the organisation's default shows what to add first", ctx do
      %{conn: conn, scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")

      # A provider for Checkout whose key is a secret of Checkout, and one whose key is a
      # secret of the organisation, which the organisation's default uses.
      {_workspace_keys, _first} = add!(scope, only([scope.workspace]))

      {:ok, shared} =
        Connections.create_provider(scope, %{
          provider: "claude-subscription",
          applies_to: "selected",
          workspace_ids: [scope.workspace.id],
          keys: [%{value: @key}]
        })

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(scope, :organisation, %{provider: shared.public_id})

      [%Value{id: row_id}] = Repo.all(from v in Value, where: v.secret_id == ^shared.secret_id)

      {:ok, lv, _html} = live(conn, edit_path(scope, shared, row_id))

      lv
      |> form("#key-form", key: %{reach: "selected", workspace_ids: [storefront.id]})
      |> render_submit()

      assert text(lv, "#key-refusal") ==
               "Add another key for every workspace in #{scope.organisation.name}, then " <>
                 "change the workspaces of #{@line}. The organisation's default model " <>
                 "uses Claude subscription token."

      assert Repo.get!(Value, row_id).secret_id == shared.secret_id
    end

    test "a move of the last key of a provider a run uses shows to wait for the runs", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)
      run = Apiary.RunEventsFixtures.run_fixture(scope)

      Apiary.ModelKeysFixtures.run_keys!(run, [
        %{provider: nw.checkout, secret_value_id: nw.second}
      ])

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.checkout, nw.second))

      lv
      |> form("#key-form", key: %{reach: "selected", workspace_ids: [nw.storefront.id]})
      |> render_submit()

      assert text(lv, "#key-refusal") ==
               "Wait until the runs that use #{@line} end, then change its workspaces."

      assert Repo.get!(Value, nw.second).secret_id == nw.checkout.secret_id
    end

    test "a move of a key of a provider that fails its integrity code shows whom to ask",
         ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.every, nw.first))

      # A name written without a new code.
      {1, _rows} =
        Repo.update_all(from(c in Connection, where: c.id == ^nw.every.id),
          set: [name: "Changed outside Qory Apiary"]
        )

      lv
      |> element("#key-form")
      |> render_change(%{"key" => %{"reach" => "selected", "workspace_ids" => [""]}})

      lv
      |> form("#key-form", key: %{reach: "selected", workspace_ids: [nw.storefront.id]})
      |> render_submit()

      assert text(lv, "#key-refusal") ==
               "Ask the administrator of this Qory Apiary to check #{nw.every.name}: its " <>
                 "settings were changed outside Qory Apiary, so its keys cannot move."

      assert Repo.get!(Value, nw.first).secret_id == nw.every.secret_id
    end

    # LiteLLM is offered with model_proxies alone.
    @tag needs: [:factory, :secrets, :model_proxies]
    test "a move that the new provider's settings refuse shows the refusal under New value",
         ctx do
      %{conn: conn, scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")

      {:ok, litellm} =
        Connections.create_provider(scope, %{
          provider: "litellm",
          applies_to: "all",
          settings: %{"address" => "https://litellm.example.com"},
          keys: [%{value_id: "main", value: @key}]
        })

      # An address saved before the endpoint rule refused it, coded again as a save codes
      # it, so the provider still passes its integrity code: a new provider for Storefront
      # cannot take it.
      Connection
      |> Repo.get!(litellm.id)
      |> Ecto.Changeset.change(settings: ~s({"address":"http://litellm.example.com"}))
      |> Apiary.Kinds.Coded.seal()
      |> Repo.update!()

      row_id = row(litellm, "main")
      {:ok, lv, _html} = live(conn, edit_path(scope, litellm, row_id))

      lv
      |> element("#key-form")
      |> render_change(%{"key" => %{"reach" => "selected", "workspace_ids" => [""]}})

      lv
      |> form("#key-form", key: %{reach: "selected", workspace_ids: [storefront.id]})
      |> render_submit()

      assert text(lv, "#key-value-1-error") ==
               "Start the address with https://, such as https://models.example.com."

      refute has_element?(lv, "#key-refusal")
      assert Repo.get!(Value, row_id).secret_id == litellm.secret_id
    end

    test "Only these workspaces with none ticked shows Choose at least one workspace", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.checkout, nw.second))

      lv
      |> element("#key-form")
      |> render_submit(%{
        "key" => %{"reach" => "selected", "workspace_ids" => [""]}
      })

      assert text(lv, "#key-workspaces-error") == "Choose at least one workspace."
      assert Repo.get!(Value, nw.second).secret_id == nw.checkout.secret_id
    end

    test "a move to a provider whose keys have the key's value id saves it under the next key-<n>",
         ctx do
      %{conn: conn, scope: scope} = ctx
      _storefront = workspace_fixture(scope.organisation, "Storefront")

      # Two providers made before keys were numbered across the kind, each with a key-1.
      {:ok, every} =
        Connections.create_provider(scope, %{
          provider: "claude-subscription",
          applies_to: "all",
          keys: [%{value: "sk-ant-keys-page-other-0123456789ab12"}]
        })

      {:ok, checkout} =
        Connections.create_provider(
          scope,
          %{provider: "claude-subscription", keys: [%{value: @key}]},
          :workspace
        )

      other = row(every, "key-1")
      {:ok, lv, _html} = live(conn, edit_path(scope, checkout, row(checkout, "key-1")))

      {:ok, list, _html} =
        lv
        |> form("#key-form", key: %{reach: "all"})
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      # The line of the moved key, under its new value id in the provider it moved to.
      assert text(list, "#flash-info") =~
               "#{Apiary.ModelKeys.Identity.name_for_value_id(every, "key-2")} is saved."

      assert text(list, "#flash-info") =~ "…cdef"
      assert row(every, "key-1") == other
      assert row(every, "key-2")
      refute Repo.get(Connection, checkout.id)
    end

    test "Only these workspaces for a key of every workspace, from an admin who does not reach every workspace, shows who may do it",
         ctx do
      %{scope: scope} = ctx
      nw = northwind(scope)
      billing = workspace_fixture(scope.organisation, "Billing")

      :ok = Apiary.Edition.put_test_stub(AdminsReachNamed)
      Apiary.EditionStubs.MembersReachNamed.put([scope.workspace.id, billing.id])

      {:ok, lv, _html} = live(member_conn(scope, :admin), edit_path(scope, nw.every, nw.first))

      # The form does not send it: an event of a page from before, or of a script, does.
      lv
      |> element("#key-form")
      |> render_submit(%{"key" => %{"reach" => "selected", "workspace_ids" => [billing.id]}})

      assert text(lv, "#key-refusal") ==
               "Only owners and admins change the integrations of the organisation."

      assert Repo.get!(Value, nw.first).secret_id == nw.every.secret_id
    end

    test "Workspaces of a key of every workspace is plain text for an admin who does not reach every workspace, and a save keeps it",
         ctx do
      %{scope: scope} = ctx
      nw = northwind(scope)

      :ok = Apiary.Edition.put_test_stub(AdminsReachNamed)
      Apiary.EditionStubs.MembersReachNamed.put([scope.workspace.id])
      conn = member_conn(scope, :admin)

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.every, nw.first))

      # Before and after a change of another field.
      for _time <- 1..2 do
        assert text(lv, "#key-workspaces") ==
                 "Workspaces Every workspace in #{scope.organisation.name}"

        refute has_element?(lv, "#key-workspaces input:not([type=hidden])")
        lv |> form("#key-form", key: %{name: "Night runs"}) |> render_change()
      end

      {:ok, list, _html} =
        lv
        |> form("#key-form", key: %{name: "Night runs", pause_number: "3", pause_unit: "hours"})
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert text(list, "#flash-info") =~ "Night runs is saved."
      assert text(list, "#key-#{nw.first}-workspaces") == "Every workspace"
      assert Repo.get!(Value, nw.first).secret_id == nw.every.secret_id
      assert Repo.get!(Connection, nw.every.id).applies_to == "all"
      assert Apiary.ModelKeys.setting(nw.first).pause_seconds == 10_800
    end

    test "an admin who does not reach every workspace ticks the workspaces they reach, and the others stay",
         ctx do
      %{scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")
      billing = workspace_fixture(scope.organisation, "Billing")
      {provider, key} = add!(scope, only([scope.workspace, storefront]))

      :ok = Apiary.Edition.put_test_stub(AdminsReachNamed)
      Apiary.EditionStubs.MembersReachNamed.put([scope.workspace.id, billing.id])
      conn = member_conn(scope, :admin)

      {:ok, lv, _html} = live(conn, edit_path(scope, provider, key))
      refute has_element?(lv, "#key-workspaces input[type=radio]")
      assert has_element?(lv, "#key-workspace-#{scope.workspace.id}[checked]")
      refute has_element?(lv, "#key-workspace-#{storefront.id}")

      {:ok, _list, _html} =
        lv
        |> form("#key-form", key: %{workspace_ids: [billing.id]})
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert {:ok, [moved]} = Connections.list_providers(scope)

      assert Enum.sort(Connections.workspace_ids_of(moved)) ==
               Enum.sort([storefront.id, billing.id])
    end

    test "a save keeps a workspace of the key that the person got access to while the form was open",
         ctx do
      %{scope: scope} = ctx
      storefront = workspace_fixture(scope.organisation, "Storefront")
      {provider, key} = add!(scope, only([scope.workspace, storefront]))

      :ok = Apiary.Edition.put_test_stub(AdminsReachNamed)
      Apiary.EditionStubs.MembersReachNamed.put([scope.workspace.id])
      conn = member_conn(scope, :admin)

      {:ok, lv, _html} = live(conn, edit_path(scope, provider, key))
      Apiary.EditionStubs.MembersReachNamed.put([scope.workspace.id, storefront.id])

      {:ok, _list, _html} =
        lv
        |> form("#key-form", key: %{name: "Night runs"})
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert {:ok, [kept]} = Connections.list_providers(scope)

      assert Enum.sort(Connections.workspace_ids_of(kept)) ==
               Enum.sort([scope.workspace.id, storefront.id])

      assert Repo.get!(Value, key).label == "Night runs"
    end

    test "a save of other fields with the workspaces untouched moves nothing", ctx do
      %{conn: conn, scope: scope} = ctx
      nw = northwind(scope)

      {:ok, lv, _html} = live(conn, edit_path(scope, nw.checkout, nw.second))

      {:ok, _list, _html} =
        lv
        |> form("#key-form", key: %{pause_number: "3", pause_unit: "hours"})
        |> render_submit()
        |> follow_redirect(conn, list_path(scope))

      assert Repo.get!(Value, nw.second).secret_id == nw.checkout.secret_id
      assert Apiary.ModelKeys.setting(nw.second).pause_seconds == 10_800
    end
  end
end
