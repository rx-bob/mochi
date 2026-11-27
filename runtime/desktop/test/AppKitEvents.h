#import <AppKit/AppKit.h>

static inline void click(NSWindow *window, NSView *target) {
    NSPoint middle = NSMakePoint(NSMidX(target.bounds), NSMidY(target.bounds));
    NSPoint point = [target convertPoint:middle toView:nil];
    NSEvent *(^event)(NSEventType) = ^(NSEventType type) {
        return [NSEvent mouseEventWithType:type location:point modifierFlags:0
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
            context:nil eventNumber:1 clickCount:1 pressure:1];
    };
    [NSApp postEvent:event(NSEventTypeLeftMouseUp) atStart:YES];
    [window sendEvent:event(NSEventTypeLeftMouseDown)];
}

static inline void sendTestKey(NSWindow *window, NSEventType type, NSString *text, NSString *base,
                               unsigned short code, NSEventModifierFlags flags) {
    NSEvent *key = [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:text charactersIgnoringModifiers:base isARepeat:NO keyCode:code];
    [window sendEvent:key];
}

static inline void pressModified(NSWindow *window, NSString *text, NSString *base,
                                 unsigned short code, NSEventModifierFlags flags) {
    sendTestKey(window, NSEventTypeKeyDown, text, base, code, flags);
    if (code == 49) sendTestKey(window, NSEventTypeKeyUp, text, base, code, flags);
}

static inline void press(NSWindow *window, NSString *text, unsigned short code) {
    pressModified(window, text, text, code, 0);
}

static inline void drag(NSWindow *window, NSPoint start, NSPoint end) {
    NSEvent *(^event)(NSEventType, NSPoint) = ^(NSEventType type, NSPoint point) {
        return [NSEvent mouseEventWithType:type location:point modifierFlags:0
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
            context:nil eventNumber:1 clickCount:1 pressure:1];
    };
    [NSApp postEvent:event(NSEventTypeLeftMouseUp, end) atStart:YES];
    [NSApp postEvent:event(NSEventTypeLeftMouseDragged, end) atStart:YES];
    [window sendEvent:event(NSEventTypeLeftMouseDown, start)];
    [NSApp discardEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp beforeEvent:nil];
}
