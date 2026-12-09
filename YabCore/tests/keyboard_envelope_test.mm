// Standalone regression for R2985: manufactured modifier envelopes must not
// trap while being marked. No CEF, event posting, key injection or app build.
// clang++ -std=c++17 -fobjc-arc -fobjc-exceptions -framework AppKit
//   -framework CoreGraphics keyboard_envelope_test.mm -DTEST_HEADER='"/path/keyboard_event.h"'
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <mach-o/dyld.h>
#include <spawn.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#ifndef TEST_HEADER
#define TEST_HEADER "../src/keyboard_event.h"
#endif
#include TEST_HEADER
extern char** environ;

struct Case {
  const char* name;
  NSEventType type;
  unsigned short code;
  NSEventModifierFlags flags;
  const char* text;
  bool decodeUnicode;
};
static const NSEventModifierFlags ctrl = NSEventModifierFlagControl;
static const NSEventModifierFlags opt = NSEventModifierFlagOption;
// Include the left-device bits carried by real modifier packets as well as
// the independent flags. These are NX_DEVICELCTLKEYMASK / LALTKEYMASK.
static const NSEventModifierFlags leftCtrl = 0x00000001;
static const NSEventModifierFlags leftOpt = 0x00000020;
static const Case cases[] = {
  {"nul-ctrl-space-down", NSEventTypeKeyDown, 49, ctrl, "<NUL>", false},
  {"nul-ctrl-space-up", NSEventTypeKeyUp, 49, ctrl, "<NUL>", false},
  {"nul-ctrl-opt-space-down", NSEventTypeKeyDown, 49, ctrl | opt, "<NUL>", false},
  {"nul-ctrl-opt-space-up", NSEventTypeKeyUp, 49, ctrl | opt, "<NUL>", false},
  {"ctrl59-down", NSEventTypeFlagsChanged, 59, ctrl, "", false},
  {"ctrl59-release", NSEventTypeFlagsChanged, 59, 0, "", false},
  {"opt58-down", NSEventTypeFlagsChanged, 58, opt, "", false},
  {"opt58-release", NSEventTypeFlagsChanged, 58, 0, "", false},
  {"opt58-with-ctrl-down", NSEventTypeFlagsChanged, 58, ctrl | opt | leftCtrl | leftOpt, "", false},
  {"opt58-release-ctrl-held", NSEventTypeFlagsChanged, 58, ctrl | leftCtrl, "", false},
  {"space49-chord-down", NSEventTypeKeyDown, 49, ctrl | opt, " ", false},
  {"space49-chord-up", NSEventTypeKeyUp, 49, ctrl | opt, " ", false},
  {"unicode-cyrillic-down", NSEventTypeKeyDown, 0, 0, "я", true},
  {"unicode-cyrillic-up", NSEventTypeKeyUp, 0, 0, "я", true},
  {"unicode-surrogate-down", NSEventTypeKeyDown, 0, 0, "🧪", true},
  {"unicode-surrogate-up", NSEventTypeKeyUp, 0, 0, "🧪", true},
  {"unicode-combining-down", NSEventTypeKeyDown, 0, 0, "é", true},
  {"unicode-combining-up", NSEventTypeKeyUp, 0, 0, "é", true},
};
static const char* stage = "start";
static int checks;
static bool Require(bool value, const char* label) {
  ++checks;
  if (!value) std::fprintf(stderr, "ASSERT stage=%s check=%s\n", stage, label);
  return value;
}
static std::vector<UniChar> Units(NSString* text) {
  std::vector<UniChar> out(text.length);
  if (!out.empty()) [text getCharacters:out.data() range:NSMakeRange(0, text.length)];
  return out;
}
static std::vector<UniChar> CGUnits(CGEventRef event) {
  UniChar units[64]; UniCharCount count = 0;
  CGEventKeyboardGetUnicodeString(event, 64, &count, units);
  return std::vector<UniChar>(units, units + count);
}
static NSEvent* Make(const Case& c) {
  UniChar nul = 0;
  NSString* text = std::strcmp(c.text, "<NUL>") == 0 ? [NSString stringWithCharacters:&nul length:1] : [NSString stringWithUTF8String:c.text];
  if (!c.decodeUnicode) {
    // This is Input()'s actual envelope constructor, including empty
    // characters on flagsChanged and the real modifier key codes.
    return [NSEvent keyEventWithType:c.type location:NSMakePoint(120, 60)
      modifierFlags:c.flags timestamp:NSProcessInfo.processInfo.systemUptime
      windowNumber:0 context:nil characters:text charactersIgnoringModifiers:text
      isARepeat:NO keyCode:c.code];
  }
  // A remote native key carries Unicode in CGEvent, not just characters.
  // Use the real decoder and verify its authoritative UTF-16 payload.
  CGEventRef cg = CGEventCreateKeyboardEvent(nullptr, c.code, c.type == NSEventTypeKeyDown);
  if (!cg) return nil;
  CGEventSetFlags(cg, static_cast<CGEventFlags>(c.flags));
  CGEventSetTimestamp(cg, 123456789012345ULL);
  auto units = Units(text);
  CGEventKeyboardSetUnicodeString(cg, units.size(), units.data());
  CFDataRef data = CGEventCreateData(kCFAllocatorDefault, cg);
  CFRelease(cg);
  NSString* encoded = [(__bridge NSData*)data base64EncodedStringWithOptions:0];
  NSEvent* event = KeyboardEventDecode(@{@"event": encoded, @"characters": text}, c.type);
  if (data) CFRelease(data);
  return event;
}
static bool Run(const Case& c) {
  stage = "construct";
  NSEvent* original = Make(c);
  if (!Require(original != nil, "original event exists")) return false;
  stage = "original-accessors";
  const auto stamp = KeyboardEventStamp(original);
  if (c.decodeUnicode && !Require(stamp != 0, "explicit native timestamp is nonzero")) return false;
  if (!Require(!KeyboardEnvelopeOwned(original), "unmarked original is not owned")) return false;
  std::fprintf(stderr,
    "INPUT name=%s nsType=%lu code=%u flags=0x%llx cgType=%u stamp=%llu\n",
    c.name, (unsigned long)original.type, original.keyCode,
    (unsigned long long)original.modifierFlags, (unsigned)CGEventGetType(original.CGEvent),
    (unsigned long long)stamp);
  std::fflush(stderr);
  NSString* nativeText = c.type == NSEventTypeFlagsChanged ? nil : original.characters;
  const auto unicode = c.decodeUnicode ? Units([NSString stringWithUTF8String:c.text]) : std::vector<UniChar>{};
  if (c.decodeUnicode && !Require(CGUnits(original.CGEvent) == unicode, "decoded original retains Unicode")) return false;

  // The baseline exception/trap must identify this phase, never be accepted
  // as a success merely because a child process ended.
  stage = "KeyboardEnvelopeMark";
  std::fprintf(stderr, "CALL name=%s stage=%s\n", c.name, stage); std::fflush(stderr);
  NSEvent* marked = KeyboardEnvelopeMark(original);
  stage = "marked-accessors";
  if (!Require(marked != nil, "marked event exists") ||
      !Require(marked.type == c.type, "event type retained") ||
      !Require(marked.keyCode == c.code, "real key code retained") ||
      !Require(marked.modifierFlags == original.modifierFlags, "modifier flags retained") ||
      !Require(KeyboardEventStamp(marked) == stamp, "queue stamp retained") ||
      !Require(KeyboardEnvelopeOwned(marked), "marked envelope is owned") ||
      !Require(KeyboardEnvelopeOwned(marked), "marker survives repeated accessor")) return false;
  if (nativeText && !Require([original.characters isEqual:nativeText], "native payload text remains intact")) return false;
  if (c.decodeUnicode && !Require(CGUnits(marked.CGEvent) == unicode, "marked Unicode payload retained")) return false;

  stage = "NSEvent-copy";
  NSEvent* copy = [marked copy];
  if (!Require(copy != nil && copy.type == c.type && copy.keyCode == c.code, "AppKit copy retains identity fields") ||
      !Require(copy.modifierFlags == marked.modifierFlags, "AppKit copy retains flags") ||
      !Require(KeyboardEventStamp(copy) == stamp, "AppKit copy retains stamp") ||
      !Require(KeyboardEnvelopeOwned(copy), "AppKit copy retains ownership marker")) return false;
  stage = "CGEvent-copy";
  CGEventRef cgCopy = CGEventCreateCopy(marked.CGEvent);
  if (!Require(cgCopy != nullptr, "CGEvent copy exists")) return false;
  const bool cgOK = Require(CGEventGetTimestamp(cgCopy) == stamp, "CGEvent copy retains stamp") &&
      Require(CGEventGetIntegerValueField(cgCopy, kCGEventSourceUserData) == kHostedKeyboardEnvelope,
              "CGEvent copy retains ownership marker");
  // Do not impose another CG->NS conversion of a manufactured flags event:
  // avoiding that unsafe conversion is precisely the candidate's contract.
  CFRelease(cgCopy);
  if (!cgOK) return false;
  stage = "remark";
  NSEvent* twice = KeyboardEnvelopeMark(copy);
  if (!Require(KeyboardEnvelopeOwned(twice), "repeated marking remains owned") ||
      !Require(KeyboardEventStamp(twice) == stamp && twice.type == c.type && twice.keyCode == c.code,
               "repeated marking keeps FIFO identity")) return false;
  std::fprintf(stdout, "PASS name=%s checks=%d\n", c.name, checks); std::fflush(stdout);
  return true;
}
static int RunChild(const Case& c) {
  struct rlimit noCore = {0, 0}; setrlimit(RLIMIT_CORE, &noCore);
  @autoreleasepool {
    @try {
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
      return Run(c) ? 0 : 3;
    } @catch (NSException* e) {
      std::fprintf(stderr, "EXCEPTION name=%s stage=%s class=%s reason=%s\nSTACK %s\n",
        c.name, stage, e.name.UTF8String, e.reason.UTF8String,
        [[e.callStackSymbols componentsJoinedByString:@" | "] UTF8String]);
      std::fflush(stderr);
      return 2;
    }
  }
}
int main(int argc, char** argv) {
  if (argc == 3 && std::strcmp(argv[1], "--case") == 0) {
    for (const auto& c : cases) if (std::strcmp(argv[2], c.name) == 0) return RunChild(c);
    std::fprintf(stderr, "Unknown case: %s\n", argv[2]); return 64;
  }
  uint32_t size = 0; _NSGetExecutablePath(nullptr, &size);
  std::vector<char> path(size + 1);
  if (_NSGetExecutablePath(path.data(), &size) != 0) return 65;
  int failed = 0, passed = 0;
  for (const auto& c : cases) {
    std::fprintf(stderr, "BEGIN name=%s\n", c.name); std::fflush(stderr);
    pid_t pid = 0;
    char* args[] = {path.data(), const_cast<char*>("--case"), const_cast<char*>(c.name), nullptr};
    const int spawned = posix_spawn(&pid, path.data(), nullptr, nullptr, args, environ);
    if (spawned) { std::fprintf(stderr, "SPAWN name=%s errno=%d\n", c.name, spawned); ++failed; continue; }
    int status = 0; bool done = false;
    for (int poll = 0; poll != 2000; ++poll) {
      const pid_t got = waitpid(pid, &status, WNOHANG);
      if (got == pid) { done = true; break; }
      if (got == -1 && errno != EINTR) break;
      usleep(10000);
    }
    if (!done) { kill(pid, SIGKILL); waitpid(pid, &status, 0); std::fprintf(stderr, "TIMEOUT name=%s\n", c.name); ++failed; }
    else if (WIFEXITED(status) && WEXITSTATUS(status) == 0) { ++passed; }
    else {
      ++failed;
      std::fprintf(stderr, "FAIL name=%s exit=%d signal=%d\n", c.name,
        WIFEXITED(status) ? WEXITSTATUS(status) : -1, WIFSIGNALED(status) ? WTERMSIG(status) : 0);
    }
  }
  std::printf("QA_CHECK_RESULT {\"passed\":%s,\"cases\":%zu,\"passedCases\":%d,\"failedCases\":%d}\n",
      failed ? "false" : "true", sizeof(cases) / sizeof(cases[0]), passed, failed);
  return failed ? 1 : 0;
}
