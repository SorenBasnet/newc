// Tests for bridge/BRScanRules.h (sensitive-page matching). Run: bash tests/bridge/run_scan_rules_test.sh
#import "BRScanRules.h"
#include <cstdio>
using namespace brscan;
static int fails = 0, total = 0;
static void Check(const char* what, NSString* in, bool got, bool want) {
  total++;
  if (got != want) { fails++; printf("FAIL %s(%s): got %d want %d\n", what, in.UTF8String, got, want); }
}
int main() {
  @autoreleasepool {
    // 1. frames
    for (NSString* s in @[@"Lesson 3", @"Author", @"video-player", @"yt-embed", @"Passenger", @"author-bio"])
      { Check("frameName", s, SensitiveFrameName(s), false); }
    for (NSString* s in @[@"login", @"sign-in-frame", @"authFrame", @"sso", @"stripe-card", @"paypal_btn", @"checkout", @"Payment",
                          @"okta-widget", @"signIn"])
      { Check("frameName", s, SensitiveFrameName(s), true); }
    for (NSString* s in @[@"https://www.youtube.com/embed/Lesson3",
                          @"https://maps.example.com/authors/map", @"https://player.vimeo.com/video/1", @"about:blank",
                          @"https://example.com/embed/passenger-info", @"https://ssoup.example.com/", @"https://example.com/payments-news-roundup"])
      { Check("frameURL", s, SensitiveFrameURL(s), s.length ? [s containsString:@"payments-news"] : false); }
    for (NSString* s in @[@"https://accounts.google.com/o/oauth2/auth", @"https://login.example.com/", @"https://example.com/auth/start",
                          @"https://example.com/sso", @"https://checkout.stripe.com/c/pay", @"https://js.stripe.com/v3/",
                          @"https://www.paypal.com/x", @"https://example.com/log-in", @"//example.com/sign-in", @"https://x.com/pay/frame",
                          @"https://pay.google.com/", @"https://dev-1.okta.com/", @"https://tenant.auth0.com/login", @"/login/frame.html"])
      { Check("frameURL", s, SensitiveFrameURL(s), true); }
    // 2. input names
    for (NSString* s in @[@"passenger", @"passengers", @"compass", @"encompass", @"passage", @"passive", @"bypass", @"rootPath", @"footprint", @"hotpink", @"search", @"email",
                          @"first_name", @"passage", @"mfaculty", @"cardholder", @"discount-code", @"cc-exp"])
      { Check("inputName", s, SensitiveInputName(s), false); }
    for (NSString* s in @[@"pass", @"password", @"Password", @"user_password", @"userPass", @"passwd", @"passcode", @"passphrase", @"pwd",
                          @"otp", @"totp", @"mfa", @"passport", @"passport-number", @"passwordConfirm", @"password_confirmation",
                          @"cardnumber", @"card-number", @"card_number", @"cardNumber", @"cc-number", @"ccnumber", @"cc_number",
                          @"cc-num", @"cardnum", @"cvv", @"cvc", @"cvv2", @"securitycode", @"security-code", @"securityCode", @"otp_code", @"pass1"])
      { Check("inputName", s, SensitiveInputName(s), true); }
    // 3. form action
    for (NSString* s in @[@"/authors/", @"/search?author=bob", @"/subscribe", @"https://example.com/contact", @"/oauthors", @"/sessionless", @"/signing/up"])
      { Check("action", s, SensitiveFormAction(s), false); }
    for (NSString* s in @[@"/auth/", @"/auth", @"/session", @"/login.php", @"/wp-login.php", @"/checkout/", @"/sign-in", @"/sign_in",
                          @"/log-in", @"/signin", @"login", @"https://example.com/api/auth/callback", @"/user/Login"])
      { Check("action", s, SensitiveFormAction(s), true); }
    // 4. URL path
    for (NSString* s in @[@"/blog/paying-it-forward", @"/authors/jane", @"/signing-contracts", @"/pay-attention", @"/news/author/jane",
                          @"/", @"/payroll"])
      { Check("path", s, SensitiveUrlPath(s), false); }
    for (NSString* s in @[@"/auth", @"/oauth/authorize", @"/oauth", @"/sso/x", @"/login", @"/Login", @"/login.php", @"/login-help", @"/signin", @"/signin.html",
                          @"/sign-in", @"/logon", @"/checkout", @"/checkout/cart", @"/payment", @"/payments", @"/pay", @"/pay.html",
                          @"/shop/account/login", @"/user/account/login/x"])
      { Check("path", s, SensitiveUrlPath(s), true); }
    for (NSString* s in @[@"https://login.example.com/", @"https://auth.example.com/", @"https://checkout.shop.com/",
                          @"https://login.uni.edu/cgi-bin/x"])
      { Check("action", s, SensitiveFormAction(s), true); }
    for (NSString* s in @[@"https://example.com/embed?title=login", @"https://www.youtube.com/embed/abc?si=Xq3pay7RtLm2",
                          @"https://www.loom.com/embed/x?sid=auth", @"https://codepen.io/x?theme-id=login",
                          @"https://disqus.com/embed/comments/?t_u=https://x.com/blog/login-tips", @"https://x.com/embed?redirect=/checkout"])
      { Check("frameURL", s, SensitiveFrameURL(s), false); }
    for (NSString* s in @[@"https://x.com/embed?route=account/login", @"https://x.com/embed?login",
                          @"https://x.com/embed?response_type=code&client_id=x&redirect_uri=y"])
      { Check("frameURL", s, SensitiveFrameURL(s), true); }
    Check("frameName", @"authentic-quote", SensitiveFrameName(@"authentic-quote"), false);
    // regressions (reviewer probe): every one must block
    for (NSString* s in @[@"/Account/LogOn", @"/j_security_check", @"/j_spring_security_check", @"/oauth2/authorize", @"/authorize",
                          @"/authenticate", @"/authentication/x", @"/sessions", @"/signon", @"/logon", @"/doLogin", @"/userlogin",
                          @"/securelogin", @"/checkoutnow", @"/securecheckout", @"/api//login", @"/auth//callback", @"/LoginForm",
                          @"?action=login", @"?login", @"index.php?route=account/login", @"/?wc-ajax=checkout", @"/u/login/password",
                          @"/oauth/token", @"/sign_in.php", @"/userAuth"])
      { Check("action", s, SensitiveFormAction(s), true); }
    for (NSString* s in @[@"https://x.com/?action=login", @"https://x.com/index.php?route=account/login",
                          @"https://x.com/index.php?route=checkout/checkout", @"https://x.com/Account/LogOn",
                          @"https://x.com/users/sign_in", @"https://x.com/j_security_check", @"https://x.com/oauth2/authorize",
                          @"https://x.com/idp/SSO.saml2", @"https://x.com/signon", @"https://x.com/log_in",
                          @"https://x.com/cart/checkout-step-2", @"https://x.com/checkout_shipping", @"https://x.com/paymentmethod",
                          @"https://x.com/payment-details", @"https://x.com/payment_info", @"https://x.com/payment-apps-explained",
                          @"https://x.com/checkout-line-tips", @"https://x.com/authenticate", @"https://x.com/authorize",
                          @"https://x.com/auth2", @"https://x.com/checkoutnow", @"https://x.com/oauth2", @"https://x.com/LoginPage",
                          @"https://x.com/SignInPage", @"https://x.com/CheckoutPage", @"https://x.com/SignIn",
                          @"https://x.com/login_check", @"https://x.com/page?next=/login"])
      { Check("mainURL", s, SensitiveMainFrameURL(s), true); }
    for (NSString* s in @[@"https://x.com/search?q=login", @"https://x.com/?author=bob", @"https://x.com/authors/jane",
                          @"https://x.com/blog/passenger-guide", @"https://x.com/a?page=3", @"https://x.com/pay-attention"])
      { Check("mainURL", s, SensitiveMainFrameURL(s), false); }
    for (NSString* s in @[@"userpassword", @"loginpass", @"newpass", @"USERPASS", @"otpcode", @"cardnumberfield", @"securitycodeinput",
                          @"passw", @"passwort", @"txtPassword", @"ssn", @"SSN", @"ctl00$Main$txtPass", @"CVVCode", @"cardCVV",
                          @"passwd1", @"mot_de_passe", @"j_password", @"userPWD", @"billing[cc_number]", @"ccNumberInput", @"card[cvc]", @"cvvcode"])
      { Check("inputName", s, SensitiveInputName(s), true); }
    for (NSString* s in @[@"loginframe", @"authiframe", @"paymentiframe", @"login_iframe", @"checkoutframe", @"signinFrame",
                          @"ssoIframe", @"authframe", @"oauth2relay123", @"__privateStripeFrame1234"])
      { Check("frameName", s, SensitiveFrameName(s), true); }
    for (NSString* s in @[@"https://authentication.td.com/", @"https://hpp.realexpayments.com/", @"https://secure.authorize.net/payment",
                          @"https://pay.amazon.com/x", @"https://payments.amazon.com/", @"https://appleid.apple.com/auth/authorize",
                          @"https://idmsa.apple.com/appleauth/auth", @"https://www.facebook.com/v12.0/plugins/login_button.php",
                          @"https://login.live.com/oauth20_authorize.srf", @"https://example.com/signin-oidc",
                          @"https://example.com/frame?action=login",  @"https://example.com/?login",
                          @"https://example.com/loginframe.html", @"https://example.com/paymentform",
                          @"https://checkoutshopper-live.adyen.com/", @"https://signin.aws.amazon.com/"])
      { Check("frameURL", s, SensitiveFrameURL(s), true); }
  }
  printf("%d checks, %d failed\n", total, fails);
  return fails ? 1 : 0;
}
