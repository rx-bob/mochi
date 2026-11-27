#import "Native.h"
#import "mochi_capacity_profile.h"
#import <CommonCrypto/CommonDigest.h>

void DesktopFailure(NSString *reason) {
    @throw [NSException exceptionWithName:@"MochiDesktopError" reason:reason userInfo:nil];
}

static void (^desktopDownloadObserver)(NSString *, NSData *);
static BOOL desktopDownloadPending;

static NSUInteger desktopJSONFetchLimit(void) {
    return MIN(98304, (MOCHI_FETCH_CAPACITY * 3UL) / 4);
}

void DesktopObserveDownloads(void (^observer)(NSString *, NSData *)) {
    desktopDownloadObserver = [observer copy];
}

static BOOL desktopValidDownloadName(NSString *name) {
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:@"/:\\"];
    return name.length && ![name isEqual:@"."] && ![name isEqual:@".."] &&
        [name rangeOfCharacterFromSet:invalid].location == NSNotFound &&
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

static const char *desktopSaveData(NSString *name, NSData *data) {
    NSWindow *window = NSApp.keyWindow ?: NSApp.mainWindow;
    if (!window) {
        for (NSWindow *candidate in NSApp.orderedWindows) {
            if (candidate.isVisible && [candidate.contentView isKindOfClass:DesktopView.class]) {
                window = candidate;
                break;
            }
        }
    }
    if (desktopDownloadObserver) {
        desktopDownloadObserver(name, data);
        return NULL;
    }
    if (desktopDownloadPending || !window || window.attachedSheet)
        return "download: no available desktop window for the Save dialog";
    desktopDownloadPending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!window.isVisible || window.attachedSheet) {
            desktopDownloadPending = NO;
            return;
        }
        NSSavePanel *panel = [NSSavePanel savePanel];
        panel.nameFieldStringValue = name;
        [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
            desktopDownloadPending = NO;
            if (response != NSModalResponseOK) return;
            NSError *writeError = nil;
            if (![data writeToURL:panel.URL options:NSDataWritingAtomic error:&writeError])
                [NSApp presentError:writeError];
        }];
    });
    return NULL;
}

int mochi_desktop_download(const char *filename, size_t filenameLength,
                           const uint8_t *const *parts, const size_t *lengths,
                           size_t count, char *error, size_t errorCapacity) {
    NSString *name = [[NSString alloc] initWithBytes:filename length:filenameLength encoding:NSUTF8StringEncoding];
    const char *failure = desktopValidDownloadName(name) ? NULL :
        "download: expected a file name without path separators or control characters";
    size_t total = 0;
    for (size_t index = 0; !failure && index < count; index++) {
        if (lengths[index] > 1024 * 1024 - total) failure = "download: exceeds desktop's 1 MiB file limit";
        else total += lengths[index];
    }
    if (!failure) {
        NSMutableData *data = [NSMutableData dataWithCapacity:total];
        for (size_t index = 0; index < count; index++)
            if (lengths[index]) [data appendBytes:parts[index] length:lengths[index]];
        failure = desktopSaveData(name, data);
    }
    if (!failure) return 0;
    if (errorCapacity) strlcpy(error, failure, errorCapacity);
    return -1;
}

BOOL DesktopPrintToolchainInfo(int argc, const char **argv) {
    if (argc != 2 || strcmp(argv[1], "--mochi-toolchain-info") != 0) return NO;
#if defined(__arm64__)
    NSString *architecture = @"arm64";
#elif defined(__x86_64__)
    NSString *architecture = @"x86_64";
#else
#error "Mochi desktop has no toolchain definition for this CPU"
#endif
    NSData *info = [NSJSONSerialization dataWithJSONObject:@{
        @"platform":@"macos", @"target":@"desktop", @"architecture":architecture,
        @"scene_schema":@(MOCHI_DESKTOP_SCENE_SCHEMA), @"native_abi":@(mochi_native_abi_version()),
        @"capacity_fingerprint":@(mochi_native_capacity_fingerprint())
    } options:0 error:NULL];
    fwrite(info.bytes, 1, info.length, stdout);
    putchar('\n');
    return YES;
}

static MochiNativeBytes bytes(NSData *data) {
    return (MochiNativeBytes){data.bytes, data.length};
}

static void failIn(NSDictionary *scene, NSString *method, NSString *detail) {
    NSNumber *line = scene[@"methods"][method];
    DesktopFailure([NSString stringWithFormat:@"%@:%@ (%@, %@): %@", scene[@"source"] ?: @"scene.json",
                    line ?: @1, scene[@"class"] ?: @"unknown component", method, detail]);
}

