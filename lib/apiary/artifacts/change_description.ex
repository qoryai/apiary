defmodule Apiary.Artifacts.ChangeDescription do
  # The artifact `change-description` of a work item taken in from a change request: what
  # its change request says, for the work item's runs to read. Qory Apiary alone writes it
  # (`Apiary.Artifacts.push/5`, the actor `:apiary`), at the take in.
  #
  # A version has one file, `change-description.md`: `# ` and the change request's title,
  # then, after an empty line, its text, where it has one. Both are people's text from
  # another system, stored as data: no key or address is looked for in them. The title is
  # one line, so a line break or another control character in it is a space. A file over
  # the type's size limit (`Apiary.Artifacts.Type`) is cut there.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Artifacts, Repo}
  alias Apiary.Artifacts.{Type, Version}
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.WorkItems.WorkItem

  @type_name "change-description"

  @doc """
  store/1 stores the change description of `work_item`, from the change request that it
  was taken in from: `{:ok, version, new}`, or the refusal of `Apiary.Artifacts.push/5`.
  Where the newest version already has the same file, as at a second take in, it stores
  none, `version` is that one and `new` false. It tells no page of a new version: the
  caller does, once its transaction commits (`Apiary.Artifacts.broadcast_pushed/2`).
  """
  @spec store(WorkItem.t()) :: {:ok, Version.t(), boolean} | {:error, term}
  def store(%WorkItem{source_change_request_id: id} = work_item) when is_binary(id) do
    source =
      Repo.one!(
        from c in ChangeRequest,
          where: c.id == ^id and c.organisation_id == ^work_item.organisation_id,
          select_merge: %{body: c.body}
      )

    text = source |> text() |> cut(size_limit())

    case Artifacts.newest(work_item, @type_name) do
      %Version{} = newest ->
        if same?(newest, text), do: {:ok, newest, false}, else: push(work_item, text)

      nil ->
        push(work_item, text)
    end
  end

  defp same?(%Version{files: [%{sha256: digest}]}, text),
    do: digest == Base.encode16(:crypto.hash(:sha256, text), case: :lower)

  defp push(work_item, text) do
    file = %{filename: @type_name <> ".md", content_type: "text/markdown", binary: text}

    with {:ok, version} <-
           Artifacts.push(:apiary, work_item, @type_name, [file], broadcast: false),
         do: {:ok, version, true}
  end

  defp text(%ChangeRequest{title: title, body: nil}), do: heading(title)
  defp text(%ChangeRequest{title: title, body: body}), do: heading(title) <> "\n" <> body

  defp heading(title),
    do: "# #{title |> String.replace(~r/[\p{Cc}\x{2028}\x{2029}]+/u, " ") |> String.trim()}\n"

  # Cut by bytes, on a character boundary.
  defp cut(text, max) when byte_size(text) <= max, do: text

  defp cut(text, max),
    do: text |> binary_part(0, max) |> String.chunk(:valid) |> List.first("")

  defp size_limit,
    do: Enum.find(Type.standard(), &(&1.name == @type_name)).size_limit
end
