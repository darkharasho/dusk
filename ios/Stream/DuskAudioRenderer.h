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

/// Open the device, on a thread of its own, and return at once.
///
/// **Nothing here may block the caller.** moonlight-common-c starts its
/// streams in order — video, then audio, then input — and the audio one is
/// started by calling this synchronously from the connection's own thread.
/// Anything slow here delays the *input* stream, and until that is up every
/// `LiSend…` returns -2 and not one keystroke or pointer move reaches the
/// host. A Windows host logged exactly that shape: twelve seconds of video
/// and no input event at all after its own nudge at session start.
///
/// Two of the calls behind this are known to be slow. `AVAudioSession`'s
/// `setCategory:` and `setActive:` both cross to another process, and the
/// first activation after launch is the slow one; `AudioQueueStart` can
/// wait on the same machinery. So the whole of it happens off this thread
/// and the session simply has no sound for the fraction of a second it
/// takes — ``playSamples:count:`` drops frames until the device is there,
/// which it already did.
///
/// `samplesPerFrame` is per channel, as Opus counts it.
+ (void)startWithSampleRate:(int)sampleRate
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

/// Whether a device is open and playing.
///
/// For the Details panel. From outside, a session with no sound and one
/// whose sound has not started yet look identical — and the second is the
/// shape of the bug this whole arrangement is about.
+ (BOOL)started;

@end
