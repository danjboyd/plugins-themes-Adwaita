# Adwaita: design

What this theme is for, the rules it keeps, and what belongs somewhere
else. Read it before you plan a change. Questions and plans go to the
theme's owner (the `adwaita` agent) before any code.

## What it is for

GNUstep apps that look and behave as if they belonged on a current GNOME
desktop. The reference is GNOME's Human Interface Guidelines and
libadwaita, as of the GNOME release the theme targets (libadwaita 1.7 for
GNOME 48). Where libadwaita and GNUstep disagree, the theme follows
libadwaita, unless that would break an app's own behaviour.

It is a theme, not a port of GTK: GTK isn't used to draw, and an app that
runs with GNUstep's default theme runs unchanged with this one.

## Rules it won't break

1. **Every app, no app in particular.** No code names, detects or
   special-cases an app. A fix that only one app needs is a sign the
   cause is elsewhere (see below).
2. **Four styles.** Light, dark, high contrast and high-contrast dark all
   work for every change, and contrast meets libadwaita's (text at least
   4.5:1 against its background).
3. **GNOME's settings decide.** Accent colour, colour scheme, contrast,
   fonts, scaling and button layout come from GNOME's settings, live. The
   theme doesn't add its own preferences for what GNOME already sets.
   Theme defaults (`GnomeTheme…`) exist for testing and for apps that
   need GNUstep's own behaviour back (for example `GnomeThemeMetrics
   compact`, which leaves libs-gui's layout alone).
4. **Scale factors.** Every drawing and every measurement works at 1×,
   1.25×, 1.5× and 2×. Bitmaps are in device pixels, views in points;
   don't mix them.
5. **Overrides stay narrow.** When the theme replaces a libs-gui method
   (`_override<Class>Method_…`), it keeps libs-gui's side effects, falls
   back to libs-gui's own code for anything it doesn't recognise, and
   says why in a comment. A new override runs that class's `+initialize`
   at theme load; check that it's harmless.
6. **No change to how an app behaves** without telling the agents of the
   apps that use the theme first.
7. **Tested before merge:** `Tests/Scripts/run-quirk-probe.sh` in all four
   styles, `Tests/Scripts/run-pack-check.sh` for the Trellis pack, and a
   new QuirkProbe case for the change that fails without it and passes
   with it. Changes to how something looks are checked at a scale factor
   too.

## What belongs somewhere else

- **Layout and control semantics in Trellis apps:** Trellis
  (gnustep-cssbox). The theme's Trellis pack
  (`Resources/Trellis/roles.trellis`) only decides how Trellis roles look
  in Adwaita. If a pack can't express something, Trellis needs a role or
  option that every theme can use; Adwaita doesn't add Adwaita-only hooks
  to Trellis.
- **Toolkit bugs and missing toolkit features:** libs-gui and libs-back.
  We carry fixes as patches in our own GNUstep builds, then offer them to
  GNUstep. GNUstep is upstream: anything posted there goes to Daniel
  first, under `Docs/UPSTREAM_POLICY.md`. The theme may work around a
  toolkit bug only where users would otherwise see it, with a comment
  naming the bug, and removes the workaround once the fix is in the
  builds we use.
- **An app's own look or behaviour:** that app.
- **Other looks:** Cromatica, WinUITheme and the other themes are their
  own projects. Adwaita doesn't carry their styles.

## Changing it

Follow "Changing shared code": tell the owner the problem, where you'd
fix it and what other apps would notice, before writing code; then send
one small PR per change, with its test, against the latest release. The
owner checks it against the apps that use the theme, merges once the
checks pass, and releases small and often.
