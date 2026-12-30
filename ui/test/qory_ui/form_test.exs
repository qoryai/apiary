defmodule QoryUI.FormTest do
  # Not async: a test sets the application's `:translate_error`.
  use ExUnit.Case, async: false

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import QoryUI.Core, only: [button: 1]
  import QoryUI.Form
  import QoryUI.Page, only: [page_form: 1, page_form_foot: 1]

  # A field of a form whose data the browser sent, so its errors show.
  defp field(errors, params \\ %{"name" => ""}),
    do: to_form(params, as: "thing", errors: Enum.map(errors, &{:name, &1}))[:name]

  test "an input has a label, and its hint describes it" do
    assigns = %{field: field([], %{"name" => "Ada"})}
    html = rendered_to_string(~H|<.input field={@field} label="Name" hint="As others see it" />|)

    assert html =~ ~s(for="thing_name")
    assert html =~ ~s(value="Ada")
    assert html =~ ~s(aria-describedby="thing_name-hint")
    assert html =~ "As others see it"
  end

  test "errors replace the hint, and describe the field with what the page adds" do
    assigns = %{field: field([{"is taken", []}, {"at least %{count} letters", count: 3}])}

    html =
      rendered_to_string(~H"""
      <.input field={@field} label="Name" hint="Hint" aria-describedby="more" />
      """)

    assert html =~ ~s(aria-invalid="true")
    assert html =~ ~s(aria-describedby="thing_name-error thing_name-error-2 more")
    assert html =~ "is taken"
    assert html =~ "at least 3 letters"
    refute html =~ "thing_name-hint"
  end

  def shout({message, _options}), do: String.upcase(message)

  test "an application's function words the errors" do
    Application.put_env(:qory_ui, :translate_error, {__MODULE__, :shout})
    on_exit(fn -> Application.delete_env(:qory_ui, :translate_error) end)
    assigns = %{field: field([{"is taken", []}])}

    assert rendered_to_string(~H|<.input field={@field} />|) =~ "IS TAKEN"
  end

  test "each type of input draws its control" do
    assigns = %{}
    html = &rendered_to_string/1

    assert html.(~H|<.input type="hidden" name="a" value="1" />|) =~ ~s(type="hidden")

    checkbox = html.(~H|<.input type="checkbox" id="a" name="a" value="true" label="A" />|)
    assert checkbox =~ ~r/type="hidden" name="a" value="false"/
    assert checkbox =~ "checked"

    select =
      html.(
        ~H|<.input type="select" name="a" value="b" options={[A: "a", B: "b"]} prompt="Pick" />|
      )

    assert select =~ ~s(<option value="">Pick</option>)
    assert select =~ ~s(<option selected value="b">B</option>)

    radio =
      html.(~H|<.input type="radio" id="a" name="a" value="x" options={[{"X", "x", "More"}]} />|)

    assert radio =~ "q-choice"
    assert radio =~ ~s(id="a-0-line")

    assert html.(~H|<.input type="textarea" name="a" value="text" />|) =~ ~r/>\n?text<\/textarea>/

    prefixed = html.(~H|<.input id="a" name="a" value="b" prefix="example.com/" />|)
    assert prefixed =~ ~s(<span id="a-prefix">example.com/</span>)
    assert prefixed =~ ~s(aria-describedby="a-prefix")
  end

  test "a choice shows the chosen option, and searches above eight" do
    assigns = %{
      few: [%{value: "a", title: "First", subtitle: "One"}, %{value: "b", title: "Second"}],
      many: [{"Numbers", for(n <- 1..9, do: %{value: n, title: "Option #{n}"})}]
    }

    few =
      rendered_to_string(~H|<.input type="choice" id="c" name="c" value="b" options={@few} />|)

    assert few =~ ~s(phx-hook="Choice")
    assert few =~ ~r/<span id="c-shown" class="q-pick-text">\s*<span class="q-pick-t ?">\s*Second/
    refute few =~ "c-search"

    many =
      rendered_to_string(
        ~H|<.input type="choice" id="c" name="c" value={nil} label="Number" prompt="Pick" options={@many} />|
      )

    assert many =~ "is-prompt"
    assert many =~ ~s(placeholder="Find a number")
    assert many =~ ~s(aria-describedby="c-g0")
  end

  test "a switch says its state and has a description only when given one" do
    assigns = %{}

    on = rendered_to_string(~H|<.switch id="s" label="Emails" checked>One a day.</.switch>|)
    assert on =~ ~s(aria-checked="true")
    assert on =~ ~s(aria-describedby="s-description")

    off = rendered_to_string(~H|<.switch id="s" label="Emails" />|)
    assert off =~ ~s(aria-checked="false")
    refute off =~ "s-description"
  end

  test "a form's page ends with its button, Cancel and a note" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.page_form id="new" title="New member">
        <:description>One line.</:description>
        <.page_form_foot id="new-save" cancel="/members">
          <.button type="submit">Invite</.button>
          <:note>They get an email.</:note>
        </.page_form_foot>
      </.page_form>
      """)

    assert html =~ ~r/<h1 id="new-title"[^>]*>New member</
    assert html =~ ~r/Invite.*id="new-save-cancel".*Cancel.*<span>They get an email/s
    assert html =~ ~s(href="/members")
    refute rendered_to_string(~H|<.save>Save</.save>|) =~ "Cancel"
  end
end
