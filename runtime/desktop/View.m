#import "Native.h"
#import <CoreImage/CoreImage.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>

@class DesktopBox;
@class DesktopButton;
@interface DesktopView (DesktopPaletteDrop)
- (BOOL)trackDropFromButton:(DesktopButton *)button event:(NSEvent *)event;
- (BOOL)dismissModalForEscape;
- (BOOL)routeKeyFromButton:(DesktopButton *)button event:(NSEvent *)event;
- (BOOL)routePasteFromButton:(DesktopButton *)button;
- (BOOL)routeWindowKey:(NSEvent *)event;
- (BOOL)routeWindowWheel:(NSEvent *)event;
- (BOOL)routeWindowMouseMove:(NSEvent *)event;
- (BOOL)allowsTemporaryPan;
- (BOOL)beginTemporaryPan:(NSEvent *)event;
@end

@interface DesktopWindow ()
@property(nonatomic, weak) NSView *hoveredControl;
@end

@implementation DesktopWindow {
    NSEvent *_pendingSpace;
    BOOL _spaceUsed;
}
- (void)resignKeyWindow {
    _pendingSpace = nil;
    _spaceUsed = NO;
    NSView *hovered = self.hoveredControl;
    self.hoveredControl = nil;
    [hovered.superview setNeedsDisplayInRect:hovered.frame];
    [super resignKeyWindow];
}

- (void)sendEvent:(NSEvent *)event {
    DesktopView *view = [self.contentView isKindOfClass:DesktopView.class] ? (DesktopView *)self.contentView : nil;
    if (event.type == NSEventTypeKeyDown && event.keyCode == 49) {
        NSEventModifierFlags modifiers = NSEventModifierFlagCommand | NSEventModifierFlagControl |
            NSEventModifierFlagOption | NSEventModifierFlagShift;
        if (_pendingSpace) return;
        if (!(event.modifierFlags & modifiers) && !event.isARepeat && !self.attachedSheet && [view allowsTemporaryPan]) {
            _pendingSpace = event;
            _spaceUsed = NO;
            return;
        }
    } else if (event.type == NSEventTypeKeyUp && event.keyCode == 49 && _pendingSpace) {
        NSEvent *down = _pendingSpace;
        _pendingSpace = nil;
        if (_spaceUsed) return;
        [super sendEvent:down];
    } else if (event.type == NSEventTypeLeftMouseDown && _pendingSpace) {
        _spaceUsed = YES;
        if (!self.attachedSheet && [view beginTemporaryPan:event]) return;
    }
    if (event.type == NSEventTypeKeyDown && !self.attachedSheet &&
        [view routeWindowKey:event]) return;
    if (event.type == NSEventTypeScrollWheel && !self.attachedSheet &&
        [view routeWindowWheel:event]) return;
    if (event.type == NSEventTypeMouseMoved && !self.attachedSheet && [view routeWindowMouseMove:event]) return;
    [super sendEvent:event];
}
@end

@interface DesktopButton : NSButton
@property(nonatomic, strong) DesktopBox *item;
@property(nonatomic) BOOL checkbox;
@property(nonatomic, strong) NSColor *focusOutline;
@property(nonatomic, strong) NSColor *focusHalo;
@property(nonatomic, strong) NSColor *focusFill;
@property(nonatomic, strong) NSColor *hoverFill;
@property(nonatomic, strong) NSTrackingArea *hoverTrackingArea;
@property(nonatomic) CGFloat focusRadius;
@property(nonatomic) BOOL keyboardOnly;
@property(nonatomic, weak) NSView *tabProxy;
@end

@implementation DesktopButton
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.hoverTrackingArea) [self removeTrackingArea:self.hoverTrackingArea];
    self.hoverTrackingArea = nil;
    if (!self.hoverFill) return;
    self.hoverTrackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:self.hoverTrackingArea];
}
- (void)mouseEntered:(NSEvent *)event {
    if (!self.enabled || !self.hoverFill || ![self.window isKindOfClass:DesktopWindow.class]) return;
    DesktopWindow *window = (DesktopWindow *)self.window;
    NSView *previous = window.hoveredControl;
    window.hoveredControl = self;
    if (previous != self) [previous.superview setNeedsDisplayInRect:previous.frame];
    [self.superview setNeedsDisplayInRect:self.frame];
}
- (void)mouseExited:(NSEvent *)event {
    if (![self.window isKindOfClass:DesktopWindow.class]) return;
    DesktopWindow *window = (DesktopWindow *)self.window;
    if (window.hoveredControl != self) return;
    window.hoveredControl = nil;
    [self.superview setNeedsDisplayInRect:self.frame];
}
- (BOOL)acceptsFirstResponder { return self.enabled; }
- (id)accessibilityValue {
    return self.checkbox ? [NSNumber numberWithBool:self.state == NSControlStateValueOn] : [super accessibilityValue];
}
- (BOOL)canBecomeKeyView { return self.enabled && !self.hidden; }
- (NSView *)hitTest:(NSPoint)point {
    return self.keyboardOnly ? nil : [super hitTest:point];
}
- (BOOL)accessibilityPerformPress {
    if (!self.enabled) return NO;
    if (self.checkbox) {
        [self performClick:nil];
        return YES;
    }
    return [self sendAction:self.action to:self.target];
}
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    if (self.enabled && [(DesktopView *)self.target trackDropFromButton:self event:event]) return;
    [super mouseDown:event];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (self.window.firstResponder == self && flags == NSEventModifierFlagCommand &&
        [event.charactersIgnoringModifiers.lowercaseString isEqual:@"v"] &&
        [(DesktopView *)self.target routePasteFromButton:self]) return YES;
    return [super performKeyEquivalent:event];
}
- (void)paste:(id)sender {
    (void)sender;
    [(DesktopView *)self.target routePasteFromButton:self];
}
- (void)keyDown:(NSEvent *)event {
    if ([(DesktopView *)self.target routeKeyFromButton:self event:event]) return;
    if (event.keyCode == 53 && [(DesktopView *)self.target dismissModalForEscape]) return;
    if ((!self.checkbox && [event.characters isEqual:@"\r"]) || [event.characters isEqual:@" "]) [self performClick:nil];
    else if (event.keyCode == 48) {
        NSView *anchor = self.tabProxy ?: self;
        NSView *next = (event.modifierFlags & NSEventModifierFlagShift) ? anchor.previousKeyView : anchor.nextKeyView;
        [self.window makeFirstResponder:next];
    } else [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    if (self.checkbox) { [super drawRect:dirty]; return; }
    if (self.window.firstResponder != self || self.focusFill) return;
    NSRect frame = NSInsetRect(self.bounds, 2, 2);
    if (!self.focusOutline) {
        [NSColor.keyboardFocusIndicatorColor setStroke];
        [NSBezierPath strokeRect:frame];
        return;
    }
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:frame xRadius:self.focusRadius yRadius:self.focusRadius];
    if (self.focusHalo) {
        [self.focusHalo setStroke];
        path.lineWidth = 4;
        [path stroke];
    }
    [self.focusOutline setStroke];
    path.lineWidth = 2;
    [path stroke];
}
- (BOOL)becomeFirstResponder {
    if (![super becomeFirstResponder]) return NO;
    if (self.enclosingScrollView) [self scrollRectToVisible:self.bounds];
    self.needsDisplay = YES;
    if (self.focusFill) [self.superview setNeedsDisplayInRect:self.frame];
    return YES;
}
- (BOOL)resignFirstResponder {
    self.needsDisplay = YES;
    if (self.focusFill) [self.superview setNeedsDisplayInRect:self.frame];
    return [super resignFirstResponder];
}
@end

@interface DesktopInsetFieldCell : NSTextFieldCell
@end

@implementation DesktopInsetFieldCell
- (NSRect)drawingRectForBounds:(NSRect)bounds {
    NSRect rect = NSInsetRect(bounds, MIN(10, NSWidth(bounds) / 2), MIN(9, NSHeight(bounds) / 2));
    if (self.usesSingleLineMode) {
        CGFloat height = MIN(NSHeight(rect), ceil(self.font.ascender - self.font.descender + self.font.leading) + 2);
        rect.origin.y += floor((NSHeight(rect) - height) / 2);
        rect.size.height = height;
    }
    return rect;
}
- (void)editWithFrame:(NSRect)frame inView:(NSView *)view editor:(NSText *)editor
             delegate:(id)delegate event:(NSEvent *)event {
    [super editWithFrame:[self drawingRectForBounds:frame] inView:view editor:editor delegate:delegate event:event];
}
- (void)selectWithFrame:(NSRect)frame inView:(NSView *)view editor:(NSText *)editor
               delegate:(id)delegate start:(NSInteger)start length:(NSInteger)length {
    [super selectWithFrame:[self drawingRectForBounds:frame] inView:view editor:editor
                  delegate:delegate start:start length:length];
}
@end

@interface DesktopField : NSTextField
@property(nonatomic, strong) DesktopBox *item;
@property(nonatomic, copy) NSString *renderedValue, *committedValue;
@property(nonatomic, strong) NSColor *insetBorder, *fieldFocusOutline;
@property(nonatomic, strong) NSColor *selectionFill;
- (void)applyValue:(NSString *)value;
@end

@implementation DesktopField {
    __weak NSTextView *_styledEditor;
    NSDictionary *_previousSelection;
    NSColor *_previousCaret;
    NSAppearance *_previousEditorAppearance;
}
- (BOOL)wantsDefaultClipping {
    return self.fieldFocusOutline == nil;
}

- (void)invalidateFocusOutline {
    self.needsDisplay = YES;
    if (self.fieldFocusOutline)
        [self.superview setNeedsDisplayInRect:NSInsetRect(self.frame, -4, -4)];
}

- (void)drawRect:(NSRect)dirty {
    if (self.insetBorder) {
        NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5)
                                                               xRadius:1 yRadius:1];
        [self.backgroundColor setFill];
        [outline fill];
        [(self.currentEditor && !self.fieldFocusOutline ? NSColor.keyboardFocusIndicatorColor : self.insetBorder) setStroke];
        [outline stroke];
    }
    if (self.currentEditor && self.fieldFocusOutline) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, -3, -3)
                                                           xRadius:4 yRadius:4];
        ring.lineWidth = 2;
        [self.fieldFocusOutline setStroke];
        [ring stroke];
    }
    [super drawRect:dirty];
}
- (BOOL)becomeFirstResponder {
    if (![super becomeFirstResponder]) return NO;
    NSTextView *editor = (NSTextView *)self.currentEditor;
    if (editor && self.selectionFill && editor != _styledEditor) {
        _styledEditor = editor;
        _previousSelection = editor.selectedTextAttributes;
        _previousCaret = editor.insertionPointColor;
        _previousEditorAppearance = editor.appearance;
        editor.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        NSMutableDictionary *selection = [_previousSelection mutableCopy] ?: [NSMutableDictionary dictionary];
        selection[NSForegroundColorAttributeName] = self.textColor;
        selection[NSBackgroundColorAttributeName] = self.selectionFill;
        editor.selectedTextAttributes = selection;
        editor.insertionPointColor = self.textColor;
    }
    if (self.enclosingScrollView) [self scrollRectToVisible:self.bounds];
    if (self.insetBorder || self.fieldFocusOutline) [self invalidateFocusOutline];
    return YES;
}

- (void)restoreEditorColors {
    if (_styledEditor) {
        _styledEditor.selectedTextAttributes = _previousSelection;
        _styledEditor.insertionPointColor = _previousCaret;
        _styledEditor.appearance = _previousEditorAppearance;
    }
    _styledEditor = nil;
    _previousSelection = nil;
    _previousCaret = nil;
    _previousEditorAppearance = nil;
}

- (void)endEditing:(NSText *)editor {
    [self restoreEditorColors];
    [super endEditing:editor];
    [self invalidateFocusOutline];
}

- (BOOL)abortEditing {
    [self restoreEditorColors];
    return [super abortEditing];
}

- (void)applyValue:(NSString *)value {
    if ([self.renderedValue isEqual:value]) return;
    NSTextView *editor = (NSTextView *)self.currentEditor;
    if (editor.hasMarkedText) return;
    self.renderedValue = value;
    self.committedValue = value;
    if (!editor) {
        if (![self.stringValue isEqual:value]) self.stringValue = value;
        return;
    }
    if ([editor.string isEqual:value]) return;
    NSRange selection = editor.selectedRange;
    editor.string = value;
    selection.location = MIN(selection.location, value.length);
    selection.length = MIN(selection.length, value.length - selection.location);
    editor.selectedRange = selection;
}

- (id)accessibilityValue {
    return self.currentEditor ? self.currentEditor.string : self.stringValue;
}
@end

void DesktopInstallEditMenu(NSMenu *mainMenu) {
    NSMenuItem *item = [mainMenu addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    item.submenu = edit;
    [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    NSMenuItem *redo = [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
}

@class DesktopMount;
@interface DesktopLabel : NSAccessibilityElement
@property(nonatomic, copy) NSDictionary *attributes;
@property(nonatomic, strong) DesktopMount *owner;
@end
@implementation DesktopLabel
@end

@interface DesktopTypography : NSObject
@property(nonatomic, copy) NSArray *fonts;
@property(nonatomic, copy) NSArray<NSCharacterSet *> *coverage;
@property(nonatomic) CGFloat ascent, descent, spacing;
- (id)line:(NSString *)text color:(NSColor *)color;
@end

@implementation DesktopTypography
- (id)line:(NSString *)text color:(NSColor *)color {
    NSMutableAttributedString *run = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
        (__bridge NSString *)kCTFontAttributeName: self.fonts.firstObject,
        (__bridge NSString *)kCTForegroundColorAttributeName: (__bridge id)color.CGColor
    }];
    if (self.spacing != 0)
        [run addAttribute:(__bridge NSString *)kCTKernAttributeName value:@(self.spacing)
                    range:NSMakeRange(0, text.length)];
    if (self.fonts.count > 1) {
        [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
             options:NSStringEnumerationByComposedCharacterSequences
             usingBlock:^(NSString *cluster, NSRange range, NSRange enclosing, BOOL *stop) {
            for (NSUInteger i = 0; i < self.fonts.count; i++) {
                if ([cluster rangeOfCharacterFromSet:self.coverage[i]].location != NSNotFound) continue;
                if (i) [run addAttribute:(__bridge NSString *)kCTFontAttributeName value:self.fonts[i] range:range];
                break;
            }
        }];
    }
    return CFBridgingRelease(CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)run));
}
@end

@class DesktopRow;
@interface DesktopMount : NSObject
@property(nonatomic, strong) DesktopVM *vm;
@property(nonatomic, weak) DesktopMount *parent;
@property(nonatomic, copy) NSString *key;
@property(nonatomic, copy) NSDictionary *connections, *attemptedAttributes;
@property(nonatomic, strong) DesktopRow *parentRow;
@end
@implementation DesktopMount
@end

@interface DesktopRow : NSObject
@property(nonatomic, copy) NSString *identity;
@property(nonatomic, copy) NSArray *slots, *arguments;
@end
@implementation DesktopRow
@end

@interface DesktopList : NSObject
@property(nonatomic, copy) NSString *wire;
@property(nonatomic, copy) NSArray<DesktopRow *> *rows;
@property(nonatomic, copy) NSDictionary<NSString *, NSNumber *> *indices;
@end
@implementation DesktopList
@end

@interface DesktopBox : NSObject
@property(nonatomic) NSRect frame;
@property(nonatomic, strong) DesktopTypography *typography;
@property(nonatomic, strong) NSColor *color, *background;
@property(nonatomic, strong) NSColor *gridColor;
@property(nonatomic, strong) NSImage *image;
@property(nonatomic) CGFloat radius;
@property(nonatomic) CGFloat meter;
@property(nonatomic, strong) NSArray<NSDictionary *> *stack;
@property(nonatomic) CGFloat scale;
@property(nonatomic) NSPoint scaleOffset;
@property(nonatomic, strong) NSNumber *fitTop;
@property(nonatomic) CGFloat fitInset;
@property(nonatomic, strong) DesktopBox *scaleRoot;
@property(nonatomic, weak) DesktopBox *followRoot;
@property(nonatomic) NSPoint followOffset;
@property(nonatomic, strong) NSArray<NSNumber *> *curve;
@property(nonatomic, copy) NSString *key, *label, *formValue;
@property(nonatomic, copy) NSDictionary *attrs, *definition;
@property(nonatomic, strong) DesktopRow *row;
@property(nonatomic, strong) DesktopMount *owner;
@property(nonatomic, strong) DesktopBox *verticalRoot;
@property(nonatomic, strong) NSMutableArray *verticalCommands;
@property(nonatomic) CGFloat scrollHeightLimit;
@property(nonatomic) CGFloat horizontalPadding;
@property(nonatomic, strong) DesktopBox *horizontalRoot;
@property(nonatomic, strong) NSMutableArray *horizontalCommands;
@property(nonatomic) BOOL foreground;
@property(nonatomic) BOOL insideModal;
@property(nonatomic) BOOL insideModalBody;
@property(nonatomic) CGFloat modalMaxHeight;
@property(nonatomic) BOOL paintedTruncatedLabel;
#ifdef MOCHI_DESKTOP_CAPTURE
@property(nonatomic, strong) NSMutableArray<NSString *> *lines;
@property(nonatomic, strong) NSMutableArray<NSArray<NSNumber *> *> *lineFrames;
@property(nonatomic, strong) NSMutableArray<NSArray<NSString *> *> *lineFaces;
#endif
@end
@implementation DesktopBox
@end

@interface DesktopPanState : NSObject
@property(nonatomic) NSPoint offset;
@property(nonatomic) BOOL zoomPending;
@property(nonatomic) NSPoint zoomPoint;
@property(nonatomic) NSPoint zoomWorld;
@property(nonatomic, copy) NSString *reset;
@property(nonatomic, strong) DesktopBox *box;
@property(nonatomic, strong) NSMutableArray<DesktopBox *> *targets;
@end
@implementation DesktopPanState
@end

static DesktopBox *controlBox(id control) {
    if ([control isKindOfClass:DesktopButton.class]) return ((DesktopButton *)control).item;
    if ([control isKindOfClass:DesktopField.class]) return ((DesktopField *)control).item;
    return nil;
}

@interface DesktopView () <NSTextFieldDelegate>
@end

// Clay invokes the host synchronously, on the AppKit thread, during one layout.
static NSMutableArray<DesktopBox *> *frameBoxes;
static NSMutableArray *paintCommands, *foregroundCommands, *modalCommands, *modalBodyCommands;
static DesktopBox *layoutVerticalRoot, *layoutHorizontalRoot;
static BOOL layoutForeground, layoutInsideModal, layoutInsideModalBody;
static CGFloat modalVisibleHeight;
static int modalRoot;
static NSPoint modalOffset;
static NSDictionary *layoutScene, *layoutNode;
static DesktopBox *layoutScaleRoot;
static DesktopBox *layoutFollowRoot;

static void paintDesktopCommands(NSArray *commands, BOOL blinkHidden, NSValue *curvePointer, NSWindow *window);

static NSColor *colorFromRGBAHex(NSString *value) {
    if (value.length != 9 || ![value hasPrefix:@"#"]) return nil;
    NSScanner *scanner = [NSScanner scannerWithString:[value substringFromIndex:1]];
    unsigned int rgba;
    if (![scanner scanHexInt:&rgba] || !scanner.isAtEnd) return nil;
    return [NSColor colorWithSRGBRed:((rgba >> 24) & 255) / 255.0
                              green:((rgba >> 16) & 255) / 255.0
                               blue:((rgba >> 8) & 255) / 255.0
                              alpha:(rgba & 255) / 255.0];
}

static NSImage *modalBackdrop(NSView *view) {
    NSRect bounds = view.bounds;
    NSRect backing = [view convertRectToBacking:bounds];
    if (NSIsEmptyRect(backing) || NSWidth(backing) * NSHeight(backing) > 20000000) return nil;
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:bounds];
    if (!rep) return nil;
    [view cacheDisplayInRect:bounds toBitmapImageRep:rep];
    CGImageRef source = rep.CGImage;
    if (!source) return nil;
    CIImage *image = [[CIImage alloc] initWithCGImage:source];
    CGFloat radius = 4 * rep.pixelsWide / NSWidth(bounds);
    CIImage *blurred = [[image imageByClampingToExtent]
        imageByApplyingFilter:@"CIGaussianBlur" withInputParameters:@{kCIInputRadiusKey:@(radius)}];
    static CIContext *context;
    if (!context) context = [CIContext context];
    CGImageRef pixels = [context createCGImage:blurred fromRect:image.extent];
    if (!pixels) return nil;
    NSImage *backdrop = [[NSImage alloc] initWithCGImage:pixels size:bounds.size];
    CGImageRelease(pixels);
    return backdrop;
}

@interface DesktopHorizontalScrollView : NSScrollView
@property(nonatomic, copy) NSString *revealedIdentifier;
@end

@implementation DesktopHorizontalScrollView
- (void)scrollWheel:(NSEvent *)event {
    NSScrollView *parentScroll = self.superview.enclosingScrollView;
    if (parentScroll && fabs(event.scrollingDeltaY) > fabs(event.scrollingDeltaX)) {
        [parentScroll scrollWheel:event];
        return;
    }
    [super scrollWheel:event];
}
@end

@interface DesktopScrollDocument : NSView
@property(nonatomic, copy) NSArray *commands;
@property(nonatomic) NSPoint layoutOrigin;
@property(nonatomic) BOOL blinkHidden;
@end

