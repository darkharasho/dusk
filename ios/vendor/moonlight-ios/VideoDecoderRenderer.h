//
//  VideoDecoderRenderer.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/18/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

// DUSK: upstream relies on Limelight-Prefix.pch for UIKit.
#import <UIKit/UIKit.h>

@import AVFoundation;

#import "ConnectionCallbacks.h"
#import "DuskVideoSurface.h"

#include "Limelight.h"

@interface VideoDecoderRenderer : NSObject

- (id)initWithView:(UIView<DuskVideoSurface>*)view callbacks:(id<ConnectionCallbacks>)callbacks useFramePacing:(BOOL)useFramePacing;

- (void)setupWithVideoFormat:(int)videoFormat width:(int)videoWidth height:(int)videoHeight frameRate:(int)frameRate;
- (void)start;
- (void)stop;
- (void)setHdrMode:(BOOL)enabled;

- (int)submitDecodeBuffer:(unsigned char *)data length:(int)length bufferType:(int)bufferType decodeUnit:(PDECODE_UNIT)du;

// DUSK: which codec the host actually chose, as a VIDEO_FORMAT_* value, or
// 0 before it has said. Dusk offers two and shows the answer in its own
// Details panel; upstream never had to report it.
- (int)duskVideoFormat;

@end
