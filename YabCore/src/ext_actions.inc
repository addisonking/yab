#include "extension_options_renderer.h"
// Chrome installs extension API bindings after the renderer context-created
// callback on this SDK. Observe the owned document's ready event as well.
// This never creates an API on a web page: the script requires the extension's
// native runtime identity to match its actual chrome-extension origin.
static void ExtensionOptionsDocument(Tab& tab) {
#if !defined(CEF_YAB_OPTIONS_CREATION_VERSION)
  if (!tab.browser || tab.closing) return;
  auto frame = tab.browser->GetMainFrame();
  if (!frame || frame->GetURL().ToString().rfind("chrome-extension://", 0) != 0) return;
  ExtensionCDP(tab, @"Runtime.evaluate", @{@"expression": @(yab_extension_options::kInstall)}, Ignore);
#endif
}

// Extension action state for Yab's own buttons.
//
// CEF_CTT_NONE has no Chrome toolbar, so nothing draws an action. Chrome's
// own ExtensionAction still keeps every badge, title and enabled state per
// tab; the extension's worker reads it with chrome.action getters for the
// native tab ID. Own CEF supplies that exact browser-bound identity even
// when several external pages share one logical Chrome window. Prebuilt
// CEF keeps its one-tab physical-window fallback. Dynamic icons have no
// getter: the worker's setIcon calls are recorded after the hook is in,
// and the button keeps the extension's own icon until one arrives.
// Only the profile's privileged chrome://extensions control tab may ask,
// and the page must be an ordinary Yab tab of the same, non-private profile,
// or of a private profile made as its off-the-record side.

// A page whose actions this profile's control tab reads and presses: one
// of its own, or one of a private profile made as its off-the-record side,
// where an extension allowed in private tabs keeps its state per tab too.
static bool ExtensionActionPageOf(const std::string& control, const std::string& page) {
  if (page == control) return true;
  auto found = profiles.find(page);
  return found != profiles.end() && found->second.privateMode && found->second.parent == control;
}