static void vmFailure(NSDictionary *scene, NSString *method) {
    MochiNativeBytes error = mochi_native_error();
    NSString *detail = [[NSString alloc] initWithBytes:error.data length:error.length encoding:NSUTF8StringEncoding];
    failIn(scene, method, detail.length ? detail : @"VM operation failed");
}

NSDictionary<NSNumber *, NSString *> *DesktopApplyPatches(
    NSDictionary *scene, NSString *method, NSDictionary<NSNumber *, NSString *> *current,
    MochiNativePatches patches) {
    NSMutableDictionary *pending = [current mutableCopy];
    MochiNativeBytes remaining = patches.bytes;
    for (size_t i = 0; i < patches.count; i++) {
        uint16_t key;
        MochiNativeBytes value;
        if (mochi_native_patch_next(&remaining, &key, &value) != 1)
            failIn(scene, method, @"truncated VM patch record");
        NSString *text = [[NSString alloc] initWithBytes:value.data length:value.length encoding:NSUTF8StringEncoding];
        if (!text) failIn(scene, method, @"invalid UTF-8 in VM patch record");
        pending[@(key)] = text;
    }
    if (remaining.length) failIn(scene, method, @"trailing bytes in VM patch batch");
    return [pending copy];
}

static NSArray<NSDictionary *> *takeEffects(NSDictionary *scene, NSString *method) {
    MochiNativeBytes pending = mochi_native_take_effects();
    if (!pending.length) return @[];
    NSString *wire = [[NSString alloc] initWithBytes:pending.data length:pending.length encoding:NSUTF8StringEncoding];
    if (!wire) failIn(scene, method, @"invalid UTF-8 in native effect batch");
    NSMutableArray *effects = [NSMutableArray array];
    for (NSString *line in [wire componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        // Storage's shared wire already escapes LF, CR and TAB. Escape its
        // remaining raw control bytes for native JSON without changing WASM.
        NSMutableString *json = [line mutableCopy];
        for (NSUInteger i = line.length; i > 0; i--) {
            unichar c = [line characterAtIndex:i - 1];
            if (c < 32) [json replaceCharactersInRange:NSMakeRange(i - 1, 1) withString:[NSString stringWithFormat:@"\\u%04x", c]];
        }
        id entry = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if (![entry isKindOfClass:NSDictionary.class]) failIn(scene, method, @"invalid native effect record");
        [effects addObject:entry];
    }
    return effects;
}

static NSURL *storageDirectory(void) {
    NSString *override = NSProcessInfo.processInfo.environment[@"MOCHI_DESKTOP_STORAGE_DIR"];
    if (override.length) return [NSURL fileURLWithPath:override isDirectory:YES];
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:@"Mochi/Storage" isDirectory:YES];
}

@implementation DesktopProgram

- (instancetype)initWithResources:(NSURL *)resources {
    if (!(self = [super init])) return nil;
    _resources = resources;
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfURL:[resources URLByAppendingPathComponent:@"scene.json"]
                                        options:0 error:&error];
    if (!data) DesktopFailure(error.localizedDescription);
    id scene = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (![scene isKindOfClass:NSDictionary.class]) DesktopFailure(@"Invalid desktop scene");
    _scene = scene;
    NSDictionary *root = _scene[@"components"][_scene[@"root"] ?: @""] ?: _scene;
    if (![_scene[@"version"] isEqual:@(MOCHI_DESKTOP_SCENE_SCHEMA)]) failIn(root, @"initialize", @"unsupported desktop scene version");
    if (mochi_native_abi_version() != MOCHI_DESKTOP_NATIVE_ABI)
        failIn(root, @"initialize", @"incompatible native GVM ABI version");
    id fingerprint = _scene[@"capacity"];
    NSString *runtimeFingerprint = @(mochi_native_capacity_fingerprint());
    if (![fingerprint isEqual:runtimeFingerprint])
        failIn(root, @"initialize", [NSString stringWithFormat:@"capacity profile mismatch (scene %@, VM %@)",
                                       fingerprint ?: @"missing", runtimeFingerprint]);
    if (mochi_native_open() != 0) vmFailure(root, @"initialize");
    mochi_native_enable_fetch();
    if ([_scene[@"storage"] boolValue]) {
        NSString *identity = _scene[@"app_id"];
        if (![identity isKindOfClass:NSString.class] || !identity.length) failIn(root, @"initialize", @"missing storage app identity");
        static NSString *activeIdentity;
        static NSURL *activeDirectory;
        static DesktopStorage *activeStorage;
        NSURL *directory = storageDirectory();
        if (activeStorage && (![identity isEqual:activeIdentity] ||
            (directory != activeDirectory && ![directory isEqual:activeDirectory])))
            failIn(root, @"initialize", @"the native VM already owns a different app storage");
        if (!activeStorage) {
            activeStorage = [[DesktopStorage alloc] initWithIdentity:identity directory:directory];
            activeIdentity = [identity copy];
            activeDirectory = directory;
        }
        _storage = activeStorage;
    }
    // The bridge owns a process-wide VM. Content-identical packages are
    // already loaded when another view or bundle uses the same Ruby package.
    static NSMutableSet<NSData *> *loaded;
    if (!loaded) loaded = [NSMutableSet set];
    for (NSString *file in _scene[@"packages"]) {
        NSData *body = [NSData dataWithContentsOfURL:[resources URLByAppendingPathComponent:file]];
        if (!body || body.length > INT32_MAX - 10)
            failIn(root, file, @"cannot read bytecode");
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(body.bytes, (CC_LONG)body.length, digest);
        NSData *identity = [NSData dataWithBytes:digest length:sizeof(digest)];
        if ([loaded containsObject:identity]) continue;
        char prefix[10] = "RITE0400";

        NSUInteger size = body.length + 10;
        prefix[8] = (char)(size >> 24);
        prefix[9] = (char)(size >> 16);
        NSMutableData *irep __attribute__((objc_precise_lifetime)) =
            [NSMutableData dataWithBytes:prefix length:10];
        [irep appendData:body];
        if (mochi_native_load(bytes(irep)) != 0) {
            [_storage restoreMirror];
            vmFailure(root, file);
        }
        if (mochi_native_take_fetch().length) failIn(root, file, @"fetch requires a mounted component");
        NSArray *effects = takeEffects(root, file);
        for (NSDictionary *entry in effects) {
            NSString *error = [_storage applyEffect:entry from:nil];
            if (error) NSLog(@"Mochi desktop: %@ storage: %@", file, error);
        }
        if (effects.count) [_storage restoreMirror];
        [loaded addObject:identity];
    }
    return self;
}
@end

