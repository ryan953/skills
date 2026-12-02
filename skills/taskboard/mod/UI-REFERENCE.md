# Mod UI reference: "CSS" and pane constraints

Checked against `.claude-plugin/types/claude-code/index.d.ts` (Claude Code 2.1.330 build), the plugin-authoring `reference.md` and `look.md`, and `hooks/register.tsx`. A point marked **unverified** is not in the types and was not tested.

## 1. Is there CSS?

No stylesheet, no `className`, no `style` prop. The only inputs are typed props. A prop that is not in the type refuses the tree, and the hook is skipped alone (`ui.render hook skipped: returned the wrong shape`).

| Group | Props (`BoxProps`, `TextProps`) |
|---|---|
| Flex | `flexDirection`, `flexGrow`, `flexShrink`, `flexWrap`, `alignItems`, `alignSelf`, `justifyContent` |
| Gap | `gap`, `columnGap`, `rowGap` |
| Size | `width`, `height`, `minWidth`, `minHeight` (all `number \| string`) |
| Margin / padding | `margin`, `marginX/Y/Top/Bottom/Left/Right`, same set for `padding` (all `Space`) |
| Paint | `borderStyle` (`string`), `borderColor`, `borderDimColor`, `backgroundColor` |
| Overflow / display | `overflow: 'visible' \| 'hidden'`, `overflowX: 'visible' \| 'scroll'`, `display: 'flex' \| 'none'` |
| Position | `position: 'relative' \| 'absolute'` with `top`, `left`, `right`, `bottom` (integer cells, negative allowed). They move only an absolute Box. |
| Hover | `key` (makes a hover scope) and `hover: BoxHoverProps` (`scope`, `borderColor`, `backgroundColor`, `display: 'flex'`, offsets) |
| Text | `size` (`caption`, `footnote`, `body`, `heading`, `title`), `weight` (`regular`, `medium`, `semibold`, `bold`), `color`, `backgroundColor`, `dimColor`, `mono`, `tabular`, `italic`, `underline`, `strikethrough`, `inverse`, `dir`, `wrap`, `maxLines`, `hover: TextHoverProps` |

- `Text` `bold` is deprecated: `bold: true` is read as `weight: 'semibold'`.
- `wrap` values: `wrap`, `end`, `middle`, `truncate`, `truncate-start`, `truncate-middle`, `truncate-end`, `clip`.
- Not available: `z-index`, `border-radius`, `box-shadow`, `opacity`, `transform`, `grid`, `line-height`, `font-family`, `max-width`. `Elements` has no Grid or details element.

Real CSS exists in three places only:

| Place | What is allowed |
|---|---|
| `<style>` inside an `Svg` `source` | Normal CSS, including animation, `:hover` (needs `isInteractive`), `@media`, `@container`, `light-dark()`, `prefers-color-scheme`. |
| `$.theme.set({ style })` | Typed rules (`ThemeStyle`) for `Text`, `Heading`, `UserMessage`, `AssistantMessage`, `ToolUse`. Restyles messages on desktop. Does not style a pane. Ranges: `radius` 0-64, `borderWidth` 0-8, `padding` 0-48, `fontSize` 11-28, `rotate` +-3. |
| `$.theme.set({ backdrop })` | A scene (an `Svg` drawn by a `Backdrop` hook) or a still ground (`{ color }`, `{ gradient }`, `{ vector }`). |

An `Svg` (and so a backdrop) refuses:
- `<image>`, `feImage`, `foreignObject`, `@font-face`, `@import`, `image-set()`, `src()`, `cross-fade()`
- `data:` URLs, base64, any `url()` or `href` except a local `#fragment`
- a backslash in `<style>`, CDATA, DOCTYPE, ENTITY, `<?`, an element inside `<style>`, a bare `&`
- `source` over 131,072 characters

A backdrop answer may hold only `Box`, `Text`, `Svg` and one `Shader`.

## 2. Units and values

| Item | Rule |
|---|---|
| `Space` | `number \| 'xs' \| 'sm' \| 'md' \| 'lg' \| 'xl'`. A number is character cells on every surface. |
| Steps, terminal and VS Code | Across: `xs`/`sm` 1, `md` 2, `lg` 3, `xl` 4. Down: `xs`/`sm` 0, `md`/`lg` 1, `xl` 2. |
| Steps, desktop and mobile | Own scales. A step can differ from the cells above. Use numbers for the same layout everywhere. |
| Percent widths | `width` is `number \| string`. **Unverified** for `Box`: only `Client` documents "a percentage of the parent". `register.tsx` computes `CARD_WIDTH[cols]` in cells from `bodyColumns` instead. |
| `Svg` size | CSS pixels. |
| Theme-rule lengths | Points. |
| `Color` | `ThemeKey \| (string & {})`. Keys: `text`, `inactive`, `subtle`, `success`, `error`, `warning`, `claude`, `permission`, `diffAdded` and others. Any other string is a raw color (`red`, `#hex`). |
| Palette names | `surface-0`..`surface-3`, `text-primary`, `border`, `bg-pro`, `fill-accent` and others (`ThemeColorName`). For theme and backdrop inputs. A drawn `Box` takes `Color`, not these names. |
| Backdrop glass `tint` | Raw `#hex`, `rgb()`, `rgba()`, `hsl()`, `hsla()` only. |

## 3. Surface differences

