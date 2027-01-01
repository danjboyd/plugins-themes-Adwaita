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

/* GNOME's primary menu instead of a menu bar (GnomeThemeMenuStyle =
   "primary"). The window's menu bar becomes a single ☰ button: in the
   header bar when the theme draws one (GnomeThemeHeaderBar.m), otherwise at
   the end of the toolbar when the window shows one (the toolbar is narrowed
   to make room), otherwise alone in a slim bar styled like a toolbar. Clicking it
   shows a copy of the main menu: its menus, then the application menu's
   items (About, Preferences, Quit), as GNOME's primary menu orders them.
   The app's menu itself is untouched, so key equivalents, validation and
   Services keep working; the copy is made each time it opens, so it shows
   the menu as it is then. */

#include <math.h>
#import "../GnomeTheme.h"
#import "../Settings/GnomeThemeMetrics.h"

#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <objc/runtime.h>

/* libadwaita header bar buttons: 34px, with 6px to the window's edge. */
static const CGFloat GnomeThemePrimaryButtonSize = 34.0;
static const CGFloat GnomeThemePrimaryButtonMargin = 6.0;
/* The bar that holds the button when there's no toolbar. */
static const CGFloat GnomeThemePrimaryBarHeight = 40.0;

/* On a window: the menu bar height it was given (see -menuHeightForWindow:).
   On a toolbar view: its ☰ button. */
static char GnomeThemePrimaryBarHeightKey;
static char GnomeThemePrimaryToolbarButtonKey;

@interface NSWindow (GnomeThemePrimaryMenuPrivate)
- (id) windowView;
- (void) _setMenu: (NSMenu *)menu;
@end

@interface NSView (GnomeThemePrimaryMenuDecoration)
- (void) addMenuView: (NSMenuView *)menuView;
- (NSMenuView *) removeMenuView;
- (void) updateRects;
@end

/* An app's window delegate can say whether the window shows the menu bar
   (and, in the primary menu style, ☰). */
@interface NSObject (GnomeThemeMenuBar)
- (BOOL) windowShouldShowMenuBar: (NSWindow *)window;
@end

@interface NSToolbar (GnomeThemePrimaryMenuPrivate)
- (NSView *) _toolbarView;
@end

BOOL
GnomeThemeUsesPrimaryMenu(void)
{
  NSString *style = [[NSUserDefaults standardUserDefaults] stringForKey: @"GnomeThemeMenuStyle"];
  id declared = [[[NSBundle mainBundle] infoDictionary] objectForKey: @"GnomeThemeMenuStyle"];

  /* The user's default, then the app's own choice in its Info.plist, then
     GNOME's: a GNOME app keeps its menus in the primary menu (☰), with no
     menu bar. */
  if (style == nil && [declared isKindOfClass: [NSString class]])
    {
      style = declared;
    }

  return style == nil || [style caseInsensitiveCompare: @"menubar"] != NSOrderedSame;
}

static BOOL
GnomeThemeWindowShowsToolbar(NSWindow *window)
{
  NSToolbar *toolbar = [window toolbar];

  return toolbar != nil && [toolbar isVisible];
}

/* The height of the bar that holds the ☰: none when the header bar or the
   toolbar holds it. */
static CGFloat
GnomeThemePrimaryBarHeightForWindow(NSWindow *window)
{
  if (GnomeThemeUsesHeaderBar () || GnomeThemeWindowShowsToolbar (window))
    {
      return 0.0;
    }
  return GnomeThemePrimaryBarHeight;
}

/* -[NSMenuItem copy] copies the state images too, and a copied default
   checkmark no longer counts as the default one (it's told by identity), so
   it was drawn as the stock black image. The copies use the originals'. */
static void
GnomeThemeShareStateImages(NSMenuItem *item, NSMenuItem *copy)
{
  NSArray *items = [[item submenu] itemArray];
  NSArray *copies = [[copy submenu] itemArray];
  NSUInteger i;

  [copy setOnStateImage: [item onStateImage]];
  [copy setOffStateImage: [item offStateImage]];
  [copy setMixedStateImage: [item mixedStateImage]];
  if ([items count] != [copies count])
    {
      return;
    }
  for (i = 0; i < [items count]; i++)
    {
      GnomeThemeShareStateImages ([items objectAtIndex: i], [copies objectAtIndex: i]);
    }
}

/* ☰ shows copies of the menu bar's items, and an item's action gets
   its copy as the sender. An action that sets [sender state] (a toggle,
   as many apps write) changed only the copy, so the app's own item kept
   its old state and the next ☰ showed it again. For one opening of ☰ each
   copy, submenus included, is linked to its original and the menu holding
   it. Around each action (libs-gui's will- and did-send notifications,
   posted at once before and after it) both states are read; a change the
   action made to its sender is copied to the original only when the
   original is still in that menu and its own state didn't change during
   the action (the app's change wins). Validation, disabled items (no
   action is sent) and a dismissed menu change nothing.

   Each opening has its own links. Only ☰ itself and, when Return chose an
   item, the queued run of that item hold them: the links and observers
   end when the last of those lets go, whether the item runs, is cancelled
   or ☰ opens again before it runs. */
@interface GnomeThemePrimaryMenuLink : NSObject
{
@public
  NSMenuItem *original;   /* retained */
  NSMenu *menu;           /* retained: the menu the original was in */
  NSInteger copyBefore;
  NSInteger originalBefore;
  BOOL armed;
}
@end

@implementation GnomeThemePrimaryMenuLink
- (void) dealloc
{
  RELEASE (original);
  RELEASE (menu);
  [super dealloc];
}
@end

@interface GnomeThemePrimaryMenuStateSync : NSObject
{
  NSMapTable *_links;     /* copy (retained) -> GnomeThemePrimaryMenuLink */
  NSMapTable *_copies;    /* original (retained) -> its copy (retained) */
}
- (void) linkItem: (NSMenuItem *)item toCopy: (NSMenuItem *)copy;
- (void) willSend: (NSNotification *)notification;
- (void) didSend: (NSNotification *)notification;
- (void) itemChanged: (NSNotification *)notification;
- (void) stop;
@end

/* The links of the ☰ being copied and tracked (not retained: ☰ holds
   them), or nil. */
static GnomeThemePrimaryMenuStateSync *GnomeThemePrimaryStateSync = nil;

@implementation GnomeThemePrimaryMenuStateSync

- (id) init
{
  if ((self = [super init]) != nil)
    {
      _links = RETAIN ([NSMapTable mapTableWithStrongToStrongObjects]);
      _copies = RETAIN ([NSMapTable mapTableWithStrongToStrongObjects]);
      [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(willSend:)
                                                   name: NSMenuWillSendActionNotification object: nil];
      [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(didSend:)
                                                   name: NSMenuDidSendActionNotification object: nil];
      [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(itemChanged:)
                                                   name: NSMenuDidChangeItemNotification object: nil];
    }
  return self;
}

- (void) linkItem: (NSMenuItem *)item toCopy: (NSMenuItem *)copy
{
  GnomeThemePrimaryMenuLink *link;
  NSArray *items = [[item submenu] itemArray];
  NSArray *copies = [[copy submenu] itemArray];
  NSUInteger i;

  if (item == nil || copy == nil || [item menu] == nil)
    return;
  link = AUTORELEASE ([GnomeThemePrimaryMenuLink new]);
  link->original = RETAIN (item);
  link->menu = RETAIN ([item menu]);
  [_links setObject: link forKey: copy];
  [_copies setObject: copy forKey: item];
  if ([items count] == [copies count])
    {
      for (i = 0; i < [items count]; i++)
        [self linkItem: [items objectAtIndex: i] toCopy: [copies objectAtIndex: i]];
    }
}

- (void) willSend: (NSNotification *)notification
{
  NSMenuItem *copy = [[notification userInfo] objectForKey: @"MenuItem"];
  GnomeThemePrimaryMenuLink *link = (copy != nil) ? [_links objectForKey: copy] : nil;

  if (link == nil)
    return;
  link->copyBefore = [copy state];
  link->originalBefore = [link->original state];
  link->armed = YES;
}

- (void) didSend: (NSNotification *)notification
{
  NSMenuItem *copy = [[notification userInfo] objectForKey: @"MenuItem"];
  GnomeThemePrimaryMenuLink *link = (copy != nil) ? [_links objectForKey: copy] : nil;
  NSInteger state;

  if (link == nil || link->armed == NO)
    return;
  link->armed = NO;
  state = [copy state];
  if (state != link->copyBefore
    && [link->original state] == link->originalBefore
    && [link->original menu] == link->menu
    && [link->menu indexOfItem: link->original] >= 0)
    {
      [link->original setState: state];
    }
}

/* The app changed an original while ☰ shows its copy (libs-gui's
   -itemChanged:, posted by the original's own menu): the copy takes the
   original's state, so the open ☰ shows it. Only the state; never while
   that copy's own action is being sent (-didSend: settles that). The copy
   changing posts for ☰'s menu, which holds no originals. */
- (void) itemChanged: (NSNotification *)notification
{
  NSMenu *menu = [notification object];
  NSInteger index = [[[notification userInfo] objectForKey: @"NSMenuItemIndex"] integerValue];
  NSMenuItem *original, *copy;
  GnomeThemePrimaryMenuLink *link;

  if (index < 0 || index >= [menu numberOfItems])
    return;
  original = (NSMenuItem *)[menu itemAtIndex: index];
  copy = [_copies objectForKey: original];
  link = (copy != nil) ? [_links objectForKey: copy] : nil;
  if (link == nil || link->armed || link->menu != menu)
    return;
  if ([copy state] != [original state])
    [copy setState: [original state]];
}

