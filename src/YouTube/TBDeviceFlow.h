#import <Foundation/Foundation.h>

// The built-in TV endpoint and Google's public limited-input endpoint use
// different form keys and grant types. Only the token exchange needs a secret.
static inline NSDictionary *TBDeviceTokenFields(NSString *identifier, NSString *secret, NSString *code, BOOL custom)
{
    return @{@"client_id": identifier, @"client_secret": secret,
             (custom ? @"device_code" : @"code"): code,
             @"grant_type": custom ? @"urn:ietf:params:oauth:grant-type:device_code" : @"http://oauth.net/grant_type/device/1.0"};
}

static inline NSTimeInterval TBDevicePollingInterval(NSString *error, NSTimeInterval interval, BOOL networkFailure)
{
    if ([error isEqualToString:@"authorization_pending"]) return interval;
    if ([error isEqualToString:@"slow_down"] || networkFailure) return interval + 5;
    return 0;
}
