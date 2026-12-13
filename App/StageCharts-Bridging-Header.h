// Ableton LinkKit (iOS only; fetched by tools/fetch-linkkit.sh, not in the repo).
#include <TargetConditionals.h>
#if TARGET_OS_IOS && __has_include("ABLLink.h")
#import "ABLLink.h"
#import "ABLLinkSettingsViewController.h"
#endif

// NDI® SDK headers (tools/fetch-ndi.sh, not in the repo). NDI® is a registered trademark of Vizrt NDI AB.
#if __has_include("Processing.NDI.Lib.h")
#include "Processing.NDI.Lib.h"
#endif
