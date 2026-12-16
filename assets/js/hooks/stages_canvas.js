// The Stages canvas (ApiaryWeb.StagesLive.Canvas), registered as the component's
// colocated hook, on Workspace settings › Workflows, Instance settings › Workspace types
// and a workspace type's page. The page owns the process document: this hook only draws
// the view the page sends (data-view on mount, then "stages:view" events; on a work
// item's Executions tab, which has data-follow, each new data-view, also after a
// reconnect) and sends back a selection ("select"), an order of stages ("reorder"), a
// move by the arrow keys ("move") and a new stage at a place ("add_stage"); on Workspace
// settings › Workflows also a process's lane ("select_process"), an order of the lanes
// ("reorder_processes"), a move of a lane by the arrow keys ("move_process") and Add
// process ("add_process"). The inspector beside the canvas edits the selected stage, or
// the selected process.
//
// React and React Flow are vendored (assets/vendor/flow) and built as their own bundle,
// assets/js/canvas.js, fetched on the first mount of this hook and by no other page. If
// the bundle does not load, the hook shows the page's line in the box.
//
// Names and lines reach React as text props only; nothing here writes markup.

// The stages lie in a column, top to bottom, each card centred on the column's middle, at
// x CARD_WIDTH / 2. A card is CARD_WIDTH wide, or wider with two or three lanes where the
// canvas has room (app.css); React Flow measures it. A card is as tall as its lines, and
// until React Flow measures it, its height is estimated. Where the person may edit, a gap
// with a "+" sits before the first card and after the last.
export const CARD_WIDTH = 360
// The gap between two cards, in the canvas's units: wider where it has a "+".
export const GAP = {edit: 72, view: 56}
// The "+" button's size.
export const ADD_SIZE = 28

// The canvas draws the cards at zoom 1, so their text matches the page's; a pinch or the
// zoom buttons change it within these bounds. Above the column is a margin, where the
// zoom, Focus and Full screen buttons sit, and below it a smaller one. A card wider than
// the canvas keeps SIDE px of air at each edge.
export const ZOOM = {start: 1, min: 0.75, max: 1.5}
export const MARGIN_TOP = 56
export const MARGIN_BOTTOM = 24
export const SIDE = 16

// A card's lines, in px: the padding and border, the name, and each line under it with
// the gap before it: the description, if any, the lanes, the gate and the alerts. Only
// for the height of a card React Flow has not measured yet, with its lanes one under
// another.
const CARD_FRAME = 34
const NAME_LINE = 26
const LINE = 24
const CONDITION_LINE = 20
const CONDITION_GAP = 2
const ROW_GAP = 8
// A workflow's box (border, padding and a 22 px line), the line of its return, the arrow
// between two steps, a loop's frame (border, padding, its label and the gap under it),
// a lane's frame (border, padding and its heading), and the gap between two lanes.
const STEP = 32
const RETURN_LINE = 20
const ARROW = 18
const LOOP_FRAME = 38
const LANE_FRAME = 44
const LANE_GAP = 8
// A description is at most DESCRIPTION_LINES lines of DESCRIPTION_LINE px, about
// DESCRIPTION_CHARS characters each.
const DESCRIPTION_LINE = 20
const DESCRIPTION_LINES = 3
const DESCRIPTION_CHARS = 44
// A workflow's state line on the Executions tab: the gap above it and its badge.
const STATE_LINE = 24

// The lines a description takes on a card, at most DESCRIPTION_LINES: each line of the
// text, between its line breaks, wraps at about DESCRIPTION_CHARS characters.
export const descriptionLines = text =>
  Math.min(
    DESCRIPTION_LINES,
    text.split("\n").reduce((lines, part) => lines + Math.max(1, Math.ceil(part.length / DESCRIPTION_CHARS)), 0),
  )

// The estimated height of the steps `sequence`, with an arrow between each two.
const stepsHeight = sequence =>
  sequence.reduce(
    (sum, item, i) =>
      sum +
      (i > 0 ? ARROW : 0) +
      ("loop" in item
        ? LOOP_FRAME +
          item.workflows.length * STEP +
          Math.max(0, item.workflows.length - 1) * ARROW +
          (item.returns || []).filter(Boolean).length * RETURN_LINE
        : STEP + (item.returns ? RETURN_LINE : 0)),
    0,
  )

