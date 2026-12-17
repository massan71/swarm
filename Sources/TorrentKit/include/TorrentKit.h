// TorrentKit — an Objective-C bridge over libtorrent-rasterbar, the BitTorrent
// engine qBittorrent is built on. Torrent identifiers are 40-char lowercase hex
// info-hashes (v1, or truncated v2 for v2-only torrents).
//
// All methods are thread-safe. Methods that query a torrent (files, peers, …)
// block briefly on libtorrent's network thread, so call them off the main thread.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const TKErrorDomain;

typedef NS_ENUM(NSInteger, TKQueueAction) {
    TKQueueActionTop,
    TKQueueActionUp,
    TKQueueActionDown,
    TKQueueActionBottom,
};

typedef NS_ENUM(NSInteger, TKEncryption) {
    TKEncryptionPrefer = 0,
    TKEncryptionRequire = 1,
    TKEncryptionDisable = 2,
};

/// Session-wide settings. Rates are bytes/second, 0 = unlimited.
@interface TKSettings : NSObject <NSCopying>
@property (nonatomic) NSInteger listenPort;
@property (nonatomic) NSInteger downloadLimit;
@property (nonatomic) NSInteger uploadLimit;
@property (nonatomic) BOOL dht;
@property (nonatomic) BOOL lsd;
@property (nonatomic) BOOL upnp;
@property (nonatomic) TKEncryption encryption;
@property (nonatomic) BOOL queueing;
@property (nonatomic) NSInteger maxActiveDownloads;
@property (nonatomic) NSInteger maxActiveUploads;
@property (nonatomic) NSInteger maxActiveTorrents;
// Privacy
@property (nonatomic) NSInteger proxyType;              // 0 none, 1 SOCKS5, 2 HTTP
@property (nonatomic, copy) NSString *proxyHost;
@property (nonatomic) NSInteger proxyPort;
@property (nonatomic, copy) NSString *proxyUsername;
@property (nonatomic, copy) NSString *proxyPassword;
@property (nonatomic) BOOL anonymousMode;               // no client id/version, no local IP to trackers
/// Bind listening and outgoing connections to this interface (e.g. "utun4"); empty = all.
@property (nonatomic, copy) NSString *networkInterface;
@end

@interface TKAddOptions : NSObject
@property (nonatomic, copy) NSString *savePath;
@property (nonatomic) BOOL stopped;
@property (nonatomic) BOOL sequential;
@end

/// Snapshot of one torrent. `state` uses qBittorrent's state vocabulary
/// (downloading, stalledDL, stoppedDL, queuedDL, metaDL, forcedDL, checkingDL,
/// uploading, stalledUP, stoppedUP, queuedUP, forcedUP, checkingUP,
/// checkingResumeData, moving, error).
@interface TKTorrentStatus : NSObject
@property (nonatomic, readonly, copy) NSString *infoHash;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy) NSString *state;
@property (nonatomic, readonly, copy) NSString *savePath;
@property (nonatomic, readonly, copy) NSString *contentPath;
@property (nonatomic, readonly, copy) NSString *currentTracker;
@property (nonatomic, readonly, copy) NSString *errorMessage;
@property (nonatomic, readonly) int64_t wantedSize;
@property (nonatomic, readonly) int64_t totalSize;
@property (nonatomic, readonly) int64_t wantedDone;
@property (nonatomic, readonly) int64_t allTimeDownload;
@property (nonatomic, readonly) int64_t allTimeUpload;
@property (nonatomic, readonly) int64_t sessionDownload;
@property (nonatomic, readonly) int64_t sessionUpload;
@property (nonatomic, readonly) int64_t wasted;
@property (nonatomic, readonly) int64_t downloadRate;
@property (nonatomic, readonly) int64_t uploadRate;
@property (nonatomic, readonly) int64_t eta;            // seconds, 8640000 = ∞
@property (nonatomic, readonly) double progress;
@property (nonatomic, readonly) double ratio;
@property (nonatomic, readonly) double availability;    // -1 when unknown
@property (nonatomic, readonly) int numSeeds;
@property (nonatomic, readonly) int numPeers;           // connected leechers
@property (nonatomic, readonly) int numComplete;        // swarm seeds (scrape)
@property (nonatomic, readonly) int numIncomplete;      // swarm leechers (scrape)
@property (nonatomic, readonly) int numConnections;
@property (nonatomic, readonly) int connectionsLimit;
@property (nonatomic, readonly) int queuePosition;      // -1 when not queued
@property (nonatomic, readonly) int piecesHave;
@property (nonatomic, readonly) int64_t addedTime;
@property (nonatomic, readonly) int64_t completedTime;
@property (nonatomic, readonly) int64_t activeSeconds;
@property (nonatomic, readonly) int64_t seedingSeconds;
@property (nonatomic, readonly) BOOL sequential;
@property (nonatomic, readonly) BOOL forced;
@property (nonatomic, readonly) BOOL stopped;
@property (nonatomic, readonly) BOOL hasMetadata;
@end

