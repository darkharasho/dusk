//
//  DuskAudioCallbacks.h
//  Dusk
//
//  The streaming client's audio callbacks, so they can be timed.
//

#import <Foundation/Foundation.h>

#include "Limelight.h"

/// `Connection.m` defines these and hands them to `LiStartConnection` as
/// `AUDIO_RENDERER_CALLBACKS`. Nothing in Dusk calls them; the library does,
/// on its own thread, in a fixed order — control, video, **audio**, input.
///
/// Declared here because that order is the whole problem. `ArInit` sits in
/// front of the input stream, so anything slow in it is a session with a
/// picture and no input, and the only way to know how slow it is, is to
/// call it and look at a clock. `AppTests/AudioStartTests.swift` does that.
///
/// Not part of any API: this header exists so a test can reach three
/// symbols that are otherwise only known to the linker.
int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void *context,
           int flags);
void ArCleanup(void);
void ArDecodeAndPlaySample(char *sampleData, int sampleLength);
