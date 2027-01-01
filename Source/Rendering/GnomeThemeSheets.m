/*
   Copyright (C) 2025-2026 Daniel Boyd

   This file is part of the GNUstep Adwaita theme.

   This library is free software; you can redistribute it and/or
   modify it under the terms of the GNU Lesser General Public
   License as published by the Free Software Foundation; either
   version 2 of the License, or (at your option) any later version.

   This library is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
   Lesser General Public License for more details.

   You should have received a copy of the GNU Lesser General Public
   License along with this library; see the file COPYING.LIB.
   If not, see <http://www.gnu.org/licenses/>.
*/

/* GnomeThemeSheets.m: how a sheet stands out from its window.

   libadwaita has no sheets, so the theme gives them a look of its own
   (ask #8049): while a sheet is open on a window, the window's content
   is dimmed behind it and the sheet casts a soft shadow, as libadwaita's
   dialogs dim the window behind them.

   An attached sheet is a child X window of its parent, and X does not
   blend a child window over its parent, so neither the dimming nor the
   shadow can come from the sheet. The parent draws both: an overlay view
   above its content view, from NSWindowWillBeginSheetNotification to
   NSWindowDidEndSheetNotification. The sheet's own window covers its
   rectangle, so what shows of the overlay is the dimmed content and the
   shadow around the sheet. libs-gui tells the theme each step of the
   slide (-sheet:revealed:inWindow:), so the dim fades in with it and the
   shadow follows the part of the sheet that is out. A sheet that went
   the old way (a separate window) gets the dim whole and no shadow.

   Trellis's <dialog> (AdwAlertDialog) is a borderless child panel over
   its window, not a sheet. Trellis posts TRDialogWillShowNotification and
   TRDialogDidEndNotification with the window as object and the panel
   under TRDialogPanel; the theme names them by string, so it needs no
   Trellis to build. The window then draws libadwaita's floating-sheet
   dimming and shadow behind the panel, the same way. */

#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <objc/runtime.h>
#import "../GnomeTheme.h"
#import "../Settings/GnomeThemeSettings.h"

@interface GnomeThemeSheetOverlay : NSView
{
  NSWindow *_parent; /* not retained: the overlay is its subview */
@public
  CGFloat _shown;    /* how much of an attached sheet is out, 0 to 1;
			below 0 until the sheet attaches (or if it never
			does, shown the old way) */
}
- (id) initWithParent: (NSWindow *)parent;
@end

/* Behind a Trellis dialog: the dim and the dialog's shadow. */
@interface GnomeThemeDialogOverlay : NSView
{
@public
  NSWindow *_parent; /* not retained: the overlay is its subview */
  /* The dialogs' panels up over the window, oldest first, each retained
     until its dialog ends or either window closes (Trellis owns them and
     may let one go first); two TRDialogs may be up on one window, and
     either may end first. The dim stays until the last one ends. */
  NSMutableArray *_panels;
  NSMutableArray *_panelBackgrounds; /* each panel's own (NSNull for
					none), put back when it ends */
  NSWindow *_panel;  /* the newest, which the shadow and the corners
			follow; not retained apart from _panels */
}
@end

static NSString *const GnomeThemeTrellisDialogWillShow = @"TRDialogWillShowNotification";
static NSString *const GnomeThemeTrellisDialogDidEnd = @"TRDialogDidEndNotification";
static NSString *const GnomeThemeTrellisDialogPanelKey = @"TRDialogPanel";

@interface GnomeThemeSheetObserver : NSObject
@end

static GnomeThemeSheetObserver *observer = nil;

static BOOL
GnomeThemeSheetDark (void)
{
  GSTheme *theme = [GSTheme theme];

  return [theme isKindOfClass: [GnomeTheme class]]
    && [[(GnomeTheme *)theme settings] prefersDarkAppearance];
}

static CGFloat
GnomeThemeSheetCornerRadius (void)
{
  CGFloat radius = [[NSUserDefaults standardUserDefaults]
    floatForKey: @"GSBackWindowCornerRadius"];

  return radius > 0 ? radius : 12;
}

/* libs-gui with attached sheets has these; older ones don't. */
@interface GSTheme (GnomeThemeSheetAttachment)
- (NSRect) sheetAttachmentRectForWindow: (NSWindow *)window;
@end
@interface NSObject (GnomeThemeSheetDelegate)
- (NSRect) window: (NSWindow *)window willPositionSheet: (NSWindow *)sheet
	usingRect: (NSRect)rect;
@end

/* Where an attached sheet sits in its parent, in the parent's base
   coordinates, placed as libs-gui places it: centred on the attachment
   rect (the delegate's, if it gives one), its top on that rect's line.
   The sheet's own frame gives only its size: while the backend slides it,
   its position there follows the moving X window. */
static NSRect
GnomeThemeSheetRectInParent (NSWindow *sheet, NSWindow *parent)
{
  GSTheme *theme = [GSTheme theme];
  NSSize size = [sheet frame].size;
  id delegate = [parent delegate];
  NSRect anchor;

  if ([theme respondsToSelector: @selector(sheetAttachmentRectForWindow:)] == NO)
    {
      NSRect frame = [sheet frame];
      NSPoint origin = [parent convertScreenToBase: frame.origin];

      return NSMakeRect (origin.x, origin.y, size.width, size.height);
    }
  anchor = [theme sheetAttachmentRectForWindow: parent];
  if ([delegate respondsToSelector:
		  @selector(window:willPositionSheet:usingRect:)])
    {
      anchor = [delegate window: parent willPositionSheet: sheet
		      usingRect: anchor];
    }
  return NSMakeRect (NSMinX (anchor) + (NSWidth (anchor) - size.width) / 2,
		     NSMinY (anchor) - size.height, size.width, size.height);
}

