//
//  DuskAudioRenderer.m
//  Dusk
//

#import "DuskAudioRenderer.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>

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
/// Guards everything above: `playSamples:` runs on moonlight-common-c's
/// audio thread and the completion callback on AudioQueue's own.
static NSLock *sLock;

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
    }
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
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Mixing rather than ducking: a stream should not silence somebody's
        // music by starting. Both of these cross to another process.
        [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback
                                         withOptions:AVAudioSessionCategoryOptionMixWithOthers
                                               error:nil];
        [[AVAudioSession sharedInstance] setActive:YES error:nil];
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
        Log(LOG_E, @"Failed to open the audio device; streaming without sound");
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

    status = AudioQueueStart(sQueue, NULL);
    [sLock unlock];
    if (status != noErr) {
        [self stop];
        Log(LOG_E, @"Failed to start the audio device; streaming without sound");
    }
}

+ (void)resume
{
    // Fails while a call is still going on, and is asked again shortly.
    if (![[AVAudioSession sharedInstance] setActive:YES error:nil]) {
        return;
    }
    // Only ever called from the audio thread, which `stop` runs after.
    [sLock lock];
    AudioQueueRef queue = sQueue;
    [sLock unlock];
    if (queue != NULL) {
        AudioQueueStart(queue, NULL);
    }
}

+ (void)stop
{
    [sLock lock];
    // Any open still in flight belongs to a session that is over.
    sGeneration++;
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
