#import <Foundation/Foundation.h>
#include <cassert>
#include <map>
#include <string>
#include "lookup_helpers.inc"

// tab-1 was removed. The others still have a live, closing or unready entry.
struct Tab { bool browser, closing; };
static int tabSequence = 4;
static std::map<std::string, Tab> tabs = {
    {"tab-2", {true, false}}, {"tab-3", {true, true}}, {"tab-4", {false, false}}};

static NSDictionary* Lookup(NSString* remote, BOOL report = YES, NSString* method = @"tab.close.prepare") {
  NSDictionary* p = @{@"tab": remote, @"owner": @"batch", @"reportAbsent": @(report)};
  NSDictionary* result = nil;
  auto Reply = [&](NSString*, NSDictionary* value, NSString* error = nil) {
    result = value ?: @{@"error": error};
  };
  [&] {
    NSString* id = @"request";
#include "close_lookup.inc"
    result = @{@"native": @YES};  // Lookup continued to normal native preflight.
  }();
  return result;
}

int main() { @autoreleasepool {
  NSDictionary* absent = @{@"version": @1, @"phase": @"absent", @"tab": @"tab-1", @"owner": @"batch"};
  NSDictionary* refused = @{@"error": @"Unknown or unready tab"};
  assert([Lookup(@"tab-1") isEqual:absent]);
  assert([Lookup(@"tab-2")[@"native"] boolValue]);
  for (NSString* remote in @[@"tab-3", @"tab-4", @"tab-5", @"tab-0", @"tab-01", @"tab-1x", @"", @"wrong"])
    assert([Lookup(remote) isEqual:refused]);
  assert([Lookup(@"tab-1", NO) isEqual:refused]);
  assert([Lookup(@"tab-1", YES, @"tab.reload") isEqual:refused]);
} }