static NSString* ExtensionActionScript = @R"JS(async (identity) => {
 const windowId = identity.windowId;
 const a = chrome.action;
 const g = globalThis;
 if (a && !g.__yabActionWatch) {
  const icons = new Map();
  const tell = tabId => { try { __yabExtensionBridge(JSON.stringify({op:'action.changed', tabId: Number.isInteger(tabId) ? tabId : null})) } catch (_) {} };
  g.__yabActionWatch = {icons, tell};
  for (const m of ['setBadgeText','setBadgeBackgroundColor','setBadgeTextColor','setTitle','setPopup','enable','disable']) {
   const old = a[m]?.bind(a);
   if (!old) continue;
   a[m] = (...args) => {
    const d = args[0], tabId = typeof d === 'number' ? d : d?.tabId;
    const r = old(...args);
    Promise.resolve(r).then(() => tell(tabId), () => tell(tabId));
    return r;
   };
  }
  const largest = v => {
   if (!v || typeof v !== 'object' || 'width' in v) return v;
   const keys = Object.keys(v).sort((x, y) => Number(y) - Number(x));
   return keys.length ? v[keys[0]] : null;
  };
  const encode = async blob => {
   const bytes = new Uint8Array(await blob.arrayBuffer());
   if (bytes.length > 150000) return null;
   let s = '';
   for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
   return 'data:image/png;base64,' + btoa(s);
  };
  const png = async source => {
   const w = source.width, h = source.height;
   if (!w || !h || w > 256 || h > 256) return null;
   const canvas = new OffscreenCanvas(w, h), ctx = canvas.getContext('2d');
   if (source instanceof ImageData) ctx.putImageData(source, 0, 0);
   else if (source.data) ctx.putImageData(new ImageData(new Uint8ClampedArray(source.data), w, h), 0, 0);
   else ctx.drawImage(source, 0, 0);
   return encode(await canvas.convertToBlob({type: 'image/png'}));
  };
  const capture = async details => {
   const image = largest(details?.imageData);
   if (image) return png(image);
   const path = largest(details?.path);
   if (typeof path !== 'string' || !path) return null;
   const response = await fetch(chrome.runtime.getURL(path.replace(/^\//, '')));
   const blob = await response.blob();
   if (blob.type === 'image/png') return encode(blob);
   return png(await createImageBitmap(blob));
  };
  const setIcon = a.setIcon?.bind(a);
  if (setIcon) a.setIcon = (details, cb) => {
   const r = setIcon(details, cb);
   const key = Number.isInteger(details?.tabId) ? details.tabId : -1;
   capture(details).then(url => { if (url) icons.set(key, url); else icons.delete(key); tell(details?.tabId); },
                         () => { icons.delete(key); tell(details?.tabId); });
   return r;
  };
 }
 // The package's hook (ChromiumActionHook) is in from the worker's first line
 // and leaves this to the first read: a listener added there would wake the
 // worker for every page.
 const watch = g.__yabActionWatch;
 // A read for an icon alone (native state, 0091) adds none: Chrome itself says
 // when the tab's action changes.
 if (a && watch && !watch.follows && !identity.iconOnly) {
  watch.follows = true;
  // Chrome drops a tab's own action values when it navigates.
  chrome.tabs.onUpdated.addListener((tabId, change) => { if (change.url) { watch.icons.delete(tabId); watch.tell(tabId); } });
  chrome.tabs.onRemoved.addListener(tabId => watch.icons.delete(tabId));
 }
 if (!a) return {action: false};
 let tabId;
 if (Number.isInteger(identity.tabId)) {
  const tab = await chrome.tabs.get(identity.tabId);
  if (tab.id !== identity.tabId || tab.windowId !== windowId)
   return {action: true, error: 'Native page identity no longer matches this profile/window'};
  tabId = tab.id;
 } else {
  const rows = await chrome.tabs.query({windowId});
  if (rows.length !== 1) return {action: true, error: 'Expected one native tab in the page window, found ' + rows.length};
  tabId = rows[0].id;
 }
 const [title, badge, background, color, enabled, popup] = await Promise.all([
  a.getTitle({tabId}), a.getBadgeText({tabId}), a.getBadgeBackgroundColor({tabId}),
  a.getBadgeTextColor ? a.getBadgeTextColor({tabId}) : null,
  a.isEnabled ? a.isEnabled(tabId) : true, a.getPopup({tabId})]);
 const icons = g.__yabActionWatch?.icons;
 // The declarativeNetRequest count is hidden from an extension without
 // feedback access; Chrome answers a placeholder, never the number.
 const hidden = badge === '<<declarativeNetRequestActionCount>>';
 return {action: true, tabId, title, badge: hidden ? '' : badge, countHidden: hidden, background, color,
         enabled, popup: !!popup, icon: icons ? (icons.get(tabId) ?? icons.get(-1) ?? null) : null,
         iconEverywhere: !!icons && !icons.has(tabId) && icons.has(-1)};
})JS";

static bool ExtensionValidID(NSString* id) {
  NSCharacterSet* invalid = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnop"] invertedSet];
  return id.length == 32 && [id rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

// Called from ExtensionBridgeEvent for the worker's own binding calls.
static bool ExtensionActionBinding(Tab& control, const std::string& extension, NSDictionary* value) {
  if (![S(value, @"op") isEqual:@"action.changed"]) return false;
  NSMutableDictionary* payload = [@{@"extension": @(extension.c_str()), @"profile": @(control.profile.c_str()), @"reason": @"action"} mutableCopy];
  if ([value[@"tabId"] isKindOfClass:NSNumber.class]) payload[@"nativeTab"] = value[@"tabId"];
  Event(@"ext.actions.changed", &control, payload);
  return true;
}

// A worker that started again lost the hook; its owner reads it anew.
// Native state (0091) has no hook to lose: the worker comes and goes as in a Chromium browser.
static void ExtensionActionWorker(Tab& control, NSString* extension, const std::string& before, const std::string& now) {
  if (YABCORE_NATIVE_ACTION_STATE) return;
  if (now != "running" || before == "running" || !ExtensionValidID(extension)) return;
  Event(@"ext.actions.changed", &control, @{@"extension": extension, @"profile": @(control.profile.c_str()), @"reason": @"worker"});
}

// A worker session Yab opened only for an action press or an icon read is let
// go 30 s after its last use, so Chrome can stop the idle worker as it does
// without Yab: Chromium never stops a service worker with DevTools attached
// (ServiceWorkerVersion::OnRequestTermination), and a session kept for good
// kept every pinned extension's worker, and its heap, alive until quit.
// A session someone else opened (the WebKit bridge) is theirs to keep.
static std::map<std::string, double> extensionActionLeases;
static bool ExtensionActionLeasable(const std::string& key) {
  return extensionActionLeases.count(key) || !extensionWorkers.count(key);
}
static void ExtensionActionLease(const std::string& key) {
  extensionActionLeases[key] = Now();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 31 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    auto lease = extensionActionLeases.find(key);
    if (lease == extensionActionLeases.end() || Now() - lease->second < 30) return;  // used since: its own check follows
    extensionActionLeases.erase(lease);
    auto worker = extensionWorkers.find(key);
    if (worker == extensionWorkers.end() || extensionOpening.count(key)) return;
    std::string session = worker->second.session;
    if (auto t = tabs.find(worker->second.tab); t != tabs.end())
      ExtensionCDP(t->second, @"Target.detachFromTarget", @{@"sessionId": @(session.c_str())}, Ignore);
    ExtensionForgetSession(session, @"Extension action session released");
  });
}

static void ExtensionActionCollect(std::string control, std::string page, int windowId, int nativeTab, NSArray* ids, size_t index,
                                   NSMutableArray* rows, NSString* request, NSArray* native = nil) {
  auto c = tabs.find(control);
  if (c == tabs.end() || c->second.closing) { Reply(request, nil, @"Extension control tab closed"); return; }
  auto owner = tabs.find(page);
  if (owner == tabs.end() || owner->second.closing || !ExtensionActionPageOf(c->second.profile, owner->second.profile)) {
    Reply(request, nil, @"Extension action owner closed or changed profile"); return;
  }
  if (index >= ids.count) {
    if (!native) { Reply(request, @{@"windowId": @(windowId), @"actions": rows}); return; }
    // Icons the browser process could not give (below): the worker's record.
    NSMutableArray* merged = [NSMutableArray new];
    for (NSDictionary* row in native) {
      NSMutableDictionary* copy = [row mutableCopy];
      for (NSDictionary* read in rows) {
        if (![read[@"id"] isEqual:row[@"id"]] || read[@"error"]) continue;
        if ([read[@"icon"] isKindOfClass:NSString.class]) copy[@"icon"] = read[@"icon"];
        copy[@"iconEverywhere"] = @([read[@"iconEverywhere"] boolValue]);
      }
      [merged addObject:copy];
    }
    Reply(request, @{@"windowId": @(windowId), @"actions": merged, @"native": @YES}); return;
  }
  NSString* extension = ids[index];
  auto next = [control, page, windowId, nativeTab, ids, index, rows, request, native]() {
    dispatch_async(dispatch_get_main_queue(), ^{ ExtensionActionCollect(control, page, windowId, nativeTab, ids, index + 1, rows, request, native); });
  };
  std::string leaseKey = c->second.profile + ":" + Key(extension);
  bool lease = ExtensionActionLeasable(leaseKey);
  bool iconOnly = native != nil;
  ExtensionWithWorker(c->second, extension, [extension, windowId, nativeTab, rows, next, lease, leaseKey, iconOnly](ExtensionWorker worker) {
    if (lease) ExtensionActionLease(leaseKey);
    NSMutableDictionary* identity = [(nativeTab >= 0 ? @{@"windowId": @(windowId), @"tabId": @(nativeTab)} : @{@"windowId": @(windowId)}) mutableCopy];
    if (iconOnly) identity[@"iconOnly"] = @YES;
    NSString* call = [NSString stringWithFormat:@"(%@)(%@)", ExtensionActionScript, JSON(identity)];
#if !defined(CEF_YAB_OPTIONS_CREATION_VERSION)
    // The same native creation compatibility route in the extension worker,
    // before its action can delegate an Options press to the background.
    call = [NSString stringWithFormat:@"(%s);%@", yab_extension_options::kInstall, call];
#endif
    ExtensionEvaluate(worker, call, [extension, rows, next](NSDictionary* value, NSString* error) {
      NSMutableDictionary* row = [@{@"id": extension} mutableCopy];
      if (error) row[@"error"] = error;
      else if ([value isKindOfClass:NSDictionary.class]) [row addEntriesFromDictionary:value];
      else row[@"error"] = @"Extension worker returned no action state";
      [rows addObject:row]; next();
    });
  }, [extension, rows, next](NSDictionary*, NSString* error) {
    [rows addObject:@{@"id": extension, @"error": error ?: @"No extension worker"}]; next();
  });
}

#if YABCORE_NATIVE_ACTION_STATE
static NSArray* NativeActionColor(int argb) {
  uint32_t v = static_cast<uint32_t>(argb);
  return @[@((v >> 16) & 0xff), @((v >> 8) & 0xff), @(v & 0xff), @((v >> 24) & 0xff)];
}
// One button's state as a Chromium browser's toolbar has it for this page (0091), read in
// the browser process. Chrome keeps every value per tab, so nothing here wakes
// the extension's worker or holds a DevTools session on it: the worker stops
// when idle, as in a Chromium browser. The row is the worker read's (ExtensionActionScript),
// the badge the toolbar's own, the declarativeNetRequest count included.
// `iconMissing`: the extension set an icon the browser process has no 1x
// picture of (0091 gives As1xPNGBytes only); the worker's record has it.
static NSDictionary* NativeActionRow(Tab& page, NSString* extension) {
  CefRefPtr<CefDictionaryValue> state = page.browser ? page.browser->GetHost()->GetExtensionActionState(Key(extension)) : nullptr;
  if (!state) return @{@"id": extension, @"action": @NO};
  auto text = [&](const char* key) { return state->HasKey(key) ? Str(state->GetString(key)) : @""; };
  auto flag = [&](const char* key) { return @(state->HasKey(key) && state->GetBool(key)); };
  NSMutableDictionary* row = [@{@"id": extension, @"action": @YES, @"tabId": @(state->GetInt("tabId")),
    @"title": text("title"), @"badge": text("badge"), @"countHidden": @NO,
    @"background": NativeActionColor(state->GetInt("badgeBackgroundColor")), @"color": NativeActionColor(state->GetInt("badgeTextColor")),
    @"enabled": flag("enabled"), @"popup": flag("popup"), @"iconEverywhere": flag("iconEverywhere")} mutableCopy];
  if (state->HasKey("icon")) row[@"icon"] = text("icon");
  else if ([flag("iconSet") boolValue]) row[@"iconMissing"] = @YES;
  return row;
}
// Chrome changed an action: for one page, or every page of a profile. The
// app reads the pages that pin it again (ChromiumColumn.receive).
static void NativeActionChanged(CefRefPtr<CefBrowser> browser, NSString* extension, NSString* profilePath) {
  if (!ExtensionValidID(extension)) return;
  std::set<std::string> told;
  auto tell = [&](const std::string& profile, Tab* page, int nativeTab) {
    if (profile.empty() || !told.insert(profile + "|" + std::to_string(nativeTab)).second) return;
    NSMutableDictionary* payload = [@{@"extension": extension, @"profile": @(profile.c_str()), @"reason": @"action"} mutableCopy];
    if (nativeTab >= 0) payload[@"nativeTab"] = @(nativeTab);
    Event(@"ext.actions.changed", page, payload);
  };
  if (browser) {
    Tab* page = Find(browser);
    if (!page || page->internal || page->closing || !page->browser) return;
    CefRefPtr<CefDictionaryValue> state = page->browser->GetHost()->GetExtensionActionState(Key(extension));
    tell(page->profile, page, state && state->HasKey("tabId") ? state->GetInt("tabId") : -1);
    return;
  }
  // Every tab: each profile whose data lives at that path, and the private
  // sides made of it (an off-the-record profile shares Chrome's dispatcher).
  std::set<std::string> matched;
  for (auto& [key, profile] : profiles)
    if (profile.context && !profile.privateMode && [Str(profile.context->GetCachePath()) isEqual:profilePath]) matched.insert(key);
  // A path Yab cannot place (CEF's own off-the-record default): every
  // profile reads again; the app rereads only pages that pin the extension.
  for (auto& [key, profile] : profiles)
    if (matched.empty() || matched.count(key) || (profile.privateMode && matched.count(profile.parent))) tell(key, nullptr, -1);
}
#endif

static bool ExtensionActionCommand(Tab& t, NSString* method, NSDictionary* p, NSString* request) {
  bool press = [method isEqual:@"ext.actions.openPopup"];
  if (!press && ![method isEqual:@"ext.actions.state"]) return false;
  if (![Str(t.browser->GetMainFrame()->GetURL()) isEqual:@"chrome://extensions/"]) {
    Reply(request, nil, @"Action state requires this profile's privileged extension-management tab"); return true;
  }
  if (profiles[t.profile].privateMode) { Reply(request, nil, @"Extension actions are unavailable in private profiles"); return true; }
  NSArray* ids = press ? @[S(p, @"extension")] : ([p[@"extensions"] isKindOfClass:NSArray.class] ? p[@"extensions"] : nil);
  // As many as the person pinned: Chrome has no count of extensions, and a
  // fixed 64 failed every button's state past it. The wire bounds bytes.
  if (!ids) { Reply(request, nil, @"extensions must list Chrome extension IDs"); return true; }
  for (id value in ids) if (![value isKindOfClass:NSString.class] || !ExtensionValidID(value)) {
    Reply(request, nil, @"extensions must list Chrome extension IDs (32 lowercase letters a-p)"); return true;
  }
  auto page = tabs.find(Key(S(p, @"page")));
  if (page == tabs.end() || !page->second.browser || page->second.closing || page->second.internal || !page->second.adopted || !ExtensionActionPageOf(t.profile, page->second.profile)) {
    Reply(request, nil, @"page must be an open Yab tab of this profile or its private side"); return true;
  }
  std::string control = t.id, pageID = page->second.id;
  auto open = [control, pageID, ids, request](int windowId) {
    auto c = tabs.find(control), page = tabs.find(pageID);
    if (c == tabs.end() || page == tabs.end() || page->second.closing || !ExtensionActionPageOf(c->second.profile, page->second.profile)) {
      Reply(request, nil, @"Extension action owner closed"); return;
    }
    std::string leaseKey = c->second.profile + ":" + Key(ids[0]);
    bool lease = ExtensionActionLeasable(leaseKey);
    ExtensionWithWorker(c->second, ids[0], [control, pageID, windowId, request, lease, leaseKey](ExtensionWorker worker) {
      if (lease) ExtensionActionLease(leaseKey);
      auto c = tabs.find(control), page = tabs.find(pageID);
      if (c == tabs.end() || page == tabs.end() || page->second.closing || !ExtensionActionPageOf(c->second.profile, page->second.profile)) {
        Reply(request, nil, @"Extension action owner closed"); return;
      }
      NSString* script = [NSString stringWithFormat:@"(async()=>{const a=chrome.action??chrome.browserAction;if(!a?.openPopup)throw Error('This action cannot open a popup');await a.openPopup({windowId:%d});return true})()", windowId];
      ExtensionEvaluate(worker, script, [request](NSDictionary* value, NSString* error) { Reply(request, value, error); });
    }, [request](NSDictionary*, NSString* error) { Reply(request, nil, error); });
  };
  NSArray* nativeRows = nil;
  NSArray* missing = ids;
#if YABCORE_NATIVE_ACTION_STATE
  if (!press) {
    NSMutableArray* rows = [NSMutableArray new], *icons = [NSMutableArray new];
    for (NSString* extension in ids) {
      NSMutableDictionary* row = [NativeActionRow(page->second, extension) mutableCopy];
      if ([row[@"iconMissing"] boolValue]) [icons addObject:extension];
      [row removeObjectForKey:@"iconMissing"];
      [rows addObject:row];
    }
    if (!icons.count) { Reply(request, @{@"actions": rows, @"native": @YES}); return true; }
    nativeRows = rows; missing = icons;
  }
#endif
#if YABCORE_NATIVE_TAB_MODEL && YABCORE_NATIVE_PAGE
  auto native = page->second.browser->GetHost()->GetExternalPageState();
  auto tabID = native ? native->GetValue("extensionTabId") : nullptr;
  auto windowID = native ? native->GetValue("extensionWindowId") : nullptr;
  if (!native || native->GetInt("browserId") != page->second.browser->GetIdentifier() ||
      !tabID || tabID->GetType() != VTYPE_INT || tabID->GetInt() < 0 ||
      !windowID || windowID->GetType() != VTYPE_INT || windowID->GetInt() < 0) {
    if (nativeRows) Reply(request, @{@"actions": nativeRows, @"native": @YES});
    else Reply(request, nil, @"Native extension tab identity is unavailable");
    return true;
  }
  if (press) open(windowID->GetInt());
  else ExtensionActionCollect(control, pageID, windowID->GetInt(), tabID->GetInt(), missing, 0, [NSMutableArray new], request, nativeRows);
#else
  CDP(page->second, @"Browser.getWindowForTarget", @{}, [control, pageID, missing, request, press, open, nativeRows](NSDictionary* r, NSString* error) {
    int windowId = [r[@"windowId"] isKindOfClass:NSNumber.class] ? [r[@"windowId"] intValue] : 0;
    if (error || windowId <= 0) {
      if (nativeRows) Reply(request, @{@"actions": nativeRows, @"native": @YES});
      else Reply(request, nil, error ?: @"Chrome did not name the page's window");
      return;
    }
    if (press) open(windowId);
    else ExtensionActionCollect(control, pageID, windowId, -1, missing, 0, [NSMutableArray new], request, nativeRows);
  });
#endif
  return true;
}
