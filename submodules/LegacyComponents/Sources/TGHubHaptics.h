#import <Foundation/Foundation.h>

// TGHub: "In-app vibration" (docs/spec/interface.md in the TGHub repository), for the Objective-C screens. The value is
// kept by TGHubInterface (submodules/TGHubInterface), which Objective-C code cannot import.

#ifdef __cplusplus
extern "C" {
#endif

bool TGHubVibrationEnabled(void);

#ifdef __cplusplus
}
#endif