@interface DesktopModalLayer : NSView
@property(nonatomic, readonly) NSScrollView *scrollView;
@property(nonatomic, readonly) DesktopScrollDocument *document;
@property(nonatomic, readonly) DesktopScrollDocument *panelDocument;
@property(nonatomic, strong) NSImage *backdrop;
@property(nonatomic, strong) NSColor *tint;
@property(nonatomic, strong) NSShadow *panelShadow;
@property(nonatomic, strong) NSColor *panelFill;
@property(nonatomic, copy) void (^dismiss)(void);
- (void)layoutPanel:(NSRect)panel radius:(CGFloat)radius body:(NSRect)body commands:(NSArray *)commands bodyCommands:(NSArray *)bodyCommands;
@end

@implementation DesktopModalLayer
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _scrollView.drawsBackground = NO;
    _scrollView.contentView.clipsToBounds = YES;
    _scrollView.verticalScrollElasticity = NSScrollElasticityNone;
    _scrollView.scrollerStyle = NSScrollerStyleOverlay;
    _scrollView.wantsLayer = YES;
    _scrollView.layer.masksToBounds = YES;
    _document = [[DesktopScrollDocument alloc] initWithFrame:NSZeroRect];
    _scrollView.documentView = _document;
    _panelDocument = [[DesktopScrollDocument alloc] initWithFrame:NSZeroRect];
    _panelDocument.wantsLayer = YES;
    _panelDocument.layer.masksToBounds = YES;
    [self addSubview:_panelDocument];
    [_panelDocument addSubview:_scrollView];
    return self;
}
static CGFloat modalViewportHeight(CGFloat panel, CGFloat view, CGFloat maximum) {
    CGFloat limit = MAX(1, view - 24);
    if (maximum > 0) limit = MIN(limit, maximum);
    return MIN(panel, limit);
}

- (void)layoutPanel:(NSRect)panel radius:(CGFloat)radius body:(NSRect)body commands:(NSArray *)commands bodyCommands:(NSArray *)bodyCommands {
    NSClipView *clip = self.scrollView.contentView;
    CGFloat offset = NSMinY(clip.bounds);
    BOOL split = bodyCommands != nil;
    self.panelDocument.frame = panel;
    self.panelDocument.layoutOrigin = panel.origin;
    self.panelDocument.layer.cornerRadius = radius;
    self.panelDocument.commands = split ? commands : nil;
    self.panelDocument.needsDisplay = YES;
    NSRect viewport = split ? NSOffsetRect(body, -NSMinX(panel), -NSMinY(panel)) :
        NSMakeRect(0, 0, NSWidth(panel), NSHeight(panel));
    viewport.size.height = MAX(0, MIN(NSHeight(viewport), NSHeight(panel) - NSMinY(viewport)));
    if (!NSEqualRects(self.scrollView.frame, viewport)) self.scrollView.frame = viewport;
    self.scrollView.hasVerticalScroller = NSHeight(body) > NSHeight(viewport);
    if (!NSEqualSizes(self.document.frame.size, body.size)) [self.document setFrameSize:body.size];
    self.document.layoutOrigin = body.origin;
    self.document.commands = split ? bodyCommands : commands;
    self.document.needsDisplay = YES;
    NSPoint position = NSMakePoint(0, MIN(MAX(0, offset), NSHeight(body) - NSHeight(viewport)));
    if (!NSEqualPoints(clip.bounds.origin, position)) [clip scrollToPoint:position];
    [self.scrollView reflectScrolledClipView:clip];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)drawRect:(NSRect)dirty {
    [self.backdrop drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                     fraction:1 respectFlipped:YES hints:nil];
    [(self.tint ?: [NSColor.blackColor colorWithAlphaComponent:0.32]) setFill];
    NSRectFillUsingOperation(self.bounds, NSCompositingOperationSourceOver);
    if (self.panelShadow && self.panelFill) {
        [NSGraphicsContext saveGraphicsState];
        [self.panelShadow set];
        [self.panelFill setFill];
        CGFloat radius = self.panelDocument.layer.cornerRadius;
        [[NSBezierPath bezierPathWithRoundedRect:self.panelDocument.frame xRadius:radius yRadius:radius] fill];
        [NSGraphicsContext restoreGraphicsState];
    }
}
- (void)mouseDown:(NSEvent *)event {
    if (!NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.panelDocument.frame) && self.dismiss)
        self.dismiss();
}
- (void)cancelOperation:(id)sender {
    if (self.dismiss) self.dismiss();
}
- (void)scrollWheel:(NSEvent *)event {}
@end
@implementation DesktopScrollDocument
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, -self.layoutOrigin.x, -self.layoutOrigin.y);
    paintDesktopCommands(self.commands, self.blinkHidden, nil, self.window);
    CGContextRestoreGState(context);
}
@end

@interface DesktopForeground : DesktopScrollDocument
@property(nonatomic, copy) NSArray<NSValue *> *blockedRegions;
@end

@implementation DesktopForeground
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    if (hit != self) return hit;
    NSPoint local = [self convertPoint:point fromView:self.superview];
    for (NSValue *region in self.blockedRegions)
        if (NSPointInRect(local, region.rectValue)) return self;
    return nil;
}
@end

static NSString *utf8(const char *bytes, int length) {
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
}
static NSString *layoutLocation(NSDictionary *scene, NSDictionary *node) {
    NSDictionary *span = node[@"span"];
    return [NSString stringWithFormat:@"%@:%@ (%@)", span[@"file"] ?: scene[@"source"],
            span[@"line"] ?: @1, scene[@"class"]];
}
static void layoutFailure(NSString *reason) {
    DesktopFailure(layoutScene ? [NSString stringWithFormat:@"%@: %@", layoutLocation(layoutScene, layoutNode), reason] : reason);
}
void mochi_clay_fail(const char *message, int length) { layoutFailure(utf8(message, length)); }
float mochi_clay_measure(const char *text, int length, int font) {
    DesktopBox *box = frameBoxes[font];
    id line = [box.typography line:utf8(text, length) color:box.color];
    return CTLineGetTypographicBounds((__bridge CTLineRef)line, NULL, NULL, NULL);
}
static void addPaintCommand(DesktopBox *box, NSDictionary *command) {
    BOOL blink = [box.attrs[@"data-clay-blink"] isEqual:@"true"];
    if (box.scaleRoot || blink) {
        NSMutableDictionary *paint = [command mutableCopy];
        if (box.scaleRoot) paint[@"scaleRoot"] = box.scaleRoot;
        if (blink) paint[@"blink"] = @YES;
        command = paint;
    }
    [(box.insideModalBody ? modalBodyCommands : box.insideModal ? modalCommands : box.horizontalRoot ? box.horizontalRoot.horizontalCommands : box.verticalRoot ? box.verticalRoot.verticalCommands : box.foreground ? foregroundCommands : paintCommands) addObject:command];
}

static NSRect scaledRect(DesktopBox *box, NSRect rect) {
    if (!box.scaleRoot) return rect;
    NSPoint origin = box.scaleRoot.frame.origin;
    CGFloat scale = box.scaleRoot.scale;
    NSPoint offset = box.scaleRoot.scaleOffset;
    return NSMakeRect(origin.x + offset.x + (rect.origin.x - origin.x) * scale,
                      origin.y + offset.y + (rect.origin.y - origin.y) * scale,
                      rect.size.width * scale, rect.size.height * scale);
}

static void positionFollowers(NSArray<DesktopBox *> *boxes) {
    NSMutableDictionary<NSString *, NSNumber *> *targets = [NSMutableDictionary dictionary];
    NSMapTable<DesktopBox *, NSNumber *> *cameras = [NSMapTable weakToStrongObjectsMapTable];
    for (NSUInteger index = 0; index < boxes.count; index++) {
        DesktopBox *box = boxes[index];
        if (box.scale > 0) [cameras setObject:@(index) forKey:box];
        NSString *identifier = box.attrs[@"data-clay-follow-id"];
        if (identifier.length && box.scaleRoot) targets[identifier] = @(index);
    }
    for (NSUInteger index = 0; index < boxes.count; index++) {
        DesktopBox *box = boxes[index];
        NSString *identifier = box.attrs[@"data-clay-follow"];
        NSNumber *targetIndex = identifier.length ? targets[identifier] : nil;
        if (!targetIndex) continue;
        DesktopBox *camera = boxes[targetIndex.unsignedIntegerValue].scaleRoot;
        float target[4], bounds[4], follower[4];
        mochi_clay_bounds(targetIndex.intValue, target);
        mochi_clay_bounds([cameras objectForKey:camera].intValue, bounds);
        mochi_clay_bounds((int)index, follower);
        CGFloat left = bounds[0] + camera.scaleOffset.x + (target[0] - bounds[0] + target[2] / 2) * camera.scale;
        CGFloat top = bounds[1] + camera.scaleOffset.y + (target[1] - bounds[1] + target[3]) * camera.scale + 15;
        CGFloat x = MAX(bounds[0] + 8, MIN(left - follower[2] / 2, bounds[0] + bounds[2] - follower[2] - 8));
        CGFloat y = MAX(bounds[1] + 8, MIN(top, bounds[1] + bounds[3] - follower[3] - 8));
        box.followOffset = NSMakePoint(x - follower[0], y - follower[1]);
    }
}

static void fitDrawingLayers(NSArray<DesktopBox *> *boxes, BOOL overviews) {
    NSMutableDictionary<NSNumber *, NSValue *> *targets = [NSMutableDictionary dictionary];
    NSMapTable<DesktopBox *, NSNumber *> *roots = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableDictionary<NSString *, NSNumber *> *cameras = [NSMutableDictionary dictionary];
    for (NSUInteger index = 0; index < boxes.count; index++) {
        DesktopBox *box = boxes[index];
        NSString *camera = box.attrs[@"data-clay-camera"];
        NSString *overview = box.attrs[@"data-clay-overview"];
        if (overviews && camera.length && box.scale > 0) cameras[camera] = @(index);
        if (box.fitTop && (overview.length > 0) == overviews)
            [roots setObject:@(index) forKey:box];
        if (![box.attrs[@"data-clay-fit-item"] isEqual:@"true"]) continue;
        NSNumber *root = [roots objectForKey:box.scaleRoot];
        if (!root) continue;
        float b[4];
        mochi_clay_bounds((int)index, b);
        NSRect rect = NSMakeRect(b[0], b[1], b[2], b[3]);
        if (targets[root]) rect = NSUnionRect(rect, targets[root].rectValue);
        targets[root] = [NSValue valueWithRect:rect];
    }
    for (DesktopBox *box in roots) {
        NSNumber *index = [roots objectForKey:box];
        float b[4];
        mochi_clay_bounds(index.intValue, b);
        NSRect content = targets[index].rectValue;
        NSString *name = box.attrs[@"data-clay-overview"];
        NSNumber *cameraIndex = name.length ? cameras[name] : nil;
        if (cameraIndex && ![box.attrs[@"data-clay-overview-fixed"] isEqual:@"true"]) {
            DesktopBox *camera = boxes[cameraIndex.unsignedIntegerValue];
            float viewport[4];
            mochi_clay_bounds(cameraIndex.intValue, viewport);
            NSRect visible = NSMakeRect(
                b[0] - camera.scaleOffset.x / camera.scale,
                b[1] - camera.scaleOffset.y / camera.scale,
                viewport[2] / camera.scale, viewport[3] / camera.scale);
            content = targets[index] ? NSUnionRect(content, visible) : visible;
        } else if (!targets[index]) {
            continue;
        }
        CGFloat inset = MIN(box.fitInset, MAX(0, (MIN(b[2], b[3]) - 1) / 2));
        CGFloat top = MIN(box.fitTop.doubleValue, MAX(0, b[3] - 2 * inset - 1));
        CGFloat availableWidth = MAX(1, b[2] - 2 * inset);
        CGFloat availableHeight = MAX(1, b[3] - top - 2 * inset);
        box.scale = MIN(box.scale, MIN(availableWidth / MAX(1, content.size.width),
                                       availableHeight / MAX(1, content.size.height)));
        box.scaleOffset = NSMakePoint(
            (b[2] - content.size.width * box.scale) / 2 - (content.origin.x - b[0]) * box.scale,
            top + (b[3] - top - content.size.height * box.scale) / 2 - (content.origin.y - b[1]) * box.scale);
    }
}

static void paintOverviewFrames(NSArray<DesktopBox *> *boxes) {
    NSMutableDictionary<NSString *, DesktopBox *> *cameras = [NSMutableDictionary dictionary];
    for (DesktopBox *box in boxes) {
        NSString *name = box.attrs[@"data-clay-camera"];
        if (name.length && box.scale > 0) cameras[name] = box;
    }
    for (DesktopBox *box in boxes) {
        NSString *name = box.attrs[@"data-clay-overview"];
        if (!name.length || box.scale <= 0) continue;
        DesktopBox *camera = cameras[name];
        if (!camera) continue;
        CGFloat ratio = box.scale / camera.scale;
        NSRect frame = NSMakeRect(
            NSMinX(box.frame) + box.scaleOffset.x - camera.scaleOffset.x * ratio,
            NSMinY(box.frame) + box.scaleOffset.y - camera.scaleOffset.y * ratio,
            NSWidth(camera.frame) * ratio, NSHeight(camera.frame) * ratio);
        [paintCommands addObject:@{@"overview":[NSValue valueWithRect:frame],
            @"clip":[NSValue valueWithRect:box.frame], @"ink":box.color, @"radius":@(box.radius)}];
    }
}

static NSColor *horizontalViewportOutline(DesktopBox *box) {
    if (![box.attrs[@"data-clay-horizontal-scroll"] isEqual:@"true"] ||
        [box.attrs[@"data-clay-outline-dashed"] isEqual:@"true"]) return nil;
    return colorFromRGBAHex(box.attrs[@"data-clay-outline"]);
}

void mochi_clay_rectangle(int node, float x, float y, float width, float height) {
    DesktopBox *box = frameBoxes[node];
    x += box.followRoot.followOffset.x;
    y += box.followRoot.followOffset.y;
    if (box.insideModal) { x += modalOffset.x; y += modalOffset.y; }
    if (node == modalRoot) height = modalVisibleHeight;
    NSRect rect = NSMakeRect(x, y, width, height);
    box.frame = scaledRect(box, rect);
    if (box.background) addPaintCommand(box,
        @{@"rect":[NSValue valueWithRect:rect], @"fill":box.background, @"radius":@(box.radius)});
    NSColor *focusFill = colorFromRGBAHex(box.attrs[@"data-clay-focus-fill"]);
    if (focusFill && [box.definition[@"type"] isEqual:@"button"]) addPaintCommand(box,
        @{@"rect":[NSValue valueWithRect:rect], @"fill":focusFill, @"radius":@(box.radius), @"focus-key":box.key});
    NSColor *hoverFill = colorFromRGBAHex(box.attrs[@"data-clay-hover-fill"]);
    if (hoverFill && [box.definition[@"type"] isEqual:@"button"]) addPaintCommand(box,
        @{@"rect":[NSValue valueWithRect:rect], @"fill":hoverFill, @"radius":@(box.radius), @"hover-key":box.key});
    NSColor *hatch = colorFromRGBAHex(box.attrs[@"data-clay-hatch"]);
    if (hatch) addPaintCommand(box,
        @{@"hatch":[NSValue valueWithRect:rect], @"ink":hatch, @"radius":@(box.radius)});
    NSColor *outline = colorFromRGBAHex(box.attrs[@"data-clay-outline"]);
    NSColor *hoverOutline = colorFromRGBAHex(box.attrs[@"data-clay-hover-outline"]);
    if (outline && !horizontalViewportOutline(box)) addPaintCommand(box,
        @{@"outline":[NSValue valueWithRect:rect], @"ink":outline, @"radius":@(box.radius),
          @"hover-ink":hoverOutline ?: outline, @"outline-key":hoverOutline ? box.key : @"",
          @"dashed":@([box.attrs[@"data-clay-outline-dashed"] isEqual:@"true"])});
    NSColor *leftBorder = colorFromRGBAHex(box.attrs[@"data-clay-border-left"]);
    if (leftBorder) addPaintCommand(box,
        @{@"left-border":[NSValue valueWithRect:rect], @"ink":leftBorder, @"radius":@(box.radius)});
    NSString *symbol = box.attrs[@"data-clay-symbol"];
    if (symbol.length) {
        NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
        NSImageSymbolConfiguration *configuration = [NSImageSymbolConfiguration configurationWithPaletteColors:@[box.color]];
        image = [image imageWithSymbolConfiguration:configuration];
        CGFloat limit = [box.attrs[@"data-clay-symbol-size"] doubleValue];
        NSRect bounds = rect;
        if (limit > 0) {
            CGFloat width = MIN(NSWidth(rect), limit), height = MIN(NSHeight(rect), limit);
            bounds = NSMakeRect(NSMidX(rect) - width / 2, NSMidY(rect) - height / 2, width, height);
        }
        if (image) addPaintCommand(box, @{@"symbol":image, @"bounds":[NSValue valueWithRect:bounds]});
    }
    if (box.image) {
        BOOL tint = [box.attrs[@"data-clay-image-tint"] isEqual:@"true"];
        CGFloat size = [box.attrs[@"data-clay-image-size"] doubleValue];
        NSRect bounds = rect;
        if (size > 0) {
            CGFloat side = MIN(size, MIN(NSWidth(rect), NSHeight(rect)));
            bounds = NSMakeRect(NSMidX(rect) - side / 2, NSMidY(rect) - side / 2, side, side);
        }
        addPaintCommand(box, @{@"symbol":box.image, @"bounds":[NSValue valueWithRect:bounds],
                               @"tint":tint ? box.color : NSColor.clearColor});
    }
    if (box.meter > 0) {
        NSRect fill = rect;
        fill.size.width *= box.meter / 100;
        addPaintCommand(box, @{@"rect":[NSValue valueWithRect:fill], @"fill":box.color, @"radius":@(box.radius)});
    }
    BOOL vertical = [box.attrs[@"data-clay-stack-axis"] isEqual:@"vertical"];
    CGFloat offset = 0;
    for (NSDictionary *segment in box.stack) {
        CGFloat ratio = MIN(1 - offset, [segment[@"ratio"] doubleValue]);
        if (ratio <= 0) continue;
        NSRect fill = vertical ?
            NSMakeRect(x, y + height * (1 - offset - ratio), width, height * ratio) :
            NSMakeRect(x + width * offset, y, width * ratio, height);
        addPaintCommand(box, @{@"rect":[NSValue valueWithRect:fill], @"fill":segment[@"color"], @"radius":@0});
        offset += ratio;
    }
    if (box.gridColor) addPaintCommand(box, @{@"grid":[NSValue valueWithRect:rect], @"ink":box.gridColor});
    if (box.curve) {
        NSString *opacity = box.attrs[@"data-clay-curve-opacity"];
        CGFloat alpha = opacity ? MAX(0, MIN(1, opacity.doubleValue)) : 1;
        addPaintCommand(box,
            @{@"curve":box.curve, @"origin":[NSValue valueWithPoint:rect.origin],
              @"ink":[box.color colorWithAlphaComponent:alpha],
              @"arrow":@([box.attrs[@"data-clay-curve-arrow"] isEqual:@"true"]),
              @"dashed":@([box.attrs[@"data-clay-curve-dashed"] isEqual:@"true"]),
              @"pointer":@([box.attrs[@"data-clay-curve-pointer"] isEqual:@"true"]),
              @"width":@(box.attrs[@"data-clay-curve-width"] ?
                  MAX(0.1, MIN(32, [box.attrs[@"data-clay-curve-width"] doubleValue])) : 1.7)});
    }
}