// The estimated height of a card's lanes: "No workflow" where none has a workflow, the
// steps alone in a lane with no heading, else each lane one under another.
const lanesHeight = lanes => {
  if (lanes.every(lane => lane.sequence.length === 0)) return LINE
  if (lanes.length === 1 && !lanes[0].tracks) return stepsHeight(lanes[0].sequence)
  return lanes.reduce(
    (sum, lane, i) =>
      sum + (i > 0 ? LANE_GAP : 0) + LANE_FRAME + (lane.sequence.length ? stepsHeight(lane.sequence) : LINE - 2),
    0,
  )
}

// The estimated height of a card with `data` (layout's card data). A line under the gate
// line adds CONDITION_GAP and CONDITION_LINE.
export const estimateHeight = data => {
  const under = line => (line ? CONDITION_GAP + CONDITION_LINE : 0)
  const description = data?.description ? [descriptionLines(data.description) * DESCRIPTION_LINE] : []
  const condition = data?.condition ? [CONDITION_LINE] : []
  const handsOver = data?.hands_over ? [CONDITION_LINE] : []
  const started = data?.run?.line ? [CONDITION_LINE] : []
  const rows = [
    ...started,
    ...condition,
    ...handsOver,
    ...description,
    lanesHeight(data?.lanes || []),
    LINE + under(data?.offers),
    ...(data?.alerts || []).map(() => LINE),
  ]
  return CARD_FRAME + NAME_LINE + statesHeight(data) + rows.reduce((sum, row) => sum + ROW_GAP + row, 0)
}

// The estimated height of the state lines of a card's workflows, 0 with no states. A
// workflow's state is set by its place (`key`, a loop's `keys`), else by its name.
const statesHeight = data => {
  if (!data?.states) return 0
  const keys = (data.lanes || []).flatMap(item =>
    item.sequence.flatMap(step =>
      "loop" in step ? (step.keys ?? step.workflows) : [step.key ?? step.workflow],
    ),
  )
  return keys.filter(key => Object.hasOwn(data.states, key)).length * STATE_LINE
}

const gapOf = editable => (editable ? GAP.edit : GAP.view)

// The column for cards of `heights` (in order): each card's top, and the column's length,
// with the gap before the first card and after the last where the person may edit.
export const column = (heights, editable) => {
  const gap = gapOf(editable)
  const lead = editable ? gap : 0
  const tops = []
  let y = lead
  heights.forEach((height, index) => {
    if (index > 0) y += gap
    tops.push(y)
    y += height
  })
  return {tops, length: heights.length === 0 ? 0 : y + lead}
}

// The canvas's height outside a filling box: the whole column at `zoom`, with the margins.
export const paneHeight = (length, zoom) => Math.ceil(length * zoom) + MARGIN_TOP + MARGIN_BOTTOM

const clamp = (value, low, high) => Math.min(high, Math.max(low, value))

// The viewport for `viewport` ({x, y, zoom}) in a canvas of `size` ({width, height}) px
// showing a column `length` units long whose widest card is `span` units wide. The
// column is centred when that card fits the width, and otherwise that card is kept within
// SIDE px of each edge. The column starts at the top margin when it fits the height, and
// otherwise scrolls between its top at the top margin and its end at the bottom margin.
export const fitViewport = ({x, y, zoom}, {width, height}, length, span = CARD_WIDTH) => {
  const card = span * zoom
  // The widest card's left edge, in the canvas's units.
  const left = (CARD_WIDTH - span) / 2
  const nextX =
    card + 2 * SIDE <= width
      ? (width - CARD_WIDTH * zoom) / 2
      : clamp(x + left * zoom, width - card - SIDE, SIDE) - left * zoom
  const end = height - MARGIN_BOTTOM - length * zoom
  const nextY = end >= MARGIN_TOP ? MARGIN_TOP : clamp(y, end, MARGIN_TOP)
  return {x: nextX, y: nextY, zoom}
}

