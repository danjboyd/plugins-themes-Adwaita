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

/* Header-bar decoration view and window lifetime, synthetic windows only.
   Usage: lifetime CASE   (one case per process) */
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <objc/runtime.h>
#include <string.h>

static int windowsFreed, viewsFreed, failures;
#define CHECK(c, ...) do { BOOL ok_ = (c); if (!ok_) failures++; \
  printf("%s: ", ok_ ? "ok" : "FAIL"); printf(__VA_ARGS__); printf("\n"); fflush(stdout); } while (0)

@interface Canary : NSObject @end
@implementation Canary
- (void) dealloc { viewsFreed++; [super dealloc]; }
@end
@interface ProbeWindow : NSWindow @end
@implementation ProbeWindow
- (void) dealloc { windowsFreed++; [super dealloc]; }
@end
@interface NSView (Probe)
- (BOOL) isMaximized;
- (void) toggleMaximized: (id)s;
- (void) updateRects;
- (void) updateShadow;
- (void) _viewWillMoveToWindow: (NSWindow *)w;
- (void) _viewDidMoveToWindow;
@end

static char key;
static NSView *Frame(NSWindow *w) { return [[w contentView] superview]; }
static ProbeWindow *Make(BOOL release)
{
  ProbeWindow *w = [[ProbeWindow alloc] initWithContentRect: NSMakeRect (60, 60, 320, 200)
    styleMask: NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
    backing: NSBackingStoreBuffered defer: NO];
  Canary *c = [Canary new];
  [w setReleasedWhenClosed: release];
  [w setTitle: @"Synthetic"];
  if (strcmp (class_getName ([Frame (w) class]), "GnomeThemeHeaderBarDecorationView"))
    { printf ("FAIL: not the theme's frame view: %s\n", class_getName ([Frame (w) class])); exit (2); }
  objc_setAssociatedObject (Frame (w), &key, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [c release];
  return w;
}
static void Spin(double s)
{
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow: s];
  NSEvent *e;
  while ((e = [NSApp nextEventMatchingMask: NSAnyEventMask untilDate: end inMode: NSDefaultRunLoopMode dequeue: YES]))
    [NSApp sendEvent: e];
}
static void Show(NSWindow *w) { [w makeKeyAndOrderFront: nil]; Spin (0.05); [w resetCursorRects]; }

/* Keeps a closed window's frame view past the window, as anything that
   retains a view may, and returns it (owned). */
static NSView *Orphan(void)
{
  NSView *v;
  NSAutoreleasePool *p = [NSAutoreleasePool new];
  ProbeWindow *w = Make (YES);
  v = [Frame (w) retain];
  printf ("frame view class %s\n", class_getName ([v class]));
  Show (w);
  [w close];
  Spin (0.05);
  [p drain];
  CHECK (windowsFreed == 1, "window freed while its frame view is held (%d)", windowsFreed);
  CHECK ([v window] == nil, "-window is nil");
  return v;
}

static void Plain(BOOL viaButton)
{
  int i, n = 25;
  for (i = 0; i < n; i++)
    {
      NSAutoreleasePool *p = [NSAutoreleasePool new];
      ProbeWindow *w = Make (YES);
      Show (w);
      [w invalidateCursorRectsForView: Frame (w)];  /* leaves an update pending */
      if (viaButton) [[w standardWindowButton: NSWindowCloseButton] performClick: nil];
      else [w close];
      Spin (0.02);
      [p drain];
    }
  Spin (0.1);
  CHECK (windowsFreed == n, "windows freed %d of %d", windowsFreed, n);
  if (getenv ("NSZombieEnabled") == NULL)
    CHECK (viewsFreed == n, "frame views freed %d of %d (no retain cycle)", viewsFreed, n);
}