@interface DesktopFetchDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation DesktopFetchDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}
@end

static NSURLSession *desktopFetchSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.HTTPShouldSetCookies = NO;
        configuration.URLCredentialStorage = nil;
        configuration.URLCache = nil;
        configuration.timeoutIntervalForResource = 10;
        session = [NSURLSession sessionWithConfiguration:configuration delegate:[DesktopFetchDelegate new] delegateQueue:nil];
    });
    return session;
}

static NSString *desktopAPIOrigin;
static NSString *desktopAPISessionMeta;
static NSString *desktopAPISessionHeader;

void DesktopConfigureAPI(NSString *origin, NSString *sessionMeta, NSString *sessionHeader) {
    desktopAPIOrigin = [origin copy];
    desktopAPISessionMeta = [sessionMeta copy];
    desktopAPISessionHeader = [sessionHeader copy];
}

static NSURL *desktopFetchURL(NSString *path) {
    NSString *origin = desktopAPIOrigin ?: NSProcessInfo.processInfo.environment[@"MOCHI_DESKTOP_API_ORIGIN"];
    NSURLComponents *base = [NSURLComponents componentsWithString:origin ?: @""];
    if (![@[@"127.0.0.1", @"localhost", @"[::1]", @"::1"] containsObject:base.host ?: @""] ||
        ![base.scheme isEqual:@"http"] || base.user || base.password || base.query || base.fragment ||
        (base.path.length && ![base.path isEqual:@"/"])) return nil;
    if (![path hasPrefix:@"/"] || [path hasPrefix:@"//"]) return nil;
    NSURL *url = [NSURL URLWithString:path relativeToURL:base.URL].absoluteURL;
    if (![url.host isEqual:base.URL.host] || ![url.scheme isEqual:@"http"] ||
        (url.port != base.port && ![url.port isEqual:base.port]) || url.user || url.password) return nil;
    return url;
}

static NSString *desktopSessionToken(NSData *data) {
    NSString *name = desktopAPISessionMeta ?: NSProcessInfo.processInfo.environment[@"MOCHI_DESKTOP_SESSION_META"];
    if (!name.length || data.length > 262144) return nil;
    NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!html) return nil;
    NSString *pattern = [NSString stringWithFormat:@"<meta name=\"%@\" content=\"([a-fA-F0-9]{32,128})\">",
        [NSRegularExpression escapedPatternForString:name]];
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
    return match ? [html substringWithRange:[match rangeAtIndex:1]] : nil;
}

@implementation DesktopVM {
    MochiNativeInstance _instance;
    NSDictionary<NSNumber *, NSString *> *_patches;
    NSDictionary *_attributes;
    NSMutableArray<NSDictionary *> *_events;
    NSMutableArray<NSString *> *_focusRequests;
    NSMutableArray<NSString *> *_hostErrors;
    NSString *_sessionToken;
    DesktopStorage *_storage;
    NSMutableDictionary<NSNumber *, NSURLSessionDataTask *> *_requests;
    NSData *_selectedJSON;
    NSString *_selectedJSONDigest;
    NSString *_selectedJSONName;
    NSOpenPanel *_jsonPanel;
    NSNumber *_jsonRequest;
    BOOL _closing;
}

