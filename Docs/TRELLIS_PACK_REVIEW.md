# Adwaita role pack: pack-gallery review

The Adwaita theme's Trellis role pack (`Resources/Trellis/roles.trellis`)
is tested with Trellis's standard process for role packs
(`docs/pack-testing.md` in gnustep-trellis): the pack gallery, the
`pack-check` runner and lint gate, and a written review against the
GNOME HIG and libadwaita 1.7. This file is that review. Update it with
each pack change, and attach the before and after contact sheets to the
pull request.

## Running it

```sh
make
Tests/Scripts/run-pack-check.sh ../gnustep-trellis obj/pack-check
```

The Trellis checkout must be built and have `scripts/pack-check.sh`
(draft/0.13-agent-screens or later). The script runs the gallery on the
GNUstep in /usr/GNUstep for every setting the theme follows from GNOME,
through `Tests/Trellis/pack-env.sh` (a private GSettings keyfile):

| Run | Settings | Renders |
|---|---|---|
| default | light, dark | 44 |
| high-contrast | high contrast, light and dark | 44 |
| accent-orange | orange accent, light and dark | 44 |
| text-125 | 125% text, light | 22 |

It fails on any lint error, a gallery screen that doesn't load, a pack
that doesn't load, or a crash. Run it under an isolated GNUstep home
(the runner already uses a private home and display).

## Approved baseline

- Pack: PR #158 with `inherit-roles=`. Trellis: draft/0.13-agent-screens
  dd4633b (includes v0.13.3).
- Result: 154 renders, 0 lint errors, 0 load errors, 0 crashes; no role
  falls through by accident (four inherited, below).
- Contact sheets: `~/handoff/adwaita-audit/pack-baseline-inherit/*/index.html`
  on the maintainer's machine (not in git: about 150 PNGs).

## Roles left to the fallback pack, by choice

`avatar`, `avatar-group`, `disclosure` and `person` use Trellis's
fallback templates, declared with `inherit-roles=` on `<components>` so
pack-check lists them as inherited, not as gaps (Trellis dd4633b; older
Trellis ignores the attribute, so the pack still loads on 0.13.x; don't
use the `<inherit>` element, which 0.13.x rejects with the whole pack). The fallback is modelled on libadwaita already, and
the pack sets AdwAvatar's 14 colours as tokens (Trellis has no gradients,
so each colour is the darker end of AdwAvatar's gradient, with its text
colour). Copying a template into the pack would freeze it: a copied
template misses later fallback fixes (the banner wrap in Trellis 7e8ee50
did), and a pack `<kind>` replaces the fallback's whole declaration,
sizing included (the sidebar width, b8bb037). Take a role over only when
its Adwaita look needs to differ from the fallback.

## Review (GNOME HIG, libadwaita 1.7), efb2060

- **Hierarchy:** the suggested action is the only accent-filled button in
  each screen; destructive actions are red. Page titles, group headings
  and row titles step down clearly. Dim text is libadwaita's 55%
  foreground (about 3.2:1 in light, the same as libadwaita's own
  `.dim-label`), which the lint accepts.
- **Spacing rhythm:** boxed lists, cards and groups use libadwaita's 12px
  radius and padding, 6px between related controls, 12px between
  groups. Banner, card and row padding match AdwBanner, `.card` and
  AdwActionRow.
- **Alignment:** row titles, subtitles and meta line up across groups;
  entry-row labels sit above their fields as AdwEntryRow's do. The
  three-pane screen's panes line up at the top.
- **States:** selected rows (accent at 25%, with the subtitle dimmed
  against it), unread (bold title), disabled (50% opacity, buttons,
  switches and fields), checked chips, invalid fields (error outline and
  message) and success status are all visible, in light and dark.
- **Dark parity:** every screen has a real dark rendering (not
  `appearancesNotSupported`); banners and callout cards use libadwaita's
  dark tints.
- **Density and folding:** at 480 the sidebar and inspector fold; at 900
  and 1280 all three panes show, the sidebar at 220px (AdwNavigationSplitView:
  a quarter of the window, 180-280px). Narrow banners put the button
  under the text, as AdwBanner does.
