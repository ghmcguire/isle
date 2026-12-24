// Loaded into /usr/bin/perl, which (unlike a third-party app) macOS allows to use MediaRemote.
// Prints one JSON line per change; reads "toggle | next | prev | seek <seconds>" from stdin.
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <unistd.h>

static void (*getInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*getPlaying)(dispatch_queue_t, void (^)(Boolean));
static void (*getPID)(dispatch_queue_t, void (^)(int));
static Boolean (*sendCommand)(int, CFDictionaryRef);
static void (*setElapsed)(double);
static NSString *lastArtKey, *lastLine;
static BOOL scheduled;

#define KEY(k) info[@"kMRMediaRemoteNowPlayingInfo" k]

static void publish(void) {
    getPID(dispatch_get_main_queue(), ^(int pid) {
        getPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
            getInfo(dispatch_get_main_queue(), ^(CFDictionaryRef ref) {
                NSDictionary *info = (__bridge NSDictionary *)ref;
                NSString *title = KEY(@"Title") ?: @"", *artist = KEY(@"Artist") ?: @"";
                double elapsed = [KEY(@"ElapsedTime") doubleValue];
                NSDate *stamp = KEY(@"Timestamp");
                if (playing && stamp) elapsed += MAX(0, -stamp.timeIntervalSinceNow);
                NSString *bundle = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier ?: @"";
                NSMutableDictionary *out = [@{@"title": title, @"artist": artist, @"playing": @(playing), @"bundle": bundle,
                    @"duration": @([KEY(@"Duration") doubleValue]), @"elapsed": @((long)elapsed)} mutableCopy];
                // Artwork is large: send it only when the track or its image changes.
                NSData *art = KEY(@"ArtworkData");
                NSString *artKey = [NSString stringWithFormat:@"%@|%@|%lu", title, artist, (unsigned long)art.length];
                if (![artKey isEqualToString:lastArtKey]) {
                    lastArtKey = artKey;
                    out[@"art"] = [art base64EncodedStringWithOptions:0] ?: @"";
                }
                NSData *json = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingSortedKeys error:nil];
                NSString *line = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
                if ([line isEqualToString:lastLine]) return;
                lastLine = line;
                puts(line.UTF8String);
                fflush(stdout);
            });
        });
    });
}

static void changed(void) {
    if (scheduled) return;  // coalesce bursts
    scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ scheduled = NO; publish(); });
}

__attribute__((visibility("default"))) void isle_media_run(void) {
    @autoreleasepool {
        void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        void (*subscribe)(dispatch_queue_t) = dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
        getInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
        getPlaying = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        getPID = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
        sendCommand = dlsym(mr, "MRMediaRemoteSendCommand");
        setElapsed = dlsym(mr, "MRMediaRemoteSetElapsedTime");
        if (!subscribe || !getInfo || !getPlaying || !getPID || !sendCommand || !setElapsed) exit(3);
        subscribe(dispatch_get_main_queue());
        for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                                 @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                                 @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { changed(); }];
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            char buf[64];
            while (fgets(buf, sizeof buf, stdin)) {
                if (!strncmp(buf, "toggle", 6)) sendCommand(2, NULL);
                else if (!strncmp(buf, "next", 4)) sendCommand(4, NULL);
                else if (!strncmp(buf, "prev", 4)) sendCommand(5, NULL);
                else if (!strncmp(buf, "refresh", 7)) dispatch_async(dispatch_get_main_queue(), ^{ lastLine = nil; lastArtKey = nil; publish(); });
                else if (!strncmp(buf, "seek ", 5)) setElapsed(atof(buf + 5));
            }
            exit(0);  // the app went away
        });
        publish();
        [NSRunLoop.mainRunLoop run];
    }
}
