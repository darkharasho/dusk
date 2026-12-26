//
//  Dusk-Bridging-Header.h
//  Dusk
//
//  What Dusk's Swift sees of the streaming client.
//

// The streaming protocol itself. `LiSendMouseMoveEvent` and friends are
// called straight from Swift; everything else goes through the two classes
// below.
#import "Limelight.h"

// The vendored renderer and connection — see ios/vendor/NOTICE.md for where
// they came from and what was changed.
#import "Connection.h"
#import "ConnectionCallbacks.h"
#import "StreamConfiguration.h"
#import "VideoDecoderRenderer.h"
#import "KeyboardSupport.h"

// Dusk's own glue.
#import "DuskVideoSurface.h"
#import "DuskAudioRenderer.h"
// The vendored audio callbacks, declared only so `AppTests` can time them.
#import "DuskAudioCallbacks.h"