NSBezierPath *
GnomeThemeSheetOutline (NSRect rect, CGFloat radius)
{
  NSBezierPath *path = [NSBezierPath bezierPath];
  CGFloat r = MAX (0, MIN (radius, MIN (NSWidth (rect), NSHeight (rect)) / 2));

  [path moveToPoint: NSMakePoint (NSMinX (rect), NSMaxY (rect))];
  [path lineToPoint: NSMakePoint (NSMinX (rect), NSMinY (rect) + r)];
  if (r > 0)
    [path appendBezierPathWithArcWithCenter:
            NSMakePoint (NSMinX (rect) + r, NSMinY (rect) + r)
				     radius: r
				 startAngle: 180
				   endAngle: 270];
  [path lineToPoint: NSMakePoint (NSMaxX (rect) - r, NSMinY (rect))];
  if (r > 0)
    [path appendBezierPathWithArcWithCenter:
            NSMakePoint (NSMaxX (rect) - r, NSMinY (rect) + r)
				     radius: r
				 startAngle: 270
				   endAngle: 360];
  [path lineToPoint: NSMakePoint (NSMaxX (rect), NSMaxY (rect))];
  [path closePath];
  return path;
}

@implementation GnomeThemeSheetOverlay

- (id) initWithParent: (NSWindow *)parent
{
  NSView *content = [parent contentView];

  self = [super initWithFrame: [content frame]];
  if (self != nil)
    {
      _parent = parent;
      _shown = -1;
      [self setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
    }
  return self;
}

/* Clicks go where they went: the modal session already keeps them from
   the parent. */
- (NSView *) hitTest: (NSPoint)point
{
  return nil;
}

- (BOOL) isOpaque
{
  return NO;
}

- (void) drawRect: (NSRect)dirty
{
  NSWindow *sheet = [_parent attachedSheet];
  BOOL dark = GnomeThemeSheetDark ();
  NSRect bounds = [self bounds];

  /* The dim fades in and out with the slide; a sheet shown the old way
     gets it whole. */
  CGFloat amount = _shown < 0 ? 1 : _shown;

  if (amount <= 0)
    {
      return;
    }
  [[NSColor colorWithCalibratedWhite: 0 alpha: (dark ? 0.24 : 0.12) * amount] set];
  NSRectFillUsingOperation (bounds, NSCompositeSourceOver);
  /* The shadow, only for a sheet inside the window (an attached one): a
     light, tight one, as Adwaita draws them (a few faint layers a little
     below it, about a tenth dark at its edge), then a fine edge. The sheet's corners are
     square at the top, where it meets the header bar, and rounded at
     the bottom (the backend cuts those out of its window). */
  if (sheet != nil && _shown > 0)
    {
      NSRect rect = [self convertRect: GnomeThemeSheetRectInParent (sheet, _parent)
			     fromView: nil];
      CGFloat radius = MIN (GnomeThemeSheetCornerRadius (),
			    MIN (NSWidth (rect), NSHeight (rect)) / 2);
      CGFloat top = NSMaxY (rect);
      int i, layers = 6;

      if (NSContainsRect (NSInsetRect (bounds, -1, -1), rect) == NO)
	{
	  return;
	}
      /* What is out of the sheet so far: it slides down from under the
	 header bar, so its top stays put and its bottom moves. */
      rect.origin.y = NSMaxY (rect) - _shown * NSHeight (rect);
      rect.size.height = _shown * NSHeight (rect);
      if (NSHeight (rect) < 1)
	{
	  return;
	}
      [NSGraphicsContext saveGraphicsState];
      for (i = layers; i > 0; i--)
	{
	  CGFloat grow = i * 1.3;
	  NSRect layer = NSMakeRect (NSMinX (rect) - grow,
				     NSMinY (rect) - grow - 1,
				     NSWidth (rect) + 2 * grow,
				     top - (NSMinY (rect) - grow - 1));

	  [[NSColor colorWithCalibratedWhite: 0
				       alpha: (dark ? 0.03 : 0.016)]
	    set];
	  [GnomeThemeSheetOutline (layer, radius + grow) fill];
	}
      [[NSColor colorWithCalibratedWhite: 0 alpha: dark ? 0.5 : 0.12] set];
      [GnomeThemeSheetOutline (NSInsetRect (rect, -0.5, -0.5), radius + 0.5)
	stroke];
      [NSGraphicsContext restoreGraphicsState];
    }
}
@end

/* One CSS box-shadow, roughly: a blurred shadow is layers of faint
   rounded rectangles, each a step larger, which add up to a soft edge. */
static void
GnomeThemeDialogShadowLayer (NSRect rect, CGFloat radius, CGFloat y,
			     CGFloat blur, CGFloat spread, CGFloat alpha)
{
  int i, steps = MAX (2, (int)ceil (blur / 2));

  for (i = 1; i <= steps; i++)
    {
      /* From the spread edge out to spread + blur. */
      CGFloat grow = spread + blur * ((CGFloat)i / steps) - blur / 2;
      NSRect r = NSInsetRect (rect, -grow, -grow);

      if (NSWidth (r) <= 0 || NSHeight (r) <= 0)
	{
	  continue;
	}
      r.origin.y -= y; /* down the screen: GNUstep's y grows up */
      [[NSColor colorWithCalibratedRed: 0 green: 0 blue: 6.0 / 255
				 alpha: alpha / steps] set];
      [[NSBezierPath bezierPathWithRoundedRect: r
				       xRadius: MAX (0, radius + grow)
				       yRadius: MAX (0, radius + grow)] fill];
    }
}

@implementation GnomeThemeDialogOverlay

- (void) dealloc
{
  RELEASE (_panels);
  RELEASE (_panelBackgrounds);
  [super dealloc];
}

- (id) initWithParent: (NSWindow *)parent
{
  /* All of the window, its header bar too, as libadwaita dims it. */
  self = [super initWithFrame: [[[parent contentView] superview] bounds]];
  if (self != nil)
    {
      _parent = parent;
      _panels = [NSMutableArray new];
      _panelBackgrounds = [NSMutableArray new];
      _panel = nil;
      [self setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
    }
  return self;
}

- (NSView *) hitTest: (NSPoint)point
{
  return nil;
}

- (BOOL) isOpaque
{
  return NO;
}

- (void) drawRect: (NSRect)dirty
{
  BOOL dark = GnomeThemeSheetDark ();
  NSRect bounds = [self bounds];
  NSRect rect;
  CGFloat radius;

  /* floating-sheet > dimming: the shade colour doubled, 7% light and
     25% dark in libadwaita, so 14% and 50%. */
  [[NSColor colorWithCalibratedRed: 0 green: 0 blue: 6.0 / 255
			     alpha: dark ? 0.50 : 0.14] set];
  NSRectFillUsingOperation (bounds, NSCompositeSourceOver);
  /* Trellis tells before the panel is ordered front, so the window is
     dimmed, with the shadow, when the dialog appears. */
  if (_panel == nil)
    {
      return;
    }
  {
    NSRect frame = [_panel frame];
    NSPoint origin = [_parent convertScreenToBase: frame.origin];

    rect = [self convertRect: NSMakeRect (origin.x, origin.y,
					  NSWidth (frame), NSHeight (frame))
		    fromView: nil];
  }
  /* AdwAlertDialog's corners (the pack's .adw-dialog). */
  radius = MIN (18, MIN (NSWidth (rect), NSHeight (rect)) / 2);
  /* floating-sheet > sheet: 0 2px 8px 2px 7%, 0 3px 20px 10px 5%,
     0 6px 32px 16px 2%, and a 1px ring at 5%. Dark gets the same, as in
     libadwaita: the dim already darkens around it. */
  [NSGraphicsContext saveGraphicsState];
  GnomeThemeDialogShadowLayer (rect, radius, 6, 32, 16, 0.02);
  GnomeThemeDialogShadowLayer (rect, radius, 3, 20, 10, 0.05);
  GnomeThemeDialogShadowLayer (rect, radius, 2, 8, 2, 0.07);
  [[NSColor colorWithCalibratedRed: 0 green: 0 blue: 6.0 / 255 alpha: 0.05] set];
  [[NSBezierPath bezierPathWithRoundedRect: NSInsetRect (rect, -0.5, -0.5)
				   xRadius: radius + 0.5
				   yRadius: radius + 0.5] stroke];
  [NSGraphicsContext restoreGraphicsState];
}
@end

/* The dialog's panel is a rectangle and its corners, outside the rounded
   dialog, show its window background. X doesn't blend it over the
   window, so while the window is dimmed that background is the dimmed
   window colour: the corners then match what is around them. */
static void
GnomeThemeDialogPanelTakeDimFor (GnomeThemeDialogOverlay *overlay, NSWindow *panel)
{
  NSColor *under;
  CGFloat r, g, b, a, dim;

  if (panel == nil)
    {
      return;
    }
  under = [[overlay->_parent backgroundColor]
	    colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  if (under == nil)
    {
      return;
    }
  [under getRed: &r green: &g blue: &b alpha: &a];
  dim = GnomeThemeSheetDark () ? 0.50 : 0.14;
  [panel setBackgroundColor:
	   [NSColor colorWithCalibratedRed: r * (1 - dim)
				     green: g * (1 - dim)
				      blue: b * (1 - dim) + (6.0 / 255) * dim
				     alpha: 1]];
  /* Better, what the window shows there now, dimmed and with the
     shadow: read back from its buffer once it is drawn. */
  {
    NSView *frameView = [[overlay->_parent contentView] superview];
    NSRect frame = [panel frame];
    NSPoint origin = [overlay->_parent convertScreenToBase: frame.origin];
    NSRect under = NSIntersectionRect ([frameView bounds],
      [frameView convertRect: NSMakeRect (origin.x, origin.y,
					  NSWidth (frame), NSHeight (frame))
		    fromView: nil]);
    NSBitmapImageRep *rep = nil;

    if (NSEqualSizes (under.size, frame.size))
      {
	[overlay->_parent displayIfNeeded];
	[frameView lockFocus];
	rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect: under];
	[frameView unlockFocus];
      }
    if (rep != nil)
      {
	NSImage *image = [[NSImage alloc] initWithSize: frame.size];

	[image addRepresentation: rep];
	[panel setBackgroundColor: [NSColor colorWithPatternImage: image]];
	RELEASE (image);
	RELEASE (rep);
      }
  }
  [panel display];
}

/* The newest panel's corners. */
static void
GnomeThemeDialogPanelTakeDim (GnomeThemeDialogOverlay *overlay)
{
  GnomeThemeDialogPanelTakeDimFor (overlay, overlay->_panel);
}

/* Every panel's corners: what is under the older ones changed too (the
   window grew, or a dialog over them ended and took its shadow). A copy:
   reading back displays the window. */
static void
GnomeThemeDialogPanelTakeDimAll (GnomeThemeDialogOverlay *overlay)
{
  NSArray *panels = [NSArray arrayWithArray: overlay->_panels];
  NSUInteger i;

  for (i = 0; i < [panels count]; i++)
    {
      GnomeThemeDialogPanelTakeDimFor (overlay, [panels objectAtIndex: i]);
    }
}

/* A dialog's panel comes up over the window: kept, with its own
   background to put back when it ends, and the newest. NO when it was
   already up (a second WillShow for it). */
static BOOL
GnomeThemeDialogOverlayAddPanel (GnomeThemeDialogOverlay *overlay, NSWindow *panel)
{
  NSColor *own;
  NSUInteger i;

  if (panel == nil)
    {
      return NO;
    }
  i = [overlay->_panels indexOfObjectIdenticalTo: panel];
  if (i != NSNotFound)
    {
      /* Shown again while up: it becomes the newest, keeping the
	 background it had before the dim (not the dimmed one it has
	 now), so it stays the newest when another ends. */
      id kept = RETAIN ([overlay->_panelBackgrounds objectAtIndex: i]);

      [overlay->_panels removeObjectAtIndex: i];
      [overlay->_panelBackgrounds removeObjectAtIndex: i];
      [overlay->_panels addObject: panel];
      [overlay->_panelBackgrounds addObject: kept];
      RELEASE (kept);
      overlay->_panel = panel;
      return NO;
    }
  own = [panel backgroundColor];
  [overlay->_panels addObject: panel];
  [overlay->_panelBackgrounds addObject: (own != nil) ? (id)own : (id)[NSNull null]];
  overlay->_panel = panel;
  return YES;
}

/* A dialog's panel is gone: its background back, and the newest of the
   others (if any) is the one the shadow follows. NO when the overlay
   never had it (a DidEnd for another window's dialog, or a second one). */
static BOOL
GnomeThemeDialogOverlayRemovePanel (GnomeThemeDialogOverlay *overlay, NSWindow *panel)
{
  NSUInteger i = (panel != nil) ? [overlay->_panels indexOfObjectIdenticalTo: panel] : NSNotFound;
  id own;

  if (i == NSNotFound)
    {
      return NO;
    }
  own = [overlay->_panelBackgrounds objectAtIndex: i];
  /* NSNull: it had none of its own (GNUstep takes nil), so none again. */
  [panel setBackgroundColor: (own != [NSNull null]) ? own : nil];
  [overlay->_panelBackgrounds removeObjectAtIndex: i];
  [overlay->_panels removeObjectAtIndex: i];
  overlay->_panel = [overlay->_panels lastObject];
  return YES;
}

static void
GnomeThemeDialogPanelGiveBack (GnomeThemeDialogOverlay *overlay)
{
  while ([overlay->_panels count] > 0)
    {
      GnomeThemeDialogOverlayRemovePanel (overlay, [overlay->_panels lastObject]);
    }
  overlay->_panel = nil;
}

/* The dialogs are over: their panels' backgrounds back, the dim gone. */
static void
GnomeThemeDialogOverlayRemove (GnomeThemeDialogOverlay *overlay)
{
  NSView *frameView = [overlay superview];

  GnomeThemeDialogPanelGiveBack (overlay);
  [overlay removeFromSuperview];
  [frameView setNeedsDisplay: YES];
}

/* One dialog's panel is gone, by DidEnd or closing: the dim goes with
   the last of them, and stays under the others. A panel the overlay
   never had changes nothing. */
static void
GnomeThemeDialogOverlayPanelEnded (GnomeThemeDialogOverlay *overlay, NSWindow *panel)
{
  if (GnomeThemeDialogOverlayRemovePanel (overlay, panel) == NO)
    {
      return;
    }
  if ([overlay->_panels count] == 0)
    {
      GnomeThemeDialogOverlayRemove (overlay);
    }
  else
    {
      /* The shadow moves to the newest remaining panel, and the others'
	 corners are read again: the one that ended may have left its
	 shadow in them, or the window changed under them while it was the
	 newest (#2381 P1). */
      [overlay setNeedsDisplay: YES];
      GnomeThemeDialogPanelTakeDimAll (overlay);
    }
}

static GnomeThemeDialogOverlay *
GnomeThemeDialogOverlayOf (NSWindow *parent)
{
  NSEnumerator *e = [[[[parent contentView] superview] subviews]
		      objectEnumerator];
  NSView *view;

  while ((view = [e nextObject]) != nil)
    {
      if ([view isKindOfClass: [GnomeThemeDialogOverlay class]])
	{
	  return (GnomeThemeDialogOverlay *)view;
	}
    }
  return nil;
}

@implementation GnomeThemeSheetObserver

- (void) trellisDialogWillShow: (NSNotification *)notification
{
  NSWindow *parent = [notification object];
  NSWindow *panel;
  NSView *frameView;
  GnomeThemeDialogOverlay *overlay;

  /* Only a window (Trellis posts the dialog's window): anything else
     posted under the name is left alone, before it gets any message. */
  if ([parent isKindOfClass: [NSWindow class]] == NO)
    {
      return;
    }
  frameView = [[parent contentView] superview];
  if (frameView == nil)
    {
      return;
    }
  panel = [[notification userInfo] isKindOfClass: [NSDictionary class]]
    ? [[notification userInfo] objectForKey: GnomeThemeTrellisDialogPanelKey]
    : nil;
  if ([panel isKindOfClass: [NSWindow class]] == NO)
    {
      panel = nil;
    }
  /* A second dialog over the same window joins the first: the dim is
     theirs together, and the first keeps its corners. */
  overlay = GnomeThemeDialogOverlayOf (parent);
  if (overlay == nil)
    {
      overlay = [[GnomeThemeDialogOverlay alloc] initWithParent: parent];
      [frameView addSubview: overlay positioned: NSWindowAbove relativeTo: nil];
      RELEASE (overlay);
    }
  /* Shown again while up, it is the newest once more. */
  GnomeThemeDialogOverlayAddPanel (overlay, panel);
  [overlay setNeedsDisplay: YES];
  [parent displayIfNeeded];
  GnomeThemeDialogPanelTakeDim (overlay);
}

- (void) trellisDialogDidEnd: (NSNotification *)notification
{
  NSWindow *parent = [notification object];
  NSWindow *panel;
  GnomeThemeDialogOverlay *overlay;

  if ([parent isKindOfClass: [NSWindow class]] == NO)
    {
      return;
    }
  overlay = GnomeThemeDialogOverlayOf (parent);
  if (overlay == nil)
    {
      return;
    }
  panel = [[notification userInfo] isKindOfClass: [NSDictionary class]]
    ? [[notification userInfo] objectForKey: GnomeThemeTrellisDialogPanelKey]
    : nil;
  if ([panel isKindOfClass: [NSWindow class]])
    {
      /* Only that dialog's part: an earlier dialog ending, or a second
	 DidEnd, leaves the dim under the others. */
      GnomeThemeDialogOverlayPanelEnded (overlay, panel);
    }
  else
    {
      /* No panel named: the old way, all of it goes. */
      GnomeThemeDialogOverlayRemove (overlay);
    }
}

/* A dialog that goes without Trellis's DidEnd: its panel closed directly,
   or its window closed under it. Either way the dim and the panel's
   background come back off. */
- (void) windowWillClose: (NSNotification *)notification
{
  NSWindow *closing = [notification object];
  NSEnumerator *e;
  NSWindow *window;

  if ([closing isKindOfClass: [NSWindow class]] == NO)
    {
      return;
    }
  e = [[NSApp windows] objectEnumerator];
  while ((window = [e nextObject]) != nil)
    {
      GnomeThemeDialogOverlay *overlay = GnomeThemeDialogOverlayOf (window);

      if (overlay == nil)
	{
	  continue;
	}
      if (window == closing)
	{
	  GnomeThemeDialogOverlayRemove (overlay);
	}
      else
	{
	  GnomeThemeDialogOverlayPanelEnded (overlay, closing);
	}
    }
}

/* The newest dialog's panel moved or changed size after it came up (a
   Trellis dialog refitting its content, or moved), or its window did:
   the shadow is drawn again where the panel is now, and the corners take
   the window as it is under it there, at its new size. Both come when the
   window server reports the change, which is when the panel's frame is
   the new one. Older panels keep the corners they took. */
- (void) windowFrameChanged: (NSNotification *)notification
{
  NSWindow *changed = [notification object];
  NSEnumerator *e;
  NSWindow *window;

  if ([changed isKindOfClass: [NSWindow class]] == NO)
    {
      return;
    }
  e = [[NSApp windows] objectEnumerator];
  while ((window = [e nextObject]) != nil)
    {
      GnomeThemeDialogOverlay *overlay = GnomeThemeDialogOverlayOf (window);

      if (overlay == nil || (window != changed && overlay->_panel != changed))
	{
	  continue;
	}
      [overlay setNeedsDisplay: YES];
      if (window == changed)
	{
	  /* The window itself: what is under every panel may have moved. */
	  GnomeThemeDialogPanelTakeDimAll (overlay);
	}
      else
	{
	  GnomeThemeDialogPanelTakeDim (overlay);
	}
    }
}

static GnomeThemeSheetOverlay *
GnomeThemeSheetOverlayOf (NSWindow *parent)
{
  NSEnumerator *e = [[[[parent contentView] superview] subviews]
		      objectEnumerator];
  NSView *view;

  while ((view = [e nextObject]) != nil)
    {
      if ([view isKindOfClass: [GnomeThemeSheetOverlay class]])
	{
	  return (GnomeThemeSheetOverlay *)view;
	}
    }
  return nil;
}

- (void) willBeginSheet: (NSNotification *)notification
{
  NSWindow *parent = [notification object];
  NSView *frameView;
  GnomeThemeSheetOverlay *overlay;

  if ([parent isKindOfClass: [NSWindow class]] == NO)
    {
      return;
    }
  frameView = [[parent contentView] superview];
  if (frameView == nil || GnomeThemeSheetOverlayOf (parent) != nil)
    {
      return;
    }
  overlay = [[GnomeThemeSheetOverlay alloc] initWithParent: parent];
  [frameView addSubview: overlay positioned: NSWindowAbove relativeTo: nil];
  /* An attached sheet's steps come through -sheet:revealed:inWindow:,
     the first (0) before anything is drawn; a sheet shown the old way gets
     the dim when the window is next drawn. */
  [overlay setNeedsDisplay: YES];
  RELEASE (overlay);
}

- (void) didEndSheet: (NSNotification *)notification
{
  NSWindow *parent = [notification object];
  GnomeThemeSheetOverlay *overlay;

  if ([parent isKindOfClass: [NSWindow class]] == NO)
    {
      return;
    }
  overlay = GnomeThemeSheetOverlayOf (parent);
  if (overlay != nil)
    {
      [overlay removeFromSuperview];
      [[[parent contentView] superview] setNeedsDisplay: YES];
    }
}
@end

/* The views under `view` that wait to be drawn, their dirty rects in the
   frame view's coordinates. The overlay itself is left out. */
static void
GnomeThemeDialogDimCollect (NSView *view, NSView *frameView, NSView *overlay,
			    Ivar invalidIvar, NSRect *dirty)
{
  NSEnumerator *e = [[view subviews] objectEnumerator];
  NSView *subview;

  while ((subview = [e nextObject]) != nil)
    {
      NSRect invalid;

      if (subview == overlay || [subview needsDisplay] == NO || [subview isHiddenOrHasHiddenAncestor])
	{
	  continue;
	}
      invalid = *(NSRect *)((char *)subview + ivar_getOffset (invalidIvar));
      if (NSIsEmptyRect (invalid) == NO)
	{
	  *dirty = NSUnionRect (*dirty, [frameView convertRect: invalid fromView: subview]);
	}
      GnomeThemeDialogDimCollect (subview, frameView, overlay, invalidIvar, dirty);
    }
}

@implementation GnomeTheme (Sheets)

/* Each step of an attached sheet's slide (libs-gui calls it before the
   backend shows the step): the dim and shadow are drawn for it now, into
   the parent's buffer, which the backend shows with the sheet. */
- (void) sheet: (NSWindow *)sheet
      revealed: (CGFloat)fraction
      inWindow: (NSWindow *)parent
{
  GnomeThemeSheetOverlay *overlay = GnomeThemeSheetOverlayOf (parent);

  if (overlay == nil)
    {
      return;
    }
  overlay->_shown = MAX (0, MIN (1, fraction));
  [overlay setNeedsDisplay: YES];
  [parent displayIfNeeded];
}

/* libs-gui sends a view's dirty rect only up to its first opaque
   ancestor: an opaque view under a dialog's dim, or the toolbar in its
   own row, would repaint without the dim over it. For a window with a
   dialog's dim (and only then), those rects go to the frame view first,
   so the pass repaints the frame view, what is under the dim and then
   the dim, once, in them. The frame view is opaque, so the dim never
   goes over pixels already dimmed. */
/* Per window, held by the window itself so it goes with it (a table
   keyed by its address outlived a closed window and could hand its state
   to the next window made there): what its own nested pass drew plainly,
   waiting for the outer pass to end; and whether the pass now running is
   that repair. */
static char GnomeThemeDimPendingKey;
static char GnomeThemeDimRepairKey;
/* The windows whose pass is running: a view that asks its own window to
   display while being drawn gets the plain pass, so nothing is gathered
   mid-draw, but another window's pass started from inside this one is
   repaired as usual. */
static NSHashTable *GnomeThemeDimActive = NULL;
/* A view drawn outside its window's pass (its own -display, or the frame
   view's -displayIfNeeded), per window, kept on the window: the outermost
   such call's view, while it runs; what other views drawn inside it drew
   (in the frame view's coordinates), repaired with it; and whether the
   repair itself is drawing. */
static char GnomeThemeDimDirectOuterKey;
static char GnomeThemeDimDirectBatchKey;
static char GnomeThemeDimDirectRepairingKey;

- (void) _overrideNSWindowMethod_displayIfNeeded
{
  typedef void (*DisplayIfNeededIMP)(id, SEL);
  /* NSView's _invalidRect, used only if the runtime says it's an NSRect:
     otherwise every window gets the plain pass. */
  static Ivar invalidIvar = NULL;
  static BOOL invalidIvarChecked = NO;
  DisplayIfNeededIMP originalIMP
    = (DisplayIfNeededIMP)GnomeThemeOriginalMethod (_cmd, self, [NSWindow class]);
  NSWindow *window = (NSWindow *)self;
  NSRect passDirty;

  if (originalIMP == NULL)
    {
      return;
    }
  if (invalidIvarChecked == NO)
    {
      Ivar ivar = class_getInstanceVariable ([NSView class], "_invalidRect");
      const char *type = (ivar != NULL) ? ivar_getTypeEncoding (ivar) : NULL;

      invalidIvar = (type != NULL && strcmp (type, @encode (NSRect)) == 0) ? ivar : NULL;
      invalidIvarChecked = YES;
    }
  if (GnomeThemeDimActive == NULL)
    {
      GnomeThemeDimActive = NSCreateHashTable (NSNonOwnedPointerHashCallBacks, 4);
    }
  if (invalidIvar == NULL || [window viewsNeedDisplay] == NO)
    {
      originalIMP (self, _cmd);
      return;
    }
  if (NSHashGet (GnomeThemeDimActive, self) != NULL)
    {
      /* Its own pass is running: this one draws plainly. Note what it will
	 draw (only reading, nothing is marked mid-draw), to be repaired
	 once the outer pass is over. */
      NSView *frameView = [[window contentView] superview];
      GnomeThemeDialogOverlay *overlay = (frameView != nil) ? GnomeThemeDialogOverlayOf (window) : nil;

      if (overlay != nil)
	{
	  NSRect dirty = NSZeroRect;
	  NSValue *before = objc_getAssociatedObject (self, &GnomeThemeDimPendingKey);

	  GnomeThemeDialogDimCollect (frameView, frameView, overlay, invalidIvar, &dirty);
	  if (before != nil)
	    {
	      dirty = NSUnionRect (dirty, [before rectValue]);
	    }
	  if (NSIsEmptyRect (dirty) == NO)
	    {
	      objc_setAssociatedObject (self, &GnomeThemeDimPendingKey,
					[NSValue valueWithRect: dirty], OBJC_ASSOCIATION_RETAIN);
	    }
	}
      originalIMP (self, _cmd);
      return;
    }
  NSHashInsert (GnomeThemeDimActive, self);
  /* Everything from here, gathering included, inside the handler: an
     exception leaves this window's mark behind for no one. */
  passDirty = NSZeroRect;
  NS_DURING
    {
      NSView *frameView = [[window contentView] superview];
      GnomeThemeDialogOverlay *overlay = (frameView != nil) ? GnomeThemeDialogOverlayOf (window) : nil;

      if (overlay != nil)
	{
	  NSRect dirty = NSZeroRect;

	  GnomeThemeDialogDimCollect (frameView, frameView, overlay, invalidIvar, &dirty);
	  dirty = NSIntersectionRect (dirty, [frameView bounds]);
	  if (NSIsEmptyRect (dirty) == NO)
	    {
	      [frameView setNeedsDisplayInRect: dirty];
	    }
	  passDirty = dirty;
	}
      originalIMP (self, _cmd);
    }
  NS_HANDLER
    {
      NSHashRemove (GnomeThemeDimActive, self);
      objc_setAssociatedObject (self, &GnomeThemeDimPendingKey, nil, OBJC_ASSOCIATION_RETAIN);
      objc_setAssociatedObject (self, &GnomeThemeDimRepairKey, nil, OBJC_ASSOCIATION_RETAIN);
      [localException raise];
    }
  NS_ENDHANDLER
  NSHashRemove (GnomeThemeDimActive, self);
  /* What a nested pass drew plainly: marked now that the pass is over,
     and drawn, dimmed, in the window's next ordinary display. At most one
     such repair in a row: if the repair's own pass leaves more (a view
     that nests on every draw), it's dropped, so nothing loops. The rect
     is autoreleased, not released after the mark, so a mark that raises
     doesn't leave it behind. */
  {
    NSValue *left = AUTORELEASE (RETAIN (objc_getAssociatedObject (self, &GnomeThemeDimPendingKey)));
    BOOL wasRepair = (objc_getAssociatedObject (self, &GnomeThemeDimRepairKey) != nil);

    objc_setAssociatedObject (self, &GnomeThemeDimPendingKey, nil, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject (self, &GnomeThemeDimRepairKey, nil, OBJC_ASSOCIATION_RETAIN);
    if (left != nil && wasRepair == NO && GnomeThemeDialogOverlayOf (window) != nil)
      {
	NSView *frameView = [[window contentView] superview];

	[frameView setNeedsDisplayInRect: NSIntersectionRect ([left rectValue], [frameView bounds])];
	objc_setAssociatedObject (self, &GnomeThemeDimRepairKey,
				  [NSNumber numberWithBool: YES], OBJC_ASSOCIATION_RETAIN);
      }
  }
  /* What repainted under a panel's corners: they show the window as it is
     now (read back after the pass, so dimmed and shadowed). */
  if (NSIsEmptyRect (passDirty) == NO)
    {
      GnomeThemeDialogOverlay *overlay = GnomeThemeDialogOverlayOf (window);
      NSView *frameView = [[window contentView] superview];
      NSArray *panels = (overlay != nil) ? [NSArray arrayWithArray: overlay->_panels] : nil;
      NSUInteger i;

      for (i = 0; i < [panels count]; i++)
	{
	  NSWindow *panel = [panels objectAtIndex: i];
	  NSRect frame = [panel frame];
	  NSPoint origin = [window convertScreenToBase: frame.origin];
	  NSRect under = [frameView convertRect: NSMakeRect (origin.x, origin.y, NSWidth (frame), NSHeight (frame))
				       fromView: nil];

	  if (NSIntersectsRect (under, passDirty))
	    {
	      GnomeThemeDialogPanelTakeDimFor (overlay, panel);
	    }
	}
    }
}

/* A view drawn outside its window's pass: its own -display or
   -displayRect:, or the frame view's -displayIfNeeded (libs-gui's
   orderWindow: calls it). It draws without the dim over it, so the frame
   view is drawn again in what it drew, dim included, before the window
   flushes: the window's flush is held from the start, so no frame with
   the plain pixels reaches the screen. Views drawn inside it are repaired
   with it: its own subviews (inside what it drew) and other views of the
   window a drawRect: displays (added to the batch). Another window's draw
   from inside this one is that window's own. The caller's own flush hold,
   if any, is kept: only ours is released, and the flush goes through
   -flushWindowIfNeeded. Drawing into another context (a cache, printing)
   is left alone. */
static NSRect
GnomeThemeDimDrawnRect (NSView *view, NSRect rect, NSView *frameView)
{
  return NSIntersectionRect ([frameView convertRect: NSIntersectionRect (rect, [view visibleRect]) fromView: view],
                             [frameView bounds]);
}

- (void) _overrideNSViewMethod_displayRectIgnoringOpacity: (NSRect)rect
						inContext: (NSGraphicsContext *)context
{
  typedef void (*DisplayIMP)(id, SEL, NSRect, NSGraphicsContext *);
  DisplayIMP originalIMP = (DisplayIMP)GnomeThemeOriginalMethod (_cmd, self, [NSView class]);
  NSView *view = (NSView *)self;
  NSWindow *window;
  NSView *frameView;
  NSView *outer;
  GnomeThemeDialogOverlay *overlay;
  BOOL repairable;
  NSRect batch;

  if (originalIMP == NULL)
    {
      return;
    }
  window = [view window];
  if (window == nil
    || (GnomeThemeDimActive != NULL && NSHashGet (GnomeThemeDimActive, window) != NULL)
    || (context != nil && context != [window graphicsContext]))
    {
      originalIMP (self, _cmd, rect, context);
      return;
    }
  frameView = [[window contentView] superview];
  outer = [objc_getAssociatedObject (window, &GnomeThemeDimDirectOuterKey) nonretainedObjectValue];
  if (outer != nil)
    {
      /* Inside this window's outermost direct draw. */
      originalIMP (self, _cmd, rect, context);
      if (frameView != nil && view != frameView && [view isDescendantOf: frameView]
        && [view isDescendantOf: outer] == NO)
        {
          NSRect drawn = GnomeThemeDimDrawnRect (view, rect, frameView);

          if (NSIsEmptyRect (drawn))
            {
              return;
            }
          if (objc_getAssociatedObject (window, &GnomeThemeDimDirectRepairingKey) != nil)
            {
              /* Drawn by the repair's own drawRect: calls, outside it:
                 the next ordinary pass, once. */
              [frameView setNeedsDisplayInRect: drawn];
              return;
            }
          batch = [objc_getAssociatedObject (window, &GnomeThemeDimDirectBatchKey) rectValue];
          batch = NSIsEmptyRect (batch) ? drawn : NSUnionRect (batch, drawn);
          objc_setAssociatedObject (window, &GnomeThemeDimDirectBatchKey,
                                    [NSValue valueWithRect: batch], OBJC_ASSOCIATION_RETAIN);
        }
      return;
    }
  overlay = (frameView != nil) ? GnomeThemeDialogOverlayOf (window) : nil;
  if (overlay == nil)
    {
      /* No dim on this window: nothing to repair. */
      originalIMP (self, _cmd, rect, context);
      return;
    }
  /* The outermost draw outside the pass on a window with a dim, even when
     it isn't one to repair (the frame view itself, as -[NSWindow display]
     draws it, dim included): the views it draws are inside it. */
  repairable = (view != frameView && [view isDescendantOf: frameView] && [view isDescendantOf: overlay] == NO);
  RETAIN (window);
  RETAIN (frameView);
  [window disableFlushWindow];
  objc_setAssociatedObject (window, &GnomeThemeDimDirectOuterKey,
                            [NSValue valueWithNonretainedObject: view], OBJC_ASSOCIATION_RETAIN);
  NS_DURING
    {
      originalIMP (self, _cmd, rect, context);
      batch = [objc_getAssociatedObject (window, &GnomeThemeDimDirectBatchKey) rectValue];
      objc_setAssociatedObject (window, &GnomeThemeDimDirectBatchKey, nil, OBJC_ASSOCIATION_RETAIN);
      if (repairable)
        {
          NSRect drawn = GnomeThemeDimDrawnRect (view, rect, frameView);

          batch = NSIsEmptyRect (batch) ? drawn : NSUnionRect (batch, drawn);
        }
      /* The dim may have gone while it drew (the dialog ended): asked
         again. The repair draws the frame view, which is the outer view
         now, so its subviews aren't counted again. */
      if (NSIsEmptyRect (batch) == NO && GnomeThemeDialogOverlayOf (window) != nil
        && [frameView window] == window)
        {
          objc_setAssociatedObject (window, &GnomeThemeDimDirectOuterKey,
                                    [NSValue valueWithNonretainedObject: frameView], OBJC_ASSOCIATION_RETAIN);
          objc_setAssociatedObject (window, &GnomeThemeDimDirectRepairingKey,
                                    [NSNumber numberWithBool: YES], OBJC_ASSOCIATION_RETAIN);
          [frameView displayRectIgnoringOpacity: batch inContext: context];
        }
    }
  NS_HANDLER
    {
      objc_setAssociatedObject (window, &GnomeThemeDimDirectOuterKey, nil, OBJC_ASSOCIATION_RETAIN);
      objc_setAssociatedObject (window, &GnomeThemeDimDirectBatchKey, nil, OBJC_ASSOCIATION_RETAIN);
      objc_setAssociatedObject (window, &GnomeThemeDimDirectRepairingKey, nil, OBJC_ASSOCIATION_RETAIN);
      [window enableFlushWindow];
      AUTORELEASE (frameView);
      AUTORELEASE (window);
      [localException raise];
    }
  NS_ENDHANDLER
  objc_setAssociatedObject (window, &GnomeThemeDimDirectOuterKey, nil, OBJC_ASSOCIATION_RETAIN);
  objc_setAssociatedObject (window, &GnomeThemeDimDirectRepairingKey, nil, OBJC_ASSOCIATION_RETAIN);
  [window enableFlushWindow];
  [window flushWindowIfNeeded];
  RELEASE (frameView);
  RELEASE (window);
}
@end

void
GnomeThemeSheetsStart (void)
{
  NSNotificationCenter *center = [NSNotificationCenter defaultCenter];

  if (observer != nil)
    {
      return;
    }
  observer = [GnomeThemeSheetObserver new];
  [center addObserver: observer
	     selector: @selector(willBeginSheet:)
		 name: NSWindowWillBeginSheetNotification
	       object: nil];
  [center addObserver: observer
	     selector: @selector(didEndSheet:)
		 name: NSWindowDidEndSheetNotification
	       object: nil];
  [center addObserver: observer
	     selector: @selector(trellisDialogWillShow:)
		 name: GnomeThemeTrellisDialogWillShow
	       object: nil];
  [center addObserver: observer
	     selector: @selector(trellisDialogDidEnd:)
		 name: GnomeThemeTrellisDialogDidEnd
	       object: nil];
  [center addObserver: observer
	     selector: @selector(windowWillClose:)
		 name: NSWindowWillCloseNotification
	       object: nil];
  [center addObserver: observer
	     selector: @selector(windowFrameChanged:)
		 name: NSWindowDidMoveNotification
	       object: nil];
  [center addObserver: observer
	     selector: @selector(windowFrameChanged:)
		 name: NSWindowDidResizeNotification
	       object: nil];
}

/* GNOME's settings changed (a dark switch, high contrast, the accent):
   the dim is drawn live, but a dialog panel's corners hold what the
   window showed when they were read (#2392 R1). Read again, every panel
   of every dimmed window, once the theme has reloaded its palette and
   marked the windows: called last from -desktopSettingsDidChange:, not
   from an observer of its notification, which could run first. The
   read-back draws the window before reading. */
void
GnomeThemeSheetsDesktopSettingsChanged (void)
{
  NSEnumerator *e = [[NSApp windows] objectEnumerator];
  NSWindow *window;

  while ((window = [e nextObject]) != nil)
    {
      GnomeThemeDialogOverlay *overlay = GnomeThemeDialogOverlayOf (window);

      if (overlay != nil && [overlay->_panels count] > 0)
	{
	  [overlay setNeedsDisplay: YES];
	  [[[window contentView] superview] setNeedsDisplay: YES];
	  GnomeThemeDialogPanelTakeDimAll (overlay);
	}
    }
}

void
GnomeThemeSheetsStop (void)
{
  NSEnumerator *e;
  NSWindow *window;

  if (observer != nil)
    {
      [[NSNotificationCenter defaultCenter] removeObserver: observer];
      DESTROY (observer);
    }
  /* A sheet open while the theme goes: its DidEndSheet will come to no
     one, and nothing else takes the overlay out of its window (libs-gui
     keeps the frame view on a theme switch), so it would stay dimmed. */
  e = [[NSApp windows] objectEnumerator];
  while ((window = [e nextObject]) != nil)
    {
      GnomeThemeSheetOverlay *overlay = GnomeThemeSheetOverlayOf (window);
      GnomeThemeDialogOverlay *dim = GnomeThemeDialogOverlayOf (window);

      if (overlay != nil)
	{
	  [overlay removeFromSuperview];
	  [[[window contentView] superview] setNeedsDisplay: YES];
	}
      if (dim != nil)
	{
	  GnomeThemeDialogOverlayRemove (dim);
	}
    }
}
