//
//  DuskAudioRenderer.m
//  Dusk
//

#import "DuskAudioRenderer.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>

#include <stdatomic.h>

#import "Logger.h"

/// How many buffers to cycle.
///
/// Each holds one Opus frame — 5 ms or 10 ms of sound, depending on what the
/// host chose — so sixteen is between 80 and 160 ms of slack. Enough that a
/// burst of network jitter does not leave the queue empty; few enough that
/// the sound does not noticeably trail the picture, which for a desktop is
/// the only thing about audio anyone will notice.
// A macro rather than a `const int`: C does not treat a const as a constant
// expression, so the arrays below would be variable-length arrays, which
// clang accepts only as an extension and warns about.
#define kBufferCount 16

static AudioQueueRef sQueue;
static AudioQueueBufferRef sBuffers[kBufferCount];
/// Which buffers AudioQueue has handed back and are free to fill.
static BOOL sFree[kBufferCount];
static int sNextBuffer;
static int sBufferBytes;
/// Which start this is, so one that was asked for and then stopped while it
/// was still opening does not open a device nobody wants. Bumped by `stop`.
static int sGeneration;
/// Whether a device is open and playing, for the Details panel: "no sound"
/// and "sound that has not started yet" look the same from outside.
///
/// Atomic rather than under the lock: the lock is held across
/// `AudioQueueStart`, and the panel asks from the main thread. A device that
/// is stuck opening is the very case the panel is for, and must not freeze it.
static atomic_bool sStarted;
/// Guards everything above: `playSamples:` runs on moonlight-common-c's
/// audio thread and the completion callback on AudioQueue's own.
static NSLock *sLock;

/// Where opening happens, off the caller's thread.
///
/// Serial and its own, rather than a global concurrent queue: two opens can
/// never overlap, `stop` can wait for one by draining it, and nothing else
/// queued on the system's pool can delay it.
static dispatch_queue_t sOpenQueue;
/// So `stop` can tell whether it is already *on* that queue, where waiting
/// for it would deadlock.
static const void *kOpenQueueKey = &kOpenQueueKey;

static void DuskAudioBufferDone(void *context, AudioQueueRef queue, AudioQueueBufferRef buffer)
{
    [sLock lock];
    for (int i = 0; i < kBufferCount; i++) {
        if (sBuffers[i] == buffer) {
            sFree[i] = YES;
            break;
        }
    }
    [sLock unlock];
}

@implementation DuskAudioRenderer

+ (void)initialize
{
    if (self == [DuskAudioRenderer class]) {
        sLock = [[NSLock alloc] init];
        sOpenQueue = dispatch_queue_create("com.darkharasho.dusk.audio-open",
                                           DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(sOpenQueue, kOpenQueueKey, (void *)kOpenQueueKey, NULL);

        // A session that was interrupted — a call, a timer, Siri — comes
        // back deactivated, and an AudioQueue attached to a dead session
        // plays nothing for the rest of the stream. Nothing used to put it
        // back except the backpressure loop in `ArDecodeAndPlaySample`,
        // and that only fires after ten buffers have piled up, which never
        // happens if the queue is not consuming them.
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(interrupted:)
                                                     name:AVAudioSessionInterruptionNotification
                                                   object:nil];
    }
}

+ (void)interrupted:(NSNotification *)note
{
    NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
    if (type.unsignedIntegerValue != AVAudioSessionInterruptionTypeEnded) {
        // Began. The queue is already stopped by the system; nothing to do
        // but notice, so `started` stops claiming otherwise.
        sStarted = NO;
        return;
    }
    // Ended. Put it back, off this thread — the notification arrives on
    // the session's own and `setActive:` is a cross-process call.
    dispatch_async(sOpenQueue, ^{
        [self resume];
    });
}

/// Whether the start this block belongs to has been called off.
+ (BOOL)stale:(int)generation
{
    [sLock lock];
    BOOL stale = generation != sGeneration;
    [sLock unlock];
    return stale;
}

