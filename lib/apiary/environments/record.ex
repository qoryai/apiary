defmodule Apiary.Environments.Record do
  # The environment record of a collection (`Apiary.Adapters.Collection`) for one CPU
  # architecture (`arch`, `amd64` or `arm64`; nil for a run with no machine spec on an
  # instance with no default machine type) in a workspace (`workspace_id`): one per
  # collection, architecture and workspace, with nil one value
  # (`environments_source_collection_id_arch_workspace_id_index`, `NULLS NOT DISTINCT`),
  # whichever node pool built it. The table and its rules are
  # `20261017155000_keep_environments`'s, keyed per architecture since
  # `20261206100000_keep_environments_per_architecture`.
  #
  # `image`, `size`, `commit`, `built_at` and `reported_ref` are the last good build, set
  # together or not at all: the image pinned by its digest, its size in bytes, and the
  # commit and the `environment_ref` the job read; `built_ref` is set with them, the
  # `environment_ref` the run that made the image built. The image serves a
  # run only while `built_ref` is its collection's `environment_ref`
  # (`Apiary.Environments.image_for/3`). `prebuild_image` is set with them too: the
  # prebuild image of the claim that gave that run its build, or none. A claim with a
  # prebuild image is given the image only where the two are equal.
  # `built_target_system` and `built_target_path` are the target that build was built
  # for, the registered run's target when it was recorded, or none. `built_queued_at` is
  # when the run that made the image took the `environment_ref` it built, its run of
  # the queue's `environment_ref_at`, written with the image, or none: a build or a
  # failure of a run that took its ref before it leaves the record as it is
  # (`Apiary.Environments.newer_build?/2`). `environment_image` is the environment image
  # the last good build reported, pinned by its digest, or none. It is read across the
  # workspace: a claim of a build of any collection of the workspace, by any pool, whose
  # environment image name matches it sends the build that image to start from
  # (`Apiary.Registry.RunAccess`); a build that ends because that image is not in the
  # registry clears every environment image of that name on the records of the
  # workspace (`Apiary.Environments.forget_environment_image/3`). `failure_cause`
  # (`failure_causes/0`), `failure_reason` (a starter's release alone has one) and
  # `failed_at` are the last build that failed, which leaves the last good build as it
  # was; a build recorded since clears them. `lost_ref` is the `environment_ref` whose
  # build for the architecture was lost once and is given to the next run, or none: a
  # second loss of that ref ends the runs that wait on it (`Apiary.Dispatches.RunEnd`),
  # and a build recorded since clears it. The record is made when a claim of any
  # pool would first give a run of its collection's target the build for its
  # architecture, before the claim reads the live builds again
  # (`Apiary.Environments.claim_image/4`).
  # A failure cause `released` was written before a run built its environment itself.
  #
  # Left out of the documentation at `/docs` (`@moduledoc false`), as the work items are.
  @moduledoc false
  use Ecto.Schema

  @typedoc "A collection's environment record for one CPU architecture."
  @type t :: %__MODULE__{}

  @failure_causes [:released, :lost, :timed_out, :failed]

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "environments" do
    field :image, :string
    field :size, :integer
    field :commit, :string
    field :built_at, :utc_datetime_usec
    field :reported_ref, :string
    field :built_ref, :string
    field :built_target_system, :string
    field :built_target_path, :string
    field :built_queued_at, :utc_datetime_usec
    field :failure_cause, Ecto.Enum, values: @failure_causes
    field :failure_reason, :string
    field :failed_at, :utc_datetime_usec
    field :lost_ref, :string
    field :arch, :string
    field :environment_image, :string
    field :prebuild_image, :string

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :source_collection, Apiary.Adapters.Collection

    timestamps(type: :utc_datetime_usec)
  end

  # failure_causes/0 is every cause a build is recorded as failed for: the starter's
  # release, the run lost, the run past its time, or the run's exit `failed`.
  @doc false
  @spec failure_causes() :: [atom]
  def failure_causes, do: @failure_causes
end
