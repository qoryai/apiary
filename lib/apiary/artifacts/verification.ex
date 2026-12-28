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
  # state:, stand_ins:, evidence:, proof:}`, `criterion` the criterion's id as the document
  # has it, such as `ac-4`, `state` `:met`, `:not_met` or `:person`, `stand_ins` the names
  # of the outside systems that a stand-in replaced in every check of a met row, [] for
  # none and for a row that is not met, `evidence` the observed line, nil for none, and
  # `proof` each `%{type:, file:, at:}` of the row, `at` the seconds from
  # the start of the film where it shows the result, nil for none; and `areas`, the names of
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
          stand_ins: if(state == "met", do: names(row["stand_ins"]), else: []),
          evidence: text(row["evidence"]),
          proof:
            for(
              %{"type" => type, "file" => file} = proof <- List.wrap(row["proof"]),
              is_binary(type) and is_binary(file),
              do: %{type: type, file: file, at: moment(proof["at"])}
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

  defp names(names) when is_list(names), do: Enum.filter(names, &is_binary/1)
  defp names(_none), do: []

  defp moment(at) when is_number(at) and at >= 0, do: at
  defp moment(_none), do: nil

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
  # `main`, with each row's proof as the files it names: for each `%{type:, file:, at:}`,
  # the file of that name in the newest counted version of an artifact of that type that a
  # run of the take in `take_in` wrote, at any stage, as `%{kind:, file:, version:, at:}`.
  # Only a version that the run of the verification wrote, or one stored before the
  # verification, counts, so a later version, such as Build's after a return, leaves the
  # proof as verified; and none that a run of another target wrote, as the runs of every
  # target write versions of the same names. For a proof with a moment (`at`), no version
  # stored after the verification counts, whichever run wrote it: the moments are those of
  # the film that was there. `kind` comes from the file's content type, not
  # from its artifact type: `:film` for a video, `:picture` for an image a page shows, and
  # `:file` for any other file. `at` is nil but for a film. A proof whose file is not found
  # is left out.
  @spec with_proof(map, [map], integer | nil, pos_integer) :: map
  def with_proof(verification, artifacts, take_in, number) do
    verified =
      for %{type: "verification", name: "main"} = artifact <- artifacts,
          %{number: ^number} = version <- artifact.versions,
          reduce: nil,
          do: (_found -> version)

    artifacts = artifacts |> Artifacts.of_take_in(take_in) |> only(&verified?(&1, verified))
    before = only(artifacts, &before?(&1, verified))

    rows =
      for row <- verification.rows do
        files = &proof_file(&1, if(&1.at, do: before, else: artifacts))
        %{row | proof: Enum.flat_map(row.proof, files)}
      end

    %{verification | rows: rows}
  end

  defp only(artifacts, counts?) do
    for artifact <- artifacts,
        do: %{artifact | versions: Enum.filter(artifact.versions, counts?)}
  end

  # Whether `version` was written with the verification `verified`, or before it and not in
  # another target.
  defp verified?(_version, nil), do: false
  defp verified?(%{run_id: id}, %{run_id: id}) when id != nil, do: true

  defp verified?(version, verified),
    do: not other_target?(version, verified) and before?(version, verified)

  defp before?(version, verified),
    do: DateTime.compare(version.inserted_at, verified.inserted_at) != :gt

  # Whether the runs of the two versions had each a target, and not the same.
  defp other_target?(%{run: %{target_id: one}}, %{run: %{target_id: other}}),
    do: one != nil and other != nil and one != other

  defp other_target?(_version, _verified), do: false

  defp proof_file(%{type: type, file: name, at: at}, artifacts) do
    found =
      for %{type: ^type} = artifact <- artifacts,
          %{withdrawn: false} = version <- [Artifacts.newest_counted(artifact)],
          file <- version.files,
          file.filename == name,
          kind = proof_kind(file.content_type),
          do: %{kind: kind, file: file, version: version, at: if(kind == :film, do: at)}

    Enum.take(found, 1)
  end

  @doc false
  # film/1 is the one film of a verification with its proof (`with_proof/4`): the file that
  # its proofs with a moment (`at`) name, as `%{file:, version:}`, whatever its artifact
  # type or name; nil where no proof has one. Where they name several, the first.
  @spec film(map) :: %{file: map, version: map} | nil
  def film(%{rows: rows}) do
    Enum.find_value(rows, fn row ->
      Enum.find_value(row.proof, &(&1.at && Map.take(&1, [:file, :version])))
    end)
  end

  @doc false
  # moments/2 is where the film `film` (`film/1`) shows the result of `row`: the seconds of
  # each of its proofs of that film, in the row's order, one for each whole second, as a
  # page shows them.
  @spec moments(map, map | nil) :: [number]
  def moments(row, film) do
    moments = for proof <- row.proof, film?(proof, film), do: proof.at
    Enum.uniq_by(moments, &trunc/1)
  end

  @doc false
  # film?/2 is whether `proof`, of `with_proof/4`, is a moment of the film `film`.
  @spec film?(map, map | nil) :: boolean
  def film?(%{at: at, file: file, version: version}, %{file: of, version: in_version})
      when at != nil,
      do: file.filename == of.filename and version.public_id == in_version.public_id

  def film?(_proof, _film), do: false

  defp proof_kind(type) when type in @videos, do: :film
  defp proof_kind(type) when type in @images, do: :picture
  defp proof_kind(_type), do: :file

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: nil
end
