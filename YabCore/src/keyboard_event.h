#ifndef YABCORE_KEYBOARD_EVENT_H_
#define YABCORE_KEYBOARD_EVENT_H_
#import <AppKit/AppKit.h>
#include <functional>
#include <vector>

struct QueuedKeyboardEvent {
  CGEventTimestamp stamp = 0;
  NSEventType type;
  unsigned short code = 0;
  NSEvent* __strong native = nil;
  // The editing commands Yab's input context read from a keydown (key_commands.h).
  NSArray<NSString*>* __strong commands = nil;
  std::function<void()> edit;
  std::function<void()> canceled;
  ~QueuedKeyboardEvent() { if (canceled) canceled(); }
};

static CGEventTimestamp KeyboardEventStamp(NSEvent* event) {
  return event.CGEvent ? CGEventGetTimestamp(event.CGEvent) : 0;
}

// An AppKit envelope is ours even if its original widget closes before
// dispatch. AppKit may copy NSEvents; CGEvent user data survives that copy.
// Only a matching retained payload may reach a view. Retired envelopes are
// consumed by the monitor instead of falling through to a reused window id.
static constexpr int64_t kHostedKeyboardEnvelope = 0x5961624b65797301;
static bool KeyboardEnvelopeOwned(NSEvent* event) {
  return event.CGEvent && CGEventGetIntegerValueField(event.CGEvent, kCGEventSourceUserData) == kHostedKeyboardEnvelope;
}
static NSEvent* KeyboardEnvelopeMark(NSEvent* event) {
  CGEventRef original = event.CGEvent;
  if (!original) return event;
  NSEvent* envelope = event;
  // Control-Space can carry NUL instead of Unicode text. A manufactured
  // event then needs AppKit's private EventRef to survive a CG->NS roundtrip.
  // Only this routing envelope uses a harmless Unicode placeholder; the
  // original native payload stays separately retained by QueueKeyboard.
  if (event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp) {
    UniChar first = 0; UniCharCount count = 0;
    CGEventKeyboardGetUnicodeString(original, 1, &count, &first);
    if (count == 0 || first == 0) {
      envelope = [NSEvent keyEventWithType:event.type location:event.locationInWindow
        modifierFlags:event.modifierFlags timestamp:event.timestamp windowNumber:event.windowNumber
        context:nil characters:@" " charactersIgnoringModifiers:@" " isARepeat:event.isARepeat keyCode:event.keyCode];
    }
  }
  CGEventRef cg = envelope.CGEvent ? CGEventCreateCopy(envelope.CGEvent) : nullptr;
  if (!cg) return event;
  CGEventSetTimestamp(cg, CGEventGetTimestamp(original));
  CGEventSetIntegerValueField(cg, kCGEventSourceUserData, kHostedKeyboardEnvelope);
  NSEvent* marked = [NSEvent eventWithCGEvent:cg];
  CFRelease(cg);
  return marked ?: event;
}

// The Edit menu command for a Command shortcut another app sends to this
// process (DispatchPageKeyboard): paste, pasteAndMatchStyle, copy, cut,
// selectAll, undo, redo, or nil. Blink on a Mac reads ⌘V as a plain key;
// Chrome pastes from its Edit menu, which this process does not have. The
// letter is the layout's (Dvorak's ⌘V is not key 9) when it is a Latin one,
// else the ANSI key's, as a menu matches ⌘V on a Cyrillic layout.
static NSString* ForeignEditCommand(unsigned short code, NSString* unmodified, NSEventModifierFlags flags) {
  const NSEventModifierFlags held = flags & (NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                             NSEventModifierFlagOption | NSEventModifierFlagControl);
  if (!(held & NSEventModifierFlagCommand) || (held & NSEventModifierFlagControl)) return nil;
  unichar letter = 0;
  NSString* lower = unmodified.lowercaseString;
  if (lower.length == 1 && [lower characterAtIndex:0] >= 'a' && [lower characterAtIndex:0] <= 'z') {
    letter = [lower characterAtIndex:0];
  } else if (lower.length == 1 && [lower characterAtIndex:0] < 128) {
    return nil;  // A Latin layout's other key (Dvorak's key 9 is ".").
  } else {
    switch (code) {
      case 0: letter = 'a'; break;
      case 6: letter = 'z'; break;
      case 7: letter = 'x'; break;
      case 8: letter = 'c'; break;
      case 9: letter = 'v'; break;
      default: return nil;
    }
  }
  const bool shift = held & NSEventModifierFlagShift, option = held & NSEventModifierFlagOption;
  if (letter == 'v' && shift) return @"pasteAndMatchStyle";
  if (option) return nil;
  if (letter == 'z') return shift ? @"redo" : @"undo";
  if (shift) return nil;
  switch (letter) {
    case 'v': return @"paste";
    case 'c': return @"copy";
    case 'x': return @"cut";
    case 'a': return @"selectAll";
    default: return nil;
  }
}

// The original native event, as Chromium's remote Cocoa transports it
// (ui/events/cocoa/cocoa_event_utils.mm). Its Unicode payload is part of the
// CGEvent, not just NSEvent.characters. AppKit's interpretKeyEvents reads it.
static NSEvent* KeyboardEventDecode(NSDictionary* params, NSEventType expected) {
  id bytes = params[@"event"];
  if (![bytes isKindOfClass:NSString.class] || [bytes length] > 16384) return nil;
  NSData* data = [[NSData alloc] initWithBase64EncodedString:bytes options:0];
  CGEventRef cg = data.length ? CGEventCreateFromData(kCFAllocatorDefault, (__bridge CFDataRef)data) : nullptr;
  if (!cg) return nil;
  CGEventType type = expected == NSEventTypeKeyDown ? kCGEventKeyDown :
      expected == NSEventTypeKeyUp ? kCGEventKeyUp : kCGEventFlagsChanged;
  // AppKit's characters are authoritative. Its CGEvent accessor may encode
  // only the physical key for a supplementary character. Reconcile that
  // representation before the native input context interprets the event.
  if (CGEventGetType(cg) == type && expected != NSEventTypeFlagsChanged) {
    NSString* text = params[@"characters"] ?: @"";
    std::vector<UniChar> units(text.length);
    if (!units.empty()) [text getCharacters:units.data() range:NSMakeRange(0, text.length)];
    CGEventKeyboardSetUnicodeString(cg, units.size(), units.data());
  }
  NSEvent* event = CGEventGetType(cg) == type ? [NSEvent eventWithCGEvent:cg] : nil;
  CFRelease(cg);
  return event.type == expected ? event : nil;
}

#endif
