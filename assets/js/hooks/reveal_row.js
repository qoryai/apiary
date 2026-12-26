// A list with the row the page's address points at, which the server marks with
// `aria-current`: scrolls to it when the list comes onto the page, and never again, so an
// update leaves the reader where they are.
export const RevealRow = {
  mounted() {
    requestAnimationFrame(() =>
      this.el.querySelector("[aria-current]")?.scrollIntoView({block: "center", behavior: "auto"}),
    )
  },
}