// React Flow's translateExtent for the same canvas at `zoom`: the area, in the canvas's
// units, that a pan or the wheel keeps the view inside, so they stop where fitViewport
// does.
export const panExtent = ({width, height}, length, zoom, span = CARD_WIDTH) => {
  const fits = span * zoom + 2 * SIDE <= width
  const edge = (CARD_WIDTH - span) / 2
  const left = fits ? CARD_WIDTH / 2 - width / (2 * zoom) : edge - SIDE / zoom
  const right = fits ? CARD_WIDTH / 2 + width / (2 * zoom) : edge + span + SIDE / zoom
  const top = -MARGIN_TOP / zoom
  const bottom = Math.max(length + MARGIN_BOTTOM / zoom, (height - MARGIN_TOP) / zoom)
  return [
    [left, top],
    [right, bottom],
  ]
}

// The viewport's y that shows the node from `start` to `end` (in the canvas's units)
// whole, between the margins, moving the column as little as it can.
export const revealY = (start, end, viewport, size, length, span = CARD_WIDTH) => {
  const {y, zoom} = viewport
  let next = y
  if (start * zoom + y < MARGIN_TOP) next = MARGIN_TOP - start * zoom
  else if (end * zoom + y > size.height - MARGIN_BOTTOM) next = size.height - MARGIN_BOTTOM - end * zoom
  return fitViewport({...viewport, y: next}, size, length, span).y
}

const text = value => String(value ?? "")

// One step of a lane: a workflow, with the line of its return if it has one, or a loop
// with its label and workflows, and `returns`, the line of the return of each workflow,
// null for a workflow with none, where one of them has a return. A workflow's `name`, and
// a loop's `names`, one for each workflow, are what the card shows in place of the id. On
// the Executions tab a step also has its place in the stage's sequence: `key`, and a
// loop's `keys`, one for each workflow.
const step = item => {
  if (item && typeof item === "object" && "loop" in item) {
    const round = item.round ? {round: text(item.round)} : {}
    const workflows = (item.workflows || []).map(text)
    const keys =
      Array.isArray(item.keys) && item.keys.length === workflows.length ? {keys: item.keys.map(text)} : {}
    const lines =
      Array.isArray(item.returns) && item.returns.length === workflows.length
        ? item.returns.map(line => (typeof line === "string" && line !== "" ? line : null))
        : []
    const returns = lines.some(Boolean) ? {returns: lines} : {}
    const names =
      Array.isArray(item.names) && item.names.length === workflows.length ? {names: item.names.map(text)} : {}
    return {loop: text(item.loop), workflows, ...names, ...returns, ...round, ...keys}
  }
  const returns = item?.returns ? {returns: text(item.returns)} : {}
  const key = item?.key != null ? {key: text(item.key)} : {}
  const name = item?.name ? {name: text(item.name)} : {}
  return {workflow: text(item?.workflow), ...name, ...returns, ...key}
}

// A lane: its tracks' names, "" for a lane with no heading, and its steps.
const lane = item => ({
  tracks: text(item?.tracks),
  sequence: (Array.isArray(item?.sequence) ? item.sequence : []).map(step),
})

// Each workflow's mark, by name: whether the harness lists it, and its label as text.
// None for a page with no list of the harness's workflows.
const marks = value =>
  value && typeof value === "object" && !Array.isArray(value)
    ? Object.fromEntries(
        Object.entries(value).map(([name, mark]) => [
          text(name),
          {listed: mark?.listed === true, label: text(mark?.label)},
        ]),
      )
    : {}

// On a work item's Executions tab: a stage's place ({place, word}, and `line`, why the work
// started at it, where it did), and each workflow's
// state by its place in the sequence ({state, word, current, runs}), each run with its
// label, the path of its place on the run page ("" for none) and its state. None
// elsewhere.
const stageRun = value =>
  value && typeof value === "object"
    ? {place: text(value.place), word: text(value.word), ...(value.line ? {line: text(value.line)} : {})}
    : null

const runs = value =>
  (Array.isArray(value) ? value : []).map(run => ({
    label: text(run?.label),
    path: text(run?.path),
    state: text(run?.state),
    word: text(run?.word),
  }))

