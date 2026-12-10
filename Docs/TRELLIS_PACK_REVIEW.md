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

## Known gaps

- **Small text and text scaling:** captions, subtitles and meta use a
  fixed 12px (`--tr-small-font-size`), so at 125% only body text grows.
  Trellis doesn't evaluate `calc()` with a multiplier for font sizes yet;
  asked for a scale-aware small size.
- **Not on the contact sheet:** form actions (placed in the header bar,
  which `trellis-render` doesn't capture), dialogs and toasts, hover,
  pressed and keyboard focus. Check these in Trellis's Pack Gallery app
  (`TrellisPreview --gallery`).
- **Trellis items:** a slider in a list row's end slot gets almost no
  width; right-to-left and other non-Latin text renders as "?" in the
  headless renderer (missing fonts there, not the pack).
