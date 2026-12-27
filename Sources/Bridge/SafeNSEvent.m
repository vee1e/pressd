#import "SafeNSEvent.h"

PressdPressureSnapshot PressdExtractPressureEvent(
    CGEventRef _Nullable cgEvent,
    NSString * _Nullable * _Nullable exceptionReasonOut
) {
    PressdPressureSnapshot snap;
    snap.converted = NO;
    snap.isPressureEvent = NO;
    snap.hadException = NO;
    snap.nsEventType = 0;
    snap.stage = 0;
    snap.pressure = 0.0f;
    snap.stageTransition = 0.0;
    snap.phase = 0;

    if (exceptionReasonOut != NULL) {
        *exceptionReasonOut = nil;
    }

    if (cgEvent == NULL || NSApp == nil) {
        return snap;
    }

    @try {
        NSEvent *nsEvent = [NSEvent eventWithCGEvent:cgEvent];
        if (nsEvent == nil) {
            return snap;
        }
        snap.converted = YES;
        snap.nsEventType = (NSInteger)nsEvent.type;

        if (nsEvent.type == NSEventTypePressure) {
            snap.isPressureEvent = YES;
            snap.stage = nsEvent.stage;
            snap.pressure = nsEvent.pressure;
            snap.stageTransition = nsEvent.stageTransition;
            snap.phase = (NSUInteger)nsEvent.phase;
        }
    } @catch (NSException *exception) {
        snap.hadException = YES;
        if (exceptionReasonOut != NULL) {
            NSString *name = exception.name ?: @"NSException";
            NSString *reason = exception.reason ?: @"unknown reason";
            *exceptionReasonOut = [NSString stringWithFormat:@"%@: %@", name, reason];
        }
    }

    return snap;
}