const state = value => ({
  state: text(value?.state),
  word: text(value?.word),
  current: value?.current === true,
  runs: runs(value?.runs),
})

const states = value =>
  value && typeof value === "object" && !Array.isArray(value)
    ? Object.fromEntries(Object.entries(value).map(([name, item]) => [text(name), state(item)]))
    : null

// The nodes and edges React Flow draws for `view`, and the column's length: the stages in
// a column, top to bottom, each joined to the next by an arrow; where the person may edit,
// a "+" node before the first card, in each gap and after the last card, which adds a
// stage at that place. `heights` maps a stage id to the node's measured height; a node
// with none has its estimated height. The nodes are in the column's order, a "+" between
// the cards it sits between, so Tab reaches them in that order. A view with `processes`
// is drawn as lanes (`laneLayout`).
export const layout = (view, heights = {}) =>
  Array.isArray(view?.processes) && view.processes.length > 0
    ? laneLayout(view, heights)
    : columnLayout(view, heights)

const columnLayout = (view, heights) => {
  const stages = Array.isArray(view?.stages) ? view.stages : []
  const editable = view?.editable === true
  const data = stages.map(stage => ({
    name: text(stage.name),
    description: text(stage.description),
    condition: text(stage.condition),
    hands_over: text(stage.hands_over),
    offers: text(stage.offers),
    lanes: (Array.isArray(stage.lanes) ? stage.lanes : []).map(lane),
    gate: text(stage.gate),
    alerts: (stage.alerts || []).map(text),
    marks: marks(stage.marks),
    run: stageRun(stage.run),
    states: states(stage.states),
  }))
  const sizes = stages.map((stage, index) => heights[String(stage.id)] || estimateHeight(data[index]))
  const {tops, length} = column(sizes, editable)
  const gap = gapOf(editable)
  const cards = stages.map((stage, index) => ({
    id: String(stage.id),
    type: "stage",
    // Centred on the column's middle, whatever its width.
    position: {x: CARD_WIDTH / 2, y: tops[index]},
    origin: [0.5, 0],
    selected: stage.id === view.selected,
    // A card of a canvas whose cards open nothing is not selected by a click, and Tab
    // passes it by (no tabindex). It stays a labelled group, with the canvas's card
    // description, so a screen reader still reads each stage.
    selectable: view?.selectable !== false,
    focusable: view?.selectable !== false,
    ariaRole: "group",
    draggable: editable,
    // A ring on keyboard focus: React Flow's stylesheet draws none for a custom node.
    className:
      "rounded-box focus-visible:!outline-2 focus-visible:!outline-offset-2 focus-visible:!outline-primary",
    ariaLabel: text(stage.label || stage.name),
    // A card with states is not selected and not dragged, so React Flow sets its pointer
    // events to none; the style sets them to all, so a click reaches a workflow's runs.
    ...(data[index].states ? {style: {pointerEvents: "all"}} : {}),
    data: data[index],
  }))
  // A "+" at place `at`: in the middle of the gap before the card there, or of the gap
  // after the last. Its node is neither dragged nor selected, so React Flow sets its
  // pointer events to none; the style sets them to all, so a click reaches the button.
  const add = at => ({
    id: `add:${at}`,
    type: "add",
    position: {
      x: (CARD_WIDTH - ADD_SIZE) / 2,
      y: (at < cards.length ? tops[at] - gap / 2 : length - gap / 2) - ADD_SIZE / 2,
    },
    draggable: false,
    selectable: false,
    focusable: false,
    style: {pointerEvents: "all"},
    data: {at, label: text(at === 0 ? view.first : stages[at - 1].add)},
  })
  const nodes =
    editable && cards.length > 0
      ? [...cards.flatMap((card, index) => [add(index), card]), add(cards.length)]
      : cards
  const edges = cards.slice(1).map((card, index) => ({
    id: `${cards[index].id}->${card.id}`,
    source: cards[index].id,
    target: card.id,
    type: "straight",
    focusable: false,
    selectable: false,
  }))
  return {nodes, edges, length}
}

