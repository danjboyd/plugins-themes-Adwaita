/*
   Copyright (C) 2026 Daniel Boyd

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

/* The theme's pop-up title state across a nested draw, a draw that raises,
   and a choice from the open menu.
   and an icon-only pull-down that asked for no arrow.
   Usage: PopUpDrawState   (prints PASS/FAIL lines; exit 1 on any FAIL) */
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#include <dlfcn.h>

static NSFont *(*TitleFont)(void);
static int failures;
static NSPopUpButtonCell *innerCell;
static NSFont *seenDuringOuter, *seenAfterInner;
static BOOL raiseInImage;

static void Check(BOOL ok, const char *what)
{
  fprintf (stderr, "%s %s\n", ok ? "PASS" : "FAIL", what);
  if (!ok) failures++;
}

static void Spin(double s)
{
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: s]; NSEvent *e;
  while ([end timeIntervalSinceNow] > 0
    && (e = [NSApp nextEventMatchingMask: NSAnyEventMask untilDate: end inMode: NSDefaultRunLoopMode dequeue: YES]))
    [NSApp sendEvent: e];
}

/* An outer pop-up cell whose item image is drawn by drawing another pop-up
   cell (a nested draw), or which raises there. */
@interface OuterCell : NSPopUpButtonCell @end
@implementation OuterCell
- (void) drawImageWithFrame: (NSRect)f inView: (NSView *)v
{
  if (raiseInImage)
    [NSException raise: @"ProbeRaise" format: @"raised inside a pop-up's draw"];
  if (innerCell != nil)
    {
      seenDuringOuter = TitleFont ? TitleFont () : nil;
      [innerCell drawInteriorWithFrame: NSMakeRect (0, 0, 120, 30) inView: v];
      seenAfterInner = TitleFont ? TitleFont () : nil;
    }
  [super drawImageWithFrame: f inView: v];
}
@end

/* A plain menu item cell drawn into an image, for comparing. */
static NSData *ItemPixels(NSMenuItemCell *c, NSView *v)
{
  NSBitmapImageRep *r; NSData *d;
  [v lockFocus];
  [[NSColor whiteColor] set];
  NSRectFill (NSMakeRect (0, 0, 200, 24));
  [c drawWithFrame: NSMakeRect (0, 0, 200, 24) inView: v];
  r = [[NSBitmapImageRep alloc] initWithFocusedViewRect: NSMakeRect (0, 0, 200, 24)];
  [v unlockFocus];
  d = [r TIFFRepresentation];
  return d;
}

@interface Target : NSObject { @public int fired; } @end
@implementation Target
- (void) chose: (id)sender { fired++; }
@end

