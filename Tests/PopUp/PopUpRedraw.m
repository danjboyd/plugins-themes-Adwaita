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

/* Idle redraws of one pop-up button, synthetic window only.
   Usage: popupidle CASE SECONDS     counts after a 1.5 s settle */
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#include <string.h>
static int inDraw, duringDraw, invalidations, draws, otherDraws, otherInvalidations; static BOOL counting; static NSString *firstStack;
@interface ProbePopUp : NSPopUpButton @end
@implementation ProbePopUp
- (void) setNeedsDisplayInRect: (NSRect)r
{
  if (counting) { invalidations++; if (inDraw) duringDraw++; if (inDraw && !firstStack) firstStack = [[[NSThread callStackSymbols] description] retain]; }
  [super setNeedsDisplayInRect: r];
}
- (void) drawRect: (NSRect)r { if (counting) draws++; inDraw++; [super drawRect: r]; inDraw--; }
@end
/* A push button beside it: redraws that aren't the pop-up's doing show here too. */
@interface Control : NSButton @end
@implementation Control
- (void) setNeedsDisplayInRect: (NSRect)r { if (counting) otherInvalidations++; [super setNeedsDisplayInRect: r]; }
- (void) drawRect: (NSRect)r { if (counting) otherDraws++; [super drawRect: r]; }
@end
/* Something else in the window that really changes, ten times a second,
   well away from the pop-up: a label, as a clock or a progress count is. */