- (NSDictionary *)values { return _patches; }

- (instancetype)initWithProgram:(DesktopProgram *)program {
    return [self initWithScene:program.scene[@"components"][program.scene[@"root"]] attributes:@{} storage:program.storage];
}

static NSData *jsonData(NSDictionary *scene, NSString *method, id value) {
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:value options:0 error:&error];
    if (!json) failIn(scene, method, error.localizedDescription);
    return json;
}

- (instancetype)initWithScene:(NSDictionary *)scene attributes:(NSDictionary *)attributes {
    return [self initWithScene:scene attributes:attributes storage:nil];
}

- (instancetype)initWithScene:(NSDictionary *)scene attributes:(NSDictionary *)attributes storage:(DesktopStorage *)storage {
    if (!(self = [super init])) return nil;
    _storage = storage;
    _hostErrors = [NSMutableArray array];
    _requests = [NSMutableDictionary dictionary];
    _scene = scene;
    if (!_scene) DesktopFailure(@"Missing desktop component descriptor");
    _events = [NSMutableArray array];
    _focusRequests = [NSMutableArray array];
    NSDictionary *props = DesktopProps(_scene, nil, attributes);
    NSString *name = _scene[@"class"];
    NSData *className __attribute__((objc_precise_lifetime)) = [name dataUsingEncoding:NSUTF8StringEncoding];
    int result;
    if ([_scene[@"props"] count]) {
        NSData *json __attribute__((objc_precise_lifetime)) = jsonData(_scene, @"initialize", props);
        result = mochi_native_mount_props(bytes(className), bytes(json), &_instance);
    } else {
        result = mochi_native_mount(bytes(className), &_instance);
    }
    if (result != 0) [self failedEntry:@"initialize"];
    BOOL ranMounted = NO;
    @try {
        NSDictionary *getters = _scene[@"getters"];
        for (NSString *key in getters) {
            NSScanner *scanner = [NSScanner scannerWithString:key];
            unsigned long long idValue;
            if (![scanner scanUnsignedLongLong:&idValue] || !scanner.isAtEnd || idValue > UINT16_MAX)
                failIn(_scene, @"initialize", [@"invalid binding ID " stringByAppendingString:key]);
            NSString *getter = getters[key];
            NSData *getterName __attribute__((objc_precise_lifetime)) = [getter dataUsingEncoding:NSUTF8StringEncoding];
            if (mochi_native_bind(_instance, (uint16_t)idValue, bytes(getterName)) != 0)
                [self failedEntry:getter];
        }
        ranMounted = YES;
        [self lifecycle:@"mounted"];
        _patches = @{};
        [self flush:@"initialize"];
        _attributes = [attributes copy];
    } @catch (NSException *e) {
        mochi_native_take_effects();
        mochi_native_take_fetch();
        [_storage restoreMirror];
        _closing = YES;
        if (ranMounted) {
            @try { [self lifecycle:@"unmounted"]; [self consumeEffects:@"unmounted"]; }
            @catch (NSException *cleanupError) { NSLog(@"Mochi desktop: %@", cleanupError.reason); }
        }
        [self releaseInstance];
        @throw;
    }
    return self;
}

- (void)releaseInstance {
    for (NSURLSessionDataTask *task in _requests.allValues) [task cancel];
    [_requests removeAllObjects];
    MochiNativeInstance instance = _instance;
    _instance = 0;
    if (instance) {
        [_storage removeSubscriptions:self];
        mochi_native_unmount(instance);
        mochi_native_take_effects();
        mochi_native_take_fetch();
    }
}

- (void)dealloc {
    [self releaseInstance];
}

- (void)failedEntry:(NSString *)method {
    // The shared Ruby API updates an optimistic mirror within a running entry.
    // A rejected entry has discarded its outbox, so restore the durable view.
    [_storage restoreMirror];
    vmFailure(_scene, method);
}

- (void)flush:(NSString *)method {
    // Commit completed Ruby effects before evaluating binding getters.
    [self consumeEffects:method];
    MochiNativePatches patches;
    if (mochi_native_flush(_instance, &patches) != 0) [self failedEntry:method];
    @try {
        _patches = DesktopApplyPatches(_scene, method, _patches, patches);
    } @catch (NSException *error) {
        mochi_native_take_effects();
        mochi_native_take_fetch();
        [_storage restoreMirror];
        @throw;
    }
    [self consumeEffects:method];
}