// Whether a node is a stage card, not a "+".
export const isStage = node => node?.type === "stage"

// withColumn is `nodes` while the take-in process's lane `lane` is dragged: the column's
// cards and their "+" (every node of `base`, the layout, but the lanes and Add process)
// moved by the lane's offset from its place in `base`, so they go with their frame.
// Any other lane leaves `nodes` as they are.
export const withColumn = (nodes, base, lane) => {
  const from = base.find(node => node.id === lane.id)
  if (!from || lane.data?.column !== true) return nodes
  const dx = lane.position.x - from.position.x
  const dy = lane.position.y - from.position.y
  const at = new Map(base.map(node => [node.id, node.position]))
  return nodes.map(node =>
    isLane(node) || node.type === "addProcess" || !at.has(node.id)
      ? node
      : {...node, position: {x: at.get(node.id).x + dx, y: at.get(node.id).y + dy}},
  )
}

// Whether a node is a process's lane.
export const isLane = node => node?.type === "lane"

// The lanes of a `qory.process/v2` document, top to bottom in rank order, each centred
// on the column's middle, LANE_SPACE apart. A lane's head: its padding, its name's line
// and each start's line. A lane with `column` frames a column of stage cards
// (`columnLayout`), drawn behind them: the take-in process's lane frames the view's
// `stages`, and on the Executions tab each process the work item was in has such a lane,
// with its own `stages`. Any other lane holds its steps, and until
// React Flow measures it, its height is estimated. Add process sits under the last lane
// where the view has its words. `process_mode`: "edit" lanes have a grip to drag them and
// open on a click, "read" lanes do neither; the take-in process's lane never opens, its
// cards do.
export const LANE_WIDTH = CARD_WIDTH + 48
export const LANE_SPACE = 32
const LANE_PAD = 20
const LANE_TITLE = 26
const LANE_START = 24
const LANE_STEP = 8 + 38
const ADD_PROCESS = 32

const laneHead = data => LANE_PAD + LANE_TITLE + data.starts.length * LANE_START + 8

// The estimated height of a lane other than the take-in process's.
export const estimateLane = data => laneHead(data) + data.steps.length * LANE_STEP + LANE_PAD

const laneData = (item, mode, alone) => ({
  id: text(item?.id),
  number: text(item?.number),
  name: text(item?.name),
  starts: (Array.isArray(item?.starts) ? item.starts : []).map(start => ({
    text: text(start?.text),
    code: start?.code === true,
  })),
  steps: (Array.isArray(item?.steps) ? item.steps : []).map(text),
  column: item?.column === true,
  selected: item?.selected === true,
  grip: mode === "edit" && !alone,
  open: item?.column !== true && mode === "edit",
})

const laneLayout = (view, heights) => {
  const mode = view?.process_mode
  const nodes = []
  const edges = []
  let y = 0
  for (const item of view.processes) {
    const data = laneData(item, mode, view.processes.length === 1)
    const id = `lane:${data.id}`
    const base = {
      id,
      type: "lane",
      position: {x: CARD_WIDTH / 2, y},
      origin: [0.5, 0],
      draggable: data.grip,
      dragHandle: ".q-lane-grip",
      selectable: false,
      focusable: false,
    }
    if (data.column) {
      const inner = columnLayout(Array.isArray(item.stages) ? {...view, stages: item.stages} : view, heights)
      const head = laneHead(data)
      const height = head + inner.length + LANE_PAD
      for (const node of inner.nodes) nodes.push({...node, position: {...node.position, y: node.position.y + y + head}})
      edges.push(...inner.edges)
      // Behind the cards; the grip alone takes the pointer.
      nodes.unshift({...base, zIndex: -1, style: {width: LANE_WIDTH, height, pointerEvents: "none"}, data: {...data, height}})
      y += height + LANE_SPACE
    } else {
      nodes.push({...base, style: {width: LANE_WIDTH, pointerEvents: "all"}, data})
      y += (heights[id] || estimateLane(data)) + LANE_SPACE
    }
  }
  if (view.add_process) {
    nodes.push({
      id: "add-process",
      type: "addProcess",
      position: {x: CARD_WIDTH / 2, y},
      origin: [0.5, 0],
      draggable: false,
      selectable: false,
      focusable: false,
      style: {pointerEvents: "all"},
      data: {label: text(view.add_process)},
    })
    y += ADD_PROCESS
  } else {
    y -= LANE_SPACE
  }
  return {nodes, edges, length: y}
}