static void Reopen(void)
{
  NSAutoreleasePool *p = [NSAutoreleasePool new];
  ProbeWindow *w = Make (NO);
  NSView *v = Frame (w);
  NSRect before;
  int i;
  for (i = 0; i < 10; i++)
    { Show (w); [v resetCursorRects]; [w close]; [v resetCursorRects]; Spin (0.02); }
  Show (w);
  CHECK ([w isVisible] && windowsFreed == 0, "reopened after 10 closes");
  before = [w frame];
  CHECK (![v isMaximized], "not maximised");
  [v toggleMaximized: nil]; Spin (0.05); [w resetCursorRects];
  CHECK ([v isMaximized], "maximised");
  [v toggleMaximized: nil]; Spin (0.05); [w resetCursorRects];
  CHECK (![v isMaximized] && NSEqualRects (before, [w frame]), "restored to its frame");
  [w close]; [w release]; Spin (0.05);
  [p drain];
  CHECK (windowsFreed == 1, "window freed once");
  if (getenv ("NSZombieEnabled") == NULL) CHECK (viewsFreed == 1, "frame view freed");
}

/* The frame view's own (unretained) window, which it resizes and titles. */
static NSWindow *Own(NSView *v)
{
  return *(NSWindow **)((char *)v + ivar_getOffset (class_getInstanceVariable ([v class], "window")));
}
static NSUInteger Edge(NSView *v)  /* a point on the left edge is the frame's while it can resize */
{
  return [v hitTest: NSMakePoint (1, 60)] == v;
}

/* A live window's frame view taken off its window and put back: directly,
   as NSView does it, or by way of another window's view tree. */
static void Detach(BOOL embed)
{
  NSAutoreleasePool *p = [NSAutoreleasePool new];
  ProbeWindow *w = Make (NO), *other = embed ? Make (NO) : nil;
  NSView *v = Frame (w);
  Show (w);
  CHECK (Own (v) == w && Edge (v), "attached: has its window, resizes");
  if (embed)
    {
      [[other contentView] addSubview: v];
      printf ("info: in another window, its own window is %s\n", Own (v) == w ? "still the first" : Own (v) == other ? "the other" : "nil");
      [v removeFromSuperview];
    }
  else
    { [v _viewWillMoveToWindow: nil]; [v _viewDidMoveToWindow]; }
  printf ("info: detached, its own window is %s\n", Own (v) == w ? "still set" : "nil");
  [v resetCursorRects]; [v isMaximized]; [v updateShadow];
  [v _viewWillMoveToWindow: w]; [v _viewDidMoveToWindow];
  [w resetCursorRects];
  CHECK ([v window] == w, "reattached: -window is back");
  CHECK (Own (v) == w, "reattached: its own window is back");
  CHECK (Edge (v), "reattached: resizes again");
  [v toggleMaximized: nil]; Spin (0.05);
  CHECK ([v isMaximized], "reattached: maximises");
  [w close]; [w release]; [other close]; [other release]; Spin (0.05);
  [p drain];
  CHECK (windowsFreed == 1 + embed, "windows freed (%d)", windowsFreed);
  if (getenv ("NSZombieEnabled") == NULL) CHECK (viewsFreed == 1 + embed, "frame views freed (%d)", viewsFreed);
}

int main(int argc, const char **argv)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  const char *c = argc > 1 ? argv[1] : "plain";
  [NSApplication sharedApplication];
  setvbuf (stdout, NULL, _IOLBF, 0);
  printf ("theme %s\n", [[[[GSTheme theme] bundle] bundlePath] UTF8String]);
  if (!strcmp (c, "plain")) Plain (NO);
  else if (!strcmp (c, "button")) Plain (YES);
  else if (!strcmp (c, "reopen")) Reopen ();
  else if (!strcmp (c, "detach")) Detach (NO);
  else if (!strcmp (c, "embed")) Detach (YES);
  else
    {
      NSView *v = Orphan ();
      if (!strcmp (c, "cursor")) [v resetCursorRects];
      else if (!strcmp (c, "maximized")) CHECK (![v isMaximized], "isMaximized is NO without a window");
      else if (!strcmp (c, "shadow")) [v updateShadow];
      else if (!strcmp (c, "layout")) [v setFrameSize: NSMakeSize (400, 300)];
      else if (!strcmp (c, "hit")) [v hitTest: NSMakePoint (1, 1)];
      CHECK (YES, "%s on a frame view without a window", c);
      [v release];
      if (getenv ("NSZombieEnabled") == NULL) CHECK (viewsFreed == 1, "frame view freed");
    }
  printf ("%s %s\n", failures ? "FAILED" : "PASSED", c);
  [pool drain];
  return failures != 0;
}