- (void)consumeEffects:(NSString *)method {
    NSArray *effects;
    MochiNativeBytes pending = mochi_native_take_fetch();
    NSData *fetch = pending.length ? [NSData dataWithBytes:pending.data length:pending.length] : nil;
    @try { effects = takeEffects(_scene, method); }
    @catch (NSException *error) { [_storage restoreMirror]; @throw; }
    NSString *ownHandle = [NSString stringWithFormat:@"%llu", (unsigned long long)_instance];
    BOOL mutatedStorage = NO;
    for (NSDictionary *entry in effects) {
        NSString *kind = entry[@"__host"];
        if ([kind isEqual:@"focus"]) {
            if (![entry[@"instance"] isEqual:ownHandle] || ![entry[@"name"] isKindOfClass:NSString.class] ||
                ![entry[@"name"] length]) failIn(_scene, method, @"invalid native focus request");
            if (!_closing) [_focusRequests addObject:entry[@"name"]];
            continue;
        }
        if (kind) {
            if (!_storage || ![entry[@"key"] isKindOfClass:NSString.class])
                failIn(_scene, method, @"invalid native storage record");
            BOOL subscribing = [kind isEqual:@"storage_subscribe"];
            if (subscribing && (![entry[@"instance"] isEqual:ownHandle] ||
                                ![entry[@"callback"] isKindOfClass:NSString.class]))
                failIn(_scene, method, @"invalid native storage subscriber");
            if ([kind isEqual:@"storage_set"] && ![entry[@"value"] isKindOfClass:NSString.class])
                failIn(_scene, method, @"invalid native storage value");
            mutatedStorage |= !subscribing;
            NSString *error = [_storage applyEffect:entry from:_closing ? nil : self];
            if (error) {
                NSNumber *line = _scene[@"methods"][method] ?: @1;
                [self reportHostError:[NSString stringWithFormat:@"%@:%@ (%@, %@) storage %@: %@",
                    _scene[@"source"], line, _scene[@"class"], method, kind, error]];
            }
        } else {
            if (![entry[@"__child_event"] isKindOfClass:NSString.class] ||
                ![entry[@"instance"] isEqual:ownHandle] || !entry[@"payload"])
                failIn(_scene, method, @"invalid native child event record");
            if (!_closing)
                [_events addObject:@{@"name":entry[@"__child_event"], @"payload":entry[@"payload"], @"method":method}];
        }
    }
    if (mutatedStorage) [_storage restoreMirror];
    if (fetch) [self consumeFetch:fetch method:method owner:ownHandle];
}

static NSData *desktopJSONBody(NSData *fields, NSData *selection) {
    id object = [NSJSONSerialization JSONObjectWithData:fields options:0 error:NULL];
    if (![object isKindOfClass:NSDictionary.class] || object[@"state"]) return nil;
    NSMutableData *combined = [NSMutableData dataWithBytes:"{\"state\":" length:9];
    [combined appendData:selection];
    if ([object count]) {
        NSData *encoded = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
        if (!encoded.length) return nil;
        [combined appendBytes:"," length:1];
        [combined appendBytes:(const char *)encoded.bytes + 1 length:encoded.length - 1];
    } else {
        [combined appendBytes:"}" length:1];
    }
    return combined.length <= 524288 ? combined : nil;
}

- (void)sendSelectedJSON:(NSData *)fields identifier:(NSNumber *)identifier
                 request:(NSMutableURLRequest *)request callback:(NSString *)callback session:(BOOL)session dataOnly:(BOOL)dataOnly {
    NSData *body = _selectedJSON ? desktopJSONBody(fields, _selectedJSON) : nil;
    if (!body) {
        [self finishFetch:callback status:0 body:nil error:_selectedJSON ?
            @"The selected JSON and request fields exceed the upload limit." : @"Choose a valid JSON file first."];
        return;
    }
    request.HTTPBody = body;
    [self startFetch:identifier request:request callback:callback session:session retried:NO saveAs:nil dataOnly:dataOnly];
}