// The stage ids after the card `id` is dropped with the pointer at `y`, in the canvas's
// units, on a column whose cards start at `tops` (in the order `ids`) with `gap` between
// them: the card takes the place of the slot under the pointer, the first or the last
// one beyond either end. A slot reaches from the middle of the gap before its card to
// the middle of the gap after it.
export const orderByDrop = (ids, id, y, tops, gap) => {
  if (!Number.isFinite(y)) return ids
  const rest = ids.filter(other => other !== id)
  if (rest.length === ids.length) return ids
  const at = tops.slice(1).filter(top => y >= top - gap / 2).length
  return [...rest.slice(0, at), id, ...rest.slice(at)]
}

// Where a card was dropped, in the canvas's units: the pointer's y, from a mouse event or
// the touch that ended (`changedTouches`), through `toFlow` (React Flow's
// screenToFlowPosition); the dropped card's middle when the event has no point.
export const dropY = (event, node, toFlow) => {
  const point = event?.changedTouches?.[0] ?? event
  if (Number.isFinite(point?.clientX) && Number.isFinite(point?.clientY)) {
    const {y} = toFlow({x: point.clientX, y: point.clientY})
    if (Number.isFinite(y)) return y
  }
  return node.position.y + (node.measured?.height ?? estimateHeight(node.data)) / 2
}

// The arrow key's move of a card: one place earlier ("-1") or later ("1"), or nil.
export const keyMove = key => ({ArrowUp: "-1", ArrowDown: "1"})[key] ?? null

// Whether two orders differ.
export const sameOrder = (a, b) => a.length === b.length && a.every((id, i) => id === b[i])

let library = null

const load = (script, stylesheet) => {
  if (window.QoryStagesCanvas) return Promise.resolve(window.QoryStagesCanvas)
  if (library) return library
  library = new Promise((resolve, reject) => {
    const link = document.createElement("link")
    link.rel = "stylesheet"
    link.href = stylesheet
    document.head.appendChild(link)
    const tag = document.createElement("script")
    tag.src = script
    tag.onload = () =>
      window.QoryStagesCanvas ? resolve(window.QoryStagesCanvas) : reject(new Error("canvas bundle"))
    tag.onerror = () => {
      library = null
      tag.remove()
      reject(new Error("canvas bundle"))
    }
    document.head.appendChild(tag)
  })
  return library
}

const parse = text => {
  try {
    return JSON.parse(text || "{}")
  } catch (_err) {
    return {}
  }
}

// On a canvas with data-follow, the view in data-view when the page sent a new one: the
// hook draws it. A canvas without data-follow takes its views from "stages:view" alone.
export const follow = hook => {
  const {view: text} = hook.el.dataset
  if (!("follow" in hook.el.dataset) || text === hook.text) return
  hook.text = text
  hook.view = parse(text)
  if (hook.canvas) hook.canvas.update(hook.view)
}

export const StagesCanvas = {
  mounted() {
    this.text = this.el.dataset.view
    this.view = parse(this.text)
    this.words = parse(this.el.dataset.words)
    this.handleEvent("stages:view", view => {
      this.view = view
      if (this.canvas) this.canvas.update(view)
    })
    load(this.el.dataset.script, this.el.dataset.stylesheet)
      .then(lib => {
        if (this.gone) return
        this.canvas = lib.mount(this.el.querySelector("[data-canvas]"), {
          view: this.view,
          words: this.words,
          push: (event, payload) => this.pushEvent(event, payload),
        })
      })
      .catch(() => {
        const note = this.el.querySelector("[data-canvas-failed]")
        if (note) note.hidden = false
      })
  },
  updated() {
    follow(this)
  },
  destroyed() {
    this.gone = true
    if (this.canvas) this.canvas.destroy()
  },
}
