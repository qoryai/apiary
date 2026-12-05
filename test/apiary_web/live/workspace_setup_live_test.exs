defmodule ApiaryWeb.WorkspaceSetupLiveTest do
  # The kind cards, on the empty organisation overview (`ApiaryWeb.OrganisationLive`) and
  # on New workspace (`ApiaryWeb.WorkspaceSetupLive`), with the edition's limit; Choose,
  # which creates the workspace named after its type and opens its Name step; Name, which
  # renames the workspace and moves its address, refused where the address is taken; the
  # line for a person who may not create the first workspace; and the landing on the
  # organisation's overview. `ApiaryWeb.WorkspaceSetupLive.FlowTest` has the steps of the
  # `factory` feature, and `ApiaryWeb.WorkspaceSetupLive.ModelTest` the Model step.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccountsFixtures
  import Apiary.OrganisationsFixtures
  import ApiaryWeb.SetUpSteps

  alias Apiary.{Organisations, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Audit.Entry
  alias Apiary.Organisations.{Membership, Workspace}
  alias ApiaryWeb.UserAuth

  # An organisation made with no workspace, and its owner.
  defp sign_up_without_workspace do
    {:ok, %{user: user, organisation: organisation}} =
      Organisations.sign_up_user(
        %{email: unique_user_email(), organisation_name: "Acme Studio"},
        nil,
        open: true,
        workspace: false
      )

    %{user: user, organisation: organisation}
  end

  # A person of `level` in `organisation`, joined with no invitation.
  # A member is added to the organisation's workspaces, as a member reaches only those.
  defp joined(organisation, level) do
    user = user_fixture()

    %Membership{organisation_id: organisation.id, user_id: user.id}
    |> Membership.changeset(%{level: level})
    |> Repo.insert!()

    if level == :member, do: :ok = workspace_access_fixture(organisation, user)
    user
  end

  defp words(lv, selector) do
    lv
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp href(lv, selector) do
    [href] =
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("href")

    href
  end

  defp mark(workspace) do
    now = DateTime.utc_now()

    workspace
    |> Ecto.Changeset.change(
      deletion_marked_at: now,
      purge_after: DateTime.add(now, 30, :day),
      purge_trigger: "grace_period"
    )
    |> Repo.update!()
  end

  # The Software factory card, a link to the type's page, then Create workspace there.
  defp choose(conn, lv) do
    assert {:error, {:live_redirect, %{to: to}}} =
             lv |> element("#set-up-card-software-link") |> render_click()

    {:ok, page, _html} = live(conn, to)
    page |> element("#workspace-type-create") |> render_click()
  end

  # An edition whose `:organisation_heading` slot is a New workspace button, as an
  # edition's may be (`ApiaryWeb.Extension`).
  defmodule HeadingButton do
    @moduledoc false
    use Phoenix.Component

    def slot(:organisation_heading, assigns) do
      ~H"""
      <a id="edition-new-workspace" href="#">New workspace</a>
      """
    end

    def slot(_name, _assigns), do: nil
  end

  describe "the kind cards on the empty organisation overview" do
    test "show an owner the card of Software factory alone, with no steps", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_without_workspace()

      {:ok, lv, html} = conn |> log_in_user(user) |> live(~p"/#{organisation}")

      assert html =~ ~r{<title[^>]*>\s*Acme Studio}
      assert has_element?(lv, "h1", "Acme Studio")
      assert has_element?(lv, "h2#set-up-cards-title", "What will your first workspace do?")
      refute has_element?(lv, "#set-up-steps")
      # The organisation's people and details, as for any other.
      assert has_element?(lv, "#people")
      assert has_element?(lv, "#about")

      # Example has no card. The card's title is one level below the section's h2; the
      # whole card is a link to the type's page, named after the type.
      assert has_element?(lv, "#set-up-card-software h3", "Software factory")
      refute has_element?(lv, "#set-up-card-example")

      assert has_element?(
               lv,
               ~s(#set-up-card-software-link[href="/#{organisation.slug}/workspaces/new/qory.software"][aria-label="Software factory"][aria-describedby="set-up-card-software-summary"])
             )

      assert has_element?(
               lv,
               "#set-up-card-software-summary",
               "Agents change code in your repositories. Each ticket needs a repository."
             )

      refute has_element?(lv, "#set-up-card-software", "You connect")
      refute has_element?(lv, "#set-up-card-software button")
    end

    test "a card shows the name and summary an instance admin saved", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_without_workspace()
      newest = Apiary.Processes.TypeTemplates.newest("qory.software")

      # A version 2 with texts, as an instance admin's save makes it.
      Repo.insert!(%Apiary.Processes.TypeTemplate{
        type: "qory.software",
        number: newest.number + 1,
        based_on: newest.number,
        document: newest.document,
        name: "Web shop factory",
        summary: "For the Web shop."
      })

      {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/#{organisation}")
      assert has_element?(lv, "#set-up-card-software h3", "Web shop factory")
      assert has_element?(lv, "#set-up-card-software-summary", "For the Web shop.")
    end

    test "show the header's actions only once the organisation has a workspace", %{
      conn: conn
    } do
      :ok = Apiary.Edition.put_test_stub(HeadingButton)
      %{user: user, organisation: organisation} = sign_up_without_workspace()
      conn = log_in_user(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/#{organisation}")
      assert has_element?(lv, "#set-up-card-software")
      refute has_element?(lv, "#edition-new-workspace")

      {:ok, _workspace} =
        Organisations.create_workspace_of_kind(
          Organisations.load_scope(Scope.for_user(user), organisation.id),
          Apiary.Lingo.Domain.Software,
          :first
        )

      {:ok, lv, _html} = live(conn, ~p"/#{organisation}")
      assert has_element?(lv, "#organisation-overview #edition-new-workspace", "New workspace")
      refute has_element?(lv, "#set-up-cards")
    end

    @tag :feature_sets
    test "New workspace shows the cards, in the organisation's sidebar", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_without_workspace()

      {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/#{organisation}/workspaces/new")

      assert has_element?(lv, "h1#set-up-cards-title", "What will this workspace do?")

      # With the feature `factory` the cards are in groups; without it they are the kind
      # cards, with no group and no heading above the card but the page's.
      if Apiary.Features.on?(:factory) do
        assert has_element?(lv, "h2#set-up-group-qory-title", "Qory harness")
        assert has_element?(lv, "#set-up-group-qory #set-up-card-software h3", "Software factory")
      else
        refute has_element?(lv, "#set-up-group-qory")
        refute has_element?(lv, "#set-up-group-qory-title")
        assert has_element?(lv, "#set-up-card-software h2", "Software factory")
        refute has_element?(lv, "#set-up-card-software h3")
      end

      assert has_element?(
               lv,
               ~s(#set-up-card-software-link[href="/#{organisation.slug}/workspaces/new/qory.software"])
             )

      assert has_element?(
               lv,
               ~s(#sidebar #nav-organisation_overview[href="/#{organisation.slug}"])
             )
    end

    @tag :feature_sets
    test "Create workspace on the type's page creates Software factory and opens its Name step",
         %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_without_workspace()
      conn = log_in_user(conn, user)
      {:ok, lv, _html} = live(conn, ~p"/#{organisation}")

      {:ok, lv, html} = conn |> choose(lv) |> follow_redirect(conn)

      assert [%Workspace{name: "Software factory", slug: "software-factory", domain: "software"}] =
               Organisations.list_workspaces(
                 Organisations.load_scope(Scope.for_user(user), organisation.id)
               )

      assert html =~ ~r{<title[^>]*>\s*Name this workspace}
      assert has_element?(lv, "h1", "Name this workspace")

      assert has_element?(
               lv,
               "#set-up-form input[name='workspace[name]'][value='Software factory']"
             )

      assert words(lv, "#set-up-address") ==
               "Address: /#{organisation.slug}/software-factory It follows the name."

      refute has_element?(lv, "#set-up-form input[name='workspace[slug]']")
      assert words(lv, "#set-up-type") == "Type: Software factory"
      assert has_element?(lv, "#set-up-form button", "Save and next")
      refute has_element?(lv, "#set-up-steps")

      if Apiary.Features.on?(:factory),
        do: assert({"Name", :current} in set_up_group(lv)),
        else: assert(set_up_group(lv) == [])
    end

    test "a second Create workspace, the first marked for deletion, creates Software factory 2",
         %{
           conn: conn
         } do
      %{user: user, organisation: organisation} = sign_up_without_workspace()
      conn = log_in_user(conn, user)
      {:ok, lv, _html} = live(conn, ~p"/#{organisation}")
      {:ok, _lv, _html} = conn |> choose(lv) |> follow_redirect(conn)

      mark(Repo.get_by!(Workspace, organisation_id: organisation.id))

      {:ok, lv, _html} = live(conn, ~p"/#{organisation}")

      assert {:error, {:live_redirect, %{to: to}}} = choose(conn, lv)
      assert to == ~p"/#{organisation}/software-factory-2/set-up/name"

      assert [%Workspace{name: "Software factory 2"}] =
               Organisations.list_workspaces(
                 Organisations.load_scope(Scope.for_user(user), organisation.id)
               )
    end

    test "an owner and an admin see Invite and the invitations pending", %{conn: conn} do
      %{user: owner, organisation: organisation} = sign_up_without_workspace()
      admin = joined(organisation, :admin)
      member = joined(organisation, :member)
      # An owner whose address is confirmed invites.
      owner =
        owner |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now(:second)) |> Repo.update!()

      scope = Organisations.load_scope(Scope.for_user(owner), organisation.id)

      {:ok, _invitation} =
        Organisations.invite_member(scope, %{"email" => unique_user_email()}, &"/i/#{&1}")

      for user <- [owner, admin] do
        {:ok, lv, _html} = build_conn() |> log_in_user(user) |> live(~p"/#{organisation}")

        assert href(lv, "#people-invite") == ~p"/#{organisation}/settings/people/invite"
        assert words(lv, "#people-invitations") == "1 invitation pending"
      end

      {:ok, lv, _html} = conn |> log_in_user(member) |> live(~p"/#{organisation}")
      refute has_element?(lv, "#people-invite")
      refute has_element?(lv, "#people-invitations")
    end

    test "Create workspace after someone else created the first workspace opens the overview again",
         %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_without_workspace()

      {:ok, page, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/workspaces/new/qory.software")

      # Written straight into the table: the page hears nothing of it.
      workspace_fixture(organisation, "Billing")

      assert {:error, {:live_redirect, %{to: to}}} =
               page |> element("#workspace-type-create") |> render_click()

      assert to == ~p"/#{organisation}"

      assert [%Workspace{name: "Billing"}] =
               Repo.all(from w in Workspace, where: w.organisation_id == ^organisation.id)
    end

    test "anyone workspace.create does not allow is told who creates the first workspace", %{
      conn: conn
    } do
      %{organisation: organisation} = sign_up_without_workspace()

      for level <- [:admin, :member] do
        user = joined(organisation, level)
        {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/#{organisation}")

        assert words(lv, "#first-workspace-waiting") ==
                 "An owner of Acme Studio creates the first workspace."

        refute has_element?(lv, "#set-up-cards")

        # The type's page is New workspace's not-found page for them.
        assert_raise ApiaryWeb.NotFound, fn ->
          conn |> log_in_user(user) |> live(~p"/#{organisation}/workspaces/new/qory.software")
        end

        refute Organisations.has_workspace?(organisation)
      end
    end

    test "once anyone creates the first workspace, the page opens again", %{conn: conn} do
      %{user: owner, organisation: organisation} = sign_up_without_workspace()
      member = joined(organisation, :member)

      {:ok, waiting, _html} = conn |> log_in_user(member) |> live(~p"/#{organisation}")
      assert has_element?(waiting, "#first-workspace-waiting")

      {:ok, _workspace} =
        Organisations.create_workspace_of_kind(
          Organisations.load_scope(Scope.for_user(owner), organisation.id),
          Apiary.Lingo.Domain.Software,
          :first
        )

      {to, _flash} = assert_redirect(waiting)
      assert to == ~p"/#{organisation}"
    end
  end

  describe "Name" do
    @tag :feature_sets
    test "a rename moves the address, says what breaks first, and opens the next step there",
         %{conn: conn} do
      %{user: user, organisation: organisation, workspace: main} = sign_up_fixture()
      conn = log_in_user(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/#{organisation}/main/set-up/name")

      assert words(lv, "#set-up-address") ==
               "Address: /#{organisation.slug}/main It follows the name."

      lv |> form("#set-up-form", workspace: %{name: "Payments"}) |> render_change()

      assert words(lv, "#set-up-address") ==
               "The address changes to /#{organisation.slug}/payments. " <>
                 "Links to /#{organisation.slug}/main stop working."

      lv |> form("#set-up-form", workspace: %{name: "Payments"}) |> render_submit()
      {to, _flash} = assert_redirect(lv)

      if Apiary.Features.on?(:factory),
        do: assert(to == ~p"/#{organisation}/payments/set-up/sources"),
        else: assert(to == ~p"/#{organisation}/payments")

      assert %Workspace{name: "Payments", slug: "payments"} = Repo.reload!(main)

      assert %Entry{before: %{"name" => "Main", "slug" => "main"}} =
               Repo.get_by!(Entry, action: "workspace.rename", subject_id: main.id)
    end

    test "a name whose address is taken is refused, with the fix first", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()
      org = organisation.slug
      workspace_fixture(organisation, "Billing")
      workspace_fixture(organisation, "Old") |> mark()
      conn = log_in_user(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/#{organisation}/main/set-up/name")

      for {name, message} <- [
            {"billing",
             "Choose another name. Another workspace already has the address /#{org}/billing."},
            {"Old",
             "Choose another name. A workspace marked for deletion still has the address /#{org}/old."},
            {"Settings", "Choose another name. Qory Apiary keeps the address /#{org}/settings."},
            {"株式会社",
             "Choose a name with at least one letter or digit from A to Z or 0 to 9. " <>
               "The address is made from those characters."}
          ] do
        lv |> form("#set-up-form", workspace: %{name: name}) |> render_submit()
        assert words(lv, "#set-up-form") =~ message
        refute has_element?(lv, ".alert", "The address changes to")
      end

      assert %Workspace{name: "Main", slug: "main"} =
               Repo.get_by!(Workspace, organisation_id: organisation.id, slug: "main")
    end

    test "a blank name is the field's error", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/name")

      html = lv |> form("#set-up-form", workspace: %{name: " "}) |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert Repo.get_by!(Workspace, organisation_id: organisation.id).name == "Main"
    end

    @tag :feature_sets
    test "shows a person workspace.rename does not allow the name read only", %{conn: conn} do
      %{organisation: organisation, workspace: main} = sign_up_fixture()
      user = joined(organisation, :member)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/name")

      assert has_element?(lv, "h1", "Name this workspace")
      assert words(lv, "#set-up-name") == "Main"
      assert words(lv, "#set-up-type") == "Type: Software factory"
      # Its address, as the owner reads it under the field.
      assert words(lv, "#set-up-address") ==
               "Address: /#{organisation.slug}/main It follows the name."

      # Who may rename it, as the other steps say who may take them.
      assert words(lv, "#set-up-who-may") ==
               "Only owners and admins can change these settings. Ask one of them if a name needs to change."

      refute has_element?(lv, "#set-up-form")
      # A page of the workspace: its sidebar lists the steps, and the frame has no indicator.
      assert has_element?(lv, "#sidebar #nav-up")
      refute has_element?(lv, "#set-up-steps")

      if Apiary.Features.on?(:factory),
        do: assert({"Name", :current} in set_up_group(lv)),
        else: assert(set_up_group(lv) == [])

      if Apiary.Features.on?(:factory),
        do:
          assert(
            href(lv, "#set-up-continue") ==
              ~p"/#{organisation}/#{main.slug}/set-up/sources"
          ),
        else: refute(has_element?(lv, "#set-up-continue"))

      # A rename sent all the same changes nothing.
      render_submit(lv, "rename", %{"workspace" => %{"name" => "Payments"}})
      assert Repo.reload!(main).name == "Main"
    end
  end

  describe "New workspace" do
    # The core allowed one workspace an organisation, and New workspace said why there
    # could be no more. The edition sets no limit: the next test, and "Create workspace
    # makes a second workspace, which Workspaces lists" in
    # test/apiary_pro_web/live/new_workspace_test.exs.

    @tag :feature_sets
    test "shows an owner the cards; Create workspace makes Software factory, then Software factory 2",
         %{conn: conn} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ManyWorkspaces)
      %{user: user, organisation: organisation} = sign_up_fixture()
      conn = log_in_user(conn, user)

      for {name, slug} <- [
            {"Software factory", "software-factory"},
            {"Software factory 2", "software-factory-2"}
          ] do
        {:ok, lv, _html} = live(conn, ~p"/#{organisation}/workspaces/new")
        assert has_element?(lv, "h1#set-up-cards-title", "What will this workspace do?")
        # A page of the organisation, in its sidebar, with no entry current, and its
        # breadcrumb: the organisation, a link to its overview, then New workspace.
        assert has_element?(lv, "#breadcrumb [aria-current=page]", "New workspace")
        assert has_element?(lv, ~s(#breadcrumb a[href="/#{organisation.slug}"]))

        assert has_element?(
                 lv,
                 ~s(#sidebar #nav-organisation_overview[href="/#{organisation.slug}"])
               )

        refute has_element?(lv, "#sidebar [aria-current=page]")
        refute has_element?(lv, "#set-up")

        assert {:error, {:live_redirect, %{to: to}}} = choose(conn, lv)
        assert to == ~p"/#{organisation}/#{slug}/set-up/name"
        assert %Workspace{name: ^name} = Repo.get_by!(Workspace, slug: slug)
      end

      # A type in the address picks nothing: the page shows the cards.
      {:ok, lv, _html} = live(conn, ~p"/#{organisation}/workspaces/new?step=name&type=software")
      assert has_element?(lv, "#set-up-card-software")
      refute has_element?(lv, "#set-up-form")
    end

    test "is no page for a person workspace.create does not allow", %{conn: conn} do
      %{organisation: organisation} = sign_up_fixture()
      user = joined(organisation, :admin)

      assert_raise ApiaryWeb.NotFound, fn ->
        conn |> log_in_user(user) |> live(~p"/#{organisation}/workspaces/new")
      end
    end
  end

  test "is no page for someone outside the organisation", %{conn: conn} do
    %{organisation: organisation} = sign_up_without_workspace()
    %{user: stranger} = sign_up_fixture()

    conn = conn |> log_in_user(stranger) |> get(~p"/#{organisation}/workspaces/new")
    assert conn.status == 404
  end

  test "the old address of the set-up is no page", %{conn: conn} do
    %{user: user, organisation: organisation} = sign_up_fixture()
    conn = log_in_user(conn, user)

    # `/acme/set-up` and `/acme/set-up/choose` are addresses of a workspace, and no
    # workspace has the slug `set-up`.
    for path <- ["/set-up", "/set-up/choose"] do
      assert conn |> get(~p"/#{organisation}" <> path) |> Map.fetch!(:status) == 404
    end
  end

  @tag :feature_sets
  test "a step the person does not see, and no step's id, are no page", %{conn: conn} do
    %{user: user, organisation: organisation, workspace: main} = sign_up_fixture()
    conn = log_in_user(conn, user)

    hidden = if Apiary.Features.on?(:factory), do: [], else: ~w(sources machines test)

    for step <- ~w(nope account) ++ hidden do
      assert_raise ApiaryWeb.NotFound, fn ->
        live(conn, ~p"/#{organisation}/#{main}/set-up/#{step}")
      end
    end
  end

  describe "the landing" do
    test "a sign-in of a person whose organisation has no workspace lands on its overview", %{
      conn: conn
    } do
      %{user: user, organisation: organisation} = sign_up_without_workspace()

      conn =
        conn
        |> Map.replace!(:secret_key_base, ApiaryWeb.Endpoint.config(:secret_key_base))
        |> init_test_session(%{})
        |> UserAuth.log_in_user(%{user | authenticated_at: DateTime.utc_now(:second)})

      assert redirected_to(conn) == ~p"/#{organisation}"
    end

    test "/ sends a person of an organisation with no workspace to its overview", %{conn: conn} do
      %{organisation: organisation} = sign_up_without_workspace()
      member = joined(organisation, :member)

      conn = conn |> log_in_user(member) |> get(~p"/")
      assert redirected_to(conn) == ~p"/#{organisation}"
    end

    @tag :feature_sets
    test "an unfinished workspace's landing is its overview", %{conn: conn} do
      %{user: user, organisation: organisation, workspace: main} = sign_up_fixture()

      conn =
        conn
        |> Map.replace!(:secret_key_base, ApiaryWeb.Endpoint.config(:secret_key_base))
        |> init_test_session(%{})
        |> UserAuth.log_in_user(%{user | authenticated_at: DateTime.utc_now(:second)})

      expected =
        if Apiary.Features.on?(:factory),
          do: ~p"/#{organisation}/#{main}",
          else:
            ApiaryWeb.Layouts.workspace_landing(Organisations.load_scope(Scope.for_user(user)))

      assert redirected_to(conn) == expected
    end
  end
end

defmodule ApiaryWeb.WorkspaceSetupLive.FlowTest do
  # The steps of the set-up flow (`ApiaryWeb.WorkspaceSetupLive`) with the `factory`
  # feature: Work sources and Destinations, each with a card per grant, Connect and its
  # page, Connected, Connecting… and the adapter's guide; the chooser of a grant's collections
  # (`ApiaryWeb.ChooseCollectionsLive`), with All, Only selected, a collection in another
  # workspace and Not listed?; the test run,
  # with its condition and its states; who may act on each; and an instance admin's first
  # organisation.
  use ApiaryWeb.ConnCase, async: true

  import ApiaryWeb.SetUpSteps
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]
  import Apiary.AccountsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [events_fixture: 2, session_started_data: 0]

  alias Apiary.{
    AccessKeys,
    Connections,
    Dispatches,
    ModelChoices,
    Organisations,
    Repo,
    Stacks,
    WorkItems,
    WorkspaceSetup
  }

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Collections, Grant, GrantRule}
  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.ModelChoices.ModelChoice
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Membership
  alias Apiary.Runs.{Run, Step}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @line "Hi! Where are you running?"

  defmodule ReadyNoTakeIn do
    # The machines ready, as `Apiary.EditionStubs.SetupReady` has them, and nobody takes
    # an item in, as `Apiary.EditionStubs.NoTakeIn` has it.
    defdelegate machines_ready(workspace), to: Apiary.EditionStubs.SetupReady
    defdelegate check(scope, action, subject), to: Apiary.EditionStubs.NoTakeIn
  end

  defmodule ReadyNoRunRead do
    # The machines ready, as `Apiary.EditionStubs.SetupReady` has them, and nobody reads
    # runs (`run.read`).
    defdelegate machines_ready(workspace), to: Apiary.EditionStubs.SetupReady
    def check(_scope, :"run.read", _subject), do: {:error, :forbidden}
    def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
  end

  defp words(lv, selector) do
    lv
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp href(lv, selector) do
    [href] =
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("href")

    href
  end

  # A member is added to the organisation's workspaces, as a member reaches only those.
  defp joined(organisation, level) do
    user = user_fixture()

    %Membership{organisation_id: organisation.id, user_id: user.id}
    |> Membership.changeset(%{level: level})
    |> Repo.insert!()

    if level == :member, do: :ok = workspace_access_fixture(organisation, user)
    user
  end

  defp targets!(adapter) do
    {1, _} =
      Repo.update_all(from(n in Node, where: n.id == ^adapter.id), set: [targets: true])

    Repo.get!(Node, adapter.id)
  end

  defp adapter_of(collection), do: Repo.get!(Node, collection.adapter_id)

  # A configured adapter connected for `scope`'s organisation, and a part of a listing of
  # `refs` under the connection's grant, for the account acme; with `targets: true`, an
  # adapter with targets, and each collection's target on code.example.com at its ref.
  defp listed!(scope, refs, opts \\ []) do
    %{adapter: adapter, access_key: key} = connectable_adapter_fixture()
    adapter = if opts[:targets], do: targets!(adapter), else: adapter
    {connection, _nonce} = connection_fixture(scope, adapter, :connected)
    :ok = list!(key, connection, refs, "first", opts)
    grant = Repo.get_by!(Grant, connection_id: connection.id)
    %{adapter: adapter, key: key, connection: connection, grant: grant}
  end

  defp list!(key, connection, refs, id, opts \\ []) do
    {:ok, verified} = AccessKeys.fetch_for_verification(key.key_id)

    {:ok, :accepted} =
      Collections.post_listing(Scope.for_access_key(verified), %{
        time: DateTime.utc_now(:second),
        connection_id: connection.public_id,
        collections:
          for ref <- refs do
            %{
              ref: ref,
              url: "https://forge.example.com/" <> ref,
              title: ref,
              grant_ref: listing_grant(connection),
              target:
                if(opts[:targets],
                  do: %{collection: ref, system: "code.example.com", path: ref}
                )
            }
          end,
        listing: %{
          id: id,
          part: 1,
          started_at: DateTime.utc_now(:second),
          complete: false
        }
      })

    :ok
  end

  # The live collection of `connection` with the ref `ref`.
  defp collection!(connection, ref) do
    Repo.one!(
      from c in Collection,
        where: c.connection_id == ^connection.id and c.external_ref == ^ref,
        where: is_nil(c.ended_at)
    )
  end

  describe "Work sources" do
    test "with nothing connected, lists the configured adapters with items for the type, each with Connect; the Connect page's Back returns to the step",
         %{conn: conn} do
      %{user: user, organisation: organisation, workspace: main} = sign_up_fixture()
      %{adapter: adapter} = connectable_adapter_fixture()
      %{adapter: other_type} = connectable_adapter_fixture()

      {1, _} =
        Repo.update_all(from(n in Node, where: n.id == ^other_type.id),
          set: [domains: ["example"]]
        )

      # Not configured: no key and no address to connect to.
      unconfigured = adapter_fixture()

      {:ok, lv, html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/sources")

      assert html =~ ~r{<title[^>]*>\s*Where does work for Main come from\?}
      assert has_element?(lv, "h1", "Where does work for Main come from?")
      assert {"Work sources", :current} in set_up_group(lv)

      # The step, with nothing connected: the adapters to connect, on the step itself.
      step_path = ~p"/#{organisation}/main/set-up/sources"
      connect_path = step_path <> "/connect"
      refute has_element?(lv, "#set-up-connect")
      refute has_element?(lv, "#set-up-grants")

      row = "#set-up-adapters #set-up-adapter-#{adapter.public_id}"
      assert has_element?(lv, row, adapter.name)
      assert has_element?(lv, row <> "-not-connected", "Not connected")
      refute has_element?(lv, "#set-up-adapter-#{other_type.public_id}")
      refute has_element?(lv, "#set-up-adapter-#{unconfigured.public_id}")

      back = URI.encode_query(back: "set-up:sources:workspace=#{main.public_id}")

      assert has_element?(
               lv,
               ~s{#{row}-connect[action="/#{organisation.slug}/settings/integrations/#{adapter.public_id}/install?#{back}"]}
             )

      assert has_element?(lv, "#{row}-connect-install.btn-primary", "Connect")

      assert words(lv, "#set-up-later") ==
               "You can change this later in Workspace settings › Work sources."

      assert words(lv, "#set-up-context-h") == "About work sources"

      assert words(lv, "#set-up-context #set-up-what") ==
               "Bring tickets in from a system such as an issue tracker. Owners and admins " <>
                 "of #{organisation.name} connect it once for the organisation."

      assert words(lv, "#set-up-context #set-up-connect-help") ==
               "Connect opens the system in this tab. After its steps, it sends you back here."

      assert href(lv, "#set-up-skip") ==
               ~p"/#{organisation}/main/set-up/destinations"

      assert href(lv, "#set-up-back") == ~p"/#{organisation}/main/set-up/name"
      refute has_element?(lv, "#set-up-continue")
      refute has_element?(lv, "#set-up-no-adapter")

      # The Connect page, at its address: the step current in the sidebar, the
      # breadcrumb the step, a link to it, then the page; Back to the step, and no Skip
      # or Continue.
      {:ok, lv, _html} = live(conn |> log_in_user(user), connect_path)
      assert has_element?(lv, "h1", "Connect a source")
      assert page_title(lv) =~ "Connect a source"
      assert {"Work sources", :current} in set_up_group(lv)
      assert has_element?(lv, ~s{#breadcrumb a[href="#{step_path}"]}, "Work sources")
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "Connect a source")
      assert has_element?(lv, row, adapter.name)
      assert href(lv, "#set-up-back") == step_path
      refute has_element?(lv, "#set-up-skip")
      refute has_element?(lv, "#set-up-continue")

      assert words(lv, "#set-up-context-h") == "About work sources"

      assert words(lv, "#set-up-context #set-up-connect-help") ==
               "Connect opens the system in this tab. After its steps, it sends you back here."

      # Back returns to the step, whose Back leads to Name.
      lv |> element("#set-up-back") |> render_click()
      assert_patch(lv, step_path)
      assert has_element?(lv, "h1", "Where does work for Main come from?")
      assert href(lv, "#set-up-back") == ~p"/#{organisation}/main/set-up/name"

      # Only Work sources and Destinations have a Connect page.
      assert_raise ApiaryWeb.NotFound, fn ->
        live(conn |> log_in_user(user), ~p"/#{organisation}/main/set-up/model/connect")
      end
    end

    test "with every adapter connected, the Connect page says so, and Back returns to the step",
         %{conn: conn} do
      %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
      %{adapter: adapter} = connectable_adapter_fixture()
      {_connection, _nonce} = connection_fixture(scope, adapter, :connected)
      step_path = ~p"/#{organisation}/main/set-up/sources"

      {:ok, lv, _html} = conn |> log_in_user(user) |> live(step_path)
      refute has_element?(lv, "#set-up-connect")

      {:ok, lv, _html} = conn |> log_in_user(user) |> live(step_path <> "/connect")
      assert has_element?(lv, "h1", "Connect another source")
      assert words(lv, "#set-up-all-connected") == "Every system is connected."
      refute has_element?(lv, "#set-up-adapters")
      assert href(lv, "#set-up-back") == step_path
    end

    test "with one connected, Connect another opens the Connect page, whose Back returns to the step, not Name",
         %{conn: conn} do
      %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
      %{adapter: connected} = connectable_adapter_fixture()
      connected = targets!(connected)
      {_connection, _nonce} = connection_fixture(scope, connected, :connected)
      %{adapter: other} = connectable_adapter_fixture()
      targets!(other)

      for {step, label, heading, before} <- [
            {"sources", "Connect another source", "Where does work for Main come from?", "name"},
            {"destinations", "Connect another destination",
             "Which repositories may runs in Main change?", "sources"}
          ] do
        step_path = ~p"/#{organisation}/main/set-up/#{step}"
        {:ok, lv, _html} = conn |> log_in_user(user) |> live(step_path)

        assert words(lv, "#set-up-connect") == label
        lv |> element("#set-up-connect") |> render_click()
        assert_patch(lv, step_path <> "/connect")
        assert has_element?(lv, "h1", label)

        # Back from the Connect page: the step, not the step before it.
        lv |> element("#set-up-back") |> render_click()
        assert_patch(lv, step_path)
        assert has_element?(lv, "h1", heading)
        assert href(lv, "#set-up-back") == ~p"/#{organisation}/main/set-up/#{before}"
      end
    end

    test "with no adapter for the type, shows the line for it", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/sources")

      assert words(lv, "#set-up-no-adapter") ==
               "Contact support to add a work source. Qory Apiary offers none for this type yet."

      refute has_element?(lv, "#set-up-connect")
      assert has_element?(lv, "#set-up-skip")
    end

    test "a grant's card: the adapter and the account, how many are chosen, Choose; done once one is chosen",
         %{conn: conn} do
      %{user: user, organisation: organisation, workspace: main, scope: scope} =
        sign_up_fixture()

      %{adapter: adapter, grant: grant, connection: connection} =
        listed!(scope, ["acme/api", "acme/shop"])

      %{adapter: other} = connectable_adapter_fixture()

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/sources")

      card = "#set-up-grants #set-up-grant-#{grant.public_id}"
      assert words(lv, "#{card}-title") == "#{Apiary.Adapters.title(adapter)} · acme"
      assert words(lv, "#{card}-summary") == "0 of 2 collections"

      assert href(lv, "#{card}-choose") ==
               ~p"/#{organisation}/#{main}/set-up/sources/choose?#{[grant: grant.public_id]}"

      # With a card, Connect another source; its page lists the other adapter, not the
      # connected one, and its install leads back to this step of Main.
      assert words(lv, "#set-up-connect") == "Connect another source"

      {:ok, connect, _html} =
        live(conn |> log_in_user(user), ~p"/#{organisation}/main/set-up/sources/connect")

      assert has_element?(connect, "h1", "Connect another source")
      assert has_element?(connect, "#breadcrumb [aria-current=page]", "Connect another source")
      refute has_element?(connect, "#set-up-adapter-#{adapter.public_id}")
      assert has_element?(connect, "#set-up-adapters #set-up-adapter-#{other.public_id}")
      back = URI.encode_query(back: "set-up:sources:workspace=#{main.public_id}")

      assert has_element?(
               connect,
               ~s{#set-up-adapter-#{other.public_id}-connect[action="/#{organisation.slug}/settings/integrations/#{other.public_id}/install?#{back}"]}
             )

      assert has_element?(lv, "#set-up-skip")
      refute has_element?(lv, "#set-up-continue")

      # Chosen in the chooser: the card counts it, and the step is done.
      api = collection!(connection, "acme/api")
      {:ok, 1} = Collections.choose(scope, grant, main, :sources, {:only, [api.id]})
      assert words(lv, "#{card}-summary") == "1 of 2 collections"

      assert href(lv, "#set-up-continue") ==
               ~p"/#{organisation}/#{main.slug}/set-up/destinations"

      refute has_element?(lv, "#set-up-skip")

      {:ok, 1} = Collections.choose(scope, grant, main, :sources, :all)
      assert words(lv, "#{card}-summary") == "All collections"
    end

    test "a connection started and not yet back shows Connecting…, and no line for its list",
         %{conn: conn} do
      %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
      %{adapter: adapter} = connectable_adapter_fixture()
      {_connection, _nonce} = connection_fixture(scope, adapter, :pending)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/sources")

      assert has_element?(lv, "#set-up-adapter-#{adapter.public_id}-connecting", "Connecting…")
      refute has_element?(lv, "#set-up-adapter-#{adapter.public_id}-connected")
      refute has_element?(lv, "#set-up-adapter-#{adapter.public_id}-none")
      assert has_element?(lv, "#set-up-skip")
    end

    test "a connected adapter with no grant yet shows Connected, with no card and no Connect", %{
      conn: conn
    } do
      %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
      %{adapter: adapter} = connectable_adapter_fixture()
      {_connection, _nonce} = connection_fixture(scope, adapter, :connected)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/sources")

      row = "#set-up-grants #set-up-adapter-#{adapter.public_id}"
      assert has_element?(lv, "#{row}-connected", "Connected")
      refute has_element?(lv, "#{row}-connect")
      refute has_element?(lv, "[id^=set-up-grant-]")
      refute has_element?(lv, "#set-up-connect")
      assert has_element?(lv, "#set-up-skip")
    end

    test "shows the adapter's guide beside the step and its Connect page", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()
      %{adapter: adapter} = connectable_adapter_fixture()
      guide = source_guide_example()
      guided_adapter(adapter, guide)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/sources")

      # With nothing connected, beside the step's list; and beside the Connect page's.
      assert has_element?(lv, "#set-up-context #set-up-help-#{adapter.public_id}")

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/#{organisation}/main/set-up/sources/connect")

      help = "#set-up-context #set-up-help-#{adapter.public_id}"
      assert has_element?(lv, help <> " h3", "On #{adapter.name}")

      steps =
        lv
        |> element(help)
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("li")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))

      assert steps == guide["connect"]["steps"]
    end

    test "the core returns nil for the edition's who connects line" do
      %{organisation: organisation} = sign_up_fixture()

      assert Apiary.Edition.Core.connects_line(organisation, :sources) == nil
      assert Apiary.Edition.Core.connects_line(organisation, :destinations) == nil
    end

    test "with no sentence from the edition, the step keeps its line on who may connect", %{
      conn: conn
    } do
      %{organisation: organisation} = sign_up_fixture()
      member = joined(organisation, :member)

      {:ok, lv, _html} =
        conn |> log_in_user(member) |> live(~p"/#{organisation}/main/set-up/sources")

      assert words(lv, "#set-up-context #set-up-what") ==
               "Bring tickets in from a system such as an issue tracker. Owners and admins " <>
                 "of #{organisation.name} connect it once for the organisation."

      assert has_element?(lv, "#set-up-connect-who-may")
    end

    test "an edition's sentence replaces the second sentence, and the line on who may connect",
         %{conn: conn} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ConnectsLine)
      %{organisation: organisation} = sign_up_fixture()
      member = joined(organisation, :member)
      conn = log_in_user(conn, member)

      {:ok, lv, _html} = live(conn, ~p"/#{organisation}/main/set-up/sources")

      assert words(lv, "#set-up-context #set-up-what") ==
               "Bring tickets in from a system such as an issue tracker. " <>
                 "Example Operator connects work sources."

      refute has_element?(lv, "#set-up-connect-who-may")

      {:ok, lv, _html} = live(conn, ~p"/#{organisation}/main/set-up/destinations")

      assert words(lv, "#set-up-context #set-up-what") ==
               "Runs change repositories in a system such as a forge. " <>
                 "Example Operator connects destinations."

      refute has_element?(lv, "#set-up-connect-who-may")
    end

    test "shows a member who may not connect who may, with no connect control and no guide", %{
      conn: conn
    } do
      %{organisation: organisation} = sign_up_fixture()
      %{adapter: adapter} = connectable_adapter_fixture()
      guided_adapter(adapter, source_guide_example())
      member = joined(organisation, :member)

      {:ok, lv, _html} =
        conn |> log_in_user(member) |> live(~p"/#{organisation}/main/set-up/sources")

      # The step has no Connect a source, as `adapter.connect` does not allow it.
      refute has_element?(lv, "#set-up-connect")
      refute has_element?(lv, "#set-up-adapter-#{adapter.public_id}")
      refute has_element?(lv, "#set-up-help-#{adapter.public_id}")

      assert words(lv, "#set-up-connect-who-may") ==
               "Only owners and admins of #{organisation.name} connect work sources."

      # At its address, the Connect page lists the adapter with no Connect and no guide.
      {:ok, lv, _html} =
        conn |> log_in_user(member) |> live(~p"/#{organisation}/main/set-up/sources/connect")

      assert has_element?(lv, "#set-up-adapter-#{adapter.public_id}", adapter.name)
      refute has_element?(lv, "#set-up-adapter-#{adapter.public_id}-connect")
      refute has_element?(lv, "#set-up-help-#{adapter.public_id}")

      assert words(lv, "#set-up-connect-who-may") ==
               "Only owners and admins of #{organisation.name} connect work sources."

      # An install sent anyway starts nothing.
      render_click(lv, "install", %{"integration" => adapter.public_id})
      refute has_element?(lv, "#set-up-adapter-#{adapter.public_id}-connect")
    end
  end

  describe "Destinations" do
    test "with no adapter with targets for the type, shows the line for it", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()
      %{adapter: tracker} = connectable_adapter_fixture()

      {:ok, lv, _html} =
        conn
        |> log_in_user(user)
        |> live(~p"/#{organisation}/main/set-up/destinations")

      assert words(lv, "#set-up-no-adapter") ==
               "Contact support to add a work destination. Qory Apiary offers none for this " <>
                 "type yet."

      refute has_element?(lv, "#set-up-adapter-#{tracker.public_id}")
      assert has_element?(lv, "#set-up-skip")
    end

    test "lists the adapters with targets alone, on its Connect page, and the line for later",
         %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()
      %{adapter: forge} = connectable_adapter_fixture()
      forge = targets!(forge)
      %{adapter: tracker} = connectable_adapter_fixture()

      {:ok, lv, _html} =
        conn
        |> log_in_user(user)
        |> live(~p"/#{organisation}/main/set-up/destinations")

      assert has_element?(lv, "h1", "Which repositories may runs in Main change?")
      assert {"Destinations", :current} in set_up_group(lv)
      step_path = ~p"/#{organisation}/main/set-up/destinations"
      refute has_element?(lv, "#set-up-connect")
      assert has_element?(lv, "#set-up-adapters #set-up-adapter-#{forge.public_id}", forge.name)
      refute has_element?(lv, "#set-up-adapter-#{tracker.public_id}")

      assert words(lv, "#set-up-context-h") == "About destinations"

      assert words(lv, "#set-up-context #set-up-what") ==
               "Runs change repositories in a system such as a forge. Owners and admins " <>
                 "of #{organisation.name} connect it once for the organisation."

      assert words(lv, "#set-up-later") ==
               "You can change this later in Workspace settings › Destinations."

      assert has_element?(
               lv,
               ~s{#set-up-back[href="/#{organisation.slug}/main/set-up/sources"]}
             )

      # The Connect page: the adapters with targets alone; Back returns to the step.
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(step_path <> "/connect")
      assert has_element?(lv, "h1", "Connect a destination")
      assert has_element?(lv, "#set-up-adapter-#{forge.public_id}", forge.name)
      refute has_element?(lv, "#set-up-adapter-#{tracker.public_id}")
      assert has_element?(lv, ~s{#breadcrumb a[href="#{step_path}"]}, "Destinations")
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "Connect a destination")
      assert href(lv, "#set-up-back") == step_path
      assert words(lv, "#set-up-context-h") == "About destinations"
    end
  end

  describe "the chooser" do
    setup %{conn: conn} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ManyWorkspaces)

      %{user: user, organisation: organisation, workspace: main, scope: scope} =
        sign_up_fixture()

      second = workspace_fixture(organisation, "Second")

      %{
        conn: log_in_user(conn, user),
        organisation: organisation,
        main: main,
        scope: scope,
        second: second
      }
    end

    defp chooser(ctx, step, grant, workspace \\ nil, query \\ []) do
      ~p"/#{ctx.organisation}/#{workspace || ctx.main}/set-up/#{step}/choose?#{[grant: grant.public_id] ++ query}"
    end

    defp row(collection) do
      c = Repo.get!(Collection, collection.id)
      {c.workspace_id, c.backlog}
    end

    defp pick(lv, collection),
      do: lv |> element("#collection-#{collection.public_id}-pick") |> render_click()

    defp save(lv), do: lv |> form("#choose-form") |> render_submit()

    test "Choose opens it on Only selected: a row of another workspace with its name; Save assigns with Backlog on",
         ctx do
      %{adapter: adapter, grant: grant, connection: connection} =
        listed!(ctx.scope, ["acme/api", "acme/shop", "acme/web"])

      [api, shop, web] =
        Enum.map(["acme/api", "acme/shop", "acme/web"], &collection!(connection, &1))

      {:ok, _moved} = set_collection_workspace(web, ctx.second)

      {:ok, step, _html} =
        live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/sources")

      {:ok, lv, html} =
        step
        |> element("#set-up-grant-#{grant.public_id}-choose")
        |> render_click()
        |> follow_redirect(ctx.conn, chooser(ctx, :sources, grant))

      title = "Choose collections · #{Apiary.Adapters.title(adapter)} · acme"
      assert html =~ title
      assert words(lv, "#choose h1") == title
      assert {"Work sources", :current} in set_up_group(lv)
      assert has_element?(lv, "#choose-only[checked]")
      assert has_element?(lv, "#choose-all:not([checked])")
      assert words(lv, "#choose-count") == "0 selected"

      refute has_element?(lv, "#collection-#{web.public_id}-pick")
      assert words(lv, "#collection-#{web.public_id}-elsewhere") == "In Second (cannot be ticked)"

      pick(lv, api)
      assert words(lv, "#choose-count") == "1 selected"
      step_path = ~p"/#{ctx.organisation}/main/set-up/sources"
      assert href(lv, "#choose-back") == step_path
      # The breadcrumb: the step, a link to it, then the chooser.
      assert has_element?(lv, ~s{#breadcrumb a[href="#{step_path}"]}, "Work sources")
      assert has_element?(lv, "#breadcrumb [aria-current=page]", title)
      assert {:error, {:live_redirect, %{to: ^step_path}}} = save(lv)

      assert row(api) == {ctx.main.id, true}
      assert row(shop) == {nil, true}
      assert row(web) == {ctx.second.id, true}
      assert Repo.aggregate(GrantRule, :count) == 0

      # Opened again, the chosen one is ticked; unticked and saved, it is unassigned.
      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant))
      assert has_element?(lv, "#collection-#{api.public_id}-pick[checked]")
      pick(lv, api)
      assert words(lv, "#choose-count") == "0 selected"
      {:error, {:live_redirect, _}} = save(lv)
      assert row(api) == {nil, false}
    end

    test "the search finds by name; the box over the rows selects the page; the selection stays across pages",
         ctx do
      refs = for n <- 1..60, do: "acme/repo-" <> String.pad_leading("#{n}", 2, "0")
      %{grant: grant, connection: connection} = listed!(ctx.scope, refs ++ ["acme/shop"])
      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant))

      assert words(lv, "#choose-pager-footer") == "1–50 of 61"
      lv |> element("#choose-table-every") |> render_click()
      assert words(lv, "#choose-count") == "50 selected"

      lv |> element("#choose-pager-next") |> render_click()
      assert_patch(lv, chooser(ctx, :sources, grant, nil, page: 2))
      assert words(lv, "#choose-pager-footer") == "51–61 of 61"
      assert words(lv, "#choose-count") == "50 selected"

      lv |> form("#choose-search", %{q: "shop"}) |> render_change()
      assert_patch(lv, chooser(ctx, :sources, grant, nil, q: "shop"))
      shop = collection!(connection, "acme/shop")
      assert has_element?(lv, "#collection-#{shop.public_id}-pick:not([checked])")
      refute has_element?(lv, "#choose-pager")
      pick(lv, shop)
      assert words(lv, "#choose-count") == "51 selected"

      {:error, {:live_redirect, _}} = save(lv)

      assert Repo.aggregate(
               from(c in Collection, where: c.workspace_id == ^ctx.main.id),
               :count
             ) == 51
    end

    test "All: every free collection, and each one listed later; back to Only selected keeps them",
         ctx do
      %{grant: grant, connection: connection, key: key} =
        listed!(ctx.scope, ["acme/api", "acme/shop"])

      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant))
      lv |> form("#choose-form", %{mode: "all"}) |> render_change()
      assert has_element?(lv, "#choose-all[checked]")
      refute has_element?(lv, "#choose-table")
      refute has_element?(lv, "#choose-count")
      {:error, {:live_redirect, _}} = save(lv)

      assert %GrantRule{backlog: true} = Repo.get_by!(GrantRule, grant_id: grant.id)
      assert row(collection!(connection, "acme/api")) == {ctx.main.id, true}

      :ok = list!(key, connection, ["acme/api", "acme/shop", "acme/web"], "second")
      assert row(collection!(connection, "acme/web")) == {ctx.main.id, true}

      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant))
      assert has_element?(lv, "#choose-all[checked]")
      lv |> form("#choose-form", %{mode: "only"}) |> render_change()
      assert words(lv, "#choose-count") == "3 selected"
      {:error, {:live_redirect, _}} = save(lv)

      assert Repo.get_by(GrantRule, grant_id: grant.id) == nil
      assert row(collection!(connection, "acme/web")) == {ctx.main.id, true}
    end

    test "Destinations while Work sources is set to All: All alone; another workspace's All: Only selected alone",
         ctx do
      %{grant: grant} = listed!(ctx.scope, ["acme/api"], targets: true)
      {:ok, 1} = Collections.choose(ctx.scope, grant, ctx.main, :sources, :all)

      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :destinations, grant))
      assert {"Destinations", :current} in set_up_group(lv)
      assert has_element?(lv, "#choose-all[checked]")
      refute has_element?(lv, "#choose-only")

      assert words(lv, "#choose-locked") ==
               "Work sources is set to All for acme. Change it there first."

      # A forged Only selected changes nothing.
      render_change(lv, "mode", %{"mode" => "only"})
      assert has_element?(lv, "#choose-all[checked]")

      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant, ctx.second))
      refute has_element?(lv, "#choose-all")
      assert has_element?(lv, "#choose-only[checked]")
      assert words(lv, "#choose-taken") == "All new collections of acme go to Main."
      render_change(lv, "mode", %{"mode" => "all"})
      assert has_element?(lv, "#choose-only[checked]")
    end

    test "an account with no name or one of whitespace: the card, the heading, the browser title and both lines leave it out",
         ctx do
      %{adapter: adapter, grant: grant} = listed!(ctx.scope, ["acme/api"], targets: true)
      {:ok, 1} = Collections.choose(ctx.scope, grant, ctx.main, :sources, :all)
      title = Apiary.Adapters.title(adapter)
      heading = "Choose collections · #{title}"

      # `adapter_grants_account_check` allows a ref with a name of 1 to 1024 characters, or
      # neither, so the empty name is tested on `account/1`.
      assert ApiaryWeb.IntegrationComponents.account(%{account_title: ""}) == nil

      for {ref, account} <- [{nil, nil}, {"acme", " \t\u00A0 "}] do
        {1, _} =
          Repo.update_all(from(g in Grant, where: g.id == ^grant.id),
            set: [account_ref: ref, account_title: account]
          )

        {:ok, step, _html} =
          live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/destinations")

        assert words(step, "#set-up-grant-#{grant.public_id}-title") == title

        {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :destinations, grant))
        assert words(lv, "#choose h1") == heading
        assert page_title(lv) == "#{heading} · #{Apiary.ProductName.name()}"

        assert words(lv, "#choose-locked") ==
                 "Work sources is set to All for this account. Change it there first."

        {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant, ctx.second))
        assert words(lv, "#choose h1") == heading
        assert words(lv, "#choose-taken") == "All new collections of this account go to Main."
      end
    end

    test "Not listed? shows the adapter's line on its access, with Change access to its Install",
         ctx do
      %{adapter: adapter, grant: grant} = listed!(ctx.scope, ["acme/api"])
      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant))
      refute has_element?(lv, "#choose-access")

      {1, _} =
        Repo.update_all(from(n in Node, where: n.id == ^adapter.id),
          set: [source_access: "Pick the repositories in the installation's settings."]
        )

      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant))

      assert words(lv, "#choose-access") =~
               "Not listed? Pick the repositories in the installation's settings."

      back = URI.encode_query(back: "set-up:sources:workspace=#{ctx.scope.workspace.public_id}")

      assert has_element?(
               lv,
               ~s{#choose-change-access[action="/#{ctx.organisation.slug}/settings/integrations/#{adapter.public_id}/install?#{back}"]}
             )

      assert has_element?(lv, "#choose-change-access-install", "Change access")
    end

    test "another organisation's grant, an unknown step or grant is no page; another organisation's collection is not picked",
         ctx do
      %{grant: grant} = listed!(ctx.scope, ["acme/api"])
      %{scope: theirs} = sign_up_fixture()
      %{grant: their_grant, connection: their_connection} = listed!(theirs, ["beta/api"])

      for path <- [
            chooser(ctx, :sources, their_grant),
            chooser(ctx, :elsewhere, grant),
            ~p"/#{ctx.organisation}/main/set-up/sources/choose?grant=ag_0000000000000000",
            ~p"/#{ctx.organisation}/main/set-up/sources/choose?grant=not-a-grant"
          ] do
        assert_raise ApiaryWeb.NotFound, fn -> live(ctx.conn, path) end
      end

      their = collection!(their_connection, "beta/api")
      {:ok, lv, _html} = live(ctx.conn, chooser(ctx, :sources, grant))
      render_click(lv, "select", %{"collection" => their.public_id})
      assert words(lv, "#choose-count") == "0 selected"
      {:error, {:live_redirect, _}} = save(lv)
      assert row(their) == {nil, true}
    end

    test "a member sees the choice disabled, no boxes and no Save, and who may; a save sent changes nothing",
         ctx do
      %{grant: grant, connection: connection} = listed!(ctx.scope, ["acme/api"])
      api = collection!(connection, "acme/api")
      member = joined(ctx.organisation, :member)
      conn = log_in_user(build_conn(), member)

      {:ok, step, _html} = live(conn, ~p"/#{ctx.organisation}/main/set-up/sources")

      who_may =
        "Only owners and admins of #{ctx.organisation.name} assign collections to workspaces."

      assert words(step, "#set-up-who-may") == who_may

      {:ok, lv, _html} = live(conn, chooser(ctx, :sources, grant))
      assert has_element?(lv, "#choose-only[disabled]")
      assert has_element?(lv, "#choose-all[disabled]")
      refute has_element?(lv, "#collection-#{api.public_id}-pick")
      refute has_element?(lv, "#choose-save")
      assert words(lv, "#choose-who-may") == who_may

      render_click(lv, "select", %{"collection" => api.public_id})
      render_change(lv, "mode", %{"mode" => "all"})
      render_submit(lv, "save", %{})
      assert row(api) == {nil, true}
      assert Repo.aggregate(GrantRule, :count) == 0
    end
  end

  describe "Harness" do
    @harness_git "https://code.example.com/acme/harness"
    @team_git "https://code.example.com/example-org/team-harness"
    @pin String.duplicate("c3", 20)
    @root_stack "modules:\n  - name: core\n    source: {path: modules/core}\n"
    @one_export %{
      {"R_harness", "harness.yaml"} => "exports:\n  stacks: [triage]\n",
      {"R_harness", "stacks/triage/qory-stack.yaml"} =>
        "modules:\n  - name: core\n    source: {path: modules/core}\n"
    }

    # The paragraphs of About harnesses, with the workflow model on, as in every run of
    # these tests (`needs: :factory`), and the texts the step no longer shows.
    @about [
      "A harness is the skills and workflows the agent runs with.",
      "A repository whose harness.yaml or qory.yaml at its root sets a harness runs with " <>
        "that file. Every other repository runs with the stack set for it under " <>
        "Repositories, else with the harness you choose here, else with the Qory harness.",
      "The Qory harness is the harness in the repository at https://github.com/qoryai/harness.",
      "A harness repository exports stacks in the qory.yaml or harness.yaml at its root. " <>
        "Qory Apiary reads that file in the repository you pick, and offers only the stacks " <>
        "it exports.",
      "A run uses the commit its process version came from. Keep the process at the " <>
        "latest moves that commit at each new commit on the branch. A fixed version uses " <>
        "that tag or commit."
    ]
    @removed [
      "fe3b3ab",
      "A repository's harness file comes first.",
      "Runs in Main use the harness you choose here.",
      "use the harness you choose here.",
      "A repository uses the workspace's harness unless you choose another one for it.",
      "Choose another",
      "Workspace default",
      "Read through the",
      "No connected repository has a qory-stack.yaml file"
    ]

    setup %{conn: conn} do
      %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()

      %{
        conn: log_in_user(conn, user),
        organisation: organisation,
        scope: scope,
        path: ~p"/#{organisation}/#{scope.workspace}/set-up/harness"
      }
    end

    # A linked repository of the organisation, its adapter's stub serving `files` with the
    # pin as its version (`serve_harness/2`); the adapter's fixture.
    defp linked_harness!(ctx, files) do
      adapter = Apiary.HarnessReadsFixtures.call_adapter_fixture()
      {connection, _nonce} = connection_fixture(ctx.scope, adapter.adapter, :listed)

      Apiary.HarnessReadsFixtures.live_grant_fixture(
        ctx.organisation.id,
        adapter.adapter,
        connection,
        "G_acme"
      )

      Apiary.HarnessReadsFixtures.harness_collection_fixture(
        connection,
        @harness_git,
        "acme/harness"
      )

      serve_harness(adapter, files)
      adapter
    end

    # The linked repository of `linked_harness!/2` ends, so the organisation has no
    # connected repository the list shows.
    defp end_harness_collection! do
      {1, _} =
        Repo.update_all(from(c in Collection, where: c.url == @harness_git),
          set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
        )
    end

    defp serve_harness(adapter, files, opts \\ []) do
      Apiary.HarnessReadsFixtures.serve_calls(
        [adapter],
        [
          covered: %{adapter.adapter.id => %{@harness_git => {"G_acme", "R_harness"}}},
          files: files,
          versions: %{"R_harness" => @pin}
        ] ++ opts
      )
    end

    # The calls the stub adapters received since the last drain.
    defp harness_calls do
      receive do
        {:harness_call, path, call} -> [{path, call} | harness_calls()]
      after
        0 -> []
      end
    end

    defp linked_id, do: "linked:" <> Repo.get_by!(Collection, url: @harness_git).public_id

    # The Harness form with a harness repository and acme/harness chosen, its exports read.
    defp pick_repository(lv) do
      lv |> form("#set-up-harness-form", harness: %{choice: "repository"}) |> render_change()
      lv |> form("#set-up-harness-form", harness: %{source: linked_id()}) |> render_change()
      render_async(lv, 2_000)
      lv
    end

    defp ids(lv, selector) do
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("id")
    end

    test "after Model: the two choices, the Qory harness at Always the latest on main; Continue saves it",
         ctx do
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      workspace = ctx.scope.workspace

      assert has_element?(lv, "h1", "Which harness do runs in #{workspace.name} use?")

      assert [
               {"Model", _state},
               {"Harness", :current},
               {"Machines", :to_come},
               {"Test run", :to_come}
             ] = lv |> set_up_group() |> Enum.take(-4)

      refute has_element?(lv, "#harness-intro")
      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      assert words(lv, "#harness-choice-qory") == "Qory harness"

      assert ["harness-choice-qory", "harness-choice-repository"] ==
               ids(lv, "#harness-choice > label")

      assert words(lv, "#harness-choice-repository") == "A harness repository"

      # Version: Always the latest on main, chosen, or A fixed version, as a harness
      # repository has them.
      assert words(lv, "#harness-qory-version legend") == "Version"
      assert has_element?(lv, "#harness-qory-version-branch[checked]")
      assert has_element?(lv, ~s(#harness-qory-branch[value="main"]))

      assert words(lv, ~s(label[for="harness-qory-version-branch"])) ==
               "Always the latest on"

      refute has_element?(lv, "#harness-qory-version-fixed[disabled]")
      refute has_element?(lv, "#harness-qory-version-fixed[checked]")
      assert words(lv, ~s(label[for="harness-qory-version-fixed"])) == "A fixed version"
      assert has_element?(lv, ~s(#harness-qory-fixed[placeholder="tag or commit"]))
      refute has_element?(lv, "#harness-qory-version-none")

      # A workspace with no destination lists none.
      refute has_element?(lv, "#harness-targets")
      refute has_element?(lv, "#harness-repository")

      assert words(lv, "#set-up-later") ==
               "You can change this later in Workspace settings › Harness."

      # About harnesses has the five paragraphs, and no text the step dropped shows.
      assert words(lv, "#set-up-context-h") == "About harnesses"

      assert for(id <- ids(lv, "#set-up-context p"), do: words(lv, "##{id}")) == @about

      html = render(lv)
      for text <- @removed, do: refute(html =~ text, text)

      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)
      assert_patch(lv, ~p"/#{ctx.organisation}/#{workspace}/set-up/machines")

      assert %Apiary.Stacks.Stack{choice: :qory, version_kind: :branch, version_name: "main"} =
               Apiary.Stacks.choice(workspace)

      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      assert {"Harness", :current} in set_up_group(lv)
      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      assert has_element?(lv, "#harness-qory-version-branch[checked]")
      row = Apiary.Stacks.choice(workspace)

      # The saved choice, sent again, goes on with no save.
      lv |> form("#set-up-harness-form") |> render_submit()
      assert_patch(lv, ~p"/#{ctx.organisation}/#{workspace}/set-up/machines")
      assert Apiary.Stacks.choice(workspace).updated_at == row.updated_at
    end

    test "a choice that is no longer offered saves nothing", ctx do
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_click(lv, "save_harness", %{"harness" => %{"choice" => "target_file"}})
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "a fixed version of the Qory harness its repository does not have saves nothing, with the words of the missing ref",
         ctx do
      {:ok, lv, _html} = live(ctx.conn, ctx.path)

      render_click(lv, "save_harness", %{
        "harness" => %{"choice" => "qory", "qory_version" => "fixed", "qory_fixed" => "v1"}
      })

      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "Set a branch, tag or commit that exists. " <>
                 "https://github.com/qoryai/harness has no tag or commit v1."

      assert has_element?(lv, ~s(#set-up-harness-refusal[data-reason="qory_ref_missing"]))
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "a fixed version of the Qory harness with no name saves nothing", ctx do
      {:ok, lv, _html} = live(ctx.conn, ctx.path)

      render_click(lv, "save_harness", %{
        "harness" => %{"choice" => "qory", "qory_version" => "fixed", "qory_fixed" => " "}
      })

      render_async(lv, 2_000)
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "the organisation's shared harness shows as the saved choice, and Continue goes on",
         ctx do
      {:ok, _row} = Apiary.Stacks.Sources.choose(ctx.scope, :qory, shared: true)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)

      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      # The core shows no setting to share a harness, so it lists no shared harness.
      refute has_element?(lv, "#harness-choice-shared-group")
      refute render(lv) =~ "Shared in"

      # The saved choice goes on with no save.
      lv |> form("#set-up-harness-form") |> render_submit()

      assert_patch(
        lv,
        ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/machines"
      )

      # The workspace has no choice row: it takes the shared one.
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    # The Qory harness row and its Version, as the step draws them.
    defp qory_row(lv) do
      for selector <- ["#harness-choice-qory", "#harness-qory-version"],
          do: lv |> element(selector) |> render()
    end

    test "the Qory harness row is the same with no shared harness, a shared Qory harness, a shared harness repository, and a workspace's Qory harness under a shared Qory harness",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)

      path = fn workspace ->
        ~p"/#{ctx.organisation}/#{workspace}/set-up/harness"
      end

      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      plain = qory_row(lv)
      refute has_element?(lv, "#set-up-harness-everywhere")

      # The organisation shares the Qory harness: one workspace reuses it, and another
      # workspace has a saved Qory harness choice.
      {:ok, _shared} = Apiary.Stacks.Sources.choose(ctx.scope, :qory, shared: true)
      reuses = workspace_fixture(ctx.organisation, "Second")
      saved = workspace_fixture(ctx.organisation, "Third")
      {:ok, _row} = Apiary.Stacks.Sources.choose(%{ctx.scope | workspace: saved}, :qory)

      for workspace <- [reuses, saved] do
        {:ok, lv, _html} = live(ctx.conn, path.(workspace))
        assert qory_row(lv) == plain
        refute render(lv) =~ "every workspace"
        refute has_element?(lv, "#harness-choice-shared")
        refute has_element?(lv, "#set-up-harness-everywhere")
      end

      # The organisation shares a harness repository: the Qory harness row, once chosen.
      share_repository!(ctx)
      {:ok, lv, _html} = live(ctx.conn, path.(reuses))
      assert has_element?(lv, "#harness-choice-shared-radio[checked]")
      assert has_element?(lv, "#set-up-harness-everywhere")
      lv |> form("#set-up-harness-form", harness: %{choice: "qory"}) |> render_change()
      assert qory_row(lv) == plain
      refute has_element?(lv, "#set-up-harness-everywhere")
    end

    test "with the setting shown, a shared Qory harness is the Qory harness row with its Version and no setting; Continue saves nothing",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      {:ok, _row} = Apiary.Stacks.Sources.choose(ctx.scope, :qory, shared: true)
      second = workspace_fixture(ctx.organisation, "Second")
      path = ~p"/#{ctx.organisation}/#{second}/set-up/harness"
      {:ok, lv, _html} = live(ctx.conn, path)

      refute has_element?(lv, "#harness-choice-shared-group")
      refute has_element?(lv, "#harness-choice-shared")
      refute render(lv) =~ "Shared in"
      refute render(lv) =~ "every workspace"
      refute render(lv) =~ "fe3b3ab"

      assert words(lv, "#harness-choice-qory") == "Qory harness"
      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      refute has_element?(lv, "#harness-choice-repository-radio[checked]")
      assert has_element?(lv, "#harness-qory-version-branch[checked]")

      assert ["harness-choice-qory", "harness-choice-repository"] ==
               ids(lv, "#harness-choice label")

      # With the Qory harness chosen, the setting does not show.
      refute has_element?(lv, "#set-up-harness-everywhere")

      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)
      assert_patch(lv, ~p"/#{ctx.organisation}/#{second}/set-up/machines")
      assert Apiary.Stacks.choice(second) == nil
      assert %{choice: :qory} = Apiary.Stacks.shared(ctx.organisation)
    end

    test "with the setting shown, a shared Qory harness at a tag is the Qory harness row, with no mark and no line",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)

      {:ok, _shared} =
        Apiary.Stacks.put_stack(
          ctx.scope,
          {:organisation, ctx.organisation},
          "extends:\n  git: \"https://github.com/qoryai/harness\"\n  ref: \"v1\"\n  stack: \"core\"\n",
          choice: :qory,
          version: {:tag, "v1"}
        )

      {:ok, lv, _html} = live(ctx.conn, ctx.path)

      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      assert words(lv, "#harness-choice-qory") == "Qory harness"
      refute has_element?(lv, "#harness-choice-shared")
      refute render(lv) =~ "every workspace"
      assert has_element?(lv, "#harness-qory-version")
    end

    test "with the setting shown, a shared harness repository on a branch or at a tag shows its stack, repository and version under its title, with no field",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)

      for {version, line} <- [
            {{:branch, "main"}, "triage · acme/harness · main"},
            {{:tag, "v1"}, "triage · acme/harness · v1"}
          ] do
        {:ok, _shared} =
          Apiary.Stacks.put_stack(
            ctx.scope,
            {:organisation, ctx.organisation},
            "extends:\n  git: \"#{@harness_git}\"\n  ref: \"#{elem(version, 1)}\"\n  stack: \"triage\"\n",
            choice: :repository,
            version: version
          )

        {:ok, lv, _html} = live(ctx.conn, ctx.path)

        assert has_element?(lv, "#harness-choice-shared-radio[checked]")

        assert words(lv, "#harness-choice-shared .q-choice-h") ==
                 "A harness repository · every workspace"

        assert words(lv, "#harness-choice-shared-line") == line
        refute has_element?(lv, "#harness-version")
        refute has_element?(lv, "#harness-qory-version")
        refute has_element?(lv, "#harness-choice-shared-group input[type=text]")
      end
    end

    test "with the setting shown and no shared harness: no heading, the two choices", ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)

      refute has_element?(lv, "#harness-choice-shared-group")
      refute render(lv) =~ "Shared in"
      assert has_element?(lv, "#harness-choice-qory-radio[checked]")

      assert ["harness-choice-qory", "harness-choice-repository"] ==
               ids(lv, "#harness-choice label")
    end

    # The organisation's shared harness: a harness repository's root at the pin, saved
    # with no version, as a save before versions wrote it.
    defp share_repository!(ctx) do
      {:ok, shared} =
        Apiary.Stacks.put_stack(
          ctx.scope,
          {:organisation, ctx.organisation},
          "extends:\n  git: \"#{@harness_git}\"\n  ref: \"#{@pin}\"\n",
          choice: :repository
        )

      shared
    end

    test "with the setting shown, a workspace with a choice sees the shared harness first, not chosen; choosing it removes the workspace's choice",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      second = workspace_fixture(ctx.organisation, "Second")
      {:ok, _row} = Apiary.Stacks.Sources.choose(%{ctx.scope | workspace: second}, :qory)
      share_repository!(ctx)
      path = ~p"/#{ctx.organisation}/#{second}/set-up/harness"
      {:ok, lv, _html} = live(ctx.conn, path)

      assert words(lv, "#harness-choice-shared-h") == "Shared in #{ctx.organisation.name}"

      # The shared harness repository: its stack, repository and version, the commit's
      # first 7 characters.
      assert words(lv, "#harness-choice-shared .q-choice-h") ==
               "A harness repository · every workspace"

      assert words(lv, "#harness-choice-shared .q-choice-p") ==
               "qory-stack.yaml · acme/harness · c3c3c3c"

      refute has_element?(lv, "#harness-choice-shared-radio[checked]")
      assert has_element?(lv, "#harness-choice-qory-radio[checked]")

      # The shared harness comes first, then the two choices.
      assert ["harness-choice-shared", "harness-choice-qory", "harness-choice-repository"] ==
               ids(lv, "#harness-choice label")

      lv |> form("#set-up-harness-form", harness: %{choice: "shared"}) |> render_submit()
      assert_patch(lv, ~p"/#{ctx.organisation}/#{second}/set-up/machines")

      assert Apiary.Stacks.choice(second) == nil
      assert %{choice: :repository, shared: true} = Apiary.Stacks.Sources.chosen(second)

      # Back on the step: the shared harness, chosen.
      {:ok, lv, _html} = live(ctx.conn, path)
      assert has_element?(lv, "#harness-choice-shared-radio[checked]")
    end

    test "with the setting shown, a workspace whose choice is the Qory harness under a shared Qory harness sees the Qory harness row chosen; Continue removes the workspace's choice",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      {:ok, _shared} = Apiary.Stacks.Sources.choose(ctx.scope, :qory, shared: true)
      second = workspace_fixture(ctx.organisation, "Second")
      {:ok, _row} = Apiary.Stacks.Sources.choose(%{ctx.scope | workspace: second}, :qory)
      assert %{choice: :qory, shared: false} = Apiary.Stacks.Sources.chosen(second)
      path = ~p"/#{ctx.organisation}/#{second}/set-up/harness"
      {:ok, lv, _html} = live(ctx.conn, path)

      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      assert has_element?(lv, "#harness-qory-version-branch[checked]")
      refute has_element?(lv, "#harness-choice-shared")

      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)
      assert_patch(lv, ~p"/#{ctx.organisation}/#{second}/set-up/machines")

      assert Apiary.Stacks.choice(second) == nil
      assert %{choice: :qory, shared: true} = Apiary.Stacks.Sources.chosen(second)
    end

    # A second workspace with the Qory harness saved at `version`, and its set-up path.
    defp qory_at!(ctx, {_kind, name} = version) do
      second = workspace_fixture(ctx.organisation, "Second")

      {:ok, _row} =
        Apiary.Stacks.Sources.choose(%{ctx.scope | workspace: second}, {:qory, version})

      assert %{version: ^version, pin: ^name} = Apiary.Stacks.Sources.chosen(second)
      {second, ~p"/#{ctx.organisation}/#{second}/set-up/harness"}
    end

    test "with the setting shown, a workspace's Qory harness at another version than the shared Qory harness's is the Qory harness row, chosen at it; Continue keeps it",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      {:ok, _shared} = Apiary.Stacks.Sources.choose(ctx.scope, :qory, shared: true)
      commit = Apiary.QoryHarnessFixture.commit()
      {second, path} = qory_at!(ctx, {:commit, commit})
      row = Apiary.Stacks.choice(second)
      {:ok, lv, _html} = live(ctx.conn, path)

      refute has_element?(lv, "#harness-choice-shared-group")
      refute has_element?(lv, "#harness-choice-shared")
      assert words(lv, "#harness-choice-qory") == "Qory harness"
      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      assert has_element?(lv, "#harness-qory-version-fixed[checked]")
      assert has_element?(lv, ~s(#harness-qory-fixed[value="#{commit}"]))

      assert ["harness-choice-qory", "harness-choice-repository"] ==
               ids(lv, "#harness-choice label")

      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)
      assert_patch(lv, ~p"/#{ctx.organisation}/#{second}/set-up/machines")

      assert Apiary.Stacks.choice(second).updated_at == row.updated_at

      assert %{choice: :qory, version: {:commit, ^commit}, shared: false} =
               Apiary.Stacks.Sources.chosen(second)
    end

    test "with the setting sent, a workspace's Qory harness at the shared Qory harness's version is one row; Continue removes the choice with no refusal",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      {:ok, _shared} = Apiary.Stacks.Sources.choose(ctx.scope, :qory, shared: true)
      %{version: version} = Apiary.Stacks.Sources.shared(ctx.organisation)
      {second, path} = qory_at!(ctx, version)
      {:ok, lv, _html} = live(ctx.conn, path)

      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      refute has_element?(lv, "#harness-choice-shared")
      refute has_element?(lv, "#set-up-harness-everywhere")

      # A tick sent anyway changes nothing.
      render_click(lv, "save_harness", %{
        "harness" => %{
          "choice" => "qory",
          "version" => "branch",
          "branch" => "main",
          "everywhere" => "true"
        }
      })

      render_async(lv, 2_000)
      assert_patch(lv, ~p"/#{ctx.organisation}/#{second}/set-up/machines")
      refute has_element?(lv, "#set-up-harness-refusal")
      assert Apiary.Stacks.choice(second) == nil
      assert %{choice: :qory, shared: true} = Apiary.Stacks.Sources.chosen(second)
    end

    test "with the setting shown and a shared harness repository, a usual choice of a harness repository is saved as the workspace's",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      share_repository!(ctx)
      linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)

      assert has_element?(lv, "#harness-choice-shared-radio[checked]")

      pick_repository(lv)

      lv
      |> form("#set-up-harness-form", harness: %{version: "fixed", fixed: @pin})
      |> render_submit()

      render_async(lv, 2_000)

      assert_patch(
        lv,
        ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/machines"
      )

      assert %{choice: :repository, harness: harness, version_kind: :commit} =
               Apiary.Stacks.choice(ctx.scope.workspace)

      assert harness ==
               "extends:\n  git: \"#{@harness_git}\"\n  ref: \"#{@pin}\"\n  stack: \"triage\"\n"

      assert %{choice: :repository} = Apiary.Stacks.shared(ctx.organisation)
    end

    test "a workspace's choice stays as it is when the organisation shares a harness later",
         ctx do
      {:ok, row} = Apiary.Stacks.Sources.choose(ctx.scope, :qory)
      share_repository!(ctx)

      assert Apiary.Stacks.choice(ctx.scope.workspace).id == row.id

      assert %{choice: :qory, shared: false} =
               Apiary.Stacks.Sources.chosen(ctx.scope.workspace)
    end

    test "without the edition's setting, the step shows no setting to share the harness",
         ctx do
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      refute has_element?(lv, "#set-up-harness-everywhere")

      # A tick sent anyway saves the workspace's choice, and shares nothing.
      render_click(lv, "save_harness", %{
        "harness" => %{"choice" => "qory", "everywhere" => "true"}
      })

      render_async(lv, 2_000)
      assert %{choice: :qory} = Apiary.Stacks.choice(ctx.scope.workspace)
      assert Apiary.Stacks.shared(ctx.organisation) == nil
    end

    test "with the setting shown, it shows for a harness repository only; on, Continue saves the harness the organisation shares",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)

      # With the Qory harness chosen, the setting does not show.
      assert has_element?(lv, "#harness-choice-qory-radio[checked]")
      refute has_element?(lv, "#set-up-harness-everywhere")

      pick_repository(lv)

      assert has_element?(
               lv,
               "#set-up-harness-form label",
               "Available to every workspace in #{ctx.organisation.name}"
             )

      refute has_element?(lv, "#set-up-harness-everywhere[checked]")

      lv
      |> form("#set-up-harness-form", harness: %{everywhere: "true"})
      |> render_submit()

      render_async(lv, 2_000)

      assert_patch(
        lv,
        ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/machines"
      )

      assert %{choice: :repository, version_kind: :branch} =
               Apiary.Stacks.shared(ctx.organisation)

      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
      assert Apiary.WorkspaceSetup.harness?(ctx.scope.workspace)
    end

    test "with the setting shown, a tick sent with the Qory harness saves the workspace's choice and shares nothing",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)

      render_click(lv, "save_harness", %{
        "harness" => %{
          "choice" => "qory",
          "version" => "branch",
          "branch" => "main",
          "everywhere" => "true"
        }
      })

      render_async(lv, 2_000)

      assert %{choice: :qory, version_kind: :branch, version_name: "main"} =
               Apiary.Stacks.choice(ctx.scope.workspace)

      assert Apiary.Stacks.shared(ctx.organisation) == nil
    end

    test "with the setting on, a reused shared harness goes on with no save", ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      shared = share_repository!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)

      assert has_element?(lv, "#harness-choice-shared-radio[checked]")

      lv
      |> form("#set-up-harness-form", harness: %{everywhere: "true"})
      |> render_submit()

      assert_patch(
        lv,
        ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/machines"
      )

      assert Apiary.Stacks.shared(ctx.organisation).updated_at == shared.updated_at
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "while the organisation shares a harness, sharing another is refused with the fix first",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      shared = share_repository!(ctx)
      linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      assert has_element?(lv, "#harness-choice-shared-radio[checked]")

      assert words(lv, "#harness-choice-shared .q-choice-h") ==
               "A harness repository · every workspace"

      assert words(lv, "#harness-choice-shared .q-choice-p") ==
               "qory-stack.yaml · acme/harness · c3c3c3c"

      pick_repository(lv)

      lv
      |> form("#set-up-harness-form", harness: %{everywhere: "true"})
      |> render_submit()

      render_async(lv, 2_000)

      assert has_element?(lv, ~s(#set-up-harness-refusal[data-reason="shared"]))

      assert words(lv, "#set-up-harness-refusal") ==
               "Choose the shared harness, or turn off “Available to every workspace in " <>
                 "#{ctx.organisation.name}”. #{ctx.organisation.name} shares a harness already."

      assert Apiary.Stacks.shared(ctx.organisation).id == shared.id
      assert Apiary.Stacks.shared(ctx.organisation).choice == :repository
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil

      # With the setting off, the same choice is the workspace's.
      lv
      |> form("#set-up-harness-form", harness: %{everywhere: "false"})
      |> render_submit()

      render_async(lv, 2_000)

      assert %{choice: :repository} = Apiary.Stacks.choice(ctx.scope.workspace)
    end

    test "while the organisation shares the Qory harness, sharing a harness repository replaces it",
         ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
      {:ok, shared} = Apiary.Stacks.Sources.choose(ctx.scope, :qory, shared: true)
      second = workspace_fixture(ctx.organisation, "Second")
      linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      refute has_element?(lv, "#harness-choice-shared")

      pick_repository(lv)

      lv
      |> form("#set-up-harness-form", harness: %{everywhere: "true"})
      |> render_submit()

      render_async(lv, 2_000)

      assert_patch(
        lv,
        ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/machines"
      )

      assert %{id: id, choice: :repository, version_kind: :branch} =
               Apiary.Stacks.shared(ctx.organisation)

      assert id == shared.id
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil

      for workspace <- [ctx.scope.workspace, second] do
        assert %{choice: :repository, git: @harness_git, shared: true} =
                 Apiary.Stacks.Sources.chosen(workspace)
      end
    end

    test "a harness repository with one stack: Repository lists the connected repositories with no read, the stack is chosen, and Continue saves the branch",
         ctx do
      adapter = linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      harness_calls()

      lv |> form("#set-up-harness-form", harness: %{choice: "repository"}) |> render_change()

      # Repository is a choice with a search box and no repository chosen; listing them
      # made no call.
      assert words(lv, "#harness-source-label") == "Repository"
      assert has_element?(lv, "button#harness-source.is-prompt", "Find a repository")
      assert has_element?(lv, ~s(#harness-source-search[placeholder="Find a repository"]))

      assert has_element?(
               lv,
               ~s|#harness-source-options input[value="#{linked_id()}"]:not([checked])|
             )

      refute has_element?(lv, "#harness-source-none")
      assert harness_calls() == []
      refute has_element?(lv, "#harness-stack")
      assert has_element?(lv, "#set-up-continue[disabled]")

      # Version: the latest on main, chosen; a fixed version with its placeholder.
      assert words(lv, "#harness-version legend") == "Version"
      assert has_element?(lv, "#harness-version-branch[checked]")
      assert words(lv, ~s(label[for="harness-version-branch"])) == "Always the latest on"
      assert has_element?(lv, "#harness-branch[value=main]")
      assert words(lv, ~s(label[for="harness-version-fixed"])) == "A fixed version"
      assert has_element?(lv, ~s(#harness-fixed[placeholder="tag or commit"]))

      # A pick reads the repository's exports, and its one stack is chosen.
      lv |> form("#set-up-harness-form", harness: %{source: linked_id()}) |> render_change()
      render_async(lv, 2_000)

      assert has_element?(lv, "button#harness-source .q-pick-t.mono", "acme/harness")
      assert words(lv, "#harness-stack legend") == "Stack"
      assert has_element?(lv, ~s(#harness-stack input[value="triage"][checked]))

      reads =
        for {"read", call} <- harness_calls(),
            do: {call["path"], call["at"]}

      assert {"harness.yaml", "HEAD"} in reads

      serve_harness(adapter, @one_export)
      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)

      assert_patch(
        lv,
        ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/machines"
      )

      assert %{choice: :repository, harness: harness, version_kind: :branch, version_name: "main"} =
               Apiary.Stacks.choice(ctx.scope.workspace)

      assert harness ==
               "extends:\n  git: \"#{@harness_git}\"\n  ref: \"main\"\n  stack: \"triage\"\n"

      # Back on the step: the repository, its stack and its branch, chosen.
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      assert has_element?(lv, "#harness-choice-repository-radio[checked]")
      assert has_element?(lv, ~s(#harness-source-options input[value="#{linked_id()}"][checked]))
      assert has_element?(lv, ~s(#harness-stack input[value="triage"][checked]))
      assert has_element?(lv, "#harness-version-branch[checked]")
      assert has_element?(lv, "#harness-branch[value=main]")
    end

    test "a harness repository with two stacks: none is chosen until the person picks one",
         ctx do
      files =
        @one_export
        |> Map.put({"R_harness", "harness.yaml"}, "exports:\n  stacks: [triage, review]\n")
        |> Map.put({"R_harness", "stacks/review/qory-stack.yaml"}, @root_stack)

      linked_harness!(ctx, files)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      assert has_element?(lv, ~s|#harness-stack input[value="triage"]:not([checked])|)
      assert has_element?(lv, ~s|#harness-stack input[value="review"]:not([checked])|)
      assert has_element?(lv, "#set-up-continue[disabled]")

      lv |> form("#set-up-harness-form", harness: %{stack: "review"}) |> render_change()
      refute has_element?(lv, "#set-up-continue[disabled]")

      lv
      |> form("#set-up-harness-form", harness: %{version: "branch", branch: "release"})
      |> render_submit()

      render_async(lv, 2_000)

      assert %{harness: harness, version_kind: :branch, version_name: "release"} =
               Apiary.Stacks.choice(ctx.scope.workspace)

      assert harness =~ ~s(stack: "review")
    end

    test "a harness repository that exports no stack: the line in place of Stack, and Continue stays off",
         ctx do
      linked_harness!(ctx, %{{"R_harness", "qory-stack.yaml"} => @root_stack})
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      assert words(lv, "#harness-stack-none") ==
               "acme/harness exports no stack. Add a qory.yaml or harness.yaml at its root " <>
                 "that lists the stack under exports."

      refute has_element?(lv, "#harness-stack")
      assert has_element?(lv, "#set-up-continue[disabled]")

      lv |> form("#set-up-harness-form") |> render_submit()
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "a fixed version: a full commit id saves as a commit, any other name as a tag",
         ctx do
      adapter = linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      lv
      |> form("#set-up-harness-form",
        harness: %{version: "fixed", fixed: String.upcase(@pin)}
      )
      |> render_submit()

      render_async(lv, 2_000)

      assert %{version_kind: :commit, version_name: @pin} =
               Apiary.Stacks.choice(ctx.scope.workspace)

      serve_harness(adapter, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)

      # The saved commit shows in its field.
      assert has_element?(lv, "#harness-version-fixed[checked]")
      assert has_element?(lv, "#harness-fixed[value=#{@pin}]")

      lv
      |> form("#set-up-harness-form", harness: %{version: "fixed", fixed: "v2"})
      |> render_submit()

      render_async(lv, 2_000)

      assert %{version_kind: :tag, version_name: "v2", harness: harness} =
               Apiary.Stacks.choice(ctx.scope.workspace)

      assert harness =~ ~s(ref: "v2")
    end

    test "a tag or a branch the read does not find, or that is no version: correct it", ctx do
      adapter = linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      # A ref under refs/ that is no branch or tag breaks the save rule of refs.
      lv
      |> form("#set-up-harness-form", harness: %{version: "fixed", fixed: "refs/pull/1/head"})
      |> render_submit()

      render_async(lv, 2_000)

      assert has_element?(lv, "#set-up-harness-refusal[data-reason=invalid]")

      assert words(lv, "#set-up-harness-refusal") ==
               "Correct the version: give a branch or tag name, refs/heads/<name>, " <>
                 "refs/tags/<name> or a full commit id. People without write access can " <>
                 "change other refs, such as a pull request's."

      # A ref that is no version a read takes.
      lv |> form("#set-up-harness-form", harness: %{fixed: "v 9"}) |> render_submit()
      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "Correct the version: a branch, tag or commit name has 1 to 255 letters, " <>
                 "digits, dots, underscores, slashes and hyphens, and no spaces."

      # The read finds no tag v9, and no branch no-such.
      serve_harness(adapter, @one_export,
        refuse_at: %{"v9" => "version_not_found", "no-such" => "version_not_found"}
      )

      lv |> form("#set-up-harness-form", harness: %{fixed: "v9"}) |> render_submit()
      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "acme/harness has no branch, tag or commit named v9. Correct the version."

      lv
      |> form("#set-up-harness-form", harness: %{version: "branch", branch: "no-such"})
      |> render_submit()

      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "acme/harness has no branch, tag or commit named no-such. Correct the version."

      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "a stack the walk finds no stack file for: add it, and nothing saved", ctx do
      files = Map.delete(@one_export, {"R_harness", "stacks/triage/qory-stack.yaml"})
      linked_harness!(ctx, files)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "acme/harness lists the stack triage under exports, but stacks/triage has no " <>
                 "qory-stack.yaml. Add that file."

      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "a repository whose exports cannot be read shows the reason under Repository", ctx do
      adapter = linked_harness!(ctx, %{})
      Apiary.HarnessReadsFixtures.serve_calls([adapter], covered: %{}, files: %{})
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      org = ctx.organisation.name

      assert words(lv, "#harness-stack-error") ==
               "Owners and admins of #{org} connect an integration that covers acme/harness " <>
                 "in Organisation settings › Integrations. acme/harness is not public, or does not exist, and no connection of #{org} " <>
                 "reaches it."

      assert has_element?(lv, "#set-up-continue[disabled]")
    end

    test "a repository its adapter cannot be reached for: try again, with the adapter's name",
         ctx do
      adapter = linked_harness!(ctx, @one_export)
      serve_harness(adapter, @one_export, down: true)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      assert words(lv, "#harness-stack-error") ==
               "Qory Apiary could not connect to the #{Apiary.Adapters.title(adapter.adapter)} " <>
                 "adapter. Try again. If it repeats, contact support."

      assert has_element?(lv, "#set-up-continue[disabled]")
    end

    test "a repository whose harness.yaml is not valid: correct the file", ctx do
      linked_harness!(ctx, %{{"R_harness", "harness.yaml"} => "exports: [triage\n"})
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      assert words(lv, "#harness-stack-error") ==
               "Correct harness.yaml in acme/harness: is not valid YAML."

      assert has_element?(lv, "#set-up-continue[disabled]")
    end

    # A read task that raises reports `{:exit, reason}` to the page, which shows
    # `:exited`'s words. A stub cannot make the read task raise: each call runs in a task
    # under `Apiary.Adapters.Calls.Supervisor`, and a raise there is an unreachable adapter.
    test "a read whose task exits: try again" do
      assert read_words(:exited, %{label: "acme/harness"}, "Acme") ==
               "Qory Apiary could not read acme/harness because of an error in Qory Apiary. Try " <>
                 "again. If it repeats, contact support."
    end

    # The walk's failures of a save, as `Apiary.Harnesses.Walk.pin_base/3` returns them.
    # A failure's `source` is the chosen address for the chosen source, and for a module
    # that the base's qory-stack.yaml lists at a local path or at the chosen address; it
    # is the module's address for a module at another address.
    test "a save refused for an address, for the harness's content, or on an error of the walk" do
      source = %{label: "acme/harness", git: @harness_git, narrowing: %{}}
      chosen = "https://code.example.com/acme/harness"

      failure = fn code, shown, rule ->
        {:walk,
         %{
           failure: code,
           source: shown,
           rule: rule,
           adapter: nil,
           adapter_id: nil,
           call_failure: nil
         }}
      end

      words = &refusal_words(&1, source, "main", "Acme")
      harness = "Correct the harness in acme/harness: "

      # A linked source in another letter case than the forge's.
      assert words.(
               failure.(:source_case, "https://code.example.com/Acme/Harness", %{
                 "rule" => "source_case",
                 "values" => %{"canonical" => "https://code.example.com/acme/harness"}
               })
             ) ==
               "Write the harness source as https://code.example.com/acme/harness, the case the forge names it in."

      # A linked source at an address its repository has left.
      assert words.(
               failure.(:source_moved, "https://code.example.com/acme/old-harness", %{
                 "rule" => "source_moved",
                 "values" => %{"canonical" => "https://code.example.com/acme/harness"}
               })
             ) ==
               "Write the harness source as https://code.example.com/acme/harness, its current address on the forge."

      # The chosen source's address or folder, before any call: the form rule it breaks.
      for {rule, line} <- [
            {%{"rule" => "host", "values" => %{}},
             "Correct the address: give a public host name, not an IP address or a local name."},
            {%{"rule" => "host_encoded", "values" => %{}},
             "Correct the address: write the host name without a percent-encoding."}
          ] do
        assert words.(failure.(:invalid, chosen, rule)) == line
      end

      # The folder the chosen source is narrowed to.
      for {rule, path, line} <- [
            {"path", "../x", "Correct the folder: ../x leads out of acme/harness."},
            {"path_form", "a%2f",
             "Correct the folder: write a%2f with / and no backslash or percent sign."}
          ] do
        assert refusal_words(
                 failure.(:invalid, chosen, %{"rule" => rule, "values" => %{"path" => path}}),
                 %{source | narrowing: %{"path" => path}},
                 "main",
                 "Acme"
               ) == line
      end

      for {git, line} <- [
            {"https://a b/c",
             "Correct the address: an address has no space or control character."},
            {"https://user:password@example.com/c",
             "Correct the address: remove the user name and password from it."},
            {"http://example.com/c",
             "Correct the address: start it with https://. Qory Apiary reads harness sources " <>
               "over https only."},
            {"https://example.com/c?q",
             "Correct the address: an address has no query (?) and no fragment (#)."},
            {"https://example.com:99999/c",
             "Correct the address: write it as https://, a host, an optional port and an " <>
               "optional path."}
          ] do
        {message, values} = Apiary.Stacks.Document.source_error(%{"git" => git}, :base)

        rule = %{
          "message" => message,
          "values" => Map.new(values, fn {k, v} -> {to_string(k), v} end)
        }

        assert words.(failure.(:invalid, chosen, rule)) == line
      end

      assert words.(failure.(:scp_form, chosen, nil)) ==
               "Correct the address: write it as https://, a host and a path, not as " <>
                 "user@host:path."

      assert words.(failure.(:credential_in_address, chosen, nil)) ==
               "Correct the address: remove the user name and password from it."

      reads = &read_words(&1, source, "Acme")

      not_covered =
        "Owners and admins of Acme connect an integration that covers acme/harness in " <>
          "Organisation settings › Integrations. acme/harness is not public, or does not " <>
          "exist, and no connection of Acme reaches it."

      assert reads.(:not_covered) == not_covered
      assert words.(failure.(:not_covered, chosen, nil)) == not_covered

      assert words.(failure.(:not_allowed, chosen, nil)) ==
               "Contact support to make acme/harness available to Acme."

      # A module the chosen stack lists, at another address: the walk failed on that
      # module, so the words name it, not the chosen source.
      tools = "https://github.example.com/example-org/tools"

      assert words.(failure.(:not_allowed, tools, nil)) ==
               "Contact support to make #{tools} available to Acme."

      assert words.(failure.(:not_covered, tools, nil)) ==
               "Owners and admins of Acme connect an integration that covers #{tools} in " <>
                 "Organisation settings › Integrations. #{tools} is not public, or does not " <>
                 "exist, and no connection of Acme reaches it."

      # An address the person typed is the person's to correct; a connected repository's
      # or an assignment's is not.
      assert read_words(
               {:unreadable, :address},
               Map.put(source, :kind, :address),
               "Acme"
             ) ==
               "Correct the address: write it as https://, a host, an optional port and an " <>
                 "optional path."

      assert reads.({:unreadable, :address}) ==
               "Contact support to correct the address of acme/harness: an address is " <>
                 "https://, a host, an optional port and an optional path."

      # A folder comes from an assignment alone.
      assert reads.({:unreadable, :path, "../x/qory-stack.yaml"}) ==
               "Contact support to correct the folder of acme/harness: a folder is a relative " <>
                 "path with no empty, . or .. part, at most 1,024 characters long."

      assert reads.({:unreadable, :version, "v 9"}) ==
               "Correct the version: a branch, tag or commit name has 1 to 255 letters, digits, " <>
                 "dots, underscores, slashes and hyphens, and no spaces."

      assert read_words(
               {:unreadable, :version, "v 9"},
               Map.put(source, :kind, :assigned),
               "Acme"
             ) ==
               "Contact support to correct the version of acme/harness: a branch, tag or " <>
                 "commit name has 1 to 255 letters, digits, dots, underscores, slashes and " <>
                 "hyphens, and no spaces."

      # A module's address, folder or ref, which the harness document lists.
      assert words.(
               failure.(:invalid, "https://localhost/acme/x", %{
                 "rule" => "host",
                 "values" => %{}
               })
             ) ==
               harness <> "its host is an IP address or a local name: give a public host name."

      assert words.(
               failure.(:invalid, "http://code.example.com/acme/x", %{
                 "message" =>
                   "write %{source} as an https address: Qory Apiary fetches harness sources " <>
                     "over https only",
                 "values" => %{"source" => "http://code.example.com/acme/x"}
               })
             ) ==
               harness <>
                 "write http://code.example.com/acme/x as an https address: Qory Apiary " <>
                 "fetches harness sources over https only."

      assert words.(failure.(:scp_form, "code.example.com:acme/x", nil)) ==
               harness <> "it lists a module at an SSH address: give the module's https address."

      assert words.(failure.(:credential_in_address, "https://code.example.com/acme/x", nil)) ==
               harness <>
                 "it lists a module address with a credential in it: remove the credential."

      assert words.(
               failure.(:invalid, "https://code.example.com/acme/x", %{
                 "message" =>
                   "write the ref %{ref} as HEAD, a branch or tag name, refs/heads/<name>, " <>
                     "refs/tags/<name> or a full commit id: people without write access can " <>
                     "change other refs, such as a pull request's",
                 "values" => %{"ref" => "refs/pull/1/head"}
               })
             ) ==
               harness <>
                 "write the ref refs/pull/1/head as HEAD, a branch or tag name, " <>
                 "refs/heads/<name>, refs/tags/<name> or a full commit id: people without " <>
                 "write access can change other refs, such as a pull request's."

      # A module's local path in the chosen source, which leaves it.
      assert words.(
               failure.(:invalid, chosen, %{
                 "rule" => "path",
                 "values" => %{"path" => "../../../x"}
               })
             ) == harness <> "the path ../../../x leads out of its source."

      # A module at the chosen address with a ref no read takes: the module's ref, which
      # the chosen version is not.
      assert words.(failure.(:invalid, chosen, %{"rule" => "ref", "values" => %{"ref" => "v 9"}})) ==
               harness <>
                 "the ref v 9 is not a version: 1 to 255 letters, digits, dots, underscores, " <>
                 "slashes and hyphens."

      # A version a read found no version for, after a call.
      assert words.(
               failure.(:invalid, "https://code.example.com/acme/x", %{
                 "rule" => "version",
                 "values" => %{"ref" => "v9"}
               })
             ) == harness <> "its ref is no version of its source."

      assert words.(failure.(:invalid, chosen, %{"rule" => "size", "values" => %{"n" => 65_536}})) ==
               harness <> "it is larger than 65536 bytes as JSON."

      n = Apiary.Harnesses.Walk.max_links()

      assert words.(failure.(:too_many, nil, nil)) ==
               "Correct the harness in acme/harness: take its private harness sources from at " <>
                 "most #{n} accounts and assigned repositories."

      assert words.(failure.(:no_harness, nil, nil)) ==
               harness <> "it has no harness file and no harness is set."

      # A save check's message that is a sentence: one "." at the end of the line, in the
      # harness's words and in a file's.
      flat =
        "Write bind by kind, then by role, such as " <>
          "bind: {agents: {developer: web-developer}}: %{key} is a flat key."

      flat_words =
        "Write bind by kind, then by role, such as " <>
          "bind: {agents: {developer: web-developer}}: agents/developer is a flat key."

      assert words.(
               failure.(:invalid, "https://code.example.com/acme/x", %{
                 "message" => flat,
                 "values" => %{"key" => "agents/developer"}
               })
             ) == harness <> flat_words

      assert words.(
               failure.(:invalid, chosen, %{
                 "rule" => "yaml",
                 "values" => %{"file" => "harness.yaml"},
                 "message" => flat,
                 "message_values" => %{"key" => "agents/developer"}
               })
             ) == "Correct harness.yaml in acme/harness: " <> flat_words

      assert words.(failure.(:walk_error, nil, nil)) ==
               "Qory Apiary could not read acme/harness because of an error in Qory Apiary. Try " <>
                 "again. If it repeats, contact support."

      # A stack the chosen source does not export, or has no stack file for; a module's.
      assert words.(
               failure.(:invalid, chosen, %{"rule" => "no_export", "values" => %{"name" => "web"}})
             ) ==
               "acme/harness exports no stack named web. List it under exports in the " <>
                 "qory.yaml or harness.yaml at its root."

      assert words.(
               failure.(:invalid, chosen, %{
                 "rule" => "no_stack_file",
                 "values" => %{"path" => "stacks/web/qory-stack.yaml"}
               })
             ) ==
               "acme/harness lists the stack web under exports, but stacks/web has no " <>
                 "qory-stack.yaml. Add that file."

      assert words.(
               failure.(:invalid, chosen, %{
                 "rule" => "no_stack_file",
                 "values" => %{"path" => "qory-stack.yaml"}
               })
             ) ==
               "acme/harness exports no stack. Add a qory.yaml or harness.yaml at its root " <>
                 "that lists the stack under exports."

      assert words.(
               failure.(:invalid, "https://code.example.com/acme/x", %{
                 "rule" => "no_export",
                 "values" => %{"name" => "web"}
               })
             ) == harness <> "it exports no stack web."
    end

    # The words of each read reason of `Apiary.Stacks.Sources` the page tests above do
    # not reach through a stub adapter.
    test "a read refused for a stack, a folder, a file or a version: the cause" do
      source = %{label: "acme/harness", git: @harness_git, narrowing: %{"path" => "stacks/web"}}
      reads = &read_words(&1, source, "Acme")

      assert reads.({:no_stack_file, "stacks/web/qory-stack.yaml"}) ==
               "acme/harness has no qory-stack.yaml in the folder stacks/web. Add that file."

      assert reads.({:stack_path, "harness.yaml", "web", "../stacks/web/qory-stack.yaml"}) ==
               "acme/harness lists the stack web under exports at " <>
                 "../stacks/web/qory-stack.yaml, a path Qory Apiary does not read. Correct " <>
                 "exports in harness.yaml: a path is relative and has no empty, . or .. part."

      assert reads.({:no_version, "v9"}) ==
               "acme/harness has no branch, tag or commit named v9. Correct the version."

      # A version an instance admin assigned, which no field on the page changes.
      assigned = Map.merge(source, %{kind: :assigned, ref: "v9"})

      assert read_words({:no_version, "v9"}, assigned, "Acme") ==
               "acme/harness has no branch, tag or commit named v9. Contact support to correct " <>
                 "the version of this harness source."

      # A read at HEAD of a repository with no commit.
      assert reads.(:no_commit) ==
               "acme/harness has no commit yet. Push a commit with a qory.yaml or harness.yaml " <>
                 "at its root that lists the stack under exports."

      # A read with no time left before it read every file, not a call with no answer.
      late = %{adapter: "GitHub", cause: :late, code: nil, seconds: 30, refusal: nil}

      assert reads.({:call, late}) ==
               "Qory Apiary stopped reading acme/harness after 30 seconds, before it read " <>
                 "every file. Try again."

      walk = %{failure: :adapter_unavailable, call_cause: :late, call: late}

      assert refusal_words({:walk, walk}, source, "main", "Acme") ==
               "Qory Apiary stopped reading acme/harness after 30 seconds, before it read " <>
                 "every file. Try again."

      assert reads.({:not_text, "harness.yaml"}) ==
               "Correct harness.yaml in acme/harness: it is not UTF-8 text of at most 256 KiB " <>
                 "without a NUL character."
    end

    # The words of each cause of a failed call (`Apiary.Stacks.Sources.call/3`), with no
    # address, host or IP of the instance's set-up.
    test "a call to an adapter that failed: its cause and who fixes it" do
      source = %{label: "acme/harness", git: @harness_git, narrowing: %{}}

      call = fn cause, code ->
        {:call, %{adapter: "GitHub", cause: cause, code: code, seconds: nil}}
      end

      reads = &read_words(&1, source, "Acme")

      assert reads.({:call, %{adapter: "GitHub", cause: :timeout, code: nil, seconds: 10}}) ==
               "The GitHub adapter did not answer within 10 seconds. Try again. If it repeats, " <>
                 "contact support."

      for {cause, code, line} <- [
            {:no_address, nil, "Contact support: Qory Apiary could not call the GitHub adapter."},
            {:unauthorized, nil,
             "The GitHub adapter did not accept the call from Qory Apiary. Try again. If it " <>
               "repeats, contact support."},
            {:refused, "unsupported_contract_version",
             "Contact support: Qory Apiary could not call the GitHub adapter."},
            {:refused, "invalid_request",
             "Contact support: Qory Apiary could not call the GitHub adapter."},
            {:refused, "source_unavailable",
             "The GitHub adapter could not read acme/harness. Try again."},
            {:invalid_answer, nil,
             "Qory Apiary did not accept the answer of the GitHub adapter. Try again. If it " <>
               "repeats, contact support."},
            {:too_large, nil, "Contact support: Qory Apiary could not call the GitHub adapter."}
          ] do
        assert reads.(call.(cause, code)) == line
      end

      for {refusal, line} <- [
            {{:address, :link_local},
             "Contact support: Qory Apiary could not call the GitHub adapter."},
            {:form, "Contact support: Qory Apiary could not call the GitHub adapter."},
            {:public_host, "Contact support: Qory Apiary could not call the GitHub adapter."}
          ] do
        not_allowed = %{adapter: "GitHub", cause: :not_allowed, code: nil, seconds: nil}
        assert reads.({:call, Map.put(not_allowed, :refusal, refusal)}) == line
      end

      # The kind of the address is in the call's log line, not on the page.
      for kind <- [:metadata, :unspecified, :multicast, :broadcast, :reserved, :loopback] do
        call = %{adapter: "GitHub", cause: :not_allowed, code: nil, seconds: nil}

        assert reads.({:call, Map.put(call, :refusal, {:address, kind})}) ==
                 "Contact support: Qory Apiary could not call the GitHub adapter."
      end

      # A save's walk at a call that failed has the same words.
      walk =
        {:walk,
         %{
           failure: :adapter_failed,
           source: nil,
           rule: nil,
           adapter: "github",
           adapter_id: nil,
           call_failure: nil,
           call: %{adapter: "GitHub", cause: :too_large, code: nil, seconds: nil}
         }}

      assert refusal_words(walk, source, "main", "Acme") ==
               "Contact support: Qory Apiary could not call the GitHub adapter."
    end

    test "a save whose walk cannot reach the adapter or reads a file that is not valid: the cause, and nothing saved",
         ctx do
      adapter = linked_harness!(ctx, @one_export)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      serve_harness(adapter, @one_export, down: true)
      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "Qory Apiary could not connect to the #{Apiary.Adapters.title(adapter.adapter)} " <>
                 "adapter. Try again. If it repeats, contact support."

      files =
        Map.put(@one_export, {"R_harness", "stacks/triage/qory-stack.yaml"}, "modules: [core\n")

      serve_harness(adapter, files)
      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "Correct qory-stack.yaml in acme/harness: is not valid YAML."

      files = Map.put(@one_export, {"R_harness", "stacks/triage/qory-stack.yaml"}, "modules: 7\n")
      serve_harness(adapter, files)
      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "Correct qory-stack.yaml in acme/harness: it lists no modules: a qory-stack.yaml " <>
                 "lists at least one module, each a mapping."

      refuse = Map.new(["HEAD", "main", @pin], &{&1, "internal"})
      serve_harness(adapter, @one_export, refuse_at: refuse)
      lv |> form("#set-up-harness-form") |> render_submit()
      render_async(lv, 2_000)

      assert words(lv, "#set-up-harness-refusal") ==
               "Contact support: Qory Apiary could not call the " <>
                 "#{Apiary.Adapters.title(adapter.adapter)} adapter."

      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end

    test "a repository whose call is refused, or whose exports are not valid: the cause", ctx do
      adapter = linked_harness!(ctx, @one_export)
      serve_harness(adapter, @one_export, refuse_at: %{"HEAD" => "internal"})
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      assert words(lv, "#harness-stack-error") ==
               "Contact support: Qory Apiary could not call the " <>
                 "#{Apiary.Adapters.title(adapter.adapter)} adapter."

      serve_harness(adapter, %{{"R_harness", "harness.yaml"} => "exports: 7\n"})
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_repository(lv)

      assert words(lv, "#harness-stack-error") ==
               "Correct the exports section of harness.yaml in acme/harness: write stacks as a " <>
                 "list of stack names, and dir, if there is one, as a folder name or as the " <>
                 "names of a stacks folder and a modules folder."

      assert has_element?(lv, "#set-up-continue[disabled]")
    end

    test "with no connected repository, Repository has none to choose, a line under it shows how to get one, and Continue stays off",
         ctx do
      linked_harness!(ctx, %{})
      end_harness_collection!()
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)

      lv |> form("#set-up-harness-form", harness: %{choice: "repository"}) |> render_change()

      assert has_element?(lv, "button#harness-source[disabled]")
      refute has_element?(lv, "#harness-source-options input")
      refute render(lv) =~ "No connected repository"

      assert words(lv, "#harness-source-none") ==
               "#{ctx.organisation.name} has no connected repository. Connect a work source " <>
                 "to pick one."

      assert has_element?(lv, "#set-up-continue[disabled]")

      # The Qory harness stays a choice, and Continue saves it.
      lv |> form("#set-up-harness-form", harness: %{choice: "qory"}) |> render_submit()
      render_async(lv, 2_000)
      assert %{choice: :qory} = Apiary.Stacks.choice(ctx.scope.workspace)
    end

    test "an adapter whose call address Qory Apiary does not call: one line at Repository before any pick, with no address",
         ctx do
      adapter = linked_harness!(ctx, @one_export)
      title = Apiary.Adapters.title(adapter.adapter)

      for {call_url, instance_id, cause, line} <- [
            {nil, nil, "no_address",
             "Contact support: Qory Apiary could not read the repositories of the #{title} " <>
               "adapter."},
            {"https://code-host.example.org/calls/", "instance-1", "not_placed",
             "Contact support: Qory Apiary could not read the repositories of the #{title} " <>
               "adapter."}
          ] do
        {1, _} =
          Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^adapter.adapter.id),
            set: [call_url: call_url, call_instance_id: instance_id]
          )

        {:ok, lv, _html} = live(ctx.conn, ctx.path)
        render_async(lv, 2_000)
        lv |> form("#set-up-harness-form", harness: %{choice: "repository"}) |> render_change()

        id = "#harness-source-unplaced-#{adapter.adapter.public_id}-#{cause}"
        assert words(lv, id) == line
        refute has_element?(lv, "#harness-source-none")
        refute render(lv) =~ "code-host.example.org"
      end
    end

    test "two adapters with no call address: a line for each, with its id", ctx do
      adapter = linked_harness!(ctx, @one_export)
      other = Apiary.HarnessReadsFixtures.call_adapter_fixture()
      {connection, _nonce} = connection_fixture(ctx.scope, other.adapter, :listed)

      Apiary.HarnessReadsFixtures.harness_collection_fixture(
        connection,
        @team_git,
        "example-org/team-harness"
      )

      {2, _} =
        Repo.update_all(
          from(n in Apiary.Nodes.Node, where: n.id in ^[adapter.adapter.id, other.adapter.id]),
          set: [call_url: nil, call_instance_id: nil]
        )

      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      lv |> form("#set-up-harness-form", harness: %{choice: "repository"}) |> render_change()

      for node <- [adapter.adapter, other.adapter] do
        assert words(lv, "#harness-source-unplaced-#{node.public_id}-no_address") ==
                 "Contact support: Qory Apiary could not read the repositories of the " <>
                   "#{Apiary.Adapters.title(node)} adapter."
      end
    end

    test "an instance whose public address has no host: a line for each adapter, before any pick" do
      form = Phoenix.Component.to_form(%{"choice" => "repository"}, as: :harness)

      html =
        render_component(&ApiaryWeb.HarnessComponents.choices/1,
          form: form,
          linked: [],
          organisation: "Acme",
          workspace_name: "Main",
          unplaced: [
            %{id: "qn_a", adapter: "GitHub", cause: :no_instance_host},
            %{id: "qn_b", adapter: "Tracker", cause: :no_instance_host}
          ]
        )

      for {id, adapter} <- [{"qn_a", "GitHub"}, {"qn_b", "Tracker"}] do
        assert html
               |> LazyHTML.from_fragment()
               |> LazyHTML.query("#harness-source-unplaced-#{id}-no_instance_host")
               |> LazyHTML.text()
               |> String.split()
               |> Enum.join(" ") ==
                 "Contact support: Qory Apiary could not read the repositories of the #{adapter} " <>
                   "adapter."
      end

      refute html =~ "harness-source-none"
    end

    # A destination of the workspace: a collection with a target, assigned to it, of an
    # adapter with targets.
    defp destination!(ctx) do
      collection = collection_fixture(ctx.scope)
      targets!(adapter_of(collection))
      collection
    end

    defp target_of(collection), do: Apiary.Adapters.Collection.target(collection)

    # The options of a destination's Stack select, `{text, value}`, and the chosen value.
    defp row_options(lv, collection) do
      options =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#harness-target-#{collection.public_id}-stack option")

      values = LazyHTML.attribute(options, "value")
      texts = Enum.map(options, &(&1 |> LazyHTML.text() |> String.trim()))
      Enum.zip(texts, values)
    end

    defp row_chosen(lv, collection),
      do: words(lv, "#harness-target-#{collection.public_id}-stack option[selected]")

    defp pick_row(lv, collection, value) do
      lv
      |> form("#harness-target-#{collection.public_id}-form", row: %{stack: value})
      |> render_change()

      lv
    end

    test "a destination's Stack: the workspace's harness, then the Qory harness's stacks; a stack saves at once, and the workspace's harness removes it",
         ctx do
      destination = destination!(ctx)
      elsewhere = collection_fixture(ctx.scope, workspace_id: nil)
      targets!(adapter_of(elsewhere))
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)

      assert words(lv, "#harness-targets-h") == "Repositories"
      refute has_element?(lv, "#harness-targets-line")
      refute has_element?(lv, "#harness-target-#{destination.public_id}-change")
      assert has_element?(lv, "#harness-target-#{destination.public_id}", destination.title)
      refute has_element?(lv, "#harness-target-#{elsewhere.public_id}")

      assert words(lv, ~s(label[for="harness-target-#{destination.public_id}-stack"])) ==
               "Stack"

      assert row_options(lv, destination) == [
               {"Workspace's harness", "default"},
               {"core · Qory harness · main", "workspace:core"},
               {"software · Qory harness · main", "workspace:software"},
               {"authoring · Qory harness · main", "workspace:authoring"},
               {"A stack of another repository…", "other"}
             ]

      assert row_chosen(lv, destination) == "Workspace's harness"

      pick_row(lv, destination, "workspace:core")

      assert row_chosen(lv, destination) == "core · Qory harness · main"

      assert %{choice: :qory, version_kind: :workspace} =
               Apiary.Stacks.target_choice(ctx.scope.workspace, target_of(destination))

      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      assert row_chosen(lv, destination) == "core · Qory harness · main"

      pick_row(lv, destination, "default")
      assert row_chosen(lv, destination) == "Workspace's harness"
      assert Apiary.Stacks.target_choice(ctx.scope.workspace, target_of(destination)) == nil
    end

    test "under a harness repository, a destination's Stack offers the stacks it exports, read at its version",
         ctx do
      files =
        @one_export
        |> Map.put({"R_harness", "harness.yaml"}, "exports:\n  stacks: [triage, review]\n")
        |> Map.put({"R_harness", "stacks/review/qory-stack.yaml"}, @root_stack)

      linked_harness!(ctx, files)
      [harness] = Apiary.Stacks.Sources.repositories(ctx.scope)

      {:ok, _row} =
        Apiary.Stacks.Sources.choose(ctx.scope, {:repository, harness, "triage", {:tag, "v1"}})

      destination = destination!(ctx)
      harness_calls()
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)

      assert {"harness.yaml", "v1"} in for(
               {"read", call} <- harness_calls(),
               do: {call["path"], call["at"]}
             )

      assert row_options(lv, destination) == [
               {"Workspace's harness", "default"},
               {"triage · acme/harness · v1", "workspace:triage"},
               {"review · acme/harness · v1", "workspace:review"},
               {"A stack of another repository…", "other"}
             ]

      pick_row(lv, destination, "workspace:review")
      render_async(lv, 2_000)

      assert row_chosen(lv, destination) == "review · acme/harness · v1"

      assert %{choice: :repository, version_kind: :workspace, harness: harness} =
               Apiary.Stacks.target_choice(ctx.scope.workspace, target_of(destination))

      assert harness =~ ~s(stack: "review")
    end

    test "A stack of another repository…: a connected repository's exported stack at a version, saved",
         ctx do
      linked_harness!(ctx, @one_export)
      destination = destination!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)

      pick_row(lv, destination, "other")
      assert row_chosen(lv, destination) == "A stack of another repository…"
      assert words(lv, "#target_stack_source-label") == "Repository"
      assert has_element?(lv, "#target_stack_source-search")
      assert has_element?(lv, ~s(#target_stack_source-g0 ~ label input[value="#{linked_id()}"]))

      assert has_element?(
               lv,
               ~s(#target_stack_source-g2 ~ label[data-keep="true"] input[value="address"])
             )

      assert has_element?(lv, "#harness-target-save[disabled]")

      lv |> form("#harness-target-form", target_stack: %{source: linked_id()}) |> render_change()
      render_async(lv, 2_000)

      assert has_element?(lv, ~s(#target_stack_stack input[value="triage"][checked]))
      assert has_element?(lv, "#target_stack-version-branch[checked]")

      lv
      |> form("#harness-target-form", target_stack: %{version: "fixed", fixed: "v2"})
      |> render_submit()

      render_async(lv, 2_000)

      refute has_element?(lv, "#harness-target-form")
      assert row_chosen(lv, destination) == "triage · acme/harness · v2"

      assert %{choice: :repository, version_kind: :tag, version_name: "v2", harness: harness} =
               Apiary.Stacks.target_choice(ctx.scope.workspace, target_of(destination))

      assert harness ==
               "extends:\n  git: \"#{@harness_git}\"\n  ref: \"v2\"\n  stack: \"triage\"\n"

      # Cancel closes the form with nothing saved.
      pick_row(lv, destination, "other")
      lv |> element("#harness-target-cancel") |> render_click()
      refute has_element?(lv, "#harness-target-form")
      assert row_chosen(lv, destination) == "triage · acme/harness · v2"
    end

    # A destination's form with acme/harness chosen, its stub serving `files` with `opts`.
    defp row_read(ctx, files, opts \\ []) do
      adapter = linked_harness!(ctx, files)
      serve_harness(adapter, files, opts)
      destination = destination!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_row(lv, destination, "other")
      lv |> form("#harness-target-form", target_stack: %{source: linked_id()}) |> render_change()
      render_async(lv, 2_000)
      {lv, adapter}
    end

    test "A stack of another repository…: a connected repository that exports no stack", ctx do
      {lv, _adapter} = row_read(ctx, %{{"R_harness", "qory-stack.yaml"} => @root_stack})

      assert words(lv, "#target_stack_stack-none") ==
               "acme/harness exports no stack. Add a qory.yaml or harness.yaml at its root " <>
                 "that lists the stack under exports."

      assert has_element?(lv, "#harness-target-save[disabled]")
    end

    test "A stack of another repository…: a connected repository its adapter cannot be reached for",
         ctx do
      {lv, adapter} = row_read(ctx, @one_export, down: true)

      assert words(lv, "#target_stack_stack-error") ==
               "Qory Apiary could not connect to the #{Apiary.Adapters.title(adapter.adapter)} " <>
                 "adapter. Try again. If it repeats, contact support."

      assert has_element?(lv, "#harness-target-save[disabled]")
    end

    test "A stack of another repository…: a connected repository with both root harness files",
         ctx do
      files = Map.put(@one_export, {"R_harness", "qory.yaml"}, "exports:\n  stacks: [triage]\n")
      {lv, _adapter} = row_read(ctx, files)

      assert words(lv, "#target_stack_stack-error") ==
               "Correct harness.yaml in acme/harness: it has both harness.yaml and qory.yaml: " <>
                 "keep one."

      assert has_element?(lv, "#harness-target-save[disabled]")
    end

    test "A stack of another repository…: a public address with no stack", ctx do
      linked_harness!(ctx, %{})
      destination = destination!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_row(lv, destination, "other")

      lv |> form("#harness-target-form", target_stack: %{source: "address"}) |> render_change()

      lv
      |> form("#harness-target-form", target_stack: %{address: @harness_git})
      |> render_change()

      render_async(lv, 2_000)

      assert words(lv, "#harness-target-read-error") ==
               "#{@harness_git} exports no stack. Add a qory.yaml or harness.yaml at its root " <>
                 "that lists the stack under exports."
    end

    test "A stack of another repository…: an assigned source's stack, at the assignment's ref",
         ctx do
      adapter = linked_harness!(ctx, %{})
      instance = Apiary.HarnessReadsFixtures.call_adapter_fixture()
      admin = instance_admin_scope()
      {connection, _nonce} = connection_fixture(admin, instance.adapter, :listed)

      Apiary.HarnessReadsFixtures.live_grant_fixture(
        admin.organisation.id,
        instance.adapter,
        connection,
        "G_i"
      )

      Apiary.HarnessReadsFixtures.serve_calls([adapter, instance],
        covered: %{
          adapter.adapter.id => %{@harness_git => {"G_acme", "R_harness"}},
          instance.adapter.id => %{@team_git => {"G_i", "R_team"}}
        },
        files: %{{"R_team", "qory-stack.yaml"} => @root_stack},
        versions: %{"R_team" => @pin}
      )

      assignment =
        Repo.insert!(%Apiary.Harnesses.Assignment{
          organisation_id: ctx.organisation.id,
          every_organisation: false,
          source: %{"git" => @team_git, "ref" => "v1"},
          created_by_id: admin.user.id
        })

      destination = destination!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_row(lv, destination, "other")

      lv
      |> form("#harness-target-form", target_stack: %{source: "assigned:" <> assignment.id})
      |> render_change()

      render_async(lv, 2_000)

      assert has_element?(lv, ~s(#target_stack_stack option[value="0"]), "qory-stack.yaml")
      refute has_element?(lv, "#target_stack_ref")

      lv |> form("#harness-target-form", target_stack: %{stack: "0"}) |> render_submit()
      render_async(lv, 2_000)

      assert row_chosen(lv, destination) == "qory-stack.yaml · example-org/team-harness · v1"

      assert %{harness: harness, version_kind: nil} =
               Apiary.Stacks.target_choice(ctx.scope.workspace, target_of(destination))

      assert harness == "extends:\n  git: \"#{@team_git}\"\n  ref: \"v1\"\n"
    end

    test "A stack of another repository…: an assigned source whose ref is gone: an instance admin corrects it",
         ctx do
      linked_harness!(ctx, %{})
      instance = Apiary.HarnessReadsFixtures.call_adapter_fixture()
      admin = instance_admin_scope()
      {connection, _nonce} = connection_fixture(admin, instance.adapter, :listed)

      Apiary.HarnessReadsFixtures.live_grant_fixture(
        admin.organisation.id,
        instance.adapter,
        connection,
        "G_i"
      )

      Apiary.HarnessReadsFixtures.serve_calls([instance],
        covered: %{instance.adapter.id => %{@team_git => {"G_i", "R_team"}}},
        files: %{{"R_team", "qory-stack.yaml"} => @root_stack},
        refuse_at: %{"v9" => "version_not_found"}
      )

      assignment =
        Repo.insert!(%Apiary.Harnesses.Assignment{
          organisation_id: ctx.organisation.id,
          every_organisation: false,
          source: %{"git" => @team_git, "ref" => "v9"},
          created_by_id: admin.user.id
        })

      destination = destination!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_row(lv, destination, "other")

      lv
      |> form("#harness-target-form", target_stack: %{source: "assigned:" <> assignment.id})
      |> render_change()

      render_async(lv, 2_000)

      assert words(lv, "#harness-target-read-error") ==
               "example-org/team-harness has no branch, tag or commit named v9. Contact support " <>
                 "to correct the version of this harness source."

      refute has_element?(lv, "#target_stack_ref")
    end

    test "A stack of another repository…: a public address at a branch or tag that cannot be read is refused, and nothing saved",
         ctx do
      linked_harness!(ctx, %{{"R_harness", "qory-stack.yaml"} => @root_stack})
      destination = destination!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_row(lv, destination, "other")

      lv |> form("#harness-target-form", target_stack: %{source: "address"}) |> render_change()

      lv
      |> form("#harness-target-form", target_stack: %{address: @harness_git})
      |> render_change()

      render_async(lv, 2_000)
      assert has_element?(lv, ~s(#target_stack_stack option[value="0"]), "qory-stack.yaml")
      assert words(lv, ~s(label[for="target_stack_ref"])) == "Branch or tag"

      lv
      |> form("#harness-target-form", target_stack: %{ref: "refs/pull/1/head"})
      |> render_submit()

      render_async(lv, 2_000)

      assert words(lv, "#harness-target-refusal") ==
               "Correct the version: give a branch or tag name, refs/heads/<name>, " <>
                 "refs/tags/<name> or a full commit id. People without write access can " <>
                 "change other refs, such as a pull request's."

      assert has_element?(lv, "#harness-target-form")
      assert Apiary.Stacks.target_choice(ctx.scope.workspace, target_of(destination)) == nil

      # The address at a branch it reads: saved, pinned at the commit read.
      lv |> form("#harness-target-form", target_stack: %{ref: "main"}) |> render_submit()
      render_async(lv, 2_000)

      assert row_chosen(lv, destination) == "qory-stack.yaml · acme/harness · c3c3c3c"
    end

    test "with no connected repository, a destination's Repository shows the group empty, and an address still reads",
         ctx do
      adapter = linked_harness!(ctx, %{})
      end_harness_collection!()
      destination = destination!(ctx)
      {:ok, lv, _html} = live(ctx.conn, ctx.path)
      render_async(lv, 2_000)
      pick_row(lv, destination, "other")

      assert has_element?(lv, "#target_stack_source-g0", "Linked repositories")
      refute render(lv) =~ "No connected repository"

      serve_harness(adapter, %{{"R_harness", "qory-stack.yaml"} => @root_stack})
      lv |> form("#harness-target-form", target_stack: %{source: "address"}) |> render_change()

      lv
      |> form("#harness-target-form", target_stack: %{address: @harness_git})
      |> render_change()

      render_async(lv, 2_000)
      assert has_element?(lv, ~s(#target_stack_stack option[value="0"]), "qory-stack.yaml")
    end

    test "a member sees the choices and each destination's Stack disabled, and who may; a save sent changes nothing",
         ctx do
      destination = destination!(ctx)
      member = joined(ctx.organisation, :member)
      {:ok, lv, _html} = build_conn() |> log_in_user(member) |> live(ctx.path)

      assert has_element?(lv, "#harness-choice-qory-radio[disabled]")
      assert has_element?(lv, "#harness-qory-version-branch[disabled]")
      assert words(lv, "#set-up-who-may") == "Only owners and admins change this."
      refute has_element?(lv, "#set-up-continue")
      assert has_element?(lv, "#set-up-skip")

      assert has_element?(lv, "#harness-target-#{destination.public_id}-stack[disabled]")
      assert row_chosen(lv, destination) == "Workspace's harness"

      render_change(lv, "choose_target_stack", %{
        "row" => %{"id" => destination.public_id, "stack" => "workspace:core"}
      })

      assert Apiary.Stacks.target_choice(ctx.scope.workspace, target_of(destination)) == nil

      render_click(lv, "save_harness", %{"harness" => %{"choice" => "qory"}})
      assert Apiary.Stacks.choice(ctx.scope.workspace) == nil
    end
  end

  describe "the test run" do
    setup :register_and_log_in_user

    defp test_path(scope), do: ~p"/#{scope.organisation}/#{scope.workspace}/set-up/test"

    # The one run of `item`, a test work item, with `changes`, and its registered run,
    # with `run_attrs`; none for nil.
    defp test_run!(item, changes, run_attrs \\ nil) do
      [queued] = Repo.all(from d in DispatchRun, where: d.work_item_id == ^item.id)
      {1, _} = Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id), set: changes)

      if run_attrs do
        %Run{
          number:
            Apiary.RunEventsFixtures.next_run_number(item.organisation_id, item.workspace_id),
          organisation_id: item.organisation_id,
          workspace_id: item.workspace_id,
          node_run_id: queued.run_id,
          dispatch_run_id: queued.id
        }
        |> Ecto.Changeset.change(Map.merge(%{started_at: DateTime.utc_now()}, run_attrs))
        |> Apiary.RunEventsFixtures.insert_run!()
      end
    end

    @no_run_lead "The test run ended before a machine started it. "
    @no_run_unknown @no_run_lead <> "No run was recorded, so this step cannot show why."
    # ITEM_ID stands for the number of the test run's work item.
    @no_run_secrets @no_run_lead <>
                      "Set the run's pool to go through the Qory Gateway in the pool's " <>
                      "Settings, or contact support with work item #ITEM_ID. The gateway for " <>
                      "this run is not allowed to receive the secrets the run needs; only the " <>
                      "Qory Gateway is."

    # The Test run step's line for `item`'s run ended at its claim on `cause`.
    defp no_run_line(conn, scope, item, cause) do
      test_run!(item,
        state: :ended,
        end_cause: cause,
        result_outcome: if(cause == :closed, do: nil, else: :error)
      )

      {:ok, lv, _html} = live(conn, test_path(scope))
      assert has_element?(lv, "#set-up-test-failed[data-cause=no_run]"), "#{cause}"
      assert has_element?(lv, "#set-up-test-run", "Run the test")
      words(lv, "#set-up-test-failed")
    end

    test "with no ready pool, says runs need one, with See Machines, and no Run the test", %{
      conn: conn,
      scope: scope
    } do
      {:ok, lv, _html} = live(conn, test_path(scope))

      assert has_element?(lv, "h1", "Run a test")
      assert words(lv, "#set-up-test-machines") == "Runs need a ready pool. See Machines."
      assert words(lv, "#set-up-test-machines a") == "See Machines"

      assert href(lv, "#set-up-test-machines a") ==
               ~p"/#{scope.organisation}/#{scope.workspace}/set-up/machines"

      refute has_element?(lv, "#set-up-test-form")
      refute has_element?(lv, "#set-up-test-run")
    end

    test "About test runs shows what the test run adds, its harness, and what a pass finishes",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, test_path(scope))
      workspace = scope.workspace.name

      assert words(lv, "#set-up-context-h") == "About test runs"

      assert ids(lv, "#set-up-context p") ==
               ["set-up-what", "set-up-test-harness", "set-up-test-after"]

      assert words(lv, "#set-up-context #set-up-what") ==
               "The test run adds a test work item to #{workspace} and queues its run. " <>
                 "The test passes once a machine takes the run and the run completes."

      # The software domain's words: a repository, not a target.
      assert words(lv, "#set-up-context #set-up-test-harness") ==
               "The run uses a harness built into Qory Apiary, qory's hello example at a " <>
                 "fixed version, in place of the harness of #{workspace}. The test work item " <>
                 "has no ticket and no repository. The run changes no repository, and Qory " <>
                 "Apiary sends nothing to a work source or destination."

      assert words(lv, "#set-up-context #set-up-test-after") ==
               "Once a test run passes, the set-up of #{workspace} is finished, and a link to " <>
                 "#{workspace} opens the workspace in place of the set-up."
    end

    test "a URL change closes Run the test's dialog and takes nothing in", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, lv, _html} = live(conn, test_path(scope))

      lv |> form("#set-up-test-form") |> render_submit()
      assert has_element?(lv, "#spend-dialog")

      render_patch(lv, test_path(scope) <> "?from=search")
      refute has_element?(lv, "#spend-dialog")
      refute Repo.exists?(WorkItem)
    end

    test "Run the test takes a test work item in; it passes live", %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, lv, _html} = live(conn, test_path(scope))

      assert has_element?(lv, "#set-up-test-form label", "Say hi to your agent")
      assert has_element?(lv, "#set-up-test-form input[name='test[line]'][value='#{@line}']")
      assert has_element?(lv, "#set-up-test-run", "Run the test")

      # A click on Run the test opens the dialog and starts nothing; Cancel keeps the line.
      lv |> form("#set-up-test-form", test: %{line: "Hi from the test."}) |> render_submit()
      assert has_element?(lv, "#spend-dialog-title", "Run the test?")
      assert has_element?(lv, "#spend-dialog-go", "Run the test")
      assert has_element?(lv, ~s|#spend-dialog[data-return="set-up-test-run"]|)

      # No pool serves the workspace: the line has no pool.
      assert words(lv, "#spend-dialog-line") ==
               "Starts a run of qory's hello example on a machine. The run uses model tokens."

      refute Repo.exists?(WorkItem)
      lv |> element("#spend-dialog-cancel") |> render_click()
      refute has_element?(lv, "#spend-dialog")
      assert has_element?(lv, "#set-up-test-form input[value='Hi from the test.']")
      refute Repo.exists?(WorkItem)

      lv |> form("#set-up-test-form") |> render_submit()
      lv |> form("#spend-dialog-form") |> render_submit()

      assert [%WorkItem{test: true, title: "Hi from the test."} = item] = Repo.all(WorkItem)
      render_hook(lv, "spend_confirm", %{})
      assert Repo.aggregate(WorkItem, :count) == 1
      assert words(lv, "#set-up-test-state") == "The test run is queued for a machine."
      refute has_element?(lv, "#set-up-test-form")

      run =
        test_run!(item, [state: :ended, end_cause: :run_ended], %{
          state: "completed",
          node_id: nil
        })

      :ok = Dispatches.broadcast([scope.workspace.id])

      assert words(lv, "#set-up-test-passed") ==
               "Test run passed: the agent answered on a machine. See the run"

      assert href(lv, "#set-up-test-passed a") ==
               ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"

      assert words(lv, "#set-up-go") == "Go to #{scope.workspace.name}"
    end

    test "a pass finishes the set-up in the sidebar of a workspace page that is open", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)

      # A page of the workspace that does not follow the runs itself.
      {:ok, lv, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/network")
      assert has_element?(lv, "#nav-set-up-test")

      run = test_run!(item, [state: :ended, end_cause: :run_ended], %{state: "completed"})
      Apiary.Runs.broadcast_changed(run)

      refute has_element?(lv, "#nav-group-set-up")
    end

    test "a failure shows its line, the fix first, and the field again", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      test_run!(item, queued_at: DateTime.add(DateTime.utc_now(), -301, :second))

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert has_element?(lv, "#set-up-test-failed[data-cause=no_machine]")

      assert words(lv, "#set-up-test-failed") ==
               "Check on the Machines page that a machine of shared-pool is running. No machine " <>
                 "has taken the test run yet."

      assert has_element?(lv, "#set-up-test-run", "Run the test")
    end

    test "no machine took the run of the Qory Pool: contact support with the work item", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReadyQoryPool)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      test_run!(item, queued_at: DateTime.add(DateTime.utc_now(), -301, :second))

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-failed") ==
               "Contact support with work item ##{item.number}. No machine has taken the test " <>
                 "run yet."
    end

    test "no machine took the run, the workspace's pool not ready: check that pool",
         %{conn: conn, scope: scope} do
      pool_fixture(scope, %{name: "spot-runners"})
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      test_run!(item, queued_at: DateTime.add(DateTime.utc_now(), -301, :second))

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-failed") ==
               "Check on the Machines page that a machine of spot-runners is running. No " <>
                 "machine has taken the test run yet."
    end

    test "no machine took the run, the workspace with no pool: contact support", %{
      conn: conn,
      scope: scope
    } do
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      test_run!(item, queued_at: DateTime.add(DateTime.utc_now(), -301, :second))

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-failed") ==
               "Contact support with work item ##{item.number}. No machine has taken the test " <>
                 "run yet."
    end

    test "no machine took the run, the Qory Pool not ready: contact support", %{
      conn: conn,
      scope: scope
    } do
      %Node{id: id} = instance_pool_fixture()
      assert WorkspaceSetup.machines(scope.workspace) == nil
      assert [%Node{id: ^id}] = WorkspaceSetup.serving_pools(scope.workspace)

      {:ok, item} = WorkItems.take_in_test(scope, @line)
      test_run!(item, queued_at: DateTime.add(DateTime.utc_now(), -301, :second))

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-failed") ==
               "Contact support with work item ##{item.number}. No machine has taken the test " <>
                 "run yet."
    end

    test "a lost run of a machine of the workspace names the machine; of the Qory Pool, support",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      machine = node_fixture(scope, %{name: "build-01"})
      pool = pool_fixture(scope, %{name: "spot-runners"})
      qory_pool = instance_pool_fixture()
      changes = [state: :ended, end_cause: :lost, end_detail: nil]
      lost = %{state: "lost", silenced_at: DateTime.utc_now(), node_instance_id: "i-7"}

      for {node, line} <- [
            {machine,
             "Check on the Machines page that build-01 is running. It stopped sending for 10 minutes."},
            {pool,
             "Check on the Machines page that i-7 is running. It stopped sending for 10 minutes."},
            {qory_pool,
             "Contact support with run #RUN_NUMBER. The machine stopped sending for 10 minutes."}
          ] do
        Repo.delete_all(from r in Run, where: r.workspace_id == ^scope.workspace.id)
        run = test_run!(item, changes, Map.put(lost, :node_id, node.id))
        {:ok, lv, _html} = live(conn, test_path(scope))

        assert has_element?(lv, "#set-up-test-failed[data-cause=silent]")

        assert words(lv, "#set-up-test-failed") ==
                 String.replace(line, "RUN_NUMBER", to_string(run.number)),
               node.name
      end
    end

    # A lost run of the Qory Pool, the line to contact support with its number.
    defp lost_on_qory_pool!(scope) do
      {:ok, item} = WorkItems.take_in_test(scope, @line)

      test_run!(item, [state: :ended, end_cause: :lost, end_detail: nil], %{
        state: "lost",
        silenced_at: DateTime.utc_now(),
        node_id: instance_pool_fixture().id
      })
    end

    @tag needs: [:factory, :observability]
    test "a lost run's number links to its page in the line to contact support", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      run = lost_on_qory_pool!(scope)
      {:ok, lv, _html} = live(conn, test_path(scope))
      path = ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"

      assert has_element?(lv, ~s|#set-up-test-failed a[href="#{path}"]|, "##{run.number}")
    end

    test "a lost run's number is plain text for one who may not read runs", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(ReadyNoRunRead)
      run = lost_on_qory_pool!(scope)
      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-failed") ==
               "Contact support with run ##{run.number}. The machine stopped sending for 10 minutes."

      refute has_element?(lv, ~s|#set-up-test-failed a[href*="/runs/"]|)
    end

    test "one who may not take an item in reads who runs the test, and has no field", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(ReadyNoTakeIn)
      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-who-may") == "Only owners, admins and members run the test."
      refute has_element?(lv, "#set-up-test-form")

      render_click(lv, "run_test", %{"test" => %{"line" => @line}})
      refute Repo.exists?(WorkItem)
    end

    test "while a test run is in progress, the step says to wait, in a plain line", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      test_run!(item, [state: :handed_over], %{state: "running"})
      {:ok, lv, _html} = live(conn, test_path(scope))

      # Run the test again with the line of a test a machine is running.
      render_click(lv, "run_test", %{"test" => %{"line" => @line}})

      assert words(lv, "#set-up-test-running") ==
               "Wait until the test run in progress ends, then press Run the test again."

      assert Repo.aggregate(WorkItem, :count) == 1
    end

    @tag needs: [:factory, :workflow_model]
    test "a first stage with no workflow queues no test run, and shows the text to add one", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)

      stage = fn id, name, sequence ->
        %{
          "id" => id,
          "name" => name,
          "inputs" => [],
          "sequence" => sequence,
          "outputs" => [],
          "gate" => %{"kind" => "none"}
        }
      end

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          stage.("st_aaaaaaaaaa", "Intake", []),
          stage.("st_bbbbbbbbbb", "Explore", [%{"workflow" => "explore-a-ticket"}])
        ]
      }

      {:ok, _version} = Apiary.Processes.save(scope, scope.workspace, document)
      {:ok, lv, _html} = live(conn, test_path(scope))
      lv |> form("#set-up-test-form", test: %{line: @line}) |> render_submit()
      lv |> form("#spend-dialog-form") |> render_submit()

      # The flash shows the first sentence as its title and the second as its text.
      assert has_element?(lv, "#flash-error", "Add a workflow to the stage Intake.")

      assert has_element?(
               lv,
               "#flash-error",
               "Take in starts the first workflow of the process's first stage."
             )

      refute Repo.exists?(WorkItem)
      refute Repo.exists?(DispatchRun)
    end

    test "a line the work item refuses is the field's error", %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, lv, _html} = live(conn, test_path(scope))
      html = lv |> form("#set-up-test-form", test: %{line: "   "}) |> render_submit()

      assert html =~ "can&#39;t be blank"
      refute Repo.exists?(WorkItem)
    end

    test "running, with See the run", %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      run = test_run!(item, [state: :handed_over], %{state: "running"})
      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-state") == "The test run is running."
      assert words(lv, "#set-up-test-run-link") == "See the run"

      assert href(lv, "#set-up-test-run-link") ==
               ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"
    end

    test "passed on a pool of the workspace, or on the instance's pool, says which", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      {:ok, lv, _html} = live(conn, test_path(scope))
      pool = pool_fixture(scope, name: "build-pool")

      run =
        test_run!(item, [state: :ended, end_cause: :run_ended], %{
          state: "completed",
          node_id: pool.id
        })

      :ok = Dispatches.broadcast([scope.workspace.id])

      assert words(lv, "#set-up-test-passed") ==
               "Test run passed: the agent answered on a machine of build-pool. See the run"

      assert href(lv, "#set-up-test-passed a") ==
               ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"

      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [node_id: instance_pool_fixture().id]
      )

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-passed") ==
               "Test run passed: the agent answered on a machine of the Qory Pool. " <>
                 "See the run"
    end

    test "each failure, the fix first where there is one, with Run the test", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)

      for {changes, run_attrs, cause, line} <- [
            {[state: :ended, end_cause: :run_refused, end_detail: "model_key_missing"],
             %{state: "failed", reason: "model_key_missing"}, "model_key_missing",
             "Add a model key on the Model step. The gateway had no model key for the run."},
            {[state: :ended, end_cause: :lost, end_detail: nil],
             %{state: "lost", silenced_at: DateTime.utc_now()}, "silent",
             "Contact support with run #RUN_NUMBER. The machine stopped sending for 10 minutes."},
            {[state: :ended, end_cause: :run_ended],
             %{state: "failed", exit_code: 1, exited_at: DateTime.utc_now()}, "ended",
             "The test run failed: exit 1. See the run"},
            {[state: :ended, end_cause: :run_refused, end_detail: "image_unknown"],
             %{state: "failed", reason: "image_unknown"}, "ended",
             "The test run failed: the run's settings did not pass a check on the machine " <>
               "(image_unknown). See the run"},
            {[state: :ended, end_cause: :run_refused, end_detail: "engine_unreachable"],
             %{state: "failed", reason: "engine_unreachable"}, "ended",
             "The test run failed: the machine could not check an earlier run's container " <>
               "(engine_unreachable). See the run"},
            {[state: :ended, end_cause: :run_refused, end_detail: "image_missing"],
             %{state: "failed", reason: "image_missing"}, "ended",
             "The test run failed. See the run"},
            {[state: :ended, end_cause: :run_refused, end_detail: nil],
             %{state: "failed", reason: nil}, "ended",
             "The test run failed: did not start. See the run"},
            {[state: :ended, end_cause: :lost, end_detail: nil], %{state: "lost"}, "ended",
             "The test run was lost. See the run"},
            {[state: :ended, end_cause: :released],
             %{state: "cancelled", reason: "no_longer_needed"}, "ended",
             "The test run was cancelled: no longer needed. See the run"}
          ] do
        Repo.delete_all(from r in Run, where: r.workspace_id == ^scope.workspace.id)
        run = test_run!(item, changes, run_attrs)
        {:ok, lv, _html} = live(conn, test_path(scope))

        assert has_element?(lv, "#set-up-test-failed[data-cause=#{cause}]")

        assert words(lv, "#set-up-test-failed") ==
                 String.replace(line, "RUN_NUMBER", to_string(run.number))

        refute has_element?(lv, "#set-up-test-preparation")
        assert has_element?(lv, "#set-up-test-run", "Run the test")
      end
    end

    test "no run recorded, with no model choice in effect: the fix for a line too long, else that it cannot show why",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)

      for {cause, line} <- [
            {:inputs_invalid,
             @no_run_lead <>
               "Shorten the line in Say hi to your agent, then press Run the test. The line " <>
               "breaks a rule for the agent's input, such as its size limit."},
            {:runtime_unserved, @no_run_unknown},
            {:key_gone, @no_run_unknown},
            {:model_gone, @no_run_unknown},
            {:provider_gone, @no_run_unknown},
            {:secrets_not_allowed, @no_run_secrets},
            {:harness_unresolved, @no_run_unknown},
            {:variables_invalid, @no_run_unknown},
            {:closed, @no_run_unknown},
            # The causes of a stage whose workflows share one run, without their values.
            {:model_choice_missing,
             @no_run_lead <>
               "Run the round again. A workflow of the stage had no model, and that " <>
               "workflow's runtime could not use the provider that the run would start on."},
            {:session_key_missing,
             @no_run_lead <>
               "Run the round again. A workflow of the stage would run on a provider that " <>
               "has no key in the run, or on a second API of a provider that an earlier " <>
               "workflow uses."},
            {:too_many_providers,
             @no_run_lead <>
               "Run the round again. The workflows of the stage used more than 6 model " <>
               "providers, and one run takes keys of at most 6."}
          ] do
        assert no_run_line(conn, scope, item, cause) ==
                 String.replace(line, "ITEM_ID", to_string(item.number)),
               "#{cause}"
      end
    end

    @tag needs: [:factory, :secrets]
    test "no run recorded on a cause of the model choice: the Model step's fix only while its choice is in effect and not locked",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)

      {:ok, provider} =
        Connections.create_provider(scope, %{
          provider: "anthropic",
          keys: [%{value_id: "main", value: "sk-ant-set-up-test-0123456789abcdef"}]
        })

      choose = fn place, attrs ->
        {:ok, choice} =
          Apiary.ModelChoicesFixtures.put_choice(
            scope,
            place,
            Map.put(attrs, :provider, provider.public_id)
          )

        choice
      end

      fixes = %{
        runtime_unserved:
          @no_run_lead <>
            "Choose the model again on the Model step, then press Run the test. The chosen " <>
            "runtime is no longer in Qory Apiary's catalogue, or the chosen model provider " <>
            "no longer serves it.",
        key_gone:
          @no_run_lead <>
            "Choose another provider on the Model step, or add a key to that provider in " <>
            "Organisation settings › Model provider keys, then press Run the test. The model " <>
            "provider chosen for this workspace has no key.",
        model_gone:
          @no_run_lead <>
            "The effort chosen for this model is no longer offered. Choose another model " <>
            "on the Model step, then press Run the test.",
        provider_gone:
          @no_run_lead <>
            "The chosen model provider fails its checks. Choose or add another provider on " <>
            "the Model step, then press Run the test."
      }

      # The workspace's choice (level 5), which the Model step saves, with a model.
      workspace_choice = choose.(:workspace, %{model: "claude-opus-5-5"})

      for {cause, line} <- Map.put(fixes, :secrets_not_allowed, @no_run_secrets) do
        assert no_run_line(conn, scope, item, cause) ==
                 String.replace(line, "ITEM_ID", to_string(item.number)),
               "#{cause}"
      end

      # The same choice with no model: model_gone is then a model no description lists.
      choose.(:workspace, %{})
      assert no_run_line(conn, scope, item, :model_gone) == @no_run_unknown
      assert no_run_line(conn, scope, item, :key_gone) == fixes.key_gone

      # Locked, the choice is not the Model step's to change.
      {1, _} =
        Repo.update_all(from(c in ModelChoice, where: c.id == ^workspace_choice.id),
          set: [locked: true]
        )

      for cause <- Map.keys(fixes) do
        assert no_run_line(conn, scope, item, cause) == @no_run_unknown, "locked #{cause}"
      end

      # Unlocked, a choice of the workspace and the run's workflow (level 4) comes first.
      {1, _} =
        Repo.update_all(from(c in ModelChoice, where: c.id == ^workspace_choice.id),
          set: [locked: false]
        )

      {:ok, _stack} =
        Stacks.put_stack(
          scope,
          {:workspace, scope.workspace, "explore-a-ticket"},
          "extends: {git: https://code.example.com/team/stacks, ref: main, path: core}\n"
        )

      assert no_run_line(conn, scope, item, :key_gone) == fixes.key_gone
      choose.({:workspace, "explore-a-ticket"}, %{model: "claude-sonnet-5-5"})

      for cause <- Map.keys(fixes) do
        assert no_run_line(conn, scope, item, cause) == @no_run_unknown, "level 4 #{cause}"
      end
    end

    test "a failure after the session started: the run's end and reason, and See the run", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      now = DateTime.utc_now()

      for {run_attrs, line} <- [
            {%{state: "failed", reason: "no_model_key", exit_code: 1, exited_at: now},
             "The test run failed after the session started: no model key."},
            {%{state: "failed", exited_at: now},
             "The test run failed after the session started."},
            {%{state: "lost", reason: "session_lost", exited_at: now},
             "The test run was lost after the session started: stopped responding."},
            {%{state: "lost"}, "The test run was lost after the session started."},
            {%{state: "cancelled", reason: "no_longer_needed"},
             "The test run was cancelled after the session started: no longer needed."},
            {%{state: "cancelled"}, "The test run was cancelled after the session started."}
          ] do
        Repo.delete_all(from r in Run, where: r.workspace_id == ^scope.workspace.id)
        run = test_run!(item, [state: :ended, end_cause: :run_ended], run_attrs)
        events_fixture(run, [{1, "session.started", session_started_data()}])
        {:ok, lv, _html} = live(conn, test_path(scope))

        assert has_element?(lv, "#set-up-test-failed[data-cause=ended]")
        assert words(lv, "#set-up-test-failed") == line <> " See the run"

        assert href(lv, "#set-up-test-failed a") ==
                 ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"

        assert has_element?(lv, "#set-up-test-run", "Run the test")
      end
    end

    test "a run that stopped at a step of its preparation: the step, its cause line, and the link to the run's steps",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)

      run =
        test_run!(item, [state: :ended, end_cause: :run_ended], %{
          state: "failed",
          exit_code: 128
        })

      Repo.insert!(%Step{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: run.id,
        step: 1,
        name: "fetch git.example.com/acme/shop",
        kind: "fetch",
        state: "failed",
        exit_code: 128
      })

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert has_element?(lv, "#set-up-test-failed[data-cause=ended]")

      assert words(lv, "#set-up-test-failed") ==
               "The test run stopped at Clone the repository. Clone the repository failed with " <>
                 "exit code 128 (git.example.com/acme/shop). An admin of " <>
                 "#{scope.workspace.name} reads the cause in the step's output. Open the " <>
                 "run's steps"

      assert words(lv, "#set-up-test-preparation") == "Open the run's steps"

      assert href(lv, "#set-up-test-preparation") ==
               ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}" <>
                 "#prepare-machine"

      assert has_element?(lv, "#set-up-test-run", "Run the test")
    end

    test "a set-up command that failed: the row's name, the command in code font",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)

      run =
        test_run!(item, [state: :ended, end_cause: :run_ended], %{state: "failed", exit_code: 1})

      Repo.insert!(%Step{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: run.id,
        step: 1,
        name: "Setup postCreateCommand: npm ci",
        kind: "setup",
        state: "failed",
        exit_code: 1
      })

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-failed") ==
               "The test run stopped at Set up the dev container. Set up the dev container failed " <>
                 "with exit code 1 (postCreateCommand: npm ci). An admin of " <>
                 "#{scope.workspace.name} reads the cause in the step's output. Open the " <>
                 "run's steps"

      assert lv |> element("#set-up-test-failed code") |> render() =~ ">npm ci</code>"
    end

    test "a run whose machine stopped before it started the run: Start machine, and its cause line",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      pool = pool_fixture(scope, name: "build-pool")
      %{access_key: key} = enrolled_key_fixture(scope, pool)
      [queued] = Repo.all(from d in DispatchRun, where: d.work_item_id == ^item.id)
      now = DateTime.utc_now()

      dispatch =
        Repo.insert!(%Dispatch{
          organisation_id: item.organisation_id,
          workspace_id: item.workspace_id,
          dispatch_run_id: queued.id,
          pool_id: pool.id,
          access_key_id: key.id,
          claimed_at: now,
          lease_until: %{
            DateTime.truncate(DateTime.add(now, 600, :second), :second)
            | microsecond: {0, 6}
          }
        })

      run =
        test_run!(item, [state: :ended, end_cause: :lost], %{
          state: "failed",
          dispatch_id: dispatch.id,
          start_failure: "machine_stopped",
          start_failed_at: now
        })

      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-failed") ==
               "The test run stopped at Start machine. The machine stopped before it " <>
                 "started the run. An admin of #{scope.workspace.name} reads why in the log " <>
                 "of build-pool on its host. Open the run's steps"

      assert href(lv, "#set-up-test-preparation") ==
               ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}" <>
                 "#prepare-machine"
    end

    test "Run the test after a failure takes a new test in and closes the failed one", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      test_run!(item, [state: :ended, end_cause: :run_ended], %{state: "failed"})
      {:ok, lv, _html} = live(conn, test_path(scope))

      lv |> form("#set-up-test-form") |> render_submit()
      confirm_spend(lv)

      assert [%WorkItem{state: :closed}, %WorkItem{state: :exploring, title: @line}] =
               Repo.all(from w in WorkItem, order_by: w.number)

      assert words(lv, "#set-up-test-state") == "The test run is queued for a machine."
    end

    test "a wait past 5 minutes turns into its failure without a reload, and Run the test queues a new test",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetupReady)
      {:ok, item} = WorkItems.take_in_test(scope, @line)
      {:ok, lv, _html} = live(conn, test_path(scope))

      assert words(lv, "#set-up-test-state") == "The test run is queued for a machine."

      test_run!(item, queued_at: DateTime.add(DateTime.utc_now(), -301, :second))
      send(lv.pid, :setup_tick)

      assert has_element?(lv, "#set-up-test-failed[data-cause=no_machine]")

      # Run the test while no machine has taken the run: the run ends, the test work item
      # closes, and a new test run is queued.
      lv |> form("#set-up-test-form") |> render_submit()
      confirm_spend(lv)
      refute has_element?(lv, "#set-up-test-running")

      assert [%WorkItem{state: :closed}, %WorkItem{state: :exploring, title: @line}] =
               Repo.all(from w in WorkItem, order_by: w.number)

      assert [%DispatchRun{state: :ended, end_cause: :closed}] =
               Repo.all(from d in DispatchRun, where: d.work_item_id == ^item.id)

      assert words(lv, "#set-up-test-state") == "The test run is queued for a machine."
    end
  end

  test "an instance admin's first organisation: 7 steps in order, counted from 1", %{
    conn: conn
  } do
    Apiary.Mail.put_test_source(:env)
    admin = instance_admin_scope()

    {:ok, lv, _html} =
      conn
      |> log_in_user(admin.user)
      |> live(~p"/#{admin.organisation}/#{admin.workspace}/set-up/sources")

    assert set_up_heading(lv) == "Set up · 1 of 7"

    assert set_up_group(lv) == [
             {"Name", :done},
             {"Work sources", :current},
             {"Destinations", :to_come},
             {"Model", :to_come},
             {"Harness", :to_come},
             {"Machines", :to_come},
             {"Test run", :to_come}
           ]

    refute has_element?(lv, ".q-su-grp-h")
  end

  test "a workspace slug of another organisation is no page", %{conn: conn} do
    %{user: user, organisation: organisation} = sign_up_fixture()
    %{organisation: theirs} = sign_up_fixture()
    billing = workspace_fixture(theirs, "Billing")

    conn = log_in_user(conn, user)

    assert conn |> get(~p"/#{organisation}/#{billing.slug}/set-up/sources") |> Map.fetch!(:status) ==
             404
  end

  # The words of a failed read or a refused save, as text: a "Contact support" in them is
  # a link only where a support address is set, and none is here.
  defp read_words(reason, source, organisation),
    do:
      reason
      |> ApiaryWeb.HarnessComponents.read_words(source, organisation)
      |> ApiaryWeb.RichText.plain_text()

  defp refusal_words(reason, source, ref, organisation) do
    case ApiaryWeb.HarnessComponents.refusal_words(reason, source, ref, organisation) do
      nil -> nil
      words -> ApiaryWeb.RichText.plain_text(words)
    end
  end
end

defmodule ApiaryWeb.WorkspaceSetupLive.ModelTest do
  # The Model step of the set-up flow (`ApiaryWeb.WorkspaceSetupLive`), with the `factory`
  # and `secrets` features: Provider, a provider to reuse or Add a key, whose key the page
  # never keeps; the workspace's choice it saves; the providers it offers; who may; and a
  # second workspace, which opens at Name with every later step to come.
  use ApiaryWeb.ConnCase, async: true

  import ApiaryWeb.SetUpSteps
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccountsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{Connections, ModelChoices, Organisations, Repo, WorkspaceSetup}
  alias Apiary.Accounts.Scope
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Membership
  alias ApiaryWeb.ModelTiers

  @moduletag needs: [:factory, :secrets]

  @key "sk-ant-set-up-test-0123456789abcdef"

  @workspace_later "You can change the default models later in Workspace settings › Model, and the key in Workspace settings › Secrets and variables."
  @organisation_later "You can change the default models later in Workspace settings › Model, and the key in Organisation settings › Secrets and variables."
  @model_later "You can change the default models later in Workspace settings › Model."

  # The line for a key of the organisation: it adds the organisation's secrets only where
  # the instance has `organisation_variables`.
  defp organisation_later do
    if Apiary.Features.on?(:organisation_variables), do: @organisation_later, else: @model_later
  end

  defp words(lv, selector) do
    lv
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  # Everything the page's process keeps, as text.
  defp kept(lv), do: inspect(:sys.get_state(lv.pid), limit: :infinity, printable_limit: :infinity)

  defp model_path(organisation), do: ~p"/#{organisation}/main/set-up/model"

  # The form in `html` is sent with POST, so a browser that sends it before the page
  # connects puts no key in an address, and its key's field has no value.
  defp assert_posts_without_key(html) do
    form = LazyHTML.query(html, "#set-up-model-form")
    assert LazyHTML.attribute(form, "method") == ["post"]

    key = LazyHTML.query(form, ~s{input[type="password"]})
    assert LazyHTML.attribute(key, "name") == ["model[key]"]
    assert LazyHTML.attribute(key, "value") == []
  end

  # Added to the organisation's workspaces, as a member reaches only those.
  defp member(organisation) do
    user = user_fixture()

    %Membership{organisation_id: organisation.id, user_id: user.id}
    |> Membership.changeset(%{level: :member})
    |> Repo.insert!()

    :ok = workspace_access_fixture(organisation, user)
    user
  end

  # Provider's options, each its words and whether it is chosen.
  defp key_options(lv) do
    html = lv |> render() |> LazyHTML.from_fragment()

    for label <- LazyHTML.query(html, "#set-up-model-source label") do
      words = label |> LazyHTML.text() |> String.split() |> Enum.join(" ")
      {words, LazyHTML.attribute(LazyHTML.query(label, "input"), "checked") != []}
    end
  end

  defp provider!(scope, kind, value_id, attrs \\ %{}) do
    {:ok, provider} =
      Connections.create_provider(
        scope,
        Map.merge(
          %{provider: kind, keys: [%{value_id: value_id, value: "sk-#{value_id}-1"}]},
          attrs
        )
      )

    provider
  end

  # The scope's choices: the workspace's (level 5), and the organisation's default (level
  # 6).
  defp choices(scope) do
    {:ok, choices} = ModelChoices.list_choices(scope)

    {Enum.filter(choices, &(&1.workspace_id == scope.workspace.id)),
     Enum.filter(choices, &is_nil(&1.workspace_id))}
  end

  # The ids of the models suggested for `provider`, a provider of the organisation or the
  # name of a catalogue provider, on the default runtime.
  defp models(provider) do
    {:ok, runtime} = ModelChoices.runtime(nil)

    provider =
      if is_binary(provider), do: elem(Apiary.Kinds.Providers.fetch(provider), 1), else: provider

    for model <- ModelChoices.suggestions(provider, runtime), do: model.id
  end

  # The tiers a form sends: every tier on `model`, with no effort.
  defp tiers(model), do: Map.new(ModelTiers.shown(), &{&1, %{"model" => model}})

  # The tiers of a saved choice, each its model and effort.
  defp saved_tiers(choice),
    do: Map.new(choice.tiers, fn {tier, entry} -> {tier, {entry["model"], entry["effort"]}} end)

  # Whether Continue is enabled.
  defp continue?(lv), do: not has_element?(lv, "#set-up-continue[disabled]")

  describe "the Model step's Add a key, for a subscription's login" do
    alias Apiary.DeviceSignInStub, as: Stub

    @login_hint "Qory Apiary signs in to ChatGPT for this key. You enter a code on OpenAI's page, and you paste nothing."

    defp login_tokens_in(text, tokens),
      do:
        Enum.filter(
          [
            tokens.access_token,
            tokens.refresh_token,
            tokens.id_token,
            "device-auth-fixture",
            "authorization-code-fixture",
            "verifier-fixture"
          ],
          &(text =~ &1)
        )

    defp eventually(fun), do: Stub.eventually(fun)

    test "has the button with the hint, and Key for an API key", %{conn: conn} do
      Stub.put()
      %{user: user, organisation: organisation} = sign_up_fixture()
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

      lv
      |> form("#set-up-model-form", model: %{provider: "openai-subscription"})
      |> render_change()

      assert words(lv, "#set-up-model-sign-in-start") == "Sign in with ChatGPT"
      assert words(lv, "#set-up-model-sign-in-hint") == @login_hint
      refute has_element?(lv, ~s{#set-up-model-form label[for^="set-up-model-key-"]})

      lv |> form("#set-up-model-form", model: %{provider: "openai"}) |> render_change()

      refute has_element?(lv, "#set-up-model-sign-in")
      assert words(lv, ~s{#set-up-model-form label[for^="set-up-model-key-"]}) == "Key"

      assert words(lv, ~s{#set-up-model-form [id^="set-up-model-key-"][id$="-hint"]}) ==
               "Qory Apiary stores the key encrypted, and nobody can view it again. You can replace it in Settings › Secrets and variables."
    end

    test "has the button from the oauth_device of the vendored description", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

      lv
      |> form("#set-up-model-form", model: %{provider: "openai-subscription"})
      |> render_change()

      assert has_element?(lv, "#set-up-model-sign-in-start")
    end

    test "refuses the step before the sign-in, and adds the provider after it, with no token",
         %{conn: conn} do
      %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
      tokens = Stub.put(tokens: Apiary.ModelKeysFixtures.login_tokens(tag: "setup"), hold: true)
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

      # The form's Runtime follows the provider chosen, as a person's choice changes it.
      lv
      |> form("#set-up-model-form", model: %{provider: "openai-subscription"})
      |> render_change()

      html =
        lv
        |> form("#set-up-model-form",
          model: %{
            provider: "openai-subscription",
            tiers: tiers(hd(models("openai-subscription")))
          }
        )
        |> render_submit()

      assert html =~ "then save. This key has no sign-in yet."
      assert has_element?(lv, "#set-up-model-sign-in-error-1 b", "Sign in with ChatGPT")
      refute html =~ "be blank"
      assert {:ok, []} = Connections.list_providers(scope)

      lv |> element("#set-up-model-sign-in-start") |> render_click()
      eventually(fn -> assert has_element?(lv, "#set-up-model-sign-in-code") end)
      assert words(lv, "#set-up-model-sign-in-code") == "7QKD-M4TPX"
      assert has_element?(lv, "#set-up-model-sign-in-cancel", "Cancel")
      Stub.approve()

      eventually(fn -> assert has_element?(lv, "#set-up-model-sign-in-state", "Signed in.") end)

      assert login_tokens_in(render(lv), tokens) == []

      assert login_tokens_in(
               inspect(:sys.get_state(lv.pid), limit: :infinity, printable_limit: :infinity),
               tokens
             ) == []

      html =
        lv
        |> form("#set-up-model-form",
          model: %{
            provider: "openai-subscription",
            tiers: tiers(hd(models("openai-subscription")))
          }
        )
        |> render_submit()

      assert login_tokens_in(html, tokens) == []
      assert {:ok, [provider]} = Connections.list_providers(scope)
      assert provider.provider_kind == "openai-subscription"

      value = Apiary.ModelKeysFixtures.key_value!(provider, "key-1")

      assert %Apiary.ModelKeys.Login{state: "signed_in", refreshed_at: nil, account_id: account} =
               Repo.get!(Apiary.ModelKeys.Login, value.id)

      assert account == tokens.account_id
    end

    test "stops the sign-in when the person goes back to another step", %{conn: conn} do
      %{user: user, organisation: organisation} = sign_up_fixture()
      Stub.put(pending: :never)
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

      lv
      |> form("#set-up-model-form", model: %{provider: "openai-subscription"})
      |> render_change()

      lv |> element("#set-up-model-sign-in-start") |> render_click()
      eventually(fn -> assert has_element?(lv, "#set-up-model-sign-in-code") end)
      pid = :sys.get_state(lv.pid).socket.assigns.device.pid

      GenServer.stop(lv.pid)
      Stub.assert_ended(pid)
    end
  end

  test "the runtime follows the provider chosen: OpenAI gives Codex, Anthropic gives Claude Code",
       %{conn: conn} do
    %{user: user, organisation: organisation} = sign_up_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv |> form("#set-up-model-form", model: %{provider: "openai"}) |> render_change()
    assert has_element?(lv, "#set-up-model-runtime p", "Codex")
    refute has_element?(lv, "#set-up-model-runtime p", "Claude Code")
    assert has_element?(lv, ~s(#set-up-model-form input[name="model[runtime]"][value=codex]))

    lv |> form("#set-up-model-form", model: %{provider: "anthropic"}) |> render_change()
    assert has_element?(lv, "#set-up-model-runtime p", "Claude Code")
    refute has_element?(lv, "#set-up-model-runtime p", "Codex")
    assert has_element?(lv, ~s(#set-up-model-form input[name="model[runtime]"][value=claude]))
  end

  test "with no provider, Add a key alone, open: adds the provider and the workspace's choice with its tiers; never keeps the key",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    workspace = scope.workspace
    [first | _rest] = models("anthropic")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert has_element?(lv, "h1", "Which models do runs in #{workspace.name} use?")
    assert key_options(lv) == [{"Add a key", true}]
    assert has_element?(lv, "#set-up-model-add input[type=password][name='model[key]']")
    assert words(lv, "#set-up-model-tiers-h") == "Model and effort per tier"
    # The page's heading is h1, so the tiers' heading is h2.
    assert has_element?(lv, "h2#set-up-model-tiers-h")

    # Each tier shows its name and the line under it (`ModelTiers.line/1`).
    lines = %{
      "thinking" => "Plans and reviews: the most capable model.",
      "balanced" => "Writes and runs most steps.",
      "light" => "Simple, scripted steps: the cheapest model."
    }

    for tier <- ModelTiers.shown() do
      assert ModelTiers.line(tier) == lines[tier]
      assert words(lv, "#set-up-model-tiers-#{tier}-line") == ModelTiers.line(tier)

      assert has_element?(
               lv,
               ~s{#set-up-model-tiers-#{tier}[aria-describedby="set-up-model-tiers-#{tier}-line"]}
             )
    end

    assert Enum.map(ModelTiers.shown(), &words(lv, "#set-up-model-tiers-#{&1} legend")) ==
             [
               "Thinking #{lines["thinking"]}",
               "Balanced #{lines["balanced"]}",
               "Light #{lines["light"]}"
             ]

    assert has_element?(lv, "#set-up-model-form", "Runtime")
    # The edition shows the setting of where the provider applies; left off, the provider
    # reaches this workspace alone.
    assert has_element?(lv, "#set-up-model-everywhere")
    refute has_element?(lv, "#set-up-model-everywhere[checked]")

    assert words(lv, ~s{#set-up-model-form [id^="set-up-model-key-"][id$="-hint"]}) ==
             "Qory Apiary stores the key encrypted, and nobody can view it again. You can replace it in Settings › Secrets and variables."

    assert words(lv, "#set-up-model-later") == @workspace_later

    assert has_element?(
             lv,
             ~s{#set-up-model-form input[type=password][aria-describedby$="-hint"]}
           )

    assert words(lv, "#set-up-context #set-up-what") ==
             "A model provider's key lets runs in #{workspace.name} call a model."

    lv
    |> form("#set-up-model-form", model: %{provider: "anthropic", key: @key, tiers: tiers(first)})
    |> render_change()

    refute kept(lv) =~ @key

    lv
    |> form("#set-up-model-form", model: %{provider: "anthropic", key: @key, tiers: tiers(first)})
    |> render_submit()

    refute kept(lv) =~ @key
    refute render(lv) =~ @key

    assert {:ok, [provider]} = Connections.list_providers(scope)
    assert provider.provider_kind == "anthropic"

    # The key is a secret of the workspace, and the provider reaches that workspace alone.
    assert provider.secret.workspace_id == scope.workspace.id
    assert provider.applies_to == "selected"
    assert Connections.workspace_ids_of(provider) == [scope.workspace.id]

    assert {:ok, [%{provider: %{id: listed}}]} =
             Apiary.Secrets.list_provider_keys(scope, :workspace)

    assert listed == provider.id

    # The workspace's choice (level 5), with the provider and the tiers; no default of the
    # organisation (level 6).
    assert {[choice], []} = choices(scope)
    assert choice.connection_id == provider.id and choice.target_id == nil
    assert choice.model_id == first
    assert saved_tiers(choice) == Map.new(ModelTiers.shown(), &{&1, {first, nil}})
    assert WorkspaceSetup.model_key?(workspace)
    assert WorkspaceSetup.done?(:model, organisation, {Apiary.Lingo.Domain.Software, workspace})

    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")

    # Back on the step: the provider to reuse, chosen, with no key field.
    {:ok, lv, _html} = live(conn |> log_in_user(user), model_path(organisation))

    assert key_options(lv) == [{provider.name, true}, {"Add a key", false}]
    refute has_element?(lv, "input[name='model[key]']")
    refute has_element?(lv, "#set-up-get-key")

    for tier <- ModelTiers.shown(),
        do:
          assert(
            has_element?(
              lv,
              ~s{select[name="model[tiers][#{tier}][model]"] option[selected][value="#{first}"]}
            )
          )

    # The provider reused links the workspace's secret.
    assert words(lv, "#set-up-model-later") == @workspace_later
    assert {"Model", :current} in set_up_group(lv)
    refute render(lv) =~ @key
  end

  @tag :feature_sets
  test "Add a key with the setting shown and on: the organisation's provider, for every workspace",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert has_element?(lv, "#set-up-model-everywhere[type=checkbox]")
    refute has_element?(lv, "#set-up-model-everywhere[checked]")
    assert has_element?(lv, "#set-up-model-add", "Kind of provider")

    assert has_element?(
             lv,
             "#set-up-model-add label",
             "Available to every workspace in #{organisation.name}"
           )

    lv
    |> form("#set-up-model-form", model: %{provider: "anthropic", everywhere: "true"})
    |> render_change()

    # The key is a secret of the organisation, whose secrets the edition shows in its
    # settings.
    assert words(lv, "#set-up-model-later") == organisation_later()

    lv
    |> form("#set-up-model-form",
      model: %{
        provider: "anthropic",
        key: @key,
        everywhere: "true",
        tiers: tiers(hd(models("anthropic")))
      }
    )
    |> render_submit()

    assert {:ok, [provider]} = Connections.list_providers(scope)
    assert provider.applies_to == "all"
    assert Connections.workspace_ids_of(provider) == []
    assert provider.secret.workspace_id == nil

    assert {[choice], []} = choices(scope)
    assert choice.connection_id == provider.id
  end

  test "Add a key for every workspace, where a provider of its key group is: that provider's next key",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)

    {:ok, shared, "key-1"} =
      Connections.add_key(scope, %{
        "provider" => "anthropic",
        "value" => @key,
        "applies_to" => "all"
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))
    lv |> form("#set-up-model-form", model: %{source: "add"}) |> render_change()

    lv
    |> form("#set-up-model-form",
      model: %{
        source: "add",
        provider: "anthropic",
        key: @key,
        everywhere: "true",
        tiers: tiers(hd(models("anthropic")))
      }
    )
    |> render_submit()

    assert {:ok, [provider]} = Connections.list_providers(scope)
    assert provider.id == shared.id
    assert Enum.map(provider.secret.values, & &1.value_id) |> Enum.sort() == ["key-1", "key-2"]

    assert {[choice], []} = choices(scope)
    assert choice.connection_id == shared.id
  end

  test "Add a key has Name after Kind of provider, and adds the key with its name",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    {:ok, lv, html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert words(lv, ~s{#set-up-model-form label[for="set-up-model-name"]}) == "Name (optional)"

    assert words(lv, "#set-up-model-name-hint") ==
             "Tell keys apart by name, for example Team subscription or Night runs."

    {kind_at, _length} = :binary.match(html, ~s{name="model[provider]"})
    {name_at, _length} = :binary.match(html, ~s{id="set-up-model-name"})
    assert kind_at < name_at

    # A name too long is refused under Name, and adds no key.
    lv
    |> form("#set-up-model-form",
      model: %{
        provider: "anthropic",
        name: String.duplicate("a", 61),
        key: @key,
        tiers: tiers(hd(models("anthropic")))
      }
    )
    |> render_submit()

    assert words(lv, "#set-up-model-name-error") == "should be at most 60 character(s)"
    assert {:ok, []} = Connections.list_providers(scope)

    lv
    |> form("#set-up-model-form",
      model: %{
        provider: "anthropic",
        name: "Night runs",
        key: @key,
        tiers: tiers(hd(models("anthropic")))
      }
    )
    |> render_submit()

    assert {:ok, [provider]} = Connections.list_providers(scope)
    assert [%{label: "Night runs"}] = provider.secret.values
  end

  test "Add a key with the setting shown and off: the provider of the workspace",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert words(lv, "#set-up-model-later") == @workspace_later

    lv
    |> form("#set-up-model-form",
      model: %{
        provider: "anthropic",
        key: @key,
        everywhere: "false",
        tiers: tiers(hd(models("anthropic")))
      }
    )
    |> render_submit()

    assert {:ok, [provider]} = Connections.list_providers(scope)
    assert provider.applies_to == "selected"
    assert Connections.workspace_ids_of(provider) == [scope.workspace.id]
    assert provider.secret.workspace_id == scope.workspace.id
  end

  @tag :feature_sets
  test "reuse with one provider: it and the tiers chosen; Add a key opens the fields",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    provider = provider!(scope, "anthropic", "main")
    [_first, second | _rest] = models(provider)
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert key_options(lv) == [{provider.name, true}, {"Add a key", false}]
    refute has_element?(lv, "#set-up-model-add")
    refute has_element?(lv, "input[name='model[key]']")
    # The provider's key is a secret of the organisation, whose secrets the edition shows
    # in its settings.
    assert words(lv, "#set-up-model-later") == organisation_later()

    # Add a key opens Provider and Key, and the provider to reuse closes them again.
    lv |> form("#set-up-model-form", model: %{source: "add"}) |> render_change()
    assert {"Add a key", true} in key_options(lv)
    assert has_element?(lv, "#set-up-model-add input[type=password][name='model[key]']")
    assert has_element?(lv, "#set-up-context #set-up-get-key")
    assert words(lv, "#set-up-context-h") == "About models"
    assert words(lv, "#set-up-model-later") == @workspace_later

    lv |> form("#set-up-model-form", model: %{source: provider.public_id}) |> render_change()
    refute has_element?(lv, "#set-up-model-add")
    assert words(lv, "#set-up-model-later") == organisation_later()

    lv
    |> form("#set-up-model-form", model: %{source: provider.public_id, tiers: tiers(second)})
    |> render_submit()

    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")

    assert {[choice], []} = choices(scope)

    assert {choice.connection_id, choice.model_id} == {provider.id, second}

    assert saved_tiers(choice) == Map.new(ModelTiers.shown(), &{&1, {second, nil}})
    assert {:ok, [_provider]} = Connections.list_providers(scope)

    # Back on the step: the saved tiers chosen; Continue with nothing changed writes nothing.
    {:ok, lv, _html} = live(conn |> log_in_user(user), model_path(organisation))

    assert has_element?(
             lv,
             ~s{select[name="model[tiers][thinking][model]"] option[selected][value="#{second}"]}
           )

    lv |> form("#set-up-model-form") |> render_submit()
    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")
    assert {[^choice], []} = choices(scope)
  end

  test "where the edition shows organisation secrets, an organisation key's line names Organisation settings",
       %{conn: conn} do
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.GrantsOrganisationSecrets)
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    provider = provider!(scope, "anthropic", "main")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert key_options(lv) == [{provider.name, true}, {"Add a key", false}]
    assert words(lv, "#set-up-model-later") == @organisation_later

    lv |> form("#set-up-model-form", model: %{source: "add"}) |> render_change()
    assert words(lv, "#set-up-model-later") == @workspace_later
  end

  test "reuse with two providers: each by its name; the one chosen is saved with its tiers",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")
    deepseek = provider!(scope, "deepseek", "ds")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert Enum.sort(key_options(lv)) ==
             Enum.sort([
               {anthropic.name, true},
               {deepseek.name, false},
               {"Add a key", false}
             ])

    # Each tier's models follow the provider chosen.
    lv |> form("#set-up-model-form", model: %{source: deepseek.public_id}) |> render_change()

    for model <- models(deepseek),
        tier <- ModelTiers.shown(),
        do:
          assert(
            has_element?(
              lv,
              ~s{select[name="model[tiers][#{tier}][model]"] option[value="#{model}"]}
            )
          )

    refute has_element?(lv, ~s{select option[value="#{hd(models(anthropic))}"]})

    lv
    |> form("#set-up-model-form",
      model: %{source: deepseek.public_id, tiers: tiers(hd(models(deepseek)))}
    )
    |> render_submit()

    assert {[choice], []} = choices(scope)

    assert {choice.connection_id, choice.model_id} == {deepseek.id, hd(models(deepseek))}
  end

  test "a fallback's provider chosen on the step is saved, and that fallback is dropped",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")
    deepseek = provider!(scope, "deepseek", "ds")

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: anthropic.public_id,
        fallbacks: [fallback(deepseek, ModelChoices.default_runtime().name)]
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))
    lv |> form("#set-up-model-form", model: %{source: deepseek.public_id}) |> render_change()

    lv
    |> form("#set-up-model-form",
      model: %{source: deepseek.public_id, tiers: tiers(hd(models(deepseek)))}
    )
    |> render_submit()

    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")
    assert {[choice], []} = choices(scope)
    assert choice.connection_id == deepseek.id
    assert Repo.preload(choice, :fallbacks, force: true).fallbacks == []
  end

  test "Continue is disabled until every tier has a model, and Add a key sent before adds nothing",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    [model | _rest] = models("anthropic")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert key_options(lv) == [{"Add a key", true}]
    refute continue?(lv)

    for tier <- ModelTiers.shown(),
        do:
          assert(
            has_element?(
              lv,
              ~s{select[name="model[tiers][#{tier}][model]"] option[selected][value=""]}
            )
          )

    two = Map.delete(tiers(model), "light")
    lv |> form("#set-up-model-form", model: %{tiers: two}) |> render_change()
    refute continue?(lv)

    # A valid key and two tiers, sent past the disabled Continue: no provider, no key.
    render_click(lv, "save_model", %{
      "model" => %{
        "source" => "add",
        "provider" => "anthropic",
        "key" => @key,
        "runtime" => "claude",
        "tiers" => two
      }
    })

    assert {:ok, []} = Connections.list_providers(scope)
    assert {:ok, []} = Apiary.Secrets.list_provider_keys(scope, :workspace)
    assert {[], []} = choices(scope)
    refute WorkspaceSetup.model_key?(scope.workspace)

    lv |> form("#set-up-model-form", model: %{tiers: tiers(model)}) |> render_change()
    assert continue?(lv)
  end

  test "Continue saves the provider and each tier's model and effort, the Thinking tier's as the choice's",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    provider = provider!(scope, "anthropic", "main")

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: provider.public_id})

    {:ok, runtime} = ModelChoices.runtime(nil)
    suggested = ModelChoices.suggestions(provider, runtime)

    [a, b, c] =
      for id <- ~w(claude-opus-5-5 claude-sonnet-5-5 claude-haiku-5-5),
          do: Enum.find(suggested, &(&1.id == id))

    chosen = Enum.zip(ModelTiers.shown(), [a, b, c])
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    # The workspace's choice fills the tiers.
    assert continue?(lv)

    models = Map.new(chosen, fn {tier, model} -> {tier, %{"model" => model.id}} end)
    lv |> form("#set-up-model-form", model: %{tiers: models}) |> render_change()

    sent =
      Map.new(chosen, fn {tier, model} ->
        {tier, %{"model" => model.id, "effort" => List.last(model.effort)}}
      end)

    lv |> form("#set-up-model-form", model: %{tiers: sent}) |> render_submit()
    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")

    assert {[choice], []} = choices(scope)
    assert choice.connection_id == provider.id

    assert saved_tiers(choice) ==
             Map.new(chosen, fn {tier, model} -> {tier, {model.id, List.last(model.effort)}} end)

    assert {choice.model_id, choice.effort} == {a.id, List.last(a.effort)}
  end

  # The release's runtime, and a copy of it with another name that reads a key only from
  # the bearer variable: Anthropic (an `x-api-key` header) serves the first alone,
  # OpenRouter (bearer) serves both.
  defp two_runtimes do
    release = Apiary.Kinds.Runtimes.list() |> Enum.find(&(&1.name == "claude"))

    bearer = %{
      release
      | name: release.name <> "-bearer",
        title: release.title <> " bearer",
        model_keys: Enum.filter(release.model_keys, &(&1["auth"] == %{"scheme" => "bearer"}))
    }

    :ok = Apiary.Kinds.Runtimes.put_test_list([release, bearer])
    {release, bearer}
  end

  test "Runtime follows the tiers: one runtime fits, its name as text and the line",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    # A name other than the catalogue's title: the line has the title.
    provider!(scope, "anthropic", "main", %{name: "Team model key"})
    {release, _bearer} = two_runtimes()
    {:ok, lv, html} = conn |> log_in_user(user) |> live(model_path(organisation))

    {tiers_at, _} = :binary.match(html, ~s{id="set-up-model-tiers"})
    {runtime_at, _} = :binary.match(html, ~s{id="set-up-model-runtime"})
    {later_at, _} = :binary.match(html, ~s{id="set-up-model-later"})
    assert tiers_at < runtime_at and runtime_at < later_at

    refute has_element?(lv, "#model_runtime")
    assert words(lv, "#set-up-model-runtime-name") == release.title

    assert words(lv, "#set-up-model-runtime-line") ==
             "#{release.title} is the only runtime that works with Anthropic API key."
  end

  test "Runtime with several that fit: a select; a change of Provider keeps or moves it",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")
    openrouter = provider!(scope, "openrouter", "router")
    {release, bearer} = two_runtimes()

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: openrouter.public_id,
        runtime: bearer.name
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    # The stored runtime is chosen.
    assert has_element?(lv, ~s{#model_runtime option[value="#{release.name}"]})
    assert has_element?(lv, ~s{#model_runtime option[value="#{bearer.name}"][selected]})

    assert words(lv, "#set-up-model-runtime-line") ==
             "These runtimes work with OpenRouter."

    # Anthropic does not serve it: Runtime moves to the one it serves.
    lv
    |> form("#set-up-model-form", model: %{source: anthropic.public_id})
    |> render_change()

    refute has_element?(lv, "#model_runtime")
    assert words(lv, "#set-up-model-runtime-name") == release.title

    # Back to OpenRouter, which serves that one too: it stays.
    lv
    |> form("#set-up-model-form", model: %{source: openrouter.public_id})
    |> render_change()

    assert has_element?(lv, ~s{#model_runtime option[value="#{release.name}"][selected]})
  end

  # The release's runtime as it reads a key from a header other than bearer, which
  # Anthropic serves alone, and a bearer runtime, which OpenRouter serves alone.
  defp split_runtimes do
    release = Apiary.Kinds.Runtimes.list() |> Enum.find(&(&1.name == "claude"))
    bearer_auth = %{"scheme" => "bearer"}

    header = %{
      release
      | model_keys: Enum.reject(release.model_keys, &(&1["auth"] == bearer_auth))
    }

    bearer = %{
      release
      | name: release.name <> "-bearer",
        title: release.title <> " bearer",
        model_keys: Enum.filter(release.model_keys, &(&1["auth"] == bearer_auth))
    }

    :ok = Apiary.Kinds.Runtimes.put_test_list([header, bearer])
    {header, bearer}
  end

  # A fallback as a save sends it: of `provider`, on the runtime named `runtime`, with
  # every tier on the provider's default model.
  defp fallback(provider, runtime),
    do: %{
      provider: provider.public_id,
      runtime: runtime,
      tiers: Apiary.ModelChoicesFixtures.every_tier(provider)
    }

  # The fallbacks of `choice`, each its provider's row id and its runtime.
  defp fallback_runtimes(choice) do
    choice = Repo.preload(choice, :fallbacks, force: true)
    for f <- Enum.sort_by(choice.fallbacks, & &1.position), do: {f.connection_id, f.runtime}
  end

  test "a save passes with a stored fallback of the choice's key group, and drops it",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    northwind = provider!(scope, "anthropic", "main", %{name: "Northwind keys"})
    deepseek = provider!(scope, "deepseek", "ds")

    {:ok, checkout} =
      Connections.create_provider(
        scope,
        %{
          provider: "anthropic",
          name: "Checkout API keys",
          keys: [%{value_id: "main", value: "sk-ant-set-up-checkout-0123456789"}]
        },
        :workspace
      )

    {:ok, choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: northwind.public_id,
        fallbacks: [Apiary.ModelChoicesFixtures.fallback_attrs(deepseek)]
      })

    # A fallback of the choice's key group, as a change of a provider's settings can
    # leave it.
    {1, _rows} =
      Repo.update_all(from(f in ModelChoices.Fallback, where: f.model_choice_id == ^choice.id),
        set: [connection_id: checkout.id]
      )

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv |> form("#set-up-model-form", model: %{source: northwind.public_id}) |> render_change()

    lv
    |> form("#set-up-model-form",
      model: %{source: northwind.public_id, tiers: tiers(hd(tl(models(northwind))))}
    )
    |> render_submit()

    refute has_element?(lv, "#set-up-model-fallback-refused")
    assert {[saved], []} = choices(scope)
    assert saved.connection_id == northwind.id
    assert Repo.preload(saved, :fallbacks, force: true).fallbacks == []
  end

  test "Key lists the providers of a key group as one, and shows a choice on its later provider as it",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()

    # Two Claude subscription token providers, one key group: one for every workspace,
    # added first, and one for the workspace alone.
    every =
      provider!(scope, "claude-subscription", "every", %{
        name: "Every workspace",
        keys: [%{value: "sk-ant-oat01-set-up-every-0123456789"}]
      })

    {:ok, checkout} =
      Connections.create_provider(
        scope,
        %{
          provider: "claude-subscription",
          name: "Checkout",
          keys: [%{value: "sk-ant-oat01-set-up-checkout-0123456789"}]
        },
        :workspace
      )

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: checkout.public_id,
        model: "claude-sonnet-5-5"
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    # The stored choice's tiers show with the group's entry.
    assert has_element?(
             lv,
             ~s{select[name="model[tiers][thinking][model]"] option[value="claude-sonnet-5-5"][selected]}
           )

    assert key_options(lv) == [
             {"Claude subscription token", true},
             {"Add a key", false}
           ]

    assert has_element?(lv, ~s{#set-up-model-source input[value="#{every.public_id}"][checked]})
    refute has_element?(lv, ~s{#set-up-model-source input[value="#{checkout.public_id}"]})
  end

  test "a change of Provider to one whose runtime a stored fallback does not serve shows no line, and Continue saves with the fallback kept",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")
    team = provider!(scope, "openrouter", "team", %{name: "OpenRouter team"})
    {header, bearer} = split_runtimes()

    # The stored choice on a Claude subscription token: a choice on another OpenRouter
    # provider would make OpenRouter team one of its key group, which a fallback is not.
    subscription =
      provider!(scope, "claude-subscription", "sub", %{
        keys: [%{value_id: "sub", value: "sk-ant-oat01-set-up-sub-0123456789"}]
      })

    {:ok, _stored} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: subscription.public_id,
        runtime: header.name,
        fallbacks: [fallback(team, bearer.name)]
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    # Anthropic serves the header runtime alone, which OpenRouter team, the fallback,
    # does not serve: the fallback keeps its runtime, and nothing on the step is about it.
    [model | _rest] = models(anthropic)
    lv |> form("#set-up-model-form", model: %{source: anthropic.public_id}) |> render_change()
    lv |> form("#set-up-model-form", model: %{tiers: tiers(model)}) |> render_change()

    assert words(lv, "#set-up-model-runtime-name") == header.title
    refute has_element?(lv, "#set-up-model-unfit")
    refute render(lv) =~ "Remove the fallback"
    assert continue?(lv)

    lv |> form("#set-up-model-form") |> render_submit()
    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")

    assert {[choice], []} = choices(scope)
    assert {choice.connection_id, choice.runtime} == {anthropic.id, header.name}
    assert fallback_runtimes(choice) == [{team.id, bearer.name}]
  end

  test "a change of Runtime that a stored fallback does not serve shows no line, and Continue saves with the fallback kept",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")
    openrouter = provider!(scope, "openrouter", "router")
    {release, bearer} = two_runtimes()

    {:ok, _stored} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: openrouter.public_id,
        runtime: release.name,
        fallbacks: [fallback(anthropic, release.name)]
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    # Anthropic, the fallback, does not serve the bearer runtime.
    lv |> form("#set-up-model-form", model: %{runtime: bearer.name}) |> render_change()
    assert has_element?(lv, ~s{#model_runtime option[value="#{bearer.name}"][selected]})
    refute has_element?(lv, "#set-up-model-unfit")
    refute render(lv) =~ "Remove the fallback"
    assert continue?(lv)

    lv |> form("#set-up-model-form") |> render_submit()
    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")

    assert {[choice], []} = choices(scope)
    assert {choice.connection_id, choice.runtime} == {openrouter.id, bearer.name}
    assert fallback_runtimes(choice) == [{anthropic.id, release.name}]
  end

  test "a refusal of a stored fallback is one line under the step that links the Model page",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")
    openrouter = provider!(scope, "openrouter", "router")

    {:ok, stored} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: anthropic.public_id,
        fallbacks: [fallback(openrouter, ModelChoices.default_runtime().name)]
      })

    # The fallback's provider no longer applies to the workspace. Coded again, as a save
    # codes it, so the row passes its integrity code.
    Apiary.Connections.Connection
    |> Repo.get!(openrouter.id)
    |> Ecto.Changeset.change(applies_to: "selected")
    |> Apiary.Kinds.Coded.seal()
    |> Repo.update!()

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))
    [_first, other | _rest] = models("anthropic")

    lv
    |> form("#set-up-model-form", model: %{source: anthropic.public_id, tiers: tiers(other)})
    |> render_submit()

    assert has_element?(
             lv,
             "#set-up-model-fallback-refused",
             "Change a fallback in Workspace settings › Model. Choose another provider: " <>
               "#{openrouter.name} is not used in this workspace."
           )

    assert has_element?(
             lv,
             ~s{#set-up-model-fallback-refused a[href="/#{organisation.slug}/main/settings/model"]}
           )

    refute has_element?(lv, "#set-up-model-form [id$='-error']", openrouter.name)
    assert {[choice], []} = choices(scope)
    assert choice.updated_at == stored.updated_at
  end

  test "a provider that works with no runtime is offered; chosen, a line under Provider and Continue disabled",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")
    openrouter = provider!(scope, "openrouter", "router")
    release = Apiary.Kinds.Runtimes.list() |> Enum.find(&(&1.name == "claude"))

    # The catalogue has only a bearer runtime, which Anthropic (an `x-api-key` header)
    # does not serve and OpenRouter does.
    bearer = %{
      release
      | name: release.name <> "-bearer",
        title: release.title <> " bearer",
        model_keys: Enum.filter(release.model_keys, &(&1["auth"] == %{"scheme" => "bearer"}))
    }

    :ok = Apiary.Kinds.Runtimes.put_test_list([bearer])
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert Enum.any?(key_options(lv), &match?({"Anthropic API key" <> _, _chosen}, &1))

    lv |> form("#set-up-model-form", model: %{source: anthropic.public_id}) |> render_change()

    assert words(lv, "#set-up-model-no-runtime") ==
             "Anthropic API key works with no runtime in this version of Qory. Pick another provider."

    refute has_element?(lv, "#set-up-model-runtime")
    refute continue?(lv)

    # A save sent past the disabled Continue writes nothing.
    render_click(lv, "save_model", %{
      "model" => %{"source" => anthropic.public_id, "tiers" => tiers("claude-opus-5-5")}
    })

    assert {[], []} = choices(scope)

    # OpenRouter serves the bearer runtime: the line goes.
    lv |> form("#set-up-model-form", model: %{source: openrouter.public_id}) |> render_change()
    refute has_element?(lv, "#set-up-model-no-runtime")
    assert words(lv, "#set-up-model-runtime-name") == bearer.title
  end

  test "while a provider that works with no runtime is chosen, Provider has the red ring and is described by the line",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    deepseek = provider!(scope, "deepseek", "ds")
    openrouter = provider!(scope, "openrouter", "router")
    release = Apiary.Kinds.Runtimes.list() |> Enum.find(&(&1.name == "claude"))

    # The catalogue has only a bearer runtime, which DeepSeek does not serve and
    # OpenRouter does.
    bearer = %{
      release
      | name: release.name <> "-bearer",
        title: release.title <> " bearer",
        model_keys: Enum.filter(release.model_keys, &(&1["auth"] == %{"scheme" => "bearer"}))
    }

    :ok = Apiary.Kinds.Runtimes.put_test_list([bearer])
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv |> form("#set-up-model-form", model: %{source: deepseek.public_id}) |> render_change()

    assert words(lv, "#set-up-model-no-runtime") ==
             "DeepSeek works with no runtime in this version of Qory. Pick another provider."

    # With the line, the group has `.q-ring-invalid`, and `app.css` draws the ring while
    # the group has `aria-invalid`.
    assert has_element?(
             lv,
             ~s{fieldset#set-up-model-source.q-ring-invalid[aria-invalid="true"][aria-describedby="set-up-model-no-runtime"]}
           )

    # OpenRouter serves the bearer runtime: the line and the attributes go.
    lv |> form("#set-up-model-form", model: %{source: openrouter.public_id}) |> render_change()
    refute has_element?(lv, "#set-up-model-no-runtime")
    refute has_element?(lv, "fieldset#set-up-model-source.q-ring-invalid")
    refute has_element?(lv, "fieldset#set-up-model-source[aria-invalid]")
    refute has_element?(lv, "fieldset#set-up-model-source[aria-describedby]")
  end

  test "at mount, with a provider that works with a runtime, Provider has no red ring",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    _anthropic = provider!(scope, "anthropic", "main")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert has_element?(lv, "fieldset#set-up-model-source")
    refute has_element?(lv, "fieldset#set-up-model-source.q-ring-invalid")
    refute has_element?(lv, "#set-up-model-no-runtime")
    refute has_element?(lv, "fieldset#set-up-model-source[aria-invalid]")
    refute has_element?(lv, "fieldset#set-up-model-source[aria-describedby]")
  end

  test "a refusal of the chosen provider shows under Provider with no red ring",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    _anthropic = provider!(scope, "anthropic", "main")
    openrouter = provider!(scope, "openrouter", "router")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))
    lv |> form("#set-up-model-form", model: %{source: openrouter.public_id}) |> render_change()

    # After the page read it, OpenRouter no longer applies to the workspace. Coded again,
    # as a save codes it, so the row passes its integrity code.
    Apiary.Connections.Connection
    |> Repo.get!(openrouter.id)
    |> Ecto.Changeset.change(applies_to: "selected")
    |> Apiary.Kinds.Coded.seal()
    |> Repo.update!()

    [model | _rest] = models(openrouter)

    lv
    |> form("#set-up-model-form", model: %{source: openrouter.public_id, tiers: tiers(model)})
    |> render_submit()

    assert has_element?(lv, "#set-up-model-source-error")

    assert has_element?(
             lv,
             ~s{fieldset#set-up-model-source[aria-invalid="true"][aria-describedby="set-up-model-source-error"]}
           )

    refute has_element?(lv, "#set-up-model-no-runtime")
    refute has_element?(lv, "fieldset#set-up-model-source.q-ring-invalid")
  end

  test "a change of Runtime keeps the models and takes back an effort the runtime refuses",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    provider = provider!(scope, "anthropic", "main")
    release = Apiary.Kinds.Runtimes.list() |> Enum.find(&(&1.name == "claude"))

    narrow = %{
      release
      | name: release.name <> "-narrow",
        title: release.title <> " narrow",
        effort_values: ~w(low medium)
    }

    :ok = Apiary.Kinds.Runtimes.put_test_list([release, narrow])

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: provider.public_id,
        tiers: %{
          "thinking" => %{"model" => "claude-opus-5-5", "effort" => "high"},
          "balanced" => %{"model" => "claude-sonnet-5-5", "effort" => "medium"},
          "light" => %{"model" => "claude-haiku-5-5", "effort" => "low"}
        }
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert has_element?(
             lv,
             ~s{select[name="model[tiers][thinking][effort]"] option[value="high"][selected]}
           )

    lv |> form("#set-up-model-form", model: %{runtime: narrow.name}) |> render_change()

    assert has_element?(
             lv,
             ~s{select[name="model[tiers][thinking][model]"] option[value="claude-opus-5-5"][selected]}
           )

    assert has_element?(
             lv,
             ~s{select[name="model[tiers][thinking][effort]"] option[value=""][selected]}
           )

    assert has_element?(
             lv,
             ~s{select[name="model[tiers][balanced][effort]"] option[value="medium"][selected]}
           )

    lv |> form("#set-up-model-form") |> render_submit()
    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")

    assert {[choice], []} = choices(scope)
    assert choice.runtime == narrow.name
    assert saved_tiers(choice)["thinking"] == {"claude-opus-5-5", nil}
    assert saved_tiers(choice)["balanced"] == {"claude-sonnet-5-5", "medium"}
  end

  test "a runtime sent that the catalogue does not have: Continue saves the runtime the step shows",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    provider = provider!(scope, "anthropic", "main")
    [model | _rest] = models(provider)
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv |> form("#set-up-model-form", model: %{tiers: tiers(model)}) |> render_change()

    render_click(lv, "save_model", %{
      "model" => %{
        "source" => provider.public_id,
        "runtime" => "forged",
        "tiers" => tiers(model)
      }
    })

    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")
    {:ok, runtime} = ModelChoices.runtime(nil)
    assert {[choice], []} = choices(scope)
    assert choice.runtime == runtime.name
  end

  test "a provider whose description cannot be read: a line in place of the tiers, and Continue disabled",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    provider = provider!(scope, "anthropic", "main")

    {1, _} =
      Repo.update_all(
        from(c in Apiary.Connections.Connection, where: c.id == ^provider.id),
        set: [provider_kind: "retired"]
      )

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert {provider.name, true} in key_options(lv)
    refute has_element?(lv, "#set-up-model-tiers")

    assert words(lv, "#set-up-model-unread") ==
             "The models of #{provider.name} could not be read. Try again later."

    refute continue?(lv)
  end

  test "a stored runtime the catalogue no longer has: Continue saves the runtime the step shows",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    provider = provider!(scope, "anthropic", "main")

    {:ok, stored} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: provider.public_id})

    {1, _} =
      Repo.update_all(from(c in Apiary.ModelChoices.ModelChoice, where: c.id == ^stored.id),
        set: [runtime: "gone"]
      )

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))
    lv |> form("#set-up-model-form") |> render_submit()
    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")

    {:ok, runtime} = ModelChoices.runtime(nil)
    assert {[choice], []} = choices(scope)
    assert choice.runtime == runtime.name
    assert saved_tiers(choice) == saved_tiers(stored)
  end

  test "Add a key with a catalogue provider: the tiers list its models, a change of Provider empties them, and Continue adds it",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, "anthropic", "main")

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: anthropic.public_id})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv |> form("#set-up-model-form", model: %{source: "add"}) |> render_change()

    lv
    |> form("#set-up-model-form", model: %{source: "add", provider: "deepseek"})
    |> render_change()

    for model <- models("deepseek"),
        do:
          assert(
            has_element?(
              lv,
              ~s{select[name="model[tiers][thinking][model]"] option[value="#{model}"]}
            )
          )

    deepseek = hd(models("deepseek"))
    lv |> form("#set-up-model-form", model: %{tiers: tiers(deepseek)}) |> render_change()
    assert continue?(lv)

    lv
    |> form("#set-up-model-form", model: %{provider: "anthropic", tiers: tiers(deepseek)})
    |> render_change()

    refute continue?(lv)
    refute has_element?(lv, ~s{select option[selected][value="#{deepseek}"]})

    [model | _rest] = models("anthropic")
    lv |> form("#set-up-model-form", model: %{tiers: tiers(model)}) |> render_change()

    lv
    |> form("#set-up-model-form",
      model: %{key: @key, tiers: %{"thinking" => %{"model" => model, "effort" => "high"}}}
    )
    |> render_submit()

    assert_patch(lv, ~p"/#{organisation}/main/set-up/harness")
    assert {:ok, providers} = Connections.list_providers(scope)
    assert [added] = Enum.reject(providers, &(&1.id == anthropic.id))
    assert added.provider_kind == "anthropic"

    assert {[choice], []} = choices(scope)
    assert choice.connection_id == added.id

    assert saved_tiers(choice) == %{
             "thinking" => {model, "high"},
             "balanced" => {model, nil},
             "light" => {model, nil}
           }

    refute render(lv) =~ @key
  end

  # A provider of the workspace alone, and one that applies to every workspace. By name,
  # the workspace's comes first (Anthropic before DeepSeek).
  defp own_and_shared!(scope) do
    own =
      provider!(scope, "anthropic", "main", %{
        applies_to: "selected",
        workspace_ids: [scope.workspace.id]
      })

    shared = provider!(scope, "deepseek", "ds")
    assert shared.applies_to == "all"
    {own, shared}
  end

  test "with the setting shown: one list, by name, with no heading; the first is chosen",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)
    {own, shared} = own_and_shared!(scope)
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    # The workspaces of each key are on Organisation settings › Model provider keys.
    assert key_options(lv) == [
             {own.name, true},
             {shared.name, false},
             {"Add a key", false}
           ]

    refute has_element?(lv, "#set-up-model-source-shared")
    refute render(lv) =~ "Shared in"

    # The workspace's choice of its provider: that provider is chosen when the step opens.
    lv |> form("#set-up-model-form", model: %{source: own.public_id}) |> render_change()

    lv
    |> form("#set-up-model-form", model: %{source: own.public_id, tiers: tiers(hd(models(own)))})
    |> render_submit()

    assert {[choice], []} = choices(scope)
    assert choice.connection_id == own.id

    {:ok, lv, _html} = live(conn |> log_in_user(user), model_path(organisation))

    assert key_options(lv) == [
             {own.name, true},
             {shared.name, false},
             {"Add a key", false}
           ]

    # The workspace's choice of the shared provider: that provider is chosen.
    lv |> form("#set-up-model-form", model: %{source: shared.public_id}) |> render_change()

    lv
    |> form("#set-up-model-form",
      model: %{source: shared.public_id, tiers: tiers(hd(models(shared)))}
    )
    |> render_submit()

    {:ok, lv, _html} = live(conn |> log_in_user(user), model_path(organisation))

    assert key_options(lv) == [
             {own.name, false},
             {shared.name, true},
             {"Add a key", false}
           ]
  end

  test "with the setting shown and no provider every workspace shares: no heading",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ScopeSetting)

    own =
      provider!(scope, "anthropic", "main", %{
        applies_to: "selected",
        workspace_ids: [scope.workspace.id]
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert key_options(lv) == [{own.name, true}, {"Add a key", false}]
    refute has_element?(lv, "#set-up-model-source-shared")
    refute render(lv) =~ "Shared in"
  end

  # The core, which shows no setting, lists a provider every workspace shares by its name,
  # with no heading, as the edition that shows the setting does: "with the setting shown:
  # one list, by name, with no heading; the first is chosen" in this file, and
  # test/apiary_pro_web/live/scope_setting_test.exs.

  test "a provider that does not reach the workspace, or has no key, is not offered; a save of it saves nothing",
       %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    other = workspace_fixture(organisation, "Other")

    elsewhere =
      provider!(scope, "anthropic", "main", %{applies_to: "selected", workspace_ids: [other.id]})

    keyless = provider!(scope, "deepseek", "ds")
    Repo.delete_all(from v in Apiary.Secrets.Value, where: v.secret_id == ^keyless.secret_id)

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))
    assert key_options(lv) == [{"Add a key", true}]

    for provider <- [elsewhere, keyless] do
      render_click(lv, "save_model", %{"model" => %{"source" => provider.public_id}})
      assert {[], []} = choices(scope)
    end

    assert {:ok, [_, _]} = Connections.list_providers(scope)
    refute WorkspaceSetup.model_key?(scope.workspace)
  end

  test "the Claude subscription's help shows its command on a line with Copy", %{conn: conn} do
    %{user: user, organisation: organisation} = sign_up_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv
    |> form("#set-up-model-form", model: %{provider: "claude-subscription"})
    |> render_change()

    assert words(lv, "#set-up-context #set-up-get-key-run") ==
             "Get the key from the provider first. In a terminal where Claude Code is installed, run:"

    assert words(lv, "#set-up-context #set-up-get-key-command-text") == "claude setup-token"

    assert has_element?(
             lv,
             ~s{#set-up-get-key-command-copy[data-copy="claude setup-token"]}
           )

    assert words(lv, "#set-up-context #set-up-get-key-copy-token") ==
             "Then copy the token it prints. Anthropic's terms (opens in a new tab) allow this for personal use only."

    assert has_element?(
             lv,
             ~s{#set-up-get-key-copy-token a[href="https://code.claude.com/docs/en/legal-and-compliance"]},
             "Anthropic's terms"
           )
  end

  test "the form is sent with POST, before the page connects and after", %{conn: conn} do
    %{user: user, organisation: organisation} = sign_up_fixture()
    conn = log_in_user(conn, user)

    html = conn |> get(model_path(organisation)) |> html_response(200)
    assert_posts_without_key(LazyHTML.from_document(html))

    {:ok, lv, _html} = live(conn, model_path(organisation))
    assert_posts_without_key(LazyHTML.from_fragment(render(lv)))
  end

  # LiteLLM is offered with model_proxies alone.
  @tag needs: [:factory, :secrets, :model_proxies]
  test "a save refused with a key typed shows the key nowhere and keeps it nowhere", %{
    conn: conn
  } do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv |> form("#set-up-model-form", model: %{provider: "litellm"}) |> render_change()

    html =
      lv
      |> form("#set-up-model-form",
        model: %{
          provider: "litellm",
          key: @key,
          address: "http://litellm.example.com",
          tiers: tiers("claude-opus-5-5")
        }
      )
      |> render_submit()

    assert html =~ "https://"
    refute html =~ @key
    refute kept(lv) =~ @key
    assert_posts_without_key(LazyHTML.from_fragment(html))
    assert {:ok, []} = Connections.list_providers(scope)
  end

  test "save_model and choose_model sent by a member change nothing: Add a key, or a provider to reuse",
       %{conn: conn} do
    %{organisation: organisation, scope: scope} = sign_up_fixture()
    user = member(organisation)
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    params = %{"model" => %{"source" => "add", "provider" => "anthropic", "key" => @key}}
    render_click(lv, "choose_model", params)
    render_click(lv, "save_model", params)

    refute kept(lv) =~ @key
    refute render(lv) =~ @key
    assert {:ok, []} = Connections.list_providers(scope)

    # A provider to reuse, sent by the same person, is no choice either.
    provider = provider!(scope, "anthropic", "main")
    render_click(lv, "save_model", %{"model" => %{"source" => provider.public_id}})
    assert {[], []} = choices(scope)
    refute WorkspaceSetup.model_key?(scope.workspace)
  end

  test "a refused key keeps no key, and says why on the field", %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    lv
    |> form("#set-up-model-form",
      model: %{provider: "anthropic", key: "", tiers: tiers(hd(models("anthropic")))}
    )
    |> render_submit()

    assert {:ok, []} = Connections.list_providers(scope)
    refute WorkspaceSetup.model_key?(scope.workspace)
    assert has_element?(lv, "#set-up-model-form input[name='model[key]']")
  end

  test "a member who may not write the workspace's choice reads who may, and has no form", %{
    conn: conn
  } do
    %{organisation: organisation, scope: scope} = sign_up_fixture()
    user = member(organisation)

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert words(lv, "#set-up-who-may") == "Only owners and admins add a model key."
    refute has_element?(lv, "#set-up-model-form")
    assert has_element?(lv, "#set-up-skip")

    # With a provider to reuse too.
    _provider = provider!(scope, "anthropic", "main")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(model_path(organisation))

    assert words(lv, "#set-up-who-may") == "Only owners and admins add a model key."
    refute has_element?(lv, "#set-up-model-form")
  end

  test "a second workspace opens at Name, with every later step to come", %{conn: conn} do
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ManyWorkspaces)
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    collection = collection_fixture(scope)

    {1, _} =
      Repo.update_all(from(n in Node, where: n.id == ^collection.adapter_id),
        set: [targets: true]
      )

    conn = log_in_user(conn, user)
    {:ok, lv, _html} = live(conn, model_path(organisation))

    lv
    |> form("#set-up-model-form",
      model: %{provider: "anthropic", key: @key, tiers: tiers(hd(models("anthropic")))}
    )
    |> render_submit()

    # Main's model is done, and the new workspace's steps are not.
    assert WorkspaceSetup.model_key?(scope.workspace)

    {:ok, page, _html} = live(conn, ~p"/#{organisation}/workspaces/new/qory.software")

    {:ok, lv, _html} =
      page |> element("#workspace-type-create") |> render_click() |> follow_redirect(conn)

    assert has_element?(lv, "h1", "Name this workspace")

    assert set_up_group(lv) == [
             {"Name", :current},
             {"Work sources", :to_come},
             {"Destinations", :to_come},
             {"Model", :to_come},
             {"Harness", :to_come},
             {"Machines", :to_come},
             {"Test run", :to_come}
           ]

    lv |> form("#set-up-form", workspace: %{name: "Payments"}) |> render_submit()
    {to, _flash} = assert_redirect(lv)
    assert to == ~p"/#{organisation}/payments/set-up/sources"

    assert length(Organisations.list_workspaces(Organisations.load_scope(Scope.for_user(user)))) ==
             2
  end
end

defmodule ApiaryWeb.WorkspaceSetupLive.MachinesTest do
  # The Machines step of the set-up flow (`ApiaryWeb.WorkspaceSetupLive`), with the
  # `factory` feature: the pools that serve the workspace's runs, each with its state; who
  # acts on a pool that is not ready, for an instance admin, an owner and a member, in the
  # edition's words; an owner's choice of the shared pool or a pool for the workspace, Add
  # node pool, and Get the command; a member's step, read only; and Skip, then Continue. Not async: some tests make
  # the instance's pool and gateway, which the instance has one of each at most.
  use ApiaryWeb.ConnCase, async: false

  import ApiaryWeb.SetUpSteps
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures
  import Apiary.AccountsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Ecto.Query, only: [from: 2]

  alias Apiary.{Repo, WorkspaceSetup}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Membership

  @moduletag needs: :factory

  defmodule Worded do
    # An edition whose line on who acts on a pool that is not ready differs from the core's.
    def machines_who_may(_scope, _workspace), do: "Harbour Ops enrols the pool."
  end

  defmodule NoLimitWorded do
    # An edition that keeps a pool's limit from everyone (`Apiary.EditionStubs.NoLimit`),
    # owners included, and so says who adds a pool in its words, as `Worded` has them.
    defdelegate check(scope, action, subject), to: Apiary.EditionStubs.NoLimit
    defdelegate machines_who_may(scope, workspace), to: Worded
  end

  setup %{conn: conn} do
    admin = instance_admin_scope()
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    refute Apiary.Access.instance_admin?(scope)

    %{
      conn: conn,
      admin: admin,
      user: user,
      organisation: organisation,
      scope: scope,
      path: ~p"/#{organisation}/#{scope.workspace}/set-up/machines",
      test_path: ~p"/#{organisation}/#{scope.workspace}/set-up/test"
    }
  end

  defp words(lv, selector) do
    lv
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp href(lv, selector) do
    [href] =
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("href")

    href
  end

  defp open(ctx, user \\ nil),
    do: ctx.conn |> log_in_user(user || ctx.user) |> live(ctx.path) |> elem(1)

  # Added to the organisation's workspaces, as a member reaches only those.
  defp member(organisation) do
    user = user_fixture()

    %Membership{organisation_id: organisation.id, user_id: user.id}
    |> Membership.changeset(%{level: :member})
    |> Repo.insert!()

    :ok = workspace_access_fixture(organisation, user)
    user
  end

  # The instance's pool, with its key, and the instance's gateway named "instance
  # gateway", with its key.
  defp ready_instance! do
    pool = instance_pool_fixture()
    _pool_key = installed_key_fixture(pool)
    gateway = instance_gateway_fixture(name: "instance gateway")
    _gateway_key = installed_key_fixture(gateway, allow_secrets: true)
    pool
  end

  # The step as an instance admin reads it, on the workspace of the instance's organisation.
  defp open_admin(ctx) do
    %{user: user, organisation: organisation, workspace: workspace} = ctx.admin

    ctx.conn
    |> log_in_user(user)
    |> live(~p"/#{organisation}/#{workspace}/set-up/machines")
    |> elem(1)
  end

  # Nothing on the step writes: no form, no button, no event.
  defp read_only?(lv) do
    html = lv |> element("#set-up-pools") |> render()
    not (html =~ "<form" or html =~ "<button" or html =~ "phx-click" or html =~ "phx-submit")
  end

  test "after Harness: the instance's pool, chosen and ready, with its gateway; Continue", ctx do
    _pool = ready_instance!()
    lv = open(ctx)

    assert has_element?(lv, "h1", "Which machines run the runs in #{ctx.scope.workspace.name}?")

    assert [{"Harness", _state}, {"Machines", :current}, {"Test run", :to_come}] =
             lv |> set_up_group() |> Enum.take(-3)

    assert has_element?(lv, "#set-up-pool-instance-radio[checked]:not([disabled])")
    assert words(lv, "#set-up-pool-instance-name") == "Qory Pool"
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    refute has_element?(lv, "#set-up-pool-instance-who-may")
    refute has_element?(lv, "#set-up-pool-instance-check")

    refute has_element?(lv, "#set-up-skip")
    assert words(lv, "#set-up-continue") == "Continue"
    assert href(lv, "#set-up-continue") == ctx.test_path
    assert has_element?(lv, "#set-up-back")

    lv = open(ctx, member(ctx.organisation))
    assert has_element?(lv, "#set-up-pool-instance-radio[checked][disabled]")
    assert words(lv, "#set-up-pool-instance-name") == "Qory Pool"
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    refute has_element?(lv, "#set-up-pool-workspace")
    assert read_only?(lv)
    assert words(lv, "#set-up-continue") == "Continue"
  end

  test "About machines shows what a pool does, which pool takes which runs, and when it is ready",
       ctx do
    _instance_pool = ready_instance!()
    lv = open(ctx)
    workspace = ctx.scope.workspace.name

    assert words(lv, "#set-up-context-h") == "About machines"

    assert lv
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#set-up-context p")
           |> LazyHTML.attribute("id") ==
             [
               "set-up-what",
               "set-up-machines-pools",
               "set-up-machines-join",
               "set-up-machines-why"
             ]

    assert words(lv, "#set-up-context #set-up-what") ==
             "A pool takes the waiting runs of #{workspace} and starts each run on a machine " <>
               "that joined the pool."

    assert words(lv, "#set-up-context #set-up-machines-pools") ==
             "The Qory Pool: machines Qory Apiary provides for the runs of every workspace " <>
               "that has no pool."

    assert words(lv, "#set-up-context #set-up-machines-join") ==
             "A pool for #{workspace} takes the runs of #{workspace} alone. To join a machine " <>
               "to the pool, get the command and run it on that machine. Every run gets an " <>
               "isolated environment."

    assert words(lv, "#set-up-context #set-up-machines-why") ==
             "A pool is ready when a machine has joined it and its runs go through a gateway " <>
               "that has an active access key. Runs of work items need a ready pool, because " <>
               "Qory Apiary sends a run's secrets, such as its model key, only to a gateway."
  end

  test "the instance's pool not ready, for an instance admin: no pool, no active key, no gateway, no gateway key, then ready",
       ctx do
    check = "Check the Qory Pool and Qory Gateway"

    lv = open_admin(ctx)
    assert words(lv, "#set-up-pool-instance-name") == "Qory Pool"
    assert has_element?(lv, "#set-up-pool-instance-radio[checked]")
    assert words(lv, "#set-up-pool-instance-state") == "Not ready: no pool"
    assert words(lv, "#set-up-pool-instance-check") == check
    assert words(lv, "#set-up-skip") == "Skip"
    refute has_element?(lv, "#set-up-continue")

    pool = instance_pool_fixture()
    lv = open_admin(ctx)
    assert words(lv, "#set-up-pool-instance-state") == "Not ready: no active key"
    assert words(lv, "#set-up-pool-instance-check") == check

    _pool_key = installed_key_fixture(pool)
    lv = open_admin(ctx)
    assert words(lv, "#set-up-pool-instance-state") == "Not ready: no gateway"
    assert words(lv, "#set-up-pool-instance-check") == check
    assert has_element?(lv, "#set-up-skip")

    gateway = instance_gateway_fixture(name: "instance gateway")
    lv = open_admin(ctx)
    assert words(lv, "#set-up-pool-instance-state") == "Not ready: the gateway has no active key"
    assert words(lv, "#set-up-pool-instance-check") == check

    _gateway_key = installed_key_fixture(gateway, allow_secrets: true)
    lv = open_admin(ctx)
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    refute has_element?(lv, "#set-up-pool-instance-check")
    assert has_element?(lv, "#set-up-continue")
  end

  test "an owner sees no Qory Pool until it is ready, and only the pool for the workspace", ctx do
    workspace = ctx.scope.workspace

    no_qory_pool = fn lv ->
      refute has_element?(lv, "#set-up-pool-instance")
      refute has_element?(lv, "#set-up-machines-pools")
      refute render(lv) =~ "Qory Pool"
      refute render(lv) =~ "instance"
      assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
      assert words(lv, "#set-up-pool-workspace-name") == "A pool for #{workspace.name}"

      assert words(lv, "#set-up-pool-workspace-line") ==
               "Runs in #{workspace.name} then wait for this pool."

      assert words(lv, "#set-up-pool-add-button") == "Add pool"
      assert words(lv, "#set-up-skip") == "Skip"
    end

    no_qory_pool.(open(ctx))

    pool = instance_pool_fixture()
    no_qory_pool.(open(ctx))

    _pool_key = installed_key_fixture(pool)
    no_qory_pool.(open(ctx))

    gateway = instance_gateway_fixture(name: "instance gateway")
    no_qory_pool.(open(ctx))

    _gateway_key = installed_key_fixture(gateway, allow_secrets: true)
    lv = open(ctx)
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    assert has_element?(lv, "#set-up-pool-instance-radio[checked]")
    assert has_element?(lv, "#set-up-machines-pools")
    assert has_element?(lv, "#set-up-continue")
  end

  test "an owner who sends the choice of a hidden Qory Pool keeps the pool for the workspace",
       ctx do
    lv = open(ctx)
    render_click(lv, "choose_pool", %{"pool" => %{"choice" => "shared"}})
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    assert has_element?(lv, "#set-up-pool-add-button")

    render_click(lv, "add_pool", %{})
    assert [%{name: name}] = workspace_pools(ctx.scope.workspace)
    assert name == WorkspaceSetup.pool_name(ctx.scope.workspace)
  end

  test "an owner an edition keeps a pool's limit from has no Add pool, and may skip", ctx do
    # An owner who may add a pool reads no line on who adds one.
    lv = open(ctx)
    assert has_element?(lv, "#set-up-pool-add-button")
    refute has_element?(lv, "#set-up-pool-who-may")

    # `node.set_limit` refused whoever asks, and who adds a pool in the edition's words
    # (`NoLimitWorded`): the core's line names owners, who hold `node.set_limit` there.
    :ok = Apiary.Edition.put_test_stub(NoLimitWorded)
    lv = open(ctx)

    refute has_element?(lv, "#set-up-pool-workspace-radio")
    refute has_element?(lv, "#set-up-pool-add-button")
    assert words(lv, "#set-up-pool-who-may") == "Harbour Ops enrols the pool."

    assert has_element?(lv, "#set-up-skip")

    # Sent all the same, as the page never sends it.
    render_click(lv, "add_pool", %{})
    assert workspace_pools(ctx.scope.workspace) == []
  end

  test "a member sees no Qory Pool until it is ready, and reads who adds a pool", ctx do
    member = member(ctx.organisation)
    lv = open(ctx, member)

    refute has_element?(lv, "#set-up-pool-instance")
    refute has_element?(lv, "#set-up-pools")
    refute has_element?(lv, "#set-up-pool-add-button")
    refute render(lv) =~ "Qory Pool"

    assert words(lv, "#set-up-pool-who-may") ==
             "Only owners and admins add a pool and join a machine to it."

    assert has_element?(lv, "#set-up-skip")

    _instance_pool = ready_instance!()
    lv = open(ctx, member)
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    refute has_element?(lv, "#set-up-pool-who-may")
    assert read_only?(lv)
  end

  test "About machines explains the Qory Pool only while it is ready, for an instance admin too",
       ctx do
    lv = open_admin(ctx)
    refute has_element?(lv, "#set-up-machines-pools")
    assert has_element?(lv, "#set-up-machines-join")

    _instance_pool = ready_instance!()
    assert has_element?(open_admin(ctx), "#set-up-machines-pools")
  end

  test "the instance's pool not ready for its gateway choice: Direct, or a gateway its runs may not go through",
       ctx do
    gateway = gateway_fixture(ctx.scope)
    _gateway_key = node_key_fixture(ctx.scope, gateway)

    pool = instance_pool_fixture(gateway_choice: :direct)
    _pool_key = installed_key_fixture(pool)
    lv = open_admin(ctx)

    assert words(lv, "#set-up-pool-instance-state") ==
             "Not ready: the pool is set to Direct, and runs need a gateway"

    refute has_element?(open(ctx), "#set-up-pool-instance")

    # The instance's pool names a gateway of the workspace: its runs go through the
    # instance's gateway alone.
    pool
    |> Ecto.Changeset.change(gateway_choice: :named, gateway_id: gateway.id)
    |> Repo.update!()

    lv = open_admin(ctx)

    assert words(lv, "#set-up-pool-instance-state") ==
             "Not ready: the pool's runs may not go through the chosen gateway"

    assert has_element?(lv, "#set-up-skip")
    refute has_element?(open(ctx), "#set-up-pool-instance")
  end

  test "an instance admin sees Check the Qory Pool and Qory Gateway", ctx do
    lv = open_admin(ctx)

    assert words(lv, "#set-up-pool-instance-state") == "Not ready: no pool"
    assert words(lv, "#set-up-pool-instance-check") == "Check the Qory Pool and Qory Gateway"
    assert href(lv, "#set-up-pool-instance-check") == ~p"/instance/qory-pool-and-gateway"
    refute has_element?(lv, "#set-up-pool-instance-who-may")
  end

  test "a pool of the workspace: not enrolled, an owner gets its page, a member who acts",
       ctx do
    _instance_pool = ready_instance!()
    gateway = gateway_fixture(ctx.scope)
    _gateway_key = node_key_fixture(ctx.scope, gateway)
    pool = pool_fixture(ctx.scope)
    id = "#set-up-pool-#{pool.public_id}"

    lv = open(ctx)
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    refute has_element?(lv, "#{id}-radio")
    assert words(lv, "#{id}-name") == pool.name
    assert words(lv, "#{id}-state") == "Not ready: no active key"

    assert href(lv, "#{id}-name a") ==
             ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/machines/#{pool.public_id}"

    refute has_element?(lv, "#{id}-who-may")
    assert words(lv, "#{id}-code") == "Get the command"
    assert has_element?(lv, "#set-up-skip")

    lv = open(ctx, member(ctx.organisation))
    refute has_element?(lv, "#set-up-pool-instance")
    refute has_element?(lv, "#set-up-pool-choice")
    assert has_element?(lv, "#{id}-radio[checked][disabled]")
    assert words(lv, "#{id}-name") == pool.name
    refute has_element?(lv, "#{id}-name a")

    assert words(lv, "#{id}-who-may") ==
             "Only owners and admins add a pool and join a machine to it."

    assert read_only?(lv)

    _pool_key = enrolled_key_fixture(ctx.scope, pool)
    lv = open(ctx)
    assert words(lv, "#{id}-state") == "Ready · gateway: #{gateway.name}"
    refute has_element?(lv, "#{id}-name a")
    refute has_element?(lv, "#{id}-who-may")
    assert has_element?(lv, "#set-up-continue")
  end

  test "a pool of the workspace whose runs may not go through the gateway it is set to", ctx do
    # A gateway of another workspace, which the pool's runs are not in.
    other = %{ctx.scope | workspace: workspace_fixture(ctx.organisation)}
    gateway = gateway_fixture(other)
    _gateway_key = node_key_fixture(other, gateway)

    pool = pool_fixture(ctx.scope)
    _pool_key = enrolled_key_fixture(ctx.scope, pool)

    pool
    |> Ecto.Changeset.change(gateway_choice: :named, gateway_id: gateway.id)
    |> Repo.update!()

    assert words(open(ctx), "#set-up-pool-#{pool.public_id}-state") ==
             "Not ready: the pool's runs may not go through the chosen gateway"
  end

  test "two pools of the workspace: each with its state, neither shown chosen, and no removal",
       ctx do
    first = pool_fixture(ctx.scope)
    second = pool_fixture(ctx.scope)

    lv = open(ctx)

    for pool <- [first, second] do
      id = "#set-up-pool-#{pool.public_id}"
      assert words(lv, "#{id}-state") == "Not ready: no active key"
      refute has_element?(lv, "#{id}-radio")
    end

    refute has_element?(lv, "#set-up-pool-choice")
    refute has_element?(lv, "#set-up-pool-instance")

    # The page sent the removal's events, as a page of one pool would.
    render_click(lv, "choose_pool", %{"pool" => %{"choice" => "shared"}})
    refute has_element?(lv, "#set-up-pool-remove")
    render_click(lv, "remove_pool", %{})
    assert Enum.map(workspace_pools(ctx.scope.workspace), & &1.id) == [first.id, second.id]
  end

  # The workspace's pools in use, as the step reads them.
  defp workspace_pools(workspace),
    do:
      for(
        %Node{workspace_id: id} = pool <- WorkspaceSetup.serving_pools(workspace),
        id != nil,
        do: pool
      )

  defp choose_workspace_pool(lv),
    do: lv |> form("#set-up-pool-choice", pool: %{choice: "workspace"}) |> render_change()

  # The command shown under the line `id`, as Copy writes it.
  defp command(lv, id), do: words(lv, "#{id}-command-line-text")

  test "an owner chooses the shared pool or a pool for the workspace, with the line under it",
       ctx do
    _instance_pool = ready_instance!()
    workspace = ctx.scope.workspace
    lv = open(ctx)

    assert has_element?(lv, "#set-up-pool-instance-radio[checked]")
    assert words(lv, "#set-up-pool-instance-name") == "Qory Pool"
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    refute has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    assert words(lv, "#set-up-pool-workspace-name") == "A pool for #{workspace.name}"

    assert words(lv, "#set-up-pool-workspace-line") ==
             "Runs in #{workspace.name} then wait for this pool, and the Qory Pool stops taking them."

    refute has_element?(lv, "#set-up-pool-add-button")

    choose_workspace_pool(lv)
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    assert words(lv, "#set-up-pool-add-button") == "Add pool"
    refute has_element?(lv, "#set-up-pool-taken")

    lv |> form("#set-up-pool-choice", pool: %{choice: "shared"}) |> render_change()
    assert has_element?(lv, "#set-up-pool-instance-radio[checked]")
    refute has_element?(lv, "#set-up-pool-add-button")
    assert workspace_pools(workspace) == []
  end

  test "Add pool makes a pool named as the workspace, and the instance's pool stops serving it",
       ctx do
    instance_pool = ready_instance!()
    workspace = ctx.scope.workspace
    assert [%Node{id: id}] = WorkspaceSetup.serving_pools(workspace)
    assert id == instance_pool.id

    lv = open(ctx)
    choose_workspace_pool(lv)
    lv |> element("#set-up-pool-add-button") |> render_click()

    assert [%Node{kind: :pool} = pool] = WorkspaceSetup.serving_pools(workspace)
    assert pool.name == workspace.name
    assert pool.workspace_id == workspace.id

    id = "#set-up-pool-#{pool.public_id}"
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    refute has_element?(lv, "#set-up-pool-instance-radio[checked]")
    refute has_element?(lv, "#set-up-pool-add-button")
    refute has_element?(lv, "#set-up-pool-remove")
    assert words(lv, "#{id}-name") == pool.name
    assert words(lv, "#{id}-state") == "Not ready: no active key"
    assert words(lv, "#{id}-code") == "Get the command"
    assert has_element?(lv, "#set-up-skip")
  end

  test "a second click, or a pool made meanwhile, makes no other pool and shows the one there",
       ctx do
    _instance_pool = ready_instance!()
    workspace = ctx.scope.workspace
    lv = open(ctx)
    other = open(ctx)
    choose_workspace_pool(lv)
    choose_workspace_pool(other)

    lv |> element("#set-up-pool-add-button") |> render_click()
    assert [pool] = workspace_pools(workspace)

    # The page sent Add pool again, as a second click would.
    render_click(lv, "add_pool", %{})
    assert [^pool] = workspace_pools(workspace)

    # The other page still shows the choice: its click makes no pool, and it reads again.
    other |> element("#set-up-pool-add-button") |> render_click()
    assert [^pool] = workspace_pools(workspace)
    assert has_element?(other, "#set-up-pool-workspace-radio[checked]")
    refute has_element?(other, "#set-up-pool-add-button")
    assert has_element?(other, "#set-up-pool-#{pool.public_id}")
    refute has_element?(other, "#set-up-pool-taken")
  end

  test "where another node of the workspace has the workspace's name, no pool is made, and the line says to rename it",
       ctx do
    workspace = ctx.scope.workspace
    node = node_fixture(ctx.scope, name: workspace.name)

    lv = open(ctx)
    choose_workspace_pool(lv)
    lv |> element("#set-up-pool-add-button") |> render_click()

    assert workspace_pools(workspace) == []
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    assert has_element?(lv, "#set-up-pool-add-button")

    assert words(lv, "#set-up-pool-taken") ==
             "Rename the machine #{node.name} on the Machines page, then add the pool. A machine of #{workspace.name} already has that name."

    # Once the node has another name, Add pool makes the pool.
    node |> Ecto.Changeset.change(name: "build-renamed") |> Repo.update!()
    lv |> element("#set-up-pool-add-button") |> render_click()
    assert [%Node{name: name}] = workspace_pools(workspace)
    assert name == workspace.name
    refute has_element?(lv, "#set-up-pool-taken")
  end

  test "a workspace name of 120 characters gives the pool its first 80", ctx do
    long = String.duplicate("Payments ", 13) <> "abc"
    assert String.length(long) == 120

    workspace =
      ctx.scope.workspace |> Ecto.Changeset.change(name: long) |> Repo.update!()

    lv = open(ctx)
    choose_workspace_pool(lv)
    lv |> element("#set-up-pool-add-button") |> render_click()

    assert [%Node{name: name}] = workspace_pools(workspace)
    assert name == long |> String.slice(0, 80) |> String.trim_trailing()
  end

  test "Get the command shows the pool's enrol command once, with Copy; then Get a new command",
       ctx do
    pool = pool_fixture(ctx.scope)
    id = "#set-up-pool-#{pool.public_id}"
    lv = open(ctx)
    refute has_element?(lv, "#{id}-command")

    lv |> element("#{id}-code") |> render_click()

    assert words(lv, "#{id}-command-run") == "On the machine for the pool #{pool.name}, run:"
    assert command(lv, id) =~ ~r{\Aqory access-key enrol \S+ \S+\z}

    assert words(lv, "#{id}-command-where") ==
             "Run this on the Linux machine with Docker that runs the runs in #{ctx.scope.workspace.name}. It joins that machine to the pool #{pool.name}. Install qory there first:"

    assert words(lv, "#{id}-command-install-text") ==
             "curl -fsSL https://raw.githubusercontent.com/qoryai/qory/main/install.sh | sh"

    assert has_element?(lv, "#{id}-command-install-copy")
    refute command(lv, id) =~ "--via"
    refute command(lv, id) =~ "--replace"
    assert has_element?(lv, "#{id}-command-line-copy")
    refute has_element?(lv, "#{id}-command-via-ca")
    assert words(lv, "#{id}-code") == "Get a new command"

    assert [%{node_id: node_id}] = Apiary.AccessKeys.list_enrolment_codes(ctx.scope, pool)
    assert node_id == pool.id
    shown = command(lv, id)

    # A page opened again shows no command, and Get a new command while the code waits.
    lv = open(ctx)
    refute has_element?(lv, "#{id}-command")
    assert words(lv, "#{id}-code") == "Get a new command"
    refute render(lv) =~ shown

    # Leaving the step and coming back: no command.
    lv |> element("#{id}-code") |> render_click()
    assert has_element?(lv, "#{id}-command")
    render_patch(lv, ctx.test_path)
    render_patch(lv, ctx.path)
    refute has_element?(lv, "#{id}-command")
    assert words(lv, "#{id}-code") == "Get a new command"
  end

  # The code a command shown on the line `id` carries: its last word.
  defp shown_code(lv, id), do: lv |> command(id) |> String.split(" ") |> List.last()

  # What a machine posts as `qory access-key enrol` with `code`: its new key, and the proof.
  defp enrol_request(code) do
    pair = Apiary.AccessKeysFixtures.ed25519_key_pair()
    now = System.os_time(:second)
    message = Apiary.Contract.SignedMessage.enrolment(code, pair.encoded, "build-01", now)
    proof = :crypto.sign(:eddsa, :none, message, [pair.secret, :ed25519])

    {:ok, request} =
      Apiary.Contract.Enrolment.decode(
        Jason.encode!(%{
          "version" => 1,
          "code" => code,
          "name" => "build-01",
          "public_key" => pair.encoded,
          "timestamp" => now,
          "proof" => Apiary.Contract.Ed25519.encode(proof)
        })
      )

    request
  end

  # The code's row expires `ms` from now: a code made by the context expires in minutes.
  defp expire_in(%{id: id}, ms) do
    at = DateTime.add(DateTime.utc_now(), ms, :millisecond)

    Repo.query!("UPDATE access_key_enrolment_codes SET expires_at = $2 WHERE id = $1", [
      Ecto.UUID.dump!(id),
      at
    ])
  end

  test "a machine that enrols with the command shown: the command goes, and the pool has its key",
       ctx do
    pool = pool_fixture(ctx.scope)
    id = "#set-up-pool-#{pool.public_id}"
    lv = open(ctx)
    lv |> element("#{id}-code") |> render_click()
    assert words(lv, "#{id}-state") == "Not ready: no active key"

    assert {:ok, key} = Apiary.AccessKeys.enrol(enrol_request(shown_code(lv, id)))
    assert key.node_id == pool.id

    # The page heard the key arrive, with no other read.
    refute has_element?(lv, "#{id}-command")
    assert words(lv, "#{id}-code") == "Get the command"

    assert words(lv, "#{id}-state") ==
             "Not ready: the pool is set to Direct, and runs need a gateway"
  end

  test "a code that expires while the step is open: the step reads it again, and the command goes",
       ctx do
    pool = pool_fixture(ctx.scope)
    id = "#set-up-pool-#{pool.public_id}"

    # A code got elsewhere, which expires first.
    {:ok, other, _code} = Apiary.AccessKeys.create_enrolment_code(ctx.scope, pool, %{})
    expire_in(other, 1_500)

    lv = open(ctx)
    assert words(lv, "#{id}-code") == "Get a new command"
    Process.sleep(1_800)
    assert words(lv, "#{id}-code") == "Get the command"

    # The command shown, its code set to expire soon, and a code cancelled elsewhere, which
    # the page hears: the read sets the timer at the shown code's expiry.
    lv |> element("#{id}-code") |> render_click()
    assert [shown] = Apiary.AccessKeys.list_enrolment_codes(ctx.scope, pool)
    expire_in(shown, 1_500)
    {:ok, cancelled, _code} = Apiary.AccessKeys.create_enrolment_code(ctx.scope, pool, %{})
    {:ok, _cancelled} = Apiary.AccessKeys.cancel_code(ctx.scope, cancelled)
    assert has_element?(lv, "#{id}-command")

    Process.sleep(1_800)
    refute has_element?(lv, "#{id}-command")
    assert words(lv, "#{id}-code") == "Get the command"
  end

  test "a pool whose runs go through a gateway: the command has --via and the line on a private authority",
       ctx do
    gateway = gateway_fixture(ctx.scope, url: "https://gateway.example")
    _gateway_key = node_key_fixture(ctx.scope, gateway)
    pool = pool_fixture(ctx.scope)
    _pool_key = node_key_fixture(ctx.scope, pool)
    id = "#set-up-pool-#{pool.public_id}"

    lv = open(ctx)
    lv |> element("#{id}-code") |> render_click()

    assert command(lv, id) =~ "--via https://gateway.example"
    assert command(lv, id) =~ "--replace"

    assert words(lv, "#{id}-command-via-ca") ==
             "If #{gateway.name}'s certificate is signed by a private certificate authority, add --via-ca-file and that authority's PEM file."
  end

  test "a sign-in older than 15 minutes gets the command all the same, as on the pool's Access key tab",
       ctx do
    pool = pool_fixture(ctx.scope)
    id = "#set-up-pool-#{pool.public_id}"
    an_hour_ago = DateTime.add(DateTime.utc_now(), -60, :minute)

    {:ok, lv, _html} =
      ctx.conn
      |> log_in_user(ctx.user, token_authenticated_at: an_hour_ago)
      |> live(ctx.path)

    lv |> element("#{id}-code") |> render_click()
    assert words(lv, "#{id}-command-run") == "On the machine for the pool #{pool.name}, run:"
  end

  test "a pool with two active keys offers no command", ctx do
    pool = pool_fixture(ctx.scope)
    _first = node_key_fixture(ctx.scope, pool)
    _second = node_key_fixture(ctx.scope, pool)
    id = "#set-up-pool-#{pool.public_id}"

    lv = open(ctx)
    refute has_element?(lv, "#{id}-code")

    render_click(lv, "pool_code", %{"pool" => pool.public_id})
    refute has_element?(lv, "#{id}-command")
    assert Apiary.AccessKeys.list_enrolment_codes(ctx.scope, pool) == []
  end

  test "a member sends the step's events: nothing is made", ctx do
    _instance_pool = ready_instance!()
    member = member(ctx.organisation)
    lv = open(ctx, member)
    render_click(lv, "choose_pool", %{"pool" => %{"choice" => "workspace"}})
    render_click(lv, "add_pool", %{})
    assert workspace_pools(ctx.scope.workspace) == []
    refute has_element?(lv, "#set-up-pool-add-button")
    assert read_only?(lv)

    pool = pool_fixture(ctx.scope)
    lv = open(ctx, member)
    render_click(lv, "pool_code", %{"pool" => pool.public_id})
    refute has_element?(lv, "#set-up-pool-#{pool.public_id}-command")
    assert Apiary.AccessKeys.list_enrolment_codes(ctx.scope, pool) == []
    assert read_only?(lv)
  end

  defmodule NoCodes do
    # An edition in which the person may make nodes, and may not make their codes.
    def check(_scope, :"access_key.create_code", _subject), do: {:error, :forbidden}
    def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
  end

  test "a person who may make a pool, and may not get its command: Add pool, then who acts",
       ctx do
    :ok = Apiary.Edition.put_test_stub(NoCodes)
    lv = open(ctx)

    choose_workspace_pool(lv)
    lv |> element("#set-up-pool-add-button") |> render_click()
    assert [pool] = workspace_pools(ctx.scope.workspace)

    id = "#set-up-pool-#{pool.public_id}"
    refute has_element?(lv, "#{id}-code")
    refute has_element?(lv, "#{id}-name a")

    assert words(lv, "#{id}-who-may") ==
             "Only owners and admins add a pool and join a machine to it."

    render_click(lv, "pool_code", %{"pool" => pool.public_id})
    refute has_element?(lv, "#{id}-command")
    assert Apiary.AccessKeys.list_enrolment_codes(ctx.scope, pool) == []
  end

  test "a person whom access_key.create_code no longer allows gets no command, and reads who acts",
       ctx do
    pool = pool_fixture(ctx.scope)
    lv = open(ctx)

    {1, _} =
      Repo.update_all(
        from(m in Membership,
          where: m.user_id == ^ctx.user.id and m.organisation_id == ^ctx.organisation.id
        ),
        set: [level: :member]
      )

    # A member reaches the workspaces they were added to: this one.
    :ok = workspace_access_fixture(ctx.organisation, ctx.user)

    lv |> element("#set-up-pool-#{pool.public_id}-code") |> render_click()
    refute has_element?(lv, "#set-up-pool-#{pool.public_id}-command")
    assert Apiary.AccessKeys.list_enrolment_codes(ctx.scope, pool) == []

    assert words(lv, "#flash-error") ==
             "Only owners and admins add a pool and join a machine to it."
  end

  test "who acts is the edition's line where it has one", ctx do
    :ok = Apiary.Edition.put_test_stub(Worded)
    member = member(ctx.organisation)

    lv = open(ctx, member)
    assert words(lv, "#set-up-pool-who-may") == "Harbour Ops enrols the pool."

    pool = pool_fixture(ctx.scope)
    lv = open(ctx, member)
    assert words(lv, "#set-up-pool-#{pool.public_id}-who-may") == "Harbour Ops enrols the pool."
  end

  defp choose_shared(lv),
    do: lv |> form("#set-up-pool-choice", pool: %{choice: "shared"}) |> render_change()

  # Whether the node `pool` is deleted.
  defp deleted?(pool), do: Repo.get!(Node, pool.id).deleted_at != nil

  test "with a pool of the workspace, an owner sees both choices, the pool chosen; Shared opens the removal, Cancel closes it",
       ctx do
    _instance_pool = ready_instance!()
    workspace = ctx.scope.workspace
    pool = pool_fixture(ctx.scope)
    lv = open(ctx)

    assert words(lv, "#set-up-pool-instance-name") == "Qory Pool"
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    refute has_element?(lv, "#set-up-pool-instance-radio[checked]")
    assert words(lv, "#set-up-pool-workspace-name") == "A pool for #{workspace.name}"
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    assert words(lv, "#set-up-pool-#{pool.public_id}-name") == pool.name
    refute has_element?(lv, "#set-up-pool-remove")

    choose_shared(lv)
    assert has_element?(lv, "#set-up-pool-instance-radio[checked]")

    assert words(lv, "#set-up-pool-remove-line") ==
             "Remove the pool #{pool.name}? Runs in #{workspace.name} then use the Qory Pool."

    refute has_element?(lv, "#set-up-pool-remove-enrolled")
    assert words(lv, "#set-up-pool-remove-button") == "Remove pool"
    assert words(lv, "#set-up-pool-remove-cancel") == "Cancel"

    lv |> element("#set-up-pool-remove-cancel") |> render_click()
    refute has_element?(lv, "#set-up-pool-remove")
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    refute deleted?(pool)

    # The workspace's pool chosen again closes the removal too, and Remove pool sent with
    # the removal closed deletes nothing.
    choose_shared(lv)
    choose_workspace_pool(lv)
    refute has_element?(lv, "#set-up-pool-remove")
    render_click(lv, "remove_pool", %{})
    refute deleted?(pool)

    # An entry to the step starts with the removal closed.
    choose_shared(lv)
    render_patch(lv, ctx.test_path)
    render_patch(lv, ctx.path)
    refute has_element?(lv, "#set-up-pool-remove")
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
  end

  test "Remove pool deletes the workspace's pool: Shared shows chosen, with no pool and no command",
       ctx do
    instance_pool = ready_instance!()
    workspace = ctx.scope.workspace
    pool = pool_fixture(ctx.scope)
    id = "#set-up-pool-#{pool.public_id}"
    lv = open(ctx)

    lv |> element("#{id}-code") |> render_click()
    assert has_element?(lv, "#{id}-command")

    choose_shared(lv)
    lv |> element("#set-up-pool-remove-button") |> render_click()

    assert deleted?(pool)
    assert [%Node{id: serving}] = WorkspaceSetup.serving_pools(workspace)
    assert serving == instance_pool.id

    assert has_element?(lv, "#set-up-pool-instance-radio[checked]")
    assert words(lv, "#set-up-pool-instance-state") == "Ready · gateway: Qory Gateway"
    refute has_element?(lv, "#set-up-pool-workspace-radio[checked]")
    refute has_element?(lv, id)
    refute has_element?(lv, "#{id}-command")
    refute has_element?(lv, "#set-up-pool-remove")
    refute has_element?(lv, "#set-up-pool-add-button")
    assert has_element?(lv, "#set-up-continue")
  end

  test "the line on the pool's machines shows only where a machine enrolled on the pool", ctx do
    _instance_pool = ready_instance!()
    pool = pool_fixture(ctx.scope)
    lv = open(ctx)
    choose_shared(lv)
    assert has_element?(lv, "#set-up-pool-remove-line")
    refute has_element?(lv, "#set-up-pool-remove-enrolled")

    %{access_key: key} = enrolled_key_fixture(ctx.scope, pool)
    assert Apiary.AccessKeys.active_key?(pool)
    lv = open(ctx)
    choose_shared(lv)

    assert words(lv, "#set-up-pool-remove-enrolled") ==
             "The machines in #{pool.name} stop taking runs, because the pool's access key is revoked."

    lv |> element("#set-up-pool-remove-button") |> render_click()
    assert deleted?(pool)
    refute Apiary.AccessKeys.active_key?(pool)
    assert Repo.get!(Apiary.AccessKeys.AccessKey, key.id).revoked_at != nil
  end

  test "a person whom node.delete no longer allows is refused, and the pool stays", ctx do
    _instance_pool = ready_instance!()
    pool = pool_fixture(ctx.scope)
    lv = open(ctx)
    choose_shared(lv)

    {1, _} =
      Repo.update_all(
        from(m in Membership,
          where: m.user_id == ^ctx.user.id and m.organisation_id == ^ctx.organisation.id
        ),
        set: [level: :member]
      )

    # A member reaches the workspaces they were added to: this one.
    :ok = workspace_access_fixture(ctx.organisation, ctx.user)

    lv |> element("#set-up-pool-remove-button") |> render_click()
    refute deleted?(pool)
    assert words(lv, "#flash-error") =~ "Only owners and admins delete machines."
    refute has_element?(lv, "#set-up-pool-remove")
  end

  test "a pool deleted meanwhile: Remove pool reads the step again, and Shared shows chosen",
       ctx do
    _instance_pool = ready_instance!()
    pool = pool_fixture(ctx.scope)
    lv = open(ctx)
    choose_shared(lv)

    pool |> Ecto.Changeset.change(deleted_at: DateTime.utc_now()) |> Repo.update!()

    lv |> element("#set-up-pool-remove-button") |> render_click()
    refute has_element?(lv, "#set-up-pool-#{pool.public_id}")
    refute has_element?(lv, "#set-up-pool-remove")
    assert has_element?(lv, "#set-up-pool-instance-radio[checked]")
    refute has_element?(lv, "#flash-error")
  end

  test "a second pool added elsewhere while the removal is open: Remove pool deletes nothing, and no removal is offered",
       ctx do
    _instance_pool = ready_instance!()
    pool = pool_fixture(ctx.scope)
    lv = open(ctx)
    choose_shared(lv)
    assert has_element?(lv, "#set-up-pool-remove")

    {:ok, second} = Apiary.Nodes.create_node(ctx.scope, %{kind: "pool", name: "second pool"})

    lv |> element("#set-up-pool-remove-button") |> render_click()
    refute deleted?(pool)
    refute deleted?(second)
    refute has_element?(lv, "#set-up-pool-remove")
    refute has_element?(lv, "#set-up-pool-choice")
    assert has_element?(lv, "#set-up-pool-#{pool.public_id}")
    assert has_element?(lv, "#set-up-pool-#{second.public_id}")
  end

  test "with no pool of the instance, an owner's pool shows alone, with no removal", ctx do
    pool = pool_fixture(ctx.scope)
    lv = open(ctx)

    refute has_element?(lv, "#set-up-pool-instance")
    refute has_element?(lv, "#set-up-pool-choice")
    assert has_element?(lv, "#set-up-pool-#{pool.public_id}-radio[checked][disabled]")

    render_click(lv, "choose_pool", %{"pool" => %{"choice" => "shared"}})
    render_click(lv, "remove_pool", %{})
    refute deleted?(pool)
  end

  test "with no pool of the instance, Shared shows not ready for no pool, for an instance admin, and no removal is offered",
       ctx do
    pool = pool_fixture(ctx.admin)
    lv = open_admin(ctx)

    assert words(lv, "#set-up-pool-instance-name") == "Qory Pool"
    assert words(lv, "#set-up-pool-instance-state") == "Not ready: no pool"
    assert has_element?(lv, "#set-up-pool-instance-radio[disabled]")
    refute has_element?(lv, "#set-up-pool-instance-radio[checked]")
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")

    # The page sent the removal's events, as a page with the instance's pool would.
    render_click(lv, "choose_pool", %{"pool" => %{"choice" => "shared"}})
    refute has_element?(lv, "#set-up-pool-remove")
    render_click(lv, "remove_pool", %{})
    render_click(lv, "keep_pool", %{})
    refute deleted?(pool)
    refute has_element?(lv, "#set-up-pool-remove")
    assert has_element?(lv, "#set-up-pool-workspace-radio[checked]")
  end

  test "a person who may not delete nodes gets no removal: the pool shows as before", ctx do
    pool = pool_fixture(ctx.scope)
    id = "#set-up-pool-#{pool.public_id}"
    member = member(ctx.organisation)
    lv = open(ctx, member)

    refute has_element?(lv, "#set-up-pool-choice")
    refute has_element?(lv, "#set-up-pool-instance")
    assert has_element?(lv, "#{id}-radio[checked][disabled]")

    render_click(lv, "choose_pool", %{"pool" => %{"choice" => "shared"}})
    render_click(lv, "remove_pool", %{})
    render_click(lv, "keep_pool", %{})
    refute has_element?(lv, "#set-up-pool-remove")
    refute deleted?(pool)
    assert read_only?(lv)
  end
end

defmodule ApiaryWeb.WorkspaceSetupLive.HarnessLaterTest do
  # The Harness step's last line shows where the harness changes later: the settings'
  # Harness, with the `workflow_model` feature or without it, and the settings list that
  # page; and About harnesses' paragraph on versions, as the settings' Harness has it.
  # Not async: the features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures

  setup %{conn: conn} do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    %{conn: log_in_user(conn, user), organisation: organisation, scope: scope}
  end

  defp later(ctx) do
    {:ok, lv, _html} =
      live(ctx.conn, ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/harness")

    lv
    |> element("#set-up-later")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.trim()
  end

  defp tabs(ctx) do
    {:ok, _lv, html} = live(ctx.conn, ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/settings")
    for [_, key] <- Regex.scan(~r/id="settings-tab-([a-z_]+)"/, html), do: key
  end

  defp versions(ctx) do
    {:ok, lv, _html} =
      live(ctx.conn, ~p"/#{ctx.organisation}/#{ctx.scope.workspace}/set-up/harness")

    lv
    |> element("#harness-about-versions")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.trim()
  end

  @tag with_features: [:observability, :security, :secrets, :factory, :workflow_model]
  test "with the workflow model: Harness, which the settings list beside Workflows", ctx do
    assert later(ctx) == "You can change this later in Workspace settings › Harness."
    assert "harness" in tabs(ctx)
    assert "workflows" in tabs(ctx)

    assert versions(ctx) ==
             "A run uses the commit its process version came from. Keep the process at the latest moves that commit at each new commit on the branch. A fixed version uses that tag or commit."
  end

  @tag with_features: [:observability, :security, :secrets, :factory]
  test "without it: Harness, which the settings list", ctx do
    assert later(ctx) == "You can change this later in Workspace settings › Harness."
    assert "harness" in tabs(ctx)
    refute "workflows" in tabs(ctx)

    assert versions(ctx) =~
             "Always the latest on a branch: a run uses the branch's newest commit."
  end
end

defmodule ApiaryWeb.WorkspaceSetupLive.ModelProxiesTest do
  # The Model step's Provider and, under Add a key, the catalogue's Provider leave out a provider whose
  # description lists no models, such as LiteLLM, unless the feature `model_proxies` is on.
  # Not async: the features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures

  alias Apiary.{Connections, Repo}
  alias Apiary.ModelChoices.ModelChoice

  setup %{conn: conn} = ctx do
    %{user: user, organisation: organisation, scope: scope} = sign_up_fixture()
    anthropic = provider!(scope, %{provider: "anthropic"})

    # Added while the feature was on: with it off, a LiteLLM provider is not added.
    litellm =
      Apiary.ConnectionsFixtures.provider_added_with_model_proxies!(
        ctx,
        scope,
        with_key(%{
          provider: "litellm",
          settings: %{"address" => "https://litellm.example.com"}
        })
      )

    %{
      conn: log_in_user(conn, user),
      organisation: organisation,
      scope: scope,
      anthropic: anthropic,
      litellm: litellm
    }
  end

  defp provider!(scope, attrs) do
    {:ok, provider} = Connections.create_provider(scope, with_key(attrs))
    provider
  end

  defp with_key(attrs),
    do: Map.put(attrs, :keys, [%{value_id: "main", value: "sk-set-up-proxies-0123456789"}])

  # Provider's values, then those of the catalogue's Provider under Add a key.
  defp offers(ctx) do
    {:ok, lv, _html} = live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/model")
    keys = values(lv, "model[source]")
    lv |> form("#set-up-model-form", model: %{source: "add"}) |> render_change()
    {keys, values(lv, "model[provider]")}
  end

  # The workspace's choice (level 5), as stored.
  defp workspace_choice(ctx) do
    workspace_id = ctx.scope.workspace.id

    Repo.one!(
      from c in ModelChoice, where: c.workspace_id == ^workspace_id and is_nil(c.target_id)
    )
  end

  defp words(lv, selector) do
    lv
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp values(lv, name) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s{#set-up-model-form input[type=radio][name="#{name}"]})
    |> LazyHTML.attribute("value")
  end

  @tag with_features: Apiary.Features.all() -- [:model_proxies]
  test "off: Provider and the catalogue's Provider leave out LiteLLM", ctx do
    assert offers(ctx) ==
             {[ctx.anthropic.public_id, "add"],
              ~w(anthropic claude-subscription deepseek openai openai-subscription openrouter)}
  end

  @tag with_features: Apiary.Features.all() -- [:model_proxies]
  test "off: a revisit shows the workspace's LiteLLM key and tiers, and Continue keeps them unchanged; Provider leaves it out",
       ctx do
    tiers = %{
      "thinking" => %{"model" => "proxy-large"},
      "balanced" => %{"model" => "proxy-medium"},
      "light" => %{"model" => "proxy-small"}
    }

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(ctx.scope, :workspace, %{
        provider: ctx.litellm.public_id,
        tiers: tiers,
        model: "proxy-large"
      })

    stored = workspace_choice(ctx)
    {:ok, lv, _html} = live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/model")

    assert has_element?(
             lv,
             ~s{#set-up-model-form input[name="model[source]"][value="#{ctx.litellm.public_id}"][checked]}
           )

    # The tiers are text fields with the stored models, and no Effort.
    for {tier, %{"model" => model} = _entry} <- tiers,
        do:
          assert(
            has_element?(
              lv,
              ~s{#set-up-model-tiers input[type=text][name="model[tiers][#{tier}][model]"][value="#{model}"]}
            )
          )

    refute has_element?(lv, "#set-up-model-tiers select")
    refute has_element?(lv, "#set-up-continue[disabled]")

    lv |> form("#set-up-model-form") |> render_submit()
    assert_patch(lv, ~p"/#{ctx.organisation}/main/set-up/harness")

    # Nothing is written: the row is as it was, its tiers and its time of change too.
    assert workspace_choice(ctx) == stored

    assert {keys, providers} = offers(ctx)
    assert Enum.sort(keys) == Enum.sort([ctx.anthropic.public_id, ctx.litellm.public_id, "add"])
    refute "litellm" in providers
  end

  # Add a key with LiteLLM, sent as a request past the step's list, with a model id for
  # each tier.
  @add_litellm %{
    "model" => %{
      "source" => "add",
      "provider" => "litellm",
      "key" => "sk-set-up-proxies-added-0123456789",
      "address" => "https://litellm.example.com",
      "tiers" => %{
        "thinking" => %{"model" => "proxy-large"},
        "balanced" => %{"model" => "proxy-medium"},
        "light" => %{"model" => "proxy-small"}
      }
    }
  }

  @tag with_features: Apiary.Features.all() -- [:model_proxies]
  test "off: Add a key with LiteLLM is refused, and nothing is stored", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/model")
    render_click(lv, "choose_model", @add_litellm)
    html = render_click(lv, "save_model", @add_litellm)

    assert html =~ "Turn on the feature Model proxies to add LiteLLM: it lists no models."
    assert {:ok, providers} = Connections.list_providers(ctx.scope)

    assert Enum.sort(Enum.map(providers, & &1.id)) ==
             Enum.sort([ctx.anthropic.id, ctx.litellm.id])
  end

  @tag with_features: Apiary.Features.all()
  test "on: Add a key with LiteLLM stores the provider and the tiers typed", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/model")
    render_click(lv, "choose_model", @add_litellm)
    render_click(lv, "save_model", @add_litellm)

    assert {:ok, providers} = Connections.list_providers(ctx.scope)
    assert [added] = Enum.reject(providers, &(&1.id in [ctx.anthropic.id, ctx.litellm.id]))
    assert added.provider_kind == "litellm"

    choice = workspace_choice(ctx)
    assert choice.connection_id == added.id
    assert choice.tiers == @add_litellm["model"]["tiers"]
  end

  @tag with_features: Apiary.Features.all()
  test "on: Add a key with LiteLLM and a model id a save refuses shows the refusal on that tier, and adds no provider and no key",
       ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/model")
    lv |> form("#set-up-model-form", model: %{source: "add"}) |> render_change()
    lv |> form("#set-up-model-form", model: %{provider: "litellm"}) |> render_change()

    long = String.duplicate("m", 201)

    for bad <- ["proxy large", long] do
      sent = put_in(@add_litellm, ["model", "tiers", "balanced", "model"], bad)
      render_click(lv, "choose_model", sent)

      assert words(lv, "#model_tiers_balanced_model-error") ==
               "Use 1 to 200 ASCII letters, digits and punctuation with no space, starting with a letter or a digit."

      refute has_element?(lv, "#model_tiers_thinking_model-error")
      assert has_element?(lv, "#set-up-continue[disabled]")

      render_click(lv, "save_model", sent)

      assert {:ok, providers} = Connections.list_providers(ctx.scope)

      assert Enum.sort(Enum.map(providers, & &1.id)) ==
               Enum.sort([ctx.anthropic.id, ctx.litellm.id])

      assert {:ok, []} = Apiary.Secrets.list_provider_keys(ctx.scope, :workspace)

      assert Repo.all(from c in ModelChoice, where: c.workspace_id == ^ctx.scope.workspace.id) ==
               []
    end
  end

  @tag with_features: Apiary.Features.all()
  test "on: LiteLLM's tiers are text fields for any model id, with no Effort", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/#{ctx.organisation}/main/set-up/model")
    assert has_element?(lv, "#set-up-model-tiers select")
    lv |> form("#set-up-model-form", model: %{source: "add"}) |> render_change()
    lv |> form("#set-up-model-form", model: %{provider: "litellm"}) |> render_change()

    assert has_element?(lv, "#set-up-model-tiers-h", "Model per tier")

    for tier <- ApiaryWeb.ModelTiers.shown(),
        do:
          assert(
            has_element?(
              lv,
              ~s{#set-up-model-tiers input[type=text][name="model[tiers][#{tier}][model]"][value=""]}
            )
          )

    refute has_element?(lv, "#set-up-model-tiers select")
    assert has_element?(lv, "#set-up-continue[disabled]")

    # The provider to reuse has text fields too.
    lv
    |> form("#set-up-model-form", model: %{source: ctx.litellm.public_id})
    |> render_change()

    assert has_element?(lv, "#set-up-model-tiers-h", "Model per tier")

    lv
    |> form("#set-up-model-form", model: %{tiers: @add_litellm["model"]["tiers"]})
    |> render_change()

    refute has_element?(lv, "#set-up-continue[disabled]")
  end

  @tag with_features: Apiary.Features.all()
  test "on: Provider and the catalogue's Provider offer LiteLLM", ctx do
    {keys, providers} = offers(ctx)
    assert Enum.sort(keys) == Enum.sort([ctx.anthropic.public_id, ctx.litellm.public_id, "add"])

    assert providers ==
             ~w(anthropic claude-subscription deepseek litellm openai openai-subscription openrouter)
  end
end