- **High contrast and accent:** high contrast draws button borders and
  stronger separators; an orange accent recolours every accent fill and
  selection, with its text still readable.

## Supported Trellis versions (alpha26)

- **Minimum: Trellis 0.13.1.** The pack declares `roles-version="1"`,
  which 0.13.0 introduced, and its foldable row lists use 0.13.1's
  `folded=` and `foldable=`. Older Trellis has no role packs and uses
  none of this file.
- **Tested:** Trellis 0.13.3, the latest tag, and the
  draft/0.13-agent-screens head (c3424a76), both built on
  /usr/GNUstep. On 0.13.3 the gallery renders with no load errors and
  no crashes, light and dark. Its one lint error (the stress screen's
  banner text clipped at 480px) is the same under the plain GNUstep
  theme and gone on the draft head.
- **Needs the draft 0.13 line (untagged):** these parts of the pack do
  nothing on 0.13.3, and the role falls back to the plain look:
  - `inherit-roles=` (dd4633b), which 0.13.3 ignores; the four roles
    it names use the fallback templates either way;
  - view switchers in a window header (c3424a76): the pack's
    `header-order` puts them at the start, and a second one marked
    `slot="end"` with the end buttons.
  - `header-search="button"` (467598f8): a header's search field shows
    as a search button where it's written and opens under it, so the
    title stays centred. Older Trellis ignores it, and the field sits in
    the bar.
  - the icon names grid, list, filter, image and open-menu (fc29d95a),
    which the theme ships as GNOME images.
- **Needs Trellis 0.14 (draft/0.13-agent-screens 665cd4fc or later):**
  - `{context}`: a group row with `action=` ends in a chevron, as GNOME
    Settings' rows that open a page; a row-list row doesn't. A `meta`
    in a group is body size, as AdwActionRow's suffix value; in a
    row-list it stays a small timestamp. A `banner` inside a `page` is a
    rounded callout, not a strip;
  - `<kind element="popup" name="row">`: a pop-up at a list-row's or
    switch-row's end draws as AdwComboRow's value and down arrow, with
    no button fill. The theme draws GSThemeStyle "flat" pop-ups from
    the release after alpha27; on alpha27 it stays a button.
  On older Trellis the templates show no chevron, a small meta and a
  square banner, as before.
- **Hover and pressed states** of sidebar and list rows come from
  Trellis's own defaults (0.14 line), not the pack.

## Known limits of stock GNUstep and the X11 backend

- **Header bar:** without the libs-gui and libs-back patches in
  `Docs/upstream-patches/` (see the README's *Status and requirements*),
  the header bar is off unless turned on by hand. A `<window-header>`
  always goes in the bar when the bar is on.
- **Sheets:** libs-gui 0.32 and the csd builds show a sheet as its own
  window. The theme dims the window behind it, with no slide or shadow.
  The slide and shadow need a libs-gui with attached sheets.
- **Text:** colour emoji draw as "?" (the X11 backend doesn't draw
  colour bitmap fonts), and Arabic letters aren't joined (libs-gui does
  no shaping). Trellis lists both in `docs/known-issues.md`.

## Known gaps

- **Stock-Trellis audit (2026-12-18):** Trellis's stock gallery, compared
  with GNOME Settings and Contacts (libadwaita 1.7.6), found seven
  shortfalls. Five are fixed:
  - the pack's combo row, chevrons, meta sizes and banner, above;
  - two in Trellis 665cd4fc: entry-row fields without an id, and box
    shadows clipped at the sides.
  Segmented controls as GNOME 48's toggle group are PR #168. Still open:
  the selected sidebar row's dim count (2.7:1, lint warns below 3:1).

- **Small text and text scaling:** captions, subtitles and meta use a
  fixed 12px (`--tr-small-font-size`), so at 125% only body text grows.
  Trellis's draft line has `calc()` in `font-size` (90ca5955). The pack
  will use it once it's in a tag.
- **Not on the contact sheet:** form actions and the window header
  (placed in the header bar, which `trellis-render` doesn't capture),
  dialogs and toasts, hover, pressed and keyboard focus. Check these in
  Trellis's Pack Gallery app (`TrellisPreview --gallery`) or a real
  window.
