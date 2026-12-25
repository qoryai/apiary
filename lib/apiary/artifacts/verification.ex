defmodule Apiary.Artifacts.Verification do
  # A run's `verification.json` and `acceptance-criteria.json` as Qory Apiary reads them:
  # the parts of the verification, the criteria with their texts, and the files that a
  # row's proof names. The Verify page (`ApiaryWeb.WorkItemLive.VerifyTab`) shows them.
  #
  # Qory Apiary reads the JSON documents as the run wrote them, and parses no Markdown of
  # them.
  @moduledoc false

  alias Apiary.Artifacts

  @states %{"met" => :met, "not_met" => :not_met, "person" => :person}
  @videos Apiary.Artifacts.Format.video_types()
  @images ~w(image/png image/jpeg image/gif image/webp)

  @doc false
  # image_types/0 is the content types of an image a page shows.
  @spec image_types() :: [String.t()]
  def image_types, do: @images

  @doc false
  # verification/1 is the parts of a verification document, a version's `verification.json`
  # decoded (`verification.schema.json`), that Qory Apiary shows: `commit`, the verified
  # version of the target (`target_version`); `rows`, the matrix, each `%{criterion:,
  # state:, evidence:, proof:}`, `criterion` the criterion's id as the document has it,
  # such as `ac-4`, `state` `:met`, `:not_met` or `:person`, `evidence` the observed line,
  # nil for none, and `proof` each `%{type:, file:}` of the row; and `areas`, the names of
  # the sensitive areas the change touches, as written.
  # The push checked the document against the schema; a stored version is not checked
  # again, so a document of an earlier format, with `not_verified` or a row with no
  # `proof`, reads the same way, and the page shows no `not_verified`. A value of another
  # shape, such as the Markdown of a version stored before, is nil.
  @spec verification(term) :: map | nil
  def verification(%{"matrix" => matrix} = document) when is_list(matrix) do
    rows =
      for %{"criterion" => id, "state" => state} = row <- matrix, is_binary(id) do
        %{
          criterion: id,
          state: Map.get(@states, state, state),
          evidence: text(row["evidence"]),
          proof:
            for(
              %{"type" => type, "file" => file} <- List.wrap(row["proof"]),
              is_binary(type) and is_binary(file),
              do: %{type: type, file: file}
            )
        }
      end

    areas =
      for %{"area" => area} <- List.wrap(document["sensitive_areas"]), is_binary(area), do: area

    %{commit: text(document["target_version"]), rows: rows, areas: areas}
  end

  def verification(_document), do: nil

  @doc false
  # criteria/1 is an acceptance criteria document, a version's `acceptance-criteria.json`
  # decoded (`acceptance-criteria.schema.json`), as Qory Apiary shows it: `summary`, and
  # `criteria` in the document's order, each `%{id:, text:, check:, removed:}`, `removed`
  # the reason of a removed criterion, nil for a live one. Nil for a value of another
  # shape.
  @spec criteria(term) :: map | nil
  def criteria(%{"criteria" => criteria} = document) when is_list(criteria) do
    shown =
      for %{"id" => id, "text" => words} = criterion <- criteria,
          is_binary(id) and is_binary(words) do
        %{
          id: id,
          text: words,
          check: text(criterion["check"]),
          removed: removed(criterion["removed"])
        }
      end

    %{summary: text(document["summary"]), criteria: shown}
  end

  def criteria(_document), do: nil

  defp removed(%{"reason" => reason}) when is_binary(reason), do: reason
  defp removed(_removed), do: nil

  @doc false
  # criterion_text/2 is the text of the criterion `id` in `criteria` (`criteria/1`), the
  # first with that id; nil for none.
  @spec criterion_text(map | nil, String.t()) :: String.t() | nil
  def criterion_text(%{criteria: criteria}, id) do
    Enum.find_value(criteria, fn criterion -> criterion.id == id && criterion.text end)
  end

  def criterion_text(_criteria, _id), do: nil

  @doc false
  # with_proof/4 is `verification` (`verification/1`), version `number` of the verification
  # `main`, with each row's proof as the files it names: for each `%{type:, file:}`, the
  # file of that name in the newest counted version of an artifact of that type that a run
  # of the take in `take_in` wrote, at any stage, as `%{kind:, file:, version:}`. Only a
  # version that the run of the verification wrote, or one stored before the
  # verification, counts, so a later version, such as Build's after a return, leaves the
  # proof as verified. `kind` comes from the file's content type, not from its artifact
  # type: `:film` for a video, `:picture` for an image a page shows, and `:file` for any
  # other file. A proof whose file is not found is left out.
  @spec with_proof(map, [map], integer | nil, pos_integer) :: map
  def with_proof(verification, artifacts, take_in, number) do
    verified =
      for %{type: "verification", name: "main"} = artifact <- artifacts,
          %{number: ^number} = version <- artifact.versions,
          reduce: nil,
          do: (_found -> version)

    artifacts =
      for artifact <- Artifacts.of_take_in(artifacts, take_in),
          do: %{artifact | versions: Enum.filter(artifact.versions, &verified?(&1, verified))}

    rows =
      for row <- verification.rows,
          do: %{row | proof: Enum.flat_map(row.proof, &proof_file(&1, artifacts))}

    %{verification | rows: rows}
  end

  # Whether `version` was written with the verification `verified` or before it.
  defp verified?(_version, nil), do: false
  defp verified?(%{run_id: id}, %{run_id: id}) when id != nil, do: true

  defp verified?(version, verified),
    do: DateTime.compare(version.inserted_at, verified.inserted_at) != :gt

  defp proof_file(%{type: type, file: name}, artifacts) do
    found =
      for %{type: ^type} = artifact <- artifacts,
          %{withdrawn: false} = version <- [Artifacts.newest_counted(artifact)],
          file <- version.files,
          file.filename == name,
          do: %{kind: proof_kind(file.content_type), file: file, version: version}

    Enum.take(found, 1)
  end

  defp proof_kind(type) when type in @videos, do: :film
  defp proof_kind(type) when type in @images, do: :picture
  defp proof_kind(_type), do: :file

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: nil
end