static NSArray<NSNumber *> *parseCurve(NSString *source) {
    if (!source) return nil;
    NSScanner *scanner = [NSScanner scannerWithString:source];
    NSMutableArray<NSNumber *> *points = [NSMutableArray arrayWithCapacity:8];
    for (int index = 0; index < 8; index++) {
        double coordinate;
        if (![scanner scanDouble:&coordinate] || !isfinite(coordinate) || fabs(coordinate) > 1000000)
            layoutFailure(@"expected eight finite coordinates in data-clay-curve");
        [points addObject:@(coordinate)];
    }
    if (!scanner.isAtEnd) layoutFailure(@"unexpected data after cubic curve coordinates");
    return points;
}
void mochi_clay_line(const char *text, int length, int font, float x, float y, float height) {
    DesktopBox *box = frameBoxes[font];
    x += box.followRoot.followOffset.x;
    y += box.followRoot.followOffset.y;
    if (box.attrs[@"data-clay-hit-only"] && [box.definition[@"type"] isEqual:@"button"]) return;
    if (box.insideModal) { x += modalOffset.x; y += modalOffset.y; }
    NSString *label = [utf8(text, length) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSString *truncate = box.attrs[@"data-clay-truncate"];
    BOOL truncateStart = [truncate isEqual:@"start"];
    BOOL singleLine = truncateStart || [truncate isEqual:@"end"];
    if (singleLine) {
        if (box.paintedTruncatedLabel) return;
        box.paintedTruncatedLabel = YES;
        label = box.label;
    }
    id line = [box.typography line:label color:box.color];
    if (singleLine) {
        float bounds[4];
        mochi_clay_bounds(font, bounds);
        if (CTLineGetTypographicBounds((__bridge CTLineRef)line, NULL, NULL, NULL) > bounds[2]) {
            id ellipsis = [box.typography line:@"…" color:box.color];
            CTLineRef clipped = CTLineCreateTruncatedLine((__bridge CTLineRef)line, bounds[2],
                truncateStart ? kCTLineTruncationStart : kCTLineTruncationEnd, (__bridge CTLineRef)ellipsis);
            if (!clipped) return;
            line = CFBridgingRelease(clipped);
        }
    }
    if ([box.attrs[@"data-clay-line-overflow"] isEqual:@"ellipsis"]) {
        float bounds[4];
        mochi_clay_bounds(font, bounds);
        CGFloat available = MAX(0, bounds[2] - box.horizontalPadding);
        CTLineRef reference = (__bridge CTLineRef)line;
        if (CTLineGetTypographicBounds(reference, NULL, NULL, NULL) > available) {
            id ellipsis = [box.typography line:@"…" color:box.color];
            CTLineRef clipped = CTLineCreateTruncatedLine(reference, available, kCTLineTruncationEnd,
                (__bridge CTLineRef)ellipsis);
            if (!clipped) return;
            line = CFBridgingRelease(clipped);
        }
    }
    if ([box.attrs[@"data-clay-text-align"] isEqual:@"center"]) {
        float bounds[4];
        mochi_clay_bounds(font, bounds);
        CGFloat lineWidth = CTLineGetTypographicBounds((__bridge CTLineRef)line, NULL, NULL, NULL);
        if (lineWidth <= bounds[2]) {
            x = bounds[0] + (bounds[2] - lineWidth) / 2 + box.followRoot.followOffset.x;
            if (box.insideModal) x += modalOffset.x;
        }
    }
    // Use a logical-pixel baseline for the CSS line box. All glyph runs,
    // including fallback runs, retain the same baseline.
    CGFloat baseline = round(y + (height + box.typography.ascent - box.typography.descent) / 2);
#ifdef MOCHI_DESKTOP_CAPTURE
    [box.lines addObject:label];
    double width = CTLineGetTypographicBounds((__bridge CTLineRef)line, NULL, NULL, NULL);
    NSRect rect = scaledRect(box, NSMakeRect(x, y, width, height));
    CGFloat scaledBaseline = scaledRect(box, NSMakeRect(x, baseline, 0, 0)).origin.y;
    [box.lineFrames addObject:@[@(rect.origin.x), @(rect.origin.y), @(rect.size.width), @(rect.size.height), @(scaledBaseline)]];
    NSMutableArray *faces = [NSMutableArray array];
    for (id glyphRun in (__bridge NSArray *)CTLineGetGlyphRuns((__bridge CTLineRef)line)) {
        NSDictionary *attributes = (__bridge NSDictionary *)CTRunGetAttributes((__bridge CTRunRef)glyphRun);
        id usedFont = attributes[(__bridge NSString *)kCTFontAttributeName];
        NSUInteger index = [box.typography.fonts indexOfObjectIdenticalTo:usedFont];
        [faces addObject:index == NSNotFound ? @"system" : @(index).stringValue];
    }
    [box.lineFaces addObject:faces];
#endif
    addPaintCommand(box, @{@"point":[NSValue valueWithPoint:NSMakePoint(x, baseline)], @"line":line});
}

static NSColor *color(NSNumber *rgb) {
    unsigned int n = rgb.unsignedIntValue;
    return [NSColor colorWithSRGBRed:((n >> 16) & 255)/255.0 green:((n >> 8) & 255)/255.0
                                blue:(n & 255)/255.0 alpha:1];
}

static NSNumber *dynamicRGB(NSString *value) {
    if (!value.length || value.length > 8) return nil;
    unsigned int rgb = 0;
    for (NSUInteger index = 0; index < value.length; index++) {
        unichar digit = [value characterAtIndex:index];
        if (digit < '0' || digit > '9') return nil;
        rgb = rgb * 10 + digit - '0';
    }
    return rgb <= 0xffffff ? @(rgb) : nil;
}

static NSArray<NSDictionary *> *parseStack(NSString *source) {
    if (!source.length) return nil;
    NSMutableArray<NSDictionary *> *segments = [NSMutableArray array];
    double sum = 0;
    for (NSString *item in [source componentsSeparatedByString:@","]) {
        NSArray<NSString *> *parts = [item componentsSeparatedByString:@":"];
        if (parts.count != 2 || parts[1].length != 6 || segments.count >= 8)
            layoutFailure(@"data-clay-stack requires up to eight percentage:color segments");
        double percent;
        unsigned int rgb;
        NSScanner *amount = [NSScanner scannerWithString:parts[0]];
        NSScanner *hex = [NSScanner scannerWithString:parts[1]];
        if (![amount scanDouble:&percent] || !amount.isAtEnd || !isfinite(percent) || percent < 0 ||
            ![hex scanHexInt:&rgb] || !hex.isAtEnd || rgb > 0xffffff)
            layoutFailure(@"invalid data-clay-stack segment");
        sum += percent;
        if (sum > 100.001) layoutFailure(@"data-clay-stack exceeds 100 percent");
        [segments addObject:@{@"ratio":@(percent / 100), @"color":color(@(rgb))}];
    }
    return segments;
}

static NSString *displayValue(id value) {
    if (!value || value == NSNull.null || [value isEqual:@"\uE004"]) return @"";
    if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return [value boolValue] ? @"true" : @"false";
    if ([value isKindOfClass:NSDictionary.class]) {
        NSString *kind = value[@"__mochi_number"];
        if (([kind isEqual:@"f64"] || [kind isEqual:@"i64"]) && [value[@"value"] isKindOfClass:NSString.class])
            return value[@"value"];
    }
    return [value description];
}

@implementation DesktopView {
    NSDictionary<NSString *, NSTimer *> *_refreshTimers;
    NSDictionary<NSString *, NSDictionary *> *_refreshTimerSettings;
    NSTimer *_paintBlinkTimer;
    BOOL _paintBlinkHidden, _pointerCurveActive;
    NSValue *_curvePointer;
    NSArray<DesktopPanState *> *_panCameras;
    NSRect _moveOutline, _moveClip;
    DesktopProgram *_program;
    DesktopMount *_root;
    NSMutableDictionary<NSString *, DesktopMount *> *_children;
    NSMutableArray<NSDictionary *> *_pendingEvents;
    NSMutableArray<NSDictionary *> *_pendingFocus;
    void (^_diagnostics)(NSString *);
    NSDictionary *_graphicsFonts;
    NSMutableDictionary<NSString *, NSImage *> *_images;
    NSMutableDictionary<NSArray *, DesktopTypography *> *_typography;
    NSMutableDictionary<NSString *, NSControl *> *_controls;
    NSDictionary<NSString *, DesktopLabel *> *_labels;
    NSDictionary<NSString *, DesktopList *> *_rowLists;
    NSMutableDictionary<NSString *, DesktopList *> *_frameLists;
    NSArray<NSDictionary *> *_labelTargets;
    NSMapTable<NSView *, NSArray<NSDictionary *> *> *_tooltipRegions;
    NSArray *_commands, *_accessibles;
    NSDictionary<NSString *, NSScrollView *> *_verticalViews;
    NSArray<NSScrollView *> *_verticalOrder;
    NSMutableArray<NSNumber *> *_frameVerticalNodes;
    NSDictionary<NSString *, DesktopHorizontalScrollView *> *_horizontalViews;
    NSArray<NSScrollView *> *_horizontalOrder;
    NSScrollView *_horizontalScrollView;
    NSMutableArray<NSNumber *> *_frameHorizontalNodes;
    DesktopModalLayer *_modalLayer;
    DesktopForeground *_foregroundView;
    NSDictionary<NSString *, DesktopBox *> *_shortcutSources;
    NSString *_modalReturnFocus;
    BOOL _modalFocusPending;
    CGFloat _layoutWidth;
    CGFloat _viewportHeaderHeight;
    NSNumber *_viewportFillHeight, *_scrollFillHeight;
    NSDictionary<NSString *, NSNumber *> *_scrollFitHeights;
    BOOL _hasScrollSpacer;
    BOOL _fillsViewport;
    int _textUsed, _scrollSpacerRoot, _modalNode, _modalBodyNode;
#ifdef MOCHI_DESKTOP_CAPTURE
    NSArray<DesktopBox *> *_observedBoxes;
#endif
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    self.window.acceptsMouseMovedEvents = _pointerCurveActive;
    for (id item in _accessibles) {
        if ([item isKindOfClass:NSControl.class] && [item isEnabled]) { self.window.initialFirstResponder = item; break; }
    }
    [self applyFocusRequests];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSArray *)accessibilityChildren { return _accessibles; }

- (instancetype)initWithResources:(NSURL *)resources {
    return [self initWithProgram:[[DesktopProgram alloc] initWithResources:resources]];
}

- (instancetype)initWithProgram:(DesktopProgram *)program {
    return [self initWithProgram:program attributes:@{} diagnostics:nil];
}

- (instancetype)initWithProgram:(DesktopProgram *)program attributes:(NSDictionary *)attributes
                    diagnostics:(void (^)(NSString *))diagnostics {
    NSDictionary *window = program.scene[@"window"];
    CGFloat width = [window[@"initial_width"] doubleValue] ?: 560;
    CGFloat height = [window[@"initial_height"] doubleValue] ?: 560;
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, width, height)])) return nil;
    _program = program;
    _diagnostics = [diagnostics copy];
    _controls = [NSMutableDictionary dictionary];
    _children = [NSMutableDictionary dictionary];
    _pendingEvents = [NSMutableArray array];
    _pendingFocus = [NSMutableArray array];
    NSMutableDictionary *fonts = [NSMutableDictionary dictionary];
    for (NSString *face in program.scene[@"fonts"]) {
        NSURL *url = [program.resources URLByAppendingPathComponent:program.scene[@"fonts"][face]];
        CGDataProviderRef provider = CGDataProviderCreateWithURL((__bridge CFURLRef)url);
        if (!provider) DesktopFailure([@"Cannot read bundled font " stringByAppendingString:face]);
        CGFontRef font = CGFontCreateWithDataProvider(provider);
        CGDataProviderRelease(provider);
        if (!font) DesktopFailure([@"Cannot open bundled font " stringByAppendingString:face]);
        fonts[face] = CFBridgingRelease(font);
    }
    _graphicsFonts = [fonts copy];
    _images = [NSMutableDictionary dictionary];
    _typography = [NSMutableDictionary dictionary];
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mochi_clay_init(); });
    _root = [DesktopMount new];
    _root.vm = [[DesktopVM alloc] initWithScene:program.scene[@"components"][program.scene[@"root"]]
                                         attributes:attributes storage:program.storage];
    _root.vm.hostView = self;
    [self enqueueEvents:_root];
    @try { [self refresh]; }
    @catch (NSException *e) {
        [self close];
        @throw;
    }
    return self;
}

- (NSDictionary *)attributesForAccessibilityElement:(id)element {
    DesktopBox *box = controlBox(element);
    if (box) return box.attrs;
    if ([element isKindOfClass:DesktopLabel.class]) return ((DesktopLabel *)element).attributes;
    return nil;
}

- (NSArray<NSDictionary *> *)componentAncestorsForAccessibilityElement:(id)element {
    DesktopMount *owner = [element isKindOfClass:DesktopLabel.class] ? ((DesktopLabel *)element).owner : controlBox(element).owner;
    NSMutableArray *ancestors = [NSMutableArray array];
    for (; owner.parent; owner = owner.parent) {
        [ancestors insertObject:@{@"tag":owner.vm.scene[@"tag"], @"attributes":owner.attemptedAttributes} atIndex:0];
    }
    return ancestors;
}

static id partValue(id part, NSArray *slots, DesktopVM *vm) {
    if ([part isKindOfClass:NSString.class]) return part;
    if (part[@"binding"]) return vm.values[part[@"binding"]];
    return slots[[part[@"slot"] unsignedIntegerValue]];
}

- (NSString *)renderParts:(NSArray *)parts slots:(NSArray *)slots vm:(DesktopVM *)vm {
    NSMutableString *result = [NSMutableString string];
    for (id part in parts) [result appendString:displayValue(partValue(part, slots, vm))];
    return result;
}

- (NSDictionary *)attributesForNode:(NSDictionary *)node slots:(NSArray *)slots vm:(DesktopVM *)vm {
    NSMutableDictionary *attributes = [NSMutableDictionary dictionary];
    for (NSString *name in node[@"attrs"]) {
        NSArray *parts = node[@"attrs"][name];
        NSDictionary *operand = nil;
        for (id part in parts) {
            if ([part isKindOfClass:NSString.class]) {
                if (![part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) continue;
            } else if (!operand) {
                operand = part;
                continue;
            }
            operand = nil;
            break;
        }
        if (operand) {
            id value = partValue(operand, slots, vm);
            if (!value || value == NSNull.null || [value isEqual:@"\uE004"]) continue;
        }
        NSString *value = [self renderParts:parts slots:slots vm:vm];
        if ([name isEqual:@"disabled"]) {
            BOOL dynamic = [parts indexOfObjectPassingTest:^BOOL(id part, NSUInteger idx, BOOL *stop) {
                return ![part isKindOfClass:NSString.class];
            }] != NSNotFound;
            NSString *boolean = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
            if (dynamic && (!boolean.length || [boolean isEqual:@"false"])) continue;
        }
        attributes[name] = value;
    }
    return attributes;
}

- (NSDictionary *)styleFor:(NSDictionary *)node slots:(NSArray *)slots parent:(NSDictionary *)parent vm:(DesktopVM *)vm {
    NSMutableDictionary *style = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"face", @"size", @"weight", @"leading", @"spacing", @"ink"]) style[key] = parent[key];
    NSArray *rules = vm.scene[@"styles"];
    if (node[@"style_names"]) {
        NSString *classes = [self renderParts:node[@"style_names"] slots:slots vm:vm];
        NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@" \t\n\r\f"];
        NSDictionary *lookup = vm.scene[@"style_lookup"];
        NSMutableIndexSet *matched = [NSMutableIndexSet indexSet];
        for (NSString *name in [classes componentsSeparatedByCharactersInSet:separators]) {
            for (NSNumber *index in lookup[name]) [matched addIndex:index.unsignedIntegerValue];
        }
        [matched enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
            [self applyStyle:rules[index] to:style];
        }];
    } else {
        for (NSNumber *index in node[@"styles"])
            [self applyStyle:rules[index.unsignedIntegerValue] to:style];
    }
    id spacing = style[@"spacing"];
    if ([spacing isKindOfClass:NSString.class]) {
        CGFloat points = [spacing doubleValue];
        if ([spacing hasSuffix:@"em"]) points *= [(style[@"size"] ?: @16) doubleValue];
        style[@"spacing"] = @(points);
    }
    return style;
}

- (void)applyStyle:(NSDictionary *)rule to:(NSMutableDictionary *)style {
    NSNumber *maxWidth = rule[@"max_width"];
    if (!maxWidth || _layoutWidth <= maxWidth.doubleValue) [style addEntriesFromDictionary:rule];
}

- (DesktopTypography *)typographyFor:(NSDictionary *)style scene:(NSDictionary *)scene {
    NSString *family = style[@"face"] ?: @"sans-serif";
    NSNumber *weight = style[@"weight"] ?: @400;
    NSNumber *size = style[@"size"] ?: @16;
    NSNumber *spacing = style[@"spacing"] ?: @0;
    NSArray *key = @[scene[@"tag"], family, weight, size, spacing];
    DesktopTypography *cached = _typography[key];
    if (cached) return cached;

    DesktopTypography *type = [DesktopTypography new];
    type.spacing = spacing.doubleValue;
    NSDictionary *stack = scene[@"font_stacks"][family][weight.stringValue];
    NSMutableArray *fonts = [NSMutableArray array];
    if (stack) {
        NSMutableArray *coverage = [NSMutableArray array];
        for (NSString *face in stack[@"faces"]) {
            CGFontRef graphics = (__bridge CGFontRef)_graphicsFonts[face];
            if (!graphics) DesktopFailure([@"Missing bundled font " stringByAppendingString:face]);
            CTFontRef font = CTFontCreateWithGraphicsFont(graphics, size.doubleValue, NULL, NULL);
            NSCharacterSet *characters = CFBridgingRelease(CTFontCopyCharacterSet(font));
            [coverage addObject:characters.invertedSet];
            [fonts addObject:CFBridgingRelease(font)];
        }
        type.coverage = coverage;
        type.ascent = [stack[@"ascent"] doubleValue] * size.doubleValue;
        type.descent = [stack[@"descent"] doubleValue] * size.doubleValue;
    } else {
        if (![family isEqual:@"monospace"] && ![family isEqual:@"sans-serif"])
            DesktopFailure([NSString stringWithFormat:@"%@: unresolved font stack %@ weight %@",
                            scene[@"source"], family, weight]);
        const NSFontWeight platformWeights[] = {
            NSFontWeightUltraLight, NSFontWeightThin, NSFontWeightLight,
            NSFontWeightRegular, NSFontWeightMedium, NSFontWeightSemibold,
            NSFontWeightBold, NSFontWeightHeavy, NSFontWeightBlack
        };
        NSInteger weightIndex = MAX(0, MIN(8, weight.integerValue / 100 - 1));
        NSFontWeight platformWeight = platformWeights[weightIndex];
        NSFont *font = nil;
        if ([family isEqual:@"monospace"]) {
            font = [NSFont monospacedSystemFontOfSize:size.doubleValue weight:platformWeight];
        } else {
            NSString *preferredFamily = _program.scene[@"desktop_sans_serif"];
            if (preferredFamily.length) {
                NSFontDescriptor *descriptor = [NSFontDescriptor fontDescriptorWithFontAttributes:@{
                    NSFontFamilyAttribute: preferredFamily,
                    NSFontTraitsAttribute: @{NSFontWeightTrait: @(platformWeight)}
                }];
                NSFont *preferredFont = [NSFont fontWithDescriptor:descriptor size:size.doubleValue];
                if (preferredFont && [preferredFont.familyName caseInsensitiveCompare:preferredFamily] == NSOrderedSame)
                    font = preferredFont;
            }
            if (!font) font = [NSFont systemFontOfSize:size.doubleValue weight:platformWeight];
        }
        type.ascent = font.ascender;
        type.descent = -font.descender;
        [fonts addObject:font];
    }
    type.fonts = fonts;
    _typography[key] = type;
    return type;
}

- (void)reportComponentFailure:(NSString *)reason {
    NSLog(@"Mochi desktop: %@", reason);
    if (_diagnostics) _diagnostics(reason);
}

- (void)enqueueEvents:(DesktopMount *)owner {
    for (NSString *reason in [owner.vm takeHostErrors]) [self reportComponentFailure:reason];
    for (NSDictionary *event in [owner.vm takeEvents])
        [_pendingEvents addObject:@{@"owner":owner, @"event":event}];
    for (NSString *reference in [owner.vm takeFocusRequests])
        [_pendingFocus addObject:@{@"owner":owner, @"ref":reference}];
}

- (DesktopMount *)reconcileChild:(NSDictionary *)node key:(NSString *)key owner:(DesktopMount *)owner
                     attributes:(NSDictionary *)attributes row:(DesktopRow *)row {
    DesktopMount *mount = _children[key];
    if (!mount) {
        mount = [DesktopMount new];
        mount.parent = owner;
        mount.key = key;
        mount.connections = node[@"connections"];
        _children[key] = mount;
    }
    mount.parentRow = row;
    if ([mount.attemptedAttributes isEqual:attributes]) return mount;
    mount.attemptedAttributes = attributes;
    @try {
        if (mount.vm) {
            [mount.vm updateAttributes:attributes];
        } else {
            NSDictionary *scene = _program.scene[@"components"][node[@"tag"]];
            mount.vm = [[DesktopVM alloc] initWithScene:scene attributes:attributes storage:_program.storage];
            mount.vm.hostView = self;
        }
        [self enqueueEvents:mount];
    } @catch (NSException *e) { [self reportComponentFailure:e.reason]; }
    return mount;
}

static NSString *rowIdentityInList(NSString *scope, NSString *controlKey) {
    if (![controlKey hasPrefix:scope]) return nil;
    NSRange tail = NSMakeRange(scope.length, controlKey.length - scope.length);
    NSRange boundary = [controlKey rangeOfString:@"/" options:0 range:tail];
    if (boundary.location == NSNotFound) return nil;
    return [controlKey substringWithRange:NSMakeRange(scope.length, boundary.location - scope.length)];
}

- (void)disposeChildren:(NSArray<NSString *> *)removed {
    // Drop routing before unmounting, with descendants closed first.
    NSArray *keys = [removed sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        if (a.length != b.length) return a.length > b.length ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];
    for (NSString *key in keys) {
        DesktopMount *mount = _children[key];
        [_children removeObjectForKey:key];
        @try { [mount.vm close]; }
        @catch (NSException *e) { [self reportComponentFailure:e.reason]; }
    }
}

- (void)disposeChildrenExcept:(NSSet<NSString *> *)seen {
    NSMutableArray<NSString *> *removed = [NSMutableArray array];
    for (NSString *key in _children) {
        if (![seen containsObject:key]) [removed addObject:key];
    }
    [self disposeChildren:removed];
}

- (void)disposeRemovedRows:(NSString *)listKey next:(DesktopList *)next {
    DesktopList *previous = _rowLists[listKey];
    if (!previous.indices.count || previous == next) return;
    NSString *scope = [listKey stringByAppendingString:@":"];
    NSMutableArray<NSString *> *removed = [NSMutableArray array];
    for (NSString *key in _children) {
        NSString *row = rowIdentityInList(scope, key);
        if (row && previous.indices[row] && !next.indices[row]) [removed addObject:key];
    }
    [self disposeChildren:removed];
}

