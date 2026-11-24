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
| A score | `AppScoreRing` (band from `AppColors.scoreColor`) |
| A hero with a glow that breathes and sparks off it | `AppHeroAura` (loop + embers by `AppAura`, halo from `AppColors.scoreColor`) |
| One reading per layer, each a way in | `AppPostureBlock` + `AppStratum` (a plate is inert until its layer has somewhere to go) |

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