- (void) stop
{
  [[NSNotificationCenter defaultCenter] removeObserver: self];
  [_links removeAllObjects];
  [_copies removeAllObjects];
}

- (void) dealloc
{
  /* The last holder let go: ☰ without a chosen item, or that item's run
     (done or cancelled). */
  [[NSNotificationCenter defaultCenter] removeObserver: self];
  RELEASE (_links);
  RELEASE (_copies);
  [super dealloc];
}

@end

/* An item Return chose, queued to run once its menu has closed, with the
   links of the ☰ it came from (nil for other menus). The run loop holds
   it until it runs or is cancelled. */
@interface GnomeThemeChosenRun : NSObject
{
@public
  NSMenuItem *item;
  GnomeThemePrimaryMenuStateSync *sync;
}
@end

@implementation GnomeThemeChosenRun
- (void) dealloc
{
  RELEASE (item);
  RELEASE (sync);
  [super dealloc];
}
@end

static NSMenu *
GnomeThemeCopyPrimaryMenu(void)
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSMenu *primary = [[NSMenu alloc] initWithTitle: @""];
  NSEnumerator *enumerator = [[mainMenu itemArray] objectEnumerator];
  NSMenuItem *item;
  NSMenuItem *appItem = nil;

  while ((item = [enumerator nextObject]) != nil)
    {
      NSMenuItem *copy;

      if (GnomeThemeIsApplicationMenuItem (item))
        {
          appItem = item;
          continue;
        }
      copy = [item copy];
      GnomeThemeShareStateImages (item, copy);
      [GnomeThemePrimaryStateSync linkItem: item toCopy: copy];
      [primary addItem: copy];
      RELEASE (copy);
    }
  if ([[appItem submenu] numberOfItems] > 0)
    {
      if ([primary numberOfItems] > 0)
        {
          [primary addItem: [NSMenuItem separatorItem]];
        }
      enumerator = [[[appItem submenu] itemArray] objectEnumerator];
      while ((item = [enumerator nextObject]) != nil)
        {
          NSMenuItem *copy = [item copy];

          GnomeThemeShareStateImages (item, copy);
          [GnomeThemePrimaryStateSync linkItem: item toCopy: copy];
          [primary addItem: copy];
          RELEASE (copy);
        }
    }
  /* Copies share the originals' targets, actions and states; adding them
     links their copied submenus to the copy. */
  return AUTORELEASE (primary);
}

/* Ends menu tracking without running an item: with nothing highlighted, a
   mouse up ends it. Two are posted: libs-gui 0.32 stops at the first,
   while master (commit a84b42471) ignores a first release when the
   pointer hasn't left the first item; a spare release does nothing. They
   carry no window, which tells them from the user's. */
static BOOL GnomeThemeMenuDismissed = NO;
/* Posted releases not yet fetched: one is left over when the first ends
   tracking, and is dropped rather than reach the next menu or a window. */
static NSUInteger GnomeThemeSpareReleases = 0;
/* Each outermost menu tracking, and the one the spares were posted for. */
static NSUInteger GnomeThemeTrackingSession = 0;
static NSUInteger GnomeThemeSpareSession = 0;

static void
GnomeThemeEndMenuTracking(NSMenu *menu, NSTimeInterval timestamp)
{
  NSEvent *release;

  GnomeThemeMenuDismissed = YES;
  while (menu != nil)
    {
      [[menu menuRepresentation] setHighlightedItemIndex: -1];
      menu = [menu attachedMenu];
    }
  release = [NSEvent mouseEventWithType: NSLeftMouseUp
                               location: NSZeroPoint
                          modifierFlags: 0
                              timestamp: timestamp
                           windowNumber: 0
                                context: nil
                            eventNumber: 0
                             clickCount: 1
                               pressure: 0.0];
  [NSApp postEvent: release atStart: YES];
  [NSApp postEvent: release atStart: NO];
  GnomeThemeSpareReleases = 2;
  GnomeThemeSpareSession = GnomeThemeTrackingSession;
}

/* Keyboard navigation in an open menu, as in a GNOME popover (F-M3).
   GNUstep's menu tracking ignores keys, so a timer in the tracking mode
   takes them: every key pressed while a menu is open is the menu's.
   - Up and Down move between the items that can be chosen (not disabled,
     hidden or separators), wrapping at the ends;
   - Right or Return on a submenu's item opens it, at its first item;
     Left closes it again;
   - Return on any other item closes the menu and then runs that item,
     once, with the responder chain the menu was opened from;
   - Escape closes the whole menu and runs nothing;
   - anything else is dropped, rather than reach the window after the menu
     closes (typed text in a field, Return on the default button, a
     shortcut run late).
   The pointer takes the highlight back only when it moves: see
   GnomeThemeKeyNavActive. The menu bar itself keeps to Escape. */
static NSMenuView *GnomeThemeTrackingRootView;
/* YES from a navigation key until the pointer moves; the pointer's place
   at that key. */
static BOOL GnomeThemeKeyNavActive = NO;
static NSPoint GnomeThemeKeyNavPointer;
/* The submenu the keys opened, and the item Return chose. */
static NSMenu *GnomeThemeKeyOpenedMenu = nil;
static NSMenuItem *GnomeThemeKeyChosenItem = nil;

static BOOL
GnomeThemeMenuItemCanBeChosen (NSMenuItem *item)
{
  return item != nil && [item isSeparatorItem] == NO && [item isEnabled]
    && ([item respondsToSelector: @selector(isHidden)] == NO || [(id)item isHidden] == NO);
}

/* The next item that can be chosen from `index` in `step` direction,
   wrapping; -1 from nothing. -1 when there is none. */
static NSInteger
GnomeThemeMenuNextIndex (NSMenu *menu, NSInteger index, NSInteger step)
{
  NSInteger count = [menu numberOfItems];
  NSInteger n, i;

  if (count == 0)
    return -1;
  i = (index < 0) ? (step > 0 ? -1 : count) : index;
  for (n = 0; n < count; n++)
    {
      i = (i + step + count) % count;
      if (GnomeThemeMenuItemCanBeChosen ((NSMenuItem *)[menu itemAtIndex: i]))
        return i;
    }
  return -1;
}

/* The menu the keys act on: the deepest open one that has a highlighted
   item or that the keys opened. */
static NSMenu *
GnomeThemeKeyMenu (NSMenu *root)
{
  NSMenu *active = root;
  NSMenu *menu = [root attachedMenu];

  while (menu != nil && [[[menu menuRepresentation] window] isVisible])
    {
      /* A menu bar's open menu takes the keys before any row is
         highlighted in it, as GTK's: Down goes to its first row. */
      if (menu == GnomeThemeKeyOpenedMenu || [[menu menuRepresentation] highlightedItemIndex] >= 0
        || (active == root && [GnomeThemeTrackingRootView isHorizontal]))
        active = menu;
      menu = [menu attachedMenu];
    }
  return active;
}

/* libs-gui's, private (the csd series' long-menu scrolling; not in every
   libs-gui): brings a row of a menu taller than the screen into view. */
@protocol GnomeThemePrimaryMenuScrolling
- (void) _scrollItemToVisible: (NSInteger)index;
@end

/* A row the keys moved to: highlighted and, in a menu that scrolls,
   brought into view, as libs-gui's and F-M1's arrows in a pop-up opened
   from the keyboard do. The submenu goes first: libs-gui's scroll would
   otherwise detach it and clear the highlight. */
static void
GnomeThemeMenuHighlight (NSMenu *menu, NSInteger index)
{
  NSMenuView *view = [menu menuRepresentation];

  if ([menu attachedMenu] != nil)
    [view detachSubmenu];
  [view setHighlightedItemIndex: index];
  if (index >= 0 && [view respondsToSelector: @selector(_scrollItemToVisible:)])
    [(id<GnomeThemePrimaryMenuScrolling>)view _scrollItemToVisible: index];
}


/* The Escape or Return that closed a menu, while it's held: X11 marks no
   key-down as a repeat (libs-back), and a held key comes as key-downs, or
   key-up and key-down pairs with the same time. Its repeats and first
   key-up are dropped, so they don't reach the field, the default button
   or a modal session the menu's item opened. A fresh press goes through:
   a key-down after its key-up at another time, or after another key, the
   app losing focus, or a second with none of this key. Kept when another
   window of the app takes key: an alert the item opened must not get the
   held Return (a fresh press there before its key-up is dropped once). */
static BOOL GnomeThemeHeldKeyArmed = NO;
static unsigned short GnomeThemeHeldKeyCode = 0;
static NSTimeInterval GnomeThemeHeldKeyLast = 0;
static NSTimeInterval GnomeThemeHeldKeyUpTime = -1;
static NSTimeInterval GnomeThemeHeldKeyArmedAt = 0;

@interface GnomeThemeHeldKeyObserver : NSObject
+ (void) appResigned: (NSNotification *)notification;
@end

@implementation GnomeThemeHeldKeyObserver
+ (void) appResigned: (NSNotification *)notification
{
  GnomeThemeHeldKeyArmed = NO;
}
@end

