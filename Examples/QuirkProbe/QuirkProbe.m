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

#import "QuirkProbe.h"
#import <GNUstepGUI/GSTheme.h>
#import <GNUstepGUI/GSDragView.h>
#import <GNUstepGUI/GSDisplayServer.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <math.h>

/* Defined with the pop-up checks; the menu bar checks before them use it too. */
static NSInteger QuirkProbeWarpSettled (NSPoint screenPoint);

/* Apple's tabbing API and the tab bar, from the tabbing code the theme
   builds in (#63); this libs-gui doesn't declare them. */
@interface NSWindow (QuirkProbeTabbing)
- (void) setTabbingIdentifier: (NSString *)identifier;
- (void) addTabbedWindow: (NSWindow *)window ordered: (NSWindowOrderingMode)ordered;
- (id) tabGroup;
@end

@interface NSObject (QuirkProbeTabBar)
- (NSRect) rectForTabAtIndex: (NSUInteger)index;
- (NSRect) closeButtonRectForTabAtIndex: (NSUInteger)index;
- (NSUInteger) numberOfTabs;
- (void) setSelectedWindow: (NSWindow *)window;
- (CGFloat) windowTabBarScrollFadeWidthForWindow: (NSWindow *)window;
- (void) drawWindowTabBarScrollFadeInRect: (NSRect)rect
                                     edge: (NSRectEdge)edge
                                   window: (NSWindow *)window;
@end

/* From the theme (GnomeThemeMenusAndData.m): a narrow menu bar's overflow
   button and the menu it shows. */
@interface NSMenuView (QuirkProbeMenuBarOverflow)
- (NSRect) gnomeThemeOverflowRect;
- (NSMenu *) gnomeThemeOverflowMenu;
@end

static NSString *QuirkProbeImageItem = @"ImageItem";
static NSString *QuirkProbeViewItem = @"ViewItem";
static NSString *QuirkProbePath =
  @"/home/user/OneDrive/Documents/AVeryLongFolderNameWithoutAnySpaces/file.txt";

/* Seconds to let windows lay out and draw before measuring. */
static const NSTimeInterval QuirkProbeSettleDelay = 0.8;

/* Stands in for libs-gui's coming -[NSButton(Cell) hasDestructiveAction]
   (Docs/design/destructive-button-api.md): a cell that says YES. */
@interface QuirkProbeDestructiveCell : NSButtonCell
@end

@implementation QuirkProbeDestructiveCell
- (BOOL) hasDestructiveAction
{
  return YES;
}
@end

/* Whether the run has GNOME's primary menu: -GnomeThemeMenuStyle primary,
   or no menu style at all with -ProbeMenuDefault YES (the theme's
   default). */
static BOOL
QuirkProbeUsesPrimaryMenu(void)
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString *style = [defaults stringForKey: @"GnomeThemeMenuStyle"];

  if (style == nil)
    {
      return [defaults boolForKey: @"ProbeMenuDefault"];
    }
  return [style isEqualToString: @"primary"];
}

/* A scroll view that says it has a vertical scroller even when its autohiding
   scroller is out of the view tree, as some libs-gui versions do. */
/* Records the widths -[NSScrollView contentSize] reports to an app that
   watches its clip view's frame, as apps that size their document from it
   do (plugins-themes-Adwaita#139). */
@interface QuirkProbeContentSizeWatcher : NSObject
{
@public
  NSScrollView *scrollView;
  NSMutableArray *widths;
}
- (void) clipFrameChanged: (NSNotification *)notification;
@end

@implementation QuirkProbeContentSizeWatcher
- (void) clipFrameChanged: (NSNotification *)notification
{
  [widths addObject: [NSNumber numberWithDouble: [scrollView contentSize].width]];
}
- (void) dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver: self];
  RELEASE (widths);
  [super dealloc];
}
@end

@interface QuirkProbeDetachedScrollerScrollView : NSScrollView
@end

@implementation QuirkProbeDetachedScrollerScrollView
- (BOOL) hasVerticalScroller
{
  return YES;
}
@end

/* A vertical scroller on the left by geometry alone, as Trellis's
   right-to-left scroll views lay it out: after the theme's -tile, the
   strip goes to the left edge inside the border and the clip view to the
   rest. Text direction plays no part. */
@interface QuirkProbeLeftStripScrollView : NSScrollView
{
@public
  BOOL keepRight;          /* YES: libs-gui's right strip, events still counted */
  BOOL byOrigin;           /* mirror with -setFrameOrigin: rather than -setFrame: */
  NSUInteger entered;      /* mouseEntered: for the vertical scroller's rect */
  NSUInteger exited;
}
@end

@implementation QuirkProbeLeftStripScrollView
- (void) mouseEntered: (NSEvent *)event
{
  if ([event userData] == (void *)[self verticalScroller])
    entered++;
  [super mouseEntered: event];
}

- (void) mouseExited: (NSEvent *)event
{
  if ([event userData] == (void *)[self verticalScroller])
    exited++;
  [super mouseExited: event];
}

- (void) tile
{
  NSScroller *scroller;
  NSRect strip, clip;

  [super tile];
  if (keepRight)
    return;
  scroller = [self verticalScroller];
  if ([self hasVerticalScroller] == NO || scroller == nil || [scroller superview] != self)
    {
      return;
    }
  strip = [scroller frame];
  clip = [[self contentView] frame];
  if (NSMidX (strip) < NSMidX ([self bounds]))
    {
      return;
    }
  /* Mirror the strip and the clip view inside the same span. */
  {
    CGFloat left = MIN (NSMinX (clip), NSMinX (strip));
    CGFloat right = MAX (NSMaxX (clip), NSMaxX (strip));

    strip.origin.x = left + (right - NSMaxX (strip));
    clip.origin.x = left + (right - NSMaxX (clip));
  }
  if (byOrigin)
    {
      [scroller setFrameOrigin: strip.origin];
      [[self contentView] setFrameOrigin: clip.origin];
    }
  else
    {
      [scroller setFrame: strip];
      [[self contentView] setFrame: clip];
    }
}
@end

/* Ink extent of the pixels a test accepts, in pixels. */
typedef struct
{
  NSInteger minX;
  NSInteger width;
  NSInteger height;
  NSUInteger count;
  NSUInteger darkest;   /* lowest red + green + blue among accepted pixels */
  NSInteger minY;
  NSUInteger lightest;  /* highest red + green + blue among accepted pixels */
} QuirkProbeInk;

typedef BOOL (*QuirkProbePixelTest)(NSUInteger red, NSUInteger green, NSUInteger blue);

/* Whether the run's palette is dark (GNOME's dark style): the window
   background's red + green + blue below half. Read once. */
static int QuirkProbeDarkPalette = -1;

static BOOL
QuirkProbeUsesDarkPalette (void)
{
  if (QuirkProbeDarkPalette < 0)
    {
      NSColor *background = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];

      QuirkProbeDarkPalette = (background != nil
        && ([background redComponent] + [background greenComponent] + [background blueComponent]) * 255.0 < 383.0) ? 1 : 0;
    }
  return QuirkProbeDarkPalette == 1;
}

/* Text on a control: dark text on a light one, well below the Adwaita
   borders and fills, and below the accent blue, which only focus rings
   use here. In the dark palette, light text on a dark one, as far above
   them (the same distance from the background, the other way). */
static BOOL
QuirkProbeIsTextInk (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  if (QuirkProbeUsesDarkPalette ())
    {
      return (red + green + blue) > 551;
    }
  return (red + green + blue) < 306;
}

/* The window background's red + green + blue, 0-765. Read once. */
static NSInteger QuirkProbeWindowSum = -1;

static NSInteger
QuirkProbeWindowBackgroundSum (void)
{
  if (QuirkProbeWindowSum < 0)
    {
      NSColor *background = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];

      QuirkProbeWindowSum = (background == nil) ? 750
        : lround (([background redComponent] + [background greenComponent] + [background blueComponent]) * 255.0);
    }
  return QuirkProbeWindowSum;
}

/* Anything visibly darker than a white background: dim text, grid lines,
   borders. In the dark palette, the same distance the other way: visibly
   lighter than the window background (the view background is darker
   still), since there lines and text are lighter than what's under them. */
static BOOL
QuirkProbeIsNotWhite (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  if (QuirkProbeUsesDarkPalette ())
    {
      return (NSInteger)(red + green + blue) > QuirkProbeWindowBackgroundSum () + 45;
    }
  return (red + green + blue) < 705;
}

/* White, or nearly: a text background rather than an Adwaita entry. */
static BOOL
QuirkProbeIsWhite (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return (red + green + blue) > 750;
}

/* Ink on the background whose red + green + blue is
   QuirkProbeInkBackground, whether the ink is darker or lighter: text and
   icons in any palette. */
static NSUInteger QuirkProbeInkBackground = 750;

static BOOL
QuirkProbeIsInk (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  NSInteger difference = (NSInteger)(red + green + blue) - (NSInteger)QuirkProbeInkBackground;

  return difference > 150 || difference < -150;
}

/* Ink lighter than the background whose sum is QuirkProbeInkBackground
   by more than 60: a dimmed light glyph on a dark fill. */
static BOOL
QuirkProbeIsLighterInk (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return (NSInteger)(red + green + blue) > (NSInteger)QuirkProbeInkBackground + 60;
}

/* How far the ink in `area` is from the background, at most. */
static NSUInteger
QuirkProbeContrast (QuirkProbeInk ink, NSUInteger background)
{
  if (ink.count == 0)
    {
      return 0;
    }
  return MAX (ink.lightest > background ? ink.lightest - background : 0,
              background > ink.darkest ? background - ink.darkest : 0);
}

/* Every pixel: for finding the darkest in an area. */
static BOOL
QuirkProbeIsAnyPixel (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return YES;
}

/* The toolbar test image is magenta, a colour the theme never draws. */
static BOOL
QuirkProbeIsMagenta (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return red > 200 && green < 80 && blue > 200;
}

/* NSColor's darkGrayColor (85, 85, 85), within 12 on each channel. */
static BOOL
QuirkProbeIsDarkGray (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return labs ((long)red - 85) <= 12 && labs ((long)green - 85) <= 12 && labs ((long)blue - 85) <= 12;
}

/* The accent blue at full strength in any palette (a selected tab's
   underline): the light-palette focus test, which the dark accent #78aeed
   also meets. */
static BOOL
QuirkProbeIsStrongAccent (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return blue > 200 && blue > red + 30;
}

/* The focus ring in the dark palette: GnomeThemeDrawFocusRing strokes
   keyboardFocusIndicatorColor blended 0.68 toward windowBackgroundColor,
   about (62, 79, 102) for the blue accent on #222226. Read once. */
static NSInteger QuirkProbeRingExpected[3] = { -1, -1, -1 };
static const NSInteger QuirkProbeRingTolerance = 18;

static void
QuirkProbeExpectedRing (NSInteger rgb[3])
{
  if (QuirkProbeRingExpected[0] < 0)
    {
      NSColor *accent = [[NSColor keyboardFocusIndicatorColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
      NSColor *background = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
      NSColor *ring = [accent blendedColorWithFraction: 0.68 ofColor: background];

      ring = [ring colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
      QuirkProbeRingExpected[0] = lround ([ring redComponent] * 255.0);
      QuirkProbeRingExpected[1] = lround ([ring greenComponent] * 255.0);
      QuirkProbeRingExpected[2] = lround ([ring blueComponent] * 255.0);
    }
  rgb[0] = QuirkProbeRingExpected[0];
  rgb[1] = QuirkProbeRingExpected[1];
  rgb[2] = QuirkProbeRingExpected[2];
}

/* The focus ring: the accent blue blended toward the window background.
   In the light palette, a light blue; in the dark one, within
   QuirkProbeRingTolerance of the expected blend on every channel, and
   still blue (a neutral grey near it isn't the ring). */
static BOOL
QuirkProbeIsFocusBlue (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  if (QuirkProbeUsesDarkPalette ())
    {
      NSInteger expected[3];

      QuirkProbeExpectedRing (expected);
      return labs ((NSInteger)red - expected[0]) <= QuirkProbeRingTolerance
        && labs ((NSInteger)green - expected[1]) <= QuirkProbeRingTolerance
        && labs ((NSInteger)blue - expected[2]) <= QuirkProbeRingTolerance
        && blue > red + 20;
    }
  return blue > 200 && blue > red + 30;
}

/* Dark palette only: whether QuirkProbeIsFocusBlue tells the expected ring
   from what's around it: it must accept the expected colour and reject the
   window background, a high-contrast border (the background halfway to
   the text) and a button fill (10% toward the text). On failure `detail`
   says why, and a check reports "detector invalid" rather than a result. */
static BOOL
QuirkProbeFocusDetectorValid (NSString **detail)
{
  NSColor *background = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSColor *text = [[NSColor controlTextColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSColor *rejects[3];
  NSString *names[3] = { @"background", @"border", @"button fill" };
  NSInteger expected[3];
  int i;

  QuirkProbeExpectedRing (expected);
  rejects[0] = background;
  rejects[1] = [[background blendedColorWithFraction: 0.5 ofColor: text] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  rejects[2] = [[background blendedColorWithFraction: 0.1 ofColor: text] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  if (QuirkProbeIsFocusBlue (expected[0], expected[1], expected[2]) == NO)
    {
      *detail = [NSString stringWithFormat: @"detector invalid: rejects the expected ring (%ld,%ld,%ld)",
        (long)expected[0], (long)expected[1], (long)expected[2]];
      return NO;
    }
  for (i = 0; i < 3; i++)
    {
      NSUInteger r = lround ([rejects[i] redComponent] * 255.0);
      NSUInteger g = lround ([rejects[i] greenComponent] * 255.0);
      NSUInteger b = lround ([rejects[i] blueComponent] * 255.0);

      if (QuirkProbeIsFocusBlue (r, g, b))
        {
          *detail = [NSString stringWithFormat: @"detector invalid: accepts the %@ (%lu,%lu,%lu)",
            names[i], (unsigned long)r, (unsigned long)g, (unsigned long)b];
          return NO;
        }
    }
  return YES;
}

/* The colour of one pixel (top-left origin), 0-255 per channel. */
static void
QuirkProbeRingPixel (NSBitmapImageRep *rep, NSInteger x, NSInteger y, NSUInteger rgb[3])
{
  NSUInteger pixel[5];
  NSInteger bits = [rep bitsPerSample];
  NSUInteger maxValue = (bits >= 16) ? 65535 : ((1u << bits) - 1);
  NSInteger start = ([rep hasAlpha] && ([rep bitmapFormat] & NSAlphaFirstBitmapFormat)) ? 1 : 0;

  [rep getPixel: pixel atX: x y: y];
  rgb[0] = pixel[start] * 255 / maxValue;
  rgb[1] = pixel[start + 1] * 255 / maxValue;
  rgb[2] = pixel[start + 2] * 255 / maxValue;
}

/* Strong red, in no palette: the About panel probe's icon. */
static BOOL
QuirkProbeIsProbeRed (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return red > 200 && green < 60 && blue < 60;
}

/* Strong green, in no palette: the About panel probe's large bitmap. */
static BOOL
QuirkProbeIsProbeGreen (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return green > 200 && red < 60 && blue < 60;
}

/* An opaque square `pixels` wide in one colour (RGBA bytes). */
static NSBitmapImageRep *
QuirkProbeSquareBitmap (NSInteger pixels, unsigned char red, unsigned char green)
{
  NSBitmapImageRep *bitmap = AUTORELEASE ([[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL
    pixelsWide: pixels pixelsHigh: pixels bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
    colorSpaceName: NSCalibratedRGBColorSpace bytesPerRow: 0 bitsPerPixel: 0]);
  unsigned char *bytes = [bitmap bitmapData];
  NSInteger i;

  for (i = 0; i < pixels * pixels; i++)
    {
      bytes[4 * i] = red;
      bytes[4 * i + 1] = green;
      bytes[4 * i + 2] = 0;
      bytes[4 * i + 3] = 255;
    }
  return bitmap;
}

/* The accent in any palette: bluer than it is red or green. */
static BOOL
QuirkProbeIsAccentBlue (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return blue > red + 30 && blue > green + 10;
}

/* A libs-gui with Cocoa's -cacheDisplayInRect: draws only the view, over
   what the bitmap holds, where the older one's result included the window's
   background. The checks measure against that background, so give it to
   both. */
void
QuirkProbeFillWithBackground (NSBitmapImageRep *rep, NSView *view)
{
  NSColor *background = [[view window] backgroundColor];
  unsigned char *data = [rep bitmapData];
  NSInteger samples = [rep samplesPerPixel];
  NSInteger perRow = [rep bytesPerRow];
  NSInteger x, y;

  if (background == nil)
    {
      background = [NSColor windowBackgroundColor];
    }
  background = [background colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  if (background == nil)
    {
      return;
    }
  for (y = 0; y < [rep pixelsHigh]; y++)
    {
      for (x = 0; x < [rep pixelsWide]; x++)
        {
          unsigned char *pixel = data + y * perRow + x * samples;

          pixel[0] = (unsigned char)lround ([background redComponent] * 255.0);
          pixel[1] = (unsigned char)lround ([background greenComponent] * 255.0);
          pixel[2] = (unsigned char)lround ([background blueComponent] * 255.0);
          if (samples > 3)
            {
              pixel[3] = 255;
            }
        }
    }
}

static NSBitmapImageRep *
QuirkProbeRender (NSView *view)
{
  NSRect bounds = [view bounds];
  NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect: bounds];

  QuirkProbeFillWithBackground (rep, view);
  [view cacheDisplayInRect: bounds toBitmapImageRep: rep];
  return rep;
}

/* Measures the accepted pixels in `area` (in pixels, top-left origin), or
   in the whole image when `area` is empty. */
static QuirkProbeInk
QuirkProbeMeasureIn (NSBitmapImageRep *rep, QuirkProbePixelTest test, NSRect area)
{
  QuirkProbeInk ink = { 0, 0, 0, 0, NSUIntegerMax, 0, 0 };
  NSInteger samples = [rep samplesPerPixel];
  NSInteger bits = [rep bitsPerSample];
  NSUInteger maxValue = (bits >= 16) ? 65535 : ((1u << bits) - 1);
  BOOL hasAlpha = [rep hasAlpha];
  BOOL alphaFirst = ([rep bitmapFormat] & NSAlphaFirstBitmapFormat) != 0;
  NSInteger colorStart = (hasAlpha && alphaFirst) ? 1 : 0;
  NSInteger alphaIndex = hasAlpha ? (alphaFirst ? 0 : samples - 1) : -1;
  NSInteger minX = NSIntegerMax, minY = NSIntegerMax, maxX = -1, maxY = -1;
  NSUInteger pixel[5];
  NSInteger x, y;
  NSInteger startX = 0, startY = 0;
  NSInteger endX = [rep pixelsWide], endY = [rep pixelsHigh];

  if (samples < 3 || samples > 5)
    {
      return ink;
    }
  if (NSIsEmptyRect (area) == NO)
    {
      startX = MAX (0, (NSInteger)NSMinX (area));
      startY = MAX (0, (NSInteger)NSMinY (area));
      endX = MIN (endX, (NSInteger)NSMaxX (area));
      endY = MIN (endY, (NSInteger)NSMaxY (area));
    }
  for (y = startY; y < endY; y++)
    {
      for (x = startX; x < endX; x++)
        {
          NSUInteger red, green, blue;

          [rep getPixel: pixel atX: x y: y];
          /* Skip transparent pixels: their colour samples are meaningless. */
          if (alphaIndex >= 0 && pixel[alphaIndex] * 2 < maxValue)
            {
              continue;
            }
          red = pixel[colorStart] * 255 / maxValue;
          green = pixel[colorStart + 1] * 255 / maxValue;
          blue = pixel[colorStart + 2] * 255 / maxValue;
          if (test (red, green, blue))
            {
              ink.count++;
              ink.darkest = MIN (ink.darkest, red + green + blue);
              ink.lightest = MAX (ink.lightest, red + green + blue);
              minX = MIN (minX, x);
              maxX = MAX (maxX, x);
              minY = MIN (minY, y);
              maxY = MAX (maxY, y);
            }
        }
    }
  if (ink.count > 0)
    {
      ink.minX = minX;
      ink.width = maxX - minX + 1;
      ink.height = maxY - minY + 1;
      ink.minY = minY;
    }
  return ink;
}

static QuirkProbeInk
QuirkProbeMeasure (NSBitmapImageRep *rep, QuirkProbePixelTest test)
{
  return QuirkProbeMeasureIn (rep, test, NSZeroRect);
}

static QuirkProbeInk
QuirkProbeTextInk (NSView *view)
{
  return QuirkProbeMeasure (QuirkProbeRender (view), QuirkProbeIsTextInk);
}

static NSView *
QuirkProbeFindViewOfClass (NSView *view, Class viewClass)
{
  NSEnumerator *enumerator;
  NSView *subview;

  if (viewClass == Nil || [view isKindOfClass: viewClass])
    {
      return (viewClass == Nil) ? nil : view;
    }
  enumerator = [[view subviews] objectEnumerator];
  while ((subview = [enumerator nextObject]) != nil)
    {
      NSView *found = QuirkProbeFindViewOfClass (subview, viewClass);

      if (found != nil)
        {
          return found;
        }
    }
  return nil;
}

/* Sends the window a mouse-moved event at `point` (window coordinates), as
   the pointer would; tracking rects fire from these. */
static void
QuirkProbeMoveMouse (NSWindow *window, NSPoint point)
{
  NSEvent *event = [NSEvent mouseEventWithType: NSMouseMoved
                                      location: point
                                 modifierFlags: 0
                                     timestamp: 0
                                  windowNumber: [window windowNumber]
                                       context: nil
                                   eventNumber: 0
                                    clickCount: 0
                                      pressure: 0.0];

  [window sendEvent: event];
  /* Renders come from the window's backing store: draw what the event
     invalidated first. */
  [window displayIfNeeded];
}

/* Moves the pointer as QuirkProbeMoveMouse does, then delivers the cursor
   updates that entering or leaving cursor rects posts to the queue, so
   [NSCursor currentCursor] shows the result. */
static void
QuirkProbeMoveMouseForCursor (NSWindow *window, NSPoint point)
{
  NSEvent *update;

  QuirkProbeMoveMouse (window, point);
  while ((update = [NSApp nextEventMatchingMask: NSCursorUpdateMask
                                      untilDate: [NSDate distantPast]
                                         inMode: NSDefaultRunLoopMode
                                        dequeue: YES]) != nil)
    {
      [NSApp sendEvent: update];
    }
}

/* Sends an event through NSApp, as a real key or pointer press arrives. */
static void
QuirkProbeSendApplicationEvent (NSWindow *window, NSEventType type)
{
  NSEvent *event;

  if (type == NSKeyDown)
    {
      /* F13: no control or key binding uses it. */
      NSString *key = [NSString stringWithFormat: @"%C", (unichar)NSF13FunctionKey];

      event = [NSEvent keyEventWithType: NSKeyDown
                               location: NSZeroPoint
                          modifierFlags: 0
                              timestamp: 0
                           windowNumber: [window windowNumber]
                                context: nil
                             characters: key
            charactersIgnoringModifiers: key
                              isARepeat: NO
                                keyCode: 0];
    }
  else
    {
      /* On the window background, clear of any control. */
      event = [NSEvent mouseEventWithType: type
                                 location: NSMakePoint (5, 5)
                            modifierFlags: 0
                                timestamp: 0
                             windowNumber: [window windowNumber]
                                  context: nil
                              eventNumber: 0
                               clickCount: 1
                                 pressure: 1.0];
    }
  [NSApp sendEvent: event];
  [window displayIfNeeded];
}

/* YES when GNUstep draws the window decorations (-GSX11HandlesWindowDecorations
   NO), so the theme draws its header bar. */
static BOOL
QuirkProbeDrawsDecorations (void)
{
  return [GSCurrentServer () handlesWindowDecorations] == NO;
}

/* How far below the top of `view` a subview's `frame` starts. */
static CGFloat
QuirkProbeTopGap (NSView *view, NSRect frame)
{
  return [view isFlipped] ? NSMinY (frame) : NSMaxY ([view bounds]) - NSMaxY (frame);
}

/* Runs the run loop after a toolbar is shown or hidden: a visible window
   animates to its new height (libs-gui's toolbar visibility animation), so
   the layout is read once the frame has settled. At least 0.35 s, then until
   the frame has been still for 0.1 s; NO if it hasn't settled within 3 s. */
static BOOL
QuirkProbeSettleWindow (NSWindow *window)
{
  NSRunLoop *loop = [NSRunLoop currentRunLoop];
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 3.0];
  NSRect last;
  NSTimeInterval still = 0;

  [loop runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.35]];
  last = [window frame];
  while ([deadline timeIntervalSinceNow] > 0)
    {
      [loop runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.02]];
      if (NSEqualRects ([window frame], last))
        {
          still += 0.02;
          if (still >= 0.1)
            return YES;
        }
      else
        {
          still = 0;
          last = [window frame];
        }
    }
  return NO;
}

/* The header bar's window buttons, left to right. */
static NSArray *
QuirkProbeWindowButtons (NSView *frameView)
{
  NSMutableArray *buttons = [NSMutableArray array];
  NSEnumerator *enumerator = [[frameView subviews] objectEnumerator];
  NSView *subview;
  NSUInteger i, j;

  while ((subview = [enumerator nextObject]) != nil)
    {
      if ([subview isKindOfClass: NSClassFromString (@"GnomeThemeWindowButton")] && [subview isHidden] == NO)
        {
          [buttons addObject: subview];
        }
    }
  for (i = 1; i < [buttons count]; i++)
    {
      for (j = i; j > 0 && NSMinX ([[buttons objectAtIndex: j] frame]) < NSMinX ([[buttons objectAtIndex: j - 1] frame]); j--)
        {
          [buttons exchangeObjectAtIndex: j withObjectAtIndex: j - 1];
        }
    }
  return buttons;
}

/* A click in `window` at `point` (window coordinates), sent through NSApp. */
static void
QuirkProbeClick (NSWindow *window, NSPoint point, NSInteger clickCount)
{
  NSEvent *event = [NSEvent mouseEventWithType: NSLeftMouseDown
                                      location: point
                                 modifierFlags: 0
                                     timestamp: 0
                                  windowNumber: [window windowNumber]
                                       context: nil
                                   eventNumber: 0
                                    clickCount: clickCount
                                      pressure: 1.0];

  [NSApp sendEvent: event];
  [window displayIfNeeded];
}

static NSView *
QuirkProbeFindText (NSView *view, NSString *text)
{
  NSEnumerator *enumerator;
  NSView *subview;

  if ([view isKindOfClass: [NSTextField class]]
    && [[(NSTextField *)view stringValue] isEqualToString: text])
    {
      return view;
    }
  if ([view isKindOfClass: [NSTextView class]]
    && [[(NSTextView *)view string] isEqualToString: text])
    {
      return view;
    }
  enumerator = [[view subviews] objectEnumerator];
  while ((subview = [enumerator nextObject]) != nil)
    {
      NSView *found = QuirkProbeFindText (subview, text);

      if (found != nil)
        {
          return found;
        }
    }
  return nil;
}

@interface NSCell (QuirkProbeEditing)
- (BOOL) _inEditing;
@end

/* Count their own draws, for checks on repainting with nothing changed. */
@interface QuirkProbeCountingSearchField : NSSearchField
{
@public
  NSUInteger draws;
}
@end

@implementation QuirkProbeCountingSearchField
- (void) drawRect: (NSRect)rect
{
  draws++;
  [super drawRect: rect];
}
@end

@interface QuirkProbeCountingComboBox : NSComboBox
{
@public
  NSUInteger draws;
}
@end

@implementation QuirkProbeCountingComboBox
- (void) drawRect: (NSRect)rect
{
  draws++;
  [super drawRect: rect];
}
@end

@interface QuirkProbeCountingBrowser : NSBrowser
{
@public
  NSUInteger draws;
}
@end

@implementation QuirkProbeCountingBrowser
- (void) drawRect: (NSRect)rect
{
  draws++;
  [super drawRect: rect];
}
@end

/* Records what a text field's -stringValue says in
   controlTextDidChange: (#73). */
@interface QuirkProbeTextChangeDelegate : NSObject
{
@public
  NSMutableArray *seen;
  NSString *cellState;
}
@end

@implementation QuirkProbeTextChangeDelegate
- (void) controlTextDidChange: (NSNotification *)notification
{
  NSTextField *field = [notification object];
  NSCell *cell = [field cell];

  [seen addObject: [field stringValue]];
  ASSIGN (cellState, ([NSString stringWithFormat: @"editing %@, control view %@",
                        [cell _inEditing] ? @"yes" : @"no",
                        [cell controlView] == field ? @"the field"
                          : [[cell controlView] description]]));
}
@end

/* Counts how deeply -tile nests (#75). */
@interface QuirkProbeTileCountingScrollView : NSScrollView
@end

static NSUInteger QuirkProbeTileDepth = 0;
static NSUInteger QuirkProbeTileMaxDepth = 0;

@implementation QuirkProbeTileCountingScrollView
- (void) tile
{
  QuirkProbeTileDepth++;
  QuirkProbeTileMaxDepth = MAX (QuirkProbeTileMaxDepth, QuirkProbeTileDepth);
  [super tile];
  QuirkProbeTileDepth--;
}
@end

/* A content view as an AppKit app draws one: filled with
   controlBackgroundColor (LinDirStat's empty treemap pane, #94). */
@interface QuirkProbeContentFillView : NSView
@end

@implementation QuirkProbeContentFillView
- (void) drawRect: (NSRect)rect
{
  [[NSColor controlBackgroundColor] set];
  NSRectFill (rect);
}
@end

/* A toolbar delegate whose items select a view, like Gorm's document
   toolbar. */
@interface QuirkProbeSwitcherDelegate : NSObject
@end

@implementation QuirkProbeSwitcherDelegate
- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = AUTORELEASE ([[NSToolbarItem alloc] initWithItemIdentifier: identifier]);

  [item setLabel: identifier];
  return item;
}
- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: @"Objects", @"Classes", nil];
}
- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}
- (NSArray *) toolbarSelectableItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}
@end

/* Ink per row, top to bottom, over the rows that have any: the text's
   vertical profile. */
static NSArray *
QuirkProbeInkRows (NSBitmapImageRep *rep, NSRect area)
{
  NSMutableArray *rows = [NSMutableArray array];
  NSInteger y;

  for (y = (NSInteger)NSMinY (area); y < (NSInteger)NSMaxY (area) && y < [rep pixelsHigh]; y++)
    {
      QuirkProbeInk row = QuirkProbeMeasureIn (rep, QuirkProbeIsTextInk,
                                               NSMakeRect (NSMinX (area), y, NSWidth (area), 1));

      if (row.count > 0 || [rows count] > 0)
        {
          [rows addObject: [NSNumber numberWithUnsignedInteger: row.count]];
        }
    }
  while ([rows count] > 0 && [[rows lastObject] unsignedIntegerValue] == 0)
    {
      [rows removeLastObject];
    }
  return rows;
}

/* How far apart two profiles are, the second read top down or (reversed)
   bottom up. */
static NSUInteger
QuirkProbeProfileDistance (NSArray *a, NSArray *b, BOOL reversed)
{
  NSUInteger count = MIN ([a count], [b count]);
  NSUInteger i, distance = 0;

  for (i = 0; i < count; i++)
    {
      NSInteger x = [[a objectAtIndex: i] integerValue];
      NSInteger y = [[b objectAtIndex: reversed ? [b count] - 1 - i : i] integerValue];

      distance += (NSUInteger)labs (x - y);
    }
  return distance + (MAX ([a count], [b count]) - count) * 10;
}

@implementation QuirkProbeBrowserDelegate
- (NSInteger) browser: (NSBrowser *)browser numberOfRowsInColumn: (NSInteger)column
{
  return 3;
}

- (void) browser: (NSBrowser *)browser
 willDisplayCell: (id)cell
           atRow: (NSInteger)row
          column: (NSInteger)column
{
  [cell setStringValue: [NSString stringWithFormat: @"Row %ld", (long)row]];
  [cell setLeaf: column > 0];
}

- (NSString *) browser: (NSBrowser *)browser titleOfColumn: (NSInteger)column
{
  return column == 0 ? @"Folder" : @"Items";
}
@end

@interface QuirkProbe ()
- (void) after: (NSTimeInterval)delay perform: (SEL)selector;
- (NSTimer *) after: (NSTimeInterval)delay perform: (SEL)selector mode: (NSString *)mode;
- (void) pass: (NSString *)ident detail: (NSString *)detail;
- (void) fail: (NSString *)ident detail: (NSString *)detail;
- (void) known: (NSString *)ident detail: (NSString *)detail;
- (void) skip: (NSString *)ident detail: (NSString *)detail;
- (void) saveWindow: (NSWindow *)window named: (NSString *)name;
- (NSWindow *) windowWithFrame: (NSRect)frame title: (NSString *)title;
- (NSWindow *) resizableWindowWithFrame: (NSRect)frame title: (NSString *)title;
- (NSTextField *) labelWithText: (NSString *)text frame: (NSRect)frame;
- (NSImage *) magentaImage;
- (void) checkPrimaryMenuInMenuBar;
- (void) checkPrimaryMenuInHeaderBar;
@end

/* The theme's settings (GnomeThemeSettings), for whether it's dark. */
@interface NSObject (QuirkProbeDimSettings)
- (id) settings;
- (BOOL) prefersDarkAppearance;
@end

/* An opaque view of one colour that counts its draws (goal #2218). */
/* Armed by a tile (dialog-dim-lifetime): the test frame view's next marks raise. */
static int QuirkProbeFrameMarkRaises;

@interface QuirkProbeDimTile : NSView
{
@public
  NSColor *_fill;
  NSUInteger _draws;
  /* Test hooks (dialog-dim-guard): raise from -isHiddenOrHasHiddenAncestor
     this many times; and, once, while drawing, repaint another tile and
     have its window display (a nested pass). */
  NSUInteger _raises;
  QuirkProbeDimTile *_nestTile;
  NSColor *_nestFill;
  BOOL _nestAlways; /* keep _nestTile: nest on every draw */
  BOOL _armMarkRaise; /* drawing arms one raise in the test frame view */
  /* dialog-nesting: nest with a direct -display instead of
     -displayIfNeeded; raise from -drawRect: (after filling) this many
     times; and, once, end _endParent's dialog _endPanel while drawing. */
  BOOL _nestDirect;
  NSUInteger _drawRaises;
  NSWindow *_endParent;
  NSWindow *_endPanel;
}
@end

@implementation QuirkProbeDimTile

- (BOOL) isOpaque
{
  return YES;
}

- (BOOL) isHiddenOrHasHiddenAncestor
{
  if (_raises > 0)
    {
      _raises--;
      [NSException raise: @"QuirkProbeDimTileRaise" format: @"raised by the test tile"];
    }
  return [super isHiddenOrHasHiddenAncestor];
}

- (void) drawRect: (NSRect)dirty
{
  QuirkProbeDimTile *nest = _nestTile;

  _draws++;
  if (_armMarkRaise)
    {
      QuirkProbeFrameMarkRaises = 1;
    }
  [_fill set];
  NSRectFill (dirty);
  if (nest != nil)
    {
      if (_nestAlways == NO)
        {
          _nestTile = nil;
        }
      ASSIGN (nest->_fill, _nestFill);
      if (_nestDirect)
        {
          [nest display];
        }
      else
        {
          [nest setNeedsDisplay: YES];
          [[nest window] displayIfNeeded];
        }
    }
  if (_endParent != nil)
    {
      NSWindow *parent = _endParent, *panel = _endPanel;

      _endParent = nil;
      _endPanel = nil;
      [[NSNotificationCenter defaultCenter]
        postNotificationName: @"TRDialogDidEndNotification"
                      object: parent
                    userInfo: [NSDictionary dictionaryWithObject: panel forKey: @"TRDialogPanel"]];
    }
  if (_drawRaises > 0)
    {
      _drawRaises--;
      [NSException raise: @"QuirkProbeDimTileDrawRaise" format: @"raised from -drawRect: by the test tile"];
    }
}

@end

/* An icon-only toolbar as a GNOME-style app makes it: an image item and a
   34pt button (libadwaita's size) as a view item. */
@interface QuirkProbeRowToolbarDelegate : NSObject
{
@public
  BOOL _emptyLabels;
}
@end

@implementation QuirkProbeRowToolbarDelegate

- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = AUTORELEASE ([[NSToolbarItem alloc] initWithItemIdentifier: identifier]);

  [item setLabel: _emptyLabels ? @"" : identifier];
  if ([identifier isEqualToString: @"Image"])
    {
      NSImage *image = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (16, 16)]);

      [image lockFocus];
      [[NSColor blackColor] set];
      NSRectFill (NSMakeRect (0, 0, 16, 16));
      [image unlockFocus];
      [item setImage: image];
      [item setTarget: self];
      [item setAction: @selector(description)];
    }
  else
    {
      NSButton *button = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (0, 0, 34, 34)]);

      [button setTitle: @"B"];
      [item setView: button];
      [item setMinSize: NSMakeSize (34, 34)];
      [item setMaxSize: NSMakeSize (34, 34)];
    }
  return item;
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: @"Image", NSToolbarSeparatorItemIdentifier, @"Button",
                   NSToolbarFlexibleSpaceItemIdentifier, nil];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}

@end

/* The theme's, from Source/Rendering/GnomeThemeWindowTypes.m and
   GnomeThemeHeaderBar.m. */
@interface NSObject (QuirkProbeGnomeTheme)
+ (NSString *) windowTypeForWindow: (NSWindow *)window;
+ (NSString *) windowManagerCloseStateForWindow: (NSWindow *)window;
- (BOOL) holdsToolbarInBar;
- (BOOL) hasMenu;
- (void) titleLimitsWithToolbar: (CGFloat *)minX : (CGFloat *)maxX;
- (NSString *) view: (NSView *)view stringForToolTip: (NSToolTipTag)tag point: (NSPoint)point
           userData: (void *)data;
@end

@interface NSToolbar (QuirkProbePrivate)
- (NSView *) _toolbarView;
@end

@interface NSToolbarItem (QuirkProbePrivate)
- (NSView *) _backView;
@end

/* A toolbar as a GNOME app packs its header bar: two icons at the start, a
   flexible space, a text button and an icon at the end. */
@interface QuirkProbeHeaderToolbarDelegate : NSObject
@end

@implementation QuirkProbeHeaderToolbarDelegate

- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = AUTORELEASE ([[NSToolbarItem alloc] initWithItemIdentifier: identifier]);

  [item setLabel: identifier];
  [item setTarget: self];
  [item setAction: @selector(description)];
  if ([identifier hasPrefix: @"Icon"])
    {
      NSImage *image = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (16, 16)]);

      [image lockFocus];
      [[NSColor blackColor] set];
      NSRectFill (NSMakeRect (4, 4, 8, 8));
      [image unlockFocus];
      [item setImage: image];
    }
  return item;
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: @"IconA", @"IconB", NSToolbarFlexibleSpaceItemIdentifier, @"Share", @"IconC", nil];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}

@end

/* A header-bar toolbar holding a segmented control as its item's view,
   as ScreenshotTool's tool switcher. */
@interface QuirkProbeSegmentToolbarDelegate : NSObject
{
@public
  NSSegmentedControl *control;
}
@end

@implementation QuirkProbeSegmentToolbarDelegate

- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = AUTORELEASE ([[NSToolbarItem alloc] initWithItemIdentifier: identifier]);

  [item setLabel: identifier];
  if ([identifier isEqualToString: @"Tools"])
    {
      [item setView: control];
      [item setMinSize: [control frame].size];
      [item setMaxSize: [control frame].size];
    }
  else
    {
      NSImage *image = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (16, 16)]);

      [image lockFocus];
      [[NSColor blackColor] set];
      NSRectFill (NSMakeRect (4, 4, 8, 8));
      [image unlockFocus];
      [item setImage: image];
      [item setTarget: self];
      [item setAction: @selector(description)];
    }
  return item;
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: @"Tools", NSToolbarFlexibleSpaceItemIdentifier, @"Copy", nil];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}

@end

/* A toolbar item's view that acts on the release only, as ScreenshotTool's
   Copy and zoom items did (plugins-themes-Adwaita#33). */
@interface QuirkProbeReleaseView : NSView
{
@public
  int releases;
}
@end

@implementation QuirkProbeReleaseView

- (void) mouseUp: (NSEvent *)event
{
  releases++;
}

- (void) drawRect: (NSRect)rect
{
  [[NSColor grayColor] set];
  NSRectFill ([self bounds]);
}

@end

@interface QuirkProbeReleaseToolbarDelegate : NSObject
{
@public
  QuirkProbeReleaseView *view;
}
@end

@implementation QuirkProbeReleaseToolbarDelegate

- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = AUTORELEASE ([[NSToolbarItem alloc] initWithItemIdentifier: identifier]);

  [item setLabel: identifier];
  if ([identifier isEqualToString: @"Release"])
    {
      view = AUTORELEASE ([[QuirkProbeReleaseView alloc] initWithFrame: NSMakeRect (0, 0, 32, 28)]);
      [item setView: view];
      [item setMinSize: NSMakeSize (32, 28)];
      [item setMaxSize: NSMakeSize (32, 28)];
    }
  return item;
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: @"Release", NSToolbarFlexibleSpaceItemIdentifier, nil];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}

@end

/* A toolbar with an item that is only a container (a plain view, as
   MarkdownViewer's status area) and one that is a label
   (plugins-themes-Adwaita#36). */
@interface QuirkProbeDragToolbarDelegate : NSObject
{
@public
  NSView *box;
  NSTextField *label;
}
@end

@implementation QuirkProbeDragToolbarDelegate

- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = AUTORELEASE ([[NSToolbarItem alloc] initWithItemIdentifier: identifier]);

  [item setLabel: identifier];
  if ([identifier isEqualToString: @"Box"])
    {
      box = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 80, 28)]);
      [item setView: box];
      [item setMinSize: NSMakeSize (80, 28)];
      [item setMaxSize: NSMakeSize (80, 28)];
    }
  else if ([identifier isEqualToString: @"Label"])
    {
      label = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (0, 0, 80, 20)]);
      [label setStringValue: @"Status"];
      [label setEditable: NO];
      [label setSelectable: NO];
      [label setBezeled: NO];
      [label setDrawsBackground: NO];
      [item setView: label];
      [item setMinSize: NSMakeSize (80, 20)];
      [item setMaxSize: NSMakeSize (80, 20)];
    }
  return item;
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: @"Box", @"Label", NSToolbarFlexibleSpaceItemIdentifier, nil];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}

@end

/* An icon-only toolbar of plain views with fixed sizes (minSize = maxSize =
   the view's frame) around a flexible space, as ScreenshotTool makes it. */
@interface QuirkProbeViewItemToolbarDelegate : NSObject
@end

@implementation QuirkProbeViewItemToolbarDelegate

- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = AUTORELEASE ([[NSToolbarItem alloc] initWithItemIdentifier: identifier]);
  NSView *view = AUTORELEASE ([[NSView alloc] initWithFrame:
    NSMakeRect (0, 0, [identifier isEqualToString: @"Wide"] ? 104 : 40, 32)]);

  [item setLabel: identifier];
  [item setView: view];
  [item setMinSize: [view frame].size];
  [item setMaxSize: [view frame].size];
  return item;
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: @"Narrow", NSToolbarFlexibleSpaceItemIdentifier, @"Wide", nil];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}

@end

@implementation QuirkProbe

- (id) init
{
  self = [super init];
  if (self != nil)
    {
      _windows = [NSMutableArray new];
      _sizedButtons = [NSMutableArray new];
      _fixedButtons = [NSMutableArray new];
      _alertText = RETAIN (@"The files stay on this computer and in OneDrive. "
        @"OneDriveServiceManager stops syncing this folder, removes its service, "
        @"and forgets its settings. You can add the library again later.");
    }
  return self;
}

- (void) dealloc
{
  RELEASE (_outputDirectory);
  RELEASE (_windows);
  RELEASE (_sizedButtons);
  RELEASE (_fixedButtons);
  RELEASE (_toolbarViewButton);
  RELEASE (_alertText);
  [super dealloc];
}

#pragma mark Results

- (void) report: (NSString *)status ident: (NSString *)ident detail: (NSString *)detail
{
  if ([detail length] > 0)
    {
      printf ("%-5s %s: %s\n", [status UTF8String], [ident UTF8String], [detail UTF8String]);
    }
  else
    {
      printf ("%-5s %s\n", [status UTF8String], [ident UTF8String]);
    }
  fflush (stdout);
}

/* Trellis dialogs: who owns the dim (goal #2204). The theme listens for
   TRDialogWillShowNotification and TRDialogDidEndNotification by name, so
   plain panels stand in for TRDialog's. Two dialogs may be up on one
   window (TRDialog.m refuses only a second -beginForWindow: on the same
   dialog), and either may end first: the dim stays until the last one
   ends, each panel gets its own background back when it ends, and a
   DidEnd for a panel the theme never saw changes nothing. */
static NSUInteger
DlgOwnOverlays (NSWindow *parent)
{
  Class overlayClass = NSClassFromString (@"GnomeThemeDialogOverlay");
  NSEnumerator *e = [[[[parent contentView] superview] subviews] objectEnumerator];
  NSView *view;
  NSUInteger count = 0;

  while ((view = [e nextObject]) != nil)
    {
      if (overlayClass != Nil && [view isKindOfClass: overlayClass])
        {
          count++;
        }
    }
  return count;
}

static NSUInteger
DlgOwnSheetOverlays (NSWindow *parent)
{
  Class sheetClass = NSClassFromString (@"GnomeThemeSheetOverlay");
  NSEnumerator *e = [[[[parent contentView] superview] subviews] objectEnumerator];
  NSView *view;
  NSUInteger count = 0;

  while ((view = [e nextObject]) != nil)
    {
      if (sheetClass != Nil && [view isKindOfClass: sheetClass])
        {
          count++;
        }
    }
  return count;
}

/* The panel the dim's shadow and corners follow (the overlay's _panel),
   or nil without an overlay. */
static NSWindow *
DlgOwnTarget (NSWindow *parent)
{
  Class overlayClass = NSClassFromString (@"GnomeThemeDialogOverlay");
  Ivar ivar = (overlayClass != Nil) ? class_getInstanceVariable (overlayClass, "_panel") : NULL;
  NSEnumerator *e = [[[[parent contentView] superview] subviews] objectEnumerator];
  NSView *view;

  while (ivar != NULL && (view = [e nextObject]) != nil)
    {
      if ([view isKindOfClass: overlayClass])
        {
          return object_getIvar (view, ivar);
        }
    }
  return nil;
}

static void
DlgOwnPost (NSString *name, NSWindow *parent, NSWindow *panel)
{
  [[NSNotificationCenter defaultCenter]
    postNotificationName: name
                  object: parent
                userInfo: [NSDictionary dictionaryWithObject: panel forKey: @"TRDialogPanel"]];
}

- (NSPanel *) dlgOwnPanelOver: (NSWindow *)parent at: (CGFloat)dx colour: (NSColor *)colour
{
  NSRect frame = [parent frame];
  NSPanel *panel = [[NSPanel alloc] initWithContentRect: NSMakeRect (NSMinX (frame) + dx, NSMinY (frame) + 40, 120, 80)
                                              styleMask: NSBorderlessWindowMask
                                                backing: NSBackingStoreBuffered
                                                  defer: NO];

  [panel setReleasedWhenClosed: NO];
  [panel setBackgroundColor: colour];
  [_windows addObject: panel];
  RELEASE (panel);
  [panel orderFront: nil];
  return panel;
}

- (void) checkDialogOverlayOwnership
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *red = [NSColor colorWithCalibratedRed: 0.8 green: 0.1 blue: 0.1 alpha: 1.0];
  NSColor *green = [NSColor colorWithCalibratedRed: 0.1 green: 0.7 blue: 0.2 alpha: 1.0];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0.1 green: 0.2 blue: 0.8 alpha: 1.0];
  NSWindow *parent;
  NSPanel *a, *b, *c;
  NSMutableArray *bad;
  NSUInteger n;

#define DLGOWN_EXPECT(cond, what) do { if (!(cond)) [bad addObject: (what)]; } while (0)
#define DLGOWN_REPORT(ident) do { \
    if ([bad count] == 0) [self pass: (ident) detail: @"as expected"]; \
    else [self fail: (ident) detail: [bad componentsJoinedByString: @"; "]]; } while (0)

  /* Normal: one dialog shows and ends. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  DlgOwnPost (willShow, parent, a);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 1, ([NSString stringWithFormat: @"after show: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red] == NO, @"after show: A's background not taken");
  DlgOwnPost (didEnd, parent, a);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 0, ([NSString stringWithFormat: @"after end: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red], @"after end: A's background not given back");
  DLGOWN_REPORT (@"dialog-owner-normal");
  [a orderOut: nil];
  [parent orderOut: nil];

  /* Replacement: A, then B over the same window; A ends first. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  b = [self dlgOwnPanelOver: parent at: 200 colour: green];
  DlgOwnPost (willShow, parent, a);
  DlgOwnPost (willShow, parent, b);
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red] == NO, @"B shown: A's background given back while A is still up");
  DlgOwnPost (didEnd, parent, a);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 1, ([NSString stringWithFormat: @"A ended, B up: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red], @"A ended: A's background not given back");
  DLGOWN_EXPECT ([[b backgroundColor] isEqual: green] == NO, @"A ended: B's background given back while B is up");
  DlgOwnPost (didEnd, parent, b);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 0, ([NSString stringWithFormat: @"both ended: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[b backgroundColor] isEqual: green], @"B ended: B's background not given back");
  DLGOWN_REPORT (@"dialog-owner-replacement");
  [a orderOut: nil];
  [b orderOut: nil];
  [parent orderOut: nil];

  /* Out of order: A, then B; B ends first, then A. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  b = [self dlgOwnPanelOver: parent at: 200 colour: green];
  DlgOwnPost (willShow, parent, a);
  DlgOwnPost (willShow, parent, b);
  DlgOwnPost (didEnd, parent, b);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 1, ([NSString stringWithFormat: @"B ended, A up: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[b backgroundColor] isEqual: green], @"B ended: B's background not given back");
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red] == NO, @"B ended: A's background given back while A is up");
  DlgOwnPost (didEnd, parent, a);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 0, ([NSString stringWithFormat: @"both ended: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red], @"A ended: A's background not given back");
  DLGOWN_REPORT (@"dialog-owner-out-of-order");
  [a orderOut: nil];
  [b orderOut: nil];
  [parent orderOut: nil];

  /* Duplicates: A's WillShow twice, its DidEnd twice; and a DidEnd for a
     panel never shown (C) while A is up. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  c = [self dlgOwnPanelOver: parent at: 200 colour: blue];
  DlgOwnPost (willShow, parent, a);
  DlgOwnPost (willShow, parent, a);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 1, ([NSString stringWithFormat: @"A shown twice: %lu overlays", (unsigned long)n]));
  DlgOwnPost (didEnd, parent, c);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 1, ([NSString stringWithFormat: @"DidEnd for unseen C: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[c backgroundColor] isEqual: blue], @"DidEnd for unseen C: C's background changed");
  DlgOwnPost (didEnd, parent, a);
  DlgOwnPost (didEnd, parent, a);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 0, ([NSString stringWithFormat: @"A ended twice: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red], @"A ended twice: A's background not its own");
  DLGOWN_REPORT (@"dialog-owner-duplicate");
  [a orderOut: nil];
  [c orderOut: nil];
  [parent orderOut: nil];

  /* Parent teardown: A and B up, the parent closes. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  b = [self dlgOwnPanelOver: parent at: 200 colour: green];
  DlgOwnPost (willShow, parent, a);
  DlgOwnPost (willShow, parent, b);
  [parent close];
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 0, ([NSString stringWithFormat: @"parent closed: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red], @"parent closed: A's background not given back");
  DLGOWN_EXPECT ([[b backgroundColor] isEqual: green], @"parent closed: B's background not given back");
  DLGOWN_REPORT (@"dialog-owner-parent-closed");
  [a orderOut: nil];
  [b orderOut: nil];

  /* Panel closed directly while another is up: B closes, A stays. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  b = [self dlgOwnPanelOver: parent at: 200 colour: green];
  DlgOwnPost (willShow, parent, a);
  DlgOwnPost (willShow, parent, b);
  [b close];
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 1, ([NSString stringWithFormat: @"B closed, A up: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([[b backgroundColor] isEqual: green], @"B closed: B's background not given back");
  DLGOWN_EXPECT ([[a backgroundColor] isEqual: red] == NO, @"B closed: A's background given back while A is up");
  DlgOwnPost (didEnd, parent, a);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 0, ([NSString stringWithFormat: @"A ended: %lu overlays", (unsigned long)n]));
  DLGOWN_REPORT (@"dialog-owner-panel-closed");
  [a orderOut: nil];
  [parent orderOut: nil];

  /* Sheets keep their own overlay: a dialog ending doesn't take the
     sheet's dim, and a sheet ending doesn't take the dialog's. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  [[NSNotificationCenter defaultCenter] postNotificationName: NSWindowWillBeginSheetNotification object: parent];
  DlgOwnPost (willShow, parent, a);
  DLGOWN_EXPECT (DlgOwnSheetOverlays (parent) == 1 && DlgOwnOverlays (parent) == 1, @"sheet and dialog: not one overlay each");
  DlgOwnPost (didEnd, parent, a);
  DLGOWN_EXPECT (DlgOwnSheetOverlays (parent) == 1, @"dialog ended: sheet overlay gone");
  DLGOWN_EXPECT (DlgOwnOverlays (parent) == 0, @"dialog ended: dialog overlay left");
  DlgOwnPost (willShow, parent, a);
  [[NSNotificationCenter defaultCenter] postNotificationName: NSWindowDidEndSheetNotification object: parent];
  DLGOWN_EXPECT (DlgOwnSheetOverlays (parent) == 0, @"sheet ended: sheet overlay left");
  DLGOWN_EXPECT (DlgOwnOverlays (parent) == 1, @"sheet ended: dialog overlay gone");
  DlgOwnPost (didEnd, parent, a);
  DLGOWN_REPORT (@"dialog-owner-sheet-separate");
  [a orderOut: nil];
  [parent orderOut: nil];

  /* Shown again: A, B, C, then A once more. A is the newest, and stays
     so when B ends; each panel gets back the very colour it had (not a
     copy, and not the dimmed one taken while it was up). Synthetic: a
     real TRDialog can't post a second WillShow for a panel that is up
     (-beginForWindow: returns while it is shown), but anything posting
     the names can. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 20 colour: red];
  b = [self dlgOwnPanelOver: parent at: 140 colour: green];
  c = [self dlgOwnPanelOver: parent at: 260 colour: blue];
  DlgOwnPost (willShow, parent, a);
  DlgOwnPost (willShow, parent, b);
  DlgOwnPost (willShow, parent, c);
  DlgOwnPost (willShow, parent, a);
  DLGOWN_EXPECT (DlgOwnTarget (parent) == a, @"A shown again: the shadow isn't on A");
  DlgOwnPost (didEnd, parent, b);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 1, ([NSString stringWithFormat: @"B ended: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT (DlgOwnTarget (parent) == a, ([NSString stringWithFormat: @"B ended: the shadow moved off A (to %@)",
    DlgOwnTarget (parent) == c ? @"C" : DlgOwnTarget (parent) == b ? @"B" : @"other"]));
  DLGOWN_EXPECT ([b backgroundColor] == green, @"B ended: B's own colour not given back");
  DLGOWN_EXPECT ([a backgroundColor] != red && [c backgroundColor] != blue, @"B ended: A's or C's colour given back while up");
  DlgOwnPost (didEnd, parent, a);
  DLGOWN_EXPECT (DlgOwnTarget (parent) == c, @"A ended: the shadow isn't on C");
  DLGOWN_EXPECT ([a backgroundColor] == red, @"A ended: A's own colour not given back (dimmed one kept?)");
  DLGOWN_EXPECT ([c backgroundColor] != blue, @"A ended: C's colour given back while up");
  DlgOwnPost (willShow, parent, c);
  DlgOwnPost (didEnd, parent, c);
  n = DlgOwnOverlays (parent);
  DLGOWN_EXPECT (n == 0, ([NSString stringWithFormat: @"C ended: %lu overlays", (unsigned long)n]));
  DLGOWN_EXPECT ([c backgroundColor] == blue, @"C ended: C's own colour not given back");
  DLGOWN_EXPECT ([a backgroundColor] == red && [b backgroundColor] == green, @"C ended: A's or B's colour changed again");
  DLGOWN_REPORT (@"dialog-owner-reshow-order");
  [a orderOut: nil];
  [b orderOut: nil];
  [c orderOut: nil];
  [parent orderOut: nil];

  /* No background of its own: GNUstep's -setBackgroundColor: takes nil
     and -backgroundColor gives it back. The panel ends with nil again,
     not with the dimmed colour. */
  bad = [NSMutableArray array];
  parent = [self windowWithFrame: NSMakeRect (80, 300, 400, 240) title: @"QuirkProbe Dialog Owner"];
  [parent orderFront: nil];
  a = [self dlgOwnPanelOver: parent at: 40 colour: red];
  [a setBackgroundColor: nil];
  if ([a backgroundColor] != nil)
    {
      [self skip: @"dialog-owner-nil-background" detail: @"this NSWindow won't keep a nil background"];
    }
  else
    {
      DlgOwnPost (willShow, parent, a);
      DLGOWN_EXPECT ([a backgroundColor] != nil, @"shown: no dim taken");
      DlgOwnPost (didEnd, parent, a);
      DLGOWN_EXPECT ([a backgroundColor] == nil, ([NSString stringWithFormat: @"ended: background %@, not nil",
        [a backgroundColor]]));
      DLGOWN_EXPECT (DlgOwnOverlays (parent) == 0, @"ended: overlay left");
      DLGOWN_REPORT (@"dialog-owner-nil-background");
    }
  [a orderOut: nil];
  [parent orderOut: nil];

#undef DLGOWN_EXPECT
#undef DLGOWN_REPORT
}

/* A dialog's dim over a window whose content repaints part of itself
   (goal #2218). libs-gui sends a view's dirty rect only up to its first
   opaque ancestor, so an opaque view, or the toolbar in its own row
   (opaque: its background has alpha 1), repaints without the overlay
   drawn over it. The window's buffer is read as it is, never re-rendered
   to look: cacheDisplayInRect: would redraw it all and hide the bug. */
static NSString *
DlgRedrawHex (NSColor *color)
{
  NSColor *rgb = [color colorUsingColorSpaceName: NSCalibratedRGBColorSpace];

  if (rgb == nil)
    {
      return @"none";
    }
  return [NSString stringWithFormat: @"#%02x%02x%02x",
    (int)lround ([rgb redComponent] * 255), (int)lround ([rgb greenComponent] * 255),
    (int)lround ([rgb blueComponent] * 255)];
}

/* What the window's buffer holds at a frame-view point, read without
   drawing. */
static NSColor *
DlgRedrawRead (NSWindow *window, NSPoint point)
{
  NSView *frameView = [[window contentView] superview];
  NSBitmapImageRep *rep;
  NSColor *color;

  [frameView lockFocus];
  rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect: NSMakeRect (floor (point.x), floor (point.y), 1, 1)];
  [frameView unlockFocus];
  color = [[rep colorAtX: 0 y: 0] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  RELEASE (rep);
  return color;
}

/* c under the dim: (0, 0, 6/255) at 14%, or 50% when the theme is dark
   (GnomeThemeSheets.m). */
static NSColor *
DlgRedrawDimmed (NSColor *color)
{
  NSColor *rgb = [color colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  id theme = [GSTheme theme];
  id settings = [theme respondsToSelector: @selector(settings)] ? [theme settings] : nil;
  CGFloat dim = ([settings respondsToSelector: @selector(prefersDarkAppearance)]
                 && [settings prefersDarkAppearance]) ? 0.50 : 0.14;

  return [NSColor colorWithCalibratedRed: [rgb redComponent] * (1 - dim)
                                   green: [rgb greenComponent] * (1 - dim)
                                    blue: [rgb blueComponent] * (1 - dim) + (6.0 / 255) * dim
                                   alpha: 1];
}

static BOOL
DlgRedrawNear (NSColor *a, NSColor *b)
{
  NSColor *x = [a colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSColor *y = [b colorUsingColorSpaceName: NSCalibratedRGBColorSpace];

  return x != nil && y != nil
    && fabs ([x redComponent] - [y redComponent]) * 255 <= 3
    && fabs ([x greenComponent] - [y greenComponent]) * 255 <= 3
    && fabs ([x blueComponent] - [y blueComponent]) * 255 <= 3;
}

- (void) checkDialogDimPartialRedraw
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1];
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSMutableArray *bad = [NSMutableArray array];
  NSMutableArray *seen = [NSMutableArray array];
  NSWindow *parent;
  NSView *frameView;
  QuirkProbeDimTile *tileA, *tileB;
  NSPanel *p1, *p2;
  NSPoint atA, atPlain;
  NSColor *plain, *got;
  NSArray *steps;
  NSUInteger i, bDraws;

#define DLGREDRAW_EXPECT(what, point, want) do { \
    got = DlgRedrawRead (parent, (point)); \
    [seen addObject: [NSString stringWithFormat: @"%@ %@", (what), DlgRedrawHex (got)]]; \
    if (!DlgRedrawNear (got, (want))) \
      [bad addObject: [NSString stringWithFormat: @"%@: %@, wanted %@", (what), DlgRedrawHex (got), DlgRedrawHex (want)]]; \
  } while (0)

  parent = [self windowWithFrame: NSMakeRect (80, 260, 400, 260) title: @"QuirkProbe Dialog Redraw"];
  tileA = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (20, 20, 80, 60)]);
  tileB = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (300, 20, 80, 60)]);
  tileA->_fill = RETAIN (red);
  tileB->_fill = RETAIN (grey);
  [[parent contentView] addSubview: tileA];
  [[parent contentView] addSubview: tileB];
  [parent orderFront: nil];
  [parent display];
  frameView = [[parent contentView] superview];
  atA = [frameView convertPoint: NSMakePoint (40, 40) fromView: tileA];
  atPlain = [frameView convertPoint: NSMakePoint (150, 40) fromView: [parent contentView]];
  plain = DlgRedrawRead (parent, atPlain);
  [seen addObject: [NSString stringWithFormat: @"plain undimmed %@", DlgRedrawHex (plain)]];

  /* Up high and to the right: its shadow (54px at most) stays off the
     samples. */
  p1 = [self dlgOwnPanelOver: parent at: 150 colour: grey];
  [p1 setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 150, NSMinY ([parent frame]) + 150)];
  DlgOwnPost (willShow, parent, p1);
  [parent display];
  DLGREDRAW_EXPECT (@"shown, A", atA, DlgRedrawDimmed (red));
  DLGREDRAW_EXPECT (@"shown, plain", atPlain, DlgRedrawDimmed (plain));

  /* A alone repaints, again and again: dimmed each time, once. */
  bDraws = tileB->_draws;
  steps = [NSArray arrayWithObjects: green, blue, red, nil];
  for (i = 0; i < [steps count]; i++)
    {
      ASSIGN (tileA->_fill, [steps objectAtIndex: i]);
      [tileA setNeedsDisplay: YES];
      [parent displayIfNeeded];
      DLGREDRAW_EXPECT (([NSString stringWithFormat: @"repaint %lu, A", (unsigned long)i + 1]),
        atA, DlgRedrawDimmed ([steps objectAtIndex: i]));
    }
  DLGREDRAW_EXPECT (@"after repaints, plain", atPlain, DlgRedrawDimmed (plain));
  if (tileB->_draws != bDraws)
    {
      [bad addObject: [NSString stringWithFormat: @"B drew %lu times during A's repaints: not a partial pass",
        (unsigned long)(tileB->_draws - bDraws)]];
    }

  /* Two dialogs: one ends, the dim stays for the other's sake. */
  p2 = [self dlgOwnPanelOver: parent at: 260 colour: grey];
  [p2 setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 260, NSMinY ([parent frame]) + 150)];
  DlgOwnPost (willShow, parent, p2);
  DlgOwnPost (didEnd, parent, p1);
  ASSIGN (tileA->_fill, green);
  [tileA setNeedsDisplay: YES];
  [parent displayIfNeeded];
  DLGREDRAW_EXPECT (@"one of two ended, A", atA, DlgRedrawDimmed (green));
  DlgOwnPost (didEnd, parent, p2);
  [parent displayIfNeeded];
  ASSIGN (tileA->_fill, blue);
  [tileA setNeedsDisplay: YES];
  [parent displayIfNeeded];
  DLGREDRAW_EXPECT (@"both ended, A", atA, blue);
  DLGREDRAW_EXPECT (@"both ended, plain", atPlain, plain);

  if ([bad count] == 0)
    [self pass: @"dialog-dim-partial-redraw" detail: [seen componentsJoinedByString: @"; "]];
  else
    [self fail: @"dialog-dim-partial-redraw" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
      [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  [p1 orderOut: nil];
  [p2 orderOut: nil];
  [parent orderOut: nil];

  /* The toolbar in its own row. */
  {
    QuirkProbeRowToolbarDelegate *delegate = [QuirkProbeRowToolbarDelegate new];
    NSToolbar *toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeDimRow"]);
    NSView *toolbarView;
    NSRect toolbarFrame;
    NSPoint atBar;
    NSColor *bar;
    NSUInteger contentDraws;

    bad = [NSMutableArray array];
    seen = [NSMutableArray array];
    parent = [self windowWithFrame: NSMakeRect (80, 260, 400, 200) title: @"QuirkProbe Dialog Redraw Toolbar"];
    tileA = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (20, 20, 80, 60)]);
    tileA->_fill = RETAIN (grey);
    [[parent contentView] addSubview: tileA];
    [toolbar setDelegate: delegate];
    [parent setToolbar: toolbar];
    [parent orderFront: nil];
    [parent display];
    frameView = [[parent contentView] superview];
    toolbarView = QuirkProbeFindViewOfClass (frameView, NSClassFromString (@"GSToolbarView"));
    if (toolbarView == nil || [toolbarView window] != parent
        || ([frameView respondsToSelector: @selector(holdsToolbarInBar)] && [(id)frameView holdsToolbarInBar]))
      {
        [self skip: @"dialog-dim-toolbar-row-redraw" detail: @"no toolbar in its own row here"];
        [parent orderOut: nil];
        return;
      }
    toolbarFrame = [frameView convertRect: [toolbarView bounds] fromView: toolbarView];
    atBar = NSMakePoint (NSMaxX (toolbarFrame) - 12, NSMidY (toolbarFrame));
    bar = DlgRedrawRead (parent, atBar);
    [seen addObject: [NSString stringWithFormat: @"toolbar opaque %@, undimmed %@",
      [toolbarView isOpaque] ? @"yes" : @"no", DlgRedrawHex (bar)]];
    p1 = [self dlgOwnPanelOver: parent at: 20 colour: grey];
    [p1 setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 20, NSMinY ([parent frame]) + 10)];
    DlgOwnPost (willShow, parent, p1);
    [parent display];
    DLGREDRAW_EXPECT (@"shown, toolbar", atBar, DlgRedrawDimmed (bar));
    contentDraws = tileA->_draws;
    [toolbarView setNeedsDisplay: YES];
    [parent displayIfNeeded];
    DLGREDRAW_EXPECT (@"toolbar repainted", atBar, DlgRedrawDimmed (bar));
    if (tileA->_draws != contentDraws)
      {
        [bad addObject: @"the content drew during the toolbar's repaint: not a partial pass"];
      }
    DlgOwnPost (didEnd, parent, p1);
    [parent displayIfNeeded];
    [toolbarView setNeedsDisplay: YES];
    [parent displayIfNeeded];
    DLGREDRAW_EXPECT (@"ended, toolbar", atBar, bar);
    if ([bad count] == 0)
      [self pass: @"dialog-dim-toolbar-row-redraw" detail: [seen componentsJoinedByString: @"; "]];
    else
      [self fail: @"dialog-dim-toolbar-row-redraw" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
        [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
    [p1 orderOut: nil];
    [parent orderOut: nil];
  }
#undef DLGREDRAW_EXPECT
}

/* The redraw repair's guard (goal #2218 review): an exception while the
   theme gathers the dirty rects, and one window's pass displaying another
   window (and that one coming back) while it draws. Two dimmed parents. */
- (NSWindow *) dlgGuardParentAt: (CGFloat)y tiles: (QuirkProbeDimTile **)tiles count: (NSUInteger)count
{
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  NSWindow *parent = [self windowWithFrame: NSMakeRect (80, y, 400, 200) title: @"QuirkProbe Dialog Guard"];
  NSPanel *panel;
  NSUInteger i;

  for (i = 0; i < count; i++)
    {
      tiles[i] = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (20 + 100 * i, 20, 80, 60)]);
      tiles[i]->_fill = RETAIN (red);
      [[parent contentView] addSubview: tiles[i]];
    }
  [parent orderFront: nil];
  [parent display];
  panel = [self dlgOwnPanelOver: parent at: 0 colour: grey];
  [panel setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 260, NSMinY ([parent frame]) + 120)];
  DlgOwnPost (@"TRDialogWillShowNotification", parent, panel);
  [parent display];
  return parent;
}

- (NSColor *) dlgGuardColourOf: (QuirkProbeDimTile *)tile
{
  NSView *frameView = [[[tile window] contentView] superview];

  return DlgRedrawRead ([tile window], [frameView convertPoint: NSMakePoint (NSMidX ([tile bounds]), NSMidY ([tile bounds]))
                                                      fromView: tile]);
}

- (void) dlgGuardEnd: (NSWindow *)parent
{
  NSWindow *panel;
  NSUInteger guard = 0;

  while ((panel = DlgOwnTarget (parent)) != nil && guard++ < 8)
    {
      DlgOwnPost (@"TRDialogDidEndNotification", parent, panel);
      [panel orderOut: nil];
    }
  [parent orderOut: nil];
}

/* Ordinary display cycles: the run loop's autodisplay, nothing dirtied. */
- (void) dlgSameCycles: (NSUInteger)count
{
  NSUInteger i;

  for (i = 0; i < count; i++)
    {
      [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
    }
}

/* A window's own nested pass (A, then B, then A again while A draws) gets
   the plain pass: what it draws then must still end up dimmed, by the
   ordinary display cycles alone, without anyone dirtying it again; and
   the window must go quiet. Forced recovery (dirtying it again) is the
   separate control in dialog-dim-guard-nested-return. */
- (void) checkDialogDimSameWindow
{
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1];
  QuirkProbeDimTile *a[2], *b[1], *p[2];
  NSWindow *pa, *pb, *pp;
  NSMutableArray *bad, *seen;
  NSColor *got;
  NSUInteger i, before[3], after[3];

  /* Stale after the outer pass: repaired by ordinary cycles? */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 2];
  pb = [self dlgGuardParentAt: 40 tiles: b count: 1];
  a[0]->_nestTile = b[0];
  ASSIGN (a[0]->_nestFill, blue);
  b[0]->_nestTile = a[1];
  ASSIGN (b[0]->_nestFill, green);
  ASSIGN (a[0]->_fill, green);
  [a[0] setNeedsDisplay: YES];
  [pa displayIfNeeded];
  got = [self dlgGuardColourOf: a[1]];
  [seen addObject: [NSString stringWithFormat: @"after the outer pass %@", DlgRedrawHex (got)]];
  for (i = 1; i <= 3; i++)
    {
      before[0] = a[0]->_draws; before[1] = a[1]->_draws; before[2] = b[0]->_draws;
      [self dlgSameCycles: 1];
      after[0] = a[0]->_draws; after[1] = a[1]->_draws; after[2] = b[0]->_draws;
      got = [self dlgGuardColourOf: a[1]];
      [seen addObject: [NSString stringWithFormat: @"cycle %lu %@ (draws +%lu/+%lu/+%lu)", (unsigned long)i,
        DlgRedrawHex (got), (unsigned long)(after[0] - before[0]), (unsigned long)(after[1] - before[1]),
        (unsigned long)(after[2] - before[2])]];
    }
  if (!DlgRedrawNear (got, DlgRedrawDimmed (green)))
    {
      [bad addObject: [NSString stringWithFormat: @"A's second tile still %@ after 3 ordinary cycles, wanted %@",
        DlgRedrawHex (got), DlgRedrawHex (DlgRedrawDimmed (green))]];
    }
  if (after[0] != before[0] || after[1] != before[1] || after[2] != before[2])
    {
      [bad addObject: @"still drawing in the third cycle: not quiet"];
    }
  got = [self dlgGuardColourOf: a[0]];
  if (!DlgRedrawNear (got, DlgRedrawDimmed (green)))
    {
      [bad addObject: [NSString stringWithFormat: @"A's first tile %@", DlgRedrawHex (got)]];
    }
  if ([bad count] == 0) [self pass: @"dialog-dim-same-window-stale" detail: [seen componentsJoinedByString: @"; "]];
  else [self fail: @"dialog-dim-same-window-stale" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
    [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];

  /* The same, but the dialog ends before any cycle: no dim anywhere after,
     and quiet. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  a[0]->_nestTile = b[0];
  ASSIGN (a[0]->_nestFill, green);
  b[0]->_nestTile = a[1];
  ASSIGN (b[0]->_nestFill, blue);
  ASSIGN (a[0]->_fill, blue);
  [a[0] setNeedsDisplay: YES];
  [pa displayIfNeeded];
  [self dlgGuardEnd: pa];
  [pa orderFront: nil];
  [self dlgSameCycles: 2];
  before[1] = a[1]->_draws;
  [self dlgSameCycles: 1];
  got = [self dlgGuardColourOf: a[1]];
  [seen addObject: [NSString stringWithFormat: @"ended first: A's second tile %@", DlgRedrawHex (got)]];
  if (!DlgRedrawNear (got, blue)) [bad addObject: [NSString stringWithFormat: @"A's second tile %@, wanted plain %@", DlgRedrawHex (got), DlgRedrawHex (blue)]];
  got = [self dlgGuardColourOf: a[0]];
  [seen addObject: [NSString stringWithFormat: @"A's first tile %@", DlgRedrawHex (got)]];
  if (!DlgRedrawNear (got, blue)) [bad addObject: [NSString stringWithFormat: @"A's first tile %@, wanted plain %@", DlgRedrawHex (got), DlgRedrawHex (blue)]];
  if (a[1]->_draws != before[1]) [bad addObject: @"still drawing: not quiet"];
  if ([bad count] == 0) [self pass: @"dialog-dim-same-window-ended" detail: [seen componentsJoinedByString: @"; "]];
  else [self fail: @"dialog-dim-same-window-ended" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
    [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  [pa orderOut: nil];
  [self dlgGuardEnd: pb];

  /* A tile that nests on every draw, into a tile inside it: any repair
     redraws the nester, which nests again. The window must go quiet. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pp = [self dlgGuardParentAt: 300 tiles: p count: 1];
  p[1] = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (20, 15, 40, 30)]);
  p[1]->_fill = RETAIN (blue);
  [p[0] addSubview: p[1]];
  p[0]->_nestTile = p[1];
  p[0]->_nestAlways = YES;
  ASSIGN (p[0]->_nestFill, blue);
  [p[0] setNeedsDisplay: YES];
  [pp displayIfNeeded];
  [self dlgSameCycles: 3];
  before[0] = p[0]->_draws; before[1] = p[1]->_draws;
  [self dlgSameCycles: 3];
  after[0] = p[0]->_draws; after[1] = p[1]->_draws;
  [seen addObject: [NSString stringWithFormat: @"nester draws +%lu, inner +%lu over cycles 4-6; inner %@",
    (unsigned long)(after[0] - before[0]), (unsigned long)(after[1] - before[1]),
    DlgRedrawHex ([self dlgGuardColourOf: p[1]])]];
  if (after[0] != before[0] || after[1] != before[1]) [bad addObject: @"still drawing after 6 cycles: a redraw loop"];
  p[0]->_nestTile = nil;
  if ([bad count] == 0) [self pass: @"dialog-dim-same-window-bounded" detail: [seen componentsJoinedByString: @"; "]];
  else [self fail: @"dialog-dim-same-window-bounded" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
    [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  [self dlgGuardEnd: pp];
  /* The same with the inner tile a sibling on top, overlapping the nester:
     the repair redraws the nester, which nests again. Only the bound stops
     it; what the last nested pass drew is then left undimmed. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pp = [self dlgGuardParentAt: 300 tiles: p count: 1];
  p[1] = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (60, 30, 80, 40)]);
  p[1]->_fill = RETAIN (blue);
  [[pp contentView] addSubview: p[1]];
  [pp display];
  p[0]->_nestTile = p[1];
  p[0]->_nestAlways = YES;
  ASSIGN (p[0]->_nestFill, blue);
  [p[0] setNeedsDisplay: YES];
  [pp displayIfNeeded];
  [self dlgSameCycles: 3];
  before[0] = p[0]->_draws; before[1] = p[1]->_draws;
  [self dlgSameCycles: 3];
  after[0] = p[0]->_draws; after[1] = p[1]->_draws;
  [seen addObject: [NSString stringWithFormat: @"nester draws %lu in all, +%lu over cycles 4-6; sibling +%lu; sibling %@",
    (unsigned long)after[0], (unsigned long)(after[0] - before[0]), (unsigned long)(after[1] - before[1]),
    DlgRedrawHex ([self dlgGuardColourOf: p[1]])]];
  if (after[0] != before[0] || after[1] != before[1]) [bad addObject: @"still drawing after 6 cycles: a redraw loop"];
  p[0]->_nestTile = nil;
  if ([bad count] == 0) [self pass: @"dialog-dim-same-window-bounded-overlap" detail: [seen componentsJoinedByString: @"; "]];
  else [self fail: @"dialog-dim-same-window-bounded-overlap" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
    [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  [self dlgGuardEnd: pp];
}

/* dialog-dim-lifetime (lead #7643248): a window closed while its repair
   is outstanding must not pass that state to a window made later at the
   same address; and the deferred repair must not leak its rect if
   marking the frame view raises. */
static int QuirkProbeFrameMarkCalls;
static IMP QuirkProbeFrameMarkOriginal;

static void
QuirkProbeRaisingFrameMark (id self, SEL _cmd, NSRect rect)
{
  QuirkProbeFrameMarkCalls++;
  if (QuirkProbeFrameMarkRaises > 0)
    {
      QuirkProbeFrameMarkRaises--;
      [NSException raise: @"QuirkProbeFrameMarkRaise" format: @"raised by the test frame view"];
    }
  ((void (*)(id, SEL, NSRect))QuirkProbeFrameMarkOriginal) (self, _cmd, rect);
}

/* A window's frame view that raises from -setNeedsDisplayInRect: when
   armed. Returns the class to restore. */
static Class
QuirkProbeMakeFrameMarkRaise (NSView *frameView)
{
  Class original = object_getClass (frameView);
  Class sub = objc_getClass ("QuirkProbeRaisingFrameView");
  SEL sel = @selector(setNeedsDisplayInRect:);

  if (sub == Nil)
    {
      Method m = class_getInstanceMethod (original, sel);

      sub = objc_allocateClassPair (original, "QuirkProbeRaisingFrameView", 0);
      class_addMethod (sub, sel, (IMP)QuirkProbeRaisingFrameMark, method_getTypeEncoding (m));
      objc_registerClassPair (sub);
    }
  QuirkProbeFrameMarkOriginal = class_getMethodImplementation (original, sel);
  object_setClass (frameView, sub);
  return original;
}

/* The same-window stale arrangement: A's first tile, drawing, repaints B's
   tile and has B display; B's, drawing, repaints A's second tile and has A
   display (A's own nested pass). */
- (void) dlgLifeArrange: (QuirkProbeDimTile **)a with: (QuirkProbeDimTile *)b
{
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1];

  a[0]->_nestTile = b;
  ASSIGN (a[0]->_nestFill, blue);
  b->_nestTile = a[1];
  ASSIGN (b->_nestFill, green);
  ASSIGN (a[0]->_fill, green);
  [a[0] setNeedsDisplay: YES];
}

- (void) checkDialogDimLifetime
{
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  QuirkProbeDimTile *a[2], *b[1], *c[2];
  NSWindow *pa, *pb, *pc = nil;
  NSMutableArray *bad, *seen, *spare;
  NSColor *got;
  uintptr_t gone;
  NSUInteger tries, windowsBefore, windowsAfter;
  Class valueClass;
  BOOL wasActive = GSDebugAllocationActive (YES);

  /* 1. A closes while its repair is outstanding; a later window at A's
        address gets the same arrangement and must be repaired as usual. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  spare = [NSMutableArray array];
  pb = [self dlgGuardParentAt: 40 tiles: b count: 1];
  {
    CREATE_AUTORELEASE_POOL (pool);
    pa = [self dlgGuardParentAt: 300 tiles: a count: 2];
    [self dlgLifeArrange: a with: b[0]];
    [pa displayIfNeeded];
    got = [self dlgGuardColourOf: a[1]];
    [seen addObject: [NSString stringWithFormat: @"A after its pass %@ (repair outstanding)", DlgRedrawHex (got)]];
    gone = (uintptr_t)pa;
    windowsBefore = GSDebugAllocationCount ([NSWindow class]);
    [self dlgGuardEnd: pa];
    [pa close];
    [_windows removeObjectIdenticalTo: pa];
    pa = nil;
    [pool release];
  }
  windowsAfter = GSDebugAllocationCount ([NSWindow class]);
  [seen addObject: [NSString stringWithFormat: @"A closed: NSWindow instances %lu → %lu",
    (unsigned long)windowsBefore, (unsigned long)windowsAfter]];
  for (tries = 0; tries < 12; tries++)
    {
      NSWindow *w = [self dlgGuardParentAt: 300 tiles: c count: 2];

      if ((uintptr_t)w == gone)
        {
          pc = w;
          break;
        }
      [spare addObject: w];
    }
  if (pc == nil)
    {
      [seen addObject: [NSString stringWithFormat: @"no window came back at A's address in %lu tries: case not reached",
        (unsigned long)tries]];
      [self known: @"dialog-dim-lifetime-reuse" detail: [seen componentsJoinedByString: @"; "]];
    }
  else
    {
      NSUInteger i;

      [seen addObject: [NSString stringWithFormat: @"window %lu came back at A's address", (unsigned long)tries + 1]];
      [self dlgLifeArrange: c with: b[0]];
      [pc displayIfNeeded];
      got = [self dlgGuardColourOf: c[1]];
      [seen addObject: [NSString stringWithFormat: @"its pass %@", DlgRedrawHex (got)]];
      for (i = 1; i <= 2; i++)
        {
          [self dlgSameCycles: 1];
          got = [self dlgGuardColourOf: c[1]];
          [seen addObject: [NSString stringWithFormat: @"cycle %lu %@", (unsigned long)i, DlgRedrawHex (got)]];
        }
      if (!DlgRedrawNear (got, DlgRedrawDimmed (green)))
        {
          [bad addObject: [NSString stringWithFormat: @"the new window's second tile still %@, wanted %@",
            DlgRedrawHex (got), DlgRedrawHex (DlgRedrawDimmed (green))]];
        }
      if ([bad count] == 0) [self pass: @"dialog-dim-lifetime-reuse" detail: [seen componentsJoinedByString: @"; "]];
      else [self fail: @"dialog-dim-lifetime-reuse" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
        [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
      [self dlgGuardEnd: pc];
    }
  {
    NSEnumerator *e = [spare objectEnumerator];
    NSWindow *w;

    while ((w = [e nextObject]) != nil)
      [self dlgGuardEnd: w];
  }

  /* 2. Marking the frame view for the deferred repair raises: the rect
        waiting for it must not be left retained. Armed by A's second tile
        drawing in A's nested pass, so the next mark is the repair's. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  valueClass = [[NSValue valueWithRect: NSZeroRect] class];
  {
    NSView *frameView;
    Class restore;
    NSUInteger valuesBefore, valuesAfter;
    BOOL caught = NO;
    int marksBefore;

    pa = [self dlgGuardParentAt: 300 tiles: a count: 2];
    frameView = [[pa contentView] superview];
    restore = QuirkProbeMakeFrameMarkRaise (frameView);
    [self dlgLifeArrange: a with: b[0]];
    a[1]->_armMarkRaise = YES;
    QuirkProbeFrameMarkRaises = 0;
    {
      CREATE_AUTORELEASE_POOL (pool);
      valuesBefore = GSDebugAllocationCount (valueClass);
      marksBefore = QuirkProbeFrameMarkCalls;
      NS_DURING
        [pa displayIfNeeded];
      NS_HANDLER
        caught = [[localException name] isEqualToString: @"QuirkProbeFrameMarkRaise"];
      NS_ENDHANDLER
      [pool release];
    }
    valuesAfter = GSDebugAllocationCount (valueClass);
    a[1]->_armMarkRaise = NO;
    QuirkProbeFrameMarkRaises = 0;
    object_setClass (frameView, restore);
    [seen addObject: [NSString stringWithFormat: @"the repair's mark raised: %@; frame-view marks during the pass %d; "
      @"%@ instances %lu before, %lu after", caught ? @"caught" : @"no exception",
      QuirkProbeFrameMarkCalls - marksBefore, NSStringFromClass (valueClass),
      (unsigned long)valuesBefore, (unsigned long)valuesAfter]];
    if (caught == NO)
      [bad addObject: @"the mark's exception didn't come through: case not reached"];
    if (valuesAfter > valuesBefore)
      [bad addObject: [NSString stringWithFormat: @"%lu rect value(s) left retained",
        (unsigned long)(valuesAfter - valuesBefore)]];
    /* Afterwards the window still dims what it repaints. */
    [a[1] setNeedsDisplay: YES];
    [pa displayIfNeeded];
    got = [self dlgGuardColourOf: a[1]];
    [seen addObject: [NSString stringWithFormat: @"then a plain repaint %@", DlgRedrawHex (got)]];
    if (!DlgRedrawNear (got, DlgRedrawDimmed (green)))
      [bad addObject: [NSString stringWithFormat: @"after the exception a repaint gives %@", DlgRedrawHex (got)]];
    [self dlgGuardEnd: pa];
  }
  if ([bad count] == 0) [self pass: @"dialog-dim-lifetime-raise" detail: [seen componentsJoinedByString: @"; "]];
  else [self fail: @"dialog-dim-lifetime-raise" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
    [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  [self dlgGuardEnd: pb];
  GSDebugAllocationActive (wasActive);
}

- (void) checkDialogDimGuard
{
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1];
  QuirkProbeDimTile *a[2], *b[1];
  NSWindow *pa, *pb;
  NSMutableArray *bad, *seen;
  NSColor *got;
  BOOL raised;

#define DLGGUARD_EXPECT(what, tile, want) do { \
    got = [self dlgGuardColourOf: (tile)]; \
    [seen addObject: [NSString stringWithFormat: @"%@ %@", (what), DlgRedrawHex (got)]]; \
    if (!DlgRedrawNear (got, (want))) \
      [bad addObject: [NSString stringWithFormat: @"%@: %@, wanted %@", (what), DlgRedrawHex (got), DlgRedrawHex (want)]]; \
  } while (0)
#define DLGGUARD_REPORT(ident) do { \
    if ([bad count] == 0) [self pass: (ident) detail: [seen componentsJoinedByString: @"; "]]; \
    else [self fail: (ident) detail: [NSString stringWithFormat: @"%@ [seen: %@]", \
      [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]]; } while (0)

  /* A's pass displays B: both are dimmed. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 2];
  pb = [self dlgGuardParentAt: 40 tiles: b count: 1];
  a[0]->_nestTile = b[0];
  ASSIGN (a[0]->_nestFill, green);
  ASSIGN (a[0]->_fill, blue);
  [a[0] setNeedsDisplay: YES];
  [pa displayIfNeeded];
  DLGGUARD_EXPECT (@"A", a[0], DlgRedrawDimmed (blue));
  DLGGUARD_EXPECT (@"B, drawn inside A's pass", b[0], DlgRedrawDimmed (green));
  DLGGUARD_REPORT (@"dialog-dim-guard-nested");

  /* A's pass displays B, whose pass displays A again (the same-window
     control): A's nested call gets the plain pass, nothing loops, and
     both windows repair their next repaints. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  a[0]->_nestTile = b[0];
  ASSIGN (a[0]->_nestFill, blue);
  b[0]->_nestTile = a[1];
  ASSIGN (b[0]->_nestFill, green);
  ASSIGN (a[0]->_fill, green);
  [a[0] setNeedsDisplay: YES];
  [pa displayIfNeeded];
  DLGGUARD_EXPECT (@"A", a[0], DlgRedrawDimmed (green));
  DLGGUARD_EXPECT (@"B, inside A", b[0], DlgRedrawDimmed (blue));
  got = [self dlgGuardColourOf: a[1]];
  [seen addObject: [NSString stringWithFormat: @"A's second tile, inside B inside A %@ (%@)", DlgRedrawHex (got),
    DlgRedrawNear (got, DlgRedrawDimmed (green)) ? @"dimmed" : @"plain pass, not repaired"]];
  ASSIGN (a[1]->_fill, blue);
  [a[1] setNeedsDisplay: YES];
  [pa displayIfNeeded];
  DLGGUARD_EXPECT (@"A's second tile, next repaint", a[1], DlgRedrawDimmed (blue));
  ASSIGN (b[0]->_fill, green);
  [b[0] setNeedsDisplay: YES];
  [pb displayIfNeeded];
  DLGGUARD_EXPECT (@"B, next repaint", b[0], DlgRedrawDimmed (green));
  DLGGUARD_REPORT (@"dialog-dim-guard-nested-return");
  [self dlgGuardEnd: pa];
  [self dlgGuardEnd: pb];
  /* Last: before the fix, the exception leaves the guard set for the
     rest of the process. */
  /* An exception while the dirty rects are gathered: it reaches the
     caller, and the next repaint, in that window or another, is dimmed. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 1];
  pb = [self dlgGuardParentAt: 40 tiles: b count: 1];
  a[0]->_raises = 1;
  ASSIGN (a[0]->_fill, green);
  [a[0] setNeedsDisplay: YES];
  raised = NO;
  NS_DURING
    {
      [pa displayIfNeeded];
    }
  NS_HANDLER
    {
      raised = [[localException name] isEqualToString: @"QuirkProbeDimTileRaise"];
    }
  NS_ENDHANDLER
  [seen addObject: raised ? @"raised to the caller" : @"not raised"];
  if (raised == NO)
    {
      [bad addObject: @"the exception didn't reach the caller"];
    }
  a[0]->_raises = 0;
  ASSIGN (a[0]->_fill, blue);
  [a[0] setNeedsDisplay: YES];
  [pa displayIfNeeded];
  DLGGUARD_EXPECT (@"after, same window", a[0], DlgRedrawDimmed (blue));
  ASSIGN (b[0]->_fill, green);
  [b[0] setNeedsDisplay: YES];
  [pb displayIfNeeded];
  DLGGUARD_EXPECT (@"after, other window", b[0], DlgRedrawDimmed (green));
  DLGGUARD_REPORT (@"dialog-dim-guard-exception");
  [self dlgGuardEnd: pa];
  [self dlgGuardEnd: pb];

#undef DLGGUARD_EXPECT
#undef DLGGUARD_REPORT
}

/* Dialog dim with direct -display (dim-flash's per-window hold) where the
   earlier fixtures don't reach (dim-flash-impl-20261224 "not natively
   tested"): a sibling displayed inside a sibling's draw; a window without
   a dialog, and one with, displayed inside a dimmed window's draw; the
   dialog ending inside a draw; an exception from -drawRect:; and the
   parent resized while dimmed. Each reads the window's buffer right after
   the call and after 2 ordinary cycles, and counts draws in 3 more. */
- (NSString *) dlgNestRead: (QuirkProbeDimTile *)tile want: (NSColor *)want name: (NSString *)name
                       bad: (NSMutableArray *)bad
{
  NSColor *now = [self dlgGuardColourOf: tile];
  NSColor *later;
  NSUInteger draws;

  [self dlgSameCycles: 2];
  later = [self dlgGuardColourOf: tile];
  draws = tile->_draws;
  [self dlgSameCycles: 3];
  if (DlgRedrawNear (later, want) == NO)
    [bad addObject: [NSString stringWithFormat: @"%@: %@ after 2 cycles, wanted %@", name, DlgRedrawHex (later), DlgRedrawHex (want)]];
  if (tile->_draws != draws)
    [bad addObject: [NSString stringWithFormat: @"%@: +%lu draws in 3 idle cycles", name, (unsigned long)(tile->_draws - draws)]];
  return [NSString stringWithFormat: @"%@ %@ right after, %@ after 2 cycles (want %@), +%lu draws idle",
    name, DlgRedrawHex (now), DlgRedrawHex (later), DlgRedrawHex (want), (unsigned long)(tile->_draws - draws)];
}

- (void) checkDialogDimDirectNesting
{
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1];
  NSColor *yellow = [NSColor colorWithCalibratedRed: 1 green: 1 blue: 0 alpha: 1];
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  QuirkProbeDimTile *a[2], *b[1], *q;
  NSWindow *pa, *pb, *plain, *panel;
  NSMutableArray *bad, *seen;
  BOOL raised;

#define DLGNEST_REPORT(ident) do { \
    if ([bad count] == 0) [self pass: (ident) detail: [seen componentsJoinedByString: @"; "]]; \
    else [self fail: (ident) detail: [NSString stringWithFormat: @"%@ [seen: %@]", \
      [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]]; } while (0)

  /* 1. Same window: A's direct display displays its sibling B directly. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 2];
  a[0]->_nestTile = a[1];
  a[0]->_nestDirect = YES;
  ASSIGN (a[0]->_nestFill, green);
  ASSIGN (a[0]->_fill, blue);
  [a[0] display];
  [seen addObject: [self dlgNestRead: a[0] want: DlgRedrawDimmed (blue) name: @"A" bad: bad]];
  [seen addObject: [self dlgNestRead: a[1] want: DlgRedrawDimmed (green) name: @"sibling B inside A" bad: bad]];
  DLGNEST_REPORT (@"dialog-dim-nest-sibling-direct");
  [self dlgGuardEnd: pa];

  /* 2. Across windows: a dimmed window's draw displays a tile in a window
     with no dialog (must stay plain) and one in a window with its own
     dialog (dimmed). */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 1];
  pb = [self dlgGuardParentAt: 40 tiles: b count: 1];
  plain = [self windowWithFrame: NSMakeRect (520, 300, 200, 120) title: @"QuirkProbe Dialog Nest Plain"];
  q = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (20, 20, 80, 60)]);
  q->_fill = RETAIN (red);
  [[plain contentView] addSubview: q];
  [plain orderFront: nil];
  [plain display];
  a[0]->_nestTile = q;
  a[0]->_nestDirect = YES;
  ASSIGN (a[0]->_nestFill, yellow);
  ASSIGN (a[0]->_fill, blue);
  [a[0] display];
  [seen addObject: [self dlgNestRead: a[0] want: DlgRedrawDimmed (blue) name: @"A" bad: bad]];
  [seen addObject: [self dlgNestRead: q want: yellow name: @"no-dialog window inside A" bad: bad]];
  a[0]->_nestTile = b[0];
  a[0]->_nestDirect = YES;
  ASSIGN (a[0]->_nestFill, green);
  ASSIGN (a[0]->_fill, yellow);
  [a[0] display];
  [seen addObject: [self dlgNestRead: a[0] want: DlgRedrawDimmed (yellow) name: @"A again" bad: bad]];
  [seen addObject: [self dlgNestRead: b[0] want: DlgRedrawDimmed (green) name: @"dialog window inside A" bad: bad]];
  /* The plain window, repainted on its own afterwards: still plain. */
  ASSIGN (q->_fill, blue);
  [q display];
  [seen addObject: [self dlgNestRead: q want: blue name: @"no-dialog window afterwards" bad: bad]];
  DLGNEST_REPORT (@"dialog-dim-nest-cross-window-direct");
  [self dlgGuardEnd: pa];
  [self dlgGuardEnd: pb];
  [plain orderOut: nil];

  /* 3. The dialog ends while the parent draws (direct display): the tile
     ends up plain, a later repaint is plain, and a new dialog dims again. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 1];
  panel = DlgOwnTarget (pa);
  a[0]->_endParent = pa;
  a[0]->_endPanel = panel;
  ASSIGN (a[0]->_fill, green);
  [a[0] display];
  [panel orderOut: nil];
  [seen addObject: [self dlgNestRead: a[0] want: green name: @"ended inside the draw" bad: bad]];
  ASSIGN (a[0]->_fill, blue);
  [a[0] display];
  [seen addObject: [self dlgNestRead: a[0] want: blue name: @"next repaint" bad: bad]];
  panel = [self dlgOwnPanelOver: pa at: 0 colour: [NSColor colorWithCalibratedWhite: 0.5 alpha: 1]];
  [panel setFrameOrigin: NSMakePoint (NSMinX ([pa frame]) + 260, NSMinY ([pa frame]) + 120)];
  DlgOwnPost (@"TRDialogWillShowNotification", pa, panel);
  [pa display];
  ASSIGN (a[0]->_fill, yellow);
  [a[0] display];
  [seen addObject: [self dlgNestRead: a[0] want: DlgRedrawDimmed (yellow) name: @"a new dialog" bad: bad]];
  DLGNEST_REPORT (@"dialog-dim-nest-end-inside-draw");
  [self dlgGuardEnd: pa];

  /* 4. An exception from -drawRect: during a direct display: it reaches
     the caller, and the next repaints, in that window and another dimmed
     one, are dimmed and the windows go quiet (the hold was released). */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 1];
  pb = [self dlgGuardParentAt: 40 tiles: b count: 1];
  a[0]->_drawRaises = 1;
  ASSIGN (a[0]->_fill, green);
  raised = NO;
  NS_DURING
    {
      [a[0] display];
    }
  NS_HANDLER
    {
      raised = [[localException name] isEqualToString: @"QuirkProbeDimTileDrawRaise"];
    }
  NS_ENDHANDLER
  [seen addObject: raised ? @"raised to the caller" : @"not raised"];
  if (raised == NO)
    [bad addObject: @"the exception didn't reach the caller"];
  a[0]->_drawRaises = 0;
  ASSIGN (a[0]->_fill, blue);
  [a[0] display];
  [seen addObject: [self dlgNestRead: a[0] want: DlgRedrawDimmed (blue) name: @"same window after" bad: bad]];
  ASSIGN (b[0]->_fill, yellow);
  [b[0] display];
  [seen addObject: [self dlgNestRead: b[0] want: DlgRedrawDimmed (yellow) name: @"other window after" bad: bad]];
  DLGNEST_REPORT (@"dialog-dim-nest-draw-exception");
  [self dlgGuardEnd: pa];
  [self dlgGuardEnd: pb];

  /* 5. The parent grows while dimmed: a tile pinned to the right edge,
     moved into the new area, is dimmed, and the window goes quiet. */
  bad = [NSMutableArray array];
  seen = [NSMutableArray array];
  pa = [self dlgGuardParentAt: 300 tiles: a count: 2];
  [a[1] setAutoresizingMask: NSViewMinXMargin];
  ASSIGN (a[1]->_fill, green);
  [pa setFrame: NSMakeRect (NSMinX ([pa frame]), NSMinY ([pa frame]), NSWidth ([pa frame]) + 120, NSHeight ([pa frame]))
       display: YES];
  [seen addObject: [NSString stringWithFormat: @"tile moved to x %g", NSMinX ([a[1] frame])]];
  [seen addObject: [self dlgNestRead: a[1] want: DlgRedrawDimmed (green) name: @"pinned tile after the resize" bad: bad]];
  [seen addObject: [self dlgNestRead: a[0] want: DlgRedrawDimmed (red) name: @"left tile after the resize" bad: bad]];
  DLGNEST_REPORT (@"dialog-dim-nest-resize");
  [self dlgGuardEnd: pa];
#undef DLGNEST_REPORT
}

/* A dialog's panel that moves or grows after it's shown (TRDialog refits
   its content): the shadow must follow it, and its corners must show the
   window as it is under its new place. The panel's frame changes when the
   window server says it moved, so the run loop turns (ordinary cycles,
   nothing dirtied) before anything is read. */
- (void) checkDialogDimPanelMoved
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  NSWindow *parent = [self windowWithFrame: NSMakeRect (80, 260, 400, 260) title: @"QuirkProbe Dialog Moved"];
  QuirkProbeDimTile *tile = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (240, 120, 140, 120)]);
  NSView *frameView;
  NSPanel *panel;
  NSPoint oldEdge, cornerAtNew;
  NSColor *edgeBefore, *edgeAfter, *plainDim, *corner, *under;
  NSImage *pattern;
  NSBitmapImageRep *rep;
  NSMutableArray *stale = [NSMutableArray array];

  tile->_fill = RETAIN (red);
  [[parent contentView] addSubview: tile];
  [parent orderFront: nil];
  [parent display];
  frameView = [[parent contentView] superview];
  panel = [self dlgOwnPanelOver: parent at: 20 colour: grey];
  [panel setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 30, NSMinY ([parent frame]) + 110)];
  DlgOwnPost (willShow, parent, panel);
  [parent display];
  /* Just below the panel's old bottom edge, in its shadow. */
  oldEdge = [frameView convertPoint: [parent convertScreenToBase:
    NSMakePoint (NSMinX ([panel frame]) + 60, NSMinY ([panel frame]) - 4)] fromView: nil];
  edgeBefore = DlgRedrawRead (parent, oldEdge);
  plainDim = DlgRedrawRead (parent, [frameView convertPoint: NSMakePoint (20, 20) fromView: [parent contentView]]);

  /* Over the red tile now, as a refit or a move would put it. */
  [panel setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 250, NSMinY ([parent frame]) + 140)];
  [self dlgSameCycles: 2];
  [parent displayIfNeeded];
  edgeAfter = DlgRedrawRead (parent, oldEdge);
  if (DlgRedrawNear (edgeAfter, edgeBefore) && DlgRedrawNear (edgeAfter, plainDim) == NO)
    {
      [stale addObject: [NSString stringWithFormat: @"shadow left at the old place (%@, plain dim %@)",
        DlgRedrawHex (edgeAfter), DlgRedrawHex (plainDim)]];
    }
  /* The corner: what the panel shows there against what the window has
     under it now. */
  pattern = [[panel backgroundColor] patternImage];
  rep = (pattern != nil) ? (NSBitmapImageRep *)[[pattern representations] objectAtIndex: 0] : nil;
  cornerAtNew = [frameView convertPoint: [parent convertScreenToBase:
    NSMakePoint (NSMinX ([panel frame]) + 1, NSMaxY ([panel frame]) - 2)] fromView: nil];
  under = DlgRedrawRead (parent, cornerAtNew);
  corner = ([rep isKindOfClass: [NSBitmapImageRep class]]) ? [rep colorAtX: 1 y: 1] : nil;
  if (corner != nil && DlgRedrawNear (corner, under) == NO)
    {
      [stale addObject: [NSString stringWithFormat: @"corner shows %@, the window has %@ there now",
        DlgRedrawHex (corner), DlgRedrawHex (under)]];
    }
  /* Grown, as a refit makes it: the corners are read again, at the new
     size. */
  [panel setFrame: NSMakeRect (NSMinX ([panel frame]) - 20, NSMinY ([panel frame]) - 30,
                               NSWidth ([panel frame]) + 20, NSHeight ([panel frame]) + 30)
          display: YES];
  [self dlgSameCycles: 2];
  pattern = [[panel backgroundColor] patternImage];
  if (pattern == nil || NSEqualSizes ([pattern size], [panel frame].size) == NO)
    {
      [stale addObject: [NSString stringWithFormat: @"after growing to %@ the corners are from a %@ read",
        NSStringFromSize ([panel frame].size), pattern != nil ? NSStringFromSize ([pattern size]) : @"no"]];
    }
  if ([stale count] > 0)
    [self fail: @"dialog-dim-panel-moved" detail: [stale componentsJoinedByString: @"; "]];
  else
    [self pass: @"dialog-dim-panel-moved" detail: [NSString stringWithFormat:
      @"shadow and corners follow the panel (old edge %@ → %@, plain dim %@; corner %@ over %@)",
      DlgRedrawHex (edgeBefore), DlgRedrawHex (edgeAfter), DlgRedrawHex (plainDim),
      DlgRedrawHex (corner), DlgRedrawHex (under)]];
  DlgOwnPost (didEnd, parent, panel);
  [panel orderOut: nil];
  [parent orderOut: nil];
}

/* Overnight #653: the dim's remaining cases. Each reads the window's
   buffer as it is (DlgRedrawRead), never re-rendered. */

/* What a dialog panel's top-left corner shows (its pattern, read at 1,1)
   against what the parent's buffer holds under that point now. */
- (NSString *) dlgCornerOf: (NSPanel *)panel over: (NSWindow *)parent stale: (BOOL *)stale
{
  NSView *frameView = [[parent contentView] superview];
  NSColor *background = [panel backgroundColor];
  /* A plain colour raises on -patternImage: no read-back at all. */
  NSImage *pattern = [[background colorSpaceName] isEqualToString: NSPatternColorSpace] ? [background patternImage] : nil;
  NSBitmapImageRep *rep = (pattern != nil) ? (NSBitmapImageRep *)[[pattern representations] objectAtIndex: 0] : nil;
  NSPoint at = [frameView convertPoint: [parent convertScreenToBase:
    NSMakePoint (NSMinX ([panel frame]) + 1, NSMaxY ([panel frame]) - 2)] fromView: nil];
  NSColor *under = DlgRedrawRead (parent, at);
  NSColor *corner = [rep isKindOfClass: [NSBitmapImageRep class]] ? [rep colorAtX: 1 y: 1] : nil;

  *stale = (corner == nil || DlgRedrawNear (corner, under) == NO);
  if (pattern == nil)
    return [NSString stringWithFormat: @"no read-back (plain %@) over %@", DlgRedrawHex (background), DlgRedrawHex (under)];
  return [NSString stringWithFormat: @"corner %@ over %@", DlgRedrawHex (corner), DlgRedrawHex (under)];
}

/* Nested coordinates and clipping: a tile in an offset container, and a
   tile as a scroll view's document, scrolled, marked past its clip. */
- (void) checkDialogDimNestedClipped
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1];
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSMutableArray *bad = [NSMutableArray array];
  NSMutableArray *seen = [NSMutableArray array];
  NSWindow *parent = [self windowWithFrame: NSMakeRect (80, 260, 420, 280) title: @"QuirkProbe Dialog Nested"];
  NSView *frameView, *outer, *inner;
  NSScrollView *scroll;
  QuirkProbeDimTile *nested, *doc;
  NSPanel *panel;
  NSPoint atNested, atDoc, atPlain;
  NSColor *plain, *got;
  NSUInteger docDraws;

#define DLGGAP_EXPECT(what, point, want) do { \
    got = DlgRedrawRead (parent, (point)); \
    [seen addObject: [NSString stringWithFormat: @"%@ %@", (what), DlgRedrawHex (got)]]; \
    if (!DlgRedrawNear (got, (want))) \
      [bad addObject: [NSString stringWithFormat: @"%@: %@, wanted %@", (what), DlgRedrawHex (got), DlgRedrawHex (want)]]; \
  } while (0)

  outer = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (15, 15, 250, 200)]);
  inner = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (20, 25, 200, 150)]);
  nested = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (130, 90, 50, 40)]);
  nested->_fill = RETAIN (red);
  [inner addSubview: nested];
  [outer addSubview: inner];
  [[parent contentView] addSubview: outer];
  scroll = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 110, 90)]);
  [scroll setHasVerticalScroller: NO];
  [scroll setHasHorizontalScroller: NO];
  doc = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (0, 0, 400, 400)]);
  doc->_fill = RETAIN (red);
  [scroll setDocumentView: doc];
  [[scroll contentView] scrollToPoint: NSMakePoint (100, 100)];
  [scroll reflectScrolledClipView: [scroll contentView]];
  [inner addSubview: scroll];
  [parent orderFront: nil];
  [parent display];
  frameView = [[parent contentView] superview];
  atNested = [frameView convertPoint: NSMakePoint (25, 20) fromView: nested];
  atDoc = [frameView convertPoint: NSMakePoint (NSMidX ([[scroll contentView] bounds]), NSMidY ([[scroll contentView] bounds]))
                         fromView: [scroll contentView]];
  atPlain = [frameView convertPoint: NSMakePoint (5, 5) fromView: [parent contentView]];
  plain = DlgRedrawRead (parent, atPlain);

  panel = [self dlgOwnPanelOver: parent at: 280 colour: grey];
  [panel setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 290, NSMinY ([parent frame]) + 170)];
  DlgOwnPost (willShow, parent, panel);
  [parent display];
  DLGGAP_EXPECT (@"shown, nested", atNested, DlgRedrawDimmed (red));
  DLGGAP_EXPECT (@"shown, document", atDoc, DlgRedrawDimmed (red));

  ASSIGN (nested->_fill, green);
  [nested setNeedsDisplay: YES];
  [parent displayIfNeeded];
  DLGGAP_EXPECT (@"nested repainted", atNested, DlgRedrawDimmed (green));

  /* Marked whole: most of it is outside the clip. */
  docDraws = doc->_draws;
  ASSIGN (doc->_fill, green);
  [doc setNeedsDisplayInRect: [doc bounds]];
  [parent displayIfNeeded];
  DLGGAP_EXPECT (@"document marked past its clip", atDoc, DlgRedrawDimmed (green));
  DLGGAP_EXPECT (@"plain after the document", atPlain, DlgRedrawDimmed (plain));
  if (doc->_draws == docDraws)
    [bad addObject: @"the document never redrew: the step says nothing"];

  /* Scrolled: the clip view copies what is already dimmed and marks the
     strip it exposes. */
  ASSIGN (doc->_fill, blue);
  [[scroll contentView] scrollToPoint: NSMakePoint (130, 130)];
  [scroll reflectScrolledClipView: [scroll contentView]];
  [parent displayIfNeeded];
  {
    NSPoint atStrip = [frameView convertPoint: NSMakePoint (NSMaxX ([[scroll contentView] bounds]) - 3,
                                                            NSMidY ([[scroll contentView] bounds]))
                                     fromView: [scroll contentView]];
    NSPoint atCopied = [frameView convertPoint: NSMakePoint (NSMinX ([[scroll contentView] bounds]) + 3,
                                                             NSMinY ([[scroll contentView] bounds]) + 3)
                                      fromView: [scroll contentView]];
    NSColor *copied = DlgRedrawRead (parent, atCopied);

    DLGGAP_EXPECT (@"scrolled, exposed strip", atStrip, DlgRedrawDimmed (blue));
    [seen addObject: [NSString stringWithFormat: @"scrolled, copied corner %@", DlgRedrawHex (copied)]];
    if (DlgRedrawNear (copied, DlgRedrawDimmed (green)) == NO && DlgRedrawNear (copied, DlgRedrawDimmed (blue)) == NO)
      [bad addObject: [NSString stringWithFormat: @"scrolled, copied corner %@: neither dimmed green nor dimmed blue",
        DlgRedrawHex (copied)]];
  }
  DLGGAP_EXPECT (@"plain after the scroll", atPlain, DlgRedrawDimmed (plain));

  DlgOwnPost (didEnd, parent, panel);
  [parent displayIfNeeded];
  ASSIGN (nested->_fill, blue);
  [nested setNeedsDisplay: YES];
  [parent displayIfNeeded];
  DLGGAP_EXPECT (@"ended, nested", atNested, blue);
  DLGGAP_EXPECT (@"ended, plain", atPlain, plain);

  if ([bad count] == 0)
    [self pass: @"dialog-dim-nested-clipped" detail: [seen componentsJoinedByString: @"; "]];
  else
    [self fail: @"dialog-dim-nested-clipped" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
      [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  [panel orderOut: nil];
  [parent orderOut: nil];
}

/* Paths around -[NSWindow displayIfNeeded]: a view's own -display, its
   -displayRect:, and the frame view's -displayIfNeeded (as orderWindow:
   calls it). Each read right after, and again after two ordinary cycles
   with nothing dirtied (does it recover on its own?). */
- (void) checkDialogDimDirectDisplay
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSArray *fills = [NSArray arrayWithObjects:
    [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1],
    [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1],
    [NSColor colorWithCalibratedRed: 1 green: 1 blue: 0 alpha: 1], nil];
  NSArray *names = [NSArray arrayWithObjects: @"view -display", @"view -displayRect:", @"frame view -displayIfNeeded", nil];
  NSMutableArray *bad = [NSMutableArray array];
  NSMutableArray *seen = [NSMutableArray array];
  NSWindow *parent = [self windowWithFrame: NSMakeRect (80, 260, 400, 260) title: @"QuirkProbe Dialog Direct"];
  QuirkProbeDimTile *tile = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (20, 20, 80, 60)]);
  NSView *frameView;
  NSPanel *panel;
  NSPoint atTile;
  NSUInteger i, draws;

  tile->_fill = RETAIN (red);
  [[parent contentView] addSubview: tile];
  [parent orderFront: nil];
  [parent display];
  frameView = [[parent contentView] superview];
  atTile = [frameView convertPoint: NSMakePoint (40, 30) fromView: tile];
  panel = [self dlgOwnPanelOver: parent at: 250 colour: grey];
  [panel setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 260, NSMinY ([parent frame]) + 150)];
  DlgOwnPost (willShow, parent, panel);
  [parent display];

  for (i = 0; i < [fills count]; i++)
    {
      NSColor *fill = [fills objectAtIndex: i];
      NSString *name = [names objectAtIndex: i];
      NSColor *now, *later;

      ASSIGN (tile->_fill, fill);
      if (i == 0)
        [tile display];
      else if (i == 1)
        [tile displayRect: [tile bounds]];
      else
        {
          [tile setNeedsDisplay: YES];
          [frameView displayIfNeeded];
        }
      now = DlgRedrawRead (parent, atTile);
      [self dlgSameCycles: 2];
      later = DlgRedrawRead (parent, atTile);
      draws = tile->_draws;
      [self dlgSameCycles: 3];
      [seen addObject: [NSString stringWithFormat: @"%@: right after %@, after 2 cycles %@ (dimmed is %@), then +%lu draws in 3 cycles",
        name, DlgRedrawHex (now), DlgRedrawHex (later), DlgRedrawHex (DlgRedrawDimmed (fill)),
        (unsigned long)(tile->_draws - draws)]];
      if (tile->_draws != draws)
        [bad addObject: [NSString stringWithFormat: @"%@: not quiet, +%lu draws in 3 cycles with nothing dirtied",
          name, (unsigned long)(tile->_draws - draws)]];
      if (DlgRedrawNear (later, DlgRedrawDimmed (fill)) == NO)
        [bad addObject: [NSString stringWithFormat: @"%@: still %@ after 2 cycles, wanted %@",
          name, DlgRedrawHex (later), DlgRedrawHex (DlgRedrawDimmed (fill))]];
    }

  if ([bad count] == 0)
    [self pass: @"dialog-dim-direct-display" detail: [seen componentsJoinedByString: @"; "]];
  else
    [self fail: @"dialog-dim-direct-display" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
      [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  DlgOwnPost (didEnd, parent, panel);
  [panel orderOut: nil];
  [parent orderOut: nil];
}

/* The corners of a panel when what is under its corner changes without a
   move: (a) a repaint under it, one dialog; (b) the parent grows while two
   dialogs are up, then the top one ends (the lower one's corners must
   show the grown window: #2381 P1). (c) is (b) with one dialog, the
   control that the resize alone is handled. */
- (void) checkDialogDimCornersFollowContent
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSMutableArray *bad = [NSMutableArray array];
  NSMutableArray *seen = [NSMutableArray array];
  int run;

  for (run = 0; run < 3; run++)
    {
      NSWindow *parent = [self windowWithFrame: NSMakeRect (80, 200, 400, 260) title: @"QuirkProbe Dialog Corners"];
      QuirkProbeDimTile *tile = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSZeroRect]);
      NSPanel *a, *b = nil;
      NSPoint corner;
      NSString *what;
      BOOL stale;
      CGFloat grow = 60;

      [parent orderFront: nil];
      [parent display];
      a = [self dlgOwnPanelOver: parent at: 30 colour: grey];
      [a setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 30, NSMinY ([parent frame]) + 80)];
      /* A's top-left corner in the content view. */
      corner = [[parent contentView] convertPoint: [parent convertScreenToBase:
        NSMakePoint (NSMinX ([a frame]) + 1, NSMaxY ([a frame]) - 2)] fromView: nil];
      if (run == 0)
        {
          /* Under the corner from the start. */
          [tile setFrame: NSMakeRect (corner.x - 10, corner.y - 10, 20, 20)];
          tile->_fill = RETAIN (red);
        }
      else
        {
          /* Kept to the top: below the corner now, under it once the
             window is taller by `grow`. */
          [tile setFrame: NSMakeRect (corner.x - 10, corner.y - grow - 10, 20, 20)];
          [tile setAutoresizingMask: NSViewMinYMargin];
          tile->_fill = RETAIN (red);
        }
      [[parent contentView] addSubview: tile];
      [parent display];
      DlgOwnPost (willShow, parent, a);
      if (run == 1)
        {
          b = [self dlgOwnPanelOver: parent at: 250 colour: grey];
          [b setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 250, NSMinY ([parent frame]) + 60)];
          DlgOwnPost (willShow, parent, b);
        }
      [parent display];
      if (run == 0)
        {
          ASSIGN (tile->_fill, green);
          [tile setNeedsDisplay: YES];
          [parent displayIfNeeded];
          [self dlgSameCycles: 2];
          what = [self dlgCornerOf: a over: parent stale: &stale];
          [seen addObject: [NSString stringWithFormat: @"repaint under the corner: %@", what]];
          if (stale)
            [bad addObject: [NSString stringWithFormat: @"repaint under the corner: %@", what]];
        }
      else
        {
          NSRect f = [parent frame];

          [parent setFrame: NSMakeRect (NSMinX (f), NSMinY (f), NSWidth (f), NSHeight (f) + grow) display: YES];
          [self dlgSameCycles: 2];
          [parent displayIfNeeded];
          if (b != nil)
            {
              DlgOwnPost (didEnd, parent, b);
              [b orderOut: nil];
              [self dlgSameCycles: 2];
              [parent displayIfNeeded];
            }
          what = [self dlgCornerOf: a over: parent stale: &stale];
          [seen addObject: [NSString stringWithFormat: @"%@: %@",
            run == 1 ? @"grown with two up, top ended" : @"grown with one up (control)", what]];
          if (stale)
            [bad addObject: [NSString stringWithFormat: @"%@: %@",
              run == 1 ? @"grown with two up, top ended" : @"grown with one up (control)", what]];
        }
      DlgOwnPost (didEnd, parent, a);
      [a orderOut: nil];
      [parent orderOut: nil];
    }

  if ([bad count] == 0)
    [self pass: @"dialog-dim-corners-follow-content" detail: [seen componentsJoinedByString: @"; "]];
  else
    [self fail: @"dialog-dim-corners-follow-content" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
      [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
}

/* #2392 R1: a dialog up, then the colour scheme switched live (the
   probe's own GSettings keyfile, as GNOME would): the panel's corners
   must show the dimmed window in the new scheme. The scheme is put back
   after. */
static BOOL QuirkProbeSettingsChanged = NO;

- (void) noteDesktopSettingsChanged: (NSNotification *)notification
{
  QuirkProbeSettingsChanged = YES;
}

static NSString *
QuirkProbeGSettings (NSArray *arguments)
{
  NSTask *task = AUTORELEASE ([[NSTask alloc] init]);
  NSPipe *pipe = [NSPipe pipe];
  NSData *data;

  [task setLaunchPath: @"/usr/bin/gsettings"];
  [task setArguments: arguments];
  [task setStandardOutput: pipe];
  NS_DURING
    [task launch];
  NS_HANDLER
    return nil;
  NS_ENDHANDLER
  data = [[pipe fileHandleForReading] readDataToEndOfFile];
  [task waitUntilExit];
  if ([task terminationStatus] != 0)
    return nil;
  return AUTORELEASE ([[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding]);
}

/* Sets the scheme and waits for the theme to take it (at most 5 s). */
- (BOOL) dlgSetScheme: (NSString *)scheme
{
  NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: 5.0];

  QuirkProbeSettingsChanged = NO;
  if (QuirkProbeGSettings ([NSArray arrayWithObjects: @"set", @"org.gnome.desktop.interface",
                                    @"color-scheme", scheme, nil]) == nil)
    return NO;
  while (QuirkProbeSettingsChanged == NO && [limit timeIntervalSinceNow] > 0)
    {
      [[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
                               beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
    }
  return QuirkProbeSettingsChanged;
}

- (void) checkDialogDimSchemeSwitch
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSString *before = [QuirkProbeGSettings ([NSArray arrayWithObjects: @"get", @"org.gnome.desktop.interface",
                                                    @"color-scheme", nil])
    stringByTrimmingCharactersInSet: [NSCharacterSet characterSetWithCharactersInString: @"'\n "]];
  NSString *other;
  NSWindow *parent;
  NSPanel *panel;
  NSView *frameView;
  NSPoint inside;
  NSColor *underBefore, *underAfter;
  NSString *what1, *what2;
  BOOL stale1, stale2, switched;

  if (before == nil)
    {
      [self skip: @"dialog-dim-scheme-switch" detail: @"gsettings not usable here"];
      return;
    }
  other = [before isEqualToString: @"prefer-dark"] ? @"default" : @"prefer-dark";
  [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(noteDesktopSettingsChanged:)
                                               name: @"GnomeThemeDesktopSettingsDidChangeNotification" object: nil];
  parent = [self windowWithFrame: NSMakeRect (80, 220, 400, 260) title: @"QuirkProbe Dialog Scheme"];
  [parent orderFront: nil];
  [parent display];
  frameView = [[parent contentView] superview];
  panel = [self dlgOwnPanelOver: parent at: 30 colour: grey];
  [panel setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 30, NSMinY ([parent frame]) + 80)];
  DlgOwnPost (willShow, parent, panel);
  [parent display];
  /* Clear of the panel, for the window's own dimmed colour. */
  inside = [frameView convertPoint: NSMakePoint (NSMaxX ([[parent contentView] bounds]) - 10, 10)
                          fromView: [parent contentView]];
  underBefore = DlgRedrawRead (parent, inside);
  what1 = [self dlgCornerOf: panel over: parent stale: &stale1];

  switched = [self dlgSetScheme: other];
  [self dlgSameCycles: 2];
  [parent displayIfNeeded];
  underAfter = DlgRedrawRead (parent, inside);
  what2 = [self dlgCornerOf: panel over: parent stale: &stale2];

  DlgOwnPost (didEnd, parent, panel);
  [panel orderOut: nil];
  [parent orderOut: nil];
  [self dlgSetScheme: before];
  [self dlgSameCycles: 1];
  [[NSNotificationCenter defaultCenter] removeObserver: self
                                                  name: @"GnomeThemeDesktopSettingsDidChangeNotification" object: nil];
  {
    NSString *detail = [NSString stringWithFormat: @"%@ -> %@: window %@ -> %@; before: %@; after: %@",
      before, other, DlgRedrawHex (underBefore), DlgRedrawHex (underAfter), what1, what2];

    if (switched == NO || DlgRedrawNear (underBefore, underAfter))
      [self skip: @"dialog-dim-scheme-switch" detail: [@"no live change seen; " stringByAppendingString: detail]];
    else if (stale1 || stale2)
      [self fail: @"dialog-dim-scheme-switch" detail: detail];
    else
      [self pass: @"dialog-dim-scheme-switch" detail: detail];
  }
}

/* The theme switched away with a dim up, then back: the overlay goes with
   it, the panel's own colour comes back, a repaint is plain, and nothing
   is widened or dimmed after. Last in its run: it changes the theme. */
- (void) checkDialogDimThemeTeardown
{
  NSString *willShow = @"TRDialogWillShowNotification";
  NSString *didEnd = @"TRDialogDidEndNotification";
  NSColor *red = [NSColor colorWithCalibratedRed: 1 green: 0 blue: 0 alpha: 1];
  NSColor *green = [NSColor colorWithCalibratedRed: 0 green: 1 blue: 0 alpha: 1];
  NSColor *blue = [NSColor colorWithCalibratedRed: 0 green: 0 blue: 1 alpha: 1];
  NSColor *grey = [NSColor colorWithCalibratedWhite: 0.5 alpha: 1];
  NSMutableArray *bad = [NSMutableArray array];
  NSMutableArray *seen = [NSMutableArray array];
  NSWindow *parent = [self windowWithFrame: NSMakeRect (80, 260, 400, 260) title: @"QuirkProbe Dialog Teardown"];
  QuirkProbeDimTile *tile = AUTORELEASE ([[QuirkProbeDimTile alloc] initWithFrame: NSMakeRect (20, 20, 80, 60)]);
  GSTheme *adwaita = RETAIN ([GSTheme theme]);
  NSView *frameView;
  NSPanel *panel;
  NSPoint atTile;
  NSColor *got;

  tile->_fill = RETAIN (red);
  [[parent contentView] addSubview: tile];
  [parent orderFront: nil];
  [parent display];
  frameView = [[parent contentView] superview];
  atTile = [frameView convertPoint: NSMakePoint (40, 30) fromView: tile];
  panel = [self dlgOwnPanelOver: parent at: 250 colour: grey];
  [panel setFrameOrigin: NSMakePoint (NSMinX ([parent frame]) + 260, NSMinY ([parent frame]) + 150)];
  DlgOwnPost (willShow, parent, panel);
  [parent display];
  [seen addObject: [NSString stringWithFormat: @"up: overlays %lu, panel pattern %@",
    (unsigned long)DlgOwnOverlays (parent), [[panel backgroundColor] patternImage] != nil ? @"yes" : @"no"]];

  NS_DURING
    {
      [GSTheme setTheme: nil];
      [self dlgSameCycles: 1];
      [seen addObject: [NSString stringWithFormat: @"theme off: overlays %lu, panel colour %@",
        (unsigned long)DlgOwnOverlays (parent), DlgRedrawHex ([panel backgroundColor])]];
      if (DlgOwnOverlays (parent) != 0)
        [bad addObject: @"theme off: overlay left"];
      if (DlgRedrawNear ([panel backgroundColor], grey) == NO)
        [bad addObject: [NSString stringWithFormat: @"theme off: panel colour %@, not its own %@",
          DlgRedrawHex ([panel backgroundColor]), DlgRedrawHex (grey)]];
      ASSIGN (tile->_fill, green);
      [tile setNeedsDisplay: YES];
      [parent displayIfNeeded];
      got = DlgRedrawRead (parent, atTile);
      [seen addObject: [NSString stringWithFormat: @"theme off, repaint %@", DlgRedrawHex (got)]];
      if (DlgRedrawNear (got, green) == NO)
        [bad addObject: [NSString stringWithFormat: @"theme off, repaint %@, wanted plain %@",
          DlgRedrawHex (got), DlgRedrawHex (green)]];
      [GSTheme setTheme: adwaita];
      [self dlgSameCycles: 1];
      ASSIGN (tile->_fill, blue);
      [tile setNeedsDisplay: YES];
      [parent displayIfNeeded];
      got = DlgRedrawRead (parent, atTile);
      [seen addObject: [NSString stringWithFormat: @"theme back, overlays %lu, repaint %@",
        (unsigned long)DlgOwnOverlays (parent), DlgRedrawHex (got)]];
      if (DlgOwnOverlays (parent) != 0 || DlgRedrawNear (got, blue) == NO)
        [bad addObject: [NSString stringWithFormat: @"theme back: overlays %lu, repaint %@, wanted none and plain %@",
          (unsigned long)DlgOwnOverlays (parent), DlgRedrawHex (got), DlgRedrawHex (blue)]];
      /* The dialog's end, long after: nothing to give back twice. */
      DlgOwnPost (didEnd, parent, panel);
      [parent displayIfNeeded];
      if (DlgRedrawNear ([panel backgroundColor], grey) == NO)
        [bad addObject: [NSString stringWithFormat: @"late DidEnd: panel colour %@", DlgRedrawHex ([panel backgroundColor])]];
    }
  NS_HANDLER
    {
      [bad addObject: [NSString stringWithFormat: @"raised %@: %@", [localException name], [localException reason]]];
    }
  NS_ENDHANDLER
  if ([GSTheme theme] != adwaita)
    [GSTheme setTheme: adwaita];
  RELEASE (adwaita);

  if ([bad count] == 0)
    [self pass: @"dialog-dim-theme-teardown" detail: [seen componentsJoinedByString: @"; "]];
  else
    [self fail: @"dialog-dim-theme-teardown" detail: [NSString stringWithFormat: @"%@ [seen: %@]",
      [bad componentsJoinedByString: @"; "], [seen componentsJoinedByString: @"; "]]];
  [panel orderOut: nil];
  [parent orderOut: nil];
#undef DLGGAP_EXPECT
}

- (void) pass: (NSString *)ident detail: (NSString *)detail
{
  _passed++;
  [self report: @"PASS" ident: ident detail: detail];
}

- (void) fail: (NSString *)ident detail: (NSString *)detail
{
  _failed++;
  [self report: @"FAIL" ident: ident detail: detail];
}

- (void) known: (NSString *)ident detail: (NSString *)detail
{
  _known++;
  [self report: @"KNOWN" ident: ident detail: detail];
}

- (void) skip: (NSString *)ident detail: (NSString *)detail
{
  _skipped++;
  [self report: @"SKIP" ident: ident detail: detail];
}

#pragma mark Helpers

/* A timer in one run loop mode. (A timer added to two modes can fire in
   both.) */
- (NSTimer *) after: (NSTimeInterval)delay perform: (SEL)selector mode: (NSString *)mode
{
  NSTimer *timer = [NSTimer timerWithTimeInterval: delay
                                           target: self
                                         selector: selector
                                         userInfo: nil
                                          repeats: NO];

  [[NSRunLoop currentRunLoop] addTimer: timer forMode: mode];
  return timer;
}

- (void) after: (NSTimeInterval)delay perform: (SEL)selector
{
  [self after: delay perform: selector mode: NSDefaultRunLoopMode];
}

- (void) saveWindow: (NSWindow *)window named: (NSString *)name
{
  NSView *frameView = [[window contentView] superview];
  NSData *png;
  NSString *path;

  if (_outputDirectory == nil || frameView == nil)
    {
      return;
    }
  png = [QuirkProbeRender (frameView) representationUsingType: NSPNGFileType
                                                  properties: [NSDictionary dictionary]];
  path = [_outputDirectory stringByAppendingPathComponent:
    [name stringByAppendingPathExtension: @"png"]];
  [png writeToFile: path atomically: YES];
}

- (NSWindow *) windowWithFrame: (NSRect)frame title: (NSString *)title
{
  NSWindow *window = [[NSWindow alloc] initWithContentRect: frame
                                                 styleMask: NSTitledWindowMask
                                                   backing: NSBackingStoreBuffered
                                                     defer: NO];

  [window setTitle: title];
  [window setReleasedWhenClosed: NO];
  [_windows addObject: window];
  RELEASE (window);
  return window;
}

/* As -windowWithFrame:title:, resizable: libs-gui restores a saved size
   only for a resizable window. */
- (NSWindow *) resizableWindowWithFrame: (NSRect)frame title: (NSString *)title
{
  NSWindow *window = [[NSWindow alloc] initWithContentRect: frame
                                                 styleMask: NSTitledWindowMask | NSResizableWindowMask
                                                   backing: NSBackingStoreBuffered
                                                     defer: NO];

  [window setTitle: title];
  [window setReleasedWhenClosed: NO];
  [_windows addObject: window];
  RELEASE (window);
  return window;
}

- (NSTextField *) labelWithText: (NSString *)text frame: (NSRect)frame
{
  NSTextField *label = [[NSTextField alloc] initWithFrame: frame];

  [label setStringValue: text];
  [label setBezeled: NO];
  [label setBordered: NO];
  [label setEditable: NO];
  [label setSelectable: NO];
  [label setDrawsBackground: YES];
  [label setBackgroundColor: [NSColor whiteColor]];
  return AUTORELEASE (label);
}

- (NSImage *) magentaImage
{
  NSImage *image = [[NSImage alloc] initWithSize: NSMakeSize (24, 24)];

  [image lockFocus];
  [[NSColor colorWithCalibratedRed: 1.0 green: 0.0 blue: 1.0 alpha: 1.0] set];
  NSRectFill (NSMakeRect (2, 2, 20, 20));
  [image unlockFocus];
  return AUTORELEASE (image);
}

#pragma mark Toolbar delegate

- (NSToolbarItem *) toolbar: (NSToolbar *)toolbar
      itemForItemIdentifier: (NSString *)identifier
  willBeInsertedIntoToolbar: (BOOL)flag
{
  NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier: identifier];

  [item setLabel: identifier];
  if ([identifier isEqualToString: QuirkProbeImageItem])
    {
      [item setImage: [self magentaImage]];
      /* Enabled, so the image draws at full colour. */
      [item setTarget: self];
      [item setAction: @selector(toolbarItemClicked:)];
    }
  else
    {
      NSButton *button = [[NSButton alloc] initWithFrame: NSMakeRect (0, 0, 36, 32)];

      [button setImage: [self magentaImage]];
      [button setImagePosition: NSImageOnly];
      [button setBordered: NO];
      [item setView: button];
      [item setMinSize: NSMakeSize (36, 32)];
      [item setMaxSize: NSMakeSize (36, 32)];
      ASSIGN (_toolbarViewButton, button);
      RELEASE (button);
    }
  return AUTORELEASE (item);
}

- (void) toolbarItemClicked: (id)sender
{
}

- (NSArray *) toolbarAllowedItemIdentifiers: (NSToolbar *)toolbar
{
  return [NSArray arrayWithObjects: QuirkProbeImageItem, QuirkProbeViewItem, nil];
}

- (NSArray *) toolbarDefaultItemIdentifiers: (NSToolbar *)toolbar
{
  return [self toolbarAllowedItemIdentifiers: toolbar];
}

#pragma mark Table data source

- (NSInteger) numberOfRowsInTableView: (NSTableView *)tableView
{
  return 4;
}

- (id) tableView: (NSTableView *)tableView
objectValueForTableColumn: (NSTableColumn *)column
             row: (NSInteger)row
{
  return [NSString stringWithFormat: @"Library %ld", (long)row + 1];
}

#pragma mark Windows

- (NSTableView *) addTableAt: (NSRect)frame inView: (NSView *)view
{
  NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame: frame];
  NSTableView *tableView = [[NSTableView alloc] initWithFrame:
    NSMakeRect (0, 0, NSWidth (frame), NSHeight (frame))];
  NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier: @"name"];

  [[column headerCell] setStringValue: @"Name"];
  [column setWidth: NSWidth (frame) - 10];
  [tableView addTableColumn: column];
  [tableView setDataSource: self];
  [scrollView setDocumentView: tableView];
  [scrollView setBorderType: NSBezelBorder];
  [scrollView setHasVerticalScroller: NO];
  [scrollView setHasHorizontalScroller: NO];
  [view addSubview: scrollView];
  [tableView reloadData];
  RELEASE (column);
  RELEASE (scrollView);
  return AUTORELEASE (tableView);
}

- (void) addButtonTitled: (NSString *)title
                    type: (NSButtonType)type
                      at: (NSPoint)origin
                  inView: (NSView *)view
{
  NSButton *sized = [[NSButton alloc] initWithFrame: NSMakeRect (origin.x, origin.y, 10, 10)];
  NSButton *wide = [[NSButton alloc] initWithFrame: NSZeroRect];
  NSEnumerator *enumerator = [[NSArray arrayWithObjects: sized, wide, nil] objectEnumerator];
  NSButton *button;

  while ((button = [enumerator nextObject]) != nil)
    {
      [button setButtonType: type];
      if (type == NSMomentaryPushInButton)
        {
          [button setBezelStyle: NSRoundedBezelStyle];
        }
      [button setTitle: title];
    }
  [sized sizeToFit];
  /* The same button with room to spare: its title is the reference. The
     references get a column of their own, one per row: renders come from the
     window's backing store, so views must not overlap. */
  [wide setFrame: NSMakeRect (480, 420 - 45 * [_sizedButtons count],
                              NSWidth ([sized frame]) + 100, NSHeight ([sized frame]))];
  [view addSubview: sized];
  [view addSubview: wide];
  [_sizedButtons addObject: [NSArray arrayWithObjects: sized, wide, nil]];
  RELEASE (sized);
  RELEASE (wide);
}

/* A push button of a size the app chose, too small for the theme's full
   padding but with room for its title, beside a wide copy as the reference
   (in a column of their own at x 700). */
- (void) addFixedButtonTitled: (NSString *)title
                        frame: (NSRect)frame
                       inView: (NSView *)view
{
  NSButton *fixed = [[NSButton alloc] initWithFrame: frame];
  NSButton *wide = [[NSButton alloc] initWithFrame: NSMakeRect (700, 140 - 40 * [_fixedButtons count],
                                                               180, NSHeight (frame))];
  NSEnumerator *enumerator = [[NSArray arrayWithObjects: fixed, wide, nil] objectEnumerator];
  NSButton *button;

  while ((button = [enumerator nextObject]) != nil)
    {
      [button setButtonType: NSMomentaryPushInButton];
      [button setBezelStyle: NSRoundedBezelStyle];
      [button setTitle: title];
      [view addSubview: button];
    }
  [_fixedButtons addObject: [NSArray arrayWithObjects: fixed, wide, nil]];
  RELEASE (fixed);
  RELEASE (wide);
}

- (NSStepper *) stepperWithFrame: (NSRect)frame value: (double)value inView: (NSView *)view
{
  NSStepper *stepper = [[NSStepper alloc] initWithFrame: frame];

  [stepper setMinValue: 0];
  [stepper setMaxValue: 10];
  [stepper setDoubleValue: value];
  [view addSubview: stepper];
  return AUTORELEASE (stepper);
}

- (void) buildWindows
{
  NSView *view;
  NSToolbar *toolbar;
  NSTextField *label;

  _controlsWindow = [self windowWithFrame: NSMakeRect (40, 40, 900, 470) title: @"QuirkProbe Controls"];
  view = [_controlsWindow contentView];

  [self addButtonTitled: @"Sign In" type: NSMomentaryPushInButton at: NSMakePoint (10, 410) inView: view];
  [self addButtonTitled: @"Resync Now" type: NSMomentaryPushInButton at: NSMakePoint (130, 410) inView: view];
  [self addButtonTitled: @"OK" type: NSMomentaryPushInButton at: NSMakePoint (290, 410) inView: view];
  [self addButtonTitled: @"Errors only" type: NSSwitchButton at: NSMakePoint (10, 370) inView: view];
  [self addButtonTitled: @"Start at login" type: NSSwitchButton at: NSMakePoint (150, 370) inView: view];
  [self addButtonTitled: @"Download everything" type: NSRadioButton at: NSMakePoint (10, 335) inView: view];
  /* ScreenshotTool's quick-width buttons (plugins-themes-Adwaita#3). */
  [self addFixedButtonTitled: @"12" frame: NSMakeRect (250, 130, 64, 28) inView: view];
  [self addFixedButtonTitled: @"20" frame: NSMakeRect (330, 130, 44, 28) inView: view];
  [self addFixedButtonTitled: @"Apply" frame: NSMakeRect (250, 90, 64, 28) inView: view];
  /* Steppers: Cocoa's size, the same at its maximum, and a wide one
     (plugins-themes-Adwaita#6). */
  _tallStepper = [self stepperWithFrame: NSMakeRect (400, 100, 18, 24) value: 5 inView: view];
  _maxedStepper = [self stepperWithFrame: NSMakeRect (430, 100, 18, 24) value: 10 inView: view];
  [_maxedStepper setValueWraps: NO];
  _wideStepper = [self stepperWithFrame: NSMakeRect (400, 60, 48, 24) value: 5 inView: view];
  /* A colour well (plugins-themes-Adwaita#2). */
  _colorWell = AUTORELEASE ([[NSColorWell alloc] initWithFrame: NSMakeRect (480, 140, 52, 30)]);
  [_colorWell setColor: [NSColor colorWithCalibratedRed: 0.9 green: 0.1 blue: 0.1 alpha: 1.0]];
  [view addSubview: _colorWell];

  _wrappingLabel = [self labelWithText: @"This note is long enough that it needs to wrap onto a second line in this label."
                                 frame: NSMakeRect (10, 220, 220, 80)];
  [view addSubview: _wrappingLabel];
  _newlineLabel = [self labelWithText: @"First line\nSecond line (explicit newline)"
                                frame: NSMakeRect (240, 220, 220, 80)];
  [view addSubview: _newlineLabel];
  /* One line of the labels' font, for comparing heights. */
  label = [self labelWithText: @"Thgy(" frame: NSMakeRect (10, 130, 100, 30)];
  [label setTag: 1];
  [view addSubview: label];

  _pathLabel = [self labelWithText: QuirkProbePath frame: NSMakeRect (10, 180, 220, 20)];
  [view addSubview: _pathLabel];
  _truncatedPathLabel = [self labelWithText: QuirkProbePath frame: NSMakeRect (240, 180, 220, 20)];
  [[_truncatedPathLabel cell] setLineBreakMode: NSLineBreakByTruncatingMiddle];
  [view addSubview: _truncatedPathLabel];

  _popUpButton = [[NSPopUpButton alloc] initWithFrame: NSMakeRect (10, 60, 220, 30) pullsDown: NO];
  [_popUpButton addItemsWithTitles: [NSArray arrayWithObjects: @"Personal account", @"Work or school", nil]];
  [view addSubview: _popUpButton];
  RELEASE (_popUpButton);

  [_controlsWindow makeKeyAndOrderFront: nil];

  /* A preferences window that exists when the menu is first attached
     (plugins-themes-Adwaita#4), resizable as a main window. */
  _launchPrefsWindow = [[NSWindow alloc] initWithContentRect: NSMakeRect (960, 420, 260, 100)
                                                   styleMask: (NSTitledWindowMask | NSClosableWindowMask
                                                               | NSMiniaturizableWindowMask | NSResizableWindowMask)
                                                     backing: NSBackingStoreBuffered
                                                       defer: NO];
  [_launchPrefsWindow setTitle: @"Preferences"];
  [_launchPrefsWindow setReleasedWhenClosed: NO];
  [_windows addObject: _launchPrefsWindow];
  RELEASE (_launchPrefsWindow);
  [_launchPrefsWindow orderFront: nil];

  _toolbarWindow = [self windowWithFrame: NSMakeRect (40, 560, 400, 120) title: @"QuirkProbe Toolbar"];
  toolbar = [[NSToolbar alloc] initWithIdentifier: @"QuirkProbe"];
  [toolbar setDelegate: self];
  [toolbar setDisplayMode: NSToolbarDisplayModeIconAndLabel];
  [_toolbarWindow setToolbar: toolbar];
  RELEASE (toolbar);
  [_toolbarWindow orderFront: nil];

  /* Two tables: one left at GNUstep's default grid setting, one whose app
     asked for horizontal grid lines. */
  _tableWindow = [self windowWithFrame: NSMakeRect (960, 40, 300, 330) title: @"QuirkProbe Tables"];
  view = [_tableWindow contentView];
  _defaultGridTable = [self addTableAt: NSMakeRect (20, 170, 260, 140) inView: view];
  _explicitGridTable = [self addTableAt: NSMakeRect (20, 10, 260, 140) inView: view];
  [_explicitGridTable setGridStyleMask: NSTableViewSolidHorizontalGridLineMask];
  [_tableWindow orderFront: nil];

  /* A window with every window button, for the header bar checks. */
  if (QuirkProbeDrawsDecorations ())
    {
      _headerWindow = [[NSWindow alloc] initWithContentRect: NSMakeRect (480, 200, 420, 160)
                                                  styleMask: (NSTitledWindowMask | NSClosableWindowMask
                                                              | NSMiniaturizableWindowMask | NSResizableWindowMask)
                                                    backing: NSBackingStoreBuffered
                                                      defer: NO];
      [_headerWindow setTitle: @"QuirkProbe Header Bar"];
      [_headerWindow setReleasedWhenClosed: NO];
      [_windows addObject: _headerWindow];
      RELEASE (_headerWindow);
      [_headerWindow orderFront: nil];
    }
}

#pragma mark Checks

/* The theme's GSThemeDomain (interface styles, backend defaults) reached
   the app: it was in the bundle's Info-gnustep.plist, which a clean build
   once replaced with gnustep-make's generated one (#45). */
- (void) checkThemeDomain
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSDictionary *domain = [defaults volatileDomainForName: @"GSThemeDomain"];
  BOOL searched = [[defaults searchList] containsObject: @"GSThemeDomain"];
  NSString *style = [domain objectForKey: @"NSMenuInterfaceStyle"];
  NSString *detail = [NSString stringWithFormat: @"in search list %d, %lu keys, NSMenuInterfaceStyle %@",
    searched, (unsigned long)[domain count], style];

  if (searched && [style isEqualToString: @"NSWindows95InterfaceStyle"]
    && [domain objectForKey: @"GSBackHandlesWindowDecorations"] != nil)
    {
      [self pass: @"theme-domain" detail: detail];
    }
  else
    {
      [self fail: @"theme-domain" detail: detail];
    }
}

/* Text about as wide as GTK 4's at GNOME's font (#23): the widths GTK 4.18
   gives these strings at Cantarell 11 with GNOME's settings (unhinted
   metrics), measured on 2026-10-07 with a GtkLabel's Pango layout. GNUstep
   measures them with -sizeWithAttributes: and an NSLayoutManager, both of
   which use screen fonts. Before #23 a screen font was a whole pixel size
   up (15 for 14.67) and the strings came out 3.1% and 2.7% wider (296 and
   423). The theme keeps libs-back's hinted metrics, whole-pixel advances,
   which come to 283 and 407: 1.4% and 1.1% narrower than GTK's. */
- (void) checkTextWidth
{
  NSFont *font = [NSFont systemFontOfSize: 0];
  NSString *strings[2] = {
    @"The quick brown fox jumps over the lazy dog",
    @"Are you sure you want to discard the changes to this document?" };
  CGFloat gtk[2] = { 287.094, 411.679 };
  NSMutableString *detail = [NSMutableString string];
  BOOL ok = YES;
  int i;

  if (font == nil || [[font familyName] isEqualToString: @"Cantarell"] == NO
    || fabs ([font pointSize] - 11.0 * 96.0 / 72.0) > 0.01)
    {
      [self skip: @"text-width" detail: [NSString stringWithFormat:
        @"needs Cantarell at 14.667 (have %@ %.3f)", [font fontName], [font pointSize]]];
      return;
    }
  for (i = 0; i < 2; i++)
    {
      NSDictionary *attrs = [NSDictionary dictionaryWithObject: font forKey: NSFontAttributeName];
      NSTextStorage *storage = [[NSTextStorage alloc] initWithString: strings[i] attributes: attrs];
      NSLayoutManager *layout = [NSLayoutManager new];
      NSTextContainer *container = [[NSTextContainer alloc] initWithContainerSize: NSMakeSize (10000, 1000)];
      CGFloat drawn = [strings[i] sizeWithAttributes: attrs].width;
      CGFloat laidOut;

      [container setLineFragmentPadding: 0];
      [layout addTextContainer: container];
      [storage addLayoutManager: layout];
      [layout glyphRangeForTextContainer: container];
      laidOut = NSWidth ([layout usedRectForTextContainer: container]);
      /* Within 2%: hinted advances, but not the screen font's larger size. */
      if (fabs (drawn / gtk[i] - 1.0) > 0.02 || fabs (laidOut / gtk[i] - 1.0) > 0.02)
        {
          ok = NO;
        }
      [detail appendFormat: @"%s%.3f and %.3f for GTK's %.3f", i ? "; " : "", drawn, laidOut, gtk[i]];
      [container release];
      [layout release];
      [storage release];
    }
  if (ok)
    {
      [self pass: @"text-width" detail: detail];
    }
  else
    {
      [self fail: @"text-width" detail: detail];
    }
}

/* GNOME's text-scaling-factor (Large Text; -ProbeTextScale is what the run
   set in the probe's GSettings): the interface and monospace fonts are
   Cantarell 11 and Noto Sans Mono 11 at 96 dpi times the factor, the menu
   rows follow the larger text, and compact metrics (windows laid out at
   GNUstep's sizes) keep GNUstep's 12pt (#53). */
- (void) checkTextScaling
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  CGFloat factor = [defaults floatForKey: @"ProbeTextScale"];
  CGFloat expected;
  NSFont *font = [NSFont systemFontOfSize: 0];
  NSFont *fixed = [NSFont userFixedPitchFontOfSize: 0];
  CGFloat menuItem = [defaults floatForKey: @"GSMenuItemHeight"];
  CGFloat compactSize = -1.0;
  id theme = [GSTheme theme];
  id settings = nil;
  NSString *detail;
  BOOL ok;

  if (factor <= 0.0)
    {
      factor = 1.0;
    }
  expected = 11.0 * 96.0 / 72.0 * factor;
  if ([theme respondsToSelector: @selector(settings)])
    {
      settings = [theme performSelector: @selector(settings)];
    }
  if ([settings respondsToSelector: @selector(compactInterfaceFontSize)])
    {
      CGFloat (*sizeIMP)(id, SEL) = (CGFloat (*)(id, SEL))[settings methodForSelector: @selector(compactInterfaceFontSize)];

      compactSize = sizeIMP (settings, @selector(compactInterfaceFontSize));
    }
  if (font == nil || [[font familyName] isEqualToString: @"Cantarell"] == NO)
    {
      [self skip: @"text-scaling" detail: [NSString stringWithFormat:
        @"needs Cantarell (have %@)", [font fontName]]];
      return;
    }
  ok = (fabs ([font pointSize] - expected) < 0.01
    && fixed != nil && fabs ([fixed pointSize] - expected) < 0.01
    && fabs (menuItem - ceil (MAX (32.0, expected + 19.0))) < 0.5
    && fabs (compactSize - 12.0) < 0.01);
  detail = [NSString stringWithFormat:
    @"factor %.2f: interface %.3f, monospace %@ %.3f (want %.3f); menu item %.0f (want %.0f); compact %.3f (want 12)",
    factor, [font pointSize], [fixed familyName], [fixed pointSize], expected,
    menuItem, ceil (MAX (32.0, expected + 19.0)), compactSize];
  if (ok)
    {
      [self pass: @"text-scaling" detail: detail];
    }
  else
    {
      [self fail: @"text-scaling" detail: detail];
    }
}

/* +imageNamed: calls for the images the theme classifies buttons by,
   counted while -checkImageFreeButton runs (#50). */
static IMP QuirkProbeImageNamedIMP = NULL;
static NSUInteger QuirkProbeClassifyLookups = 0;

static id
QuirkProbeCountingImageNamed (id receiver, SEL selector, NSString *name)
{
  static NSSet *names = nil;

  if (names == nil)
    {
      names = [[NSSet alloc] initWithObjects: @"NSSwitch", @"NSHighlightedSwitch",
        @"NSRadioButton", @"NSHighlightedRadioButton", @"common_ret",
        @"common_retH", @"GSSearch", @"GSStop", nil];
    }
  if ([names containsObject: name])
    {
      QuirkProbeClassifyLookups++;
    }
  return ((id (*)(id, SEL, NSString *))QuirkProbeImageNamedIMP) (receiver, selector, name);
}

/* A button with a title and no image is sized and drawn without the theme
   looking up the checkbox, radio, return-key, search or stop images: the
   first lookup of each loads it, and they cost about 120ms on the first
   button an app drew (#50). */
- (void) checkImageFreeButton
{
  Method method = class_getClassMethod ([NSImage class], @selector(imageNamed:));
  NSWindow *window = [self windowWithFrame: NSMakeRect (0, 0, 200, 60) title: @"Image-free button"];
  NSButton *button;
  NSUInteger lookups;

  QuirkProbeClassifyLookups = 0;
  QuirkProbeImageNamedIMP = method_setImplementation (method, (IMP)QuirkProbeCountingImageNamed);
  button = [[NSButton alloc] initWithFrame: NSMakeRect (20, 13, 120, 34)];
  [button setTitle: @"Plain"];
  [[window contentView] addSubview: button];
  [[button cell] cellSize];
  QuirkProbeRender (button);
  method_setImplementation (method, QuirkProbeImageNamedIMP);
  lookups = QuirkProbeClassifyLookups;
  [button release];
  [window orderOut: nil];

  if (lookups == 0)
    {
      [self pass: @"image-free-button" detail: @"sized and drawn with no classification image looked up"];
    }
  else
    {
      [self fail: @"image-free-button" detail: [NSString stringWithFormat:
        @"%lu lookups of classification images", (unsigned long)lookups]];
    }
}

- (void) checkSizedButtons
{
  NSEnumerator *enumerator = [_sizedButtons objectEnumerator];
  NSArray *pair;

  while ((pair = [enumerator nextObject]) != nil)
    {
      NSButton *sized = [pair objectAtIndex: 0];
      QuirkProbeInk sizedInk = QuirkProbeTextInk (sized);
      QuirkProbeInk wideInk = QuirkProbeTextInk ([pair objectAtIndex: 1]);
      NSString *ident = [NSString stringWithFormat: @"sizeToFit-title \"%@\"", [sized title]];
      NSString *detail = [NSString stringWithFormat: @"title ink %ldx%ld at %gpt wide, %ldx%ld with room to spare",
        (long)sizedInk.width, (long)sizedInk.height, NSWidth ([sized frame]),
        (long)wideInk.width, (long)wideInk.height];

      if (wideInk.count == 0)
        {
          [self fail: ident detail: @"reference button drew no title"];
        }
      else if (sizedInk.width + 1 >= wideInk.width
        && ABS (sizedInk.height - wideInk.height) <= 1)
        {
          [self pass: ident detail: detail];
        }
      else
        {
          [self fail: ident detail: [detail stringByAppendingString: @" (clipped or wrapped)"]];
        }
    }
}

/* A button narrower than the theme's padding wants still draws its whole
   title when there's room for it. */
- (void) checkFixedButtons
{
  NSEnumerator *enumerator = [_fixedButtons objectEnumerator];
  NSArray *pair;

  while ((pair = [enumerator nextObject]) != nil)
    {
      NSButton *fixed = [pair objectAtIndex: 0];
      QuirkProbeInk fixedInk = QuirkProbeTextInk (fixed);
      QuirkProbeInk wideInk = QuirkProbeTextInk ([pair objectAtIndex: 1]);
      NSString *ident = [NSString stringWithFormat: @"fixed-width-title \"%@\"", [fixed title]];
      NSString *detail = [NSString stringWithFormat: @"title ink %ldx%ld in %gx%gpt, %ldx%ld with room to spare",
        (long)fixedInk.width, (long)fixedInk.height, NSWidth ([fixed frame]), NSHeight ([fixed frame]),
        (long)wideInk.width, (long)wideInk.height];

      if (wideInk.count == 0)
        {
          [self fail: ident detail: @"reference button drew no title"];
        }
      else if (fixedInk.width + 1 >= wideInk.width
        && ABS (fixedInk.height - wideInk.height) <= 1)
        {
          [self pass: ident detail: detail];
        }
      else
        {
          [self fail: ident detail: [detail stringByAppendingString: @" (clipped)"]];
        }
    }
}

static BOOL
QuirkProbeIsRed (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return red > 180 && green < 80 && blue < 80;
}

/* A glyph's antialiased strokes on a control's fill: dark ones in the
   light palette, light ones in the dark (above a high-contrast border, the
   background halfway to the text). */
static BOOL
QuirkProbeIsGlyphInk (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  if (QuirkProbeUsesDarkPalette ())
    {
      return (red + green + blue) > 480;
    }
  return (red + green + blue) < 600;
}

/* Glyph ink in each half of a stepper, from the theme's own button rects
   (as NSStepperCell hit-tests them), in the render's top-left pixels. */
- (void) measureStepper: (NSStepper *)stepper up: (QuirkProbeInk *)up down: (QuirkProbeInk *)down
          dimmedUp: (QuirkProbeInk *)dimUp
{
  GSTheme *theme = [GSTheme theme];
  NSRect bounds = [stepper bounds];
  NSBitmapImageRep *rep = QuirkProbeRender (stepper);
  NSRect upRect = [theme stepperUpButtonRectWithFrame: bounds];
  NSRect downRect = [theme stepperDownButtonRectWithFrame: bounds];

  if ([stepper isFlipped] == NO)
    {
      upRect.origin.y = NSHeight (bounds) - NSMaxY (upRect);
      downRect.origin.y = NSHeight (bounds) - NSMaxY (downRect);
    }
  /* The middle of each half, where the glyph is: high contrast outlines
     the halves and rounds their outer corners in the foreground at 50%,
     dark enough to count as glyph ink. */
  upRect = NSInsetRect (upRect, floor (NSWidth (upRect) * 0.21), floor (NSHeight (upRect) * 0.17));
  downRect = NSInsetRect (downRect, floor (NSWidth (downRect) * 0.21), floor (NSHeight (downRect) * 0.17));
  *up = QuirkProbeMeasureIn (rep, QuirkProbeIsGlyphInk, upRect);
  *down = QuirkProbeMeasureIn (rep, QuirkProbeIsGlyphInk, downRect);
  if (dimUp != NULL)
    {
      NSUInteger fill[3];

      /* Lighter than the half's own fill, at the measured area's corner. */
      QuirkProbeRingPixel (rep, (NSInteger)NSMinX (upRect), (NSInteger)NSMinY (upRect), fill);
      QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
      *dimUp = QuirkProbeMeasureIn (rep, QuirkProbeIsLighterInk, upRect);
      QuirkProbeInkBackground = 750;
    }
}

- (void) checkSteppers
{
  GSTheme *theme = [GSTheme theme];
  NSRect bounds = [_tallStepper bounds];
  NSRect upRect = [theme stepperUpButtonRectWithFrame: bounds];
  NSRect downRect = [theme stepperDownButtonRectWithFrame: bounds];
  QuirkProbeInk up, down, dimUp;
  NSString *detail;
  CGFloat middle = NSWidth (bounds) / 2.0;

  /* A Cocoa-sized stepper: an up half above a down half, each with a glyph
     in the middle. */
  [self measureStepper: _tallStepper up: &up down: &down dimmedUp: NULL];
  detail = [NSString stringWithFormat: @"%gx%g: up half %@ (ink %ldx%ld at x %ld), down half %@ (ink %ldx%ld at x %ld)",
    NSWidth (bounds), NSHeight (bounds), NSStringFromRect (upRect),
    (long)up.width, (long)up.height, (long)up.minX, NSStringFromRect (downRect),
    (long)down.width, (long)down.height, (long)down.minX];
  if (NSMinY (upRect) >= NSMaxY (downRect) && NSWidth (upRect) == NSWidth (bounds)
    && up.count > 0 && down.count > 0
    && ABS (up.minX + up.width / 2.0 - middle) <= 1.5
    && ABS (down.minX + down.width / 2.0 - middle) <= 1.5)
    {
      [self pass: @"stepper-vertical" detail: detail];
    }
  else
    {
      [self fail: @"stepper-vertical" detail: detail];
    }

  /* The halves' glyphs are libadwaita's vertical spin button's: + above −,
     not chevrons. A + is as tall as it is wide; a − is a 2px stroke. */
  detail = [NSString stringWithFormat: @"up glyph %ldx%ld, down glyph %ldx%ld",
    (long)up.width, (long)up.height, (long)down.width, (long)down.height];
  if (up.count > 0 && down.count > 0 && up.height >= 6 && labs ((long)up.height - (long)up.width) <= 1
    && down.height <= 2 && down.width >= 6)
    {
      [self pass: @"stepper-plus-minus" detail: detail];
    }
  else
    {
      [self fail: @"stepper-plus-minus" detail: detail];
    }

  /* At its maximum, the up half is dimmed, as GTK's spin button. */
  [self measureStepper: _maxedStepper up: &up down: &down dimmedUp: &dimUp];
  detail = [NSString stringWithFormat: @"at the maximum: darkest up glyph pixel %lu, down %lu (r+g+b)",
    (unsigned long)up.darkest, (unsigned long)down.darkest];
  if (QuirkProbeUsesDarkPalette ())
    {
      detail = [detail stringByAppendingFormat: @"; dark: lightest up %lu, down %lu; dimmed up glyph %ldx%ld, lightest %lu",
        (unsigned long)up.lightest, (unsigned long)down.lightest,
        (long)dimUp.width, (long)dimUp.height, (unsigned long)dimUp.lightest];
    }
  /* In the dark palette the dimmed + must still be drawn: something
     lighter than the fill, the size of the + above. */
  if (down.count > 0
      && (QuirkProbeUsesDarkPalette ()
          ? ((up.count == 0 || up.lightest + 100 < down.lightest) && dimUp.count > 0 && dimUp.height >= 6
             && dimUp.lightest + 100 < down.lightest)
          : (up.count == 0 || up.darkest > down.darkest + 100)))
    {
      [self pass: @"stepper-dims-at-limit" detail: detail];
    }
  else
    {
      [self fail: @"stepper-dims-at-limit" detail: detail];
    }

  /* A wide stepper keeps − and + side by side. */
  bounds = [_wideStepper bounds];
  upRect = [theme stepperUpButtonRectWithFrame: bounds];
  downRect = [theme stepperDownButtonRectWithFrame: bounds];
  [self measureStepper: _wideStepper up: &up down: &down dimmedUp: NULL];
  detail = [NSString stringWithFormat: @"%gx%g: up %@ (ink %ldx%ld), down %@ (ink %ldx%ld)",
    NSWidth (bounds), NSHeight (bounds), NSStringFromRect (upRect), (long)up.width, (long)up.height,
    NSStringFromRect (downRect), (long)down.width, (long)down.height];
  if (NSMinX (upRect) >= NSMaxX (downRect) && up.count > 0 && down.count > 0
    && up.height > down.height)
    {
      [self pass: @"stepper-wide-horizontal" detail: detail];
    }
  else
    {
      [self fail: @"stepper-wide-horizontal" detail: detail];
    }
}

/* A colour well as GTK's colour button: the colour in a rounded swatch inset
   in a flat button, not NeXT's dark bevel. */
- (void) checkColorWell
{
  NSBitmapImageRep *rep = QuirkProbeRender (_colorWell);
  NSRect bounds = [_colorWell bounds];
  QuirkProbeInk swatch = QuirkProbeMeasure (rep, QuirkProbeIsRed);
  QuirkProbeInk corner, edge;
  NSString *detail;

  if (swatch.count == 0)
    {
      [self fail: @"colorwell-adwaita" detail: @"no swatch drawn"];
      return;
    }
  corner = QuirkProbeMeasureIn (rep, QuirkProbeIsRed, NSMakeRect (swatch.minX, swatch.minY, 2, 2));
  edge = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (0, 0, swatch.minX, NSHeight (bounds)));
  detail = [NSString stringWithFormat: @"swatch %ldx%ld at %ld,%ld in %gx%g; %lu red pixels in its corner; "
    @"darkest pixel left of it %lu",
    (long)swatch.width, (long)swatch.height, (long)swatch.minX, (long)swatch.minY,
    NSWidth (bounds), NSHeight (bounds), (unsigned long)corner.count, (unsigned long)edge.darkest];
  /* No dark bevel left of the swatch: nothing near black in the light
     palette; in the dark one, nothing much darker than the window. */
  if (swatch.minX >= 4 && swatch.minY >= 3 && corner.count < 4
      && (QuirkProbeUsesDarkPalette ()
          ? (NSInteger)edge.darkest > QuirkProbeWindowBackgroundSum () - 40
          : edge.darkest > 450))
    {
      [self pass: @"colorwell-adwaita" detail: detail];
    }
  else
    {
      [self fail: @"colorwell-adwaita" detail: detail];
    }
}

/* The swatch's edge as libadwaita's: no ring round a dark colour (the
   pixel just outside a red swatch is the button's), and a faint one, the
   foreground at 10%, inside a light one (white: 5-40 below the white). */
- (void) checkColorWellEdge
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 200, 70) title: @"Probe Swatch Edge"];
  NSColorWell *red = AUTORELEASE ([[NSColorWell alloc] initWithFrame: NSMakeRect (10, 20, 64, 34)]);
  NSColorWell *white = AUTORELEASE ([[NSColorWell alloc] initWithFrame: NSMakeRect (100, 20, 64, 34)]);
  NSBitmapImageRep *rep;
  QuirkProbeInk swatch;
  NSUInteger outside[3], button[3], ring[3], inside[3];
  NSInteger midY;
  long redStep, whiteStep;
  NSString *detail;

  [red setColor: [NSColor colorWithCalibratedRed: 0.9 green: 0.1 blue: 0.1 alpha: 1.0]];
  [white setColor: [NSColor colorWithCalibratedWhite: 1.0 alpha: 1.0]];
  [[window contentView] addSubview: red];
  [[window contentView] addSubview: white];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (red);
  midY = [rep pixelsHigh] / 2;
  swatch = QuirkProbeMeasure (rep, QuirkProbeIsRed);
  QuirkProbePixelAt (rep, MAX (0, swatch.minX - 1), midY, outside);
  QuirkProbePixelAt (rep, MAX (0, swatch.minX - 3), midY, button);
  redStep = labs ((long)outside[0] - (long)button[0]);
  /* The white swatch, the same shape: its first column (where the red
     ink starts, with no ring round the red), against its middle. */
  rep = QuirkProbeRender (white);
  QuirkProbePixelAt (rep, swatch.minX, midY, ring);
  QuirkProbePixelAt (rep, swatch.minX + swatch.width / 2, midY, inside);
  whiteStep = (long)inside[0] - (long)ring[0];
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"red: %@ just outside, button %@; white: %@ at its edge, %@ inside",
    QuirkProbeHex (outside), QuirkProbeHex (button), QuirkProbeHex (ring), QuirkProbeHex (inside)];
  /* In the dark style libadwaita's ring is its light foreground at 10%,
     so on white it's white (1.7.6: colorswatch.light > overlay, inset 1px
     of --view-fg-color at 10%): there the white swatch must instead stand
     out from the button round it. */
  if (QuirkProbeUsesDarkPalette ())
    {
      NSUInteger beside[3];
      long apart;

      QuirkProbePixelAt (rep, MAX (0, swatch.minX - 3), midY, beside);
      apart = (long)inside[0] - (long)beside[0];
      detail = [detail stringByAppendingFormat: @"; dark: ring the foreground at 10%% (white on white, as libadwaita's), "
        @"white %ld above the button %@ beside it", apart, QuirkProbeHex (beside)];
      if (swatch.count > 0 && redStep <= 6 && whiteStep >= 0 && whiteStep <= 4 && apart >= 100)
        [self pass: @"colorwell-swatch-edge" detail: detail];
      else
        [self fail: @"colorwell-swatch-edge" detail: detail];
      return;
    }
  if (swatch.count > 0 && redStep <= 6 && whiteStep >= 5 && whiteStep <= 40)
    {
      [self pass: @"colorwell-swatch-edge" detail: detail];
    }
  else
    {
      [self fail: @"colorwell-swatch-edge" detail: detail];
    }
}

/* A toolbar's row as libadwaita's: 46pt for icons or labels alone, sized
   to the content for icons with labels, keeping a 34pt button view, with
   spaces and separators not setting the height (plugins-themes-Adwaita#8). */
- (NSString *) measureToolbarRowMode: (NSToolbarDisplayMode)mode
                                size: (NSToolbarSizeMode)sizeMode
                         emptyLabels: (BOOL)emptyLabels
                              height: (CGFloat *)height
                                  ok: (BOOL *)ok
{
  /* Toolbars don't retain their delegate; the windows live on. */
  QuirkProbeRowToolbarDelegate *delegate = [QuirkProbeRowToolbarDelegate new];
  NSWindow *window = [self windowWithFrame: NSMakeRect (40, 300, 360, 120) title: @"QuirkProbe Toolbar Row"];
  NSString *identifier = [NSString stringWithFormat: @"QuirkProbeRow%d%d%d", (int)mode, (int)sizeMode, (int)emptyLabels];
  NSToolbar *toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: identifier]);
  NSView *frameView, *toolbarView, *buttonView;
  NSRect toolbarFrame, contentFrame;
  NSSize imageSize;
  BOOL viewShown;

  delegate->_emptyLabels = emptyLabels;
  [toolbar setDelegate: delegate];
  [toolbar setDisplayMode: mode];
  [toolbar setSizeMode: sizeMode];
  [window setToolbar: toolbar];
  [window orderFront: nil];
  [window display];
  frameView = [[window contentView] superview];
  toolbarView = QuirkProbeFindViewOfClass (frameView, NSClassFromString (@"GSToolbarView"));
  buttonView = [[[toolbar items] objectAtIndex: 2] view];
  imageSize = [[[[toolbar items] objectAtIndex: 0] image] size];
  toolbarFrame = [frameView convertRect: [toolbarView bounds] fromView: toolbarView];
  contentFrame = [frameView convertRect: [[window contentView] bounds] fromView: [window contentView]];
  viewShown = ([buttonView window] == window);
  *height = NSHeight (toolbarFrame);
  *ok = (toolbarView != nil && NSMaxY (contentFrame) <= NSMinY (toolbarFrame) + 0.5
    && (viewShown || mode == NSToolbarDisplayModeLabelOnly)
    && imageSize.width <= (sizeMode == NSToolbarSizeModeSmall ? 16 : 24));
  [window orderOut: nil];
  return [NSString stringWithFormat: @"%gpt%@, image %gx%g", NSHeight (toolbarFrame),
    viewShown ? @"" : @" (no button view)", imageSize.width, imageSize.height];
}

- (void) checkToolbarRowHeight
{
  CGFloat iconOnly, emptyLabels, labelOnly, small, labelled;
  BOOL ok1, ok2, ok3, ok4, ok5;
  NSString *detail = [NSString stringWithFormat: @"icon only %@; icon and label, empty labels %@; label only %@; "
    @"small icon only %@; icon and label %@",
    [self measureToolbarRowMode: NSToolbarDisplayModeIconOnly size: NSToolbarSizeModeRegular emptyLabels: NO
                         height: &iconOnly ok: &ok1],
    [self measureToolbarRowMode: NSToolbarDisplayModeIconAndLabel size: NSToolbarSizeModeRegular emptyLabels: YES
                         height: &emptyLabels ok: &ok2],
    [self measureToolbarRowMode: NSToolbarDisplayModeLabelOnly size: NSToolbarSizeModeRegular emptyLabels: NO
                         height: &labelOnly ok: &ok3],
    [self measureToolbarRowMode: NSToolbarDisplayModeIconOnly size: NSToolbarSizeModeSmall emptyLabels: NO
                         height: &small ok: &ok4],
    [self measureToolbarRowMode: NSToolbarDisplayModeIconAndLabel size: NSToolbarSizeModeRegular emptyLabels: NO
                         height: &labelled ok: &ok5]];

  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"GnomeThemeMetrics"] isEqualToString: @"compact"])
    {
      [self skip: @"toolbar-row-height" detail: @"compact metrics keep libs-gui's toolbar layout"];
    }
  else if (ok1 && ok2 && ok3 && ok4 && ok5
    && iconOnly >= 46 && iconOnly <= 48 && emptyLabels >= 46 && emptyLabels <= 48
    && labelOnly >= 46 && labelOnly <= 48 && small >= 46 && small <= 48
    && labelled > 48 && labelled < 62)
    {
      [self pass: @"toolbar-row-height" detail: detail];
    }
  else
    {
      [self fail: @"toolbar-row-height" detail: detail];
    }
}

/* A view item keeps its fixed width through layouts: libs-gui sets each
   view to its slot less 10pt insets, and with the theme's narrower slots
   views lost 14pt a layout down to nothing (plugins-themes-Adwaita#9). */
- (void) checkToolbarViewItemWidth
{
  /* Toolbars don't retain their delegate; the windows live on. */
  QuirkProbeViewItemToolbarDelegate *delegate = [QuirkProbeViewItemToolbarDelegate new];
  NSWindow *window = [self windowWithFrame: NSMakeRect (40, 300, 400, 120) title: @"QuirkProbe Toolbar Views"];
  NSToolbar *toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeViewItems"]);
  NSMutableString *detail = [NSMutableString string];
  BOOL ok = YES;
  NSEnumerator *enumerator;
  NSToolbarItem *item;
  int i;

  [toolbar setDelegate: delegate];
  [toolbar setDisplayMode: NSToolbarDisplayModeIconOnly];
  [toolbar setSizeMode: NSToolbarSizeModeRegular];
  [window setToolbar: toolbar];
  [window orderFront: nil];
  /* Each resize lays the toolbar out again. */
  for (i = 0; i < 4; i++)
    {
      NSRect frame = [window frame];

      frame.size.width += (i % 2) ? -20 : 20;
      [window setFrame: frame display: YES];
    }
  enumerator = [[toolbar items] objectEnumerator];
  while ((item = [enumerator nextObject]) != nil)
    {
      NSView *view = [item view];
      NSView *slot = [view superview];

      if (view == nil)
        {
          continue;
        }
      [detail appendFormat: @"%@%@ %gpt in a %gpt slot", [detail length] ? @"; " : @"", [item itemIdentifier],
        NSWidth ([view frame]), NSWidth ([slot frame])];
      ok = ok && slot != nil && NSWidth ([view frame]) == [item minSize].width
        && NSWidth ([slot frame]) >= [item minSize].width;
    }
  [window orderOut: nil];
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"GnomeThemeMetrics"] isEqualToString: @"compact"])
    {
      [self skip: @"toolbar-view-item-width" detail: @"compact metrics keep libs-gui's toolbar layout"];
    }
  else if (ok)
    {
      [self pass: @"toolbar-view-item-width" detail: detail];
    }
  else
    {
      [self fail: @"toolbar-view-item-width" detail: detail];
    }
}

/* A vertical menu as libadwaita's popover menus: a separator is one
   hairline at 15% of the text colour (plugins-themes-Adwaita#11: two rows
   of mid grey), and shortcuts end 12pt inside the row, 16pt from the
   cell's edge (the row is inset 4pt), with submenu arrows' boxes (#10:
   flush against the edge). */
/* An inline button row (#42): three items declared as one group share a
   row, side by side, and a click in each lands on it; the menu is three
   rows high, not five. */
- (void) checkInlineMenuRow
{
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"View"]);
  NSArray *titles = [NSArray arrayWithObjects: @"Before", @"Zoom Out", @"110%", @"Zoom In", @"After", nil];
  NSWindow *window;
  NSMenuView *menuView;
  NSRect rects[5];
  NSMutableArray *problems = [NSMutableArray array];
  NSInteger i;
  CGFloat rowHeight;
  QuirkProbeInk ink;

  for (i = 0; i < 5; i++)
    {
      NSMenuItem *item = (NSMenuItem *)[menu addItemWithTitle: [titles objectAtIndex: i]
                                                       action: @selector(description)
                                                keyEquivalent: @""];

      [item setTarget: self];
      if (i >= 1 && i <= 3)
        {
          [item setRepresentedObject: @"GnomeThemeInlineGroup:zoom"];
        }
    }
  menuView = AUTORELEASE ([[NSMenuView alloc] initWithFrame: NSMakeRect (0, 0, 200, 100)]);
  [menuView setMenu: menu];
  [menuView sizeToFit];
  window = [self windowWithFrame: NSMakeRect (40, 200, NSWidth ([menuView frame]) + 40, NSHeight ([menuView frame]) + 40)
                           title: @"QuirkProbe Inline Row"];
  [menuView setFrameOrigin: NSMakePoint (20, 20)];
  [[window contentView] addSubview: menuView];
  [window orderFront: nil];
  [window display];
  for (i = 0; i < 5; i++)
    {
      rects[i] = [menuView rectOfItemAtIndex: i];
    }
  rowHeight = NSHeight (rects[0]);
  for (i = 1; i <= 3; i++)
    {
      NSPoint middle = NSMakePoint (NSMidX (rects[i]), NSMidY (rects[i]));

      if (NSMinY (rects[i]) != NSMinY (rects[1]) || NSHeight (rects[i]) != rowHeight)
        {
          [problems addObject: [NSString stringWithFormat: @"item %ld not on the row: %@", (long)i,
                                         NSStringFromRect (rects[i])]];
        }
      if (i > 1 && NSMinX (rects[i]) < NSMaxX (rects[i - 1]))
        {
          [problems addObject: [NSString stringWithFormat: @"items %ld and %ld overlap", (long)(i - 1), (long)i]];
        }
      if ([menuView indexOfItemAtPoint: middle] != i)
        {
          [problems addObject: [NSString stringWithFormat: @"a click on item %ld finds %ld", (long)i,
                                         (long)[menuView indexOfItemAtPoint: middle]]];
        }
    }
  /* Three rows and the menu's padding, under four rows. */
  if (NSHeight ([menuView frame]) >= 4 * rowHeight)
    {
      [problems addObject: [NSString stringWithFormat: @"menu %g high for rows of %g",
                                     NSHeight ([menuView frame]), rowHeight]];
    }
  /* The middle item's title is drawn in its own segment. */
  {
    NSBitmapImageRep *rep = QuirkProbeRender (menuView);
    NSRect area = rects[2];

    if ([menuView isFlipped] == NO)
      {
        area.origin.y = NSHeight ([menuView bounds]) - NSMaxY (area);
      }
    ink = QuirkProbeMeasureIn (rep, QuirkProbeIsTextInk, area);
    if (ink.count < 20)
      {
        [problems addObject: [NSString stringWithFormat: @"no title in the middle segment %@", NSStringFromRect (area)]];
      }
  }
  [window orderOut: nil];
  if ([problems count] == 0)
    {
      [self pass: @"menu-inline-row"
          detail: [NSString stringWithFormat: @"%@ | %@ | %@", NSStringFromRect (rects[1]), NSStringFromRect (rects[2]),
                            NSStringFromRect (rects[3])]];
    }
  else
    {
      [self fail: @"menu-inline-row" detail: [problems componentsJoinedByString: @"; "]];
    }
}

/* A text field whose background the app chose (Gorm's CustomView palette
   item: dark gray, white bold text, not editable) fills with that colour;
   a plain read-only field keeps the theme's (#27). */
static BOOL
QuirkProbeIsDarkFill (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return red + green + blue < 330;
}

static BOOL
QuirkProbeIsWhiteText (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return red + green + blue > 720;
}

- (void) checkCustomBackgroundField
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 500, 280, 80) title: @"QuirkProbe Fields"];
  NSView *view = [window contentView];
  NSTextField *custom = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (10, 20, 120, 40)]);
  NSTextField *plain = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (150, 20, 120, 40)]);
  NSBitmapImageRep *rep;
  NSRect middle;
  QuirkProbeInk dark, white, plainDark;
  NSString *detail;

  [custom setBackgroundColor: [NSColor darkGrayColor]];
  [custom setTextColor: [NSColor whiteColor]];
  [custom setDrawsBackground: YES];
  [custom setAlignment: NSCenterTextAlignment];
  [custom setFont: [NSFont boldSystemFontOfSize: 0]];
  [custom setEditable: NO];
  [custom setSelectable: NO];
  [custom setStringValue: @"CustomView"];
  [plain setEditable: NO];
  [plain setSelectable: NO];
  [plain setStringValue: @"Plain"];
  [view addSubview: custom];
  [view addSubview: plain];
  [window orderFront: nil];
  [window display];

  rep = QuirkProbeRender (custom);
  middle = NSMakeRect (10, 6, [rep pixelsWide] - 20, [rep pixelsHigh] - 12);
  dark = QuirkProbeMeasureIn (rep, QuirkProbeIsDarkFill, middle);
  white = QuirkProbeMeasureIn (rep, QuirkProbeIsWhiteText, middle);
  rep = QuirkProbeRender (plain);
  /* The plain field isn't painted the custom colour: in the light
     palette not dark at all; in the dark one (where fields are dark) not
     darkGray. */
  plainDark = QuirkProbeMeasureIn (rep, QuirkProbeUsesDarkPalette () ? QuirkProbeIsDarkGray : QuirkProbeIsDarkFill,
                                   NSMakeRect (10, 6, [rep pixelsWide] - 20, [rep pixelsHigh] - 12));
  detail = [NSString stringWithFormat: @"custom: %lu dark and %lu white pixels of %ld; plain: %lu dark",
                     (unsigned long)dark.count, (unsigned long)white.count,
                     (long)(NSWidth (middle) * NSHeight (middle)), (unsigned long)plainDark.count];
  if (QuirkProbeUsesDarkPalette ())
    {
      detail = [detail stringByAppendingString: @" (dark: plain counts darkGray pixels)"];
    }
  if (dark.count > NSWidth (middle) * NSHeight (middle) / 2 && white.count > 20
    && plainDark.count < NSWidth (middle) * NSHeight (middle) / 4)
    {
      [self pass: @"text-field-custom-background" detail: detail];
    }
  else
    {
      [self fail: @"text-field-custom-background" detail: detail];
    }
  [window orderOut: nil];
}

/* A field on a half pixel (an app's layout put it at y = 100.5) keeps its
   text on whole pixels while typing. The field editor's clip view offsets
   its bounds half a pixel to put the text on the pixel grid; a scroll while
   typing passed through -[NSClipView constrainScrollPoint:], which rounds
   in the clip view's current coordinates and so swapped that offset for
   the other half pixel: the text moved up and down a row as it was typed. */
- (void) checkFieldEditorOnPixels
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 500, 320, 80) title: @"QuirkProbe Field Editor"];
  NSTextField *field = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (10, 20.5, 300, 28)]);
  NSString *typed = @"Tyly gjpq";
  NSMutableString *offsets = [NSMutableString string];
  NSUInteger i, offGrid = 0;
  NSText *editor;
  NSString *detail;

  [field setEditable: YES];
  [field setFont: [NSFont systemFontOfSize: 14]];
  [[window contentView] addSubview: field];
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: field];
  [window display];
  editor = [field currentEditor];
  for (i = 0; editor != nil && i < [typed length]; i++)
    {
      NSView *document = editor;
      NSPoint origin;
      CGFloat fraction;

      [editor insertText: [typed substringWithRange: NSMakeRange (i, 1)]];
      [window display];
      /* Where the text view's top edge lands in the window. */
      origin = [document convertPoint: NSMakePoint (0, 0) toView: nil];
      fraction = origin.y - floor (origin.y);
      [offsets appendFormat: @"%@%g", i ? @" " : @"", fraction];
      if (fraction != 0.0)
        {
          offGrid++;
        }
    }
  detail = [NSString stringWithFormat: @"text view's fraction of a pixel after each of %lu keys: %@",
                     (unsigned long)[typed length], offsets];
  if (editor != nil && offGrid == 0)
    {
      [self pass: @"field-editor-on-pixels" detail: detail];
    }
  else
    {
      [self fail: @"field-editor-on-pixels"
          detail: editor ? detail : @"the field didn't start editing"];
    }
  [window makeFirstResponder: nil];
  [window orderOut: nil];
}

/* A secure field's dots as GTK's: ● (GtkText's invisible character), at
   rest and while typing; libs-gui's • is about half as tall. */
- (void) checkSecureBullets
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 400, 320, 80) title: @"QuirkProbe Secure Field"];
  NSSecureTextField *field = AUTORELEASE ([[NSSecureTextField alloc] initWithFrame: NSMakeRect (10, 20, 300, 34)]);
  NSBitmapImageRep *rep;
  NSUInteger fill[3];
  QuirkProbeInk rest, typing;
  NSText *editor;
  NSString *detail;

  [field setEditable: YES];
  [field setStringValue: @"secret"];
  [[window contentView] addSubview: field];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (field);
  QuirkProbePixelAt (rep, 200, 17, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  rest = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (4, 4, 150, 26));
  /* The first dot alone: past the last one, the caret. */
  rest = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (rest.minX, 4, 5, 26));
  [field setStringValue: @""];
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: field];
  editor = [field currentEditor];
  [editor insertText: @"secret"];
  [window display];
  rep = QuirkProbeRender (field);
  typing = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (4, 4, 150, 26));
  typing = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (typing.minX, 4, 5, 26));
  QuirkProbeInkBackground = 750;
  [window makeFirstResponder: nil];
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"first dot %ld high at rest, %ld while typing%@",
    (long)rest.height, (long)typing.height,
    editor ? @"" : @" (the field didn't start editing)"];
  if (editor != nil && rest.height >= 6 && typing.height >= 6)
    {
      [self pass: @"secure-bullets" detail: detail];
    }
  else
    {
      [self fail: @"secure-bullets" detail: detail];
    }
}

/* Shortcut labels as GTK writes them (gtk_accelerator_get_label): Shift,
   Ctrl, Alt, then the key; an uppercase key equivalent means Shift (#41). */
- (void) checkShortcutLabels
{
  NSArray *cases = [NSArray arrayWithObjects:
    [NSArray arrayWithObjects: @"o", [NSNumber numberWithUnsignedInteger: NSCommandKeyMask], @"Ctrl+O", nil],
    [NSArray arrayWithObjects: @"O", [NSNumber numberWithUnsignedInteger: NSCommandKeyMask], @"Shift+Ctrl+O", nil],
    [NSArray arrayWithObjects: @"s", [NSNumber numberWithUnsignedInteger: NSCommandKeyMask | NSShiftKeyMask],
              @"Shift+Ctrl+S", nil],
    [NSArray arrayWithObjects: @"s",
              [NSNumber numberWithUnsignedInteger: NSCommandKeyMask | NSShiftKeyMask | NSAlternateKeyMask],
              @"Shift+Ctrl+Alt+S", nil],
    [NSArray arrayWithObjects: @"1", [NSNumber numberWithUnsignedInteger: NSCommandKeyMask], @"Ctrl+1", nil],
    [NSArray arrayWithObjects: @"?", [NSNumber numberWithUnsignedInteger: NSCommandKeyMask], @"Ctrl+?", nil],
    nil];
  NSMutableArray *wrong = [NSMutableArray array];
  NSEnumerator *e = [cases objectEnumerator];
  NSArray *c;

  while ((c = [e nextObject]) != nil)
    {
      NSMenuItem *item = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Item" action: NULL
                                                          keyEquivalent: [c objectAtIndex: 0]]);
      NSString *label;

      [item setKeyEquivalentModifierMask: [[c objectAtIndex: 1] unsignedIntegerValue]];
      label = [item respondsToSelector: @selector(gnomeThemeShortcutLabel)]
        ? [item performSelector: @selector(gnomeThemeShortcutLabel)] : nil;
      if ([label isEqualToString: [c objectAtIndex: 2]] == NO)
        {
          [wrong addObject: [NSString stringWithFormat: @"\"%@\" mask %@: %@, want %@", [c objectAtIndex: 0],
                                      [c objectAtIndex: 1], label, [c objectAtIndex: 2]]];
        }
    }
  if ([wrong count] == 0)
    {
      [self pass: @"menu-shortcut-labels" detail: nil];
    }
  else
    {
      [self fail: @"menu-shortcut-labels" detail: [wrong componentsJoinedByString: @"; "]];
    }
}

- (void) checkMenuSeparatorAndShortcut
{
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Probe"]);
  NSMenu *submenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"More"]);
  NSWindow *window;
  NSMenuView *menuView;
  NSBitmapImageRep *rep;
  NSRect bounds, rects[4];
  NSInteger i, rows = 0, top;
  NSUInteger background, line = 0;
  CGFloat shortcutGap, chevronGap;
  QuirkProbeInk ink;
  NSString *detail;
  BOOL highContrast;
  long contrast;

  [[menu addItemWithTitle: @"Alpha" action: @selector(description) keyEquivalent: @"1"] setTarget: self];
  [menu addItem: [NSMenuItem separatorItem]];
  [[menu addItemWithTitle: @"Quit" action: @selector(description) keyEquivalent: @"q"] setTarget: self];
  [menu setSubmenu: submenu forItem: [menu addItemWithTitle: @"More" action: NULL keyEquivalent: @""]];
  [submenu addItemWithTitle: @"Inner" action: NULL keyEquivalent: @""];
  menuView = AUTORELEASE ([[NSMenuView alloc] initWithFrame: NSMakeRect (0, 0, 200, 100)]);
  [menuView setMenu: menu];
  [menuView sizeToFit];
  window = [self windowWithFrame: NSMakeRect (40, 200, NSWidth ([menuView frame]) + 40, NSHeight ([menuView frame]) + 40)
                           title: @"QuirkProbe Menu"];
  [menuView setFrameOrigin: NSMakePoint (20, 20)];
  [[window contentView] addSubview: menuView];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (menuView);
  bounds = [menuView bounds];
  for (i = 0; i < 4; i++)
    {
      rects[i] = [menuView rectOfItemAtIndex: i];
      if ([menuView isFlipped] == NO)
        {
          rects[i].origin.y = NSHeight (bounds) - NSMaxY (rects[i]);
        }
    }
  /* The separator: the rows in the middle of its cell that differ from
     the menu's background. */
  background = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel,
                                    NSMakeRect (NSMidX (rects[1]), NSMinY (rects[1]), 1, 1)).darkest;
  for (top = (NSInteger)NSMinY (rects[1]); top < (NSInteger)NSMaxY (rects[1]); top++)
    {
      NSUInteger value = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel,
                                              NSMakeRect (NSMidX (rects[1]), top, 1, 1)).darkest;

      if (labs ((long)value - (long)background) > 6)
        {
          rows++;
          if (labs ((long)value - (long)background) > labs ((long)line - (long)background) || line == 0)
            {
              line = value;
            }
        }
    }
  QuirkProbeInkBackground = background;
  /* In the middle of the rows, clear of the menu's rounded corners. */
  ink = QuirkProbeMeasureIn (rep, QuirkProbeIsInk,
                             NSMakeRect (NSMidX (bounds), NSMinY (rects[0]) + NSHeight (rects[0]) / 4.0,
                                         NSMaxX (rects[0]) - 2.0 - NSMidX (bounds), NSHeight (rects[0]) / 2.0));
  shortcutGap = NSMaxX (rects[0]) - (ink.minX + ink.width);
  {
    /* The chevron is drawn at 30%: anything clearly off the background. */
    NSInteger x, y, maxX = -1;
    NSUInteger pixel[5];

    for (y = (NSInteger)(NSMinY (rects[3]) + NSHeight (rects[3]) / 4.0);
         y < (NSInteger)(NSMaxY (rects[3]) - NSHeight (rects[3]) / 4.0); y++)
      {
        for (x = (NSInteger)NSMidX (bounds); x < (NSInteger)NSMaxX (rects[3]) - 2; x++)
          {
            NSUInteger sum;

            [rep getPixel: pixel atX: x y: y];
            sum = pixel[0] + pixel[1] + pixel[2];
            if (labs ((long)sum - (long)background) > 60)
              {
                maxX = MAX (maxX, x);
              }
          }
      }
    chevronGap = NSMaxX (rects[3]) - (maxX + 1);
  }
  [self saveWindow: window named: @"menu"];
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"separator %ld row(s), r+g+b %lu on %lu; shortcut ends %gpt, chevron %gpt "
    @"from the row's right edge (row %@)", (long)rows, (unsigned long)line, (unsigned long)background,
    shortcutGap, chevronGap, NSStringFromRect (rects[0])];
  /* Light: libadwaita's #e0e0e1 on white is 93 below it (15%). High
     contrast is 50%: half the text's contrast with the menu (about 380 in
     the light palette, 290 in the dark). The shortcut's box ends 16pt
     in, its ink a side bearing further; the arrow's 16pt box ends there
     too, its glyph centred in it. */
  highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];
  contrast = labs ((long)line - (long)background);
  if (rows == 1 && (highContrast ? (contrast >= 260 && contrast <= 460) : (contrast >= 50 && contrast <= 140))
    && shortcutGap >= 16 && shortcutGap <= 20 && chevronGap >= 18 && chevronGap <= 26)
    {
      [self pass: @"menu-separator-and-shortcut" detail: detail];
    }
  else
    {
      [self fail: @"menu-separator-and-shortcut" detail: detail];
    }
}

/* With GnomeThemeHeaderBarToolbar a window's toolbar is in its header bar
   row, as a GNOME app packs its buttons there: no row of its own (the
   content keeps its size), the title in the flexible space, presses on the
   bar's empty parts the bar's, icons without labels and an item without an
   icon a text button. */
/* The theme's answer: the toolbar view's superview holds it in the bar. */
static BOOL
GnomeThemeProbeToolbarInBar(NSToolbar *toolbar)
{
  NSView *superview = [[toolbar _toolbarView] superview];

  return [superview respondsToSelector: @selector(holdsToolbarInBar)]
    && [superview holdsToolbarInBar];
}

/* The header bar toolbar setting applies to open windows: turned off, the
   toolbar moves to a row of its own, and back into the bar when turned on,
   the window keeping its frame (plugins-themes-Adwaita#30). */
- (void) checkHeaderBarToolbarLive
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  QuirkProbeHeaderToolbarDelegate *delegate;
  NSWindow *window;
  NSToolbar *toolbar;
  NSView *frameView;
  NSRect frame, rowFrame, barFrame;
  BOOL inBar, inRow, backInBar;
  NSString *detail;

  if (QuirkProbeDrawsDecorations () == NO
    || [[defaults searchList] containsObject: @"QuirkProbeHeaderBarToolbar"] == NO)
    {
      [self skip: @"header-bar-toolbar-live" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  delegate = AUTORELEASE ([QuirkProbeHeaderToolbarDelegate new]);
  window = [self windowWithFrame: NSMakeRect (40, 200, 600, 200) title: @"Probe Toolbar Live"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeLiveToolbar"]);
  [toolbar setDelegate: delegate];
  [window setToolbar: toolbar];
  [window orderFront: nil];
  frameView = [[window contentView] superview];
  frame = [window frame];
  inBar = GnomeThemeProbeToolbarInBar (toolbar);

  [defaults removeVolatileDomainForName: @"QuirkProbeHeaderBarToolbar"];
  [defaults setVolatileDomain: [NSDictionary dictionaryWithObject: @"NO" forKey: @"GnomeThemeHeaderBarToolbar"]
                      forName: @"QuirkProbeHeaderBarToolbar"];
  [[NSNotificationCenter defaultCenter] postNotificationName: NSUserDefaultsDidChangeNotification object: defaults];
  rowFrame = [window frame];
  inRow = GnomeThemeProbeToolbarInBar (toolbar) == NO && [[toolbar _toolbarView] superview] == frameView;

  [defaults removeVolatileDomainForName: @"QuirkProbeHeaderBarToolbar"];
  [defaults setVolatileDomain: [NSDictionary dictionaryWithObject: @"YES" forKey: @"GnomeThemeHeaderBarToolbar"]
                      forName: @"QuirkProbeHeaderBarToolbar"];
  [[NSNotificationCenter defaultCenter] postNotificationName: NSUserDefaultsDidChangeNotification object: defaults];
  barFrame = [window frame];
  backInBar = GnomeThemeProbeToolbarInBar (toolbar);
  [window orderOut: nil];
  [window setToolbar: nil];
  /* Toolbars don't retain their delegates. */
  [toolbar setDelegate: nil];

  detail = [NSString stringWithFormat: @"%@; turned off: %@, frame %@; turned on: %@, frame %@ (was %@)",
    inBar ? @"in the bar" : @"not in the bar", inRow ? @"a row of its own" : @"not moved",
    NSStringFromRect (rowFrame), backInBar ? @"in the bar" : @"not moved", NSStringFromRect (barFrame),
    NSStringFromRect (frame)];
  if (inBar && inRow && backInBar && NSEqualRects (rowFrame, frame) && NSEqualRects (barFrame, frame))
    {
      [self pass: @"header-bar-toolbar-live" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-toolbar-live" detail: detail];
    }
}

/* The title ink in a header bar window, between the bar's left border
   and its buttons. */
static QuirkProbeInk
QuirkProbeHeaderTitleInk(NSWindow *window)
{
  NSView *frameView = [[window contentView] superview];
  NSBitmapImageRep *rep;

  [window display];
  rep = QuirkProbeRender (frameView);
  QuirkProbeInkBackground = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (20, 4, 4, 4)).darkest;
  return QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (1, 1, NSWidth ([frameView bounds]) - 130, 44));
}

/* A document window's header bar shows the file's name, not GNUstep's
   "name  --  ~/folder", with the folder on hover, as GNOME's
   AdwWindowTitle (plugins-themes-Adwaita#31), and a dot before it while
   the document has unsaved changes (#39). */
- (void) checkHeaderBarDocumentTitle
{
  NSWindow *window;
  NSView *frameView;
  QuirkProbeInk document, plain, edited, saved;
  NSString *folder = nil;
  NSString *detail;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-document-title" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (60, 300, 500, 150) title: @"Probe Document"];
  [window setTitleWithRepresentedFilename: @"/tmp/Probe Folder/white.png"];
  [window makeKeyAndOrderFront: nil];
  frameView = [[window contentView] superview];
  document = QuirkProbeHeaderTitleInk (window);
  if ([frameView respondsToSelector: @selector(view:stringForToolTip:point:userData:)])
    {
      /* A copy: retitling the window below lets the bar's go. */
      folder = AUTORELEASE ([[(id)frameView view: frameView stringForToolTip: 0 point: NSZeroPoint userData: NULL]
                              copy]);
    }
  [window setTitle: @"white.png"];
  plain = QuirkProbeHeaderTitleInk (window);
  /* Unsaved changes: a dot before the title, gone once saved
     (plugins-themes-Adwaita#39). */
  [window setDocumentEdited: YES];
  edited = QuirkProbeHeaderTitleInk (window);
  [window setDocumentEdited: NO];
  saved = QuirkProbeHeaderTitleInk (window);
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"title \"%@\" drawn %ldpx wide (\"white.png\" alone %ldpx); "
    @"folder on hover \"%@\"; edited %ldpx, saved again %ldpx", @"white.png  --  /tmp/Probe Folder",
    (long)document.width, (long)plain.width, folder ?: @"(none)", (long)edited.width, (long)saved.width];
  if (document.count > 0 && labs ((long)document.width - (long)plain.width) <= 1
    && [folder isEqualToString: @"/tmp/Probe Folder"]
    && edited.width >= plain.width + 6 && labs ((long)saved.width - (long)plain.width) <= 1)
    {
      [self pass: @"header-bar-document-title" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-document-title" detail: detail];
    }
}

/* -[NSWindow subtitle] (AppKit's, which the theme adds where libs-gui
   hasn't it): a dimmer, smaller line under the title, the two centred
   together, as AdwWindowTitle's subtitle; none when it's empty again. */
- (void) checkHeaderBarSubtitle
{
  NSWindow *window;
  QuirkProbeInk plain, both, cleared;
  NSString *subtitle = nil;
  NSString *detail;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-subtitle" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (60, 300, 500, 150) title: @"Probe Subtitle"];
  if ([window respondsToSelector: @selector(setSubtitle:)] == NO)
    {
      [self fail: @"header-bar-subtitle" detail: @"NSWindow has no -setSubtitle:"];
      return;
    }
  [window makeKeyAndOrderFront: nil];
  plain = QuirkProbeHeaderTitleInk (window);
  [window performSelector: @selector(setSubtitle:) withObject: @"Saved to Drafts"];
  subtitle = AUTORELEASE ([[window performSelector: @selector(subtitle)] copy]);
  both = QuirkProbeHeaderTitleInk (window);
  [window performSelector: @selector(setSubtitle:) withObject: @""];
  cleared = QuirkProbeHeaderTitleInk (window);
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"title alone %ldx%ldpx at y %ld; with subtitle \"%@\" %ldx%ldpx at y %ld; "
    @"cleared %ldx%ldpx at y %ld", (long)plain.width, (long)plain.height, (long)plain.minY, subtitle ?: @"(nil)",
    (long)both.width, (long)both.height, (long)both.minY, (long)cleared.width, (long)cleared.height, (long)cleared.minY];
  if (plain.count > 0 && [subtitle isEqualToString: @"Saved to Drafts"]
    && both.height >= plain.height + 8 && both.minY < plain.minY
    && labs ((long)cleared.height - (long)plain.height) <= 1 && labs ((long)cleared.minY - (long)plain.minY) <= 1)
    {
      [self pass: @"header-bar-subtitle" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-subtitle" detail: detail];
    }
}

/* Whether the window's toolbar is there, shown and held in the bar. */
static BOOL
QuirkProbeToolbarInBar(NSWindow *window)
{
  NSView *frameView = [[window contentView] superview];

  return [window toolbar] != nil && [[window toolbar] isVisible]
    && [frameView respondsToSelector: @selector(holdsToolbarInBar)] && [(id)frameView holdsToolbarInBar];
}

/* Field n (0-3) of a window frame string, scanned as libs-gui's
   -setFrameFromString: scans it; *ok is NO if it or an earlier one is
   missing. */
static CGFloat
QuirkProbeFrameStringField(NSString *string, NSUInteger n, BOOL *ok)
{
  NSScanner *scanner;
  NSUInteger i;
  int value = 0;

  *ok = NO;
  if ([string isKindOfClass: [NSString class]] == NO || n > 3)
    {
      return 0.0;
    }
  scanner = [NSScanner scannerWithString: string];
  for (i = 0; i <= n; i++)
    {
      if ([scanner scanInt: &value] == NO)
        {
          return 0.0;
        }
    }
  *ok = YES;
  return value;
}

/* A toolbar held in the header bar takes no row, so it's part of the
   window's saved frame: a window saved at 400pt comes back at 400pt,
   whether it restores before its toolbar goes up (as an app that names
   its autosave frame first) or after (as NSWindowController). libs-gui
   took a shown toolbar's height off when saving, which lost 46pt a
   launch for a toolbar in the bar (gnustep-cssbox's report). The toolbar
   is named as a Trellis <window-header>'s is, which is always in the bar. */
- (void) checkHeaderBarToolbarAutosave
{
  QuirkProbeDragToolbarDelegate *delegate;
  NSWindow *saver, *first, *after;
  NSToolbar *toolbar;
  NSString *saved, *detail;
  CGFloat savedHeight, firstHeight, afterHeight;
  BOOL inBar, savedRead, firstRestored, afterRestored;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-toolbar-autosave" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  delegate = AUTORELEASE ([QuirkProbeDragToolbarDelegate new]);
  [[NSUserDefaults standardUserDefaults] removeObjectForKey: @"NSWindow Frame QuirkProbeToolbarAutosave"];

  saver = [self resizableWindowWithFrame: NSMakeRect (200, 200, 500, 300) title: @"Probe Toolbar Autosave"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"TRHeader.QuirkProbeAutosave"]);
  [toolbar setDelegate: delegate];
  [saver setToolbar: toolbar];
  [saver orderFront: nil];
  [saver display];
  {
    NSView *frameView = [[saver contentView] superview];

    inBar = [frameView respondsToSelector: @selector(holdsToolbarInBar)]
      && [(id)frameView holdsToolbarInBar];
  }
  [saver setFrame: NSMakeRect (200, 150, 500, 400) display: YES];
  [saver saveFrameUsingName: @"QuirkProbeToolbarAutosave"];
  saved = [[NSUserDefaults standardUserDefaults] stringForKey: @"NSWindow Frame QuirkProbeToolbarAutosave"];
  savedHeight = QuirkProbeFrameStringField (saved, 3, &savedRead);
  [saver orderOut: nil];

  /* Restored first, its toolbar put up after. */
  first = [self resizableWindowWithFrame: NSMakeRect (100, 100, 300, 200) title: @"Probe Toolbar Autosave 2"];
  firstRestored = [first setFrameUsingName: @"QuirkProbeToolbarAutosave"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"TRHeader.QuirkProbeAutosave2"]);
  [toolbar setDelegate: delegate];
  [first setToolbar: toolbar];
  [first orderFront: nil];
  [first display];
  firstHeight = NSHeight ([first frame]);
  [first orderOut: nil];

  /* Its toolbar up first, restored after. */
  after = [self resizableWindowWithFrame: NSMakeRect (100, 100, 300, 200) title: @"Probe Toolbar Autosave 3"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"TRHeader.QuirkProbeAutosave3"]);
  [toolbar setDelegate: delegate];
  [after setToolbar: toolbar];
  [after orderFront: nil];
  [after display];
  afterRestored = [after setFrameUsingName: @"QuirkProbeToolbarAutosave"];
  afterHeight = NSHeight ([after frame]);
  [after orderOut: nil];
  [[NSUserDefaults standardUserDefaults] removeObjectForKey: @"NSWindow Frame QuirkProbeToolbarAutosave"];

  detail = [NSString stringWithFormat: @"toolbar in the bar: %@; saved at 400: \"%@\"%@; restored before the toolbar %g%@, after it %g%@",
    inBar ? @"yes" : @"no", saved, savedRead ? @"" : @" (unreadable)",
    firstHeight, firstRestored ? @"" : @" (not restored)", afterHeight, afterRestored ? @"" : @" (not restored)"];
  if (inBar && savedRead && firstRestored && afterRestored && fabs (savedHeight - 400) < 0.5 && fabs (firstHeight - 400) < 0.5 && fabs (afterHeight - 400) < 0.5)
    {
      [self pass: @"header-bar-toolbar-autosave" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-toolbar-autosave" detail: detail];
    }
}

/* One autosave run for header-bar-autosave-cycles: a window at origin,
   saved with the given toolbar, then restored and saved again five times,
   each restore before its toolbar goes up (before = YES) or after. forced
   > 0 sets the toolbar view's height (a fractional one) before each save
   and each restore that has the toolbar up; *covered is NO if the height
   measured then isn't forced (the layout put it back). withMenu gives the
   windows an in-window menu; *covered is NO if none appears. Pass: each
   restore succeeds, the content height and top edge stay within a point
   of the first window's and don't move at all after the first restore,
   and every saved string has the same y + height. */
- (NSString *) autosaveCyclesWithIdentifier: (NSString *)identifier
                                     hidden: (BOOL)hidden
                                     before: (BOOL)before
                                     forced: (CGFloat)forced
                                     origin: (NSPoint)origin
                                   withMenu: (BOOL)withMenu
                                         ok: (BOOL *)ok
                                    covered: (BOOL *)covered
{
  NSString *name = @"QuirkProbeAutosaveCycles";
  NSString *key = [@"NSWindow Frame " stringByAppendingString: name];
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  QuirkProbeDragToolbarDelegate *delegate = AUTORELEASE ([QuirkProbeDragToolbarDelegate new]);
  NSMutableString *log = [NSMutableString string];
  NSWindow *window;
  NSToolbar *toolbar;
  NSString *saved;
  CGFloat content0, top0, firstContent = 0.0, firstTop = 0.0, savedTop0;
  BOOL readY, readH;
  NSUInteger i;

  *ok = YES;
  *covered = YES;
  [defaults removeObjectForKey: key];
  window = [self resizableWindowWithFrame: NSMakeRect (origin.x, origin.y, 500, 400) title: @"Probe Autosave Cycles"];
  if (withMenu)
    {
      NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Probe"]);
      [menu addItemWithTitle: @"Item" action: NULL keyEquivalent: @""];
      [window setMenu: menu];
    }
  if (identifier != nil)
    {
      toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: identifier]);
      [toolbar setDelegate: delegate];
      [window setToolbar: toolbar];
      if (hidden)
        {
          [toolbar setVisible: NO];
        }
    }
  [window orderFront: nil];
  [window display];
  /* The origin asked for (a negative one included) has to be the one the
     window got, and a run with a shown toolbar needs it in the bar. */
  if (NSEqualPoints ([window frame].origin, origin) == NO)
    {
      *covered = NO;
    }
  if (identifier != nil && hidden == NO && QuirkProbeToolbarInBar (window) == NO)
    {
      *covered = NO;
    }
  if (withMenu && ([[[window contentView] superview] respondsToSelector: @selector(hasMenu)] == NO
    || [(id)[[window contentView] superview] hasMenu] == NO))
    {
      *covered = NO;
    }
  if (forced > 0.0 && [window toolbar] != nil)
    {
      NSView *view = [[window toolbar] _toolbarView];
      [view setFrameSize: NSMakeSize (NSWidth ([view frame]), forced)];
      if (NSHeight ([view frame]) != forced)
        {
          *covered = NO;
        }
    }
  content0 = NSHeight ([[window contentView] frame]);
  top0 = NSMaxY ([window frame]);
  [window saveFrameUsingName: name];
  saved = [defaults stringForKey: key];
  savedTop0 = QuirkProbeFrameStringField (saved, 1, &readY) + QuirkProbeFrameStringField (saved, 3, &readH);
  if (readY == NO || readH == NO)
    {
      *ok = NO;
    }
  [log appendFormat: @"toolbar %g; saved \"%@\"; content %g top %g;",
    [[window toolbar] isVisible] ? NSHeight ([[[window toolbar] _toolbarView] frame]) : 0.0, saved, content0, top0];
  [window orderOut: nil];

  for (i = 0; i < 5; i++)
    {
      BOOL restored;
      CGFloat content, top, savedTop;

      window = [self resizableWindowWithFrame: NSMakeRect (100, 100, 300, 200) title: @"Probe Autosave Cycles"];
      if (withMenu)
        {
          NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Probe"]);
          [menu addItemWithTitle: @"Item" action: NULL keyEquivalent: @""];
          [window setMenu: menu];
        }
      toolbar = nil;
      if (identifier != nil)
        {
          toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: identifier]);
          [toolbar setDelegate: delegate];
        }
      restored = NO;
      if (before)
        {
          restored = [window setFrameUsingName: name];
        }
      if (toolbar != nil)
        {
          [window setToolbar: toolbar];
          if (hidden)
            {
              [toolbar setVisible: NO];
            }
        }
      [window orderFront: nil];
      [window display];
      if (forced > 0.0 && toolbar != nil)
        {
          NSView *view = [toolbar _toolbarView];
          [view setFrameSize: NSMakeSize (NSWidth ([view frame]), forced)];
        }
      if (before == NO)
        {
          if (forced > 0.0 && toolbar != nil && NSHeight ([[toolbar _toolbarView] frame]) != forced)
            {
              *covered = NO;
            }
          restored = [window setFrameUsingName: name];
          [window display];
        }
      if (identifier != nil && hidden == NO && QuirkProbeToolbarInBar (window) == NO)
        {
          *covered = NO;
        }
      content = NSHeight ([[window contentView] frame]);
      top = NSMaxY ([window frame]);
      if (i == 0)
        {
          firstContent = content;
          firstTop = top;
        }
      if (forced > 0.0 && toolbar != nil && NSHeight ([[toolbar _toolbarView] frame]) != forced)
        {
          *covered = NO;
        }
      [window saveFrameUsingName: name];
      saved = [defaults stringForKey: key];
      savedTop = QuirkProbeFrameStringField (saved, 1, &readY) + QuirkProbeFrameStringField (saved, 3, &readH);
      [log appendFormat: @" %lu: content %g top %g%@, saved \"%@\";", (unsigned long)(i + 1), content, top,
        restored ? @"" : @" (not restored)", saved];
      /* Within a point of the original, no drift at all after the first,
         and the saved top (y + height) never moves. */
      if (restored == NO || readY == NO || readH == NO
        || fabs (content - content0) >= 1.0 || fabs (top - top0) >= 1.0
        || (i > 0 && (content != firstContent || top != firstTop))
        || savedTop != savedTop0)
        {
          *ok = NO;
        }
      [window orderOut: nil];
    }
  [defaults removeObjectForKey: key];
  return log;
}

/* A toolbar in the bar is part of the saved frame, over repeated saves
   and restores as over one: the content height and the top edge stay
   within a point of the first window's and don't move after the first
   restore, and the saved y + height stays the same, with the toolbar
   restored before or after its frame, with a fractional toolbar height,
   at a negative origin, with an in-window menu, with no toolbar, and with
   a hidden one. Any failed run fails it; a run whose fractional height,
   in-bar toolbar, origin or menu didn't hold makes it incomplete (a
   skip), never a pass. */
- (void) checkHeaderBarAutosaveCycles
{
  NSMutableString *detail = [NSMutableString string];
  BOOL ok, covered, all = YES;
  NSUInteger i, uncovered = 0;
  struct { NSString *label; NSString *identifier; BOOL hidden; BOOL before; CGFloat forced; NSPoint origin; BOOL menu; } runs[] = {
    { @"in bar, restored first", @"TRHeader.QuirkProbeCycles", NO, YES, 0.0, {200, 150}, NO },
    { @"in bar, restored after", @"TRHeader.QuirkProbeCycles", NO, NO, 0.0, {200, 150}, NO },
    { @"in bar 46.5, restored first", @"TRHeader.QuirkProbeCycles", NO, YES, 46.5, {200, 150}, NO },
    { @"in bar 46.5, restored after", @"TRHeader.QuirkProbeCycles", NO, NO, 46.5, {200, 150}, NO },
    { @"in bar 46.5, negative origin, restored first", @"TRHeader.QuirkProbeCycles", NO, YES, 46.5, {-120, -60}, NO },
    { @"in bar 46.5, negative origin, restored after", @"TRHeader.QuirkProbeCycles", NO, NO, 46.5, {-120, -60}, NO },
    { @"in bar 46.5, menu, restored first", @"TRHeader.QuirkProbeCycles", NO, YES, 46.5, {200, 150}, YES },
    { @"in bar 46.5, menu, restored after", @"TRHeader.QuirkProbeCycles", NO, NO, 46.5, {200, 150}, YES },
    { @"no toolbar", nil, NO, YES, 0.0, {200, 150}, NO },
    { @"hidden toolbar", @"TRHeader.QuirkProbeCycles", YES, YES, 0.0, {200, 150}, NO },
  };

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-autosave-cycles" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  for (i = 0; i < sizeof (runs) / sizeof (runs[0]); i++)
    {
      NSString *log = [self autosaveCyclesWithIdentifier: runs[i].identifier hidden: runs[i].hidden
                                                  before: runs[i].before forced: runs[i].forced
                                                  origin: runs[i].origin withMenu: runs[i].menu
                                                      ok: &ok covered: &covered];

      [detail appendFormat: @"[%@%@%@] %@ ", runs[i].label, ok ? @"" : @" FAILED",
        covered ? @"" : @" NOT COVERED", log];
      all = all && ok;
      if (covered == NO)
        {
          uncovered++;
        }
    }
  [detail appendFormat: @"not covered: %lu", (unsigned long)uncovered];
  /* Any failed run fails the check; otherwise a run that didn't get its
     conditions (fractional height, toolbar in the bar, origin, menu)
     makes it incomplete, not passed. */
  if (all == NO)
    {
      [self fail: @"header-bar-autosave-cycles" detail: detail];
    }
  else if (uncovered > 0)
    {
      [self skip: @"header-bar-autosave-cycles" detail: [@"incomplete: " stringByAppendingString: detail]];
    }
  else
    {
      [self pass: @"header-bar-autosave-cycles" detail: detail];
    }
}

/* A frame saved with the toolbar in the bar and restored with it in a
   row of its own (the setting turned off between launches), and the
   other way: the content keeps its height and the window its top edge;
   the window grows or shrinks by the toolbar row it actually gains or
   loses, once. */
- (void) checkHeaderBarAutosaveModeChange
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString *settingKey = @"GnomeThemeHeaderBarToolbar";
  NSString *name = @"QuirkProbeAutosaveMode";
  NSString *key = [@"NSWindow Frame " stringByAppendingString: name];
  id savedSetting = [[defaults persistentDomainForName: [[NSProcessInfo processInfo] processName]] objectForKey: settingKey];
  QuirkProbeDragToolbarDelegate *delegate = AUTORELEASE ([QuirkProbeDragToolbarDelegate new]);
  NSMutableString *detail = [NSMutableString string];
  BOOL all = YES;
  int direction;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-autosave-mode-change" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  if ([[defaults volatileDomainForName: NSArgumentDomain] objectForKey: settingKey] != nil)
    {
      [self skip: @"header-bar-autosave-mode-change" detail: @"GnomeThemeHeaderBarToolbar given as an argument"];
      return;
    }
  /* direction 0: saved in the bar, restored in a row; 1: the other way. */
  for (direction = 0; direction < 2; direction++)
    {
      NSWindow *window;
      NSToolbar *toolbar;
      NSView *frameView;
      CGFloat content0, top0, height0, content, top, height, row;
      BOOL inBarSaved, inBarRestored, restored;

      [defaults removeObjectForKey: key];
      [defaults setBool: (direction == 0) forKey: settingKey];
      window = [self resizableWindowWithFrame: NSMakeRect (200, 150, 500, 400) title: @"Probe Autosave Mode"];
      toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeAutosaveMode"]);
      [toolbar setDelegate: delegate];
      [window setToolbar: toolbar];
      [window orderFront: nil];
      [window display];
      frameView = [[window contentView] superview];
      inBarSaved = [frameView respondsToSelector: @selector(holdsToolbarInBar)] && [(id)frameView holdsToolbarInBar];
      row = NSHeight ([[toolbar _toolbarView] frame]);
      content0 = NSHeight ([[window contentView] frame]);
      top0 = NSMaxY ([window frame]);
      height0 = NSHeight ([window frame]);
      [window saveFrameUsingName: name];
      [window orderOut: nil];

      [defaults setBool: (direction == 1) forKey: settingKey];
      window = [self resizableWindowWithFrame: NSMakeRect (100, 100, 300, 200) title: @"Probe Autosave Mode"];
      toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeAutosaveMode"]);
      [toolbar setDelegate: delegate];
      restored = [window setFrameUsingName: name];
      [window setToolbar: toolbar];
      [window orderFront: nil];
      [window display];
      frameView = [[window contentView] superview];
      inBarRestored = [frameView respondsToSelector: @selector(holdsToolbarInBar)] && [(id)frameView holdsToolbarInBar];
      content = NSHeight ([[window contentView] frame]);
      top = NSMaxY ([window frame]);
      height = NSHeight ([window frame]);
      [window orderOut: nil];

      [detail appendFormat: @"[%@: bar %@ -> %@; toolbar %g; content %g -> %g; top %g -> %g; height %g -> %g%@] ",
        direction == 0 ? @"bar to row" : @"row to bar", inBarSaved ? @"yes" : @"no", inBarRestored ? @"yes" : @"no",
        row, content0, content, top0, top, height0, height, restored ? @"" : @" (not restored)"];
      if (restored == NO || inBarSaved != (direction == 0) || inBarRestored != (direction == 1)
        || fabs (content - content0) >= 1.0 || fabs (top - top0) >= 1.0
        || fabs ((height - height0) - (direction == 0 ? row : -row)) >= 1.0)
        {
          all = NO;
        }
    }
  [defaults removeObjectForKey: key];
  if (savedSetting != nil)
    {
      [defaults setObject: savedSetting forKey: settingKey];
    }
  else
    {
      [defaults removeObjectForKey: settingKey];
    }
  if (all)
    {
      [self pass: @"header-bar-autosave-mode-change" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-autosave-mode-change" detail: detail];
    }
}

/* Frame strings as an app or a user might have them: -setFrameFromString:
   on a window with its toolbar in the bar gives the frame a window without
   a toolbar gets from the same string (less than a point apart: the
   toolbar's fraction), tabs, repeated spaces and negative origins
   included; a string libs-gui can't read leaves both windows where they
   were; an out-of-range height raises nothing. With an in-window menu
   (if this interface style has one) the same holds. */
- (void) checkHeaderBarAutosaveStrings
{
  QuirkProbeDragToolbarDelegate *delegate = AUTORELEASE ([QuirkProbeDragToolbarDelegate new]);
  NSString *strings[] = {
    @"120 180 480 360 0 0 1600 1200 ",
    @"  120\t180   480\t\t360  0 0 1600 1200",
    @"-300 -200 480 360 -100 0 1600 1200 ",
    @"120 180 480",
    @"abc 180 480 360 0 0 1600 1200",
    @"120 abc 480 360 0 0 1600 1200",
    @"120 180 480 xyz 0 0 1600 1200",
    @"120 180 480 99999999999 0 0 1600 1200",
    @"120 99999999999 480 360 0 0 1600 1200",
  };
  NSMutableString *detail = [NSMutableString string];
  NSWindow *inBar, *plain;
  NSToolbar *toolbar;
  NSRect start = NSMakeRect (200, 150, 500, 400);
  BOOL all = YES;
  NSUInteger i;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-autosave-strings" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  inBar = [self resizableWindowWithFrame: start title: @"Probe Autosave Strings"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"TRHeader.QuirkProbeStrings"]);
  [toolbar setDelegate: delegate];
  [inBar setToolbar: toolbar];
  [inBar orderFront: nil];
  [inBar display];
  plain = [self resizableWindowWithFrame: start title: @"Probe Autosave Strings 2"];
  [plain orderFront: nil];
  [plain display];

  for (i = 0; i < sizeof (strings) / sizeof (strings[0]); i++)
    {
      NSRect a, b, aStart, bStart;
      NSString *raised = nil;
      BOOL readable = (i < 3), huge = (i >= 7);

      [inBar setFrame: start display: NO];
      [plain setFrame: start display: NO];
      aStart = [inBar frame];
      bStart = [plain frame];
      NS_DURING
        {
          [inBar setFrameFromString: strings[i]];
          [plain setFrameFromString: strings[i]];
        }
      NS_HANDLER
        {
          raised = [localException name];
        }
      NS_ENDHANDLER
      a = [inBar frame];
      b = [plain frame];
      [detail appendFormat: @"[\"%@\": in bar %@, plain %@%@] ", strings[i], NSStringFromRect (a), NSStringFromRect (b),
        raised != nil ? [@" raised " stringByAppendingString: raised] : @""];
      if (raised != nil)
        {
          all = NO;
        }
      else if (readable)
        {
          if (fabs (NSMaxY (a) - NSMaxY (b)) >= 1.0 || fabs (NSHeight (a) - NSHeight (b)) >= 1.0
            || NSMinX (a) != NSMinX (b) || NSWidth (a) != NSWidth (b))
            {
              all = NO;
            }
        }
      else if (huge == NO)
        {
          if (NSEqualRects (a, aStart) == NO || NSEqualRects (b, bStart) == NO)
            {
              all = NO;
            }
        }
    }
  [inBar orderOut: nil];
  [plain orderOut: nil];

  {
    NSWindow *withMenu = [self resizableWindowWithFrame: start title: @"Probe Autosave Menu"];
    NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Probe"]);
    NSView *frameView;

    [menu addItemWithTitle: @"Item" action: NULL keyEquivalent: @""];
    [withMenu setMenu: menu];
    toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"TRHeader.QuirkProbeStringsMenu"]);
    [toolbar setDelegate: delegate];
    [withMenu setToolbar: toolbar];
    [withMenu orderFront: nil];
    [withMenu display];
    frameView = [[withMenu contentView] superview];
    if ([frameView respondsToSelector: @selector(hasMenu)] && [(id)frameView hasMenu])
      {
        NSString *saved = [withMenu stringWithSavedFrame];
        NSRect before = [withMenu frame], after;

        [withMenu setFrameFromString: saved];
        after = [withMenu frame];
        [detail appendFormat: @"[menu: saved \"%@\", %@ -> %@] ", saved, NSStringFromRect (before), NSStringFromRect (after)];
        if (fabs (NSHeight (after) - NSHeight (before)) >= 1.0 || fabs (NSMaxY (after) - NSMaxY (before)) >= 1.0)
          {
            all = NO;
          }
      }
    else
      {
        [detail appendString: @"[menu: no in-window menu in this interface style, not checked] "];
      }
    [withMenu orderOut: nil];
  }

  if (all)
    {
      [self pass: @"header-bar-autosave-strings" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-autosave-strings" detail: detail];
    }
}

/* With the toolbar in the header bar, a press on an item's empty part (a
   container) or a label drags the window, as a GTK header bar's does: only
   controls keep their presses (plugins-themes-Adwaita#36). */
- (void) checkHeaderBarToolbarItemDrag
{
  QuirkProbeDragToolbarDelegate *delegate;
  NSWindow *window;
  NSToolbar *toolbar;
  NSView *frameView, *labelHit;
  NSRect boxFrame, labelFrame, before, after;
  NSPoint start;
  NSString *detail;
  int i;

  if (QuirkProbeDrawsDecorations () == NO
    || [[[NSUserDefaults standardUserDefaults] searchList] containsObject: @"QuirkProbeHeaderBarToolbar"] == NO)
    {
      [self skip: @"header-bar-toolbar-item-drag" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  delegate = AUTORELEASE ([QuirkProbeDragToolbarDelegate new]);
  window = [self windowWithFrame: NSMakeRect (200, 200, 500, 200) title: @"Probe Toolbar Drag"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeDragToolbar"]);
  [toolbar setDelegate: delegate];
  [window setToolbar: toolbar];
  [window makeKeyAndOrderFront: nil];
  [window display];
  frameView = [[window contentView] superview];
  labelFrame = [delegate->label convertRect: [delegate->label bounds] toView: nil];
  labelHit = [frameView hitTest: NSMakePoint (NSMidX (labelFrame), NSMidY (labelFrame))];

  /* A press on the box, dragged 40px right, released. (The bar's own
     move, with no window manager to hand it to, follows the real pointer,
     so the window can move further: a move is what's checked.) */
  boxFrame = [delegate->box convertRect: [delegate->box bounds] toView: nil];
  start = NSMakePoint (NSMidX (boxFrame), NSMidY (boxFrame));
  before = [window frame];
  for (i = 1; i <= 4; i++)
    {
      [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDragged
                                           location: NSMakePoint (start.x + 10 * i, start.y)
                                      modifierFlags: 0 timestamp: 0 windowNumber: [window windowNumber]
                                            context: nil eventNumber: 0 clickCount: 1 pressure: 1.0]
               atStart: NO];
    }
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: NSMakePoint (start.x + 40, start.y)
                                  modifierFlags: 0 timestamp: 0 windowNumber: [window windowNumber]
                                        context: nil eventNumber: 0 clickCount: 1 pressure: 0.0]
           atStart: NO];
  [window sendEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: start modifierFlags: 0
                                        timestamp: 0 windowNumber: [window windowNumber] context: nil
                                      eventNumber: 0 clickCount: 1 pressure: 1.0]];
  after = [window frame];
  [window orderOut: nil];
  [window setToolbar: nil];
  [toolbar setDelegate: nil];

  detail = [NSString stringWithFormat: @"a press on the label goes to %@; a drag from the box moved the window %@ -> %@",
    NSStringFromClass ([labelHit class]), NSStringFromPoint (before.origin), NSStringFromPoint (after.origin)];
  if (labelHit == frameView && NSMinX (after) - NSMinX (before) >= 20)
    {
      [self pass: @"header-bar-toolbar-item-drag" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-toolbar-item-drag" detail: detail];
    }
}

/* With the toolbar in the header bar, a click on an item's view that
   handles only the release reaches it: the press it passes on isn't the
   bar's to drag, and the bar leaves the release alone
   (plugins-themes-Adwaita#33). */
- (void) checkHeaderBarToolbarItemClick
{
  QuirkProbeReleaseToolbarDelegate *delegate;
  NSWindow *window;
  NSToolbar *toolbar;
  NSRect frame;
  NSPoint point;
  NSEvent *down, *up, *pending;
  NSView *hit;
  NSString *detail;
  BOOL inBar;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-toolbar-item-click" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  /* The app opting in (as -checkHeaderBarToolbar does). */
  if ([[[NSUserDefaults standardUserDefaults] searchList] containsObject: @"QuirkProbeHeaderBarToolbar"] == NO)
    {
      NSMutableArray *searchList = AUTORELEASE ([[[NSUserDefaults standardUserDefaults] searchList] mutableCopy]);

      [[NSUserDefaults standardUserDefaults]
        setVolatileDomain: [NSDictionary dictionaryWithObject: @"YES" forKey: @"GnomeThemeHeaderBarToolbar"]
                  forName: @"QuirkProbeHeaderBarToolbar"];
      [searchList insertObject: @"QuirkProbeHeaderBarToolbar" atIndex: 0];
      [[NSUserDefaults standardUserDefaults] setSearchList: searchList];
    }
  delegate = AUTORELEASE ([QuirkProbeReleaseToolbarDelegate new]);
  window = [self windowWithFrame: NSMakeRect (40, 200, 500, 200) title: @"Probe Toolbar Click"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeReleaseToolbar"]);
  [toolbar setDelegate: delegate];
  [window setToolbar: toolbar];
  /* Key, as the window being used: a first click on another window only
     activates it. */
  [window makeKeyAndOrderFront: nil];
  [window display];
  inBar = [[[toolbar _toolbarView] superview] isEqual: [[window contentView] superview]];
  frame = [delegate->view convertRect: [delegate->view bounds] toView: nil];
  point = NSMakePoint (NSMidX (frame), NSMidY (frame));
  hit = [[[window contentView] superview] hitTest: point];
  if (hit != delegate->view)
    {
      [self fail: @"header-bar-toolbar-item-click"
          detail: [NSString stringWithFormat: @"the item's view at %@ in the window; a press there goes to %@",
                            NSStringFromRect (frame), NSStringFromClass ([hit class])]];
      [window orderOut: nil];
      [window setToolbar: nil];
      [toolbar setDelegate: nil];
      return;
    }
  down = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0
                           timestamp: 0 windowNumber: [window windowNumber] context: nil
                         eventNumber: 0 clickCount: 1 pressure: 1.0];
  up = [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0
                         timestamp: 0 windowNumber: [window windowNumber] context: nil
                       eventNumber: 0 clickCount: 1 pressure: 0.0];
  /* Queued first: a bar that reads up to the release finds it, rather
     than waiting for it. */
  [NSApp postEvent: up atStart: NO];
  [window sendEvent: down];
  pending = [NSApp nextEventMatchingMask: NSLeftMouseUpMask untilDate: [NSDate distantPast]
                                  inMode: NSDefaultRunLoopMode dequeue: YES];
  if (pending != nil)
    {
      [window sendEvent: pending];
    }
  detail = [NSString stringWithFormat: @"toolbar %@ the bar; the item's view saw %d release(s) "
    @"(the release was %@)", inBar ? @"in" : @"not in", delegate->view->releases,
    pending != nil ? @"left for it" : @"taken by the bar"];
  if (inBar && delegate->view->releases == 1)
    {
      [self pass: @"header-bar-toolbar-item-click" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-toolbar-item-click" detail: detail];
    }
  [window orderOut: nil];
  [window setToolbar: nil];
  /* Toolbars don't retain their delegates. */
  [toolbar setDelegate: nil];
}

- (void) checkHeaderBarToolbar
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableArray *searchList;
  QuirkProbeHeaderToolbarDelegate *delegate;
  NSWindow *window;
  NSToolbar *toolbar;
  NSView *frameView, *toolbarView, *hitGap = nil, *hitIcon = nil;
  NSSize before, after;
  NSRect bounds, gap = NSZeroRect, iconFrame = NSZeroRect;
  NSBitmapImageRep *rep;
  QuirkProbeInk title;
  NSMutableArray *positions = [NSMutableArray array];
  NSEnumerator *enumerator;
  NSToolbarItem *item;
  BOOL labelsOk = YES;
  NSString *detail;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-toolbar" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  /* The app opting in, in a domain of its own: nothing saved. */
  [defaults setVolatileDomain: [NSDictionary dictionaryWithObject: @"YES" forKey: @"GnomeThemeHeaderBarToolbar"]
                      forName: @"QuirkProbeHeaderBarToolbar"];
  searchList = AUTORELEASE ([[defaults searchList] mutableCopy]);
  [searchList insertObject: @"QuirkProbeHeaderBarToolbar" atIndex: 0];
  [defaults setSearchList: searchList];

  delegate = [QuirkProbeHeaderToolbarDelegate new];
  window = [self windowWithFrame: NSMakeRect (40, 200, 700, 260) title: @"Probe Toolbar Bar"];
  before = [[window contentView] frame].size;
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeHeaderToolbar"]);
  [toolbar setDelegate: delegate];
  [window setToolbar: toolbar];
  [window orderFront: nil];
  [window display];
  after = [[window contentView] frame].size;
  frameView = [[window contentView] superview];
  bounds = [frameView bounds];
  toolbarView = [toolbar _toolbarView];

  enumerator = [[toolbar items] objectEnumerator];
  while ((item = [enumerator nextObject]) != nil)
    {
      NSView *backView = [item _backView];
      NSRect frame = [frameView convertRect: [backView bounds] fromView: backView];

      [positions addObject: [NSString stringWithFormat: @"%@ %g-%g", [item itemIdentifier], NSMinX (frame), NSMaxX (frame)]];
      if ([[item itemIdentifier] isEqualToString: NSToolbarFlexibleSpaceItemIdentifier])
        {
          gap = frame;
        }
      else if ([backView isKindOfClass: [NSButton class]])
        {
          NSCellImagePosition position = [(NSButton *)backView imagePosition];

          labelsOk = labelsOk && position == ([item image] != nil ? NSImageOnly : NSNoImage);
          if ([[item itemIdentifier] isEqualToString: @"IconA"])
            {
              iconFrame = frame;
            }
        }
    }
  if (NSIsEmptyRect (gap) == NO)
    {
      hitGap = [frameView hitTest: NSMakePoint (NSMidX (gap) - 1, NSMidY (gap))];
    }
  if (NSIsEmptyRect (iconFrame) == NO)
    {
      hitIcon = [frameView hitTest: NSMakePoint (NSMidX (iconFrame), NSMidY (iconFrame))];
    }
  rep = QuirkProbeRender (frameView);
  /* The title's ink in the bar, in pixels from the top left, below the
     window's border: anything clearly off the bar's background, in any
     palette (dimmed: the probe's window isn't the key window; nothing
     else is in the gap). */
  QuirkProbeInkBackground = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel,
                                                 NSMakeRect (NSMinX (gap) + 2, 4, 1, 1)).darkest;
  title = QuirkProbeMeasureIn (rep, QuirkProbeIsInk,
                               NSMakeRect (NSMinX (gap), 2, NSWidth (gap), 42));
  [self saveWindow: window named: @"header-bar-toolbar"];
  [window orderOut: nil];

  /* Too narrow for the toolbar: the items that don't fit go into libs-gui's
     » menu, a button inside the bar at the end of the toolbar. */
  {
    NSWindow *narrow = [self windowWithFrame: NSMakeRect (40, 200, 150, 200) title: @"Probe Toolbar Narrow"];
    NSToolbar *narrowToolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeHeaderToolbarNarrow"]);
    NSView *narrowFrame, *narrowToolbarView, *mark = nil;
    NSRect markFrame = NSZeroRect;
    NSString *narrowDetail;

    [narrowToolbar setDelegate: delegate];
    [narrow setToolbar: narrowToolbar];
    [narrow orderFront: nil];
    [narrow display];
    narrowFrame = [[narrow contentView] superview];
    narrowToolbarView = [narrowToolbar _toolbarView];
    enumerator = [[narrowToolbarView subviews] objectEnumerator];
    while ((mark = [enumerator nextObject]) != nil)
      {
        if ([mark isKindOfClass: [NSButton class]])
          {
            markFrame = [narrowFrame convertRect: [mark bounds] fromView: mark];
            break;
          }
      }
    [narrow orderOut: nil];
    narrowDetail = [NSString stringWithFormat: @"toolbar %@, » %@ in %@",
      NSStringFromRect ([narrowToolbarView frame]), NSStringFromRect (markFrame),
      NSStringFromRect ([narrowFrame bounds])];
    if (mark != nil && NSMinY (markFrame) >= NSMaxY ([narrowFrame bounds]) - 46.5
      && NSMaxY (markFrame) <= NSMaxY ([narrowFrame bounds]) + 0.5
      && NSMaxX (markFrame) <= NSMaxX ([narrowToolbarView frame]) + 0.5)
      {
        [self pass: @"header-bar-toolbar-overflow" detail: narrowDetail];
      }
    else
      {
        [self fail: @"header-bar-toolbar-overflow" detail: narrowDetail];
      }
  }

  /* The title keeps 100pt of the toolbar's flexible space as the window
     narrows: the items after it go into the » menu first, and the space
     isn't squeezed to nothing (ScreenshotTool at 860pt). */
  {
    NSMutableArray *failures = [NSMutableArray array];
    NSString *roomDetail;
    int widths = 0;
    CGFloat w;

    for (w = 200.0; w <= 700.0; w += 20.0)
      {
        NSWindow *sized = [self windowWithFrame: NSMakeRect (40, 200, w, 200) title: @"Probe Toolbar Title Room"];
        NSString *identifier = [NSString stringWithFormat: @"QuirkProbeHeaderToolbarRoom%g", w];
        NSToolbar *sizedToolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: identifier]);
        NSView *sizedToolbarView;
        NSRect space = NSZeroRect;
        CGFloat startEnd = 0.0;
        BOOL beforeSpace = YES;

        [sizedToolbar setDelegate: delegate];
        [sized setToolbar: sizedToolbar];
        [sized orderFront: nil];
        [sized display];
        sizedToolbarView = [sizedToolbar _toolbarView];
        enumerator = [[sizedToolbar items] objectEnumerator];
        while ((item = [enumerator nextObject]) != nil)
          {
            NSView *backView = [item _backView];

            if ([[item itemIdentifier] isEqualToString: NSToolbarFlexibleSpaceItemIdentifier])
              {
                space = [sizedToolbarView convertRect: [backView bounds] fromView: backView];
                beforeSpace = NO;
              }
            else if (beforeSpace)
              {
                startEnd = NSMaxX ([sizedToolbarView convertRect: [backView bounds] fromView: backView]);
              }
          }
        /* Room for the start items, the title and the » at least. */
        if (NSWidth ([sizedToolbarView frame]) >= startEnd + 100.0 + 28.0)
          {
            widths++;
            if (NSWidth (space) < 99.5 || NSMaxX (space) > NSWidth ([sizedToolbarView frame]) + 0.5)
              {
                [failures addObject: [NSString stringWithFormat: @"%g: space %g-%g in %g", w,
                  NSMinX (space), NSMaxX (space), NSWidth ([sizedToolbarView frame])]];
              }
          }
        [sized orderOut: nil];
      }
    roomDetail = [NSString stringWithFormat: @"%d window widths with room, %lu with less than 100pt for the title%@%@",
      widths, (unsigned long)[failures count], [failures count] ? @": " : @"",
      [failures componentsJoinedByString: @"; "]];
    if (widths > 0 && [failures count] == 0)
      {
        [self pass: @"header-bar-toolbar-title-room" detail: roomDetail];
      }
    else
      {
        [self fail: @"header-bar-toolbar-title-room" detail: roomDetail];
      }
  }

  /* Narrower still, the title's space goes into the » menu with the items
     after it: the title is drawn between the items and the », never under
     the » (alpha13 drew it in the clipped space's frame). */
  {
    NSMutableArray *failures = [NSMutableArray array];
    NSString *overflowDetail;
    int clipped = 0;
    CGFloat w;

    for (w = 200.0; w <= 700.0; w += 20.0)
      {
        NSWindow *sized = [self windowWithFrame: NSMakeRect (40, 200, w, 200) title: @"Probe Toolbar Title Before Overflow"];
        NSString *identifier = [NSString stringWithFormat: @"QuirkProbeHeaderToolbarBeforeOverflow%g", w];
        NSToolbar *sizedToolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: identifier]);
        NSView *sizedFrame, *sizedToolbarView, *subview;
        NSRect mark = NSZeroRect;
        CGFloat minX, maxX;

        [sizedToolbar setDelegate: delegate];
        [sized setToolbar: sizedToolbar];
        [sized orderFront: nil];
        [sized display];
        sizedFrame = [[sized contentView] superview];
        sizedToolbarView = [sizedToolbar _toolbarView];
        enumerator = [[sizedToolbarView subviews] objectEnumerator];
        while ((subview = [enumerator nextObject]) != nil)
          {
            if ([subview isKindOfClass: [NSButton class]])
              {
                mark = [sizedFrame convertRect: [subview bounds] fromView: subview];
              }
          }
        if (NSWidth (mark) > 0.0 && [sizedFrame respondsToSelector: @selector(titleLimitsWithToolbar::)])
          {
            clipped++;
            minX = 0.0;
            maxX = NSWidth ([sizedFrame bounds]);
            [sizedFrame titleLimitsWithToolbar: &minX : &maxX];
            if (maxX > NSMinX (mark) + 0.5 && maxX > minX)
              {
                [failures addObject: [NSString stringWithFormat: @"%g: title %g-%g, » %g-%g", w,
                  minX, maxX, NSMinX (mark), NSMaxX (mark)]];
              }
          }
        [sized orderOut: nil];
      }
    overflowDetail = [NSString stringWithFormat: @"%d window widths with », %lu with the title under it%@%@",
      clipped, (unsigned long)[failures count], [failures count] ? @": " : @"",
      [failures componentsJoinedByString: @"; "]];
    if (clipped > 0 && [failures count] == 0)
      {
        [self pass: @"header-bar-toolbar-title-before-overflow" detail: overflowDetail];
      }
    else
      {
        [self fail: @"header-bar-toolbar-title-before-overflow" detail: overflowDetail];
      }
  }

  /* Right to left, as GTK mirrors its header bar: the first item at the
     right end, the items after the flexible space at the left. */
  {
    NSWindow *mirrored;
    NSToolbar *mirroredToolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeHeaderToolbarRTL"]);
    NSRect first = NSZeroRect, last = NSZeroRect, space = NSZeroRect;
    NSView *mirroredFrame;
    NSString *mirroredDetail;

    [defaults removeVolatileDomainForName: @"QuirkProbeHeaderBarToolbar"];
    [defaults setVolatileDomain: [NSDictionary dictionaryWithObjectsAndKeys:
                                                 @"YES", @"GnomeThemeHeaderBarToolbar",
                                                 @"YES", @"NSForceRightToLeftWritingDirection", nil]
                        forName: @"QuirkProbeHeaderBarToolbar"];
    mirrored = [self windowWithFrame: NSMakeRect (40, 200, 700, 200) title: @"Probe Toolbar RTL"];
    [mirroredToolbar setDelegate: delegate];
    [mirrored setToolbar: mirroredToolbar];
    [mirrored orderFront: nil];
    [mirrored display];
    mirroredFrame = [[mirrored contentView] superview];
    enumerator = [[mirroredToolbar items] objectEnumerator];
    while ((item = [enumerator nextObject]) != nil)
      {
        NSView *backView = [item _backView];
        NSRect frame = [mirroredFrame convertRect: [backView bounds] fromView: backView];

        if ([[item itemIdentifier] isEqualToString: @"IconA"])
          first = frame;
        else if ([[item itemIdentifier] isEqualToString: @"IconC"])
          last = frame;
        else if ([[item itemIdentifier] isEqualToString: NSToolbarFlexibleSpaceItemIdentifier])
          space = frame;
      }
    [mirrored orderOut: nil];
    mirroredDetail = [NSString stringWithFormat: @"IconA %g-%g, flexible space %g-%g, IconC %g-%g in %g",
      NSMinX (first), NSMaxX (first), NSMinX (space), NSMaxX (space), NSMinX (last), NSMaxX (last),
      NSWidth ([mirroredFrame bounds])];
    if (NSMinX (first) > NSMaxX (space) && NSMaxX (last) < NSMinX (space)
      && NSMaxX (first) > NSWidth ([mirroredFrame bounds]) - 60)
      {
        [self pass: @"header-bar-toolbar-rtl" detail: mirroredDetail];
      }
    else
      {
        [self fail: @"header-bar-toolbar-rtl" detail: mirroredDetail];
      }
  }

  [searchList removeObject: @"QuirkProbeHeaderBarToolbar"];
  [defaults setSearchList: searchList];
  [defaults removeVolatileDomainForName: @"QuirkProbeHeaderBarToolbar"];

  detail = [NSString stringWithFormat: @"content %@ -> %@; toolbar %@ in %@; items %@; title ink x %ld-%ld in the gap; "
    @"a press in the gap goes to %@, on an icon to %@; labels %@",
    NSStringFromSize (before), NSStringFromSize (after), NSStringFromRect ([toolbarView frame]),
    NSStringFromRect (bounds), [positions componentsJoinedByString: @", "],
    (long)title.minX, (long)(title.minX + title.width), NSStringFromClass ([hitGap class]),
    NSStringFromClass ([hitIcon class]), labelsOk ? @"as expected" : @"wrong"];
  if (NSEqualSizes (before, after) && [toolbarView superview] == frameView
    && NSMinY ([toolbarView frame]) >= NSMaxY (bounds) - 46.5 && NSHeight ([toolbarView frame]) == 46
    && title.count > 0 && title.minX > NSMinX (gap) && title.minX + title.width < NSMaxX (gap)
    && hitGap == frameView && [hitIcon respondsToSelector: @selector(toolbarItem)] && labelsOk)
    {
      [self pass: @"header-bar-toolbar" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-toolbar" detail: detail];
    }
}

/* A selected segment stands out from the others, further from the window's
   background, in any palette (plugins-themes-Adwaita#7: in the dark one it
   was 2/255 darker than the others). Runs with the dark and high contrast
   header bar runs too. */
/* Drawing segments leaves nothing behind: on libs-gui 0.32.0 the stock
   -drawSegment:inFrame:withView: leaks its label's attributes, a paragraph
   style and a dictionary, per segment per draw, and the theme called it
   (#165). The segments' frames, which that method recorded, are still
   there for the stock tracking to hit-test: a click in "select any" or
   momentary mode lands on the segment under it. */
- (void) checkSegmentDrawLeak
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (40, 200, 300, 80) title: @"QuirkProbe Segment Leak"];
  NSSegmentedControl *control = AUTORELEASE ([[NSSegmentedControl alloc] initWithFrame: NSMakeRect (20, 20, 240, 34)]);
  NSSegmentedCell *cell;
  Class styleClass = [NSMutableParagraphStyle class];
  Class dictionaryClass = NSClassFromString (@"GSDictionary");
  int stylesBefore, dictionariesBefore, styles, dictionaries;
  NSPoint inSecond, inFirst;
  NSInteger i, picked, momentary;
  BOOL wasActive;
  NSString *detail;

  [control setSegmentCount: 2];
  [control setLabel: @"Day" forSegment: 0];
  [control setLabel: @"Week" forSegment: 1];
  [control setWidth: 110 forSegment: 0];
  [control setWidth: 110 forSegment: 1];
  [[window contentView] addSubview: control];
  [window orderFront: nil];
  for (i = 0; i < 10; i++)
    {
      CREATE_AUTORELEASE_POOL (pool);
      [control display];
      RELEASE (pool);
    }
  wasActive = GSDebugAllocationActive (YES);
  stylesBefore = GSDebugAllocationCount (styleClass);
  dictionariesBefore = dictionaryClass != Nil ? GSDebugAllocationCount (dictionaryClass) : 0;
  for (i = 0; i < 100; i++)
    {
      CREATE_AUTORELEASE_POOL (pool);
      [control display];
      RELEASE (pool);
    }
  styles = GSDebugAllocationCount (styleClass) - stylesBefore;
  dictionaries = dictionaryClass != Nil ? GSDebugAllocationCount (dictionaryClass) - dictionariesBefore : 0;
  GSDebugAllocationActive (wasActive);

  cell = [control cell];
  [cell setTrackingMode: NSSegmentSwitchTrackingSelectAny];
  [control display];
  inSecond = NSMakePoint (NSMinX ([control bounds]) + 165, NSMidY ([control bounds]));
  [cell stopTracking: inSecond at: inSecond inView: control mouseIsUp: YES];
  picked = [cell isSelectedForSegment: 1] ? 1 : ([cell isSelectedForSegment: 0] ? 0 : -1);
  /* Momentary too: the stock tracking picks the segment under the click,
     whose tag the action reads. */
  [cell setTrackingMode: NSSegmentSwitchTrackingMomentary];
  [cell setSelected: NO forSegment: 0];
  [cell setSelected: NO forSegment: 1];
  [control display];
  inFirst = NSMakePoint (NSMinX ([control bounds]) + 55, NSMidY ([control bounds]));
  [cell stopTracking: inFirst at: inFirst inView: control mouseIsUp: YES];
  momentary = [cell selectedSegment];
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"left after 100 draws of two segments: %d paragraph style(s), %d "
    @"dictionar(ies) (want under 10 each); a click at x 165 in \"select any\" mode picked segment %ld (want 1), "
    @"at x 55 in momentary mode %ld (want 0)",
    styles, dictionaries, (long)picked, (long)momentary];
  if (styles < 10 && dictionaries < 10 && picked == 1 && momentary == 0)
    {
      [self pass: @"segment-draw-leak" detail: detail];
    }
  else
    {
      [self fail: @"segment-draw-leak" detail: detail];
    }
}

- (void) checkSegmentedSelection
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (40, 200, 300, 80) title: @"QuirkProbe Segments"];
  NSSegmentedControl *control = AUTORELEASE ([[NSSegmentedControl alloc] initWithFrame: NSMakeRect (20, 20, 240, 34)]);
  NSBitmapImageRep *rep, *windowRep;
  NSUInteger fills[2], background;
  NSInteger i;
  NSString *detail;

  [control setSegmentCount: 3];
  for (i = 0; i < 3; i++)
    {
      [control setLabel: [NSString stringWithFormat: @"Item %ld", (long)i + 1] forSegment: i];
      [control setWidth: 80 forSegment: i];
    }
  [control setSelectedSegment: 1];
  [[window contentView] addSubview: control];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (control);
  windowRep = QuirkProbeRender ([window contentView]);
  /* Inside each segment, near its top edge, clear of the label. */
  for (i = 0; i < 2; i++)
    {
      fills[i] = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (40 + 80 * i, 4, 2, 2)).darkest;
    }
  background = QuirkProbeMeasureIn (windowRep, QuirkProbeIsAnyPixel, NSMakeRect (2, 2, 2, 2)).darkest;
  [self saveWindow: window named: @"segments"];
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"r+g+b: window %lu, unselected segment %lu, selected %lu",
    (unsigned long)background, (unsigned long)fills[0], (unsigned long)fills[1]];
  if (labs ((long)fills[1] - (long)fills[0]) >= 60
    && labs ((long)fills[1] - (long)background) > labs ((long)fills[0] - (long)background))
    {
      [self pass: @"segment-selected-visible" detail: detail];
    }
  else
    {
      [self fail: @"segment-selected-visible" detail: detail];
    }
}

/* Between two unselected segments, libadwaita's linked buttons overlap
   by 1px, and their translucent fills over each other read as a
   separator: one column, the fill taken 10-30 (of 255) further from the
   window (darker in the light palette, lighter in the dark). High
   contrast's is the outline, the foreground at 50%: further still. */
- (void) checkSegmentSeparator
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (40, 200, 300, 80) title: @"QuirkProbe Segment Separator"];
  NSSegmentedControl *control = AUTORELEASE ([[NSSegmentedControl alloc] initWithFrame: NSMakeRect (20, 20, 240, 34)]);
  NSBitmapImageRep *rep;
  NSUInteger fill[3], windowRGB[3];
  NSInteger i, x, columns = 0, step = 0;
  BOOL highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];
  NSString *detail;

  [control setSegmentCount: 3];
  for (i = 0; i < 3; i++)
    {
      [control setLabel: [NSString stringWithFormat: @"Item %ld", (long)i + 1] forSegment: i];
      [control setWidth: 80 forSegment: i];
    }
  [control setSelectedSegment: 0];
  [[window contentView] addSubview: control];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (control);
  QuirkProbePixelAt (QuirkProbeRender ([window contentView]), 2, 2, windowRGB);
  /* Near the top edge, clear of the labels: the third segment's fill,
     and the columns around the second and third segments' edge. */
  QuirkProbePixelAt (rep, 200, 6, fill);
  for (x = 150; x < 170; x++)
    {
      NSUInteger px[3];
      long d;

      QuirkProbePixelAt (rep, x, 6, px);
      d = (long)px[0] - (long)fill[0];
      if (labs (d) > 4)
        {
          columns++;
          /* Positive: away from the window. */
          step = ((long)fill[0] < (long)windowRGB[0]) ? -d : d;
        }
    }
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"fill %@, %ld column(s) apart at the edge, %ld further from the window",
    QuirkProbeHex (fill), (long)columns, (long)step];
  if (columns == 1 && step >= 10 && (highContrast || step <= 30))
    {
      [self pass: @"segment-separator" detail: detail];
    }
  else
    {
      [self fail: @"segment-separator" detail: detail];
    }
}

/* Boxes as libadwaita's: a separator box is GtkSeparator, a line from the
   window towards the text by 10 to 40 (high contrast: at least 40); an
   untitled line-border box is a card, filled lighter than the window with
   rounded corners; a titled box is a GtkFrame with the title at its left,
   not centred. */
- (void) checkBoxes
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (40, 200, 260, 220) title: @"QuirkProbe Boxes"];
  NSBox *separator = AUTORELEASE ([[NSBox alloc] initWithFrame: NSMakeRect (10, 200, 240, 1)]);
  NSBox *card = AUTORELEASE ([[NSBox alloc] initWithFrame: NSMakeRect (10, 120, 240, 60)]);
  NSBox *frame = AUTORELEASE ([[NSBox alloc] initWithFrame: NSMakeRect (10, 10, 240, 90)]);
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3], line[3], centre[3], corner[3];
  BOOL highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];
  BOOL dark;
  long step, lift, cornerStep;
  NSInteger x, y, titleX = -1;
  NSString *detail;

  [separator setBoxType: NSBoxSeparator];
  [card setTitlePosition: NSNoTitle];
  [card setBorderType: NSLineBorder];
  [card setContentViewMargins: NSZeroSize];
  [frame setTitle: @"Options"];
  [[window contentView] addSubview: separator];
  [[window contentView] addSubview: card];
  [[window contentView] addSubview: frame];
  [window orderFront: nil];
  [window display];
  QuirkProbePixelAt (QuirkProbeRender ([window contentView]), 2, 2, windowRGB);
  dark = (windowRGB[0] < 128);

  QuirkProbePixelAt (QuirkProbeRender (separator), 120, 0, line);
  /* Positive: towards the text colour. */
  step = dark ? (long)line[0] - (long)windowRGB[0] : (long)windowRGB[0] - (long)line[0];
  detail = [NSString stringWithFormat: @"window %@, line %@, %ld towards the text", QuirkProbeHex (windowRGB),
    QuirkProbeHex (line), step];
  if (step >= 10 && (highContrast ? YES : step <= 40))
    {
      [self pass: @"box-separator" detail: detail];
    }
  else
    {
      [self fail: @"box-separator" detail: detail];
    }

  rep = QuirkProbeRender (card);
  QuirkProbePixelAt (rep, 120, 30, centre);
  QuirkProbePixelAt (rep, 1, 1, corner);
  lift = ((long)centre[0] + (long)centre[1] + (long)centre[2])
    - ((long)windowRGB[0] + (long)windowRGB[1] + (long)windowRGB[2]);
  cornerStep = labs ((long)corner[0] - (long)windowRGB[0]);
  detail = [NSString stringWithFormat: @"window %@, centre %@ (%+ld), corner %@", QuirkProbeHex (windowRGB),
    QuirkProbeHex (centre), lift, QuirkProbeHex (corner)];
  if (lift >= 8 && cornerStep <= 6)
    {
      [self pass: @"box-card" detail: detail];
    }
  else
    {
      [self fail: @"box-card" detail: detail];
    }

  /* The title's first column of ink, below the frame's top edge and right
     of its corner. */
  rep = QuirkProbeRender (frame);
  for (x = 4; x < [rep pixelsWide] && titleX < 0; x++)
    {
      for (y = 6; y < 24; y++)
        {
          NSUInteger px[3];

          QuirkProbePixelAt (rep, x, y, px);
          if (labs ((long)(px[0] + px[1] + px[2]) - (long)(windowRGB[0] + windowRGB[1] + windowRGB[2])) > 240)
            {
              titleX = x;
              break;
            }
        }
    }
  QuirkProbePixelAt (rep, 1, 1, corner);
  cornerStep = labs ((long)corner[0] - (long)windowRGB[0]);
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"title ink from x %ld of %ld, corner %@", (long)titleX,
    (long)[rep pixelsWide], QuirkProbeHex (corner)];
  if (titleX >= 4 && titleX <= 20 && cornerStep <= 6)
    {
      [self pass: @"box-frame-title" detail: detail];
    }
  else
    {
      [self fail: @"box-frame-title" detail: detail];
    }

  /* The title is in the interface font, as a GtkFrame's label, not the
     small system font. */
  detail = [NSString stringWithFormat: @"title font %@ %g, system font %g",
    [[frame titleFont] fontName], [[frame titleFont] pointSize], [[NSFont systemFontOfSize: 0.0] pointSize]];
  if (fabs ([[frame titleFont] pointSize] - [[NSFont systemFontOfSize: 0.0] pointSize]) < 0.01)
    {
      [self pass: @"box-title-font" detail: detail];
    }
  else
    {
      [self fail: @"box-title-font" detail: detail];
    }
}

/* A destructive button: in a window, libadwaita's .destructive-action
   (destructive_bg_color, white text); in an alert, AdwAlertDialog's
   destructive response (destructive_color at 15% over the dialog, the
   text in it). Sampled at the fill's left edge and by the text's ink. */
- (NSString *) destructiveSampleOf: (NSButton *)button fill: (NSUInteger *)fill ink: (NSUInteger *)ink
{
  NSBitmapImageRep *rep = QuirkProbeRender (button);
  NSInteger x, y, best = -1;

  QuirkProbePixelAt (rep, 6, [rep pixelsHigh] / 2, fill);
  ink[0] = fill[0]; ink[1] = fill[1]; ink[2] = fill[2];
  for (y = 0; y < [rep pixelsHigh]; y++)
    {
      for (x = 12; x < [rep pixelsWide] - 12; x++)
        {
          NSUInteger px[3];
          NSInteger d;

          QuirkProbePixelAt (rep, x, y, px);
          d = labs ((long)px[0] - (long)fill[0]) + labs ((long)px[1] - (long)fill[1]) + labs ((long)px[2] - (long)fill[2]);
          if (d > best)
            {
              best = d;
              ink[0] = px[0]; ink[1] = px[1]; ink[2] = px[2];
            }
        }
    }
  return [NSString stringWithFormat: @"fill %@, text %@", QuirkProbeHex (fill), QuirkProbeHex (ink)];
}

/* With a libs-gui that has -[NSButton setHasDestructiveAction:]: the flag
   itself, on a window's button and through NSAlert to its panel's button.
   Skipped on one without it, where only the stand-in below can be checked. */
/* -abortModal only marks the run: an event lets it notice. */
- (void) endRealDestructiveAlert
{
  [NSApp abortModal];
  [NSApp postEvent: [NSEvent otherEventWithType: NSApplicationDefined
                                       location: NSZeroPoint
                                  modifierFlags: 0
                                      timestamp: 0
                                   windowNumber: 0
                                        context: nil
                                        subtype: 0
                                          data1: 0
                                          data2: 0]
           atStart: NO];
}

- (void) sampleRealDestructiveAlert: (NSTimer *)timer
{
  static BOOL sampled = NO;
  NSWindow *panel = [NSApp modalWindow];

  /* The timer repeats until the run has ended. */
  if (sampled)
    {
      [self endRealDestructiveAlert];
      return;
    }
  sampled = YES;
  {
  NSEnumerator *enumerator = [[[panel contentView] subviews] objectEnumerator];
  NSView *view;

  while ((view = [enumerator nextObject]) != nil)
    {
      if ([view isKindOfClass: [NSButton class]] && [[(NSButton *)view title] isEqualToString: @"Delete"])
        {
          NSUInteger fill[3], ink[3], windowRGB[3];
          NSString *detail;
          BOOL dark;

          [panel display];
          QuirkProbePixelAt (QuirkProbeRender ([panel contentView]), 2, 2, windowRGB);
          dark = (windowRGB[0] < 128);
          detail = [self destructiveSampleOf: (NSButton *)view fill: fill ink: ink];
          if ((dark ? (ink[0] > 0xf0 && labs ((long)ink[1] - 0x93) <= 12) : (labs ((long)ink[0] - 0xc3) <= 12 && ink[1] < 0x30))
            && fill[0] > fill[2] + 8 && fill[0] > fill[1] + 8)
            {
              [self pass: @"destructive-real-alert" detail: detail];
            }
          else
            {
              [self fail: @"destructive-real-alert" detail: detail];
            }
          [self endRealDestructiveAlert];
          return;
        }
    }
  [self fail: @"destructive-real-alert" detail: @"no Delete button in the running alert"];
  [self endRealDestructiveAlert];
  }
}

- (void) checkRealDestructiveFlag
{
  NSWindow *window;
  NSButton *button;
  NSAlert *alert;
  NSButton *delete;
  NSUInteger fill[3], ink[3], windowRGB[3];
  NSString *detail;
  BOOL dark;
  void (*setFlag)(id, SEL, BOOL);
  NSTimer *timer;

  if ([NSButton instancesRespondToSelector: @selector(setHasDestructiveAction:)] == NO)
    {
      [self skip: @"destructive-real-button" detail: @"this libs-gui has no -setHasDestructiveAction:"];
      [self skip: @"destructive-real-alert" detail: @"this libs-gui has no -setHasDestructiveAction:"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (60, 60, 220, 80) title: @"QuirkProbe Destructive flag"];
  button = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (20, 20, 140, 34)]);
  [button setBezelStyle: NSRoundedBezelStyle];
  [button setTitle: @"Delete"];
  setFlag = (void (*)(id, SEL, BOOL))[button methodForSelector: @selector(setHasDestructiveAction:)];
  setFlag (button, @selector(setHasDestructiveAction:), YES);
  [[window contentView] addSubview: button];
  [window orderFront: nil];
  [window display];
  QuirkProbePixelAt (QuirkProbeRender ([window contentView]), 2, 2, windowRGB);
  dark = (windowRGB[0] < 128);
  detail = [self destructiveSampleOf: button fill: fill ink: ink];
  [window orderOut: nil];
  if (labs ((long)fill[0] - (dark ? 0xc0 : 0xe0)) <= 6 && fill[1] < 0x30 && fill[2] < 0x40
    && ink[0] > 235 && ink[1] > 235 && ink[2] > 235)
    {
      [self pass: @"destructive-real-button" detail: detail];
    }
  else
    {
      [self fail: @"destructive-real-button" detail: detail];
    }

  alert = AUTORELEASE ([[NSAlert alloc] init]);
  [alert setMessageText: @"Delete “Report.md”?"];
  [alert setInformativeText: @"It will be moved to the trash."];
  delete = [alert addButtonWithTitle: @"Delete"];
  [alert addButtonWithTitle: @"Cancel"];
  setFlag (delete, @selector(setHasDestructiveAction:), YES);
  timer = [NSTimer timerWithTimeInterval: 0.3
                                  target: self
                                selector: @selector(sampleRealDestructiveAlert:)
                                userInfo: nil
                                 repeats: YES];
  [[NSRunLoop currentRunLoop] addTimer: timer forMode: NSModalPanelRunLoopMode];
  [alert runModal];
  [timer invalidate];
}

- (void) checkDestructiveButtons
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 220, 80) title: @"QuirkProbe Destructive"];
  NSButton *button = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (20, 20, 140, 34)]);
  QuirkProbeDestructiveCell *cell = AUTORELEASE ([[QuirkProbeDestructiveCell alloc] initTextCell: @"Delete"]);
  NSPanel *alert;
  NSButton *alertButton = nil;
  NSEnumerator *enumerator;
  NSView *view;
  NSUInteger fill[3], ink[3], windowRGB[3];
  NSString *detail;
  BOOL dark;

  [cell setBezelStyle: NSRoundedBezelStyle];
  [button setCell: cell];
  [[window contentView] addSubview: button];
  [window orderFront: nil];
  [window display];
  QuirkProbePixelAt (QuirkProbeRender ([window contentView]), 2, 2, windowRGB);
  dark = (windowRGB[0] < 128);
  detail = [self destructiveSampleOf: button fill: fill ink: ink];
  [window orderOut: nil];
  /* destructive_bg_color: #e01b24 (light) or #c01c28 (dark), white text. */
  if (labs ((long)fill[0] - (dark ? 0xc0 : 0xe0)) <= 6 && fill[1] < 0x30 && fill[2] < 0x40
    && ink[0] > 235 && ink[1] > 235 && ink[2] > 235)
    {
      [self pass: @"destructive-button" detail: detail];
    }
  else
    {
      [self fail: @"destructive-button" detail: detail];
    }

  /* The alert's first button made destructive, as NSAlert will when
     libs-gui copies the flag to its panel. */
  alert = NSGetAlertPanel (@"Delete “Report.md”?", @"It will be moved to the trash.", @"Delete", @"Cancel", nil);
  enumerator = [[[alert contentView] subviews] objectEnumerator];
  while ((view = [enumerator nextObject]) != nil)
    {
      if ([view isKindOfClass: [NSButton class]] && [[(NSButton *)view title] isEqualToString: @"Delete"])
        {
          alertButton = (NSButton *)view;
        }
    }
  if (alertButton == nil)
    {
      [self fail: @"destructive-alert-button" detail: @"no Delete button in the alert panel"];
      NSReleaseAlertPanel (alert);
      return;
    }
  {
    QuirkProbeDestructiveCell *alertCell = AUTORELEASE ([[QuirkProbeDestructiveCell alloc] initTextCell: @"Delete"]);

    [alertCell setBezelStyle: [[alertButton cell] bezelStyle]];
    [alertCell setKeyEquivalent: [alertButton keyEquivalent]];
    [alertCell setFont: [alertButton font]];
    [alertButton setCell: alertCell];
  }
  [alert orderFront: nil];
  [alert display];
  detail = [self destructiveSampleOf: alertButton fill: fill ink: ink];
  [alert orderOut: nil];
  NSReleaseAlertPanel (alert);
  /* destructive_color #c30000 (light) or #ff938c (dark) for the text, at
     15% over the dialog for the fill: a red tint, not the accent blue. */
  if ((dark ? (ink[0] > 0xf0 && labs ((long)ink[1] - 0x93) <= 12) : (labs ((long)ink[0] - 0xc3) <= 12 && ink[1] < 0x30))
    && fill[0] > fill[2] + 8 && fill[0] > fill[1] + 8)
    {
      [self pass: @"destructive-alert-button" detail: detail];
    }
  else
    {
      [self fail: @"destructive-alert-button" detail: detail];
    }
}

/* The theme's GSFontHinting: hinted metrics (high nibble 2) at scale 1,
   whole-pixel advances; metrics hinting off (1) when GSScaleFactor isn't
   1, as libs-back's own default, since hinted advances at a scale run
   glyphs together ("mustalign" at 2x). */
- (void) checkHiDPIFontHinting
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  float scale = [defaults floatForKey: @"GSScaleFactor"];
  NSInteger hinting = [defaults integerForKey: @"GSFontHinting"];
  BOOL scaled = (scale != 0.0f && scale != 1.0f);
  NSInteger want = scaled ? 1 : 2;
  NSString *detail = [NSString stringWithFormat: @"GSScaleFactor %g: GSFontHinting %ld, metrics nibble %ld (want %ld)",
    scale, (long)hinting, (long)(hinting >> 4), (long)want];

  if ((hinting >> 4) == want)
    {
      [self pass: @"hidpi-font-hinting" detail: detail];
    }
  else
    {
      [self fail: @"hidpi-font-hinting" detail: detail];
    }
}

/* What a pixel shows on an X window, which ignores alpha: the colour times
   its alpha, black under what's transparent. */
static float
QuirkProbeShownRed (NSColor *color)
{
  NSColor *rgb = [color colorUsingColorSpaceName: NSCalibratedRGBColorSpace];

  return [rgb redComponent] * [rgb alphaComponent];
}

/* A window's edge at a scale: no pixel beside the border or round the
   content is darker than the border and the background. At 1.5 the content
   area's edge falls inside a pixel, and it used to show a dark line. Needs the
   theme's own border (-GSX11HandlesWindowDecorations NO). */
- (void) checkWindowEdgeAtScale
{
  NSWindow *window = AUTORELEASE ([[NSWindow alloc] initWithContentRect: NSMakeRect (60, 200, 300, 160)
                                                              styleMask: NSTitledWindowMask
                                                                backing: NSBackingStoreBuffered
                                                                  defer: NO]);
  NSView *frameView;
  NSBitmapImageRep *rep;
  NSInteger wide, high, x, y;
  float darkest = 1.0f;
  float limit;
  NSString *where = @"none";
  NSString *detail;

  [window orderFront: nil];
  [window display];
  /* Each redraw clears and fills the edge again, as in a running app. */
  [window display];
  frameView = [[window contentView] superview];
  if (NSMinX ([[window contentView] frame]) <= 0.0)
    {
      [self skip: @"window-edge-at-scale" detail: @"no theme border on this run"];
      [window orderOut: nil];
      return;
    }
  [frameView lockFocus];
  rep = AUTORELEASE ([[NSBitmapImageRep alloc] initWithFocusedViewRect: [frameView bounds]]);
  [frameView unlockFocus];
  wide = [rep pixelsWide];
  high = [rep pixelsHigh];
  /* The outermost pixels are the border, GNOME's lightest edge and the limit. */
  limit = QuirkProbeShownRed ([rep colorAtX: 0 y: high / 2]) - 0.03f;
  /* The read itself can run half a pixel past the window: not the outermost
     pixels. */
  for (x = 1; x < wide - 1; x++)
    {
      float shown = QuirkProbeShownRed ([rep colorAtX: x y: high - 4]);

      if (shown < darkest)
        {
          darkest = shown;
          where = [NSString stringWithFormat: @"x %ld of %ld", (long)x, (long)wide];
        }
    }
  for (y = 1; y < high - 1; y++)
    {
      float shown = QuirkProbeShownRed ([rep colorAtX: wide - 6 y: y]);

      if (shown < darkest)
        {
          darkest = shown;
          where = [NSString stringWithFormat: @"y %ld of %ld", (long)y, (long)high];
        }
    }
  detail = [NSString stringWithFormat: @"GSScaleFactor %g: darkest %.3f at %@, border %.3f",
    [[NSUserDefaults standardUserDefaults] floatForKey: @"GSScaleFactor"],
    darkest, where, limit + 0.03f];
  [window orderOut: nil];
  if (darkest >= limit)
    {
      [self pass: @"window-edge-at-scale" detail: detail];
    }
  else
    {
      [self fail: @"window-edge-at-scale" detail: detail];
    }
}

/* The theme's own images (Resources/ThemeImages) carry a 2x
   representation, so at GSScaleFactor 2 they're drawn from 32px, not
   scaled up from 16px: each has a bitmap with twice its point width. The
   cursors are left out: libs-back takes a cursor's hot spot in pixels. */
- (void) checkThemeImages2x
{
  NSArray *names = [NSArray arrayWithObjects: @"common_Home", @"common_Mount", @"common_Unmount",
    @"GnomeThemeStarred-symbolic", @"GnomeThemeNonStarred-symbolic", @"NSAscendingSortIndicator",
    @"NSDescendingSortIndicator", @"GnomeThemeBranch-symbolic", @"mail-attachment-symbolic",
    @"sidebar-show-symbolic", nil];
  NSMutableArray *missing = [NSMutableArray array];
  NSEnumerator *enumerator = [names objectEnumerator];
  NSString *name;

  while ((name = [enumerator nextObject]) != nil)
    {
      NSImage *image = [NSImage imageNamed: name];
      NSEnumerator *reps = [[image representations] objectEnumerator];
      NSImageRep *rep;
      BOOL has2x = NO;

      while ((rep = [reps nextObject]) != nil)
        {
          if ([rep pixelsWide] >= 2 * [image size].width && [image size].width > 0)
            {
              has2x = YES;
            }
        }
      if (has2x == NO)
        {
          [missing addObject: image == nil ? [name stringByAppendingString: @" (none)"] : name];
        }
    }
  if ([missing count] == 0)
    {
      [self pass: @"theme-images-2x" detail: [NSString stringWithFormat: @"%lu images with a 2x representation",
        (unsigned long)[names count]]];
    }
  else
    {
      [self fail: @"theme-images-2x" detail: [NSString stringWithFormat: @"1x only: %@",
        [missing componentsJoinedByString: @", "]]];
    }
}

/* A dimmed label is libadwaita's --dim-opacity over the window: 55%, or
   90% in high contrast. */
- (void) checkDimLabelOpacity
{
  BOOL highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];
  NSColor *window = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSColor *text = [[NSColor controlTextColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSColor *dim = [[NSColor secondaryLabelColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  CGFloat span = [text redComponent] - [window redComponent];
  CGFloat fraction = (span != 0.0) ? ([dim redComponent] - [window redComponent]) / span : 0.0;
  CGFloat want = highContrast ? 0.9 : 0.55;
  NSString *detail = [NSString stringWithFormat: @"secondaryLabelColor %.0f%% from the window to the text (want %.0f%%)",
    fraction * 100.0, want * 100.0];

  if (fabs (fraction - want) <= 0.02)
    {
      [self pass: @"dim-label-opacity" detail: detail];
    }
  else
    {
      [self fail: @"dim-label-opacity" detail: detail];
    }
}

/* Column headers as libadwaita's: the foreground at 40% over the list (60%
   in high contrast), and
   no sorted state, so a highlighted column's title is as dim as another's. */
- (void) checkColumnHeaderColours
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 140) title: @"Probe Header Colours"];
  NSScrollView *scroll = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 300, 120)]);
  NSTableView *table = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 300, 120)]);
  NSTableColumn *name = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"name"]);
  NSTableColumn *size = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"size"]);
  NSBitmapImageRep *rep;
  NSUInteger fill[3], px[3];
  long sortedInk = 0, plainInk = 0, want, background;
  NSInteger x, y;
  NSString *detail;
  BOOL dark, highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];

  [[name headerCell] setStringValue: @"Name"];
  [[size headerCell] setStringValue: @"Size"];
  [name setWidth: 150];
  [size setWidth: 150];
  [table addTableColumn: name];
  [table addTableColumn: size];
  [scroll setHasVerticalScroller: YES];
  [scroll setDocumentView: table];
  [[window contentView] addSubview: scroll];
  [table setHighlightedTableColumn: name];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender ([table headerView]);
  QuirkProbePixelAt (rep, 120, [rep pixelsHigh] / 2, fill);
  background = (long)fill[0];
  dark = (background < 128);
  /* The strongest ink in each column's title. */
  for (y = 0; y < [rep pixelsHigh]; y++)
    {
      for (x = 0; x < 100; x++)
        {
          long a, b;

          QuirkProbePixelAt (rep, x, y, px);
          a = labs ((long)px[0] - background);
          QuirkProbePixelAt (rep, x + 150, y, px);
          b = labs ((long)px[0] - background);
          sortedInk = MAX (sortedInk, a);
          plainInk = MAX (plainInk, b);
        }
    }
  [window orderOut: nil];
  /* #adadaf on #ffffff; #777779 on #1d1d20; at 60% in high contrast. */
  want = dark ? (highContrast ? 136 : 0x77 - 0x1d) : (highContrast ? 123 : 0xff - 0xad);
  detail = [NSString stringWithFormat: @"on %@: sorted title %ld from the fill, another %ld, want %ld",
    QuirkProbeHex (fill), sortedInk, plainInk, want];
  if (labs (sortedInk - plainInk) <= 6 && labs (plainInk - want) <= 8)
    {
      [self pass: @"column-header-colours" detail: detail];
    }
  else
    {
      [self fail: @"column-header-colours" detail: detail];
    }
}

static NSImage *QuirkProbeRedImage(NSString *name);

/* How far a segment's label stands out from its fill (r+g+b), whichever
   way the palette goes, and the fill near its top edge. */
static long
QuirkProbeSegmentContrast(NSBitmapImageRep *rep, NSInteger segment, NSUInteger *fill)
{
  QuirkProbeInk ink = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (80 * segment + 12, 9, 56, 16));

  *fill = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (80 * segment + 40, 4, 2, 2)).darkest;
  return MAX ((long)*fill - (long)ink.darkest, (long)ink.lightest - (long)*fill);
}

/* A disabled segmented control, or segment, at libadwaita's insensitive
   half opacity: the fill halfway to the window, the label dimmed, the
   selected segment still told apart (ScreenshotTool's tool switcher with
   no image open, which stayed at full strength). */
- (void) checkSegmentedDisabled
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (40, 200, 300, 80) title: @"QuirkProbe Disabled Segments"];
  NSSegmentedControl *control = AUTORELEASE ([[NSSegmentedControl alloc] initWithFrame: NSMakeRect (20, 20, 240, 34)]);
  NSBitmapImageRep *rep, *windowRep;
  NSUInteger fill[3][2], background;
  long contrast[3][2];
  NSInteger i, pass;
  NSString *detail;
  BOOL ok;

  [control setSegmentCount: 3];
  for (i = 0; i < 3; i++)
    {
      [control setLabel: [NSString stringWithFormat: @"Item %ld", (long)i + 1] forSegment: i];
      [control setWidth: 80 forSegment: i];
    }
  [control setSelectedSegment: 1];
  [[window contentView] addSubview: control];
  [window orderFront: nil];
  windowRep = QuirkProbeRender ([window contentView]);
  background = QuirkProbeMeasureIn (windowRep, QuirkProbeIsAnyPixel, NSMakeRect (2, 2, 2, 2)).darkest;
  /* Enabled; then segment 0 alone disabled; then the whole control, as
     ScreenshotTool does it. */
  for (pass = 0; pass < 3; pass++)
    {
      if (pass == 1)
        {
          [control setEnabled: NO forSegment: 0];
        }
      else if (pass == 2)
        {
          [control setEnabled: NO];
          for (i = 0; i < 3; i++)
            {
              [control setEnabled: NO forSegment: i];
            }
        }
      [window display];
      rep = QuirkProbeRender (control);
      for (i = 0; i < 2; i++)
        {
          contrast[pass][i] = QuirkProbeSegmentContrast (rep, i, &fill[pass][i]);
        }
    }
  [window orderOut: nil];

  /* Dimmed: the label at most two thirds as far from its fill (the
     theme's disabled text colour; libadwaita's half opacity gives half),
     and the fill at
     least a third closer to the window (both segments, the selected one
     too); the selected one still apart from the others. */
#define QUIRK_PROBE_CLOSER(now, was) (labs ((long)(now) - (long)background) * 3 <= labs ((long)(was) - (long)background) * 2 + 3)
  ok = contrast[1][0] * 3 <= contrast[0][0] * 2 && contrast[1][1] * 10 > contrast[0][1] * 8
    && QUIRK_PROBE_CLOSER (fill[1][0], fill[0][0])
    && contrast[2][0] * 3 <= contrast[0][0] * 2 && contrast[2][1] * 3 <= contrast[0][1] * 2
    && QUIRK_PROBE_CLOSER (fill[2][0], fill[0][0]) && QUIRK_PROBE_CLOSER (fill[2][1], fill[0][1])
    && fill[2][0] != fill[2][1];
#undef QUIRK_PROBE_CLOSER
  detail = [NSString stringWithFormat: @"r+g+b window %lu; label contrast / fill of segment 1, selected segment 2: "
    @"enabled %ld/%lu, %ld/%lu; segment 1 disabled %ld/%lu, %ld/%lu; control disabled %ld/%lu, %ld/%lu",
    (unsigned long)background,
    contrast[0][0], (unsigned long)fill[0][0], contrast[0][1], (unsigned long)fill[0][1],
    contrast[1][0], (unsigned long)fill[1][0], contrast[1][1], (unsigned long)fill[1][1],
    contrast[2][0], (unsigned long)fill[2][0], contrast[2][1], (unsigned long)fill[2][1]];
  if (ok)
    {
      [self pass: @"segment-disabled" detail: detail];
    }
  else
    {
      [self fail: @"segment-disabled" detail: detail];
    }
}

/* The same in the header bar, as ScreenshotTool's tool switcher: a
   toolbar item's view with symbolic images and no labels, disabled with
   its segments, after the toolbar validates its items. The images' colour
   moves at least a third of the way to the fill. */
- (void) checkHeaderBarSegmentedDisabled
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableArray *searchList;
  QuirkProbeSegmentToolbarDelegate *delegate;
  NSWindow *window;
  NSToolbar *toolbar;
  NSSegmentedControl *control = AUTORELEASE ([[NSSegmentedControl alloc] initWithFrame: NSMakeRect (0, 0, 120, 34)]);
  NSBitmapImageRep *rep;
  long contrast[2][2];
  NSUInteger fill[2][2];
  NSInteger i, pass;
  NSString *detail;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar-segment-disabled" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }
  [defaults setVolatileDomain: [NSDictionary dictionaryWithObject: @"YES" forKey: @"GnomeThemeHeaderBarToolbar"]
                      forName: @"QuirkProbeHeaderBarSegments"];
  searchList = AUTORELEASE ([[defaults searchList] mutableCopy]);
  [searchList insertObject: @"QuirkProbeHeaderBarSegments" atIndex: 0];
  [defaults setSearchList: searchList];

  [control setSegmentCount: 3];
  [[control cell] setTrackingMode: NSSegmentSwitchTrackingSelectOne];
  for (i = 0; i < 3; i++)
    {
      [control setWidth: 40 forSegment: i];
      [control setLabel: @"" forSegment: i];
      [control setImage: QuirkProbeRedImage ([NSString stringWithFormat: @"quirk-probe-tool-%ld-symbolic", (long)i])
             forSegment: i];
    }
  [control setSelectedSegment: 1];
  delegate = AUTORELEASE ([QuirkProbeSegmentToolbarDelegate new]);
  delegate->control = control;
  window = [self windowWithFrame: NSMakeRect (40, 200, 500, 200) title: @"Probe Segments Bar"];
  toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeHeaderSegments"]);
  [toolbar setDelegate: delegate];
  [window setToolbar: toolbar];
  [window orderFront: nil];
  for (pass = 0; pass < 2; pass++)
    {
      if (pass == 1)
        {
          [control setEnabled: NO];
          for (i = 0; i < 3; i++)
            {
              [control setEnabled: NO forSegment: i];
            }
        }
      [toolbar validateVisibleItems];
      [window display];
      rep = QuirkProbeRender (control);
      for (i = 0; i < 2; i++)
        {
          NSUInteger centre = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (40 * i + 19, 16, 2, 2)).darkest;

          fill[pass][i] = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (40 * i + 4, 4, 2, 2)).darkest;
          contrast[pass][i] = labs ((long)centre - (long)fill[pass][i]);
        }
    }
  [window orderOut: nil];

  /* With an item that has a view (the segmented control), the last item
     stays in the bar while there's room, at its end, and nothing goes into
     the » menu (alpha12 put ScreenshotTool's Copy there at any width). */
  {
    NSMutableArray *failures = [NSMutableArray array];
    CGFloat widths[3] = { 400.0, 800.0, 1100.0 };
    int w;

    for (w = 0; w < 3; w++)
      {
        NSWindow *sized = [self windowWithFrame: NSMakeRect (40, 200, widths[w], 200) title: @"Probe Last Item"];
        NSString *identifier = [NSString stringWithFormat: @"QuirkProbeHeaderLastItem%d", w];
        NSToolbar *sizedToolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: identifier]);
        NSView *toolbarView, *copyView = nil, *subview;
        NSEnumerator *enumerator;
        NSToolbarItem *item;
        NSRect copyFrame = NSZeroRect;
        BOOL overflow = NO;

        [sizedToolbar setDelegate: delegate];
        [sized setToolbar: sizedToolbar];
        [sized orderFront: nil];
        [sized display];
        toolbarView = [sizedToolbar _toolbarView];
        enumerator = [[sizedToolbar items] objectEnumerator];
        while ((item = [enumerator nextObject]) != nil)
          {
            if ([[item itemIdentifier] isEqualToString: @"Copy"])
              {
                copyView = [item _backView];
                copyFrame = [toolbarView convertRect: [copyView bounds] fromView: copyView];
              }
          }
        enumerator = [[toolbarView subviews] objectEnumerator];
        while ((subview = [enumerator nextObject]) != nil)
          {
            overflow = overflow || ([subview isKindOfClass: [NSButton class]] && [subview superview] == toolbarView);
          }
        if (copyView == nil || overflow || NSMaxX (copyFrame) > NSWidth ([toolbarView frame]) + 0.5
            || NSMaxX (copyFrame) < NSWidth ([toolbarView frame]) - 1.5)
          {
            [failures addObject: [NSString stringWithFormat: @"%g: Copy %g-%g in %g%@", widths[w],
              NSMinX (copyFrame), NSMaxX (copyFrame), NSWidth ([toolbarView frame]), overflow ? @", » shown" : @""]];
          }
        [sized orderOut: nil];
      }
    if ([failures count] == 0)
      {
        [self pass: @"header-bar-toolbar-last-item" detail: @"at 400, 800 and 1100pt the last item is at the toolbar's end, no »"];
      }
    else
      {
        [self fail: @"header-bar-toolbar-last-item" detail: [failures componentsJoinedByString: @"; "]];
      }
  }
  [defaults removeVolatileDomainForName: @"QuirkProbeHeaderBarSegments"];
  [searchList removeObject: @"QuirkProbeHeaderBarSegments"];
  [defaults setSearchList: searchList];

  detail = [NSString stringWithFormat: @"image contrast / fill (r+g+b), segment 1 and selected segment 2: "
    @"enabled %ld/%lu, %ld/%lu; disabled %ld/%lu, %ld/%lu (control enabled %d)",
    contrast[0][0], (unsigned long)fill[0][0], contrast[0][1], (unsigned long)fill[0][1],
    contrast[1][0], (unsigned long)fill[1][0], contrast[1][1], (unsigned long)fill[1][1], (int)[control isEnabled]];
  if (contrast[0][0] > 60 && contrast[1][0] * 3 <= contrast[0][0] * 2 && contrast[1][1] * 3 <= contrast[0][1] * 2
    && fill[1][0] != fill[1][1])
    {
      [self pass: @"header-bar-segment-disabled" detail: detail];
    }
  else
    {
      [self fail: @"header-bar-segment-disabled" detail: detail];
    }
}

- (void) checkLabel: (NSView *)label ident: (NSString *)ident lineHeight: (NSInteger)lineHeight
{
  QuirkProbeInk ink = QuirkProbeTextInk (label);
  NSString *detail = [NSString stringWithFormat: @"text ink %ldpt high, one line %ldpt",
    (long)ink.height, (long)lineHeight];

  if (lineHeight > 0 && ink.height * 2 >= lineHeight * 3)
    {
      [self pass: ident detail: detail];
    }
  else
    {
      [self fail: ident detail: [detail stringByAppendingString: @" (one line only)"]];
    }
}

- (NSInteger) lineHeight
{
  return QuirkProbeTextInk ([[_controlsWindow contentView] viewWithTag: 1]).height;
}

- (void) checkLabels
{
  NSInteger lineHeight = [self lineHeight];
  NSEnumerator *enumerator;
  NSTextField *label;

  [self checkLabel: _wrappingLabel ident: @"label-wraps" lineHeight: lineHeight];
  [self checkLabel: _newlineLabel ident: @"label-newline" lineHeight: lineHeight];

  enumerator = [[NSArray arrayWithObjects: _pathLabel, _truncatedPathLabel, nil] objectEnumerator];
  while ((label = [enumerator nextObject]) != nil)
    {
      QuirkProbeInk ink = QuirkProbeTextInk (label);
      NSString *ident = (label == _pathLabel) ? @"long-path-label" : @"long-path-label-truncated";
      NSString *detail = [NSString stringWithFormat: @"text ink %ldpt wide in a %gpt label",
        (long)ink.width, NSWidth ([label frame])];

      if (ink.width * 2 >= NSWidth ([label frame]))
        {
          [self pass: ident detail: detail];
        }
      else
        {
          [self fail: ident detail: [detail stringByAppendingString: @" (drew little or nothing)"]];
        }
    }
}

- (void) checkToolbar
{
  NSView *frameView = [[_toolbarWindow contentView] superview];
  QuirkProbeInk magenta = QuirkProbeMeasure (QuirkProbeRender (frameView), QuirkProbeIsMagenta);
  NSString *detail;

  /* Only the image-only item can draw magenta: the view item's image is lost
     (checked below). */
  detail = [NSString stringWithFormat: @"%lu image pixels drawn", (unsigned long)magenta.count];
  if (magenta.count >= 100)
    {
      [self pass: @"toolbar-image-item-draws" detail: detail];
    }
  else
    {
      [self fail: @"toolbar-image-item-draws" detail: detail];
    }

  if ([_toolbarViewButton image] == nil)
    {
      [self known: @"toolbar-view-item-image"
             detail: @"libs-gui: -[NSToolbarItem _layout] sets the view's image to nil "
                     @"(Docs/upstream-issues/1-libs-gui-toolbar-view-item-image.md)"];
    }
  else
    {
      [self pass: @"toolbar-view-item-image"
            detail: @"the view kept its image: fixed upstream? Update IMPROVEMENTS.md"];
    }
}

/* Pixels on the boundary lines between rows 0-1, 1-2 and 2-3 that are
   darker than the white row background, in the right half of the table
   (clear of the rows' text and its descenders). */
- (NSUInteger) gridPixelsInTable: (NSTableView *)tableView
{
  NSBitmapImageRep *rep = QuirkProbeRender (tableView);
  NSUInteger count = 0;
  NSInteger row;

  for (row = 0; row < 3; row++)
    {
      NSInteger y = (NSInteger)NSMaxY ([tableView rectOfRow: row]) - 1;

      count += QuirkProbeMeasureIn (rep, QuirkProbeIsNotWhite,
                                    NSMakeRect ([rep pixelsWide] / 2, y, [rep pixelsWide] / 2, 1)).count;
    }
  return count;
}

- (void) checkTables
{
  NSUInteger defaultGrid = [self gridPixelsInTable: _defaultGridTable];
  NSUInteger explicitGrid = [self gridPixelsInTable: _explicitGridTable];
  NSInteger width = (NSInteger)NSWidth ([_defaultGridTable bounds]);
  NSScrollView *scrollView = [_defaultGridTable enclosingScrollView];
  NSBitmapImageRep *scrollRep = QuirkProbeRender (scrollView);
  NSInteger scrollWidth = [scrollRep pixelsWide];
  NSInteger scrollHeight = [scrollRep pixelsHigh];
  NSUInteger framePixels = 0;
  NSTableHeaderView *headerView = [_defaultGridTable headerView];
  QuirkProbeInk headerInk = QuirkProbeMeasure (QuirkProbeRender (headerView), QuirkProbeIsNotWhite);
  QuirkProbeInk rowInk = QuirkProbeMeasure (QuirkProbeRender (_defaultGridTable), QuirkProbeIsNotWhite);
  NSString *detail;

  detail = [NSString stringWithFormat: @"%lu grid pixels on 3 half-row boundaries",
    (unsigned long)defaultGrid];
  if (defaultGrid == 0)
    {
      [self pass: @"table-grid-default" detail: detail];
    }
  else
    {
      [self fail: @"table-grid-default"
          detail: [detail stringByAppendingString: @" (GNUstep's default grid should draw none)"]];
    }

  detail = [NSString stringWithFormat: @"%lu grid pixels on 3 half-row boundaries of %ldpt",
    (unsigned long)explicitGrid, (long)width / 2];
  if (explicitGrid >= (NSUInteger)width * 3 / 4)
    {
      [self pass: @"table-grid-explicit" detail: detail];
    }
  else
    {
      [self fail: @"table-grid-explicit"
          detail: [detail stringByAppendingString: @" (asked-for grid lines missing)"]];
    }

  /* The scroll view's outermost ring of pixels. */
  framePixels += QuirkProbeMeasureIn (scrollRep, QuirkProbeIsNotWhite, NSMakeRect (0, 0, scrollWidth, 1)).count;
  framePixels += QuirkProbeMeasureIn (scrollRep, QuirkProbeIsNotWhite, NSMakeRect (0, scrollHeight - 1, scrollWidth, 1)).count;
  framePixels += QuirkProbeMeasureIn (scrollRep, QuirkProbeIsNotWhite, NSMakeRect (0, 0, 1, scrollHeight)).count;
  framePixels += QuirkProbeMeasureIn (scrollRep, QuirkProbeIsNotWhite, NSMakeRect (scrollWidth - 1, 0, 1, scrollHeight)).count;
  detail = [NSString stringWithFormat: @"%lu frame pixels around a bezel-bordered table", (unsigned long)framePixels];
  if (framePixels == 0)
    {
      [self pass: @"table-no-frame" detail: detail];
    }
  else
    {
      [self fail: @"table-no-frame" detail: detail];
    }

  detail = [NSString stringWithFormat: @"header text starts at %ldpt, rows at %ldpt; darkest header %lu, rows %lu",
    (long)headerInk.minX, (long)rowInk.minX,
    (unsigned long)headerInk.darkest, (unsigned long)rowInk.darkest];
  if (QuirkProbeUsesDarkPalette ())
    {
      detail = [detail stringByAppendingFormat: @"; dark: lightest header %lu, rows %lu",
        (unsigned long)headerInk.lightest, (unsigned long)rowInk.lightest];
    }
  if (headerInk.count > 0 && rowInk.count > 0
    && ABS (headerInk.minX - rowInk.minX) <= 2
    && (QuirkProbeUsesDarkPalette ()
        ? headerInk.lightest + 120 <= rowInk.lightest
        : headerInk.darkest >= rowInk.darkest + 120))
    {
      [self pass: @"table-header" detail: detail];
    }
  else
    {
      [self fail: @"table-header"
          detail: [detail stringByAppendingString: @" (want left-aligned with the rows, and dimmer)"]];
    }
}

/* GNOME apps have no menu named after the app; an empty one (this probe's:
   its only menu is File) should be gone. */
- (void) checkMenuBar
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSString *first = ([mainMenu numberOfItems] > 0) ? [[mainMenu itemAtIndex: 0] title] : @"";
  NSString *detail = [NSString stringWithFormat: @"first menu bar item \"%@\"", first];

  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle)
    {
      [self skip: @"menubar-no-empty-app-item" detail: @"needs -NSMenuInterfaceStyle NSWindows95InterfaceStyle"];
    }
  else if ([first isEqualToString: [[NSProcessInfo processInfo] processName]])
    {
      [self fail: @"menubar-no-empty-app-item" detail: [detail stringByAppendingString: @" (empty app menu shown)"]];
    }
  else
    {
      [self pass: @"menubar-no-empty-app-item" detail: detail];
    }
}

/* No dark line across the menu bar and toolbar (GSTheme's fallback toolbar
   border is dark grey). */
- (void) checkToolbarEdges
{
  NSView *frameView = [[_toolbarWindow contentView] superview];
  NSView *toolbarView = QuirkProbeFindViewOfClass (frameView, NSClassFromString (@"GSToolbarView"));
  NSBitmapImageRep *rep = QuirkProbeRender (frameView);
  NSInteger bottom = 120;
  QuirkProbeInk dark;
  NSString *detail;

  if (toolbarView != nil)
    {
      NSRect frame = [toolbarView convertRect: [toolbarView bounds] toView: frameView];

      bottom = (NSInteger)([frameView isFlipped] ? NSMaxY (frame) : NSHeight ([frameView bounds]) - NSMinY (frame)) + 2;
    }
  /* A column clear of the toolbar items, from the top to just below the
     toolbar. */
  dark = QuirkProbeMeasureIn (rep, QuirkProbeIsTextInk,
                              NSMakeRect ([rep pixelsWide] - 5, 0, 1, bottom));
  detail = [NSString stringWithFormat: @"%lu dark pixels in the top %ldpt of the right edge",
    (unsigned long)dark.count, (long)bottom];
  if (dark.count == 0)
    {
      [self pass: @"toolbar-edges-light" detail: detail];
    }
  else
    {
      [self fail: @"toolbar-edges-light" detail: detail];
    }
}

/* A control for toolbar-edges-light in every style (overnight #653,
   15833): toolbar-edges-light counts "dark" pixels, which a dark window
   is all of. This doesn't change it. It asks whether a detector that
   measures from the column's own background could catch GSTheme's
   fallback border (its -toolbarBorderColor with no theme colour:
   darkGrayColor) without also catching what the theme draws itself:
   the largest distance of the theme's own column from its background
   against the fallback's. Pass: they are at least 30 apart, or, where a
   distance can't tell them apart (high-contrast dark, whose own 1px
   outline is further from the background than darkGray), no pixel of
   the column is darkGray's colour (within 12 on each channel) and the
   theme's toolbarBorderColor isn't either: a colour match then serves. */
- (void) checkToolbarEdgeFallbackControl
{
  NSView *frameView = [[_toolbarWindow contentView] superview];
  NSView *toolbarView = QuirkProbeFindViewOfClass (frameView, NSClassFromString (@"GSToolbarView"));
  NSBitmapImageRep *rep = QuirkProbeRender (frameView);
  NSInteger bottom = 120, x = [rep pixelsWide] - 5, y, n;
  NSUInteger counts[766];
  NSUInteger rgb[3], bg[3] = {0, 0, 0};
  NSInteger mode = 0, ownMax = 0, fallbackDistance, paletteDistance;
  NSInteger fallbackMatches = 0;
  BOOL paletteIsFallback = NO;
  NSColor *fallback = [[NSColor darkGrayColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSColor *palette = [[[GSTheme theme] toolbarBorderColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSString *detail;

  if (toolbarView != nil)
    {
      NSRect frame = [toolbarView convertRect: [toolbarView bounds] toView: frameView];

      bottom = (NSInteger)([frameView isFlipped] ? NSMaxY (frame) : NSHeight ([frameView bounds]) - NSMinY (frame)) + 2;
    }
  n = MIN (bottom, [rep pixelsHigh]);
  memset (counts, 0, sizeof (counts));
  for (y = 0; y < n; y++)
    {
      QuirkProbePixelAt (rep, x, y, rgb);
      counts[rgb[0] + rgb[1] + rgb[2]]++;
    }
  for (y = 0; y < 766; y++)
    if (counts[y] > counts[mode])
      mode = y;
  for (y = 0; y < n; y++)
    {
      QuirkProbePixelAt (rep, x, y, rgb);
      if ((NSInteger)(rgb[0] + rgb[1] + rgb[2]) == mode && bg[0] + bg[1] + bg[2] == 0)
        {
          bg[0] = rgb[0]; bg[1] = rgb[1]; bg[2] = rgb[2];
        }
    }
  /* Distances as channel sums of differences, from the modal colour. */
  for (y = 0; y < n; y++)
    {
      NSInteger d;

      QuirkProbePixelAt (rep, x, y, rgb);
      d = labs ((long)rgb[0] - (long)bg[0]) + labs ((long)rgb[1] - (long)bg[1]) + labs ((long)rgb[2] - (long)bg[2]);
      ownMax = MAX (ownMax, d);
      if (labs ((long)rgb[0] - lround ([fallback redComponent] * 255)) <= 12
          && labs ((long)rgb[1] - lround ([fallback greenComponent] * 255)) <= 12
          && labs ((long)rgb[2] - lround ([fallback blueComponent] * 255)) <= 12)
        {
          fallbackMatches++;
        }
    }
  if (palette != nil)
    {
      paletteIsFallback = fabs ([palette redComponent] - [fallback redComponent]) * 255 <= 12
        && fabs ([palette greenComponent] - [fallback greenComponent]) * 255 <= 12
        && fabs ([palette blueComponent] - [fallback blueComponent]) * 255 <= 12;
    }
#define EDGE_DIST(c) (labs ((long)lround ([c redComponent] * 255) - (long)bg[0]) \
  + labs ((long)lround ([c greenComponent] * 255) - (long)bg[1]) \
  + labs ((long)lround ([c blueComponent] * 255) - (long)bg[2]))
  fallbackDistance = EDGE_DIST (fallback);
  paletteDistance = (palette != nil) ? EDGE_DIST (palette) : -1;
#undef EDGE_DIST
  detail = [NSString stringWithFormat: @"column x %ld, %ld rows: background #%02lx%02lx%02lx; the theme's own pixels at most %ld from it; GSTheme's fallback darkGray %ld; the theme's toolbarBorderColor %ld (a separating threshold %@)",
    (long)x, (long)n, (unsigned long)bg[0], (unsigned long)bg[1], (unsigned long)bg[2], (long)ownMax,
    (long)fallbackDistance, (long)paletteDistance,
    (fallbackDistance >= ownMax + 30) ? [NSString stringWithFormat: @"exists, e.g. %ld", (long)((ownMax + fallbackDistance) / 2)] : @"does not exist"];
  detail = [detail stringByAppendingFormat: @"; %ld pixels of darkGray's colour in the column, toolbarBorderColor %@ darkGray",
    (long)fallbackMatches, paletteIsFallback ? @"is" : @"isn't"];
  if (fallbackDistance >= ownMax + 30
      || (fallbackMatches == 0 && paletteIsFallback == NO))
    [self pass: @"toolbar-edge-fallback-control" detail: detail];
  else
    [self fail: @"toolbar-edge-fallback-control" detail: detail];
}

/* Moving the pointer over an image toolbar button shows the hover
   background. */
/* -ProbeOnly toolbar-visibility: libs-gui's animated toolbar show and hide
   (csd15 0011) under the theme. The window grows or shrinks by the toolbar's
   height keeping its top edge; the content view takes the difference; the
   toolbar draws the same after a hide and show (padding, separator); quick
   repeated toggles end in the last state asked for, at the first height.
   Window frames are in device pixels, view frames in points. */
- (void) sampleToolbarAnimation: (NSWindow *)window into: (NSMutableArray *)frames
{
  NSRunLoop *loop = [NSRunLoop currentRunLoop];
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 3.0];
  NSRect last = [window frame];
  NSTimeInterval still = 0, waited = 0;

  [frames addObject: [NSValue valueWithRect: last]];
  while ([deadline timeIntervalSinceNow] > 0)
    {
      [loop runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.01]];
      waited += 0.01;
      if (NSEqualRects ([window frame], last))
        {
          still += 0.01;
          if (still >= 0.15 && waited >= 0.35)
            return;
        }
      else
        {
          still = 0;
          last = [window frame];
          [frames addObject: [NSValue valueWithRect: last]];
        }
    }
  [frames addObject: @"unsettled"];
}

- (void) checkToolbarVisibilityAnimation
{
  CGFloat scale = [[NSUserDefaults standardUserDefaults] floatForKey: @"GSScaleFactor"];
  NSWindow *window = AUTORELEASE ([[NSWindow alloc] initWithContentRect: NSMakeRect (120, 200, 480, 220)
                                                              styleMask: NSTitledWindowMask | NSClosableWindowMask
                                                                         | NSResizableWindowMask
                                                                backing: NSBackingStoreBuffered
                                                                  defer: NO]);
  NSToolbar *toolbar = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeVisibilityToolbar"]);
  QuirkProbeRowToolbarDelegate *delegate = AUTORELEASE ([QuirkProbeRowToolbarDelegate new]);
  NSView *content, *toolbarView;
  NSMutableArray *hideFrames = [NSMutableArray array], *showFrames = [NSMutableArray array];
  NSRect start, hidden, shown, contentStart, contentHidden, contentShown;
  NSBitmapImageRep *before, *after;
  CGFloat toolbarHeight, topDrift = 0;
  BOOL monotonic = YES, unsettled = NO, same;
  NSUInteger i, differing = 0;
  NSString *detail;

  if (scale <= 0)
    scale = 1;
  [window setReleasedWhenClosed: NO];
  [window setTitle: @"Probe Toolbar Visibility"];
  [toolbar setDelegate: delegate];
  [toolbar setDisplayMode: NSToolbarDisplayModeIconOnly];
  [toolbar setAllowsUserCustomization: NO];
  [window setToolbar: toolbar];
  [window makeKeyAndOrderFront: nil];
  QuirkProbeSettleWindow (window);
  content = [window contentView];
  toolbarView = [toolbar _toolbarView];
  toolbarHeight = NSHeight ([toolbarView frame]);
  start = [window frame];
  contentStart = [content frame];
  before = QuirkProbeRender (toolbarView);

  /* Hide, sampling the frame through the animation. */
  [toolbar setVisible: NO];
  [self sampleToolbarAnimation: window into: hideFrames];
  hidden = [window frame];
  contentHidden = [content frame];
  /* Show again. */
  [toolbar setVisible: YES];
  [self sampleToolbarAnimation: window into: showFrames];
  shown = [window frame];
  contentShown = [content frame];
  toolbarView = [toolbar _toolbarView];

  for (i = 0; i < [hideFrames count] + [showFrames count]; i++)
    {
      BOOL hiding = i < [hideFrames count];
      id o = hiding ? [hideFrames objectAtIndex: i] : [showFrames objectAtIndex: i - [hideFrames count]];
      NSRect f, p;

      if ([o isKindOfClass: [NSValue class]] == NO)
        {
          unsettled = YES;
          continue;
        }
      f = [o rectValue];
      topDrift = MAX (topDrift, fabs (NSMaxY (f) - NSMaxY (start)));
      if (i > 0 && i != [hideFrames count])
        {
          id q = hiding ? [hideFrames objectAtIndex: i - 1] : [showFrames objectAtIndex: i - [hideFrames count] - 1];

          if ([q isKindOfClass: [NSValue class]])
            {
              p = [q rectValue];
              if (hiding ? NSHeight (f) > NSHeight (p) : NSHeight (f) < NSHeight (p))
                monotonic = NO;
            }
        }
    }
  detail = [NSString stringWithFormat: @"scale %g; toolbar %gpt; window %@ -> hidden %@ (%lu frames) -> shown %@ (%lu frames); "
    @"top edge drift %g device px; heights %@%@",
    scale, toolbarHeight, NSStringFromRect (start), NSStringFromRect (hidden), (unsigned long)[hideFrames count],
    NSStringFromRect (shown), (unsigned long)[showFrames count], topDrift, monotonic ? @"monotonic" : @"not monotonic",
    unsettled ? @"; did not settle within 3 s" : @""];
  if (unsettled == NO && monotonic && topDrift <= 1.0
    && fabs ((NSHeight (start) - NSHeight (hidden)) - toolbarHeight * scale) <= 1.0
    && fabs (NSHeight (shown) - NSHeight (start)) <= 1.0 && NSWidth (shown) == NSWidth (start))
    [self pass: @"toolbar-visibility-top-edge" detail: detail];
  else
    [self fail: @"toolbar-visibility-top-edge" detail: detail];

  /* The content view takes the toolbar's height and keeps its width; with
     the toolbar back it meets the toolbar again. */
  detail = [NSString stringWithFormat: @"content %@ -> hidden %@ -> shown %@ (toolbar %gpt, bottom at %g)",
    NSStringFromRect (contentStart), NSStringFromRect (contentHidden), NSStringFromRect (contentShown),
    toolbarHeight, NSMinY ([toolbarView frame])];
  if (fabs ((NSHeight (contentHidden) - NSHeight (contentStart)) - toolbarHeight) <= 0.5
    && fabs (NSHeight (contentShown) - NSHeight (contentStart)) <= 0.5
    && NSWidth (contentHidden) == NSWidth (contentStart) && NSWidth (contentShown) == NSWidth (contentStart)
    && fabs (NSMinY ([toolbarView frame]) - NSMaxY (contentShown)) <= 1.0)
    [self pass: @"toolbar-visibility-content" detail: detail];
  else
    [self fail: @"toolbar-visibility-content" detail: detail];

  /* The toolbar draws the same after a hide and show: its padding,
     background and bottom separator are back. */
  after = QuirkProbeRender (toolbarView);
  same = [before pixelsWide] == [after pixelsWide] && [before pixelsHigh] == [after pixelsHigh];
  if (same)
    {
      NSInteger x, y;

      for (y = 0; y < [before pixelsHigh]; y++)
        for (x = 0; x < [before pixelsWide]; x++)
          {
            NSUInteger a[4] = {0}, b[4] = {0};

            [before getPixel: a atX: x y: y];
            [after getPixel: b atX: x y: y];
            if (a[0] != b[0] || a[1] != b[1] || a[2] != b[2])
              differing++;
          }
    }
  detail = [NSString stringWithFormat: @"toolbar bitmap %ldx%ld before, %ldx%ld after; %lu pixels differ",
    (long)[before pixelsWide], (long)[before pixelsHigh], (long)[after pixelsWide], (long)[after pixelsHigh],
    (unsigned long)differing];
  if (same && differing == 0)
    [self pass: @"toolbar-visibility-redraw" detail: detail];
  else
    [self fail: @"toolbar-visibility-redraw" detail: detail];

  /* Quick toggles, each before the last animation ends: the window ends in
     the last state asked for (shown), at the first height, top edge kept. */
  for (i = 0; i < 6; i++)
    {
      [toolbar setVisible: (i % 2 == 1)];
      [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.04]];
    }
  unsettled = QuirkProbeSettleWindow (window) == NO;
  toolbarView = [toolbar _toolbarView];
  detail = [NSString stringWithFormat: @"6 toggles 40ms apart, last shown: visible %@, window %@ (first %@), toolbar %gpt over content to %g%@",
    [toolbar isVisible] ? @"yes" : @"no", NSStringFromRect ([window frame]), NSStringFromRect (start),
    NSHeight ([toolbarView frame]), NSMaxY ([content frame]), unsettled ? @"; did not settle within 3 s" : @""];
  if (unsettled == NO && [toolbar isVisible] && [toolbarView window] == window
    && fabs (NSHeight ([window frame]) - NSHeight (start)) <= 1.0 && fabs (NSMaxY ([window frame]) - NSMaxY (start)) <= 1.0
    && fabs (NSHeight ([toolbarView frame]) - toolbarHeight) <= 0.5
    && fabs (NSMinY ([toolbarView frame]) - NSMaxY ([content frame])) <= 1.0)
    [self pass: @"toolbar-visibility-repeat" detail: detail];
  else
    [self fail: @"toolbar-visibility-repeat" detail: detail];

  [window orderOut: nil];
}

- (void) checkToolbarHover
{
  NSView *frameView = [[_toolbarWindow contentView] superview];
  NSView *button = QuirkProbeFindViewOfClass (frameView, NSClassFromString (@"GSToolbarButton"));
  NSRect inWindow;
  NSUInteger before, after;
  NSRect edge;

  if (button == nil)
    {
      [self fail: @"toolbar-hover" detail: @"no toolbar button found"];
      return;
    }
  /* A strip along the left edge, clear of the icon and label. */
  edge = NSMakeRect (3, NSHeight ([button bounds]) / 2 - 5, 4, 10);
  inWindow = [button convertRect: [button bounds] toView: nil];
  QuirkProbeMoveMouse (_toolbarWindow, NSMakePoint (NSMaxX (inWindow) + 150, NSMinY (inWindow) - 30));
  before = QuirkProbeMeasureIn (QuirkProbeRender (button), QuirkProbeIsAnyPixel, edge).darkest;
  QuirkProbeMoveMouse (_toolbarWindow, NSMakePoint (NSMidX (inWindow), NSMidY (inWindow)));
  after = QuirkProbeMeasureIn (QuirkProbeRender (button), QuirkProbeIsAnyPixel, edge).darkest;
  QuirkProbeMoveMouse (_toolbarWindow, NSMakePoint (NSMaxX (inWindow) + 150, NSMinY (inWindow) - 30));

  /* Darkest pixel of the strip: libadwaita's hover is the foreground at a
     low opacity, darker in the light palette and lighter in the dark. */
  if (QuirkProbeUsesDarkPalette () ? after >= before + 20 : after + 20 <= before)
    {
      [self pass: @"toolbar-hover"
          detail: [NSString stringWithFormat: @"background %lu away from the pointer, %lu under it",
                     (unsigned long)before, (unsigned long)after]];
    }
  else
    {
      [self fail: @"toolbar-hover"
          detail: [NSString stringWithFormat: @"background %lu away from the pointer, %lu under it (no hover)",
                     (unsigned long)before, (unsigned long)after]];
    }
}

/* A pop-up button's title starts near its left edge (the originals of the
   theme's NSMenuItemCell overrides would put it about 50pt in). */
- (void) checkPopUpButton
{
  QuirkProbeInk ink = QuirkProbeTextInk (_popUpButton);
  NSString *detail = [NSString stringWithFormat: @"title starts %ldpt from the left edge", (long)ink.minX];

  if (ink.count > 0 && ink.minX <= 24)
    {
      [self pass: @"popup-title-position" detail: detail];
    }
  else
    {
      [self fail: @"popup-title-position" detail: detail];
    }
}

/* A pop-up button's chevron is libadwaita's pan-down: about 10x7 with a
   2px stroke, in the text colour, and nothing else at that end (GNUstep's
   was 6x4 and faint, after a divider; plugins-themes-Adwaita#59). */
- (void) checkPopUpChevron
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 70) title: @"Probe Chevron"];
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 18, 200, 34)
                                                                pullsDown: NO]);
  NSBitmapImageRep *rep;
  NSUInteger fill[3];
  QuirkProbeInk ink;
  NSInteger width;
  NSString *detail;

  [popUp addItemWithTitle: @"x"];
  [[window contentView] addSubview: popUp];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (popUp);
  width = [rep pixelsWide];
  QuirkProbePixelAt (rep, width - 6, [rep pixelsHigh] / 2, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  /* Inside the bezel: in high contrast its 1px outline (#61) runs along the
     top, bottom and right edges and isn't the chevron. */
  ink = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (width - 40, 4, 32, [rep pixelsHigh] - 8));
  QuirkProbeInkBackground = 750;
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"ink %ldx%ld at the right end (want about 10x7)", (long)ink.width, (long)ink.height];
  if (ink.count > 0 && ink.width >= 9 && ink.width <= 11 && ink.height >= 5 && ink.height <= 8)
    {
      [self pass: @"popup-chevron" detail: detail];
    }
  else
    {
      [self fail: @"popup-chevron" detail: detail];
    }
}

/* Focus-visible is a window's own, as in GTK: a key press in one window
   (LinDirStat's Ctrl+, in its main window) doesn't ring the first key view
   of the dialog it opens; a key press in the dialog does (#85). */
- (void) checkFocusVisiblePerWindow
{
  NSWindow *main = [self windowWithFrame: NSMakeRect (480, 600, 200, 60) title: @"QuirkProbe Focus Main"];
  NSWindow *dialog = [self windowWithFrame: NSMakeRect (480, 700, 260, 60) title: @"QuirkProbe Focus Dialog"];
  NSButton *checkbox = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (20, 18, 220, 24)]);
  QuirkProbeInk opened, afterKey, patch = { 0 };
  NSString *detail;
  NSString *invalid = nil;
  BOOL dark = QuirkProbeUsesDarkPalette ();
  BOOL valid = dark ? QuirkProbeFocusDetectorValid (&invalid) : YES;

  [checkbox setButtonType: NSSwitchButton];
  [checkbox setTitle: @"Show sizes"];
  [[dialog contentView] addSubview: checkbox];
  [main makeKeyAndOrderFront: nil];
  QuirkProbeSendApplicationEvent (main, NSKeyDown);
  [dialog makeKeyAndOrderFront: nil];
  [dialog makeFirstResponder: checkbox];
  [dialog display];
  opened = QuirkProbeMeasure (QuirkProbeRender (checkbox), QuirkProbeIsFocusBlue);
  QuirkProbeSendApplicationEvent (dialog, NSKeyDown);
  [dialog display];
  afterKey = QuirkProbeMeasure (QuirkProbeRender (checkbox), QuirkProbeIsFocusBlue);
  if (dark)
    {
      /* Negative control: window background above-left of the checkbox. */
      patch = QuirkProbeMeasureIn (QuirkProbeRender ([dialog contentView]), QuirkProbeIsFocusBlue,
                                   NSMakeRect (0, 0, 15, 15));
    }
  [self saveWindow: dialog named: @"focus-visible-per-window"];
  /* Leave focus-visible off for later checks. */
  QuirkProbeSendApplicationEvent (dialog, NSLeftMouseDown);
  QuirkProbeSendApplicationEvent (dialog, NSLeftMouseUp);
  QuirkProbeSendApplicationEvent (main, NSLeftMouseDown);
  QuirkProbeSendApplicationEvent (main, NSLeftMouseUp);
  [dialog orderOut: nil];
  [main orderOut: nil];

  detail = [NSString stringWithFormat: @"checkbox ring pixels: %lu when the dialog opens after a key "
    @"in another window (want 0), %lu after a key in the dialog", (unsigned long)opened.count,
    (unsigned long)afterKey.count];
  if (dark)
    {
      detail = [detail stringByAppendingFormat: @"; dark: %lu in the background patch (want 0)",
        (unsigned long)patch.count];
    }
  if (valid == NO)
    {
      [self fail: @"focus-visible-per-window" detail: [NSString stringWithFormat: @"%@; %@", invalid, detail]];
    }
  else if (opened.count == 0 && afterKey.count > 20 && patch.count == 0)
    {
      [self pass: @"focus-visible-per-window" detail: detail];
    }
  else
    {
      [self fail: @"focus-visible-per-window" detail: detail];
    }
}

/* The rows of `rect` (pixels, top-left origin) in which some pixel is
   more than 6 apart from the background at its top-left corner, from the
   first such row to the last. */
static NSInteger
QuirkProbeRowsUnlikeBackground (NSBitmapImageRep *rep, NSRect rect)
{
  NSUInteger back[3], pixel[3];
  NSInteger x, y, first = -1, last = -1;

  QuirkProbePixelAt (rep, (NSInteger)NSMinX (rect), (NSInteger)NSMinY (rect), back);
  for (y = (NSInteger)NSMinY (rect); y < (NSInteger)NSMaxY (rect) && y < [rep pixelsHigh]; y++)
    {
      for (x = (NSInteger)NSMinX (rect); x < (NSInteger)NSMaxX (rect) && x < [rep pixelsWide]; x++)
        {
          QuirkProbePixelAt (rep, x, y, pixel);
          if (labs ((long)pixel[0] - (long)back[0]) + labs ((long)pixel[1] - (long)back[1])
              + labs ((long)pixel[2] - (long)back[2]) > 6)
            {
              first = first < 0 ? y : first;
              last = y;
              break;
            }
        }
    }
  return first < 0 ? 0 : last - first + 1;
}

/* Sized to fit, a combo box and a pop-up button are as tall as a push
   button: GTK's entry and GtkDropDown are 34px, as its buttons are
   (LinDirStat's folder combo box was 25pt beside a 34pt Browse…, #86).
   The combo box's field fills its frame, as LinDirStat builds it: sized
   to fit while empty, placed, filled, and its window's first key view.
   A bezeled text field is as tall (GtkEntry); a label isn't. */
- (void) checkControlHeights
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 420, 70) title: @"Probe Control Heights"];
  NSButton *button = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (10, 10, 100, 20)]);
  NSComboBox *combo = AUTORELEASE ([[NSComboBox alloc] initWithFrame: NSMakeRect (0, 0, 200, 34)]);
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (280, 10, 120, 20)
                                                                pullsDown: NO]);
  NSTextField *field34 = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (0, 0, 40, 20)]);
  NSTextField *label = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (0, 0, 40, 20)]);
  CGFloat buttonHeight, comboHeight, placedHeight, popUpHeight;
  NSInteger field, editedField;
  NSString *detail;
  NSRect strip;

  [button setTitle: @"Browse…"];
  [button setBezelStyle: NSRoundedBezelStyle];
  [popUp addItemWithTitle: @"System Default"];
  [combo setEditable: YES];
  [combo setCompletes: NO];
  [combo setUsesDataSource: NO];
  [combo setNumberOfVisibleItems: 10];
  [field34 setStringValue: @"0"];
  [label setStringValue: @"Minimum"];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [label setEditable: NO];
  [field34 sizeToFit];
  [label sizeToFit];
  [button sizeToFit];
  [combo sizeToFit];
  [popUp sizeToFit];
  comboHeight = NSHeight ([combo frame]);
  [combo setFrame: NSMakeRect (120, 10, 150, comboHeight)];
  placedHeight = NSHeight ([combo frame]);
  [[window contentView] addSubview: button];
  [[window contentView] addSubview: combo];
  [[window contentView] addSubview: popUp];
  [combo addItemsWithObjectValues: [NSArray arrayWithObject: @"/usr/share/doc"]];
  [combo setStringValue: @"/usr/share/doc"];
  [window setInitialFirstResponder: combo];
  [window makeKeyAndOrderFront: nil];
  [window display];
  /* A strip of the combo box's field between its text and its chevron,
     clear of the rounded corners, with the window's background above and
     below. */
  strip = NSMakeRect (NSMinX ([combo frame]) + 105, 0, 3, NSHeight ([[window contentView] frame]));
  editedField = QuirkProbeRowsUnlikeBackground (QuirkProbeRender ([window contentView]), strip);
  [window makeFirstResponder: nil];
  [window display];
  field = QuirkProbeRowsUnlikeBackground (QuirkProbeRender ([window contentView]), strip);
  [self saveWindow: window named: @"control-heights"];
  [window orderOut: nil];
  buttonHeight = NSHeight ([button frame]);
  popUpHeight = NSHeight ([popUp frame]);

  detail = [NSString stringWithFormat: @"sized to fit: button %g, combo box %g, pop-up %g high "
    @"(want 34 or more, within 1 of the button); the combo box %g high after -setFrame:, its field "
    @"drawn %ld high, %ld as the first key view (want within 2 of its frame); a text field %g high, "
    @"a label %g", buttonHeight, comboHeight,
    popUpHeight, placedHeight, (long)field, (long)editedField, NSHeight ([field34 frame]), NSHeight ([label frame])];
  if (comboHeight >= 34.0 && popUpHeight >= 34.0
    && fabs (comboHeight - buttonHeight) <= 1.0 && fabs (popUpHeight - buttonHeight) <= 1.0
    && fabs (NSHeight ([field34 frame]) - buttonHeight) <= 1.0 && NSHeight ([label frame]) < 30.0
    && placedHeight == comboHeight && field >= comboHeight - 2.0 && editedField >= comboHeight - 2.0)
    {
      [self pass: @"control-heights" detail: detail];
    }
  else
    {
      [self fail: @"control-heights" detail: detail];
    }
}

/* A focused push button, as in OneDriveServiceManager's Resync panel, where
   Cancel is the first key view. As in GTK, the ring shows only after a key
   press. It runs along the button's edge: not around the title (where NSCell
   put a second ring) and not in the corners outside the rounded fill (all
   that showed of a ring drawn outside the frame). */
- (void) checkButtonFocusRing
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (480, 700, 200, 60) title: @"QuirkProbe Focus"];
  NSButton *button = [[NSButton alloc] initWithFrame: NSMakeRect (40, 15, 120, 30)];
  NSRect bounds;
  NSRect inner;
  QuirkProbeInk afterClick, afterKey, title, corner, patch = { 0 };
  NSString *detail;
  NSString *invalid = nil;
  BOOL dark = QuirkProbeUsesDarkPalette ();
  BOOL valid = dark ? QuirkProbeFocusDetectorValid (&invalid) : YES;
  NSUInteger observed[3] = { 0, 0, 0 };
  NSInteger expected[3] = { 0, 0, 0 };

  [button setTitle: @"Cancel"];
  [button setBezelStyle: NSRoundedBezelStyle];
  [button setKeyEquivalent: @"\e"];
  [[window contentView] addSubview: button];
  RELEASE (button);
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: button];
  bounds = [button bounds];
  inner = NSInsetRect (bounds, 5, 5);

  QuirkProbeSendApplicationEvent (window, NSLeftMouseDown);
  QuirkProbeSendApplicationEvent (window, NSLeftMouseUp);
  afterClick = QuirkProbeMeasure (QuirkProbeRender (button), QuirkProbeIsFocusBlue);
  QuirkProbeSendApplicationEvent (window, NSKeyDown);
  afterKey = QuirkProbeMeasure (QuirkProbeRender (button), QuirkProbeIsFocusBlue);
  title = QuirkProbeMeasureIn (QuirkProbeRender (button), QuirkProbeIsFocusBlue, inner);
  corner = QuirkProbeMeasureIn (QuirkProbeRender (button), QuirkProbeIsFocusBlue, NSMakeRect (0, 0, 2, 2));
  if (dark)
    {
      NSBitmapImageRep *rep = QuirkProbeRender (button);

      /* Negative control: window background left of the button. */
      patch = QuirkProbeMeasureIn (QuirkProbeRender ([window contentView]), QuirkProbeIsFocusBlue,
                                   NSMakeRect (0, 0, 30, 20));
      if (afterKey.count > 0)
        {
          QuirkProbeRingPixel (rep, afterKey.minX + 1, afterKey.minY + afterKey.height / 2, observed);
        }
    }
  [self saveWindow: window named: @"button-focus"];
  /* Leave focus-visible off for later checks. */
  QuirkProbeSendApplicationEvent (window, NSLeftMouseDown);
  QuirkProbeSendApplicationEvent (window, NSLeftMouseUp);
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"ring pixels: %lu after a click, %lu after a key "
    @"(%ldx%ld of %gx%g), %lu around the title, %lu in the corner",
    (unsigned long)afterClick.count, (unsigned long)afterKey.count,
    (long)afterKey.width, (long)afterKey.height, NSWidth (bounds), NSHeight (bounds),
    (unsigned long)title.count, (unsigned long)corner.count];
  if (dark)
    {
      QuirkProbeExpectedRing (expected);
      detail = [detail stringByAppendingFormat: @"; dark: expected ring (%ld,%ld,%ld) +-%ld, "
        @"observed (%lu,%lu,%lu) at the left edge, %lu in the background patch (want 0)",
        (long)expected[0], (long)expected[1], (long)expected[2], (long)QuirkProbeRingTolerance,
        (unsigned long)observed[0], (unsigned long)observed[1], (unsigned long)observed[2],
        (unsigned long)patch.count];
    }
  if (valid == NO)
    {
      [self fail: @"button-focus-ring" detail: [NSString stringWithFormat: @"%@; %@", invalid, detail]];
    }
  else if (afterClick.count == 0 && afterKey.count > 0
    && afterKey.width + 4 >= NSWidth (bounds) && afterKey.height + 4 >= NSHeight (bounds)
    && title.count == 0 && corner.count == 0 && patch.count == 0)
    {
      [self pass: @"button-focus-ring" detail: detail];
    }
  else
    {
      [self fail: @"button-focus-ring" detail: detail];
    }
}

/* The label starts about 5px after a checkbox's indicator, as in GTK. */
- (void) checkCheckboxGap
{
  NSEnumerator *enumerator = [_sizedButtons objectEnumerator];
  NSArray *pair;

  while ((pair = [enumerator nextObject]) != nil)
    {
      NSButton *button = [pair objectAtIndex: 0];
      NSBitmapImageRep *rep;
      QuirkProbeInk text, indicator;
      NSInteger gap;
      NSString *detail;

      if ([[button title] isEqualToString: @"Errors only"] == NO)
        {
          continue;
        }
      rep = QuirkProbeRender (button);
      text = QuirkProbeMeasure (rep, QuirkProbeIsTextInk);
      indicator = QuirkProbeMeasureIn (rep, QuirkProbeIsNotWhite,
                                       NSMakeRect (0, 0, text.minX - 1, [rep pixelsHigh]));
      gap = text.minX - (indicator.minX + indicator.width);
      detail = [NSString stringWithFormat: @"indicator %ldpx wide, label %ldpx after it",
        (long)indicator.width, (long)gap];
      if (text.count > 0 && indicator.count > 0 && gap >= 3 && gap <= 7)
        {
          [self pass: @"checkbox-label-gap" detail: detail];
        }
      else
        {
          [self fail: @"checkbox-label-gap" detail: detail];
        }
      return;
    }
  [self fail: @"checkbox-label-gap" detail: @"checkbox not found"];
}

/* A table built in code gets GTK's list density; one the app sized keeps
   its rows. */
- (void) checkTableDensity
{
  NSTableView *plain = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 100, 100)]);
  NSTableView *sized = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 100, 100)]);
  NSString *detail;

  [sized setRowHeight: 22.0];
  detail = [NSString stringWithFormat: @"default rows %gpt, spacing %@; app-sized rows %gpt",
    [plain rowHeight], NSStringFromSize ([plain intercellSpacing]), [sized rowHeight]];
  if ([plain rowHeight] >= 34.0 && NSEqualSizes ([plain intercellSpacing], NSZeroSize)
    && [sized rowHeight] == 22.0)
    {
      [self pass: @"table-row-density" detail: detail];
    }
  else
    {
      [self fail: @"table-row-density" detail: detail];
    }
}

/* Top tabs are flat, GtkNotebook style: only the selected tab is marked, by
   a 4px accent underline at the bottom of the tab strip. */
- (void) checkTabView
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (700, 700, 360, 120) title: @"QuirkProbe Tabs"];
  NSTabView *tabView = [[NSTabView alloc] initWithFrame: NSMakeRect (10, 10, 340, 100)];
  NSArray *labels = [NSArray arrayWithObjects: @"Overview", @"Activity", @"Settings", nil];
  NSEnumerator *enumerator = [labels objectEnumerator];
  NSString *label;
  NSBitmapImageRep *rep;
  CGFloat tabHeight = [[GSTheme theme] tabHeightForType: NSTopTabsBezelBorder];
  QuirkProbeInk accent, text;
  NSString *detail;

  while ((label = [enumerator nextObject]) != nil)
    {
      NSTabViewItem *item = [[NSTabViewItem alloc] initWithIdentifier: label];

      [item setLabel: label];
      [tabView addTabViewItem: item];
      RELEASE (item);
    }
  [[window contentView] addSubview: tabView];
  RELEASE (tabView);
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (tabView);
  [self saveWindow: window named: @"tabs"];
  [window orderOut: nil];

  accent = QuirkProbeMeasureIn (rep, QuirkProbeIsStrongAccent, NSMakeRect (0, 0, [rep pixelsWide], tabHeight));
  text = QuirkProbeMeasureIn (rep, QuirkProbeIsTextInk, NSMakeRect (0, 0, [rep pixelsWide], tabHeight));
  detail = [NSString stringWithFormat: @"accent %ldx%ld at x %ld in a %gpt strip; labels from x %ld",
    (long)accent.width, (long)accent.height, (long)accent.minX, tabHeight, (long)text.minX];
  /* One underline, 4px high, under the first tab only (it starts left of
     the first label and is far narrower than the strip). */
  if (accent.count > 0 && accent.height == 4 && accent.minX < text.minX
    && accent.width < [rep pixelsWide] / 2 && accent.count == (NSUInteger)(accent.width * accent.height))
    {
      [self pass: @"tab-view-flat" detail: detail];
    }
  else
    {
      [self fail: @"tab-view-flat" detail: detail];
    }
}

/* A toolbar the app gives no display mode starts icon-only, as GNOME header
   bars are; one the app sets keeps its mode, and a toolbar with the same
   identifier copies it. */
- (void) checkToolbarDisplayMode
{
  NSToolbar *fresh = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeFresh"]);
  NSToolbar *chosen = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeChosen"]);
  NSToolbar *sibling;
  NSString *detail;

  [chosen setDisplayMode: NSToolbarDisplayModeIconAndLabel];
  sibling = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeChosen"]);
  detail = [NSString stringWithFormat: @"default %d, app's choice %d, same identifier %d (icon-only %d, icon and label %d)",
    (int)[fresh displayMode], (int)[chosen displayMode], (int)[sibling displayMode],
    (int)NSToolbarDisplayModeIconOnly, (int)NSToolbarDisplayModeIconAndLabel];
  if ([fresh displayMode] == NSToolbarDisplayModeIconOnly
    && [chosen displayMode] == NSToolbarDisplayModeIconAndLabel
    && [sibling displayMode] == NSToolbarDisplayModeIconAndLabel)
    {
      [self pass: @"toolbar-default-icon-only" detail: detail];
    }
  else
    {
      [self fail: @"toolbar-default-icon-only" detail: detail];
    }
}

/* With an application menu (the app has loose items such as Info), its ☰
   sits at the right end of the menu bar, and clicks there reach it. */
- (void) checkApplicationMenuPosition
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSMenu *appMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: [[NSProcessInfo processInfo] processName]]);
  NSMenuItem *appItem = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: [[NSProcessInfo processInfo] processName]
                                                                  action: NULL
                                                           keyEquivalent: @""]);
  NSMenuView *menuView;
  NSRect appRect, fileRect;
  NSInteger hit;
  CGFloat submenuRight, itemRight;
  NSString *detail;

  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle)
    {
      [self skip: @"menubar-app-menu-at-end" detail: @"needs -NSMenuInterfaceStyle NSWindows95InterfaceStyle"];
      return;
    }
  [appMenu addItemWithTitle: @"Info" action: NULL keyEquivalent: @""];
  [appItem setSubmenu: appMenu];
  [mainMenu insertItem: appItem atIndex: 0];
  menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([[_controlsWindow contentView] superview],
                                                      [NSMenuView class]);
  [menuView sizeToFit];
  appRect = [menuView rectOfItemAtIndex: 0];
  fileRect = [menuView rectOfItemAtIndex: 1];
  hit = [menuView indexOfItemAtPoint: NSMakePoint (NSMidX (appRect), NSMidY (appRect))];
  /* Its menu opens with right edges aligned. */
  submenuRight = [menuView locationForSubmenu: appMenu].x
    + NSWidth ([[[appMenu menuRepresentation] window] frame]);
  itemRight = [_controlsWindow convertBaseToScreen:
                 [menuView convertPoint: NSMakePoint (NSMaxX (appRect), 0) toView: nil]].x;
  [mainMenu removeItem: appItem];
  [menuView sizeToFit];

  detail = [NSString stringWithFormat: @"app menu at x %g-%g of %g, File at x %g, a click on the app menu hits item %ld, "
    @"its menu ends at screen x %g (the item at %g)",
    NSMinX (appRect), NSMaxX (appRect), NSWidth ([menuView bounds]), NSMinX (fileRect), (long)hit,
    submenuRight, itemRight];
  if (menuView == nil)
    {
      [self fail: @"menubar-app-menu-at-end" detail: @"no menu view in the window"];
    }
  else if (NSMaxX (appRect) > NSWidth ([menuView bounds]) - 20 && NSMinX (fileRect) < 20 && hit == 0
    && fabs (submenuRight - itemRight) < 1.0)
    {
      [self pass: @"menubar-app-menu-at-end" detail: detail];
    }
  else
    {
      [self fail: @"menubar-app-menu-at-end" detail: detail];
    }
}

/* The menu bar overflow check: actions run by a folded menu's key
   equivalent, and the items of the menu the overflow button showed. */
static NSUInteger QuirkProbeOverflowActions = 0;
static NSString *QuirkProbeOverflowShown = nil;

- (void) overflowAction: (id)sender
{
  QuirkProbeOverflowActions++;
}

/* Fires while the overflow button's menu tracks: note its items, then
   click elsewhere to close it. */
- (void) inspectOverflowMenu: (NSTimer *)timer
{
  NSEnumerator *enumerator = [[NSApp windows] objectEnumerator];
  NSWindow *window;

  ASSIGN (QuirkProbeOverflowShown, @"");
  while ((window = [enumerator nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO)
        {
          NSMutableArray *titles = [NSMutableArray array];
          NSEnumerator *items = [[[menuView menu] itemArray] objectEnumerator];
          NSMenuItem *item;

          while ((item = [items nextObject]) != nil)
            {
              [titles addObject: [item title]];
            }
          ASSIGN (QuirkProbeOverflowShown, [titles componentsJoinedByString: @", "]);
        }
    }
  [GSCurrentServer () setMouseLocation: [_controlsWindow convertBaseToScreen: NSMakePoint (850, 20)]
                              onScreen: [[_controlsWindow screen] screenNumber]];
  [self after: 0.2 perform: @selector(clickOffMenuBar:) mode: NSEventTrackingRunLoopMode];
}

/* A window too narrow for its menu bar (#25): the titles that don't fit
   fold into an overflow button at the bar's end, ☰ stays first, a click on
   the button shows the folded menus, and their key equivalents still
   work. Widened again, the bar is as it was. */
- (void) checkMenuBarOverflow
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSString *name = [[NSProcessInfo processInfo] processName];
  NSMenu *appMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: name]);
  NSMenuItem *appItem = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: name action: NULL keyEquivalent: @""]);
  NSArray *titles = [NSArray arrayWithObjects: @"Edit", @"View", @"Navigate", @"Window", @"Overflow Tools", nil];
  NSMutableArray *added = [NSMutableArray array];
  NSMutableArray *wideRects = [NSMutableArray array];
  NSMutableArray *folded = [NSMutableArray array];
  NSMutableArray *shownTitles = [NSMutableArray array];
  NSWindow *window;
  NSMenuView *menuView;
  NSRect frame = NSMakeRect (60, 60, 720, 120);
  NSRect overflow, wideOverflow, bounds, wideFrame;
  NSMenu *overflowMenu;
  NSEvent *key;
  NSUInteger i, count;
  NSUInteger actionsBefore = QuirkProbeOverflowActions;
  BOOL keyHandled;
  BOOL layoutOK = YES;
  BOOL submenusOK = YES;
  BOOL restored = YES;
  NSInteger hit;
  QuirkProbeInk ink;
  NSString *narrowDetail, *widenDetail;

  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle
    || QuirkProbeUsesPrimaryMenu ())
    {
      [self skip: @"menubar-overflow" detail: @"needs the menu bar (NSWindows95InterfaceStyle, not primary)"];
      [self skip: @"menubar-overflow-widens-back" detail: @"needs the menu bar (NSWindows95InterfaceStyle, not primary)"];
      [self skip: @"menubar-overflow-click" detail: @"needs the menu bar (NSWindows95InterfaceStyle, not primary)"];
      return;
    }
  if ([NSMenuView instancesRespondToSelector: @selector(gnomeThemeOverflowRect)] == NO)
    {
      [self fail: @"menubar-overflow" detail: @"the theme has no menu bar overflow"];
      return;
    }

  [appMenu addItemWithTitle: @"Info" action: NULL keyEquivalent: @""];
  [appItem setSubmenu: appMenu];
  [mainMenu insertItem: appItem atIndex: 0];
  for (i = 0; i < [titles count]; i++)
    {
      NSMenu *submenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: [titles objectAtIndex: i]]);
      NSMenuItem *item = (NSMenuItem *)[mainMenu addItemWithTitle: [titles objectAtIndex: i]
                                                           action: NULL
                                                    keyEquivalent: @""];

      if (i == [titles count] - 1)
        {
          [[submenu addItemWithTitle: @"Overflow Action" action: @selector(overflowAction:) keyEquivalent: @"j"]
            setTarget: self];
        }
      else
        {
          [submenu addItemWithTitle: @"Item" action: NULL keyEquivalent: @""];
        }
      [mainMenu setSubmenu: submenu forItem: item];
      [added addObject: item];
    }

  window = [self windowWithFrame: frame title: @"Menu Bar Overflow"];
  if ([window menu] == nil)
    {
      [[GSTheme theme] setMenu: mainMenu forWindow: window];
    }
  [window orderFront: nil];
  menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([[window contentView] superview], [NSMenuView class]);
  if (menuView == nil || [menuView isHorizontal] == NO)
    {
      [self fail: @"menubar-overflow" detail: @"no menu bar in the window"];
      [window orderOut: nil];
      [mainMenu removeItem: appItem];
      for (i = 0; i < [added count]; i++)
        {
          [mainMenu removeItem: [added objectAtIndex: i]];
        }
      return;
    }
  [menuView sizeToFit];
  [window display];
  count = [mainMenu numberOfItems];
  for (i = 0; i < count; i++)
    {
      [wideRects addObject: NSStringFromRect ([menuView rectOfItemAtIndex: i])];
    }
  wideOverflow = [menuView gnomeThemeOverflowRect];
  wideFrame = [window frame];
  [self saveWindow: window named: @"menubar-overflow-wide"];

  /* Narrow: ☰, then the titles that fit, then the button. */
  [window setFrame: NSMakeRect (NSMinX ([window frame]), NSMinY ([window frame]), 240, NSHeight ([window frame]))
           display: YES];
  bounds = [menuView bounds];
  overflow = [menuView gnomeThemeOverflowRect];
  for (i = 0; i < count; i++)
    {
      NSRect rect = [menuView rectOfItemAtIndex: i];

      if (NSWidth (rect) == 0.0)
        {
          [folded addObject: [[mainMenu itemAtIndex: i] title]];
        }
      else if ([folded count] > 0 || NSMaxX (rect) > NSMinX (overflow) || NSMinX (rect) < NSMinX (bounds))
        {
          /* A shown title after a folded one, or one reaching the button. */
          layoutOK = NO;
        }
    }
  overflowMenu = [menuView gnomeThemeOverflowMenu];
  for (i = 0; i < (NSUInteger)[overflowMenu numberOfItems]; i++)
    {
      NSMenuItem *item = (NSMenuItem *)[overflowMenu itemAtIndex: i];

      [shownTitles addObject: [item title]];
      if ([item hasSubmenu] == NO || [[item submenu] numberOfItems] == 0)
        {
          submenusOK = NO;
        }
    }
  hit = [menuView indexOfItemAtPoint: NSMakePoint (NSMidX (overflow), NSMidY (overflow))];
  [window display];
  {
    NSBitmapImageRep *rep = QuirkProbeRender (menuView);
    CGFloat scale = [rep pixelsWide] / NSWidth (bounds);
    NSRect area = NSMakeRect (NSMinX (overflow) * scale,
                              ([menuView isFlipped] ? NSMinY (overflow) : NSHeight (bounds) - NSMaxY (overflow)) * scale,
                              NSWidth (overflow) * scale, NSHeight (overflow) * scale);

    ink = QuirkProbeMeasureIn (rep, QuirkProbeIsTextInk, area);
  }
  key = [NSEvent keyEventWithType: NSKeyDown
                         location: NSZeroPoint
                    modifierFlags: NSCommandKeyMask
                        timestamp: 0
                     windowNumber: [window windowNumber]
                          context: nil
                       characters: @"j"
      charactersIgnoringModifiers: @"j"
                        isARepeat: NO
                          keyCode: 0];
  keyHandled = [mainMenu performKeyEquivalent: key];
  [self saveWindow: window named: @"menubar-overflow-narrow"];

  narrowDetail = [NSString stringWithFormat: @"bar %gpt wide: ☰ at x %g, overflow button at x %g-%g (ink %lu px), "
    @"folded: %@, its menu: %@, a click on it hits item %ld, the folded Overflow Tools' Cmd-J %@ (%lu action)",
    NSWidth (bounds), NSMinX ([menuView rectOfItemAtIndex: 0]), NSMinX (overflow), NSMaxX (overflow),
    (unsigned long)ink.count, [folded componentsJoinedByString: @", "], [shownTitles componentsJoinedByString: @", "],
    (long)hit, keyHandled ? @"handled" : @"not handled",
    (unsigned long)(QuirkProbeOverflowActions - actionsBefore)];
  if (NSIsEmptyRect (wideOverflow) && NSIsEmptyRect (overflow) == NO && NSMaxX (overflow) <= NSMaxX (bounds)
    && layoutOK && submenusOK && [folded count] > 0 && [folded isEqualToArray: shownTitles]
    && [folded containsObject: name] == NO && NSMinX ([menuView rectOfItemAtIndex: 0]) < 20
    && hit == -1 && ink.count > 0 && keyHandled && QuirkProbeOverflowActions == actionsBefore + 1)
    {
      [self pass: @"menubar-overflow" detail: narrowDetail];
    }
  else
    {
      [self fail: @"menubar-overflow" detail: narrowDetail];
    }

  /* A click on the button shows the folded menus; a click elsewhere
     closes them. Moves the pointer, so only on the probe's own display. */
  if ([[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeOwnsDisplay"] == NO)
    {
      [self skip: @"menubar-overflow-click" detail: @"moves the pointer: only on the probe's own Xvfb"];
    }
  else
    {
      NSRect button = [menuView convertRect: overflow toView: nil];
      NSPoint point = NSMakePoint (NSMidX (button), NSMidY (button));
      NSEvent *down = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0
                                        timestamp: 0 windowNumber: [window windowNumber] context: nil
                                      eventNumber: 0 clickCount: 1 pressure: 1];
      NSEvent *up = [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0
                                      timestamp: 0 windowNumber: [window windowNumber] context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 0];
      NSString *afterClose;
      NSString *expected = [shownTitles componentsJoinedByString: @", "];
      NSString *detail;

      ASSIGN (QuirkProbeOverflowShown, @"");
      [GSCurrentServer () setMouseLocation: [window convertBaseToScreen: point]
                                  onScreen: [[window screen] screenNumber]];
      QuirkProbeWarpSettled ([window convertBaseToScreen: point]);   /* #845: let the async warp land first */
      [self after: 0.3 perform: @selector(inspectOverflowMenu:) mode: NSEventTrackingRunLoopMode];
      [NSApp postEvent: up atStart: NO];
      [menuView mouseDown: down];
      afterClose = QuirkProbeVisibleMenus ();
      detail = [NSString stringWithFormat: @"0.3s after a click on the overflow button: showing \"%@\"; "
        @"after a click elsewhere: \"%@\"", QuirkProbeOverflowShown, afterClose];
      if ([expected length] > 0 && [QuirkProbeOverflowShown isEqualToString: expected] && [afterClose length] == 0)
        {
          [self pass: @"menubar-overflow-click" detail: detail];
        }
      else
        {
          [self fail: @"menubar-overflow-click" detail: detail];
        }
    }

  /* Wide again: the bar as it was, ☰ back at the end. */
  [window setFrame: wideFrame display: YES];
  for (i = 0; i < count; i++)
    {
      if ([[wideRects objectAtIndex: i] isEqualToString: NSStringFromRect ([menuView rectOfItemAtIndex: i])] == NO)
        {
          restored = NO;
        }
    }
  widenDetail = [NSString stringWithFormat: @"widened back to %g: rects %@, ☰ at x %g of %g, overflow button %@",
    NSWidth ([menuView bounds]), restored ? @"as before" : @"changed",
    NSMinX ([menuView rectOfItemAtIndex: 0]), NSWidth ([menuView bounds]),
    NSIsEmptyRect ([menuView gnomeThemeOverflowRect]) ? @"gone" : @"still there"];
  if (restored && NSIsEmptyRect ([menuView gnomeThemeOverflowRect])
    && NSMaxX ([menuView rectOfItemAtIndex: 0]) > NSWidth ([menuView bounds]) - 20)
    {
      [self pass: @"menubar-overflow-widens-back" detail: widenDetail];
    }
  else
    {
      [self fail: @"menubar-overflow-widens-back" detail: widenDetail];
    }

  [window orderOut: nil];
  [mainMenu removeItem: appItem];
  for (i = 0; i < [added count]; i++)
    {
      [mainMenu removeItem: [added objectAtIndex: i]];
    }
}

/* A Cocoa-style main menu: an untitled first item holding the application
   menu. The theme names it after the app (so it becomes the ☰ menu instead
   of a blank item) and leaves out Hide, Hide Others and Show All. */
- (void) checkCocoaApplicationMenu
{
  NSMenu *original = RETAIN ([NSApp mainMenu]);
  NSMenu *cocoa = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Main"]);
  NSMenu *appMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Apple"]);
  NSMenu *fileMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"File"]);
  NSString *name = [[NSProcessInfo processInfo] processName];
  NSMenuItem *first;
  NSMutableArray *titles = [NSMutableArray array];
  NSEnumerator *enumerator;
  NSMenuItem *item;
  BOOL hasHide = NO, hasAbout = NO;
  NSString *detail;

  [appMenu addItemWithTitle: @"About QuirkProbe" action: @selector(orderFrontStandardAboutPanel:) keyEquivalent: @""];
  [appMenu addItem: [NSMenuItem separatorItem]];
  [appMenu addItemWithTitle: @"Hide QuirkProbe" action: @selector(hide:) keyEquivalent: @"h"];
  [appMenu addItemWithTitle: @"Hide Others" action: @selector(hideOtherApplications:) keyEquivalent: @""];
  [appMenu addItemWithTitle: @"Show All" action: @selector(unhideAllApplications:) keyEquivalent: @""];
  [appMenu addItem: [NSMenuItem separatorItem]];
  [appMenu addItemWithTitle: @"Quit QuirkProbe" action: @selector(terminate:) keyEquivalent: @"q"];
  [fileMenu addItemWithTitle: @"Open" action: NULL keyEquivalent: @""];
  [cocoa setSubmenu: appMenu forItem: [cocoa addItemWithTitle: @"" action: NULL keyEquivalent: @""]];
  [cocoa setSubmenu: fileMenu forItem: [cocoa addItemWithTitle: @"File" action: NULL keyEquivalent: @""]];
  [NSApp setMainMenu: cocoa];

  enumerator = [[cocoa itemArray] objectEnumerator];
  while ((item = [enumerator nextObject]) != nil)
    {
      [titles addObject: [NSString stringWithFormat: @"\"%@\"", [item title]]];
    }
  first = (NSMenuItem *)[cocoa itemAtIndex: 0];
  enumerator = [[[first submenu] itemArray] objectEnumerator];
  while ((item = [enumerator nextObject]) != nil)
    {
      hasHide |= sel_isEqual ([item action], @selector(hide:));
      hasAbout |= sel_isEqual ([item action], @selector(orderFrontStandardAboutPanel:));
    }
  [NSApp setMainMenu: original];
  RELEASE (original);

  detail = [NSString stringWithFormat: @"menu bar %@; app menu %@ About, %@ Hide",
    [titles componentsJoinedByString: @" "], hasAbout ? @"has" : @"lacks", hasHide ? @"has" : @"no"];
  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle)
    {
      [self skip: @"menubar-cocoa-app-menu" detail: @"needs -NSMenuInterfaceStyle NSWindows95InterfaceStyle"];
    }
  else if ([titles count] == 2 && [[first title] isEqualToString: name] && hasAbout && hasHide == NO)
    {
      [self pass: @"menubar-cocoa-app-menu" detail: detail];
    }
  else
    {
      [self fail: @"menubar-cocoa-app-menu" detail: detail];
    }
}

/* Checks from putting Gorm through its paces: its inspectors use switches
   with the box to the right of the title, boxes whose title cell is an
   NSTextFieldCell, NSForms, grooved boxes, and a view-switcher toolbar. */
- (void) checkGormControls
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (700, 500, 420, 120) title: @"QuirkProbe Gorm"];
  NSView *view = [window contentView];
  NSButton *trailing = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (10, 80, 140, 24)]);
  NSBox *box = AUTORELEASE ([[NSBox alloc] initWithFrame: NSMakeRect (160, 50, 120, 60)]);
  NSTextFieldCell *titleCell = AUTORELEASE ([[NSTextFieldCell alloc] initTextCell: @"Fy"]);
  NSTextField *reference = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (300, 80, 100, 24)]);
  NSForm *form = AUTORELEASE ([[NSForm alloc] initWithFrame: NSMakeRect (10, 10, 260, 24)]);
  NSToolbar *switcher = AUTORELEASE ([[NSToolbar alloc] initWithIdentifier: @"QuirkProbeSwitcher"]);
  QuirkProbeSwitcherDelegate *switcherDelegate = AUTORELEASE ([QuirkProbeSwitcherDelegate new]);
  NSColor *highlight = [[NSColor controlHighlightColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSBitmapImageRep *rep;
  QuirkProbeInk text, indicator;
  NSArray *boxRows, *referenceRows;
  NSUInteger upright, flipped;
  NSRect entry;
  NSUInteger white;
  NSString *detail;

  [trailing setButtonType: NSSwitchButton];
  [trailing setTitle: @"Command"];
  [trailing setImagePosition: NSImageRight];
  [trailing setAlignment: NSRightTextAlignment];
  [view addSubview: trailing];

  [titleCell setFont: [NSFont systemFontOfSize: 12]];
  object_setIvar (box, class_getInstanceVariable ([NSBox class], "_cell"), RETAIN (titleCell));
  [box setBorderType: NSGrooveBorder];
  [box setTitlePosition: NSAtTop];
  [view addSubview: box];
  [reference setStringValue: @"Fy"];
  [reference setFont: [NSFont systemFontOfSize: 12]];
  [reference setBezeled: NO];
  [reference setDrawsBackground: NO];
  [view addSubview: reference];

  /* libs-gui after 0.32 doesn't autosize a matrix by default, as AppKit's
     doesn't, so the form's cell keeps its default size without this. */
  [form setCellSize: NSMakeSize (260, 24)];
  [form addEntry: @"Title:"];
  [form setBezeled: YES];
  [view addSubview: form];
  [window orderFront: nil];
  [window display];
  [self saveWindow: window named: @"gorm-controls"];

  /* Switch with its box on the right. */
  rep = QuirkProbeRender (trailing);
  text = QuirkProbeMeasure (rep, QuirkProbeIsTextInk);
  indicator = QuirkProbeMeasureIn (rep, QuirkProbeIsNotWhite,
                                   NSMakeRect (text.minX + text.width + 1, 0, [rep pixelsWide], [rep pixelsHigh]));
  detail = [NSString stringWithFormat: @"title ink x %ld-%ld, box from x %ld",
    (long)text.minX, (long)(text.minX + text.width), (long)indicator.minX];
  if (text.count > 0 && indicator.count > 0 && indicator.minX > text.minX + text.width)
    [self pass: @"switch-box-on-right" detail: detail];
  else
    [self fail: @"switch-box-on-right" detail: detail];

  /* Box title upright: its ink profile matches a label's, not the label's
     turned upside down. */
  rep = QuirkProbeRender (box);
  boxRows = QuirkProbeInkRows (rep, NSMakeRect (0, 0, [rep pixelsWide], 20));
  rep = QuirkProbeRender (reference);
  referenceRows = QuirkProbeInkRows (rep, NSMakeRect (0, 0, [rep pixelsWide], [rep pixelsHigh]));
  upright = QuirkProbeProfileDistance (boxRows, referenceRows, NO);
  flipped = QuirkProbeProfileDistance (boxRows, referenceRows, YES);
  detail = [NSString stringWithFormat: @"%lu rows of ink; differs from a label by %lu upright, %lu upside down",
    (unsigned long)[boxRows count], (unsigned long)upright, (unsigned long)flipped];
  if ([boxRows count] > 0 && upright < flipped)
    [self pass: @"box-title-upright" detail: detail];
  else
    [self fail: @"box-title-upright" detail: detail];

  /* Bevel highlights are neutral, not the accent colour. */
  detail = [NSString stringWithFormat: @"controlHighlightColor %.2f %.2f %.2f",
    [highlight redComponent], [highlight greenComponent], [highlight blueComponent]];
  if (fabs ([highlight blueComponent] - [highlight redComponent]) < 0.1)
    [self pass: @"bevel-highlight-neutral" detail: detail];
  else
    [self fail: @"bevel-highlight-neutral" detail: detail];

  /* A form's entry is an Adwaita entry, not a white box. */
  rep = QuirkProbeRender (form);
  entry = NSMakeRect ([[form cellAtIndex: 0] titleWidth] + 10, 8, 60, 8);
  white = QuirkProbeMeasureIn (rep, QuirkProbeIsWhite, entry).count;
  detail = [NSString stringWithFormat: @"%lu of %lu entry pixels white",
    (unsigned long)white, (unsigned long)QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, entry).count];
  if (white == 0)
    [self pass: @"form-entry-adwaita" detail: detail];
  else
    [self fail: @"form-entry-adwaita" detail: detail];
  [window orderOut: nil];

  /* A view switcher keeps its labels. */
  [switcher setDelegate: switcherDelegate];
  detail = [NSString stringWithFormat: @"display mode %d (icon and label %d)",
    (int)[switcher displayMode], (int)NSToolbarDisplayModeIconAndLabel];
  if ([switcher displayMode] == NSToolbarDisplayModeIconAndLabel)
    [self pass: @"toolbar-view-switcher-labels" detail: detail];
  else
    [self fail: @"toolbar-view-switcher-labels" detail: detail];
  [switcher setDelegate: nil];
}

/* An app built in code (no main nib) gets GNOME's metrics: the interface
   font at GNOME's size, not GNUstep's 12pt, and bold button titles. Apps
   with a main Gorm or nib file get GNUstep's metrics instead (compact),
   and -GnomeThemeMetrics compact|gnome overrides either way. */
- (void) checkMetricsMode
{
  NSString *choice = [[NSUserDefaults standardUserDefaults] stringForKey: @"GnomeThemeMetrics"];
  CGFloat size = [[NSFont systemFontOfSize: 0] pointSize];
  BOOL compact = [choice isEqualToString: @"compact"];
  NSString *detail = [NSString stringWithFormat: @"system font %gpt (%@)",
    size, choice != nil ? choice : @"automatic, no main nib"];

  if ((compact && fabs (size - 12.0) < 0.5) || (compact == NO && size > 13.0))
    {
      [self pass: @"metrics-mode" detail: detail];
    }
  else
    {
      [self fail: @"metrics-mode" detail: detail];
    }
}

/* What the primary menu showed, seen from inside its tracking loop. */
static NSMutableArray *QuirkProbePrimaryTitles = nil;
/* Set when the Escape check had to close the menu with a click. */
static BOOL QuirkProbeEscapeNeededClick = NO;

/* Item 7 (#845): the pointer warp is asynchronous (an X WarpPointer), and
   libs-gui's tracking reads the pointer with
   mouseLocationOutsideOfEventStream. A click sent before the warp lands
   reads the old position, and tracking can end before the first tick.
   Wait until the server reports the pointer at the target, up to 0.5 s.
   Returns the milliseconds it took, or -1 if it never got there. */
static NSInteger
QuirkProbeWarpSettled (NSPoint screenPoint)
{
  NSDate *start = [NSDate date];

  while ([start timeIntervalSinceNow] > -0.5)
    {
      NSPoint now = [NSEvent mouseLocation];

      if (fabs (now.x - screenPoint.x) <= 1 && fabs (now.y - screenPoint.y) <= 1)
        return (NSInteger)(-[start timeIntervalSinceNow] * 1000);
      [[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
                               beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.01]];
    }
  return -1;
}

static NSInteger QuirkProbeLongWarpMs = -2;   /* -2: no warp in this walk */
/* Set when the Escape check's timer pressed Escape before the check's click
   returned. It isn't when something else had already closed the menu: the
   check then proves nothing about Escape. */
static BOOL QuirkProbeEscapePressed = NO;
static NSRect QuirkProbePrimaryFrame;
/* The menus a menu bar click showed, seen from inside its tracking loop. */
static NSString *QuirkProbeMenuBarOpen = nil;
static BOOL QuirkProbeMenuBarItemPicked = NO;
static NSWindow *QuirkProbeMenuBarItemWindow = nil;
static NSValue *QuirkProbeMenuBarItemPoint = nil;

static NSView *
QuirkProbePrimaryButtonIn (NSView *view)
{
  return QuirkProbeFindViewOfClass (view, NSClassFromString (@"GnomeThemePrimaryMenuButton"));
}

/* Drops an Escape that found no menu: left queued, it closes the next popup
   that tracks (a combo box's list). */
static void
QuirkProbeDropStaleKeys (void)
{
  NSEvent *event;

  while ((event = [NSApp nextEventMatchingMask: NSKeyDownMask | NSKeyUpMask
                                     untilDate: [NSDate distantPast]
                                        inMode: NSDefaultRunLoopMode
                                       dequeue: YES]) != nil)
    {
    }
}

/* Fires while the ☰'s menu is tracking: presses Escape. */
- (void) pressEscape: (NSTimer *)timer
{
  NSString *escape = [NSString stringWithFormat: @"%C", (unichar)0x1b];

  QuirkProbeEscapePressed = YES;

  [NSApp postEvent: [NSEvent keyEventWithType: NSKeyDown
                                     location: NSZeroPoint
                                modifierFlags: 0
                                    timestamp: 0
                                 windowNumber: [_controlsWindow windowNumber]
                                      context: nil
                                   characters: escape
                  charactersIgnoringModifiers: escape
                                    isARepeat: NO
                                      keyCode: 9]
           atStart: NO];
}

/* Fires if Escape didn't close the menu: close it with a click. */
- (void) closeMenuAfterEscape: (NSTimer *)timer
{
  NSEvent *up = [NSEvent mouseEventWithType: NSLeftMouseUp location: NSMakePoint (-50, -50) modifierFlags: 0
                                  timestamp: 0 windowNumber: 0 context: nil eventNumber: 0 clickCount: 1 pressure: 0];

  QuirkProbeEscapeNeededClick = YES;
  [NSApp postEvent: up atStart: NO];
}

/* The titles of the vertical menus showing, as "File: New, Open | ...". */
static NSString *
QuirkProbeVisibleMenus (void)
{
  NSEnumerator *enumerator = [[NSApp windows] objectEnumerator];
  NSMutableArray *menus = [NSMutableArray array];
  NSWindow *window;

  while ((window = [enumerator nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO)
        {
          [menus addObject: [[menuView menu] title]];
        }
    }
  return [menus componentsJoinedByString: @", "];
}

/* Fires while a menu bar menu is tracking: note what's showing, move the
   pointer off the bar, then click there. */
- (void) inspectMenuBarMenu: (NSTimer *)timer
{
  ASSIGN (QuirkProbeMenuBarOpen, QuirkProbeVisibleMenus ());
  [GSCurrentServer () setMouseLocation: [_controlsWindow convertBaseToScreen: NSMakePoint (850, 20)]
                              onScreen: [[_controlsWindow screen] screenNumber]];
  [self after: 0.2 perform: @selector(clickOffMenuBar:) mode: NSEventTrackingRunLoopMode];
}

- (void) clickOffMenuBar: (NSTimer *)timer
{
  NSPoint point = NSMakePoint (850, 20);
  NSEvent *down = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0
                                    timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil
                                  eventNumber: 0 clickCount: 1 pressure: 1];
  NSEvent *up = [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0
                                  timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil
                                eventNumber: 0 clickCount: 1 pressure: 0];

  [NSApp postEvent: down atStart: NO];
  [NSApp postEvent: up atStart: NO];
}

/* Fires while a pop-up button's menu is tracking: note whether it's
   showing, then click elsewhere to close it. */
- (void) inspectPopUpMenu: (NSTimer *)timer
{
  NSWindow *menuWindow = [[[_popUpButton menu] menuRepresentation] window];

  ASSIGN (QuirkProbeMenuBarOpen, (menuWindow != nil && [menuWindow isVisible]) ? @"menu" : @"");
  [GSCurrentServer () setMouseLocation: [_controlsWindow convertBaseToScreen: NSMakePoint (850, 20)]
                              onScreen: [[_controlsWindow screen] screenNumber]];
  [self after: 0.2 perform: @selector(clickOffMenuBar:) mode: NSEventTrackingRunLoopMode];
}

/* A click on a pop-up button opens its menu and the menu stays open: its
   menu opens on the press, and the release (here already queued) used to
   end the tracking, picking the current item and closing the menu at once
   (when the release came before the tracking, as while the menu's window
   was first made, the menu stayed open: so only from the second click on).
   A click elsewhere closes it and changes nothing. */
- (void) checkPopUpClick
{
  NSRect frame = [_popUpButton convertRect: [_popUpButton bounds] toView: nil];
  NSPoint point = NSMakePoint (NSMidX (frame), NSMidY (frame));
  NSString *before = [_popUpButton titleOfSelectedItem];
  NSMutableArray *opened = [NSMutableArray array];
  NSWindow *menuWindow;
  NSString *detail;
  int i;

  if ([[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeOwnsDisplay"] == NO)
    {
      [self skip: @"popup-click-stays-open" detail: @"moves the pointer: only on the probe's own Xvfb"];
      return;
    }
  for (i = 0; i < 3; i++)
    {
      NSEvent *down = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0
                                        timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil
                                      eventNumber: 0 clickCount: 1 pressure: 1];
      NSEvent *up = [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0
                                      timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 0];

      ASSIGN (QuirkProbeMenuBarOpen, @"");
      [GSCurrentServer () setMouseLocation: [_controlsWindow convertBaseToScreen: point]
                                  onScreen: [[_controlsWindow screen] screenNumber]];
      QuirkProbeWarpSettled ([_controlsWindow convertBaseToScreen: point]);   /* #845: let the async warp land first */
      [self after: 0.3 perform: @selector(inspectPopUpMenu:) mode: NSEventTrackingRunLoopMode];
      [NSApp postEvent: up atStart: NO];
      [_popUpButton mouseDown: down];
      [opened addObject: [QuirkProbeMenuBarOpen length] > 0 ? @"open" : @"closed"];
    }
  menuWindow = [[[_popUpButton menu] menuRepresentation] window];
  detail = [NSString stringWithFormat: @"0.3s after each of 3 clicks: %@; after a click elsewhere: %@, selection %@ -> %@",
    [opened componentsJoinedByString: @", "],
    [menuWindow isVisible] ? @"showing" : @"closed", before, [_popUpButton titleOfSelectedItem]];
  if ([opened containsObject: @"closed"] == NO && [menuWindow isVisible] == NO
    && [before isEqualToString: [_popUpButton titleOfSelectedItem]])
    {
      [self pass: @"popup-click-stays-open" detail: detail];
    }
  else
    {
      [self fail: @"popup-click-stays-open" detail: detail];
    }
}

/* The pop-up list's window sizes while popUpListKeepsSize runs, each
   marked when the list was on screen. */
static NSMutableArray *QuirkProbePopUpListSizes = nil;

- (void) popUpListDidResize: (NSNotification *)notification
{
  NSWindow *window = [notification object];

  [QuirkProbePopUpListSizes addObject: [NSString stringWithFormat: @"%.0fx%.0f%@",
    NSWidth ([window frame]), NSHeight ([window frame]), [window isVisible] ? @" on screen" : @""]];
}

/* Picks an item in the pop-up button's open list and says how the list
   was resized; YES in `resized` when it was resized while on screen. */
- (NSString *) pickInPopUpList: (BOOL *)resized
{
  NSPopUpButtonCell *cell = [_popUpButton cell];
  NSInteger before = [_popUpButton indexOfSelectedItem];
  NSWindow *menuWindow;
  NSString *opened;
  NSString *detail;

  [cell attachPopUpWithFrame: [_popUpButton bounds] inView: _popUpButton];
  menuWindow = [[[_popUpButton menu] menuRepresentation] window];
  opened = [NSString stringWithFormat: @"%.0fx%.0f", NSWidth ([menuWindow frame]), NSHeight ([menuWindow frame])];
  QuirkProbePopUpListSizes = [NSMutableArray array];
  [[NSNotificationCenter defaultCenter] addObserver: self
                                           selector: @selector(popUpListDidResize:)
                                               name: NSWindowDidResizeNotification
                                             object: menuWindow];
  [[_popUpButton menu] performActionForItemAtIndex: (before == 0) ? 1 : 0];
  [[_popUpButton menu] update];
  [[NSNotificationCenter defaultCenter] removeObserver: self
                                                  name: NSWindowDidResizeNotification
                                                object: menuWindow];
  *resized = [[QuirkProbePopUpListSizes componentsJoinedByString: @","] rangeOfString: @"on screen"].location != NSNotFound;
  detail = [NSString stringWithFormat: @"list %@; resizes during the pick: %@",
    opened, [QuirkProbePopUpListSizes count] > 0 ? [QuirkProbePopUpListSizes componentsJoinedByString: @", "] : @"none"];
  QuirkProbePopUpListSizes = nil;
  if ([menuWindow isVisible])
    {
      [cell dismissPopUp];
    }
  [_popUpButton selectItemAtIndex: before];
  return detail;
}

/* Picking an item in a pop-up button's list doesn't resize the list while
   it's on screen on Wayland. -[NSMenu update] sized it down to its own
   width (from the button's) just before it closed; under GNOME on Wayland,
   Mutter freezes an XWayland window's commits on a resize until its next
   paint, and withdrawn first the list never showed again (only its first
   opening did; GNOME/mutter#5080). Elsewhere GNUstep's resize stays, as for
   tool tips. The theme reads WAYLAND_DISPLAY when it sizes the list, so
   the check sets it for the Wayland pick. */
- (void) checkPopUpListKeepsSize
{
  const char *saved = getenv ("WAYLAND_DISPLAY");
  NSString *savedDisplay = (saved != NULL) ? [NSString stringWithUTF8String: saved] : nil;
  NSString *x11Detail;
  NSString *waylandDetail;
  NSString *detail;
  BOOL x11Resized;
  BOOL waylandResized;

  unsetenv ("WAYLAND_DISPLAY");
  x11Detail = [self pickInPopUpList: &x11Resized];
  setenv ("WAYLAND_DISPLAY", "quirk-probe", 1);
  waylandDetail = [self pickInPopUpList: &waylandResized];
  if (savedDisplay != nil)
    {
      setenv ("WAYLAND_DISPLAY", [savedDisplay UTF8String], 1);
    }
  else
    {
      unsetenv ("WAYLAND_DISPLAY");
    }

  detail = [NSString stringWithFormat: @"Wayland: %@; not Wayland: %@", waylandDetail, x11Detail];
  if (waylandResized == NO && x11Resized)
    {
      [self pass: @"popup-list-keeps-size" detail: detail];
    }
  else
    {
      [self fail: @"popup-list-keeps-size" detail: detail];
    }
}

/* Clicks a menu bar title, as a click with the pointer on it: the release
   is already queued when the press is handled. */
/* Presses a menu bar title and holds it: no release follows. */
- (void) pressMenuBar: (NSMenuView *)bar item: (NSInteger)index
{
  NSRect title = [bar convertRect: [bar rectOfItemAtIndex: index] toView: nil];
  NSPoint point = NSMakePoint (NSMidX (title), NSMidY (title));
  NSEvent *down = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0
                                    timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil
                                  eventNumber: 0 clickCount: 1 pressure: 1];

  [GSCurrentServer () setMouseLocation: [_controlsWindow convertBaseToScreen: point]
                              onScreen: [[_controlsWindow screen] screenNumber]];
  QuirkProbeWarpSettled ([_controlsWindow convertBaseToScreen: point]);   /* #845: let the async warp land first */
  [bar mouseDown: down];
}

- (void) clickMenuBar: (NSMenuView *)bar item: (NSInteger)index
{
  NSRect title = [bar convertRect: [bar rectOfItemAtIndex: index] toView: nil];
  NSPoint point = NSMakePoint (NSMidX (title), NSMidY (title));
  NSEvent *down = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0
                                    timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil
                                  eventNumber: 0 clickCount: 1 pressure: 1];
  NSEvent *up = [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0
                                  timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil
                                eventNumber: 0 clickCount: 1 pressure: 0];

  [GSCurrentServer () setMouseLocation: [_controlsWindow convertBaseToScreen: point]
                              onScreen: [[_controlsWindow screen] screenNumber]];
  QuirkProbeWarpSettled ([_controlsWindow convertBaseToScreen: point]);   /* #845: let the async warp land first */
  [NSApp postEvent: up atStart: NO];
  [bar mouseDown: down];
}

/* A click on a menu bar title opens its menu and the menu stays open
   (libs-gui 0.32 closed it on the release: upstream item 8,
   plugins-themes-Adwaita#5); a click elsewhere or Escape closes it. Moves
   the pointer, so only on the probe's own display. */
- (void) checkMenuBarClick
{
  NSMenuView *bar = nil;
  NSEnumerator *enumerator;
  NSView *view;
  NSInteger index;
  NSString *detail;
  NSString *afterClose;

  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle
    || QuirkProbeUsesPrimaryMenu ())
    {
      [self skip: @"menubar-click-opens" detail: @"needs the menu bar (NSWindows95InterfaceStyle, not primary)"];
      return;
    }
  if ([[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeOwnsDisplay"] == NO)
    {
      [self skip: @"menubar-click-opens" detail: @"moves the pointer: only on the probe's own Xvfb"];
      return;
    }
  enumerator = [[[[_controlsWindow contentView] superview] subviews] objectEnumerator];
  while ((view = [enumerator nextObject]) != nil && bar == nil)
    {
      NSMenuView *found = (NSMenuView *)QuirkProbeFindViewOfClass (view, [NSMenuView class]);

      if (found != nil && [found isHorizontal])
        {
          bar = found;
        }
    }
  index = [[NSApp mainMenu] indexOfItemWithTitle: @"File"];
  if (bar == nil || index < 0)
    {
      [self fail: @"menubar-click-opens" detail: @"no menu bar with a File menu"];
      return;
    }

  ASSIGN (QuirkProbeMenuBarOpen, @"");
  [self after: 0.3 perform: @selector(inspectMenuBarMenu:) mode: NSEventTrackingRunLoopMode];
  [self clickMenuBar: bar item: index];
  afterClose = QuirkProbeVisibleMenus ();
  detail = [NSString stringWithFormat: @"0.3s after a click on File: showing \"%@\"; after a click elsewhere: \"%@\"",
    QuirkProbeMenuBarOpen, afterClose];
  if ([QuirkProbeMenuBarOpen isEqualToString: @"File"] && [afterClose length] == 0)
    {
      [self pass: @"menubar-click-opens" detail: detail];
    }
  else
    {
      [self fail: @"menubar-click-opens" detail: detail];
    }

  /* A press alone opens it, as GTK's menu bar does (the theme used to
     hold the press until its release); a click elsewhere closes it. */
  ASSIGN (QuirkProbeMenuBarOpen, @"");
  [self after: 0.3 perform: @selector(inspectMenuBarMenu:) mode: NSEventTrackingRunLoopMode];
  [self pressMenuBar: bar item: index];
  afterClose = QuirkProbeVisibleMenus ();
  detail = [NSString stringWithFormat: @"0.3s into a press on File: showing \"%@\"; after a click elsewhere: \"%@\"",
    QuirkProbeMenuBarOpen, afterClose];
  if ([QuirkProbeMenuBarOpen isEqualToString: @"File"] && [afterClose length] == 0)
    {
      [self pass: @"menubar-press-opens" detail: detail];
    }
  else
    {
      [self fail: @"menubar-press-opens" detail: detail];
    }

  /* The same for the application menu, drawn as ☰ at the bar's end. */
  {
    NSString *name = [[NSProcessInfo processInfo] processName];
    NSMenu *appMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: name]);
    NSMenuItem *appItem = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: name action: NULL keyEquivalent: @""]);

    [appMenu addItemWithTitle: @"Info" action: NULL keyEquivalent: @""];
    [appItem setSubmenu: appMenu];
    [[NSApp mainMenu] insertItem: appItem atIndex: 0];
    [bar sizeToFit];
    ASSIGN (QuirkProbeMenuBarOpen, @"");
    [self after: 0.3 perform: @selector(inspectMenuBarMenu:) mode: NSEventTrackingRunLoopMode];
    [self clickMenuBar: bar item: 0];
    afterClose = QuirkProbeVisibleMenus ();
    detail = [NSString stringWithFormat: @"0.3s after a click on ☰ at x %g: showing \"%@\"; after a click elsewhere: \"%@\"",
      NSMinX ([bar rectOfItemAtIndex: 0]), QuirkProbeMenuBarOpen, afterClose];
    [[NSApp mainMenu] removeItem: appItem];
    [bar sizeToFit];
    if ([QuirkProbeMenuBarOpen isEqualToString: name] && [afterClose length] == 0)
      {
        [self pass: @"menubar-click-opens-app-menu" detail: detail];
      }
    else
      {
        [self fail: @"menubar-click-opens-app-menu" detail: detail];
      }
  }

  /* Escape closes it. */
  {
    NSTimer *fallback = [NSTimer timerWithTimeInterval: 1.5 target: self selector: @selector(closeMenuAfterEscape:)
                                              userInfo: nil repeats: NO];

    NSTimer *escape;

    QuirkProbeEscapeNeededClick = NO;
    QuirkProbeEscapePressed = NO;
    [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
    ASSIGN (QuirkProbeMenuBarOpen, @"");
    escape = [self after: 0.3 perform: @selector(pressEscapeOnMenuBar:) mode: NSEventTrackingRunLoopMode];
    [self clickMenuBar: bar item: index];
    [fallback invalidate];
    [escape invalidate];
    QuirkProbeDropStaleKeys ();
    afterClose = QuirkProbeVisibleMenus ();
    detail = [NSString stringWithFormat: @"showing \"%@\" before Escape; after it: %@, showing \"%@\"",
      QuirkProbeMenuBarOpen,
      QuirkProbeEscapePressed == NO ? @"never pressed (tracking had ended)"
        : QuirkProbeEscapeNeededClick ? @"still tracking (closed by a click)" : @"tracking ended", afterClose];
    if ([QuirkProbeMenuBarOpen isEqualToString: @"File"] && QuirkProbeEscapePressed && QuirkProbeEscapeNeededClick == NO
      && [afterClose length] == 0)
      {
        [self pass: @"menubar-click-escape" detail: detail];
      }
    else
      {
        [self fail: @"menubar-click-escape" detail: detail];
      }
  }

  /* A click on an item of the open menu runs it. Escape's spare release
     (for libs-gui master) is still queued: dispatch it, as the main loop
     would. */
  {
    NSEvent *pending;

    while ((pending = [NSApp nextEventMatchingMask: NSAnyEventMask untilDate: [NSDate distantPast]
                                            inMode: NSDefaultRunLoopMode dequeue: YES]) != nil)
      {
        [NSApp sendEvent: pending];
      }
  }
  {
    NSMenu *fileMenu = [[[NSApp mainMenu] itemAtIndex: index] submenu];
    NSMenuItem *probeItem = [fileMenu addItemWithTitle: @"Probe Item"
                                                action: @selector(menuBarItemPicked:)
                                         keyEquivalent: @""];

    [probeItem setTarget: self];
    QuirkProbeMenuBarItemPicked = NO;
    [self after: 0.3 perform: @selector(clickProbeItem:) mode: NSEventTrackingRunLoopMode];
    [self clickMenuBar: bar item: index];
    afterClose = QuirkProbeVisibleMenus ();
    [fileMenu removeItem: probeItem];
    detail = [NSString stringWithFormat: @"a click on File, then on its item: %@; showing \"%@\" after",
      QuirkProbeMenuBarItemPicked ? @"the item ran" : @"the item didn't run", afterClose];
    if (QuirkProbeMenuBarItemPicked && [afterClose length] == 0)
      {
        [self pass: @"menubar-click-picks" detail: detail];
      }
    else
      {
        [self fail: @"menubar-click-picks" detail: detail];
      }
  }
  [GSCurrentServer () setMouseLocation: NSMakePoint (0, 0) onScreen: [[_controlsWindow screen] screenNumber]];
}

- (void) pressEscapeOnMenuBar: (NSTimer *)timer
{
  ASSIGN (QuirkProbeMenuBarOpen, QuirkProbeVisibleMenus ());
  [self pressEscape: timer];
}

- (void) menuBarItemPicked: (id)sender
{
  QuirkProbeMenuBarItemPicked = YES;
}

/* Fires while File is open from a click: point at its probe item, then
   click it. */
- (void) clickProbeItem: (NSTimer *)timer
{
  NSEnumerator *enumerator = [[NSApp windows] objectEnumerator];
  NSWindow *window;

  while ((window = [enumerator nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);
      NSInteger item = [[menuView menu] indexOfItemWithTitle: @"Probe Item"];

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO && item >= 0)
        {
          NSRect rect = [menuView convertRect: [menuView rectOfItemAtIndex: item] toView: nil];
          NSPoint point = NSMakePoint (NSMidX (rect), NSMidY (rect));

          [GSCurrentServer () setMouseLocation: [window convertBaseToScreen: point]
                                      onScreen: [[window screen] screenNumber]];
          ASSIGN (QuirkProbeMenuBarItemWindow, window);
          ASSIGN (QuirkProbeMenuBarItemPoint, [NSValue valueWithPoint: point]);
          [self after: 0.2 perform: @selector(clickPointedItem:) mode: NSEventTrackingRunLoopMode];
          return;
        }
    }
  /* Not open: end the tracking. */
  [self clickOffMenuBar: timer];
}

- (void) clickPointedItem: (NSTimer *)timer
{
  NSPoint point = [QuirkProbeMenuBarItemPoint pointValue];
  NSInteger number = [QuirkProbeMenuBarItemWindow windowNumber];

  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0
                                      timestamp: 0 windowNumber: number context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 1]
           atStart: NO];
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0
                                      timestamp: 0 windowNumber: number context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 0]
           atStart: NO];
  DESTROY (QuirkProbeMenuBarItemWindow);
}

/* Fires while the ☰'s menu is tracking: note the vertical menu that's
   showing, then close it with a click outside. */
- (void) inspectPrimaryMenu: (NSTimer *)timer
{
  NSEnumerator *enumerator = [[NSApp windows] objectEnumerator];
  NSWindow *window;
  NSEvent *up, *down;

  while ((window = [enumerator nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO)
        {
          NSEnumerator *items = [[[menuView menu] itemArray] objectEnumerator];
          NSMenuItem *item;

          QuirkProbePrimaryFrame = [window frame];
          [self saveWindow: window named: @"primary-menu"];
          while ((item = [items nextObject]) != nil)
            {
              [QuirkProbePrimaryTitles addObject: [item isSeparatorItem] ? @"--" : [item title]];
            }
        }
    }
  /* A click on the window, clear of the menu, as a user closes it. */
  up = [NSEvent mouseEventWithType: NSLeftMouseUp location: NSMakePoint (5, 5) modifierFlags: 0
                         timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil eventNumber: 0
                        clickCount: 1 pressure: 0];
  down = [NSEvent mouseEventWithType: NSLeftMouseDown location: NSMakePoint (5, 5) modifierFlags: 0
                           timestamp: 0 windowNumber: [_controlsWindow windowNumber] context: nil eventNumber: 0
                          clickCount: 1 pressure: 1];
  [NSApp postEvent: down atStart: NO];
  [NSApp postEvent: up atStart: NO];
}

/* Overnight #653: keys and the ☰ menu (#2417 K1, K2, A1, and F10). A
   window of its own with a text field holding the keys and ☰. */
static BOOL QuirkProbeKeysMenuSeen = NO;
/* When keysOpenMenuOf:'s closing click comes if nothing else closed it. */
static NSTimeInterval QuirkProbeKeysFallback = 1.5;
static NSInteger QuirkProbeKeysWindowNumber = 0;

static void
QuirkProbePostKey (NSString *characters, unsigned short keyCode)
{
  [NSApp postEvent: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0
                                    timestamp: 0 windowNumber: QuirkProbeKeysWindowNumber context: nil
                                   characters: characters charactersIgnoringModifiers: characters
                                    isARepeat: NO keyCode: keyCode]
           atStart: NO];
}

static BOOL
QuirkProbeVerticalMenuShowing (void)
{
  NSEnumerator *e = [[NSApp windows] objectEnumerator];
  NSWindow *window;

  while ((window = [e nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO)
        return YES;
    }
  return NO;
}

/* In the tracking loop: what's showing, then keys. */
- (void) keysDownThenEscape: (NSTimer *)timer
{
  QuirkProbeKeysMenuSeen = QuirkProbeVerticalMenuShowing ();
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

- (void) keysLetterThenEscape: (NSTimer *)timer
{
  QuirkProbeKeysMenuSeen = QuirkProbeVerticalMenuShowing ();
  QuirkProbePostKey (@"x", 53);
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

- (void) keysEscapeOnly: (NSTimer *)timer
{
  QuirkProbeKeysMenuSeen = QuirkProbeVerticalMenuShowing ();
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

/* If keys didn't close the menu: a click on the window, clear of the
   menu, as a user would (a windowless release can be taken for the
   theme's spare one). Repeats until tracking ends. */
- (void) keysCloseByClick: (NSTimer *)timer
{
  NSPoint point = NSMakePoint (5, 5);

  QuirkProbeEscapeNeededClick = YES;
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0 timestamp: 0
                                   windowNumber: QuirkProbeKeysWindowNumber context: nil eventNumber: 0 clickCount: 1 pressure: 1]
           atStart: NO];
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0 timestamp: 0
                                   windowNumber: QuirkProbeKeysWindowNumber context: nil eventNumber: 0 clickCount: 1 pressure: 0]
           atStart: NO];
}

/* As the application's loop would after tracking: what was left queued
   goes out. */
static void
QuirkProbeDispatchQueued (void)
{
  NSEvent *event;
  int n = 0;

  while (n++ < 50 && (event = [NSApp nextEventMatchingMask: NSAnyEventMask untilDate: [NSDate distantPast]
                                                  inMode: NSDefaultRunLoopMode dequeue: YES]) != nil)
    {
      [NSApp sendEvent: event];
    }
}

/* Opens ☰ with a click; `selector` runs 0.3 s into tracking; a click at
   1.5 s closes it if nothing else did. Returns whether the click was
   needed. */
- (BOOL) keysOpenMenuOf: (NSView *)button in: (NSWindow *)window then: (SEL)selector
{
  NSRect inWindow = [button convertRect: [button bounds] toView: nil];
  NSPoint point = NSMakePoint (NSMaxX (inWindow) - 23, NSMidY (inWindow));
  NSEvent *click = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0 timestamp: 0
                                  windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1];
  NSTimer *step, *fallback;

  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0 timestamp: 0
                                   windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 0]
           atStart: NO];
  QuirkProbeEscapeNeededClick = NO;
  QuirkProbeKeysMenuSeen = NO;
  step = [self after: 0.3 perform: selector mode: NSEventTrackingRunLoopMode];
  fallback = [NSTimer timerWithTimeInterval: QuirkProbeKeysFallback target: self selector: @selector(keysCloseByClick:)
                                   userInfo: nil repeats: YES];
  [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
  [button mouseDown: click];
  [fallback invalidate];
  [step invalidate];
  return QuirkProbeEscapeNeededClick;
}

/* ☰'s ticks: the theme draws a ticked item's mark in the accent, unless
   the app gave the item an image of its own. ☰ shows copies of the menu
   bar's items, so a copy must still count as using the default mark.
   Rows in ☰ (the menu bar's top level): on, mixed, and on with a custom
   (magenta) image; a submenu's on row, opened with Down and Right. Each
   row's state column is classified: accent, darker than the row (libs-gui's
   black image) or magenta. */
static NSMutableDictionary *QuirkProbeTickRows;

static NSMenuView *
QuirkProbeVisibleMenuViewWithItem (NSString *title)
{
  NSEnumerator *e = [[NSApp windows] objectEnumerator];
  NSWindow *window;

  while ((window = [e nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO
        && [[menuView menu] indexOfItemWithTitle: title] >= 0)
        return menuView;
    }
  return nil;
}

static void
QuirkProbeClassifyTick (NSMenuView *menuView, NSString *title)
{
  NSInteger index = [[menuView menu] indexOfItemWithTitle: title];
  NSBitmapImageRep *rep;
  NSRect row;
  NSUInteger bg[3], px[3], accent = 0, dark = 0, magenta = 0;
  NSInteger x, y, bgSum;
  CGFloat stateColumn = 26, inset = 2, edge = 6;

  if (index < 0)
    return;
  /* The window's frame, so the menu's background is under the row. */
  {
    NSView *frameView = [[[menuView window] contentView] superview];
    CGFloat scale;

    rep = QuirkProbeRender (frameView);
    row = [frameView convertRect: [menuView rectOfItemAtIndex: index] fromView: menuView];
    /* In the image's pixels: y from the top. */
    if ([frameView isFlipped] == NO)
      row.origin.y = NSHeight ([frameView bounds]) - NSMaxY (row);
    /* The cached image is in device pixels: at a scale factor, the row's
       points cover pixelsWide / width as many pixels. */
    scale = (NSWidth ([frameView bounds]) > 0.0) ? [rep pixelsWide] / NSWidth ([frameView bounds]) : 1.0;
    row = NSMakeRect (NSMinX (row) * scale, NSMinY (row) * scale, NSWidth (row) * scale, NSHeight (row) * scale);
    stateColumn = 26 * scale;
    inset = 2 * scale;
    edge = 6 * scale;
  }
  QuirkProbePixelAt (rep, (NSInteger)(NSMaxX (row) - edge), (NSInteger)NSMidY (row), bg);
  bgSum = bg[0] + bg[1] + bg[2];
  /* The state column: the row's first 26 pt (a submenu's label
     starts at 28). Darker than the row and
     neutral is libs-gui's black image; the accent's anti-aliased edges on a
     light row aren't. */
  for (y = (NSInteger)(NSMinY (row) + inset); y < (NSInteger)(NSMaxY (row) - inset); y++)
    for (x = (NSInteger)NSMinX (row); x < (NSInteger)(NSMinX (row) + stateColumn); x++)
      {
        NSInteger r, g, b;

        QuirkProbePixelAt (rep, x, y, px);
        r = px[0]; g = px[1]; b = px[2];
        if (r > 180 && b > 180 && g < 100)
          magenta++;
        else if (b - r > 50 && b > 120)
          accent++;
        else if (r + g + b < bgSum - 60 && labs (r - b) < 30 && labs (g - b) < 30)
          dark++;  /* neutral: libs-gui's image, not the accent's edge */
      }
  [QuirkProbeTickRows setObject: [NSString stringWithFormat: @"accent %lu, dark %lu, magenta %lu",
                                   (unsigned long)accent, (unsigned long)dark, (unsigned long)magenta]
                         forKey: title];
}

- (void) ticksInspectSubmenu: (NSTimer *)timer
{
  NSMenuView *sub = QuirkProbeVisibleMenuViewWithItem (@"Sub tick");

  if (sub != nil)
    QuirkProbeClassifyTick (sub, @"Sub tick");
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

- (void) ticksInspect: (NSTimer *)timer
{
  NSMenuView *primary = QuirkProbeVisibleMenuViewWithItem (@"Probe Ticks");
  NSInteger i, downs;

  QuirkProbeKeysMenuSeen = (primary != nil);
  if (primary == nil)
    {
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  QuirkProbeClassifyTick (primary, @"Tick on");
  QuirkProbeClassifyTick (primary, @"Tick mixed");
  QuirkProbeClassifyTick (primary, @"Tick custom");
  /* Down to "Probe Ticks" (from nothing highlighted, the first Down
     highlights the first row), then Right into its submenu. */
  downs = [[primary menu] indexOfItemWithTitle: @"Probe Ticks"] + 1;
  for (i = 0; i < downs; i++)
    QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSRightArrowFunctionKey], 114);
  [self after: 0.5 perform: @selector(ticksInspectSubmenu:) mode: NSEventTrackingRunLoopMode];
}

- (void) checkPrimaryMenuTicks
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSMenu *appMenu = [[mainMenu itemAtIndex: 0] submenu];
  NSMenuItem *on, *mixed, *custom, *ticksItem, *sub, *plain;
  NSMenu *ticksMenu;
  NSWindow *window;
  NSView *button;
  NSString *names[4] = { @"Tick on", @"Tick mixed", @"Sub tick", @"Tick custom" };
  NSMutableArray *parts = [NSMutableArray array];
  BOOL ok = YES;
  int i;

  if (QuirkProbeUsesPrimaryMenu () == NO)
    {
      [self skip: @"menu-ticks" detail: @"needs -GnomeThemeMenuStyle primary"];
      return;
    }
  if (appMenu == nil)
    {
      [self skip: @"menu-ticks" detail: @"no application menu"];
      return;
    }
  on = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Tick on" action: @selector(noteMenuTick:) keyEquivalent: @""]);
  mixed = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Tick mixed" action: @selector(noteMenuTick:) keyEquivalent: @""]);
  custom = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Tick custom" action: @selector(noteMenuTick:) keyEquivalent: @""]);
  [on setState: NSOnState];
  [mixed setState: NSMixedState];
  [custom setOnStateImage: [self magentaImage]];
  [custom setState: NSOnState];
  /* At the menu bar's top level: ☰ shows copies of those. */
  [mainMenu addItem: on];
  [mainMenu addItem: mixed];
  [mainMenu addItem: custom];
  ticksMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Probe Ticks"]);
  plain = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Sub first" action: @selector(noteMenuTick:) keyEquivalent: @""]);
  sub = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Sub tick" action: @selector(noteMenuTick:) keyEquivalent: @""]);
  [sub setState: NSOnState];
  [ticksMenu addItem: plain];
  [ticksMenu addItem: sub];
  ticksItem = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Probe Ticks" action: NULL keyEquivalent: @""]);
  [ticksItem setSubmenu: ticksMenu];
  [mainMenu addItem: ticksItem];

  window = [self windowWithFrame: NSMakeRect (100, 200, 420, 220) title: @"QuirkProbe Menu Ticks"];
  [window makeKeyAndOrderFront: nil];
  [window display];
  QuirkProbeKeysWindowNumber = [window windowNumber];
  button = QuirkProbePrimaryButtonIn ([[window contentView] superview]);
  ASSIGN (QuirkProbeTickRows, [NSMutableDictionary dictionary]);
  if (button != nil)
    {
      QuirkProbeDropStaleKeys ();
      [self keysOpenMenuOf: button in: window then: @selector(ticksInspect:)];
      QuirkProbeDispatchQueued ();
    }
  [mainMenu removeItem: on];
  [mainMenu removeItem: mixed];
  [mainMenu removeItem: custom];
  [mainMenu removeItem: ticksItem];
  [window orderOut: nil];
  if (button == nil)
    {
      [self skip: @"menu-ticks" detail: @"no ☰ in the window"];
      return;
    }
  for (i = 0; i < 4; i++)
    {
      NSString *found = [QuirkProbeTickRows objectForKey: names[i]];
      NSInteger accent = 0, dark = 0, magenta = 0;

      if (found == nil)
        {
          [parts addObject: [NSString stringWithFormat: @"%@: not shown", names[i]]];
          ok = NO;
          continue;
        }
      sscanf ([found UTF8String], "accent %ld, dark %ld, magenta %ld", &accent, &dark, &magenta);
      [parts addObject: [NSString stringWithFormat: @"%@: %@", names[i], found]];
      if (i < 3 && (accent < 4 || dark >= accent || magenta > 0))
        ok = NO;
      if (i == 3 && (magenta < 10 || accent > 0))
        ok = NO;
    }
  if (ok)
    [self pass: @"menu-ticks" detail: [NSString stringWithFormat: @"want the accent mark on, mixed and in a submenu, the app's own image kept: %@",
      [parts componentsJoinedByString: @"; "]]];
  else
    [self fail: @"menu-ticks" detail: [NSString stringWithFormat: @"want the accent mark on, mixed and in a submenu, the app's own image kept: %@",
      [parts componentsJoinedByString: @"; "]]];
}

- (void) noteMenuTick: (id)sender
{
}

/* Goal 3020: ☰'s copies and state.
   - An item with an off image of the app's own (magenta), off: ☰ shows it.
   - An item set mixed, then on, then off, ☰ opened after each: the copy
     shows that state's mark each time (accent dash, accent tick, none).
   - While ☰ is open the app turns an original item off (a synthetic
     target, as a model change would): what the open copy shows.
   - Return on a ☰ row whose action toggles [sender state], as many apps'
     do: whether the app's own item (the original) changed. */
static NSInteger QuirkProbeTickToggles = 0;
static NSMenuItem *QuirkProbeTickLive = nil;      /* the original changed while open */
static NSString *QuirkProbeTickLiveSeen = nil;

- (void) record: (BOOL)ok name: (NSString *)name detail: (NSString *)detail
{
  if (ok)
    [self pass: name detail: detail];
  else
    [self fail: name detail: detail];
}

- (void) toggleMenuTick: (id)sender
{
  QuirkProbeTickToggles++;
  [sender setState: [sender state] == NSOnState ? NSOffState : NSOnState];
}

- (void) ticksInspectOne: (NSTimer *)timer
{
  NSString *title = [timer userInfo] != nil ? [timer userInfo] : @"Tick state";
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (@"Tick state");

  if (view != nil)
    QuirkProbeClassifyTick (view, @"Tick state");
  if (view != nil)
    QuirkProbeClassifyTick (view, @"Tick offimg");
  QuirkProbeKeysMenuSeen = (view != nil);
  (void)title;
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

- (void) ticksChangeWhileOpen: (NSTimer *)timer
{
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (@"Tick state");

  QuirkProbeKeysMenuSeen = (view != nil);
  if (view == nil)
    {
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  [QuirkProbeTickLive setState: NSOffState];
  [view setNeedsDisplay: YES];
  [view display];
  QuirkProbeClassifyTick (view, @"Tick state");
  {
    NSMenuItem *copy = (NSMenuItem *)[[view menu] itemAtIndex: [[view menu] indexOfItemWithTitle: @"Tick state"]];

    ASSIGN (QuirkProbeTickLiveSeen, ([NSString stringWithFormat: @"copy's state %ld, %@",
      (long)[copy state], [QuirkProbeTickRows objectForKey: @"Tick state"]]));
  }
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

static NSString *QuirkProbeTickHighlightAfter = nil;

/* Stretch: the keys' row, then the open copy's state changes (as an
   app's -validateMenuItem: or a model change would, through libs-gui's
   -itemChanged:): is the row still highlighted? */
- (void) ticksStateKeepsHighlight: (NSTimer *)timer
{
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (@"Tick state");
  NSInteger row, before, after;
  NSMenuItem *copy;

  QuirkProbeKeysMenuSeen = (view != nil);
  if (view == nil)
    {
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  row = [[view menu] indexOfItemWithTitle: @"Tick state"];
  copy = (NSMenuItem *)[[view menu] itemAtIndex: row];
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
  [[NSRunLoop currentRunLoop] runMode: NSEventTrackingRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.1]];
  [view setHighlightedItemIndex: row];
  before = [view highlightedItemIndex];
  [copy setState: [copy state] == NSOnState ? NSOffState : NSOnState];
  [view display];
  after = [view highlightedItemIndex];
  ASSIGN (QuirkProbeTickHighlightAfter, ([NSString stringWithFormat: @"row %ld highlighted, %ld after the copy's state changed", (long)before, (long)after]));
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

- (void) ticksChooseToggle: (NSTimer *)timer
{
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (@"Tick toggle");

  QuirkProbeKeysMenuSeen = (view != nil);
  if (view == nil)
    {
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  /* Down to the row with the keys, then Return (F-M3 runs it after the
     menu closes). Set directly, the highlight raced libs-gui's tracking,
     which gives it to the pointer until a key is pressed. */
  {
    NSInteger index = [[view menu] indexOfItemWithTitle: @"Tick toggle"], k;

    for (k = 0; k <= index; k++)
      {
        NSMenuItem *row = (NSMenuItem *)[[view menu] itemAtIndex: k];

        if ([row isSeparatorItem] == NO && [row isEnabled])
          QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
      }
  }
  QuirkProbePostKey (@"\r", 36);
}


/* Goal 3020 follow-up (lead #8615045): ☰ runs an action with the copy
   as its sender. Each case uses fresh items at the menu bar's top level
   (or in a submenu) and chooses one with Return in ☰ (or dismisses it):
   - sender: the action toggles [sender state]: the app's item turns on;
   - original: the action sets the app's own item (mixed), not the sender:
     it stays mixed;
   - conflict: the action turns the sender on and the app's item mixed:
     the app's change stays;
   - validated: -validateMenuItem: sets the item it's given on (the copy),
     the action changes nothing: the app's item stays off;
   - disabled: -validateMenuItem: says NO: nothing runs, it stays off;
   - cancelled: the row highlighted, then Escape: nothing runs;
   - removed / replaced: the action takes the app's item out of the menu
     (or puts a new one in its place), then toggles the sender: neither
     is changed;
   - nested: a submenu's item toggled through ☰'s submenu: the app's
     submenu item turns on;
   - reopen: after the sender case ☰ shows the tick for it. */
static NSMenuItem *QuirkProbeSyncOriginal = nil;
static NSInteger QuirkProbeSyncRuns = 0;
static NSString *QuirkProbeSyncTitle = nil;
static NSString *QuirkProbeSyncParent = nil;
static BOOL QuirkProbeSyncCancel = NO;
/* Lifetime cases (lead #8616383): how the row is chosen and what follows.
   0: Down keys and Return; 1: a click on the row (the pointer moved there
   first); 2: Return, then a second click on ☰ queued straight after it,
   so ☰ opens again before the item Return chose has run; 3: Return, then
   the run that the theme queued is cancelled, so the item never runs. */
static NSInteger QuirkProbeSyncMode = 0;
static NSMenuItem *QuirkProbeSyncCopy = nil;    /* ☰'s copy of the row */
static NSView *QuirkProbeSyncButton = nil;      /* not retained */
static NSWindow *QuirkProbeSyncWindow = nil;    /* not retained */
static BOOL QuirkProbeSyncSecondSeen = NO;
static BOOL QuirkProbeSyncPendingLive = NO;    /* the link, as ☰ closed */
static BOOL QuirkProbeSyncAfterLive = NO;      /* the link, once all has run */
static NSString *QuirkProbeSyncNote = nil;   /* what the case saw in ☰ */
static NSInteger QuirkProbeSyncDowns = 0;

- (BOOL) validateMenuItem: (NSMenuItem *)item
{
  if ([[item title] isEqualToString: @"Sync disabled"])
    return NO;
  if ([[item title] isEqualToString: @"Sync validated"])
    [item setState: NSOnState];
  return YES;
}

- (void) syncToggleSender: (id)sender
{
  QuirkProbeSyncRuns++;
  [sender setState: [sender state] == NSOnState ? NSOffState : NSOnState];
}

- (void) syncSetOriginal: (id)sender
{
  QuirkProbeSyncRuns++;
  [QuirkProbeSyncOriginal setState: NSMixedState];
}

- (void) syncConflict: (id)sender
{
  QuirkProbeSyncRuns++;
  [sender setState: NSOnState];
  [QuirkProbeSyncOriginal setState: NSMixedState];
}

- (void) syncNothing: (id)sender
{
  QuirkProbeSyncRuns++;
}

- (void) syncRemove: (id)sender
{
  QuirkProbeSyncRuns++;
  [[QuirkProbeSyncOriginal menu] removeItem: QuirkProbeSyncOriginal];
  [sender setState: NSOnState];
}

- (void) syncReplace: (id)sender
{
  NSMenu *menu = [QuirkProbeSyncOriginal menu];
  NSInteger index = [menu indexOfItem: QuirkProbeSyncOriginal];
  NSMenuItem *fresh = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: [QuirkProbeSyncOriginal title]
                                                               action: @selector(syncReplace:) keyEquivalent: @""]);

  QuirkProbeSyncRuns++;
  if (index >= 0)
    {
      [menu removeItemAtIndex: index];
      [menu insertItem: fresh atIndex: index];
    }
  [sender setState: NSOnState];
}

- (void) syncChooseChild: (NSTimer *)timer
{
  NSMenuView *sub = QuirkProbeVisibleMenuViewWithItem (QuirkProbeSyncTitle);

  if (sub == nil)
    {
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  /* From its first row (Sync first) down to it. */
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
  QuirkProbePostKey (QuirkProbeSyncCancel ? [NSString stringWithFormat: @"%C", (unichar)0x1b] : @"\r",
                     QuirkProbeSyncCancel ? 9 : 36);
}

/* In ☰: the row (or its submenu's), then Return (or Escape). */
- (void) syncChoose: (NSTimer *)timer
{
  NSString *rowTitle = QuirkProbeSyncParent != nil ? QuirkProbeSyncParent : QuirkProbeSyncTitle;
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (rowTitle);
  NSInteger index;

  QuirkProbeKeysMenuSeen = (view != nil);
  if (view == nil)
    {
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  index = [[view menu] indexOfItemWithTitle: rowTitle];
  ASSIGN (QuirkProbeSyncCopy, [[view menu] itemAtIndex: index]);
  if (QuirkProbeSyncMode == 1)
    {
      /* The pointer onto the row (libs-gui's tracking reads where it is),
         then a press and release there. */
      NSRect row = [view rectOfItemAtIndex: index];
      NSPoint inWindow = [view convertPoint: NSMakePoint (NSMidX (row), NSMidY (row)) toView: nil];

      [GSCurrentServer () setMouseLocation: [[view window] convertBaseToScreen: inWindow]
                                  onScreen: [[[view window] screen] screenNumber]];
      ASSIGN (QuirkProbeSyncNote, ([NSString stringWithFormat: @"click at %@ in a menu window %@",
        NSStringFromPoint ([[view window] convertBaseToScreen: inWindow]), NSStringFromRect ([[view window] frame])]));
      [self after: 0.3 perform: @selector(syncClickRow:) mode: NSEventTrackingRunLoopMode];
      return;
    }
  /* Down to it with the keys (from nothing, the first Down goes to the
     first row that can be chosen): setting the highlight directly would
     race libs-gui's tracking, which gives it back to the pointer until a
     key has been pressed. Every key is queued in order. */
  {
    NSInteger k, downs = 0;

    for (k = 0; k <= index; k++)
      {
        NSMenuItem *row = (NSMenuItem *)[[view menu] itemAtIndex: k];

        if ([row isSeparatorItem] == NO && [row isEnabled])
          downs++;
      }
    /* The keys skip a disabled row: highlighted directly, Return on it
       must run nothing either way. */
    if ([(NSMenuItem *)[[view menu] itemAtIndex: index] isEnabled] == NO)
      {
        downs = 0;
        [view setHighlightedItemIndex: index];
      }
    for (k = 0; k < downs; k++)
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
    QuirkProbeSyncDowns = downs;
  }
  ASSIGN (QuirkProbeSyncNote, ([NSString stringWithFormat: @"row %ld of %ld, %ld Down, pointer %@, menu window %@",
    (long)index, (long)[[view menu] numberOfItems], (long)QuirkProbeSyncDowns,
    NSStringFromPoint ([NSEvent mouseLocation]), NSStringFromRect ([[view window] frame])]));
  if (QuirkProbeSyncParent != nil)
    {
      /* With the keys, as a user would: Right opens it at its first row. */
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSRightArrowFunctionKey], 114);
      [self after: 0.3 perform: @selector(syncChooseChild:) mode: NSEventTrackingRunLoopMode];
      return;
    }
  QuirkProbePostKey (QuirkProbeSyncCancel ? [NSString stringWithFormat: @"%C", (unichar)0x1b] : @"\r",
                     QuirkProbeSyncCancel ? 9 : 36);
}

- (void) syncClickRow: (NSTimer *)timer
{
  NSWindow *menuWindow = [[QuirkProbeVisibleMenuViewWithItem (QuirkProbeSyncTitle) window] retain];
  NSPoint point = [menuWindow mouseLocationOutsideOfEventStream];

  if (menuWindow == nil)
    {
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0 timestamp: 0
                                   windowNumber: [menuWindow windowNumber] context: nil eventNumber: 0
                                     clickCount: 1 pressure: 1]
           atStart: NO];
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0 timestamp: 0
                                   windowNumber: [menuWindow windowNumber] context: nil eventNumber: 0
                                     clickCount: 1 pressure: 0]
           atStart: NO];
  RELEASE (menuWindow);
}

/* In the second ☰ (case 2): note it opened, and close it. */
- (void) syncSecondEscape: (NSTimer *)timer
{
  if (QuirkProbeVerticalMenuShowing ())
    {
      QuirkProbeSyncSecondSeen = YES;
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
    }
}

/* Whether ☰'s links are still live after the case: an action's will- and
   did-send notifications for the old copy, with the copy's state changed
   between them. If the original takes the change, an observer and the
   copy's link outlived ☰. The original is put back. */
static BOOL
QuirkProbeSyncLinkOutlived (NSMenuItem *copy, NSMenuItem *original)
{
  NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
  NSDictionary *info;
  NSInteger before, copyBefore;
  BOOL outlived;

  if (copy == nil || original == nil)
    return NO;
  info = [NSDictionary dictionaryWithObject: copy forKey: @"MenuItem"];
  before = [original state];
  copyBefore = [copy state];
  [nc postNotificationName: NSMenuWillSendActionNotification object: nil userInfo: info];
  [copy setState: copyBefore == NSOnState ? NSOffState : NSOnState];
  [nc postNotificationName: NSMenuDidSendActionNotification object: nil userInfo: info];
  outlived = ([original state] != before);
  [original setState: before];
  [copy setState: copyBefore];
  return outlived;
}

/* One case: `item` (titled `title`) added at the top level, or in a
   submenu titled `parent`; chosen (or dismissed) in ☰. Returns the
   original's state after, as the app sees it. */
- (NSInteger) syncCase: (NSMenuItem *)item parent: (NSString *)parent cancel: (BOOL)cancel
                window: (NSWindow *)window button: (NSView *)button
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSMenuItem *holder = nil;
  NSInteger state;

  if (parent != nil)
    {
      NSMenu *sub = AUTORELEASE ([[NSMenu alloc] initWithTitle: parent]);

      [sub addItemWithTitle: @"Sync first" action: @selector(syncNothing:) keyEquivalent: @""];
      [sub addItem: item];
      holder = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: parent action: NULL keyEquivalent: @""]);
      [holder setSubmenu: sub];
      [mainMenu addItem: holder];
    }
  else
    [mainMenu addItem: item];
  ASSIGN (QuirkProbeSyncOriginal, item);
  ASSIGN (QuirkProbeSyncTitle, [item title]);
  ASSIGN (QuirkProbeSyncParent, parent);
  QuirkProbeSyncCancel = cancel;
  QuirkProbeSyncRuns = 0;
  QuirkProbeSyncButton = button;
  QuirkProbeSyncWindow = window;
  QuirkProbeSyncSecondSeen = NO;
  DESTROY (QuirkProbeSyncCopy);
  ASSIGN (QuirkProbeSyncNote, @"menu not seen");
  QuirkProbeDropStaleKeys ();
  [self keysOpenMenuOf: button in: window then: @selector(syncChoose:)];
  QuirkProbeSyncPendingLive = QuirkProbeSyncLinkOutlived (QuirkProbeSyncCopy, item);
  if (QuirkProbeSyncMode == 3)
    {
      /* What the theme queued to run the chosen item is cancelled, as an
         application quitting or tearing its run loop down would. */
      Class runner = NSClassFromString (@"GnomeThemeMenuEscape");

      if (runner != Nil)
        [[NSRunLoop currentRunLoop] cancelPerformSelectorsWithTarget: runner];
    }
  if (QuirkProbeSyncMode == 2)
    {
      /* A quick second click on ☰, queued once the first ☰ has closed and
         before the run loop gets to the item Return chose: the
         application takes queued events first. */
      NSRect inWindow = [button convertRect: [button bounds] toView: nil];
      NSPoint point = NSMakePoint (NSMaxX (inWindow) - 23, NSMidY (inWindow));
      NSTimer *second;

      [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0 timestamp: 0
                                       windowNumber: [window windowNumber] context: nil eventNumber: 0
                                         clickCount: 1 pressure: 1]
               atStart: NO];
      [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0 timestamp: 0
                                       windowNumber: [window windowNumber] context: nil eventNumber: 0
                                         clickCount: 1 pressure: 0]
               atStart: NO];
      second = [NSTimer timerWithTimeInterval: 0.3 target: self selector: @selector(syncSecondEscape:)
                                     userInfo: nil repeats: YES];

      [[NSRunLoop currentRunLoop] addTimer: second forMode: NSEventTrackingRunLoopMode];
      QuirkProbeDispatchQueued ();
      [second invalidate];
    }
  QuirkProbeDispatchQueued ();
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.3]];
  if (QuirkProbeSyncMode == 1)
    {
      /* The pointer back off the menus. */
      [GSCurrentServer () setMouseLocation: [window convertBaseToScreen: NSMakePoint (-200, -200)]
                                  onScreen: [[window screen] screenNumber]];
    }
  state = [item state];
  /* While the original is still in its menu (the link needs that). */
  QuirkProbeSyncAfterLive = QuirkProbeSyncLinkOutlived (QuirkProbeSyncCopy, item);
  if (holder != nil)
    [mainMenu removeItem: holder];
  else
    {
      /* The case may have replaced it: take out whatever has its title. */
      NSInteger index;

      while ((index = [mainMenu indexOfItemWithTitle: [item title]]) >= 0)
        [mainMenu removeItemAtIndex: index];
    }
  return state;
}

static NSMenuItem *
QuirkProbeSyncItem (NSString *title, SEL action, NSInteger state)
{
  NSMenuItem *item = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: title action: action keyEquivalent: @""]);

  /* Changed once, so libs-gui keeps a state column for it. */
  [item setState: NSOnState];
  [item setState: state];
  return item;
}

static NSString *
QuirkProbeStateName (NSInteger state)
{
  return state == NSOnState ? @"on" : (state == NSMixedState ? @"mixed" : @"off");
}

- (void) checkPrimaryMenuStateSync
{
  NSWindow *window;
  NSView *button;
  NSMenuItem *item;
  NSInteger state, runs;

  if (QuirkProbeUsesPrimaryMenu () == NO)
    {
      [self skip: @"menu-state" detail: @"needs -GnomeThemeMenuStyle primary"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (100, 200, 420, 220) title: @"QuirkProbe Menu State"];
  [window makeKeyAndOrderFront: nil];
  [window display];
  QuirkProbeKeysWindowNumber = [window windowNumber];
  button = QuirkProbePrimaryButtonIn ([[window contentView] superview]);
  if (button == nil)
    {
      [window orderOut: nil];
      [self skip: @"menu-state" detail: @"no ☰ in the window"];
      return;
    }

#define SYNC_CHECK(ident, ok, fmt, ...) \
  [self record: (ok) name: ident detail: [NSString stringWithFormat: @"%@ [%@]", [NSString stringWithFormat: fmt, __VA_ARGS__], QuirkProbeSyncNote]]

  item = QuirkProbeSyncItem (@"Sync toggle", @selector(syncToggleSender:), NSOffState);
  state = [self syncCase: item parent: nil cancel: NO window: window button: button];
  runs = QuirkProbeSyncRuns;
  SYNC_CHECK (@"menu-state-sender", runs == 1 && state == NSOnState,
              @"the action toggles [sender state] (the copy): ran %ld time(s); the app's item is %@ (want on)",
              (long)runs, QuirkProbeStateName (state));

  /* Reopen: ☰'s new copy of the (now on) item shows the tick. */
  [[NSApp mainMenu] addItem: item];
  ASSIGN (QuirkProbeTickRows, [NSMutableDictionary dictionary]);
  QuirkProbeDropStaleKeys ();
  [self keysOpenMenuOf: button in: window then: @selector(syncReopenInspect:)];
  QuirkProbeDispatchQueued ();
  [[NSApp mainMenu] removeItem: item];
  {
    NSString *found = [QuirkProbeTickRows objectForKey: @"Sync toggle"];
    long accent = 0, dark = 0, magenta = 0;

    if (found != nil)
      sscanf ([found UTF8String], "accent %ld, dark %ld, magenta %ld", &accent, &dark, &magenta);
    SYNC_CHECK (@"menu-state-reopen", state == NSOnState && accent >= 4 && dark == 0,
                @"☰ reopened after the toggle: want the accent tick: %@", found != nil ? found : @"not shown");
  }

  item = QuirkProbeSyncItem (@"Sync original", @selector(syncSetOriginal:), NSOffState);
  state = [self syncCase: item parent: nil cancel: NO window: window button: button];
  SYNC_CHECK (@"menu-state-original-only", QuirkProbeSyncRuns == 1 && state == NSMixedState,
              @"the action sets the app's own item mixed, not the sender: ran %ld; the app's item is %@ (want mixed)",
              (long)QuirkProbeSyncRuns, QuirkProbeStateName (state));

  item = QuirkProbeSyncItem (@"Sync conflict", @selector(syncConflict:), NSOffState);
  state = [self syncCase: item parent: nil cancel: NO window: window button: button];
  SYNC_CHECK (@"menu-state-conflict", QuirkProbeSyncRuns == 1 && state == NSMixedState,
              @"the action turns the sender on and the app's item mixed: ran %ld; the app's item is %@ (want mixed: the app's change stays)",
              (long)QuirkProbeSyncRuns, QuirkProbeStateName (state));

  item = QuirkProbeSyncItem (@"Sync validated", @selector(syncNothing:), NSOffState);
  state = [self syncCase: item parent: nil cancel: NO window: window button: button];
  SYNC_CHECK (@"menu-state-validated", QuirkProbeSyncRuns == 1 && state == NSOffState,
              @"-validateMenuItem: sets the copy on, the action changes nothing: ran %ld; the app's item is %@ (want off)",
              (long)QuirkProbeSyncRuns, QuirkProbeStateName (state));

  item = QuirkProbeSyncItem (@"Sync disabled", @selector(syncToggleSender:), NSOffState);
  state = [self syncCase: item parent: nil cancel: NO window: window button: button];
  SYNC_CHECK (@"menu-state-disabled", QuirkProbeSyncRuns == 0 && state == NSOffState,
              @"a disabled item chosen: ran %ld; the app's item is %@ (want not run, off)",
              (long)QuirkProbeSyncRuns, QuirkProbeStateName (state));

  item = QuirkProbeSyncItem (@"Sync cancel", @selector(syncToggleSender:), NSOffState);
  state = [self syncCase: item parent: nil cancel: YES window: window button: button];
  SYNC_CHECK (@"menu-state-cancelled", QuirkProbeSyncRuns == 0 && state == NSOffState,
              @"the row highlighted, then Escape: ran %ld; the app's item is %@ (want not run, off)",
              (long)QuirkProbeSyncRuns, QuirkProbeStateName (state));

  item = QuirkProbeSyncItem (@"Sync remove", @selector(syncRemove:), NSOffState);
  state = [self syncCase: item parent: nil cancel: NO window: window button: button];
  SYNC_CHECK (@"menu-state-removed", QuirkProbeSyncRuns == 1 && state == NSOffState && [item menu] == nil,
              @"the action takes the app's item out, then toggles the sender: ran %ld; the removed item is %@ (want off), in a menu: %@",
              (long)QuirkProbeSyncRuns, QuirkProbeStateName (state), [item menu] != nil ? @"yes" : @"no");

  item = QuirkProbeSyncItem (@"Sync replace", @selector(syncReplace:), NSOffState);
  {
    NSInteger freshState = -9;

    /* The new item is looked up before syncCase: takes it out. */
    [[NSApp mainMenu] addItem: item];
    ASSIGN (QuirkProbeSyncOriginal, item);
    ASSIGN (QuirkProbeSyncTitle, [item title]);
    DESTROY (QuirkProbeSyncParent);
    QuirkProbeSyncCancel = NO;
    QuirkProbeSyncRuns = 0;
    QuirkProbeDropStaleKeys ();
    [self keysOpenMenuOf: button in: window then: @selector(syncChoose:)];
    QuirkProbeDispatchQueued ();
    [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.3]];
    {
      NSInteger index = [[NSApp mainMenu] indexOfItemWithTitle: @"Sync replace"];
      NSMenuItem *fresh = index >= 0 ? (NSMenuItem *)[[NSApp mainMenu] itemAtIndex: index] : nil;

      freshState = fresh != nil ? [fresh state] : -9;
      SYNC_CHECK (@"menu-state-replaced", QuirkProbeSyncRuns == 1 && [item state] == NSOffState && fresh != item && freshState == NSOffState,
                  @"the action puts a new item in the app's item's place, then toggles the sender: ran %ld; old %@, new %@ (want both off)",
                  (long)QuirkProbeSyncRuns, QuirkProbeStateName ([item state]), fresh != nil ? QuirkProbeStateName (freshState) : @"missing");
      while ((index = [[NSApp mainMenu] indexOfItemWithTitle: @"Sync replace"]) >= 0)
        [[NSApp mainMenu] removeItemAtIndex: index];
    }
  }

  item = QuirkProbeSyncItem (@"Sync child", @selector(syncToggleSender:), NSOffState);
  state = [self syncCase: item parent: @"Sync menu" cancel: NO window: window button: button];
  SYNC_CHECK (@"menu-state-nested", QuirkProbeSyncRuns == 1 && state == NSOnState,
              @"a submenu's item toggled through ☰'s submenu: ran %ld; the app's item is %@ (want on)",
              (long)QuirkProbeSyncRuns, QuirkProbeStateName (state));
  /* Lifetime (lead #8616383): mouse, a second opening before the chosen
     item runs, and a chosen item that never runs. After each, the copy's
     link must be gone without waiting for the next opening. */
  {
    BOOL outlived;

    QuirkProbeSyncMode = 1;
    item = QuirkProbeSyncItem (@"Sync click", @selector(syncToggleSender:), NSOffState);
    state = [self syncCase: item parent: nil cancel: NO window: window button: button];
    runs = QuirkProbeSyncRuns;
    SYNC_CHECK (@"menu-state-click", runs == 1 && state == NSOnState,
                @"a click on the row, whose action toggles its sender: ran %ld; the app's item is %@ (want on)",
                (long)runs, QuirkProbeStateName (state));
    outlived = QuirkProbeSyncAfterLive;
    SYNC_CHECK (@"menu-state-click-cleanup", QuirkProbeSyncCopy != nil && outlived == NO,
                @"after the click, an old copy's will/did-send still reaches the app's item: %@ (want no)",
                outlived ? @"yes" : @"no");

    QuirkProbeSyncMode = 0;
    item = QuirkProbeSyncItem (@"Sync after click", @selector(syncToggleSender:), NSOffState);
    state = [self syncCase: item parent: nil cancel: NO window: window button: button];
    SYNC_CHECK (@"menu-state-after-click", QuirkProbeSyncRuns == 1 && state == NSOnState,
                @"control: Return after the click case: ran %ld; the app's item is %@ (want on); link live as ☰ closed: %@",
                (long)QuirkProbeSyncRuns, QuirkProbeStateName (state), QuirkProbeSyncPendingLive ? @"yes" : @"no");

    QuirkProbeSyncMode = 2;
    item = QuirkProbeSyncItem (@"Sync reopen", @selector(syncToggleSender:), NSOffState);
    state = [self syncCase: item parent: nil cancel: NO window: window button: button];
    runs = QuirkProbeSyncRuns;
    SYNC_CHECK (@"menu-state-second-opening", runs == 1 && state == NSOnState && QuirkProbeSyncSecondSeen,
                @"Return, then ☰ opened again before the chosen item ran: link live as the first ☰ closed: %@; second ☰ seen %@; ran %ld; the app's item is %@ (want on)",
                QuirkProbeSyncPendingLive ? @"yes" : @"no", QuirkProbeSyncSecondSeen ? @"yes" : @"no", (long)runs, QuirkProbeStateName (state));
    outlived = QuirkProbeSyncAfterLive;
    SYNC_CHECK (@"menu-state-second-opening-cleanup", QuirkProbeSyncCopy != nil && outlived == NO,
                @"after both openings, the first copy's will/did-send still reaches the app's item: %@ (want no)",
                outlived ? @"yes" : @"no");

    QuirkProbeSyncMode = 3;
    item = QuirkProbeSyncItem (@"Sync never", @selector(syncToggleSender:), NSOffState);
    state = [self syncCase: item parent: nil cancel: NO window: window button: button];
    runs = QuirkProbeSyncRuns;
    outlived = QuirkProbeSyncAfterLive;
    SYNC_CHECK (@"menu-state-never-runs-cleanup", runs == 0 && state == NSOffState && QuirkProbeSyncCopy != nil && outlived == NO,
                @"Return, then the queued run cancelled: ran %ld (want 0); the app's item is %@ (want off); link live as ☰ closed: %@; its copy's will/did-send still reaches it after: %@ (want no)",
                (long)runs, QuirkProbeStateName (state), QuirkProbeSyncPendingLive ? @"yes" : @"no", outlived ? @"yes" : @"no");
    QuirkProbeSyncMode = 0;
    DESTROY (QuirkProbeSyncCopy);
  }
  [self checkPrimaryMenuLiveState: window button: button];
  [self checkPrimaryMenuDeep: window button: button];
#undef SYNC_CHECK

  DESTROY (QuirkProbeSyncOriginal);
  [window orderOut: nil];
}

- (void) syncReopenInspect: (NSTimer *)timer
{
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (@"Sync toggle");

  QuirkProbeKeysMenuSeen = (view != nil);
  if (view != nil)
    QuirkProbeClassifyTick (view, @"Sync toggle");
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}


/* Goal 3088: a context menu's item chosen with Return runs through the
   same queued run as ☰'s, with no ☰ links. A right click opens the menu,
   Down keys reach "Ctx toggle", Return chooses it. The item (the app's
   own; context menus aren't copies) is the sender: its action toggles it
   once, and the queued run lets it go: its retain count is back where it
   was. A second case cancels the queued run: nothing runs, and the count
   is back too. */
static NSInteger QuirkProbeCtxIndex = 0;
static NSUInteger QuirkProbeCtxPending = 0;   /* the count while the run is queued */

- (void) ctxChoose: (NSTimer *)timer
{
  NSMenu *menu = [timer userInfo];
  NSInteger k;

  for (k = 0; k <= QuirkProbeCtxIndex; k++)
    QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
  QuirkProbePostKey (@"\r", 36);
  QuirkProbeKeysMenuSeen = [[[menu menuRepresentation] window] isVisible];
}

- (void) ctxFallback: (NSTimer *)timer
{
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

/* Returns the item's retain count once all has run; *runs, *state and
   *before (the count before opening) filled in. */
- (NSUInteger) ctxCaseIn: (NSWindow *)window cancel: (BOOL)cancel
                    runs: (NSInteger *)runs state: (NSInteger *)state before: (NSUInteger *)before
{
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Context"]);
  NSMenuItem *item;
  NSPoint point = NSMakePoint (200, 150);
  NSEvent *press = [NSEvent mouseEventWithType: NSRightMouseDown location: point modifierFlags: 0 timestamp: 0
                                  windowNumber: [window windowNumber] context: nil eventNumber: 0
                                    clickCount: 1 pressure: 1];
  NSTimer *step, *fallback;
  NSUInteger after;

  [menu addItemWithTitle: @"Ctx first" action: @selector(syncNothing:) keyEquivalent: @""];
  item = [menu addItemWithTitle: @"Ctx toggle" action: @selector(syncToggleSender:) keyEquivalent: @""];
  [[menu itemAtIndex: 0] setTarget: self];
  [item setTarget: self];
  [item setState: NSOnState];
  [item setState: NSOffState];
  RETAIN (item);   /* ours, so it outlives the menu for the count */
  QuirkProbeCtxIndex = 1;
  QuirkProbeSyncRuns = 0;
  QuirkProbeKeysMenuSeen = NO;
  QuirkProbeDropStaleKeys ();
  *before = [item retainCount];
  step = [NSTimer timerWithTimeInterval: 0.3 target: self selector: @selector(ctxChoose:) userInfo: menu repeats: NO];
  fallback = [NSTimer timerWithTimeInterval: 1.5 target: self selector: @selector(ctxFallback:) userInfo: nil repeats: YES];
  [[NSRunLoop currentRunLoop] addTimer: step forMode: NSEventTrackingRunLoopMode];
  [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
  [NSMenu popUpContextMenu: menu withEvent: press forView: [window contentView]];
  [step invalidate];
  [fallback invalidate];
  QuirkProbeCtxPending = [item retainCount];
  if (cancel)
    {
      Class runner = NSClassFromString (@"GnomeThemeMenuEscape");

      if (runner != Nil)
        [[NSRunLoop currentRunLoop] cancelPerformSelectorsWithTarget: runner];
    }
  QuirkProbeDispatchQueued ();
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.3]];
  *runs = QuirkProbeSyncRuns;
  *state = [item state];
  after = [item retainCount];
  RELEASE (item);
  return after;
}


/* Goal 3088: the app changes an item's state while ☰ shows its copy
   (a model change, a timer). The open copy should show it: its state and
   the drawn mark. Then Return toggles the copy from the new state, and
   the app's item follows. */
static NSString *QuirkProbeLiveSeen = nil;

- (void) syncLiveChange: (NSTimer *)timer
{
  [QuirkProbeSyncOriginal setState: NSOnState];
  [self after: 0.3 perform: @selector(syncLiveInspect:) mode: NSEventTrackingRunLoopMode];
}

- (void) syncLiveInspect: (NSTimer *)timer
{
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (QuirkProbeSyncTitle);
  NSInteger index = view != nil ? [[view menu] indexOfItemWithTitle: QuirkProbeSyncTitle] : -1;

  if (view == nil)
    {
      ASSIGN (QuirkProbeLiveSeen, @"menu not seen");
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
      return;
    }
  [view displayIfNeeded];
  [[view window] displayIfNeeded];
  QuirkProbeClassifyTick (view, QuirkProbeSyncTitle);
  ASSIGN (QuirkProbeLiveSeen, ([NSString stringWithFormat: @"copy state %@; drawn %@",
    QuirkProbeStateName ([(NSMenuItem *)[[view menu] itemAtIndex: index] state]),
    [QuirkProbeTickRows objectForKey: QuirkProbeSyncTitle]]));
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

- (void) checkPrimaryMenuLiveState: (NSWindow *)window button: (NSView *)button
{
  NSMenuItem *item = QuirkProbeSyncItem (@"Sync live", @selector(syncToggleSender:), NSOffState);
  long accent = 0, dark = 0, magenta = 0;
  NSRange drawn;
  NSInteger state;

  [[NSApp mainMenu] addItem: item];
  ASSIGN (QuirkProbeSyncOriginal, item);
  ASSIGN (QuirkProbeSyncTitle, [item title]);
  ASSIGN (QuirkProbeTickRows, [NSMutableDictionary dictionary]);
  ASSIGN (QuirkProbeLiveSeen, @"not inspected");
  QuirkProbeDropStaleKeys ();
  [self keysOpenMenuOf: button in: window then: @selector(syncLiveChange:)];
  QuirkProbeDispatchQueued ();
  drawn = [QuirkProbeLiveSeen rangeOfString: @"drawn accent "];
  if (drawn.location != NSNotFound)
    sscanf ([[QuirkProbeLiveSeen substringFromIndex: drawn.location + 6] UTF8String],
            "accent %ld, dark %ld, magenta %ld", &accent, &dark, &magenta);
  [self record: ([QuirkProbeLiveSeen hasPrefix: @"copy state on"] && accent >= 4 && dark == 0)
          name: @"menu-state-live-refresh"
        detail: [NSString stringWithFormat: @"the app turned its item on while ☰ was open: want the copy on with the accent tick: %@",
                          QuirkProbeLiveSeen]];
  [[NSApp mainMenu] removeItem: item];

  /* After a change while open, Return toggles from the new state. */
  item = QuirkProbeSyncItem (@"Sync live toggle", @selector(syncToggleSender:), NSOffState);
  [[NSApp mainMenu] addItem: item];
  ASSIGN (QuirkProbeSyncOriginal, item);
  ASSIGN (QuirkProbeSyncTitle, [item title]);
  DESTROY (QuirkProbeSyncParent);
  QuirkProbeSyncCancel = NO;
  QuirkProbeSyncMode = 0;
  QuirkProbeSyncRuns = 0;
  QuirkProbeDropStaleKeys ();
  [self keysOpenMenuOf: button in: window then: @selector(syncLiveThenChoose:)];
  QuirkProbeDispatchQueued ();
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.3]];
  state = [item state];
  [self record: (QuirkProbeSyncRuns == 1 && state == NSOffState)
          name: @"menu-state-live-then-toggle"
        detail: [NSString stringWithFormat: @"the app turned its item on while ☰ was open, then Return on it (the action toggles its sender): ran %ld; the app's item is %@ (want off)",
                          (long)QuirkProbeSyncRuns, QuirkProbeStateName (state)]];
  [[NSApp mainMenu] removeItem: item];
  DESTROY (QuirkProbeSyncOriginal);
}

- (void) syncLiveThenChoose: (NSTimer *)timer
{
  [QuirkProbeSyncOriginal setState: NSOnState];
  [self after: 0.2 perform: @selector(syncChoose:) mode: NSEventTrackingRunLoopMode];
}


/* Goal 3088 stretch: three levels of submenus in ☰, keys only. Deep >
   A1, A2 > B1, B2 > C1, C2, C3. Down to Deep, then Right, Down, Right,
   Down, Right, Down, Left, Left, Left, Escape; after each key, the
   deepest open level and its highlighted row. Want: Deep@0, A1@1, A2@1,
   B1@2, B2@2, C1@3, C2@3, B2@2, A2@1, Deep@0, then closed by Escape. */
static NSMutableArray *QuirkProbeDeepSteps = nil;
static NSInteger QuirkProbeDeepStep = 0;

static NSString *
QuirkProbeDeepNow (void)
{
  NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (@"Deep");
  NSMenu *menu = [view menu];
  NSString *now = @"closed";
  NSInteger level = 0;

  while (menu != nil && [[[menu menuRepresentation] window] isVisible])
    {
      NSInteger index = [[menu menuRepresentation] highlightedItemIndex];

      if (index >= 0)
        now = [NSString stringWithFormat: @"%@@%ld", [(NSMenuItem *)[menu itemAtIndex: index] title], (long)level];
      menu = [menu attachedMenu];
      level++;
    }
  return now;
}

- (void) deepTick: (NSTimer *)timer
{
  /* Keys in order; the first is reaching Deep (from nothing: Down once per
     usable row up to it). */
  NSString *keys[] = { nil, @"R", @"D", @"R", @"D", @"R", @"D", @"L", @"L", @"L", @"E" };
  NSInteger count = sizeof (keys) / sizeof (keys[0]);

  if (QuirkProbeDeepStep > 0)
    [QuirkProbeDeepSteps addObject: QuirkProbeDeepNow ()];
  if (QuirkProbeDeepStep >= count)
    {
      [timer invalidate];
      return;
    }
  if (QuirkProbeDeepStep == 0)
    {
      NSMenuView *view = QuirkProbeVisibleMenuViewWithItem (@"Deep");
      NSInteger index = [[view menu] indexOfItemWithTitle: @"Deep"], k;

      QuirkProbeKeysMenuSeen = (view != nil);
      for (k = 0; view != nil && k <= index; k++)
        {
          NSMenuItem *row = (NSMenuItem *)[[view menu] itemAtIndex: k];

          if ([row isSeparatorItem] == NO && [row isEnabled])
            QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
        }
    }
  else if ([keys[QuirkProbeDeepStep] isEqualToString: @"R"])
    QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSRightArrowFunctionKey], 114);
  else if ([keys[QuirkProbeDeepStep] isEqualToString: @"L"])
    QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSLeftArrowFunctionKey], 113);
  else if ([keys[QuirkProbeDeepStep] isEqualToString: @"D"])
    QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
  else
    QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
  QuirkProbeDeepStep++;
}

- (void) deepStart: (NSTimer *)timer
{
  NSTimer *ticker = [NSTimer timerWithTimeInterval: 0.3 target: self selector: @selector(deepTick:)
                                          userInfo: nil repeats: YES];

  [[NSRunLoop currentRunLoop] addTimer: ticker forMode: NSEventTrackingRunLoopMode];
  [self deepTick: ticker];
}

static NSMenu *
QuirkProbeDeepMenu (NSString *title, NSArray *rows, NSMenu *last, id target)
{
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: title]);
  NSUInteger i;

  for (i = 0; i < [rows count]; i++)
    {
      NSMenuItem *row = [menu addItemWithTitle: [rows objectAtIndex: i] action: @selector(syncNothing:) keyEquivalent: @""];

      [row setTarget: target];
      if (last != nil && i == [rows count] - 1)
        [menu setSubmenu: last forItem: row];
    }
  return menu;
}

- (void) checkPrimaryMenuDeep: (NSWindow *)window button: (NSView *)button
{
  NSMenu *c = QuirkProbeDeepMenu (@"B2", [NSArray arrayWithObjects: @"C1", @"C2", @"C3", nil], nil, self);
  NSMenu *b = QuirkProbeDeepMenu (@"A2", [NSArray arrayWithObjects: @"B1", @"B2", nil], c, self);
  NSMenu *a = QuirkProbeDeepMenu (@"Deep", [NSArray arrayWithObjects: @"A1", @"A2", nil], b, self);
  NSMenuItem *deep = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Deep" action: NULL keyEquivalent: @""]);
  /* After Escape tracking has ended and the tick no longer runs: that
     it closed is QuirkProbeEscapeNeededClick. */
  NSString *want = @"Deep@0 A1@1 A2@1 B1@2 B2@2 C1@3 C2@3 B2@2 A2@1 Deep@0";
  NSString *got;

  [deep setSubmenu: a];
  [[NSApp mainMenu] addItem: deep];
  ASSIGN (QuirkProbeDeepSteps, [NSMutableArray array]);
  QuirkProbeDeepStep = 0;
  QuirkProbeSyncRuns = 0;
  QuirkProbeDropStaleKeys ();
  QuirkProbeKeysFallback = 6.0;
  [self keysOpenMenuOf: button in: window then: @selector(deepStart:)];
  QuirkProbeKeysFallback = 1.5;
  QuirkProbeDispatchQueued ();
  [[NSApp mainMenu] removeItem: deep];
  got = [QuirkProbeDeepSteps componentsJoinedByString: @" "];
  [self record: ([got isEqualToString: want] && QuirkProbeSyncRuns == 0 && QuirkProbeEscapeNeededClick == NO)
          name: @"menu-deep-keys"
        detail: [NSString stringWithFormat: @"keys only through 3 submenu levels: want \"%@\", got \"%@\"; ran %ld (want 0); Escape closed it: %@",
                          want, got, (long)QuirkProbeSyncRuns, QuirkProbeEscapeNeededClick ? @"no" : @"yes"]];
}

- (void) checkContextMenuReturn
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (100, 200, 420, 300) title: @"QuirkProbe Context Return"];
  NSInteger runs, state;
  NSUInteger before, after;

  [window makeKeyAndOrderFront: nil];
  [window display];
  QuirkProbeKeysWindowNumber = [window windowNumber];

  after = [self ctxCaseIn: window cancel: NO runs: &runs state: &state before: &before];
  [self record: (QuirkProbeKeysMenuSeen && runs == 1 && state == NSOnState && after == before)
          name: @"context-return-runs"
        detail: [NSString stringWithFormat: @"menu seen %@; Return on a context menu row whose action toggles its sender: ran %ld (want 1); the item is %@ (want on); retain count %lu before, %lu while queued, %lu after (want before = after)",
                          QuirkProbeKeysMenuSeen ? @"yes" : @"no", (long)runs, QuirkProbeStateName (state),
                          (unsigned long)before, (unsigned long)QuirkProbeCtxPending, (unsigned long)after]];

  after = [self ctxCaseIn: window cancel: YES runs: &runs state: &state before: &before];
  [self record: (QuirkProbeKeysMenuSeen && runs == 0 && state == NSOffState && after == before)
          name: @"context-return-cancelled"
        detail: [NSString stringWithFormat: @"menu seen %@; Return, then the queued run cancelled: ran %ld (want 0); the item is %@ (want off); retain count %lu before, %lu while queued, %lu after (want before = after)",
                          QuirkProbeKeysMenuSeen ? @"yes" : @"no", (long)runs, QuirkProbeStateName (state),
                          (unsigned long)before, (unsigned long)QuirkProbeCtxPending, (unsigned long)after]];
  [window orderOut: nil];
}

- (void) checkPrimaryMenuTickStates
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSMenuItem *state, *offimg, *toggle;
  NSWindow *window;
  NSView *button;
  NSInteger want[3] = { NSMixedState, NSOnState, NSOffState };
  NSMutableArray *seen = [NSMutableArray array];
  BOOL transitions = YES, offOK, liveCopyKept;
  int i;

  if (QuirkProbeUsesPrimaryMenu () == NO)
    {
      [self skip: @"menu-tick-states" detail: @"needs -GnomeThemeMenuStyle primary"];
      return;
    }
  state = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Tick state" action: @selector(noteMenuTick:) keyEquivalent: @""]);
  offimg = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Tick offimg" action: @selector(noteMenuTick:) keyEquivalent: @""]);
  toggle = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Tick toggle" action: @selector(toggleMenuTick:) keyEquivalent: @""]);
  [offimg setOffStateImage: [self magentaImage]];
  /* On, then off: libs-gui draws a state column only for an item whose
     state has changed (-changesState), in any menu. */
  [offimg setState: NSOnState];
  [offimg setState: NSOffState];
  [toggle setState: NSOffState];
  [mainMenu addItem: state];
  [mainMenu addItem: offimg];
  [mainMenu addItem: toggle];
  window = [self windowWithFrame: NSMakeRect (100, 200, 420, 220) title: @"QuirkProbe Tick States"];
  [window makeKeyAndOrderFront: nil];
  [window display];
  QuirkProbeKeysWindowNumber = [window windowNumber];
  button = QuirkProbePrimaryButtonIn ([[window contentView] superview]);
  if (button == nil)
    {
      [mainMenu removeItem: state];
      [mainMenu removeItem: offimg];
      [mainMenu removeItem: toggle];
      [window orderOut: nil];
      [self skip: @"menu-tick-states" detail: @"no ☰ in the window"];
      return;
    }

  /* Mixed, on, off: ☰ opened after each. */
  for (i = 0; i < 3; i++)
    {
      NSString *found;
      NSInteger accent = 0, dark = 0, magenta = 0;

      [state setState: want[i]];
      ASSIGN (QuirkProbeTickRows, [NSMutableDictionary dictionary]);
      QuirkProbeDropStaleKeys ();
      [self keysOpenMenuOf: button in: window then: @selector(ticksInspectOne:)];
      QuirkProbeDispatchQueued ();
      found = [QuirkProbeTickRows objectForKey: @"Tick state"];
      if (found != nil)
        sscanf ([found UTF8String], "accent %ld, dark %ld, magenta %ld", &accent, &dark, &magenta);
      [seen addObject: [NSString stringWithFormat: @"%@: %@", i == 0 ? @"mixed" : (i == 1 ? @"on" : @"off"),
        found != nil ? found : @"not shown"]];
      if (found == nil || dark > 0 || magenta > 0
        || (want[i] == NSOffState ? accent > 0 : accent < 4))
        transitions = NO;
      if (i == 2)
        {
          NSString *off = [QuirkProbeTickRows objectForKey: @"Tick offimg"];

          magenta = 0;
          if (off != nil)
            sscanf ([off UTF8String], "accent %ld, dark %ld, magenta %ld", &accent, &dark, &magenta);
          offOK = (off != nil && magenta >= 10);
          [self record: offOK name: @"menu-tick-off-image"
                detail: [NSString stringWithFormat: @"an off item with the app's own off image (magenta): want it shown in ☰: %@",
                  off != nil ? off : @"not shown"]];
        }
    }
  [self record: transitions name: @"menu-tick-transitions"
        detail: [NSString stringWithFormat: @"set mixed, on, off, ☰ opened after each: want the accent dash, the accent tick, nothing: %@",
          [seen componentsJoinedByString: @"; "]]];

  /* While open: the original turned off. */
  [state setState: NSOnState];
  ASSIGN (QuirkProbeTickLive, state);
  DESTROY (QuirkProbeTickLiveSeen);
  ASSIGN (QuirkProbeTickRows, [NSMutableDictionary dictionary]);
  QuirkProbeDropStaleKeys ();
  [self keysOpenMenuOf: button in: window then: @selector(ticksChangeWhileOpen:)];
  QuirkProbeDispatchQueued ();
  liveCopyKept = (QuirkProbeTickLiveSeen != nil);
  /* Recorded, not judged: GNUstep has no live binding from an item to its
     copy; the next opening shows the new state (menu-tick-transitions). */
  [self known: @"menu-tick-change-while-open"
       detail: [NSString stringWithFormat: @"the app turned the original off while ☰ was open; the open copy: %@",
         liveCopyKept ? QuirkProbeTickLiveSeen : @"not seen"]];
  DESTROY (QuirkProbeTickLive);

  /* Return on a row whose action toggles its sender. */
  QuirkProbeTickToggles = 0;
  QuirkProbeDropStaleKeys ();
  [self keysOpenMenuOf: button in: window then: @selector(ticksChooseToggle:)];
  QuirkProbeDispatchQueued ();
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.3]];
  [self record: (QuirkProbeTickToggles == 1 && [toggle state] == NSOnState) name: @"menu-tick-toggle-sender"
        detail: [NSString stringWithFormat: @"Return on a ☰ row whose action toggles [sender state]: action ran %ld time(s); the app's own item is now %@ (want on)",
          (long)QuirkProbeTickToggles, [toggle state] == NSOnState ? @"on" : ([toggle state] == NSMixedState ? @"mixed" : @"off")]];

  /* Stretch: the highlight across a state change. */
  [state setState: NSOnState];
  DESTROY (QuirkProbeTickHighlightAfter);
  QuirkProbeDropStaleKeys ();
  [self keysOpenMenuOf: button in: window then: @selector(ticksStateKeepsHighlight:)];
  QuirkProbeDispatchQueued ();
  {
    NSInteger before = -9, after = -9;

    if (QuirkProbeTickHighlightAfter != nil)
      sscanf ([QuirkProbeTickHighlightAfter UTF8String], "row %ld highlighted, %ld", &before, &after);
    [self record: (QuirkProbeTickHighlightAfter != nil && before >= 0 && after == before) name: @"menu-tick-state-keeps-highlight"
          detail: [NSString stringWithFormat: @"want the keys' row still highlighted after its state changes while ☰ is open: %@",
            QuirkProbeTickHighlightAfter != nil ? QuirkProbeTickHighlightAfter : @"menu not seen"]];
  }

  [mainMenu removeItem: state];
  [mainMenu removeItem: offimg];
  [mainMenu removeItem: toggle];
  [window orderOut: nil];
}


- (void) checkMenuKeys
{
  NSWindow *window;
  NSTextField *field;
  NSView *button;
  BOOL needed;

  if (QuirkProbeUsesPrimaryMenu () == NO)
    {
      [self skip: @"menu-keys" detail: @"needs -GnomeThemeMenuStyle primary"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (100, 200, 420, 220) title: @"QuirkProbe Menu Keys"];
  field = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (20, 20, 200, 26)]);
  [[window contentView] addSubview: field];
  [window makeKeyAndOrderFront: nil];
  [window display];
  QuirkProbeKeysWindowNumber = [window windowNumber];
  button = QuirkProbePrimaryButtonIn ([[window contentView] superview]);
  if (button == nil)
    {
      [self skip: @"menu-keys" detail: @"no ☰ in the window"];
      [window orderOut: nil];
      return;
    }
  QuirkProbeDropStaleKeys ();

  /* Positive control: Escape alone closes it. */
  [window makeFirstResponder: field];
  needed = [self keysOpenMenuOf: button in: window then: @selector(keysEscapeOnly:)];
  QuirkProbeDispatchQueued ();
  if (QuirkProbeKeysMenuSeen == NO)
    [self fail: @"menu-escape-alone" detail: @"no menu showing 0.3 s into tracking"];
  else if (needed)
    [self fail: @"menu-escape-alone" detail: @"Escape alone didn't close it (closed by a click)"];
  else
    [self pass: @"menu-escape-alone" detail: @"Escape closed it"];

  /* K1: Down, then Escape. */
  needed = [self keysOpenMenuOf: button in: window then: @selector(keysDownThenEscape:)];
  QuirkProbeDispatchQueued ();
  if (QuirkProbeKeysMenuSeen == NO)
    [self fail: @"menu-escape-after-key" detail: @"no menu showing 0.3 s into tracking"];
  else if (needed)
    [self fail: @"menu-escape-after-key" detail: @"Down, then Escape: still open (closed by a click)"];
  else
    [self pass: @"menu-escape-after-key" detail: @"Down, then Escape: closed"];

  /* K2: a letter typed into the open menu doesn't reach the field after. */
  [window makeFirstResponder: field];
  [field setStringValue: @""];
  needed = [self keysOpenMenuOf: button in: window then: @selector(keysLetterThenEscape:)];
  QuirkProbeDispatchQueued ();
  {
    NSText *editor = [window fieldEditor: NO forObject: field];
    NSString *text = ([window firstResponder] == editor && editor != nil) ? [editor string] : [field stringValue];
    NSString *detail = [NSString stringWithFormat: @"x, then Escape (%@); the field has \"%@\" after",
      needed ? @"closed by a click" : @"closed", text];

    if ([text rangeOfString: @"x"].location != NSNotFound)
      [self fail: @"menu-keys-stay-in-menu" detail: detail];
    else
      [self pass: @"menu-keys-stay-in-menu" detail: detail];
  }

  /* A click on ☰ through the window (as a real one comes) leaves the
     keys in the field being edited. */
  {
    NSRect inWindow = [button convertRect: [button bounds] toView: nil];
    NSPoint point = NSMakePoint (NSMaxX (inWindow) - 23, NSMidY (inWindow));
    NSTimer *step, *fallback;
    NSText *editor;
    id responder;

    [window makeFirstResponder: field];
    editor = [window fieldEditor: NO forObject: field];
    [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0 timestamp: 0
                                     windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 0]
             atStart: NO];
    QuirkProbeEscapeNeededClick = NO;
    QuirkProbeKeysMenuSeen = NO;
    step = [self after: 0.3 perform: @selector(keysEscapeOnly:) mode: NSEventTrackingRunLoopMode];
    fallback = [NSTimer timerWithTimeInterval: 1.5 target: self selector: @selector(keysCloseByClick:)
                                     userInfo: nil repeats: YES];
    [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
    /* As the application's loop takes it: fetched (so it's the current
       event), then sent. */
    [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0 timestamp: 0
                                     windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1]
             atStart: YES];
    [NSApp sendEvent: [NSApp nextEventMatchingMask: NSLeftMouseDownMask untilDate: [NSDate distantPast]
                                            inMode: NSDefaultRunLoopMode dequeue: YES]];
    [fallback invalidate];
    [step invalidate];
    QuirkProbeDispatchQueued ();
    responder = [window firstResponder];
    if (QuirkProbeKeysMenuSeen && editor != nil && responder == editor)
      [self pass: @"menu-click-keeps-field-focus" detail: @"menu shown; the field editor still has the keys"];
    else
      [self fail: @"menu-click-keeps-field-focus" detail: [NSString stringWithFormat: @"menu %@; keys with %@ (field editor %@)",
        QuirkProbeKeysMenuSeen ? @"shown" : @"not shown", NSStringFromClass ([responder class]),
        responder == editor ? @"yes" : @"no"]];
  }

  /* A1: ☰ takes the keys, and Space opens it. */
  {
    BOOL took = [window makeFirstResponder: button];
    NSString *chars = @" ";
    NSTimer *step, *fallback;
    NSString *detail;

    QuirkProbeEscapeNeededClick = NO;
    QuirkProbeKeysMenuSeen = NO;
    step = [self after: 0.3 perform: @selector(keysEscapeOnly:) mode: NSEventTrackingRunLoopMode];
    fallback = [NSTimer timerWithTimeInterval: 1.5 target: self selector: @selector(keysCloseByClick:)
                                     userInfo: nil repeats: YES];
    [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
    if (took)
      {
        [NSApp sendEvent: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0
                                          timestamp: 0 windowNumber: [window windowNumber] context: nil
                                         characters: chars charactersIgnoringModifiers: chars
                                          isARepeat: NO keyCode: 65]];
      }
    [fallback invalidate];
    [step invalidate];
    QuirkProbeDropStaleKeys ();
    detail = [NSString stringWithFormat: @"makeFirstResponder: %@ (accepts: %@); Space: %@",
      took ? @"YES" : @"NO", [button acceptsFirstResponder] ? @"YES" : @"NO",
      took ? (QuirkProbeKeysMenuSeen ? @"menu shown" : @"no menu") : @"not sent"];
    if (took && QuirkProbeKeysMenuSeen)
      [self pass: @"menu-button-keyboard" detail: detail];
    else
      [self fail: @"menu-button-keyboard" detail: detail];
  }

  /* F10 opens the primary menu, as in GNOME apps, from the field. */
  {
    NSString *f10 = [NSString stringWithFormat: @"%C", (unichar)NSF10FunctionKey];
    NSTimer *step, *fallback;

    [window makeFirstResponder: field];
    QuirkProbeEscapeNeededClick = NO;
    QuirkProbeKeysMenuSeen = NO;
    step = [self after: 0.3 perform: @selector(keysEscapeOnly:) mode: NSEventTrackingRunLoopMode];
    fallback = [NSTimer timerWithTimeInterval: 1.5 target: self selector: @selector(keysCloseByClick:)
                                     userInfo: nil repeats: YES];
    [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
    [NSApp sendEvent: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: NSFunctionKeyMask
                                      timestamp: 0 windowNumber: [window windowNumber] context: nil
                                     characters: f10 charactersIgnoringModifiers: f10
                                      isARepeat: NO keyCode: 76]];
    [fallback invalidate];
    [step invalidate];
    QuirkProbeDropStaleKeys ();
    if (QuirkProbeKeysMenuSeen)
      [self pass: @"menu-f10-opens" detail: [NSString stringWithFormat: @"F10: menu shown; %@",
        QuirkProbeEscapeNeededClick ? @"Escape didn't close it" : @"Escape closed it"]];
    else
      [self fail: @"menu-f10-opens" detail: @"F10 from the field: no menu"];
  }
  [window orderOut: nil];
}

/* Where a point of a view's bounds falls in a bitmap cached from `cached`
   (in the view's coordinates): both axes go through the cached rect and
   the bitmap's own size, so at a scale factor (a bitmap in device pixels)
   a point lands on its pixel, and the y axis is read from the top as
   -getPixel:atX:y: counts it, whatever the view's orientation. Fractions
   round down to the pixel containing the point; out of range clamps. */
static void
QuirkProbeViewPointToPixel (NSView *view, NSBitmapImageRep *rep, NSRect cached,
                            NSPoint point, NSInteger *px, NSInteger *py)
{
  CGFloat sx = (NSWidth (cached) > 0.0) ? [rep pixelsWide] / NSWidth (cached) : 1.0;
  CGFloat sy = (NSHeight (cached) > 0.0) ? [rep pixelsHigh] / NSHeight (cached) : 1.0;
  CGFloat fromTop = [view isFlipped] ? (point.y - NSMinY (cached)) : (NSMaxY (cached) - point.y);
  NSInteger x = (NSInteger)floor ((point.x - NSMinX (cached)) * sx);
  NSInteger y = (NSInteger)floor (fromTop * sy);

  *px = MAX (0, MIN (x, [rep pixelsWide] - 1));
  *py = MAX (0, MIN (y, [rep pixelsHigh] - 1));
}

/* Diagnostics of the last QuirkProbePopUpRowState call: the old reading
   (view points used as pixels) and the converted one, side by side. */
static NSString *QuirkProbePopUpRowSampleNote = nil;

/* Overnight #653 (F-M1): arrows in an open pop-up skip what can't be
   chosen (a disabled item, a separator), as GTK does, so the keyboard's
   row is never one drawn as nothing. Whether `index`'s row is drawn
   differently from `reference`'s, 6pt in from the left at mid height. */
static NSString *
QuirkProbePopUpRowState (NSMenuView *menuView, NSInteger index, NSInteger reference)
{
  NSBitmapImageRep *rep;
  NSRect bounds, row, ref;
  NSUInteger here[3], there[3], oldHere[3], oldThere[3];
  NSInteger y, yRef, hx, hy, rx, ry;
  NSString *state, *oldState;

  if (index < 0 || index >= [[menuView menu] numberOfItems])
    {
      ASSIGN (QuirkProbePopUpRowSampleNote, @"no row");
      return @"none";
    }
  [menuView display];
  rep = QuirkProbeRender (menuView);
  bounds = [menuView bounds];
  row = [menuView rectOfItemAtIndex: index];
  ref = [menuView rectOfItemAtIndex: reference];

  /* The old reading, kept for comparison: view points used as pixels. */
  y = [menuView isFlipped] ? (NSInteger)NSMidY (row) : (NSInteger)(NSHeight (bounds) - NSMidY (row));
  yRef = [menuView isFlipped] ? (NSInteger)NSMidY (ref) : (NSInteger)(NSHeight (bounds) - NSMidY (ref));
  QuirkProbePixelAt (rep, (NSInteger)NSMinX (row) + 6, y, oldHere);
  QuirkProbePixelAt (rep, (NSInteger)NSMinX (ref) + 6, yRef, oldThere);
  oldState = (oldHere[0] != oldThere[0] || oldHere[1] != oldThere[1] || oldHere[2] != oldThere[2])
    ? @"filled" : @"plain";

  /* The same points of the view, mapped into the bitmap. */
  QuirkProbeViewPointToPixel (menuView, rep, bounds, NSMakePoint (NSMinX (row) + 6.0, NSMidY (row)), &hx, &hy);
  QuirkProbeViewPointToPixel (menuView, rep, bounds, NSMakePoint (NSMinX (ref) + 6.0, NSMidY (ref)), &rx, &ry);
  QuirkProbePixelAt (rep, hx, hy, here);
  QuirkProbePixelAt (rep, rx, ry, there);
  state = (here[0] != there[0] || here[1] != there[1] || here[2] != there[2]) ? @"filled" : @"plain";

  ASSIGN (QuirkProbePopUpRowSampleNote,
          ([NSString stringWithFormat:
             @"[bitmap %ldx%ld for %gx%g; old (%ld,%ld)#%02lx%02lx%02lx vs (%ld,%ld)#%02lx%02lx%02lx %@; "
             @"mapped (%ld,%ld)#%02lx%02lx%02lx vs (%ld,%ld)#%02lx%02lx%02lx %@]",
             (long)[rep pixelsWide], (long)[rep pixelsHigh], NSWidth (bounds), NSHeight (bounds),
             (long)(NSInteger)NSMinX (row) + 6, (long)y, (unsigned long)oldHere[0], (unsigned long)oldHere[1], (unsigned long)oldHere[2],
             (long)(NSInteger)NSMinX (ref) + 6, (long)yRef, (unsigned long)oldThere[0], (unsigned long)oldThere[1], (unsigned long)oldThere[2],
             oldState,
             (long)hx, (long)hy, (unsigned long)here[0], (unsigned long)here[1], (unsigned long)here[2],
             (long)rx, (long)ry, (unsigned long)there[0], (unsigned long)there[1], (unsigned long)there[2],
             state]));
  return state;
}

- (void) checkPopUpKeys
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (120, 260, 320, 160) title: @"QuirkProbe Pop-up Keys"];
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 60, 200, 34) pullsDown: NO]);
  NSMenuView *menuView;
  NSMutableArray *steps = [NSMutableArray array];
  NSString *down = [NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey];
  NSString *up = [NSString stringWithFormat: @"%C", (unichar)NSUpArrowFunctionKey];
  NSArray *keys;
  NSEnumerator *e;
  NSString *key;
  NSMutableArray *samples = [NSMutableArray array];
  NSString *lit, *unlitRow, *noneLit;
  BOOL invisible = NO, unusable = NO;
  NSInteger index;

  [popUp setAutoenablesItems: NO];
  [popUp addItemsWithTitles: [NSArray arrayWithObjects: @"Alpha", @"Bravo", @"Delta", @"Echo", nil]];
  [[popUp itemAtIndex: 1] setEnabled: NO];
  [[popUp menu] insertItem: [NSMenuItem separatorItem] atIndex: 2];
  [[popUp itemAtIndex: 4] setEnabled: NO];   /* Echo, last */
  [popUp selectItemAtIndex: 0];
  [[window contentView] addSubview: popUp];
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: popUp];
  [window display];
  /* Opened by Space, as a user would; no tracking loop runs. */
  [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                               windowNumber: [window windowNumber] context: nil characters: @" "
                charactersIgnoringModifiers: @" " isARepeat: NO keyCode: 65]];
  menuView = [[popUp menu] menuRepresentation];
  if ([[menuView window] isVisible] == NO)
    {
      [self skip: @"popup-keys-skip-unusable" detail: @"Space didn't open the pop-up"];
      [self skip: @"popup-keys-highlight-controls" detail: @"Space didn't open the pop-up"];
      [window orderOut: nil];
      return;
    }
  /* Controls for the row reading, so a sampler that always reads
     "filled" (or never does) can't pass: with no row highlighted, Alpha
     reads like Delta; with Alpha highlighted, Alpha reads filled and
     Bravo (disabled, not highlighted) reads like Delta. */
  [menuView setHighlightedItemIndex: -1];
  noneLit = QuirkProbePopUpRowState (menuView, 0, 3);
  [samples addObject: [NSString stringWithFormat: @"none lit: Alpha %@ %@", noneLit, QuirkProbePopUpRowSampleNote]];
  [menuView setHighlightedItemIndex: 0];
  unlitRow = QuirkProbePopUpRowState (menuView, 1, 3);
  [samples addObject: [NSString stringWithFormat: @"Alpha lit: Bravo %@ %@", unlitRow, QuirkProbePopUpRowSampleNote]];
  /* Anchored on Alpha, whatever an earlier open left (F-M4). */
  [menuView setHighlightedItemIndex: 0];
  lit = QuirkProbePopUpRowState (menuView, 0, 3);
  [samples addObject: [NSString stringWithFormat: @"Alpha lit: Alpha %@ %@", lit, QuirkProbePopUpRowSampleNote]];
  {
    NSString *detail = [NSString stringWithFormat: @"none lit: Alpha %@ (want plain); Alpha lit: Bravo %@ (want plain), Alpha %@ (want filled); %@",
      noneLit, unlitRow, lit, [samples componentsJoinedByString: @"; "]];

    if ([noneLit isEqualToString: @"plain"] && [unlitRow isEqualToString: @"plain"] && [lit isEqualToString: @"filled"])
      [self pass: @"popup-keys-highlight-controls" detail: detail];
    else
      [self fail: @"popup-keys-highlight-controls" detail: detail];
  }
  [steps addObject: [NSString stringWithFormat: @"open 0 %@", lit]];
  keys = [NSArray arrayWithObjects: down, down, down, up, nil];
  e = [keys objectEnumerator];
  while ((key = [e nextObject]) != nil)
    {
      NSMenuItem *item;
      NSString *state;

      [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                   windowNumber: [window windowNumber] context: nil characters: key
                    charactersIgnoringModifiers: key isARepeat: NO keyCode: (key == down) ? 116 : 111]];
      index = [menuView highlightedItemIndex];
      item = (index >= 0 && index < [popUp numberOfItems]) ? [popUp itemAtIndex: index] : nil;
      state = QuirkProbePopUpRowState (menuView, index, index == 0 ? 3 : 0);
      [samples addObject: [NSString stringWithFormat: @"%@ %ld %@ %@", key == down ? @"Down" : @"Up", (long)index, state,
                                                     QuirkProbePopUpRowSampleNote]];
      if (item == nil || [item isSeparatorItem] || [item isEnabled] == NO)
        unusable = YES;
      if ([state isEqualToString: @"filled"] == NO)
        invisible = YES;
      [steps addObject: [NSString stringWithFormat: @"%@ %ld %@", key == down ? @"Down" : @"Up", (long)index, state]];
    }
  [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                               windowNumber: [window windowNumber] context: nil characters: @"\e"
                charactersIgnoringModifiers: @"\e" isARepeat: NO keyCode: 9]];
  {
    NSString *detail = [NSString stringWithFormat: @"items Alpha, Bravo (disabled), --, Delta, Echo (disabled): %@ (want Down 3, 3, 3, Up 0, each filled); closed by Escape: %@; samples: %@",
      [steps componentsJoinedByString: @"; "], [[menuView window] isVisible] ? @"no" : @"yes",
      [samples componentsJoinedByString: @"; "]];

    if (unusable || invisible || [[menuView window] isVisible])
      [self fail: @"popup-keys-skip-unusable" detail: detail];
    else
      [self pass: @"popup-keys-skip-unusable" detail: detail];
  }
  [window orderOut: nil];
}

/* F-M1 beyond the keyboard-opened short pop-up: (a) a long pop-up that
   scrolls, opened by Space: Down steps over what can't be chosen and the
   row it lands on is in view; (b) a pop-up opened by a click (its menu
   stays open, libs-gui's tracking loop running): arrow keys arriving
   then, through the application's event queue. */
static NSPopUpButton *QuirkProbeMousePopUp;
static NSMutableArray *QuirkProbeMouseSteps;
static NSInteger QuirkProbeMouseStep;

- (void) checkPopUpKeysScrolled
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (120, 260, 320, 160) title: @"QuirkProbe Pop-up Long"];
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 60, 200, 34) pullsDown: NO]);
  NSString *down = [NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey];
  NSMenuView *menuView;
  NSMutableArray *steps = [NSMutableArray array];
  NSMutableArray *bad = [NSMutableArray array];
  NSInteger i, presses = 0, last = 0;

  [popUp setAutoenablesItems: NO];
  for (i = 0; i < 60; i++)
    [popUp addItemWithTitle: [NSString stringWithFormat: @"Item %ld", (long)i]];
  /* Unusable rows past the first screenful and at the boundary. */
  [[popUp itemAtIndex: 30] setEnabled: NO];
  [[popUp itemAtIndex: 31] setEnabled: NO];
  [[popUp menu] insertItem: [NSMenuItem separatorItem] atIndex: 45];
  /* Now 61 rows: Item 58 (row 59) disabled, Item 59 (row 60) last. */
  [[popUp itemAtIndex: 59] setEnabled: NO];
  [popUp selectItemAtIndex: 0];
  [[window contentView] addSubview: popUp];
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: popUp];
  [window display];
  [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                               windowNumber: [window windowNumber] context: nil characters: @" "
                charactersIgnoringModifiers: @" " isARepeat: NO keyCode: 65]];
  menuView = [[popUp menu] menuRepresentation];
  if ([[menuView window] isVisible] == NO)
    {
      [self skip: @"popup-keys-scrolled" detail: @"Space didn't open the pop-up"];
      [window orderOut: nil];
      return;
    }
  [menuView setHighlightedItemIndex: 0];
  /* Down until the highlight stops moving (at most 80 presses). */
  while (presses < 80)
    {
      NSInteger index;
      NSMenuItem *item;
      NSRect row, visible;

      [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                   windowNumber: [window windowNumber] context: nil characters: down
                    charactersIgnoringModifiers: down isARepeat: NO keyCode: 116]];
      presses++;
      index = [menuView highlightedItemIndex];
      if (index == last)
        break;
      item = (index >= 0 && index < [popUp numberOfItems]) ? [popUp itemAtIndex: index] : nil;
      if (item == nil || [item isSeparatorItem] || [item isEnabled] == NO)
        [bad addObject: [NSString stringWithFormat: @"landed on unusable row %ld", (long)index]];
      /* In view: the row, in screen coordinates, inside the menu window's
         frame and the screen. */
      row = [menuView convertRect: [menuView rectOfItemAtIndex: index] toView: nil];
      row.origin = [[menuView window] convertBaseToScreen: row.origin];
      visible = NSIntersectionRect ([[menuView window] frame], [[[menuView window] screen] visibleFrame]);
      if (NSContainsRect (NSInsetRect (visible, -1, -1), row) == NO)
        [bad addObject: [NSString stringWithFormat: @"row %ld out of view (%@ not in %@)", (long)index,
          NSStringFromRect (row), NSStringFromRect (visible)]];
      if (index == 29 || index == 32 || index == 44 || index == 46 || index == 58 || index == 60)
        [steps addObject: [NSString stringWithFormat: @"%ld", (long)index]];
      last = index;
    }
  [steps addObject: [NSString stringWithFormat: @"stopped at %ld after %ld presses", (long)last, (long)presses]];
  if (last != 60)
    [bad addObject: [NSString stringWithFormat: @"stopped at %ld, wanted 60 (the last row)", (long)last]];
  if ([steps containsObject: @"58"] == NO || [steps containsObject: @"60"] == NO)
    [bad addObject: @"didn't pass 58 and 60"];
  [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                               windowNumber: [window windowNumber] context: nil characters: @"\e"
                charactersIgnoringModifiers: @"\e" isARepeat: NO keyCode: 9]];
  {
    NSString *detail = [NSString stringWithFormat: @"61 rows: 30-31 disabled, separator at 45, 59 disabled; passed %@ (want 29, 32, 44, 46, 58, 60, each in view); menu window %@",
      [steps componentsJoinedByString: @", "], NSStringFromRect ([[menuView window] frame])];
    if ([bad count] > 0)
      [self fail: @"popup-keys-scrolled" detail: [NSString stringWithFormat: @"%@ [%@]", [bad componentsJoinedByString: @"; "], detail]];
    else
      [self pass: @"popup-keys-scrolled" detail: detail];
  }
  [window orderOut: nil];
}

/* Runs in the tracking loop of a click-opened pop-up: each tick posts the
   next key to the application's queue and records where the highlight
   went after the previous one; the last closes the menu with a click
   outside it. */
- (void) popUpMouseTick: (NSTimer *)timer
{
  NSMenuView *menuView = [[QuirkProbeMousePopUp menu] menuRepresentation];
  NSWindow *window = [QuirkProbeMousePopUp window];
  NSString *down = [NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey];
  NSString *up = [NSString stringWithFormat: @"%C", (unichar)NSUpArrowFunctionKey];
  NSArray *keys = [NSArray arrayWithObjects: down, down, down, up, nil];

  if (QuirkProbeMouseStep > 0)
    [QuirkProbeMouseSteps addObject: [NSString stringWithFormat: @"%@ %ld",
      [keys objectAtIndex: QuirkProbeMouseStep - 1] == down ? @"Down" : @"Up", (long)[menuView highlightedItemIndex]]];
  else
    [QuirkProbeMouseSteps addObject: [NSString stringWithFormat: @"open %@ %ld",
      [[menuView window] isVisible] ? @"shown" : @"not shown", (long)[menuView highlightedItemIndex]]];
  if (QuirkProbeMouseStep < (NSInteger)[keys count])
    {
      NSString *key = [keys objectAtIndex: QuirkProbeMouseStep];

      [NSApp postEvent: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                     windowNumber: [[menuView window] windowNumber] context: nil characters: key
                      charactersIgnoringModifiers: key isARepeat: NO keyCode: (key == down) ? 116 : 111]
               atStart: NO];
      QuirkProbeMouseStep++;
      [self after: 0.2 perform: @selector(popUpMouseTick:) mode: NSEventTrackingRunLoopMode];
      return;
    }
  /* Close: a click in the pop-up's window, clear of the menu. */
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: NSMakePoint (300, 10) modifierFlags: 0
                                      timestamp: 0 windowNumber: [window windowNumber] context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 1]
           atStart: NO];
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: NSMakePoint (300, 10) modifierFlags: 0
                                      timestamp: 0 windowNumber: [window windowNumber] context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 0]
           atStart: NO];
}

/* E3: a long pop-up opened by a click (keys through the theme's menu
   tracking, F-M3) against the same list opened by Space (F-M1), walked
   Down to the end and Up to the start. Rows 0 and 60 (the endpoints) are
   disabled, 30-31 too, a separator at 45; Item 2 is selected. After each
   key, while the menu is open (before Escape), the highlighted row must be
   in view: inside the menu window and the screen. Each step is recorded as
   index, plus "!" when out of view. */
static NSMutableArray *QuirkProbeLongSteps;
static NSInteger QuirkProbeLongStep;
static NSInteger QuirkProbeLongOut;
static NSInteger QuirkProbeLongKeys = 64;   /* Down this many, then Up as many */

static BOOL
QuirkProbeHighlightInView (NSMenuView *menuView, NSInteger index)
{
  NSRect row, visible;

  if (index < 0)
    return NO;
  row = [menuView convertRect: [menuView rectOfItemAtIndex: index] toView: nil];
  row.origin = [[menuView window] convertBaseToScreen: row.origin];
  visible = NSIntersectionRect ([[menuView window] frame], [[[menuView window] screen] visibleFrame]);
  return NSContainsRect (NSInsetRect (visible, -1, -1), row);
}

static void
QuirkProbeLongRecord (NSMenuView *menuView)
{
  NSInteger index = [menuView highlightedItemIndex];
  BOOL inView = QuirkProbeHighlightInView (menuView, index);

  if (inView == NO)
    QuirkProbeLongOut++;
  [QuirkProbeLongSteps addObject: [NSString stringWithFormat: @"%ld%@", (long)index, inView ? @"" : @"!"]];
}

static NSPopUpButton *
QuirkProbeLongPopUp (NSRect frame, NSInteger selected)
{
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: frame pullsDown: NO]);
  NSInteger i;

  [popUp setAutoenablesItems: NO];
  for (i = 0; i < 60; i++)
    [popUp addItemWithTitle: [NSString stringWithFormat: @"Item %ld", (long)i]];
  [[popUp menu] insertItem: [NSMenuItem separatorItem] atIndex: 45];
  /* 61 rows: 0 and 60 the endpoints, both disabled; 30, 31 disabled. */
  [[popUp itemAtIndex: 0] setEnabled: NO];
  [[popUp itemAtIndex: 30] setEnabled: NO];
  [[popUp itemAtIndex: 31] setEnabled: NO];
  [[popUp itemAtIndex: 60] setEnabled: NO];
  [popUp selectItemAtIndex: selected];
  return popUp;
}

/* Summary of a walk: where Down stopped, where Up stopped, rows out of view. */
static NSString *
QuirkProbeLongSummary (NSArray *steps, NSInteger *downEnd, NSInteger *upEnd)
{
  NSInteger n = [steps count];

  *downEnd = n > QuirkProbeLongKeys ? [[steps objectAtIndex: QuirkProbeLongKeys] integerValue] : -9;
  *upEnd = n > 0 ? [[steps lastObject] integerValue] : -9;
  return [NSString stringWithFormat: @"open %@; Down stopped at %ld, Up at %ld; %ld of %ld steps out of view; steps %@",
    n > 0 ? [steps objectAtIndex: 0] : @"-", (long)*downEnd, (long)*upEnd, (long)QuirkProbeLongOut, (long)(n > 0 ? n - 1 : 0),
    [steps componentsJoinedByString: @" "]];
}

- (void) popUpLongTick: (NSTimer *)timer
{
  NSMenuView *menuView = [[QuirkProbeMousePopUp menu] menuRepresentation];
  NSWindow *window = [QuirkProbeMousePopUp window];
  NSString *down = [NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey];
  NSString *up = [NSString stringWithFormat: @"%C", (unichar)NSUpArrowFunctionKey];

  QuirkProbeLongRecord (menuView);
  if (QuirkProbeLongStep < 2 * QuirkProbeLongKeys)
    {
      NSString *key = QuirkProbeLongStep < QuirkProbeLongKeys ? down : up;

      [NSApp postEvent: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                     windowNumber: [[menuView window] windowNumber] context: nil characters: key
                      charactersIgnoringModifiers: key isARepeat: NO keyCode: (key == down) ? 116 : 111]
               atStart: NO];
      QuirkProbeLongStep++;
      [self after: 0.05 perform: @selector(popUpLongTick:) mode: NSEventTrackingRunLoopMode];
      return;
    }
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseDown location: NSMakePoint (300, 10) modifierFlags: 0
                                      timestamp: 0 windowNumber: [window windowNumber] context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 1]
           atStart: NO];
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: NSMakePoint (300, 10) modifierFlags: 0
                                      timestamp: 0 windowNumber: [window windowNumber] context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 0]
           atStart: NO];
}

/* One walk: by click (YES) or Space; returns the summary and sets the ends. */
- (NSString *) popUpLongWalkByClick: (BOOL)byClick selected: (NSInteger)selected
                            downEnd: (NSInteger *)downEnd upEnd: (NSInteger *)upEnd landedBad: (NSInteger *)bad
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (120, 260, 320, 160)
                                     title: byClick ? @"QuirkProbe Long Click" : @"QuirkProbe Long Space"];
  NSPopUpButton *popUp = QuirkProbeLongPopUp (NSMakeRect (20, 60, 200, 34), selected);
  NSMenuView *menuView;
  NSString *summary;
  NSInteger i;

  [[window contentView] addSubview: popUp];
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: popUp];
  [window display];
  ASSIGN (QuirkProbeLongSteps, [NSMutableArray array]);
  QuirkProbeLongStep = 0;
  QuirkProbeLongOut = 0;
  menuView = [[popUp menu] menuRepresentation];
  if (byClick)
    {
      NSRect inWindow = [popUp convertRect: [popUp bounds] toView: nil];
      NSEvent *click = [NSEvent mouseEventWithType: NSLeftMouseDown location: NSMakePoint (NSMidX (inWindow), NSMidY (inWindow))
                                     modifierFlags: 0 timestamp: 0 windowNumber: [window windowNumber] context: nil
                                       eventNumber: 0 clickCount: 1 pressure: 1];

      QuirkProbeMousePopUp = popUp;
      /* The real pointer where the click is: libs-gui's tracking reads it
         (mouseLocationOutsideOfEventStream), and a pointer left elsewhere
         by an earlier check lands on another row of the tall menu, or on
         its autoscroll edge, which ends tracking at the release. */
      [GSCurrentServer () setMouseLocation: [window convertBaseToScreen: [click locationInWindow]]
                                  onScreen: [[window screen] screenNumber]];
      QuirkProbeLongWarpMs = QuirkProbeWarpSettled ([window convertBaseToScreen: [click locationInWindow]]);
      [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: [click locationInWindow] modifierFlags: 0
                                          timestamp: 0 windowNumber: [window windowNumber] context: nil
                                        eventNumber: 0 clickCount: 1 pressure: 0]
               atStart: NO];
      [self after: 0.3 perform: @selector(popUpLongTick:) mode: NSEventTrackingRunLoopMode];
      [popUp mouseDown: click];
      [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.2]];
      QuirkProbeMousePopUp = nil;
    }
  else
    {
      NSString *down = [NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey];
      NSString *up = [NSString stringWithFormat: @"%C", (unichar)NSUpArrowFunctionKey];

      [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                   windowNumber: [window windowNumber] context: nil characters: @" "
                    charactersIgnoringModifiers: @" " isARepeat: NO keyCode: 65]];
      if ([[menuView window] isVisible] == NO)
        {
          [window orderOut: nil];
          *downEnd = *upEnd = -9;
          return @"Space didn't open the pop-up";
        }
      QuirkProbeLongRecord (menuView);
      for (i = 0; i < 2 * QuirkProbeLongKeys; i++)
        {
          NSString *key = i < QuirkProbeLongKeys ? down : up;

          [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                       windowNumber: [window windowNumber] context: nil characters: key
                        charactersIgnoringModifiers: key isARepeat: NO keyCode: (key == down) ? 116 : 111]];
          QuirkProbeLongRecord (menuView);
        }
      [popUp keyDown: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0 timestamp: 0
                                   windowNumber: [window windowNumber] context: nil characters: @"\e"
                    charactersIgnoringModifiers: @"\e" isARepeat: NO keyCode: 9]];
    }
  *bad = 0;
  for (i = 1; i < (NSInteger)[QuirkProbeLongSteps count]; i++)
    {
      NSInteger index = [[QuirkProbeLongSteps objectAtIndex: i] integerValue];
      NSMenuItem *item = (index >= 0 && index < [popUp numberOfItems]) ? [popUp itemAtIndex: index] : nil;

      if (item != nil && ([item isSeparatorItem] || [item isEnabled] == NO))
        (*bad)++;
    }
  summary = [NSString stringWithFormat: @"%@; selected after it closed %ld, menu window %@",
    QuirkProbeLongSummary (QuirkProbeLongSteps, downEnd, upEnd), (long)[popUp indexOfSelectedItem],
    NSStringFromRect ([[menuView window] frame])];
  [[menuView window] orderOut: nil];
  [window orderOut: nil];
  return summary;
}

- (void) checkPopUpKeysLong
{
  int mode;

  for (mode = 0; mode < 2; mode++)
    {
      BOOL byClick = (mode == 1);
      NSString *name = byClick ? @"popup-keys-long-click" : @"popup-keys-long-space";
      NSInteger downEnd, upEnd, bad = 0;
      NSString *summary = [self popUpLongWalkByClick: byClick selected: 2 downEnd: &downEnd upEnd: &upEnd landedBad: &bad];
      NSString *detail = [NSString stringWithFormat: @"61 rows, 0 and 60 disabled, 30-31 disabled, separator 45, Item 2 selected; want Down to stop at 59 and Up at 1, every step in view, none on an unusable row (%ld were): %@",
        (long)bad, summary];

      if ([summary hasPrefix: @"Space didn't"])
        [self skip: name detail: summary];
      else if (downEnd == 59 && upEnd == 1 && QuirkProbeLongOut == 0 && bad == 0)
        [self pass: name detail: detail];
      else
        [self fail: name detail: detail];
    }
}

/* Stretch: Item 50 selected, a deep row: when it opens, the highlighted
   (or, with none, the selected) row is in view, by click and by Space. */
- (void) checkPopUpKeysLongDeep
{
  int mode;

  for (mode = 0; mode < 2; mode++)
    {
      BOOL byClick = (mode == 1);
      NSString *name = byClick ? @"popup-keys-deep-click" : @"popup-keys-deep-space";
      NSInteger saved = QuirkProbeLongKeys, downEnd, upEnd, bad = 0;
      NSString *summary;

      QuirkProbeLongKeys = 2;   /* Down 2, Up 2: 50 → 52 (51, 52) → 50 */
      QuirkProbeLongWarpMs = -2;
      summary = [self popUpLongWalkByClick: byClick selected: 51 downEnd: &downEnd upEnd: &upEnd landedBad: &bad];
      QuirkProbeLongKeys = saved;
      if (byClick && QuirkProbeLongWarpMs >= 0)
        summary = [summary stringByAppendingFormat: @" (pointer warp settled in %ld ms)", (long)QuirkProbeLongWarpMs];
      if (byClick && QuirkProbeLongWarpMs == -1)
        [self fail: name detail: [@"unverified: the pointer warp didn't land within 0.5 s, so the click can't be trusted: " stringByAppendingString: summary]];
      else if ([summary hasPrefix: @"Space didn't"])
        [self skip: name detail: summary];
      else if (QuirkProbeLongOut == 0 && downEnd == 53 && upEnd == 51)
        [self pass: name detail: [NSString stringWithFormat: @"row 51 (Item 50) selected; want Down 2 to 53, Up 2 to 51, all in view: %@", summary]];
      else
        [self fail: name detail: [NSString stringWithFormat: @"row 51 (Item 50) selected; want Down 2 to 53, Up 2 to 51, all in view: %@", summary]];
    }
}

/* Goal 3020: a long ☰ menu (taller than the screen), walked with the
   keys. ☰ shows copies of the menu bar's items, so the probe gives the
   application a menu bar of its own (see -primaryLongMenu): 30 menus,
   then loose rows with disabled ones and a separator, as GSTheme files
   them under the application item. In ☰ (not a pop-up's list) the keys
   wrap and skip what can't be chosen; a walk of 64 Down from nothing
   highlighted wraps once, and 64 Up comes back past the top: the ends
   are worked out from ☰ as shown, and both wraps must scroll. Opened by a
   click on ☰ (the pointer on ☰) or by Space with ☰ focused (the pointer
   parked away from the screen's edges, and it must be off the menu). After each key the
   highlighted row must be in view. Escape then closes it with nothing
   chosen. */
static NSInteger QuirkProbePrimaryLongChosen = 0;
static NSInteger QuirkProbePrimaryLongPhase = 0;
static BOOL QuirkProbePrimaryLongStillOpen = NO;
static NSTimer *QuirkProbePrimaryLongEscapeTimer = nil;   /* this session's; see -primaryLongOpen:... */
static BOOL QuirkProbePrimaryLongPointerOnMenu = NO;
static NSMutableArray *QuirkProbePrimaryLongNotes;
static NSMutableArray *QuirkProbePrimaryLongUsable;   /* ☰'s rows as shown: NSNumber YES when one can be chosen */
static NSString *QuirkProbePrimaryLongLayout;
static NSRect QuirkProbePrimaryLongMenuFrame;   /* ☰'s window as first walked */
/* -ProbeLongBottom YES: the window sits at the screen's bottom, so the
   room below ☰ is under three rows and libs-gui slides the menu instead
   of cutting it (the case goal 3020 left out). Checks are named
   primary-long-bottom-*. */
static BOOL QuirkProbePrimaryLongBottom = NO;

static NSString *
QuirkProbeLongName (NSString *name)
{
  if (QuirkProbePrimaryLongBottom == NO)
    return name;
  return [@"primary-long-bottom" stringByAppendingString: [name substringFromIndex: [@"primary-long" length]]];
}
static BOOL QuirkProbePrimaryLongSubOK = NO;
static NSInteger QuirkProbePrimaryLongTarget = -1;   /* Menu 25's row in ☰ */
static BOOL QuirkProbePrimaryLongBackOK = NO;

static NSMenuView *
QuirkProbeLongVisibleMenuView (NSString *title)
{
  NSEnumerator *e = [[NSApp windows] objectEnumerator];
  NSWindow *window;

  while ((window = [e nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO
        && [[menuView menu] indexOfItemWithTitle: title] >= 0)
        return menuView;
    }
  return nil;
}

static void
QuirkProbePrimaryLongKey (unichar c, unsigned short code)
{
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", c], code);
}

- (void) notePrimaryLongChosen: (id)sender
{
  QuirkProbePrimaryLongChosen++;
}

- (NSMenu *) primaryLongMenu
{
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Long"]);
  NSString *appTitle = [[[NSBundle mainBundle] localizedInfoDictionary] objectForKey: @"ApplicationName"];
  NSMenu *appMenu;
  NSMenuItem *appItem;
  NSInteger i;

  /* The application item first, as GSTheme's -organizeMenu: wants
     (without one it makes one from another item with a submenu). ☰ lists
     its items last, after a separator; one disabled item. */
  if (appTitle == nil)
    appTitle = [[NSProcessInfo processInfo] processName];
  appMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: appTitle]);
  [appMenu addItemWithTitle: @"App item" action: NULL keyEquivalent: @""];
  appItem = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: appTitle action: NULL keyEquivalent: @""]);
  [appItem setSubmenu: appMenu];
  [menu addItem: appItem];

  /* Top level: Menu 0-29, each with a submenu (Child n), as an app's
     File, Edit, ... ☰ lists them first. */
  for (i = 0; i < 30; i++)
    {
      NSString *title = [NSString stringWithFormat: @"Menu %ld", (long)i];
      NSMenu *sub = AUTORELEASE ([[NSMenu alloc] initWithTitle: title]);
      NSMenuItem *item = [[NSMenuItem alloc] initWithTitle: title action: NULL keyEquivalent: @""];

      [sub addItemWithTitle: [NSString stringWithFormat: @"Child %ld", (long)i]
                     action: @selector(notePrimaryLongChosen:) keyEquivalent: @""];
      [item setSubmenu: sub];
      [menu addItem: item];
      RELEASE (item);
    }
  /* Loose items, which GSTheme moves into the application item: Row 0-30,
     0, 15, 16 and 30 disabled (no action: ☰'s copy validates them), a
     separator after Row 21. */
  for (i = 0; i <= 30; i++)
    {
      NSString *title = [NSString stringWithFormat: @"Row %ld", (long)i];
      SEL action = (i == 0 || i == 15 || i == 16 || i == 30) ? NULL : @selector(notePrimaryLongChosen:);
      NSMenuItem *item = [[NSMenuItem alloc] initWithTitle: title action: action keyEquivalent: @""];

      [menu addItem: item];
      RELEASE (item);
      if (i == 21)
        [menu addItem: [NSMenuItem separatorItem]];
    }
  return menu;
}

/* The walk, in the tracking loop: record, key, again; then Escape. */
- (void) primaryLongTick: (NSTimer *)timer
{
  NSMenuView *menuView = QuirkProbeLongVisibleMenuView (@"Row 29");

  if (menuView == nil)
    {
      [QuirkProbeLongSteps addObject: @"closed"];
      QuirkProbePrimaryLongKey (0x1b, 9);
      return;
    }
  if (QuirkProbeLongStep == 0)
    {
      NSInteger index = [menuView highlightedItemIndex];

      QuirkProbePrimaryLongPointerOnMenu = NSPointInRect ([NSEvent mouseLocation], [[menuView window] frame]);
      {
        NSMenu *shown = [menuView menu];
        NSInteger k;

        ASSIGN (QuirkProbePrimaryLongUsable, [NSMutableArray array]);
        for (k = 0; k < [shown numberOfItems]; k++)
          {
            NSMenuItem *it = (NSMenuItem *)[shown itemAtIndex: k];

            [QuirkProbePrimaryLongUsable addObject: [NSNumber numberWithBool: [it isSeparatorItem] == NO && [it isEnabled]]];
          }
        ASSIGN (QuirkProbePrimaryLongLayout, ([NSString stringWithFormat: @"%ld rows, first %@, last %@, menu window %@, screen %@",
          (long)[shown numberOfItems], [(NSMenuItem *)[shown itemAtIndex: 0] title],
          [(NSMenuItem *)[shown itemAtIndex: [shown numberOfItems] - 1] title],
          NSStringFromRect ([[menuView window] frame]), NSStringFromRect ([[[menuView window] screen] visibleFrame])]));
        QuirkProbePrimaryLongMenuFrame = [[menuView window] frame];
      }
      if (index < 0)
        [QuirkProbeLongSteps addObject: @"-"];
      else
        QuirkProbeLongRecord (menuView);
    }
  else
    QuirkProbeLongRecord (menuView);
  if (QuirkProbeLongStep < 2 * QuirkProbeLongKeys)
    {
      BOOL down = QuirkProbeLongStep < QuirkProbeLongKeys;

      QuirkProbePrimaryLongKey (down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey, down ? 116 : 111);
      QuirkProbeLongStep++;
      [self after: 0.05 perform: @selector(primaryLongTick:) mode: NSEventTrackingRunLoopMode];
      return;
    }
  QuirkProbePrimaryLongKey (0x1b, 9);
  ASSIGN (QuirkProbePrimaryLongEscapeTimer, [self after: 0.3 perform: @selector(primaryLongAfterEscape:) mode: NSEventTrackingRunLoopMode]);
}

/* Still tracking 0.3 s after Escape: it didn't close. */
- (void) primaryLongAfterEscape: (NSTimer *)timer
{
  QuirkProbePrimaryLongStillOpen = (QuirkProbeLongVisibleMenuView (@"Row 29") != nil);
}

/* The submenu: Down to Menu 25 (below the screen's first rows), Right,
   look; Left, look; Down, look; Escape. */
- (void) primaryLongSubTick: (NSTimer *)timer
{
  NSMenuView *menuView = QuirkProbeLongVisibleMenuView (@"Row 29");
  NSMenuView *subView = QuirkProbeLongVisibleMenuView (@"Child 25");

  if (menuView == nil)
    {
      [QuirkProbePrimaryLongNotes addObject: @"closed"];
      QuirkProbePrimaryLongKey (0x1b, 9);
      return;
    }
  if (QuirkProbePrimaryLongTarget < 0)
    QuirkProbePrimaryLongTarget = [[menuView menu] indexOfItemWithTitle: @"Menu 25"];
  if (QuirkProbePrimaryLongPhase < QuirkProbePrimaryLongTarget + 1)
    {
      QuirkProbePrimaryLongKey (NSDownArrowFunctionKey, 116);
      QuirkProbePrimaryLongPhase++;
      [self after: 0.05 perform: @selector(primaryLongSubTick:) mode: NSEventTrackingRunLoopMode];
      return;
    }
  switch (QuirkProbePrimaryLongPhase - (QuirkProbePrimaryLongTarget + 1))
    {
      case 0:
        {
          NSInteger index = [menuView highlightedItemIndex];

          [QuirkProbePrimaryLongNotes addObject: [NSString stringWithFormat: @"on %ld%@", (long)index,
            QuirkProbeHighlightInView (menuView, index) ? @"" : @"!"]];
          QuirkProbePrimaryLongKey (NSRightArrowFunctionKey, 114);
          break;
        }
      case 1:
        {
          NSInteger index = [menuView highlightedItemIndex];
          NSInteger target = QuirkProbePrimaryLongTarget;
          NSRect row = [menuView convertRect: [menuView rectOfItemAtIndex: target] toView: nil];
          NSRect subFrame = [[subView window] frame];
          NSRect parentFrame = [[menuView window] frame];
          CGFloat rowTop;

          row.origin = [[menuView window] convertBaseToScreen: row.origin];
          rowTop = NSMaxY (row);
          [QuirkProbePrimaryLongNotes addObject: [NSString stringWithFormat: @"Right: submenu %@, its row %ld; parent row %ld%@; submenu top %g vs the row's top %g, left %g vs the parent's right %g (left %g)",
            subView != nil ? @"open" : @"not open", (long)(subView != nil ? [subView highlightedItemIndex] : -9),
            (long)index, QuirkProbeHighlightInView (menuView, target) ? @"" : @"!",
            NSMaxY (subFrame), rowTop, NSMinX (subFrame), NSMaxX (parentFrame), NSMinX (parentFrame)]];
          QuirkProbePrimaryLongSubOK = (subView != nil && [subView highlightedItemIndex] == 0
            && index == target && QuirkProbeHighlightInView (menuView, target)
            && fabs (NSMaxY (subFrame) - rowTop) <= 12
            && (fabs (NSMinX (subFrame) - NSMaxX (parentFrame)) <= 12 || fabs (NSMaxX (subFrame) - NSMinX (parentFrame)) <= 12));
          QuirkProbePrimaryLongKey (NSLeftArrowFunctionKey, 113);
          break;
        }
      case 2:
        {
          NSInteger index = [menuView highlightedItemIndex];

          [QuirkProbePrimaryLongNotes addObject: [NSString stringWithFormat: @"Left: submenu %@; parent row %ld%@",
            subView != nil ? @"still open" : @"closed", (long)index, QuirkProbeHighlightInView (menuView, index) ? @"" : @"!"]];
          QuirkProbePrimaryLongBackOK = (subView == nil && index == QuirkProbePrimaryLongTarget
            && QuirkProbeHighlightInView (menuView, index));
          QuirkProbePrimaryLongKey (NSDownArrowFunctionKey, 116);
          break;
        }
      case 3:
        {
          NSInteger index = [menuView highlightedItemIndex];

          [QuirkProbePrimaryLongNotes addObject: [NSString stringWithFormat: @"Down: row %ld%@", (long)index,
            QuirkProbeHighlightInView (menuView, index) ? @"" : @"!"]];
          QuirkProbePrimaryLongBackOK = QuirkProbePrimaryLongBackOK && index == QuirkProbePrimaryLongTarget + 1
            && QuirkProbeHighlightInView (menuView, index);
          QuirkProbePrimaryLongKey (0x1b, 9);
          ASSIGN (QuirkProbePrimaryLongEscapeTimer, [self after: 0.3 perform: @selector(primaryLongAfterEscape:) mode: NSEventTrackingRunLoopMode]);
          return;
        }
    }
  QuirkProbePrimaryLongPhase++;
  [self after: 0.3 perform: @selector(primaryLongSubTick:) mode: NSEventTrackingRunLoopMode];
}

/* Opens ☰ of `window` by a click (the pointer on ☰) or Space (the pointer
   parked at `park`), then runs `selector` in the tracking loop. A click on
   the window closes it if nothing did within `limit` s. */
- (void) primaryLongOpen: (NSWindow *)window byClick: (BOOL)byClick park: (NSPoint)park
                    then: (SEL)selector limit: (NSTimeInterval)limit
{
  NSView *button = QuirkProbePrimaryButtonIn ([[window contentView] superview]);
  NSRect inWindow = [button convertRect: [button bounds] toView: nil];
  NSPoint point = NSMakePoint (NSMaxX (inWindow) - 23, NSMidY (inWindow));
  NSTimer *fallback;

  QuirkProbeEscapeNeededClick = NO;
  QuirkProbeDropStaleKeys ();
  [self after: 0.3 perform: selector mode: NSEventTrackingRunLoopMode];
  fallback = [NSTimer timerWithTimeInterval: limit target: self selector: @selector(keysCloseByClick:)
                                   userInfo: nil repeats: YES];
  [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
  if (byClick)
    {
      NSEvent *click = [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0 timestamp: 0
                                      windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1];

      [GSCurrentServer () setMouseLocation: [window convertBaseToScreen: point] onScreen: [[window screen] screenNumber]];
      QuirkProbeWarpSettled ([window convertBaseToScreen: point]);   /* #845: let the async warp land first */
      [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0 timestamp: 0
                                       windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 0]
               atStart: NO];
      [button mouseDown: click];
    }
  else
    {
      [GSCurrentServer () setMouseLocation: park onScreen: [[window screen] screenNumber]];
      [window makeFirstResponder: button];
      [NSApp sendEvent: [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0
                                        timestamp: 0 windowNumber: [window windowNumber] context: nil
                                       characters: @" " charactersIgnoringModifiers: @" "
                                        isARepeat: NO keyCode: 65]];
    }
  [fallback invalidate];
  /* A menu that closed within 0.3 s of Escape never ran this; left, it
     would fire in the next check's menu and count that one as this one's. */
  [QuirkProbePrimaryLongEscapeTimer invalidate];
  DESTROY (QuirkProbePrimaryLongEscapeTimer);
  QuirkProbeDispatchQueued ();
  QuirkProbeDropStaleKeys ();
}

/* Where the keys should end in ☰ as shown: they wrap and skip what
   can't be chosen; the first Down from nothing goes to the first row. */
static NSInteger
QuirkProbePrimaryLongExpect (NSInteger from, NSInteger step, NSInteger keys)
{
  NSInteger count = [QuirkProbePrimaryLongUsable count], index = from, k, n;

  for (k = 0; k < keys; k++)
    {
      for (n = 0; n < count; n++)
        {
          index = (index < 0 && step > 0) ? 0 : (index < 0 ? count - 1 : (index + step + count) % count);
          if ([[QuirkProbePrimaryLongUsable objectAtIndex: index] boolValue])
            break;
        }
    }
  return index;
}

static BOOL
QuirkProbePrimaryLongUnusable (NSInteger index)
{
  return index < 0 || index >= (NSInteger)[QuirkProbePrimaryLongUsable count]
    || [[QuirkProbePrimaryLongUsable objectAtIndex: index] boolValue] == NO;
}


/* Goal 3088: a long menu in the menu-bar style (the other case goal 3020
   left out). A window's in-window menu bar with "Long" (60 rows, Row 0..59)
   and "Other"; a click on "Long" opens it under its title; 70 Downs, then
   Escape. Each step's row must be in view on the screen, and the menu's
   window on the screen. Moves the pointer: only on the probe's own Xvfb. */
static NSMenuView *
QuirkProbeBarVisibleMenu (NSString *title)
{
  NSEnumerator *e = [[NSApp windows] objectEnumerator];
  NSWindow *window;

  while ((window = [e nextObject]) != nil)
    {
      NSMenuView *menuView = (NSMenuView *)QuirkProbeFindViewOfClass ([window contentView], [NSMenuView class]);

      if ([window isVisible] && menuView != nil && [menuView isHorizontal] == NO
        && [[menuView menu] indexOfItemWithTitle: title] >= 0)
        return menuView;
    }
  return nil;
}
static NSInteger QuirkProbeBarLongKeys = 0;
static NSString *QuirkProbeBarLongFrame = nil;
static BOOL QuirkProbeBarLongFrameOK = NO;
static CGFloat QuirkProbeBarLongTitleBottom = 0;   /* screen y of the title's bottom */

- (void) barLongTick: (NSTimer *)timer
{
  NSMenuView *view = QuirkProbeBarVisibleMenu (@"Row 1");

  if (view == nil)
    {
      if (QuirkProbeBarLongKeys == 0)
        {
          [QuirkProbeLongSteps addObject: @"closed"];
          QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
          [timer invalidate];
        }
      return;
    }
  if (QuirkProbeBarLongKeys == 0)
    {
      NSRect frame = [[view window] frame];

      ASSIGN (QuirkProbeBarLongFrame, NSStringFromRect (frame));
      QuirkProbeBarLongFrameOK = NSContainsRect (NSInsetRect ([[[view window] screen] visibleFrame], -0.5, -0.5), frame)
        && NSMaxY (frame) <= QuirkProbeBarLongTitleBottom + 1.0;
    }
  else
    QuirkProbeLongRecord (view);
  if (QuirkProbeBarLongKeys < 70)
    {
      QuirkProbeBarLongKeys++;
      QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)NSDownArrowFunctionKey], 116);
      return;
    }
  [timer invalidate];
  QuirkProbePostKey ([NSString stringWithFormat: @"%C", (unichar)0x1b], 9);
}

- (void) barLongRecord: (BOOL)ok name: (NSString *)name detail: (NSString *)detail
{
  if (ok)
    [self pass: name detail: detail];
  else
    [self fail: name detail: detail];
}

- (void) checkMenuBarLong
{
  NSMenu *original, *bar, *longMenu;
  NSMenuItem *holder;
  NSWindow *window;
  NSMenuView *barView = nil;
  NSEnumerator *enumerator;
  NSView *view;
  NSInteger i, index, maxRow = -1;
  NSTimer *ticker, *fallback;
  NSRect title;
  NSPoint point;
  NSString *summary;

  if (QuirkProbeUsesPrimaryMenu ())
    {
      [self skip: @"menubar-long" detail: @"needs -GnomeThemeMenuStyle menubar"];
      return;
    }
  if ([[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeOwnsDisplay"] == NO)
    {
      [self skip: @"menubar-long" detail: @"moves the pointer: only on the probe's own Xvfb"];
      return;
    }
  original = RETAIN ([NSApp mainMenu]);
  bar = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"QuirkProbe"]);
  longMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Long"]);
  for (i = 0; i < 60; i++)
    [[longMenu addItemWithTitle: [NSString stringWithFormat: @"Row %ld", (long)i] action: @selector(description) keyEquivalent: @""]
      setTarget: self];
  holder = [bar addItemWithTitle: @"Long" action: NULL keyEquivalent: @""];
  [bar setSubmenu: longMenu forItem: holder];
  holder = [bar addItemWithTitle: @"Other" action: NULL keyEquivalent: @""];
  [bar setSubmenu: AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Other"]) forItem: holder];
  [NSApp setMainMenu: bar];
  window = [self windowWithFrame: NSMakeRect (100, 500, 420, 200) title: @"QuirkProbe Menu Bar Long"];
  [window makeKeyAndOrderFront: nil];
  [window display];
  QuirkProbeKeysWindowNumber = [window windowNumber];
  enumerator = [[[[window contentView] superview] subviews] objectEnumerator];
  while ((view = [enumerator nextObject]) != nil && barView == nil)
    {
      NSMenuView *found = (NSMenuView *)QuirkProbeFindViewOfClass (view, [NSMenuView class]);

      if (found != nil && [found isHorizontal])
        barView = found;
    }
  index = [bar indexOfItemWithTitle: @"Long"];
  if (barView == nil || index < 0)
    {
      [self fail: @"menubar-long" detail: @"no in-window menu bar with Long"];
      [window orderOut: nil];
      [NSApp setMainMenu: original];
      RELEASE (original);
      return;
    }
  ASSIGN (QuirkProbeLongSteps, [NSMutableArray array]);
  QuirkProbeLongOut = 0;
  QuirkProbeBarLongKeys = 0;
  ASSIGN (QuirkProbeBarLongFrame, @"not seen");
  QuirkProbeBarLongFrameOK = NO;
  QuirkProbeDropStaleKeys ();
  title = [barView convertRect: [barView rectOfItemAtIndex: index] toView: nil];
  point = NSMakePoint (NSMidX (title), NSMidY (title));
  QuirkProbeBarLongTitleBottom = [window convertBaseToScreen: NSMakePoint (NSMinX (title), NSMinY (title))].y;
  [GSCurrentServer () setMouseLocation: [window convertBaseToScreen: point]
                              onScreen: [[window screen] screenNumber]];
  QuirkProbeWarpSettled ([window convertBaseToScreen: point]);   /* #845: let the async warp land first */
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: point modifierFlags: 0 timestamp: 0
                                   windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 0]
           atStart: NO];
  ticker = [NSTimer timerWithTimeInterval: 0.06 target: self selector: @selector(barLongTick:) userInfo: nil repeats: YES];
  [[NSRunLoop currentRunLoop] addTimer: ticker forMode: NSEventTrackingRunLoopMode];
  QuirkProbeEscapeNeededClick = NO;
  fallback = [NSTimer timerWithTimeInterval: 8.0 target: self selector: @selector(keysCloseByClick:) userInfo: nil repeats: YES];
  [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
  [barView mouseDown: [NSEvent mouseEventWithType: NSLeftMouseDown location: point modifierFlags: 0 timestamp: 0
                                     windowNumber: [window windowNumber] context: nil eventNumber: 0 clickCount: 1 pressure: 1]];
  [ticker invalidate];
  [fallback invalidate];
  QuirkProbeDispatchQueued ();
  for (i = 0; i < (NSInteger)[QuirkProbeLongSteps count]; i++)
    maxRow = MAX (maxRow, [[QuirkProbeLongSteps objectAtIndex: i] integerValue]);
  summary = [QuirkProbeLongSteps componentsJoinedByString: @" "];
  [self barLongRecord: QuirkProbeBarLongFrameOK name: @"menubar-long-place"
        detail: [NSString stringWithFormat: @"Long's window %@ (want on the screen %@, its top at or under the title's bottom %.0f)", QuirkProbeBarLongFrame,
                          NSStringFromRect ([[window screen] visibleFrame]), QuirkProbeBarLongTitleBottom]];
  [self barLongRecord: ([QuirkProbeLongSteps count] >= 60 && QuirkProbeLongOut == 0 && maxRow == 59 && QuirkProbeEscapeNeededClick == NO)
          name: @"menubar-long-keys"
        detail: [NSString stringWithFormat: @"70 Downs: want every step in view (%ld were not), the last row reached (%ld), Escape to close (%@): %@",
                          (long)QuirkProbeLongOut, (long)maxRow, QuirkProbeEscapeNeededClick ? @"it didn't" : @"it did", summary]];
  [window orderOut: nil];
  [NSApp setMainMenu: original];
  RELEASE (original);
}

- (void) checkPrimaryMenuLong
{
  NSMenu *original;
  NSWindow *window;
  NSRect screen;
  NSPoint park;
  int mode;

  if (QuirkProbeUsesPrimaryMenu () == NO)
    {
      [self skip: QuirkProbeLongName (@"primary-long") detail: @"needs -GnomeThemeMenuStyle primary"];
      return;
    }
  original = RETAIN ([NSApp mainMenu]);
  [NSApp setMainMenu: [self primaryLongMenu]];
  QuirkProbePrimaryLongBottom = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeLongBottom"];
  window = [self windowWithFrame: (QuirkProbePrimaryLongBottom ? NSMakeRect (100, 4, 420, 90) : NSMakeRect (100, 200, 420, 220))
                           title: @"QuirkProbe Long ☰"];
  [window makeKeyAndOrderFront: nil];
  [window display];
  QuirkProbeKeysWindowNumber = [window windowNumber];
  screen = [[window screen] frame];
  park = NSMakePoint (NSMaxX (screen) - 180, NSMidY (screen));
  if (QuirkProbePrimaryButtonIn ([[window contentView] superview]) == nil)
    {
      [self skip: QuirkProbeLongName (@"primary-long") detail: @"no ☰ in the window"];
      [window orderOut: nil];
      [NSApp setMainMenu: original];
      RELEASE (original);
      return;
    }

  for (mode = 0; mode < 2; mode++)
    {
      BOOL byClick = (mode == 0);
      NSString *name = QuirkProbeLongName (byClick ? @"primary-long-click" : @"primary-long-space");
      NSInteger downEnd, upEnd, bad = 0, i, wantDown, wantUp;
      NSString *summary, *detail;

      ASSIGN (QuirkProbeLongSteps, [NSMutableArray array]);
      QuirkProbeLongStep = 0;
      QuirkProbeLongOut = 0;
      QuirkProbePrimaryLongChosen = 0;
      QuirkProbePrimaryLongStillOpen = NO;
      QuirkProbePrimaryLongPointerOnMenu = NO;
      [self primaryLongOpen: window byClick: byClick park: park then: @selector(primaryLongTick:) limit: 15];
      for (i = 1; i < (NSInteger)[QuirkProbeLongSteps count]; i++)
        {
          NSString *step = [QuirkProbeLongSteps objectAtIndex: i];
          NSInteger index = [step integerValue];

          if ([step isEqualToString: @"closed"] || QuirkProbePrimaryLongUnusable (index))
            bad++;
        }
      summary = QuirkProbeLongSummary (QuirkProbeLongSteps, &downEnd, &upEnd);
      wantDown = QuirkProbePrimaryLongExpect (-1, 1, QuirkProbeLongKeys);
      wantUp = QuirkProbePrimaryLongExpect (wantDown, -1, QuirkProbeLongKeys);
      detail = [NSString stringWithFormat: @"%@; want Down 64 to wrap to %ld, Up 64 back to %ld, every step in view, none on an unusable row (%ld were), Escape to close (%@), nothing chosen (%ld); pointer %@: %@",
        QuirkProbePrimaryLongLayout, (long)wantDown, (long)wantUp, (long)bad, QuirkProbePrimaryLongStillOpen || QuirkProbeEscapeNeededClick ? @"it didn't" : @"it did",
        (long)QuirkProbePrimaryLongChosen, QuirkProbePrimaryLongPointerOnMenu ? @"on the menu" : @"off the menu", summary];
      if ([QuirkProbeLongSteps count] < 2)
        [self fail: name detail: [NSString stringWithFormat: @"☰ didn't open or walk: %@", detail]];
      else if (downEnd == wantDown && upEnd == wantUp && QuirkProbeLongOut == 0 && bad == 0
        && QuirkProbePrimaryLongStillOpen == NO && QuirkProbeEscapeNeededClick == NO && QuirkProbePrimaryLongChosen == 0
        && (byClick || QuirkProbePrimaryLongPointerOnMenu == NO))
        [self pass: name detail: detail];
      else
        [self fail: name detail: detail];
    }

  /* Where the menu went: on the screen, and (an observation) whether it
     covers ☰. */
  {
    NSRect visible = [[window screen] visibleFrame];
    NSView *button = QuirkProbePrimaryButtonIn ([[window contentView] superview]);
    NSRect inWindow = [button convertRect: [button bounds] toView: nil];
    NSRect buttonOnScreen;

    /* ☰ is the 46 points at that view's right end (where the probe clicks). */
    inWindow = NSMakeRect (NSMaxX (inWindow) - 46, NSMinY (inWindow), 46, NSHeight (inWindow));
    buttonOnScreen = inWindow;
    buttonOnScreen.origin = [window convertBaseToScreen: inWindow.origin];
    BOOL onScreen = NSContainsRect (NSInsetRect (visible, -0.5, -0.5), QuirkProbePrimaryLongMenuFrame);
    NSString *detail = [NSString stringWithFormat: @"menu window %@ in %@ (want inside); ☰ %@ %@ by the menu; room below ☰ %.0f",
      NSStringFromRect (QuirkProbePrimaryLongMenuFrame), NSStringFromRect (visible), NSStringFromRect (buttonOnScreen),
      NSIntersectsRect (buttonOnScreen, QuirkProbePrimaryLongMenuFrame) ? @"covered" : @"not covered",
      NSMinY (buttonOnScreen) - NSMinY (visible)];

    if (onScreen && NSHeight (QuirkProbePrimaryLongMenuFrame) > 0)
      [self pass: QuirkProbeLongName (@"primary-long-place") detail: detail];
    else
      [self fail: QuirkProbeLongName (@"primary-long-place") detail: detail];
  }

  /* The submenu, by click. */
  {
    NSString *detail;

    ASSIGN (QuirkProbePrimaryLongNotes, [NSMutableArray array]);
    QuirkProbePrimaryLongPhase = 0;
    QuirkProbePrimaryLongTarget = -1;
    QuirkProbePrimaryLongSubOK = NO;
    QuirkProbePrimaryLongBackOK = NO;
    QuirkProbePrimaryLongChosen = 0;
    QuirkProbePrimaryLongStillOpen = NO;
    [self primaryLongOpen: window byClick: YES park: park then: @selector(primaryLongSubTick:) limit: 8];
    detail = [NSString stringWithFormat: @"Menu 25 at row %ld; want Down to it in view, Right to open Child 25 beside it (top within 12 of the row's) with the row kept, Left to close it back to the row, Down to the next, Escape to close (%@), nothing chosen (%ld): %@",
      (long)QuirkProbePrimaryLongTarget,
      QuirkProbePrimaryLongStillOpen || QuirkProbeEscapeNeededClick ? @"it didn't" : @"it did",
      (long)QuirkProbePrimaryLongChosen, [QuirkProbePrimaryLongNotes componentsJoinedByString: @"; "]];
    if (QuirkProbePrimaryLongSubOK && QuirkProbePrimaryLongChosen == 0 && QuirkProbeEscapeNeededClick == NO)
      [self pass: QuirkProbeLongName (@"primary-long-submenu-open") detail: detail];
    else
      [self fail: QuirkProbeLongName (@"primary-long-submenu-open") detail: detail];
    if (QuirkProbePrimaryLongBackOK && QuirkProbePrimaryLongStillOpen == NO && QuirkProbeEscapeNeededClick == NO)
      [self pass: QuirkProbeLongName (@"primary-long-submenu-back") detail: detail];
    else
      [self fail: QuirkProbeLongName (@"primary-long-submenu-back") detail: detail];
  }

  [window orderOut: nil];
  [NSApp setMainMenu: original];
  RELEASE (original);
}

- (void) checkPopUpKeysMouseOpened
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (120, 260, 320, 160) title: @"QuirkProbe Pop-up Click"];
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 60, 200, 34) pullsDown: NO]);
  NSRect inWindow;
  NSEvent *click;
  NSString *detail;
  NSArray *want = [NSArray arrayWithObjects: @"Down 3", @"Down 3", @"Down 3", @"Up 0", nil];
  BOOL ok;

  [popUp setAutoenablesItems: NO];
  [popUp addItemsWithTitles: [NSArray arrayWithObjects: @"Alpha", @"Bravo", @"Delta", @"Echo", nil]];
  [[popUp itemAtIndex: 1] setEnabled: NO];
  [[popUp menu] insertItem: [NSMenuItem separatorItem] atIndex: 2];
  [[popUp itemAtIndex: 4] setEnabled: NO];
  [popUp selectItemAtIndex: 0];
  [[window contentView] addSubview: popUp];
  [window makeKeyAndOrderFront: nil];
  [window display];
  inWindow = [popUp convertRect: [popUp bounds] toView: nil];
  QuirkProbeMousePopUp = popUp;
  ASSIGN (QuirkProbeMouseSteps, [NSMutableArray array]);
  QuirkProbeMouseStep = 0;
  click = [NSEvent mouseEventWithType: NSLeftMouseDown location: NSMakePoint (NSMidX (inWindow), NSMidY (inWindow))
                        modifierFlags: 0 timestamp: 0 windowNumber: [window windowNumber] context: nil
                          eventNumber: 0 clickCount: 1 pressure: 1];
  /* A click: released at once, so the menu stays open. */
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp location: [click locationInWindow] modifierFlags: 0
                                      timestamp: 0 windowNumber: [window windowNumber] context: nil
                                    eventNumber: 0 clickCount: 1 pressure: 0]
           atStart: NO];
  [self after: 0.3 perform: @selector(popUpMouseTick:) mode: NSEventTrackingRunLoopMode];
  [popUp mouseDown: click];
  /* Keys that reached the popup only after tracking ended are processed now. */
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.2]];
  detail = [NSString stringWithFormat: @"click-opened, items Alpha, Bravo (disabled), --, Delta, Echo (disabled): %@ (want open shown 0, Down 3, 3, 3, Up 0); first responder %@; menu open after: %@; selected after it closed: %ld",
    [QuirkProbeMouseSteps componentsJoinedByString: @"; "], [[window firstResponder] class],
    [[[[popUp menu] menuRepresentation] window] isVisible] ? @"yes" : @"no", (long)[popUp indexOfSelectedItem]];
  ok = [QuirkProbeMouseSteps count] == 5
    && [[QuirkProbeMouseSteps subarrayWithRange: NSMakeRange (1, 4)] isEqualToArray: want];
  if (ok)
    [self pass: @"popup-keys-mouse-opened" detail: detail];
  else if ([QuirkProbeMouseSteps count] == 5
    && [[QuirkProbeMouseSteps subarrayWithRange: NSMakeRange (1, 4)] isEqualToArray:
         [NSArray arrayWithObjects: @"Down -1", @"Down -1", @"Down -1", @"Up -1", nil]])
    /* libs-gui: a click-opened pop-up runs -[NSMenuView trackWithEvent:],
       whose event mask takes no key events, so the arrows wait in the
       queue until the menu closes and never reach the theme. */
    [self known: @"popup-keys-mouse-opened"
         detail: [NSString stringWithFormat: @"libs-gui's menu tracking loop takes no keys: %@", detail]];
  else
    [self fail: @"popup-keys-mouse-opened" detail: detail];
  [[[[popUp menu] menuRepresentation] window] orderOut: nil];
  [window orderOut: nil];
  QuirkProbeMousePopUp = nil;
}

/* With -GnomeThemeMenuStyle primary: a window without a toolbar shows a
   slim bar holding ☰; a window with one shows ☰ at the toolbar's end and no
   menu bar; clicking ☰ shows the main menu vertically under it. */
- (void) checkPrimaryMenu
{
  NSView *barButton;
  NSString *detail;
  NSRect buttonInWindow;
  NSEvent *click;

  if (QuirkProbeUsesPrimaryMenu () == NO)
    {
      [self skip: @"primary-menu" detail: @"needs -GnomeThemeMenuStyle primary or -ProbeMenuDefault YES"];
      return;
    }

  if (QuirkProbeDrawsDecorations ())
    {
      [self checkPrimaryMenuInHeaderBar];
    }
  else
    {
      [self checkPrimaryMenuInMenuBar];
    }

  /* Open it, with an application menu and an Edit menu added: the click's
     tracking loop runs until -inspectPrimaryMenu: closes the menu. */
  {
    NSMenu *mainMenu = [NSApp mainMenu];
    NSString *name = [[NSProcessInfo processInfo] processName];
    NSMenu *appMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: name]);
    NSMenu *editMenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Edit"]);
    NSMenuItem *appItem = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: name action: NULL keyEquivalent: @""]);
    NSMenuItem *editItem = AUTORELEASE ([[NSMenuItem alloc] initWithTitle: @"Edit" action: NULL keyEquivalent: @""]);

    [appMenu addItemWithTitle: @"Preferences…" action: NULL keyEquivalent: @","];
    [appMenu addItemWithTitle: @"About QuirkProbe" action: @selector(orderFrontStandardAboutPanel:) keyEquivalent: @""];
    [editMenu addItemWithTitle: @"Copy" action: @selector(copy:) keyEquivalent: @"c"];
    [appItem setSubmenu: appMenu];
    [editItem setSubmenu: editMenu];
    [mainMenu insertItem: appItem atIndex: 0];
    [mainMenu addItem: editItem];
    _primaryExtraItems = [[NSArray alloc] initWithObjects: appItem, editItem, nil];
  }
  ASSIGN (QuirkProbePrimaryTitles, [NSMutableArray array]);
  /* Changing the main menu gives the window a new menu view and ☰. */
  barButton = QuirkProbePrimaryButtonIn ([[_controlsWindow contentView] superview]);
  buttonInWindow = [barButton convertRect: [barButton bounds] toView: nil];
  click = [NSEvent mouseEventWithType: NSLeftMouseDown
                             location: NSMakePoint (NSMaxX (buttonInWindow) - 23, NSMidY (buttonInWindow))
                        modifierFlags: 0
                            timestamp: 0
                         windowNumber: [_controlsWindow windowNumber]
                              context: nil
                          eventNumber: 0
                           clickCount: 1
                             pressure: 1.0];
  /* A click: the menu opens on the release and stays open. */
  [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp
                                       location: [click locationInWindow]
                                  modifierFlags: 0
                                      timestamp: 0
                                   windowNumber: [_controlsWindow windowNumber]
                                        context: nil
                                    eventNumber: 0
                                     clickCount: 1
                                       pressure: 0.0]
           atStart: NO];
  [self after: 0.3 perform: @selector(inspectPrimaryMenu:) mode: NSEventTrackingRunLoopMode];
  [barButton mouseDown: click];
  {
    NSEnumerator *extras = [_primaryExtraItems objectEnumerator];
    NSMenuItem *extra;

    while ((extra = [extras nextObject]) != nil)
      {
        [[NSApp mainMenu] removeItem: extra];
      }
    DESTROY (_primaryExtraItems);
  }

  detail = [NSString stringWithFormat: @"menu %@ at %@, the button's right edge at %g",
    [QuirkProbePrimaryTitles componentsJoinedByString: @" | "], NSStringFromRect (QuirkProbePrimaryFrame),
    [_controlsWindow convertBaseToScreen: NSMakePoint (NSMaxX (buttonInWindow) - 6, 0)].x];
  /* Escape closes it. */
  {
    NSTimer *fallback;
    NSTimer *escape;

    barButton = QuirkProbePrimaryButtonIn ([[_controlsWindow contentView] superview]);
    [NSApp postEvent: [NSEvent mouseEventWithType: NSLeftMouseUp
                                         location: [click locationInWindow]
                                    modifierFlags: 0
                                        timestamp: 0
                                     windowNumber: [_controlsWindow windowNumber]
                                          context: nil
                                      eventNumber: 0
                                       clickCount: 1
                                         pressure: 0.0]
             atStart: NO];
    QuirkProbeEscapeNeededClick = NO;
    QuirkProbeEscapePressed = NO;
    escape = [self after: 0.3 perform: @selector(pressEscape:) mode: NSEventTrackingRunLoopMode];
    fallback = [NSTimer timerWithTimeInterval: 1.5 target: self selector: @selector(keysCloseByClick:)
                                     userInfo: nil repeats: YES];
    [[NSRunLoop currentRunLoop] addTimer: fallback forMode: NSEventTrackingRunLoopMode];
    [barButton mouseDown: click];
    [fallback invalidate];
    [escape invalidate];
    QuirkProbeDropStaleKeys ();
    if (QuirkProbeEscapePressed == NO)
      [self fail: @"primary-menu-escape" detail: @"the menu had closed before Escape (or never opened)"];
    else if (QuirkProbeEscapeNeededClick == NO)
      [self pass: @"primary-menu-escape" detail: @"Escape closed the menu"];
    else
      [self fail: @"primary-menu-escape" detail: @"the menu stayed open after Escape"];
  }

  /* The app's menus in order, then its application menu's items. */
  if ([[QuirkProbePrimaryTitles componentsJoinedByString: @" | "]
        isEqualToString: @"File | Edit | -- | Preferences… | About QuirkProbe"]
    && fabs (NSMaxX (QuirkProbePrimaryFrame) - [_controlsWindow convertBaseToScreen: NSMakePoint (NSMaxX (buttonInWindow) - 6, 0)].x) < 1.0)
    [self pass: @"primary-menu-opens" detail: detail];
  else
    [self fail: @"primary-menu-opens" detail: detail];
}

/* Without the header bar, the ☰ is in a slim bar, or at the toolbar's end
   when the window shows one. */
- (void) checkPrimaryMenuInMenuBar
{
  NSView *controlsFrame = [[_controlsWindow contentView] superview];
  NSView *toolbarFrame = [[_toolbarWindow contentView] superview];
  NSMenuView *controlsBar = (NSMenuView *)QuirkProbeFindViewOfClass (controlsFrame, [NSMenuView class]);
  NSMenuView *toolbarBar = (NSMenuView *)QuirkProbeFindViewOfClass (toolbarFrame, [NSMenuView class]);
  NSView *barButton = QuirkProbePrimaryButtonIn (controlsBar);
  NSView *toolbarView = QuirkProbeFindViewOfClass (toolbarFrame, NSClassFromString (@"GSToolbarView"));
  NSView *toolbarButton = QuirkProbePrimaryButtonIn (toolbarFrame);
  NSString *detail;

  detail = [NSString stringWithFormat: @"bar %gpt high with %@; toolbar window: bar %gpt, ☰ %@ beside a toolbar ending at %g",
    NSHeight ([controlsBar frame]), barButton != nil ? @"☰" : @"no ☰",
    NSHeight ([toolbarBar frame]), NSStringFromRect ([toolbarButton frame]), NSMaxX ([toolbarView frame])];
  if (barButton != nil && NSHeight ([controlsBar frame]) >= 34 && ([toolbarBar superview] == nil || NSHeight ([toolbarBar frame]) == 0)
    && toolbarButton != nil && NSMinX ([toolbarButton frame]) == NSMaxX ([toolbarView frame])
    && NSMaxX ([toolbarButton frame]) == NSMaxX ([toolbarFrame bounds]))
    [self pass: @"primary-menu-placement" detail: detail];
  else
    [self fail: @"primary-menu-placement" detail: detail];

  /* Hiding the toolbar moves ☰ to a bar; showing it again moves it back.
     The content view keeps meeting the bar or toolbar with no gap. */
  {
    NSToolbar *toolbar = [_toolbarWindow toolbar];
    NSView *content = [_toolbarWindow contentView];
    NSMenuView *bar;
    CGFloat hiddenBar, hiddenGap, shownGap;

    BOOL settled;

    [toolbar setVisible: NO];
    settled = QuirkProbeSettleWindow (_toolbarWindow);
    bar = (NSMenuView *)QuirkProbeFindViewOfClass (toolbarFrame, [NSMenuView class]);
    hiddenBar = NSHeight ([bar frame]);
    hiddenGap = NSMinY ([bar frame]) - NSMaxY ([content frame]);
    [toolbar setVisible: YES];
    settled = QuirkProbeSettleWindow (_toolbarWindow) && settled;
    toolbarView = QuirkProbeFindViewOfClass (toolbarFrame, NSClassFromString (@"GSToolbarView"));
    toolbarButton = QuirkProbePrimaryButtonIn (toolbarFrame);
    shownGap = NSMinY ([toolbarView frame]) - NSMaxY ([content frame]);
    detail = [NSString stringWithFormat: @"toolbar hidden: bar %gpt, %gpt above the content; shown: toolbar %gpt above it, ☰ %@%@",
      hiddenBar, hiddenGap, shownGap, NSStringFromRect ([toolbarButton frame]),
      settled ? @"" : @"; the window frame did not settle within 3 s"];
    if (settled && hiddenBar >= 34 && QuirkProbePrimaryButtonIn (bar) != nil && fabs (hiddenGap) <= 1 && fabs (shownGap) <= 1
      && [toolbarButton window] == _toolbarWindow && NSMinX ([toolbarButton frame]) == NSMaxX ([toolbarView frame]))
      [self pass: @"primary-menu-toolbar-toggle" detail: detail];
    else
      [self fail: @"primary-menu-toolbar-toggle" detail: detail];
  }
}

/* With the header bar, the ☰ is in it: at the bar's end, or 6pt before the
   window buttons (the ☰ view keeps that margin at its right). There's no
   menu bar row, and the toolbar isn't narrowed for it. */
- (void) checkPrimaryMenuInHeaderBar
{
  NSView *controlsFrame = [[_controlsWindow contentView] superview];
  NSView *headerFrame = [[_headerWindow contentView] superview];
  NSView *toolbarFrame = [[_toolbarWindow contentView] superview];
  NSView *controlsButton = QuirkProbePrimaryButtonIn (controlsFrame);
  NSView *headerButton = QuirkProbePrimaryButtonIn (headerFrame);
  NSView *toolbarButton = QuirkProbePrimaryButtonIn (toolbarFrame);
  NSArray *windowButtons = QuirkProbeWindowButtons (headerFrame);
  NSMenuView *bar = (NSMenuView *)QuirkProbeFindViewOfClass (controlsFrame, [NSMenuView class]);
  NSView *toolbarView = QuirkProbeFindViewOfClass (toolbarFrame, NSClassFromString (@"GSToolbarView"));
  NSView *content = [_toolbarWindow contentView];
  NSToolbar *toolbar = [_toolbarWindow toolbar];
  CGFloat hiddenGap, shownGap;
  BOOL settled;
  NSString *detail;

  detail = [NSString stringWithFormat: @"☰ %@ in a %gpt-wide frame, %gpt from the top; ☰ %@ before buttons from %g; menu bar %gpt; toolbar to %g, content to %g",
    NSStringFromRect ([controlsButton frame]), NSWidth ([controlsFrame bounds]),
    QuirkProbeTopGap (controlsFrame, [controlsButton frame]), NSStringFromRect ([headerButton frame]),
    [windowButtons count] > 0 ? NSMinX ([[windowButtons objectAtIndex: 0] frame]) : -1.0,
    NSHeight ([bar frame]), NSMaxX ([toolbarView frame]), NSMaxX ([content frame])];
  if ([controlsButton superview] == controlsFrame && NSMaxX ([controlsButton frame]) == NSMaxX ([controlsFrame bounds])
    && QuirkProbeTopGap (controlsFrame, [controlsButton frame]) == 0 && NSHeight ([controlsButton frame]) == 46
    && [headerButton superview] == headerFrame && [windowButtons count] > 0
    && NSMaxX ([headerButton frame]) == NSMinX ([[windowButtons objectAtIndex: 0] frame])
    && (bar == nil || [bar superview] == nil || NSHeight ([bar frame]) == 0)
    && [toolbarButton superview] == toolbarFrame && NSMaxX ([toolbarView frame]) == NSMaxX ([content frame]))
    [self pass: @"primary-menu-placement" detail: detail];
  else
    [self fail: @"primary-menu-placement" detail: detail];

  /* Hiding the toolbar leaves no bar: the content meets the header bar. */
  [toolbar setVisible: NO];
  settled = QuirkProbeSettleWindow (_toolbarWindow);
  hiddenGap = QuirkProbeTopGap (toolbarFrame, [content frame]);
  [toolbar setVisible: YES];
  settled = QuirkProbeSettleWindow (_toolbarWindow) && settled;
  toolbarView = QuirkProbeFindViewOfClass (toolbarFrame, NSClassFromString (@"GSToolbarView"));
  shownGap = QuirkProbeTopGap (toolbarFrame, [toolbarView frame]);
  detail = [NSString stringWithFormat: @"toolbar hidden: content %gpt from the top; shown: toolbar %gpt from the top, %gpt above the content%@",
    hiddenGap, shownGap, NSMinY ([toolbarView frame]) - NSMaxY ([content frame]),
    settled ? @"" : @"; the window frame did not settle within 3 s"];
  if (settled && hiddenGap == 46 && shownGap == 46 && fabs (NSMinY ([toolbarView frame]) - NSMaxY ([content frame])) <= 1
    && [QuirkProbePrimaryButtonIn (toolbarFrame) superview] == toolbarFrame)
    [self pass: @"primary-menu-toolbar-toggle" detail: detail];
  else
    [self fail: @"primary-menu-toolbar-toggle" detail: detail];
}

/* The header bar the theme draws when GNUstep draws the decorations,
   measured against libadwaita 1.7 (Reference/HeaderBar). */
- (void) checkHeaderBar
{
  NSView *frameView = [[_headerWindow contentView] superview];
  NSRect bounds = [frameView bounds];
  NSArray *buttons = QuirkProbeWindowButtons (frameView);
  NSButton *closeButton = [buttons lastObject];
  NSString *detail;
  NSRect titleInk = NSZeroRect;
  NSUInteger barBackground = 750;
  /* Set by run-quirk-probe.sh for QUIRK_PROBE_STYLE=high-contrast. */
  BOOL highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"header-bar" detail: @"needs -GSX11HandlesWindowDecorations NO"];
      return;
    }

  /* A 46pt bar; 34pt buttons 6pt from the top and the end, 3pt apart, in
     button-layout's order (appmenu:minimize,maximize,close here). */
  {
    NSMutableArray *parts = [NSMutableArray array];
    NSEnumerator *enumerator = [[frameView subviews] objectEnumerator];
    NSView *subview;
    CGFloat below = NSHeight (bounds);
    BOOL ok = [frameView isKindOfClass: NSClassFromString (@"GnomeThemeHeaderBarDecorationView")] && [buttons count] == 3;
    NSUInteger i;

    while ((subview = [enumerator nextObject]) != nil)
      {
        if ([buttons containsObject: subview] == NO && subview != QuirkProbePrimaryButtonIn (frameView))
          {
            below = MIN (below, QuirkProbeTopGap (frameView, [subview frame]));
          }
      }
    for (i = 0; i < [buttons count]; i++)
      {
        NSButton *button = [buttons objectAtIndex: i];
        NSRect frame = [button frame];
        NSInteger expected[] = { NSWindowMiniaturizeButton, NSWindowZoomButton, NSWindowCloseButton };

        [parts addObject: [NSString stringWithFormat: @"%ld at %@", (long)[button tag], NSStringFromRect (frame)]];
        ok = ok && i < 3 && [button tag] == expected[i] && NSWidth (frame) == 34 && NSHeight (frame) == 34
          && QuirkProbeTopGap (frameView, frame) == 6
          && (i == 0 || NSMinX (frame) - NSMaxX ([[buttons objectAtIndex: i - 1] frame]) == 3);
      }
    ok = ok && NSMaxX ([closeButton frame]) == NSMaxX (bounds) - 6 && below == 46;
    detail = [NSString stringWithFormat: @"%@ in %@; content %gpt from the top; buttons %@",
      NSStringFromClass ([frameView class]), NSStringFromRect (bounds), below,
      [parts componentsJoinedByString: @", "]];
    if (ok)
      [self pass: @"header-bar-layout" detail: detail];
    else
      [self fail: @"header-bar-layout" detail: detail];
  }

  /* Rendered: the bold title centred on the window (or, when that would
     reach them, 6pt clear of the controls at the end, as GTK's centre box
     shifts it) with its ink 17px from the top (as libadwaita's), and a
     circle 10% of the text colour behind the buttons. */
  {
    NSBitmapImageRep *rep;
    QuirkProbeInk title, circle, background, ring;
    NSRect closeFrame = [closeButton frame];
    NSView *menuButton = QuirkProbePrimaryButtonIn (frameView);
    CGFloat circleY = QuirkProbeTopGap (frameView, closeFrame) + 17;
    CGFloat centre, expected, end;
    long circleContrast, ringContrast;

    /* Renders come from the backing store: draw the focus change first. */
    [_headerWindow makeKeyWindow];
    [_headerWindow displayIfNeeded];
    rep = QuirkProbeRender (frameView);
    barBackground = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (20, 4, 4, 4)).darkest;
    QuirkProbeInkBackground = barBackground;
    /* Inside the border, up to the buttons, or the ☰ before them in the
       primary menu's run. */
    title = QuirkProbeMeasureIn (rep, QuirkProbeIsInk,
                                 NSMakeRect (1, 1, NSMinX (menuButton != nil ? [menuButton frame]
                                                           : [[buttons objectAtIndex: 0] frame]) - 1, 44));
    titleInk = NSMakeRect (title.minX, title.minY, title.width, title.height);
    centre = title.minX + title.width / 2.0;
    end = NSMinX (menuButton != nil ? [menuButton frame] : [[buttons objectAtIndex: 0] frame]) - 6;
    expected = MIN (NSWidth (bounds) / 2.0, end - title.width / 2.0);
    circle = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (NSMinX (closeFrame) + 6, circleY - 1, 2, 3));
    background = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (NSMinX (closeFrame) - 2, circleY - 1, 1, 3));
    /* The circle's left edge: its ring in high contrast. */
    ring = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (NSMinX (closeFrame) + 5, circleY - 1, 1, 3));
    circleContrast = labs ((long)circle.darkest - (long)background.darkest);
    ringContrast = labs ((long)ring.darkest - (long)background.darkest);
    detail = [NSString stringWithFormat: @"title ink %ldx%ld at (%ld, %ld), centre %g (expected %g); circle %lu, its edge %lu, on %lu%@",
      (long)title.width, (long)title.height, (long)title.minX, (long)title.minY, centre, expected,
      (unsigned long)circle.darkest, (unsigned long)ring.darkest, (unsigned long)background.darkest,
      highContrast ? @" (high contrast: a ring)" : @""];
    if (title.count > 0 && fabs (centre - expected) <= 3 && title.minY >= 16 && title.minY <= 18
      && title.height >= 10 && title.height <= 14
      && circleContrast > 30 && circleContrast < 110
      && (highContrast == NO || ringContrast > circleContrast + 60))
      [self pass: @"header-bar-render" detail: detail];
    else
      [self fail: @"header-bar-render" detail: detail];
  }

  /* Another window key: the title dims, as GTK's backdrop state. */
  {
    NSUInteger focused = QuirkProbeContrast (QuirkProbeMeasureIn (QuirkProbeRender (frameView), QuirkProbeIsAnyPixel, titleInk),
                                             barBackground);
    NSUInteger dimmed;

    [_controlsWindow makeKeyWindow];
    [_headerWindow displayIfNeeded];
    dimmed = QuirkProbeContrast (QuirkProbeMeasureIn (QuirkProbeRender (frameView), QuirkProbeIsAnyPixel, titleInk),
                                 barBackground);
    detail = [NSString stringWithFormat: @"title's contrast with the bar %lu focused, %lu not", (unsigned long)focused, (unsigned long)dimmed];
    if (focused >= 450 && dimmed + 150 <= focused)
      [self pass: @"header-bar-backdrop" detail: detail];
    else
      [self fail: @"header-bar-backdrop" detail: detail];
  }

  /* Edges resize: the frame view takes clicks there, over the content.
     A window that can't be resized leaves them to the content. */
  {
    NSView *controlsFrame = [[_controlsWindow contentView] superview];
    CGFloat midY = NSMidY (bounds) - 20;
    BOOL edges = [frameView hitTest: NSMakePoint (2, midY)] == frameView
      && [frameView hitTest: NSMakePoint (NSMaxX (bounds) - 2, midY)] == frameView
      && [frameView hitTest: NSMakePoint (NSMidX (bounds), 2)] == frameView
      && [frameView hitTest: NSMakePoint (3, 3)] == frameView;
    NSView *inside = [frameView hitTest: NSMakePoint (12, midY)];
    NSView *fixed = [controlsFrame hitTest: NSMakePoint (2, 100)];

    NSCursor *leftCursor, *cornerCursor, *insideCursor;

    /* The cursor shows the resize direction. */
    [_headerWindow makeKeyWindow];
    [_headerWindow resetCursorRects];
    QuirkProbeMoveMouseForCursor (_headerWindow, NSMakePoint (NSMidX (bounds), NSMidY (bounds) - 20));
    QuirkProbeMoveMouseForCursor (_headerWindow, NSMakePoint (2, midY));
    leftCursor = [NSCursor currentCursor];
    QuirkProbeMoveMouseForCursor (_headerWindow, NSMakePoint (3, 3));
    cornerCursor = [NSCursor currentCursor];
    QuirkProbeMoveMouseForCursor (_headerWindow, NSMakePoint (NSMidX (bounds), NSMidY (bounds) - 20));
    insideCursor = [NSCursor currentCursor];
    [_controlsWindow makeKeyWindow];

    detail = [NSString stringWithFormat: @"edges %@; 12pt in: %@; unresizable window's edge: %@; cursors: left edge %@, corner %@, inside %@",
      edges ? @"taken" : @"not taken", NSStringFromClass ([inside class]), NSStringFromClass ([fixed class]),
      leftCursor == [NSCursor resizeLeftRightCursor] ? @"left-right" : @"other",
      (cornerCursor != leftCursor && cornerCursor != [NSCursor resizeUpDownCursor] && cornerCursor != insideCursor) ? @"diagonal" : @"other",
      insideCursor == [NSCursor arrowCursor] ? @"arrow" : @"other"];
    if (edges && inside != frameView && fixed != controlsFrame
      && leftCursor == [NSCursor resizeLeftRightCursor] && cornerCursor != leftCursor
      && cornerCursor != insideCursor && insideCursor != leftCursor)
      [self pass: @"header-bar-resize-edges" detail: detail];
    else
      [self fail: @"header-bar-resize-edges" detail: detail];
  }

  /* Double-clicking the bar maximises (GNOME's default action); again
     goes back to the frame before. */
  {
    NSRect before = [_headerWindow frame];
    NSRect maximised;
    BOOL zoomed;

    QuirkProbeClick (_headerWindow, NSMakePoint (40, NSHeight ([frameView bounds]) - 20), 2);
    maximised = [_headerWindow frame];
    zoomed = [_headerWindow isZoomed];
    QuirkProbeClick (_headerWindow, NSMakePoint (40, NSHeight ([frameView bounds]) - 20), 2);
    detail = [NSString stringWithFormat: @"%@, then %@ (%@), then %@", NSStringFromRect (before),
      NSStringFromRect (maximised), zoomed ? @"zoomed" : @"not zoomed", NSStringFromRect ([_headerWindow frame])];
    if (zoomed && NSEqualRects (maximised, before) == NO && NSEqualRects ([_headerWindow frame], before))
      [self pass: @"header-bar-double-click" detail: detail];
    else
      [self fail: @"header-bar-double-click" detail: detail];
  }

  /* Right to left (as GTK in Arabic or Hebrew): the buttons at the end go
     to the left, close outermost, 6pt from the edge; the ☰ 6pt to their
     right. Switched through a volatile domain, so nothing is saved. */
  {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableArray *searchList = AUTORELEASE ([[defaults searchList] mutableCopy]);
    NSArray *mirrored;
    NSView *menuButton;
    NSMutableArray *parts = [NSMutableArray array];
    BOOL ok;
    NSUInteger i;

    [defaults setVolatileDomain: [NSDictionary dictionaryWithObject: @"YES" forKey: @"NSForceRightToLeftWritingDirection"]
                        forName: @"QuirkProbeRightToLeft"];
    [searchList insertObject: @"QuirkProbeRightToLeft" atIndex: 0];
    [defaults setSearchList: searchList];
    [frameView performSelector: @selector(updateRects)];
    mirrored = QuirkProbeWindowButtons (frameView);
    menuButton = QuirkProbePrimaryButtonIn (frameView);
    for (i = 0; i < [mirrored count]; i++)
      {
        [parts addObject: [NSString stringWithFormat: @"%ld at %g", (long)[[mirrored objectAtIndex: i] tag],
          NSMinX ([[mirrored objectAtIndex: i] frame])]];
      }
    if (menuButton != nil)
      {
        [parts addObject: [NSString stringWithFormat: @"☰ view at %g", NSMinX ([menuButton frame])]];
      }
    ok = [mirrored count] == 3
      && [[mirrored objectAtIndex: 0] tag] == NSWindowCloseButton && NSMinX ([[mirrored objectAtIndex: 0] frame]) == 6
      && [[mirrored objectAtIndex: 1] tag] == NSWindowZoomButton && NSMinX ([[mirrored objectAtIndex: 1] frame]) == 43
      && [[mirrored objectAtIndex: 2] tag] == NSWindowMiniaturizeButton && NSMinX ([[mirrored objectAtIndex: 2] frame]) == 80
      && (menuButton == nil || NSMinX ([menuButton frame]) == 120);

    [searchList removeObject: @"QuirkProbeRightToLeft"];
    [defaults setSearchList: searchList];
    [defaults removeVolatileDomainForName: @"QuirkProbeRightToLeft"];
    [frameView performSelector: @selector(updateRects)];

    detail = [parts componentsJoinedByString: @", "];
    if (ok)
      [self pass: @"header-bar-rtl" detail: detail];
    else
      [self fail: @"header-bar-rtl" detail: detail];
  }

  /* A right-click on the bar opens the window menu (GNOME's default
     action-right-click-titlebar), which stays open after the release. */
  {
    NSPoint inBar = NSMakePoint (40, NSHeight ([frameView bounds]) - 20);
    NSString *titles;

    ASSIGN (QuirkProbePrimaryTitles, [NSMutableArray array]);
    [NSApp postEvent: [NSEvent mouseEventWithType: NSRightMouseUp location: inBar modifierFlags: 0 timestamp: 0
                                     windowNumber: [_headerWindow windowNumber] context: nil eventNumber: 0
                                       clickCount: 1 pressure: 0.0]
             atStart: NO];
    [self after: 0.3 perform: @selector(inspectPrimaryMenu:) mode: NSEventTrackingRunLoopMode];
    [NSApp sendEvent: [NSEvent mouseEventWithType: NSRightMouseDown location: inBar modifierFlags: 0 timestamp: 0
                                     windowNumber: [_headerWindow windowNumber] context: nil eventNumber: 0
                                       clickCount: 1 pressure: 1.0]];
    titles = [QuirkProbePrimaryTitles componentsJoinedByString: @" | "];
    if ([titles isEqualToString: @"Hide | Maximize | -- | Always on Top | -- | Close"])
      [self pass: @"header-bar-window-menu" detail: titles];
    else
      [self fail: @"header-bar-window-menu" detail: [titles length] > 0 ? titles : @"no menu open 0.3s after the click"];
  }

  /* Other kinds of window: where the content starts and which buttons
     show. Panels (utility ones too) get the bar, as GNOME's dialogs do;
     a window with buttons and no title gets the bar without one; without
     title or buttons only the border stays; fullscreen has neither. */
  {
    struct { const char *name; BOOL panel; NSUInteger style; CGFloat top; NSUInteger buttons; } kinds[] = {
      { "panel", YES, NSTitledWindowMask | NSClosableWindowMask, 46, 1 },
      { "utility", YES, NSTitledWindowMask | NSClosableWindowMask | NSUtilityWindowMask, 46, 1 },
      { "untitled", NO, NSClosableWindowMask | NSResizableWindowMask, 46, 2 },
      { "resizable", NO, NSResizableWindowMask, 1, 0 },
      { "borderless", NO, NSBorderlessWindowMask, 0, 0 },
      { "fullscreen", NO, NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask | NSFullScreenWindowMask, 0, 0 }
    };
    NSMutableArray *parts = [NSMutableArray array];
    BOOL ok = YES;
    NSUInteger i;

    for (i = 0; i < sizeof (kinds) / sizeof (kinds[0]); i++)
      {
        Class windowClass = kinds[i].panel ? [NSPanel class] : [NSWindow class];
        NSWindow *window = [[windowClass alloc] initWithContentRect: NSMakeRect (500, 300, 260, 100)
                                                          styleMask: kinds[i].style
                                                            backing: NSBackingStoreBuffered
                                                              defer: NO];
        NSView *kindFrame = [[window contentView] superview];
        CGFloat top = QuirkProbeTopGap (kindFrame, [[window contentView] frame]);
        NSUInteger count = [QuirkProbeWindowButtons (kindFrame) count];
        BOOL edge = [kindFrame hitTest: NSMakePoint (2, 50)] == kindFrame;
        BOOL expectEdge = (kinds[i].style & NSResizableWindowMask) && !(kinds[i].style & NSFullScreenWindowMask);

        [window setTitle: @"Kind"];
        [parts addObject: [NSString stringWithFormat: @"%s %gpt, %lu button(s)%@", kinds[i].name, top,
          (unsigned long)count, edge ? @", resize edges" : @""]];
        ok = ok && top == kinds[i].top && count == kinds[i].buttons && edge == expectEdge;
        RELEASE (window);
      }
    detail = [parts componentsJoinedByString: @"; "];
    if (ok)
      [self pass: @"header-bar-window-kinds" detail: detail];
    else
      [self fail: @"header-bar-window-kinds" detail: detail];
  }

  /* A window that can only be closed: one button, at the end, which
     closes it. */
  {
    NSWindow *closable = [[NSWindow alloc] initWithContentRect: NSMakeRect (500, 420, 240, 80)
                                                     styleMask: NSTitledWindowMask | NSClosableWindowMask
                                                       backing: NSBackingStoreBuffered
                                                         defer: NO];
    NSView *closableFrame;
    NSArray *closableButtons;
    NSButton *button;

    [closable setReleasedWhenClosed: NO];
    [closable setTitle: @"Closable"];
    [closable orderFront: nil];
    closableFrame = [[closable contentView] superview];
    closableButtons = QuirkProbeWindowButtons (closableFrame);
    button = [closableButtons lastObject];
    detail = [NSString stringWithFormat: @"%lu button(s), the last at %@ in %@",
      (unsigned long)[closableButtons count], NSStringFromRect ([button frame]), NSStringFromRect ([closableFrame bounds])];
    [button performClick: nil];
    if ([closableButtons count] == 1 && [button tag] == NSWindowCloseButton
      && NSMaxX ([button frame]) == NSMaxX ([closableFrame bounds]) - 6 && [closable isVisible] == NO)
      [self pass: @"header-bar-close" detail: detail];
    else
      [self fail: @"header-bar-close" detail: [detail stringByAppendingString: [closable isVisible] ? @"; still open" : @""]];
    RELEASE (closable);
  }
}

- (void) checkFonts
{
  NSFont *system = [NSFont systemFontOfSize: 0];
  NSFont *bold = [NSFont boldSystemFontOfSize: 0];
  NSString *detail = [NSString stringWithFormat: @"system %@, bold %@",
    [system fontName], [bold fontName]];

  if ([[system familyName] isEqualToString: [bold familyName]]
    && ([[NSFontManager sharedFontManager] traitsOfFont: bold] & NSBoldFontMask) != 0)
    {
      [self pass: @"bold-font-family" detail: detail];
    }
  else
    {
      [self fail: @"bold-font-family" detail: detail];
    }
}

/* Tool tips and drag images are hidden by shrinking their window to
   NSZeroRect before ordering it out, which leaves them frozen under
   Mutter/Xwayland (GNOME/mutter#5080). On Wayland the theme keeps the size;
   elsewhere it leaves GNUstep's shrink alone. */
- (void) showForHiding: (NSWindow *)window
{
  [window setFrame: NSMakeRect (100, 100, 80, 24) display: NO];
  [window orderFront: nil];
}

- (void) checkHiddenWindow: (NSWindow *)window ident: (NSString *)ident
{
  BOOL wayland = (getenv ("WAYLAND_DISPLAY") != NULL);
  NSRect frame = [window frame];
  NSString *detail = [NSString stringWithFormat: @"%@ after hiding (%@), %@",
    NSStringFromSize (frame.size), wayland ? @"Wayland" : @"not Wayland",
    [window isVisible] ? @"still visible" : @"ordered out"];

  /* GNUstep clamps NSZeroRect to 1x1. */
  BOOL shrunk = (NSWidth (frame) <= 1 && NSHeight (frame) <= 1);

  if ([window isVisible] == NO && shrunk != wayland)
    {
      [self pass: ident detail: detail];
    }
  else
    {
      [self fail: ident detail: detail];
    }
}

/* A tool tip shown by GSToolTips itself: libadwaita's dark box with light
   text and its padding, no black border, in the interface font's size, and
   it stays put when it follows an unmoved pointer
   (plugins-themes-Adwaita#1). */
- (void) checkToolTip
{
  Class tipsClass = NSClassFromString (@"GSToolTips");
  NSView *anchor = [[_controlsWindow contentView] viewWithTag: 1];
  NSString *tipText = @"Zoom: Fit to Window";
  NSTimer *fake;
  id tips;
  NSWindow *panel = nil;
  NSEnumerator *enumerator;
  NSWindow *window;
  NSBitmapImageRep *rep;
  QuirkProbeInk edge, light;
  NSRect shown, followed;
  NSString *detail;

  if (tipsClass == Nil || anchor == nil)
    {
      [self skip: @"tooltip-adwaita" detail: @"GSToolTips not found"];
      return;
    }
  [anchor setToolTip: tipText];
  tips = [tipsClass performSelector: @selector(tipsForView:) withObject: anchor];
  fake = [NSTimer timerWithTimeInterval: 1000 target: self selector: @selector(finish)
                               userInfo: tipText repeats: NO];
  [tips performSelector: @selector(_timedOut:) withObject: fake];

  enumerator = [[NSApp windows] objectEnumerator];
  while ((window = [enumerator nextObject]) != nil)
    {
      if ([window isKindOfClass: NSClassFromString (@"GSTTPanel")] && [window isVisible])
        {
          panel = window;
        }
    }
  if (panel == nil)
    {
      [self fail: @"tooltip-adwaita" detail: @"no tool tip window shown"];
      return;
    }
  shown = [panel frame];
  [tips performSelector: @selector(mouseMoved:) withObject: nil];
  followed = [panel frame];

  rep = QuirkProbeRender ([panel contentView]);
  QuirkProbeInkBackground = 0;
  light = QuirkProbeMeasure (rep, QuirkProbeIsWhite);
  edge = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSMakeRect (0, 0, 1, [rep pixelsHigh]));
  QuirkProbeInkBackground = 750;
  detail = [NSString stringWithFormat: @"%gx%g; text ink %ldx%ld at %ld,%ld; edge r+g+b %lu-%lu; "
    @"%@ after following an unmoved pointer",
    NSWidth (shown), NSHeight (shown), (long)light.width, (long)light.height,
    (long)light.minX, (long)light.minY, (unsigned long)edge.darkest, (unsigned long)edge.lightest,
    NSEqualRects (shown, followed) ? @"same frame" : NSStringFromRect (followed)];

  if (light.count > 0 && light.minX >= 8 && light.minY >= 4
    && light.minX + light.width <= NSWidth (shown) - 8
    && light.height >= 10
    && edge.lightest < 200 && edge.lightest - edge.darkest < 30
    && NSEqualRects (shown, followed))
    {
      [self pass: @"tooltip-adwaita" detail: detail];
    }
  else
    {
      [self fail: @"tooltip-adwaita" detail: detail];
    }
  [tips performSelector: @selector(_endDisplay)];
  [anchor setToolTip: nil];
}

- (void) checkHiddenWindows
{
  Class panelClass = NSClassFromString (@"GSTTPanel");
  GSDragView *dragView = [GSDragView sharedDragView];

  if (panelClass == Nil)
    {
      [self skip: @"tooltip-hide-keeps-size" detail: @"GSTTPanel not found"];
    }
  else
    {
      NSWindow *panel = [[panelClass alloc] initWithContentRect: NSMakeRect (0, 0, 100, 25)
                                                      styleMask: NSBorderlessWindowMask
                                                        backing: NSBackingStoreRetained
                                                          defer: YES];

      /* Hidden as -[GSToolTips _endDisplay:] does it. */
      [panel setReleasedWhenClosed: NO];
      [self showForHiding: panel];
      [panel setFrame: NSZeroRect display: NO];
      [panel orderOut: nil];
      [self checkHiddenWindow: panel ident: @"tooltip-hide-keeps-size"];
      RELEASE (panel);
    }

  [self showForHiding: [dragView window]];
  [dragView performSelector: @selector(_clearupWindow)];
  [self checkHiddenWindow: [dragView window] ident: @"drag-image-hide-keeps-size"];
}

/* A red square, named `name`. */
static NSImage *
QuirkProbeRedImage(NSString *name)
{
  NSImage *image = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (16, 16)]);

  [image lockFocus];
  [[NSColor colorWithCalibratedRed: 1.0 green: 0.0 blue: 0.0 alpha: 1.0] set];
  NSRectFill (NSMakeRect (0, 0, 16, 16));
  [image unlockFocus];
  [image setName: name];
  return image;
}

/* The colour at a button's centre, where its image is. */
static NSColor *
QuirkProbeButtonImageColor(NSButton *button)
{
  NSBitmapImageRep *rep = QuirkProbeRender (button);
  NSInteger bits = [rep bitsPerSample];
  CGFloat maxValue = (bits >= 16) ? 65535.0 : (CGFloat)((1u << bits) - 1);
  BOOL alphaFirst = [rep hasAlpha] && ([rep bitmapFormat] & NSAlphaFirstBitmapFormat) != 0;
  NSInteger start = alphaFirst ? 1 : 0;
  NSUInteger pixel[5];

  if ([rep samplesPerPixel] < 3 || [rep samplesPerPixel] > 5)
    {
      return [NSColor clearColor];
    }
  [rep getPixel: pixel atX: [rep pixelsWide] / 2 y: [rep pixelsHigh] / 2];
  return [NSColor colorWithCalibratedRed: pixel[start] / maxValue green: pixel[start + 1] / maxValue
                                    blue: pixel[start + 2] / maxValue alpha: 1.0];
}

/* Template (symbolic) images are tinted with the text colour: red ones
   named "...Template" or "...-symbolic" come out neutral (dark in the
   light palette, light in the dark one), and in the title colour on a
   suggested button; an image that isn't a template keeps its colours
   (plugins-themes-Adwaita#32). */
- (void) checkTemplateImages
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 300, 80) title: @"Probe Templates"];
  /* Image names are unique: -setName: refuses one already in use. */
  NSString *names[4] = { @"QuirkProbeIconTemplate", @"quirk-probe-icon-symbolic", @"QuirkProbeIcon",
                         @"QuirkProbeDefaultIconTemplate" };
  NSColor *colors[4];
  NSColor *text = [[NSColor controlTextColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSColor *suggested = [[NSColor selectedControlTextColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  BOOL darkText = text == nil || [text brightnessComponent] < 0.5;
  BOOL darkSuggested = suggested != nil && [suggested brightnessComponent] < 0.5;
  BOOL ok = YES;
  NSMutableArray *parts = [NSMutableArray array];
  int i;

  for (i = 0; i < 4; i++)
    {
      NSButton *button = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (10 + 70 * i, 20, 60, 34)]);

      [button setImage: QuirkProbeRedImage (names[i])];
      [button setImagePosition: NSImageOnly];
      [button setBezelStyle: NSRoundedBezelStyle];
      if (i == 3)
        {
          [button setKeyEquivalent: @"\r"];
        }
      [[window contentView] addSubview: button];
    }
  [window orderFront: nil];
  [window display];
  for (i = 0; i < 4; i++)
    {
      colors[i] = QuirkProbeButtonImageColor ([[[window contentView] subviews] objectAtIndex: i]);
    }
  /* A segmented control's segments, one selected (plugins-themes-Adwaita#37). */
  {
    NSSegmentedControl *segments = AUTORELEASE ([[NSSegmentedControl alloc] initWithFrame: NSMakeRect (10, 0, 120, 30)]);
    NSBitmapImageRep *rep;
    NSInteger bits;
    CGFloat maxValue;
    NSInteger start;
    NSUInteger pixel[5];
    int k;

    [segments setSegmentCount: 2];
    [segments setImage: QuirkProbeRedImage (@"QuirkProbeSegmentTemplate") forSegment: 0];
    [segments setImage: QuirkProbeRedImage (@"quirk-probe-segment-symbolic") forSegment: 1];
    [segments setWidth: 60 forSegment: 0];
    [segments setWidth: 60 forSegment: 1];
    [segments setSelectedSegment: 1];
    [[window contentView] addSubview: segments];
    [window display];
    rep = QuirkProbeRender (segments);
    bits = [rep bitsPerSample];
    maxValue = (bits >= 16) ? 65535.0 : (CGFloat)((1u << bits) - 1);
    start = ([rep hasAlpha] && ([rep bitmapFormat] & NSAlphaFirstBitmapFormat)) ? 1 : 0;
    for (k = 0; k < 2; k++)
      {
        CGFloat r, g, b;

        [rep getPixel: pixel atX: (NSInteger)(([rep pixelsWide] / 4.0) * (1 + 2 * k)) y: [rep pixelsHigh] / 2];
        r = pixel[start] / maxValue; g = pixel[start + 1] / maxValue; b = pixel[start + 2] / maxValue;
        ok = ok && fabs (r - g) < 0.08 && fabs (g - b) < 0.08 && (darkText ? r < 0.5 : r > 0.5);
        [parts addObject: [NSString stringWithFormat: @"segment %d%@ %.2f/%.2f/%.2f", k,
                                   k == 1 ? @" (selected)" : @"", r, g, b]];
      }
  }
  [window orderOut: nil];

  for (i = 0; i < 4; i++)
    {
      NSColor *c = colors[i];
      CGFloat r = [c redComponent], g = [c greenComponent], b = [c blueComponent];
      BOOL neutral = fabs (r - g) < 0.08 && fabs (g - b) < 0.08;
      BOOL want;

      switch (i)
        {
          case 0: case 1: want = neutral && (darkText ? r < 0.5 : r > 0.5); break;
          case 2: want = r > 0.8 && g < 0.2 && b < 0.2; break;
          /* The default button's title colour, whatever the palette
             makes it. */
          default: want = darkSuggested ? (r < 0.3 && g < 0.3 && b < 0.3) : (neutral && r > 0.85); break;
        }
      ok = ok && want;
      [parts addObject: [NSString stringWithFormat: @"%@ %.2f/%.2f/%.2f",
                                 (i == 0 ? @"...Template" : i == 1 ? @"...-symbolic" : i == 2 ? @"not a template"
                                  : @"...Template on the default button"), r, g, b]];
    }
  if (ok)
    {
      [self pass: @"template-images" detail: [parts componentsJoinedByString: @"; "]];
    }
  else
    {
      [self fail: @"template-images" detail: [parts componentsJoinedByString: @"; "]];
    }
}

/* r, g, b (0-255) at a view's pixel, from the top left. */
static void
QuirkProbePixelAt(NSBitmapImageRep *rep, NSInteger x, NSInteger y, NSUInteger rgb[3])
{
  NSInteger bits = [rep bitsPerSample];
  NSUInteger maxValue = (bits >= 16) ? 65535 : ((1u << bits) - 1);
  NSInteger start = ([rep hasAlpha] && ([rep bitmapFormat] & NSAlphaFirstBitmapFormat)) ? 1 : 0;
  NSUInteger pixel[5];
  int i;

  [rep getPixel: pixel atX: x y: y];
  for (i = 0; i < 3; i++)
    {
      rgb[i] = pixel[start + i] * 255 / maxValue;
    }
}

/* Whether a pixel is within `tolerance` of an expected colour (0xRRGGBB),
   in every channel. */
static BOOL
QuirkProbeNear(const NSUInteger rgb[3], unsigned int expected, NSUInteger tolerance)
{
  long want[3] = { (expected >> 16) & 0xff, (expected >> 8) & 0xff, expected & 0xff };
  int i;

  for (i = 0; i < 3; i++)
    {
      if (labs ((long)rgb[i] - want[i]) > (long)tolerance)
        {
          return NO;
        }
    }
  return YES;
}

static NSString *
QuirkProbeHex(const NSUInteger rgb[3])
{
  return [NSString stringWithFormat: @"#%02lx%02lx%02lx",
    (unsigned long)rgb[0], (unsigned long)rgb[1], (unsigned long)rgb[2]];
}

/* A table in a scroll view draws on libadwaita's view colour, as a plain
   GtkColumnView does over the window (measured with
   Reference/TableCard/table_card.py, #62): #ffffff in light and #1d1d20 in
   dark, the same in high contrast. No card: no border, no rounded corners.
   The dark palette's table colours were never read (a lookup that only
   finds GSTheme's extra colours), so tables drew on #303030. */
- (void) checkTableBackground
{
  NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  BOOL dark = [windowColor redComponent] < 0.5;
  NSUInteger want[3] = { 0xff, 0xff, 0xff };
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 240, 160) title: @"Probe Table Background"];
  NSScrollView *scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (20, 20, 200, 120)]);
  NSTableView *table = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 200, 120)]);
  NSTableColumn *column = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"c"]);
  NSBitmapImageRep *rep;
  NSUInteger inside[3], corner[3], outside[3];
  NSString *detail;
  BOOL ok;

  if (dark)
    {
      want[0] = 0x1d; want[1] = 0x1d; want[2] = 0x20;
    }
  [column setWidth: 180];
  [[column headerCell] setStringValue: @"Column"];
  [table addTableColumn: column];
  [scrollView setDocumentView: table];
  [scrollView setHasVerticalScroller: NO];
  [scrollView setBorderType: NSNoBorder];
  [[window contentView] addSubview: scrollView];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender ([window contentView]);
  /* The middle of the empty table, its top left corner pixel (a card's
     rounded corner would show the window there) and the window beside it. */
  QuirkProbePixelAt (rep, 120, 110, inside);
  QuirkProbePixelAt (rep, 20, 160 - 20 - 120, corner);
  QuirkProbePixelAt (rep, 10, 80, outside);
  [window orderOut: nil];

  ok = labs ((long)inside[0] - (long)want[0]) <= 2 && labs ((long)inside[1] - (long)want[1]) <= 2
    && labs ((long)inside[2] - (long)want[2]) <= 2
    && labs ((long)corner[0] - (long)inside[0]) <= 2 && labs ((long)corner[2] - (long)inside[2]) <= 2;
  detail = [NSString stringWithFormat: @"%@: table #%02lx%02lx%02lx (want #%02lx%02lx%02lx), corner #%02lx%02lx%02lx, window #%02lx%02lx%02lx",
    dark ? @"dark" : @"light",
    (unsigned long)inside[0], (unsigned long)inside[1], (unsigned long)inside[2],
    (unsigned long)want[0], (unsigned long)want[1], (unsigned long)want[2],
    (unsigned long)corner[0], (unsigned long)corner[1], (unsigned long)corner[2],
    (unsigned long)outside[0], (unsigned long)outside[1], (unsigned long)outside[2]];
  if (ok)
    {
      [self pass: @"table-background" detail: detail];
    }
  else
    {
      [self fail: @"table-background" detail: detail];
    }
}

/* A view an app fills with controlBackgroundColor matches an empty table
   beside it: libadwaita's view colour, #ffffff in light and #1d1d20 in
   dark. In dark it was the card colour, #303030, a lighter pane beside the
   lists (#94). Menus keep the card colour. */
- (void) checkContentBackground
{
  NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  BOOL dark = [windowColor redComponent] < 0.5;
  unsigned int view = dark ? 0x1d1d20 : 0xffffff;
  unsigned int card = dark ? 0x303030 : 0xffffff;
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 440, 160) title: @"Probe Content Background"];
  NSScrollView *scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (20, 20, 190, 120)]);
  NSTableView *table = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 190, 120)]);
  NSTableColumn *column = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"c"]);
  QuirkProbeContentFillView *pane = AUTORELEASE ([[QuirkProbeContentFillView alloc]
                                                   initWithFrame: NSMakeRect (230, 20, 190, 120)]);
  NSColor *menu = [[[[GSTheme theme] colors] colorWithKey: @"menuBackgroundColor"]
                    colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSUInteger menuRGB[3] = { 0, 0, 0 };
  NSUInteger tableRGB[3], paneRGB[3];
  NSBitmapImageRep *rep;
  NSString *detail;

  [column setWidth: 170];
  [table addTableColumn: column];
  [table setHeaderView: nil];
  [scrollView setDocumentView: table];
  [scrollView setHasVerticalScroller: NO];
  [scrollView setBorderType: NSNoBorder];
  [[window contentView] addSubview: scrollView];
  [[window contentView] addSubview: pane];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender ([window contentView]);
  QuirkProbePixelAt (rep, 115, 80, tableRGB);
  QuirkProbePixelAt (rep, 325, 80, paneRGB);
  [self saveWindow: window named: @"content-background"];
  [window orderOut: nil];
  if (menu != nil)
    {
      menuRGB[0] = lround ([menu redComponent] * 255);
      menuRGB[1] = lround ([menu greenComponent] * 255);
      menuRGB[2] = lround ([menu blueComponent] * 255);
    }

  detail = [NSString stringWithFormat: @"%@: controlBackgroundColor pane %@, table %@ (want #%06x for both)",
    dark ? @"dark" : @"light", QuirkProbeHex (paneRGB), QuirkProbeHex (tableRGB), view];
  if (QuirkProbeNear (paneRGB, view, 2) && QuirkProbeNear (tableRGB, view, 2))
    {
      [self pass: @"content-background" detail: detail];
    }
  else
    {
      [self fail: @"content-background" detail: detail];
    }
  detail = [NSString stringWithFormat: @"%@: menuBackgroundColor %@ (want #%06x, the card colour)",
    dark ? @"dark" : @"light", QuirkProbeHex (menuRGB), card];
  if (menu != nil && QuirkProbeNear (menuRGB, card, 1))
    {
      [self pass: @"content-background-menus-keep-card" detail: detail];
    }
  else
    {
      [self fail: @"content-background-menus-keep-card" detail: detail];
    }
}

/* The theme's colour lookup (GnomeThemeColor(), in the bundle) reads the
   palette first: a palette-only key comes back as the palette's colour,
   not the fallback. -colorNamed:state: alone reads GSTheme's extra colour
   lists, which the theme doesn't ship, so such keys used to come back as
   the fallback (#62's dark tables, the selection below). */
/* A pop-up button's arrow image never lands on its items: NSPopUpButtonCell
   put it on each item it selected and left it on the earlier ones, so the
   open menu showed GNUstep's nibble at the right of their rows (#67). The
   items are selected in code, as ObjcMarkdown's paragraph pop-up follows
   the caret. */
- (void) checkPopUpMenuArrowImage
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 380, 70) title: @"Probe Pop-Up Items"];
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (10, 18, 160, 34)
                                                                pullsDown: NO]);
  NSPopUpButton *pullDown = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (200, 18, 160, 34)
                                                                  pullsDown: YES]);
  NSMutableArray *withImage = [NSMutableArray array];
  NSArray *buttons = [NSArray arrayWithObjects: popUp, pullDown, nil];
  NSEnumerator *enumerator = [buttons objectEnumerator];
  NSPopUpButton *button;
  NSString *detail;
  NSInteger order[4] = { 1, 2, 0, 1 };
  int i;

  [popUp addItemsWithTitles: [NSArray arrayWithObjects: @"Paragraph", @"Heading 1", @"Heading 2", nil]];
  [pullDown addItemsWithTitles: [NSArray arrayWithObjects: @"Insert", @"Table", @"Image", nil]];
  [[window contentView] addSubview: popUp];
  [[window contentView] addSubview: pullDown];
  [window orderFront: nil];
  /* Drawn after each selection, as the app's window is. */
  for (i = 0; i < 4; i++)
    {
      [popUp selectItemAtIndex: order[i]];
      [pullDown selectItemAtIndex: order[i]];
      [window display];
    }
  [window orderOut: nil];
  /* For the screenshots: the pop-up's items as its open menu shows them,
     the second hovered. */
  {
    NSMenu *copy = AUTORELEASE ([[popUp menu] copy]);
    NSMenuView *menuView = AUTORELEASE ([[NSMenuView alloc] initWithFrame: NSMakeRect (0, 0, 160, 100)]);
    NSWindow *menuWindow;

    [menuView setMenu: copy];
    [menuView sizeToFit];
    menuWindow = [self windowWithFrame: NSMakeRect (60, 200, NSWidth ([menuView frame]) + 40, NSHeight ([menuView frame]) + 40)
                                 title: @"Probe Pop-Up Menu"];
    [menuView setFrameOrigin: NSMakePoint (20, 20)];
    [[menuWindow contentView] addSubview: menuView];
    [menuWindow orderFront: nil];
    [menuView setHighlightedItemIndex: 1];
    [menuWindow display];
    [self saveWindow: menuWindow named: @"popup-menu-items"];
    [menuView setHighlightedItemIndex: -1];
    [menuWindow orderOut: nil];
  }
  while ((button = [enumerator nextObject]) != nil)
    {
      NSEnumerator *items = [[button itemArray] objectEnumerator];
      NSMenuItem *item;

      while ((item = [items nextObject]) != nil)
        {
          if ([item image] != nil)
            {
              [withImage addObject: [item title]];
            }
        }
    }
  detail = [withImage count] == 0
    ? @"no item of a pop-up or a pull-down has an image after four selections in code, each drawn"
    : [NSString stringWithFormat: @"items with the arrow image: %@", [withImage componentsJoinedByString: @", "]];
  if ([withImage count] == 0)
    {
      [self pass: @"popup-menu-no-arrow-image" detail: detail];
    }
  else
    {
      [self fail: @"popup-menu-no-arrow-image" detail: detail];
    }
}

/* A long title stops before the chevron, cut short with an ellipsis, as
   GtkDropDown's label; it ran under the chevron, whatever the cell's line
   break mode (#67). The chevron's 24pt box ends 8pt from the right edge;
   its ink starts 6pt into it. */
- (void) checkPopUpTitleTruncation
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 180, 70) title: @"Probe Pop-Up Title"];
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 18, 120, 34)
                                                                pullsDown: NO]);
  NSBitmapImageRep *rep;
  NSUInteger fill[3];
  QuirkProbeInk title, gap;
  NSInteger width, chevronStart;
  NSString *detail;

  [popUp addItemWithTitle: @"DejaVu Math TeX Gyre"];
  [[window contentView] addSubview: popUp];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (popUp);
  width = [rep pixelsWide];
  QuirkProbePixelAt (rep, 6, [rep pixelsHigh] / 2, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  chevronStart = width - 8 - 24 + 6;
  title = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (4, 6, chevronStart - 4, [rep pixelsHigh] - 12));
  gap = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (chevronStart - 5, 6, 5, [rep pixelsHigh] - 12));
  QuirkProbeInkBackground = 750;
  [self saveWindow: window named: @"popup-title-truncation"];
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"title ink from %ldpt to %ldpt, chevron from %ldpt; "
    @"%lu ink pixel(s) in the 5pt before the chevron",
    (long)title.minX, (long)(title.minX + title.width), (long)chevronStart, (unsigned long)gap.count];
  if (title.count > 0 && title.width >= 40 && gap.count == 0)
    {
      [self pass: @"popup-title-truncation" detail: detail];
    }
  else
    {
      [self fail: @"popup-title-truncation" detail: detail];
    }
}

/* A disabled pop-up button is libadwaita's insensitive drop-down: button and
   title at half opacity, so its fill is nearer the window's and its title
   fainter than an enabled one's. It drew exactly as enabled (#69). */
- (void) checkPopUpDisabled
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 180, 110) title: @"Probe Pop-Up Disabled"];
  NSPopUpButton *enabled = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 60, 120, 34)
                                                                  pullsDown: NO]);
  NSPopUpButton *disabled = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 14, 120, 34)
                                                                   pullsDown: NO]);
  NSBitmapImageRep *windowRep, *enabledRep, *disabledRep;
  NSUInteger windowFill[3], enabledFill[3], disabledFill[3];
  NSUInteger windowSum, enabledSum, disabledSum, enabledContrast, disabledContrast;
  NSInteger enabledDistance, disabledDistance;
  QuirkProbeInk ink;
  NSString *detail;

  [enabled addItemWithTitle: @"Mm Title"];
  [disabled addItemWithTitle: @"Mm Title"];
  [disabled setEnabled: NO];
  [[window contentView] addSubview: enabled];
  [[window contentView] addSubview: disabled];
  [window orderFront: nil];
  [window display];
  windowRep = QuirkProbeRender ([window contentView]);
  enabledRep = QuirkProbeRender (enabled);
  disabledRep = QuirkProbeRender (disabled);
  QuirkProbePixelAt (windowRep, 4, 4, windowFill);
  QuirkProbePixelAt (enabledRep, 6, [enabledRep pixelsHigh] / 2, enabledFill);
  QuirkProbePixelAt (disabledRep, 6, [disabledRep pixelsHigh] / 2, disabledFill);
  windowSum = windowFill[0] + windowFill[1] + windowFill[2];
  enabledSum = enabledFill[0] + enabledFill[1] + enabledFill[2];
  disabledSum = disabledFill[0] + disabledFill[1] + disabledFill[2];
  enabledDistance = labs ((long)enabledSum - (long)windowSum);
  disabledDistance = labs ((long)disabledSum - (long)windowSum);
  ink = QuirkProbeMeasureIn (enabledRep, QuirkProbeIsAnyPixel,
                             NSMakeRect (8, 6, 60, [enabledRep pixelsHigh] - 12));
  enabledContrast = QuirkProbeContrast (ink, enabledSum);
  ink = QuirkProbeMeasureIn (disabledRep, QuirkProbeIsAnyPixel,
                             NSMakeRect (8, 6, 60, [disabledRep pixelsHigh] - 12));
  disabledContrast = QuirkProbeContrast (ink, disabledSum);
  [self saveWindow: window named: @"popup-disabled"];
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"fill %ld from the window's enabled, %ld disabled; "
    @"title contrast %lu enabled, %lu disabled",
    (long)enabledDistance, (long)disabledDistance,
    (unsigned long)enabledContrast, (unsigned long)disabledContrast];
  if (enabledContrast > 0 && disabledContrast * 10 <= enabledContrast * 7
      && disabledDistance * 10 <= enabledDistance * 7 + 10)
    {
      [self pass: @"popup-disabled" detail: detail];
    }
  else
    {
      [self fail: @"popup-disabled" detail: detail];
    }
}

/* A submenu that doesn't fit right of its menu opens to the left, its own
   submenus go on left, and one that would leave the bottom of the screen is
   moved up into it, as GTK places submenus. GNUstep opened them right
   whatever the screen: at the right edge they ran off (#77). */
- (void) checkSubmenuAtScreenEdge
{
  NSRect visible = [[NSScreen mainScreen] visibleFrame];
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Edge"]);
  NSMenu *submenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Help"]);
  NSMenu *nested = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"More"]);
  NSMenuItem *item;
  NSWindow *menuWindow, *submenuWindow;
  NSRect menuFrame, submenuFrame, nestedFrame;
  NSPoint right, left, bottom, deeper;
  BOOL rightOK, leftOK, bottomOK, deeperOK;
  NSString *detail;

  [nested addItemWithTitle: @"Report a Bug in Something Long" action: NULL keyEquivalent: @""];
  [submenu addItemWithTitle: @"Check for Updates Now" action: NULL keyEquivalent: @""];
  [submenu addItemWithTitle: @"Documentation" action: NULL keyEquivalent: @""];
  [submenu addItemWithTitle: @"Keyboard Shortcuts" action: NULL keyEquivalent: @""];
  [submenu addItemWithTitle: @"Release Notes" action: NULL keyEquivalent: @""];
  item = [submenu addItemWithTitle: @"More" action: NULL keyEquivalent: @""];
  [submenu setSubmenu: nested forItem: item];
  [menu addItemWithTitle: @"Preferences" action: NULL keyEquivalent: @""];
  item = [menu addItemWithTitle: @"Help" action: NULL keyEquivalent: @""];
  [menu setSubmenu: submenu forItem: item];
  [menu sizeToFit];
  [submenu sizeToFit];
  [nested sizeToFit];
  menuWindow = [[menu menuRepresentation] window];
  submenuWindow = [[submenu menuRepresentation] window];
  menuFrame = [menuWindow frame];
  submenuFrame = [submenuWindow frame];
  nestedFrame = [[[nested menuRepresentation] window] frame];

  /* At the left: opens to the right, as before. */
  [menuWindow setFrameOrigin: NSMakePoint (NSMinX (visible) + 20, NSMaxY (visible) - NSHeight (menuFrame) - 20)];
  menuFrame = [menuWindow frame];
  left = [[menu menuRepresentation] locationForSubmenu: submenu];
  leftOK = left.x >= NSMaxX (menuFrame) - 10;

  /* 10pt from the right edge: opens to the left, on the screen. */
  [menuWindow setFrameOrigin: NSMakePoint (NSMaxX (visible) - NSWidth (menuFrame) - 10, NSMaxY (visible) - NSHeight (menuFrame) - 20)];
  menuFrame = [menuWindow frame];
  right = [[menu menuRepresentation] locationForSubmenu: submenu];
  rightOK = right.x >= NSMinX (visible) && right.x + NSWidth (submenuFrame) <= NSMinX (menuFrame) + 10;

  /* Its submenu goes on left, though there's room to the right of it. */
  [submenuWindow setFrameOrigin: right];
  deeper = [[submenu menuRepresentation] locationForSubmenu: nested];
  deeperOK = deeper.x + NSWidth (nestedFrame) <= right.x + 10;

  /* At the bottom: moved up onto the screen. */
  [menuWindow setFrameOrigin: NSMakePoint (NSMinX (visible) + 20, NSMinY (visible))];
  bottom = [[menu menuRepresentation] locationForSubmenu: submenu];
  bottomOK = bottom.y >= NSMinY (visible);

  detail = [NSString stringWithFormat: @"left of screen: submenu at x %.0f (menu ends %.0f); "
    @"right edge: x %.0f to %.0f (menu starts %.0f, screen ends %.0f); nested ends %.0f; bottom: y %.0f (screen from %.0f)",
    left.x, NSMaxX ([menuWindow frame]), right.x, right.x + NSWidth (submenuFrame),
    NSMaxX (visible) - NSWidth (menuFrame) - 10, NSMaxX (visible),
    deeper.x + NSWidth (nestedFrame), bottom.y, NSMinY (visible)];
  if (leftOK && rightOK && deeperOK && bottomOK)
    {
      [self pass: @"submenu-screen-edge" detail: detail];
    }
  else
    {
      [self fail: @"submenu-screen-edge" detail: detail];
    }
}

/* A submenu's first item is level with the item that opens it, as GTK
   places a submenu, in a menu that doesn't hang from a horizontal bar (a
   pop-up's menu, the main menu's); libs-gui lined the submenu's top up
   with the menu's top instead. */
- (void) checkSubmenuLinesUpWithItem
{
  NSRect visible = [[NSScreen mainScreen] visibleFrame];
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Share"]);
  NSMenu *submenu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Email as"]);
  NSMenuView *menuView, *submenuView;
  NSMenuItem *item;
  NSWindow *menuWindow;
  NSRect itemRect, firstRect;
  NSPoint location;
  CGFloat itemTop, firstTop;
  NSString *detail;

  [submenu addItemWithTitle: @"Markdown" action: NULL keyEquivalent: @""];
  [submenu addItemWithTitle: @"HTML" action: NULL keyEquivalent: @""];
  [submenu addItemWithTitle: @"PDF" action: NULL keyEquivalent: @""];
  [menu addItemWithTitle: @"Copy Link" action: NULL keyEquivalent: @""];
  [menu addItemWithTitle: @"Copy as HTML" action: NULL keyEquivalent: @""];
  [menu addItemWithTitle: @"Save a Copy" action: NULL keyEquivalent: @""];
  item = [menu addItemWithTitle: @"Email as" action: NULL keyEquivalent: @""];
  [menu setSubmenu: submenu forItem: item];
  [menu sizeToFit];
  [submenu sizeToFit];
  menuView = (NSMenuView *)[menu menuRepresentation];
  submenuView = (NSMenuView *)[submenu menuRepresentation];
  menuWindow = [menuView window];
  [menuWindow setFrameOrigin: NSMakePoint (NSMinX (visible) + 20, NSMaxY (visible) - NSHeight ([menuWindow frame]) - 20)];

  location = [menuView locationForSubmenu: submenu];
  itemRect = [menuView convertRect: [menuView rectOfItemAtIndex: 3] toView: nil];
  itemTop = [menuWindow convertBaseToScreen: NSMakePoint (0.0, NSMaxY (itemRect))].y;
  firstRect = [submenuView convertRect: [submenuView rectOfItemAtIndex: 0] toView: nil];
  firstTop = location.y + NSMaxY (firstRect);

  detail = [NSString stringWithFormat: @"item \"Email as\" top %.0f, submenu's first item top %.0f (menu top %.0f)",
    itemTop, firstTop, NSMaxY ([menuWindow frame])];
  if (fabs (firstTop - itemTop) <= 1.0)
    {
      [self pass: @"submenu-lines-up-with-item" detail: detail];
    }
  else
    {
      [self fail: @"submenu-lines-up-with-item" detail: detail];
    }
}

/* The named sort indicators an app sets on a column are GTK 4's: pan-up
   ascending, pan-down descending, about 10x6, 6pt after the title in a
   16pt box. GNUstep has no NSAscendingSortIndicator or
   NSDescendingSortIndicator, so they were nil and nothing showed (#71). */
- (BOOL) sortIndicatorIn: (NSTableHeaderView *)header
               ascending: (BOOL)ascending
                  detail: (NSMutableString *)detail
{
  NSBitmapImageRep *rep = QuirkProbeRender (header);
  NSInteger height = [rep pixelsHigh];
  NSUInteger fill[3];
  QuirkProbeInk all, title, arrow, middle, side;
  NSInteger gap;
  BOOL pointsUp, ok;

  QuirkProbePixelAt (rep, 150, height / 2, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  /* Lighter ink than the tests' usual threshold: header text is dim. */
  all = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (0, 0, 140, height));
  title = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (0, 0, all.minX + 30, height));
  arrow = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (all.minX + 34, 0, 140 - all.minX - 34, height));
  middle = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (arrow.minX + arrow.width / 2 - 1, 0, 2, height));
  side = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (arrow.minX, 0, 2, height));
  QuirkProbeInkBackground = 750;
  gap = arrow.minX - (title.minX + title.width);
  pointsUp = middle.minY < side.minY;
  [detail appendFormat: @"%@: title ink %ld to %ld, arrow %ldx%ld from %ld (gap %ld), points %@; ",
    ascending ? @"ascending" : @"descending",
    (long)title.minX, (long)(title.minX + title.width), (long)arrow.width, (long)arrow.height,
    (long)arrow.minX, (long)gap, pointsUp ? @"up" : @"down"];
  ok = arrow.count > 0 && arrow.width >= 8 && arrow.width <= 12 && arrow.height >= 4 && arrow.height <= 8
    && gap >= 6 && gap <= 13 && pointsUp == ascending;
  return ok;
}

- (void) checkSortIndicator
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 140) title: @"Probe Sort Indicator"];
  NSScrollView *scroll = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 300, 120)]);
  NSTableView *table = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 300, 120)]);
  NSTableColumn *name = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"name"]);
  NSTableColumn *size = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"size"]);
  NSImage *up = [NSImage imageNamed: @"NSAscendingSortIndicator"];
  NSImage *down = [NSImage imageNamed: @"NSDescendingSortIndicator"];
  NSMutableString *detail = [NSMutableString string];
  BOOL ok;

  [[name headerCell] setStringValue: @"Name"];
  [[size headerCell] setStringValue: @"Size"];
  [name setWidth: 150];
  [size setWidth: 150];
  [table addTableColumn: name];
  [table addTableColumn: size];
  [scroll setHasVerticalScroller: YES];
  [scroll setDocumentView: table];
  [[window contentView] addSubview: scroll];
  [window orderFront: nil];

  [detail appendFormat: @"named images %@ and %@; ", up != nil ? @"found" : @"missing", down != nil ? @"found" : @"missing"];
  [table setIndicatorImage: up inTableColumn: name];
  [window display];
  ok = [self sortIndicatorIn: [table headerView] ascending: YES detail: detail];
  [self saveWindow: window named: @"sort-indicator"];
  [table setIndicatorImage: down inTableColumn: name];
  [window display];
  ok = [self sortIndicatorIn: [table headerView] ascending: NO detail: detail] && ok;

  /* No image set: the indicator follows the sort descriptors, as in Cocoa. */
  [table setIndicatorImage: nil inTableColumn: name];
  [name setSortDescriptorPrototype: AUTORELEASE ([[NSSortDescriptor alloc] initWithKey: @"name" ascending: YES])];
  [size setSortDescriptorPrototype: AUTORELEASE ([[NSSortDescriptor alloc] initWithKey: @"size" ascending: YES])];
  [detail appendString: @"from descriptors, "];
  [table setSortDescriptors: [NSArray arrayWithObject: [name sortDescriptorPrototype]]];
  [window display];
  ok = [self sortIndicatorIn: [table headerView] ascending: YES detail: detail] && ok;
  [detail appendString: @"from descriptors, "];
  [table setSortDescriptors: [NSArray arrayWithObject: [[name sortDescriptorPrototype] reversedSortDescriptor]]];
  [window display];
  ok = [self sortIndicatorIn: [table headerView] ascending: NO detail: detail] && ok;
  [window orderOut: nil];

  if (ok && up != nil && down != nil)
    {
      [self pass: @"sort-indicator" detail: detail];
    }
  else
    {
      [self fail: @"sort-indicator" detail: detail];
    }
}

/* The runs of ink across a header column `columnRect` (in pixels):
   columns with ink, apart where 3 or more have none. */
static NSArray *
QuirkProbeHeaderInkRuns (NSBitmapImageRep *rep, NSRect columnRect)
{
  NSMutableArray *runs = [NSMutableArray array];
  NSInteger x, start = -1, end = -1, height = [rep pixelsHigh];

  for (x = (NSInteger)NSMinX (columnRect) + 2; x < (NSInteger)NSMaxX (columnRect) - 2; x++)
    {
      if (QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (x, 2, 1, height - 4)).count == 0)
        {
          continue;
        }
      if (start >= 0 && x - end > 3)
        {
          [runs addObject: [NSValue valueWithRange: NSMakeRange (start, end - start + 1)]];
          start = -1;
        }
      if (start < 0)
        {
          start = x;
        }
      end = x;
    }
  if (start >= 0)
    {
      [runs addObject: [NSValue valueWithRange: NSMakeRange (start, end - start + 1)]];
    }
  return runs;
}

/* A column too narrow for its title and its sort indicator: the title is
   ellipsized and keeps clear of the indicator, before a right-aligned
   title (LinDirStat's 90pt Percentage, at GNOME's metrics, read
   "ercentage" under the ▾; 76pt at the compact ones) and
   after a left-aligned one (#84). */
- (void) checkSortIndicatorNarrow
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 140) title: @"Probe Sort Indicator Narrow"];
  NSScrollView *scroll = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 300, 120)]);
  NSTableView *table = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 300, 120)]);
  NSTableColumn *first = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"first"]);
  NSTableColumn *narrow = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"narrow"]);
  NSTableColumn *last = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"last"]);
  NSImage *down = [NSImage imageNamed: @"NSDescendingSortIndicator"];
  NSMutableString *detail = [NSMutableString string];
  BOOL ok = YES;
  int pass;

  [[first headerCell] setStringValue: @"Name"];
  [[narrow headerCell] setStringValue: @"Percentage"];
  [[last headerCell] setStringValue: @"Files"];
  [first setWidth: 100];
  [narrow setWidth: 76];
  [last setWidth: 90];
  [table setColumnAutoresizingStyle: NSTableViewNoColumnAutoresizing];
  [table addTableColumn: first];
  [table addTableColumn: narrow];
  [table addTableColumn: last];
  [scroll setHasVerticalScroller: YES];
  [scroll setDocumentView: table];
  [[window contentView] addSubview: scroll];
  [window orderFront: nil];
  [table setIndicatorImage: down inTableColumn: narrow];

  for (pass = 0; pass < 2; pass++)
    {
      BOOL right = (pass == 0);
      NSTableHeaderView *header = [table headerView];
      NSBitmapImageRep *rep;
      NSUInteger fill[3];
      NSArray *runs;
      NSRange arrow, title;
      NSRect column;

      [[narrow headerCell] setAlignment: right ? NSRightTextAlignment : NSLeftTextAlignment];
      [header setNeedsDisplay: YES];
      [window display];
      rep = QuirkProbeRender (header);
      column = [header headerRectOfColumn: 1];
      QuirkProbePixelAt (rep, (NSInteger)NSMinX (column) + 3, [rep pixelsHigh] / 2, fill);
      QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
      runs = QuirkProbeHeaderInkRuns (rep, column);
      QuirkProbeInkBackground = 750;
      if (right == NO)
        {
          [self saveWindow: window named: @"sort-indicator-narrow"];
        }
      if ([runs count] < 2)
        {
          [detail appendFormat: @"%@: %lu run(s) of ink, title and indicator together; ",
            right ? @"right-aligned" : @"left-aligned", (unsigned long)[runs count]];
          ok = NO;
          continue;
        }
      arrow = [[runs objectAtIndex: right ? 0 : [runs count] - 1] rangeValue];
      title = [[runs objectAtIndex: right ? 1 : 0] rangeValue];
      [detail appendFormat: @"%@ in %g to %g: indicator %lu wide at %lu, title from %lu; ",
        right ? @"right-aligned" : @"left-aligned", NSMinX (column), NSMaxX (column),
        (unsigned long)arrow.length, (unsigned long)arrow.location, (unsigned long)title.location];
      /* The indicator alone: GTK's chevron is 8 to 12 pixels wide. */
      ok = ok && arrow.length >= 8 && arrow.length <= 12;
    }
  [window orderOut: nil];
  if (ok && down != nil)
    {
      [self pass: @"sort-indicator-narrow" detail: detail];
    }
  else
    {
      [self fail: @"sort-indicator-narrow" detail: detail];
    }
}

/* A combo box that can't be edited is a GtkDropDown: focused by Tab it
   keeps its bold label, with no field editor (no cursor, no lighter strip,
   and its text didn't vanish), shows the ring after the key, and Tab moves
   on. GNUstep started the field editor (#70). */
- (void) checkDropDownComboFocus
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 120) title: @"Probe Drop-Down Focus"];
  NSTextField *field = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (20, 70, 220, 34)]);
  NSComboBox *combo = AUTORELEASE ([[NSComboBox alloc] initWithFrame: NSMakeRect (20, 20, 220, 34)]);
  NSString *tab = @"\t";
  NSEvent *tabKey;
  QuirkProbeInk before, after, ring;
  NSBitmapImageRep *rep;
  NSUInteger fill[3];
  BOOL comboFocused, noEditor, movedOn;
  NSString *detail;

  [combo addItemsWithObjectValues: [NSArray arrayWithObjects: @"Largest files", @"Duplicates", nil]];
  [combo selectItemAtIndex: 0];
  [combo setEditable: NO];
  [field setNextKeyView: combo];
  [combo setNextKeyView: field];
  [[window contentView] addSubview: field];
  [[window contentView] addSubview: combo];
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: field];
  [window display];
  rep = QuirkProbeRender (combo);
  QuirkProbePixelAt (rep, 6, [rep pixelsHigh] / 2, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  before = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (6, 6, 150, [rep pixelsHigh] - 12));

  tabKey = [NSEvent keyEventWithType: NSKeyDown location: NSZeroPoint modifierFlags: 0
                           timestamp: 0 windowNumber: [window windowNumber] context: nil
                          characters: tab charactersIgnoringModifiers: tab
                           isARepeat: NO keyCode: 0x17];
  [NSApp sendEvent: tabKey];
  [window display];
  comboFocused = ([window firstResponder] == combo);
  noEditor = ([combo currentEditor] == nil);
  rep = QuirkProbeRender (combo);
  after = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (6, 6, 150, [rep pixelsHigh] - 12));
  QuirkProbeInkBackground = 750;
  ring = QuirkProbeMeasure (rep, QuirkProbeIsAccentBlue);
  [self saveWindow: window named: @"dropdown-focus"];
  [NSApp sendEvent: tabKey];
  movedOn = ([window firstResponder] != combo);
  /* Leave focus-visible off for later checks. */
  QuirkProbeSendApplicationEvent (window, NSLeftMouseDown);
  QuirkProbeSendApplicationEvent (window, NSLeftMouseUp);
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"after Tab: %@ first responder, field editor %@; "
    @"label ink %ldx%ld (%lu px) closed, %ldx%ld (%lu px) focused; %lu ring pixels; next Tab %@",
    comboFocused ? @"combo box" : @"not the combo box", noEditor ? @"none" : @"up",
    (long)before.width, (long)before.height, (unsigned long)before.count,
    (long)after.width, (long)after.height, (unsigned long)after.count,
    (unsigned long)ring.count, movedOn ? @"moved on" : @"stayed"];
  if (comboFocused && noEditor && movedOn && before.count > 0
    && labs ((long)before.width - (long)after.width) <= 1
    && labs ((long)before.count - (long)after.count) * 20 <= (long)before.count
    && ring.count > 0)
    {
      [self pass: @"dropdown-combo-focus" detail: detail];
    }
  else
    {
      [self fail: @"dropdown-combo-focus" detail: detail];
    }
}

/* NSBrowser's column titles (GNUstep's own Open panel) are readable: dim
   bold header text, well apart from what's behind it. They were white on
   a light grey bezel (#72). */
- (void) checkBrowserTitles
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200) title: @"Probe Browser"];
  NSBrowser *browser = AUTORELEASE ([[NSBrowser alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
  QuirkProbeBrowserDelegate *delegate = AUTORELEASE ([QuirkProbeBrowserDelegate new]);
  NSBitmapImageRep *rep;
  NSRect titleFrame;
  NSRect area;
  NSUInteger fill[3];
  QuirkProbeInk ink;
  NSUInteger contrast;
  NSString *detail;

  [browser setDelegate: delegate];
  [browser setTitled: YES];
  [browser setMaxVisibleColumns: 2];
  [[window contentView] addSubview: browser];
  [browser loadColumnZero];
  [browser selectRow: 0 inColumn: 0];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (browser);
  titleFrame = [browser titleFrameOfColumn: 0];
  /* In pixels from the top. */
  area = NSMakeRect (NSMinX (titleFrame), [browser isFlipped] ? NSMinY (titleFrame)
                     : NSHeight ([browser bounds]) - NSMaxY (titleFrame),
                     NSWidth (titleFrame), NSHeight (titleFrame));
  QuirkProbePixelAt (rep, (NSInteger)NSMinX (area) + 3, (NSInteger)NSMidY (area), fill);
  ink = QuirkProbeMeasureIn (rep, QuirkProbeIsAnyPixel, NSInsetRect (area, 3, 2));
  contrast = QuirkProbeContrast (ink, fill[0] + fill[1] + fill[2]);
  [self saveWindow: window named: @"browser-titles"];
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"title %@ background %lu, strongest ink %lu from it",
    NSStringFromRect (titleFrame), (unsigned long)(fill[0] + fill[1] + fill[2]), (unsigned long)contrast];
  if (contrast >= 200)
    {
      [self pass: @"browser-titles" detail: detail];
    }
  else
    {
      [self fail: @"browser-titles" detail: detail];
    }
}

/* A tinted template image keeps its bitmaps: with a 24pt one in 1px
   stripes and a solid 32pt one, tinted and drawn into 24pt, it shows the
   stripes in the tint, exactly. It was tinted at the image's size from the
   32pt bitmap and scaled down (#68). */
static NSBitmapImageRep *
QuirkProbeStripedBitmap (NSInteger pixels, BOOL striped)
{
  NSBitmapImageRep *rep = AUTORELEASE ([[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL
                                                                               pixelsWide: pixels
                                                                               pixelsHigh: pixels
                                                                            bitsPerSample: 8
                                                                          samplesPerPixel: 4
                                                                                 hasAlpha: YES
                                                                                 isPlanar: NO
                                                                           colorSpaceName: NSCalibratedRGBColorSpace
                                                                              bytesPerRow: 0
                                                                             bitsPerPixel: 0]);
  unsigned char *data = [rep bitmapData];
  NSInteger x, y;

  for (y = 0; y < pixels; y++)
    {
      for (x = 0; x < pixels; x++)
        {
          unsigned char *pixel = data + y * [rep bytesPerRow] + x * 4;

          pixel[0] = pixel[1] = pixel[2] = 0;
          pixel[3] = (striped && (x % 2) == 1) ? 0 : 255;
        }
    }
  [rep setSize: NSMakeSize (pixels, pixels)];
  return rep;
}

- (void) checkTintedImageReps
{
  typedef NSImage *(*TintFunction)(NSImage *, NSColor *);
  TintFunction tint = (TintFunction)dlsym (RTLD_DEFAULT, "GnomeThemeTintedImage");
  NSImage *image = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (32, 32)]);
  NSImage *canvas = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (24, 24)]);
  NSImage *tinted;
  NSBitmapImageRep *rep;
  NSInteger x, y, wrong = 0;
  NSString *detail;

  if (tint == NULL)
    {
      [self skip: @"tinted-image-reps" detail: @"GnomeThemeTintedImage not found"];
      return;
    }
  [image addRepresentation: QuirkProbeStripedBitmap (24, YES)];
  [image addRepresentation: QuirkProbeStripedBitmap (32, NO)];
  tinted = tint (image, [NSColor colorWithCalibratedRed: 1.0 green: 0.0 blue: 0.0 alpha: 1.0]);
  [canvas lockFocus];
  [[NSColor whiteColor] set];
  NSRectFill (NSMakeRect (0, 0, 24, 24));
  [tinted drawInRect: NSMakeRect (0, 0, 24, 24) fromRect: NSZeroRect
           operation: NSCompositeSourceOver fraction: 1.0];
  rep = AUTORELEASE ([[NSBitmapImageRep alloc] initWithFocusedViewRect: NSMakeRect (0, 0, 24, 24)]);
  [canvas unlockFocus];

  for (y = 0; y < [rep pixelsHigh]; y++)
    {
      for (x = 0; x < [rep pixelsWide]; x++)
        {
          NSUInteger rgb[3];
          BOOL red;

          QuirkProbePixelAt (rep, x, y, rgb);
          red = rgb[0] > 230 && rgb[1] < 25 && rgb[2] < 25;
          if (red != ((x % 2) == 0) || (red == NO && (rgb[0] < 230 || rgb[1] < 230 || rgb[2] < 230)))
            {
              wrong++;
            }
        }
    }
  detail = [NSString stringWithFormat: @"%ld of %ldx%ld pixels not the 24pt bitmap's stripes in red; "
    @"tinted image has %lu representation(s)",
    (long)wrong, (long)[rep pixelsWide], (long)[rep pixelsHigh], (unsigned long)[[tinted representations] count]];
  if (wrong == 0 && [rep pixelsWide] == 24)
    {
      [self pass: @"tinted-image-reps" detail: detail];
    }
  else
    {
      [self fail: @"tinted-image-reps" detail: detail];
    }
}

/* A browser's columns are GNOME lists: rows and the space below them in
   the list colour (rows were controlColor, grey, over a white column), and
   a row with more inside ends in GtkTreeExpander's pan-end chevron (about
   6x10) in the text colour, not NeXT's 3D arrow. */
- (void) checkBrowserLists
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200) title: @"Probe Browser Lists"];
  NSBrowser *browser = AUTORELEASE ([[NSBrowser alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
  QuirkProbeBrowserDelegate *delegate = AUTORELEASE ([QuirkProbeBrowserDelegate new]);
  NSMatrix *matrix;
  NSScrollView *scrollView;
  NSBitmapImageRep *rep;
  NSRect row1, visible;
  NSUInteger rowRGB[3], emptyRGB[3];
  NSInteger y;
  QuirkProbeInk chevron;
  BOOL coloursOK, chevronOK;
  NSString *detail;

  [browser setDelegate: delegate];
  [browser setTitled: NO];
  [browser setMaxVisibleColumns: 2];
  [[window contentView] addSubview: browser];
  [browser loadColumnZero];
  [browser selectRow: 0 inColumn: 0];
  [window orderFront: nil];
  [window display];
  matrix = [browser matrixInColumn: 0];
  scrollView = [matrix enclosingScrollView];
  rep = QuirkProbeRender ([scrollView contentView]);
  visible = [[scrollView contentView] bounds];
  row1 = [matrix cellFrameAtRow: 1 column: 0];
  y = (NSInteger)NSMidY ([matrix convertRect: row1 toView: [scrollView contentView]]) - (NSInteger)NSMinY (visible);
  if ([[scrollView contentView] isFlipped] == NO)
    {
      y = [rep pixelsHigh] - 1 - y;
    }
  /* The row, between its text and its chevron; the column below the
     rows. */
  QuirkProbePixelAt (rep, [rep pixelsWide] / 2, y, rowRGB);
  QuirkProbePixelAt (rep, [rep pixelsWide] / 2, [rep pixelsHigh] - 4, emptyRGB);
  QuirkProbeInkBackground = rowRGB[0] + rowRGB[1] + rowRGB[2];
  chevron = QuirkProbeMeasureIn (rep, QuirkProbeIsInk,
                                 NSMakeRect ([rep pixelsWide] - 24, y - 9, 22, 18));
  QuirkProbeInkBackground = 750;
  [self saveWindow: window named: @"browser-lists"];
  [window orderOut: nil];

  coloursOK = labs ((long)rowRGB[0] - (long)emptyRGB[0]) <= 2 && labs ((long)rowRGB[2] - (long)emptyRGB[2]) <= 2;
  chevronOK = chevron.count > 0 && chevron.width >= 4 && chevron.width <= 8
    && chevron.height >= 8 && chevron.height <= 12;
  detail = [NSString stringWithFormat: @"row %@, column below the rows %@; chevron ink %ldx%ld",
    QuirkProbeHex (rowRGB), QuirkProbeHex (emptyRGB), (long)chevron.width, (long)chevron.height];
  if (coloursOK && chevronOK)
    {
      [self pass: @"browser-lists" detail: detail];
    }
  else
    {
      [self fail: @"browser-lists" detail: detail];
    }
}

/* A browser's selected row is every other list's selection, not the solid
   accent: the table's selected-row colour, with the text colour unchanged
   and well apart from the fill. */
- (void) checkBrowserSelection
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200) title: @"Probe Browser Selection"];
  NSBrowser *browser = AUTORELEASE ([[NSBrowser alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
  QuirkProbeBrowserDelegate *delegate = AUTORELEASE ([QuirkProbeBrowserDelegate new]);
  NSColor *want = [[NSColor colorWithCatalogName: @"System" colorName: @"highlightedTableRowBackgroundColor"]
                    colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSMatrix *matrix;
  NSScrollView *scrollView;
  NSBitmapImageRep *rep;
  NSUInteger rowRGB[3];
  NSInteger y;
  long wantRed, wantBlue;
  NSString *detail;

  [browser setDelegate: delegate];
  [browser setTitled: NO];
  [browser setMaxVisibleColumns: 2];
  [[window contentView] addSubview: browser];
  [browser loadColumnZero];
  [browser selectRow: 0 inColumn: 0];
  [window orderFront: nil];
  [window display];
  matrix = [browser matrixInColumn: 0];
  scrollView = [matrix enclosingScrollView];
  rep = QuirkProbeRender ([scrollView contentView]);
  y = (NSInteger)NSMidY ([matrix convertRect: [matrix cellFrameAtRow: 0 column: 0] toView: [scrollView contentView]])
    - (NSInteger)NSMinY ([[scrollView contentView] bounds]);
  if ([[scrollView contentView] isFlipped] == NO)
    {
      y = [rep pixelsHigh] - 1 - y;
    }
  QuirkProbePixelAt (rep, [rep pixelsWide] / 2, y, rowRGB);
  [window orderOut: nil];
  wantRed = lround ([want redComponent] * 255.0);
  wantBlue = lround ([want blueComponent] * 255.0);
  detail = [NSString stringWithFormat: @"selected row %@, want r %ld b %ld (a table's selected row)",
    QuirkProbeHex (rowRGB), wantRed, wantBlue];
  if (want != nil && labs ((long)rowRGB[0] - wantRed) <= 3 && labs ((long)rowRGB[2] - wantBlue) <= 3)
    {
      [self pass: @"browser-selection" detail: detail];
    }
  else
    {
      [self fail: @"browser-selection" detail: detail];
    }
}

/* Over a text view's overlay scroller the cursor is the arrow, not the
   text view's I-beam, whether the pointer comes from the text or straight
   from outside the window; back over the text it's the I-beam. */
- (void) checkOverlayScrollerCursor
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200) title: @"Probe Scroller Cursor"];
  NSScrollView *scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
  NSTextView *text = AUTORELEASE ([[NSTextView alloc] initWithFrame: NSMakeRect (0, 0, 300, 180)]);
  NSMutableString *lines = [NSMutableString string];
  NSScroller *scroller;
  NSPoint overScroller, overText, outside;
  NSCursor *fromText, *backOnText, *fromOutside;
  NSInteger i;
  NSString *detail;

  for (i = 0; i < 80; i++)
    {
      [lines appendFormat: @"Line %ld of text long enough to scroll\n", (long)i];
    }
  [text setString: lines];
  [scrollView setHasVerticalScroller: YES];
  [scrollView setDocumentView: text];
  [[window contentView] addSubview: scrollView];
  [window makeKeyAndOrderFront: nil];
  [window display];
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: QuirkProbeSettleDelay]];
  scroller = [scrollView verticalScroller];
  if (NSWidth ([scroller frame]) <= 0.0 || NSMinX ([scroller frame]) >= NSWidth ([scrollView bounds]) - 1.0)
    {
      [window orderOut: nil];
      [self skip: @"overlay-scroller-cursor" detail: @"no scroller on screen"];
      return;
    }
  overScroller = [scroller convertPoint: NSMakePoint (NSMidX ([scroller bounds]), NSMidY ([scroller bounds])) toView: nil];
  overText = [scrollView convertPoint: NSMakePoint (100, 90) toView: nil];
  outside = NSMakePoint (-30, -30);

  QuirkProbeMoveMouseForCursor (window, overText);
  QuirkProbeMoveMouseForCursor (window, overScroller);
  fromText = [NSCursor currentCursor];
  QuirkProbeMoveMouseForCursor (window, overText);
  backOnText = [NSCursor currentCursor];
  QuirkProbeMoveMouseForCursor (window, outside);
  QuirkProbeMoveMouseForCursor (window, overScroller);
  fromOutside = [NSCursor currentCursor];
  QuirkProbeMoveMouseForCursor (window, outside);
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"over the scroller from the text: %@; back on the text: %@; over the scroller from outside: %@",
    fromText == [NSCursor arrowCursor] ? @"arrow" : (fromText == [NSCursor IBeamCursor] ? @"I-beam" : @"other"),
    backOnText == [NSCursor IBeamCursor] ? @"I-beam" : (backOnText == [NSCursor arrowCursor] ? @"arrow" : @"other"),
    fromOutside == [NSCursor arrowCursor] ? @"arrow" : (fromOutside == [NSCursor IBeamCursor] ? @"I-beam" : @"other")];
  if (fromText == [NSCursor arrowCursor] && backOnText == [NSCursor IBeamCursor] && fromOutside == [NSCursor arrowCursor])
    {
      [self pass: @"overlay-scroller-cursor" detail: detail];
    }
  else
    {
      [self fail: @"overlay-scroller-cursor" detail: detail];
    }
}

/* An autohiding scroll view takes its scroller out of the view tree while
   the text fits: the text keeps its I-beam right up to the edge. When the
   text grows and the scroller comes back, the scroller has the arrow. */
- (void) checkAutohiddenScrollerCursor
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200) title: @"Probe Autohidden Scroller"];
  NSScrollView *scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
  NSTextView *text = AUTORELEASE ([[NSTextView alloc] initWithFrame: NSMakeRect (0, 0, 300, 180)]);
  NSMutableString *lines = [NSMutableString string];
  NSScroller *scroller;
  NSPoint overText, nearEdge, overScroller, outside = NSMakePoint (-30, -30);
  NSCursor *shortMiddle, *shortEdge, *grownText = nil, *grownScroller = nil, *reportedMiddle;
  BOOL detached;
  NSInteger i;
  NSString *detail;

  [text setString: @"Short"];
  [scrollView setHasVerticalScroller: YES];
  [scrollView setAutohidesScrollers: YES];
  [scrollView setDocumentView: text];
  [[window contentView] addSubview: scrollView];
  [window makeKeyAndOrderFront: nil];
  [window display];
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: QuirkProbeSettleDelay]];
  scroller = [scrollView verticalScroller];
  detached = ([scroller superview] == nil);
  overText = [scrollView convertPoint: NSMakePoint (100, 90) toView: nil];
  nearEdge = [scrollView convertPoint: NSMakePoint (292, 90) toView: nil];

  [window resetCursorRects];
  QuirkProbeMoveMouseForCursor (window, outside);
  QuirkProbeMoveMouseForCursor (window, overText);
  shortMiddle = [NSCursor currentCursor];
  QuirkProbeMoveMouseForCursor (window, nearEdge);
  shortEdge = [NSCursor currentCursor];
  QuirkProbeMoveMouseForCursor (window, outside);

  for (i = 0; i < 80; i++)
    {
      [lines appendFormat: @"Line %ld of text long enough to scroll\n", (long)i];
    }
  [text setString: lines];
  [window display];
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: QuirkProbeSettleDelay]];
  if ([scroller superview] == scrollView)
    {
      overScroller = [scroller convertPoint: NSMakePoint (NSMidX ([scroller bounds]), NSMidY ([scroller bounds])) toView: nil];
      QuirkProbeMoveMouseForCursor (window, overScroller);
      grownScroller = [NSCursor currentCursor];
      QuirkProbeMoveMouseForCursor (window, overText);
      grownText = [NSCursor currentCursor];
    }
  QuirkProbeMoveMouseForCursor (window, outside);
  [scrollView removeFromSuperview];

  /* The same short text where the scroll view still says it has the
     detached scroller: the scroller's frame means nothing then. */
  {
    QuirkProbeDetachedScrollerScrollView *reporting
      = AUTORELEASE ([[QuirkProbeDetachedScrollerScrollView alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
    NSTextView *shortText = AUTORELEASE ([[NSTextView alloc] initWithFrame: NSMakeRect (0, 0, 300, 180)]);

    [shortText setString: @"Short"];
    [reporting setHasVerticalScroller: YES];
    [reporting setAutohidesScrollers: YES];
    [reporting setDocumentView: shortText];
    [[window contentView] addSubview: reporting];
    [[reporting verticalScroller] removeFromSuperview];
    [window display];
    [window resetCursorRects];
    QuirkProbeMoveMouseForCursor (window, outside);
    QuirkProbeMoveMouseForCursor (window, overText);
    reportedMiddle = [NSCursor currentCursor];
    QuirkProbeMoveMouseForCursor (window, outside);
  }
  [window orderOut: nil];

#define QPCursorName(c) ((c) == [NSCursor IBeamCursor] ? @"I-beam" : ((c) == [NSCursor arrowCursor] ? @"arrow" : @"other"))
  detail = [NSString stringWithFormat: @"scroller %@; short text: %@ in the middle, %@ near the edge; grown: %@ over the scroller, %@ on the text; detached but reported: %@",
    detached ? @"detached" : @"attached", QPCursorName (shortMiddle), QPCursorName (shortEdge),
    QPCursorName (grownScroller), QPCursorName (grownText), QPCursorName (reportedMiddle)];
#undef QPCursorName
  if (detached == NO)
    {
      [self skip: @"autohidden-scroller-cursor" detail: detail];
    }
  else if (shortMiddle == [NSCursor IBeamCursor] && shortEdge == [NSCursor IBeamCursor]
    && grownScroller == [NSCursor arrowCursor] && grownText == [NSCursor IBeamCursor]
    && reportedMiddle == [NSCursor IBeamCursor])
    {
      [self pass: @"autohidden-scroller-cursor" detail: detail];
    }
  else
    {
      [self fail: @"autohidden-scroller-cursor" detail: detail];
    }
}

/* Recessed and textured buttons are libadwaita's .flat buttons: nothing
   behind the label at rest, the foreground at 10% over the window while a
   toggle is on, 16% while pressed. A rounded button keeps its fill.
   (They were all the regular filled button.) */
- (void) checkFlatButtons
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 440, 70) title: @"Probe Flat Buttons"];
  NSView *content = [window contentView];
  NSInteger styles[3] = { NSRecessedBezelStyle, NSTexturedRoundedBezelStyle, NSTexturedSquareBezelStyle };
  NSButton *flat[3], *on, *pressed, *rounded;
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3], rest[3][3], onRGB[3], pressedRGB[3], roundedRGB[3], text[1];
  NSInteger i, top = 70 - 46;
  BOOL restOK = YES, onOK, pressedOK, roundedOK;
  NSString *detail;

  for (i = 0; i < 3; i++)
    {
      flat[i] = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (10 + 70 * i, 20, 60, 26)]);
      [flat[i] setBezelStyle: styles[i]];
      [flat[i] setTitle: @"A"];
      [content addSubview: flat[i]];
    }
  on = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (220, 20, 60, 26)]);
  [on setBezelStyle: NSRecessedBezelStyle];
  [on setButtonType: NSPushOnPushOffButton];
  [on setTitle: @"A"];
  [on setState: NSOnState];
  [content addSubview: on];
  pressed = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (360, 20, 60, 26)]);
  [pressed setBezelStyle: NSRecessedBezelStyle];
  [pressed setTitle: @"A"];
  [[pressed cell] setHighlighted: YES];
  [content addSubview: pressed];
  rounded = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (290, 20, 60, 26)]);
  [rounded setBezelStyle: NSRoundedBezelStyle];
  [rounded setTitle: @"A"];
  [content addSubview: rounded];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (content);
  QuirkProbePixelAt (rep, 2, 2, windowRGB);
  /* 8pt in from each button's left edge, halfway down: clear of the label
     and the corners. */
  for (i = 0; i < 3; i++)
    {
      QuirkProbePixelAt (rep, 10 + 70 * i + 8, top + 13, rest[i]);
      restOK = restOK && labs ((long)rest[i][0] - (long)windowRGB[0]) <= 2;
    }
  QuirkProbePixelAt (rep, 220 + 8, top + 13, onRGB);
  QuirkProbePixelAt (rep, 290 + 8, top + 13, roundedRGB);
  QuirkProbePixelAt (rep, 360 + 8, top + 13, pressedRGB);
  text[0] = (NSUInteger)floor ([[[NSColor controlTextColor]
    colorUsingColorSpaceName: NSCalibratedRGBColorSpace] redComponent] * 255.0 + 0.5);
  /* 10% of the way from the window's red to the text's. */
  onOK = labs ((long)onRGB[0] - (long)(windowRGB[0] + 0.10 * ((long)text[0] - (long)windowRGB[0]))) <= 4
    && labs ((long)onRGB[0] - (long)windowRGB[0]) >= 6;
  pressedOK = labs ((long)pressedRGB[0] - (long)(windowRGB[0] + 0.16 * ((long)text[0] - (long)windowRGB[0]))) <= 4;
  roundedOK = labs ((long)roundedRGB[0] - (long)windowRGB[0]) >= 6;
  [self saveWindow: window named: @"flat-buttons"];
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"window %@; at rest: recessed %@, textured rounded %@, textured square %@; "
    @"recessed toggle on %@, pressed %@; rounded %@",
    QuirkProbeHex (windowRGB), QuirkProbeHex (rest[0]), QuirkProbeHex (rest[1]), QuirkProbeHex (rest[2]),
    QuirkProbeHex (onRGB), QuirkProbeHex (pressedRGB), QuirkProbeHex (roundedRGB)];
  if (restOK && onOK && pressedOK && roundedOK)
    {
      [self pass: @"flat-buttons" detail: detail];
    }
  else
    {
      [self fail: @"flat-buttons" detail: detail];
    }
}

/* Buttons whose style is a shape: a disclosure button is GtkExpander's
   arrow (pointing right closed, down open; GSTheme drew nothing), help and
   circular buttons are round (.circular), the help button with its "?"
   (they were rounded squares, the "?" lost). */
- (void) checkShapedButtons
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 70) title: @"Probe Shaped Buttons"];
  NSView *content = [window contentView];
  NSButton *closed = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (10, 20, 30, 30)]);
  NSButton *open = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (50, 20, 30, 30)]);
  NSButton *help = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (90, 20, 30, 30)]);
  NSButton *circle = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (130, 20, 30, 30)]);
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3], corner[3], centre[3];
  QuirkProbeInk closedInk, openInk, helpInk;
  BOOL arrowsOK, helpOK, circleOK;
  NSString *detail;
  NSInteger top = 70 - 50;

  [closed setBezelStyle: NSDisclosureBezelStyle];
  [closed setButtonType: NSOnOffButton];
  [closed setTitle: @""];
  [open setBezelStyle: NSDisclosureBezelStyle];
  [open setButtonType: NSOnOffButton];
  [open setTitle: @""];
  [open setState: NSOnState];
  [help setBezelStyle: NSHelpButtonBezelStyle];
  [help setTitle: @""];
  [circle setBezelStyle: NSCircularBezelStyle];
  [circle setTitle: @""];
  [content addSubview: closed];
  [content addSubview: open];
  [content addSubview: help];
  [content addSubview: circle];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (content);
  QuirkProbePixelAt (rep, 2, 2, windowRGB);
  QuirkProbeInkBackground = windowRGB[0] + windowRGB[1] + windowRGB[2];
  /* Pixel rects from the top: the buttons are 30pt, 20pt up from the
     bottom of a 70pt view. */
  closedInk = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (10, top, 30, 30));
  openInk = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (50, top, 30, 30));
  QuirkProbePixelAt (rep, 92, top + 2, corner);
  QuirkProbePixelAt (rep, 145, top + 15, centre);
  helpOK = labs ((long)corner[0] - (long)windowRGB[0]) <= 3;
  QuirkProbePixelAt (rep, 132, top + 2, corner);
  circleOK = labs ((long)corner[0] - (long)windowRGB[0]) <= 3
    && labs ((long)centre[0] - (long)windowRGB[0]) >= 6;
  {
    NSUInteger fill[3];

    QuirkProbePixelAt (rep, 97, top + 15, fill);
    QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
    helpInk = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (99, top + 6, 12, 18));
  }
  QuirkProbeInkBackground = 750;
  [self saveWindow: window named: @"shaped-buttons"];
  [window orderOut: nil];

  arrowsOK = closedInk.count > 0 && openInk.count > 0
    && closedInk.height > closedInk.width && openInk.width > openInk.height
    && closedInk.height <= 12 && openInk.width <= 12;
  helpOK = helpOK && helpInk.count > 0 && helpInk.height >= 6;
  detail = [NSString stringWithFormat: @"disclosure arrow %ldx%ld closed, %ldx%ld open; help: corner %@, "
    @"\"?\" %ldx%ld; circular: corner %@",
    (long)closedInk.width, (long)closedInk.height, (long)openInk.width, (long)openInk.height,
    helpOK ? @"window" : @"not the window", (long)helpInk.width, (long)helpInk.height,
    circleOK ? @"window, filled inside" : @"not round"];
  if (arrowsOK && helpOK && circleOK)
    {
      [self pass: @"shaped-buttons" detail: detail];
    }
  else
    {
      [self fail: @"shaped-buttons" detail: detail];
    }
}

/* An editable combo box is an entry, its text in the regular weight the
   field editor types in; only a drop-down (not editable) has a button's
   bold label. Both were bold. Compares the ink of the same text. */
- (void) checkEditableComboWeight
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 110) title: @"Probe Combo Weight"];
  NSComboBox *editable = AUTORELEASE ([[NSComboBox alloc] initWithFrame: NSMakeRect (20, 60, 220, 34)]);
  NSComboBox *dropDown = AUTORELEASE ([[NSComboBox alloc] initWithFrame: NSMakeRect (20, 14, 220, 34)]);
  NSBitmapImageRep *rep;
  NSUInteger fill[3];
  QuirkProbeInk regular, bold;
  NSString *detail;

  [editable addItemWithObjectValue: @"Largest files"];
  [editable setStringValue: @"Largest files"];
  [dropDown addItemWithObjectValue: @"Largest files"];
  [dropDown setStringValue: @"Largest files"];
  [dropDown setEditable: NO];
  [[window contentView] addSubview: editable];
  [[window contentView] addSubview: dropDown];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (editable);
  QuirkProbePixelAt (rep, 6, [rep pixelsHigh] / 2, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  regular = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (6, 4, 150, [rep pixelsHigh] - 8));
  rep = QuirkProbeRender (dropDown);
  bold = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (6, 4, 150, [rep pixelsHigh] - 8));
  QuirkProbeInkBackground = 750;
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"text ink %lu px (%ldpt wide) editable, %lu px (%ldpt) drop-down",
    (unsigned long)regular.count, (long)regular.width, (unsigned long)bold.count, (long)bold.width];
  if (regular.count > 0 && bold.count * 10 >= regular.count * 12 && regular.width < bold.width)
    {
      [self pass: @"editable-combo-weight" detail: detail];
    }
  else
    {
      [self fail: @"editable-combo-weight" detail: detail];
    }
}

/* An editable combo box is libadwaita's entry linked to a button: one
   column where they overlap sets the button off, 6-20 (of 255) from the
   fill. A drop-down is one button, with none. */
- (void) checkComboSeparator
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 110) title: @"Probe Combo Separator"];
  NSComboBox *editable = AUTORELEASE ([[NSComboBox alloc] initWithFrame: NSMakeRect (20, 60, 220, 34)]);
  NSComboBox *dropDown = AUTORELEASE ([[NSComboBox alloc] initWithFrame: NSMakeRect (20, 14, 220, 34)]);
  NSInteger columns[2] = {0, 0}, step = 0, i, x;
  NSString *detail;

  [editable addItemWithObjectValue: @"Largest files"];
  [editable setStringValue: @"Largest files"];
  [dropDown addItemWithObjectValue: @"Largest files"];
  [dropDown setStringValue: @"Largest files"];
  [dropDown setEditable: NO];
  [[window contentView] addSubview: editable];
  [[window contentView] addSubview: dropDown];
  [window orderFront: nil];
  [window display];
  for (i = 0; i < 2; i++)
    {
      NSBitmapImageRep *rep = QuirkProbeRender (i == 0 ? editable : dropDown);
      NSUInteger fill[3];

      /* Row 6, above the text and the chevron, from past the text to the
         rounded end. */
      QuirkProbePixelAt (rep, 120, 6, fill);
      for (x = 140; x < 210; x++)
        {
          NSUInteger px[3];

          QuirkProbePixelAt (rep, x, 6, px);
          if (labs ((long)px[0] - (long)fill[0]) > 4)
            {
              columns[i]++;
              if (i == 0)
                {
                  step = labs ((long)px[0] - (long)fill[0]);
                }
            }
        }
    }
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"editable: %ld column(s), %ld from the fill; drop-down: %ld column(s)",
    (long)columns[0], (long)step, (long)columns[1]];
  if (columns[0] == 1 && step >= 6 && step <= 20 && columns[1] == 0)
    {
      [self pass: @"combo-separator" detail: detail];
    }
  else
    {
      [self fail: @"combo-separator" detail: detail];
    }
}

/* Level indicators and activity as libadwaita draws them (GtkLevelBar,
   GtkProgressBar pulsing, AdwSpinner): an 8pt bar in the accent (the
   warning colour past the warning value), discrete blocks 2pt apart, stars
   for a rating; a pulse a fifth of the trough long; a spinner a ring.
   GNUstep's were bevelled boxes in green, yellow and red, no rating image,
   grey stripes and NeXT's spinner images. */
- (void) checkLevelAndActivity
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200) title: @"Probe Levels"];
  NSView *content = [window contentView];
  NSLevelIndicator *plain = AUTORELEASE ([[NSLevelIndicator alloc] initWithFrame: NSMakeRect (10, 170, 200, 18)]);
  NSLevelIndicator *warned = AUTORELEASE ([[NSLevelIndicator alloc] initWithFrame: NSMakeRect (10, 145, 200, 18)]);
  NSLevelIndicator *discrete = AUTORELEASE ([[NSLevelIndicator alloc] initWithFrame: NSMakeRect (10, 120, 200, 18)]);
  NSLevelIndicator *rating = AUTORELEASE ([[NSLevelIndicator alloc] initWithFrame: NSMakeRect (10, 95, 100, 18)]);
  /* Thresholds at or below 0 count: -1 is past a critical value of -2. */
  NSLevelIndicator *negative = AUTORELEASE ([[NSLevelIndicator alloc] initWithFrame: NSMakeRect (220, 170, 90, 18)]);
  NSProgressIndicator *pulse = AUTORELEASE ([[NSProgressIndicator alloc] initWithFrame: NSMakeRect (10, 60, 300, 20)]);
  NSProgressIndicator *spinner = AUTORELEASE ([[NSProgressIndicator alloc] initWithFrame: NSMakeRect (10, 10, 32, 32)]);
  NSBitmapImageRep *rep;
  NSUInteger accentRGB[3], warnRGB[3], windowRGB[3], troughEnd[3], troughInside[3], negativeRGB[3];
  BOOL highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];
  NSColor *accent = [[NSColor selectedControlColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  QuirkProbeInk plainInk, ratingInk, pulseInk, spinnerInk;
  NSInteger x, gaps = 0;
  BOOL inBlock = NO, levelsOK, ratingOK, pulseOK, spinnerOK;
  NSString *detail;

  [[plain cell] setLevelIndicatorStyle: NSContinuousCapacityLevelIndicatorStyle];
  [plain setMaxValue: 10];
  [plain setDoubleValue: 7];
  [[warned cell] setLevelIndicatorStyle: NSContinuousCapacityLevelIndicatorStyle];
  [warned setMaxValue: 10];
  [warned setWarningValue: 6];
  [warned setCriticalValue: 8];
  [warned setDoubleValue: 7];
  [[discrete cell] setLevelIndicatorStyle: NSDiscreteCapacityLevelIndicatorStyle];
  [discrete setMaxValue: 10];
  [discrete setDoubleValue: 4];
  [[rating cell] setLevelIndicatorStyle: NSRatingLevelIndicatorStyle];
  [rating setMaxValue: 5];
  [rating setDoubleValue: 3];
  [[negative cell] setLevelIndicatorStyle: NSContinuousCapacityLevelIndicatorStyle];
  [negative setMinValue: -10];
  [negative setMaxValue: 0];
  [negative setWarningValue: -5];
  [negative setCriticalValue: -2];
  [negative setDoubleValue: -1];
  [content addSubview: negative];
  [pulse setIndeterminate: YES];
  [spinner setStyle: NSProgressIndicatorSpinningStyle];
  [spinner setIndeterminate: YES];
  /* A stopped spinner is hidden unless asked, as in Cocoa. */
  [spinner setDisplayedWhenStopped: YES];
  [content addSubview: plain];
  [content addSubview: warned];
  [content addSubview: discrete];
  [content addSubview: rating];
  [content addSubview: pulse];
  [content addSubview: spinner];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (content);
  QuirkProbePixelAt (rep, 300, 5, windowRGB);
  /* Rows from the top of the 200pt view. */
  QuirkProbePixelAt (rep, 20, 200 - 179, accentRGB);
  QuirkProbePixelAt (rep, 20, 200 - 154, warnRGB);
  QuirkProbePixelAt (rep, 224, 200 - 179, negativeRGB);
  QuirkProbeInkBackground = windowRGB[0] + windowRGB[1] + windowRGB[2];
  plainInk = QuirkProbeMeasureIn (rep, QuirkProbeIsAccentBlue, NSMakeRect (10, 200 - 188, 200, 18));
  for (x = 10; x < 210; x++)
    {
      NSUInteger px[3];
      BOOL lit;

      QuirkProbePixelAt (rep, x, 200 - 129, px);
      lit = labs ((long)px[0] - (long)windowRGB[0]) > 8 || labs ((long)px[2] - (long)windowRGB[2]) > 8;
      if (inBlock && lit == NO)
        {
          gaps++;
        }
      inBlock = lit;
    }
  ratingInk = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (10, 200 - 113, 100, 18));
  pulseInk = QuirkProbeMeasureIn (rep, QuirkProbeIsAccentBlue, NSMakeRect (10, 200 - 80, 300, 20));
  spinnerInk = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (10, 200 - 42, 32, 32));
  QuirkProbeInkBackground = 750;
  /* The plain level's empty trough (the 8pt bar is rows 17 to 24 from
     the top): its top row and its middle, away from the rounded end. In
     high contrast the edge is the outline (libadwaita's base-hc.css). */
  QuirkProbePixelAt (rep, 190, 200 - 183, troughEnd);
  QuirkProbePixelAt (rep, 190, 200 - 179, troughInside);
  [self saveWindow: window named: @"levels"];
  [window orderOut: nil];

  levelsOK = plainInk.height >= 7 && plainInk.height <= 9 && plainInk.width >= 135 && plainInk.width <= 145
    && labs ((long)accentRGB[2] - (long)floor ([accent blueComponent] * 255.0 + 0.5)) <= 3
    && warnRGB[0] > warnRGB[2] + 100 && warnRGB[1] > warnRGB[2] + 60
    && gaps >= 8;
  /* The three filled stars; the empty ones are dimmer than ink. */
  ratingOK = ratingInk.count > 0 && ratingInk.width >= 48 && ratingInk.width <= 56 && ratingInk.height >= 12;
  pulseOK = pulseInk.count > 0 && pulseInk.width >= 50 && pulseInk.width <= 70;
  /* The turning quarter; the ring is dimmer than ink. */
  spinnerOK = spinnerInk.count > 0 && spinnerInk.width >= 10 && spinnerInk.height >= 10;
  /* The error colour: red well above green and blue. */
  levelsOK = levelsOK && negativeRGB[0] > negativeRGB[1] + 100 && negativeRGB[0] > negativeRGB[2] + 100;
  levelsOK = levelsOK && (highContrast
    ? labs ((long)troughEnd[0] - (long)troughInside[0]) >= 20
    : labs ((long)troughEnd[0] - (long)troughInside[0]) <= 3);
  detail = [NSString stringWithFormat: @"level %ldx%ld in %@ (accent), warned %@, negative critical %@, trough edge %@ inside %@; discrete gaps %ld; "
    @"rating ink %ldx%ld; pulse %ldpt of 298; spinner ink %ldx%ld",
    (long)plainInk.width, (long)plainInk.height, QuirkProbeHex (accentRGB), QuirkProbeHex (warnRGB),
    QuirkProbeHex (negativeRGB), QuirkProbeHex (troughEnd), QuirkProbeHex (troughInside),
    (long)gaps, (long)ratingInk.width, (long)ratingInk.height, (long)pulseInk.width,
    (long)spinnerInk.width, (long)spinnerInk.height];
  if (levelsOK && ratingOK && pulseOK && spinnerOK)
    {
      [self pass: @"level-and-activity" detail: detail];
    }
  else
    {
      [self fail: @"level-and-activity" detail: detail];
    }
}

/* A determinate bar as libadwaita's: an 8px trough in a 20pt bar (Cocoa's
   height), and the blue filling its height, as many rows as the trough
   beside it. */
- (void) checkProgressFill
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 240, 60) title: @"Probe Progress"];
  NSView *content = [window contentView];
  NSProgressIndicator *bar = AUTORELEASE ([[NSProgressIndicator alloc] initWithFrame: NSMakeRect (10, 20, 220, 20)]);
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3];
  NSInteger y, fillRows = 0, troughRows = 0;
  NSString *detail;

  [bar setIndeterminate: NO];
  [bar setMinValue: 0];
  [bar setMaxValue: 100];
  [bar setDoubleValue: 50];
  [content addSubview: bar];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (content);
  QuirkProbePixelAt (rep, 5, 5, windowRGB);
  /* Columns well inside the fill (x 60) and the empty trough (x 180),
     rows 20 to 40 from the top: the bar's frame. */
  for (y = 20; y < 40; y++)
    {
      NSUInteger fill[3], trough[3];

      QuirkProbePixelAt (rep, 60, y, fill);
      QuirkProbePixelAt (rep, 180, y, trough);
      if ((long)fill[2] > (long)fill[0] + 60)
        {
          fillRows++;
        }
      if (labs ((long)trough[0] - (long)windowRGB[0]) > 6)
        {
          troughRows++;
        }
    }
  [window orderOut: nil];
  detail = [NSString stringWithFormat: @"fill %ld rows, trough %ld rows", (long)fillRows, (long)troughRows];
  if (troughRows >= 7 && troughRows <= 9 && labs (fillRows - troughRows) <= 1)
    {
      [self pass: @"progress-fill" detail: detail];
    }
  else
    {
      [self fail: @"progress-fill" detail: detail];
    }
}

/* A slider's tick marks (libs-gui draws none) are GtkScale's: 1x6pt
   lines 6pt below the trough, one per tick across the knob's travel. */
- (void) checkSliderTickMarks
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 60) title: @"Probe Slider Ticks"];
  NSSlider *slider = AUTORELEASE ([[NSSlider alloc] initWithFrame: NSMakeRect (20, 16, 220, 28)]);
  NSBitmapImageRep *rep;
  NSUInteger fill[3];
  QuirkProbeInk marks;
  NSInteger x, columns = 0;
  BOOL inMark = NO, dimmed = NO;
  NSString *detail;

  [slider setNumberOfTickMarks: 5];
  [slider setDoubleValue: 0.0];
  [[window contentView] addSubview: slider];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (slider);
  QuirkProbePixelAt (rep, 2, 2, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  /* Below the trough (its middle is the slider's), clear of the knob's
     20pt. */
  marks = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (24, 14 + 4, 220 - 24, 10));
  for (x = 24; x < 220; x++)
    {
      QuirkProbeInk column = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (x, 14 + 4, 1, 10));

      if (column.count > 0 && inMark == NO)
        {
          columns++;
        }
      inMark = column.count > 0;
    }
  QuirkProbeInkBackground = 750;
  [self saveWindow: window named: @"slider-ticks"];
  /* Disabled, the marks are fainter. */
  {
    NSUInteger on[3], off[3];
    NSInteger markX = 24 + (220 - 22) / 2;
    NSBitmapImageRep *enabledRep = rep, *disabledRep;
    NSInteger x2;

    /* The middle mark's column (the slider is 220 wide, the knob at 0). */
    for (x2 = 110; x2 < 130; x2++)
      {
        QuirkProbePixelAt (enabledRep, x2, 14 + 10, on);
        if (labs ((long)on[0] - (long)fill[0]) > 20)
          {
            markX = x2;
            break;
          }
      }
    QuirkProbePixelAt (enabledRep, markX, 14 + 10, on);
    [slider setEnabled: NO];
    [window display];
    disabledRep = QuirkProbeRender (slider);
    QuirkProbePixelAt (disabledRep, markX, 14 + 10, off);
    dimmed = labs ((long)off[0] - (long)fill[0]) < labs ((long)on[0] - (long)fill[0]) - 10;
  }
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"%ld marks right of the knob (want 4), %ldpt high, from %ldpt below the top; "
    @"disabled %@", (long)columns, (long)marks.height, (long)marks.minY, dimmed ? @"fainter" : @"not fainter"];
  if (columns == 4 && marks.height >= 5 && marks.height <= 7 && dimmed)
    {
      [self pass: @"slider-tick-marks" detail: detail];
    }
  else
    {
      [self fail: @"slider-tick-marks" detail: detail];
    }
}

/* Split view dividers are GtkPaned's: thick (6pt), a 1pt line at each
   edge and the window between, no dimple; thin, one 1pt line. Both lines
   the separator colour (15%, 50% in high contrast). */
- (void) checkSplitViewDividers
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 140) title: @"Probe Split Views"];
  NSSplitView *thick = AUTORELEASE ([[NSSplitView alloc] initWithFrame: NSMakeRect (10, 75, 300, 60)]);
  NSSplitView *thin = AUTORELEASE ([[NSSplitView alloc] initWithFrame: NSMakeRect (10, 5, 300, 60)]);
  NSSplitView *views[2] = { thick, thin };
  NSUInteger windowRGB[3], first[3], middle[3], last[3], thinLine[3], thinNext[3];
  NSBitmapImageRep *rep;
  NSInteger x0, x1, t0;
  QuirkProbeInk dimple;
  BOOL thickOK, thinOK;
  NSString *detail;
  int i;

  for (i = 0; i < 2; i++)
    {
      [views[i] addSubview: AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 140, 60)])];
      [views[i] addSubview: AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 140, 60)])];
      [views[i] setVertical: YES];
      [[window contentView] addSubview: views[i]];
      [views[i] adjustSubviews];
    }
  [thick setDividerStyle: NSSplitViewDividerStyleThick];
  [thin setDividerStyle: NSSplitViewDividerStyleThin];
  [thick adjustSubviews];
  [thin adjustSubviews];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (thick);
  x0 = (NSInteger)NSMaxX ([[[thick subviews] objectAtIndex: 0] frame]);
  x1 = (NSInteger)NSMinX ([[[thick subviews] objectAtIndex: 1] frame]) - 1;
  QuirkProbePixelAt (rep, 20, 30, windowRGB);
  QuirkProbePixelAt (rep, x0, 30, first);
  QuirkProbePixelAt (rep, (x0 + x1) / 2, 30, middle);
  QuirkProbePixelAt (rep, x1, 30, last);
  QuirkProbeInkBackground = windowRGB[0] + windowRGB[1] + windowRGB[2];
  /* Between the edge lines (in high contrast, 50%, as dark as ink). */
  dimple = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (x0 + 1, 0, x1 - x0 - 1, 60));
  QuirkProbeInkBackground = 750;
  rep = QuirkProbeRender (thin);
  t0 = (NSInteger)NSMaxX ([[[thin subviews] objectAtIndex: 0] frame]);
  QuirkProbePixelAt (rep, t0, 30, thinLine);
  QuirkProbePixelAt (rep, t0 + 2, 30, thinNext);
  [self saveWindow: window named: @"split-views"];
  [window orderOut: nil];

  thickOK = x1 - x0 >= 4 && dimple.count == 0
    && labs ((long)first[0] - (long)windowRGB[0]) >= 8 && labs ((long)last[0] - (long)windowRGB[0]) >= 8
    && labs ((long)middle[0] - (long)windowRGB[0]) <= 2;
  thinOK = labs ((long)thinLine[0] - (long)windowRGB[0]) >= 8
    && labs ((long)thinLine[0] - (long)first[0]) <= 2
    && labs ((long)thinNext[0] - (long)windowRGB[0]) <= 2;
  detail = [NSString stringWithFormat: @"thick divider %ld to %ld: %@ %@ %@ on %@, %lu dark pixel(s); thin %@ then %@",
    (long)x0, (long)x1, QuirkProbeHex (first), QuirkProbeHex (middle), QuirkProbeHex (last), QuirkProbeHex (windowRGB),
    (unsigned long)dimple.count, QuirkProbeHex (thinLine), QuirkProbeHex (thinNext)];
  if (thickOK && thinOK)
    {
      [self pass: @"split-view-dividers" detail: detail];
    }
  else
    {
      [self fail: @"split-view-dividers" detail: detail];
    }
}

/* Bottom tabs are the top tabs' GtkNotebook row below the content, the
   selected tab's underline on the content's side, above its label
   (GNUstep's curved NeXT tabs were left). The frame is GtkNotebook's
   border, the separator colour, visible in every palette (it all but
   vanished in the dark one). */
- (void) checkBottomTabs
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 140) title: @"Probe Bottom Tabs"];
  NSTabView *tabView = AUTORELEASE ([[NSTabView alloc] initWithFrame: NSMakeRect (10, 10, 300, 120)]);
  NSTabViewItem *one = AUTORELEASE ([[NSTabViewItem alloc] initWithIdentifier: @"one"]);
  NSTabViewItem *two = AUTORELEASE ([[NSTabViewItem alloc] initWithIdentifier: @"two"]);
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3], frameRGB[3];
  QuirkProbeInk accent, label;
  NSInteger height;
  BOOL ok;
  NSString *detail;

  [one setLabel: @"General"];
  [two setLabel: @"Advanced"];
  [tabView setTabViewType: NSBottomTabsBezelBorder];
  [tabView addTabViewItem: one];
  [tabView addTabViewItem: two];
  [[window contentView] addSubview: tabView];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (tabView);
  height = [rep pixelsHigh];
  QuirkProbePixelAt (rep, 150, 30, windowRGB);
  QuirkProbePixelAt (rep, 0, 30, frameRGB);
  accent = QuirkProbeMeasure (rep, QuirkProbeIsAccentBlue);
  QuirkProbeInkBackground = windowRGB[0] + windowRGB[1] + windowRGB[2];
  /* The labels, below the underline's rows. */
  label = QuirkProbeMeasureIn (rep, QuirkProbeIsInk,
                               NSMakeRect (2, accent.minY + accent.height, 296, height - 2 - accent.minY - accent.height));
  QuirkProbeInkBackground = 750;
  [self saveWindow: window named: @"bottom-tabs"];
  [window orderOut: nil];

  ok = accent.count > 0 && accent.height <= 4 && accent.minY > height / 2
    && label.count > 0 && label.height >= 8
    && labs ((long)frameRGB[0] - (long)windowRGB[0]) >= 8;
  detail = [NSString stringWithFormat: @"underline %ldx%ld from row %ld of %ld; label from row %ld; frame %@ on %@",
    (long)accent.width, (long)accent.height, (long)accent.minY, (long)height, (long)label.minY,
    QuirkProbeHex (frameRGB), QuirkProbeHex (windowRGB)];
  if (ok)
    {
      [self pass: @"bottom-tabs" detail: detail];
    }
  else
    {
      [self fail: @"bottom-tabs" detail: detail];
    }
}

/* A borderless pop-up button (as a table's pop-up cells are) is a flat
   drop-down: its title and chevron on what is behind it, no button fill.
   It drew a full button. A bordered one keeps its fill. */
- (void) checkBorderlessPopUp
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 100) title: @"Probe Borderless Pop-Up"];
  NSPopUpButton *flat = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 54, 200, 34) pullsDown: NO]);
  NSPopUpButton *bordered = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 10, 200, 34) pullsDown: NO]);
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3], flatRGB[3], borderedRGB[3];
  QuirkProbeInk title, ring;
  BOOL ok;
  NSString *detail;

  [flat addItemWithTitle: @"High"];
  [flat setBordered: NO];
  [bordered addItemWithTitle: @"High"];
  [[window contentView] addSubview: flat];
  [[window contentView] addSubview: bordered];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender ([window contentView]);
  QuirkProbePixelAt (rep, 5, 5, windowRGB);
  /* Inside each button, left of its title. */
  QuirkProbePixelAt (rep, 24, 100 - 71, flatRGB);
  QuirkProbePixelAt (rep, 24, 100 - 27, borderedRGB);
  QuirkProbeInkBackground = windowRGB[0] + windowRGB[1] + windowRGB[2];
  title = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (20, 100 - 88, 200, 34));
  QuirkProbeInkBackground = 750;
  /* Focused after a key press, it shows the ring all the same. */
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: flat];
  QuirkProbeSendApplicationEvent (window, NSKeyDown);
  [window display];
  ring = QuirkProbeMeasure (QuirkProbeRender (flat), QuirkProbeIsAccentBlue);
  QuirkProbeSendApplicationEvent (window, NSLeftMouseDown);
  QuirkProbeSendApplicationEvent (window, NSLeftMouseUp);
  [window orderOut: nil];

  ok = labs ((long)flatRGB[0] - (long)windowRGB[0]) <= 2 && labs ((long)borderedRGB[0] - (long)windowRGB[0]) >= 6
    && title.count > 0 && ring.count > 0;
  detail = [NSString stringWithFormat: @"window %@; inside the borderless one %@, the bordered one %@; borderless title ink %lu px, "
    @"%lu focus ring pixels",
    QuirkProbeHex (windowRGB), QuirkProbeHex (flatRGB), QuirkProbeHex (borderedRGB), (unsigned long)title.count,
    (unsigned long)ring.count];
  if (ok)
    {
      [self pass: @"borderless-popup" detail: detail];
    }
  else
    {
      [self fail: @"borderless-popup" detail: detail];
    }
}

/* An image view's frame (photo, grey bezel, groove) is GtkFrame's
   border: one line in the separator colour, the inside the window's. It
   was NeXT's bevels: dark and light lines, nearly invisible in the dark
   palette. */
- (void) checkImageFrames
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 240, 80) title: @"Probe Image Frames"];
  NSImageFrameStyle styles[3] = { NSImageFramePhoto, NSImageFrameGrayBezel, NSImageFrameGroove };
  NSImageView *views[3];
  NSUInteger windowRGB[3];
  NSMutableString *detail = [NSMutableString string];
  BOOL ok = YES;
  int i;

  for (i = 0; i < 3; i++)
    {
      views[i] = AUTORELEASE ([[NSImageView alloc] initWithFrame: NSMakeRect (10 + 75 * i, 10, 60, 60)]);
      [views[i] setImageFrameStyle: styles[i]];
      [[window contentView] addSubview: views[i]];
    }
  [window orderFront: nil];
  [window display];
  QuirkProbePixelAt (QuirkProbeRender ([window contentView]), 5, 5, windowRGB);
  for (i = 0; i < 3; i++)
    {
      NSBitmapImageRep *rep = QuirkProbeRender (views[i]);
      NSUInteger left[3], right[3], top[3], bottom[3], inside[3];

      QuirkProbePixelAt (rep, 0, 30, left);
      QuirkProbePixelAt (rep, 59, 30, right);
      QuirkProbePixelAt (rep, 30, 0, top);
      QuirkProbePixelAt (rep, 30, 59, bottom);
      QuirkProbePixelAt (rep, 1, 30, inside);
      /* The same line all round, against the window; nothing inside it. */
      if (labs ((long)left[0] - (long)windowRGB[0]) < 8
        || labs ((long)left[0] - (long)right[0]) > 2 || labs ((long)left[0] - (long)top[0]) > 2
        || labs ((long)left[0] - (long)bottom[0]) > 2
        || labs ((long)inside[0] - (long)windowRGB[0]) > 2)
        {
          ok = NO;
        }
      [detail appendFormat: @"%@ left %@ right %@ top %@ bottom %@ inside %@; ",
        i == 0 ? @"photo" : (i == 1 ? @"grey bezel" : @"groove"),
        QuirkProbeHex (left), QuirkProbeHex (right), QuirkProbeHex (top), QuirkProbeHex (bottom), QuirkProbeHex (inside)];
    }
  [self saveWindow: window named: @"image-frames"];
  [window orderOut: nil];
  [detail appendFormat: @"window %@", QuirkProbeHex (windowRGB)];
  if (ok)
    {
      [self pass: @"image-frames" detail: detail];
    }
  else
    {
      [self fail: @"image-frames" detail: detail];
    }
}

/* A text view's ruler is on the window's colour, its marks in a dimmed
   text colour: lighter than the background in the dark palettes, darker in
   the light ones. libs-gui fills it with controlColor and draws its marks
   in black, all but lost in the dark palette. */
- (void) checkRulerMarks
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 420, 120) title: @"Probe Ruler"];
  NSScrollView *scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: [[window contentView] bounds]]);
  NSTextView *textView = AUTORELEASE ([[NSTextView alloc] initWithFrame: NSMakeRect (0, 0, 400, 120)]);
  NSRulerView *ruler;
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3], rulerRGB[3];
  NSColor *text = [[NSColor controlTextColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  BOOL darkPalette = [text redComponent] > 0.5;
  QuirkProbeInk marks;
  BOOL ok;
  NSString *detail;

  [scrollView setHasVerticalScroller: YES];
  [scrollView setDocumentView: textView];
  [scrollView setHasHorizontalRuler: YES];
  [scrollView setRulersVisible: YES];
  [window setContentView: scrollView];
  [window orderFront: nil];
  [window display];
  ruler = [scrollView horizontalRulerView];
  {
    NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];

    windowRGB[0] = (NSUInteger)floor ([windowColor redComponent] * 255.0 + 0.5);
    windowRGB[1] = (NSUInteger)floor ([windowColor greenComponent] * 255.0 + 0.5);
    windowRGB[2] = (NSUInteger)floor ([windowColor blueComponent] * 255.0 + 0.5);
  }
  if (ruler == nil)
    {
      [window orderOut: nil];
      [self fail: @"ruler-marks" detail: @"no ruler"];
      return;
    }
  /* What the window shows, not a bitmap render: the theme recolours the
     marks by reading its own pixels back, which only a screen has. */
  [ruler lockFocus];
  rep = AUTORELEASE ([[NSBitmapImageRep alloc] initWithFocusedViewRect: [ruler bounds]]);
  [ruler unlockFocus];
  QuirkProbePixelAt (rep, [rep pixelsWide] - 30, 2, rulerRGB);
  QuirkProbeInkBackground = windowRGB[0] + windowRGB[1] + windowRGB[2];
  marks = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSZeroRect);
  QuirkProbeInkBackground = 750;
  [self saveWindow: window named: @"ruler"];
  [window orderOut: nil];

  /* The ink runs the text colour's way from the background. */
  ok = labs ((long)rulerRGB[0] - (long)windowRGB[0]) <= 2 && marks.count > 50
    && (darkPalette ? marks.lightest > windowRGB[0] + windowRGB[1] + windowRGB[2] + 150
                    : marks.darkest + 150 < windowRGB[0] + windowRGB[1] + windowRGB[2]);
  detail = [NSString stringWithFormat: @"window %@, ruler %@; %lu mark pixels, r+g+b %lu to %lu",
    QuirkProbeHex (windowRGB), QuirkProbeHex (rulerRGB), (unsigned long)marks.count,
    (unsigned long)marks.darkest, (unsigned long)marks.lightest];
  if (ok)
    {
      [self pass: @"ruler-marks" detail: detail];
    }
  else
    {
      [self fail: @"ruler-marks" detail: detail];
    }
}

/* A pop-up item carrying GNUstep's arrow image (common_Nibble), as items
   archived in a Gorm file do, shows only the theme's chevron: the Page
   Layout panel's empty Custom pop-up drew the nibble beside it. */
- (void) checkPopUpArchivedArrow
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 120) title: @"Probe Pop-Up Arrow"];
  NSPopUpButton *popUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 18, 200, 34) pullsDown: NO]);
  NSPopUpButton *iconPopUp = AUTORELEASE ([[NSPopUpButton alloc] initWithFrame: NSMakeRect (20, 70, 200, 34) pullsDown: NO]);
  NSImage *nibble = [NSImage imageNamed: @"common_Nibble"];
  QuirkProbeInk icon;
  NSBitmapImageRep *rep;
  NSUInteger fill[3];
  QuirkProbeInk ink;
  NSString *detail;

  [popUp addItemWithTitle: @""];
  [[popUp itemAtIndex: 0] setImage: nibble];
  [[window contentView] addSubview: popUp];
  /* An item whose icon is a 3D arrow (not a pull-down's arrow here) keeps
     it. */
  [iconPopUp addItemWithTitle: @""];
  [[iconPopUp itemAtIndex: 0] setImage: [NSImage imageNamed: @"common_3DArrowRight"]];
  [[window contentView] addSubview: iconPopUp];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (popUp);
  QuirkProbePixelAt (rep, 6, [rep pixelsHigh] / 2, fill);
  QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
  /* Everything before the chevron's box. */
  ink = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (4, 4, 200 - 8 - 24 - 6, [rep pixelsHigh] - 8));
  icon = QuirkProbeMeasureIn (QuirkProbeRender (iconPopUp), QuirkProbeIsInk,
                              NSMakeRect (4, 4, 200 - 8 - 24 - 6, [rep pixelsHigh] - 8));
  QuirkProbeInkBackground = 750;
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"nibble image %@; %lu ink pixel(s) before the chevron; a 3D arrow icon %lu",
    nibble != nil ? @"found" : @"missing", (unsigned long)ink.count, (unsigned long)icon.count];
  if (nibble == nil)
    {
      [self skip: @"popup-archived-arrow" detail: detail];
    }
  else if (ink.count == 0 && icon.count > 0)
    {
      [self pass: @"popup-archived-arrow" detail: detail];
    }
  else
    {
      [self fail: @"popup-archived-arrow" detail: detail];
    }
}

/* Below a browser's columns, where its horizontal scroller is, there is
   only the window: the theme's scrollers are overlay indicators (hidden
   when nothing overflows, as here), and GSTheme's grey bezel round the
   scroller is left out. */
/* A browser with column titles doesn't draw again when something else in
   its window does: drawing a title set the title cell's font and colour,
   which marked the browser for display, so it drew on every update. */
- (void) checkBrowserTitleRepaints
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 420, 260) title: @"Probe Browser Repaints"];
  QuirkProbeCountingBrowser *browser
    = AUTORELEASE ([[QuirkProbeCountingBrowser alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
  QuirkProbeBrowserDelegate *delegate = AUTORELEASE ([QuirkProbeBrowserDelegate new]);
  NSTextField *label = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (320, 160, 90, 20)]);
  NSUInteger busy, quiet, i;
  NSString *detail;

  [label setEditable: NO];
  [label setSelectable: NO];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [browser setDelegate: delegate];
  [browser setTitled: YES];
  [browser setMaxVisibleColumns: 2];
  [[window contentView] addSubview: browser];
  [[window contentView] addSubview: label];
  [browser loadColumnZero];
  [window orderFront: nil];
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: QuirkProbeSettleDelay]];
  [window display];
  [window displayIfNeeded];
  browser->draws = 0;
  for (i = 0; i < 10; i++)
    {
      [label setStringValue: [NSString stringWithFormat: @"%lu", (unsigned long)i]];
      [window displayIfNeeded];
    }
  busy = browser->draws;
  browser->draws = 0;
  for (i = 0; i < 5; i++)
    {
      [window displayIfNeeded];
    }
  quiet = browser->draws;
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"titled browser draws: %lu with 10 label updates, %lu with nothing changing "
    @"(want 0 and 0)", (unsigned long)busy, (unsigned long)quiet];
  if (busy == 0 && quiet == 0)
    {
      [self pass: @"browser-title-repaints" detail: detail];
    }
  else
    {
      [self fail: @"browser-title-repaints" detail: detail];
    }
}

- (void) checkBrowserScrollerBezel
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200) title: @"Probe Browser Scroller"];
  NSBrowser *browser = AUTORELEASE ([[NSBrowser alloc] initWithFrame: NSMakeRect (10, 10, 300, 180)]);
  QuirkProbeBrowserDelegate *delegate = AUTORELEASE ([QuirkProbeBrowserDelegate new]);
  NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  NSBitmapImageRep *rep;
  NSInteger top, x, y, marked = 0;
  NSInteger windowSum = (NSInteger)floor ([windowColor redComponent] * 255.0 + 0.5)
    + (NSInteger)floor ([windowColor greenComponent] * 255.0 + 0.5)
    + (NSInteger)floor ([windowColor blueComponent] * 255.0 + 0.5);
  NSString *detail;

  [browser setDelegate: delegate];
  [browser setMaxVisibleColumns: 2];
  [browser setHasHorizontalScroller: YES];
  [[window contentView] addSubview: browser];
  [browser loadColumnZero];
  [window orderFront: nil];
  [window display];
  rep = QuirkProbeRender (browser);
  /* From just below the columns (the browser isn't flipped) down. */
  top = [rep pixelsHigh] - (NSInteger)NSMinY ([browser frameOfColumn: 0]) + 2;
  for (y = top; y < [rep pixelsHigh]; y++)
    {
      for (x = 0; x < [rep pixelsWide]; x++)
        {
          NSUInteger rgb[3];

          QuirkProbePixelAt (rep, x, y, rgb);
          if (labs ((long)(rgb[0] + rgb[1] + rgb[2]) - (long)windowSum) > 12)
            {
              marked++;
            }
        }
    }
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"%ld pixel(s) other than the window's in rows %ld to %ld",
    (long)marked, (long)top, (long)[rep pixelsHigh] - 1];
  if (marked == 0)
    {
      [self pass: @"browser-scroller-bezel" detail: detail];
    }
  else
    {
      [self fail: @"browser-scroller-bezel" detail: detail];
    }
}

/* GNUstep's Open and Save panels' Home, Mount and Unmount buttons show
   GNOME's symbolic icons (user-home, drive-removable-media, media-eject),
   drawn as templates in the text colour; they were NeXT's icons. */
- (void) checkPanelIcons
{
  typedef BOOL (*TemplateFunction)(NSImage *);
  TemplateFunction isTemplate = (TemplateFunction)dlsym (RTLD_DEFAULT, "GnomeThemeImageIsTemplate");
  NSArray *names = [NSArray arrayWithObjects: @"common_Home", @"common_Mount", @"common_Unmount", nil];
  NSEnumerator *enumerator = [names objectEnumerator];
  NSMutableString *detail = [NSMutableString string];
  NSString *name;
  BOOL ok = (isTemplate != NULL);

  while ((name = [enumerator nextObject]) != nil)
    {
      NSImage *image = [NSImage imageNamed: name];
      NSSize size = [image size];
      BOOL symbolic = (image != nil && isTemplate != NULL && isTemplate (image));

      [detail appendFormat: @"%@ %gx%g%@; ", name, size.width, size.height, symbolic ? @" template" : @""];
      ok = ok && symbolic && size.width == 16 && size.height == 16;
    }
  if (ok)
    {
      [self pass: @"panel-icons" detail: detail];
    }
  else
    {
      [self fail: @"panel-icons" detail: detail];
    }
}

/* Trellis's icon="attach" and icon="sidebar-show" find GNOME's
   mail-attachment-symbolic and sidebar-show-symbolic in the theme, and
   copy the named image's representations into a new image at the
   button's size. That unnamed copy is still a template, so it's tinted
   (light on the dark style); before, it drew in the icon's own grey. */
- (void) checkTrellisIconTemplates
{
  typedef BOOL (*TemplateFunction)(NSImage *);
  TemplateFunction isTemplate = (TemplateFunction)dlsym (RTLD_DEFAULT, "GnomeThemeImageIsTemplate");
  NSArray *names = [NSArray arrayWithObjects: @"mail-attachment-symbolic", @"sidebar-show-symbolic", nil];
  NSEnumerator *enumerator = [names objectEnumerator];
  NSMutableString *detail = [NSMutableString string];
  NSString *name;
  BOOL ok = (isTemplate != NULL);

  while ((name = [enumerator nextObject]) != nil)
    {
      NSImage *image = [NSImage imageNamed: name];
      NSImage *copy = [[NSImage alloc] initWithSize: NSMakeSize (14, 14)];
      BOOL named, unnamed;

      [copy addRepresentations: [image representations]];
      named = (image != nil && isTemplate != NULL && isTemplate (image));
      unnamed = (image != nil && isTemplate != NULL && isTemplate (copy));
      [detail appendFormat: @"%@%@%@; ", name, named ? @" template" : @" not a template",
        unnamed ? @", copy template" : @", copy not a template"];
      ok = ok && named && unnamed;
      RELEASE (copy);
    }
  if (ok)
    {
      [self pass: @"trellis-icon-templates" detail: detail];
    }
  else
    {
      [self fail: @"trellis-icon-templates" detail: detail];
    }
}

/* An icon-only button is libadwaita's .image-button: a 16pt symbolic
   icon in a 34pt square, bordered or flat (a format bar's toggles). */
- (void) checkImageButtonSize
{
  NSImage *image = [NSImage imageNamed: @"format-text-bold-symbolic"];
  NSButton *bordered = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (0, 0, 10, 10)]);
  NSButton *flat = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (0, 0, 10, 10)]);
  NSSize a, b;

  [bordered setBezelStyle: NSRoundedBezelStyle];
  [bordered setImage: image];
  [bordered setImagePosition: NSImageOnly];
  [flat setBordered: NO];
  [flat setImage: image];
  [flat setImagePosition: NSImageOnly];
  a = [[bordered cell] cellSize];
  b = [[flat cell] cellSize];
  if (image != nil && a.width == 34 && a.height == 34 && b.width == 34 && b.height == 34)
    {
      [self pass: @"image-button-size" detail: @"bordered and flat 34x34"];
    }
  else
    {
      [self fail: @"image-button-size" detail: [NSString stringWithFormat: @"image %@; bordered %gx%g, flat %gx%g",
        image != nil ? @"found" : @"missing", a.width, a.height, b.width, b.height]];
    }
}

/* The About panel's icon, drawn, measured with `test`: the panel shown
   with `options`, then closed. */
static QuirkProbeInk
QuirkProbeAboutIconInk (NSDictionary *options, QuirkProbePixelTest test)
{
  QuirkProbeInk ink = { 0 };
  NSEnumerator *enumerator;
  NSWindow *window, *panel = nil;
  NSView *view;

  [NSApp orderFrontStandardAboutPanelWithOptions: options];
  enumerator = [[NSApp windows] objectEnumerator];
  while ((window = [enumerator nextObject]) != nil)
    {
      if ([window isVisible] && [window isKindOfClass: [NSPanel class]]
        && fabs (NSWidth ([[window contentView] frame]) - 350.0) < 0.5)
        {
          panel = window;
        }
    }
  enumerator = [[[panel contentView] subviews] objectEnumerator];
  while ((view = [enumerator nextObject]) != nil)
    {
      if ([view isKindOfClass: [NSImageView class]])
        {
          [panel display];
          ink = QuirkProbeMeasure (QuirkProbeRender (view), test);
        }
    }
  [panel orderOut: nil];
  return ink;
}

/* The standard About panel is the first page of AdwAboutWindow: 350pt
   wide, the icon at 128pt, the name in title-1 (bold, about 181% of the
   interface font), the version in a pill. GNUstep's had NeXT's layout.
   A description too long for one line wraps (the label was once one line
   tall, and cut it off), and the panel sits on whole points (at half a
   point, X11 drew nothing in it). A 32px bitmap icon is drawn at 32pt in
   the middle of its 128pt slot, not scaled up and jagged; an icon like an
   app's default one, 48pt with a 48px and a 192px bitmap, is drawn from
   the 192px one at 128pt (the 48px one was drawn, scaled up); the last
   line names the current theme, as GSInfoPanel's does. */
- (void) checkAboutPanel
{
  NSBitmapImageRep *bitmap = AUTORELEASE ([[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL
    pixelsWide: 32 pixelsHigh: 32 bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
    colorSpaceName: NSCalibratedRGBColorSpace bytesPerRow: 0 bitsPerPixel: 0]);
  NSImage *smallIcon = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (32, 32)]);
  NSString *themeLine = [NSString stringWithFormat: @"Current theme: %@", [[GSTheme theme] name]];
  NSImageView *iconView = nil;
  QuirkProbeInk iconInk = { 0 }, largeInk, smallInk;
  BOOL themeShown = NO;
  unsigned char *pixels = [bitmap bitmapData];
  NSInteger i;

  NSString *description = @"A description long enough to need three lines or so in the About panel, "
    @"as an application's own description often is";
  NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
    @"Probe About", @"ApplicationName", @"0.1.0", @"ApplicationRelease",
    [NSArray arrayWithObject: @"QuirkProbe"], @"Authors", description, @"ApplicationDescription",
    smallIcon, @"ApplicationIcon", nil];
  CGFloat descriptionHeight = 0.0, lineHeight;
  NSPoint origin = NSZeroPoint;
  NSEnumerator *enumerator;
  NSWindow *window, *panel = nil;
  NSView *view;
  BOOL icon = NO, pill = NO;
  CGFloat nameSize = 0.0;
  NSString *detail;

  /* An opaque red square, unlike any palette's colours. */
  for (i = 0; i < 32 * 32 * 4; i++)
    {
      pixels[i] = (i % 4 == 0 || i % 4 == 3) ? 255 : 0;
    }
  [smallIcon addRepresentation: bitmap];
  [NSApp orderFrontStandardAboutPanelWithOptions: options];
  enumerator = [[NSApp windows] objectEnumerator];
  while ((window = [enumerator nextObject]) != nil)
    {
      if ([window isVisible] && [window isKindOfClass: [NSPanel class]]
        && fabs (NSWidth ([[window contentView] frame]) - 350.0) < 0.5)
        {
          panel = window;
        }
    }
  enumerator = [[[panel contentView] subviews] objectEnumerator];
  while ((view = [enumerator nextObject]) != nil)
    {
      if ([view isKindOfClass: [NSImageView class]] && NSEqualSizes ([view frame].size, NSMakeSize (128, 128)))
        {
          icon = YES;
          iconView = (NSImageView *)view;
        }
      if ([view isKindOfClass: [NSTextField class]] && [[(NSTextField *)view stringValue] isEqualToString: themeLine])
        {
          themeShown = YES;
        }
      if ([NSStringFromClass ([view class]) isEqualToString: @"GnomeThemeAboutPill"])
        {
          pill = YES;
        }
      if ([view isKindOfClass: [NSTextField class]]
        && [[(NSTextField *)view stringValue] isEqualToString: @"Probe About"])
        {
          nameSize = [[(NSTextField *)view font] pointSize];
        }
      if ([view isKindOfClass: [NSTextField class]]
        && [[(NSTextField *)view stringValue] isEqualToString: description])
        {
          descriptionHeight = NSHeight ([view frame]);
        }
    }
  if (iconView != nil)
    {
      [panel display];
      iconInk = QuirkProbeMeasure (QuirkProbeRender (iconView), QuirkProbeIsProbeRed);
    }
  origin = [panel frame].origin;
  [panel orderOut: nil];
  {
    NSImage *defaultLike = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (48, 48)]);
    NSBitmapImageRep *small = QuirkProbeSquareBitmap (48, 255, 0);
    NSBitmapImageRep *large = QuirkProbeSquareBitmap (192, 0, 255);

    [small setSize: NSMakeSize (48, 48)];
    [large setSize: NSMakeSize (48, 48)];
    [defaultLike addRepresentation: small];
    [defaultLike addRepresentation: large];
    largeInk = QuirkProbeAboutIconInk ([NSDictionary dictionaryWithObjectsAndKeys: @"Probe About",
      @"ApplicationName", defaultLike, @"ApplicationIcon", nil], QuirkProbeIsProbeGreen);
    smallInk = QuirkProbeAboutIconInk ([NSDictionary dictionaryWithObjectsAndKeys: @"Probe About",
      @"ApplicationName", defaultLike, @"ApplicationIcon", nil], QuirkProbeIsProbeRed);
  }
  lineHeight = [[NSFont systemFontOfSize: 0] defaultLineHeightForFont];

  detail = [NSString stringWithFormat: @"panel %@ at %@; icon %@, name at %gpt (interface %gpt), "
    @"version pill %@, long description %gpt tall (line %gpt); a 32px icon drawn %ldx%ld at %ld,%ld "
    @"(want 32x32 at 48,48); a 48pt icon with 48px and 192px bitmaps: the 192px one drawn %ldx%ld, "
    @"the 48px one %lu pixels (want 128x128 and none); \"%@\" %@",
    panel != nil ? @"350pt wide" : @"not found", NSStringFromPoint (origin), icon ? @"128pt" : @"missing",
    nameSize, [[NSFont systemFontOfSize: 0] pointSize], pill ? @"shown" : @"missing",
    descriptionHeight, lineHeight, (long)iconInk.width, (long)iconInk.height, (long)iconInk.minX,
    (long)iconInk.minY, (long)largeInk.width, (long)largeInk.height, (unsigned long)smallInk.count,
    themeLine, themeShown ? @"shown" : @"missing"];
  if (panel != nil && icon && pill && nameSize >= 1.7 * [[NSFont systemFontOfSize: 0] pointSize]
    && descriptionHeight >= 2.5 * lineHeight
    && origin.x == floor (origin.x) && origin.y == floor (origin.y)
    && iconInk.width == 32 && iconInk.height == 32 && iconInk.minX == 48 && iconInk.minY == 48 && themeShown
    && largeInk.width == 128 && largeInk.height == 128 && smallInk.count == 0)
    {
      [self pass: @"about-panel" detail: detail];
    }
  else
    {
      [self fail: @"about-panel" detail: detail];
    }
}

/* A hovered row of a menu (a pop-up button's too) is libadwaita's: the
   foreground at 10% over the menu, with the row's text in the text colour.
   It was the accent with white text, and in a pop-up button's menu, whose
   window isn't key, the pale inactive selection with white text (#67). */
- (void) checkMenuHoverTextColor
{
  typedef NSColor *(*LookupFunction)(GSTheme *, NSString *, NSColor *);
  LookupFunction lookup = (LookupFunction)dlsym (RTLD_DEFAULT, "GnomeThemeColor");
  NSMenu *menu = AUTORELEASE ([[NSMenu alloc] initWithTitle: @"Probe"]);
  NSMenuView *menuView;
  NSWindow *window;
  NSBitmapImageRep *rep;
  NSRect rows[2], bounds;
  NSUInteger hovered[3], plain[3];
  NSColor *foreground, *text;
  long want[3], textSum, fillSum;
  QuirkProbeInk ink;
  NSString *detail;
  BOOL fillOK, textOK;
  int i;

  if (lookup == NULL)
    {
      [self skip: @"menu-hover-text-colour" detail: @"GnomeThemeColor() not found in the loaded theme"];
      return;
    }
  foreground = [lookup ([GSTheme theme], @"GnomeThemeForegroundColor", [NSColor controlTextColor])
                 colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  text = [lookup ([GSTheme theme], @"controlTextColor", [NSColor controlTextColor])
           colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  [[menu addItemWithTitle: @"Heading 1" action: @selector(description) keyEquivalent: @""] setTarget: self];
  [[menu addItemWithTitle: @"Heading 2" action: @selector(description) keyEquivalent: @""] setTarget: self];
  menuView = AUTORELEASE ([[NSMenuView alloc] initWithFrame: NSMakeRect (0, 0, 200, 100)]);
  [menuView setMenu: menu];
  [menuView sizeToFit];
  window = [self windowWithFrame: NSMakeRect (40, 200, NSWidth ([menuView frame]) + 40, NSHeight ([menuView frame]) + 40)
                           title: @"QuirkProbe Menu Hover"];
  [menuView setFrameOrigin: NSMakePoint (20, 20)];
  [[window contentView] addSubview: menuView];
  [window orderFront: nil];
  [menuView setHighlightedItemIndex: 0];
  [window display];
  rep = QuirkProbeRender (menuView);
  bounds = [menuView bounds];
  for (i = 0; i < 2; i++)
    {
      rows[i] = [menuView rectOfItemAtIndex: i];
      if ([menuView isFlipped] == NO)
        {
          rows[i].origin.y = NSHeight (bounds) - NSMaxY (rows[i]);
        }
    }
  /* Clear of the title and of the rounded ends. */
  QuirkProbePixelAt (rep, (NSInteger)NSMaxX (rows[0]) - 16, (NSInteger)NSMidY (rows[0]), hovered);
  QuirkProbePixelAt (rep, (NSInteger)NSMaxX (rows[1]) - 16, (NSInteger)NSMidY (rows[1]), plain);
  QuirkProbeInkBackground = hovered[0] + hovered[1] + hovered[2];
  ink = QuirkProbeMeasureIn (rep, QuirkProbeIsInk,
                             NSMakeRect (NSMinX (rows[0]) + 8, NSMinY (rows[0]) + 4,
                                         NSWidth (rows[0]) / 2, NSHeight (rows[0]) - 8));
  QuirkProbeInkBackground = 750;
  [self saveWindow: window named: @"menu-hover"];
  [menuView setHighlightedItemIndex: -1];
  [window orderOut: nil];

  want[0] = lround (plain[0] * 0.9 + [foreground redComponent] * 255 * 0.1);
  want[1] = lround (plain[1] * 0.9 + [foreground greenComponent] * 255 * 0.1);
  want[2] = lround (plain[2] * 0.9 + [foreground blueComponent] * 255 * 0.1);
  fillOK = YES;
  for (i = 0; i < 3; i++)
    {
      if (labs ((long)hovered[i] - want[i]) > 3)
        {
          fillOK = NO;
        }
    }
  /* The title's ink lies on the text colour's side of the fill: dark in the
     light palette, light in the dark one (white text failed the light). */
  textSum = lround (([text redComponent] + [text greenComponent] + [text blueComponent]) * 255);
  fillSum = (long)(hovered[0] + hovered[1] + hovered[2]);
  textOK = ink.count > 0
    && ((textSum < fillSum) ? ((long)ink.darkest < fillSum - 300) : ((long)ink.lightest > fillSum + 300));
  detail = [NSString stringWithFormat: @"hovered row %@ (want #%02lx%02lx%02lx, 10%% foreground over %@); "
    @"title ink r+g+b %lu to %lu on %ld, text colour %ld",
    QuirkProbeHex (hovered), want[0], want[1], want[2], QuirkProbeHex (plain),
    (unsigned long)ink.darkest, (unsigned long)ink.lightest, fillSum, textSum];
  if (fillOK && textOK)
    {
      [self pass: @"menu-hover-text-colour" detail: detail];
    }
  else
    {
      [self fail: @"menu-hover-text-colour" detail: detail];
    }
}

/* An empty search field (and text field) shows its placeholder while it
   has focus, as GTK's entries do, and hides it once there is text (#67).
   GNUstep's cell drew it only when not editing. */
- (void) checkSearchPlaceholderFocused
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 120) title: @"Probe Placeholder"];
  NSSearchField *search = AUTORELEASE ([[NSSearchField alloc] initWithFrame: NSMakeRect (20, 66, 220, 34)]);
  NSTextField *field = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (20, 20, 220, 34)]);
  NSArray *fields = [NSArray arrayWithObjects: search, field, nil];
  NSMutableString *detail = [NSMutableString string];
  NSWindow *previousKey = [NSApp keyWindow];
  BOOL ok = YES;
  NSUInteger i;

  [[search cell] setPlaceholderString: @"Search Fonts"];
  [[field cell] setPlaceholderString: @"Family Name"];
  [[window contentView] addSubview: search];
  [[window contentView] addSubview: field];
  [window makeKeyAndOrderFront: nil];
  for (i = 0; i < [fields count]; i++)
    {
      NSTextField *control = [fields objectAtIndex: i];
      NSBitmapImageRep *rep;
      NSUInteger fill[3];
      QuirkProbeInk empty, typed;
      NSRect area;

      [window makeFirstResponder: control];
      [window display];
      rep = QuirkProbeRender (control);
      /* Inside the entry, after the search icon, clear of its rounded ends. */
      area = NSMakeRect (i == 0 ? 30 : 8, 8, [rep pixelsWide] - (i == 0 ? 60 : 16), [rep pixelsHigh] - 16);
      QuirkProbePixelAt (rep, [rep pixelsWide] - 40, 6, fill);
      QuirkProbeInkBackground = fill[0] + fill[1] + fill[2];
      empty = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, area);
      [(NSTextView *)[control currentEditor] insertText: @"l"];
      [window display];
      typed = QuirkProbeMeasureIn (QuirkProbeRender (control), QuirkProbeIsInk, area);
      QuirkProbeInkBackground = 750;
      [detail appendFormat: @"%s%@ focused and empty: ink %ldpt wide, editing %@; with \"l\" typed: %ldpt",
        i ? "; " : "", i == 0 ? @"search field" : @"text field", (long)empty.width,
        [control currentEditor] != nil ? @"yes" : @"no", (long)typed.width];
      if (empty.width < 40 || typed.width > 12 || typed.count == 0)
        {
          ok = NO;
        }
    }
  [(NSTextView *)[field currentEditor] setString: @""];
  [search setStringValue: @""];
  [field setNeedsDisplay: YES];
  [window display];
  [self saveWindow: window named: @"search-placeholder"];
  [window makeFirstResponder: nil];
  [window orderOut: nil];
  [previousKey makeKeyWindow];

  if (ok)
    {
      [self pass: @"search-placeholder-focused" detail: detail];
    }
  else
    {
      [self fail: @"search-placeholder-focused" detail: detail];
    }
}

/* Presses Tab in `window`, through NSApp as a real key arrives. */
static void
QuirkProbePressTab (NSWindow *window)
{
  NSString *tab = @"\t";
  NSEventType types[2] = { NSKeyDown, NSKeyUp };
  NSUInteger i;

  for (i = 0; i < 2; i++)
    {
      [NSApp sendEvent: [NSEvent keyEventWithType: types[i]
                                         location: NSZeroPoint
                                    modifierFlags: 0
                                        timestamp: 0
                                     windowNumber: [window windowNumber]
                                          context: nil
                                       characters: tab
                      charactersIgnoringModifiers: tab
                                        isARepeat: NO
                                          keyCode: 23]];
    }
}

/* The focus ring over a light or a dark window: clearly bluer than it is
   red, whatever its brightness. Greys never are. */
static BOOL
QuirkProbeIsRingTint (NSUInteger red, NSUInteger green, NSUInteger blue)
{
  return blue > 100 && blue > red + 40;
}

/* Focus-ring pixels around `control`, as the window shows them: read from
   its backing, not drawn again, so a ring left behind counts. The ring is
   drawn outside the control's frame. */
static NSUInteger
QuirkProbeShownRingPixels (NSView *content, NSView *control)
{
  NSBitmapImageRep *rep;
  NSRect bounds = [content bounds];
  NSRect area = NSInsetRect ([control frame], -5.0, -5.0);
  CGFloat scale;

  [content lockFocus];
  rep = AUTORELEASE ([[NSBitmapImageRep alloc] initWithFocusedViewRect: bounds]);
  [content unlockFocus];
  scale = [rep pixelsWide] / NSWidth (bounds);
  area = NSMakeRect (NSMinX (area) * scale, (NSHeight (bounds) - NSMaxY (area)) * scale,
                     NSWidth (area) * scale, NSHeight (area) * scale);
  return QuirkProbeMeasureIn (rep, QuirkProbeIsRingTint, area).count;
}

/* A focused search field or combo box doesn't draw again when something
   else in its window does: drawing it used to mark it for display, so a
   label updating 10 times a second repainted it 10 times a second too.
   The ring still moves: it clears from the field that had the focus and
   shows on the new one, by Tab or by click, with only what's marked drawn.
   With another window key the field keeps its ring, as before. */
- (void) checkFocusedEntryRepaints
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 400, 230) title: @"Probe Focus Repaints"];
  NSWindow *other = [self windowWithFrame: NSMakeRect (520, 60, 200, 80) title: @"Probe Focus Other"];
  NSView *content = [window contentView];
  QuirkProbeCountingSearchField *search
    = AUTORELEASE ([[QuirkProbeCountingSearchField alloc] initWithFrame: NSMakeRect (20, 116, 260, 34)]);
  QuirkProbeCountingComboBox *combo
    = AUTORELEASE ([[QuirkProbeCountingComboBox alloc] initWithFrame: NSMakeRect (20, 66, 260, 34)]);
  NSTextField *field = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (20, 16, 260, 34)]);
  NSTextField *label = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (300, 125, 80, 20)]);
  NSMutableString *detail = [NSMutableString string];
  NSWindow *previousKey = [NSApp keyWindow];
  NSUInteger searchIdle, comboIdle, backgroundIdle, i;
  BOOL otherKey;
  NSUInteger r1, r2, r3, r4, r5, r6, r7, r8;
  BOOL editing = YES;
  BOOL ok;

  [label setEditable: NO];
  [label setSelectable: NO];
  [label setBezeled: NO];
  [label setDrawsBackground: NO];
  [combo addItemWithObjectValue: @"Cantarell"];
  [content addSubview: search];
  [content addSubview: combo];
  [content addSubview: field];
  [content addSubview: label];
  [window makeKeyAndOrderFront: nil];
  /* After ordering front, which works the loop out again. */
  [search setNextKeyView: combo];
  [combo setNextKeyView: field];
  [field setNextKeyView: search];
  [window makeFirstResponder: search];
  /* Let the window map and settle first: a late expose redraws what it
     uncovers, which is no repaint of the theme's. */
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: QuirkProbeSettleDelay]];
  [window display];
  [window displayIfNeeded];

  /* Idle: a label elsewhere changes, and only what's marked draws. */
  search->draws = 0;
  for (i = 0; i < 10; i++)
    {
      [label setStringValue: [NSString stringWithFormat: @"%lu", (unsigned long)i]];
      [window displayIfNeeded];
    }
  searchIdle = search->draws;
  r1 = QuirkProbeShownRingPixels (content, search);

  /* Tab to the combo box: the search field's ring clears. */
  QuirkProbePressTab (window);
  [window displayIfNeeded];
  editing = editing && [combo currentEditor] != nil;
  r2 = QuirkProbeShownRingPixels (content, search);
  r3 = QuirkProbeShownRingPixels (content, combo);
  combo->draws = 0;
  for (i = 0; i < 10; i++)
    {
      [label setStringValue: [NSString stringWithFormat: @"c%lu", (unsigned long)i]];
      [window displayIfNeeded];
    }
  comboIdle = combo->draws;

  /* Click into the text field (as its -mouseDown: does): the combo box's
     ring clears. */
  [window makeFirstResponder: field];
  [window displayIfNeeded];
  editing = editing && [field currentEditor] != nil;
  r4 = QuirkProbeShownRingPixels (content, combo);
  r5 = QuirkProbeShownRingPixels (content, field);

  /* Tab round to the search field again. */
  QuirkProbePressTab (window);
  [window displayIfNeeded];
  editing = editing && [search currentEditor] != nil;
  r6 = QuirkProbeShownRingPixels (content, field);
  r7 = QuirkProbeShownRingPixels (content, search);

  /* Another window becomes key. An entry keeps its ring then, as it did
     before; nothing starts drawing again and again either. */
  [other makeKeyAndOrderFront: nil];
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.2]];
  otherKey = [other isKeyWindow];
  [window displayIfNeeded];
  search->draws = 0;
  for (i = 0; i < 10; i++)
    {
      [label setStringValue: [NSString stringWithFormat: @"b%lu", (unsigned long)i]];
      [window displayIfNeeded];
    }
  backgroundIdle = search->draws;
  r8 = QuirkProbeShownRingPixels (content, search);

  [self saveWindow: window named: @"focused-entry-repaints"];
  [window makeFirstResponder: nil];
  [other orderOut: nil];
  [window orderOut: nil];
  [previousKey makeKeyWindow];

  [detail appendFormat: @"draws with 10 label updates: focused search field %lu, focused combo box %lu "
    @"(want 0); ring pixels shown: search %lu, Tab to combo: search %lu combo %lu, click into text field: "
    @"combo %lu field %lu, Tab to search: field %lu search %lu; other window key (%@): search ring %lu, "
    @"draws with 10 label updates %lu; editing %@",
    (unsigned long)searchIdle, (unsigned long)comboIdle, (unsigned long)r1, (unsigned long)r2,
    (unsigned long)r3, (unsigned long)r4, (unsigned long)r5, (unsigned long)r6, (unsigned long)r7,
    otherKey ? @"yes" : @"no", (unsigned long)r8, (unsigned long)backgroundIdle, editing ? @"yes" : @"no"];
  ok = searchIdle == 0 && comboIdle == 0 && editing
    && r1 > 20 && r2 == 0 && r3 > 20 && r4 == 0 && r5 > 20 && r6 == 0 && r7 > 20
    && otherKey && r8 > 20 && backgroundIdle == 0;
  if (ok)
    {
      [self pass: @"focused-entry-repaints" detail: detail];
    }
  else
    {
      [self fail: @"focused-entry-repaints" detail: detail];
    }
}

/* A delegate reading -stringValue in controlTextDidChange: gets the text
   with the key just typed, as filters-while-typing need; under the theme
   it got the text from before it (#73). */
- (void) checkStringValueWhileTyping
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 166) title: @"Probe Typing"];
  NSSearchField *search = AUTORELEASE ([[NSSearchField alloc] initWithFrame: NSMakeRect (20, 112, 220, 34)]);
  NSTextField *field = AUTORELEASE ([[NSTextField alloc] initWithFrame: NSMakeRect (20, 66, 220, 34)]);
  NSComboBox *combo = AUTORELEASE ([[NSComboBox alloc] initWithFrame: NSMakeRect (20, 20, 220, 34)]);
  NSArray *fields = [NSArray arrayWithObjects: search, field, combo, nil];
  NSArray *names = [NSArray arrayWithObjects: @"search field", @"text field", @"combo box", nil];
  QuirkProbeTextChangeDelegate *delegate = AUTORELEASE ([[QuirkProbeTextChangeDelegate alloc] init]);
  NSMutableString *detail = [NSMutableString string];
  NSWindow *previousKey = [NSApp keyWindow];
  BOOL ok = YES;
  NSUInteger i;

  delegate->seen = [NSMutableArray array];
  [[window contentView] addSubview: search];
  [[window contentView] addSubview: field];
  [combo addItemWithObjectValue: @"Cantarell"];
  [[window contentView] addSubview: combo];
  [window makeKeyAndOrderFront: nil];
  [window display];
  for (i = 0; i < [fields count]; i++)
    {
      NSTextField *control = [fields objectAtIndex: i];
      NSTextView *editor;

      [delegate->seen removeAllObjects];
      [control setDelegate: (id)delegate];
      [window makeFirstResponder: control];
      [window display];
      editor = (NSTextView *)[control currentEditor];
      [editor insertText: @"d"];
      [window display];
      [editor insertText: @"e"];
      [editor insertText: @"j"];
      [detail appendFormat: @"%s%@ typed \"dej\": delegate saw (%@), %@",
        i ? "; " : "", [names objectAtIndex: i],
        [delegate->seen componentsJoinedByString: @", "], delegate->cellState];
      if ([delegate->seen count] != 3
        || [[delegate->seen lastObject] isEqualToString: @"dej"] == NO
        || [[delegate->seen objectAtIndex: 0] isEqualToString: @"d"] == NO)
        {
          ok = NO;
        }
      [control setDelegate: nil];
    }
  [window makeFirstResponder: nil];
  [window orderOut: nil];
  [previousKey makeKeyWindow];
  DESTROY (delegate->cellState);

  if (ok)
    {
      [self pass: @"string-value-while-typing" detail: detail];
    }
  else
    {
      [self fail: @"string-value-while-typing" detail: detail];
    }
}

/* An auto-hiding scroll view whose content is near its size: libs-gui's
   -tile has the clip view reflect, and auto-hiding tiles again, which
   re-entered the theme's -tile override until the stack ran out where
   libs-gui and the overlay layout disagreed on whether a scroller was
   needed (Markdown Viewer's split view at launch). Sizes sweep both
   boundaries; the check passes by finishing, with the scrollers settled. */
- (void) checkAutohideTileSettles
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 360, 300) title: @"Probe Autohide"];
  NSScrollView *scrollView = AUTORELEASE ([[QuirkProbeTileCountingScrollView alloc] initWithFrame: NSMakeRect (10, 10, 240, 200)]);
  NSTextView *text = AUTORELEASE ([[NSTextView alloc] initWithFrame: NSMakeRect (0, 0, 240, 200)]);
  NSMutableString *words = [NSMutableString string];
  NSUInteger frames = 0;
  CGFloat w, h;
  NSString *detail;
  int i;

  for (i = 0; i < 60; i++)
    {
      [words appendString: @"lorem ipsum dolor "];
    }
  [text setString: words];
  [text setHorizontallyResizable: NO];
  [text setVerticallyResizable: YES];
  [text setAutoresizingMask: NSViewWidthSizable];
  [[text textContainer] setWidthTracksTextView: YES];
  [text setMaxSize: NSMakeSize (FLT_MAX, FLT_MAX)];
  QuirkProbeTileMaxDepth = 0;
  [scrollView setHasVerticalScroller: YES];
  [scrollView setAutohidesScrollers: YES];
  [scrollView setDocumentView: text];
  [[window contentView] addSubview: scrollView];
  [window orderFront: nil];
  /* Widths where the text wraps to one more line once a scroller's width
     is taken off, and heights round the text's. */
  for (w = 140; w <= 320; w += 1)
    {
      [scrollView setFrame: NSMakeRect (10, 10, w, 200)];
      for (h = NSHeight ([text frame]) - 20; h <= NSHeight ([text frame]) + 20; h += 1)
        {
          [scrollView setFrame: NSMakeRect (10, 10, w, h)];
          frames++;
        }
    }
  /* Both scrollers, content within a scroller's footprint of the clip
     view each way: libs-gui master's auto-hiding adds a shown scroller's
     footprint back onto the clip view, which overlay scrollers leave
     full size, so the content fits once a scroller shows and doesn't once
     it hides. */
  {
    NSScrollView *both = AUTORELEASE ([[QuirkProbeTileCountingScrollView alloc] initWithFrame: NSMakeRect (10, 10, 200, 150)]);
    NSView *document = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 200, 150)]);
    CGFloat dw, dh;

    [both setHasVerticalScroller: YES];
    [both setHasHorizontalScroller: YES];
    [both setAutohidesScrollers: YES];
    [both setDocumentView: document];
    [[window contentView] addSubview: both];
    for (dw = -2; dw <= 20; dw += 1)
      {
        for (dh = -2; dh <= 20; dh += 1)
          {
            [document setFrameSize: NSMakeSize (200 + dw, 150 + dh)];
            [both setFrame: NSMakeRect (10, 10, 199, 150)];
            [both setFrame: NSMakeRect (10, 10, 200, 150)];
            frames += 2;
          }
      }
  }
  [window display];
  detail = [NSString stringWithFormat: @"%lu frames of auto-hiding scroll views round their content's size; "
                     @"-tile nested %lu deep (want 2 at most: the theme's layout runs libs-gui's again itself)",
                     (unsigned long)frames, (unsigned long)QuirkProbeTileMaxDepth];
  [window orderOut: nil];
  if (QuirkProbeTileMaxDepth <= 2)
    {
      [self pass: @"autohide-tile-settles" detail: detail];
    }
  else
    {
      [self fail: @"autohide-tile-settles" detail: detail];
    }
}

- (void) checkPaletteLookup
{
  typedef NSColor *(*LookupFunction)(GSTheme *, NSString *, NSColor *);
  LookupFunction lookup = (LookupFunction)dlsym (RTLD_DEFAULT, "GnomeThemeColor");
  GSTheme *theme = [GSTheme theme];
  NSColor *fallback = [NSColor colorWithCalibratedRed: 1.0 green: 0.0 blue: 0.0 alpha: 1.0];
  NSString *keys[2] = { @"sliderKnobColor", @"highlightedTableRowBackgroundColor" };
  NSMutableString *detail = [NSMutableString string];
  BOOL ok = YES;
  int i;

  if (lookup == NULL)
    {
      [self skip: @"palette-lookup" detail: @"GnomeThemeColor() not found in the loaded theme"];
      return;
    }
  for (i = 0; i < 2; i++)
    {
      NSColor *palette = [[theme colors] colorWithKey: keys[i]];
      NSColor *found = lookup (theme, keys[i], fallback);

      if (palette == nil || found != palette)
        {
          ok = NO;
        }
      [detail appendFormat: @"%s%@ %@", i ? "; " : "", keys[i],
        found == fallback ? @"came back as the fallback" : (found == palette ? @"from the palette" : @"from elsewhere")];
    }
  if (ok)
    {
      [self pass: @"palette-lookup" detail: detail];
    }
  else
    {
      [self fail: @"palette-lookup" detail: detail];
    }
}

/* A selected row in a focused table is libadwaita's (measured from its
   GtkColumnView, Reference/AdwaitaDemo's data page): the accent at 25%
   over the view colour, #cce0f8 in light and #233751 in dark, the same in
   high contrast; the row's text stays the text colour. It used to be
   alternateSelectedControlColor (#99c1f1, #4f7cb8) with white text, as
   the palette's selection keys were never read. */
- (void) checkTableSelection
{
  NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  BOOL dark = [windowColor redComponent] < 0.5;
  NSUInteger want[3] = { 0xcc, 0xe0, 0xf8 };
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 240, 160) title: @"Probe Table Selection"];
  NSScrollView *scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (20, 20, 200, 120)]);
  NSTableView *table = AUTORELEASE ([[NSTableView alloc] initWithFrame: NSMakeRect (0, 0, 200, 120)]);
  NSTableColumn *column = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier: @"c"]);
  NSBitmapImageRep *rep;
  NSRect rowRect;
  NSUInteger selected[3], plain[3];
  NSWindow *previousKey;
  NSString *detail;
  BOOL ok;

  if (dark)
    {
      want[0] = 0x23; want[1] = 0x37; want[2] = 0x51;
    }
  [column setWidth: 180];
  [table addTableColumn: column];
  [table setHeaderView: nil];
  [table setDataSource: (id)self];
  [scrollView setDocumentView: table];
  [scrollView setHasVerticalScroller: NO];
  [scrollView setBorderType: NSNoBorder];
  [[window contentView] addSubview: scrollView];
  [table reloadData];
  [table selectRowIndexes: [NSIndexSet indexSetWithIndex: 1] byExtendingSelection: NO];
  /* Key for the measurement only: later checks draw in windows that expect
     to stay key. */
  previousKey = [NSApp keyWindow];
  [window makeKeyAndOrderFront: nil];
  [window makeFirstResponder: table];
  [window display];
  rep = QuirkProbeRender (table);
  /* Near the right end of the selected row, clear of its text, and the
     same in the row after it. */
  rowRect = [table rectOfRow: 1];
  QuirkProbePixelAt (rep, (NSInteger)NSMaxX (rowRect) - 8, (NSInteger)NSMidY (rowRect), selected);
  rowRect = [table rectOfRow: 2];
  QuirkProbePixelAt (rep, (NSInteger)NSMaxX (rowRect) - 8, (NSInteger)NSMidY (rowRect), plain);
  [window orderOut: nil];
  [previousKey makeKeyWindow];

  ok = labs ((long)selected[0] - (long)want[0]) <= 2 && labs ((long)selected[1] - (long)want[1]) <= 2
    && labs ((long)selected[2] - (long)want[2]) <= 2;
  detail = [NSString stringWithFormat: @"%@: selected row %@ (want #%02lx%02lx%02lx), next row %@",
    dark ? @"dark" : @"light", QuirkProbeHex (selected),
    (unsigned long)want[0], (unsigned long)want[1], (unsigned long)want[2], QuirkProbeHex (plain)];
  if (ok)
    {
      [self pass: @"table-selection" detail: detail];
    }
  else
    {
      [self fail: @"table-selection" detail: detail];
    }
}

/* -setGSThemeStyle: @"accent" (ScreenshotTool's primary buttons): drawn
   as libadwaita's .suggested-action, #3584e4 with a white title, without
   becoming the window's default button. A toolbar-style (textured) one is
   filled too, as .suggested-action in a header bar; pressed, the blue
   darkened; disabled, the blue at half opacity over the window. */
- (void) checkAccentButtons
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 560, 80) title: @"Probe Accent Buttons"];
  NSButton *buttons[4];
  NSUInteger fill[4][3], titleRGB[3] = { 0, 0, 0 }, windowRGB[3];
  NSView *frameView;
  NSBitmapImageRep *rep;
  NSRect inWindow;
  NSString *detail;
  NSInteger i, x;
  BOOL ok;

  for (i = 0; i < 4; i++)
    {
      buttons[i] = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (20 + i * 130, 23, 120, 34)]);
      [buttons[i] setTitle: @"Accent"];
      if ([buttons[i] respondsToSelector: @selector(setGSThemeStyle:)] == NO)
        {
          [self fail: @"accent-button" detail: @"NSButton has no -setGSThemeStyle:"];
          [window orderOut: nil];
          return;
        }
      [buttons[i] performSelector: @selector(setGSThemeStyle:) withObject: @"accent"];
      [[window contentView] addSubview: buttons[i]];
    }
  [buttons[1] setBezelStyle: NSTexturedRoundedBezelStyle];
  [[buttons[2] cell] setHighlighted: YES];
  [buttons[3] setEnabled: NO];
  [window orderFront: nil];
  [window display];
  frameView = [[window contentView] superview];
  rep = QuirkProbeRender (frameView);
#define QUIRK_PROBE_SAMPLE(view, dx, dy, rgb) \
  inWindow = [view convertRect: [view bounds] toView: nil]; \
  QuirkProbePixelAt (rep, (NSInteger)(NSMinX (inWindow) + (dx)), \
                     (NSInteger)(NSHeight ([frameView bounds]) - NSMaxY (inWindow) + (dy)), rgb)
  QUIRK_PROBE_SAMPLE (buttons[0], -6, 17, windowRGB);
  for (i = 0; i < 4; i++)
    {
      QUIRK_PROBE_SAMPLE (buttons[i], 8, 17, fill[i]);
    }
  for (x = 20; x < 100; x++)
    {
      NSUInteger rgb[3];

      QUIRK_PROBE_SAMPLE (buttons[0], x, 17, rgb);
      if (rgb[0] + rgb[1] + rgb[2] > titleRGB[0] + titleRGB[1] + titleRGB[2])
        {
          titleRGB[0] = rgb[0]; titleRGB[1] = rgb[1]; titleRGB[2] = rgb[2];
        }
    }
#undef QUIRK_PROBE_SAMPLE
  [window orderOut: nil];

  {
    unsigned int pressed = ((0x35 * 82 / 100) << 16) | ((0x84 * 82 / 100) << 8) | (0xe4 * 82 / 100);
    unsigned int disabled = (((0x35 + windowRGB[0]) / 2) << 16) | (((0x84 + windowRGB[1]) / 2) << 8)
      | ((0xe4 + windowRGB[2]) / 2);

    ok = QuirkProbeNear (fill[0], 0x3584e4, 1) && QuirkProbeNear (fill[1], 0x3584e4, 1)
      && QuirkProbeNear (fill[2], pressed, 2) && QuirkProbeNear (fill[3], disabled, 2)
      && titleRGB[0] >= 240 && titleRGB[1] >= 240 && titleRGB[2] >= 240
      && [window defaultButtonCell] == nil;
    detail = [NSString stringWithFormat: @"fill %@, toolbar style %@ (want #3584e4), pressed %@ (want #%06x), "
      @"disabled %@ (want #%06x), title's brightest pixel %@ (want white), default button %@ (want none)",
      QuirkProbeHex (fill[0]), QuirkProbeHex (fill[1]), QuirkProbeHex (fill[2]), pressed,
      QuirkProbeHex (fill[3]), disabled, QuirkProbeHex (titleRGB),
      [window defaultButtonCell] == nil ? @"none" : @"set"];
  }
  if (ok)
    {
      [self pass: @"accent-button" detail: detail];
    }
  else
    {
      [self fail: @"accent-button" detail: detail];
    }
}

/* With an accent button in the window, the default (Return) button is
   drawn as a regular button, so the accent one is the only suggested
   action (ScreenshotTool's empty state: Open... and Take Screenshot);
   hide the accent button and the default one is blue again. Return still
   belongs to the default button. */
- (void) checkAccentYields
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 300, 80) title: @"Probe Accent And Default"];
  NSButton *open = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (20, 23, 120, 34)]);
  NSButton *accent = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (160, 23, 120, 34)]);
  NSUInteger openFill[2][3], accentFill[3];
  NSView *frameView;
  NSBitmapImageRep *rep;
  NSRect inWindow;
  NSString *detail;
  NSInteger pass;
  BOOL ok;

  if ([accent respondsToSelector: @selector(setGSThemeStyle:)] == NO)
    {
      [self fail: @"accent-default-yields" detail: @"NSButton has no -setGSThemeStyle:"];
      return;
    }
  [open setTitle: @"Open"];
  [open setKeyEquivalent: @"\r"];
  [accent setTitle: @"Take"];
  [accent performSelector: @selector(setGSThemeStyle:) withObject: @"accent"];
  [[window contentView] addSubview: open];
  [[window contentView] addSubview: accent];
  [window setDefaultButtonCell: [open cell]];
  [window orderFront: nil];
  for (pass = 0; pass < 2; pass++)
    {
      [accent setHidden: pass == 1];
      [window display];
      frameView = [[window contentView] superview];
      rep = QuirkProbeRender (frameView);
#define QUIRK_PROBE_SAMPLE(view, dx, dy, rgb) \
  inWindow = [view convertRect: [view bounds] toView: nil]; \
  QuirkProbePixelAt (rep, (NSInteger)(NSMinX (inWindow) + (dx)), \
                     (NSInteger)(NSHeight ([frameView bounds]) - NSMaxY (inWindow) + (dy)), rgb)
      QUIRK_PROBE_SAMPLE (open, 8, 17, openFill[pass]);
      if (pass == 0)
        {
          QUIRK_PROBE_SAMPLE (accent, 8, 17, accentFill);
        }
#undef QUIRK_PROBE_SAMPLE
    }
  [window orderOut: nil];

  ok = QuirkProbeNear (accentFill, 0x3584e4, 1) && QuirkProbeNear (openFill[0], 0x3584e4, 40) == NO
    && QuirkProbeNear (openFill[1], 0x3584e4, 1) && [window defaultButtonCell] == [open cell];
  detail = [NSString stringWithFormat: @"accent %@ (want #3584e4), default button beside it %@ (want a regular button), "
    @"default button with the accent one hidden %@ (want #3584e4), Return %@",
    QuirkProbeHex (accentFill), QuirkProbeHex (openFill[0]), QuirkProbeHex (openFill[1]),
    [window defaultButtonCell] == [open cell] ? @"still the default button's" : @"moved"];
  if (ok)
    {
      [self pass: @"accent-default-yields" detail: detail];
    }
  else
    {
      [self fail: @"accent-default-yields" detail: detail];
    }
}

/* libadwaita 1.7's control colours, measured from its reference app on the
   same display (Reference/AdwaitaDemo), in the palette the run uses (light
   or dark by the window colour, high contrast from -ProbeHighContrast):
   the window and a button (the foreground at 10% over it, #60), the
   default button's accent (#55), an unchecked radio's and check box's
   ring (#57) and a button's outline (#61). */
- (void) checkControlColors
{
  BOOL highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];
  NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  BOOL dark = [windowColor redComponent] < 0.5;
  NSString *style = dark ? (highContrast ? @"high contrast dark" : @"dark")
                         : (highContrast ? @"high contrast" : @"light");
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 120) title: @"Probe Control Colours"];
  NSButton *secondary = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (20, 70, 120, 34)]);
  NSButton *defaultButton = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (170, 70, 120, 34)]);
  NSButton *radio = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (20, 20, 120, 24)]);
  NSButton *checkBox = AUTORELEASE ([[NSButton alloc] initWithFrame: NSMakeRect (170, 20, 120, 24)]);
  NSView *frameView;
  NSBitmapImageRep *rep;
  NSUInteger windowRGB[3], buttonRGB[3], defaultRGB[3], titleRGB[3] = { 0, 0, 0 };
  NSUInteger radioRGB[3] = { 0, 0, 0 }, checkRGB[3] = { 0, 0, 0 }, edgeRGB[3];
  long radioStep = -1, checkStep = -1;
  unsigned int ring;
  NSRect inWindow;
  NSString *detail;
  NSInteger x;

  [secondary setTitle: @""];
  [defaultButton setTitle: @"Default"];
  [defaultButton setKeyEquivalent: @"\r"];
  [radio setButtonType: NSRadioButton];
  [radio setTitle: @""];
  [checkBox setButtonType: NSSwitchButton];
  [checkBox setTitle: @""];
  [[window contentView] addSubview: secondary];
  [[window contentView] addSubview: defaultButton];
  [[window contentView] addSubview: radio];
  [[window contentView] addSubview: checkBox];
  [window orderFront: nil];
  [window display];
  frameView = [[window contentView] superview];
  rep = QuirkProbeRender (frameView);
#define QUIRK_PROBE_SAMPLE(view, dx, dy, rgb) \
  inWindow = [view convertRect: [view bounds] toView: nil]; \
  QuirkProbePixelAt (rep, (NSInteger)(NSMinX (inWindow) + (dx)), \
                     (NSInteger)(NSHeight ([frameView bounds]) - NSMaxY (inWindow) + (dy)), rgb)
  QUIRK_PROBE_SAMPLE (secondary, -10, 17, windowRGB);
  QUIRK_PROBE_SAMPLE (secondary, 60, 17, buttonRGB);
  QUIRK_PROBE_SAMPLE (secondary, 60, 0, edgeRGB);
  QUIRK_PROBE_SAMPLE (defaultButton, 8, 17, defaultRGB);
  /* The title's brightest pixel along the button's middle. */
  for (x = 20; x < 100; x++)
    {
      NSUInteger rgb[3];

      QUIRK_PROBE_SAMPLE (defaultButton, x, 17, rgb);
      if (rgb[0] + rgb[1] + rgb[2] > titleRGB[0] + titleRGB[1] + titleRGB[2])
        {
          titleRGB[0] = rgb[0]; titleRGB[1] = rgb[1]; titleRGB[2] = rgb[2];
        }
    }
  /* An unchecked indicator's ring: the pixel along its middle row that is
     furthest from the window. */
  for (x = 0; x < 30; x++)
    {
      NSUInteger rgb[3];
      long step;

      QUIRK_PROBE_SAMPLE (radio, x, 12, rgb);
      step = labs ((long)rgb[0] - (long)windowRGB[0]) + labs ((long)rgb[1] - (long)windowRGB[1])
        + labs ((long)rgb[2] - (long)windowRGB[2]);
      if (step > radioStep)
        {
          radioStep = step; radioRGB[0] = rgb[0]; radioRGB[1] = rgb[1]; radioRGB[2] = rgb[2];
        }
      QUIRK_PROBE_SAMPLE (checkBox, x, 12, rgb);
      step = labs ((long)rgb[0] - (long)windowRGB[0]) + labs ((long)rgb[1] - (long)windowRGB[1])
        + labs ((long)rgb[2] - (long)windowRGB[2]);
      if (step > checkStep)
        {
          checkStep = step; checkRGB[0] = rgb[0]; checkRGB[1] = rgb[1]; checkRGB[2] = rgb[2];
        }
    }
#undef QUIRK_PROBE_SAMPLE
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"%@: window %@ (want %s), button %@ (want %s)", style,
    QuirkProbeHex (windowRGB), dark ? "#222226" : "#fafafb",
    QuirkProbeHex (buttonRGB), dark ? "#38383b" : "#e6e6e7"];
  if (QuirkProbeNear (windowRGB, dark ? 0x222226 : 0xfafafb, 1)
    && QuirkProbeNear (buttonRGB, dark ? 0x38383b : 0xe6e6e7, 1))
    {
      [self pass: @"control-colors-window-button" detail: detail];
    }
  else
    {
      [self fail: @"control-colors-window-button" detail: detail];
    }

  /* The default button is libadwaita's suggested action in every palette:
     accent_bg_color #3584e4 with a white title (plugins-themes-Adwaita#55). */
  detail = [NSString stringWithFormat: @"%@: fill %@ (want #3584e4), title's brightest pixel %@ (want white)",
    style, QuirkProbeHex (defaultRGB), QuirkProbeHex (titleRGB)];
  if (QuirkProbeNear (defaultRGB, 0x3584e4, 1)
    && titleRGB[0] >= 240 && titleRGB[1] >= 240 && titleRGB[2] >= 240)
    {
      [self pass: @"control-colors-default-button" detail: detail];
    }
  else
    {
      [self fail: @"control-colors-default-button" detail: detail];
    }

  /* An unchecked radio and check box show libadwaita's ring: the
     foreground at 15% over the window, 50% in high contrast. In the dark
     palette they used to be the window's own colour (#57). */
  ring = dark ? (highContrast ? 0x919193 : 0x434346) : (highContrast ? 0x969699 : 0xdddddd);
  detail = [NSString stringWithFormat: @"%@: radio ring %@, check box ring %@ (want #%06x)",
    style, QuirkProbeHex (radioRGB), QuirkProbeHex (checkRGB), ring];
  if (QuirkProbeNear (radioRGB, ring, 6) && QuirkProbeNear (checkRGB, ring, 6))
    {
      [self pass: @"control-colors-unchecked-indicators" detail: detail];
    }
  else
    {
      [self fail: @"control-colors-unchecked-indicators" detail: detail];
    }

  /* A button's top edge: no outline in libadwaita's normal styles (the edge
     pixel is between the window and the fill; the light palette's used to
     be a #dfdfdf line), and in high contrast its 1px outline, the
     foreground at 50% (#61). */
  {
    unsigned int outline = dark ? 0x919193 : 0x969699;
    BOOL between = YES;
    int i;

    for (i = 0; i < 3; i++)
      {
        NSUInteger low = MIN (windowRGB[i], buttonRGB[i]);
        NSUInteger high = MAX (windowRGB[i], buttonRGB[i]);

        if (edgeRGB[i] + 1 < low || edgeRGB[i] > high + 1)
          {
            between = NO;
          }
      }
    detail = [NSString stringWithFormat: @"%@: button edge %@ (want %@)", style, QuirkProbeHex (edgeRGB),
      highContrast ? [NSString stringWithFormat: @"#%06x, the outline", outline]
                   : @"between the window and the fill"];
    if (highContrast ? QuirkProbeNear (edgeRGB, outline, 8) : between)
      {
        [self pass: @"control-colors-outline" detail: detail];
      }
    else
      {
        [self fail: @"control-colors-outline" detail: detail];
      }
  }
}

/* NSSwitch as libadwaita's switch: a 46x26 pill, the accent when on with
   the knob at the end, a neutral track when off with the knob at the start
   (plugins-themes-Adwaita#35). */
/* The slider's knob as libadwaita's: 20px with its outline and shadow,
   and lighter than the trough in any palette (the dark palette's knob
   was the window's colour and vanished; plugins-themes-Adwaita#56). */
- (void) checkSliderKnob
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 80) title: @"Probe Slider"];
  NSSlider *slider = AUTORELEASE ([[NSSlider alloc] initWithFrame: NSMakeRect (20, 20, 200, 30)]);
  NSView *frameView;
  NSBitmapImageRep *rep;
  NSRect knob;
  NSUInteger centre[3], trough[3], background[3], pixel[3];
  NSInteger x, y, top = -1, bottom = -1, backgroundSum, frameHeight;
  NSString *detail;

  [slider setMinValue: 0.0];
  [slider setMaxValue: 100.0];
  [slider setDoubleValue: 30.0];
  [[window contentView] addSubview: slider];
  [window orderFront: nil];
  [window display];
  frameView = [[window contentView] superview];
  rep = QuirkProbeRender (frameView);
  frameHeight = (NSInteger)NSHeight ([frameView bounds]);
  knob = [slider convertRect: [[slider cell] knobRectFlipped: [slider isFlipped]] toView: nil];
  x = (NSInteger)floor (NSMidX (knob));
  y = frameHeight - (NSInteger)floor (NSMidY (knob)) - 1;
  QuirkProbePixelAt (rep, x, y, centre);
  /* The trough to the right of the knob: the slider is at 30%. */
  QuirkProbePixelAt (rep, x + 60, y, trough);
  QuirkProbePixelAt (rep, x, y - 20, background);
  backgroundSum = (NSInteger)(background[0] + background[1] + background[2]);
  for (y = frameHeight - (NSInteger)floor (NSMidY (knob)) - 16; y <= frameHeight - (NSInteger)floor (NSMidY (knob)) + 16; y++)
    {
      QuirkProbePixelAt (rep, x, y, pixel);
      if (labs ((NSInteger)(pixel[0] + pixel[1] + pixel[2]) - backgroundSum) > 12)
        {
          if (top < 0)
            {
              top = y;
            }
          bottom = y;
        }
    }
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"knob %ldpx high with its outline and shadow, centre %lu/%lu/%lu, trough %lu/%lu/%lu, window %lu/%lu/%lu",
    (long)(top >= 0 ? bottom - top + 1 : 0),
    (unsigned long)centre[0], (unsigned long)centre[1], (unsigned long)centre[2],
    (unsigned long)trough[0], (unsigned long)trough[1], (unsigned long)trough[2],
    (unsigned long)background[0], (unsigned long)background[1], (unsigned long)background[2]];
  if (top >= 0 && bottom - top + 1 >= 20 && bottom - top + 1 <= 24
      && centre[0] + centre[1] + centre[2] >= trough[0] + trough[1] + trough[2] + 60)
    {
      [self pass: @"slider-knob" detail: detail];
    }
  else
    {
      [self fail: @"slider-knob" detail: detail];
    }
}

/* A text view's scroll view draws libadwaita's frame: one 1px line at its
   edge and rounded corners, where GNUstep's bezel drew two dark lines and
   square corners (plugins-themes-Adwaita#58). */
- (void) checkScrollViewFrame
{
  NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 260, 160) title: @"Probe Frame"];
  NSScrollView *scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (20, 20, 220, 120)]);
  NSTextView *textView = AUTORELEASE ([[NSTextView alloc] initWithFrame: NSMakeRect (0, 0, 200, 300)]);
  NSView *frameView;
  NSBitmapImageRep *rep;
  NSRect inWindow;
  NSUInteger corner[3], outside[3], inside[3], pixel[3];
  NSInteger left, top, x, y, lines = 0, insideSum;
  NSString *detail;

  [scrollView setBorderType: NSBezelBorder];
  [scrollView setHasVerticalScroller: YES];
  [scrollView setDocumentView: textView];
  [[window contentView] addSubview: scrollView];
  [window orderFront: nil];
  [window display];
  frameView = [[window contentView] superview];
  rep = QuirkProbeRender (frameView);
  inWindow = [scrollView convertRect: [scrollView bounds] toView: nil];
  left = (NSInteger)NSMinX (inWindow);
  top = (NSInteger)(NSHeight ([frameView bounds]) - NSMaxY (inWindow));
  QuirkProbePixelAt (rep, left, top, corner);
  QuirkProbePixelAt (rep, left - 3, top - 3, outside);
  x = left + (NSInteger)NSWidth (inWindow) / 3;
  QuirkProbePixelAt (rep, x, top + 8, inside);
  insideSum = (NSInteger)(inside[0] + inside[1] + inside[2]);
  /* The rows at the top edge that aren't the content's colour. */
  for (y = top; y < top + 5; y++)
    {
      QuirkProbePixelAt (rep, x, y, pixel);
      if (labs ((NSInteger)(pixel[0] + pixel[1] + pixel[2]) - insideSum) > 15)
        {
          lines++;
        }
    }
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"%ld line(s) at the top edge; corner %lu/%lu/%lu, window %lu/%lu/%lu, content %lu/%lu/%lu",
    (long)lines, (unsigned long)corner[0], (unsigned long)corner[1], (unsigned long)corner[2],
    (unsigned long)outside[0], (unsigned long)outside[1], (unsigned long)outside[2],
    (unsigned long)inside[0], (unsigned long)inside[1], (unsigned long)inside[2]];
  if (lines == 1
      && labs ((NSInteger)(corner[0] + corner[1] + corner[2]) - (NSInteger)(outside[0] + outside[1] + outside[2])) <= 12)
    {
      [self pass: @"scroll-view-frame" detail: detail];
    }
  else
    {
      [self fail: @"scroll-view-frame" detail: detail];
    }
}

- (void) checkSwitch
{
  Class switchClass = NSClassFromString (@"NSSwitch");
  NSWindow *window;
  NSControl *offSwitch, *onSwitch, *disabledSwitch;
  NSBitmapImageRep *offRep, *onRep, *disabledRep;
  NSUInteger onTrack[3], onKnob[3], offTrack[3], offKnob[3], disabledTrack[3];
  NSString *detail;
  BOOL ok;

  if (switchClass == Nil)
    {
      [self skip: @"switch-adwaita" detail: @"no NSSwitch in this libs-gui"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (60, 60, 200, 80) title: @"Probe Switch"];
  offSwitch = AUTORELEASE ([[switchClass alloc] initWithFrame: NSMakeRect (10, 20, 46, 26)]);
  onSwitch = AUTORELEASE ([[switchClass alloc] initWithFrame: NSMakeRect (80, 20, 46, 26)]);
  [(id)onSwitch setState: NSOnState];
  /* libs-gui 0.32's NSSwitch starts disabled (its _enabled isn't set). */
  [offSwitch setEnabled: YES];
  [onSwitch setEnabled: YES];
  disabledSwitch = AUTORELEASE ([[switchClass alloc] initWithFrame: NSMakeRect (140, 20, 46, 26)]);
  [(id)disabledSwitch setState: NSOnState];
  [disabledSwitch setEnabled: NO];
  [[window contentView] addSubview: offSwitch];
  [[window contentView] addSubview: onSwitch];
  [[window contentView] addSubview: disabledSwitch];
  [window orderFront: nil];
  [window display];
  offRep = QuirkProbeRender (offSwitch);
  onRep = QuirkProbeRender (onSwitch);
  /* The track's free end (6px in from it), and the knob's centre. */
  QuirkProbePixelAt (onRep, 6, [onRep pixelsHigh] / 2, onTrack);
  QuirkProbePixelAt (onRep, [onRep pixelsWide] - 13, [onRep pixelsHigh] / 2, onKnob);
  QuirkProbePixelAt (offRep, [offRep pixelsWide] - 6, [offRep pixelsHigh] / 2, offTrack);
  QuirkProbePixelAt (offRep, 13, [offRep pixelsHigh] / 2, offKnob);
  /* Rendered with the window under it: it's translucent. */
  {
    NSView *frameView = [[window contentView] superview];
    NSRect inWindow = [disabledSwitch convertRect: [disabledSwitch bounds] toView: nil];

    disabledRep = QuirkProbeRender (frameView);
    QuirkProbePixelAt (disabledRep, (NSInteger)NSMinX (inWindow) + 6,
                       (NSInteger)(NSHeight ([frameView bounds]) - NSMidY (inWindow)), disabledTrack);
  }
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"on: track %lu/%lu/%lu, knob %lu/%lu/%lu; off: track %lu/%lu/%lu, knob %lu/%lu/%lu; "
    @"disabled on: track %lu/%lu/%lu",
    (unsigned long)onTrack[0], (unsigned long)onTrack[1], (unsigned long)onTrack[2],
    (unsigned long)onKnob[0], (unsigned long)onKnob[1], (unsigned long)onKnob[2],
    (unsigned long)offTrack[0], (unsigned long)offTrack[1], (unsigned long)offTrack[2],
    (unsigned long)offKnob[0], (unsigned long)offKnob[1], (unsigned long)offKnob[2],
    (unsigned long)disabledTrack[0], (unsigned long)disabledTrack[1], (unsigned long)disabledTrack[2]];
  /* On: blue track, a white knob, in the dark palette too. Off: a grey
     track 15-30% of the way from the window to the text (darker in the
     light palette, lighter in the dark), the knob lighter than the track.
     Disabled: closer to the window than the enabled one, still blue. */
  {
    NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
    long window = (long)([windowColor redComponent] * 255.0);
    long offStep = labs ((long)offTrack[0] - window);

    ok = onTrack[2] > onTrack[0] + 60 && onKnob[0] >= 250 && onKnob[1] >= 250 && onKnob[2] >= 250
      && labs ((long)offTrack[0] - (long)offTrack[2]) < 12 && offStep >= 20 && offStep <= 80
      && offKnob[0] > offTrack[0] + 15
      && disabledTrack[2] > disabledTrack[0]
      && labs ((long)disabledTrack[0] - window) < labs ((long)onTrack[0] - window);
  }
  if (ok)
    {
      [self pass: @"switch-adwaita" detail: detail];
    }
  else
    {
      [self fail: @"switch-adwaita" detail: detail];
    }
}

/* -[NSScrollView contentSize] with overlay scrollers: an app watching
   the clip view's frame sees one width, the overlay layout's, however the
   scroll view is tiled; libs-gui's own -tile, which the theme lays out
   again after, mustn't show it libs-gui's narrower width on the way.
   With two widths an app that sizes its document from -contentSize can
   re-wrap and re-tile without end (plugins-themes-Adwaita#139). */
- (void) checkOverlayContentSize
{
  NSWindow *window;
  NSScrollView *scrollView;
  NSView *document;
  QuirkProbeContentSizeWatcher *watcher;
  NSMutableSet *seen;
  NSSize final, formula;
  NSString *detail;

  if ([[NSUserDefaults standardUserDefaults] objectForKey: @"GnomeThemeOverlayScrollbars"] != nil
    && [[NSUserDefaults standardUserDefaults] boolForKey: @"GnomeThemeOverlayScrollbars"] == NO)
    {
      [self skip: @"overlay-content-size" detail: @"GnomeThemeOverlayScrollbars is NO"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (60, 200, 540, 300) title: @"Probe Overlay Content Size"];
  scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 500, 260)]);
  [scrollView setHasVerticalScroller: YES];
  [scrollView setBorderType: NSNoBorder];
  [scrollView setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
  document = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 500, 1000)]);
  [document setAutoresizingMask: NSViewWidthSizable];
  [scrollView setDocumentView: document];
  [[window contentView] addSubview: scrollView];
  [window orderFront: nil];
  [window display];

  watcher = AUTORELEASE ([QuirkProbeContentSizeWatcher new]);
  watcher->scrollView = scrollView;
  watcher->widths = [NSMutableArray new];
  [[scrollView contentView] setPostsFrameChangedNotifications: YES];
  [[NSNotificationCenter defaultCenter] addObserver: watcher
                                           selector: @selector(clipFrameChanged:)
                                               name: NSViewFrameDidChangeNotification
                                             object: [scrollView contentView]];
  /* Tiled as apps do, as a resize does, and as a scroller shown again does. */
  [scrollView tile];
  [scrollView setFrameSize: NSMakeSize (480, 260)];
  [scrollView setFrameSize: NSMakeSize (500, 260)];
  [scrollView setHasVerticalScroller: NO];
  [scrollView setHasVerticalScroller: YES];
  [scrollView tile];
  [window display];
  [[NSNotificationCenter defaultCenter] removeObserver: watcher];

  final = [scrollView contentSize];
  formula = [NSScrollView contentSizeForFrameSize: [scrollView frame].size
                            hasHorizontalScroller: NO
                              hasVerticalScroller: YES
                                       borderType: [scrollView borderType]];
  /* Widths at 500 wide only (above 480): the resize to 480 is meant to
     change it. */
  seen = [NSMutableSet set];
  {
    NSEnumerator *e = [watcher->widths objectEnumerator];
    NSNumber *w;

    while ((w = [e nextObject]) != nil)
      {
        if ([w doubleValue] > 480.5)
          {
            [seen addObject: w];
          }
      }
  }
  [window orderOut: nil];

  detail = [NSString stringWithFormat: @"widths seen %@; widths at 500pt %@; final %@; "
    @"+contentSizeForFrameSize: %@",
    [watcher->widths componentsJoinedByString: @","],
    [[seen allObjects] componentsJoinedByString: @","],
    NSStringFromSize (final), NSStringFromSize (formula)];
  if ([seen count] == 1 && [[seen anyObject] doubleValue] == final.width)
    {
      [self pass: @"overlay-content-size" detail: detail];
    }
  else
    {
      [self fail: @"overlay-content-size" detail: detail];
    }
}

/* Overlay scrolling switched off and back on while an auto-hiding
   scroller is hidden (out of the view tree): the scroller's style follows
   the mode each time, whether or not it's in the tree, and the content
   gets the whole width back in overlay mode (gnustep-tools-lead's review
   of #173). A 410x310 document in a 400x300 view: legacy scrollers need
   both, overlay ones too (it overflows); a 380x290 one needs none. */
- (void) checkOverlayToggleWhileHidden
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSWindow *window;
  NSScrollView *scrollView;
  NSView *document;
  NSScroller *vertical;
  id saved;
  NSScrollerStyle hiddenLegacy, hiddenOverlay, shownOverlay;
  BOOL hiddenOff, hiddenBack, inTreeOff;
  CGFloat clipOverlay, clipAgain, inner;
  NSString *detail;
  BOOL ok;

  if ([[defaults volatileDomainForName: NSArgumentDomain] objectForKey: @"GnomeThemeOverlayScrollbars"] != nil)
    {
      [self skip: @"overlay-toggle-hidden" detail: @"GnomeThemeOverlayScrollbars given as an argument"];
      return;
    }
  saved = RETAIN ([[defaults persistentDomainForName: [[NSProcessInfo processInfo] processName]]
                    objectForKey: @"GnomeThemeOverlayScrollbars"]);
  [defaults setBool: YES forKey: @"GnomeThemeOverlayScrollbars"];
  window = [self windowWithFrame: NSMakeRect (60, 200, 420, 320) title: @"Probe Overlay Toggle"];
  scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 400, 300)]);
  [scrollView setHasVerticalScroller: YES];
  [scrollView setAutohidesScrollers: YES];
  document = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 380, 290)]);
  [scrollView setDocumentView: document];
  [[window contentView] addSubview: scrollView];
  [window orderFront: nil];
  [window display];
  vertical = RETAIN ([scrollView verticalScroller]);
  inner = NSWidth ([scrollView bounds]);
  clipOverlay = NSWidth ([[scrollView contentView] frame]);

  /* Off, while hidden. */
  [defaults setBool: NO forKey: @"GnomeThemeOverlayScrollbars"];
  [scrollView tile];
  [window display];
  hiddenOff = ([vertical superview] == nil || [scrollView hasVerticalScroller] == NO);
  hiddenLegacy = [vertical scrollerStyle];
  /* A document that needs the scroller puts it back in the tree. */
  [document setFrameSize: NSMakeSize (380, 600)];
  [scrollView tile];
  [window display];
  inTreeOff = [scrollView hasVerticalScroller];

  /* Back on, hidden again. */
  [document setFrameSize: NSMakeSize (380, 290)];
  [scrollView tile];
  [window display];
  [defaults setBool: YES forKey: @"GnomeThemeOverlayScrollbars"];
  [scrollView tile];
  [window display];
  hiddenBack = ([vertical superview] == nil || [scrollView hasVerticalScroller] == NO);
  hiddenOverlay = [vertical scrollerStyle];
  clipAgain = NSWidth ([[scrollView contentView] frame]);
  [document setFrameSize: NSMakeSize (380, 600)];
  [scrollView tile];
  [window display];
  shownOverlay = [vertical scrollerStyle];
  [window orderOut: nil];

  if (saved != nil)
    {
      [defaults setObject: saved forKey: @"GnomeThemeOverlayScrollbars"];
    }
  else
    {
      [defaults removeObjectForKey: @"GnomeThemeOverlayScrollbars"];
    }
  RELEASE (saved);

  ok = hiddenOff && hiddenBack && inTreeOff
    && hiddenLegacy == NSScrollerStyleLegacy && hiddenOverlay == NSScrollerStyleOverlay
    && shownOverlay == NSScrollerStyleOverlay && clipAgain == clipOverlay && clipOverlay >= inner - 2.0;
  detail = [NSString stringWithFormat: @"off: hidden %@, style %@, shown for a tall document %@; back on: hidden %@, style %@, "
    @"shown style %@; clip width %g then %g (scroll view %g)",
    hiddenOff ? @"yes" : @"no", hiddenLegacy == NSScrollerStyleOverlay ? @"overlay" : @"legacy", inTreeOff ? @"yes" : @"no",
    hiddenBack ? @"yes" : @"no", hiddenOverlay == NSScrollerStyleOverlay ? @"overlay" : @"legacy",
    shownOverlay == NSScrollerStyleOverlay ? @"overlay" : @"legacy", clipOverlay, clipAgain, inner];
  RELEASE (vertical);
  if (ok)
    {
      [self pass: @"overlay-toggle-hidden" detail: detail];
    }
  else
    {
      [self fail: @"overlay-toggle-hidden" detail: detail];
    }
}

/* Overlay scrollbars (GNOME's overlay-scrolling): the content runs under
   the scroller, which isn't drawn and lets presses through at rest; it
   shows (and takes presses) once the content scrolls, and fades out a
   second later (plugins-themes-Adwaita#17). */
- (void) checkOverlayScrollers
{
  NSWindow *window;
  NSScrollView *scrollView;
  NSView *document;
  NSScroller *scroller;
  NSRect strip, clip;
  NSString *detail;
  NSView *hitRest, *hitShown, *hitFaded;
  NSUInteger inkRest, inkShown;
  BOOL under;

  if ([[NSUserDefaults standardUserDefaults] objectForKey: @"GnomeThemeOverlayScrollbars"] != nil
    && [[NSUserDefaults standardUserDefaults] boolForKey: @"GnomeThemeOverlayScrollbars"] == NO)
    {
      [self skip: @"overlay-scrollers" detail: @"GnomeThemeOverlayScrollbars is NO"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (60, 200, 300, 200) title: @"Probe Overlay Scrollers"];
  scrollView = AUTORELEASE ([[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 280, 180)]);
  [scrollView setHasVerticalScroller: YES];
  [scrollView setBorderType: NSBezelBorder];
  document = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 280, 1000)]);
  [document setAutoresizingMask: NSViewWidthSizable];
  [scrollView setDocumentView: document];
  [[window contentView] addSubview: scrollView];
  [window orderFront: nil];
  [window display];
  scroller = [scrollView verticalScroller];
  strip = [scroller frame];
  clip = [[scrollView contentView] frame];
  under = NSMaxX (clip) >= NSMaxX (strip) && NSMinX (strip) >= NSMinX (clip);
  hitRest = [scrollView hitTest: [[scrollView superview] convertPoint: NSMakePoint (NSMidX (strip), NSMidY (strip))
                                                             fromView: scrollView]];
  if (QuirkProbeUsesDarkPalette ())
    {
      /* Ink against what's under the scroller (the clip view's own
         background), not against white: a dark view is all "ink". */
      NSUInteger under3[3];

      QuirkProbeRingPixel (QuirkProbeRender ([scrollView contentView]), 2, 2, under3);
      QuirkProbeInkBackground = under3[0] + under3[1] + under3[2];
    }
  inkRest = QuirkProbeMeasure (QuirkProbeRender (scroller), QuirkProbeIsInk).count;
  QuirkProbeInkBackground = 750;

  {
    /* The slider shown: pixels in the scroller's strip that change from
       the scroll view at rest. (Counting ink over the whole scroll view
       counted its bezel, plugins-themes-Adwaita#58.) */
    NSBitmapImageRep *before = QuirkProbeRender (scrollView), *after;
    NSInteger x, y;
    NSUInteger a[3], b[3];

    [document scrollPoint: NSMakePoint (0, 300)];
    [window display];
    hitShown = [scrollView hitTest: [[scrollView superview] convertPoint: NSMakePoint (NSMidX (strip), NSMidY (strip))
                                                                fromView: scrollView]];
    after = QuirkProbeRender (scrollView);
    inkShown = 0;
    for (y = (NSInteger)NSMinY (strip); y < (NSInteger)NSMaxY (strip); y++)
      {
        for (x = (NSInteger)NSMinX (strip); x < (NSInteger)NSMaxX (strip); x++)
          {
            QuirkProbePixelAt (before, x, y, a);
            QuirkProbePixelAt (after, x, y, b);
            if (labs ((NSInteger)(a[0] + a[1] + a[2]) - (NSInteger)(b[0] + b[1] + b[2])) > 30)
              {
                inkShown++;
              }
          }
      }
  }

  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 1.6]];
  hitFaded = [scrollView hitTest: [[scrollView superview] convertPoint: NSMakePoint (NSMidX (strip), NSMidY (strip))
                                                               fromView: scrollView]];
  [window orderOut: nil];

  /* Freed while its scroller is shown: its fade timer must stop with it
     (it messaged the freed views; plugins-themes-Adwaita#38). Run with
     NSZombieEnabled to see such messages. */
  {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSWindow *gone = [[NSWindow alloc] initWithContentRect: NSMakeRect (60, 200, 300, 200)
                                                 styleMask: NSTitledWindowMask
                                                   backing: NSBackingStoreBuffered
                                                     defer: NO];
    NSScrollView *goneView = [[NSScrollView alloc] initWithFrame: NSMakeRect (10, 10, 280, 180)];
    NSView *goneDocument = [[NSView alloc] initWithFrame: NSMakeRect (0, 0, 280, 1000)];

    [goneView setHasVerticalScroller: YES];
    [goneView setDocumentView: goneDocument];
    [[gone contentView] addSubview: goneView];
    [gone orderFront: nil];
    [gone display];
    [goneDocument scrollPoint: NSMakePoint (0, 300)];
    [gone orderOut: nil];
    [goneView removeFromSuperview];
    RELEASE (goneDocument);
    RELEASE (goneView);
    [gone setReleasedWhenClosed: NO];
    RELEASE (gone);
    [pool release];
    [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 1.6]];
  }

  detail = [NSString stringWithFormat: @"clip %@ %@ the scroller %@; a press on it at rest: %@, shown: %@, faded: %@; "
    @"slider ink %lu at rest, %lu shown",
    NSStringFromRect (clip), under ? @"runs under" : @"stops short of", NSStringFromRect (strip),
    [hitRest class], [hitShown class], [hitFaded class], (unsigned long)inkRest, (unsigned long)inkShown];
  if (under && hitRest != scroller && hitShown == scroller && hitFaded != scroller && inkRest == 0 && inkShown > 0)
    {
      [self pass: @"overlay-scrollers" detail: detail];
    }
  else
    {
      [self fail: @"overlay-scrollers" detail: detail];
    }
}

/* The overlay slider hugs the strip's outer edge (the window side) on
   whichever side the strip is: on the right as libs-gui lays it out, and
   on the left as a right-to-left Trellis scroll view mirrors it. The left
   strip is placed by geometry (QuirkProbeLeftStripScrollView), not by
   text direction. Measured shown at rest: the pixels in the strip that
   change when the content scrolls, from the strip's outer edge. The two
   sides mirror exactly: both edges sit on whole pixels either way. */
- (void) checkOverlayScrollerSides
{
  NSString *names[2] = { @"right", @"left" };
  NSInteger outer[2] = { -1, -1 }, inner[2] = { -1, -1 }, width[2] = { 0, 0 };
  NSRect strips[2];
  NSString *detail;
  int side;

  if ([[NSUserDefaults standardUserDefaults] objectForKey: @"GnomeThemeOverlayScrollbars"] != nil
    && [[NSUserDefaults standardUserDefaults] boolForKey: @"GnomeThemeOverlayScrollbars"] == NO)
    {
      [self skip: @"overlay-scroller-sides" detail: @"GnomeThemeOverlayScrollbars is NO"];
      return;
    }
  for (side = 0; side < 2; side++)
    {
      Class class = side == 0 ? [NSScrollView class] : [QuirkProbeLeftStripScrollView class];
      NSWindow *window = [self windowWithFrame: NSMakeRect (60, 200, 300, 200)
                                         title: [NSString stringWithFormat: @"Probe Overlay %@", names[side]]];
      NSScrollView *scrollView = AUTORELEASE ([[class alloc] initWithFrame: NSMakeRect (10, 10, 280, 180)]);
      NSView *document = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 280, 1000)]);
      NSBitmapImageRep *before, *after;
      NSInteger x, y, minX = NSIntegerMax, maxX = NSIntegerMin;
      NSUInteger a[3], b[3];
      NSRect strip;

      [scrollView setHasVerticalScroller: YES];
      [scrollView setBorderType: NSBezelBorder];
      [document setAutoresizingMask: NSViewWidthSizable];
      [scrollView setDocumentView: document];
      [[window contentView] addSubview: scrollView];
      [window orderFront: nil];
      [scrollView tile];
      [window display];
      strip = [[scrollView verticalScroller] frame];
      strips[side] = strip;
      before = QuirkProbeRender (scrollView);
      [document scrollPoint: NSMakePoint (0, 300)];
      [window display];
      after = QuirkProbeRender (scrollView);
      for (y = (NSInteger)NSMinY (strip); y < (NSInteger)NSMaxY (strip); y++)
        {
          for (x = (NSInteger)NSMinX (strip); x < (NSInteger)NSMaxX (strip); x++)
            {
              QuirkProbePixelAt (before, x, y, a);
              QuirkProbePixelAt (after, x, y, b);
              if (labs ((NSInteger)(a[0] + a[1] + a[2]) - (NSInteger)(b[0] + b[1] + b[2])) > 30)
                {
                  minX = MIN (minX, x);
                  maxX = MAX (maxX, x);
                }
            }
        }
      if (minX <= maxX)
        {
          NSInteger fromLeft = minX - (NSInteger)NSMinX (strip);
          NSInteger fromRight = (NSInteger)NSMaxX (strip) - 1 - maxX;

          outer[side] = side == 0 ? fromRight : fromLeft;
          inner[side] = side == 0 ? fromLeft : fromRight;
          width[side] = maxX - minX + 1;
        }
      [window orderOut: nil];
    }
  detail = [NSString stringWithFormat: @"right strip %@: slider %ld px wide, %ld from the outer edge, %ld from the inner; "
    @"left strip %@: slider %ld px wide, %ld from the outer edge, %ld from the inner",
    NSStringFromRect (strips[0]), (long)width[0], (long)outer[0], (long)inner[0],
    NSStringFromRect (strips[1]), (long)width[1], (long)outer[1], (long)inner[1]];
  if (NSMaxX (strips[1]) > NSMidX (strips[0]) - 100.0)
    {
      [self fail: @"overlay-scroller-sides" detail: [@"the left strip isn't on the left; " stringByAppendingString: detail]];
    }
  else if (outer[0] >= 0 && outer[1] >= 0 && width[0] > 0 && labs (width[0] - width[1]) <= 1
    && outer[0] <= 5 && outer[0] == outer[1] && inner[0] == inner[1])
    {
      [self pass: @"overlay-scroller-sides" detail: detail];
    }
  else
    {
      [self fail: @"overlay-scroller-sides" detail: detail];
    }
}

/* A text view in an overlay scroll view keeps its I-beam over all the
   text that the strip doesn't cover, whichever side the strip is on: on
   the right, mirrored to the left, and mirrored with the text scrolled
   (the clip view's bounds origin nonzero). Sampled across the middle row
   from x 0 to the scroll view's width, each from outside the window; the
   I-beam span is the usable text area. */
- (void) checkOverlayLeftCursor
{
  NSString *names[3] = { @"right", @"left", @"left scrolled" };
  NSString *spans[3];
  BOOL ok[3];
  int c;

  if ([[NSUserDefaults standardUserDefaults] objectForKey: @"GnomeThemeOverlayScrollbars"] != nil
    && [[NSUserDefaults standardUserDefaults] boolForKey: @"GnomeThemeOverlayScrollbars"] == NO)
    {
      [self skip: @"overlay-left-cursor" detail: @"GnomeThemeOverlayScrollbars is NO"];
      return;
    }
  for (c = 0; c < 3; c++)
    {
      NSWindow *window = [self windowWithFrame: NSMakeRect (60, 60, 320, 200)
                                         title: [NSString stringWithFormat: @"Probe Cursor %@", names[c]]];
      QuirkProbeLeftStripScrollView *scrollView = AUTORELEASE ([[QuirkProbeLeftStripScrollView alloc]
        initWithFrame: NSMakeRect (10, 10, 300, 180)]);
      NSTextView *text = AUTORELEASE ([[NSTextView alloc] initWithFrame: NSMakeRect (0, 0, 300, 180)]);
      NSMutableString *lines = [NSMutableString string];
      NSRect strip;
      NSInteger x, beamMin = -1, beamMax = -1, i;
      NSUInteger beamInStrip = 0, arrowOutside = 0, arrowInStrip = 0, stripSamples = 0;

      scrollView->keepRight = (c == 0);
      for (i = 0; i < 80; i++)
        [lines appendFormat: @"Line %ld of text long enough to scroll\n", (long)i];
      [text setString: lines];
      [scrollView setHasVerticalScroller: YES];
      [scrollView setDocumentView: text];
      [[window contentView] addSubview: scrollView];
      [window makeKeyAndOrderFront: nil];
      [scrollView tile];
      [window display];
      if (c == 2)
        {
          [text setVerticallyResizable: YES];
          [text setMaxSize: NSMakeSize (1e7, 1e7)];
          [text sizeToFit];
          [[scrollView contentView] scrollToPoint: NSMakePoint (0, 300)];
          [scrollView reflectScrolledClipView: [scrollView contentView]];
          [window display];
        }
      [window resetCursorRects];
      [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: QuirkProbeSettleDelay]];
      strip = [[scrollView verticalScroller] frame];
      for (x = 1; x < 300; x += 2)
        {
          NSPoint p = [scrollView convertPoint: NSMakePoint (x, 90) toView: nil];
          NSCursor *cursor;
          BOOL inStrip = (x >= NSMinX (strip) && x < NSMaxX (strip));

          QuirkProbeMoveMouseForCursor (window, NSMakePoint (-30, -30));
          QuirkProbeMoveMouseForCursor (window, p);
          cursor = [NSCursor currentCursor];
          if (inStrip)
            {
              stripSamples++;
              if (cursor == [NSCursor IBeamCursor])
                beamInStrip++;
              else if (cursor == [NSCursor arrowCursor])
                arrowInStrip++;
            }
          if (cursor == [NSCursor IBeamCursor])
            {
              if (beamMin < 0)
                beamMin = x;
              beamMax = x;
            }
          else if (inStrip == NO && x > 5 && x < 294)
            arrowOutside++;
        }
      QuirkProbeMoveMouseForCursor (window, NSMakePoint (-30, -30));
      spans[c] = [NSString stringWithFormat: @"%@: strip x %g–%g, clip origin %@ (text %gx%g); I-beam x %ld–%ld; in the strip %lu of %lu arrow, %lu I-beam; %lu non-I-beam samples over the text",
        names[c], NSMinX (strip), NSMaxX (strip), NSStringFromPoint ([[scrollView contentView] bounds].origin),
        NSWidth ([text frame]), NSHeight ([text frame]),
        (long)beamMin, (long)beamMax, (unsigned long)arrowInStrip, (unsigned long)stripSamples,
        (unsigned long)beamInStrip, (unsigned long)arrowOutside];
      /* The text, less the strip, is all I-beam: at least 240 of the 300 pt. */
      ok[c] = beamMin >= 0 && (beamMax - beamMin) >= 240 && beamInStrip == 0 && arrowOutside == 0;
      [window orderOut: nil];
    }
  if (ok[0] && ok[1] && ok[2])
    [self pass: @"overlay-left-cursor" detail: [NSString stringWithFormat: @"%@; %@; %@", spans[0], spans[1], spans[2]]];
  else
    [self fail: @"overlay-left-cursor" detail: [NSString stringWithFormat: @"%@; %@; %@", spans[0], spans[1], spans[2]]];
}

/* The pointer over the strip reveals and widens the scroller, on whichever
   side it is, after the strip is mirrored, after the scroll view is
   resized, and after it's tiled again three times: one mouseEntered: per
   entry (no duplicate rects) and none where a right strip would be. The
   widened slider is 8 px; shown at rest it's 3. */
- (NSInteger) overlayHoverWidth: (QuirkProbeLeftStripScrollView *)scrollView window: (NSWindow *)window
                          entered: (NSUInteger *)enteredCount stale: (NSUInteger *)staleCount
{
  NSRect strip = [[scrollView verticalScroller] frame];
  NSRect bounds = [scrollView bounds];
  NSPoint away = [scrollView convertPoint: NSMakePoint (NSMidX (bounds), NSMidY (bounds)) toView: nil];
  NSPoint over = [scrollView convertPoint: NSMakePoint (NSMidX (strip), NSMidY (strip)) toView: nil];
  /* Where the strip would be on the other side. */
  NSPoint mirror = [scrollView convertPoint: NSMakePoint (NSMaxX (bounds) - NSMidX (strip) + NSMinX (bounds), NSMidY (strip))
                                     toView: nil];
  NSBitmapImageRep *rep;
  NSInteger x, y, minX = NSIntegerMax, maxX = NSIntegerMin;
  NSUInteger before;

  QuirkProbeMoveMouse (window, away);
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 1.6]];
  before = scrollView->entered;
  QuirkProbeMoveMouse (window, mirror);
  QuirkProbeMoveMouse (window, away);
  *staleCount += scrollView->entered - before;
  [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: 1.6]];
  before = scrollView->entered;
  QuirkProbeMoveMouse (window, over);
  [window display];
  *enteredCount += scrollView->entered - before;
  rep = QuirkProbeRender (scrollView);
  {
    /* Slider and trough: pixels in the strip that differ from the strip's
       own column 0 / last column background, by more than 30. */
    NSUInteger bg[3], px[3];

    QuirkProbePixelAt (rep, (NSInteger)NSMidX (bounds), (NSInteger)NSMidY (strip), bg);
    for (y = (NSInteger)NSMinY (strip) + 8; y < (NSInteger)NSMaxY (strip) - 8; y++)
      for (x = (NSInteger)NSMinX (strip); x < (NSInteger)NSMaxX (strip); x++)
        {
          QuirkProbePixelAt (rep, x, y, px);
          if (labs ((NSInteger)(px[0] + px[1] + px[2]) - (NSInteger)(bg[0] + bg[1] + bg[2])) > 30)
            {
              minX = MIN (minX, x);
              maxX = MAX (maxX, x);
            }
        }
  }
  QuirkProbeMoveMouse (window, away);
  return minX <= maxX ? maxX - minX + 1 : 0;
}

- (void) checkOverlayLeftHover
{
  NSString *names[3] = { @"right", @"left", @"left by origin" };
  NSMutableArray *parts = [NSMutableArray array];
  BOOL ok = YES;
  int side;

  if ([[NSUserDefaults standardUserDefaults] objectForKey: @"GnomeThemeOverlayScrollbars"] != nil
    && [[NSUserDefaults standardUserDefaults] boolForKey: @"GnomeThemeOverlayScrollbars"] == NO)
    {
      [self skip: @"overlay-left-hover" detail: @"GnomeThemeOverlayScrollbars is NO"];
      return;
    }
  for (side = 0; side < 3; side++)
    {
      NSWindow *window = [self windowWithFrame: NSMakeRect (60, 200, 360, 200)
                                         title: [NSString stringWithFormat: @"Probe Hover %@", names[side]]];
      QuirkProbeLeftStripScrollView *scrollView = AUTORELEASE ([[QuirkProbeLeftStripScrollView alloc]
        initWithFrame: NSMakeRect (10, 10, 280, 180)]);
      NSView *document = AUTORELEASE ([[NSView alloc] initWithFrame: NSMakeRect (0, 0, 280, 1000)]);
      NSString *phases[3] = { @"laid out", @"resized", @"tiled 3x" };
      int phase;

      scrollView->keepRight = (side == 0);
      scrollView->byOrigin = (side == 2);
      [scrollView setHasVerticalScroller: YES];
      [scrollView setBorderType: NSBezelBorder];
      [document setAutoresizingMask: NSViewWidthSizable];
      [scrollView setDocumentView: document];
      [[window contentView] addSubview: scrollView];
      [window orderFront: nil];
      [scrollView tile];
      [window display];
      for (phase = 0; phase < 3; phase++)
        {
          NSUInteger enteredCount = 0, staleCount = 0;
          NSInteger width;

          if (phase == 1)
            {
              [scrollView setFrameSize: NSMakeSize (330, 180)];
              [window display];
            }
          else if (phase == 2)
            {
              [scrollView tile];
              [scrollView tile];
              [scrollView tile];
              [window display];
            }
          width = [self overlayHoverWidth: scrollView window: window entered: &enteredCount stale: &staleCount];
          [parts addObject: [NSString stringWithFormat: @"%@ %@ (strip %@): entered %lu, at the other side %lu, slider %ld px",
            names[side], phases[phase], NSStringFromRect ([[scrollView verticalScroller] frame]),
            (unsigned long)enteredCount, (unsigned long)staleCount, (long)width]];
          if (enteredCount != 1 || staleCount != 0 || width < 7)
            ok = NO;
        }
      [window orderOut: nil];
    }
  if (ok)
    [self pass: @"overlay-left-hover" detail: [parts componentsJoinedByString: @"; "]];
  else
    [self fail: @"overlay-left-hover" detail: [parts componentsJoinedByString: @"; "]];
}

/* A window manager asked to close a header-bar window (Alt+F4) kills the
   app unless the window lists WM_DELETE_WINDOW, which libs-back lists only
   for windows it decorates. The theme lists it for closable windows and
   only then lets the window manager close them; a window that can't be
   closed gets neither. Ordered out and in again, as libs-back sets
   WM_PROTOCOLS anew each time. */
- (void) checkWindowManagerClose
{
  Class theme = NSClassFromString (@"GnomeTheme");
  NSUInteger styles[2] = { NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask,
                           NSTitledWindowMask | NSResizableWindowMask };
  NSString *wanted[2] = { @"WM_DELETE_WINDOW yes, close yes", @"WM_DELETE_WINDOW no, close no" };
  NSString *states[2];
  NSWindow *window;
  BOOL ok = YES;
  int i;

  if (QuirkProbeDrawsDecorations () == NO)
    {
      [self skip: @"wm-close" detail: @"the window manager draws the decorations"];
      return;
    }
  if ([theme respondsToSelector: @selector(windowManagerCloseStateForWindow:)] == NO)
    {
      [self skip: @"wm-close" detail: @"no +[GnomeTheme windowManagerCloseStateForWindow:]"];
      return;
    }
  for (i = 0; i < 2; i++)
    {
      window = [[NSWindow alloc] initWithContentRect: NSMakeRect (40, 40, 300, 200)
                                           styleMask: styles[i]
                                             backing: NSBackingStoreBuffered
                                               defer: NO];
      [window orderFront: nil];
      [window orderOut: nil];
      [window orderFront: nil];
      states[i] = [theme windowManagerCloseStateForWindow: window];
      if (states[i] == nil)
        {
          states[i] = @"(no X window)";
        }
      ok = ok && [states[i] isEqualToString: wanted[i]];
      [window orderOut: nil];
      RELEASE (window);
    }
  if (ok)
    {
      [self pass: @"wm-close" detail: [NSString stringWithFormat: @"closable: %@; not closable: %@",
                                                states[0], states[1]]];
    }
  else
    {
      [self fail: @"wm-close" detail: [NSString stringWithFormat: @"closable: %@ (want %@); not closable: %@ (want %@)",
                                                states[0], wanted[0], states[1], wanted[1]]];
    }
}

/* The window types the theme gives windows, as GTK's
   (_NET_WM_WINDOW_TYPE, plugins-themes-Adwaita#15). The probe's display
   has no window manager to set them for, so this asks the theme what it
   would set; run-mutter-check.sh reads one off a window. */
- (void) checkWindowTypes
{
  Class theme = NSClassFromString (@"GnomeTheme");
  Class panelClass = NSClassFromString (@"GSTTPanel");
  NSPopUpButton *popUp;
  NSWindow *toolTip, *alert;
  NSMenu *barMenu = nil;
  NSEnumerator *enumerator;
  NSMenuItem *item;
  NSString *wantedBarMenu, *detail;
  NSString *types[6];
  NSString *wanted[6];
  BOOL ok = YES;
  int i;

  if ([theme respondsToSelector: @selector(windowTypeForWindow:)] == NO || panelClass == Nil)
    {
      [self skip: @"window-types" detail: @"no +[GnomeTheme windowTypeForWindow:] or GSTTPanel"];
      return;
    }
  toolTip = [[panelClass alloc] initWithContentRect: NSMakeRect (0, 0, 100, 25)
                                          styleMask: NSBorderlessWindowMask
                                            backing: NSBackingStoreRetained
                                              defer: YES];
  popUp = [[NSPopUpButton alloc] initWithFrame: NSMakeRect (0, 0, 120, 30) pullsDown: NO];
  [popUp addItemWithTitle: @"One"];
  alert = NSGetAlertPanel (@"Title", @"Message", @"OK", nil, nil);
  enumerator = [[[NSApp mainMenu] itemArray] objectEnumerator];
  while (barMenu == nil && (item = [enumerator nextObject]) != nil)
    {
      barMenu = [item submenu];
    }
  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle)
    {
      wantedBarMenu = @"(libs-back's)";
    }
  else if (QuirkProbeUsesPrimaryMenu ())
    {
      wantedBarMenu = @"_NET_WM_WINDOW_TYPE_POPUP_MENU";
    }
  else
    {
      wantedBarMenu = @"_NET_WM_WINDOW_TYPE_DROPDOWN_MENU";
    }

  types[0] = [theme windowTypeForWindow: toolTip];
  wanted[0] = @"_NET_WM_WINDOW_TYPE_TOOLTIP";
  types[1] = [theme windowTypeForWindow: [[[popUp menu] menuRepresentation] window]];
  wanted[1] = @"_NET_WM_WINDOW_TYPE_POPUP_MENU";
  types[2] = [theme windowTypeForWindow: [[barMenu menuRepresentation] window]];
  wanted[2] = wantedBarMenu;
  types[3] = [theme windowTypeForWindow: alert];
  wanted[3] = @"_NET_WM_WINDOW_TYPE_DIALOG";
  types[4] = [theme windowTypeForWindow: [[GSDragView sharedDragView] window]];
  wanted[4] = @"_NET_WM_WINDOW_TYPE_DND";
  types[5] = [theme windowTypeForWindow: _controlsWindow];
  wanted[5] = @"(libs-back's)";
  for (i = 0; i < 6; i++)
    {
      if (types[i] == nil)
        {
          types[i] = @"(libs-back's)";
        }
      ok = ok && [types[i] isEqualToString: wanted[i]];
    }
  detail = [NSString stringWithFormat: @"tool tip %@, pop-up button's menu %@, menu bar's menu %@ (want %@), "
    @"alert %@, drag image %@, window %@",
    types[0], types[1], types[2], wanted[2], types[3], types[4], types[5]];
  if (ok)
    {
      [self pass: @"window-types" detail: detail];
    }
  else
    {
      [self fail: @"window-types" detail: detail];
    }
  NSReleaseAlertPanel (alert);
  RELEASE (popUp);
  RELEASE (toolTip);
}

/* A view rect in points, from the bottom-left (the tab bar isn't
   flipped), as a pixel rect from the top-left of a bitmap at `px` pixels a
   point of a view `height` points high. */
static NSRect
QuirkProbeScaledRect (NSRect r, CGFloat px, CGFloat height)
{
  return NSMakeRect (NSMinX (r) * px, (height - NSMaxY (r)) * px, NSWidth (r) * px, NSHeight (r) * px);
}

/* Whether `area` has a pixel at least `contrast` from
   `base` (the sum of the channels' differences). */
static BOOL
QuirkProbeInkIn(NSBitmapImageRep *rep, NSRect area, const NSUInteger base[3], long contrast)
{
  NSInteger x, y;
  NSUInteger rgb[3];

  for (y = NSMinY (area); y < NSMaxY (area); y++)
    {
      for (x = NSMinX (area); x < NSMaxX (area); x++)
        {
          QuirkProbePixelAt (rep, x, y, rgb);
          if (labs ((long)rgb[0] - (long)base[0]) + labs ((long)rgb[1] - (long)base[1])
              + labs ((long)rgb[2] - (long)base[2]) >= contrast)
            {
              return YES;
            }
        }
    }
  return NO;
}

/* The window tab bar (#63), as libadwaita 1.7's AdwTabBar measured from
   Reference/AdwaitaTabBar/adwaita_tab_bar.py: a 40pt bar in the window's
   colour; 34pt tabs, 6pt in from the ends and 5pt apart; the selected tab
   filled with the foreground at 10% (#e6e6e7 light, #39393c dark); a 1px
   separator at 15% between unselected tabs (#dbdbde, #434346), 50% in
   high contrast (#949497, #909092), where the selected tab has a 1px
   outline at 50% instead; a close button on the selected (and hovered)
   tab only. The bar comes from the shared tabbing code the theme builds
   in, through Apple's NSWindow tabbing API. */
- (void) checkWindowTabs
{
  typedef NSView *(*BarFunction)(NSWindow *);
  BarFunction barFor = (BarFunction)dlsym (RTLD_DEFAULT, "GSWindowTabBarViewForWindow");
  NSColor *windowColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  BOOL dark = [windowColor redComponent] < 0.5;
  BOOL highContrast = [[NSUserDefaults standardUserDefaults] boolForKey: @"ProbeHighContrast"];
  NSWindow *windows[3];
  NSView *bar;
  NSBitmapImageRep *rep;
  NSRect t0, t1, t2, close0, close1;
  NSUInteger background[3], fill[3], edge[3], separator[3];
  unsigned int wantBar, wantFill, wantSeparator;
  NSInteger y, separatorX;
  CGFloat px;
  BOOL heightOK, colourOK, outlineOK, separatorOK, closeOK, closeShown, closeHidden;
  NSString *style;
  int i;

  if (barFor == NULL || [NSWindow instancesRespondToSelector: @selector(addTabbedWindow:ordered:)] == NO)
    {
      [self fail: @"window-tabs" detail: @"the tabbing code isn't in the theme (no GSWindowTabBarViewForWindow)"];
      return;
    }
  for (i = 0; i < 3; i++)
    {
      windows[i] = [self windowWithFrame: NSMakeRect (80 + 20 * i, 80, 500, 200)
                                   title: [NSString stringWithFormat: @"Probe Tab %d", i + 1]];
      [windows[i] setTabbingIdentifier: @"QuirkProbeTabs"];
    }
  [windows[0] orderFront: nil];
  [windows[0] addTabbedWindow: windows[1] ordered: NSWindowAbove];
  [windows[1] addTabbedWindow: windows[2] ordered: NSWindowAbove];
  [[windows[0] tabGroup] setSelectedWindow: windows[0]];
  bar = barFor (windows[0]);
  if (bar == nil || [bar numberOfTabs] != 3)
    {
      [self fail: @"window-tabs" detail: [NSString stringWithFormat: @"no bar with three tabs (bar %@)", bar]];
      for (i = 0; i < 3; i++)
        {
          [windows[i] orderOut: nil];
        }
      return;
    }
  [windows[0] display];
  rep = QuirkProbeRender (bar);
  t0 = [bar rectForTabAtIndex: 0];
  t1 = [bar rectForTabAtIndex: 1];
  t2 = [bar rectForTabAtIndex: 2];
  close0 = [bar closeButtonRectForTabAtIndex: 0];
  close1 = [bar closeButtonRectForTabAtIndex: 1];
  /* The bitmap is in device pixels at a scale factor; tab rects are in
     points. */
  px = [rep pixelsWide] / NSWidth ([bar bounds]);
  y = (NSInteger)(NSHeight ([bar bounds]) / 2.0 * px);

  /* Height and layout. */
  heightOK = fabs (NSHeight ([bar frame]) - 40.0) < 0.01
    && fabs (NSMinX (t0) - 6.0) < 0.01 && fabs (NSMinX (t1) - NSMaxX (t0) - 5.0) < 0.01;

  /* Colours: the bar's background between the last tab and "+" is the
     gap; the selected tab's inside a little in from its left edge; its
     edge pixel; the separator between tabs 2 and 3. */
  QuirkProbePixelAt (rep, (NSInteger)((NSMaxX (t2) + 2) * px), y, background);
  QuirkProbePixelAt (rep, (NSInteger)((NSMinX (t0) + 12) * px), y, fill);
  QuirkProbePixelAt (rep, (NSInteger)ceil (NSMinX (t0) * px), y, edge);
  separatorX = (NSInteger)floor ((NSMinX (t2) - 2.5) * px);
  QuirkProbePixelAt (rep, separatorX, y, separator);
  if (dark)
    {
      wantBar = 0x222226;
      wantFill = 0x39393c;
      wantSeparator = highContrast ? 0x909092 : 0x434346;
    }
  else
    {
      wantBar = 0xfafafb;
      wantFill = 0xe6e6e7;
      wantSeparator = highContrast ? 0x949497 : 0xdbdbde;
    }
  colourOK = QuirkProbeNear (background, wantBar, 3) && QuirkProbeNear (fill, wantFill, 3);
  separatorOK = QuirkProbeNear (separator, wantSeparator, 6);
  /* The outline is at 50%, as the high contrast separator. */
  outlineOK = highContrast
    ? QuirkProbeNear (edge, wantSeparator, 14)
    : (labs ((long)edge[0] - (long)fill[0]) <= 3 && labs ((long)edge[2] - (long)fill[2]) <= 3);

  /* The close button: the selected tab's has its X; the unselected tab's
     rect is empty and nothing is drawn where the button would be. */
  closeShown = NSIsEmptyRect (close0) == NO
    && QuirkProbeInkIn (rep, QuirkProbeScaledRect (NSInsetRect (close0, 6, 6), px, NSHeight ([bar bounds])), fill, 150);
  closeHidden = NSIsEmptyRect (close1)
    && QuirkProbeInkIn (rep, NSMakeRect ((NSMaxX (t1) - 22) * px, y - 6 * px, 12 * px, 12 * px), background, 150) == NO;
  closeOK = closeShown && closeHidden;
  for (i = 0; i < 3; i++)
    {
      [windows[i] orderOut: nil];
    }

  style = highContrast ? (dark ? @"high contrast dark" : @"high contrast") : (dark ? @"dark" : @"light");
  if (heightOK)
    {
      [self pass: @"window-tabs-height" detail: [NSString stringWithFormat: @"bar %.0fpt, first tab at %.0f, spacing %.0f",
        NSHeight ([bar frame]), NSMinX (t0), NSMinX (t1) - NSMaxX (t0)]];
    }
  else
    {
      [self fail: @"window-tabs-height" detail: [NSString stringWithFormat: @"bar %.0fpt (want 40), first tab at %.0f (want 6), spacing %.0f (want 5)",
        NSHeight ([bar frame]), NSMinX (t0), NSMinX (t1) - NSMaxX (t0)]];
    }
  {
    NSString *detail = [NSString stringWithFormat: @"%@: bar %@ (want %@), selected %@ (want %@), its edge %@ (%@), separator %@ (want %@)",
      style, QuirkProbeHex (background), [NSString stringWithFormat: @"#%06x", wantBar], QuirkProbeHex (fill), [NSString stringWithFormat: @"#%06x", wantFill],
      QuirkProbeHex (edge), highContrast ? @"want a 50% outline" : @"want no outline",
      QuirkProbeHex (separator), [NSString stringWithFormat: @"#%06x", wantSeparator]];

    if (colourOK && separatorOK && outlineOK)
      {
        [self pass: @"window-tabs-colours" detail: detail];
      }
    else
      {
        [self fail: @"window-tabs-colours" detail: detail];
      }
  }
  {
    NSString *detail = [NSString stringWithFormat: @"selected tab's close button %@, unselected tab's %@",
      closeShown ? @"drawn" : @"missing", closeHidden ? @"hidden" : @"shown"];

    if (closeOK)
      {
        [self pass: @"window-tabs-close" detail: detail];
      }
    else
      {
        [self fail: @"window-tabs-close" detail: detail];
      }
  }
}

/* Window tabs, phase 2 (#65). A dragged tab is AdwTabBar's
   tab:selected:active: the foreground at 19% over the bar (nearly twice
   the selected tab's 10%), opaque, with its close button. A scroll fade is
   42pt: the bar's colour, opaque for 6pt at the edge, then fading out
   linearly over 36pt. */
/* A tab with no close button (neither selected nor hovered) gives its
   title the tab's whole width, less 8pt each side, as AdwTab does: a
   126pt tab shows "Document 3.txt" in full. The title used to keep room
   for a close button at each end, and was cut to "Doc…". */
- (void) checkWindowTabTitleWidth
{
  GSTheme *theme = [GSTheme theme];
  NSString *title = @"Document 3.txt";
  NSWindow *window;
  NSImage *canvas;
  NSBitmapImageRep *rep;
  NSRect tabRect = NSMakeRect (0, 0, 126, 40);
  NSDictionary *attributes = [NSDictionary dictionaryWithObject: [NSFont systemFontOfSize: 0]
                                                         forKey: NSFontAttributeName];
  CGFloat full = [title sizeWithAttributes: attributes].width;
  NSColor *background;
  NSUInteger savedBackground = QuirkProbeInkBackground;
  QuirkProbeInk ink;
  NSString *detail;

  if ([NSWindow instancesRespondToSelector: @selector(tab)] == NO
    || [theme respondsToSelector: @selector(drawWindowTab:inRect:state:window:)] == NO)
    {
      [self fail: @"window-tab-title-width" detail: @"the tabbing code isn't in the theme"];
      return;
    }
  window = [self windowWithFrame: NSMakeRect (80, 80, 300, 100) title: title];
  background = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];
  canvas = AUTORELEASE ([[NSImage alloc] initWithSize: tabRect.size]);
  [canvas lockFocus];
  [background set];
  NSRectFill (tabRect);
  [(id)theme drawWindowTab: [(id)window tab] inRect: tabRect state: 0 window: window];
  rep = AUTORELEASE ([[NSBitmapImageRep alloc] initWithFocusedViewRect: tabRect]);
  [canvas unlockFocus];
  QuirkProbeInkBackground = (NSUInteger)floor (([background redComponent] + [background greenComponent]
                                                + [background blueComponent]) * 255.0 + 0.5);
  ink = QuirkProbeMeasureIn (rep, QuirkProbeIsInk, NSMakeRect (0, 0, NSWidth (tabRect), NSHeight (tabRect)));
  QuirkProbeInkBackground = savedBackground;
  detail = [NSString stringWithFormat: @"\"%@\" in a 126pt tab with no close button: ink %ldpt wide, "
    @"the whole title %.0fpt", title, (long)ink.width, full];
  if (ink.width >= full - 4.0)
    {
      [self pass: @"window-tab-title-width" detail: detail];
    }
  else
    {
      [self fail: @"window-tab-title-width" detail: detail];
    }
}

/* #845 item 5: the hovered, pressed and close-button states, set on the
   bar as the pointer would (its ivars, by key), at any scale. The fills
   are libadwaita's alpha(currentColor, …) over the bar: measured against
   the bar and the selected tab (0.10), so the check needs no colour table
   per style: hover 0.07, pressed 0.16; a close button's hover circle is
   0.07 more over the tab's own fill. */
static double
QuirkProbeTabStep (const NSUInteger at[3], const NSUInteger bar[3], const double unit[3])
{
  double best = 0.0, weight = 0.0;
  int c;

  /* The channel with the largest bar-to-foreground distance decides. */
  for (c = 0; c < 3; c++)
    if (fabs (unit[c]) > weight)
      {
        weight = fabs (unit[c]);
        best = ((double)at[c] - (double)bar[c]) / unit[c];
      }
  return best;
}

- (void) setTabBar: (NSView *)bar hovered: (NSInteger)hovered pressed: (NSInteger)pressed
      closeHovered: (BOOL)closeHovered closePressed: (BOOL)closePressed
{
  [bar setValue: [NSNumber numberWithInteger: hovered] forKey: @"_hoveredTab"];
  [bar setValue: [NSNumber numberWithInteger: pressed] forKey: @"_pressedTab"];
  [bar setValue: [NSNumber numberWithBool: closeHovered] forKey: @"_closeHovered"];
  [bar setValue: [NSNumber numberWithBool: closePressed] forKey: @"_closePressed"];
  [bar setNeedsDisplay: YES];
  [[bar window] display];
}

- (void) checkWindowTabStates
{
  typedef NSView *(*BarFunction)(NSWindow *);
  BarFunction barFor = (BarFunction)dlsym (RTLD_DEFAULT, "GSWindowTabBarViewForWindow");
  NSWindow *windows[3];
  NSView *bar = nil;
  NSBitmapImageRep *rep;
  NSRect t0, t1, close;
  NSUInteger barRGB[3], selected[3], at[3];
  double unit[3], hover, pressed, closeOnSelected, closeOnHovered, closePressed;
  CGFloat px, sh, y;
  NSInteger i;
  BOOL ok;
  NSString *detail;

  if (barFor == NULL || [NSWindow instancesRespondToSelector: @selector(addTabbedWindow:ordered:)] == NO)
    {
      [self fail: @"window-tabs-states" detail: @"the tabbing code isn't in the theme"];
      return;
    }
  for (i = 0; i < 3; i++)
    {
      windows[i] = [self windowWithFrame: NSMakeRect (80 + 20 * i, 80, 500, 200)
                                   title: [NSString stringWithFormat: @"Probe States %ld", (long)i + 1]];
      [windows[i] setTabbingIdentifier: @"QuirkProbeStateTabs"];
    }
  [windows[0] makeKeyAndOrderFront: nil];
  [windows[0] addTabbedWindow: windows[1] ordered: NSWindowAbove];
  [windows[1] addTabbedWindow: windows[2] ordered: NSWindowAbove];
  [[windows[0] tabGroup] setSelectedWindow: windows[0]];
  bar = barFor (windows[0]);
  NS_DURING
    {
      [self setTabBar: bar hovered: -1 pressed: -1 closeHovered: NO closePressed: NO];
    }
  NS_HANDLER
    {
      bar = nil;
    }
  NS_ENDHANDLER
  if (bar == nil)
    {
      [self fail: @"window-tabs-states" detail: @"no bar, or its hover state can't be set"];
      for (i = 0; i < 3; i++)
        [windows[i] orderOut: nil];
      return;
    }

  /* Reference: the bar and the selected tab, nothing hovered. */
  rep = QuirkProbeRender (bar);
  px = [rep pixelsWide] / NSWidth ([bar bounds]);
  sh = NSHeight ([bar bounds]);
  t0 = [bar rectForTabAtIndex: 0];
  t1 = [bar rectForTabAtIndex: 1];
  y = sh / 2.0 * px;
  QuirkProbePixelAt (rep, (NSInteger)((NSMaxX ([bar rectForTabAtIndex: 2]) + 2) * px), (NSInteger)y, barRGB);
  QuirkProbePixelAt (rep, (NSInteger)((NSMinX (t0) + 12) * px), (NSInteger)y, selected);
  for (i = 0; i < 3; i++)
    unit[i] = ((double)selected[i] - (double)barRGB[i]) / 0.10;   /* foreground - bar */

  /* Tab 2 hovered, then pressed: its inside, clear of the title. */
  [self setTabBar: bar hovered: 1 pressed: -1 closeHovered: NO closePressed: NO];
  rep = QuirkProbeRender (bar);
  QuirkProbePixelAt (rep, (NSInteger)((NSMinX (t1) + 12) * px), (NSInteger)y, at);
  hover = QuirkProbeTabStep (at, barRGB, unit);
  [self setTabBar: bar hovered: 1 pressed: 1 closeHovered: NO closePressed: NO];
  rep = QuirkProbeRender (bar);
  QuirkProbePixelAt (rep, (NSInteger)((NSMinX (t1) + 12) * px), (NSInteger)y, at);
  pressed = QuirkProbeTabStep (at, barRGB, unit);

  /* The close button's hover circle: below its centre, off the cross's
     arms (4 pt), inside the 12 pt radius. On the selected tab, on a
     hovered one, and pressed on the selected one. */
  [self setTabBar: bar hovered: 0 pressed: -1 closeHovered: YES closePressed: NO];
  close = [bar closeButtonRectForTabAtIndex: 0];
  rep = QuirkProbeRender (bar);
  QuirkProbePixelAt (rep, (NSInteger)(NSMidX (close) * px), (NSInteger)((sh - NSMidY (close) + 8) * px), at);
  closeOnSelected = QuirkProbeTabStep (at, barRGB, unit);
  [self setTabBar: bar hovered: 0 pressed: 0 closeHovered: YES closePressed: YES];
  rep = QuirkProbeRender (bar);
  QuirkProbePixelAt (rep, (NSInteger)(NSMidX (close) * px), (NSInteger)((sh - NSMidY (close) + 8) * px), at);
  closePressed = QuirkProbeTabStep (at, barRGB, unit);
  [self setTabBar: bar hovered: 1 pressed: -1 closeHovered: YES closePressed: NO];
  close = [bar closeButtonRectForTabAtIndex: 1];
  rep = QuirkProbeRender (bar);
  if (NSIsEmptyRect (close))
    closeOnHovered = -1.0;
  else
    {
      QuirkProbePixelAt (rep, (NSInteger)(NSMidX (close) * px), (NSInteger)((sh - NSMidY (close) + 8) * px), at);
      closeOnHovered = QuirkProbeTabStep (at, barRGB, unit);
    }
  [self setTabBar: bar hovered: -1 pressed: -1 closeHovered: NO closePressed: NO];
  [self saveWindow: windows[0] named: @"window-tabs-states"];
  for (i = 0; i < 3; i++)
    [windows[i] orderOut: nil];

  /* Wanted, as fractions of the way from the bar to the foreground:
     hover 0.07, pressed 0.16, close hover on the selected tab
     0.10 + 0.07 × 0.90 = 0.163, pressed 0.10 + 0.16 × 0.90 = 0.244, on a
     hovered tab 0.07 + 0.07 × 0.93 = 0.135. ±0.015 (about 3 levels). */
  ok = fabs (hover - 0.07) <= 0.015 && fabs (pressed - 0.16) <= 0.015
    && fabs (closeOnSelected - 0.163) <= 0.015 && fabs (closePressed - 0.244) <= 0.015
    && fabs (closeOnHovered - 0.135) <= 0.015;
  detail = [NSString stringWithFormat: @"bar %@, selected %@; steps from the bar to the foreground: hover %.3f (want 0.070), "
    @"pressed %.3f (want 0.160), close hover on the selected tab %.3f (want 0.163), close pressed %.3f (want 0.244), "
    @"close hover on a hovered tab %.3f (want 0.135); %g px/pt",
    QuirkProbeHex (barRGB), QuirkProbeHex (selected), hover, pressed, closeOnSelected, closePressed, closeOnHovered, px];
  if (ok)
    [self pass: @"window-tabs-states" detail: detail];
  else
    [self fail: @"window-tabs-states" detail: detail];
}

- (void) checkWindowTabsDragAndFade
{
  typedef NSView *(*BarFunction)(NSWindow *);
  BarFunction barFor = (BarFunction)dlsym (RTLD_DEFAULT, "GSWindowTabBarViewForWindow");
  GSTheme *theme = [GSTheme theme];
  NSWindow *windows[3];
  NSView *bar;
  NSBitmapImageRep *rep;
  NSRect t0, t1, close1;
  NSUInteger barRGB[3], selected[3], dragged[3];
  NSInteger y, i;
  CGFloat slotX, px;
  double selectedStep, draggedStep;
  BOOL dragOK, closeOK;
  NSImage *canvas;
  NSBitmapImageRep *fadeRep;
  NSUInteger atEdge[3], inner[3], middle[3], outside[3], fadeBar[3];
  CGFloat fadeWidth;
  BOOL fadeOK;
  NSString *detail;

  if (barFor == NULL || [NSWindow instancesRespondToSelector: @selector(addTabbedWindow:ordered:)] == NO)
    {
      [self fail: @"window-tabs-drag" detail: @"the tabbing code isn't in the theme"];
      return;
    }
  for (i = 0; i < 3; i++)
    {
      windows[i] = [self windowWithFrame: NSMakeRect (80 + 20 * i, 80, 500, 200)
                                   title: [NSString stringWithFormat: @"Probe Drag %ld", (long)i + 1]];
      [windows[i] setTabbingIdentifier: @"QuirkProbeDragTabs"];
    }
  [windows[0] orderFront: nil];
  [windows[0] addTabbedWindow: windows[1] ordered: NSWindowAbove];
  [windows[1] addTabbedWindow: windows[2] ordered: NSWindowAbove];
  [[windows[0] tabGroup] setSelectedWindow: windows[0]];
  bar = barFor (windows[0]);
  slotX = (bar != nil) ? NSMinX ([bar rectForTabAtIndex: 1]) : 0.0;
  /* Tab 2 as the bar has it while the pointer drags it. */
  NS_DURING
    {
      [bar setValue: [NSNumber numberWithBool: YES] forKey: @"_dragging"];
      [bar setValue: [NSNumber numberWithUnsignedInteger: 1] forKey: @"_dragIndex"];
      [bar setValue: [NSNumber numberWithBool: NO] forKey: @"_dragDetached"];
      /* Its slot kept, taken 40pt right, over the third tab. */
      [bar setValue: [NSNumber numberWithUnsignedInteger: 1] forKey: @"_dragSlot"];
      [bar setValue: [NSNumber numberWithDouble: slotX + 40.0] forKey: @"_dragX"];
    }
  NS_HANDLER
    {
      bar = nil;
    }
  NS_ENDHANDLER
  if (bar == nil)
    {
      [self fail: @"window-tabs-drag" detail: @"no bar, or its drag state can't be set"];
      for (i = 0; i < 3; i++)
        {
          [windows[i] orderOut: nil];
        }
      return;
    }
  [bar setNeedsDisplay: YES];
  [windows[0] display];
  rep = QuirkProbeRender (bar);
  t0 = [bar rectForTabAtIndex: 0];
  t1 = [bar rectForTabAtIndex: 1];
  close1 = [bar closeButtonRectForTabAtIndex: 1];
  px = [rep pixelsWide] / NSWidth ([bar bounds]);
  y = (NSInteger)(NSHeight ([bar bounds]) / 2.0 * px);
  QuirkProbePixelAt (rep, (NSInteger)((NSMaxX ([bar rectForTabAtIndex: 2]) + 2) * px), y, barRGB);
  QuirkProbePixelAt (rep, (NSInteger)((NSMinX (t0) + 12) * px), y, selected);
  QuirkProbePixelAt (rep, (NSInteger)((NSMinX (t1) + 12) * px), y, dragged);
  [self saveWindow: windows[0] named: @"window-tabs-drag"];
  [bar setValue: [NSNumber numberWithBool: NO] forKey: @"_dragging"];
  for (i = 0; i < 3; i++)
    {
      [windows[i] orderOut: nil];
    }
  selectedStep = (double)((long)selected[0] - (long)barRGB[0]);
  draggedStep = (double)((long)dragged[0] - (long)barRGB[0]);
  dragOK = fabs (selectedStep) >= 8 && fabs (draggedStep - 1.9 * selectedStep) <= 4.0;
  closeOK = NSIsEmptyRect (close1) == NO
    && QuirkProbeInkIn (rep, QuirkProbeScaledRect (NSInsetRect (close1, 6, 6), px, NSHeight ([bar bounds])), dragged, 150);
  detail = [NSString stringWithFormat: @"bar %@, selected %@, dragged %@ (red %+.0f against the selected's %+.0f; want 1.9 times); "
    @"dragged tab's close button %@",
    QuirkProbeHex (barRGB), QuirkProbeHex (selected), QuirkProbeHex (dragged), draggedStep, selectedStep,
    closeOK ? @"drawn" : @"missing"];
  if (dragOK && closeOK)
    {
      [self pass: @"window-tabs-drag" detail: detail];
    }
  else
    {
      [self fail: @"window-tabs-drag" detail: detail];
    }

  /* The fade at the end edge, over red, from x 0 to 100: 42pt from 58. */
  fadeWidth = [(id)theme windowTabBarScrollFadeWidthForWindow: windows[0]];
  canvas = AUTORELEASE ([[NSImage alloc] initWithSize: NSMakeSize (100, 34)]);
  [canvas lockFocus];
  [[NSColor colorWithCalibratedRed: 1.0 green: 0.0 blue: 0.0 alpha: 1.0] set];
  NSRectFill (NSMakeRect (0, 0, 100, 34));
  [(id)theme drawWindowTabBarScrollFadeInRect: NSMakeRect (100 - fadeWidth, 0, fadeWidth, 34)
                                         edge: NSMaxXEdge
                                       window: windows[0]];
  fadeRep = AUTORELEASE ([[NSBitmapImageRep alloc] initWithFocusedViewRect: NSMakeRect (0, 0, 100, 34)]);
  [canvas unlockFocus];
  {
    NSColor *barColor = [[NSColor windowBackgroundColor] colorUsingColorSpaceName: NSCalibratedRGBColorSpace];

    fadeBar[0] = (NSUInteger)floor ([barColor redComponent] * 255.0 + 0.5);
    fadeBar[1] = (NSUInteger)floor ([barColor greenComponent] * 255.0 + 0.5);
    fadeBar[2] = (NSUInteger)floor ([barColor blueComponent] * 255.0 + 0.5);
  }
  QuirkProbePixelAt (fadeRep, 99, 17, atEdge);
  QuirkProbePixelAt (fadeRep, 95, 17, inner);
  QuirkProbePixelAt (fadeRep, 100 - 6 - 18, 17, middle);
  QuirkProbePixelAt (fadeRep, 100 - (NSInteger)fadeWidth - 1, 17, outside);
  /* Green goes from the bar's at the edge to 0 (red) where the fade ends. */
  fadeOK = fabs (fadeWidth - 42.0) < 0.01
    && labs ((long)atEdge[1] - (long)fadeBar[1]) <= 2 && labs ((long)inner[1] - (long)fadeBar[1]) <= 2
    && labs ((long)middle[1] - (long)fadeBar[1] / 2) <= 12
    && outside[0] > 240 && outside[1] < 10;
  detail = [NSString stringWithFormat: @"%.0fpt (want 42); green %lu at the edge and %lu 5pt in (bar %lu), "
    @"%lu halfway along the fade (want about %lu), %lu just outside it (want 0)",
    fadeWidth, (unsigned long)atEdge[1], (unsigned long)inner[1], (unsigned long)fadeBar[1],
    (unsigned long)middle[1], (unsigned long)(fadeBar[1] / 2), (unsigned long)outside[1]];
  if (fadeOK)
    {
      [self pass: @"window-tabs-fade" detail: detail];
    }
  else
    {
      [self fail: @"window-tabs-fade" detail: detail];
    }
}

- (void) checkFirstWindows: (NSTimer *)timer
{
  /* -ProbeOnly dialog-ownership: Trellis dialogs' dim, who owns it. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"dialog-ownership"])
    {
      [self checkDialogOverlayOwnership];
      [self finish];
      return;
    }
  /* -ProbeOnly dialog-redraw: a dialog's dim when part of the window repaints. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"dialog-redraw"])
    {
      [self checkDialogDimPartialRedraw];
      [self checkDialogDimSameWindow];
      [self checkDialogDimLifetime];
      [self checkDialogDimPanelMoved];
      [self checkDialogDimGuard];
      [self finish];
      return;
    }
  /* -ProbeOnly dialog-nesting: direct display nested across siblings and
     windows, a dialog ending or an exception inside a draw, a resize. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"dialog-nesting"])
    {
      [self checkDialogDimDirectNesting];
      [self finish];
      return;
    }
  /* -ProbeOnly dialog-gaps: nesting, clipping, direct display, corners
     that follow content, and theme teardown (last: it switches themes). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"dialog-gaps"])
    {
      [self checkDialogDimNestedClipped];
      [self checkDialogDimDirectDisplay];
      [self checkDialogDimCornersFollowContent];
      [self checkDialogDimSchemeSwitch];
      [self checkDialogDimThemeTeardown];
      [self finish];
      return;
    }
  /* -ProbeOnly overlay-sides: the overlay slider on a right and a left strip. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"overlay-sides"])
    {
      [self checkOverlayScrollers];
      [self checkOverlayScrollerSides];
      [self checkOverlayLeftCursor];
      [self checkOverlayLeftHover];
      [self finish];
      return;
    }
  /* -ProbeOnly popup-keys: arrows in an open pop-up (F-M1). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"menubar-long"])
    {
      [self checkMenuBarLong];
      [self finish];
      return;
    }
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"popup-keys"])
    {
      [self checkPopUpKeys];
      [self checkPopUpKeysScrolled];
      [self checkPopUpKeysMouseOpened];
      [self checkPopUpKeysLong];
      [self checkPopUpKeysLongDeep];
      [self finish];
      return;
    }
  /* -ProbeOnly menu-keys: keys and the ☰ menu (with -GnomeThemeMenuStyle primary). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"menu-keys"])
    {
      [self checkMenuKeys];
      [self finish];
      return;
    }
  /* -ProbeOnly menu-ticks: ☰'s ticked items (with -GnomeThemeMenuStyle primary). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"menu-ticks"])
    {
      [self checkPrimaryMenuTicks];
      [self checkPrimaryMenuTickStates];
      [self finish];
      return;
    }
  /* -ProbeOnly context-return: a context menu's item chosen with Return. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"context-return"])
    {
      [self checkContextMenuReturn];
      [self finish];
      return;
    }
  /* -ProbeOnly menu-state: ☰'s copies as an action's sender (with -GnomeThemeMenuStyle primary). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"menu-state"])
    {
      [self checkPrimaryMenuStateSync];
      [self finish];
      return;
    }
  /* -ProbeOnly primary-long: a long ☰ walked by keys (with -GnomeThemeMenuStyle primary). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"primary-long"])
    {
      [self checkPrimaryMenuLong];
      [self finish];
      return;
    }
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"file-chooser"])
    {
      [self checkFileChooser];
      return;
    }
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"print-dialog"])
    {
      [self checkPrintDialog];
      return;
    }
  /* -ProbeOnly lists-demo: for screenshots beside GTK's (#66). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"lists-demo"])
    {
      [self showListsDemo];
      return;
    }
  /* -ProbeOnly popover-demo: for screenshots beside GTK's (#74). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"popover-demo"])
    {
      [self showPopoverDemo];
      return;
    }
  /* -ProbeOnly lists: libadwaita's lists alone (#66). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"lists"])
    {
      [self checkDropDownList];
  [self checkDropDownEmpty];
      [self checkSourceList];
      [self finish];
      return;
    }
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"menu-timing"])
    {
      [self checkMenuTiming];
      return;
    }
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"scroller-drag"])
    {
      [self checkScrollerDrag];
      return;
    }
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"context-menu"])
    {
      [self checkContextMenu];
      return;
    }
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"context-menu-demo"])
    {
      [self showContextMenuDemo];
      return;
    }
  /* -ProbeOnly live-settings: GNOME's settings changed while the probe
     runs (make check-live-settings). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"live-settings"])
    {
      [self checkLiveSettings];
      [self finish];
      return;
    }
  /* -ProbeOnly hidpi-fonts: the font hinting at GSScaleFactor 2 and 1
     (make check-hidpi). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"hidpi-fonts"])
    {
      [self checkHiDPIFontHinting];
      [self checkWindowEdgeAtScale];
      [self finish];
      return;
    }
  /* -ProbeOnly overlay-content-size: #139 alone. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"overlay-content-size"])
    {
      [self checkOverlayContentSize];
      [self finish];
      return;
    }
  /* -ProbeOnly accent: GNOME's accent at launch (make check-live-settings). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"accent"])
    {
      [self checkAccentAtLaunch];
      [self finish];
      return;
    }
  /* -ProbeOnly forced-scheme: a per-app light or dark scheme over
     GNOME's (make check-color-scheme). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"forced-scheme"])
    {
      [self checkForcedColorScheme];
      [self finish];
      return;
    }
  /* -ProbeOnly text-scaling, for the runs with GNOME's Large Text
     (make check-text-scaling). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"text-scaling"])
    {
      [self checkTextScaling];
      [self finish];
      return;
    }
  /* -ProbeOnly nib-metrics, for the runs with -GnomeThemeMetrics set
     (make check-nib-metrics). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"nib-metrics"])
    {
      [self checkNibMetrics];
      [self finish];
      return;
    }
  /* -ProbeOnly window-tabs: the window tab bar's checks alone, for runs
     at a scale factor and in each style. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"window-tabs"])
    {
      [self checkWindowTabs];
      [self checkWindowTabsDragAndFade];
      [self checkWindowTabTitleWidth];
      [self checkWindowTabStates];
      [self finish];
      return;
    }
  /* -ProbeOnly toolbar-visibility: the animated toolbar show and hide. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"toolbar-visibility"])
    {
      [self checkToolbarVisibilityAnimation];
      [self finish];
      return;
    }
  /* -ProbeOnly toolbar-overflow: the » menu by visibilityPriority, in a
     window's toolbar and (with the theme's decorations) the header bar. */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"toolbar-overflow"])
    {
      [self checkToolbarPriorityOverflow];
      [self checkHeaderBarToolbarPriorityOverflow];
      [self finish];
      return;
    }
  /* -ProbeOnly header-bar: the header bar's checks alone, for the dark and
     high contrast runs (the other checks assume the light palette). */
  if ([[[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOnly"] isEqualToString: @"header-bar"])
    {
      [self checkHeaderBar];
  [self checkHeaderBarToolbar];
  [self checkHeaderBarToolbarItemClick];
  [self checkHeaderBarToolbarItemDrag];
  [self checkHeaderBarToolbarAutosave];
  [self checkHeaderBarAutosaveCycles];
  [self checkHeaderBarAutosaveModeChange];
  [self checkHeaderBarAutosaveStrings];
  [self checkHeaderBarDocumentTitle];
  [self checkHeaderBarSubtitle];
  [self checkHeaderBarToolbarLive];
  [self checkHeaderBarToolbarPriorityOverflow];
      [self checkSegmentedSelection];
      [self checkSegmentDrawLeak];
      [self checkSegmentSeparator];
      [self checkSegmentedDisabled];
      [self checkHeaderBarSegmentedDisabled];
      [self checkMenuSeparatorAndShortcut];
      [self checkTemplateImages];
  [self checkOverlayScrollers];
  [self checkOverlayScrollerSides];
  [self checkOverlayLeftCursor];
  [self checkOverlayLeftHover];
  [self checkOverlayToggleWhileHidden];
  [self checkOverlayContentSize];
  [self checkOverlayScrollerCursor];
  [self checkAutohiddenScrollerCursor];
  [self checkSwitch];
  [self checkControlColors];
  [self checkAccentButtons];
  [self checkAccentYields];
  [self checkSliderKnob];
  [self checkScrollViewFrame];
  [self checkPopUpChevron];
  [self checkTableBackground];
  [self checkContentBackground];
  [self checkPaletteLookup];
  [self checkTableSelection];
  [self checkPopUpMenuArrowImage];
  [self checkPopUpTitleTruncation];
  [self checkPopUpDisabled];
  [self checkSubmenuAtScreenEdge];
  [self checkSubmenuLinesUpWithItem];
  [self checkSortIndicator];
  [self checkSortIndicatorNarrow];
  [self checkDropDownComboFocus];
  [self checkBrowserTitles];
  [self checkBrowserLists];
  [self checkBrowserSelection];
  [self checkShapedButtons];
  [self checkFlatButtons];
  [self checkEditableComboWeight];
  [self checkComboSeparator];
  [self checkBoxes];
  [self checkColumnHeaderColours];
  [self checkDimLabelOpacity];
  [self checkLevelAndActivity];
  [self checkProgressFill];
  [self checkSliderTickMarks];
  [self checkSplitViewDividers];
  [self checkBottomTabs];
  [self checkBorderlessPopUp];
  [self checkImageFrames];
  [self checkRulerMarks];
  [self checkPopUpArchivedArrow];
  [self checkBrowserScrollerBezel];
  [self checkBrowserTitleRepaints];
  [self checkPanelIcons];
  [self checkTrellisIconTemplates];
  [self checkImageButtonSize];
  [self checkAboutPanel];
  [self checkTintedImageReps];
  [self checkMenuHoverTextColor];
  [self checkSearchPlaceholderFocused];
  [self checkFocusedEntryRepaints];
  [self checkStringValueWhileTyping];
  [self checkPopoverPanel];
  [self checkAutohideTileSettles];
  [self checkWindowTabs];
  [self checkWindowTabsDragAndFade];
  [self checkWindowTabTitleWidth];
  [self checkDropDownList];
  [self checkDropDownEmpty];
  [self checkSourceList];
      [self finish];
      return;
    }
  [self saveWindow: _controlsWindow named: @"controls"];
  [self saveWindow: _toolbarWindow named: @"toolbar"];
  [self saveWindow: _tableWindow named: @"tables"];
  [self checkThemeDomain];
  [self checkTextWidth];
  [self checkTextScaling];
  [self checkImageFreeButton];
  [self checkShortcutLabels];
  [self checkCustomBackgroundField];
  [self checkFieldEditorOnPixels];
  [self checkSecureBullets];
  [self checkInlineMenuRow];
  [self checkSizedButtons];
  [self checkFixedButtons];
  [self checkSteppers];
  [self checkColorWell];
  [self checkColorWellEdge];
  [self checkDestructiveButtons];
  [self checkRealDestructiveFlag];
  [self checkThemeImages2x];
  [self checkLabels];
  [self checkToolbar];
  [self checkTables];
  [self checkMenuBar];
  [self checkMenuBarClick];
  [self checkToolbarEdges];
  [self checkToolbarEdgeFallbackControl];
  [self checkToolbarHover];
  [self checkPopUpButton];
  [self checkPopUpClick];
  [self checkPopUpListKeepsSize];
  [self checkButtonFocusRing];
  [self checkFocusVisiblePerWindow];
  [self checkControlHeights];
  [self checkCheckboxGap];
  [self checkTableDensity];
  [self checkTabView];
  [self checkToolbarDisplayMode];
  [self checkToolbarRowHeight];
  [self checkToolbarViewItemWidth];
  [self checkToolbarPriorityOverflow];
  [self checkSegmentedSelection];
  [self checkSegmentDrawLeak];
  [self checkSegmentSeparator];
      [self checkSegmentedDisabled];
      [self checkHeaderBarSegmentedDisabled];
  [self checkMenuSeparatorAndShortcut];
  [self checkApplicationMenuPosition];
  [self checkMenuBarOverflow];
  [self checkCocoaApplicationMenu];
  [self checkGormControls];
  [self checkMetricsMode];
  [self checkNibMetrics];
  [self checkPrimaryMenu];
  [self checkHeaderBar];
  [self checkHeaderBarToolbar];
  [self checkHeaderBarToolbarItemClick];
  [self checkHeaderBarToolbarItemDrag];
  [self checkHeaderBarToolbarAutosave];
  [self checkHeaderBarAutosaveCycles];
  [self checkHeaderBarAutosaveModeChange];
  [self checkHeaderBarAutosaveStrings];
  [self checkHeaderBarDocumentTitle];
  [self checkHeaderBarSubtitle];
  [self checkHeaderBarToolbarLive];
  [self checkHeaderBarToolbarPriorityOverflow];
  [self checkFonts];
  [self checkToolTip];
  [self checkHiddenWindows];
  [self checkWindowTypes];
  [self checkWindowManagerClose];
  [self checkTemplateImages];
  [self checkOverlayScrollers];
  [self checkOverlayScrollerSides];
  [self checkOverlayLeftCursor];
  [self checkOverlayLeftHover];
  [self checkOverlayToggleWhileHidden];
  [self checkOverlayContentSize];
  [self checkOverlayScrollerCursor];
  [self checkAutohiddenScrollerCursor];
  [self checkSwitch];
  [self checkControlColors];
  [self checkAccentButtons];
  [self checkAccentYields];
  [self checkSliderKnob];
  [self checkScrollViewFrame];
  [self checkPopUpChevron];
  [self checkTableBackground];
  [self checkContentBackground];
  [self checkPaletteLookup];
  [self checkTableSelection];
  [self checkPopUpMenuArrowImage];
  [self checkPopUpTitleTruncation];
  [self checkPopUpDisabled];
  [self checkSubmenuAtScreenEdge];
  [self checkSubmenuLinesUpWithItem];
  [self checkSortIndicator];
  [self checkSortIndicatorNarrow];
  [self checkDropDownComboFocus];
  [self checkBrowserTitles];
  [self checkBrowserLists];
  [self checkBrowserSelection];
  [self checkShapedButtons];
  [self checkFlatButtons];
  [self checkEditableComboWeight];
  [self checkComboSeparator];
  [self checkBoxes];
  [self checkColumnHeaderColours];
  [self checkDimLabelOpacity];
  [self checkLevelAndActivity];
  [self checkProgressFill];
  [self checkSliderTickMarks];
  [self checkSplitViewDividers];
  [self checkBottomTabs];
  [self checkBorderlessPopUp];
  [self checkImageFrames];
  [self checkRulerMarks];
  [self checkPopUpArchivedArrow];
  [self checkBrowserScrollerBezel];
  [self checkBrowserTitleRepaints];
  [self checkPanelIcons];
  [self checkTrellisIconTemplates];
  [self checkImageButtonSize];
  [self checkAboutPanel];
  [self checkTintedImageReps];
  [self checkMenuHoverTextColor];
  [self checkSearchPlaceholderFocused];
  [self checkFocusedEntryRepaints];
  [self checkStringValueWhileTyping];
  [self checkPopoverPanel];
  [self checkAutohideTileSettles];
  [self checkWindowTabs];
  [self checkWindowTabsDragAndFade];
  [self checkWindowTabTitleWidth];
  [self checkDropDownList];
  [self checkDropDownEmpty];
  [self checkSourceList];
  [self checkDialogOverlayOwnership];
  [self checkDialogDimPartialRedraw];
  [self checkDialogDimSameWindow];
  [self checkDialogDimLifetime];
  [self checkDialogDimPanelMoved];
  [self checkDialogDimGuard];
  [self checkDialogDimDirectNesting];

  /* Auxiliary windows made after launch: a Settings window, a window whose
     delegate turns the menu bar off, and a Preferences window whose
     delegate keeps it. */
  _latePrefsWindow = [self windowWithFrame: NSMakeRect (800, 560, 200, 80) title: @"Settings\u2026"];
  [_latePrefsWindow makeKeyAndOrderFront: nil];
  _optOutWindow = [self windowWithFrame: NSMakeRect (800, 680, 200, 80) title: @"Inspector"];
  [_optOutWindow setDelegate: self];
  [_optOutWindow makeKeyAndOrderFront: nil];
  _optInWindow = [self windowWithFrame: NSMakeRect (1020, 560, 200, 80) title: @"Preferences"];
  [_optInWindow setDelegate: self];
  [_optInWindow makeKeyAndOrderFront: nil];

  _lateWindow = [self windowWithFrame: NSMakeRect (480, 560, 300, 100) title: @"QuirkProbe Late Window"];
  [_lateWindow makeKeyAndOrderFront: nil];
  [self after: QuirkProbeSettleDelay perform: @selector(checkLateWindow:)];
}

/* The menu bar answer for the windows the probe is the delegate of. */
- (BOOL) windowShouldShowMenuBar: (NSWindow *)window
{
  return window != _optOutWindow;
}

/* GNOME apps keep their menus out of auxiliary windows. */
- (void) checkAuxiliaryWindowMenus
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSString *detail = [NSString stringWithFormat: @"menu bar on: Preferences at launch %@, Settings… later %@, "
    @"delegate says no %@, Preferences whose delegate says yes %@",
    [_launchPrefsWindow menu] == mainMenu ? @"yes" : @"no",
    [_latePrefsWindow menu] == mainMenu ? @"yes" : @"no",
    [_optOutWindow menu] == mainMenu ? @"yes" : @"no",
    [_optInWindow menu] == mainMenu ? @"yes" : @"no"];

  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle)
    {
      [self skip: @"auxiliary-window-no-menu" detail: @"needs -NSMenuInterfaceStyle NSWindows95InterfaceStyle"];
    }
  else if ([_launchPrefsWindow menu] == nil && [_latePrefsWindow menu] == nil
    && [_optOutWindow menu] == nil && [_optInWindow menu] == mainMenu)
    {
      [self pass: @"auxiliary-window-no-menu" detail: detail];
    }
  else
    {
      [self fail: @"auxiliary-window-no-menu" detail: detail];
    }
}

- (void) checkLateWindow: (NSTimer *)timer
{
  [self checkAuxiliaryWindowMenus];
  [self saveWindow: _launchPrefsWindow named: @"preferences-window"];
  NSMenu *mainMenu = [NSApp mainMenu];

  [self saveWindow: _lateWindow named: @"late-window"];
  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", nil) != NSWindows95InterfaceStyle)
    {
      [self skip: @"late-window-menu" detail: @"needs -NSMenuInterfaceStyle NSWindows95InterfaceStyle"];
    }
  else if ([_controlsWindow menu] != mainMenu)
    {
      [self fail: @"late-window-menu" detail: @"the first window has no menu either"];
    }
  else if ([_lateWindow menu] == mainMenu)
    {
      [self pass: @"late-window-menu" detail: @"a window created after launch shows the main menu"];
    }
  else
    {
      [self fail: @"late-window-menu" detail: @"a window created after launch has no menu"];
    }
  [self after: 0.1 perform: @selector(runAlert:)];
}

- (void) runAlert: (NSTimer *)timer
{
  NSAlert *alert = [[NSAlert alloc] init];

  [alert setMessageText: @"Remove this library?"];
  [alert setInformativeText: _alertText];
  [alert addButtonWithTitle: @"Remove"];
  [alert addButtonWithTitle: @"Cancel"];
  /* The alert runs a modal loop; the check fires inside it. */
  [self after: QuirkProbeSettleDelay perform: @selector(checkAlert:) mode: NSModalPanelRunLoopMode];
  [alert runModal];
  RELEASE (alert);
  [self finish];
}

- (void) checkAlert: (NSTimer *)timer
{
  NSWindow *panel = [NSApp modalWindow];
  NSView *text = QuirkProbeFindText ([panel contentView], _alertText);

  [self saveWindow: panel named: @"alert"];
  if (text == nil)
    {
      [self fail: @"alert-informative-text-wraps" detail: @"informative text view not found"];
    }
  else
    {
      [self checkLabel: text ident: @"alert-informative-text-wraps" lineHeight: [self lineHeight]];
    }
  [self checkAlertLayout: panel];
  /* With the header bar, an alert has none (as AdwAlertDialog): a 1pt
     border round its content, and it can still take the keyboard (it
     isn't key here: the late window is, on a display without a window
     manager). */
  if (QuirkProbeDrawsDecorations ())
    {
      NSView *frameView = [[panel contentView] superview];
      CGFloat top = QuirkProbeTopGap (frameView, [[panel contentView] frame]);
      NSString *detail = [NSString stringWithFormat: @"content %gpt from the top, %@ buttons, %@",
        top, [QuirkProbeWindowButtons (frameView) count] > 0 ? @"with" : @"no",
        [panel canBecomeKeyWindow] ? @"can become key" : @"can't become key"];

      if (top == 1 && [QuirkProbeWindowButtons (frameView) count] == 0 && [panel canBecomeKeyWindow])
        [self pass: @"header-bar-alert" detail: detail];
      else
        [self fail: @"header-bar-alert" detail: detail];
    }
  /* -stopModal takes effect when the modal loop next handles an event. */
  [NSApp stopModal];
  [NSApp postEvent: [NSEvent otherEventWithType: NSApplicationDefined
                                       location: NSZeroPoint
                                  modifierFlags: 0
                                      timestamp: 0
                                   windowNumber: [panel windowNumber]
                                        context: nil
                                        subtype: 0
                                          data1: 0
                                          data2: 0]
           atStart: NO];
  [self after: 1.0 perform: @selector(forceEndAlert:) mode: NSModalPanelRunLoopMode];
}

/* Laid out like AdwAlertDialog: no icon or line, the heading centred, the
   buttons one row of equal widths with the default (Remove) at the right. */
- (void) checkAlertLayout: (NSWindow *)panel
{
  NSEnumerator *enumerator = [[[panel contentView] subviews] objectEnumerator];
  NSView *view;
  NSButton *remove = nil, *cancel = nil;
  NSUInteger visibleIcons = 0, visibleLines = 0;
  NSTextField *heading = (NSTextField *)QuirkProbeFindText ([panel contentView], @"Remove this library?");
  QuirkProbeInk headingInk = { 0 };
  CGFloat leftGap = 0.0, rightGap = 0.0;
  BOOL centred = NO;
  NSString *detail;

  while ((view = [enumerator nextObject]) != nil)
    {
      if ([view isHidden])
        {
          continue;
        }
      if ([view isKindOfClass: [NSBox class]])
        {
          visibleLines++;
        }
      else if ([view isKindOfClass: [NSButton class]])
        {
          NSString *title = [(NSButton *)view title];

          if ([title isEqualToString: @"Remove"])
            remove = (NSButton *)view;
          else if ([title isEqualToString: @"Cancel"])
            cancel = (NSButton *)view;
          else if ([(NSButton *)view isBordered] == NO)
            visibleIcons++;
        }
    }
  /* Measured from the drawing, not -alignment: libs-gui after 0.32 numbers
     NSTextAlignment differently, so the constants this probe was built with
     may mean another alignment to the libs-gui it runs with. */
  if (heading != nil)
    {
      headingInk = QuirkProbeTextInk (heading);
      leftGap = headingInk.minX;
      rightGap = NSWidth ([heading bounds]) - headingInk.minX - headingInk.width;
      centred = headingInk.count > 0 && fabs (leftGap - rightGap) <= 3.0;
    }
  detail = [NSString stringWithFormat: @"%lu icons, %lu lines; Remove %@, Cancel %@; heading %@ (ink %.0f from the left, %.0f from the right)",
    (unsigned long)visibleIcons, (unsigned long)visibleLines,
    NSStringFromRect ([remove frame]), NSStringFromRect ([cancel frame]),
    centred ? @"centred" : @"not centred", leftGap, rightGap];
  if (remove != nil && cancel != nil && visibleIcons == 0 && visibleLines == 0
    && NSWidth ([remove frame]) == NSWidth ([cancel frame])
    && NSMinY ([remove frame]) == NSMinY ([cancel frame])
    && NSMinX ([remove frame]) > NSMaxX ([cancel frame])
    && centred)
    {
      [self pass: @"alert-adwaita-layout" detail: detail];
    }
  else
    {
      [self fail: @"alert-adwaita-layout" detail: detail];
    }
}

/* Fallback when -stopModal hasn't ended the alert (seen with the default
   theme). */
- (void) forceEndAlert: (NSTimer *)timer
{
  if ([NSApp modalWindow] != nil)
    {
      [NSApp abortModal];
    }
}

- (void) finish
{
  printf ("SUMMARY pass=%lu fail=%lu known=%lu skip=%lu\n",
          (unsigned long)_passed, (unsigned long)_failed,
          (unsigned long)_known, (unsigned long)_skipped);
  fflush (stdout);
  exit (_failed > 255 ? 255 : (int)_failed);
}

#pragma mark Application delegate

- (void) applicationDidFinishLaunching: (NSNotification *)notification
{
  NSString *output = [[NSUserDefaults standardUserDefaults] stringForKey: @"ProbeOutput"];
  NSBundle *themeBundle = [[GSTheme theme] bundle];

  if ([output length] > 0)
    {
      ASSIGN (_outputDirectory, output);
      [[NSFileManager defaultManager] createDirectoryAtPath: output
                                withIntermediateDirectories: YES
                                                 attributes: nil
                                                      error: NULL];
    }
  printf ("THEME %s\n", themeBundle ? [[themeBundle bundlePath] UTF8String] : "(default)");
  printf ("THEMECLASS %s\n", [NSStringFromClass ([[GSTheme theme] class]) UTF8String]);
  fflush (stdout);

  [self buildWindows];
  [self after: QuirkProbeSettleDelay perform: @selector(checkFirstWindows:)];
}

@end
