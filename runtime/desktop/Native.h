#import <AppKit/AppKit.h>

#include <mochi_native.h>

#define MOCHI_DESKTOP_NATIVE_ABI 3
#define MOCHI_DESKTOP_SCENE_SCHEMA 10
#if MOCHI_NATIVE_ABI_VERSION != MOCHI_DESKTOP_NATIVE_ABI
#error "Mochi desktop requires native GVM ABI version 3"
#endif

void mochi_clay_init(void);
void mochi_clay_begin(float width);
void mochi_clay_open_box(int node, int column, int stretch, float width, float width_fraction, float max_width, float height, float max_height, int grow_height, int scroll,
                        int left, int right, int top, int bottom, int gap, int center, int absolute, int bottom_anchor,
                        float x, float y);
void mochi_clay_close_box(void);
char *mochi_clay_string_buffer(void);
int mochi_clay_string_capacity(void);
void mochi_clay_text_leaf(int offset, int length, int font, int line_height, int wrap_hyphens);
float mochi_clay_end(void);
void mochi_clay_bounds(int node, float bounds[4]);
float mochi_clay_content_width(int node);
float mochi_clay_content_height(int node);
void mochi_clay_paint(void);

BOOL DesktopPrintToolchainInfo(int argc, const char **argv);
void DesktopInstallEditMenu(NSMenu *mainMenu);
void DesktopConfigureAPI(NSString *origin, NSString *sessionMeta, NSString *sessionHeader);
void DesktopObserveDownloads(void (^observer)(NSString *, NSData *));
void DesktopFailure(NSString *reason) __attribute__((noreturn));
NSDictionary<NSNumber *, NSString *> *DesktopApplyPatches(
    NSDictionary *scene, NSString *method, NSDictionary<NSNumber *, NSString *> *current,
    MochiNativePatches patches);

NSDictionary *DesktopProps(NSDictionary *scene, NSDictionary *previous, NSDictionary *attributes);
void DesktopValidateChildEvent(NSDictionary *scene, NSString *method, NSString *name, NSDictionary *payload);

@class DesktopVM, DesktopView;

@interface DesktopWindow : NSWindow
@end

@interface DesktopStorage : NSObject
- (instancetype)initWithIdentity:(NSString *)identity directory:(NSURL *)directory;
- (void)restoreMirror;
- (NSString *)applyEffect:(NSDictionary *)effect from:(DesktopVM *)vm;
- (void)removeSubscriptions:(DesktopVM *)vm;
- (void)drain;
@end

@interface DesktopProgram : NSObject
@property(nonatomic, readonly) NSURL *resources;
@property(nonatomic, readonly) DesktopStorage *storage;
@property(nonatomic, readonly) NSDictionary *scene;
- (instancetype)initWithResources:(NSURL *)resources;
@end

@interface DesktopVM : NSObject
@property(nonatomic, readonly) NSDictionary *scene;
@property(nonatomic, readonly) NSDictionary<NSNumber *, NSString *> *values;
@property(nonatomic, weak) DesktopView *hostView;
- (instancetype)initWithProgram:(DesktopProgram *)program;
- (instancetype)initWithScene:(NSDictionary *)scene attributes:(NSDictionary *)attributes;
- (instancetype)initWithScene:(NSDictionary *)scene attributes:(NSDictionary *)attributes storage:(DesktopStorage *)storage;
- (NSArray<NSString *> *)takeHostErrors;
- (void)deliverStorage:(NSString *)callback payload:(NSDictionary *)payload;
- (void)reportHostError:(NSString *)reason;
- (void)updateAttributes:(NSDictionary *)attributes;
- (NSArray<NSDictionary *> *)takeEvents;
- (NSArray<NSString *> *)takeFocusRequests;
- (void)activate:(NSString *)method arguments:(NSArray *)args payload:(NSDictionary *)payload;
- (void)close;
@end

@interface DesktopView : NSView
#ifdef MOCHI_DESKTOP_CAPTURE
@property(nonatomic, readonly) NSArray<NSDictionary *> *layoutObservations;
@property(nonatomic, readonly) NSDictionary *scrollObservation;
#endif
@property(nonatomic, readonly) NSString *failureReason;
- (instancetype)initWithResources:(NSURL *)resources;
- (instancetype)initWithProgram:(DesktopProgram *)program;
- (instancetype)initWithProgram:(DesktopProgram *)program attributes:(NSDictionary *)attributes
                    diagnostics:(void (^)(NSString *))diagnostics;
- (void)storageUpdated:(DesktopVM *)vm;
- (void)reportComponentFailure:(NSString *)reason;
- (NSDictionary *)attributesForAccessibilityElement:(id)element;
- (NSArray<NSDictionary *> *)componentAncestorsForAccessibilityElement:(id)element;
- (void)close;
@end