static void
GnomeThemeArmHeldKey (NSEvent *key)
{
  static BOOL observing = NO;

  if (observing == NO)
    {
      [[NSNotificationCenter defaultCenter] addObserver: [GnomeThemeHeldKeyObserver class]
                                               selector: @selector(appResigned:)
                                                   name: NSApplicationDidResignActiveNotification
                                                 object: nil];
      observing = YES;
    }
  GnomeThemeHeldKeyArmed = YES;
  GnomeThemeHeldKeyCode = [key keyCode];
  GnomeThemeHeldKeyLast = [key timestamp];
  GnomeThemeHeldKeyUpTime = -1;
  GnomeThemeHeldKeyArmedAt = [NSDate timeIntervalSinceReferenceDate];
}

BOOL
GnomeThemeHeldMenuKeySwallows (NSEvent *event)
{
  NSEventType type = [event type];
  NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

  if (GnomeThemeHeldKeyArmed == NO || (type != NSKeyDown && type != NSKeyUp))
    return NO;
  if ([event keyCode] != GnomeThemeHeldKeyCode)
    {
      if (type == NSKeyDown)
        GnomeThemeHeldKeyArmed = NO;
      return NO;
    }
  /* Timestamps are the X server's; the timeout counts real time since
     the last of this key seen. */
  if (now - GnomeThemeHeldKeyArmedAt > 1.0)
    {
      GnomeThemeHeldKeyArmed = NO;
      return NO;
    }
  if (type == NSKeyUp)
    {
      if (GnomeThemeHeldKeyUpTime >= 0)
        {
          GnomeThemeHeldKeyArmed = NO;   /* a second key-up: it's over */
          return NO;
        }
      GnomeThemeHeldKeyUpTime = [event timestamp];
      GnomeThemeHeldKeyArmedAt = now;
      return YES;
    }
  if (GnomeThemeHeldKeyUpTime >= 0 && [event timestamp] != GnomeThemeHeldKeyUpTime)
    {
      GnomeThemeHeldKeyArmed = NO;       /* released, then pressed again */
      return NO;
    }
  GnomeThemeHeldKeyUpTime = -1;          /* a repeat (alone, or a pair's down) */
  GnomeThemeHeldKeyLast = [event timestamp];
  GnomeThemeHeldKeyArmedAt = now;
  return YES;
}

/* Handles one key pressed while `root` is tracked. YES when it ended
   tracking. */
static BOOL
GnomeThemeMenuKey (NSMenu *root, NSEvent *key)
{
  NSString *characters = [key charactersIgnoringModifiers];
  unichar c = [characters length] == 1 ? [characters characterAtIndex: 0] : 0;
  NSMenu *menu;
  NSMenuView *view;
  NSInteger index;
  NSMenuItem *item;

  if (c == 0x1b)
    {
      if ([key type] == NSKeyDown)
        GnomeThemeArmHeldKey (key);
      GnomeThemeEndMenuTracking (root, [key timestamp]);
      return YES;
    }
  if ([key type] != NSKeyDown
    || ([key modifierFlags] & (NSCommandKeyMask | NSAlternateKeyMask | NSControlKeyMask)) != 0)
    return NO;
  menu = GnomeThemeKeyMenu (root);
  view = [menu menuRepresentation];
  if ([view isHorizontal])
    return NO;
  index = [view highlightedItemIndex];
  item = (index >= 0 && index < [menu numberOfItems]) ? (NSMenuItem *)[menu itemAtIndex: index] : nil;
  switch (c)
    {
      case NSDownArrowFunctionKey:
      case NSUpArrowFunctionKey:
        {
          NSInteger step = (c == NSDownArrowFunctionKey) ? 1 : -1;
          NSInteger next;

          /* A pop-up button's list, opened by a click: the keys start
             from the chosen item and stop at the ends, as when it's
             opened from the keyboard (F-M1) and as GtkDropDown's list.
             Other menus wrap. */
          if ([menu respondsToSelector: @selector(_ownedByPopUp)] && [(id)menu _ownedByPopUp])
            {
              NSInteger count = [menu numberOfItems];

              if (index < 0 && [(id)menu respondsToSelector: @selector(_owningPopUp)])
                index = [[(id)menu _owningPopUp] indexOfSelectedItem];
              next = -1;
              if (index < 0)
                index = (step > 0) ? -1 : count;
              for (index += step; index >= 0 && index < count; index += step)
                {
                  if (GnomeThemeMenuItemCanBeChosen ((NSMenuItem *)[menu itemAtIndex: index]))
                    {
                      next = index;
                      break;
                    }
                }
              /* Nothing further: the highlight stays where it is (the
                 chosen item, shown, when nothing was highlighted yet). */
              if (next < 0 && [view highlightedItemIndex] < 0
                && [(id)menu respondsToSelector: @selector(_owningPopUp)])
                next = [[(id)menu _owningPopUp] indexOfSelectedItem];
            }
          else
            next = GnomeThemeMenuNextIndex (menu, index, step);

          if (next >= 0)
            GnomeThemeMenuHighlight (menu, next);
          if (GnomeThemeKeyOpenedMenu != nil && [GnomeThemeKeyOpenedMenu supermenu] == menu)
            GnomeThemeKeyOpenedMenu = nil;
          break;
        }
      case NSRightArrowFunctionKey:
      case NSCarriageReturnCharacter:
      case NSEnterCharacter:
      case NSNewlineCharacter:
        if (GnomeThemeMenuItemCanBeChosen (item) && [item hasSubmenu])
          {
            NSMenu *submenu = [item submenu];

            if ([menu attachedMenu] != submenu || [[[submenu menuRepresentation] window] isVisible] == NO)
              [view attachSubmenuForItemAtIndex: index];
            [[submenu menuRepresentation] setHighlightedItemIndex: GnomeThemeMenuNextIndex (submenu, -1, 1)];
            GnomeThemeKeyOpenedMenu = submenu;
          }
        else if (c != NSRightArrowFunctionKey && GnomeThemeMenuItemCanBeChosen (item))
          {
            ASSIGN (GnomeThemeKeyChosenItem, item);
            GnomeThemeArmHeldKey (key);
            GnomeThemeEndMenuTracking (root, [key timestamp]);
            return YES;
          }
        break;
      case NSLeftArrowFunctionKey:
        if (menu != root && [menu supermenu] != nil)
          {
            NSMenu *parent = [menu supermenu];
            NSInteger owner = [parent indexOfItemWithSubmenu: menu];

            /* Detaching clears the parent's highlight: its row keeps it. */
            [[parent menuRepresentation] detachSubmenu];
            [[parent menuRepresentation] setHighlightedItemIndex: owner];
            GnomeThemeKeyOpenedMenu = (parent == root) ? nil : parent;
          }
        break;
      default:
        return NO;
    }
  GnomeThemeKeyNavActive = YES;
  GnomeThemeKeyNavPointer = [NSEvent mouseLocation];
  return NO;
}

@interface GnomeThemeMenuEscape : NSObject
+ (void) closeMenuOnEscape: (NSTimer *)timer;
+ (void) runChosen: (GnomeThemeChosenRun *)run;
@end

@implementation GnomeThemeMenuEscape

+ (void) closeMenuOnEscape: (NSTimer *)timer
{
  NSMenu *root = (GnomeThemeTrackingRootView != nil) ? [GnomeThemeTrackingRootView menu] : [timer userInfo];
  NSEvent *key;

  while ((key = [NSApp nextEventMatchingMask: NSKeyDownMask | NSKeyUpMask
                                   untilDate: [NSDate distantPast]
                                      inMode: NSEventTrackingRunLoopMode
                                     dequeue: YES]) != nil)
    {
      if (GnomeThemeMenuDismissed == NO && GnomeThemeMenuKey (root, key))
        {
          [timer invalidate];
          return;
        }
    }
}

/* After the menu has closed: the item Return chose, once. */
+ (void) runChosen: (GnomeThemeChosenRun *)run
{
  NSMenu *menu = [run->item menu];
  NSInteger index = [menu indexOfItem: run->item];

  if (index >= 0)
    [menu performActionForItemAtIndex: index];
  /* Done with its ☰'s links, whoever else still holds the run. */
  [run->sync stop];
}

@end

/* libs-gui's, private (the csd series' long menus): places a menu's
   window, cutting it at the screen's edge and scrolling the rest. */
@protocol GnomeThemePrimaryMenuPlacing
- (void) _setWindowFrame: (NSRect)frame onScreen: (NSScreen *)screen slide: (BOOL)slide;
- (CGFloat) _maximumScrollOffset;
@end

/* Stands in for the screen in libs-gui's placing when the menu goes
   above its button: the same screen, its visible frame starting at the
   button's top, so libs-gui cuts the menu there and scrolls the rest. */
@interface GnomeThemeMenuRoomAbove : NSObject
{
  NSScreen *_screen;
  NSRect _visible;
}
- (id) initWithScreen: (NSScreen *)screen visibleFrame: (NSRect)visible;
- (NSRect) visibleFrame;
@end

@implementation GnomeThemeMenuRoomAbove
- (id) initWithScreen: (NSScreen *)screen visibleFrame: (NSRect)visible
{
  if ((self = [super init]) != nil)
    {
      _screen = RETAIN (screen);
      _visible = visible;
    }
  return self;
}

- (NSRect) visibleFrame
{
  return _visible;
}

- (id) forwardingTargetForSelector: (SEL)selector
{
  return _screen;
}

- (void) dealloc
{
  RELEASE (_screen);
  [super dealloc];
}
@end

void
GnomeThemeTrackMenu(NSMenu *menu, NSPoint corner, BOOL rightAligned)
{
  GnomeThemeTrackMenuUnder (menu, corner, rightAligned, NAN);
}

