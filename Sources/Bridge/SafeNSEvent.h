#ifndef PRESSD_SAFE_NSEVENT_H
#define PRESSD_SAFE_NSEVENT_H

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    BOOL converted;
    BOOL isPressureEvent;
    BOOL hadException;
    NSInteger nsEventType;
    NSInteger stage;
    float pressure;
    CGFloat stageTransition;
    NSUInteger phase;
} PressdPressureSnapshot;

/// Safely converts a candidate raw pressure CGEventRef into an NSEvent inside an
/// Objective-C @try/@catch block. Some raw gesture/system CGEvents cause
/// +[NSEvent eventWithCGEvent:] (or stage/pressure accessors on non-pressure NSEvents)
/// to throw NSInternalInconsistencyException, which Swift do/catch cannot catch.
PressdPressureSnapshot PressdExtractPressureEvent(
    CGEventRef _Nullable cgEvent,
    NSString * _Nullable * _Nullable exceptionReasonOut
);

NS_ASSUME_NONNULL_END

#endif /* PRESSD_SAFE_NSEVENT_H */
