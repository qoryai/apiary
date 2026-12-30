defmodule Apiary.DiagnosticsSchema do
  @moduledoc """
  The run diagnostics contract's schemas (`priv/contract/diagnostics/v1/`): the document,
  the page of a run's earlier events, the run list and its refusal, the variable list, a variable's set and unset and their
  refusal, each built for validation, with the integration and provisioner definitions it
  refers to, vendored under `test/fixtures/contract/`. The document refers to Forager's
  definitions too, through the member contract, from Forager's contract directory
  (`Apiary.ContractFixtures.contract_dir/0`), so a test that builds `root/0` is tagged
  `:contract`. Nothing is fetched. Test support.
  """

  @behaviour JSV.Resolver

  @base "https://qory.dev/contracts/"
  @roots [
    Path.expand("../../priv/contract", __DIR__),
    Path.expand("../fixtures/contract", __DIR__)
  ]

  @doc "The contract's fixtures, under `test/fixtures/contract/diagnostics/v1/`."
  def fixtures_dir, do: Path.expand("../fixtures/contract/diagnostics/v1", __DIR__)

  @doc "The validator of a document."
  def root, do: build("diagnostics.schema.json")

  @doc """
  The validator of a page of a run's events, the `200` answer to
  `GET /v1/runs/<run id>/diagnostics?events_before=<sequence>`.
  """
  def events, do: build("events.schema.json")

  @doc "The validator of the run list, the `200` answer to `GET /v1/runs`."
  def runs, do: build("runs.schema.json")

  @doc "The validator of a refusal of `GET /v1/runs`, and of an `events_before`."
  def runs_refusal, do: build("runs-refusal.schema.json")

  @doc "The validator of the variable list, the `200` answer to `GET /v1/variables`."
  def variables, do: build("variables.schema.json")

  @doc "The validator of a refusal of `GET /v1/variables` and of a variable's set and unset."
  def variables_refusal, do: build("variables-refusal.schema.json")

  @doc "The validator of the body of a variable's set, `POST /v1/variables/<name>`."
  def variable_set, do: build("variable-set.schema.json")

  @doc "The validator of the body of a variable's unset, `POST /v1/variables/<name>/unset`."
  def variable_unset, do: build("variable-unset.schema.json")

  defp build(file) do
    JSV.build!(%{"$ref" => @base <> "diagnostics/v1/" <> file},
      resolver: {__MODULE__, @roots ++ forager()},
      formats: true
    )
  end

  # The directory of Forager's contracts, when its contract directory is there.
  defp forager do
    case Apiary.ContractFixtures.contract_dir() do
      nil -> []
      dir -> [Path.expand("../..", dir)]
    end
  end

  @doc "`:ok`, or `{:error, error}` with what the schema refuses in `document`, decoded."
  def validate(root, document) do
    case JSV.validate(document, root) do
      {:ok, _document} -> :ok
      {:error, error} -> {:error, JSV.normalize_error(error)}
    end
  end

  @impl JSV.Resolver
  def resolve(@base <> path, roots) do
    Enum.find_value(roots, {:error, {:not_vendored, path}}, fn root ->
      file = Path.expand(path, root)

      with true <- String.starts_with?(file, root <> "/"),
           {:ok, body} <- File.read(file),
           {:ok, schema} <- Jason.decode(body) do
        {:ok, schema}
      else
        _ -> nil
      end
    end)
  end

  def resolve(url, _roots), do: {:error, {:not_vendored, url}}
end
