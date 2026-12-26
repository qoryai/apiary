// The number fields of a draft (`data-draft-number`) and the draft's buttons, such as Save
// (`data-draft`, "true" where the draft has a change). A number field sends its change when
// it loses the focus, and the reply shows its range error, so none shows while the person
// types. The click on Save is what takes the focus away, and a disabled button gets no
// click: so a valid new number enables the buttons as it is typed. A click on Save from a
// field with no valid number sends the field's change alone, which shows the error; a click
// on another of the buttons, such as Discard changes, goes through.

const NUMBER = "[data-draft-number]"
const SAVE = "[data-draft][phx-click=save]"

const changed = field => Number(field.value) !== Number(field.defaultValue)
const valid = field => /^\d+$/.test(field.value) && field.validity.valid

// A patch while the person types, such as a new count in the sidebar, has the buttons as the
// server knows them, disabled: keeps one that a typed number enabled (`onBeforeElUpdated`).
export const keepDraftButton = (from, to, focused) => {
  if (from.dataset.draft !== "false" || to.dataset.draft !== "false" || from.disabled) return
  if (focused?.matches(NUMBER)) to.removeAttribute("disabled")
}

export const draftNumbers = document => {
  // Whether the last press left a number field with no valid number.
  let refused = false

  document.addEventListener("input", ({target}) => {
    // A press on a disabled button has no click to end it.
    refused = false
    if (!target.matches?.(NUMBER)) return
    const enabled = valid(target) && changed(target)
    for (const button of document.querySelectorAll("[data-draft]"))
      button.disabled = !(enabled || button.dataset.draft === "true")
  })

  // Read before the press moves the focus: the reply may replace the field before the click.
  document.addEventListener(
    "pointerdown",
    () => {
      const field = document.activeElement
      refused = !!field?.matches(NUMBER) && !valid(field)
    },
    true,
  )

  document.addEventListener(
    "click",
    event => {
      if (refused && event.target.closest?.(SAVE)) event.stopPropagation()
      refused = false
    },
    true,
  )
}