| | terminal | desktop | mobile | vscode |
|---|---|---|---|---|
| `Box`, `Text`, `Button`, `Input`, `Select`, `Link`, `Code`, `Markdown`, `Progress` | yes | yes | yes | yes |
| `Svg` | **no** | yes | yes | yes |
| `Shader` (backdrop only) | no | yes | yes | no |
| `Client` | yes | yes | no | no |
| `Raster`, `Image` | yes (only here) | no | no | no |

- **Terminal:** ignores `size` and `mono`. Draws `semibold` and `bold` as bold, and cannot draw a lighter weight inside bold. Cannot scroll sideways: `overflowX="scroll"` cuts at the edge. `Button` is `[ label ]`, or `1: label` with `plain` and `hotkey`. A row `Box` draws Buttons with no gap, where desktop adds `xs`.
- **Desktop and VS Code:** `wrap` always cuts at the end.
- **Mobile:** a cut at the end still wraps unless `maxLines` is set. `Input` and `Select` draw nothing unless the app asked for them. `ToolUse` is one quiet line, or a card if `borderStyle` or `backgroundColor` is set.
- **Hover:** needs a keyed `Box` or a `scope`. No hook runs. Backdrops draw no `hover`.

## 4. A new pane ("tab panel")

| Topic | Rule |
|---|---|
| Open | `await $.ui.open({ id, title?, focus?, closeOnEscape?, holdToasts?, backgroundColor?, rows?, columns?, placement? })`. `id` is 1-64 letters, digits, `_`, `-`. One pane per id; a second open retitles. |
| Draw | `on('ui.render', { component: 'Pane', requestId: id }, ...)`. |
| Result | `{ isPlaced: true }` or `{ isPlaced: false, reason }`. A pane opened unasked needs about 144 columns (110 if the person opened it before). Under that it waits undrawn. |
| Seat | `placement` is `dock` (beside the transcript; fullscreen terminal from 110 columns), `inline` (above the prompt) or `widget` (desktop only, small, clicks may not reach it). Treat any other value as `dock`. |
| Size you request | `rows` is the inline height (default a third of the space). `columns` is the dock width (at most 45% of the terminal, at least 24). `placement: 'widget'` is a request. All are requests only: a size the person dragged wins, and the dock ignores `rows`. |
| Size you get | Draw to `e.props.bodyColumns`, not `e.viewport.columns`; it is narrower in a dock. A width change redraws. A height change alone does not. |
| Scroll | Engine-owned. `e.props.scroll` is `{ offset, bodyRows }`, read-only. Inline, the frame fits the tree. Docked, the person scrolls with the arrows while focused. |
| Focus and keys | `focus: true` is a request, honored only while the prompt is idle with an empty composer. Focused: Tab and arrows walk the buttons, a `Button` `hotkey` (one digit or lowercase letter) presses it, Esc returns the keys. `closeOnEscape` makes Esc close the pane. Read `isFocused`. |
| Redraw | No DOM. Keep values in `$.state`, declared in the contract `types/index.d.ts`. `await $.state.get(ref)` while drawing subscribes the pane; a later set redraws it. `$.ui.invalidate` covers other cases. Module variables are lost on hot reload. |
| Write rule | A render hook may not write: `$.state.set` while drawing is denied. Write from `onPress` or another event with `update($, atom, fn)`, not from a value captured at draw time. |
| Handlers | Live in the module, keyed. Give every `Button` in a list its own `key`. |

Limits that refuse or cut a drawing:
- Invalid tree: the hook is skipped alone. If the final tree is invalid the engine draws its own, or closes the pane (`the pane was closed`).
- Text: the first 100,000 characters draw; the rest is cut with a note. A long text does not refuse the tree.
- Names: 10,000 characters for `Code` `language`/`path`, `Client` `key`/`module`, and image, raster and markdown `key`.
- `Link` `href`: 2,048 characters. `Svg` `source`: 131,072 characters.
- Props: keys and short strings over 100,000 characters, or nesting past 32 levels, draw as received.
- `Button` children: strings and `Text` only. `Svg` has no children.
- Dialog (`AskUserQuestion`) row caps: 12 on the terminal, 48 elsewhere. No such cap was found for a pane.

## 5. How to fake things

| Need | Use |
|---|---|
| Grid | `Box flexWrap="wrap" columnGap rowGap`, each child a fixed-width cell. Pick the column count from `bodyColumns`. See `register.tsx` lines 318-384. |
| Card | `Box flexDirection="column" borderStyle="round" borderColor paddingX={1}`. `borderStyle` is typed `string`; only `"round"` is confirmed. |
| Table | One `Text` per row inside `Box overflowX="scroll"`, with `mono` and `tabular`. The terminal cuts rows instead of scrolling. Or a `Box` row per line with fixed-width cell `Box`es. |
| Collapsible section | A `Button` heading plus an `isOpen` atom. Render children only when open. `display="none"` also hides a `Box`. |
| Badge | `<Text size="caption" color=... inverse>` or `backgroundColor`, with spaces as padding. The terminal ignores `size`. |
| Divider | A `Text` of `─` repeated to `bodyColumns`, or a `Box` with a border on one side. |
| Tooltip / popover | A keyed `Box` holding a `position="absolute"` child with `display="none"` and `hover={{ display: 'flex' }}`. |
| Progress | `Progress` with `label` and `value` 0 to 1. |
| Truncated row | `Text wrap="truncate-end"` and `maxLines`. |
| Shape or chart | `Svg` (not terminal) or `Raster` (terminal only) for a grid of colored cells. |

**Unverified:** percent widths on `Box`; `borderStyle` values other than `round`.
