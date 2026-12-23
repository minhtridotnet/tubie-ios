#import <UIKit/UIKit.h>

@class TBRootViewController, TBSettingsViewController;

@interface TBAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) TBRootViewController *rootViewController;
- (void)reloadInterfaceLanguageFromSettings:(TBSettingsViewController *)settings;
@end