- (void)readSelectedJSON:(NSURL *)url fields:(NSData *)fields identifier:(NSNumber *)identifier
                  request:(NSMutableURLRequest *)request callback:(NSString *)callback session:(BOOL)session dataOnly:(BOOL)dataOnly {
    NSNumber *regular = nil;
    [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
    NSFileHandle *file = regular.boolValue ? [NSFileHandle fileHandleForReadingFromURL:url error:NULL] : nil;
    NSData *bytes = [file readDataUpToLength:524289 error:NULL];
    [file closeFile];
    id object = bytes.length && bytes.length <= 524288 ?
        [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL] : nil;
    if (![object isKindOfClass:NSDictionary.class]) {
        [self finishFetch:callback status:0 body:nil error:@"Choose a JSON object in a file of at most 512 KiB."];
        return;
    }
    _selectedJSON = [NSJSONSerialization dataWithJSONObject:object
        options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:NULL];
    _selectedJSONName = url.lastPathComponent;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(_selectedJSON.bytes, (CC_LONG)_selectedJSON.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:sizeof(digest) * 2];
    for (NSUInteger index = 0; index < sizeof(digest); index++) [hex appendFormat:@"%02x", (unsigned int)digest[index]];
    _selectedJSONDigest = hex;
    [self sendSelectedJSON:fields identifier:identifier request:request callback:callback session:session dataOnly:dataOnly];
}

- (void)chooseJSON:(NSData *)fields identifier:(NSNumber *)identifier
           request:(NSMutableURLRequest *)request callback:(NSString *)callback session:(BOOL)session dataOnly:(BOOL)dataOnly {
    _selectedJSON = nil;
    _selectedJSONDigest = nil;
    _selectedJSONName = nil;
#ifdef MOCHI_DESKTOP_CAPTURE
    NSString *fixture = NSProcessInfo.processInfo.environment[@"MOCHI_DESKTOP_CAPTURE_JSON_FILE"];
    if (fixture.length) {
        [self readSelectedJSON:[NSURL fileURLWithPath:fixture] fields:fields identifier:identifier
                       request:request callback:callback session:session dataOnly:dataOnly];
        return;
    }
#endif
    NSWindow *window = self.hostView.window ?: NSApp.keyWindow ?: NSApp.mainWindow;
    if (_jsonPanel || !window || window.attachedSheet) {
        [self finishFetch:callback status:0 body:nil error:@"Could not open the file chooser."];
        return;
    }
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedFileTypes = @[@"json"];
    _jsonPanel = panel;
    _jsonRequest = identifier;
    __weak DesktopVM *weakSelf = self;
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
        DesktopVM *vm = weakSelf;
        if (!vm || ![vm->_jsonRequest isEqual:identifier]) return;
        vm->_jsonPanel = nil;
        vm->_jsonRequest = nil;
        if (response != NSModalResponseOK) {
            [vm finishFetch:callback status:0 body:nil error:@"File selection canceled."];
            return;
        }
        [vm readSelectedJSON:panel.URL fields:fields identifier:identifier request:request callback:callback session:session dataOnly:dataOnly];
    }];
}

- (void)consumeFetch:(NSData *)records method:(NSString *)method owner:(NSString *)owner {
    NSString *wire = [[NSString alloc] initWithData:records encoding:NSUTF8StringEncoding];
    if (!wire) failIn(_scene, method, @"invalid UTF-8 in native fetch batch");
    for (NSString *line in [wire componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        id record = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"instance"] isEqual:owner] ||
            ![record[@"id"] isKindOfClass:NSNumber.class]) failIn(_scene, method, @"invalid native fetch record");

        NSNumber *identifier = record[@"id"];
        if ([record[@"cancel"] boolValue]) {
            if ([_jsonRequest isEqual:identifier]) {
                _jsonRequest = nil;
                [_jsonPanel cancel:nil];
                _jsonPanel = nil;
            }
            [_requests[identifier] cancel];
            [_requests removeObjectForKey:identifier];
            continue;
        }
        if (_closing) continue;
        NSString *callback = record[@"callback"];
        NSString *path = record[@"url"];
        NSDictionary *options = record[@"options"];
        if (![callback isKindOfClass:NSString.class] || ![path isKindOfClass:NSString.class] ||
            ![options isKindOfClass:NSDictionary.class]) failIn(_scene, method, @"invalid native fetch request");

        NSURL *url = desktopFetchURL(path);
        id requestMethod = options[@"method"] ?: @"GET";
        BOOL post = [requestMethod isEqual:@"POST"];
        BOOL session = [options[@"session"] isEqual:@YES];
        BOOL dataOnly = [options[@"data_only"] isEqual:@YES];
        id body = options[@"body"];
        NSString *saveAs = options[@"save_as"];
        NSString *jsonFile = options[@"json_file"];
        NSData *bodyData = post && [body isKindOfClass:NSString.class] ? [body dataUsingEncoding:NSUTF8StringEncoding] : nil;
        NSString *rejection = nil;
        if (!url) rejection = @"Configure a loopback desktop API origin";
        else if (session && !(desktopAPISessionHeader ?: NSProcessInfo.processInfo.environment[@"MOCHI_DESKTOP_SESSION_HEADER"]).length)
            rejection = @"Configure desktop session discovery";
        else if (!post && (![requestMethod isEqual:@"GET"] || body))
            rejection = @"Native fetch supports GET and JSON POST requests";
        else if (post && body && (!bodyData || bodyData.length > (dataOnly ? desktopJSONFetchLimit() : 32768)))
            rejection = @"Native POST body exceeds the JSON request limit or is not UTF-8";
        else if (saveAs && (post || ![saveAs isKindOfClass:NSString.class] || !desktopValidDownloadName(saveAs)))
            rejection = @"Native downloads require a GET and a valid file name";
        else if (jsonFile && (!post || (![jsonFile isEqual:@"choose"] && ![jsonFile isEqual:@"reuse"])))
            rejection = @"Native JSON files require a POST and choose or reuse";
        else if (_requests.count >= 16) rejection = @"Too many native fetch requests";

        __weak DesktopVM *weakSelf = self;
        if (rejection) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishFetch:callback status:0 body:nil error:rejection];
            });
            continue;
        }

        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        if (post) {
            request.HTTPMethod = @"POST";
            request.HTTPBody = bodyData;
            [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        }
        if (jsonFile) {
            dispatch_async(dispatch_get_main_queue(), ^{
                DesktopVM *vm = weakSelf;
                if (!vm || vm->_closing) return;
                if ([jsonFile isEqual:@"choose"])
                    [vm chooseJSON:bodyData identifier:identifier request:request callback:callback session:session dataOnly:dataOnly];
                else
                    [vm sendSelectedJSON:bodyData identifier:identifier request:request callback:callback session:session dataOnly:dataOnly];
            });
        } else {
            [self startFetch:identifier request:request callback:callback session:session retried:NO saveAs:saveAs
                      dataOnly:dataOnly];
        }
    }
}

