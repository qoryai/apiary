defmodule ApiaryWeb.InstanceLive.ApplicationsTest do
  # Instance settings › Applications (`ApiaryWeb.InstanceLive.Applications`): the section
  # in the Instance level's menu, the list, Add application, an application's page and its
  # removal, the refusals under their fields, the recent sign-in, the Activity entries, and
  # a path that does not exist for anyone but an instance admin. Not async: a test of an
  # instance admin hides the instance's organisation, a row every test shares.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.AccountsFixtures, only: [set_password: 1, valid_user_password: 0]
  import Apiary.ConnectedApplicationsFixtures

  alias Apiary.ConnectedApplications

  @index "/instance/applications"
  @wrong_address "Correct the address: write it as https://, a host, an optional port and an optional path."

  setup do
    delete_applications()
    Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetUpFinished)
  end

  defp text(view, selector),
    do:
      view
      |> element(selector)
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")

  defp values(attrs \\ %{}) do
    Map.merge(
      %{
        name: "Reports",
        address: "https://reports.example.com",
        return_address: "https://reports.example.com/signed-in",
        public_key: Jason.encode!(Map.delete(application_key(), "d"))
      },
      attrs
    )
  end

  defp save(view, params),
    do: view |> form("#application-form", application: params) |> render_submit()

  # What the field's error says, under it.
  defp refusal(view, field), do: text(view, "#application_#{field}-error")

  defp minutes_ago(minutes), do: DateTime.add(DateTime.utc_now(:second), -minutes, :minute)

  defp signed_in_long_ago(view) do
    old = minutes_ago(21)

    :sys.replace_state(view.pid, fn state ->
      put_in(state.socket.assigns.current_scope.user.authenticated_at, old)
    end)
  end

  describe "for an instance admin" do
    setup do
      Apiary.EditionKit.hide_instance_organisation()
      :ok
    end

    setup :register_and_log_in_user

    test "is a section of the Instance level", %{scope: scope} do
      assert %{label: "Applications", path: @index} =
               Enum.find(
                 ApiaryWeb.Layouts.instance_sections(scope),
                 &(&1.key == :applications)
               )
    end

    test "says so when there is none", %{conn: conn} do
      {:ok, view, html} = live(conn, @index)

      assert html =~ ~r{<title[^>]*>\s*Applications · Instance settings · Qory Apiary\s*</title>}
      assert html =~ "Applications people sign in to with their Qory account."
      assert html =~ "No application yet"
      refute has_element?(view, "#applications")
    end

    test "lists each application with its address, its name opening it", %{conn: conn} do
      application = application_fixture(%{name: "Reports"})
      {:ok, view, html} = live(conn, @index)

      assert text(view, "#application-#{application.id}") == "Reports #{application.address}"
      refute html =~ "No application yet"

      view |> element("#application-#{application.id} a", "Reports") |> render_click()
      assert_patch(view, "#{@index}/#{application.id}")
    end

    test "adds an application, which the sidebar then links to", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, @index)
      view |> element("#application-add") |> render_click()
      assert_patch(view, @index <> "/new")
      refute has_element?(view, "#application-danger")

      save(view, values())
      assert_patch(view, @index)

      assert [%{name: "Reports", address: "https://reports.example.com"} = application] =
               ConnectedApplications.list()

      assert render(view) =~ "Reports added."
      assert has_element?(view, "#application-#{application.id}")

      assert view |> element("#nav-application-#{application.id}") |> render() =~
               ConnectedApplications.link(application, scope.organisation)
    end

    test "says what to correct under each field, and keeps what was typed", %{conn: conn} do
      taken = application_fixture()
      {:ok, view, _html} = live(conn, @index <> "/new")

      save(view, %{})
      name = "Write a name of 1 to 100 characters on one line, with no tabs."
      key = "Paste a P-256 public key as a JWK."
      assert refusal(view, "name") == name
      assert refusal(view, "address") == @wrong_address
      assert refusal(view, "return_address") == @wrong_address
      assert refusal(view, "public_key") == key

      save(view, values(%{address: "http://reports.example.com", public_key: "not a key"}))
      assert refusal(view, "address") == @wrong_address
      assert refusal(view, "public_key") == key
      refute has_element?(view, "#application_name-error")
      assert has_element?(view, "#application_address[value='http://reports.example.com']")

      long = "https://reports.example.com/" <> String.duplicate("a", 300)
      save(view, values(%{address: long}))
      assert refusal(view, "address") == "Write at most 255 characters."

      save(view, values(%{address: taken.address <> "/"}))
      assert refusal(view, "address") == "Choose another address: #{taken.address} exists."

      assert ConnectedApplications.list() == [taken]
    end

    test "refuses a private key and takes it out of the form", %{conn: conn} do
      key = application_key()
      {:ok, view, _html} = live(conn, @index <> "/new")

      html = save(view, values(%{public_key: Jason.encode!(key)}))
      assert refusal(view, "public_key") == "This is the private key. Paste the public key."
      refute html =~ key["d"]
      assert ConnectedApplications.list() == []
    end

    test "changes an application", %{conn: conn} do
      application = application_fixture(%{name: "Reports"})
      {:ok, view, html} = live(conn, "#{@index}/#{application.id}")

      assert html =~ ~r{<title[^>]*>\s*Reports · Applications · Instance settings}
      assert has_element?(view, "#application_address[value='#{application.address}']")
      # The key as it was given, in the order a JWK is written in.
      assert text(view, "#application_public_key") =~
               ~r/^{ "kty": "EC", "crv": "P-256", "x": "[^"]+", "y": "[^"]+" }$/

      # Saved as it is shown, but for the name.
      view |> form("#application-form", application: %{name: "Accounts"}) |> render_submit()
      assert_patch(view, @index)
      assert render(view) =~ "Accounts saved."

      assert ConnectedApplications.get(application.id) |> Map.take([:name, :public_key]) ==
               %{name: "Accounts", public_key: application.public_key}
    end

    test "refuses to empty what an application has", %{conn: conn} do
      application = application_fixture()
      {:ok, view, _html} = live(conn, "#{@index}/#{application.id}")

      save(view, %{name: "", address: "", return_address: "", public_key: ""})
      assert refusal(view, "address") == @wrong_address
      for field <- ~w(name return_address public_key), do: assert(refusal(view, field) != "")
      assert ConnectedApplications.list() == [application]
    end

    test "removes an application after a confirmation in place", %{conn: conn} do
      application = application_fixture(%{name: "Reports"})
      {:ok, view, _html} = live(conn, "#{@index}/#{application.id}")

      assert text(view, "#application-danger") =~
               "People can no longer sign in to it with their Qory account."

      view |> element("#application-remove-button") |> render_click()
      assert_patch(view, "#{@index}/#{application.id}/remove")
      assert text(view, "#application-danger") =~ "Remove Reports?"

      view |> element("#application-danger form") |> render_submit()
      assert_patch(view, @index)
      assert render(view) =~ "Reports is removed."
      refute has_element?(view, "#nav-application-#{application.id}")
      assert ConnectedApplications.list() == []
    end

    test "leads to the list for an application that does not exist", %{conn: conn} do
      for path <- ["/#{Ecto.UUID.generate()}", "/x1", "/x1/remove"] do
        assert {:error, {:live_redirect, %{to: @index}}} = live(conn, @index <> path)
      end
    end

    test "asks for a recent sign-in before a form opens, and leads back to it", %{user: user} do
      application = application_fixture()
      user = set_password(user)

      for path <- ["/new", "/#{application.id}", "/#{application.id}/remove"] do
        path = @index <> path
        conn = log_in_user(build_conn(), user, token_authenticated_at: minutes_ago(16))

        # From the list, with no request of its own, and at the address.
        {:ok, view, _html} = live(conn, @index)
        assert {:error, {:redirect, %{to: ^path}}} = render_patch(view, path)

        conn = get(conn, path)
        assert redirected_to(conn) == ~p"/users/log-in"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                 "You must re-authenticate to access this page."

        log_in = %{"email" => user.email, "password" => valid_user_password()}
        conn = post(conn, ~p"/users/log-in", %{"user" => log_in})
        assert redirected_to(conn) == path
        {:ok, view, _html} = live(conn, path)
        assert has_element?(view, "#application-form")
      end
    end

    test "a sign-in that grows old while the form is open leads a change to the log-in page", %{
      conn: conn
    } do
      application = application_fixture()

      path = @index <> "/new"
      {:ok, view, _html} = live(conn, path)
      signed_in_long_ago(view)
      assert {:error, {:redirect, %{to: ^path}}} = save(view, values())

      # What is typed stays as the removal opens, though the form would not open now.
      path = "#{@index}/#{application.id}"
      {:ok, view, _html} = live(conn, path)
      view |> form("#application-form", application: %{name: "Typed"}) |> render_change()
      signed_in_long_ago(view)
      view |> element("#application-remove-button") |> render_click()
      assert has_element?(view, "#application_name[value='Typed']")

      path = path <> "/remove"

      assert {:error, {:redirect, %{to: ^path}}} =
               view |> element("#application-danger form") |> render_submit()

      assert ConnectedApplications.list() == [application]
    end

    test "Activity says what was added, changed and removed", %{conn: conn, scope: scope} do
      scope = %{scope | user: %{scope.user | authenticated_at: DateTime.utc_now()}}
      {:ok, application} = ConnectedApplications.create(scope, values())

      {:ok, application} =
        ConnectedApplications.update(scope, application, %{
          name: "Accounts",
          public_key: Map.delete(application_key(), "d")
        })

      {:ok, _application} = ConnectedApplications.delete(scope, application)

      {:ok, view, _html} = live(conn, "/#{scope.organisation.slug}/audit-log")
      render_async(view)

      for {action, said, subject} <- [
            {"create", "Added an application", "Reports"},
            {"edit", "Changed an application", "Accounts"},
            {"delete", "Removed an application", "Accounts"}
          ] do
        {:ok, %{entries: [entry]}} =
          Apiary.Audit.list_entries(scope, %{action: "connected_application.#{action}"})

        assert text(view, "#entry-#{entry.id}-action") =~ said
        assert text(view, "#entry-#{entry.id}") =~ subject

        if action == "edit" do
          change = text(view, "#entry-#{entry.id}-change")
          assert change =~ "Name: Reports → Accounts"
          assert change =~ "Public key"
        end
      end
    end
  end

  describe "for anyone else" do
    setup :register_and_log_in_user

    test "the pages are not found, and the menu has no such section", %{conn: conn, scope: scope} do
      application = application_fixture()

      for path <- ["", "/new", "/#{application.id}", "/#{application.id}/remove"] do
        assert_raise ApiaryWeb.NotFound, fn -> live(conn, @index <> path) end
      end

      refute Enum.any?(ApiaryWeb.Layouts.instance_sections(scope), &(&1.key == :applications))
    end
  end
end
