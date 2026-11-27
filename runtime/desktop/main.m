#import "Native.h"
#include <errno.h>
#include <poll.h>
#include <unistd.h>

static NSInteger readBackendPort(NSFileHandle *output, NSString *prefix, NSTask *backend) {
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 10;
    NSMutableData *buffer = [NSMutableData data];
    NSData *newline = [@"\n" dataUsingEncoding:NSUTF8StringEncoding];
    struct pollfd descriptor = {.fd = output.fileDescriptor, .events = POLLIN};
    while (backend.running && NSProcessInfo.processInfo.systemUptime < deadline) {
        int available = poll(&descriptor, 1, 100);
        if (available < 0 && errno == EINTR) continue;
        if (available < 0) break;
        if (available == 0) continue;
        uint8_t chunk[4096];
        ssize_t length = read(descriptor.fd, chunk, sizeof(chunk));
        if (length <= 0) break;
        [buffer appendBytes:chunk length:(NSUInteger)length];
        while (buffer.length) {
            NSRange lineEnd = [buffer rangeOfData:newline options:0 range:NSMakeRange(0, buffer.length)];
            if (lineEnd.location == NSNotFound) break;
            NSString *line = [[NSString alloc] initWithBytes:buffer.bytes length:lineEnd.location encoding:NSUTF8StringEncoding];
            [buffer replaceBytesInRange:NSMakeRange(0, NSMaxRange(lineEnd)) withBytes:NULL length:0];
            if (![line hasPrefix:prefix]) continue;
            NSScanner *scanner = [NSScanner scannerWithString:[line substringFromIndex:prefix.length]];
            NSInteger port;
            if ([scanner scanInteger:&port] && scanner.isAtEnd && port > 0 && port <= 65535) return port;
            return 0;
        }
        if (buffer.length > 65536) break;
    }
    return 0;
}

@interface DesktopApp : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic) BOOL verifyLaunch;
@property(nonatomic, strong) NSTask *backend;
@property(nonatomic, strong) NSFileHandle *backendInput;
@property(nonatomic, strong) NSFileHandle *backendOutput;
@property(nonatomic) BOOL stopping;
@end
@implementation DesktopApp
- (void)startBackend {
    NSDictionary *settings = [NSBundle.mainBundle objectForInfoDictionaryKey:@"MochiDesktopBackend"];
    if (!settings || self.verifyLaunch) return;
    NSString *name = settings[@"executable"];
    NSString *prefix = settings[@"readiness_prefix"];
    if (![name isKindOfClass:NSString.class] || !name.length || ![name.lastPathComponent isEqual:name]
        || [name hasPrefix:@"."] || ![prefix isKindOfClass:NSString.class] || !prefix.length)
        DesktopFailure(@"Invalid bundled server settings");
    NSURL *directory = [NSBundle.mainBundle.executableURL URLByDeletingLastPathComponent];
    NSPipe *input = [NSPipe pipe];
    NSPipe *output = [NSPipe pipe];
    NSTask *backend = [NSTask new];
    backend.executableURL = [directory URLByAppendingPathComponent:name];
    backend.arguments = settings[@"arguments"] ?: @[];
    backend.standardInput = input;
    backend.standardOutput = output;
    NSError *error = nil;
    if (![backend launchAndReturnError:&error]) DesktopFailure(error.localizedDescription);
    self.backend = backend;
    self.backendInput = input.fileHandleForWriting;
    self.backendOutput = output.fileHandleForReading;
    NSInteger port = readBackendPort(self.backendOutput, prefix, backend);
    if (!port || !backend.running) DesktopFailure(@"The bundled server did not become ready");
    self.backendOutput.readabilityHandler = ^(NSFileHandle *handle) {
        if (!handle.availableData.length) handle.readabilityHandler = nil;
    };
    NSString *origin = [NSString stringWithFormat:@"http://127.0.0.1:%ld", (long)port];
    DesktopConfigureAPI(origin, settings[@"session_meta"], settings[@"session_header"]);
    __weak DesktopApp *weakSelf = self;
    backend.terminationHandler = ^(NSTask *task) {
        dispatch_async(dispatch_get_main_queue(), ^{
            DesktopApp *app = weakSelf;
            if (!app || app.stopping) return;
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"The local server stopped";
            alert.informativeText = @"Quit and reopen this app to restart the server.";
            [alert runModal];
            [NSApp terminate:nil];
        });
    };
}
- (void)stopBackend {
    self.stopping = YES;
    [self.backendInput closeFile];
    self.backendInput = nil;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 8;
    while (self.backend.running && NSProcessInfo.processInfo.systemUptime < deadline)
        [NSThread sleepForTimeInterval:0.05];
    if (self.backend.running) [self.backend terminate];
    self.backendOutput.readabilityHandler = nil;
    [self.backendOutput closeFile];
    self.backendOutput = nil;
    self.backend = nil;
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    @try {
        [self startBackend];
        DesktopView *view = [[DesktopView alloc] initWithResources:NSBundle.mainBundle.resourceURL];
        self.window = [[DesktopWindow alloc] initWithContentRect:view.frame
                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                            backing:NSBackingStoreBuffered defer:NO];
        self.window.title = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"];
        self.window.minSize = NSMakeSize(220, 180);
        self.window.delegate = self;
        self.window.releasedWhenClosed = NO;
        self.window.autorecalculatesKeyViewLoop = NO;
        self.window.contentView = view;
        [self.window center];
        [self.window makeKeyAndOrderFront:nil];
        if (self.verifyLaunch) {
            [self.window display];
            [NSApp terminate:nil];
            return;
        }
        [NSApp activateIgnoringOtherApps:YES];
    } @catch (NSException *e) {
        [self stopBackend];
        fprintf(stderr, "Mochi desktop: %s\n", e.reason.UTF8String);
        exit(1);
    }
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }
- (void)applicationWillTerminate:(NSNotification *)n {
    [(DesktopView *)self.window.contentView close];
    [self stopBackend];
}
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (DesktopPrintToolchainInfo(argc, argv)) return 0;
        BOOL verify = argc == 2 && strcmp(argv[1], "--mochi-verify-app") == 0;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:(verify ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular)];
        NSMenu *menu = [NSMenu new];
        NSMenuItem *app = [menu addItemWithTitle:@"" action:nil keyEquivalent:@""];
        app.submenu = [NSMenu new];
        [app.submenu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
        DesktopInstallEditMenu(menu);
        NSApp.mainMenu = menu;
        DesktopApp *delegate = [DesktopApp new];
        delegate.verifyLaunch = verify;
        NSApp.delegate = delegate;
        [NSApp run];
        (void)delegate.window;
    }
    return 0;
}