/* As GnomeThemeTrackMenu, for a menu opened from a button whose top is
   at `buttonTop` (screen coordinates; NAN for none): with room for less
   than three rows below and more above, the menu goes above the button,
   as a GTK popover flips, instead of sliding over it and the pointer. */
void
GnomeThemeTrackMenuUnder(NSMenu *menu, NSPoint corner, BOOL rightAligned, CGFloat buttonTop)
{
  NSMenuView *menuView = [menu menuRepresentation];
  NSWindow *menuWindow;
  NSEvent *press;
  NSRect frame;
  NSRect visible;
  NSPoint origin;

  /* Shown as a context menu is, then moved to the corner. */
  [menu displayTransient];
  menuWindow = [menuView window];
  frame = [menuWindow frame];
  origin = NSMakePoint (rightAligned ? corner.x - NSWidth (frame) : corner.x, corner.y - NSHeight (frame));
  /* Below the corner, as a GTK menu: where libs-gui can (the csd series'
     long menus), its whole height is placed there and the window cut at
     the screen's edge, the rest scrolled into view by the keys and the
     scroller; with room for less than three rows it slides up. Elsewhere
     it's moved onto the screen, as libs-gui keeps a context menu. */
  if ([menuView respondsToSelector: @selector(_setWindowFrame:onScreen:slide:)]
    && [menuView respondsToSelector: @selector(_maximumScrollOffset)])
    {
      CGFloat hidden = [menuView convertSizeToBase:
        NSMakeSize (0.0, [(id<GnomeThemePrimaryMenuPlacing>)menuView _maximumScrollOffset])].height;

      NSScreen *screen = [menuWindow screen] != nil ? [menuWindow screen] : [NSScreen mainScreen];
      NSRect room = [screen visibleFrame];
      CGFloat border = NSHeight (frame) - NSHeight ([menuWindow contentRectForFrameRect: frame]);
      CGFloat rows = ([menu numberOfItems] > 0) ? NSHeight ([menuView rectOfItemAtIndex: 0]) : 0.0;
      CGFloat minimum;

      frame.size.height += hidden;
      minimum = MIN (NSHeight (frame), 3.0 * [menuView convertSizeToBase: NSMakeSize (0.0, rows)].height + border);
      if (isnan (buttonTop) == NO && NSIsEmptyRect (room) == NO
        && corner.y - NSMinY (room) < minimum && NSMaxY (room) - buttonTop > corner.y - NSMinY (room)
        && NSMaxY (room) - buttonTop >= minimum)
        {
          /* Above: grown up from the button's top; cut at the screen's
             top, the first rows shown, if it's taller than the room. */
          GnomeThemeMenuRoomAbove *above = [[GnomeThemeMenuRoomAbove alloc]
            initWithScreen: screen
              visibleFrame: NSMakeRect (NSMinX (room), buttonTop, NSWidth (room), NSMaxY (room) - buttonTop)];

          frame.origin = NSMakePoint (origin.x, MIN (buttonTop, NSMaxY (room) - NSHeight (frame)));
          [(id<GnomeThemePrimaryMenuPlacing>)menuView _setWindowFrame: frame onScreen: (NSScreen *)above slide: NO];
          RELEASE (above);
        }
      else
        {
          frame.origin = NSMakePoint (origin.x, corner.y - NSHeight (frame));
          [(id<GnomeThemePrimaryMenuPlacing>)menuView _setWindowFrame: frame onScreen: [menuWindow screen] slide: NO];
        }
    }
  else
    {
      visible = [([menuWindow screen] != nil ? [menuWindow screen] : [NSScreen mainScreen]) visibleFrame];
      if (NSIsEmptyRect (visible) == NO)
        {
          if (origin.y < NSMinY (visible))
            origin.y = NSMinY (visible);
          if (origin.y + NSHeight (frame) > NSMaxY (visible))
            origin.y = NSMaxY (visible) - NSHeight (frame);
          if (origin.x + NSWidth (frame) > NSMaxX (visible))
            origin.x = NSMaxX (visible) - NSWidth (frame);
          if (origin.x < NSMinX (visible))
            origin.x = NSMinX (visible);
        }
      [menuWindow setFrameOrigin: origin];
    }
  /* Tracking starts from a fresh press: in libs-gui 0.32 (commit
     82717eefe) any mouse up ends menu tracking, so the release of the
     click that opened the menu would close it again. (Fixed on master by
     a84b42471, not yet released.) Between clicks the menu follows the
     pointer, submenus included. */
  press = [NSEvent mouseEventWithType: NSLeftMouseDown
                             location: [menuWindow mouseLocationOutsideOfEventStream]
                        modifierFlags: 0
                            timestamp: [[NSApp currentEvent] timestamp]
                         windowNumber: [menuWindow windowNumber]
                              context: nil
                          eventNumber: 0
                           clickCount: 1
                             pressure: 1.0];
  [menuView mouseDown: press];
  [menu closeTransient];
}

static NSView *
GnomeThemePrimaryMenuButtonIn (NSView *view);

/* F10 opens the primary menu, as in GNOME's apps. YES when `window` has
   a ☰ to open. */
BOOL
GnomeThemeOpenPrimaryMenuFromKeyboard (NSWindow *window)
{
  NSView *button = (window != nil) ? GnomeThemePrimaryMenuButtonIn ([[window contentView] superview]) : nil;

  if (button == nil || [button isHiddenOrHasHiddenAncestor] || [button window] != window)
    {
      return NO;
    }
  [button performSelector: @selector(showPrimaryMenu)];
  return YES;
}

/* The ☰ button: a flat header bar button, drawn on the toolbar's background
   with the toolbar's bottom edge, so it reads as part of the toolbar or bar
   it sits in. */
@interface GnomeThemePrimaryMenuButton : NSView
{
  NSTrackingRectTag _tracking;
  BOOL _hover;
  BOOL _pressed;
  BOOL _drawsBar;
}
- (void) setDrawsBar: (BOOL)flag;
@end

@implementation GnomeThemePrimaryMenuButton

- (id) initWithFrame: (NSRect)frame
{
  if ((self = [super initWithFrame: frame]) != nil)
    {
      _drawsBar = YES;
      [self setToolTip: @"Main Menu"];
    }
  return self;
}

- (void) setDrawsBar: (BOOL)flag
{
  _drawsBar = flag;
  [self setNeedsDisplay: YES];
}

- (NSRect) buttonRect
{
  NSRect bounds = [self bounds];

  return NSMakeRect (NSMaxX (bounds) - GnomeThemePrimaryButtonMargin - GnomeThemePrimaryButtonSize,
                     floor (NSMidY (bounds) - GnomeThemePrimaryButtonSize / 2.0),
                     GnomeThemePrimaryButtonSize, GnomeThemePrimaryButtonSize);
}

- (void) updateTracking
{
  if (_tracking != 0)
    {
      [self removeTrackingRect: _tracking];
      _tracking = 0;
    }
  if ([self window] != nil)
    {
      _tracking = [self addTrackingRect: [self buttonRect] owner: self userData: NULL assumeInside: NO];
    }
}

- (void) viewDidMoveToWindow
{
  [super viewDidMoveToWindow];
  [self updateTracking];
}

- (void) setFrame: (NSRect)frame
{
  [super setFrame: frame];
  [self updateTracking];
}

- (void) mouseEntered: (NSEvent *)event
{
  _hover = YES;
  [self setNeedsDisplay: YES];
}

- (void) mouseExited: (NSEvent *)event
{
  _hover = NO;
  [self setNeedsDisplay: YES];
}

- (void) drawRect: (NSRect)rect
{
  GSTheme *theme = [GSTheme theme];
  NSRect bounds = [self bounds];
  NSColor *background = [theme toolbarBackgroundColor];
  NSColor *textColor = [NSColor controlTextColor];
  NSRect button = [self buttonRect];

  if (_drawsBar)
    {
      [background set];
      NSRectFill (bounds);
      [[theme toolbarBorderColor] set];
      NSRectFill (NSMakeRect (NSMinX (bounds), [self isFlipped] ? NSMaxY (bounds) - 1.0 : NSMinY (bounds),
                              NSWidth (bounds), 1.0));
    }
  /* libadwaita's flat buttons: the text colour at 7% under the pointer,
     16% pressed, 6px corners (as the toolbar's buttons). */
  if (_drawsBar == NO && GnomeThemeUsesHeaderBar ())
    {
      /* In the header bar: on the window's background, dimmed with the
         title when the window isn't focused. */
      background = [NSColor windowBackgroundColor];
      textColor = GnomeThemeHeaderBarTextColor ([self window]);
    }
  if (_hover || _pressed)
    {
      NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect: button xRadius: 6.0 yRadius: 6.0];
      CGFloat fraction = _pressed ? 0.16 : 0.07;

      [[background blendedColorWithFraction: fraction ofColor: textColor] set];
      [path fill];
    }
  GnomeThemeDrawApplicationMenuIcon (button, textColor);
  if ([[self window] firstResponder] == self)
    {
      /* Drawn only while the window shows the keys (GSTheme's focus
         frame checks it). */
      [theme drawFocusFrame: button view: self];
    }
}

- (BOOL) acceptsFirstMouse: (NSEvent *)event
{
  return YES;
}

/* As GTK's menu button: it takes the keys (Tab reaches it), shows the
   ring when the keys are shown, and Space, Return or Down opens the menu.
   Not from a click: GNUstep gives a clicked view the keys when it takes
   them, which would end the editing of a field to open the menu. */