int main(int argc, char **argv)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  NSWindow *w;
  NSView *canvas;
  NSPopUpButton *outer, *p;
  NSMenuItem *plainItem;
  NSMenuItemCell *plainCell;
  NSData *before, *after;
  Target *t;
  BOOL raised = NO;

  [NSApplication sharedApplication];
  TitleFont = (NSFont *(*)(void))dlsym (RTLD_DEFAULT, "GnomeThemePopUpTitleFont");
  fprintf (stderr, "theme %s, GnomeThemePopUpTitleFont %s\n",
           [[[GSTheme theme] name] UTF8String], TitleFont ? "found" : "missing");

  w = [[NSWindow alloc] initWithContentRect: NSMakeRect (100, 300, 400, 260)
                                  styleMask: NSTitledWindowMask backing: NSBackingStoreBuffered defer: NO];
  canvas = [[NSView alloc] initWithFrame: NSMakeRect (0, 200, 200, 24)];
  [[w contentView] addSubview: canvas];
  [NSPopUpButton setCellClass: [OuterCell class]];
  outer = [[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 150, 200, 34) pullsDown: NO];
  [NSPopUpButton setCellClass: [NSPopUpButtonCell class]];
  [outer addItemsWithTitles: [NSArray arrayWithObjects: @"Outer", @"Two", nil]];
  [[outer itemAtIndex: 0] setImage: [NSImage imageNamed: @"common_Nibble"]];
  [[w contentView] addSubview: outer];

  innerCell = [[NSPopUpButtonCell alloc] initTextCell: @"" pullsDown: NO];
  [innerCell addItemsWithTitles: [NSArray arrayWithObjects: @"Inner", nil]];
  [innerCell setFont: [NSFont systemFontOfSize: 9]];

  plainItem = [[NSMenuItem alloc] initWithTitle: @"An ordinary menu item, long enough to be cut" action: NULL keyEquivalent: @""];
  [plainItem setImage: [NSImage imageNamed: @"common_Nibble"]];
  plainCell = [NSMenuItemCell new];
  [plainCell setMenuItem: plainItem];

  t = [Target new];
  p = [[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 100, 200, 34) pullsDown: NO];
  [p addItemsWithTitles: [NSArray arrayWithObjects: @"First", @"Second", @"Third", nil]];
  [p setTarget: t];
  [p setAction: @selector(chose:)];
  [[w contentView] addSubview: p];

  [w makeKeyAndOrderFront: nil];
  Spin (1.0);

  /* 1. Nested: the outer title's font survives the inner pop-up's draw. */
  [outer display];
  Check (seenDuringOuter != nil, "outer pop-up's title font is set while it draws");
  Check (seenAfterInner == seenDuringOuter, "outer title font unchanged after a nested pop-up draw");
  Check (TitleFont == NULL || TitleFont () == nil, "title font cleared once the outer draw ends");

  /* 2. Raises: the state is put back, and an ordinary menu item draws as
     it did before. */
  innerCell = nil;
  before = ItemPixels (plainCell, canvas);
  raiseInImage = YES;
  NS_DURING
    [outer display];
  NS_HANDLER
    raised = [[localException name] isEqualToString: @"ProbeRaise"];
  NS_ENDHANDLER
  raiseInImage = NO;
  Check (raised, "the raise reached the caller");
  Check (TitleFont == NULL || TitleFont () == nil, "title font cleared after a draw that raised");
  Check ([[outer cell] arrowPosition] != NSPopUpNoArrow, "arrow position restored after a draw that raised");
  after = ItemPixels (plainCell, canvas);
  Check ([before isEqual: after], "an ordinary menu item draws the same after the raise");

  /* 3. A choice from the open menu. */
  [[p cell] attachPopUpWithFrame: [p bounds] inView: p];
  Spin (0.8);
  [[p menu] performActionForItemAtIndex: 2];
  [[p cell] dismissPopUp];
  Spin (0.8);
  Check ([p indexOfSelectedItem] == 2, "choosing Third from the open menu selects it");
  Check (t->fired == 1, "the choice sends the action once");
  Check ([[p titleOfSelectedItem] isEqualToString: @"Third"], "the button's title is Third");

  /* 4. An icon-only pull-down that asked for no arrow (Trellis's
     <button kind="menu" icon="more">): no chevron, the icon in the middle. */
  {
    NSPopUpButton *m = [[NSPopUpButton alloc] initWithFrame: NSMakeRect (240, 150, 34, 34) pullsDown: YES];
    NSBitmapImageRep *r;
    NSInteger x, y, minX = 99, maxX = -1, minY = 99, maxY = -1;

    [m addItemsWithTitles: [NSArray arrayWithObjects: @"", @"Not worth my attention", nil]];
    [[m itemAtIndex: 0] setImage: [NSImage imageNamed: @"common_Close"]];
    [[m cell] setImagePosition: NSImageOnly];
    [[m cell] setArrowPosition: NSPopUpNoArrow];
    [m setBordered: NO];
    [[w contentView] addSubview: m];
    [m display];
    [m lockFocus];
    r = [[NSBitmapImageRep alloc] initWithFocusedViewRect: [m bounds]];
    [m unlockFocus];
    for (y = 0; y < [r pixelsHigh]; y++)
      for (x = 0; x < [r pixelsWide]; x++)
        if ([[[r colorAtX: x y: y] colorUsingColorSpaceName: NSCalibratedWhiteColorSpace] whiteComponent] < 0.5)
          {
            minX = MIN (minX, x); maxX = MAX (maxX, x);
            minY = MIN (minY, y); maxY = MAX (maxY, y);
          }
    fprintf (stderr, "icon menu: dark pixels %ld..%ld x %ld..%ld of %ld x %ld\n",
             (long)minX, (long)maxX, (long)minY, (long)maxY, (long)[r pixelsWide], (long)[r pixelsHigh]);
    Check (maxX >= 0, "an icon-only menu button draws its icon");
    Check (maxX >= 0 && labs ((minX + maxX) - ([r pixelsWide] - 1)) <= 2,
           "an icon-only menu button's icon is centred, with no chevron beside it");
  }

  fprintf (stderr, "%s\n", failures ? "RESULT FAIL" : "RESULT PASS");
  [pool release];
  return failures ? 1 : 0;
}
