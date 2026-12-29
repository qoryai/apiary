defmodule ApiaryWeb.Activity.Actor do
  @moduledoc """
  Who made an entry of the audit trail, as the Activity page's Who column says it
  (`ApiaryWeb.ActivityLive`): a person by the email address their account has now, "you"
  beside the reader's address, "Former member" once the account is deleted; an access key by
  its label and key id, "An access key" once it is gone; the instance as Qory Apiary.

  The edition may say it instead (`c:ApiaryWeb.Edition.activity_actor/2`), from what it
  wrote into the entry's details (`c:Apiary.Edition.audit_details/3`), such as how the
  person reached the organisation; its nil leaves the core's words. The names are those
  the page read (`Apiary.Audit.names/2`), never stored in the trail.
  """
  use ApiaryWeb, :html

  alias Apiary.Accounts.Scope
  alias Apiary.Audit
  alias Apiary.Audit.Entry
  alias Apiary.Kinds.Runtimes

  @typedoc """
  The core's words for an actor: its `kind` (`:person`, `:access_key`, `:instance`, or
  `:gone` for an account or a key that is no more), its `text`, `you?` for the reader's
  entries, and `detail`, an access key's key id.
  """
  @type words :: %{
          required(:kind) => :person | :access_key | :instance | :gone,
          required(:text) => String.t() | nil,
          optional(:you?) => boolean | nil,
          optional(:detail) => String.t(),
          # The program that the person acted in, by its name (`program/1`).
          optional(:program) => String.t()
        }

  @typedoc "An entry's actor, as the column draws it: the core's words, and the edition's."
  @type t :: %{words: words, edition: Phoenix.LiveView.Rendered.t() | nil}

  @doc """
  of/4 is who made `entry`, in the scope of the page, from the names it read: the core's
  words, and what the edition renders instead (`c:ApiaryWeb.Edition.activity_actor/2`),
  asked once here, or nil. `edition` is the module asked, `ApiaryWeb.Edition` unless said,
  for tests.
  """
  @spec of(Entry.t(), Audit.names(), Scope.t(), module) :: t
  def of(%Entry{} = entry, names, scope, edition \\ ApiaryWeb.Edition) do
    words = words(entry, names, scope)

    %{
      words: words,
      edition:
        edition.activity_actor(entry, %{
          __changed__: nil,
          actor: words,
          names: names,
          scope: scope
        })
    }
  end

  @doc """
  words/3 is the core's words for who made `entry` (`t:words/0`), in the scope of the
  page, from the names it read.
  """
  @spec words(Entry.t(), Audit.names(), Scope.t()) :: words
  def words(%Entry{actor_kind: :person, actor_id: id, details: details}, names, scope) do
    person =
      case names.users[id] do
        nil -> %{kind: :gone, text: gettext("Former member")}
        email -> %{kind: :person, text: email, you?: scope.user && scope.user.id == id}
      end

    case program(details) do
      nil -> person
      program -> Map.put(person, :program, program)
    end
  end

  def words(%Entry{actor_kind: :access_key, actor_id: id}, names, _scope) do
    case names.access_keys[id] do
      %{label: label, key_id: key_id} -> %{kind: :access_key, text: label, detail: key_id}
      nil -> %{kind: :gone, text: gettext("An access key")}
    end
  end

  def words(%Entry{actor_kind: :instance}, _names, _scope),
    do: %{kind: :instance, text: gettext("Qory Apiary")}

  # The program that a request came from: its title in the runtimes of the contract, or, for
  # one that is not there, what it calls itself. That is a text from outside.
  defp program(%{"program" => name}) when is_binary(name) do
    case Runtimes.fetch(name) do
      {:ok, %{title: title}} -> title
      :error -> Apiary.ExternalText.present(name)
    end
  end

  defp program(_details), do: nil

  @doc """
  The Who column's cell: the edition's rendering where it gave one (`of/4`), the core's
  words otherwise.
  """
  attr :id, :string, required: true
  attr :actor, :map, required: true, doc: "the actor, as `of/4` answers"

  # The program beside the cell of who acted in it.
  def actor(%{actor: %{edition: nil, words: %{program: program} = words}} = assigns) do
    actor = %{edition: nil, words: Map.delete(words, :program)}
    assigns = assign(assigns, actor: actor, program: program)

    ~H"""
    <span id={@id} class="inline-flex min-w-0 items-center gap-2">
      <.actor id={"#{@id}-who"} actor={@actor} />
      <span class="q-faint">{gettext("in %{program}", program: @program)}</span>
    </span>
    """
  end

  def actor(%{actor: %{edition: nil, words: words}} = assigns) do
    assigns = assign(assigns, :actor, words)

    ~H"""
    <span id={@id} class="inline-flex min-w-0 items-center gap-2">
      <%= case @actor.kind do %>
        <% :person -> %>
          <span class="q-cut" title={@actor.text}>{@actor.text}</span>
          <span :if={@actor.you?} class="q-faint">{gettext("you")}</span>
        <% :gone -> %>
          <span class="q-faint q-cut" title={@actor.text}>{@actor.text}</span>
        <% :access_key -> %>
          <.icon name="hero-key" class="size-3.5 flex-none text-faint" />
          <span :if={@actor.text} class="q-cut" title={@actor.text}>{@actor.text}</span>
          <span class="q-faint q-mono">{@actor.detail}</span>
        <% :instance -> %>
          <.icon name="hero-cpu-chip" class="size-3.5 flex-none text-faint" />
          <span>{@actor.text}</span>
      <% end %>
    </span>
    """
  end

  def actor(assigns) do
    ~H"""
    <span id={@id} class="inline-flex min-w-0 items-center gap-2">
      {@actor.edition}
    </span>
    """
  end
end
