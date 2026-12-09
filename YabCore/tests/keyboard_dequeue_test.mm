// Standalone regression for R3162: a keyboard envelope YabCore posts must
// come back out of AppKit's queue. In 0.47.10 Input() posted
// +keyEventWithType: events whose characters were NUL (Control-Space, the
// system's input-source switch): -[NSEvent _initWithCGEvent:eventRef:]
// raised "_eventRef required for non-Unicode events" inside
// -nextEventMatchingMask:, on CrBrowserMain, and YabCore went down with every
// Chromium page (crash reports 2718, 2981, 3363, 3504, YabCore 202611102135).
// The marked envelope (keyboard_event.h, R2985) is checked the same way: mark,
// post, dequeue, never trap.
// clang++ -std=c++17 -fobjc-arc -fobjc-exceptions -framework AppKit \
//   -framework CoreGraphics keyboard_dequeue_test.mm -o /tmp/kdq && /tmp/kdq
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <cstdio>
#include <cstdlib>
#ifndef TEST_HEADER
#define TEST_HEADER "../src/keyboard_event.h"
#endif
#include TEST_HEADER

static int failures = 0, checks = 0;
// Posts one event and takes it back out the way YabCore's run loop does.
// Returns the exception's reason, or nil when it came out whole.
static NSString* RoundTrip(NSEvent* event) {
  @try {
    [NSApp postEvent:event atStart:NO];
    NSEvent* back = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:1]
                                          inMode:NSDefaultRunLoopMode dequeue:YES];
    if (!back) return @"nothing dequeued";
    if (back.type != event.type) return [NSString stringWithFormat:@"type %lu came back as %lu", (unsigned long)event.type, (unsigned long)back.type];
    return nil;
  } @catch (NSException* e) {
    BOOL init = NO;
    for (NSString* frame in e.callStackSymbols) if ([frame containsString:@"_initWithCGEvent"]) init = YES;
    return [NSString stringWithFormat:@"%@: %@%@", e.name, e.reason, init ? @" (in -[NSEvent _initWithCGEvent:eventRef:])" : @""];
  }
}
static NSEvent* Manufactured(NSEventType type, NSString* characters, NSString* unmodified) {
  // Exactly 0.47.10's Input() keyDown/keyUp (core.mm:1671).
  return [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:NSEventModifierFlagControl
                         timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:0 context:nil
                        characters:characters charactersIgnoringModifiers:unmodified isARepeat:NO keyCode:49];
}
static NSEvent* Native(bool down, UniChar text) {
  CGEventRef cg = CGEventCreateKeyboardEvent(nullptr, 49, down);
  CGEventSetFlags(cg, kCGEventFlagMaskControl);
  CGEventKeyboardSetUnicodeString(cg, 1, &text);
  NSEvent* event = [NSEvent eventWithCGEvent:cg];
  CFRelease(cg);
  return event;
}
static void Expect(const char* name, NSString* reason, bool shouldRaise) {
  ++checks;
  bool raised = reason != nil;
  printf("%s %s: %s\n", raised == shouldRaise ? "PASS" : "FAIL", name, reason ? reason.UTF8String : "came back");
  if (raised != shouldRaise) ++failures;
}
int main(int argc, char** argv) { @autoreleasepool {
  [NSApplication sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
  [NSApp finishLaunching];
  bool before = argc > 1 && !strcmp(argv[1], "--before");
  NSString* nul = [NSString stringWithCharacters:(const unichar[]){0} length:1];
  if (before) {
    // 0.47.10: the old path traps on the NUL key (the report's crash).
    Expect("0.47.10 ctrl-space down (NUL, space)", RoundTrip(Manufactured(NSEventTypeKeyDown, nul, @" ")), true);
    Expect("0.47.10 ctrl-space up (NUL, space)", RoundTrip(Manufactured(NSEventTypeKeyUp, nul, @" ")), true);
  }
  Expect("plain key a", RoundTrip(Manufactured(NSEventTypeKeyDown, @"a", @"a")), false);
  for (bool down : {true, false}) {
    NSEvent* native = Native(down, 0);
    NSEvent* envelope = KeyboardEnvelopeMark(native);
    Expect(down ? "marked ctrl-space down" : "marked ctrl-space up", RoundTrip(envelope), false);
    Expect(down ? "marked ctrl-space down owned" : "marked ctrl-space up owned", KeyboardEnvelopeOwned(envelope) ? nil : @"not owned", false);
  }
  for (NSString* text in @[@"a", @"я", @"é"]) {
    NSEvent* native = Native(true, [text characterAtIndex:0]);
    Expect([NSString stringWithFormat:@"marked %@", text].UTF8String, RoundTrip(KeyboardEnvelopeMark(native)), false);
  }
  printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}}
