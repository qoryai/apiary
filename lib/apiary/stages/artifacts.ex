defmodule Apiary.Stages.Artifacts do
  # Artifacts is the one place the stage runner (`Apiary.Stages`) reaches a work item's
  # artifacts through: `list/1`, `exists?/3`, `cancelled?/1`, `withdrawn?/1`,
  # `member_types/0`, `newest_counted/1` and `name_order/1` of `Apiary.Artifacts`, and
  # `versions/3`, `newest_of_run/3`, `keep_draft_version/3`, `read_json/1` and
  # `stored_json/1`, which this module adds. Only tests call `push/5` and `push_json/5`, which store a version as a run would.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.Artifacts
  alias Apiary.Artifacts.{Artifact, ArtifactFile, Version}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Repo

  # push/5 stores a new version of the work item's artifact of `type`
  # (`Apiary.Artifacts.push/5`): `{:ok, version}` or a refusal.
  @doc false
  @spec push(term, struct, String.t(), [map], keyword) :: {:ok, map} | {:error, term}
  def push(actor, work_item, type, files, opts),
    do: Artifacts.push(actor, work_item, type, files, opts)

  # push_json/5 stores `document` as the one file of a new version of `type`, named
  # `<type>.json`.
  @doc false
  @spec push_json(term, struct, String.t(), map, keyword) :: {:ok, map} | {:error, term}
  def push_json(actor, work_item, type, document, opts) do
    file = %{
      filename: type <> ".json",
      content_type: "application/json",
      binary: Jason.encode!(document)
    }

    push(actor, work_item, type, [file], opts)
  end

  # list/1 is the work item's artifacts, each with its versions, newest first.
  @doc false
  @spec list(struct) :: [map]
  def list(work_item), do: Artifacts.list(work_item)

  # exists?/3 is the Exists check of an output of `type` made in `stage_id`.
  @doc false
  @spec exists?(struct, String.t(), String.t()) :: boolean
  def exists?(work_item, stage_id, type), do: Artifacts.exists?(work_item, stage_id, type)

  # cancelled?/1 is whether `version` does not count, as a member cancelled the run that
  # wrote it or its push failed (`Apiary.Artifacts.cancelled?/1`).
  @doc false
  @spec cancelled?(map) :: boolean
  def cancelled?(version), do: Artifacts.cancelled?(version)

  # member_types/0 is the types a person writes only as an answer or a review comment
  # (`Apiary.Artifacts.member_types/0`).
  @doc false
  @spec member_types() :: [String.t()]
  def member_types, do: Artifacts.member_types()

  # withdrawn?/1 is whether the newest version of `artifact` is a withdrawal
  # (`Apiary.Artifacts.withdrawn?/1`).
  @doc false
  @spec withdrawn?(map) :: boolean
  def withdrawn?(artifact), do: Artifacts.withdrawn?(artifact)

  # newest_counted/1 is the newest version of `artifact` that no cancelled run wrote
  # (`Apiary.Artifacts.newest_counted/1`).
  @doc false
  @spec newest_counted(map) :: map | nil
  def newest_counted(artifact), do: Artifacts.newest_counted(artifact)

  # name_order/1 is the sort key of an artifact's name (`Apiary.Artifacts.name_order/1`).
  @doc false
  @spec name_order(String.t()) :: {boolean, [String.t() | integer]}
  def name_order(name), do: Artifacts.name_order(name)

  # newest_of_run/3 is the newest version of the artifact of `type` and `name` that the
  # run of the queue `run` pushed, with its files in the order of their names; nil for
  # none.
  @doc false
  @spec newest_of_run(DispatchRun.t(), String.t(), String.t()) :: Version.t() | nil
  def newest_of_run(%DispatchRun{id: run_id, workspace_id: workspace_id}, type, name) do
    Repo.one(
      from v in Version,
        join: a in Artifact,
        on: a.id == v.artifact_id,
        where: v.run_id == ^run_id and a.workspace_id == ^workspace_id,
        where: a.type == ^type and a.name == ^name,
        order_by: [desc: v.number],
        limit: 1,
        preload: [files: ^from(f in ArtifactFile, order_by: f.filename)]
    )
  end

  # keep_draft_version/3 writes `draft_version` on the version `number` of the `verdict`
  # artifact `main` that the run of the queue `run` pushed.
  @doc false
  @spec keep_draft_version(DispatchRun.t(), pos_integer, String.t()) :: :ok
  def keep_draft_version(%DispatchRun{id: run_id, workspace_id: workspace_id}, number, draft)
      when is_integer(number) and is_binary(draft) do
    verdicts =
      from a in Artifact,
        where: a.workspace_id == ^workspace_id and a.type == "verdict" and a.name == "main",
        select: a.id

    {_count, nil} =
      Repo.update_all(
        from(v in Version,
          where: v.run_id == ^run_id and v.number == ^number,
          where: v.artifact_id in subquery(verdicts)
        ),
        set: [draft_version: draft]
      )

    :ok
  end

  # versions/3 is every version of the work item's artifact of `type` and `name`, newest
  # first, each with its files in the order of their names; [] for none.
  @doc false
  @spec versions(struct, String.t(), String.t()) :: [Version.t()]
  def versions(%{id: id, workspace_id: workspace_id}, type, name) do
    Repo.all(
      from v in Version,
        join: a in Artifact,
        on: a.id == v.artifact_id,
        where: a.work_item_id == ^id and a.workspace_id == ^workspace_id,
        where: a.type == ^type and a.name == ^name,
        order_by: [desc: v.number],
        preload: [files: ^from(f in ArtifactFile, order_by: f.filename)]
    )
  end

  # version_of_run/4 is the version `number` of the artifact of `type` and `name`, which
  # the run of the queue `run` pushed, with its files in the order of their names; nil for
  # none.
  @doc false
  @spec version_of_run(DispatchRun.t(), String.t(), String.t(), pos_integer) ::
          Version.t() | nil
  def version_of_run(%DispatchRun{id: run_id, workspace_id: workspace_id}, type, name, number) do
    Repo.one(
      from v in Version,
        join: a in Artifact,
        on: a.id == v.artifact_id,
        where: v.run_id == ^run_id and a.workspace_id == ^workspace_id,
        where: a.type == ^type and a.name == ^name and v.number == ^number,
        preload: [files: ^from(f in ArtifactFile, order_by: f.filename)]
    )
  end

  # read_json/1 is the decoded JSON of a version's first file, nil when it cannot be read
  # or decoded.
  @doc false
  @spec read_json(map) :: map | nil
  def read_json(version) do
    case stored_json(version) do
      {:ok, decoded} -> decoded
      {:error, :store_unavailable} -> nil
    end
  end

  # stored_json/1 is the decoded JSON of a version's first file: `{:ok, map}`; `{:ok, nil}`
  # for a version with no file, or a file that is not a JSON object; and
  # `{:error, :store_unavailable}` when the store cannot open or read the file.
  @doc false
  @spec stored_json(map) :: {:ok, map | nil} | {:error, :store_unavailable}
  def stored_json(%{files: [file | _rest]}) do
    with {:ok, source} <- Artifacts.open_file(file),
         {:ok, text} <- read(source) do
      case Jason.decode(text) do
        {:ok, %{} = decoded} -> {:ok, decoded}
        _other -> {:ok, nil}
      end
    else
      _error -> {:error, :store_unavailable}
    end
  end

  def stored_json(_version), do: {:ok, nil}

  defp read(path) when is_binary(path), do: File.read(path)
  defp read(stream), do: {:ok, stream |> Enum.to_list() |> IO.iodata_to_binary()}
end