- (BOOL)dispatchNextChildEvent {
    while (_pendingEvents.count) {
        NSDictionary *pending = _pendingEvents.firstObject;
        [_pendingEvents removeObjectAtIndex:0];
        DesktopMount *owner = pending[@"owner"];
        if (owner != _root && _children[owner.key] != owner) continue;
        NSDictionary *event = pending[@"event"];
        NSString *name = event[@"name"];
        NSDictionary *payload = event[@"payload"];
        @try {
            DesktopValidateChildEvent(owner.vm.scene, event[@"method"], name, payload);
            NSDictionary *connection = owner.connections[name];
            if (!connection) continue;
            DesktopMount *parent = owner.parent;
            NSArray *args = nil;
            if ([connection[@"row_context"] boolValue])
                args = [owner.parentRow.arguments arrayByAddingObject:payload];
            else if ([connection[@"args"] boolValue])
                args = @[payload];
            [parent.vm activate:connection[@"method"] arguments:args payload:payload];
            [self enqueueEvents:parent];
            // The handler may have removed the sender. Reconcile before
            // delivering another event to a possibly stale connection.
            return YES;
        } @catch (NSException *e) { [self reportComponentFailure:e.reason]; }
    }
    return NO;
}

- (DesktopList *)planList:(NSDictionary *)node key:(NSString *)key owner:(DesktopMount *)owner {
    NSString *wire = owner.vm.values[node[@"binding"]];
    DesktopList *previous = _rowLists[key];
    if (previous && [previous.wire isEqual:wire]) return previous;

    DesktopList *list = [DesktopList new];
    list.wire = wire;
    @try {
        NSData *json = [wire dataUsingEncoding:NSUTF8StringEncoding];
        NSError *error = nil;
        NSArray *rows = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:&error] : nil;
        if (![rows isKindOfClass:NSArray.class]) DesktopFailure(error.localizedDescription ?: @"Invalid Ruby row patch");
        NSMutableDictionary<NSString *, NSNumber *> *indices = [NSMutableDictionary dictionary];
        NSMutableArray<DesktopRow *> *planned = [NSMutableArray arrayWithCapacity:rows.count];
        for (NSArray *row in rows) {
            NSUInteger index = planned.count;
            if (![row isKindOfClass:NSArray.class] || row.count < 4 || ![row[1] isKindOfClass:NSArray.class])
                DesktopFailure(@"Invalid keyed row from GVM");
            if (row[3] == NSNull.null)
                DesktopFailure([NSString stringWithFormat:@"keyed list row at index %lu is missing a key", (unsigned long)index]);
            NSData *encoded = [NSJSONSerialization dataWithJSONObject:@[row[3]] options:NSJSONWritingSortedKeys error:&error];
            if (!encoded) DesktopFailure(error.localizedDescription);
            NSString *identity = [[encoded base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
            NSNumber *first = indices[identity];
            if (first)
                DesktopFailure([NSString stringWithFormat:@"duplicate list key \"%@\" at rows %@ and %lu", row[3], first, (unsigned long)index]);
            indices[identity] = @(index);
            DesktopRow *entry = [DesktopRow new];
            entry.identity = identity;
            entry.slots = row[1];
            entry.arguments = @[row[0], @(index)];
            [planned addObject:entry];
        }
        list.rows = planned;
        list.indices = indices;
    } @catch (NSException *e) {
        NSDictionary *span = node[@"span"];
        [self reportComponentFailure:[NSString stringWithFormat:@"%@:%@:%@: %@", span[@"file"], span[@"line"], span[@"column"], e.reason]];
        list.rows = previous.rows;
        list.indices = previous.indices;
    }
    return list;
}

- (void)layoutNodes:(NSArray *)nodes parent:(NSDictionary *)parent stretch:(BOOL)stretch
              scope:(NSString *)scope slots:(NSArray *)slots row:(DesktopRow *)row
              owner:(DesktopMount *)owner seen:(NSMutableSet<NSString *> *)seen insideScroll:(BOOL)insideScroll {
    DesktopVM *vm = owner.vm;
    for (NSDictionary *node in nodes) {
        NSString *type = node[@"type"];
        NSString *key = [scope stringByAppendingFormat:@"/%@", node[@"id"]];
        if ([type isEqual:@"cond"]) {
            NSString *value = vm.values[node[@"binding"]];
            NSInteger index = [value isEqual:@"true"] ? 0 : value.integerValue;
            if (([value isEqual:@"true"] || [value isEqual:@(index).stringValue]) && index >= 0 && index < (NSInteger)[node[@"branches"] count])
                [self layoutNodes:node[@"branches"][index] parent:parent stretch:stretch scope:key slots:slots
                       row:row owner:owner seen:seen insideScroll:insideScroll];
            continue;
        }
        if ([type isEqual:@"each"]) {
            DesktopList *list = [self planList:node key:key owner:owner];
            _frameLists[key] = list;
            [self disposeRemovedRows:key next:list];
            for (DesktopRow *entry in list.rows) {
                [self layoutNodes:node[@"nodes"] parent:parent stretch:stretch
                            scope:[key stringByAppendingFormat:@":%@", entry.identity] slots:entry.slots
                              row:entry owner:owner seen:seen insideScroll:insideScroll];
            }
            continue;
        }
        NSDictionary *attrs = [self attributesForNode:node slots:slots vm:vm];
        NSDictionary *style = [self styleFor:node slots:slots parent:parent vm:vm];
        if ([style[@"hidden"] boolValue]) continue;
        BOOL childNode = [type isEqual:@"child"];
        DesktopMount *child = nil;
        if (childNode) {
            [seen addObject:key];
            child = [self reconcileChild:node key:key owner:owner attributes:attrs row:row];
        }
        NSNumber *ink = dynamicRGB(attrs[@"data-clay-ink"]);
        NSNumber *fill = dynamicRGB(attrs[@"data-clay-fill"]);
        if (ink || fill) {
            NSMutableDictionary *paint = [style mutableCopy];
            if (ink) paint[@"ink"] = ink;
            if (fill) paint[@"fill"] = fill;
            style = paint;
        }
        DesktopBox *box = [DesktopBox new];
        box.key = key;
        box.definition = node;
        box.attrs = attrs;
        box.row = row;
        box.owner = owner;
        box.verticalRoot = layoutVerticalRoot;
        box.horizontalRoot = layoutHorizontalRoot;
#ifdef MOCHI_DESKTOP_CAPTURE
        box.lines = [NSMutableArray array];
        box.lineFrames = [NSMutableArray array];
        box.lineFaces = [NSMutableArray array];
#endif
        box.color = color(style[@"ink"] ?: @0);
        NSString *imageID = attrs[@"data-clay-image"];
        if (imageID.length) {
            box.image = _images[imageID];
            if (!box.image) {
                NSString *file = _program.scene[@"images"][imageID];
                if (!file) layoutFailure([@"Unknown bundled image " stringByAppendingString:imageID]);
                NSImage *image = [[NSImage alloc] initWithContentsOfURL:[_program.resources URLByAppendingPathComponent:file]];
                if (!image) layoutFailure([@"Cannot open bundled image " stringByAppendingString:imageID]);
                _images[imageID] = image;
                box.image = image;
            }
        }
        box.radius = [style[@"border-radius"] doubleValue];
        if (style[@"fill"]) box.background = color(style[@"fill"]);
        int font = (int)frameBoxes.count;
        [frameBoxes addObject:box];
        id padding = style[@"padding"];
        int topPadding, trailingPadding, bottomPadding, leadingPadding;
        if ([padding isKindOfClass:NSArray.class]) {
            topPadding = [padding[0] intValue];
            trailingPadding = [padding[1] intValue];
            bottomPadding = [padding[2] intValue];
            leadingPadding = [padding[3] intValue];
        } else {
            topPadding = trailingPadding = bottomPadding = leadingPadding = [padding intValue];
        }
        BOOL column = [(style[@"vertical"] ?: @(![style[@"flex"] boolValue])) boolValue];
        BOOL absolute = [style[@"absolute"] boolValue];
        BOOL previousForeground = layoutForeground;
        if ([attrs[@"data-clay-foreground"] isEqual:@"true"]) {
            if (![type isEqual:@"box"] || layoutForeground || insideScroll || layoutHorizontalRoot || layoutInsideModal || layoutScaleRoot)
                layoutFailure(@"data-clay-foreground requires an unscaled box outside scrolling and modal content");
            layoutForeground = YES;
        }
        box.foreground = layoutForeground;
        DesktopBox *previousFollowRoot = layoutFollowRoot;
        NSString *follows = attrs[@"data-clay-follow"];
        if (follows.length) {
            if (!absolute || layoutScaleRoot || layoutFollowRoot || insideScroll || layoutHorizontalRoot || layoutInsideModal)
                layoutFailure(@"data-clay-follow requires an unscaled absolute box outside scrolling and modal content");
            layoutFollowRoot = box;
        }
        box.followRoot = layoutFollowRoot;
        NSString *anchor = attrs[@"data-clay-anchor"];
        int anchorPoint = [anchor isEqual:@"bottom-right"] ? 1 : [anchor isEqual:@"bottom-left"] ? 2 :
            [anchor isEqual:@"top-right"] ? 3 : [anchor isEqual:@"left-center"] ? 4 :
            [anchor isEqual:@"top-center"] ? 5 : 0;
        float x = [(attrs[@"data-clay-x"] ?: style[@"left"]) floatValue];
        float y = [(attrs[@"data-clay-y"] ?: style[@"top"]) floatValue];
        if (absolute && (!isfinite(x) || !isfinite(y) || fabsf(x) > 1000000 || fabsf(y) > 1000000))
            layoutFailure(@"positioned coordinates exceed the logical pixel range");
        BOOL center = [style[@"center_children"] boolValue];
        id widthStyle = style[@"width"];
        BOOL proportionalWidth = [widthStyle isKindOfClass:NSString.class] && [widthStyle hasSuffix:@"%"];
        float width = proportionalWidth ? -1 : [(widthStyle ?: @-1) floatValue];
        float widthFraction = proportionalWidth ? [widthStyle floatValue] / 100 : -1;
        NSString *fixedWidth = attrs[@"data-clay-width"];
        if (fixedWidth) {
            double requested;
            NSScanner *scanner = [NSScanner scannerWithString:fixedWidth];
            if (![scanner scanDouble:&requested] || !scanner.isAtEnd || !isfinite(requested) || requested < 0 || requested > 1000000)
                layoutFailure(@"data-clay-width requires a nonnegative width in the logical pixel range");
            width = requested;
        }
        if ([attrs[@"data-clay-layout-width"] isEqual:@"true"]) width = _layoutWidth;
        NSString *reserveWidth = attrs[@"data-clay-width-reserve"];
        if (reserveWidth) {
            double reserve;
            NSScanner *scanner = [NSScanner scannerWithString:reserveWidth];
            if (width < 0 || ![scanner scanDouble:&reserve] || !scanner.isAtEnd ||
                !isfinite(reserve) || reserve < 0)
                layoutFailure(@"data-clay-width-reserve requires a fixed width and a nonnegative inset");
            width = MIN(width, MAX(1, _layoutWidth - reserve));
        }
        float height = [(style[@"height"] ?: @-1) floatValue];
        float maxWidth = [style[@"max-width"] floatValue];
        float maxHeight = [style[@"max-height"] floatValue];
        BOOL scroll = [style[@"scroll"] boolValue];
        BOOL growHeight = [attrs[@"data-clay-grow-height"] isEqual:@"true"];
        BOOL horizontal = [attrs[@"data-clay-horizontal-scroll"] isEqual:@"true"];
        layoutScene = vm.scene;
        layoutNode = node;
        BOOL previousModal = layoutInsideModal, previousModalBody = layoutInsideModalBody;
        NSString *modal = attrs[@"data-clay-modal"];
        if (modal && ![modal isEqual:@"false"]) {
            if (_modalNode || insideScroll || layoutHorizontalRoot || layoutForeground || layoutScaleRoot || !absolute || ![type isEqual:@"box"])
                layoutFailure(@"data-clay-modal requires one unscaled, positioned div outside scrolling content");
            _modalNode = font;
            NSString *limit = attrs[@"data-clay-modal-max-height"];
            if (limit.length) {
                double value;
                NSScanner *scanner = [NSScanner scannerWithString:limit];
                if (![scanner scanDouble:&value] || !scanner.isAtEnd || !isfinite(value) || value <= 0)
                    layoutFailure(@"data-clay-modal-max-height requires a positive height");
                box.modalMaxHeight = value;
            }
            layoutInsideModal = YES;
            double inset = 18;
            NSString *insetText = attrs[@"data-clay-modal-inset"];
            if (insetText) {
                NSScanner *scanner = [NSScanner scannerWithString:insetText];
                if (![scanner scanDouble:&inset] || !scanner.isAtEnd || !isfinite(inset) || inset < 0)
                    layoutFailure(@"data-clay-modal-inset requires a nonnegative horizontal inset");
            }
            CGFloat available = MAX(1, NSWidth(self.bounds) - 2 * inset);
            maxWidth = maxWidth > 0 ? MIN(maxWidth, available) : available;
            width = width >= 0 ? MIN(width, maxWidth) : maxWidth;
        }
        if (attrs[@"data-clay-modal-body"]) {
            if (!previousModal || _modalBodyNode || absolute || ![type isEqual:@"box"])
                layoutFailure(@"data-clay-modal-body requires one in-flow div inside a modal");
            _modalBodyNode = font;
            layoutInsideModalBody = YES;
        }
        box.insideModal = layoutInsideModal;
        box.insideModalBody = layoutInsideModalBody;
        if (layoutInsideModal && (scroll || attrs[@"data-clay-scale"]))
            layoutFailure(@"modal content supports unscaled, non-scrolling layout");
        box.stack = parseStack(attrs[@"data-clay-stack"]);
        NSString *meter = attrs[@"data-clay-meter"];
        if (meter) {
            double percent;
            NSScanner *scanner = [NSScanner scannerWithString:meter];
            if (![scanner scanDouble:&percent] || !scanner.isAtEnd || !isfinite(percent) || percent < 0 || percent > 100)
                layoutFailure(@"data-clay-meter requires a percentage from 0 to 100");
            box.meter = percent;
        }
        if ([attrs[@"data-clay-viewport-header"] isEqual:@"true"]) {
            if (![type isEqual:@"box"] || height <= 0 || !isfinite(height) || absolute ||
            insideScroll || layoutHorizontalRoot || layoutInsideModal)
                layoutFailure(@"data-clay-viewport-header requires an in-flow box with a fixed positive height");
            if (_viewportHeaderHeight > 0)
                layoutFailure(@"data-clay-viewport-header can appear only once");
            _viewportHeaderHeight = height;
        }
        NSString *contentHeight = attrs[@"data-clay-viewport-content-height"];
        NSString *viewportHeight = attrs[@"data-clay-viewport-height"] ?: contentHeight;
        if (contentHeight && attrs[@"data-clay-viewport-height"])
            layoutFailure(@"use either data-clay-viewport-height or data-clay-viewport-content-height");
        if (viewportHeight) {
            double inset;
            NSScanner *scanner = [NSScanner scannerWithString:viewportHeight];
            if (![scanner scanDouble:&inset] || !scanner.isAtEnd || !isfinite(inset) || inset < 0)
                layoutFailure(contentHeight ? @"data-clay-viewport-content-height requires a nonnegative inset" :
                    @"data-clay-viewport-height requires a nonnegative inset");
            height = MAX(0, NSHeight(self.bounds) - inset - (contentHeight ? _viewportHeaderHeight : 0));
        }
        NSString *fixedHeight = attrs[@"data-clay-height"];
        NSString *reserveHeight = attrs[@"data-clay-height-reserve"];
        BOOL fitScrollHeight = [attrs[@"data-clay-scroll-fit-height"] isEqual:@"true"];
        CGFloat heightLimit = maxHeight > 0 ? maxHeight : CGFLOAT_MAX;
        if (reserveHeight) {
            double reserve;
            NSScanner *inset = [NSScanner scannerWithString:reserveHeight];
            if (![inset scanDouble:&reserve] || !inset.isAtEnd || !isfinite(reserve) || reserve < 0)
                layoutFailure(@"data-clay-height-reserve requires a nonnegative inset");
            heightLimit = MIN(heightLimit, MAX(0, NSHeight(self.bounds) - _viewportHeaderHeight - reserve));
        }
        if (fixedHeight) {
            double requested;
            NSScanner *size = [NSScanner scannerWithString:fixedHeight];
            if (viewportHeight || ![size scanDouble:&requested] || !size.isAtEnd || !isfinite(requested) || requested < 0)
                layoutFailure(@"data-clay-height requires a nonnegative height and no viewport height");
            height = MIN(requested, heightLimit);
        }
        if (fitScrollHeight) {
            if (!scroll || viewportHeight || fixedHeight || growHeight || heightLimit == CGFLOAT_MAX)
                layoutFailure(@"data-clay-scroll-fit-height requires a capped scroll view without a fixed or growing height");
            NSNumber *measuredHeight = _scrollFitHeights[box.key];
            if (measuredHeight) height = measuredHeight.floatValue;
            else if (heightLimit <= 0) height = 0;
            else maxHeight = heightLimit;
            box.scrollHeightLimit = heightLimit;
        }
        if (attrs[@"data-clay-scroll-spacer"]) {
            if (_hasScrollSpacer || !insideScroll || absolute || viewportHeight || fixedHeight || scroll || ![type isEqual:@"box"])
                layoutFailure(@"data-clay-scroll-spacer requires one in-flow div in a vertical scroll view");
            _hasScrollSpacer = YES;
            _scrollSpacerRoot = (int)[frameBoxes indexOfObjectIdenticalTo:layoutVerticalRoot];
            height = _scrollFillHeight.floatValue;
        }
        if (attrs[@"data-clay-fill-viewport"]) {
            if (!scroll || viewportHeight)
                layoutFailure(@"data-clay-fill-viewport requires a scroll box without an explicit viewport inset");
            _fillsViewport = YES;
            height = _viewportFillHeight ? _viewportFillHeight.floatValue : 0;
        }
        DesktopBox *previousScaleRoot = layoutScaleRoot;
        box.scaleRoot = previousScaleRoot;
        NSString *scaleText = attrs[@"data-clay-scale"];
        if (scaleText) {
            double scale;
            NSScanner *scanner = [NSScanner scannerWithString:scaleText];
            if (previousScaleRoot || ![type isEqual:@"box"] || insideScroll || layoutHorizontalRoot ||
                ![scanner scanDouble:&scale] || !scanner.isAtEnd || !isfinite(scale) || scale < 0.1 || scale > 4)
                layoutFailure(@"data-clay-scale requires an unscaled box and a factor from 0.1 to 4");
            box.scale = scale;
            layoutScaleRoot = box;
            NSString *fitTop = attrs[@"data-clay-fit"];
            if (fitTop.length) {
                double top;
                NSScanner *scanner = [NSScanner scannerWithString:fitTop];
                if (![scanner scanDouble:&top] || !scanner.isAtEnd || !isfinite(top) || top < 0)
                    layoutFailure(@"data-clay-fit requires a nonnegative top inset");
                box.fitTop = @(top);
                NSString *insetText = attrs[@"data-clay-fit-inset"] ?: @"20";
                NSScanner *insetScanner = [NSScanner scannerWithString:insetText];
                double inset;
                if (![insetScanner scanDouble:&inset] || !insetScanner.isAtEnd || !isfinite(inset) || inset < 0)
                    layoutFailure(@"data-clay-fit-inset requires a nonnegative inset");
                box.fitInset = inset;
            }
        }
        if (layoutScaleRoot && (scroll || node[@"edit"]))
            layoutFailure(@"scaled boxes support drawing, static text, and buttons");
        NSString *grid = attrs[@"data-clay-grid"];
        if (grid) {
            unsigned int rgb;
            NSScanner *scanner = [NSScanner scannerWithString:grid];
            if (grid.length != 6 || ![scanner scanHexInt:&rgb] || !scanner.isAtEnd || rgb > 0xffffff)
                layoutFailure(@"expected a six-digit color in data-clay-grid");
            box.gridColor = color(@(rgb));
        }
        box.curve = parseCurve(attrs[@"data-clay-curve"]);
        DesktopBox *previousVertical = layoutVerticalRoot;
        if (scroll) {
            if (insideScroll || layoutHorizontalRoot || layoutForeground || horizontal || !column ||
                ![type isEqual:@"box"] || (height < 0 && maxHeight <= 0 && !growHeight))
                layoutFailure(@"vertical scrolling requires a non-nested column div with a bounded height");
            [_frameVerticalNodes addObject:@(font)];
            box.verticalCommands = [NSMutableArray array];
            layoutVerticalRoot = box;
        }
        DesktopBox *previousHorizontal = layoutHorizontalRoot;
        if (horizontal) {
            if (layoutHorizontalRoot || layoutInsideModal || layoutForeground || layoutScaleRoot ||
                column || ![type isEqual:@"box"] || (width < 0 && widthFraction < 0 && ![style[@"grow"] boolValue] && maxWidth <= 0))
                layoutFailure(@"horizontal scrolling requires a non-nested row div with a bounded width");
            [_frameHorizontalNodes addObject:@(font)];
            box.horizontalCommands = [NSMutableArray array];
            layoutHorizontalRoot = box;
        }
        NSDictionary *edit = node[@"edit"];
        if (edit) {
            box.formValue = [self renderParts:edit[@"value"] slots:slots vm:vm];
            BOOL checkbox = [edit[@"property"] isEqual:@"checked"];
            if (width < 0 && widthFraction < 0 && (checkbox || (!stretch && ![style[@"grow"] boolValue]))) width = checkbox ? 18 : 180;
            if (height < 0) height = checkbox ? 18 : 30;
            if (!checkbox) box.typography = [self typographyFor:style scene:vm.scene];
        }
        NSString *leading = attrs[@"data-clay-padding-left"];
        if (leading) {
            int value;
            NSScanner *scanner = [NSScanner scannerWithString:leading];
            if (![scanner scanInt:&value] || !scanner.isAtEnd || value < 0 || value > UINT16_MAX)
                layoutFailure(@"data-clay-padding-left requires a nonnegative integer");
            leadingPadding = value;
        }
        box.horizontalPadding = leadingPadding + trailingPadding;
        if (width >= 0) width = MAX(width, box.horizontalPadding);
        if (height >= 0) height = MAX(height, topPadding + bottomPadding);
        if (maxHeight > 0) maxHeight = MAX(maxHeight, topPadding + bottomPadding);
        mochi_clay_open_box(font, column, stretch || [style[@"grow"] boolValue], width, widthFraction, maxWidth, height, maxHeight, growHeight, horizontal ? 2 : scroll,
                            leadingPadding, trailingPadding, topPadding, bottomPadding, [style[@"gap"] intValue], center, absolute, anchorPoint, x, y);
        if (childNode) {
            [self layoutNodes:child.vm.scene[@"nodes"] parent:@{} stretch:column && !center
                        scope:key slots:@[] row:row owner:child seen:seen insideScroll:insideScroll];
        } else if ([type isEqual:@"box"]) {
            [self layoutNodes:node[@"nodes"] parent:style stretch:column && !center scope:key slots:slots
                     row:row owner:owner seen:seen insideScroll:insideScroll || scroll];
        } else if (!edit) {
            box.typography = [self typographyFor:style scene:vm.scene];
            NSMutableString *label = [NSMutableString string];
            for (NSDictionary *child in node[@"nodes"])
                [label appendString:[self renderParts:child[@"parts"] slots:slots vm:vm]];
            NSArray *words = [label componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\n\r\f"]];
            box.label = [[words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
            NSData *text = [box.label dataUsingEncoding:NSUTF8StringEncoding];
            int textCapacity = mochi_clay_string_capacity();
            if (text.length > textCapacity - _textUsed)
                layoutFailure([NSString stringWithFormat:@"Clay layout UTF-8 text limit exceeded (%d bytes per frame)", textCapacity]);
            if (text.length) {
                memcpy(mochi_clay_string_buffer() + _textUsed, text.bytes, text.length);
                mochi_clay_text_leaf(_textUsed, (int)text.length, font, [(style[@"leading"] ?: @20) intValue],
                                     [attrs[@"data-clay-wrap-hyphens"] isEqual:@"true"]);
                _textUsed += (int)text.length;
            }
        }
        mochi_clay_close_box();
        layoutScaleRoot = previousScaleRoot;
        layoutFollowRoot = previousFollowRoot;
        layoutInsideModal = previousModal;
        layoutHorizontalRoot = previousHorizontal;
        layoutVerticalRoot = previousVertical;
        layoutForeground = previousForeground;
        layoutInsideModalBody = previousModalBody;
    }
}

- (void)storageUpdated:(DesktopVM *)vm {
    DesktopMount *owner = _root.vm == vm ? _root : nil;
    if (!owner) {
        for (DesktopMount *child in _children.allValues) {
            if (child.vm == vm) { owner = child; break; }
        }
    }
    if (!owner) return;
    [self enqueueEvents:owner];
    [self refresh];
}

- (void)refresh {
    if (!_root || self.failureReason || self.bounds.size.width <= 0) return;
    // A cascade may mount new event sources. Bound synchronous work even
    // when an application's mounted handler keeps recreating its emitter.
    for (NSUInteger draws = 0; ; draws++) {
        [self renderFrame];
        if (!_pendingEvents.count) break;
        if (draws == 511) {
            [_pendingEvents removeAllObjects];
            [self reportComponentFailure:@"Desktop child event cascade exceeded 512 renders"];
            break;
        }
        if (![self dispatchNextChildEvent]) break;
    }
    [self applyFocusRequests];
    // Storage callbacks can add/remove components or redraw a different
    // window. Drain only after Clay releases its global frame scratch.
    [_program.storage drain];
}

- (void)applyFocusRequests {
    if (!self.window) return;
    NSArray *requests = [_pendingFocus copy];
    [_pendingFocus removeAllObjects];
    for (NSDictionary *request in requests) {
        DesktopMount *owner = request[@"owner"];
        if (owner != _root && _children[owner.key] != owner) continue;
        NSString *reference = request[@"ref"];
        NSControl *target = nil, *fallback = nil;
        for (NSControl *control in _controls.allValues) {
            DesktopBox *box = controlBox(control);
            if (box.owner != owner) continue;
            if ([box.attrs[@"data-mochi-ref"] isEqual:reference]) {
                target = control;
                break;
            }
            NSString *fallbackRefs = box.attrs[@"data-clay-focus-fallback"];
            if ([[fallbackRefs componentsSeparatedByString:@" "] containsObject:reference])
                fallback = control;
        }
        if (!target) target = fallback;
        if (!target.enabled || ![self.window makeFirstResponder:target])
            [self reportComponentFailure:[NSString stringWithFormat:@"%@: cannot focus ref '%@'", owner.vm.scene[@"tag"], reference]];
    }
}

- (void)announce:(NSString *)text priority:(NSAccessibilityPriorityLevel)priority {
    NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey:text, NSAccessibilityPriorityKey:@(priority)});
}

- (void)preparePanCameras:(NSArray<DesktopBox *> *)boxes {
    NSMutableDictionary<NSString *, DesktopPanState *> *previous = [NSMutableDictionary dictionary];
    for (DesktopPanState *camera in _panCameras) previous[camera.box.key] = camera;
    NSMutableArray<DesktopPanState *> *cameras = [NSMutableArray array];
    for (DesktopBox *box in boxes) {
        NSString *mode = box.attrs[@"data-clay-pan"];
        if (box.scale <= 0 || ![@[@"background", @"hand"] containsObject:mode ?: @""]) continue;
        NSString *reset = box.attrs[@"data-clay-pan-reset"] ?: @"";
        DesktopPanState *camera = previous[box.key];
        if (!camera || ![camera.reset isEqual:reset]) {
            camera = [DesktopPanState new];
            camera.reset = reset;
        }
        camera.box = box;
        camera.targets = [NSMutableArray array];
        if (camera.zoomPending) {
            camera.offset = NSMakePoint(
                camera.zoomPoint.x - camera.zoomWorld.x * box.scale - box.scaleOffset.x,
                camera.zoomPoint.y - camera.zoomWorld.y * box.scale - box.scaleOffset.y);
            camera.zoomPending = NO;
        }
        box.scaleOffset = NSMakePoint(box.scaleOffset.x + camera.offset.x, box.scaleOffset.y + camera.offset.y);
        [cameras addObject:camera];
    }
    _panCameras = [cameras copy];
}

- (void)updateCameraTargets:(NSArray<DesktopBox *> *)boxes {
    for (DesktopBox *box in boxes) {
        if (![box.attrs[@"data-clay-pan-block"] isEqual:@"true"]) continue;
        for (DesktopPanState *camera in _panCameras) {
            if (camera.box == box.scaleRoot) [camera.targets addObject:box];
        }
    }
}

- (void)syncRefreshTimers:(NSArray<DesktopBox *> *)boxes {
    NSMutableDictionary<NSString *, NSDictionary *> *scheduled = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSDictionary *> *activeSettings = [NSMutableDictionary dictionary];
    for (DesktopBox *box in boxes) {
        NSString *method = box.attrs[@"data-clay-refresh"];
        if (!method.length) continue;
        NSInteger milliseconds;
        NSScanner *scanner = [NSScanner scannerWithString:box.attrs[@"data-clay-refresh-ms"] ?: @""];
        if (![scanner scanInteger:&milliseconds] || !scanner.isAtEnd ||
            milliseconds < 1000 || milliseconds > 3600000 || scheduled.count >= 8)
            DesktopFailure(@"desktop refresh intervals must be 1000–3600000 ms, with up to eight timers");
        scheduled[box.key] = @{@"box":box, @"settings":@{@"method":method, @"interval":@(milliseconds),
            @"owner":[NSValue valueWithNonretainedObject:box.owner]}};
    }
    NSMutableDictionary<NSString *, NSTimer *> *active = [NSMutableDictionary dictionary];
    for (NSString *key in scheduled) {
        DesktopBox *box = scheduled[key][@"box"];
        NSDictionary *settings = scheduled[key][@"settings"];
        NSString *method = settings[@"method"];
        NSTimer *timer = _refreshTimers[key];
        activeSettings[key] = settings;
        if (timer.valid && [_refreshTimerSettings[key] isEqual:settings]) {
            active[key] = timer;
            continue;
        }
        [timer invalidate];
        __weak DesktopView *weakSelf = self;
        __weak DesktopMount *weakOwner = box.owner;
        timer = [NSTimer timerWithTimeInterval:[settings[@"interval"] doubleValue] / 1000.0 repeats:YES block:^(NSTimer *tick) {
            DesktopView *view = weakSelf;
            DesktopMount *owner = weakOwner;
            if (!view || !owner || view->_refreshTimers[key] != tick || view.failureReason) {
                [tick invalidate];
                return;
            }
            @try {
                [owner.vm activate:method arguments:@[] payload:@{}];
                [view enqueueEvents:owner];
                [view refresh];
            } @catch (NSException *error) {
                [tick invalidate];
                [view reportComponentFailure:error.reason];
            }
        }];
        [timer setTolerance:0.1];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSDefaultRunLoopMode];
        active[key] = timer;
    }
    for (NSString *key in _refreshTimers) {
        if (!active[key]) [_refreshTimers[key] invalidate];
    }
    _refreshTimers = [active copy];
    _refreshTimerSettings = [activeSettings copy];
}

- (CGFloat)measureFrame:(NSMutableSet<NSString *> *)seen {
    frameBoxes = [NSMutableArray arrayWithObject:[DesktopBox new]];
    _frameLists = [NSMutableDictionary dictionary];
    CGFloat width = self.bounds.size.width;
    mochi_clay_begin(width);
    NSDictionary *window = _program.scene[@"window"];
    int inset = [window[@"inset"] intValue];
    CGFloat available = MAX(0, width - 2 * inset);
    NSNumber *cap = window[@"max_width"];
    CGFloat content = [cap isKindOfClass:NSNumber.class] ? MIN(available, cap.doubleValue) : available;
    _layoutWidth = content;
    _viewportHeaderHeight = 0;
    mochi_clay_open_box(0, 1, 1, content + 2 * inset, -1, 0, -1, 0, 0, 0, inset, inset, inset, inset, 0, 0, 0, 0, 0, 0);
    _textUsed = 0;
    _scrollSpacerRoot = 0;
    layoutVerticalRoot = nil;
    _frameVerticalNodes = [NSMutableArray array];
    _frameHorizontalNodes = [NSMutableArray array];
    layoutHorizontalRoot = nil;
    layoutForeground = NO;
    _modalNode = 0;
    _modalBodyNode = 0;
    layoutInsideModal = NO;
    layoutInsideModalBody = NO;
    _fillsViewport = NO;
    _hasScrollSpacer = NO;
    [self layoutNodes:_root.vm.scene[@"nodes"] parent:@{} stretch:YES scope:@"" slots:@[]
             row:nil owner:_root seen:seen insideScroll:NO];
    mochi_clay_close_box();
    layoutScene = _root.vm.scene;
    layoutNode = nil;
    return mochi_clay_end();
}

- (void)setPaintBlinkHidden:(BOOL)hidden {
    _paintBlinkHidden = hidden;
    self.needsDisplay = YES;
    for (NSScrollView *scroll in _verticalOrder) {
        DesktopScrollDocument *document = (DesktopScrollDocument *)scroll.documentView;
        document.blinkHidden = hidden;
        document.needsDisplay = YES;
    }
    for (NSScrollView *scroll in _horizontalOrder) {
        DesktopScrollDocument *document = (DesktopScrollDocument *)scroll.documentView;
        document.blinkHidden = hidden;
        document.needsDisplay = YES;
    }
    _foregroundView.blinkHidden = hidden;
    _foregroundView.needsDisplay = YES;
    _modalLayer.document.blinkHidden = hidden;
    _modalLayer.document.needsDisplay = YES;
    _modalLayer.panelDocument.blinkHidden = hidden;
    _modalLayer.panelDocument.needsDisplay = YES;
}

- (void)syncPaintBlink:(NSArray<DesktopBox *> *)boxes {
    BOOL enabled = NO;
    for (DesktopBox *box in boxes) {
        if ([box.attrs[@"data-clay-blink"] isEqual:@"true"]) {
            enabled = YES;
            break;
        }
    }
    if (!enabled) {
        [_paintBlinkTimer invalidate];
        _paintBlinkTimer = nil;
        if (_paintBlinkHidden) [self setPaintBlinkHidden:NO];
        return;
    }
    for (NSScrollView *scroll in _verticalOrder)
        ((DesktopScrollDocument *)scroll.documentView).blinkHidden = _paintBlinkHidden;
    for (NSScrollView *scroll in _horizontalOrder)
        ((DesktopScrollDocument *)scroll.documentView).blinkHidden = _paintBlinkHidden;
    _foregroundView.blinkHidden = _paintBlinkHidden;
    _modalLayer.document.blinkHidden = _paintBlinkHidden;
    _modalLayer.panelDocument.blinkHidden = _paintBlinkHidden;
    if (_paintBlinkTimer) return;
    __weak DesktopView *weakSelf = self;
    _paintBlinkTimer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        DesktopView *view = weakSelf;
        if (!view) {
            [timer invalidate];
            return;
        }
        [view setPaintBlinkHidden:!view->_paintBlinkHidden];
    }];
    [NSRunLoop.mainRunLoop addTimer:_paintBlinkTimer forMode:NSRunLoopCommonModes];
}