@interface Ticker : NSObject { @public NSTextField *label; int n; } @end
@implementation Ticker
- (void) tick: (NSTimer *)t { [label setStringValue: [NSString stringWithFormat: @"%d", ++n]]; }
@end
static void Spin(double s)
{
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: s]; NSEvent *e;
  while ([end timeIntervalSinceNow] > 0
    && (e = [NSApp nextEventMatchingMask: NSAnyEventMask untilDate: end inMode: NSDefaultRunLoopMode dequeue: YES]))
    [NSApp sendEvent: e];
}
/* The pop-up as it is on screen, for comparing builds and changes. */
static NSData *Shot(NSView *v, const char *c, const char *name)
{
  NSBitmapImageRep *r; NSData *d;
  [v lockFocus];
  r = [[NSBitmapImageRep alloc] initWithFocusedViewRect: [v bounds]];
  [v unlockFocus];
  d = [r representationUsingType: NSPNGFileType properties: nil];
  if (getenv ("SHOTS"))
    [d writeToFile: [NSString stringWithFormat: @"%s/%s.%s.png", getenv ("SHOTS"), c, name] atomically: NO];
  return d;
}
/* Each change must repaint, look different, and then leave it quiet. */
static int Changes(ProbePopUp *p, const char *c)
{
  const char *names[] = { "select", "title", "disable", "enable", "font", "image" };
  int i, bad = 0;
  for (i = 0; i < 6; i++)
    {
      NSData *was = Shot (p, c, "was"), *is; int d;
      draws = invalidations = duringDraw = 0; counting = YES;
      switch (i)
        {
          case 0: [p selectItemAtIndex: 1]; break;
          case 1: [[p itemAtIndex: 1] setTitle: @"Renamed"]; break;
          case 2: [p setEnabled: NO]; break;
          case 3: [p setEnabled: YES]; break;
          case 4: [p setFont: [NSFont systemFontOfSize: 18]]; break;
          case 5: [[p itemAtIndex: 1] setImage: [NSImage imageNamed: @"common_Close"]]; break;
        }
      Spin (0.4); d = draws; draws = 0; Spin (0.6); counting = NO;
      is = Shot (p, c, names[i]);
      printf ("  change %-8s %d draws, then %d; %s\n", names[i], d, draws, [was isEqual: is] ? "LOOKS THE SAME" : "repainted");
      bad += d < 1 || draws > 0 || [was isEqual: is];
    }
  return bad;
}
int main(int argc, const char **argv)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  const char *c = argc > 1 ? argv[1] : "plain"; double secs = argc > 2 ? atof (argv[2]) : 5;
  BOOL pull = strstr (c, "pull") != NULL;
  setvbuf (stdout, NULL, _IOLBF, 0);
  [NSApplication sharedApplication];
  NSWindow *w = [[NSWindow alloc] initWithContentRect: NSMakeRect (60, 60, 360, 160)
    styleMask: NSTitledWindowMask | NSClosableWindowMask backing: NSBackingStoreBuffered defer: NO];
  ProbePopUp *p = [[ProbePopUp alloc] initWithFrame: NSMakeRect (20, 90, 200, 34) pullsDown: pull];
  Control *b = [[Control alloc] initWithFrame: NSMakeRect (20, 30, 200, 34)];
  [b setTitle: @"Other"];
  [p addItemWithTitle: @"First"]; [p addItemWithTitle: @"Second"];
  if (strstr (c, "arrow"))  /* as an item archived in a Gorm file carries it */
    [[p itemAtIndex: 0] setImage: [NSImage imageNamed: pull ? @"common_3DArrowDown" : @"common_Nibble"]];
  if (strstr (c, "icon")) [[p itemAtIndex: 0] setImage: [NSImage imageNamed: @"common_Close"]];
  if (strstr (c, "bold")) [p setFont: [NSFont boldSystemFontOfSize: 0]];
  if (strstr (c, "keyfont")) [[p cell] setKeyEquivalentFont: [NSFont systemFontOfSize: 9]];
  if (strstr (c, "disabled")) [p setEnabled: NO];
  if (strstr (c, "long")) [[p itemAtIndex: 0] setTitle: @"A title much too long for this pop-up button"];
  if (strstr (c, "flat")) [p setBordered: NO];
  if (strstr (c, "empty")) [p removeAllItems];
  [[w contentView] addSubview: p]; [[w contentView] addSubview: b];
  if (strstr (c, "focus")) [w makeFirstResponder: p];
  Ticker *t = [Ticker new];
  if (strstr (c, "tick"))
    {
      t->label = [[NSTextField alloc] initWithFrame: NSMakeRect (290, 4, 60, 18)];
      [t->label setBezeled: NO]; [t->label setEditable: NO];
      [t->label setDrawsBackground: strstr (c, "clear") == NULL];
      [[w contentView] addSubview: t->label];
      [NSTimer scheduledTimerWithTimeInterval: 0.1 target: t selector: @selector (tick:) userInfo: nil repeats: YES];
    }
  if (strstr (c, "caret"))  /* an insertion point blinking in a text view */
    {
      NSTextView *tv = [[NSTextView alloc] initWithFrame: NSMakeRect (240, 60, 100, 60)];
      [[w contentView] addSubview: tv]; [w makeFirstResponder: tv];
    }
  if (strstr (c, "box"))
    {
      NSBox *box = [[NSBox alloc] initWithFrame: NSMakeRect (5, 70, 240, 80)];
      [[w contentView] addSubview: box]; [p retain]; [p removeFromSuperview];
      [p setFrameOrigin: NSMakePoint (5, 5)]; [box addSubview: p];
    }
  if (strstr (c, "two"))
    {
      NSPopUpButton *q = [[NSPopUpButton alloc] initWithFrame: NSMakeRect (230, 90, 100, 34) pullsDown: NO];
      [q addItemWithTitle: @"Another"]; [[w contentView] addSubview: q];
    }
  [w makeKeyAndOrderFront: nil];
  Spin (1.5);
  if (strstr (c, "focus"))  /* by Tab: the ring shows only for the keyboard */
    {
      [b setNextKeyView: p]; [p setNextKeyView: b]; [w makeFirstResponder: b];
      [NSApp sendEvent: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
        windowNumber: [w windowNumber] context: nil characters: @"\t" charactersIgnoringModifiers: @"\t"
        isARepeat: NO keyCode: 23]];
      Spin (0.5);
      if ([w firstResponder] != p) { printf ("FAIL: Tab didn't reach the pop-up\n"); return 2; }
    }
  Shot (p, c, "start");
  /* Drawn from its opaque ancestor, once, whatever happened before; then
     painted over itself once more, as a leftover redraw does. */
  if (getenv ("SHOTS"))
    {
      NSView *v = [p opaqueAncestor];
      [v displayRectIgnoringOpacity: [v convertRect: [p bounds] fromView: p]]; Shot (p, c, "clean");
      [p displayRectIgnoringOpacity: [p bounds]]; Shot (p, c, "over");
    }
  if (getenv ("CHANGES")) { printf ("%s [%s]\n", c, [[[GSTheme theme] name] UTF8String]); return Changes (p, c); }
  counting = YES;
  /* One asked-for redraw: should give 1 invalidation and 1 draw, and stop. */
  if (getenv ("POKE")) [p setNeedsDisplay: YES];
  Spin (secs); counting = NO;
  printf ("%-14s %4.0fs popup: %d invalidations, %d draws (%d invalidations while drawing); other button: %d, %d; ticks %d  [%s]\n", c, secs, invalidations, draws, duringDraw,
    otherInvalidations, otherDraws, t->n, [[[GSTheme theme] name] UTF8String]);
  if (firstStack && getenv ("STACK")) printf ("%s\n", [firstStack UTF8String]);
  [pool drain];
  return getenv ("POKE") ? draws != 1 || duringDraw : draws > 0 || invalidations > 0;
}
