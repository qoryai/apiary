// A Tailwind plugin that makes "lucide-#{ICON}" classes of the Lucide icons in
// `lucide/icons/`, as `ui/priv/css/heroicons.js` makes "hero-#{ICON}". Each icon is a mask in the text
// colour, at 16 px: Lucide draws strokes in `currentColor`, and a mask keeps only their
// shape. The files are 24 px, so the mask is scaled to the element's size.
// `assets/vendor/README.md` says where the files come from.
const plugin = require("tailwindcss/plugin")
const fs = require("fs")
const path = require("path")

module.exports = plugin(function({matchComponents, theme}) {
  let iconsDir = path.join(__dirname, "lucide/icons")
  let values = {}
  fs.readdirSync(iconsDir).forEach(file => {
    let name = path.basename(file, ".svg")
    values[name] = {name, fullPath: path.join(iconsDir, file)}
  })
  matchComponents({
    "lucide": ({name, fullPath}) => {
      let content = fs.readFileSync(fullPath).toString().replace(/\r?\n|\r/g, "")
      content = encodeURIComponent(content)
      let size = theme("spacing.4")
      return {
        [`--lucide-${name}`]: `url('data:image/svg+xml;utf8,${content}')`,
        "-webkit-mask": `var(--lucide-${name})`,
        "mask": `var(--lucide-${name})`,
        "mask-repeat": "no-repeat",
        "-webkit-mask-size": "100% 100%",
        "mask-size": "100% 100%",
        "background-color": "currentColor",
        "vertical-align": "middle",
        "display": "inline-block",
        "width": size,
        "height": size
      }
    }
  }, {values})
})
