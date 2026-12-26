//
//  DuskAudioRenderer.h
//  Dusk
//
//  Where the stream's sound comes out.
//

#import <Foundation/Foundation.h>

/// The audio device, as the vendored `Connection.m` wants to see one.
///
/// Upstream opens it with SDL3. That is a 30 MB prebuilt framework to embed
/// for one thing iOS already does, so this is AudioQueue instead — the whole
/// of what was used was "open a 16-bit PCM device, push frames at it, and
/// tell me how many are waiting".
///
/// Class methods rather than an instance, because the C callbacks
/// moonlight-common-c calls (`ArInit`, `ArCleanup`, `ArDecodeAndPlaySample`)
/// have nowhere to keep one. There is one audio device and one session at a
/// time, so a singleton is the honest shape rather than a shortcut.
@interface DuskAudioRenderer : NSObject

/// Open the device. `NO` means no sound; the session carries on without it.
///
/// `samplesPerFrame` is per channel, as Opus counts it.
+ (BOOL)startWithSampleRate:(int)sampleRate
                   channels:(int)channels
            samplesPerFrame:(int)samplesPerFrame;

/// Start playing again after something else took the audio away — a phone
/// call. Does nothing while the device is still taken, so it can be retried.
+ (void)resume;

/// Close it. Safe to call when nothing was ever opened.
+ (void)stop;

/// Queue decoded samples. `count` is the total number of shorts — frames
/// times channels — which is what `opus_multistream_decode` reports.
+ (void)playSamples:(const short *)samples count:(int)count;

/// How many queued buffers have yet to play, so the decoder can hold off
/// rather than run seconds ahead of the picture.
+ (int)queuedFrames;

@end