- (void)renderFrame {
    paintCommands = [NSMutableArray array];
    foregroundCommands = [NSMutableArray array];
    modalCommands = [NSMutableArray array];
    modalBodyCommands = [NSMutableArray array];
    layoutScene = _root.vm.scene;
    @try {
        NSMutableSet *seen = [NSMutableSet set];
        CGFloat measured = [self measureFrame:seen];
        if (_fillsViewport && measured < NSHeight(self.bounds))
            _viewportFillHeight = @(NSHeight(self.bounds) - measured);
        if (_hasScrollSpacer && _scrollSpacerRoot) {
            float viewport[4];
            mochi_clay_bounds(_scrollSpacerRoot, viewport);
            CGFloat leftover = viewport[3] - mochi_clay_content_height(_scrollSpacerRoot);
            if (leftover > 0) _scrollFillHeight = @(leftover);
        }
        NSMutableDictionary<NSString *, NSNumber *> *fitHeights = [NSMutableDictionary dictionary];
        for (NSNumber *index in _frameVerticalNodes) {
            DesktopBox *box = frameBoxes[index.unsignedIntegerValue];
            if (![box.attrs[@"data-clay-scroll-fit-height"] isEqual:@"true"]) continue;
            CGFloat height = mochi_clay_content_height(index.intValue);
            fitHeights[box.key] = @(MIN(height, box.scrollHeightLimit));
        }
        _scrollFitHeights = fitHeights;
        if (_viewportFillHeight || _scrollFillHeight || _scrollFitHeights.count) {

            [seen removeAllObjects];
            [self measureFrame:seen];
        }
        fitDrawingLayers(frameBoxes, NO);
        modalOffset = NSZeroPoint;
        modalRoot = _modalBodyNode ? _modalNode : 0;
        if (_modalNode) {
            float bounds[4];
            mochi_clay_bounds(_modalNode, bounds);
            CGFloat height = NSHeight(self.bounds);
            NSString *top = frameBoxes[_modalNode].attrs[@"data-clay-modal-top"];
            CGFloat visibleHeight = modalViewportHeight(bounds[3], height, frameBoxes[_modalNode].modalMaxHeight);
            modalVisibleHeight = visibleHeight;
            CGFloat y = (height - visibleHeight) / 2;
            if (top.length)
                y = MIN(height - visibleHeight - 12, 24 + height * MAX(0, MIN(1, top.doubleValue)));
            modalOffset = NSMakePoint((NSWidth(self.bounds) - bounds[2]) / 2 - bounds[0],
                MAX(12, y) - bounds[1]);
        }
        [self preparePanCameras:frameBoxes];
        fitDrawingLayers(frameBoxes, YES);
        positionFollowers(frameBoxes);
        mochi_clay_paint();
        [self updateCameraTargets:frameBoxes];
        paintOverviewFrames(frameBoxes);
        NSDictionary *previousLists = _rowLists;
        _rowLists = _frameLists;
        [self disposeChildrenExcept:seen];
        _commands = [paintCommands copy];
        _pointerCurveActive = NO;
        for (NSDictionary *command in _commands) {
            if ([command[@"pointer"] boolValue]) {
                _pointerCurveActive = YES;
                break;
            }
        }
        if (!_pointerCurveActive) _curvePointer = nil;
        self.window.acceptsMouseMovedEvents = _pointerCurveActive;
        [self updateScrollViewport];
        [self updateHorizontalViewport];
        [self updateForeground];
        NSScrollView *previousModalScroll = _modalLayer.scrollView;
        NSRect previousModalViewport = previousModalScroll.documentVisibleRect;
        NSResponder *responder = self.window.firstResponder;
        DesktopButton *focusedModalButton = [responder isKindOfClass:DesktopButton.class] ? (DesktopButton *)responder : nil;
        BOOL keepModalButtonVisible = previousModalScroll && focusedModalButton.superview == previousModalScroll.documentView &&
            NSIntersectsRect(previousModalViewport, focusedModalButton.frame);
        [self syncModalLayer:_modalNode ? frameBoxes[_modalNode] : nil];
        [self syncControls:frameBoxes previousLists:previousLists];
        if (keepModalButtonVisible && self.window.firstResponder == focusedModalButton &&
            _modalLayer.scrollView == previousModalScroll &&
            NSHeight(previousModalScroll.documentVisibleRect) < NSHeight(previousModalViewport))
            [focusedModalButton scrollRectToVisible:focusedModalButton.bounds];
        [self syncTooltips:frameBoxes];
        [self syncRefreshTimers:frameBoxes];
        [self syncPaintBlink:frameBoxes];
        NSMutableDictionary<NSString *, DesktopBox *> *shortcutSources = [NSMutableDictionary dictionary];
        NSArray<NSString *> *shortcutAttributes = @[
            @"data-clay-shortcut-k", @"data-clay-shortcut-t", @"data-clay-shortcut-v", @"data-clay-shortcut-h",
            @"data-clay-shortcut-c", @"data-clay-shortcut-f", @"data-clay-shortcut-z", @"data-clay-shortcut-shift-z",
            @"data-clay-shortcut-slash", @"data-clay-shortcut-alt-up", @"data-clay-shortcut-delete",
            @"data-clay-shortcut-question", @"data-clay-shortcut-escape"
        ];
        for (DesktopBox *box in frameBoxes) {
            for (NSString *attribute in shortcutAttributes) {
                if (!shortcutSources[attribute] && [box.attrs[attribute] length])
                    shortcutSources[attribute] = box;
            }
        }
        _shortcutSources = shortcutSources;
#ifdef MOCHI_DESKTOP_CAPTURE
        _observedBoxes = [frameBoxes copy];
#endif
        self.needsDisplay = YES;
    } @finally {
        frameBoxes = nil;
        paintCommands = nil;
        layoutVerticalRoot = nil;
        _frameVerticalNodes = nil;
        _frameHorizontalNodes = nil;
        layoutHorizontalRoot = nil;
        foregroundCommands = nil;
        layoutForeground = NO;
        modalCommands = nil;
        modalBodyCommands = nil;
        modalRoot = 0;
        layoutInsideModalBody = NO;
        _frameLists = nil;
        _viewportFillHeight = nil;
        _scrollFillHeight = nil;
        _scrollFitHeights = nil;
        layoutScene = nil;
        layoutNode = nil;
        layoutScaleRoot = nil;
        layoutFollowRoot = nil;
        layoutInsideModal = NO;
    }
}

- (void)updateScrollViewport {
    NSMutableDictionary *views = [NSMutableDictionary dictionary];
    NSMutableArray *order = [NSMutableArray array];
    for (NSNumber *index in _frameVerticalNodes) {
        DesktopBox *viewport = frameBoxes[index.unsignedIntegerValue];
        NSRect frame = viewport.frame;
        NSScrollView *scroll = _verticalViews[viewport.key];
        if (!scroll) {
            scroll = [[NSScrollView alloc] initWithFrame:frame];
            scroll.contentView.clipsToBounds = YES;
            scroll.verticalScrollElasticity = NSScrollElasticityNone;
            scroll.scrollerStyle = NSScrollerStyleOverlay;
            scroll.documentView = [[DesktopScrollDocument alloc] initWithFrame:NSZeroRect];
            [self addSubview:scroll positioned:NSWindowBelow relativeTo:_foregroundView ?: _modalLayer];
        }
        DesktopScrollDocument *document = (DesktopScrollDocument *)scroll.documentView;
        NSColor *background = [viewport.attrs[@"data-clay-scroll-background"] isEqual:@"true"] ? viewport.background : nil;
        scroll.drawsBackground = background != nil;
        if (background) scroll.backgroundColor = background;
        NSClipView *clip = scroll.contentView;
        CGFloat offset = NSMinY(clip.bounds);
        CGFloat height = MAX(NSHeight(frame), mochi_clay_content_height(index.intValue));
        if (!NSEqualRects(scroll.frame, frame)) scroll.frame = frame;
        NSSize size = NSMakeSize(NSWidth(frame), height);
        if (!NSEqualSizes(document.frame.size, size)) [document setFrameSize:size];
        document.layoutOrigin = frame.origin;
        document.commands = viewport.verticalCommands;
        document.needsDisplay = YES;
        NSPoint position = NSMakePoint(0, MIN(MAX(0, offset), height - NSHeight(frame)));
        if (!NSEqualPoints(clip.bounds.origin, position)) [clip scrollToPoint:position];
        [scroll reflectScrolledClipView:clip];
        views[viewport.key] = scroll;
        [order addObject:scroll];
    }
    for (NSString *key in _verticalViews)
        if (!views[key]) [_verticalViews[key] removeFromSuperview];
    _verticalViews = views;
    _verticalOrder = order;
}

