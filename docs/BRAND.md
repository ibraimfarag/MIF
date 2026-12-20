# MICS brand palette

Approved by Ibrahim on 2026-12-19 from the scanner (light) and Dark 9
(plum charcoal lavender mint) references. Calm, easy for non-technical
users, no borders anywhere, logo in the header, glass shield and the five
layer models unchanged.

## Light — mint / teal / navy
| Role | Hex |
|---|---|
| Background | `#F2FAF7` |
| Surface | `#FFFFFF` |
| Text (deep navy) | `#0A2540` |
| Muted | `#4E6A72` |
| Primary teal | `#0B7A78` |
| Protected mint wash | `#D9F2E7` |
| Success | `#056B4F` |

## Dark — plum / charcoal / lavender / mint
| Role | Hex |
|---|---|
| Background | `#17101F` |
| Surface | `#241832` |
| Raised | `#2E2040` |
| Text | `#F3EEFA` |
| Muted lavender-grey | `#B9AEC9` |
| Primary mint-teal | `#3ED6B5` |
| Selected lavender wash | `#3A2B52` |
| Focus lavender | `#C4B5FD` |
| Success | `#3ECF8E` |

Source of truth in code: `AppColors` in `lib/core/theme/app_theme.dart`
(Flutter, tray, Quick Control, notifications), `legacy/src/Theme.cs`
(Legacy WinForms), `installer/mics.nsi`, `installer/launcher.nsi`,
`installer/legacy.nsi` + `installer/assets/side-*.bmp`
(installer/launcher/legacy installer), and the screenshot writer
`tool/write_screenshots_test.dart` (Store/README captures). Contrast is pinned by
`test/light_contrast_audit_test.dart` and
`test/dark_contrast_audit_test.dart`.

## Icons

UI icons are Microsoft Fluent System Icons (regular style; filled only where
the state itself is filled/active), in the current colours: muted
gray/lavender inactive and teal selected. The custom shield/layer artwork
remains MICS artwork. Fluent icons are MIT-licensed; see
`THIRD-PARTY-NOTICES`.