- (void)startFetch:(NSNumber *)identifier request:(NSMutableURLRequest *)request callback:(NSString *)callback
           session:(BOOL)session retried:(BOOL)retried saveAs:(NSString *)saveAs dataOnly:(BOOL)dataOnly {
    NSString *header = desktopAPISessionHeader ?: NSProcessInfo.processInfo.environment[@"MOCHI_DESKTOP_SESSION_HEADER"];
    BOOL discovering = session && !_sessionToken;
    NSURLRequest *outgoing = request;
    if (discovering) {
        outgoing = [NSURLRequest requestWithURL:desktopFetchURL(@"/") cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                  timeoutInterval:10];
    } else if (session) {
        [request setValue:_sessionToken forHTTPHeaderField:header];
    }
    __weak DesktopVM *weakSelf = self;
    NSURLSessionDataTask *task = [desktopFetchSession() dataTaskWithRequest:outgoing
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                DesktopVM *vm = weakSelf;
                if (!vm || !vm->_requests[identifier]) return;
                [vm->_requests removeObjectForKey:identifier];
                NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)response statusCode] : 0;
                if (discovering) {
                    vm->_sessionToken = status == 200 && !error ? desktopSessionToken(data) : nil;
                    if (!vm->_sessionToken) {
                        [vm finishFetch:callback status:0 body:nil error:@"Could not establish a desktop session"];
                        return;
                    }
                    [vm startFetch:identifier request:request callback:callback session:YES retried:retried saveAs:saveAs dataOnly:dataOnly];
                    return;
                }
                if (session && status == 403 && !retried && [request.HTTPMethod isEqual:@"GET"]) {
                    vm->_sessionToken = nil;
                    [vm startFetch:identifier request:request callback:callback session:YES retried:YES saveAs:saveAs dataOnly:dataOnly];
                    return;
                }
                NSString *failure = error.localizedDescription;
                if (saveAs && !failure && status >= 200 && status < 300) {
                    if (data.length > 16 * 1024 * 1024) failure = @"Native download exceeds 16 MiB";
                    else {
                        const char *saveError = desktopSaveData(saveAs, data ?: NSData.data);
                        if (saveError) failure = @(saveError);
                    }
                }
                [vm finishFetch:callback status:status body:saveAs ? nil : data error:failure dataOnly:dataOnly];
            });
        }];
    _requests[identifier] = task;
    [task resume];
}

- (void)finishFetch:(NSString *)callback status:(NSInteger)status body:(NSData *)data error:(NSString *)error {
    [self finishFetch:callback status:status body:data error:error dataOnly:NO];
}