- (void)updateHorizontalViewport {
    NSMutableDictionary<NSString *, DesktopHorizontalScrollView *> *views = [NSMutableDictionary dictionary];
    NSMutableArray *order = [NSMutableArray array];
    for (NSNumber *index in _frameHorizontalNodes) {
        DesktopBox *viewport = frameBoxes[index.unsignedIntegerValue];
        DesktopScrollDocument *verticalDocument = (DesktopScrollDocument *)_verticalViews[viewport.verticalRoot.key ?: @""].documentView;
        NSView *parent = verticalDocument ?: self;
        NSRect frame = viewport.frame;
        NSRect localFrame = verticalDocument ? NSOffsetRect(frame, -verticalDocument.layoutOrigin.x, -verticalDocument.layoutOrigin.y) : frame;
        DesktopHorizontalScrollView *scroll = _horizontalViews[viewport.key];
        if (!scroll) {
            scroll = [[DesktopHorizontalScrollView alloc] initWithFrame:localFrame];
            scroll.drawsBackground = NO;
            scroll.contentView.clipsToBounds = YES;
            scroll.horizontalScrollElasticity = NSScrollElasticityNone;
            scroll.verticalScrollElasticity = NSScrollElasticityNone;
            scroll.documentView = [[DesktopScrollDocument alloc] initWithFrame:NSZeroRect];
        }
        if (scroll.superview != parent) [parent addSubview:scroll];
        DesktopScrollDocument *document = (DesktopScrollDocument *)scroll.documentView;
        NSClipView *clip = scroll.contentView;
        NSColor *outline = horizontalViewportOutline(viewport);
        if (viewport.radius > 0 || outline) scroll.wantsLayer = YES;
        scroll.layer.cornerRadius = viewport.radius;
        scroll.layer.masksToBounds = viewport.radius > 0;
        scroll.layer.borderColor = outline.CGColor;
        scroll.layer.borderWidth = outline ? 1 : 0;
        CGFloat offset = NSMinX(clip.bounds);
        CGFloat width = MAX(NSWidth(frame), mochi_clay_content_width(index.intValue));
        NSString *reveal = viewport.attrs[@"data-clay-horizontal-reveal"];
        if (reveal.length && (![scroll.revealedIdentifier isEqual:reveal] || NSWidth(scroll.frame) != NSWidth(frame))) {
            for (DesktopBox *target in frameBoxes) {
                if (target.horizontalRoot != viewport ||
                    ![target.attrs[@"data-clay-horizontal-reveal-id"] isEqual:reveal]) continue;
                CGFloat left = NSMinX(target.frame) - NSMinX(frame);
                CGFloat right = NSMaxX(target.frame) - NSMinX(frame);
                if (left < offset || NSWidth(target.frame) > NSWidth(frame)) offset = left;
                else if (right > offset + NSWidth(frame)) offset = right - NSWidth(frame);
                scroll.revealedIdentifier = reveal;
                break;
            }
        } else if (!reveal.length) {
            scroll.revealedIdentifier = nil;
        }
        if (!NSEqualRects(scroll.frame, localFrame)) scroll.frame = localFrame;
        NSSize size = NSMakeSize(width, NSHeight(frame));
        if (!NSEqualSizes(document.frame.size, size)) [document setFrameSize:size];
        document.layoutOrigin = frame.origin;
        document.commands = viewport.horizontalCommands;
        document.needsDisplay = YES;
        NSPoint position = NSMakePoint(MIN(MAX(0, offset), width - NSWidth(frame)), 0);
        if (!NSEqualPoints(clip.bounds.origin, position)) [clip scrollToPoint:position];
        [scroll reflectScrolledClipView:clip];
        views[viewport.key] = scroll;
        [order addObject:scroll];
    }
    for (NSString *key in _horizontalViews)
        if (!views[key]) [_horizontalViews[key] removeFromSuperview];
    _horizontalViews = views;
    _horizontalOrder = order;
    _horizontalScrollView = order.firstObject;
}

- (void)updateForeground {
    if (!foregroundCommands.count) {
        [_foregroundView removeFromSuperview];
        _foregroundView = nil;
        return;
    }
    if (!_foregroundView)
        _foregroundView = [[DesktopForeground alloc] initWithFrame:self.bounds];
    NSArray<NSView *> *layers = self.subviews;
    NSUInteger foregroundIndex = [layers indexOfObjectIdenticalTo:_foregroundView];
    NSUInteger desiredIndex = _modalLayer ? [layers indexOfObjectIdenticalTo:_modalLayer] - 1 : layers.count - 1;
    if (foregroundIndex != desiredIndex || _foregroundView.superview != self)
        [self addSubview:_foregroundView positioned:_modalLayer ? NSWindowBelow : NSWindowAbove relativeTo:_modalLayer];
    _foregroundView.frame = self.bounds;
    _foregroundView.commands = foregroundCommands;
    NSMutableArray<NSValue *> *blockedRegions = [NSMutableArray array];
    for (DesktopBox *box in frameBoxes)
        if (box.foreground && [box.attrs[@"data-clay-foreground-block"] isEqual:@"true"])
            [blockedRegions addObject:[NSValue valueWithRect:box.frame]];
    _foregroundView.blockedRegions = blockedRegions;
    _foregroundView.needsDisplay = YES;
}

- (DesktopScrollDocument *)documentForBox:(DesktopBox *)box {
    if (box.insideModal) {
        if (_modalBodyNode && !box.insideModalBody) return _modalLayer.panelDocument;
        return _modalLayer.document;
    }
    if (box.foreground) return _foregroundView;
    if (box.horizontalRoot) return (DesktopScrollDocument *)_horizontalViews[box.horizontalRoot.key].documentView;
    if (box.verticalRoot) return (DesktopScrollDocument *)_verticalViews[box.verticalRoot.key].documentView;
    return nil;
}

- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)point userData:(void *)data {
    return (__bridge NSString *)data;
}

- (void)syncTooltips:(NSArray<DesktopBox *> *)boxes {
    NSMapTable<NSView *, NSArray<NSDictionary *> *> *next = [NSMapTable weakToStrongObjectsMapTable];
    for (DesktopBox *box in boxes) {
        NSString *title = box.attrs[@"title"];
        if (!title.length || NSIsEmptyRect(box.frame) || (_modalLayer && !box.insideModal)) continue;
        DesktopScrollDocument *document = [self documentForBox:box];
        NSView *view = document ?: self;
        NSRect frame = box.frame;
        if (box.scaleRoot) frame = NSIntersectionRect(frame, box.scaleRoot.frame);
        if (document) frame = NSOffsetRect(frame, -document.layoutOrigin.x, -document.layoutOrigin.y);
        frame = NSIntersectionRect(frame, view.bounds);
        if (NSIsEmptyRect(frame)) continue;
        NSMutableArray *regions = (NSMutableArray *)[next objectForKey:view];
        if (!regions) {
            regions = [NSMutableArray array];
            [next setObject:regions forKey:view];
        }
        [regions addObject:@{@"frame":[NSValue valueWithRect:frame], @"title":title}];
    }
    for (NSView *view in _tooltipRegions)
        if (![next objectForKey:view]) [view removeAllToolTips];
    for (NSView *view in next.keyEnumerator.allObjects) {
        NSArray *regions = [next objectForKey:view];
        NSArray *previous = [_tooltipRegions objectForKey:view];
        if ([regions isEqualToArray:previous]) {
            // AppKit holds borrowed pointers to the registered title strings.
            [next setObject:previous forKey:view];
            continue;
        }
        if (previous) [view removeAllToolTips];
        for (NSDictionary *region in regions)
            [view addToolTipRect:[region[@"frame"] rectValue] owner:self userData:(__bridge void *)region[@"title"]];
    }
    _tooltipRegions = next;
}

- (void)syncModalLayer:(DesktopBox *)box {
    if (!box) {
        [_modalLayer removeFromSuperview];
        _modalLayer = nil;
        return;
    }
    NSColor *tint = colorFromRGBAHex(box.attrs[@"data-clay-backdrop"]);
    if (!_modalLayer) {
        NSImage *backdrop = tint ? modalBackdrop(self) : nil;
        _modalLayer = [[DesktopModalLayer alloc] initWithFrame:self.bounds];
        _modalLayer.backdrop = backdrop;
        [self addSubview:_modalLayer positioned:NSWindowAbove relativeTo:nil];
        _modalFocusPending = YES;
    }
    _modalLayer.tint = tint;
    _modalLayer.panelShadow = nil;
    _modalLayer.panelFill = box.background;
    NSString *shadow = box.attrs[@"data-clay-modal-shadow"];
    if (shadow) {
        NSScanner *scanner = [NSScanner scannerWithString:shadow];
        double x, y, blur;
        if (![scanner scanDouble:&x] || ![scanner scanDouble:&y] || ![scanner scanDouble:&blur] ||
            !isfinite(x) || !isfinite(y) || !isfinite(blur) || fabs(x) > 1000 || fabs(y) > 1000 || blur < 0 || blur > 1000)
            DesktopFailure(@"data-clay-modal-shadow requires horizontal offset, vertical offset, blur and RGBA color");
        NSString *hex = [[shadow substringFromIndex:scanner.scanLocation]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSColor *shade = colorFromRGBAHex(hex);
        if (!shade || box.background.alphaComponent < 1)
            DesktopFailure(@"data-clay-modal-shadow requires an RGBA color and an opaque modal background");
        NSShadow *nativeShadow = [NSShadow new];
        nativeShadow.shadowColor = shade;
        nativeShadow.shadowOffset = NSMakeSize(x, -y);
        nativeShadow.shadowBlurRadius = blur;
        _modalLayer.panelShadow = nativeShadow;
    }
    _modalLayer.frame = self.bounds;
    NSRect panel = box.frame;
    panel.size.height = modalVisibleHeight;
    NSRect body = _modalBodyNode ? frameBoxes[_modalBodyNode].frame : box.frame;
    [_modalLayer layoutPanel:panel radius:box.radius body:body commands:modalCommands
        bodyCommands:_modalBodyNode ? modalBodyCommands : nil];
    NSString *method = box.attrs[@"data-clay-dismiss"];
    __weak DesktopView *weakSelf = self;
    _modalLayer.dismiss = method.length ? ^{
        [weakSelf dispatchDrawingAction:method from:box payload:nil];
    } : nil;
    _modalLayer.needsDisplay = YES;
}

- (BOOL)dismissModalForEscape {
    if (!_modalLayer.dismiss) return NO;
    _modalLayer.dismiss();
    return YES;
}

- (BOOL)routeWindowKey:(NSEvent *)event {
    NSResponder *responder = self.window.firstResponder;
    if ([responder isKindOfClass:DesktopButton.class] &&
        ((DesktopButton *)responder).item.attrs[@"data-clay-keydown"]) return NO;
    NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
        NSEventModifierFlagOption | NSEventModifierFlagShift);
    BOOL escape = flags == 0 && event.keyCode == 53;
    if (escape && _modalLayer) return [self dismissModalForEscape];
    if ([responder isKindOfClass:NSTextView.class]) {
        if (flags == 0 && (event.keyCode == 36 || event.keyCode == 76)) {
            for (NSControl *control in _controls.allValues) {
                if (control.currentEditor != responder) continue;
                DesktopBox *box = controlBox(control);
                NSString *method = box.attrs[@"data-clay-submit"];
                if (!method.length) return NO;
                [self dispatchDrawingAction:method from:box payload:nil];
                return YES;
            }
        }
        return NO;
    }
    if (_modalLayer || event.isARepeat) return NO;
    BOOL altUp = event.keyCode == 126 && flags == NSEventModifierFlagOption;
    BOOL deleteKey = flags == 0 && (event.keyCode == 51 || event.keyCode == 117);
    BOOL question = (flags & ~NSEventModifierFlagShift) == 0 && [event.characters isEqual:@"?"];
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    if (escape) key = @"escape";
    if (altUp) key = @"alt-up";
    if (deleteKey) key = @"delete";
    if (question) key = @"question";
    if (!key.length) return NO;
    NSEventModifierFlags primary = flags & ~NSEventModifierFlagShift;
    if ([key isEqual:@"z"] || [key isEqual:@"k"]) {
        if (primary != NSEventModifierFlagCommand && primary != NSEventModifierFlagControl) return NO;
        if (flags & NSEventModifierFlagShift) key = [@"shift-" stringByAppendingString:key];
    } else if (flags && !altUp && !question) {
        return NO;
    }
    if ([key isEqual:@"/"]) key = @"slash";
    NSString *attribute = [@"data-clay-shortcut-" stringByAppendingString:key];
    DesktopBox *source = _shortcutSources[attribute];
    NSString *method = source.attrs[attribute];
    if (!method.length) return NO;
    [self dispatchDrawingAction:method from:source payload:nil];
    return YES;
}

#ifdef MOCHI_DESKTOP_CAPTURE
- (NSDictionary *)scrollObservation {
    NSScrollView *scroll = _verticalOrder.firstObject;
    if (!scroll) return nil;
    NSRect frame = scroll.frame;
    return @{@"rect":@[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)],
             @"contentHeight":@(NSHeight(scroll.documentView.frame)), @"offset":@(NSMinY(scroll.contentView.bounds))};
}

- (NSArray<NSDictionary *> *)layoutObservations {
    NSMutableArray *controls = [NSMutableArray array];
    NSUInteger leaf = 0;
    for (DesktopBox *box in _observedBoxes) {
        if (_modalLayer && !box.insideModal) continue;
        id element = (box.label || box.formValue) ? _accessibles[leaf++] : nil;
        NSDictionary *attrs = box.attrs;
        NSString *key = attrs[@"data-view"];
        if (attrs[@"data-action"]) key = [@"action-" stringByAppendingString:attrs[@"data-action"]];
        if (attrs[@"data-id"]) key = [@"station-" stringByAppendingString:attrs[@"data-id"]];
        if (!key) continue;
        NSRect frame = box.frame;
        NSScrollView *vertical = box.verticalRoot ? _verticalViews[box.verticalRoot.key] : nil;
        CGFloat offset = vertical ? NSMinY(vertical.contentView.bounds) : 0;
        frame.origin.y -= offset;
        if (box.horizontalRoot) frame.origin.x -= NSMinX(_horizontalViews[box.horizontalRoot.key].contentView.bounds);
        NSString *role = nil;
        NSString *name = nil;
        id value = NSNull.null;
        if ([element isKindOfClass:NSControl.class]) {
            NSString *nativeRole = [element accessibilityRole];
            role = @{NSAccessibilityButtonRole:@"button", NSAccessibilityTextFieldRole:@"textbox",
                     NSAccessibilityCheckBoxRole:@"checkbox"}[nativeRole] ?: nativeRole;
            name = [element accessibilityLabel];
            if (box.formValue) value = [element accessibilityValue] ?: NSNull.null;
        } else if (element) {
            role = [[element accessibilityRole] isEqual:NSAccessibilityStaticTextRole] ? @"text" : [element accessibilityRole];
            name = [element accessibilityValue];
        }
        NSMutableArray *lines = [NSMutableArray array];
        for (NSArray *line in box.lineFrames) {
            [lines addObject:@[line[0], @([line[1] doubleValue] - offset), line[2],
                               line[3], @([line[4] doubleValue] - offset)]];
        }
        NSDictionary *control = @{
            @"id":key, @"rect":@[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)],
            @"lines":box.lines, @"role":role ?: NSNull.null, @"name":name ?: NSNull.null,
            @"pressed":attrs[@"aria-pressed"] ? [element accessibilityValue] ?: NSNull.null : NSNull.null,
            @"ink":@[@(lround(box.color.redComponent * 255)),
                @(lround(box.color.greenComponent * 255)), @(lround(box.color.blueComponent * 255))],
            @"fill":box.background ? @[@(lround(box.background.redComponent * 255)),
                @(lround(box.background.greenComponent * 255)), @(lround(box.background.blueComponent * 255))] : NSNull.null,
            @"lineFrames":lines, @"lineFaces":box.lineFaces,
            @"value":value,
            @"disabled":[element isKindOfClass:NSControl.class] ? [NSNumber numberWithBool:![element isEnabled]] : NSNull.null,
        };
        [controls addObject:control];
    }
    return controls;
}
#endif

static void detachControl(NSControl *control) {
    control.enabled = NO;
    control.target = nil;
    control.action = NULL;
    if ([control isKindOfClass:DesktopField.class]) {
        DesktopField *field = (DesktopField *)control;
        field.delegate = nil;
        [field abortEditing];
        field.item = nil;
    } else {
        ((DesktopButton *)control).item = nil;
    }
    control.nextKeyView = nil;
    [control removeFromSuperview];
}

static NSArray *labelKey(DesktopBox *box, NSString *identifier) {
    return @[box.owner.key ?: @"", identifier];
}

- (NSControl *)controlForBox:(DesktopBox *)box title:(NSString *)title {
    NSDictionary *edit = box.definition[@"edit"];
    BOOL checkbox = [edit[@"property"] isEqual:@"checked"];
    NSControl *control = _controls[box.key];
    if (box.formValue && !checkbox) {
        DesktopField *field = (DesktopField *)control;
        NSColor *border = colorFromRGBAHex(box.attrs[@"data-clay-field-border"]);
        BOOL plain = [box.attrs[@"data-clay-field-plain"] isEqual:@"true"];
        if (!field) {
            field = [[DesktopField alloc] initWithFrame:box.frame];
            if (border) {
                field.cell = [[DesktopInsetFieldCell alloc] initTextCell:@""];
            }
            field.editable = YES;
            field.selectable = YES;
            field.bordered = !border && !plain;
            if (!border) field.bezelStyle = NSTextFieldSquareBezel;
            BOOL multiline = [box.attrs[@"data-clay-multiline"] isEqual:@"true"];
            field.usesSingleLineMode = !multiline;
            field.cell.wraps = multiline;
            field.cell.scrollable = !multiline;
            field.accessibilityRole = NSAccessibilityTextFieldRole;
            field.delegate = self;
        }
        field.item = box;
        NSFont *font = box.typography.fonts.firstObject;
        if (![field.font isEqual:font]) field.font = font;
        if (![field.textColor isEqual:box.color]) field.textColor = box.color;
        NSColor *background = box.background ?: NSColor.textBackgroundColor;
        if (![field.backgroundColor isEqual:background]) field.backgroundColor = background;
        field.insetBorder = border;
        field.fieldFocusOutline = colorFromRGBAHex(box.attrs[@"data-clay-field-focus-outline"]);
        field.focusRingType = plain || field.fieldFocusOutline ? NSFocusRingTypeNone :
            border ? NSFocusRingTypeExterior : NSFocusRingTypeDefault;
        field.selectionFill = colorFromRGBAHex(box.attrs[@"data-clay-field-selection"]);
        if (border || plain) field.drawsBackground = NO;
        [field applyValue:box.formValue];
        NSString *placeholder = box.attrs[@"placeholder"];
        NSColor *hintColor = colorFromRGBAHex(box.attrs[@"data-clay-field-placeholder-color"]);
        if (placeholder && (hintColor || box.background)) {
            hintColor = hintColor ?: [box.color colorWithAlphaComponent:0.68];
            NSAttributedString *hint = [[NSAttributedString alloc] initWithString:placeholder
                attributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:hintColor}];
            if (![field.placeholderAttributedString isEqual:hint]) field.placeholderAttributedString = hint;
        } else {
            field.placeholderString = placeholder;
        }
        field.accessibilityLabel = title;
        control = field;
    } else {
        DesktopButton *button = (DesktopButton *)control;
        if (!button) {
            button = [[DesktopButton alloc] initWithFrame:box.frame];
            button.checkbox = checkbox;
            if (checkbox) {
                [button setButtonType:NSButtonTypeSwitch];
                button.accessibilityRole = NSAccessibilityCheckBoxRole;
            }
            else {
                button.bordered = NO;
                button.focusRingType = NSFocusRingTypeNone;
                button.accessibilityRole = NSAccessibilityButtonRole;
            }
            button.target = self;
            button.action = @selector(activate:);
        }
        button.item = box;
        button.keyboardOnly = [box.attrs[@"data-clay-keyboard-only"] isEqual:@"true"];
        button.focusOutline = colorFromRGBAHex(box.attrs[@"data-clay-focus-outline"]);
        button.focusHalo = colorFromRGBAHex(box.attrs[@"data-clay-focus-halo"]);
        button.focusFill = colorFromRGBAHex(box.attrs[@"data-clay-focus-fill"]);
        NSColor *hoverFill = colorFromRGBAHex(box.attrs[@"data-clay-hover-fill"]);
        if (button.hoverFill != hoverFill && ![button.hoverFill isEqual:hoverFill]) {
            button.hoverFill = hoverFill;
            [button updateTrackingAreas];
        }
        button.focusRadius = box.radius;
        button.title = box.label ?: @"";
        button.accessibilityLabel = title;
        if (checkbox) {
            BOOL checked = [@[@"true", @"checked", @"1"] containsObject:box.formValue];
            NSControlStateValue state = checked ? NSControlStateValueOn : NSControlStateValueOff;
            if (button.state != state) button.state = state;
        } else {
            BOOL radio = [box.attrs[@"data-clay-role"] isEqual:@"radio"];
            button.accessibilityRole = radio ? NSAccessibilityRadioButtonRole : NSAccessibilityButtonRole;
            NSString *value = box.attrs[radio ? @"aria-checked" : @"aria-pressed"];
            button.accessibilityValue = value ? @([value isEqual:@"true"]) : nil;
            if (box.attrs[@"aria-expanded"])
                button.accessibilityExpanded = [box.attrs[@"aria-expanded"] isEqual:@"true"];
        }
        control = button;
    }
    BOOL enabled = !box.attrs[@"disabled"];
    if (control.enabled != enabled) {
        control.enabled = enabled;
        if (!enabled && [control isKindOfClass:DesktopField.class]) [control abortEditing];
    }
    DesktopScrollDocument *document = [self documentForBox:box];
    NSView *parent = document ?: self;
    if (control.superview != parent) {
        NSView *layer = _verticalOrder.firstObject ?: _horizontalScrollView ?: _foregroundView ?: _modalLayer;
        if (parent == self && layer)
            [self addSubview:control positioned:NSWindowBelow relativeTo:layer];
        else
            [parent addSubview:control];
    }
    NSRect frame = box.frame;
    if (box.scaleRoot) frame = NSIntersectionRect(frame, box.scaleRoot.frame);
    control.hidden = NSIsEmptyRect(frame);
    if (document) frame = NSOffsetRect(frame, -document.layoutOrigin.x, -document.layoutOrigin.y);
    if (!NSEqualRects(control.frame, frame)) control.frame = frame;
    return control;
}