- (BOOL) acceptsFirstResponder
{
  NSEventType type = [[NSApp currentEvent] type];

  return type != NSLeftMouseDown && type != NSRightMouseDown && type != NSOtherMouseDown;
}

- (BOOL) becomeFirstResponder
{
  [self setNeedsDisplay: YES];
  return YES;
}

- (BOOL) resignFirstResponder
{
  [self setNeedsDisplay: YES];
  return YES;
}

- (void) keyDown: (NSEvent *)event
{
  NSString *keys = [event charactersIgnoringModifiers];
  unichar key = ([keys length] > 0) ? [keys characterAtIndex: 0] : 0;

  if (key == ' ' || key == '\r' || key == '\n' || key == 0x03 || key == NSDownArrowFunctionKey)
    {
      [self showPrimaryMenu];
      return;
    }
  [super keyDown: event];
}

- (void) performClick: (id)sender
{
  [self showPrimaryMenu];
}

/* Shows the primary menu under the button, right edges aligned, as
   GNOME's primary menu popover sits. */
- (void) showPrimaryMenu
{
  NSMenu *primary;
  NSRect button = [self convertRect: [self buttonRect] toView: nil];
  GnomeThemePrimaryMenuStateSync *outer = GnomeThemePrimaryStateSync;
  GnomeThemePrimaryMenuStateSync *sync = [GnomeThemePrimaryMenuStateSync new];

  GnomeThemePrimaryStateSync = sync;
  NS_DURING
    {
      primary = GnomeThemeCopyPrimaryMenu ();
      if ([primary numberOfItems] > 0)
        {
          GnomeThemeTrackMenuUnder (primary, [[self window] convertBaseToScreen: NSMakePoint (NSMaxX (button), NSMinY (button))],
                                    YES, [[self window] convertBaseToScreen: NSMakePoint (NSMaxX (button), NSMaxY (button))].y);
        }
    }
  NS_HANDLER
    GnomeThemePrimaryStateSync = outer;
    RELEASE (sync);
    [localException raise];
  NS_ENDHANDLER
  GnomeThemePrimaryStateSync = outer;
  /* An item Return chose holds the links until it has run (see
     -runChosen:); otherwise they end here. */
  RELEASE (sync);
}

/* As a GTK menu button: pressed while the pointer is on it, and the menu
   opens when the click is released there. */
- (void) mouseDown: (NSEvent *)event
{
  NSEvent *current = event;

  if (NSPointInRect ([self convertPoint: [event locationInWindow] fromView: nil], [self buttonRect]) == NO)
    {
      return;
    }
  _pressed = YES;
  [self display];
  while ([current type] != NSLeftMouseUp)
    {
      BOOL inside;

      current = [[self window] nextEventMatchingMask: NSLeftMouseUpMask | NSLeftMouseDraggedMask
                                           untilDate: [NSDate distantFuture]
                                              inMode: NSEventTrackingRunLoopMode
                                             dequeue: YES];
      inside = NSPointInRect ([self convertPoint: [current locationInWindow] fromView: nil], [self buttonRect]);
      if (inside != _pressed)
        {
          _pressed = inside;
          [self display];
        }
    }
  if (_pressed)
    {
      [self showPrimaryMenu];
    }

  _pressed = NO;
  _hover = NSPointInRect ([self convertPoint: [[self window] mouseLocationOutsideOfEventStream] fromView: nil],
                          [self buttonRect]);
  [self setNeedsDisplay: YES];
}

@end

static NSView *
GnomeThemePrimaryMenuButtonIn (NSView *view)
{
  NSEnumerator *e;
  NSView *subview;

  if ([view isKindOfClass: [GnomeThemePrimaryMenuButton class]])
    {
      return view;
    }
  e = [[view subviews] objectEnumerator];
  while ((subview = [e nextObject]) != nil)
    {
      NSView *found = GnomeThemePrimaryMenuButtonIn (subview);

      if (found != nil)
        {
          return found;
        }
    }
  return nil;
}

NSView *
GnomeThemeNewHeaderBarMenuButton(void)
{
  GnomeThemePrimaryMenuButton *button = [[GnomeThemePrimaryMenuButton alloc] initWithFrame: NSZeroRect];

  [button setDrawsBar: NO];
  return button;
}

/* The ☰ button's width in a toolbar. */
static CGFloat
GnomeThemePrimaryToolbarButtonWidth(void)
{
  return GnomeThemePrimaryButtonSize + 2.0 * GnomeThemePrimaryButtonMargin;
}

/* Puts a toolbar view's ☰ button beside it (the toolbar is narrowed to
   leave room, see -[GSToolbarView setFrame:]), or takes it away. */
