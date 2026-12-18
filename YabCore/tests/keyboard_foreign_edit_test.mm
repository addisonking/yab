// Standalone regression for register 2838: a text expander's ⌘V sent to
// YabCore (the process of the focused web field) runs the Edit command.
// No CEF, event posting or app build.
// clang++ -std=c++17 -fobjc-arc -framework AppKit -framework CoreGraphics
//   keyboard_foreign_edit_test.mm -o /tmp/foreign_edit && /tmp/foreign_edit
#import <AppKit/AppKit.h>
#include <cstdio>
#ifndef TEST_HEADER
#define TEST_HEADER "../src/keyboard_event.h"
#endif
#include TEST_HEADER

struct Case {
  const char* name;
  unsigned short code;
  NSString* unmodified;
  NSEventModifierFlags flags;
  NSString* expected;
};

int main() {
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift,
      opt = NSEventModifierFlagOption, ctrl = NSEventModifierFlagControl;
  const Case cases[] = {
    {"raycast-cmd-v", 9, @"v", cmd, @"paste"},
    {"cmd-v-capslock", 9, @"V", cmd | NSEventModifierFlagCapsLock, @"paste"},
    {"cmd-v-device-bits", 9, @"v", cmd | 0x8 | 0x100, @"paste"},
    {"cmd-v-cyrillic-layout", 9, @"м", cmd, @"paste"},
    {"cmd-v-no-characters", 9, @"", cmd, @"paste"},
    {"cmd-v-dvorak", 47, @"v", cmd, @"paste"},
    {"cmd-key9-dvorak-is-period", 9, @".", cmd, nil},
    {"shift-cmd-v", 9, @"v", cmd | shift, @"pasteAndMatchStyle"},
    {"opt-shift-cmd-v", 9, @"v", cmd | shift | opt, @"pasteAndMatchStyle"},
    {"cmd-c", 8, @"c", cmd, @"copy"},
    {"cmd-x", 7, @"x", cmd, @"cut"},
    {"cmd-a", 0, @"a", cmd, @"selectAll"},
    {"cmd-z", 6, @"z", cmd, @"undo"},
    {"shift-cmd-z", 6, @"z", cmd | shift, @"redo"},
    {"plain-v", 9, @"v", 0, nil},
    {"backspace", 51, @"\x7f", 0, nil},
    {"ctrl-cmd-v", 9, @"v", cmd | ctrl, nil},
    {"opt-cmd-v", 9, @"v", cmd | opt, nil},
    {"shift-cmd-c", 8, @"c", cmd | shift, nil},
    {"cmd-b", 11, @"b", cmd, nil},
    {"cmd-return", 36, @"\r", cmd, nil},
  };
  int failed = 0;
  for (const Case& c : cases) {
    NSString* got = ForeignEditCommand(c.code, c.unmodified, c.flags);
    bool ok = (got == nil && c.expected == nil) || [got isEqualToString:c.expected];
    if (!ok) ++failed;
    printf("%s %s: got %s, expected %s\n", ok ? "ok  " : "FAIL", c.name,
           got ? got.UTF8String : "nil", c.expected ? c.expected.UTF8String : "nil");
  }
  printf("%s: %d of %lu\n", failed ? "FAILED" : "PASSED", (int)(sizeof(cases) / sizeof(cases[0])) - failed,
         (unsigned long)(sizeof(cases) / sizeof(cases[0])));
  return failed ? 1 : 0;
}
