defmodule ApiaryWeb.UserLive.Registration do
  @moduledoc """
  The sign-up page, `/users/register`. With an invitation's token it creates the account
  that joins the invitation's workspace, or its organisation for an invitation without a
  workspace, and asks for the address alone. Without one it offers what
  `Apiary.Organisations.sign_up_offer/1` answers on mount: before the instance is set
  up, nothing, and the page says to use its set-up link
  (`Apiary.Setup`); a sign-up, where the edition opens one, of an organisation with no
  workspace, whose owner lands on the organisation's overview (`/:org`), with its kind
  cards, once signed in;
  and nothing where none is open, where the page says sign-up is by invitation.
  `Apiary.Organisations.sign_up_user/3` asks again when the form is sent. A form sent
  whole counts against the client's limit first, but one with the address the invitation
  was sent to (`ApiaryWeb.AttemptLimits.sign_up/3`).

  The form is the account's step of the set-up, with its progress indicator
  (`ApiaryWeb.SetUpComponents.steps_for/3`): after the invitation where it has no
  workspace, and before the organisation's first workspace where it has none.

  **With mail** (`Apiary.Mail.configured?/0`) the account is made and a link to confirm
  it is emailed; the page says so in place. When the email cannot be sent, the account
  stays made, and the person is sent to the log-in page, which asks for a new link.

  **Without mail** the form asks for a password too (`ApiaryWeb.CoreComponents.new_password_fields/1`),
  an invitation's address cannot be changed, and once the account is made the same form
  is submitted to the log-in controller (`phx-trigger-action`, as the log-in page does),
  which signs the person in with the password the browser holds. The account is
  unconfirmed until mail is set and a log-in link is followed.

  An edition whose sign-up asks more of the form serves its sign-up page at this path
  (`ApiaryWeb.Routes`, `except:`).
  """
  use ApiaryWeb, :live_view

  alias Apiary.Accounts
  alias Apiary.Organisations
  alias ApiaryWeb.{AttemptLimits, SetUpComponents}

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :form_shown, form_shown?(assigns))

    ~H"""
    <Layouts.set_up flash={@flash} current_scope={@current_scope}>
      <SetUpComponents.frame steps={if @form_shown, do: @steps, else: []}>
        <.check_your_email :if={@sent_to}>
          <.rich text={
            rich_gettext("We sent a confirmation link to %{email}. It works for 15 minutes.",
              email: {:b, @sent_to, "font-medium text-base-content"}
            )
          } />
        </.check_your_email>

        <div :if={!@sent_to && by_invitation_only?(assigns)} id="sign-up-closed" class="grid gap-4">
          <SetUpComponents.heading>
            {gettext("Sign-up is by invitation")}
            <:subtitle :if={@mail?}>
              {gettext(
                "You join %{name} by invitation. Ask an owner or an admin of your organisation to invite you; the email they send has the link to sign up.",
                name: Apiary.ProductName.name()
              )}
            </:subtitle>
            <:subtitle :if={!@mail?}>
              {gettext(
                "You join %{name} by invitation. Ask an owner or an admin of your organisation to invite you; they send you the link to sign up.",
                name: Apiary.ProductName.name()
              )}
            </:subtitle>
          </SetUpComponents.heading>

          <.button variant="primary" size="md" class="btn-block" navigate={~p"/users/log-in"}>
            {gettext("Log in")}
          </.button>
        </div>

        <div :if={!@sent_to && not_set_up?(assigns)} id="sign-up-not-set-up" class="grid gap-4">
          <SetUpComponents.heading>
            {gettext("Create your account")}
            <:subtitle>{ApiaryWeb.SetupLive.not_set_up_line()}</:subtitle>
          </SetUpComponents.heading>
        </div>

        <div :if={@form_shown} class="grid gap-4">
          <SetUpComponents.heading>
            {gettext("Create your account")}
            <:subtitle :if={!@invitation}>
              {gettext("Start an organisation. You set up its first workspace next.")}
            </:subtitle>
          </SetUpComponents.heading>

          <.notice :if={@invitation} kind={:info}>
            <.rich text={invited_line(@invitation, @mail?)} />
          </.notice>

          <.form
            for={@form}
            id="registration_form"
            action={!@mail? && ~p"/users/log-in"}
            method="post"
            phx-submit="save"
            phx-change="validate"
            phx-trigger-action={@trigger_submit}
            class="grid gap-4"
            novalidate
          >
            <.input
              field={@form[:email]}
              type="email"
              label={gettext("Email")}
              size="md"
              autocomplete="username"
              spellcheck="false"
              required
              readonly={fixed_email?(assigns)}
              phx-mounted={!fixed_email?(assigns) && JS.focus()}
            />
            <.input
              :if={!@invitation}
              field={@form[:organisation_name]}
              type="text"
              label={gettext("Organisation name")}
              size="md"
              autocomplete="organization"
              hint={
                gettext(
                  "Usually your company's name. Owners can change it later in the organisation's settings."
                )
              }
              required
            />
            <.new_password_fields
              :if={!@mail?}
              password={@form[:password]}
              confirmation={@form[:password_confirmation]}
              size="md"
            />
            <.button variant="primary" size="md" class="btn-block" loading_text={gettext("Creating")}>
              {gettext("Create account")}
            </.button>
          </.form>

          <p class="mt-1 text-center text-[13px]/[18px] text-muted">
            {gettext("Already have an account?")}
            <.button variant="link" navigate={~p"/users/log-in"}>{gettext("Log in")}</.button>
          </p>
        </div>

        <.dev_mailbox_note />

        <:context :if={@form_shown and @mail?} about={gettext("About accounts")}>
          <p id="sign-up-context">
            {gettext("We will email you a link to confirm; no password needed.")}
          </p>
        </:context>
      </SetUpComponents.frame>
    </Layouts.set_up>
    """
  end

  defp form_shown?(%{sent_to: nil} = assigns),
    do: !by_invitation_only?(assigns) && !not_set_up?(assigns)

  defp form_shown?(_assigns), do: false

  # What the invitation is to, and when the person can open it. With mail the account has
  # no password, and the emailed link that signs it in first confirms its address; without
  # mail the form signs it in once it is made. An invitation without a workspace is to the
  # organisation.
  defp invited_line(%{workspace: nil, organisation: organisation}, true = _mail?),
    do:
      rich_gettext(
        "You are invited to %{organisation}. You can open it as soon as you confirm your email address.",
        organisation: {:b, organisation.name}
      )

  defp invited_line(%{workspace: nil, organisation: organisation}, false = _mail?),
    do:
      rich_gettext(
        "You are invited to %{organisation}. You can open it as soon as you create your account.",
        organisation: {:b, organisation.name}
      )

  defp invited_line(%{workspace: workspace, organisation: organisation}, true = _mail?),
    do:
      rich_gettext(
        "You are invited to the %{workspace} workspace at %{organisation}. Your account joins it as soon as you confirm.",
        workspace: {:b, workspace.name},
        organisation: {:b, organisation.name}
      )

  defp invited_line(%{workspace: workspace, organisation: organisation}, false = _mail?),
    do:
      rich_gettext(
        "You are invited to the %{workspace} workspace at %{organisation}. Your account joins it as soon as you create it.",
        workspace: {:b, workspace.name},
        organisation: {:b, organisation.name}
      )

  # Without mail, an invitation's link is the inviter's word for its address: the page
  # shows it, and the sign-up takes it whatever is sent.
  defp fixed_email?(%{invitation: %{}, mail?: false}), do: true
  defp fixed_email?(_assigns), do: false

  defp by_invitation_only?(%{invitation: nil, offer: :closed}), do: true
  defp by_invitation_only?(_assigns), do: false

  defp not_set_up?(%{invitation: nil, offer: :not_set_up}), do: true
  defp not_set_up?(_assigns), do: false

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: %{user: user}}} = socket)
      when not is_nil(user) do
    {:ok, redirect(socket, to: ApiaryWeb.UserAuth.signed_in_path(socket))}
  end

  # An invitation's token counts against the limit of the pages a link opens
  # (`ApiaryWeb.AttemptLimits`) before it is looked up.
  def mount(%{"invitation" => _} = params, session, socket) do
    case ApiaryWeb.AttemptLimits.link_page_mount(socket) do
      {:ok, socket} -> mount_page(params, session, socket)
      {:limited, socket} -> {:ok, socket}
    end
  end

  def mount(params, session, socket), do: mount_page(params, session, socket)

  defp mount_page(params, _session, socket) do
    token = params["invitation"]
    invitation = token && Organisations.get_invitation_by_token(token)
    email = if invitation, do: invitation.email, else: nil
    offer = if invitation, do: nil, else: Organisations.sign_up_offer()

    socket =
      socket
      |> assign(:page_title, gettext("Create your account"))
      |> assign(:sent_to, nil)
      |> assign(:invitation_token, if(invitation, do: token, else: nil))
      |> assign(:invitation, invitation)
      |> assign(:offer, offer)
      |> assign(:steps, steps(invitation, token))
      |> assign(:mail?, Apiary.Mail.configured?())
      |> assign(:trigger_submit, false)
      # Where the sign-up comes from, for its limit and its audit entry: known while the
      # page mounts.
      |> assign(:origin, ApiaryWeb.Origin.from_socket(socket))

    {:ok, assign_form(socket, change_sign_up(socket, %{"email" => email})),
     temporary_assigns: [form: nil]}
  end

  # The set-up's steps the form is the account's step of: after the invitation, where it
  # has no workspace; then the organisation's first workspace, where it has none.
  defp steps(nil, _token), do: SetUpComponents.steps_for(nil, :account)

  defp steps(invitation, token),
    do: SetUpComponents.steps_for(nil, :account, invitation: invitation, token: token)

  @impl true
  def handle_event("save", %{"user" => user_params}, socket) do
    # With mail the page asks for no password, and sends none: the address is confirmed
    # by email first.
    user_params =
      if socket.assigns.mail?,
        do: Map.drop(user_params, ~w(password password_confirmation)),
        else: user_params

    case change_sign_up(socket, user_params) do
      %{valid?: true} = changeset ->
        case counted(socket.assigns, changeset) do
          :ok ->
            sign_up(socket, user_params)

          :limited ->
            {:noreply,
             socket |> put_flash(:error, AttemptLimits.message()) |> assign_form(changeset)}
        end

      changeset ->
        {:noreply, refused(socket, Map.put(changeset, :action, :insert))}
    end
  end

  def handle_event("validate", %{"user" => user_params}, socket) do
    changeset = change_sign_up(socket, user_params)
    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  # A sign-up, counted before its address is looked up or anything is written, but one with
  # the address the page's invitation was sent to.
  defp counted(%{invitation: invitation, origin: origin}, changeset) do
    AttemptLimits.sign_up(
      Ecto.Changeset.get_field(changeset, :email),
      invitation && invitation.email,
      (origin || %{})[:remote_ip]
    )
  end

  defp sign_up(socket, user_params) do
    # An organisation it creates has no workspace: its owner lands on the organisation's
    # overview (`ApiaryWeb.OrganisationLive`) and makes the first one from its kind cards.
    case Organisations.sign_up_user(user_params, socket.assigns.invitation_token,
           origin: socket.assigns.origin,
           workspace: false
         ) do
      # Without mail, a password was set: the same form goes to the log-in controller,
      # with the address the account has, and signs the person in.
      {:ok, %{user: %{hashed_password: hash} = user}}
      when is_binary(hash) and not socket.assigns.mail? ->
        {:noreply,
         socket
         |> assign_form(change_sign_up(socket, %{"email" => user.email}))
         |> assign(:trigger_submit, true)}

      {:ok, %{user: user}} ->
        {:noreply, confirm_by_email(socket, user)}

      # The instance is not set up: nobody signs up before its set-up link is used.
      {:error, :not_set_up} ->
        {:noreply, assign(socket, :offer, :not_set_up)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, refused(socket, changeset)}
    end
  end

  # The form with its errors. What the instance offers may have changed since the page
  # mounted: another sign-up was the instance's first. So may its mail, which decides
  # whether the form asks for a password.
  defp refused(socket, changeset) do
    socket =
      if socket.assigns.invitation,
        do: socket,
        else: assign(socket, :offer, Organisations.sign_up_offer())

    socket |> assign(:mail?, Apiary.Mail.configured?()) |> assign_form(changeset)
  end

  # The link that confirms the account, emailed. One that cannot be sent leaves the
  # account made: the log-in page sends a new link.
  defp confirm_by_email(socket, user) do
    case Accounts.deliver_login_instructions(user, &url(~p"/users/log-in/#{&1}")) do
      {:ok, _email} ->
        assign(socket, :sent_to, user.email)

      {:error, _reason} ->
        socket
        |> put_flash(
          :error,
          gettext(
            "Your account is made, but the email with its link could not be sent. Ask for a new link on the log-in page in a few minutes."
          )
        )
        |> push_navigate(to: ~p"/users/log-in")
    end
  end

  defp change_sign_up(socket, params) do
    Organisations.change_sign_up(params,
      invited: not is_nil(socket.assigns.invitation),
      validate_unique: false
    )
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "user")
    assign(socket, form: form)
  end
end
