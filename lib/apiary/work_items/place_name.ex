defmodule Apiary.WorkItems.PlaceName do
  # PlaceName makes the name of the place that a work item's runs write
  # (`work_items.place_name`), which the workspace type turns into the place
  # (`Apiary.Lingo.Domain.write_place/3`): in software the branch `qory/<name>`. The name
  # is written once, with the work item. A new title, a take in again and a move to another
  # workspace leave it as it is. A work item from before the column has its public id.
  #
  # `format/2` is `<number>-<words>`. The title is text from outside, so a name has only a
  # to z, 0 to 9 and single dashes between them: upper case becomes lower case, accents and
  # apostrophes go, ß becomes `ss`, and every other run of characters, letters and digits
  # of other scripts among them, is one dash. The words are the title's first 8 at most,
  # whole, with 50 characters at most, dashes between them included; the number, the dash
  # after it and a suffix are not counted. A first word longer than 50 characters is cut
  # there. A title with no word gives the number alone.
  #
  # `next/3` is the first free one of `6-x`, `6-x-2`, `6-x-3` in the organisation, whose
  # workspaces may share a repository. A name is taken by a work item that has it, and by a
  # row of `write_places` with its place: the row outlives a deleted workspace, whose
  # branches may still be in the repository while a new workspace counts from 1 again.
  #
  # Every name starts with its number, so two work items can only want one name where
  # their numbers are the same. `next/3` therefore takes a transaction-level advisory lock
  # on the organisation and the number, right after the workspace's counter
  # (`Apiary.WorkItems.Number.next/1`), and holds it until the work item is committed. The
  # unique index on the organisation and the name is the backstop.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.Dispatches.WritePlace
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.Workspace
  alias Apiary.Repo
  alias Apiary.WorkItems.WorkItem

  @max_words 8
  @max_length 50

  # next/3 is the name of the place of `workspace`'s new work item `number`, titled
  # `title`, inside the transaction that writes the work item. Raises `ArgumentError`
  # outside one, where the lock would end at once.
  @doc false
  @spec next(%Workspace{}, pos_integer, String.t()) :: String.t()
  def next(%Workspace{organisation_id: organisation_id} = workspace, number, title) do
    unless Repo.in_transaction?() do
      raise ArgumentError,
            "Call Apiary.WorkItems.PlaceName.next/3 inside the transaction that writes " <>
              "the work item"
    end

    Repo.query!(
      "SELECT pg_advisory_xact_lock(hashtextextended('apiary:place-name:' || $1::uuid::text || ':' || $2::bigint::text, 0))",
      [Ecto.UUID.dump!(organisation_id), number]
    )

    name = format(number, title)

    Stream.iterate(2, &(&1 + 1))
    |> Stream.map(&"#{name}-#{&1}")
    |> then(&Stream.concat([name], &1))
    |> Enum.find(&free?(workspace, &1))
  end

  # The ref of a place is the same in every collection, so it is asked of none.
  defp free?(%Workspace{organisation_id: organisation_id} = workspace, name) do
    %{ref: path} = Domain.write_place(workspace, name, "")

    not Repo.exists?(
      from w in WorkItem, where: w.organisation_id == ^organisation_id and w.place_name == ^name
    ) and
      not Repo.exists?(
        from p in WritePlace, where: p.organisation_id == ^organisation_id and p.path == ^path
      )
  end

  # format/2 is the name for the number and the title, whether or not it is taken.
  @doc false
  @spec format(pos_integer, String.t()) :: String.t()
  def format(number, title) do
    plain =
      title
      |> String.normalize(:nfd)
      |> String.replace(~r/[\p{Mn}'‘’ʼ]/u, "")
      |> String.replace(["ß", "ẞ"], "ss")
      |> String.downcase(:ascii)

    words =
      ~r/[a-z0-9]+/
      |> Regex.scan(plain)
      |> List.flatten()
      |> Enum.take(@max_words)

    case words do
      [] -> "#{number}"
      [first | rest] -> "#{number}-#{fit(rest, String.slice(first, 0, @max_length))}"
    end
  end

  # `words` after `text`, while they fit.
  defp fit([word | rest], text) when byte_size(text) + 1 + byte_size(word) <= @max_length,
    do: fit(rest, text <> "-" <> word)

  defp fit(_words, text), do: text
end
