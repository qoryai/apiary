defmodule Apiary.Accounts.UserNotifier do
  @moduledoc """
  The mail sent to people. A mail to a user is written for its recipient, in the user's
  language (`ApiaryWeb.Lingo.with_locale/3`), whichever process sends it; none of them is
  about a workspace, so it reads the default domain's words. An invitation goes to an
  address that may have no account yet, so it is written in the calling process's locale:
  a request or a LiveView has already set the inviter's (`ApiaryWeb.Lingo`).

  Each names the product as this instance does (`Apiary.ProductName.name/0`), in its
  from-name, its subject and its body; beside a name an instance admin set, its last line,
  under the closing rule, says "Powered by Qory Apiary"
  (`Apiary.ProductName.powered_by?/0`).

  With no mail set (`Apiary.Mail.configured?/0`), every function here sends nothing and
  returns `{:error, :no_mail}`.
  """
  use Gettext, backend: ApiaryWeb.Gettext
  import Swoosh.Email

  alias Apiary.Mailer
  alias Apiary.Accounts.User
  alias Apiary.Organisations.Organisation

  # Delivers the email using the application mailer, with the configuration
  # `Apiary.Mail.mailer_config/0` gives; with no mail set it sends nothing and answers
  # `{:error, :no_mail}`, the answer of an email that did not go out. The body's
  # paragraphs are whole, translated sentences, set between the rules the tests and mail
  # clients expect; "Powered by Qory Apiary" follows the closing rule, beside a name set.
  defp deliver(recipient, subject, paragraphs) do
    case Apiary.Mail.mailer_config() do
      nil -> {:error, :no_mail}
      config -> deliver(recipient, subject, paragraphs, config)
    end
  end

  defp deliver(recipient, subject, paragraphs, config, sender \\ nil) do
    body = """

    ==============================

    #{Enum.join(paragraphs, "\n\n")}

    ==============================
    """

    body =
      if Apiary.ProductName.powered_by?(),
        do: body <> "\n" <> gettext("Powered by Qory Apiary") <> "\n",
        else: body

    email =
      new()
      |> to(recipient)
      |> from(Mailer.from(sender))
      |> subject(subject)
      |> text_body(body)

    with {:ok, _metadata} <- Mailer.deliver(email, config) do
      {:ok, email}
    end
  end

  @doc """
  Deliver instructions to update a user email.
  """
  def deliver_update_email_instructions(user, url) do
    ApiaryWeb.Lingo.with_locale(nil, user, fn ->
      name = Apiary.ProductName.name()

      deliver(user.email, gettext("Confirm your new email address for %{name}", name: name), [
        gettext("Hi %{email},", email: user.email),
        gettext(
          "You can change the email address of your %{name} account by visiting the URL below:",
          name: name
        ),
        url,
        gettext("If you did not ask for this change, ignore this email.")
      ])
    end)
  end

  @doc """
  Deliver instructions to log in with a magic link.
  """
  def deliver_login_instructions(user, url) do
    ApiaryWeb.Lingo.with_locale(nil, user, fn ->
      case user do
        %User{confirmed_at: nil} -> deliver_confirmation_instructions(user, url)
        _ -> deliver_magic_link_instructions(user, url)
      end
    end)
  end

  defp deliver_magic_link_instructions(user, url) do
    name = Apiary.ProductName.name()

    deliver(user.email, gettext("Your %{name} log-in link", name: name), [
      gettext("Hi %{email},", email: user.email),
      gettext("You can log in to %{name} by visiting the URL below:", name: name),
      url,
      gettext(
        "The link works once, for 15 minutes. If you did not ask for it, ignore this email."
      )
    ])
  end

  @doc """
  Deliver the code of a log-in from the terminal (`Apiary.Accounts.deliver_login_code/2`),
  as the person types it.
  """
  def deliver_login_code(user, code) do
    ApiaryWeb.Lingo.with_locale(nil, user, fn ->
      name = Apiary.ProductName.name()

      deliver(user.email, gettext("Your %{name} log-in code", name: name), [
        gettext("Hi %{email},", email: user.email),
        gettext("Type this code in your terminal:"),
        code,
        # The code here is no source code, which "the code" else stands for.
        pgettext(
          "plain",
          "The code works once, for 10 minutes. If you did not ask for it, ignore this email and give the code to nobody."
        )
      ])
    end)
  end

  defp deliver_confirmation_instructions(user, url) do
    name = Apiary.ProductName.name()

    deliver(user.email, gettext("Confirm your %{name} account", name: name), [
      gettext("Hi %{email},", email: user.email),
      gettext("You can confirm your %{name} account by visiting the URL below:", name: name),
      url,
      if(set = Apiary.ProductName.get(),
        do: gettext("If you did not create an account on %{name}, ignore this email.", name: set),
        else: gettext("If you did not create a Qory Apiary account, ignore this email.")
      )
    ])
  end

  @doc """
  Delivers an invitation to join an organisation. Nothing in it is text an inviter or an
  organisation's owners chose but the organisation's name, which is data inside a
  sentence Qory writes, in quotation marks, with its format characters taken out
  (`Apiary.Organisations.Organisation.displayable_name/1`): not in the subject, not as a
  heading, not as the text of a link, and carrying no web address, which the name's rules
  refuse; a mail client may still link a bare domain in it. The inviter's address is not
  in it either, since its local part is theirs to choose. The link is the bare URL, on a
  line by itself.
  """
  def deliver_invitation(email, organisation, url) do
    name = Apiary.ProductName.name()

    deliver(
      email,
      gettext("Your invitation to %{name}", name: name),
      [
        gettext("Hi %{email},", email: email),
        gettext(
          "You are invited to join the organisation “%{organisation}” on %{name}. You can accept the invitation by visiting the URL below:",
          organisation: Organisation.displayable_name(organisation.name),
          name: name
        ),
        url,
        gettext(
          "The invitation is valid for seven days. If you were not expecting it, ignore this email."
        )
      ]
    )
  end

  @doc """
  Delivers the test link of the mail settings an instance admin saved (`Apiary.Mail`) to
  that admin, through those settings, `config` (`Apiary.Mail.smtp_config/2`), from
  `sender`, or the default sender for `nil`, whatever the instance's mail is: the link
  turns them on. Sent even where no mail is set.
  """
  def deliver_mail_test_link(user, url, config, sender) when is_list(config) do
    ApiaryWeb.Lingo.with_locale(nil, user, fn ->
      name = Apiary.ProductName.name()

      deliver(
        user.email,
        gettext("Turn on mail for %{name}", name: name),
        [
          gettext("Hi %{email},", email: user.email),
          gettext(
            "You saved the mail settings of %{name}. To turn mail on, visit the URL below while you are logged in as %{email}:",
            email: user.email,
            name: name
          ),
          url,
          gettext(
            "The link works once, for 60 minutes, and only for you. If you did not save these settings, ignore this email."
          )
        ],
        config,
        sender
      )
    end)
  end
end
