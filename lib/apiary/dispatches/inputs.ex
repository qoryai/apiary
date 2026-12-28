defmodule Apiary.Dispatches.Inputs do
  @moduledoc false

  # The input of a step, `inputs` of the run's documents, which Qory forms at the claim
  # (`Apiary.Dispatches.Handover`) and the job reads.
  #
  # - `explore/4`: the explore contract's `inputs.schema.json`, version 1, every member in
  #   the schema's order, and for a run of a stage other than Explore's one more member,
  #   `track`, from the rows Qory keeps and nothing the starter sent:
  #   - `work_item`: its public id, its number and its address (`Apiary.WorkItems.stable_url/1`);
  #   - `run`: the run's `attempt`, counted over the runs of its take in that started: a
  #     run that ended before it started because its image was missing from the registry,
  #     or its build failed while an image still served, and was queued again
  #     (`Apiary.Dispatches.requeue_for_image/1`), does not count,
  #     and neither does a run that continues a paused run
  #     (`Apiary.Dispatches.requeue_for_pause/2`). Each such run raises the take in's
  #     attempt by one in Qory Apiary, so the input gives it less the take in's requeues
  #     and continuations up to the run, from 1, with no maximum;
  #   - `ticket`: the ticket as the work item kept it when it was taken in, its ref, its
  #     address, its title and its collection's title, and as the ticket's row holds it now,
  #     its text, who filed it and when (`Apiary.Sources.Item`). A test work item
  #     (`Apiary.WorkItems.WorkItem.test_changeset/2`) and one taken in from a change
  #     request have no ticket, and their input none;
  #   - `instruction`: the work item's first instruction, empty for none, or for a test
  #     work item the line the person typed, its title; who took it in and when. Who took
  #     it in is named by their account: the local part of its email address
  #     (`Apiary.Accounts.User.short_name/1`), or the fixed words `former member` for an
  #     account deleted. The words are data on the wire, never translated;
  #   - `comments`: the ticket's comments not deleted at their source, oldest first, each
  #     with its author as the source named them, when it was written there and its text;
  #     none for a work item with no ticket.
  #     The names the source gave, who filed the ticket and who wrote each comment, are the
  #     integration contract's `person` names: 1 to 100 characters, which may hold a tab
  #     or a line break but never U+0000. Their columns already hold them to that
  #     (`Apiary.Sources.Item`, `Apiary.Sources.Comment`);
  #   - `comments_omitted`: how many of the oldest were left out to keep the input within
  #     `max_bytes/0`, 768 KiB encoded, 0 for none;
  #   - `destinations`: every live destination of the run's workspace, its id and its
  #     target (`Apiary.Targets.destinations/1`), which the claim gives; never cut. The
  #     contract takes 1 to 250; a save keeps a workspace at 250 at most
  #     (`Apiary.Adapters.Collections`), and a workspace with none gets an empty list,
  #     which the contract's schema refuses. The software domain's set-up has the step
  #     Destinations;
  #   - `target`: the run's target, the documents' `target`, `{collection, address?}`
  #     (`Apiary.Runs.Target.document/1`), left out where the work item has none;
  #   - `domain`: the name of the workspace's domain, the documents' `domain`;
  #   - `track`: the id of the work item's track, for a run of a stage other than
  #     Explore's (`Apiary.Stages.input_track/2`), left out where the work item has none.
  #     Explore's `inputs.schema.json` has no `track`, so a run of Explore's stage has
  #     none. The run cannot write it: a verdict's `track` is only a proposal until a
  #     person approves a gate with it (`Apiary.Stages.track/1`);
  #   - `highlight`: Qory Apiary's highlight colour, the light value of `Apiary.Highlight`,
  #     for every run: a demo film the run records draws its click rings in it.
  #
  #   The answers, the proposal and the review comments are not in the input: the run
  #   reads them as artifacts of the work item (`Apiary.Explore.Questions`,
  #   `Apiary.Explore.ReviewComments`) through the run API.
  #
  #   The claim gives the target and the domain (`Apiary.Dispatches.Handover`), the same
  #   values it writes into the documents, the destinations and the track.
  #
  #   Every time is in UTC to the whole second, and every length is counted in code
  #   points, as the contract counts it. The answer is `{:ok, inputs}`, a
  #   `Jason.OrderedObject`, or `{:error, :ticket_gone}` when the ticket of a work item that
  #   was taken in from one is no longer kept, or `{:error, {:inputs_invalid, input, rule}}`
  #   when a value breaks the contract's rule for it and no input can be formed. `input` and
  #   `rule` are fixed words for the caller's log, never the value: `url` and `format`, an
  #   address that is not the contract's URL; `name`, of who took the work item in, or
  #   `instruction`, and `length` or `character`, a text of a length or with a character the
  #   contract refuses; `inputs` and `size`, an input over `max_bytes/0`.
  #   Nothing is cut or cleaned: a run is never given an input other than the one Qory
  #   keeps.
  #
  # Reads, never writes, and logs nothing: the caller that ends a run for its input logs
  # the input and the rule.

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Repo, WorkItems}
  alias Apiary.Accounts.User
  alias Apiary.Adapters.Wire, as: AdapterWire
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.Target
  alias Apiary.Sources.{Comment, Item}
  alias Apiary.WorkItems.WorkItem

  @version 1
  # The most bytes the input takes, encoded: 768 KiB.
  @max_bytes 786_432
  # The words for a person whose account is deleted, as the input names them.
  @former_member "former member"
  # explore/v1 inputs.schema.json: `$defs/member` name, 1 to 160 characters by the
  # character rule of the integration contract's prose line (`Apiary.Names.refused?/2`).
  @max_name 160
  @max_instruction 4000

  # max_bytes/0 is the most bytes an input takes, encoded.
  @doc false
  @spec max_bytes() :: pos_integer
  def max_bytes, do: @max_bytes

  # former_member/0 is the words the input names a person by whose account is deleted.
  @doc false
  @spec former_member() :: String.t()
  def former_member, do: @former_member

  # explore/4 is the input of the explore run `dispatch_run` of `work_item`, for the run's
  # `target`, nil for none, the name of its workspace's `domain`, its workspace's
  # `destinations` (`Apiary.Targets.destinations/1`), and the optional
  # `track`, nil or left out for none (the moduledoc), within
  # `budget` bytes encoded, `max_bytes/0` at most: the claim gives the budget the
  # documents' limit leaves (`Apiary.Dispatches.Handover`). An input that cannot be
  # within a budget below `max_bytes/0`, with every comment left out, is
  # `{:error, :answer_too_large}`, and within `max_bytes/0`,
  # `{:error, {:inputs_invalid, "inputs", "size"}}`.
  @doc false
  @spec explore(
          WorkItem.t(),
          DispatchRun.t(),
          %{
            required(:domain) => String.t(),
            required(:target) => Apiary.Lingo.Domain.target() | nil,
            required(:destinations) => [%{id: String.t(), target: Jason.OrderedObject.t()}],
            optional(:track) => String.t() | nil
          },
          pos_integer
        ) ::
          {:ok, Jason.OrderedObject.t()}
          | {:error, :ticket_gone | {:inputs_invalid, String.t(), String.t()} | :answer_too_large}
  def explore(
        %WorkItem{} = work_item,
        %DispatchRun{} = dispatch_run,
        %{domain: domain, target: target, destinations: destinations} = run,
        budget \\ @max_bytes
      )
      when is_binary(domain) and (is_nil(target) or is_map(target)) and is_list(destinations) and
             is_integer(budget) and budget > 0 do
    budget = min(budget, @max_bytes)

    with {:ok, item} <- ticket(work_item),
         {:ok, by} <- taken_in_by(work_item),
         :ok <- valid(work_item) do
      comments = Enum.map(comments(item), &comment/1)
      attempt = started(dispatch_run)
      document = &document(work_item, attempt, item, by, run, &1, &2)
      inputs = bounded(document, comments, budget)

      # Every comment left out, the rest is within `max_bytes/0` by the columns' bounds; held
      # all the same, and within a smaller budget only when the rest fits it.
      size = encoded_size(inputs)

      cond do
        size <= budget -> {:ok, inputs}
        size <= @max_bytes -> {:error, :answer_too_large}
        true -> invalid("inputs", "size")
      end
    end
  end

  defp ticket(%WorkItem{test: true, item_id: nil}), do: {:ok, nil}
  defp ticket(%WorkItem{source_change_request_id: id}) when is_binary(id), do: {:ok, nil}
  defp ticket(%WorkItem{item_id: nil}), do: {:error, :ticket_gone}

  defp ticket(%WorkItem{item_id: item_id}) do
    case Repo.get(Item, item_id) do
      nil -> {:error, :ticket_gone}
      item -> {:ok, item}
    end
  end

  # Who took the work item in, by their account.
  defp taken_in_by(%WorkItem{taken_in_by_id: id}) do
    name = person_name(id)
    with :ok <- text("name", name, 1..@max_name, []), do: {:ok, name}
  end

  # person_name/1 is the name the input gives the person whose account is `id`: the local
  # part of its email address, or the fixed words `former member` for an account deleted,
  # or for none.
  @doc false
  @spec person_name(Ecto.UUID.t() | nil) :: String.t()
  def person_name(id) do
    case id && Repo.get(User, id) do
      %User{deleted_at: nil, email: email} when is_binary(email) -> User.short_name(email)
      _deleted -> @former_member
    end
  end

  # What the database does not hold to the contract's rules already. A test work item has
  # no address to check.
  defp valid(%WorkItem{test: test, url: url} = work_item) do
    if test or AdapterWire.url?(url),
      do: text("instruction", instruction(work_item), 0..@max_instruction, lines: :crlf),
      else: invalid("url", "format")
  end

  # Whether the text of `input` has a length in `lengths` and no character that
  # `Apiary.Names.refused?/2` refuses with `opts`.
  defp text(input, text, lengths, opts) do
    cond do
      code_points(text) not in lengths -> invalid(input, "length")
      Apiary.Names.refused?(text, opts) -> invalid(input, "character")
      true -> :ok
    end
  end

  defp invalid(input, rule), do: {:error, {:inputs_invalid, input, rule}}

  # The instruction's text: a test work item's line, or the first instruction.
  defp instruction(%WorkItem{test: true, title: line}), do: line
  defp instruction(%WorkItem{first_instruction: instruction}), do: instruction || ""

  # The length the contract counts: code points, never graphemes.
  defp code_points(text), do: text |> String.codepoints() |> length()

  defp comments(nil), do: []

  defp comments(%Item{id: item_id}) do
    Repo.all(
      from c in Comment,
        where: c.item_id == ^item_id and is_nil(c.deleted_at),
        order_by: [asc: c.source_created_at, asc: c.inserted_at, asc: c.id]
    )
  end

  defp comment(%Comment{} = comment) do
    Jason.OrderedObject.new([
      {"by", person(comment.author_name, comment.author_kind)},
      {"at", time(comment.source_created_at)},
      {"body", comment.body}
    ])
  end

  defp person(name, kind),
    do: Jason.OrderedObject.new([{"name", name}, {"kind", Atom.to_string(kind)}])

  defp document(work_item, attempt, item, by, run, comments, omitted) do
    Jason.OrderedObject.new(
      [
        {"version", @version},
        {"work_item",
         Jason.OrderedObject.new([
           {"id", work_item.public_id},
           {"number", work_item.number},
           {"url", WorkItems.stable_url(work_item)}
         ])},
        {"run", Jason.OrderedObject.new([{"attempt", attempt}])}
      ] ++
        ticket_entry(work_item, item) ++
        [
          {"instruction",
           Jason.OrderedObject.new([
             {"text", instruction(work_item)},
             {"by", Jason.OrderedObject.new([{"name", by}])},
             {"at", time(work_item.taken_in_at)}
           ])},
          {"comments", comments},
          {"comments_omitted", omitted},
          {"destinations", Enum.map(run.destinations, &destination/1)}
        ] ++
        target(run.target) ++
        [{"domain", run.domain}] ++
        track(run[:track]) ++ [{"highlight", Apiary.Highlight.light()}]
    )
  end

  defp track(nil), do: []
  defp track(track) when is_binary(track), do: [{"track", track}]

  # The `attempt` of `dispatch_run` counted over the runs of its take in that started
  # (the moduledoc): less the runs of the take in up to it that an image requeue queued,
  # or that continue a paused run.
  defp started(%DispatchRun{work_item_id: id, take_in: take_in, attempt: attempt}) do
    requeues =
      Repo.aggregate(
        from(r in DispatchRun,
          where: r.work_item_id == ^id and r.take_in == ^take_in,
          where: r.image_requeue or not is_nil(r.continues_id),
          where: r.attempt <= ^attempt
        ),
        :count
      )

    attempt - requeues
  end

  # The ticket, left out for a work item with none.
  defp ticket_entry(_work_item, nil), do: []

  defp ticket_entry(work_item, %Item{} = item) do
    [
      {"ticket",
       Jason.OrderedObject.new([
         {"external_ref", work_item.external_ref},
         {"url", work_item.url},
         {"title", work_item.title},
         {"body", item.body},
         {"filed_by", person(item.filed_by_name, item.filed_by_kind)},
         {"filed_at", time(item.source_created_at)},
         {"collection", work_item.collection_title}
       ])}
    ]
  end

  defp destination(%{id: id, target: target}),
    do: Jason.OrderedObject.new([{"id", id}, {"target", target}])

  defp target(nil), do: []

  defp target(target), do: [{"target", Target.document(target)}]

  # The document with every comment that fits, the newest kept: the fewest oldest left out
  # for the whole to be at most `max` bytes encoded. Each comment's size is counted once;
  # the document is then encoded again to hold the count, which only adds a comment more
  # left out should a digit of `comments_omitted` tip it over.
  defp bounded(document, comments, max) do
    sizes = Enum.map(comments, &encoded_size/1)
    empty = encoded_size(document.([], 0))
    count = length(comments)
    # The comments from the `k`th on, with the commas between them.
    total = Enum.sum(sizes) + max(count - 1, 0)

    omitted =
      sizes
      |> Enum.reduce_while({0, total}, fn size, {k, kept} ->
        if empty + digits(k) - 1 + kept <= max,
          do: {:halt, {k, kept}},
          else: {:cont, {k + 1, kept - size - if(k + 1 < count, do: 1, else: 0)}}
      end)
      |> elem(0)

    fit(document, comments, omitted, max)
  end

  defp fit(document, comments, omitted, max) do
    built = document.(Enum.drop(comments, omitted), omitted)

    if encoded_size(built) <= max or omitted >= length(comments),
      do: built,
      else: fit(document, comments, omitted + 1, max)
  end

  defp encoded_size(term), do: term |> Jason.encode_to_iodata!() |> IO.iodata_length()

  defp digits(n), do: n |> Integer.to_string() |> byte_size()

  defp time(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