- (void)collapseRadioTabStops:(NSMutableArray<NSControl *> *)order {
    NSMutableDictionary<NSString *, DesktopButton *> *anchors = [NSMutableDictionary dictionary];
    NSMutableArray<DesktopButton *> *radios = [NSMutableArray array];
    for (NSControl *control in order) {
        if (![control isKindOfClass:DesktopButton.class]) continue;
        DesktopButton *button = (DesktopButton *)control;
        button.tabProxy = nil;
        NSString *group = button.item.attrs[@"data-clay-radio-group"];
        if (!group.length || ![button.accessibilityRole isEqual:NSAccessibilityRadioButtonRole]) continue;
        [radios addObject:button];
        if (!anchors[group] || [button.item.attrs[@"aria-checked"] isEqual:@"true"]) anchors[group] = button;
    }
    for (DesktopButton *radio in radios) {
        DesktopButton *anchor = anchors[radio.item.attrs[@"data-clay-radio-group"]];
        if (anchor == radio) continue;
        radio.tabProxy = anchor;
        radio.nextKeyView = nil;
        [order removeObjectIdenticalTo:radio];
    }
}

- (void)restoreRemovedRowFocus:(NSString *)focusKey previousLists:(NSDictionary<NSString *, DesktopList *> *)previousLists
                         order:(NSArray<NSControl *> *)order {
    // A focused control can belong to a list inside a child row. Find the
    // nearest surviving list that lost an enclosing row of that control.
    NSString *listScope = nil;
    NSNumber *formerIndex = nil;
    DesktopList *focusedList = nil, *previousList = nil;
    for (NSString *key in previousLists) {
        DesktopList *list = _rowLists[key];
        if (!list || key.length < listScope.length) continue;
        NSString *scope = [key stringByAppendingString:@":"];
        NSString *identity = rowIdentityInList(scope, focusKey);
        if (!identity || list.indices[identity]) continue;
        DesktopList *prior = previousLists[key];
        NSNumber *index = prior.indices[identity];
        if (!index) continue;
        listScope = scope;
        formerIndex = index;
        focusedList = list;
        previousList = prior;
    }
    if (!listScope) return;

    NSControl *fallback = nil;
    NSNumber *previousIndex = nil;
    for (NSControl *control in order) {
        NSString *key = controlBox(control).key;
        NSString *identity = rowIdentityInList(listScope, key);
        if (!identity || !previousList.indices[identity]) continue;
        NSNumber *index = focusedList.indices[identity];
        if (index.unsignedIntegerValue >= formerIndex.unsignedIntegerValue) {
            fallback = control;
            break;
        }
        if (![index isEqual:previousIndex]) fallback = control;
        previousIndex = index;
    }
    [self.window makeFirstResponder:fallback];
}

- (void)syncControls:(NSArray<DesktopBox *> *)boxes previousLists:(NSDictionary *)previousLists {
    NSArray<NSScrollView *> *scrolls = _modalLayer ? @[_modalLayer.scrollView] : (_verticalOrder ?: @[]);
    if (!_modalLayer && _horizontalOrder.count) scrolls = [scrolls arrayByAddingObjectsFromArray:_horizontalOrder];
    NSMutableArray<NSValue *> *offsets = [NSMutableArray arrayWithCapacity:scrolls.count];
    for (NSScrollView *scroll in scrolls) [offsets addObject:[NSValue valueWithPoint:scroll.contentView.bounds.origin]];
    NSResponder *firstResponder = self.window.firstResponder;
    NSString *focusKey = controlBox(firstResponder).key;
    if (!focusKey && [firstResponder isKindOfClass:NSTextView.class]) {
        for (NSControl *control in _controls.allValues) {
            if (control.currentEditor == firstResponder) {
                focusKey = controlBox(control).key;
                break;
            }
        }
    }
    NSMutableDictionary *retained = [NSMutableDictionary dictionary];
    NSMutableDictionary *retainedLabels = [NSMutableDictionary dictionary];
    NSMutableDictionary *labels = [NSMutableDictionary dictionary];
    NSMutableArray *targets = [NSMutableArray array];
    NSMutableArray *accessible = [NSMutableArray array];
    NSMutableArray<NSControl *> *order = [NSMutableArray array];
    for (DesktopBox *box in boxes) {
        if (_modalLayer && !box.insideModal) continue;
        NSString *identifier = box.attrs[@"for"];
        if (!identifier) continue;
        NSArray *key = labelKey(box, identifier);
        NSMutableArray *associated = labels[key];
        if (!associated) labels[key] = associated = [NSMutableArray array];
        [associated addObject:box];
    }
    for (DesktopBox *box in boxes) {
        if (_modalLayer && !box.insideModal) continue;
        if (box.formValue || [box.definition[@"type"] isEqual:@"button"]) {
            NSArray<DesktopBox *> *associated = box.attrs[@"id"] ? labels[labelKey(box, box.attrs[@"id"])] : nil;
            NSString *name = box.attrs[@"aria-label"];
            if (!name.length) name = [[associated valueForKey:@"label"] componentsJoinedByString:@" "] ?: box.label;
            NSControl *control = [self controlForBox:box title:name];
            retained[box.key] = control;
            if (control.enabled && !control.hidden) [order addObject:control];
            else control.nextKeyView = nil;
            [accessible addObject:control];
            for (DesktopBox *label in associated)
                [targets addObject:@{@"box":label, @"control":control}];
        } else if (box.label) {
            DesktopLabel *label = _labels[box.key] ?: [DesktopLabel new];
            NSString *previous = [label accessibilityValue];
            label.accessibilityRole = NSAccessibilityStaticTextRole;
            label.accessibilityValue = box.label;
            DesktopScrollDocument *document = [self documentForBox:box];
            label.accessibilityParent = document ?: self;
            NSRect frame = box.frame;
            if (box.scaleRoot) frame = NSIntersectionRect(frame, box.scaleRoot.frame);
            if (document) frame = NSOffsetRect(frame, -document.layoutOrigin.x, -document.layoutOrigin.y);
            label.accessibilityFrameInParentSpace = frame;
            label.attributes = box.attrs;
            label.owner = box.owner;
            retainedLabels[box.key] = label;
            [accessible addObject:label];
            NSString *live = box.attrs[@"aria-live"];
            BOOL immediate = [live isEqual:@"assertive"];
            if (previous && box.label.length && ![previous isEqual:box.label] &&
                (immediate || [live isEqual:@"polite"]) && self.window) {
                [self announce:box.label priority:immediate ? NSAccessibilityPriorityHigh : NSAccessibilityPriorityMedium];
            }
        }
    }
    for (NSString *key in _controls) if (!retained[key]) detachControl(_controls[key]);
    for (NSString *key in _labels) {
        if (retainedLabels[key]) continue;
        _labels[key].accessibilityParent = nil;
        _labels[key].owner = nil;
    }
    _controls = retained;
    _labels = retainedLabels;
    _labelTargets = [targets copy];
    _accessibles = accessible;
    [self collapseRadioTabStops:order];
    for (NSUInteger i = 0; i < order.count; i++) order[i].nextKeyView = order[(i+1) % order.count];
    self.window.initialFirstResponder = order.firstObject;
    // AppKit can scroll during control reconciliation when the viewport
    // moves. Keep the clamped offset until a deliberate focus change.
    for (NSUInteger index = 0; index < scrolls.count; index++) {
        NSScrollView *scroll = scrolls[index];
        NSPoint offset = offsets[index].pointValue;
        if (NSEqualPoints(scroll.contentView.bounds.origin, offset)) continue;
        [scroll.contentView scrollToPoint:offset];
        [scroll reflectScrolledClipView:scroll.contentView];
    }
    if (_modalFocusPending) {
        _modalFocusPending = NO;
        _modalReturnFocus = focusKey;
        [self.window makeFirstResponder:order.firstObject];
    } else if (!_modalLayer && _modalReturnFocus) {
        [self.window makeFirstResponder:retained[_modalReturnFocus] ?: order.firstObject];
        _modalReturnFocus = nil;
    } else if (focusKey && !retained[focusKey]) {
        [self restoreRemovedRowFocus:focusKey previousLists:previousLists order:order];
    }
}

- (DesktopPanState *)panCameraAtPoint:(NSPoint)point {
    for (DesktopPanState *camera in _panCameras.reverseObjectEnumerator) {
        if (!NSPointInRect(point, camera.box.frame)) continue;
        if ([camera.box.attrs[@"data-clay-pan"] isEqual:@"background"]) {
            BOOL blocked = NO;
            for (DesktopBox *target in camera.targets) {
                if (NSPointInRect(point, target.frame)) { blocked = YES; break; }
            }
            if (blocked) break;
        }
        return camera;
    }
    return nil;
}

- (BOOL)allowsTemporaryPan {
    if (_modalNode || self.failureReason) return NO;
    NSResponder *responder = self.window.firstResponder;
    if ([responder isKindOfClass:NSText.class] || [responder isKindOfClass:NSTextField.class]) return NO;
    if ([responder isKindOfClass:DesktopButton.class] &&
        (((DesktopButton *)responder).keyboardOnly ||
         ((DesktopButton *)responder).item.attrs[@"data-clay-keydown"])) return NO;
    for (DesktopPanState *camera in _panCameras) {
        if ([camera.box.attrs[@"data-clay-space-pan"] isEqual:@"true"]) return YES;
    }
    return NO;
}

- (BOOL)beginTemporaryPan:(NSEvent *)event {
    if (![self allowsTemporaryPan]) return NO;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSScrollView *scroll in _verticalOrder)
        if (NSPointInRect(point, scroll.frame)) return NO;
    for (DesktopPanState *camera in _panCameras.reverseObjectEnumerator) {
        if ([camera.box.attrs[@"data-clay-space-pan"] isEqual:@"true"] && NSPointInRect(point, camera.box.frame)) {
            [self trackPan:camera from:point notifyClick:NO];
            return YES;
        }
    }
    return NO;
}

- (DesktopBox *)cardTargetAtPoint:(NSPoint)point {
    for (DesktopPanState *camera in _panCameras.reverseObjectEnumerator) {
        if (!NSPointInRect(point, camera.box.frame)) continue;
        if ([camera.box.attrs[@"data-clay-pan"] isEqual:@"hand"]) return nil;
        for (DesktopBox *target in camera.targets.reverseObjectEnumerator) {
            if (!NSPointInRect(point, target.frame)) continue;
            return ([target.attrs[@"data-clay-move"] length] || [target.attrs[@"data-clay-select"] length]) ? target : nil;
        }
        return nil;
    }
    return nil;
}

- (BOOL)routeWindowMouseMove:(NSEvent *)event {
    if (!_pointerCurveActive) return NO;
    _curvePointer = [NSValue valueWithPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    self.needsDisplay = YES;
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    return [self panCameraAtPoint:point] != nil || [self cardTargetAtPoint:point] != nil ||
        [super acceptsFirstMouse:event];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSDictionary *label in _labelTargets) {
        DesktopBox *box = label[@"box"];
        NSRect frame = box.frame;
        NSScrollView *scroll = box.verticalRoot ? _verticalViews[box.verticalRoot.key] : nil;
        if (scroll) frame = NSIntersectionRect(scroll.frame,
            NSOffsetRect(frame, 0, -NSMinY(scroll.contentView.bounds)));
        if (!NSPointInRect(point, frame)) continue;
        NSControl *control = label[@"control"];
        if (!control.enabled) return;
        [self.window makeFirstResponder:control];
        if ([control isKindOfClass:DesktopButton.class]) [(NSButton *)control performClick:nil];
        return;
    }
    DesktopPanState *camera = [self panCameraAtPoint:point];
    if (camera) [self trackPan:camera from:point notifyClick:YES];
    else {
        DesktopBox *target = [self cardTargetAtPoint:point];
        if (target) [self trackCard:target from:point clickCount:event.clickCount];
        else [super mouseDown:event];
    }
}

- (void)trackCard:(DesktopBox *)source from:(NSPoint)start clickCount:(NSInteger)clickCount {
    DesktopBox *camera = source.scaleRoot;
    __block NSPoint end = start;
    __block BOOL moved = NO;
    __block BOOL released = NO;
    BOOL movable = [source.attrs[@"data-clay-move"] length] > 0;
    if (movable) [NSCursor.closedHandCursor push];
    @try {
        [self.window trackEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
            timeout:NSEventDurationForever mode:NSEventTrackingRunLoopMode
            handler:^(NSEvent *event, BOOL *stop) {
                if (!event || !self->_root) { *stop = YES; return; }
                end = [self convertPoint:event.locationInWindow fromView:nil];
                CGFloat dx = end.x - start.x, dy = end.y - start.y;
                moved |= hypot(dx, dy) >= 4;
                released = event.type == NSEventTypeLeftMouseUp;
                if (movable && moved && !released) {
                    self->_moveOutline = NSOffsetRect(source.frame, dx, dy);
                    self->_moveClip = camera.frame;
                    self.needsDisplay = YES;
                    [self displayIfNeeded];
                }
                *stop = released;
            }];
    } @finally {
        if (movable) [NSCursor pop];
        _moveOutline = NSZeroRect;
        self.needsDisplay = YES;
    }
    if (!released || !NSPointInRect(end, camera.frame)) return;
    if (!moved) {
        NSString *method = source.attrs[clickCount == 2 ? @"data-clay-double-click" : @"data-clay-select"];
        if (method.length && NSPointInRect(end, source.frame))
            [self dispatchDrawingAction:method from:source payload:@{@"id":source.attrs[@"data-clay-move-id"] ?: @""}];
        return;
    }
    if (!movable) return;
    NSDictionary *payload = @{
        @"id":source.attrs[@"data-clay-move-id"] ?: @"",
        @"dx":@((end.x - start.x) / camera.scale),
        @"dy":@((end.y - start.y) / camera.scale)
    };
    [self dispatchDrawingAction:source.attrs[@"data-clay-move"] from:source payload:payload];
}

- (void)trackPan:(DesktopPanState *)camera from:(NSPoint)start notifyClick:(BOOL)notifyClick {
    __block NSPoint last = start;
    __block BOOL stationaryClick = NO;
    [NSCursor.closedHandCursor push];
    @try {
        [self.window trackEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
            timeout:NSEventDurationForever mode:NSEventTrackingRunLoopMode
            handler:^(NSEvent *event, BOOL *stop) {
                if (!event || event.type == NSEventTypeLeftMouseUp || ![_panCameras containsObject:camera]) {
                    stationaryClick = event.type == NSEventTypeLeftMouseUp && NSEqualPoints(last, start);
                    *stop = YES;
                    return;
                }
                NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
                NSPoint offset = camera.offset;
                camera.offset = NSMakePoint(
                    MAX(-1000000, MIN(1000000, offset.x + point.x - last.x)),
                    MAX(-1000000, MIN(1000000, offset.y + point.y - last.y)));
                last = point;
                [self refresh];
                [self displayIfNeeded];
            }];
    } @finally {
        [NSCursor pop];
    }
    DesktopBox *box = camera.box;
    NSString *method = box.attrs[@"data-clay-background-click"];
    if (notifyClick && stationaryClick && method.length && [box.attrs[@"data-clay-pan"] isEqual:@"background"])
        [self dispatchDrawingAction:method from:box payload:nil];
}

- (BOOL)routeWindowWheel:(NSEvent *)event {
    if (_modalNode || self.failureReason) return NO;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSScrollView *scroll in _verticalOrder)
        if (NSPointInRect(point, scroll.frame)) return NO;
    for (DesktopPanState *camera in _panCameras.reverseObjectEnumerator) {
        DesktopBox *box = camera.box;
        NSString *method = box.attrs[@"data-clay-wheel-zoom"];
        if (!method.length || !NSPointInRect(point, box.frame)) continue;
        CGFloat delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 16;
        if (!isfinite(delta) || delta == 0) return NO;
        CGFloat scale = MAX(0.1, MIN(4, box.scale * exp(delta * 0.004)));
        NSPoint local = NSMakePoint(point.x - NSMinX(box.frame), point.y - NSMinY(box.frame));
        camera.zoomPoint = local;
        camera.zoomWorld = NSMakePoint((local.x - box.scaleOffset.x) / box.scale,
                                       (local.y - box.scaleOffset.y) / box.scale);
        camera.zoomPending = YES;
        [self dispatchDrawingAction:method from:box payload:@{@"percent":@(lround(scale * 100))}];
        camera.zoomPending = NO;
        return YES;
    }
    return NO;
}

- (void)controlTextDidChange:(NSNotification *)notification {
    DesktopField *field = notification.object;
    NSTextView *editor = (NSTextView *)field.currentEditor;
    if (!field.enabled || !editor || editor.hasMarkedText || [field.committedValue isEqual:editor.string]) return;
    field.committedValue = editor.string;
    [self dispatchControl:field type:@"input" value:field.committedValue checked:NO];
}

- (void)controlTextDidEndEditing:(NSNotification *)notification {
    DesktopField *field = notification.object;
    if (field.insetBorder) field.needsDisplay = YES;
}

- (BOOL)moveArrowGroupFrom:(NSControl *)control forward:(BOOL)forward {
    NSString *group = controlBox(control).attrs[@"data-clay-arrow-group"];
    if (!group.length) return NO;
    if (!forward && [control isKindOfClass:DesktopField.class]) return YES;
    NSView *next = forward ? control.nextKeyView : control.previousKeyView;
    while (next && next != control) {
        if ([next isKindOfClass:NSControl.class]) {
            NSControl *candidate = (NSControl *)next;
            if ([controlBox(candidate).attrs[@"data-clay-arrow-group"] isEqual:group]) {
                if (forward && [candidate isKindOfClass:DesktopField.class]) break;
                if (candidate.enabled && !candidate.hidden) {
                    [self.window makeFirstResponder:candidate];
                    break;
                }
            }
        }
        next = forward ? next.nextKeyView : next.previousKeyView;
    }
    return YES;
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if ((command == @selector(moveDown:) || command == @selector(moveUp:)) &&
        [self moveArrowGroupFrom:control forward:command == @selector(moveDown:)]) return YES;
    if (command == @selector(insertTab:) || command == @selector(insertBacktab:)) {
        NSView *next = command == @selector(insertTab:) ? control.nextKeyView : control.previousKeyView;
        return [self.window makeFirstResponder:next];
    }
    if (command == @selector(insertNewline:) && [control isKindOfClass:DesktopField.class]) {
        DesktopField *field = (DesktopField *)control;
        if ([field.item.attrs[@"data-clay-multiline"] isEqual:@"true"]) {
            [editor insertNewlineIgnoringFieldEditor:control];
            return YES;
        }
    }
    return NO;
}

- (void)activate:(DesktopButton *)button {
    [self dispatchControl:button type:button.checkbox ? @"change" : @"click"
                    value:button.checkbox ? @"on" : nil checked:button.checkbox && button.state == NSControlStateValueOn];
}

- (DesktopBox *)dropCamera:(NSString *)name atPoint:(NSPoint)point {
    for (DesktopPanState *camera in _panCameras.reverseObjectEnumerator) {
        DesktopBox *box = camera.box;
        if ([box.attrs[@"data-clay-camera"] isEqual:name] && NSPointInRect(point, box.frame)) return box;
    }
    return nil;
}

