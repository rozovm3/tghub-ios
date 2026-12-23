#import "TGHubHaptics.h"

bool TGHubVibrationEnabled(void) {
    // The dictionary and the key of TGHubInterfaceSettings.swift; on until the setting is touched.
    NSNumber *value = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"tghub.interface"][@"inAppVibration"];
    return value == nil || [value boolValue];
}
