defmodule Apiary.Registry.Credential do
  @moduledoc false

  # A run's registry credential, with the `registry` feature, which the documentation
  # leaves out: the `basic` credential the run's gateway sets on its requests to the
  # token route (`ApiaryWeb.RegistryTokenController`). Its user name is the run's public
  # id; its secret is 32 random bytes in unpadded base64url, made when the secrets request
  # seals it for the run's gateway (`Apiary.Runs.SecretsRequest`). The run's row keeps the
  # secret's SHA-256 alone (`runs.registry_credential_sha256`), stored once the seal
  # succeeded, and a second seal for the run replaces it, so only the secret sealed last
  # matches.
  #
  # A run that builds its environment image (`Apiary.Dispatches.DispatchRun.builds?/1`)
  # has a second credential, `registry_build`, the only one whose tokens may push
  # (`Apiary.Registry.RunAccess.rights/2`). Its user name is the run's public id and
  # `.build`, which a public id never has; its secret is made, sealed and stored as the
  # first one's, in `runs.registry_build_credential_sha256`. The user name only says
  # which stored SHA-256 a secret is compared with: each credential is its secret.
  #
  # `verify/2` compares the SHA-256 of the secret given with the stored one in constant
  # time, and compares it with a fixed value of the same length where the run is unknown
  # or has no such credential, so the time taken does not say which. The credential
  # works while the run is live (`live?/1`); a token request of a run that ended fails,
  # whatever the secret.

  import Ecto.Query, only: [from: 2]

  alias Apiary.Repo
  alias Apiary.Runs.{Run, Sender}

  @name "registry"
  @build_name "registry_build"
  @build_suffix ".build"
  @absent :binary.copy(<<0>>, 32)

  @typedoc "Which of a run's registry credentials: the one that pulls, or the build's."
  @type kind :: :registry | :registry_build

  @doc false
  # name/1 is the credential's name in the run configuration's `credentials`.
  @spec name(kind) :: String.t()
  def name(kind \\ :registry)
  def name(:registry), do: @name
  def name(:registry_build), do: @build_name

  @doc false
  # username/2 is the user name of `run`'s credential of `kind` (the moduledoc).
  @spec username(Run.t() | map, kind) :: String.t()
  def username(%{public_id: public_id}, :registry) when is_binary(public_id), do: public_id

  def username(%{public_id: public_id}, :registry_build) when is_binary(public_id),
    do: public_id <> @build_suffix

  @doc false
  # new_secret/0 is a fresh secret, stored nowhere until `store/3`.
  @spec new_secret() :: String.t()
  def new_secret, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @doc false
  # store/3 stores the SHA-256 of `secret` on `run`'s row as its credential of `kind`, in
  # place of any before it. Raises where the row cannot be written.
  @spec store(Run.t(), kind, String.t()) :: :ok
  def store(%Run{id: id}, kind, secret) when is_binary(secret) do
    {1, _} =
      Repo.update_all(from(r in Run, where: r.id == ^id),
        set: [{column(kind), :crypto.hash(:sha256, secret)}]
      )

    :ok
  end

  @doc false
  # verify/2 is the run whose credential has the user name `username` and the secret
  # `secret`, with which of its credentials it is: `{:ok, run, kind}`, or `:error`.
  @spec verify(String.t(), String.t()) :: {:ok, Run.t(), kind} | :error
  def verify(username, secret) when is_binary(username) and is_binary(secret) do
    {public_id, kind} =
      if String.ends_with?(username, @build_suffix),
        do: {String.replace_suffix(username, @build_suffix, ""), :registry_build},
        else: {username, :registry}

    run =
      if byte_size(public_id) <= 64,
        do: Repo.one(from r in Run, where: r.public_id == ^public_id)

    stored =
      case run && Map.fetch!(run, column(kind)) do
        <<_::256>> = hash -> hash
        _none -> @absent
      end

    matched = :crypto.hash_equals(stored, :crypto.hash(:sha256, secret))
    if matched and stored != @absent, do: {:ok, run, kind}, else: :error
  end

  defp column(:registry), do: :registry_credential_sha256
  defp column(:registry_build), do: :registry_build_credential_sha256

  @doc false
  # live?/1 is whether `run`'s credential works: the run is live now
  # (`Apiary.Runs.Sender.live?/2`), pending or running, or lost after its attach and not
  # lost for good, with no exit and no pruned events.
  @spec live?(Run.t()) :: boolean
  def live?(%Run{} = run), do: Sender.live?(run, DateTime.utc_now())
end