- (void)finishFetch:(NSString *)callback status:(NSInteger)status body:(NSData *)data error:(NSString *)error dataOnly:(BOOL)dataOnly {
    if (!_instance || _closing) return;
    NSUInteger limit = dataOnly ? desktopJSONFetchLimit() : 5000;
    if (data.length > limit) error = [NSString stringWithFormat:@"Native fetch response exceeds %lu bytes", (unsigned long)limit];
    NSString *body = error || !data || dataOnly ? @"" : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!body) { error = @"Native fetch response is not UTF-8"; body = @""; }
    id parsed = !error && data.length ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:NULL] : nil;
    if (dataOnly && data.length && !parsed && !error) error = @"Native fetch response is not valid JSON";
    BOOL ok = !error && status >= 200 && status < 300;
    if (!ok && !error) error = [NSString stringWithFormat:@"HTTP %ld", (long)status];
    NSMutableDictionary *response = [@{@"status":@(status), @"ok":@(ok), @"body":body,
        @"data":parsed ?: NSNull.null, @"error":error ?: (id)NSNull.null,
        @"file_digest":_selectedJSONDigest ?: @"",
        @"file_name":_selectedJSONName ?: @"",
        @"received_at":@((int64_t)NSDate.date.timeIntervalSince1970)} mutableCopy];
    @try {
        NSData *name __attribute__((objc_precise_lifetime)) = [callback dataUsingEncoding:NSUTF8StringEncoding];
        NSData *json __attribute__((objc_precise_lifetime)) = jsonData(_scene, callback, response);
        if (dataOnly && json.length > MOCHI_FETCH_CAPACITY) {
            response[@"ok"] = @NO;
            response[@"data"] = NSNull.null;
            response[@"error"] = @"Native fetch JSON exceeds the callback envelope";
            json = jsonData(_scene, callback, response);
        }
        if (mochi_native_deliver_fetch(_instance, bytes(name), bytes(json)) != 0) [self failedEntry:callback];
        [self flush:callback];
        [self.hostView storageUpdated:self];
    } @catch (NSException *exception) {
        [self reportHostError:exception.reason];
    }
}

- (void)reportHostError:(NSString *)reason {
    if (self.hostView) [self.hostView reportComponentFailure:reason];
    else [_hostErrors addObject:reason];
}

- (NSArray<NSString *> *)takeHostErrors {
    NSArray *errors = [_hostErrors copy];
    [_hostErrors removeAllObjects];
    return errors;
}

- (void)deliverStorage:(NSString *)callback payload:(NSDictionary *)payload {
    if (!_instance || _closing) return;
    int64_t arity = [self arity:callback];
    if (arity < 0) return;
    [self activate:callback arguments:(arity == 1 ? @[payload] : @[]) payload:payload];
    [self.hostView storageUpdated:self];
}

- (NSArray<NSDictionary *> *)takeEvents {
    NSArray *events = [_events copy];
    [_events removeAllObjects];
    return events;
}

- (NSArray<NSString *> *)takeFocusRequests {
    NSArray *requests = [_focusRequests copy];
    [_focusRequests removeAllObjects];
    return requests;
}

- (void)updateAttributes:(NSDictionary *)attributes {
    if ([_attributes isEqual:attributes]) return;
    NSDictionary *props = DesktopProps(_scene, _attributes, attributes);
    if (props.count) {
        NSData *json __attribute__((objc_precise_lifetime)) = jsonData(_scene, @"props", props);
        if (mochi_native_set_props(_instance, bytes(json)) != 0) [self failedEntry:@"props"];
    }
    _attributes = [attributes copy];
    if (props.count) {
        if (_scene[@"methods"][@"props_updated"]) [self lifecycle:@"props_updated"];
        [self flush:@"props"];
    }
}

- (int64_t)arity:(NSString *)method {
    NSData *name __attribute__((objc_precise_lifetime)) = [method dataUsingEncoding:NSUTF8StringEncoding];
    int64_t arity;
    if (mochi_native_method_arity(_instance, bytes(name), &arity) != 0) [self failedEntry:method];
    return arity;
}

- (void)call:(NSString *)method arguments:(NSArray *)args {
    NSData *json __attribute__((objc_precise_lifetime)) = jsonData(_scene, method, args);
    NSData *name __attribute__((objc_precise_lifetime)) = [method dataUsingEncoding:NSUTF8StringEncoding];
    if (mochi_native_dispatch(_instance, bytes(name), bytes(json)) != 0) [self failedEntry:method];
}

- (void)lifecycle:(NSString *)method {
    if ([self arity:method] >= 0) [self call:method arguments:@[]];
}

- (void)activate:(NSString *)method arguments:(NSArray *)args payload:(NSDictionary *)payload {
    if (!_instance) return;
    if (!args) args = [self arity:method] == 1 ? @[payload] : @[];
    [self call:method arguments:args];
    [self flush:method];
}

- (void)close {
    if (!_instance) return;
    _closing = YES;
    _jsonRequest = nil;
    [_jsonPanel cancel:nil];
    _jsonPanel = nil;
    [_storage removeSubscriptions:self];
    @try {
        [self lifecycle:@"unmounted"];
        [self consumeEffects:@"unmounted"];
    } @finally { [self releaseInstance]; }
}
@end
