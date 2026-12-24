defmodule Apiary.ModelChoices.ModelsDev do
  # The model list of models.dev, read for the providers of the catalogue
  # (`Apiary.Kinds.Providers`): what the daily job (`Apiary.ModelChoices.ModelListJob`)
  # stores, and what `mix apiary.models.update` writes into the release. Every function
  # returns `{:error, message}` for an input it refuses, and the caller then changes
  # nothing.
  #
  # The download goes to the one fixed URL over HTTPS, with no redirect and no retry, the
  # server's certificate verified against the system's CA certificates and its host name.
  # The connection has 15 seconds to open and each read 30 seconds; the whole download
  # runs in a separate process that is stopped after 60 seconds. A body over 32 MB, like a
  # saved copy over 32 MB, is refused.
  #
  # The input is decoded with Jason alone and must be a JSON object whose mapped providers
  # are each an object with a `models` object. A model is an object whose `id` matches
  # `@id` and whose `name`, the title, matches `@title`; any other entry is left out. A
  # model is offered unless its `status` is `deprecated`, its `tool_call` is false, or an
  # offered model with the same id comes before it in the order of the title.
  # A mapped provider with no offered model, with more wrong entries than offered models,
  # or with more than 1,000 offered models refuses the whole list: an empty or broken list
  # never replaces a good one.
  @moduledoc false

  alias Apiary.ModelChoices.Listed

  @url "https://models.dev/api.json"

  # Each provider of the catalogue, by the name of its description, and the models.dev
  # provider whose ids its API takes. claude-subscription calls Anthropic's API with the
  # same model ids, and openai-subscription calls OpenAI's models by the ids of OpenAI's
  # list; a LiteLLM proxy serves the models set up in that proxy, under names no list has.
  @sources %{
    "anthropic" => "anthropic",
    "claude-subscription" => "anthropic",
    "deepseek" => "deepseek",
    "litellm" => nil,
    "openai" => "openai",
    "openai-subscription" => "openai",
    "openrouter" => "openrouter"
  }

  @max_bytes 32_000_000
  @max_models 1_000

  # A model id, within the form a model choice takes (`Apiary.ModelChoices`), and a title
  # of letters, digits, spaces and a few marks.
  @id ~r/\A[A-Za-z0-9][A-Za-z0-9._:\/@+-]{0,127}\z/
  @title ~r/\A[A-Za-z0-9][A-Za-z0-9 .,:()\/+&'_-]{0,127}\z/

  @id_refused "the id is not 1 to 128 letters, digits and ._:/@+-, from a letter or digit"
  @title_refused "the title is not 1 to 128 letters, digits, spaces and .,:()/+&'_-, " <>
                   "from a letter or digit"

  # A release date, a day or a month, and an effort value, in the form a model choice
  # takes. A model's fields of another form are left out, and the model stays.
  @release_date ~r/\A\d{4}-\d{2}(-\d{2})?\z/
  @effort ~r/\A[a-z][a-z0-9-]{0,31}\z/

  @typedoc """
  The lists of the providers, in the order of their name, each the models of one provider
  by id, and the models not offered, each `{provider, id, reason}`.
  """
  @type lists :: {[{String.t(), Listed.models()}], [{String.t(), term, String.t()}]}

  @doc false
  # download/1 is the lists of the providers named `names` from models.dev as it is now.
  @spec download([String.t()]) :: {:ok, lists} | {:error, String.t()}
  def download(names) do
    with {:ok, body} <- get(), do: read(body, names)
  end

  @doc false
  # file/2 is the lists of the providers named `names` from the saved copy at `path`.
  @spec file(Path.t(), [String.t()]) :: {:ok, lists} | {:error, String.t()}
  def file(path, names) do
    with {:ok, %File.Stat{size: size}} when size <= @max_bytes <- File.stat(path),
         {:ok, body} <- File.read(path) do
      read(body, names)
    else
      {:ok, %File.Stat{size: size}} ->
        {:error, "#{path} has #{size} bytes, over the limit of #{@max_bytes}."}

      {:error, reason} ->
        {:error, "Cannot read #{path}: #{:file.format_error(reason)}."}
    end
  end

  defp read(body, names) do
    case Jason.decode(body) do
      {:ok, %{} = api} ->
        build(api, names)

      {:ok, _other} ->
        {:error, "The models.dev list is not a JSON object."}

      {:error, error} ->
        {:error, "The models.dev list is not JSON: #{Exception.message(error)}"}
    end
  end

  @doc false
  # build/2 is the lists of the providers named `names` from `api`, the decoded models.dev
  # list. A model it does not offer, but whose id and title it takes, is in its provider's
  # models with `offered` false: `Apiary.ModelChoices.ModelList` and the Mix task keep it
  # only where the list has had it.
  @spec build(map, [String.t()]) :: {:ok, lists} | {:error, String.t()}
  def build(api, names) when is_map(api) do
    names
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce_while({[], []}, fn name, {lists, left_out} ->
      case provider(api, name) do
        {:ok, models, refused} ->
          refused = for {id, reason} <- refused, do: {name, id, reason}
          {:cont, {[{name, models} | lists], left_out ++ refused}}

        {:error, message} ->
          {:halt, {:error, message}}
      end
    end)
    |> case do
      {:error, message} -> {:error, message}
      {lists, left_out} -> {:ok, {Enum.reverse(lists), left_out}}
    end
  end

  defp provider(api, name) do
    case Map.fetch(@sources, name) do
      {:ok, nil} -> {:ok, %{}, []}
      {:ok, source} -> models(api, source)
      :error -> {:error, "Add #{name} to @sources in lib/apiary/model_choices/models_dev.ex."}
    end
  end

  defp models(api, source) do
    case api do
      %{^source => %{"models" => models}} when is_map(models) ->
        models |> Map.values() |> Enum.map(&check/1) |> usable(source)

      _other ->
        {:error, "The models.dev list has no models object for #{source}."}
    end
  end

  defp usable(checked, source) do
    wrong = for {:wrong, id, reason} <- checked, do: {id, reason}
    withdrawn = for {:withdrawn, id, model, reason} <- checked, do: {id, model, reason}

    {offered, repeated} =
      Enum.sort(for {:offered, id, model} <- checked, do: {id, model["title"], model})
      |> Enum.reduce({%{}, []}, fn {id, _title, model}, {offered, repeated} ->
        if is_map_key(offered, id),
          do: {offered, [{id, "another model has the same id"} | repeated]},
          else: {Map.put(offered, id, model), repeated}
      end)

    count = map_size(offered)

    cond do
      count == 0 ->
        {:error, "models.dev lists no usable model for #{source}."}

      length(wrong) > count ->
        {:error,
         "models.dev lists #{length(wrong)} wrong entries for #{source}, " <>
           "more than its #{count} usable models."}

      count > @max_models ->
        {:error, "models.dev lists #{count} models for #{source}, over #{@max_models}."}

      true ->
        models = for {id, model, _reason} <- withdrawn, into: %{}, do: {id, model}
        reasons = for {id, _model, reason} <- withdrawn, do: {id, reason}

        {:ok, Map.merge(models, offered),
         Enum.sort_by(
           wrong ++ reasons ++ repeated,
           &inspect(elem(&1, 0), printable_limit: 80, limit: 5)
         )}
    end
  end

  defp check(%{"id" => id, "name" => title} = entry) when is_binary(id) and is_binary(title) do
    cond do
      not Regex.match?(@id, id) ->
        {:wrong, id, @id_refused}

      not Regex.match?(@title, title) ->
        {:wrong, id, @title_refused}

      entry["status"] == "deprecated" ->
        {:withdrawn, id, withdrawn(id, entry), "models.dev marks it deprecated"}

      entry["tool_call"] == false ->
        {:withdrawn, id, withdrawn(id, entry), "it calls no tools"}

      true ->
        {:offered, id, model(id, entry)}
    end
  end

  defp check(%{"id" => id}), do: {:wrong, id, "it has no title string"}
  defp check(_entry), do: {:wrong, nil, "it is not an object with an id"}

  defp withdrawn(id, entry), do: id |> model(entry) |> Map.put("offered", false)

  defp model(id, entry) do
    %{"title" => Listed.title(id, entry["name"])}
    |> put("family", text(entry["family"], Listed.family_format()))
    |> put("release_date", text(entry["release_date"], @release_date))
    |> put("effort", effort(entry["reasoning_options"]))
  end

  defp put(model, _key, nil), do: model
  defp put(model, key, value), do: Map.put(model, key, value)

  defp text(value, format) when is_binary(value),
    do: if(Regex.match?(format, value), do: value)

  defp text(_value, _format), do: nil

  # The effort values of a model's `reasoning_options`, in models.dev's order; nil for none.
  defp effort(options) when is_list(options) do
    values =
      for %{"type" => "effort", "values" => values} when is_list(values) <- options,
          value <- values,
          text(value, @effort),
          uniq: true,
          do: value

    if values != [], do: values
  end

  defp effort(_options), do: nil

  defp get do
    {:ok, _apps} = Application.ensure_all_started(:req)

    options =
      [
        url: @url,
        into: &collect/2,
        redirect: false,
        retry: false,
        raw: true,
        connect_options: [timeout: 15_000, transport_opts: [verify: :verify_peer]],
        receive_timeout: 30_000
      ]
      |> Keyword.merge(Application.get_env(:apiary, __MODULE__, [])[:req_options] || [])

    task = Task.async(fn -> Req.get(options) end)

    case Task.yield(task, 60_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, response} ->
        body(response)

      _stopped ->
        {:error, "The download of #{@url} took more than 60 seconds and was stopped."}
    end
  end

  defp body({:ok, %Req.Response{private: %{too_big: true}}}),
    do: {:error, "The download of #{@url} stopped at the limit of #{@max_bytes} bytes."}

  defp body({:ok, %Req.Response{status: 200} = response}),
    do: {:ok, response |> Req.Response.get_private(:body, []) |> IO.iodata_to_binary()}

  defp body({:ok, %Req.Response{status: status}}),
    do: {:error, "The download of #{@url} returned HTTP #{status}."}

  defp body({:error, exception}),
    do: {:error, "The download of #{@url} failed: #{Exception.message(exception)}"}

  defp collect({:data, data}, {req, resp}) do
    size = Req.Response.get_private(resp, :size, 0) + byte_size(data)

    if size > @max_bytes do
      {:halt, {req, Req.Response.put_private(resp, :too_big, true)}}
    else
      resp =
        resp
        |> Req.Response.put_private(:size, size)
        |> Req.Response.update_private(:body, [data], &[&1, data])

      {:cont, {req, resp}}
    end
  end
end