- (BOOL)trackDropFromButton:(DesktopButton *)button event:(NSEvent *)event {
    DesktopBox *source = button.item;
    NSString *method = source.attrs[@"data-clay-drop"];
    NSString *target = source.attrs[@"data-clay-drop-target"];
    if (!method.length || !target.length || button.checkbox) return NO;
    NSPoint start = [self convertPoint:event.locationInWindow fromView:nil];
    __block BOOL moved = NO;
    __block BOOL released = NO;
    __block NSPoint end = start;
    [NSCursor.arrowCursor push];
    @try {
        [self.window trackEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
            timeout:NSEventDurationForever mode:NSEventTrackingRunLoopMode
            handler:^(NSEvent *next, BOOL *stop) {
                if (!next || !self->_root || !button.enabled || self->_controls[source.key] != button) {
                    *stop = YES;
                    return;
                }
                end = [self convertPoint:next.locationInWindow fromView:nil];
                moved |= hypot(end.x - start.x, end.y - start.y) >= 4;
                released = next.type == NSEventTypeLeftMouseUp;
                if (moved) {
                    NSCursor *cursor = [self dropCamera:target atPoint:end] ? NSCursor.dragCopyCursor : NSCursor.operationNotAllowedCursor;
                    [cursor set];
                }
                *stop = released;
            }];
    } @finally {
        [NSCursor pop];
    }
    if (!released) return YES;
    if (!moved) {
        if (NSPointInRect([button convertPoint:end fromView:self], button.bounds)) [button performClick:nil];
        return YES;
    }
    DesktopBox *camera = [self dropCamera:target atPoint:end];
    if (!camera) return YES;
    NSDictionary *payload = @{
        @"x":@((end.x - camera.frame.origin.x - camera.scaleOffset.x) / camera.scale),
        @"y":@((end.y - camera.frame.origin.y - camera.scaleOffset.y) / camera.scale)
    };
    [self dispatchDrawingAction:method from:source payload:payload];
    return YES;
}

- (void)dispatchDrawingAction:(NSString *)method from:(DesktopBox *)source payload:(NSDictionary *)payload {
    if (!_root || self.failureReason) return;
    @try {
        [source.owner.vm activate:method arguments:payload ? @[payload] : @[] payload:payload];
        [self enqueueEvents:source.owner];
    } @catch (NSException *error) {
        [self reportComponentFailure:error.reason];
        return;
    }
    @try { [self refresh]; }
    @catch (NSException *error) { [self showFailure:error.reason]; }
}

static NSString *desktopTerminalKey(NSEvent *event) {
    switch (event.keyCode) {
        case 36: case 76: return @"enter";
        case 48: return @"tab";
        case 51: return @"backspace";
        case 53: return @"escape";
        default: break;
    }
    NSString *text = event.charactersIgnoringModifiers;
    if (text.length != 1) return nil;
    unichar key = [text characterAtIndex:0];
    switch (key) {
        case NSUpArrowFunctionKey: return @"arrow_up";
        case NSDownArrowFunctionKey: return @"arrow_down";
        case NSLeftArrowFunctionKey: return @"arrow_left";
        case NSRightArrowFunctionKey: return @"arrow_right";
        case NSDeleteFunctionKey: return @"delete";
        case NSInsertFunctionKey: return @"insert";
        case NSHomeFunctionKey: return @"home";
        case NSEndFunctionKey: return @"end";
        case NSPageUpFunctionKey: return @"page_up";
        case NSPageDownFunctionKey: return @"page_down";
        default: break;
    }
    if (key >= NSF1FunctionKey && key <= NSF12FunctionKey)
        return [NSString stringWithFormat:@"f%u", (unsigned int)(key - NSF1FunctionKey + 1)];
    return nil;
}

static NSDictionary *desktopControlDataset(DesktopBox *box) {
    NSMutableDictionary *dataset = [NSMutableDictionary dictionary];
    for (NSString *name in box.attrs) {
        if (![name hasPrefix:@"data-"]) continue;
        NSArray *parts = [[name substringFromIndex:5] componentsSeparatedByString:@"-"];
        NSMutableString *field = [parts.firstObject mutableCopy];
        for (NSUInteger i = 1; i < parts.count; i++) [field appendString:[parts[i] capitalizedString]];
        dataset[field] = box.attrs[name];
    }
    return dataset;
}

- (BOOL)routeKeyFromButton:(DesktopButton *)button event:(NSEvent *)event {
    DesktopBox *box = button.item;
    NSString *arrowMethod = box.attrs[@"data-clay-arrow-keydown"];
    NSEventModifierFlags arrowModifiers = NSEventModifierFlagShift | NSEventModifierFlagControl |
        NSEventModifierFlagOption | NSEventModifierFlagCommand;
    if (button.enabled && _controls[box.key] == button && !(event.modifierFlags & arrowModifiers) &&
        (event.keyCode == 125 || event.keyCode == 126) &&
        [self moveArrowGroupFrom:button forward:event.keyCode == 125]) return YES;
    NSString *enterMethod = box.attrs[@"data-clay-enter"];
    if (enterMethod.length && button.enabled && _controls[box.key] == button &&
        !(event.modifierFlags & arrowModifiers) && (event.keyCode == 36 || event.keyCode == 76)) {
        if (!event.isARepeat)
            [self dispatchDrawingAction:enterMethod from:box payload:@{@"dataset":desktopControlDataset(box)}];
        return YES;
    }
    if (arrowMethod.length && button.enabled && _controls[box.key] == button &&
        !(event.modifierFlags & arrowModifiers) && event.keyCode >= 123 && event.keyCode <= 126) {
        NSInteger direction = event.keyCode == 123 || event.keyCode == 126 ? -1 : 1;
        [self dispatchDrawingAction:arrowMethod from:box payload:@{@"direction":@(direction)}];
        return YES;
    }
    NSString *method = box.attrs[@"data-clay-keydown"];
    if (!button.enabled || !method.length || _controls[box.key] != button) return NO;
    NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (flags & NSEventModifierFlagCommand) return NO;
    if (event.keyCode == 53 && (flags & NSEventModifierFlagShift)) {
        [button.window makeFirstResponder:button.nextKeyView];
        return YES;
    }
    NSString *key = desktopTerminalKey(event);
    BOOL control = (flags & NSEventModifierFlagControl) != 0;
    BOOL option = (flags & NSEventModifierFlagOption) != 0;
    NSInteger mods = (flags & NSEventModifierFlagShift ? 1 : 0) | (control ? 2 : 0) | (option ? 4 : 0);
    if (!key && (control || option)) {
        NSString *base = event.charactersIgnoringModifiers.lowercaseString;
        if (base.length == 1 && [base characterAtIndex:0] >= 'a' && [base characterAtIndex:0] <= 'z')
            key = base;
    }
    if (key) {
        [self dispatchDrawingAction:method from:box payload:@{@"key":key, @"mods":@(mods)}];
    } else if (event.characters.length) {
        [self dispatchDrawingAction:method from:box payload:@{@"text":event.characters}];
    }
    return YES;
}

- (BOOL)routePasteFromButton:(DesktopButton *)button {
    DesktopBox *box = button.item;
    NSString *method = box.attrs[@"data-clay-keydown"];
    if (!button.enabled || !method.length || _controls[box.key] != button) return NO;
    NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (text.length) [self dispatchDrawingAction:method from:box payload:@{@"paste":text}];
    return YES;
}

- (void)dispatchControl:(NSControl *)control type:(NSString *)eventType value:(NSString *)value checked:(BOOL)checked {
    DesktopBox *box = controlBox(control);
    if (!_root || self.failureReason || !box || !control.enabled || _controls[box.key] != control) return;
    NSDictionary *edit = box.definition[@"edit"];
    NSString *method = edit ? edit[@"method"] : box.definition[@"action"];
    if (!method) return;
    NSDictionary *dataset = desktopControlDataset(box);
    NSMutableDictionary *payload = [@{@"type":eventType, @"dataset":dataset, @"target_dataset":dataset,
        @"current_target_dataset":dataset} mutableCopy];
    if (edit) {
        [payload addEntriesFromDictionary:@{@"value":value, @"checked":@(checked), @"target_tag":@"input",
            @"current_target_tag":@"input", @"target_id":box.attrs[@"id"] ?: @"", @"current_target_id":box.attrs[@"id"] ?: @""}];
    }
    NSDictionary *entry = edit ?: box.definition;
    NSArray *args = nil;
    if ([entry[@"row_context"] boolValue]) args = [box.row.arguments arrayByAddingObject:payload];
    else if (edit || [entry[@"event_args"] intValue]) args = @[payload];
    @try {
        [box.owner.vm activate:method arguments:args payload:payload];
        [self enqueueEvents:box.owner];
    } @catch (NSException *e) {
        if (box.owner == _root) [self showFailure:e.reason];
        else [self reportComponentFailure:e.reason];
        return;
    }
    @try { [self refresh]; }
    @catch (NSException *e) { [self showFailure:e.reason]; }
}

- (void)showFailure:(NSString *)reason {
    _failureReason = [reason copy];
    [self syncTooltips:nil];
    NSLog(@"Mochi desktop: %@", reason);
    for (NSControl *control in _controls.allValues) control.enabled = NO;
    NSTextField *error = [NSTextField wrappingLabelWithString:reason];
    error.frame = self.bounds;
    error.drawsBackground = YES;
    error.backgroundColor = NSColor.windowBackgroundColor;
    [self addSubview:error];
}

- (void)setFrameSize:(NSSize)size {
    BOOL resized = !NSEqualSizes(self.frame.size, size);
    [super setFrameSize:size];
    if (resized) {
        @try { [self refresh]; }
        @catch (NSException *e) { [self showFailure:e.reason]; }
    }
}
// Snap each edge independently using the actual drawing target's transform.
static NSRect deviceAlignedRect(CGContextRef context, NSRect rect) {
    CGRect pixels = CGContextConvertRectToDeviceSpace(context, rect);
    CGFloat left = floor(CGRectGetMinX(pixels) + 0.5), right = floor(CGRectGetMaxX(pixels) + 0.5);
    CGFloat top = floor(CGRectGetMinY(pixels) + 0.5), bottom = floor(CGRectGetMaxY(pixels) + 0.5);
    return CGContextConvertRectToUserSpace(context, CGRectMake(left, top, right - left, bottom - top));
}

static void paintDesktopCommands(NSArray *commands, BOOL blinkHidden, NSValue *curvePointer, NSWindow *window) {
    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    NSString *focusedKey = controlBox(window.firstResponder).key;
    NSView *hovered = [window isKindOfClass:DesktopWindow.class] ? ((DesktopWindow *)window).hoveredControl : nil;
    NSString *hoveredKey = controlBox(hovered).key;
    for (NSDictionary *command in commands) {
        if (blinkHidden && [command[@"blink"] boolValue]) continue;
        NSString *focusKey = command[@"focus-key"];
        if (focusKey && ![focusKey isEqual:focusedKey]) continue;
        NSString *hoverKey = command[@"hover-key"];
        if (hoverKey && ![hoverKey isEqual:hoveredKey]) continue;
        DesktopBox *scaleRoot = command[@"scaleRoot"];
        if (scaleRoot) {
            NSRect frame = scaleRoot.frame;
            CGContextSaveGState(context);
            CGContextClipToRect(context, frame);
            CGContextTranslateCTM(context, frame.origin.x + scaleRoot.scaleOffset.x,
                                  frame.origin.y + scaleRoot.scaleOffset.y);
            CGContextScaleCTM(context, scaleRoot.scale, scaleRoot.scale);
            CGContextTranslateCTM(context, -frame.origin.x, -frame.origin.y);
        }
        if (command[@"rect"]) {
            [command[@"fill"] setFill];
            NSRect rect = deviceAlignedRect(context, [command[@"rect"] rectValue]);
            CGFloat radius = MIN([command[@"radius"] doubleValue], MIN(NSWidth(rect), NSHeight(rect)) / 2);
            if (radius > 0) [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
            else NSRectFill(rect);
        } else if (command[@"hatch"]) {
            NSRect rect = [command[@"hatch"] rectValue];
            CGFloat radius = [command[@"radius"] doubleValue];
            CGContextSaveGState(context);
            [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] addClip];
            NSBezierPath *lines = [NSBezierPath bezierPath];
            lines.lineWidth = 1.5;
            for (CGFloat x = NSMinX(rect) - NSHeight(rect); x < NSMaxX(rect); x += 10) {
                [lines moveToPoint:NSMakePoint(x, NSMaxY(rect))];
                [lines lineToPoint:NSMakePoint(x + NSHeight(rect), NSMinY(rect))];
            }
            [command[@"ink"] setStroke];
            [lines stroke];
            CGContextRestoreGState(context);
        } else if (command[@"outline"]) {
            NSRect rect = NSInsetRect(deviceAlignedRect(context, [command[@"outline"] rectValue]), 0.5, 0.5);
            CGFloat radius = [command[@"radius"] doubleValue];
            NSColor *ink = [command[@"outline-key"] isEqual:hoveredKey] ? command[@"hover-ink"] : command[@"ink"];
            [ink setStroke];
            NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
            path.lineWidth = 1;
            if ([command[@"dashed"] boolValue]) {
                CGFloat pattern[] = {6, 5};
                [path setLineDash:pattern count:2 phase:0];
                path.lineWidth = 1.5;
            }
            [path stroke];
        } else if (command[@"left-border"]) {
            NSRect rect = deviceAlignedRect(context, [command[@"left-border"] rectValue]);
            CGFloat radius = MIN([command[@"radius"] doubleValue], MIN(NSWidth(rect), NSHeight(rect)) / 2);
            CGContextSaveGState(context);
            [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] addClip];
            [command[@"ink"] setFill];
            NSRectFill(NSMakeRect(NSMinX(rect), NSMinY(rect), MIN(3, NSWidth(rect)), NSHeight(rect)));
            CGContextRestoreGState(context);
        } else if (command[@"symbol"]) {
            NSRect bounds = [command[@"bounds"] rectValue];
            NSImage *image = command[@"symbol"];
            if (!NSIsEmptyRect(bounds) && image.size.width > 0 && image.size.height > 0) {
                CGFloat ratio = MIN(NSWidth(bounds) / image.size.width, NSHeight(bounds) / image.size.height);
                NSSize size = NSMakeSize(image.size.width * ratio, image.size.height * ratio);
                NSRect frame = NSMakeRect(NSMidX(bounds) - size.width / 2, NSMidY(bounds) - size.height / 2,
                                          size.width, size.height);
                NSColor *tint = command[@"tint"];
                BOOL tinted = tint.alphaComponent > 0;
                if (tinted) {
                    CGContextSaveGState(context);
                    CGContextClipToRect(context, frame);
                    CGContextBeginTransparencyLayer(context, NULL);
                }
                [image drawInRect:frame fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                         fraction:1 respectFlipped:YES hints:nil];
                if (tinted) {
                    [tint setFill];
                    NSRectFillUsingOperation(frame, NSCompositingOperationSourceAtop);
                    CGContextEndTransparencyLayer(context);
                    CGContextRestoreGState(context);
                }
            }
        } else if (command[@"grid"]) {
            NSRect area = [command[@"grid"] rectValue];
            CGRect visible = CGRectIntersection(area, CGContextGetClipBoundingBox(context));
            if (CGRectIsEmpty(visible)) {
                if (scaleRoot) CGContextRestoreGState(context);
                continue;
            }
            CGFloat x0 = NSMinX(area) + 10;
            CGFloat y0 = NSMinY(area) + 10;
            CGContextSaveGState(context);
            CGContextClipToRect(context, area);
            [command[@"ink"] setFill];
            CGContextBeginPath(context);
            for (CGFloat y = y0 + 20 * MAX(0, floor((CGRectGetMinY(visible) - y0) / 20)); y < CGRectGetMaxY(visible); y += 20) {
                for (CGFloat x = x0 + 20 * MAX(0, floor((CGRectGetMinX(visible) - x0) / 20)); x < CGRectGetMaxX(visible); x += 20) {
                    CGContextAddEllipseInRect(context, CGRectMake(x - 1, y - 1, 2, 2));
                }
            }
            CGContextFillPath(context);
            CGContextRestoreGState(context);
        } else if (command[@"overview"]) {
            NSRect frame = [command[@"overview"] rectValue];
            NSColor *ink = command[@"ink"];
            CGContextSaveGState(context);
            NSRect clip = [command[@"clip"] rectValue];
            CGFloat radius = [command[@"radius"] doubleValue];
            if (radius > 0)
                [[NSBezierPath bezierPathWithRoundedRect:clip xRadius:radius yRadius:radius] addClip];
            else
                CGContextClipToRect(context, clip);
            [[ink colorWithAlphaComponent:0.08] setFill];
            NSRectFillUsingOperation(frame, NSCompositingOperationSourceOver);
            [ink setStroke];
            NSBezierPath *path = [NSBezierPath bezierPathWithRect:frame];
            path.lineWidth = 1.5;
            [path stroke];
            CGContextRestoreGState(context);
        } else if (command[@"curve"]) {
            NSArray<NSNumber *> *p = command[@"curve"];
            NSPoint origin = [command[@"origin"] pointValue];
            NSPoint end = NSMakePoint(origin.x + p[6].doubleValue, origin.y + p[7].doubleValue);
            NSPoint second = NSMakePoint(origin.x + p[4].doubleValue, origin.y + p[5].doubleValue);
            NSPoint pointer = curvePointer.pointValue;
            if ([command[@"pointer"] boolValue] && curvePointer && scaleRoot && NSPointInRect(pointer, scaleRoot.frame)) {
                NSPoint cameraOrigin = scaleRoot.frame.origin;
                end = NSMakePoint(cameraOrigin.x + (pointer.x - cameraOrigin.x - scaleRoot.scaleOffset.x) / scaleRoot.scale,
                                  cameraOrigin.y + (pointer.y - cameraOrigin.y - scaleRoot.scaleOffset.y) / scaleRoot.scale);
                second = NSMakePoint(end.x + p[4].doubleValue - p[6].doubleValue,
                                     end.y + p[5].doubleValue - p[7].doubleValue);
            }
            NSBezierPath *path = [NSBezierPath bezierPath];
            [path moveToPoint:NSMakePoint(origin.x + p[0].doubleValue, origin.y + p[1].doubleValue)];
            [path curveToPoint:end controlPoint1:NSMakePoint(origin.x + p[2].doubleValue, origin.y + p[3].doubleValue)
                 controlPoint2:second];
            if ([command[@"dashed"] boolValue]) {
                CGFloat dash[] = {6, 5};
                [path setLineDash:dash count:2 phase:0];
            }
            [command[@"ink"] setStroke];
            path.lineWidth = [command[@"width"] doubleValue];
            [path stroke];
            if ([command[@"arrow"] boolValue]) {
                NSPoint tip = end;
                CGFloat dx = tip.x - second.x;
                CGFloat dy = tip.y - second.y;
                CGFloat length = hypot(dx, dy);
                if (length > 0) {
                    dx /= length;
                    dy /= length;
                    NSPoint base = NSMakePoint(tip.x - 6 * dx, tip.y - 6 * dy);
                    NSBezierPath *arrow = [NSBezierPath bezierPath];
                    [arrow moveToPoint:tip];
                    [arrow lineToPoint:NSMakePoint(base.x - 3 * dy, base.y + 3 * dx)];
                    [arrow lineToPoint:NSMakePoint(base.x + 3 * dy, base.y - 3 * dx)];
                    [arrow closePath];
                    [command[@"ink"] setFill];
                    [arrow fill];
                }
            }
        } else {
            NSPoint point = [command[@"point"] pointValue];
            CGContextSaveGState(context);
            CGContextTranslateCTM(context, point.x, point.y);
            CGContextScaleCTM(context, 1, -1);
            CGContextSetTextMatrix(context, CGAffineTransformIdentity);
            CGContextSetTextPosition(context, 0, 0);
            CTLineDraw((__bridge CTLineRef)command[@"line"], context);
            CGContextRestoreGState(context);
        }
        if (scaleRoot) CGContextRestoreGState(context);
    }
}

- (void)drawRect:(NSRect)dirty {
    [(_program.scene[@"window"] ? NSColor.whiteColor : NSColor.windowBackgroundColor) setFill];
    NSRectFill(dirty);
    paintDesktopCommands(_commands, _paintBlinkHidden, _curvePointer, self.window);
    if (!NSIsEmptyRect(_moveOutline)) {
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(_moveClip);
        [NSColor.controlAccentColor setStroke];
        NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:_moveOutline xRadius:9 yRadius:9];
        outline.lineWidth = 2;
        [outline stroke];
        [NSGraphicsContext restoreGraphicsState];
    }
}

- (void)close {
    DesktopVM *vm = _root.vm;
    _root = nil;
    _panCameras = nil;
    for (NSTimer *timer in _refreshTimers.allValues) [timer invalidate];
    _refreshTimers = nil;
    _refreshTimerSettings = nil;
    [_paintBlinkTimer invalidate];
    _paintBlinkTimer = nil;
    _paintBlinkHidden = NO;
    [_pendingEvents removeAllObjects];
    [_pendingFocus removeAllObjects];
    self.window.initialFirstResponder = nil;
    for (NSControl *control in _controls.allValues) detachControl(control);
    _labelTargets = nil;
    [self syncTooltips:nil];
    [_controls removeAllObjects];
    _rowLists = nil;
    for (NSScrollView *scroll in _verticalOrder) [scroll removeFromSuperview];
    _verticalViews = nil;
    _verticalOrder = nil;
    for (NSScrollView *scroll in _horizontalOrder) [scroll removeFromSuperview];
    _horizontalViews = nil;
    _horizontalOrder = nil;
    _horizontalScrollView = nil;
    [_foregroundView removeFromSuperview];
    _foregroundView = nil;
    _accessibles = nil;
    for (DesktopLabel *label in _labels.allValues) {
        label.accessibilityParent = nil;
        label.owner = nil;
    }
    _labels = nil;
    _commands = nil;
#ifdef MOCHI_DESKTOP_CAPTURE
    _observedBoxes = nil;
#endif
    [self disposeChildrenExcept:nil];
    @try { [vm close]; }
    @finally { [_program.storage drain]; }
}
@end