static void
GnomeThemePlaceToolbarButton(NSView *toolbarView)
{
  GnomeThemePrimaryMenuButton *button = objc_getAssociatedObject (toolbarView, &GnomeThemePrimaryToolbarButtonKey);
  NSWindow *window = [toolbarView window];
  NSView *superview = [toolbarView superview];
  BOOL wanted = (window != nil && superview != nil && GnomeThemeUsesPrimaryMenu ()
                 && GnomeThemeUsesHeaderBar () == NO
                 && [window menu] != nil && GnomeThemeWindowShowsToolbar (window));
  NSRect frame = [toolbarView frame];

  if (wanted == NO)
    {
      [button removeFromSuperview];
      return;
    }
  if (button == nil)
    {
      button = AUTORELEASE ([[GnomeThemePrimaryMenuButton alloc] initWithFrame: NSZeroRect]);
      objc_setAssociatedObject (toolbarView, &GnomeThemePrimaryToolbarButtonKey, button,
                                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
  [button setFrame: NSMakeRect (NSMaxX (frame), NSMinY (frame),
                                NSMaxX ([superview bounds]) - NSMaxX (frame), NSHeight (frame))];
  [button setAutoresizingMask: NSViewMinXMargin | ([toolbarView autoresizingMask] & (NSViewMinYMargin | NSViewMaxYMargin))];
  if ([button superview] != superview)
    {
      [superview addSubview: button];
    }
  [button setNeedsDisplay: YES];
}

/* Re-lays out a window's menu bar and toolbar for the primary menu: the
   bar's height depends on whether the toolbar shows (the ☰ is in the
   toolbar then), so re-add the menu view when that changed. */
static void
GnomeThemeUpdatePrimaryMenuPlacement(NSWindow *window)
{
  NSView *windowView = [window windowView];
  NSToolbar *toolbar = [window toolbar];
  NSNumber *given = objc_getAssociatedObject (window, &GnomeThemePrimaryBarHeightKey);
  CGFloat wanted = GnomeThemePrimaryBarHeightForWindow (window);

  if ([window menu] != nil && given != nil && [given floatValue] != wanted
    && [windowView respondsToSelector: @selector(removeMenuView)])
    {
      NSMenuView *menuView = RETAIN ([windowView removeMenuView]);

      objc_setAssociatedObject (window, &GnomeThemePrimaryBarHeightKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      if (menuView != nil)
        {
          [windowView addMenuView: menuView];
        }
      RELEASE (menuView);
    }
  if (toolbar != nil && [toolbar respondsToSelector: @selector(_toolbarView)])
    {
      NSView *toolbarView = [toolbar _toolbarView];

      [toolbarView setFrame: [toolbarView frame]];
      GnomeThemePlaceToolbarButton (toolbarView);
    }
}

/* Where a context menu opens: GTK 4's popover menu has its border one
   pixel below the pointer and at its column, so the pointer is just
   outside the menu, not over its first item (measured under Mutter with a
   GtkTextView's menu, #20). libs-gui puts the corner under the pointer. */
static const CGFloat GnomeThemeContextMenuDrop = 1.0;

/* The menu window's origin for a context menu opened at `point` (screen
   coordinates): below and to the right of it, or flipped to the left
   and above where it would leave `screen`, as GTK flips a popover. */
NSPoint
GnomeThemeContextMenuOrigin(NSPoint point, NSSize size, NSRect screen)
{
  NSPoint origin = NSMakePoint (point.x, point.y - GnomeThemeContextMenuDrop - size.height);

  if (origin.x + size.width > NSMaxX (screen))
    {
      origin.x = MAX (NSMinX (screen), point.x - size.width);
    }
  if (origin.y < NSMinY (screen))
    {
      origin.y = MIN (NSMaxY (screen) - size.height, point.y + GnomeThemeContextMenuDrop);
    }
  return origin;
}

@implementation GnomeTheme (PrimaryMenu)

/* A context menu (+popUpContextMenu:withEvent:forView:, a right click):
   opened at GTK's place by the pointer, then tracked from the press as
   libs-gui does. */
- (void) rightMouseDisplay: (NSMenu *)menu forEvent: (NSEvent *)theEvent
{
  NSMenuView *menuView = [menu menuRepresentation];
  NSWindow *menuWindow;
  NSWindow *eventWindow = [theEvent window];
  NSPoint point;
  NSScreen *screen;

  if ([menuView isHorizontal])
    {
      return;
    }
  point = eventWindow != nil ? [eventWindow convertBaseToScreen: [theEvent locationInWindow]] : [NSEvent mouseLocation];
  [menu displayTransient];
  menuWindow = [menuView window];
  screen = [eventWindow screen] ?: [menuWindow screen] ?: [NSScreen mainScreen];
  [menuWindow setFrameOrigin: GnomeThemeContextMenuOrigin (point, [menuWindow frame].size, [screen visibleFrame])];
  [menuView mouseDown: theEvent];
  [menu closeTransient];
}

/* The window's menu bar: a slim bar for the ☰ when there's no toolbar, none
   when the toolbar holds it. The height is kept per window so the menu view
   is removed with the height it was added with. */
- (float) menuHeightForWindow: (NSWindow *)window
{
  NSNumber *given;

  if (GnomeThemeUsesPrimaryMenu () == NO)
    {
      return [super menuHeightForWindow: window];
    }
  given = objc_getAssociatedObject (window, &GnomeThemePrimaryBarHeightKey);
  if (given == nil)
    {
      given = [NSNumber numberWithFloat: GnomeThemePrimaryBarHeightForWindow (window)];
      objc_setAssociatedObject (window, &GnomeThemePrimaryBarHeightKey, given, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
  return [given floatValue];
}

/* Whether a window is a preferences window by its title: "Preferences" or
   "Settings", with or without an ellipsis. */
static BOOL
GnomeThemeIsPreferencesTitle(NSString *title)
{
  NSString *trimmed = [title stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceCharacterSet]];

  if ([trimmed hasSuffix: @"..."])
    {
      trimmed = [trimmed substringToIndex: [trimmed length] - 3];
    }
  else if ([trimmed hasSuffix: [NSString stringWithFormat: @"%C", (unichar)0x2026]])
    {
      trimmed = [trimmed substringToIndex: [trimmed length] - 1];
    }
  return [trimmed isEqualToString: @"Preferences"] || [trimmed isEqualToString: @"Settings"];
}

/* GNOME apps keep their menus in the main window: preferences and other
   auxiliary windows have none (plugins-themes-Adwaita#4). The window's
   delegate decides with -windowShouldShowMenuBar: when it implements it.
   Otherwise a window titled Preferences or Settings goes without, unless it
   is the app's only window that could have the menu bar. Key equivalents
   don't need the bar: NSApplication sends them to the main menu. */
static BOOL
GnomeThemeWindowHidesMenuBar(NSWindow *window)
{
  id delegate = [window delegate];
  NSEnumerator *enumerator;
  NSWindow *other;

  if ([delegate respondsToSelector: @selector(windowShouldShowMenuBar:)])
    {
      return [delegate windowShouldShowMenuBar: window] == NO;
    }
  if (GnomeThemeIsPreferencesTitle ([window title]) == NO)
    {
      return NO;
    }
  enumerator = [[NSApp windows] objectEnumerator];
  while ((other = [enumerator nextObject]) != nil)
    {
      if (other != window && [other canBecomeMainWindow]
        && GnomeThemeIsPreferencesTitle ([other title]) == NO)
        {
          return YES;
        }
    }
  return NO;
}

/* As GSTheme's, with the ☰ button added to the menu view, and the stored
   height dropped between taking the old menu view out and putting the new
   one in. The main menu isn't attached to auxiliary windows. */
- (void) setMenu: (NSMenu *)menu
       forWindow: (NSWindow *)window
{
  id windowView = [window windowView];

  if (menu != nil && menu == [NSApp mainMenu] && GnomeThemeWindowHidesMenuBar (window))
    {
      menu = nil;
    }
  if (GnomeThemeUsesPrimaryMenu () == NO)
    {
      [super setMenu: menu forWindow: window];
      return;
    }
  if ([window menu] == menu)
    {
      return;
    }
  [window _setMenu: menu];
  [windowView removeMenuView];
  objc_setAssociatedObject (window, &GnomeThemePrimaryBarHeightKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  if (menu != nil)
    {
      NSMenuView *menuView = AUTORELEASE ([[NSMenuView alloc] initWithFrame: NSZeroRect]);
      GnomeThemePrimaryMenuButton *button;

      [menuView setMenu: menu];
      [menuView setHorizontal: YES];
      [menuView setInterfaceStyle: NSWindows95InterfaceStyle];
      [windowView addMenuView: menuView];
      [menuView sizeToFit];
      if (GnomeThemeUsesHeaderBar () == NO)
        {
          button = AUTORELEASE ([[GnomeThemePrimaryMenuButton alloc] initWithFrame: [menuView bounds]]);
          [button setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
          [menuView addSubview: button];
        }
    }
  GnomeThemeUpdatePrimaryMenuPlacement (window);
  /* The header bar shows or hides its ☰ with the window's menu. */
  if (GnomeThemeUsesHeaderBar () && [windowView respondsToSelector: @selector(updateRects)])
    {
      [windowView updateRects];
    }
}

/* The menu view holds only the ☰ button, which draws the bar; the menu's
   own titles and clicks are left out. */
- (void) _overrideNSMenuViewMethod_drawRect: (NSRect)rect
{
  typedef void (*DrawIMP)(id, SEL, NSRect);
  DrawIMP originalIMP = (DrawIMP)GnomeThemeOriginalMethod (_cmd, self, [NSMenuView class]);

  if (GnomeThemeUsesPrimaryMenu () && [(NSMenuView *)self isHorizontal])
    {
      return;
    }
  if (originalIMP != NULL)
    {
      originalIMP (self, _cmd, rect);
    }
}

/* Menus open on the press, as GTK's menu bar and context menus do, and stay
   open when the press's own release lands where it started: a click opens
   a menu, a press, drag and release picks an item. libs-gui master
   (a84b42471) does this itself, ignoring that first release while nothing
   else has happened. In 0.32 any release ends menu tracking (upstream item
   8), so there the theme drops that release while menu tracking runs, as
   master would ignore it; master, which has -[NSImage isTemplate] (added
   after a84b42471, not in 0.32), is left alone. */
static NSMenuView *GnomeThemeTrackingMenuView = nil;
static NSInteger GnomeThemeTrackingFirstIndex = -1;
static BOOL GnomeThemeTrackingIgnoresRelease = NO;

/* A press outside the menus closes them and goes nowhere else, as with
   GTK's menus (GNUstep would pass it to the window under it, and master
   may keep the menu open if the pointer jumped there). The outermost menu
   view tracking, and whether the press's release is still to come. */
static NSMenuView *GnomeThemeTrackingRootView = nil;
static BOOL GnomeThemeDropNextRelease = NO;

static BOOL
GnomeThemeEventIsOutsideMenus(NSEvent *event)
{
  NSWindow *window = [event window];
  NSPoint point = window != nil ? [window convertBaseToScreen: [event locationInWindow]] : [event locationInWindow];
  NSMenuView *root = GnomeThemeTrackingRootView;
  NSMenu *menu = [root menu];

  if ([root isHorizontal])
    {
      NSRect bar = [root convertRect: [root bounds] toView: nil];

      bar.origin = [[root window] convertBaseToScreen: bar.origin];
      if (NSPointInRect (point, bar))
        {
          return NO;
        }
      menu = [menu attachedMenu];
    }
  while (menu != nil)
    {
      NSWindow *menuWindow = [[menu menuRepresentation] window];

      if (menuWindow != nil && [menuWindow isVisible] && NSPointInRect (point, [menuWindow frame]))
        {
          return NO;
        }
      menu = [menu attachedMenu];
    }
  return YES;
}

static BOOL
GnomeThemeMenuTrackingEndsOnFirstRelease(void)
{
  static int ends = -1;

  if (ends < 0)
    {
      ends = [NSImage instancesRespondToSelector: @selector(isTemplate)] ? 0 : 1;
    }
  return ends == 1;
}

/* The item under an event in the tracking menu view: where the event is
   when it's in that view's window, else where the pointer is. */
static NSInteger
GnomeThemeTrackingIndexForEvent(NSEvent *event)
{
  NSMenuView *menuView = GnomeThemeTrackingMenuView;
  NSWindow *window = [menuView window];
  NSPoint location = (event != nil && [event window] == window)
    ? [event locationInWindow] : [window mouseLocationOutsideOfEventStream];

  return [menuView indexOfItemAtPoint: [menuView convertPoint: location fromView: nil]];
}

/* Whether a release ends nothing in libs-gui master although it should: a
   release in a submenu of a transient menu (☰, a context menu), on an item
   without a submenu of its own. Master ignores the first release in each
   transient menu it tracks unless the pointer has left the item it was on
   when that menu's tracking began; meant for the release of the press
   that opened a context menu, it applies to submenus too, where tracking
   begins on the item the pointer enters by, so a click there did nothing
   and needed a second (File > New, as New is File's first item). */
static BOOL
GnomeThemeReleaseIsInTransientSubmenu(NSEvent *event)
{
  NSWindow *window = [event window];
  NSMenu *menu = [[GnomeThemeTrackingRootView menu] attachedMenu];

  if (window == nil)
    {
      return NO;
    }
  while (menu != nil)
    {
      NSMenuView *menuView = [menu menuRepresentation];

      if ([menuView window] == window)
        {
          NSInteger index = [menuView indexOfItemAtPoint:
            [menuView convertPoint: [event locationInWindow] fromView: nil]];

          return [menu isTransient] && index >= 0
            && [[menu itemAtIndex: index] hasSubmenu] == NO;
        }
      menu = [menu attachedMenu];
    }
  return NO;
}

/* While a menu tracks in 0.32: a press, or the pointer onto another item,
   is something happening, and the release after it ends tracking as
   usual; a release still on the first item is dropped. */
- (NSEvent *) _overrideNSApplicationMethod_nextEventMatchingMask: (NSUInteger)mask
                                                       untilDate: (NSDate *)expiration
                                                          inMode: (NSString *)mode
                                                         dequeue: (BOOL)flag
{
  typedef NSEvent *(*NextIMP)(id, SEL, NSUInteger, NSDate *, NSString *, BOOL);
  NextIMP originalIMP = (NextIMP)GnomeThemeOriginalMethod (_cmd, self, [NSApplication class]);
  NSEvent *event = originalIMP (self, _cmd, mask, expiration, mode, flag);

  while (event != nil && flag)
    {
      NSEventType type = [event type];

      if (GnomeThemeSpareReleases > 0 && type == NSLeftMouseUp && [event windowNumber] == 0)
        {
          GnomeThemeSpareReleases--;
          if (GnomeThemeTrackingRootView == nil || GnomeThemeSpareSession != GnomeThemeTrackingSession
            || [mode isEqualToString: NSEventTrackingRunLoopMode] == NO)
            {
              event = originalIMP (self, _cmd, mask, expiration, mode, flag);
              continue;
            }
          break;
        }
      /* After a navigation key, a pointer that hasn't moved doesn't take
         the highlight back: the tracking loop re-highlights the row under
         the pointer on each periodic event, so those are held back until
         it moves. */
      if (GnomeThemeKeyNavActive && type == NSPeriodic && GnomeThemeTrackingRootView != nil)
        {
          if (NSEqualPoints ([NSEvent mouseLocation], GnomeThemeKeyNavPointer))
            {
              event = originalIMP (self, _cmd, mask, expiration, mode, flag);
              continue;
            }
          GnomeThemeKeyNavActive = NO;
        }
      if (GnomeThemeDropNextRelease && [event windowNumber] != 0
        && (type == NSLeftMouseUp || type == NSRightMouseUp || type == NSOtherMouseUp))
        {
          GnomeThemeDropNextRelease = NO;
          event = originalIMP (self, _cmd, mask, expiration, mode, flag);
          continue;
        }
      if (GnomeThemeTrackingRootView != nil
        && (type == NSLeftMouseDown || type == NSRightMouseDown || type == NSOtherMouseDown)
        && GnomeThemeEventIsOutsideMenus (event))
        {
          GnomeThemeTrackingIgnoresRelease = NO;
          GnomeThemeDropNextRelease = YES;
          GnomeThemeEndMenuTracking ([GnomeThemeTrackingRootView menu], [event timestamp]);
          event = originalIMP (self, _cmd, mask, expiration, mode, flag);
          continue;
        }
      break;
    }
  while (GnomeThemeTrackingIgnoresRelease && event != nil && flag)
    {
      NSEventType type = [event type];

      if (type == NSLeftMouseDown || type == NSRightMouseDown || type == NSOtherMouseDown)
        {
          GnomeThemeTrackingIgnoresRelease = NO;
        }
      else if (type == NSPeriodic || type == NSLeftMouseDragged || type == NSRightMouseDragged
        || type == NSOtherMouseDragged || type == NSMouseMoved)
        {
          if (GnomeThemeTrackingIndexForEvent (event) != GnomeThemeTrackingFirstIndex)
            {
              GnomeThemeTrackingIgnoresRelease = NO;
            }
        }
      else if (type == NSLeftMouseUp || type == NSRightMouseUp || type == NSOtherMouseUp)
        {
          GnomeThemeTrackingIgnoresRelease = NO;
          if (GnomeThemeTrackingIndexForEvent (event) == GnomeThemeTrackingFirstIndex)
            {
              event = originalIMP (self, _cmd, mask, expiration, mode, flag);
              continue;
            }
        }
      break;
    }
  /* In master, a click in a transient submenu ends tracking whether or not
     the pointer moved first: a spare release follows the user's, which
     ends tracking when master ignored the user's, and is dropped when the
     user's ended it (see GnomeThemeReleaseIsInTransientSubmenu). */
  if (event != nil && flag && GnomeThemeTrackingRootView != nil
    && [event type] == NSLeftMouseUp && [event windowNumber] != 0
    && GnomeThemeMenuTrackingEndsOnFirstRelease () == NO
    && GnomeThemeReleaseIsInTransientSubmenu (event))
    {
      NSEvent *spare = [NSEvent mouseEventWithType: NSLeftMouseUp
                                          location: NSZeroPoint
                                     modifierFlags: 0
                                         timestamp: [event timestamp]
                                      windowNumber: 0
                                           context: nil
                                       eventNumber: 0
                                        clickCount: 1
                                          pressure: 0.0];

      [NSApp postEvent: spare atStart: YES];
      GnomeThemeSpareReleases++;
      GnomeThemeSpareSession = GnomeThemeTrackingSession;
    }
  return event;
}

/* Pop-up buttons open their menu on the press, as the menu bar does, so
   the release of a click that opens one must not end the tracking either:
   it would pick the item under the pointer, the current one, and close the
   menu at once (when the release comes before the tracking starts, as
   while the menu's window is first made, the menu stays open, so this
   showed only from the second opening on). With this, libs-gui ignores
   that release in master; 0.32 has the theme drop it, as for the menu
   bar. A modifier key also closes the menu, and the menu works in modal
   sessions. */
- (BOOL) doesProcessEventsForPopUpMenu
{
  return YES;
}

static BOOL
GnomeThemeMenuIsOwnedByPopUp(NSMenu *menu)
{
  return [menu respondsToSelector: @selector(_ownedByPopUp)]
    && [(id)menu _ownedByPopUp];
}

/* A pop-up button's list keeps its size while it's on screen. Picking an
   item changes the items' states, and -[NSMenu update] then sizes the list
   down to its own width (from the button's) just before it closes. Under
   GNOME on Wayland, Mutter freezes an XWayland window's commits when it's
   resized and thaws them only after its next paint; withdrawn first, the
   list keeps _XWAYLAND_ALLOW_COMMITS at 0, which only the window manager
   may change, so it never shows again (only its first opening did;
   GNOME/mutter#5080, gnustep/libs-gui#964). The next opening sizes the list
   anyway. Elsewhere GNUstep's resize stays, as for tool tips. */
- (void) _overrideNSMenuViewMethod_sizeToFit
{
  typedef void (*SizeIMP)(id, SEL);
  SizeIMP originalIMP = (SizeIMP)GnomeThemeOriginalMethod (_cmd, self, [NSMenuView class]);
  NSMenuView *menuView = (NSMenuView *)self;

  if (GnomeThemeKeepsHiddenWindowSize () && GnomeThemeMenuIsOwnedByPopUp ([menuView menu])
    && [[menuView window] isVisible])
    {
      return;
    }
  if (originalIMP != NULL)
    {
      originalIMP (self, _cmd);
    }
}

/* A menu bar's menu opens under its title. libs-gui slides it to fit the
   screen (the csd series' long menus), so a long one covered the screen,
   the bar and its title with it. As GTK's, it's placed whole under the
   title and cut at the screen's edge, the rest scrolled into view (it
   still slides with room for less than three rows). */
- (void) _overrideNSMenuViewMethod_attachSubmenuForItemAtIndex: (NSInteger)index
{
  typedef void (*AttachIMP)(id, SEL, NSInteger);
  AttachIMP originalIMP = (AttachIMP)GnomeThemeOriginalMethod (_cmd, self, [NSMenuView class]);
  NSMenuView *bar = (NSMenuView *)self;
  NSMenu *submenu;
  NSMenuView *view;
  NSWindow *window;

  if (originalIMP != NULL)
    originalIMP (self, _cmd, index);
  if ([bar isHorizontal] == NO || index < 0 || index >= [[bar menu] numberOfItems])
    return;
  submenu = [(NSMenuItem *)[[bar menu] itemAtIndex: index] submenu];
  view = [submenu menuRepresentation];
  window = [view window];
  if (window == nil || [window isVisible] == NO || [bar window] == nil
    || [view respondsToSelector: @selector(_setWindowFrame:onScreen:slide:)] == NO
    || [view respondsToSelector: @selector(_maximumScrollOffset)] == NO)
    return;
  {
    NSRect title = [bar convertRect: [bar rectOfItemAtIndex: index] toView: nil];
    /* The title's bottom (window coordinates aren't flipped). */
    CGFloat top = [[bar window] convertBaseToScreen: NSMakePoint (NSMinX (title), NSMinY (title))].y;
    CGFloat hidden = [view convertSizeToBase:
      NSMakeSize (0.0, [(id<GnomeThemePrimaryMenuPlacing>)view _maximumScrollOffset])].height;
    NSRect frame = [window frame];

    if (hidden <= 0.0 && NSMaxY (frame) <= top + 0.5)
      return;   /* it fits under the title */
    frame.size.height += hidden;
    frame.origin.y = top - NSHeight (frame);
    [(id<GnomeThemePrimaryMenuPlacing>)view _setWindowFrame: frame onScreen: [window screen] slide: NO];
  }
}

/* A point outside what a vertical menu shows is on none of its rows. A
   menu cut and scrolled (the csd series' long menus) still has rows past
   its window's edge, and libs-gui found them for a pointer just outside:
   with ☰'s menu above the button the pointer, on ☰ under the menu, picked
   a hidden row, which the keys then started from. */
- (NSInteger) _overrideNSMenuViewMethod_indexOfItemAtPoint: (NSPoint)point
{
  typedef NSInteger (*IndexIMP)(id, SEL, NSPoint);
  IndexIMP originalIMP = (IndexIMP)GnomeThemeOriginalMethod (_cmd, self, [NSMenuView class]);
  NSMenuView *menuView = (NSMenuView *)self;

  if ([menuView isHorizontal] == NO && NSMouseInRect (point, [menuView visibleRect], [menuView isFlipped]) == NO)
    {
      return -1;
    }
  return (originalIMP != NULL) ? originalIMP (self, _cmd, point) : -1;
}

/* The menu bar's, transient (context, ☰) and pop-up buttons' menus in
   in-window style: Escape closes them (GNUstep has no key for it), and in
   0.32 the release that ends nothing is dropped (see
   GnomeThemeTrackingMenuView), as master ignores it for these menus. */
- (BOOL) _overrideNSMenuViewMethod_trackWithEvent: (NSEvent *)event
{
  typedef BOOL (*TrackIMP)(id, SEL, NSEvent *);
  TrackIMP originalIMP = (TrackIMP)GnomeThemeOriginalMethod (_cmd, self, [NSMenuView class]);
  NSMenuView *menuView = (NSMenuView *)self;
  NSMenuView *outerView = GnomeThemeTrackingMenuView;
  NSMenuView *outerRoot = GnomeThemeTrackingRootView;
  NSInteger outerIndex = GnomeThemeTrackingFirstIndex;
  BOOL outerIgnores = GnomeThemeTrackingIgnoresRelease;
  BOOL result;

  if (originalIMP == NULL)
    {
      return NO;
    }
  NSTimer *escape;

  if (NSInterfaceStyleForKey (@"NSMenuInterfaceStyle", menuView) != NSWindows95InterfaceStyle
    || ([menuView isHorizontal] == NO && [[menuView menu] isTransient] == NO
      && GnomeThemeMenuIsOwnedByPopUp ([menuView menu]) == NO))
    {
      return originalIMP (self, _cmd, event);
    }
  escape = [NSTimer timerWithTimeInterval: 0.05
                                   target: [GnomeThemeMenuEscape class]
                                 selector: @selector(closeMenuOnEscape:)
                                 userInfo: [menuView menu]
                                  repeats: YES];
  [[NSRunLoop currentRunLoop] addTimer: escape forMode: NSEventTrackingRunLoopMode];
  if (outerRoot == nil)
    {
      GnomeThemeTrackingRootView = menuView;
      GnomeThemeMenuDismissed = NO;
      GnomeThemeTrackingSession++;
      GnomeThemeKeyNavActive = NO;
      GnomeThemeKeyOpenedMenu = nil;
      DESTROY (GnomeThemeKeyChosenItem);
    }
  if (GnomeThemeMenuTrackingEndsOnFirstRelease ())
    {
      GnomeThemeTrackingMenuView = menuView;
      GnomeThemeTrackingFirstIndex = GnomeThemeTrackingIndexForEvent (event);
      GnomeThemeTrackingIgnoresRelease = YES;
    }
  NS_DURING
    result = originalIMP (self, _cmd, event);
  NS_HANDLER
    [escape invalidate];
    GnomeThemeTrackingRootView = outerRoot;
    GnomeThemeTrackingMenuView = outerView;
    GnomeThemeTrackingFirstIndex = outerIndex;
    GnomeThemeTrackingIgnoresRelease = outerIgnores;
    [localException raise];
  NS_ENDHANDLER
  [escape invalidate];
  /* Dismissed by Escape or a press outside: master leaves the menu bar's
     menu attached when the pointer isn't on the bar; close it, as master
     does for a modifier key. */
  if (outerRoot == nil && GnomeThemeMenuDismissed && [menuView isHorizontal])
    {
      [menuView setHighlightedItemIndex: -1];
      [[[menuView menu] attachedMenu] close];
    }
  GnomeThemeTrackingRootView = outerRoot;
  GnomeThemeTrackingMenuView = outerView;
  GnomeThemeTrackingFirstIndex = outerIndex;
  GnomeThemeTrackingIgnoresRelease = outerIgnores;
  if (outerRoot == nil)
    {
      GnomeThemeKeyNavActive = NO;
      GnomeThemeKeyOpenedMenu = nil;
      if (GnomeThemeKeyChosenItem != nil)
        {
          /* Run once the menu has closed (☰ and context menus close
             after tracking returns), in the mode the window runs in. */
          /* Not autoreleased: only the run loop holds it, so a cancelled
             run lets the links go at once. */
          GnomeThemeChosenRun *run = [GnomeThemeChosenRun new];

          run->item = RETAIN (GnomeThemeKeyChosenItem);
          run->sync = RETAIN (GnomeThemePrimaryStateSync);
          [[NSRunLoop currentRunLoop] performSelector: @selector(runChosen:)
                                               target: [GnomeThemeMenuEscape class]
                                             argument: run
                                                order: 0
                                                modes: [NSArray arrayWithObjects: NSDefaultRunLoopMode,
                                                                NSModalPanelRunLoopMode, nil]];
          RELEASE (run);
          DESTROY (GnomeThemeKeyChosenItem);
        }
    }
  return result;
}

- (void) _overrideNSMenuViewMethod_mouseDown: (NSEvent *)event
{
  typedef void (*MouseIMP)(id, SEL, NSEvent *);
  MouseIMP originalIMP = (MouseIMP)GnomeThemeOriginalMethod (_cmd, self, [NSMenuView class]);

  if (GnomeThemeUsesPrimaryMenu () && [(NSMenuView *)self isHorizontal]
    && [[(NSMenuView *)self window] menu] == [(NSMenuView *)self menu])
    {
      /* NSMenuView takes its subviews' clicks: pass them to the ☰. */
      NSEnumerator *enumerator = [[(NSView *)self subviews] objectEnumerator];
      NSView *subview;

      while ((subview = [enumerator nextObject]) != nil)
        {
          if ([subview isKindOfClass: [GnomeThemePrimaryMenuButton class]])
            {
              [subview mouseDown: event];
            }
        }
      return;
    }
  if (GnomeThemeMenuBarOverflowMouseDown ((NSMenuView *)self, event))
    {
      return;
    }
  if (originalIMP != NULL)
    {
      originalIMP (self, _cmd, event);
    }
}

/* A toolbar in a window with the primary menu leaves room at its end for
   the ☰ button. */
- (void) _overrideGSToolbarViewMethod_setFrame: (NSRect)frame
{
  typedef void (*SetFrameIMP)(id, SEL, NSRect);
  SetFrameIMP originalIMP = (SetFrameIMP)GnomeThemeOriginalMethod (_cmd, self, NSClassFromString (@"GSToolbarView"));
  NSView *toolbarView = (NSView *)self;
  NSWindow *window = [toolbarView window];
  NSView *superview = [toolbarView superview];

  if (window != nil && superview != nil && GnomeThemeUsesPrimaryMenu () && [window menu] != nil
    && GnomeThemeUsesHeaderBar () == NO && GnomeThemeWindowShowsToolbar (window))
    {
      frame.size.width = MIN (NSWidth (frame),
                              NSMaxX ([superview bounds]) - NSMinX (frame) - GnomeThemePrimaryToolbarButtonWidth ());
    }
  if (originalIMP != NULL)
    {
      originalIMP (self, _cmd, frame);
    }
  GnomeThemePlaceToolbarButton (toolbarView);
}

- (void) _overrideGSToolbarViewMethod_viewDidMoveToWindow
{
  typedef void (*MovedIMP)(id, SEL);
  MovedIMP originalIMP = (MovedIMP)GnomeThemeOriginalMethod (_cmd, self, NSClassFromString (@"GSToolbarView"));

  if (originalIMP != NULL)
    {
      originalIMP (self, _cmd);
    }
  if ([(NSView *)self window] == nil)
    {
      GnomeThemePlaceToolbarButton ((NSView *)self);
    }
}

/* A toolbar set or shown after the menu bar, or hidden: move the ☰. */
- (void) _overrideNSWindowMethod_setToolbar: (NSToolbar *)toolbar
{
  typedef void (*SetToolbarIMP)(id, SEL, NSToolbar *);
  SetToolbarIMP originalIMP = (SetToolbarIMP)GnomeThemeOriginalMethod (_cmd, self, [NSWindow class]);
  NSToolbar *old = RETAIN ([(NSWindow *)self toolbar]);

  if (originalIMP != NULL)
    {
      originalIMP (self, _cmd, toolbar);
    }
  if (GnomeThemeUsesPrimaryMenu ())
    {
      if (old != nil && old != toolbar && [old respondsToSelector: @selector(_toolbarView)])
        {
          GnomeThemePlaceToolbarButton ([old _toolbarView]);
        }
      GnomeThemeUpdatePrimaryMenuPlacement ((NSWindow *)self);
    }
  RELEASE (old);
}

- (void) _overrideNSToolbarMethod_setVisible: (BOOL)flag
{
  typedef void (*SetVisibleIMP)(id, SEL, BOOL);
  SetVisibleIMP originalIMP = (SetVisibleIMP)GnomeThemeOriginalMethod (_cmd, self, [NSToolbar class]);
  NSToolbar *toolbar = (NSToolbar *)self;
  NSView *toolbarView = [toolbar respondsToSelector: @selector(_toolbarView)] ? [toolbar _toolbarView] : nil;
  NSWindow *window = [toolbarView window];

  if (originalIMP != NULL)
    {
      originalIMP (self, _cmd, flag);
    }
  if (GnomeThemeUsesPrimaryMenu ())
    {
      if (window == nil)
        {
          window = [toolbarView window];
        }
      GnomeThemePlaceToolbarButton (toolbarView);
      if (window != nil)
        {
          GnomeThemeUpdatePrimaryMenuPlacement (window);
        }
    }
}

@end