+ (BOOL)started
{
    return atomic_load(&sStarted);
}

+ (void)startWithSampleRate:(int)sampleRate
                   channels:(int)channels
            samplesPerFrame:(int)samplesPerFrame
{
    [self stop];

    [sLock lock];
    int mine = sGeneration;
    [sLock unlock];

    // Off the connection's thread, for the reason in the header: the input
    // stream is started after this one, and anything slow here is a session
    // with a picture and no input.
    //
    // Checked for staleness between each step, so a `stop` that arrives
    // mid-open is waited on for one call rather than for all of them.
    dispatch_async(sOpenQueue, ^{
        if ([self stale:mine]) {
            return;
        }
        // Mixing rather than ducking: a stream should not silence somebody's
        // music by starting. Both of these cross to another process.
        // Playback, which is also what makes a phone's silent switch not
        // apply: a desktop's sound is the point of the session, not a
        // notification noise. Mixing rather than ducking, so starting a
        // stream does not silence somebody's music.
        NSError *error = nil;
        if (![[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback
                                              withOptions:AVAudioSessionCategoryOptionMixWithOthers
                                                    error:&error]) {
            Log(LOG_E, @"Could not set the audio category: %@", error.localizedDescription);
        }
        if ([self stale:mine]) {
            return;
        }
        if (![[AVAudioSession sharedInstance] setActive:YES error:&error]) {
            // Worth saying out loud. An AudioQueue on a session that was
            // never activated starts without complaining and plays
            // nothing, which is a silence with no symptom.
            Log(LOG_E, @"Could not activate the audio session: %@", error.localizedDescription);
        }
        if ([self stale:mine]) {
            return;
        }
        [self open:mine
            sampleRate:sampleRate
              channels:channels
       samplesPerFrame:samplesPerFrame];
    });
}

+ (void)open:(int)generation
    sampleRate:(int)sampleRate
      channels:(int)channels
samplesPerFrame:(int)samplesPerFrame
{
    AudioStreamBasicDescription format = {0};
    format.mSampleRate = sampleRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    format.mChannelsPerFrame = channels;
    format.mBitsPerChannel = 16;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = channels * (int)sizeof(short);
    format.mBytesPerPacket = format.mBytesPerFrame;

    [sLock lock];
    // Stopped while this was still opening — the session ended, or another
    // one started. Opening now would leave a device nobody closes.
    if (generation != sGeneration) {
        [sLock unlock];
        return;
    }
    OSStatus status = AudioQueueNewOutput(&format, DuskAudioBufferDone, NULL, NULL, NULL, 0, &sQueue);
    if (status != noErr) {
        sQueue = NULL;
        [sLock unlock];
        Log(LOG_E, @"Failed to open the audio device (%d); streaming without sound", (int)status);
        return;
    }

    sBufferBytes = samplesPerFrame * channels * (int)sizeof(short);
    for (int i = 0; i < kBufferCount; i++) {
        status = AudioQueueAllocateBuffer(sQueue, sBufferBytes, &sBuffers[i]);
        if (status != noErr) {
            [sLock unlock];
            [self stop];
            Log(LOG_E, @"Failed to allocate audio buffers; streaming without sound");
            return;
        }
        sFree[i] = YES;
    }
    sNextBuffer = 0;

    // Started before a single buffer is enqueued, which is the order
    // AudioQueue wants and the order that matters: a queue that is fed
    // first and started later plays, but a queue that is never started
    // swallows everything silently. `playSamples:count:` cannot race this
    // — the lock is held across the whole of it.
    status = AudioQueueStart(sQueue, NULL);
    sStarted = (status == noErr);
    [sLock unlock];
    if (status != noErr) {
        [self stop];
        Log(LOG_E, @"Failed to start the audio device (%d); streaming without sound", (int)status);
    }
}

+ (void)resume
{
    // Fails while a call is still going on, and is asked again shortly.
    NSError *error = nil;
    if (![[AVAudioSession sharedInstance] setActive:YES error:&error]) {
        Log(LOG_E, @"Could not take the audio session back: %@", error.localizedDescription);
        return;
    }
    [sLock lock];
    AudioQueueRef queue = sQueue;
    [sLock unlock];
    if (queue == NULL) {
        return;
    }
    OSStatus status = AudioQueueStart(queue, NULL);
    // Recorded, so the Details panel stops saying the sound is playing
    // when it is not — and starts saying so again when it is.
    [sLock lock];
    sStarted = (status == noErr);
    [sLock unlock];
    if (status != noErr) {
        Log(LOG_E, @"Could not restart the audio device: %d", (int)status);
    }
}

+ (void)stop
{
    [sLock lock];
    // Any open still in flight belongs to a session that is over. Bumped
    // *first*, so a block that has not reached its next checkpoint gives up
    // at it rather than opening a device nobody wants.
    sGeneration++;
    sStarted = NO;
    AudioQueueRef queue = sQueue;
    sQueue = NULL;
    for (int i = 0; i < kBufferCount; i++) {
        sBuffers[i] = NULL;
        sFree[i] = NO;
    }
    [sLock unlock];

    if (queue != NULL) {
        // Immediate rather than draining: a session that has ended should
        // not keep playing the last 100 ms of a desktop that is gone.
        AudioQueueStop(queue, true);
        AudioQueueDispose(queue, true);
    }

    // And wait for the opening to notice. Without this, `ArCleanup` can
    // return while a `setActive:` is still in flight and the next session's
    // open races it on the same statics.
    //
    // The wait is bounded by one AVAudioSession call, because of the
    // staleness checks between them — and the lock is *not* held across it,
    // so the block it is waiting for can take the lock freely. Skipped when
    // this is already the open queue, where waiting for itself is a
    // deadlock; nothing on that queue calls `stop`, and the check is here
    // so that stays true by construction rather than by memory.
    if (dispatch_get_specific(kOpenQueueKey) == NULL) {
        dispatch_sync(sOpenQueue, ^{});
    }
}

+ (void)playSamples:(const short *)samples count:(int)count
{
    if (count <= 0) {
        return;
    }
    [sLock lock];
    if (sQueue == NULL) {
        [sLock unlock];
        return;
    }

    // Round-robin from where the last one was taken, so buffers are reused
    // in the order AudioQueue gives them back.
    AudioQueueBufferRef buffer = NULL;
    for (int i = 0; i < kBufferCount; i++) {
        int index = (sNextBuffer + i) % kBufferCount;
        if (sFree[index]) {
            buffer = sBuffers[index];
            sFree[index] = NO;
            sNextBuffer = (index + 1) % kBufferCount;
            break;
        }
    }
    if (buffer == NULL) {
        // Every buffer is still playing. Dropping this frame is right:
        // waiting for one would hold up the decoder, and the alternative to
        // a dropped 5 ms of sound is 5 ms of sound that arrives late and
        // pushes everything after it later still.
        [sLock unlock];
        return;
    }

    int bytes = count * (int)sizeof(short);
    if (bytes > sBufferBytes) {
        bytes = sBufferBytes;
    }
    memcpy(buffer->mAudioData, samples, bytes);
    buffer->mAudioDataByteSize = bytes;
    AudioQueueRef queue = sQueue;
    [sLock unlock];

    if (AudioQueueEnqueueBuffer(queue, buffer, 0, NULL) != noErr) {
        // Never queued, so never handed back: free it here or it is lost.
        DuskAudioBufferDone(NULL, queue, buffer);
    }
}

+ (int)queuedFrames
{
    [sLock lock];
    int queued = 0;
    if (sQueue != NULL) {
        for (int i = 0; i < kBufferCount; i++) {
            if (sBuffers[i] != NULL && !sFree[i]) {
                queued++;
            }
        }
    }
    [sLock unlock];
    return queued;
}

@end