@interface TKTorrentInfo : NSObject
@property (nonatomic, readonly) int64_t pieceSize;
@property (nonatomic, readonly) int numPieces;
@property (nonatomic, readonly, copy) NSString *comment;
@property (nonatomic, readonly, copy) NSString *creator;
@property (nonatomic, readonly) int64_t creationDate;
@property (nonatomic, readonly, copy) NSString *magnetURI;
@end

@interface TKFile : NSObject
@property (nonatomic, readonly) int index;
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, readonly) int64_t size;
@property (nonatomic, readonly) double progress;
@property (nonatomic, readonly) int priority;           // 0 skip, 1 normal, 6 high, 7 max
@end

@interface TKTracker : NSObject
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly) int tier;
@property (nonatomic, readonly) int status;             // 1 not contacted, 2 working, 3 updating, 4 not working
@property (nonatomic, readonly) int seeds;
@property (nonatomic, readonly) int leeches;
@property (nonatomic, readonly) int downloaded;
@property (nonatomic, readonly, copy) NSString *message;
@end

@interface TKPeer : NSObject
@property (nonatomic, readonly, copy) NSString *address;
@property (nonatomic, readonly) int port;
@property (nonatomic, readonly, copy) NSString *client;
@property (nonatomic, readonly) double progress;
@property (nonatomic, readonly) int64_t downloadRate;
@property (nonatomic, readonly) int64_t uploadRate;
@property (nonatomic, readonly) int64_t downloaded;
@property (nonatomic, readonly) int64_t uploaded;
@property (nonatomic, readonly, copy) NSString *connection;
@property (nonatomic, readonly, copy) NSString *flags;
@end

@interface TKSessionStats : NSObject
@property (nonatomic, readonly) int dhtNodes;
@property (nonatomic, readonly) BOOL hasIncomingConnections;
@property (nonatomic, readonly) int64_t sessionDownloaded;
@property (nonatomic, readonly) int64_t sessionUploaded;
@end

NS_SWIFT_SENDABLE
@interface TKSession : NSObject

/// Starts the engine, restoring session state and torrents saved in `directory`.
- (nullable instancetype)initWithStateDirectory:(NSString *)directory
                                       settings:(TKSettings *)settings
                                          error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Called on a background thread for torrent/file errors the user should see.
@property (atomic, copy, nullable) void (^errorHandler)(NSString *message);

- (void)applySettings:(TKSettings *)settings;

- (nullable NSString *)addMagnet:(NSString *)uri options:(TKAddOptions *)options error:(NSError **)error;
- (nullable NSString *)addTorrentData:(NSData *)data options:(TKAddOptions *)options error:(NSError **)error;
- (void)removeTorrents:(NSArray<NSString *> *)hashes deleteFiles:(BOOL)deleteFiles;

- (NSArray<TKTorrentStatus *> *)torrents;
- (TKSessionStats *)stats;

- (void)startTorrents:(NSArray<NSString *> *)hashes;
- (void)stopTorrents:(NSArray<NSString *> *)hashes;
- (void)forceStartTorrents:(NSArray<NSString *> *)hashes;
- (void)recheckTorrents:(NSArray<NSString *> *)hashes;
- (void)reannounceTorrents:(NSArray<NSString *> *)hashes;
- (void)setSequential:(BOOL)sequential forTorrents:(NSArray<NSString *> *)hashes;
- (void)queueTorrents:(NSArray<NSString *> *)hashes action:(TKQueueAction)action;
- (void)moveTorrent:(NSString *)hash toPath:(NSString *)path;

- (nullable TKTorrentInfo *)infoForTorrent:(NSString *)hash;
- (NSArray<TKFile *> *)filesForTorrent:(NSString *)hash;
- (void)setPriority:(int)priority forFiles:(NSArray<NSNumber *> *)indices inTorrent:(NSString *)hash;
- (NSArray<TKTracker *> *)trackersForTorrent:(NSString *)hash;
- (NSArray<TKPeer *> *)peersForTorrent:(NSString *)hash;

// MARK: DHT swarm lookups

/// Asks the DHT which peers are in each swarm (BEP 5 get_peers). Answers arrive over a few
/// seconds and accumulate; read them with -dhtPeerCountsForInfoHashes:.
- (void)lookupDHTPeersForInfoHashes:(NSArray<NSString *> *)hashes;
/// Unique peers seen so far per info-hash (only hashes with at least one answer are present).
- (NSDictionary<NSString *, NSNumber *> *)dhtPeerCountsForInfoHashes:(NSArray<NSString *> *)hashes;

/// The v1 info-hash (or truncated v2) of a .torrent file, or nil if it can't be parsed.
+ (nullable NSString *)infoHashOfTorrentData:(NSData *)data;
/// Total size of the files in a .torrent, or -1 if it can't be parsed.
+ (int64_t)totalSizeOfTorrentData:(NSData *)data;

/// Saves resume data for every torrent and session state, then stops the engine. Blocks (≤10 s).
- (void)shutdown;

@end

NS_ASSUME_NONNULL_END
