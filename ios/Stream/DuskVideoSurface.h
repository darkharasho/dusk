//
//  DuskVideoSurface.h
//  Dusk
//
//  What the vendored renderer needs from the view it draws into.
//

#import <UIKit/UIKit.h>

/// The one thing `VideoDecoderRenderer` asks of its view.
///
/// Upstream types that parameter as its own `StreamView`, which carries
/// on-screen game controls, a text field and a touch handler — none of which
/// a desktop client wants. All the renderer actually reads from it is the
/// rectangle the picture should fill, so that is all this promises, and
/// Dusk's view is an ordinary `UIView` in Swift that answers it.
///
/// Why the renderer needs telling at all: it sets the display layer's bounds
/// itself and uses `AVLayerVideoGravityResize`, because
/// `…ResizeAspect` honours the pixel aspect ratio in the stream's SPS and
/// that makes the layer a different shape from the view it sits in.
@protocol DuskVideoSurface <NSObject>

/// The rectangle, in the view's own coordinates, the picture should fill.
- (CGSize)duskVideoAreaSize;

@end
