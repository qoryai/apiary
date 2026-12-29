defmodule ApiaryWeb.Contract.RunApi.FileAnswer do
  @moduledoc false

  # The answer to a read of an artifact's file, by a run through its gateway
  # (`ApiaryWeb.Contract.RunApi.Controller`) and by a program on the computer of a person
  # who may read the work item (`ApiaryWeb.Contract.MemberWorkItemsController`).
  #
  # The file is sent from the store, with `send_file` or in chunks, and signed over the
  # stored SHA-256 (`ApiaryWeb.Contract.SignedAnswer`, `conn.private[:qory_body_sha256]`),
  # always as a download, and one of a type that a browser could run as
  # `application/octet-stream`.

  import Plug.Conn

  alias Apiary.PublicId
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.Contract.RunApi.Boundary

  # Types a browser could run as a page or a script: served as plain bytes.
  @unsafe_type ~r/html|xml|svg|javascript|ecmascript/i
  @content_type ~r/\A[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]{0,126}\/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]{0,126}(; charset=utf-8)?\z/

  # serve/4 answers with the file `filename` of the version `version_id` (`av_...`) of
  # `work_item`; `:not_found` for another work item's version, and `:unreadable` where the
  # store cannot open the file.
  @spec serve(Plug.Conn.t(), WorkItem.t(), term, term) ::
          Plug.Conn.t() | {:error, :not_found | :unreadable}
  def serve(conn, work_item, version_id, filename) do
    with {:ok, version} <- version(work_item, version_id),
         {:ok, file} <- file_of(version, filename),
         {:ok, source} <- opened(file) do
      conn
      |> put_resp_header("content-disposition", disposition(filename))
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", sandboxed(conn))
      |> put_resp_content_type(served_type(file.content_type), nil)
      |> put_private(:qory_body_sha256, file.sha256)
      |> send_stored(source)
    end
  end

  # The version `version_id` (`av_...`), of the work item and only there: a version of
  # another work item is not found, as an unknown or malformed id is.
  # `Apiary.Artifacts.get_version!/1` checks no work item, so the version's artifact is
  # compared with the work item here.
  defp version(%{id: id}, version_id) do
    with true <- PublicId.valid?("av", version_id),
         %{artifact: %{work_item_id: ^id}} = version <- Boundary.get_version!(version_id) do
      {:ok, version}
    else
      _other -> {:error, :not_found}
    end
  rescue
    Ecto.NoResultsError -> {:error, :not_found}
  end

  # The file of `version` whose filename is exactly `filename`: the name is compared, never
  # used as a path.
  defp file_of(%{files: files}, filename) do
    case Enum.find(files, &(&1.filename === filename)) do
      nil -> {:error, :not_found}
      file -> {:ok, file}
    end
  end

  # The stored copy of a file, a path on disk or a stream of its bytes; one that cannot be
  # opened is not the caller's error.
  defp opened(file) do
    case Boundary.open_file(file) do
      {:ok, path} when is_binary(path) -> {:ok, {:path, path}}
      {:ok, stream} -> {:ok, {:stream, stream}}
      _error -> {:error, :unreadable}
    end
  end

  # Never read into one binary: a path with `send_file`, a stream in chunks.
  defp send_stored(conn, {:path, path}), do: send_file(conn, 200, path)

  defp send_stored(conn, {:stream, stream}) do
    Enum.reduce_while(stream, send_chunked(conn, 200), fn data, conn ->
      case chunk(conn, data) do
        {:ok, conn} -> {:cont, conn}
        {:error, :closed} -> {:halt, conn}
      end
    end)
  end

  # The policy `ApiaryWeb.ContentSecurityPolicy` set for the answer, with the directive
  # `sandbox` added.
  defp sandboxed(conn) do
    case get_resp_header(conn, "content-security-policy") do
      [policy | _rest] -> policy <> "; sandbox"
      [] -> "sandbox"
    end
  end

  defp served_type(type) when is_binary(type) do
    if Regex.match?(@content_type, type) and not Regex.match?(@unsafe_type, type),
      do: String.downcase(type),
      else: "application/octet-stream"
  end

  defp served_type(_type), do: "application/octet-stream"

  # A download under the file's name: an ASCII fallback, and the name itself encoded as
  # RFC 6266 has it.
  defp disposition(filename) do
    fallback = String.replace(filename, ~r/[^A-Za-z0-9._-]/u, "_")
    encoded = URI.encode(filename, &URI.char_unreserved?/1)
    ~s(attachment; filename="#{fallback}"; filename*=UTF-8''#{encoded})
  end
end
