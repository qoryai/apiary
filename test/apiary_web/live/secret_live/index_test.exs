defmodule ApiaryWeb.SecretLive.IndexTest do
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Repo, Secrets, Variables}
  alias Apiary.Audit.Entry
  alias Apiary.Secrets.Value

  @moduletag needs: :secrets

  # A value that must never come back to a browser: neither after its save, nor after a
  # refused one.
  @value "ghp_exampleTokenValue0123456789"

  # What the line of each view says a run receives (`not_on_runs/1`): the Secrets tab, its
  # security policy alone; the Variables tab, its variables when it starts.
  @variables_words "A run receives these variables when it starts. A change reaches the next run."

  setup :register_and_log_in_user

  defp secrets_path(scope, rest \\ ""),
    do: "/#{scope.organisation.slug}/#{scope.workspace.slug}/settings/secrets#{rest}"

  defp variables_path(scope, rest \\ ""),
    do: "/#{scope.organisation.slug}/#{scope.workspace.slug}/settings/variables#{rest}"

  defp secret!(scope, attrs) do
    {:ok, secret} = Secrets.create_secret(scope, Map.merge(%{value: @value}, attrs))
    secret
  end

  defp variable!(scope, holder, name, value, attrs \\ %{}) do
    {:ok, variable} =
      Variables.create_variable(scope, holder, Map.merge(%{name: name, value: value}, attrs))

    variable
  end

  defp target!(scope, path) do
    Apiary.NodesFixtures.target_fixture(%{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      system: "github.example",
      path: path,
      first_seen_at: DateTime.utc_now()
    })
  end

  defp reveal(scope, secret, value_id \\ nil),
    do: Secrets.reveal_for_sealing(scope.workspace, secret.public_id, value_id)

  defp secrets(scope) do
    {:ok, secrets} = Secrets.list_secrets(scope)
    secrets
  end

  defp member_conn(scope, level) do
    %{user: user} = member_fixture(scope, level)
    log_in_user(build_conn(), user)
  end

  defp refute_value(html), do: refute(html =~ @value)

  # The words of the element `selector`, without its markup, on one line.
  defp words(lv, selector),
    do:
      lv
      |> element(selector)
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")

  # The line that says which variables the agent reads, on every view of the Variables tab.

  # The nonce and the ciphertext of each of a secret's values, as the database has them.
  defp sealed_rows(secret) do
    Repo.all(from v in Value, where: v.secret_id == ^secret.id, select: {v.nonce, v.ciphertext})
  end

  # The page's state holds none of the sealed bytes, and its form's changeset no nonce nor
  # ciphertext, in its data or its changes.
  defp refute_sealed_state(lv, rows) do
    assigns = :sys.get_state(lv.pid).socket.assigns
    bytes = :erlang.term_to_binary(assigns)

    for {nonce, ciphertext} <- rows, sealed <- [nonce, ciphertext] do
      assert :binary.match(bytes, sealed) == :nomatch
    end

    case assigns[:form] do
      %Phoenix.HTML.Form{source: %Ecto.Changeset{} = changeset} ->
        for field <- [:nonce, :ciphertext] do
          assert Map.get(changeset.data, field) == nil
          refute Map.has_key?(changeset.changes, field)
        end

      _none ->
        :ok
    end
  end

  # A page's or a dialog's path the page refuses as it opens: back to the list, with why.
  defp refused_at(conn, path) do
    assert {:error, {:live_redirect, %{flash: flash, to: to}}} = live(conn, path)
    refute String.contains?(to, ["/new", "/delete", "/change", "/lock", "/rename"])
    flash["error"]
  end

  describe "the section" do
    test "is one entry of the workspace's settings, for every member", %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/settings")
      assert has_element?(lv, "#settings-tab-secrets", "Secrets and variables")

      {:ok, lv, _html} = live(member_conn(scope, :member), secrets_path(scope))
      assert has_element?(lv, "#settings-tab-secrets[aria-current=page]")
      assert has_element?(lv, "#secrets-tabs-secrets[aria-current=page]")
    end

    test "has two tabs under its title, links with their counts, each with its own panel",
         %{conn: conn, scope: scope} do
      secret!(scope, %{name: "FORGE_TOKEN"})
      variable!(scope, :workspace, "NODE_ENV", "production")
      variable!(scope, :workspace, "NPM_REGISTRY", "https://registry.example.com")
      names = "#{scope.workspace.name} · #{scope.organisation.name}"

      {:ok, lv, _html} = live(conn, secrets_path(scope))

      # The section is the h1, the level is the frame's: the breadcrumb ends with the
      # section, the page.
      assert has_element?(lv, "h1#settings-section-title", "Secrets and variables")
      assert has_element?(lv, "#breadcrumb-settings", "Workspace settings")
      assert has_element?(lv, "#breadcrumb-section[aria-current=page]", "Secrets and variables")
      assert page_title(lv) =~ "Secrets and variables · Workspace settings · #{names}"

      # The tabs are links in a navigation named by the section, not an ARIA tablist.
      assert has_element?(lv, "nav#secrets-tabs[aria-label='Secrets and variables']")
      refute has_element?(lv, "#secrets-tabs [role=tab]")
      refute has_element?(lv, "#secrets-tabs[role=tablist]")
      refute has_element?(lv, "#secrets-views")

      assert has_element?(
               lv,
               "#secrets-tabs a#secrets-tabs-secrets[href='#{secrets_path(scope)}'][aria-current=page]",
               "Secrets"
             )

      assert has_element?(lv, "#secrets-tabs-secrets .q-tabs-n", "1")

      assert has_element?(
               lv,
               "#secrets-tabs a#secrets-tabs-variables[href='#{variables_path(scope)}']:not([aria-current])",
               "Variables"
             )

      assert has_element?(lv, "#secrets-tabs-variables .q-tabs-n", "2")

      # The header's action does not change with the tab: each tab's New is in its panel,
      # beside its search.
      refute has_element?(lv, "#settings-section-secrets .q-settings-actions")
      assert has_element?(lv, "#secrets-tabs-panel .q-bar #new-secret")
      assert has_element?(lv, "#secrets-tabs-panel .q-bar #secrets-search")
      refute has_element?(lv, "#new-variable")

      # One status line, there from the start: nothing to say on arrival.
      assert lv |> element("#secrets-and-variables-status[role=status]") |> render() =~
               ~r{<div[^>]*>\s*</div>}

      lv |> element("#secrets-tabs-variables") |> render_click()
      assert_patch(lv, variables_path(scope))

      assert has_element?(lv, "#secrets-tabs-variables[aria-current=page]")
      refute has_element?(lv, "#secrets-tabs-secrets[aria-current]")
      # A tab is not a segment: on either tab the breadcrumb ends with the section, the
      # page, and the second column marks it the same way.
      assert crumbs(lv) == [
               {"Workspace settings", workspace_path(scope, "/settings")},
               {"Secrets and variables", nil}
             ]

      assert has_element?(lv, "#breadcrumb-section[aria-current=page]", "Secrets and variables")
      assert has_element?(lv, "#settings-tab-secrets[aria-current=page]")

      assert page_title(lv) =~
               "Variables · Secrets and variables · Workspace settings · #{names}"

      assert has_element?(lv, "#secrets-and-variables-status", "Variables, 2")
      assert has_element?(lv, "#secrets-tabs-panel .q-bar #new-variable")
      assert has_element?(lv, "#secrets-tabs-panel .q-bar #variables-search")
      refute has_element?(lv, "#new-secret")

      assert has_element?(
               lv,
               "#secrets-tabs-panel #not-on-runs",
               @variables_words
             )

      lv |> element("#secrets-tabs-secrets") |> render_click()
      assert_patch(lv, secrets_path(scope))
      assert has_element?(lv, "#secrets-and-variables-status", "Secrets, 1")
      assert has_element?(lv, "#settings-tab-secrets[aria-current=page]")

      # A search says what it left, in the same line.
      lv |> form("#secrets-search", q: "forge") |> render_change()
      assert has_element?(lv, "#secrets-and-variables-status", "1 secret matches")
      refute has_element?(lv, "#secrets-and-variables-status", "Secrets, 1")
    end

    test "shows no tabs on a page of a form", %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, variables_path(scope, "/new"))

      refute has_element?(lv, "#secrets-tabs")
      refute has_element?(lv, "#secrets-and-variables-status")
      assert has_element?(lv, "#settings-tab-secrets[aria-current=true]")

      # The tabs are not segments: the trail goes from the section to the page.
      assert has_element?(lv, "#breadcrumb-settings", "Workspace settings")

      assert has_element?(
               lv,
               "#breadcrumb a#breadcrumb-section[href='#{variables_path(scope)}']",
               "Secrets and variables"
             )

      assert has_element?(lv, "#breadcrumb [aria-current=page]", "New variable")

      assert page_title(lv) =~
               "New variable · Workspace settings · #{scope.workspace.name} · #{scope.organisation.name}"
    end

    test "is another organisation's to read, not this one's", %{scope: scope} do
      other = sign_up_fixture()
      conn = log_in_user(build_conn(), other.user)

      assert get(conn, secrets_path(scope)).status == 404
      assert get(conn, variables_path(scope)).status == 404
    end
  end

  describe "secrets, as an owner" do
    test "starts empty, and a new secret is saved without its value coming back",
         %{conn: conn, scope: scope} do
      {:ok, lv, html} = live(conn, secrets_path(scope))
      assert has_element?(lv, "#secrets-empty")
      assert html =~ "New secret"

      # What a run receives, which the view says once.
      assert has_element?(
               lv,
               "#not-on-runs",
               "A run receives these secrets when it starts. A change reaches the next run."
             )

      refute html =~ "the runs of this workspace are given"
      refute html =~ "runs are given"
      refute has_element?(lv, "#secrets-read-only")

      lv |> element("#new-secret") |> render_click()
      assert_patch(lv, secrets_path(scope, "/new"))

      # A page of the section, not a dialog over the list: the section's list beside it,
      # the breadcrumb ending with the section and the page, Cancel back to the list.
      refute has_element?(lv, "#secret-dialog")
      refute has_element?(lv, "#secrets")
      assert has_element?(lv, "#settings-tab-secrets[aria-current=true]")
      assert has_element?(lv, "#secret-page-title", "New secret")
      refute has_element?(lv, "#secret-page-back")

      assert has_element?(
               lv,
               "#secret-page #not-on-runs",
               "A run receives these secrets when it starts. A change reaches the next run."
             )

      refute render(lv) =~ "runs are given"
      refute has_element?(lv, "#secrets-tabs")
      assert has_element?(lv, "#breadcrumb-settings", "Workspace settings")
      assert has_element?(lv, "#breadcrumb a#breadcrumb-section", "Secrets and variables")
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "New secret")
      assert has_element?(lv, "#secret-form textarea[name='secret[value]']")
      assert has_element?(lv, "#secret-save-cancel[href='#{secrets_path(scope)}']", "Cancel")

      assert page_title(lv) =~
               "New secret · Workspace settings · #{scope.workspace.name} · #{scope.organisation.name}"

      # The form sends nothing until it is submitted: a value travels only then.
      refute lv |> element("#secret-form") |> render() =~ "phx-change"

      html =
        lv
        |> form("#secret-form",
          secret: %{name: "FORGE_TOKEN", value: @value, note: "Opens pull requests"}
        )
        |> render_submit()

      refute_value(html)
      assert_patch(lv, secrets_path(scope))
      html = render(lv)
      refute_value(html)
      assert html =~ "FORGE_TOKEN is saved."
      refute has_element?(lv, "#secret-form")

      [secret] = secrets(scope)
      assert reveal(scope, secret) == {:ok, @value}
      assert has_element?(lv, "#secret-#{secret.public_id}", "FORGE_TOKEN")
      assert has_element?(lv, "#secret-#{secret.public_id}", "One value")
      assert has_element?(lv, "#secret-#{secret.public_id}", "Not used")

      # Opened again, the field is empty.
      lv |> element("#new-secret") |> render_click()
      refute_value(render(lv))

      assert lv |> element("#secret-form textarea[name='secret[value]']") |> render() =~
               "></textarea>"

      # Cancel goes back to the list, saving nothing.
      lv |> element("#secret-save-cancel") |> render_click()
      assert_patch(lv, secrets_path(scope))
      assert has_element?(lv, "#secrets")
      assert [_one] = secrets(scope)
    end

    test "a refused save says why and does not render the value",
         %{conn: conn, scope: scope} do
      secret!(scope, %{name: "FORGE_TOKEN"})
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      html =
        lv
        |> form("#secret-form", secret: %{name: "1NOT_A_NAME", value: @value})
        |> render_submit()

      refute_value(html)
      assert html =~ "must start with a letter or _"
      assert has_element?(lv, "#secret-form")

      assert lv |> element("#secret-form textarea[name='secret[value]']") |> render() =~
               "></textarea>"

      html =
        lv
        |> form("#secret-form", secret: %{name: "forge_token", value: @value})
        |> render_submit()

      refute_value(html)
      assert html =~ "is already the name of a secret in this workspace"

      html =
        lv
        |> form("#secret-form", secret: %{name: "NPM_REGISTRY", value: ""})
        |> render_submit()

      assert has_element?(lv, "#secret_value-error")
      refute_value(html)
      assert [_one] = secrets(scope)
    end

    test "New secret offers one value or several, and saves several at once",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      assert has_element?(
               lv,
               "#secret-page",
               "A secret holds one value, such as a token, or several under one name, such as one per app. Once a value is saved, nobody sees it again."
             )

      # The choice: native radios in a fieldset with its legend, One value to start, with
      # its one Value and no Value ID.
      assert has_element?(lv, "fieldset#secret_values_kind legend", "Values")
      assert has_element?(lv, "#secret_values_kind-0[type=radio][value=one][checked]")
      assert has_element?(lv, "label[for=secret_values_kind-0]", "One value")
      assert has_element?(lv, "#secret_values_kind-1[type=radio][value=several]")
      refute has_element?(lv, "#secret_values_kind-1[checked]")

      assert has_element?(
               lv,
               "label[for=secret_values_kind-1]",
               "Several values, each with a value ID"
             )

      assert has_element?(
               lv,
               "#secret-one-value:not([hidden]) textarea[name='secret[value]']:not([disabled])"
             )

      refute has_element?(lv, "#secret_value_id")
      refute has_element?(lv, "#secret_values_kind[aria-describedby]")

      # Several: two rows to start, each a group with its value ID and its value, neither
      # removable; the browser adds the others from the template, its fields off. While
      # One value is chosen, their fields are off too, as the server renders them.
      assert has_element?(lv, "#secret-several-values[hidden]")
      assert has_element?(lv, "#secret-several-values[data-max='32']")
      assert has_element?(lv, "#secret-form[phx-hook=SecretValues][data-refused-saves='0']")

      for index <- [0, 1] do
        assert has_element?(lv, "#secret-value-#{index} legend", "Value #{index + 1}")
        assert has_element?(lv, "input[name='secret[values][#{index}][value_id]'][disabled]")
        assert has_element?(lv, "textarea[name='secret[values][#{index}][value]'][disabled]")
        refute has_element?(lv, "#secret-value-#{index}-remove")
      end

      refute has_element?(lv, "#secret-value-2")
      assert has_element?(lv, "#secret-add-value[type=button]", "Add another value")
      refute has_element?(lv, "#secret-add-value[disabled]")
      assert has_element?(lv, "#secret-values-full[hidden]")
      html = render(lv)
      assert html =~ ~s(name="secret[values][__INDEX__][value_id]")
      assert html =~ ~s(id="secret-value-__INDEX__-remove")
      assert html =~ ~s(aria-label="Remove value __NUMBER__")
      assert has_element?(lv, "#secret-several-values[data-remove='Remove value __NUMBER__']")

      # Still no change event: a value travels only with Save.
      refute lv |> element("#secret-form") |> render() =~ "phx-change"

      # Saved with Several values: every value the browser sent once the hook turned
      # their fields on, the third one it added, in one save; the one value's field is
      # not read.
      html =
        lv
        |> form("#secret-form",
          secret: %{name: "GITHUB_APP_PRIVATE_KEY", values_kind: "several", note: "One per app"}
        )
        |> render_submit(%{
          secret: %{
            value: "not-stored",
            values: %{
              "0" => %{value_id: "main-app", value: @value},
              "1" => %{value_id: "bot-app", value: "bot-#{@value}"},
              "5" => %{value_id: "ci", value: "ci-#{@value}"}
            }
          }
        })

      refute_value(html)
      assert_patch(lv, secrets_path(scope))
      html = render(lv)
      refute_value(html)
      assert html =~ "GITHUB_APP_PRIVATE_KEY is saved."

      [secret] = secrets(scope)
      assert Enum.map(secret.values, & &1.value_id) == ~w(bot-app ci main-app)
      assert reveal(scope, secret, "main-app") == {:ok, @value}
      assert reveal(scope, secret, "bot-app") == {:ok, "bot-#{@value}"}
      assert reveal(scope, secret, "ci") == {:ok, "ci-#{@value}"}
      assert reveal(scope, secret) == {:error, :not_found}
      assert has_element?(lv, "#secret-#{secret.public_id}", "3 values")
      assert has_element?(lv, "#secret-#{secret.public_id}-ci-value-id", "ci")

      # Saved with One value: the rows of several, filled or not, are not read.
      lv |> element("#new-secret") |> render_click()

      lv
      |> form("#secret-form", secret: %{name: "FORGE_TOKEN", values_kind: "one", value: @value})
      |> render_submit(%{
        secret: %{values: %{"0" => %{value_id: "main-app", value: "not-stored"}}}
      })

      assert_patch(lv, secrets_path(scope))
      forge = Enum.find(secrets(scope), &(&1.name == "FORGE_TOKEN"))
      assert [%{value_id: nil}] = forge.values
      assert reveal(scope, forge) == {:ok, @value}
    end

    test "a refused save of several values shows each error under its row, and no value",
         %{conn: conn, scope: scope} do
      secret!(scope, %{name: "FORGE_TOKEN"})
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      # A value ID twice: the error under the second, the rows as they were sent, each
      # value empty to write again, Several still chosen.
      html =
        lv
        |> form("#secret-form", secret: %{name: "DEPLOY_KEYS", values_kind: "several"})
        |> render_submit(%{
          secret: %{
            values: %{
              "0" => %{value_id: "shop", value: @value},
              "1" => %{value_id: "docs", value: @value},
              "7" => %{value_id: "shop", value: @value}
            }
          }
        })

      refute_value(html)
      assert has_element?(lv, "#secret-form")
      assert has_element?(lv, "#secret_values_kind-1[checked]")
      refute has_element?(lv, "#secret_values_kind-0[checked]")
      assert has_element?(lv, "#secret-several-values:not([hidden])")
      assert has_element?(lv, "#secret-one-value[hidden] textarea[disabled]")
      refute has_element?(lv, "#secret-several-values [disabled]:not([id='secret-add-value'])")

      # A refused save is counted, so the hook lets the server's rows stand.
      assert has_element?(lv, "#secret-form[data-refused-saves='1']")

      assert has_element?(
               lv,
               "#secret_values_2_value_id-error",
               "is already a value ID of this secret"
             )

      assert has_element?(lv, "#secret_values_2_value_id[aria-invalid=true]")
      refute has_element?(lv, "#secret_values_0_value_id-error")
      refute has_element?(lv, "#secret_values_1_value_id-error")

      for {index, value_id} <- [{0, "shop"}, {1, "docs"}, {2, "shop"}] do
        assert has_element?(lv, "#secret_values_#{index}_value_id[value=#{value_id}]")

        assert lv |> element("#secret_values_#{index}_value") |> render() =~ "></textarea>"
      end

      # The third row, past the first two, can be removed; the first two cannot.
      assert has_element?(lv, "#secret-value-2-remove[aria-label='Remove value 3']", "Remove")
      refute has_element?(lv, "#secret-value-1-remove")
      assert has_element?(lv, "#secret-value-2 legend", "Value 3")
      assert secrets(scope) |> length() == 1

      # A row left empty: its own errors, under its own fields.
      html =
        lv
        |> form("#secret-form",
          secret: %{
            values_kind: "several",
            values: %{
              "0" => %{value_id: "shop", value: @value},
              "1" => %{value_id: "", value: ""}
            }
          }
        )
        |> render_submit(%{secret: %{values: %{"2" => %{value_id: "Docs", value: @value}}}})

      refute_value(html)
      refute has_element?(lv, "#secret_values_0_value_id-error")
      refute has_element?(lv, "#secret_values_0_value-error")
      assert has_element?(lv, "#secret_values_1_value_id-error", "can't be blank")
      assert has_element?(lv, "#secret_values_1_value-error", "can't be blank")
      assert has_element?(lv, "#secret_values_2_value_id-error", "must be lowercase letters")

      # A name another secret has: under the name, the rows kept as they were sent.
      html =
        lv
        |> form("#secret-form",
          secret: %{
            name: "forge_token",
            values_kind: "several",
            values: %{
              "0" => %{value_id: "shop", value: @value},
              "1" => %{value_id: "docs", value: @value},
              "2" => %{value_id: "billing", value: @value}
            }
          }
        )
        |> render_submit()

      refute_value(html)
      assert html =~ "is already the name of a secret in this workspace"
      assert has_element?(lv, "#secret_values_2_value_id[value=billing]")
      refute has_element?(lv, "#secret_values_2_value_id-error")
      assert has_element?(lv, "#secret-form[data-refused-saves='3']")

      # A value ID or a value that is not text, as only a crafted request sends: an
      # error on its own field, the page still there, nothing of it shown back.
      html =
        render_hook(lv, "create_secret", %{
          "secret" => %{
            "name" => "SHAPES",
            "values_kind" => "several",
            "values" => %{
              "0" => %{"value_id" => %{"a" => "b"}, "value" => @value},
              "1" => %{"value_id" => "docs", "value" => %{"a" => @value}}
            }
          }
        })

      refute_value(html)
      assert has_element?(lv, "#secret_values_0_value_id-error", "is invalid")
      assert has_element?(lv, "#secret_values_0_value_id[value='']")
      assert has_element?(lv, "#secret_values_1_value-error", "is invalid")
      assert [_one] = secrets(scope)
    end

    test "New secret holds at most #{32} values, and says so where they are",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      many = Map.new(0..32, &{to_string(&1), %{value_id: "v#{&1}", value: @value}})

      html =
        lv
        |> form("#secret-form", secret: %{name: "MANY", values_kind: "several"})
        |> render_submit(%{secret: %{values: many}})

      refute_value(html)

      # Refused on their count before any is looked at: said once, under the rows, and
      # describing the Values choice; the rows start again.
      assert has_element?(lv, "#secret-values-error", "A secret holds at most 32 values.")

      assert has_element?(
               lv,
               "fieldset#secret_values_kind[aria-invalid=true][aria-describedby='secret-values-error']"
             )

      assert has_element?(lv, "#secret-values-full[hidden]")
      assert has_element?(lv, "#secret-value-1")
      refute has_element?(lv, "#secret-value-2")
      refute has_element?(lv, "#secret-add-value[disabled]")
      assert secrets(scope) == []

      # Thirty-two rows sent back after a refusal: Add another value is off, and the line
      # beside it says why.
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))
      twice = Map.put(Map.delete(many, "32"), "31", %{value_id: "v0", value: @value})

      lv
      |> form("#secret-form", secret: %{name: "MANY", values_kind: "several"})
      |> render_submit(%{secret: %{values: twice}})

      assert has_element?(lv, "#secret_values_31_value_id-error", "is already a value ID")
      assert has_element?(lv, "#secret-value-31")
      assert has_element?(lv, "#secret-add-value[disabled]")
      assert has_element?(lv, "#secret-values-full:not([hidden])", "at most 32 values")
      refute has_element?(lv, "#secret-values-error")
      refute has_element?(lv, "#secret_values_kind[aria-describedby]")

      # Thirty-two are saved: on the page as it opens, the 33rd row not there to send.
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      lv
      |> form("#secret-form", secret: %{name: "MANY", values_kind: "several"})
      |> render_submit(%{secret: %{values: Map.delete(many, "32")}})

      assert_patch(lv, secrets_path(scope))
      assert [%{values: values}] = secrets(scope)
      assert length(values) == 32
    end

    test "adds a value, naming the one it holds, and lists each value with who changed it",
         %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "GITHUB_APP_PRIVATE_KEY"})
      {:ok, lv, _html} = live(conn, secrets_path(scope))

      lv |> element("#secret-#{secret.public_id}-add") |> render_click()
      assert_patch(lv, secrets_path(scope, "/#{secret.public_id}/add-value"))
      refute has_element?(lv, "#secret-dialog")
      assert has_element?(lv, "#secret-page-title", "Add a value to GITHUB_APP_PRIVATE_KEY")
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "Add value")

      assert has_element?(
               lv,
               "#secret-page .q-page-desc",
               "A secret with several values names each one with a value ID."
             )

      refute has_element?(lv, "#secret-page .q-page-desc", "what uses the secret")

      refute lv |> element("#secret-form") |> render() =~ "phx-change"

      html =
        lv
        |> form("#secret-form",
          secret_value: %{first_value_id: "", value_id: "bot-app", value: "second-#{@value}"}
        )
        |> render_submit()

      refute_value(html)
      assert has_element?(lv, "#secret_value_first_value_id-error")

      html =
        lv
        |> form("#secret-form",
          secret_value: %{first_value_id: "main-app", value_id: "bot-app", value: "second"}
        )
        |> render_submit()

      refute_value(html)
      assert_patch(lv, secrets_path(scope))
      assert render(lv) =~ "bot-app is added to GITHUB_APP_PRIVATE_KEY."

      assert reveal(scope, secret, "main-app") == {:ok, @value}
      assert reveal(scope, secret, "bot-app") == {:ok, "second"}

      assert has_element?(lv, "#secret-#{secret.public_id}", "2 values")

      # The name, cut to its column, keeps the whole of it in its title.
      assert has_element?(
               lv,
               "#secret-#{secret.public_id} .q-nm > .q-title[title='GITHUB_APP_PRIVATE_KEY']"
             )

      assert has_element?(lv, "#secret-#{secret.public_id}-main-app-value-id", "main-app")
      assert has_element?(lv, "#secret-#{secret.public_id}-bot-app-value-id", "bot-app")

      local = scope.user.email |> String.split("@") |> hd()
      assert has_element?(lv, "#secret-#{secret.public_id}-bot-app", local)
    end

    test "changes the one value, and a named one, never showing either",
         %{conn: conn, scope: scope} do
      one = secret!(scope, %{name: "FORGE_TOKEN"})
      several = secret!(scope, %{name: "GITHUB_APP_PRIVATE_KEY", value_id: "main-app"})

      {:ok, lv, _html} = live(conn, secrets_path(scope))
      lv |> element("#secret-#{one.public_id}-change") |> render_click()
      assert_patch(lv, secrets_path(scope, "/#{one.public_id}/change-value"))
      refute has_element?(lv, "#secret-dialog")
      assert has_element?(lv, "#secret-page-title", "Change the value of FORGE_TOKEN")
      assert render(lv) =~ "The value it holds now is not shown."
      refute render(lv) =~ "Runs are given"
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "Change value")
      refute lv |> element("#secret-form") |> render() =~ "phx-change"

      html =
        lv
        |> form("#secret-form", secret_value: %{value: "changed-#{@value}"})
        |> render_submit()

      refute_value(html)
      assert render(lv) =~ "The value of FORGE_TOKEN is saved."
      assert reveal(scope, one) == {:ok, "changed-#{@value}"}

      lv |> element("#secret-#{several.public_id}-main-app-change") |> render_click()
      assert_patch(lv, secrets_path(scope, "/#{several.public_id}/values/main-app/change"))

      assert has_element?(
               lv,
               "#secret-page-title",
               "Change main-app of GITHUB_APP_PRIVATE_KEY"
             )

      html = lv |> form("#secret-form", secret_value: %{value: ""}) |> render_submit()
      assert has_element?(lv, "#secret_value_value-error")
      refute_value(html)

      lv |> form("#secret-form", secret_value: %{value: "next"}) |> render_submit()
      assert render(lv) =~ "main-app of GITHUB_APP_PRIVATE_KEY is saved."
      assert reveal(scope, several, "main-app") == {:ok, "next"}
    end

    test "edits a secret's name and note, its value kept", %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "FORGE_TOKEN", note: "Opens pull requests"})
      secret!(scope, %{name: "NPM_TOKEN"})
      {:ok, lv, _html} = live(conn, secrets_path(scope))

      lv |> element("#secret-#{secret.public_id}-edit") |> render_click()
      assert_patch(lv, secrets_path(scope, "/#{secret.public_id}/edit"))

      # A page of its own, not a dialog over the list.
      refute has_element?(lv, "#secrets")
      assert has_element?(lv, "#settings-tab-secrets[aria-current=true]")
      assert has_element?(lv, "#secret-page-title", "Edit the name and note of FORGE_TOKEN")

      assert lv |> element("#breadcrumb [aria-current=page]") |> render() =~
               ~r{>\s*Edit name and note\s*<}

      assert has_element?(
               lv,
               "#secret-page #not-on-runs",
               "A run receives these secrets when it starts. A change reaches the next run."
             )

      assert page_title(lv) =~ "Edit the name and note of FORGE_TOKEN · Workspace settings"
      assert has_element?(lv, "#secret-save button[type=submit]", "Save")
      refute has_element?(lv, "#secret-save button[type=submit]", "Save secret")
      refute has_element?(lv, "#secret-form textarea[name='secret[value]']")

      assert lv |> element("#secret-form input[name='secret[name]']") |> render() =~
               ~s(value="FORGE_TOKEN")

      assert lv |> element("#secret-form input[name='secret[note]']") |> render() =~
               ~s(value="Opens pull requests")

      # A name another secret has is refused, whatever its case.
      html =
        lv
        |> form("#secret-form", secret: %{name: "npm_token", note: ""})
        |> render_submit()

      assert html =~ "is already the name of a secret in this workspace"

      lv
      |> form("#secret-form", secret: %{name: "GITLAB_TOKEN", note: "Opens merge requests"})
      |> render_submit()

      assert_patch(lv, secrets_path(scope))
      assert render(lv) =~ "GITLAB_TOKEN is saved."
      assert has_element?(lv, "#secret-#{secret.public_id}", "GITLAB_TOKEN")
      assert has_element?(lv, "#secret-#{secret.public_id}", "Opens merge requests")
      assert reveal(scope, secret) == {:ok, @value}
      refute_value(render(lv))
    end

    test "renames a value", %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "GITHUB_APP_PRIVATE_KEY", value_id: "main-app"})

      {:ok, lv, _html} =
        live(conn, secrets_path(scope, "/#{secret.public_id}/values/main-app/rename"))

      refute has_element?(lv, "#secret-dialog")

      assert has_element?(
               lv,
               "#secret-page-title",
               "Rename main-app of GITHUB_APP_PRIVATE_KEY"
             )

      assert has_element?(lv, "#breadcrumb [aria-current=page]", "Rename value")

      assert lv |> element("#secret-form input[name='secret_value[value_id]']") |> render() =~
               ~s(value="main-app")

      html =
        lv |> form("#secret-form", secret_value: %{value_id: "Not A Slug"}) |> render_submit()

      assert html =~ "must be lowercase letters"

      lv |> form("#secret-form", secret_value: %{value_id: "web-app"}) |> render_submit()
      assert render(lv) =~ "main-app of GITHUB_APP_PRIVATE_KEY is now web-app."
      assert reveal(scope, secret, "web-app") == {:ok, @value}
      refute_value(render(lv))
    end

    test "a value's save, refused or made, leaves no sealed bytes in the page's state",
         %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "DEPLOY_KEYS", value_id: "main-app"})
      {:ok, _} = Secrets.add_value(scope, secret, %{value_id: "bot-app", value: "x"})
      before = sealed_rows(secret)

      {:ok, lv, _html} =
        live(conn, secrets_path(scope, "/#{secret.public_id}/values/main-app/change"))

      lv |> form("#secret-form", secret_value: %{value: ""}) |> render_submit()
      assert has_element?(lv, "#secret_value_value-error")
      refute_sealed_state(lv, before)

      lv |> form("#secret-form", secret_value: %{value: "next"}) |> render_submit()
      assert reveal(scope, secret, "main-app") == {:ok, "next"}
      refute_sealed_state(lv, before ++ sealed_rows(secret))

      {:ok, lv, _html} =
        live(conn, secrets_path(scope, "/#{secret.public_id}/values/main-app/rename"))

      for value_id <- ["Not A Slug", "bot-app"] do
        lv |> form("#secret-form", secret_value: %{value_id: value_id}) |> render_submit()
        assert has_element?(lv, "#secret_value_value_id-error")
        refute_sealed_state(lv, sealed_rows(secret))
      end
    end

    test "deletes a value of several; a secret's one value goes only with it",
         %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "GITHUB_APP_PRIVATE_KEY", value_id: "main-app"})
      {:ok, _} = Secrets.add_value(scope, secret, %{value_id: "bot-app", value: "x"})
      one = secret!(scope, %{name: "FORGE_TOKEN"})

      {:ok, lv, _html} = live(conn, secrets_path(scope))
      lv |> element("#secret-#{secret.public_id}-bot-app-delete") |> render_click()
      assert_patch(lv, secrets_path(scope, "/#{secret.public_id}/values/bot-app/delete"))

      # The value's row asks in place, nothing over the list.
      refute has_element?(lv, "#secret-dialog")
      assert has_element?(lv, "#secret-#{secret.public_id}-bot-app.q-confirming")
      assert has_element?(lv, "#secrets")

      assert has_element?(
               lv,
               "#secret-#{secret.public_id}-bot-app-confirm",
               "Delete bot-app of GITHUB_APP_PRIVATE_KEY?"
             )

      lv
      |> element("#secret-#{secret.public_id}-bot-app-confirm button", "Yes, delete")
      |> render_click()

      assert render(lv) =~ "bot-app is deleted from GITHUB_APP_PRIVATE_KEY."
      assert reveal(scope, secret, "bot-app") == {:error, :not_found}

      # The one value left has no Delete in its menu, and its path says why.
      refute has_element?(lv, "#secret-#{secret.public_id}-main-app-delete")

      assert refused_at(conn, secrets_path(scope, "/#{secret.public_id}/values/main-app/delete")) =~
               "GITHUB_APP_PRIVATE_KEY has one value, which goes only with the secret"

      assert reveal(scope, one) == {:ok, @value}
    end

    test "deletes a secret", %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "FORGE_TOKEN"})
      {:ok, lv, _html} = live(conn, secrets_path(scope))

      lv |> element("#secret-#{secret.public_id}-delete") |> render_click()
      assert_patch(lv, secrets_path(scope, "/#{secret.public_id}/delete"))
      # The secret's row asks in place, nothing over the list.
      refute has_element?(lv, "#secret-dialog")
      assert has_element?(lv, "#secret-#{secret.public_id}.q-confirming")
      assert has_element?(lv, "#secret-#{secret.public_id}-confirm", "Delete FORGE_TOKEN?")
      assert render(lv) =~ "The secret and its value are deleted. This cannot be undone."

      # Cancel leaves it as it was.
      lv |> element("#secret-#{secret.public_id}-confirm-cancel") |> render_click()
      assert_patch(lv, secrets_path(scope))
      refute has_element?(lv, "#secret-#{secret.public_id}.q-confirming")

      lv |> element("#secret-#{secret.public_id}-delete") |> render_click()

      lv
      |> element("#secret-#{secret.public_id}-confirm button", "Yes, delete")
      |> render_click()

      assert render(lv) =~ "FORGE_TOKEN is deleted."
      assert secrets(scope) == []
      assert has_element?(lv, "#secrets-empty")
    end

    test "a dialog of a secret that is gone says so", %{conn: conn, scope: scope} do
      assert refused_at(conn, secrets_path(scope, "/sec_0000000000000000/delete")) ==
               "That secret is no longer in this workspace."
    end

    test "finds, filters and orders the secrets in the URL", %{conn: conn, scope: scope} do
      secret!(scope, %{name: "FORGE_TOKEN"})
      several = secret!(scope, %{name: "GITHUB_APP_PRIVATE_KEY", value_id: "main-app"})
      {:ok, _} = Secrets.add_value(scope, several, %{value_id: "bot-app", value: "x"})
      secret!(scope, %{name: "NPM_TOKEN"})

      {:ok, lv, _html} = live(conn, secrets_path(scope))
      lv |> form("#secrets-search", q: "bot") |> render_change()
      assert_patch(lv, secrets_path(scope, "?q=bot"))
      assert has_element?(lv, "#secret-#{several.public_id}")
      assert render(lv) =~ "1 secret matches"
      refute render(lv) =~ "FORGE_TOKEN"

      {:ok, lv, _html} = live(conn, secrets_path(scope, "?values=one&sort=changed"))
      refute has_element?(lv, "#secret-#{several.public_id}")
      assert has_element?(lv, "#secrets-token-values", "One value")
      assert has_element?(lv, "#secrets-sort-button", "Recently changed")
      assert render(lv) =~ ~r/NPM_TOKEN.*FORGE_TOKEN/s

      {:ok, lv, _html} = live(conn, secrets_path(scope, "?q=nothing-like-it"))
      assert render(lv) =~ "No secret matches"
    end

    test "the Variables tab keeps the search and drops the secrets' values filter",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, secrets_path(scope, "?q=bot&values=one"))

      href =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#secrets-tabs-variables")
        |> LazyHTML.attribute("href")

      assert href == [variables_path(scope, "?q=bot")]

      lv |> element("#secrets-tabs-variables") |> render_click()
      assert_patch(lv, variables_path(scope, "?q=bot"))
    end
  end

  describe "hosts" do
    @describetag needs: [:secrets, :factory]

    @source %{hosts: ["npm.example.com"], paths: ["/npm/*"], scheme: "bearer"}

    test "New secret has the part, saves it with the secret, and the list marks the row",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      # No checkbox: Hosts, optional, with its hint, and a placeholder of one space, by
      # which the browser shows the rest once Hosts has text.
      refute has_element?(lv, "#secret_package_source")
      refute render(lv) =~ "Package source"
      refute render(lv) =~ "Verify&#39;s checks"
      assert has_element?(lv, "#secret-hosts textarea#secret_hosts[name='secret[hosts]']")
      assert has_element?(lv, "label[for=secret_hosts]", "Hosts")

      assert has_element?(
               lv,
               "#secret_hosts-hint",
               "One host per line, such as npm.example.com. At most 16."
             )

      assert has_element?(lv, "#secret_hosts.secret-hosts-lines[placeholder=' ']")

      # The fields hide while Hosts is empty, by a class Tailwind reads whole: an `_` in
      # the selector would read as a space, and the fields would never hide.
      [fields_class] =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#secret-hosts-fields")
        |> LazyHTML.attribute("class")

      assert fields_class =~ "group-has-[.secret-hosts-lines:placeholder-shown]/hosts:hidden"
      refute fields_class =~ "_"

      # Then the fields the browser shows once Hosts has text.
      assert has_element?(lv, "#secret-hosts-fields label[for=secret_paths]", "Paths")
      refute has_element?(lv, "#secret_paths-hint")
      assert has_element?(lv, "#secret-hosts-fields label[for=secret_scheme]", "Sign-in")
      assert has_element?(lv, "#secret_scheme option[value=bearer][selected]", "Bearer token")
      assert has_element?(lv, "#secret_scheme option[value=basic]", "User name and password")
      assert has_element?(lv, "#secret_scheme option[value=header]", "Header")
      assert has_element?(lv, "#secret-hosts-username label[for=secret_username]", "User name")
      assert has_element?(lv, "#secret-hosts-header label[for=secret_header]", "Header name")
      assert has_element?(lv, "#secret_header-hint", "Such as X-Api-Key.")

      assert has_element?(
               lv,
               "#secret-hosts-fields #secret_reads_only[type=checkbox]:not([checked])"
             )

      assert has_element?(lv, "label[for=secret_reads_only]", "Reads only")

      # The classes the browser shows and hides the fields by.
      assert has_element?(lv, "#secret_scheme option.sign-in-basic[value=basic]")
      assert has_element?(lv, "#secret_scheme option.sign-in-header[value=header]")

      # No event before Save: the browser alone shows and hides the fields.
      refute lv |> element("#secret-form") |> render() =~ "phx-change"

      # The line of what a run receives stays.
      assert has_element?(
               lv,
               "#secret-page #not-on-runs",
               "A run receives these secrets when it starts. A change reaches the next run."
             )

      html =
        lv
        |> form("#secret-form",
          secret: %{
            name: "NPM_TOKEN",
            value: @value,
            hosts: "npm.example.com\r\nNPM-CDN.example.com\n",
            paths: "/npm/*\n/tarballs/*",
            scheme: "basic",
            username: "reader",
            header: "left-over",
            reads_only: "true"
          }
        )
        |> render_submit()

      refute_value(html)
      assert_patch(lv, secrets_path(scope))
      assert render(lv) =~ "NPM_TOKEN is saved."

      [secret] = secrets(scope)

      assert %{
               hosts: ["npm.example.com", "npm-cdn.example.com"],
               paths: ["/npm/*", "/tarballs/*"],
               scheme: :basic,
               username: "reader",
               header: nil,
               reads_only: true
             } = secret.package_source

      assert %Apiary.Secrets.PackageSource{reads_only: true} =
               Repo.get_by!(Apiary.Secrets.PackageSource, secret_id: secret.id)

      assert reveal(scope, secret) == {:ok, @value}

      # The list marks the row, and its menu has no Add value.
      assert has_element?(lv, "#secret-#{secret.public_id}", "Hosts · One value")
      refute has_element?(lv, "#secret-#{secret.public_id}-add")
      assert has_element?(lv, "#secret-#{secret.public_id}-edit")
    end

    test "a secret saved with Hosts empty has no hosts, whatever the other fields say",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      lv
      |> form("#secret-form",
        secret: %{
          name: "PLAIN_TOKEN",
          value: @value,
          hosts: "",
          paths: "npm",
          scheme: "header",
          reads_only: "true"
        }
      )
      |> render_submit()

      assert_patch(lv, secrets_path(scope))
      [secret] = secrets(scope)
      assert secret.package_source == nil
      assert Repo.all(Apiary.Secrets.PackageSource) == []
      assert has_element?(lv, "#secret-#{secret.public_id}", "One value")
      refute has_element?(lv, "#secret-#{secret.public_id}", "Hosts")
      assert has_element?(lv, "#secret-#{secret.public_id}-add")
    end

    test "a refused save says why under each field, keeps what was typed and no value",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))

      save = fn fields ->
        html =
          lv
          |> form("#secret-form",
            secret: Map.merge(%{name: "NPM_TOKEN", value: @value, reads_only: "false"}, fields)
          )
          |> render_submit()

        refute_value(html)
        assert has_element?(lv, "#secret-form")
        html
      end

      save.(%{hosts: "https://npm.example.com/npm", paths: "npm/*"})

      assert has_element?(
               lv,
               "#secret_hosts-error",
               "Write a host name, such as npm.example.com, with no https:// or path."
             )

      assert has_element?(lv, "#secret_paths-error", "Write each path from /, such as /npm/*.")

      # What was typed is there to correct.
      assert lv |> element("#secret_hosts") |> render() =~ "https://npm.example.com/npm"
      assert lv |> element("#secret_paths") |> render() =~ "npm/*"

      # Reads only needs paths.
      save.(%{hosts: "npm.example.com", paths: "", reads_only: "true"})
      assert has_element?(lv, "#secret_paths-error", "Reads only needs at least one path.")
      refute has_element?(lv, "#secret_hosts-error")
      assert lv |> element("#secret_hosts") |> render() =~ "npm.example.com"
      assert has_element?(lv, "#secret_reads_only[checked]")

      save.(%{hosts: "npm.example.com", paths: "/npm/*", scheme: "basic", username: ""})
      assert has_element?(lv, "#secret_username-error", "Write the user name.")
      assert has_element?(lv, "#secret_scheme option[value=basic][selected]")
      refute has_element?(lv, "#secret_hosts-error")
      refute has_element?(lv, "#secret_paths-error")
      refute has_element?(lv, "#secret_reads_only[checked]")

      save.(%{hosts: "npm.example.com", paths: "/npm/*", scheme: "header", header: "Host"})
      assert has_element?(lv, "#secret_header-error", "Write the header name.")
      assert lv |> element("#secret_header") |> render() =~ ~s(value="Host")

      # Several values and hosts: the message under Hosts says what to do.
      html =
        lv
        |> form("#secret-form",
          secret: %{
            name: "NPM_TOKEN",
            values_kind: "several",
            hosts: "npm.example.com",
            paths: "/npm/*",
            scheme: "bearer"
          }
        )
        |> render_submit(%{
          secret: %{
            values: %{
              "0" => %{value_id: "one", value: @value},
              "1" => %{value_id: "two", value: "two-#{@value}"}
            }
          }
        })

      refute_value(html)

      assert has_element?(
               lv,
               "#secret_hosts-error",
               "A secret with hosts takes one value. Remove the others."
             )

      assert secrets(scope) == []
    end

    test "Edit name and note shows the hosts, changes them and removes them",
         %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "NPM_TOKEN", package_source: @source})
      plain = secret!(scope, %{name: "FORGE_TOKEN"})

      {:ok, lv, _html} = live(conn, secrets_path(scope, "/#{plain.public_id}/edit"))
      refute lv |> element("#secret_hosts") |> render() =~ "example.com"
      assert has_element?(lv, "#secret_scheme option[value=bearer][selected]")
      assert has_element?(lv, "#secret_reads_only:not([checked])")

      {:ok, lv, _html} = live(conn, secrets_path(scope, "/#{secret.public_id}/edit"))
      assert lv |> element("#secret_hosts") |> render() =~ "npm.example.com"
      assert lv |> element("#secret_paths") |> render() =~ "/npm/*"
      assert has_element?(lv, "#secret_scheme option[value=bearer][selected]")

      # A refused change keeps the page and says why.
      lv
      |> form("#secret-form", secret: %{name: "NPM_TOKEN", scheme: "header", header: ""})
      |> render_submit()

      assert has_element?(lv, "#secret_header-error", "Write the header name.")

      lv
      |> form("#secret-form",
        secret: %{
          name: "NPM_TOKEN",
          scheme: "header",
          header: "X-Api-Key",
          paths: "/npm/*\n/-/*",
          reads_only: "true"
        }
      )
      |> render_submit()

      assert_patch(lv, secrets_path(scope))
      assert render(lv) =~ "NPM_TOKEN is saved."

      assert {:ok,
              %{
                package_source: %{
                  scheme: :header,
                  header: "X-Api-Key",
                  paths: paths,
                  reads_only: true
                }
              }} = Secrets.get_secret(scope, secret.public_id)

      assert paths == ["/npm/*", "/-/*"]
      assert has_element?(lv, "#secret-#{secret.public_id}", "Hosts · One value")

      # Hosts cleared removes them; the secret and its value stay.
      {:ok, lv, _html} = live(conn, secrets_path(scope, "/#{secret.public_id}/edit"))
      assert has_element?(lv, "#secret_reads_only[checked]")

      lv
      |> form("#secret-form", secret: %{name: "NPM_TOKEN", hosts: ""})
      |> render_submit()

      assert_patch(lv, secrets_path(scope))
      assert {:ok, %{package_source: nil}} = Secrets.get_secret(scope, secret.public_id)
      assert Repo.get_by(Apiary.Secrets.PackageSource, secret_id: secret.id) == nil
      refute has_element?(lv, "#secret-#{secret.public_id}", "Hosts")
      assert has_element?(lv, "#secret-#{secret.public_id}-add")
      assert reveal(scope, secret) == {:ok, @value}
      refute_value(render(lv))
    end
  end

  describe "secrets, as an admin and as a member" do
    test "an admin changes them", %{scope: scope} do
      secret = secret!(scope, %{name: "FORGE_TOKEN"})
      {:ok, lv, _html} = live(member_conn(scope, :admin), secrets_path(scope))

      assert has_element?(lv, "#new-secret")
      lv |> element("#secret-#{secret.public_id}-change") |> render_click()
      lv |> form("#secret-form", secret_value: %{value: "by-the-admin"}) |> render_submit()
      assert reveal(scope, secret) == {:ok, "by-the-admin"}
    end

    test "a member reads the names and value ids, and changes nothing", %{scope: scope} do
      secret = secret!(scope, %{name: "GITHUB_APP_PRIVATE_KEY", value_id: "main-app"})
      conn = member_conn(scope, :member)

      {:ok, lv, html} = live(conn, secrets_path(scope))
      refute_value(html)
      assert has_element?(lv, "#secrets-read-only", "Only owners and admins change this.")
      assert has_element?(lv, "#secret-#{secret.public_id}-main-app-value-id", "main-app")
      refute has_element?(lv, "#new-secret")
      refute has_element?(lv, "#secret-#{secret.public_id}-menu")

      # A page's or a dialog's path refuses them, and so does its event.
      assert refused_at(conn, secrets_path(scope, "/new")) ==
               "Only owners and admins change this."

      for path <- [
            "/#{secret.public_id}/delete",
            "/#{secret.public_id}/edit",
            "/#{secret.public_id}/add-value",
            "/#{secret.public_id}/values/main-app/change",
            "/#{secret.public_id}/values/main-app/rename"
          ] do
        assert refused_at(conn, secrets_path(scope, path)) ==
                 "Only owners and admins change this."
      end

      html =
        render_hook(lv, "create_secret", %{"secret" => %{"name" => "SNEAKY", "value" => @value}})

      refute_value(html)
      assert html =~ "Only owners and admins change this."
      assert [_one] = secrets(scope)

      render_hook(lv, "delete_secret", %{})
      assert [_one] = secrets(scope)

      html = render_hook(lv, "update_secret", %{"secret" => %{"name" => "SNEAKY"}})
      assert html =~ "Only owners and admins change this."
      assert [%{name: "GITHUB_APP_PRIVATE_KEY"}] = secrets(scope)
    end

    test "another organisation's owner reaches no secret of this one", %{scope: scope} do
      secret = secret!(scope, %{name: "FORGE_TOKEN"})
      other = sign_up_fixture()
      conn = log_in_user(build_conn(), other.user)

      for path <- ["/#{secret.public_id}/delete", "/#{secret.public_id}/edit"] do
        assert refused_at(conn, secrets_path(other.scope, path)) ==
                 "That secret is no longer in this workspace."
      end

      {:ok, lv, _html} = live(conn, secrets_path(other.scope))
      render_hook(lv, "delete_secret", %{})
      render_hook(lv, "update_secret", %{"secret" => %{"name" => "SNEAKY"}})
      assert [%{name: "FORGE_TOKEN"}] = secrets(scope)

      {:ok, lv, _html} = live(conn, secrets_path(other.scope))
      refute render(lv) =~ "FORGE_TOKEN"
      assert [_one] = secrets(scope)
    end
  end

  describe "variables, as an owner" do
    test "a new variable is saved with its lock, and shows its value",
         %{conn: conn, scope: scope} do
      {:ok, lv, html} = live(conn, variables_path(scope))
      assert has_element?(lv, "#variables-empty")
      assert has_element?(lv, "#secrets-tabs-variables[aria-current=page]")
      assert has_element?(lv, "#settings-tab-secrets[aria-current=page]")

      # A run receives its variables when it starts, which the view says once, and nothing
      # says otherwise.
      assert has_element?(lv, "#not-on-runs", @variables_words)

      refute html =~ "runs are given"
      refute html =~ "Runs are given"

      lv |> element("#new-variable") |> render_click()
      assert_patch(lv, variables_path(scope, "/new"))
      refute has_element?(lv, "#variable-dialog")
      assert has_element?(lv, "#variable-page-title", "New variable")
      assert has_element?(lv, "#breadcrumb a", "Secrets and variables")
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "New variable")
      assert has_element?(lv, "#variable-save-cancel[href='#{variables_path(scope)}']")

      # The name's hint describes its field; the deny-list warning would too, while it
      # shows.
      assert has_element?(lv, "#variable_name[aria-describedby=variable_name-hint]")
      assert has_element?(lv, "#variable_name-hint", "Letters, digits and _")
      refute has_element?(lv, "#variable-warning")

      lv
      |> form("#variable-form",
        variable: %{name: "NPM_REGISTRY", value: "https://registry.example.com", locked: "true"}
      )
      |> render_submit()

      assert_patch(lv, variables_path(scope))
      assert render(lv) =~ "NPM_REGISTRY is saved."

      {:ok, [variable]} = Variables.list_variables(scope, :workspace)
      assert variable.locked
      assert has_element?(lv, "#variable-#{variable.id}-value", "https://registry.example.com")
      assert has_element?(lv, "#variable-#{variable.id}-lock", "Locked")
      assert has_element?(lv, "#variable-#{variable.id}-targets", "No overrides")

      # The name and the value are cut to their columns, each whole in its title; the name
      # is the last to give way.
      assert has_element?(
               lv,
               "#variable-#{variable.id} .q-nm > .q-title.q-cut[title='NPM_REGISTRY']",
               "NPM_REGISTRY"
             )

      assert has_element?(
               lv,
               "#variable-#{variable.id}-value.q-cut[title='https://registry.example.com']"
             )

      refute has_element?(lv, "#variable-#{variable.id}-value.truncate")
      refute has_element?(lv, "#variable-#{variable.id}-lock.q-stw-wrap")
    end

    test "a name on the deny list is saved with a warning, and its row says so",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, variables_path(scope, "/new"))
      refute has_element?(lv, "#variable-warning")

      # Warned while typed, for a name and a pattern, a forge token and a model key.
      for name <- ["PATH", "http_proxy", "GH_TOKEN", "ANTHROPIC_API_KEY"] do
        lv |> form("#variable-form", variable: %{name: name, value: "x"}) |> render_change()

        assert has_element?(
                 lv,
                 "#variable-warning",
                 "#{name} is on the list of names that no run receives."
               )
      end

      lv |> form("#variable-form", variable: %{name: "NODE_ENV", value: "x"}) |> render_change()
      refute has_element?(lv, "#variable-warning")

      # Saved all the same, and its row says that no run receives it.
      lv
      |> form("#variable-form", variable: %{name: "PATH", value: "/opt/bin"})
      |> render_submit()

      assert_patch(lv, variables_path(scope))
      {:ok, [variable]} = Variables.list_variables(scope, :workspace)
      assert variable.name == "PATH"
      assert has_element?(lv, "#variable-#{variable.id}-denied", "No run receives it")
    end

    test "no view has a line on which variables the agent reads; New variable hints a name",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, variables_path(scope))
      refute has_element?(lv, "#variables-agent")

      variable = variable!(scope, :workspace, "AGENT_TEST_USER", "tester")
      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/change"))
      assert has_element?(lv, "#variable-page")
      refute has_element?(lv, "#variables-agent")

      {:ok, lv, _html} = live(conn, variables_path(scope, "/new"))
      refute has_element?(lv, "#variables-agent")

      assert words(lv, "#variable_name-hint") ==
               "Letters, digits and _, starting with a letter or _."

      assert has_element?(lv, "#variable_name[aria-describedby=variable_name-hint]")
    end

    test "an AGENT_ name whose name without the prefix is on the deny list is saved with a warning",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, variables_path(scope, "/new"))

      lv
      |> form("#variable-form", variable: %{name: "AGENT_GITHUB_TOKEN", value: "x"})
      |> render_change()

      assert words(lv, "#variable-warning") ==
               "GITHUB_TOKEN is on the list of names that no run receives, " <>
                 "so no run receives AGENT_GITHUB_TOKEN."

      # The warning describes the field, beside its hint.
      assert has_element?(lv, "#variable_name[aria-describedby~=variable-warning]")
      assert has_element?(lv, "#variable_name[aria-describedby~=variable_name-hint]")

      # A plain name keeps its warning; a name the agent reads has none.
      lv
      |> form("#variable-form", variable: %{name: "GITHUB_TOKEN", value: "x"})
      |> render_change()

      assert words(lv, "#variable-warning") ==
               "GITHUB_TOKEN is on the list of names that no run receives."

      lv
      |> form("#variable-form", variable: %{name: "AGENT_TEST_USER", value: "x"})
      |> render_change()

      refute has_element?(lv, "#variable-warning")

      lv
      |> form("#variable-form", variable: %{name: "AGENT_GITHUB_TOKEN", value: "x"})
      |> render_submit()

      assert_patch(lv, variables_path(scope))
      {:ok, [variable]} = Variables.list_variables(scope, :workspace)
      assert variable.name == "AGENT_GITHUB_TOKEN"
      assert has_element?(lv, "#variable-#{variable.id}-denied", "No run receives it")
    end

    test "an AGENT_ name the agent could not read is refused under Name",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, variables_path(scope, "/new"))

      for {name, message} <- [
            {"AGENT_QORY_X", "names beginning AGENT_QORY_ are reserved for Qory"},
            {"AGENT_", "needs a name after AGENT_"},
            {"AGENT_1X", "must continue after AGENT_ with a letter or _"}
          ] do
        lv |> form("#variable-form", variable: %{name: name, value: "x"}) |> render_submit()
        assert has_element?(lv, "#variable_name-error", message)
        refute has_element?(lv, "#variable_name-hint")
      end

      assert {:ok, []} = Variables.list_variables(scope, :workspace)
    end

    test "a QORY_ name is refused, and a name already set too", %{conn: conn, scope: scope} do
      variable!(scope, :workspace, "NPM_REGISTRY", "https://registry.example.com")
      {:ok, lv, _html} = live(conn, variables_path(scope, "/new"))

      html =
        lv
        |> form("#variable-form", variable: %{name: "qory_token", value: "x"})
        |> render_submit()

      assert html =~ "names beginning QORY_ are reserved for Qory"

      # The error describes the field in place of its hint, and the hint goes.
      assert has_element?(lv, "#variable_name[aria-describedby=variable_name-error]")
      refute has_element?(lv, "#variable_name[aria-describedby~=variable_name-hint]")
      refute has_element?(lv, "#variable_name-hint")

      html =
        lv
        |> form("#variable-form", variable: %{name: "NPM_REGISTRY", value: "x"})
        |> render_submit()

      assert html =~ "is already set here, compared without case"

      html =
        lv
        |> form("#variable-form", variable: %{name: "npm_registry", value: "x"})
        |> render_submit()

      assert html =~ "is NPM_REGISTRY elsewhere in this workspace: use the same spelling"
      assert {:ok, [_one]} = Variables.list_variables(scope, :workspace)
    end

    test "a new variable over a repository's limit of names is refused in its own words",
         %{conn: conn, scope: scope} do
      site = target!(scope, "acme/site")
      # 55 of the workspace and 8 of the repository make it full.
      for i <- 1..55, do: variable!(scope, :workspace, "W#{i}", "")
      for i <- 1..8, do: variable!(scope, site, "T#{i}", "")
      {:ok, lv, _html} = live(conn, variables_path(scope, "/new"))

      lv
      |> form("#variable-form", variable: %{name: "W56", value: "x"})
      |> render_submit()

      # The context's refusal, under the name.
      assert has_element?(
               lv,
               "#variable_name-error",
               "A run takes at most 63 variables and secrets: remove some at any level."
             )

      refute render(lv) =~ "a target&#39;s variables"
      assert {:ok, variables} = Variables.list_variables(scope, :workspace)
      assert length(variables) == 55
    end

    test "changes a value, locks and unlocks, saying what the lock does to the repositories",
         %{conn: conn, scope: scope} do
      site = target!(scope, "acme/site")
      shop = target!(scope, "acme/shop")
      variable = variable!(scope, :workspace, "NODE_ENV", "production")
      variable!(scope, site, "NODE_ENV", "test")
      variable!(scope, shop, "NODE_ENV", "staging")

      {:ok, lv, _html} = live(conn, variables_path(scope))
      assert has_element?(lv, "#variable-#{variable.id}-targets", "2 repositories override it")
      # Its counts are parts of one line, which breaks between them only.
      assert has_element?(lv, "a#variable-#{variable.id}-targets.q-parts")

      lv |> element("#variable-#{variable.id}-change") |> render_click()
      assert_patch(lv, variables_path(scope, "/#{variable.id}/change"))
      refute has_element?(lv, "#variable-dialog")
      assert has_element?(lv, "#variable-page-title", "Change the value of NODE_ENV")

      assert has_element?(
               lv,
               "#variable-page #not-on-runs",
               @variables_words
             )

      refute render(lv) =~ "Runs are given"
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "Change value")
      lv |> form("#variable-form", variable: %{value: "prod"}) |> render_submit()
      assert render(lv) =~ "NODE_ENV is changed."
      assert has_element?(lv, "#variable-#{variable.id}-value", "prod")

      # Lock acts at once from the menu, and says what it did to the targets.
      lv |> element("#variable-#{variable.id}-lock-item") |> render_click()

      assert render(lv) =~
               "NODE_ENV is locked: 2 repository overrides are set aside."

      refute render(lv) =~ "are given"

      assert has_element?(lv, "#variable-#{variable.id}-lock", "Locked")

      assert has_element?(
               lv,
               "#variable-#{variable.id}-targets",
               "2 repositories set aside by the lock"
             )

      # Locked already: its lock path has nothing to confirm.
      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, variables_path(scope, "/#{variable.id}/lock"))

      assert to == variables_path(scope)

      # Its unlock path, which must not act as it opens, asks on the row.
      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/unlock"))
      assert Repo.reload!(variable).locked
      refute has_element?(lv, "#variable-dialog")
      assert has_element?(lv, "#variable-#{variable.id}.q-confirming")

      assert has_element?(
               lv,
               "#variable-#{variable.id}-confirm",
               "Repository overrides of NODE_ENV apply again."
             )

      assert has_element?(lv, "#unlock-targets", "2 repositories override it")
      lv |> element("#variable-#{variable.id}-confirm button", "Unlock") |> render_click()

      assert render(lv) =~
               "NODE_ENV is unlocked: 2 repository overrides apply again."

      refute render(lv) =~ "are given"

      refute Repo.reload!(variable).locked

      # Its lock path asks the same way.
      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/lock"))
      refute Repo.reload!(variable).locked

      assert has_element?(
               lv,
               "#lock-targets",
               "2 repositories override it now: the lock sets their overrides aside while it holds."
             )

      lv |> element("#variable-#{variable.id}-confirm button", "Lock") |> render_click()
      assert Repo.reload!(variable).locked

      # Another row's Lock, while this row asks, locks that row's variable alone.
      other = variable!(scope, :workspace, "LOG_LEVEL", "info")
      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/unlock"))
      lv |> element("#variable-#{other.id}-lock-item") |> render_click()
      assert Repo.reload!(other).locked
      assert Repo.reload!(variable).locked

      # Unlock acts at once from the menu too.
      lv |> element("#variable-#{variable.id}-unlock-item") |> render_click()
      assert render(lv) =~ "NODE_ENV is unlocked"
      refute Repo.reload!(variable).locked
    end

    test "a value the variable has already is written nowhere, and the flash says so",
         %{conn: conn, scope: scope} do
      variable = variable!(scope, :workspace, "SHOP_URL", "https://shop.example.com")

      entries = fn ->
        Repo.aggregate(from(e in Entry, where: e.subject_kind == "variable"), :count)
      end

      before = entries.()

      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/change"))

      lv
      |> form("#variable-form", variable: %{value: "https://shop.example.com"})
      |> render_submit()

      assert render(lv) =~ "SHOP_URL already has that value."
      refute render(lv) =~ "SHOP_URL is changed."
      assert entries.() == before
      assert {:ok, %{updated_at: updated_at}} = Variables.get_variable(scope, variable.id)
      assert updated_at == variable.updated_at

      # Another value is changed, as before, with its entry.
      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/change"))

      lv
      |> form("#variable-form", variable: %{value: "https://shop.example.org"})
      |> render_submit()

      assert render(lv) =~ "SHOP_URL is changed."
      refute render(lv) =~ "already has that value"
      assert entries.() == before + 1
    end

    test "lists the repositories of a variable, found by their path",
         %{conn: conn, scope: scope} do
      variable = variable!(scope, :workspace, "NODE_ENV", "production")

      targets =
        for n <- 1..12 do
          target = target!(scope, "acme/site-#{String.pad_leading("#{n}", 2, "0")}")
          variable!(scope, target, "NODE_ENV", "test")
          target
        end

      {:ok, lv, _html} = live(conn, variables_path(scope))
      lv |> element("#variable-#{variable.id}-targets") |> render_click()
      assert_patch(lv, variables_path(scope, "/#{variable.id}/targets"))

      # A page of the section, to read, with its way back.
      refute has_element?(lv, "#variable-dialog")
      refute has_element?(lv, "#variables")
      assert has_element?(lv, "#variable-page-title", "Repositories that set NODE_ENV")
      assert has_element?(lv, "#breadcrumb [aria-current=page]", "Repositories")
      assert has_element?(lv, "#variable-targets-foot a[href='#{variables_path(scope)}']")

      for target <- targets, do: assert(has_element?(lv, "#variable-target-#{target.id}"))
      assert has_element?(lv, "#variable-targets", "Overrides the workspace's value")

      # A repository's name is cut to its column, whole in its title; its value's words
      # break between them.
      [first | _] = targets

      assert has_element?(
               lv,
               "#variable-target-#{first.id} .q-tname.q-cut[title='github.example/acme/site-01']"
             )

      assert has_element?(
               lv,
               "#variable-target-#{first.id} td > span.q-parts",
               "Overrides the workspace's value"
             )

      # The table's region is named apart from the page's.
      assert has_element?(lv, "[role=region][aria-label=Repositories] #variable-targets")

      lv |> form("#variable-targets-search", q: "site-07") |> render_change()
      assert has_element?(lv, "#variable-target-#{Enum.at(targets, 6).id}")
      refute has_element?(lv, "#variable-target-#{Enum.at(targets, 0).id}")
    end

    test "a repository of a variable links to its page at its address",
         %{conn: conn, scope: scope} do
      variable = variable!(scope, :workspace, "NODE_ENV", "production")
      shop = target!(scope, "acme/shop")
      billing = target!(scope, "acme/billing")

      other =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          system: "gitlab.example",
          path: "acme/shop",
          first_seen_at: DateTime.utc_now()
        })

      for target <- [shop, billing, other], do: variable!(scope, target, "NODE_ENV", "test")

      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/targets"))

      # Each links to its page by its public id.
      for target <- [shop, billing, other] do
        assert has_element?(
                 lv,
                 "#variable-target-#{target.id} a[href='#{workspace_path(scope, "/targets/#{target.public_id}")}']"
               )
      end
    end

    test "deletes a variable", %{conn: conn, scope: scope} do
      variable = variable!(scope, :workspace, "NODE_ENV", "production")
      {:ok, lv, _html} = live(conn, variables_path(scope))

      lv |> element("#variable-#{variable.id}-delete") |> render_click()
      assert_patch(lv, variables_path(scope, "/#{variable.id}/delete"))
      refute has_element?(lv, "#variable-dialog")
      assert has_element?(lv, "#variable-#{variable.id}-confirm", "Delete NODE_ENV?")

      lv
      |> element("#variable-#{variable.id}-confirm button", "Yes, delete")
      |> render_click()

      assert render(lv) =~ "NODE_ENV is deleted."
      assert {:ok, []} = Variables.list_variables(scope, :workspace)
    end

    test "refuses to delete a locked variable as it refuses to unlock it, the confirmation open",
         %{conn: conn, scope: scope} do
      site = target!(scope, "acme/site")
      # AGENT_ names have no copy: 14 × (10 + 4090) bytes.
      for i <- 10..23,
          do: variable!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))

      variable = variable!(scope, :workspace, "LOCKED", "l")
      # A value is sent twice, as typed and as its AGENT_ name, and counted so.
      variable!(scope, site, "LOCKED", String.duplicate("s", 4000))
      {:ok, variable} = Variables.lock_variable(scope, variable)
      # The repository is full, 2 bytes short of 64 KiB, while its own LOCKED is set aside,
      # which either act gives back.
      variable!(scope, site, "OWN", String.duplicate("o", 4051))
      # The context's refusal, as a software workspace reads it.
      reason = "would raise a repository's variables above 64 KiB"

      # Unlock from the row's menu, with no confirmation open: the flash says why.
      {:ok, lv, _html} = live(conn, variables_path(scope))
      lv |> element("#variable-#{variable.id}-unlock-item") |> render_click()
      assert has_element?(lv, "#flash-error", "Not unlocked: #{reason}")
      assert Repo.reload!(variable).locked

      # Its unlock path asks on the row: refused, the confirmation stays open, and says why
      # under its question, with no flash.
      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/unlock"))
      lv |> element("#variable-#{variable.id}-confirm button", "Unlock") |> render_click()

      assert has_element?(
               lv,
               "#variable-#{variable.id}-confirm #variable-refused[role=alert]",
               "Not unlocked: #{reason}"
             )

      assert has_element?(lv, "#variable-#{variable.id}-confirm button", "Unlock")
      refute has_element?(lv, "#flash-error")
      assert Repo.reload!(variable).locked

      # The deletion too.
      {:ok, lv, _html} = live(conn, variables_path(scope, "/#{variable.id}/delete"))
      assert has_element?(lv, "#variable-#{variable.id}-confirm", "Delete LOCKED?")
      refute has_element?(lv, "#variable-refused")

      lv
      |> element("#variable-#{variable.id}-confirm button", "Yes, delete")
      |> render_click()

      assert has_element?(
               lv,
               "#variable-#{variable.id}-confirm #variable-refused[role=alert]",
               "Not deleted: #{reason}"
             )

      assert has_element?(lv, "#variable-#{variable.id}-confirm button", "Yes, delete")
      refute has_element?(lv, "#flash-error")
      refute render(lv) =~ "Not saved"
      assert Repo.reload!(variable).locked

      # Cancel closes it, and the reason goes with it.
      lv |> element("#variable-#{variable.id}-confirm-cancel") |> render_click()
      assert_patch(lv, variables_path(scope))
      refute has_element?(lv, "#variable-refused")
      assert has_element?(lv, "#variable-#{variable.id}-lock", "Locked")
    end

    test "finds and filters the variables in the URL", %{conn: conn, scope: scope} do
      site = target!(scope, "acme/site")
      locked = variable!(scope, :workspace, "LOG_LEVEL", "info", %{locked: true})
      own = variable!(scope, :workspace, "NODE_ENV", "production")
      plain = variable!(scope, :workspace, "NPM_REGISTRY", "https://registry.example.com")
      variable!(scope, site, "NODE_ENV", "test")

      {:ok, lv, _html} = live(conn, variables_path(scope, "?lock=yes"))
      assert has_element?(lv, "#variable-#{locked.id}")
      refute has_element?(lv, "#variable-#{own.id}")
      assert has_element?(lv, "#variables-token-lock", "Locked")

      {:ok, lv, _html} = live(conn, variables_path(scope, "?targets=own"))
      assert has_element?(lv, "#variable-#{own.id}")
      refute has_element?(lv, "#variable-#{plain.id}")

      {:ok, lv, _html} = live(conn, variables_path(scope))
      lv |> form("#variables-search", q: "example.com") |> render_change()
      assert_patch(lv, variables_path(scope, "?q=example.com"))
      assert has_element?(lv, "#variable-#{plain.id}")
      refute has_element?(lv, "#variable-#{locked.id}")
    end
  end

  describe "variables, as an admin and as a member" do
    test "an admin changes them", %{scope: scope} do
      variable = variable!(scope, :workspace, "NODE_ENV", "production")

      {:ok, lv, _html} =
        live(member_conn(scope, :admin), variables_path(scope, "/#{variable.id}/lock"))

      lv |> element("#variable-#{variable.id}-confirm button", "Lock") |> render_click()
      assert Repo.reload!(variable).locked

      lv |> element("#variable-#{variable.id}-unlock-item") |> render_click()
      refute Repo.reload!(variable).locked
    end

    test "a member reads them and changes nothing", %{scope: scope} do
      site = target!(scope, "acme/site")
      variable = variable!(scope, :workspace, "NODE_ENV", "production")
      variable!(scope, site, "NODE_ENV", "test")
      conn = member_conn(scope, :member)

      {:ok, lv, _html} = live(conn, variables_path(scope))
      assert has_element?(lv, "#secrets-read-only", "Only owners and admins change this.")
      assert has_element?(lv, "#variable-#{variable.id}-value", "production")
      refute has_element?(lv, "#new-variable")
      refute has_element?(lv, "#variable-#{variable.id}-menu")

      # The repositories are theirs to read.
      lv |> element("#variable-#{variable.id}-targets") |> render_click()
      assert has_element?(lv, "#variable-target-#{site.id}")

      for path <- [
            "/new",
            "/#{variable.id}/change",
            "/#{variable.id}/lock",
            "/#{variable.id}/delete"
          ] do
        assert refused_at(conn, variables_path(scope, path)) ==
                 "Only owners and admins change this."
      end

      {:ok, lv, _html} = live(conn, variables_path(scope))

      html =
        render_hook(lv, "create_variable", %{"variable" => %{"name" => "SNEAKY", "value" => "x"}})

      assert html =~ "Only owners and admins change this."
      render_hook(lv, "lock_variable", %{})
      refute Repo.reload!(variable).locked

      html = render_hook(lv, "lock_variable", %{"id" => variable.id})
      assert html =~ "Only owners and admins change this."
      refute Repo.reload!(variable).locked
      assert {:ok, [_one]} = Variables.list_variables(scope, :workspace)
    end

    test "another organisation's owner reaches no variable of this one", %{scope: scope} do
      variable = variable!(scope, :workspace, "NODE_ENV", "production")
      other = sign_up_fixture()
      conn = log_in_user(build_conn(), other.user)

      for act <- ~w(delete lock targets) do
        assert refused_at(conn, variables_path(other.scope, "/#{variable.id}/#{act}")) ==
                 "That variable is no longer in this workspace."
      end

      {:ok, lv, _html} = live(conn, variables_path(other.scope))
      render_hook(lv, "delete_variable", %{})
      assert Repo.reload!(variable)
    end

    test "a repository's own variable is not this page's", %{conn: conn, scope: scope} do
      site = target!(scope, "acme/site")
      own = variable!(scope, site, "NODE_ENV", "test")

      assert refused_at(conn, variables_path(scope, "/#{own.id}/delete")) ==
               "That variable is no longer in this workspace."
    end
  end

  describe "who changed a secret or a variable" do
    # The rows of a secret and a variable that `admin` changed last, once `change` ran on
    # them, as their views show them, their tags left out.
    defp changed_by(conn, scope, admin, change) do
      secret = secret!(admin.scope, %{name: "DEPLOY_TOKEN"})
      variable = variable!(admin.scope, :workspace, "REGION", "eu-west")
      change.(secret, variable)

      {:ok, lv, _html} = live(conn, secrets_path(scope))
      secret_row = lv |> element("#secret-#{secret.public_id}") |> render() |> plain()
      {:ok, lv, _html} = live(conn, variables_path(scope))
      variable_row = lv |> element("#variable-#{variable.id}") |> render() |> plain()
      {secret_row, variable_row}
    end

    defp plain(html),
      do: html |> String.replace(~r/<[^>]+>/, " ") |> String.split() |> Enum.join(" ")

    # The changed rows name `user` instead: the secret, its value and the variable.
    defp changed_by_user(secret, variable, user) do
      for schema <- [Apiary.Secrets.Secret, Apiary.Variables.Variable] do
        id = if schema == Apiary.Secrets.Secret, do: secret.id, else: variable.id
        Repo.update_all(from(r in schema, where: r.id == ^id), set: [updated_by_id: user.id])
      end

      Repo.update_all(from(v in Value, where: v.secret_id == ^secret.id),
        set: [updated_by_id: user.id]
      )
    end

    test "a person removed from the organisation is named by their account",
         %{conn: conn, scope: scope} do
      admin = member_fixture(scope, :admin)

      rows =
        changed_by(conn, scope, admin, fn _secret, _variable ->
          Repo.delete!(admin.membership)
        end)

      letter = "#{String.upcase(String.first(admin.user.email))} #{admin.user.email}"

      for row <- Tuple.to_list(rows) do
        assert row =~ "by #{letter}"
        refute row =~ "Former member"
      end
    end

    test "a deleted account is a former member", %{conn: conn, scope: scope} do
      admin = member_fixture(scope, :admin)

      rows =
        changed_by(conn, scope, admin, fn _secret, _variable ->
          {:ok, _deleted} = Apiary.Accounts.delete_user(admin.user)
        end)

      for row <- Tuple.to_list(rows) do
        assert row =~ "by Former member"
        refute row =~ Apiary.Accounts.User.short_name(admin.user.email)
      end
    end

    test "a person who is not a member of the organisation is named by their account",
         %{conn: conn, scope: scope} do
      admin = member_fixture(scope, :admin)
      user = Apiary.AccountsFixtures.user_fixture()

      rows =
        changed_by(conn, scope, admin, fn secret, variable ->
          changed_by_user(secret, variable, user)
        end)

      for row <- Tuple.to_list(rows) do
        assert row =~ "by #{String.upcase(String.first(user.email))} #{user.email}"
        refute row =~ "Former member"
      end
    end
  end

  describe "a secret's lock" do
    test "Lock and Unlock act from the row's menu, as a variable's",
         %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "FORGE_TOKEN"})
      {:ok, lv, _html} = live(conn, secrets_path(scope))

      assert has_element?(lv, "#secret-#{secret.public_id}-lock.sr-only", "Not locked")

      lv |> element("#secret-#{secret.public_id}-lock-item") |> render_click()
      assert render(lv) =~ "FORGE_TOKEN is locked."
      assert Repo.reload!(secret).locked
      assert has_element?(lv, "#secret-#{secret.public_id}-lock", "Locked")

      # The Lock filter keeps it.
      {:ok, lv, _html} = live(conn, secrets_path(scope, "?lock=no"))
      refute has_element?(lv, "#secret-#{secret.public_id}")
      {:ok, lv, _html} = live(conn, secrets_path(scope, "?lock=yes"))
      assert has_element?(lv, "#secret-#{secret.public_id}")

      lv |> element("#secret-#{secret.public_id}-unlock-item") |> render_click()
      assert render(lv) =~ "FORGE_TOKEN is unlocked."
      refute Repo.reload!(secret).locked
    end

    test "the lock's path asks on the row first, with the target it sets aside",
         %{conn: conn, scope: scope} do
      secret = secret!(scope, %{name: "FORGE_TOKEN"})
      target = target!(scope, "example/shop")
      variable!(scope, target, "FORGE_TOKEN", "from the target")

      {:ok, lv, _html} = live(conn, secrets_path(scope, "/#{secret.public_id}/lock"))

      assert has_element?(lv, "#secret-#{secret.public_id}-confirm", "Lock FORGE_TOKEN?")
      assert has_element?(lv, "#lock-targets", "1 repository overrides it now")
      refute Repo.reload!(secret).locked

      lv |> element("#secret-#{secret.public_id}-confirm button", "Lock") |> render_click()
      assert render(lv) =~ "FORGE_TOKEN is locked: 1 repository override is set aside."
      assert Repo.reload!(secret).locked
    end
  end
end
