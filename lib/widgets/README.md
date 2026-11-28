# `lib/widgets/` — the shared widget library

One import: `import 'package:mics_app/widgets/widgets.dart';`

A screen imports the barrel and `core/theme/tokens.dart`. It does not import a
single `app_*.dart`, and it never draws its own border, radius or colour.

## The one rule

**A screen never draws its own border and never writes a hex colour.** Every
edge is a widget's — `AppCard`, `AppTable`, `AppDialog`, `AppField` — and every
colour is a token (`AppColors`) that `docs/CONTRAST.md` has measured. If a
screen needs an edge or a hue that does not exist yet, the primitive gets a new
variant; the screen does not get a `Border.all`.

## Which primitive is for what

| Need | Use |
| --- | --- |
| The body of a screen: padding, scroll, title/subtitle/actions | `AppPage` |
| A block inside a page | `AppSectionHeader` (+ your own layout) |
| Two blocks side by side, stacking when narrow | `AppSplit` |
| Any panel, tile, settings group, detail pane | `AppCard` |
| A titled panel | `AppCard` + `AppCardHeader` |
| A status pill | `AppBadge` / `AppBadge.severity` (a CVSS band) |
| A figure with a label (dashboard tiles) | `AppStat` inside `AppStatGrid` |
| A progress/coverage bar | `AppMeter` |
| **A collection of records** | `AppTable` |
| **A short list of items** (what-now, incidents) | `AppListRow` (in `AppCard`s) |
| Search, filters and page actions | `AppToolbar`, `AppSearchField`, `AppFilterChips` |
| Form controls | `AppTextField`, `AppSelect`, `AppSwitchRow`, `AppSliderRow`, `AppNumberField` |
| Nothing / loading / failure / placeholder | `AppEmptyState`, `AppLoadingState`, `AppErrorState`, `AppSkeleton` |
| A note inside the flow | `AppInlineNotice` |
| A modal question | `AppDialog.showConfirm`, `AppDialog.showPrompt` |
| A record's fields | `AppKvList` / `AppKvRow`, `AppCopyButton` |
| A score | `AppScoreRing` (the art's baked blues mapped onto the band tone from `AppColors.scoreColor`, its white and near-black kept as drawn) |
| A hero with a glow that breathes and sparks off it | `AppHeroAura` (loop + embers by `AppAura`, halo from `AppColors.scoreColor`) |
| The hero's five layer cards on a ring in depth | `AppLayerOrbit` (one lap per `AppOrbit.revolution`, held by every gate) + `AppLayerDepthScope` (the depth comes down as the card's ground and edge, and the lap's phase rides with it for the card icons — never an `Opacity` over the ink, so the name, the readings and the chip stay at full strength) |
| The five layers drawn around the score | `AppLayerOrbit` (one content-sized card per layer on an ellipse, each wired to the shield's rim; it stands down rather than cross the crest) |
| One reading per layer, each a way in | `AppPostureBlock` (the orbit where there is room, cards where there is not) + `AppLayerCard` + `AppStratum` (a card is inert until its layer has somewhere to go) |
| A layer card's drawn identity | `AppLayerIconTile` + `appLayerIconOf` (five line-art icons in `app_layer_icons.dart`: gate, radar, sentry, lens, beacon — one stroke weight, one corner language, tone from the state; each carries one moving element as a phase of the shared lap, held when its layer is not running) |
| One layer as a card (header line, state chip, readings) | `AppLayerCard` (it is the card; the plate inside is the control) |

### `AppCard` vs `AppTable`

`AppTable` is for **records**: things with columns, a header, a selection, and
enough of them that scanning down a column matters. It brings the header row,
zebra striping, the selected ground and the row tap.

`AppCard` (and `AppListRow` inside it) is for a **handful of items with prose**:
a title, an explanation, an action — where a column layout would force you to
name columns that do not exist. A "what now" list is cards; a findings table is
a table. When in doubt: if you would write a column header for it, it is a
table.

## Types, numbers and words

* `AppText` takes a **slot** (`AppText.title`, `.body`, `.caption`, …), never a
  size; the theme maps the slot.
* `AppNumber` is every figure that must not jitter (scores, counts, hashes); it
  is tabular and forced LTR so digit runs read the same in Arabic.
* Every user-facing string parameter is a `String?` **or** a `String? …Key`.
  Resolve with `appLabel(context, key: key, text: text)`; a key goes through
  `context.tr`, which is what the i18n lint looks for.
