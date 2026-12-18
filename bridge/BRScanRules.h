// Pure matching helpers for the sensitive-page check of "Page text" (docs/architecture.md).
// Foundation only: no CEF headers, so tests/bridge/scan_rules_test.mm can compile this alone.
// The rules match WHOLE words / URL segments / host labels (never substrings of ordinary words),
// except for distinctive payment/identity vendor names, where a substring is safe.
#pragma once
#import <Foundation/Foundation.h>

namespace brscan {

// Lowercased words of |s|: split at every non-letter (digits, '-', '_', '.', spaces ...) and at
// camelCase boundaries ("cardNumber" -> card, number; "CVVNumber" -> cvv, number).
inline NSArray<NSString*>* SplitWords(NSString* s) {
  NSMutableArray<NSString*>* out = [NSMutableArray array];
  NSMutableString* cur = [NSMutableString string];
  NSCharacterSet* letters = NSCharacterSet.letterCharacterSet;
  NSCharacterSet* uppers = NSCharacterSet.uppercaseLetterCharacterSet;
  NSUInteger n = s.length;
  auto flush = [&]() { if (cur.length) { [out addObject:cur.lowercaseString]; cur = [NSMutableString string]; } };
  for (NSUInteger i = 0; i < n; i++) {
    unichar c = [s characterAtIndex:i];
    if (![letters characterIsMember:c]) { flush(); continue; }
    if ([uppers characterIsMember:c] && cur.length) {
      unichar last = [cur characterAtIndex:cur.length - 1];
      bool lastUpper = [uppers characterIsMember:last];
      bool nextLower = i + 1 < n && ![uppers characterIsMember:[s characterAtIndex:i + 1]] &&
                       [letters characterIsMember:[s characterAtIndex:i + 1]];
      if (!lastUpper || nextLower) flush();
    }
    [cur appendFormat:@"%C", c];
  }
  flush();
  return out;
}

inline bool HasWord(NSArray<NSString*>* words, NSArray<NSString*>* set) {
  for (NSString* w in words) if ([set containsObject:w]) return true;
  return false;
}

// Two adjacent words a, b ("sign" "in", "card" "number").
inline bool HasPair(NSArray<NSString*>* words, NSString* a, NSString* b) {
  for (NSUInteger i = 0; i + 1 < words.count; i++)
    if ([words[i] isEqualToString:a] && [words[i + 1] isEqualToString:b]) return true;
  return false;
}

inline bool HasAnyPair(NSArray<NSString*>* words, NSArray<NSArray<NSString*>*>* pairs) {
  for (NSArray<NSString*>* p in pairs) if (HasPair(words, p[0], p[1])) return true;
  return false;
}

inline bool HasAffix(NSString* w, NSArray<NSString*>* affixes) {
  for (NSString* a in affixes) if ([w hasPrefix:a] || [w hasSuffix:a]) return true;
  return false;
}

// <input> name / id (any case): password, one-time code, passport, SSN and card words.
//  - substring anywhere: password, passwd, passwort ("userpassword", "txtPassword");
//  - whole word: pass, passe (mot de passe), passw, passcode, passphrase, passkey, pwd, otp, totp, mfa, passport, ssn, cvv, cvc,
//    cardnumber, cardnum, ccnumber, ccnum, securitycode;
//  - word prefix or suffix: otp, cardnumber, ccnumber, securitycode, cvv, cvc ("otpcode", "cardnumberfield",
//    "securitycodeinput"), and the suffix "pass" ("userpass", "loginpass", "newpass", "USERPASS");
//  - adjacent words: card number, card num, cc number, cc num, security code (all-caps runs and camelCase
//    are split first: "cardNumber", "CVVCode").
// The suffix "pass" excludes real words that end in it (bypass, compass, overpass, underpass, trespass,
// surpass, impass). "pass" as a PREFIX only counts for the explicit words above, so "passenger",
// "passage", "passive" stay allowed. "rootPath", "footprint", "hotpink" do not match.
inline bool SensitiveInputName(NSString* raw) {
  static NSArray<NSString*>* single = @[@"pass", @"passe", @"passw", @"passcode", @"passphrase", @"passkey", @"pwd",
                                        @"otp", @"totp", @"mfa", @"passport", @"ssn", @"cardnumber",
                                        @"cardnum", @"ccnumber", @"ccnum", @"cvv", @"cvc", @"securitycode"];
  static NSArray<NSString*>* affixes = @[@"otp", @"cardnumber", @"ccnumber", @"securitycode", @"cvv", @"cvc"];
  static NSArray<NSString*>* passNotWords = @[@"bypass", @"compass", @"overpass", @"underpass", @"trespass",
                                              @"surpass", @"impass"];
  static NSArray<NSArray<NSString*>*>* pairs = @[@[@"card", @"number"], @[@"card", @"num"], @[@"cc", @"number"],
                                                 @[@"cc", @"num"], @[@"security", @"code"]];
  NSString* lower = raw.lowercaseString;
  if ([lower containsString:@"password"] || [lower containsString:@"passwd"] || [lower containsString:@"passwort"])
    return true;
  NSArray<NSString*>* words = SplitWords(raw);
  if (HasWord(words, single)) return true;
  for (NSString* w in words) {
    if (HasAffix(w, affixes)) return true;
    if (w.length > 4 && [w hasSuffix:@"pass"]) {
      bool word = false;
      for (NSString* x in passNotWords) if ([w hasSuffix:x]) word = true;
      if (!word) return true;
    }
  }
  return HasAnyPair(words, pairs);
}

// ---- URL parsing (NSURLComponents; manual fallback so a malformed value is still checked) ----

struct ParsedURL {
  NSString* host = @"";
  NSArray<NSString*>* segments = @[];            // decoded path segments, empty ones dropped
  NSArray<NSURLQueryItem*>* query = @[];         // decoded names / values
};

inline ParsedURL ParseURL(NSString* raw) {
  ParsedURL out;
  NSString* s = raw;
  NSURLComponents* c = [NSURLComponents componentsWithString:s];
  if (!c) {   // spaces, stray characters: percent-encode and retry
    NSString* enc = [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    c = enc ? [NSURLComponents componentsWithString:enc] : nil;
  }
  NSString* path = nil;
  if (c) {
    out.host = c.host ?: @"";
    path = c.path ?: @"";
    out.query = c.queryItems ?: @[];
  } else {   // last resort: split by hand
    NSRange h = [s rangeOfString:@"#"];
    if (h.location != NSNotFound) s = [s substringToIndex:h.location];
    NSRange q = [s rangeOfString:@"?"];
    NSMutableArray* items = [NSMutableArray array];
    if (q.location != NSNotFound) {
      for (NSString* kv in [[s substringFromIndex:q.location + 1] componentsSeparatedByString:@"&"]) {
        NSRange eq = [kv rangeOfString:@"="];
        [items addObject:[NSURLQueryItem queryItemWithName:eq.location == NSNotFound ? kv : [kv substringToIndex:eq.location]
                                                     value:eq.location == NSNotFound ? nil : [kv substringFromIndex:eq.location + 1]]];
      }
      s = [s substringToIndex:q.location];
    }
    out.query = items;
    path = s;
  }
  NSMutableArray<NSString*>* segs = [NSMutableArray array];
  for (NSString* seg in [path componentsSeparatedByString:@"/"]) if (seg.length) [segs addObject:seg];
  out.segments = segs;
  return out;
}

// A segment without its extension: "login.php" -> "login".
inline NSString* Basename(NSString* seg) {
  NSRange dot = [seg rangeOfString:@"."];
  return dot.location == NSNotFound ? seg : [seg substringToIndex:dot.location];
}

// ---- <form action> ----

inline bool ActionWordsHit(NSArray<NSString*>* words) {
  static NSArray<NSString*>* single = @[@"login", @"signin", @"signon", @"logon", @"auth", @"oauth", @"sso",
                                        @"authorize", @"authenticate", @"authentication", @"session", @"sessions",
                                        @"checkout"];
  static NSArray<NSString*>* affixes = @[@"login", @"signin", @"checkout"];
  static NSArray<NSArray<NSString*>*>* pairs = @[@[@"sign", @"in"], @[@"log", @"in"], @[@"log", @"on"],
                                                 @[@"sign", @"on"], @[@"security", @"check"]];
  if (HasWord(words, single) || HasAnyPair(words, pairs)) return true;
  for (NSString* w in words) {
    if ([w hasPrefix:@"signing"]) continue;   // "signing", not "signin"
    if (HasAffix(w, affixes)) return true;
  }
  return false;
}

inline bool QueryHit(NSArray<NSURLQueryItem*>* items, bool (*hit)(NSArray<NSString*>*)) {
  for (NSURLQueryItem* it in items) {
    if (hit(SplitWords(it.name ?: @""))) return true;
    if (it.value && hit(SplitWords(it.value))) return true;
  }
  return false;
}

// <form action>: the host (HostSensitive), a path segment, or a query key or value, with a login / auth / session / checkout word:
// "/auth/x", "/auth//callback", "/session", "/sessions", "/login.php", "/wp-login.php", "/sign-in", "/userlogin",
// "/checkoutnow", "/j_security_check", "?action=login", "?login", "index.php?route=account/login",
// "/?wc-ajax=checkout"; not "/authors/", "?author=". Words are camelCase / non-letter split; "login",
// "signin" and "checkout" also count as a word prefix or suffix.
inline bool HostSensitive(NSString* host);   // below, with the frame rules

inline bool SensitiveFormAction(NSString* action) {
  ParsedURL u = ParseURL(action);
  if (HostSensitive(u.host)) return true;
  for (NSString* seg in u.segments) if (ActionWordsHit(SplitWords(seg))) return true;
  return QueryHit(u.query, ActionWordsHit);
}

// ---- main-frame URL ----

// One path segment (extension dropped, camelCase aware). Blocks when the segment
//  - equals auth, oauth, sso, login, signin, sign-in, sign_in, log-in, logon, signon, checkout, payment,
//    payments, pay, authorize, authenticate, authentication, j_security_check or j_spring_security_check;
//  - starts with login, signin (not "signing"), signon, logon, checkout, payment or oauth, with or without a
//    separator: "login-help", "LoginPage", "checkout-step-2", "checkout_shipping", "paymentmethod",
//    "payment-details", "oauth2";
//  - has auth / sso / authorize / authenticate / authentication as its FIRST word ("auth2", "auth-callback"),
//    or starts with the words sign in / log in / log on / sign on ("SignInPage", "log_in").
// Fail-safe on purpose: "payment-apps-explained" and "checkout-line-tips" are blocked too (a payment
// slug cannot be told from an article by a clean rule). "pay" only blocks as a whole segment.
inline bool SensitiveSegment(NSString* seg) {
  static NSArray<NSString*>* equal = @[@"auth", @"oauth", @"sso", @"login", @"signin", @"sign-in", @"sign_in",
                                       @"log-in", @"logon", @"signon", @"checkout", @"payment", @"payments", @"pay",
                                       @"authorize", @"authenticate", @"authentication", @"j_security_check",
                                       @"j_spring_security_check"];
  static NSArray<NSString*>* prefixes = @[@"login", @"signin", @"signon", @"logon", @"checkout", @"payment", @"oauth"];
  static NSArray<NSString*>* firstWords = @[@"auth", @"sso", @"authorize", @"authenticate", @"authentication"];
  static NSArray<NSArray<NSString*>*>* pairs = @[@[@"sign", @"in"], @[@"log", @"in"], @[@"log", @"on"], @[@"sign", @"on"]];
  NSString* base = Basename(seg);
  NSString* lc = base.lowercaseString;
  if ([equal containsObject:lc]) return true;
  for (NSString* pre in prefixes) {
    if (![lc hasPrefix:pre]) continue;
    if ([pre isEqualToString:@"signin"] && [lc hasPrefix:@"signing"]) continue;
    return true;
  }
  NSArray<NSString*>* words = SplitWords(base);
  if (words.count && [firstWords containsObject:words[0]]) return true;
  if (words.count > 1 && HasAnyPair(@[words[0], words[1]], pairs)) return true;
  return false;
}

inline bool SensitiveUrlPath(NSString* path) {
  if ([path.lowercaseString containsString:@"/account/login"]) return true;
  for (NSString* seg in [path componentsSeparatedByString:@"/"]) if (SensitiveSegment(seg)) return true;
  return false;
}

// Whole main-frame URL: the path rules above, plus the query: the values of the keys route, action, page
// and wc-ajax, and any value containing "/", are treated as a path ("?route=account/login",
// "?route=checkout/checkout", "?action=login"; "?q=login" is NOT blocked).
inline bool SensitiveMainFrameURL(NSString* url) {
  ParsedURL u = ParseURL(url);
  if (SensitiveUrlPath([@"/" stringByAppendingString:[u.segments componentsJoinedByString:@"/"]])) return true;
  static NSArray<NSString*>* keys = @[@"route", @"action", @"page", @"wc-ajax"];
  for (NSURLQueryItem* it in u.query) {
    if (!it.value.length) continue;
    if ([keys containsObject:(it.name ?: @"").lowercaseString] || [it.value containsString:@"/"]) {
      if (SensitiveUrlPath([@"/" stringByAppendingString:it.value])) return true;
    }
  }
  return false;
}

// Distinctive vendor names: substring match is safe for these.
inline bool HasVendorName(NSString* lower) {
  static NSArray<NSString*>* vendors = @[@"stripe", @"paypal", @"braintree", @"adyen", @"squareup", @"klarna",
                                         @"okta", @"auth0", @"pay.google", @"applepay", @"apple-pay"];
  for (NSString* v in vendors) if ([lower containsString:v]) return true;
  return false;
}

inline bool FrameWordsHit(NSArray<NSString*>* words) {
  static NSArray<NSString*>* single = @[@"auth", @"oauth", @"sso", @"login", @"signin", @"signon", @"logon",
                                        @"checkout", @"payment", @"payments", @"pay", @"authorize",
                                        @"authenticate", @"authentication"];
  static NSArray<NSArray<NSString*>*>* pairs = @[@[@"sign", @"in"], @[@"log", @"in"], @[@"log", @"on"],
                                                 @[@"sign", @"on"]];
  return HasWord(words, single) || HasAnyPair(words, pairs);
}

// <iframe>/<frame>/<object>/<embed> name / id: whole words, a vendor name, or a name STARTING with login,
// signin, checkout, payment or auth ("loginframe", "authiframe", "paymentiframe"; "author..." is not auth).
// The title is NOT used.
inline bool SensitiveFrameName(NSString* raw) {
  NSString* lc = raw.lowercaseString;
  if (HasVendorName(lc) || FrameWordsHit(SplitWords(raw))) return true;
  for (NSString* pre in @[@"login", @"signin", @"checkout", @"payment", @"auth"]) {
    if (![lc hasPrefix:pre]) continue;
    if ([pre isEqualToString:@"auth"] && [lc hasPrefix:@"author"] && ![lc hasPrefix:@"authoriz"]) continue;
    if ([pre isEqualToString:@"auth"] && [lc hasPrefix:@"authentic"] && ![lc hasPrefix:@"authenticat"]) continue;
    return true;
  }
  return false;
}

// Host labels (form actions and frame URLs): a label that is such a word, "accounts", starts with login /
// signin / checkout / payment / authentication, or ends with payment / payments / checkout / login
// ("login.uni.edu", "checkout.shop.com", "authentication.td.com", "hpp.realexpayments.com").
inline bool HostSensitive(NSString* host) {
  static NSArray<NSString*>* labelPrefix = @[@"login", @"signin", @"checkout", @"payment", @"authentication"];
  static NSArray<NSString*>* labelSuffix = @[@"payment", @"payments", @"checkout", @"login"];
  for (NSString* label in [host componentsSeparatedByString:@"."]) {
    NSString* lc = label.lowercaseString;
    if (FrameWordsHit(SplitWords(label)) || [lc isEqualToString:@"accounts"]) return true;
    for (NSString* p in labelPrefix) if ([lc hasPrefix:p]) return true;
    for (NSString* x in labelSuffix) if ([lc hasSuffix:x]) return true;
  }
  return false;
}

// Frame query, deliberately narrow (embeds carry titles, share ids and page URLs in their query): the
// values of route / action / page / wc-ajax as a path; a key that is itself a login word ("?login");
// an OAuth request (response_type together with redirect_uri or client_id).
inline bool FrameQueryHit(NSArray<NSURLQueryItem*>* items) {
  static NSArray<NSString*>* valueKeys = @[@"route", @"action", @"page", @"wc-ajax"];
  static NSArray<NSString*>* loginKeys = @[@"login", @"signin", @"sign-in", @"sign_in", @"log-in", @"logon", @"signon"];
  bool responseType = false, redirectOrClient = false;
  for (NSURLQueryItem* it in items) {
    NSString* k = (it.name ?: @"").lowercaseString;
    if ([loginKeys containsObject:k]) return true;
    if ([valueKeys containsObject:k] && it.value.length &&
        SensitiveUrlPath([@"/" stringByAppendingString:it.value])) return true;
    if ([k isEqualToString:@"response_type"]) responseType = true;
    if ([k isEqualToString:@"redirect_uri"] || [k isEqualToString:@"client_id"]) redirectOrClient = true;
  }
  return responseType && redirectOrClient;
}

// <iframe src> / <object data> / <embed src>: a vendor name anywhere; a host label that is such a word,
// "accounts", starts with login / signin / checkout / payment / authentication, or ends with payment /
// payments / checkout / login ("authentication.td.com", "hpp.realexpayments.com"); a path segment that is
// such a word or passes the main-frame segment rules; or such a word in the narrow query rules of FrameQueryHit.
inline bool SensitiveFrameURL(NSString* raw) {
  if (HasVendorName(raw.lowercaseString)) return true;
  ParsedURL u = ParseURL(raw);
  if (HostSensitive(u.host)) return true;
  for (NSString* seg in u.segments) if (SensitiveSegment(seg) || FrameWordsHit(SplitWords(seg))) return true;
  return FrameQueryHit(u.query);
}

}  // namespace brscan
