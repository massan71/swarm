#import "TorrentKit.h"

#include <atomic>
#include <chrono>
#include <cstring>
#include <fstream>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <libtorrent/alert_types.hpp>
#include <libtorrent/announce_entry.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/fingerprint.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/session_stats.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <libtorrent/write_resume_data.hpp>

namespace lt = libtorrent;

NSErrorDomain const TKErrorDomain = @"TorrentKit";

// MARK: - Helpers

static NSString *S(std::string const &s) {
    return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *HexOf(lt::sha1_hash const &h) {
    static const char digits[] = "0123456789abcdef";
    auto const *p = reinterpret_cast<unsigned char const *>(h.data());
    char out[41];
    for (int i = 0; i < 20; ++i) {
        out[2 * i] = digits[p[i] >> 4];
        out[2 * i + 1] = digits[p[i] & 0xf];
    }
    out[40] = 0;
    return @(out);
}

static bool ParseHex(NSString *hex, lt::sha1_hash &out) {
    char const *s = hex.UTF8String;
    if (!s || std::strlen(s) != 40) return false;
    auto nib = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    auto *p = reinterpret_cast<unsigned char *>(out.data());
    for (int i = 0; i < 20; ++i) {
        int hi = nib(s[2 * i]), lo = nib(s[2 * i + 1]);
        if (hi < 0 || lo < 0) return false;
        p[i] = static_cast<unsigned char>(hi << 4 | lo);
    }
    return true;
}

static NSError *TKError(NSString *message) {
    return [NSError errorWithDomain:TKErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static bool ReadFile(NSString *path, std::vector<char> &buf) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d) return false;
    buf.assign(static_cast<char const *>(d.bytes), static_cast<char const *>(d.bytes) + d.length);
    return true;
}

static void WriteFile(NSString *path, std::vector<char> const &buf) {
    NSData *d = [NSData dataWithBytes:buf.data() length:buf.size()];
    [d writeToFile:path atomically:YES];
}

/// Mirrors qBittorrent's TorrentImpl::updateState().
static NSString *StateOf(lt::torrent_status const &st) {
    bool const paused = static_cast<bool>(st.flags & lt::torrent_flags::paused);
    bool const managed = static_cast<bool>(st.flags & lt::torrent_flags::auto_managed);
    bool const stopped = paused && !managed;
    bool const queued = paused && managed;
    bool const forced = !paused && !managed;

    if (st.state == lt::torrent_status::checking_resume_data) return @"checkingResumeData";
    if (st.moving_storage) return @"moving";
    if (st.errc) return @"error";
    if (!st.has_metadata) {
        if (stopped) return @"stoppedDL";
        if (queued) return @"queuedDL";
        return forced ? @"forcedMetaDL" : @"metaDL";
    }
    if (st.state == lt::torrent_status::checking_files && !stopped)
        return st.is_finished ? @"checkingUP" : @"checkingDL";
    if (st.is_finished || st.is_seeding) {
        if (stopped) return @"stoppedUP";
        if (queued) return @"queuedUP";
        if (forced) return @"forcedUP";
        return st.upload_payload_rate > 0 ? @"uploading" : @"stalledUP";
    }
    if (stopped) return @"stoppedDL";
    if (queued) return @"queuedDL";
    if (forced) return @"forcedDL";
    return st.download_payload_rate > 0 ? @"downloading" : @"stalledDL";
}

// MARK: - Value classes

@implementation TKSettings
- (instancetype)init {
    if ((self = [super init])) {
        _listenPort = 6881;
        _dht = YES;
        _lsd = YES;
        _upnp = YES;
        _encryption = TKEncryptionPrefer;
        _queueing = YES;
        _maxActiveDownloads = 3;
        _maxActiveUploads = 3;
        _maxActiveTorrents = 5;
        _proxyHost = @"";
        _proxyPort = 1080;
        _proxyUsername = @"";
        _proxyPassword = @"";
        _networkInterface = @"";
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    TKSettings *c = [[TKSettings allocWithZone:zone] init];
    c.listenPort = _listenPort; c.downloadLimit = _downloadLimit; c.uploadLimit = _uploadLimit;
    c.dht = _dht; c.lsd = _lsd; c.upnp = _upnp; c.encryption = _encryption; c.queueing = _queueing;
    c.maxActiveDownloads = _maxActiveDownloads; c.maxActiveUploads = _maxActiveUploads; c.maxActiveTorrents = _maxActiveTorrents;
    c.proxyType = _proxyType; c.proxyHost = _proxyHost; c.proxyPort = _proxyPort;
    c.proxyUsername = _proxyUsername; c.proxyPassword = _proxyPassword;
    c.anonymousMode = _anonymousMode; c.networkInterface = _networkInterface;
    return c;
}
@end

@implementation TKAddOptions
- (instancetype)init {
    if ((self = [super init])) {
        _savePath = [NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES) firstObject] ?: NSHomeDirectory();
    }
    return self;
}
@end

@interface TKTorrentStatus ()
@property (nonatomic, readwrite, copy) NSString *infoHash, *name, *state, *savePath, *contentPath, *currentTracker, *errorMessage;
@property (nonatomic, readwrite) int64_t wantedSize, totalSize, wantedDone, allTimeDownload, allTimeUpload, sessionDownload, sessionUpload, wasted, downloadRate, uploadRate, eta, addedTime, completedTime, activeSeconds, seedingSeconds;
@property (nonatomic, readwrite) double progress, ratio, availability;
@property (nonatomic, readwrite) int numSeeds, numPeers, numComplete, numIncomplete, numConnections, connectionsLimit, queuePosition, piecesHave;
@property (nonatomic, readwrite) BOOL sequential, forced, stopped, hasMetadata;
@end
@implementation TKTorrentStatus
@end

@interface TKTorrentInfo ()
@property (nonatomic, readwrite) int64_t pieceSize, creationDate;
@property (nonatomic, readwrite) int numPieces;
@property (nonatomic, readwrite, copy) NSString *comment, *creator, *magnetURI;
@end
@implementation TKTorrentInfo
@end

@interface TKFile ()
@property (nonatomic, readwrite) int index, priority;
@property (nonatomic, readwrite, copy) NSString *path;
@property (nonatomic, readwrite) int64_t size;
@property (nonatomic, readwrite) double progress;
@end
@implementation TKFile
@end

@interface TKTracker ()
@property (nonatomic, readwrite, copy) NSString *url, *message;
@property (nonatomic, readwrite) int tier, status, seeds, leeches, downloaded;
@end
@implementation TKTracker
@end

@interface TKPeer ()
@property (nonatomic, readwrite, copy) NSString *address, *client, *connection, *flags;
@property (nonatomic, readwrite) int port;
@property (nonatomic, readwrite) double progress;
@property (nonatomic, readwrite) int64_t downloadRate, uploadRate, downloaded, uploaded;
@end
@implementation TKPeer
@end

@interface TKSessionStats ()
@property (nonatomic, readwrite) int dhtNodes;
@property (nonatomic, readwrite) BOOL hasIncomingConnections;
@property (nonatomic, readwrite) int64_t sessionDownloaded, sessionUploaded;
@end
@implementation TKSessionStats
@end

// MARK: - Session

@implementation TKSession {
    std::unique_ptr<lt::session> _ses;
    std::thread _alertThread;
    std::atomic<bool> _running;
    std::atomic<int> _outstandingSaves;
    std::atomic<int> _dhtNodes;
    std::atomic<bool> _hasIncoming;
    std::atomic<int64_t> _recvPayload, _sentPayload;
    int _idxDht, _idxIncoming, _idxRecv, _idxSent;
    NSString *_stateFile;
    NSString *_resumeDir;
    std::mutex _shutdownMutex;
    std::mutex _dhtMutex;
    std::unordered_map<std::string, std::unordered_set<std::string>> _dhtPeers;
}

- (instancetype)initWithStateDirectory:(NSString *)directory settings:(TKSettings *)settings error:(NSError **)error {
    if (!(self = [super init])) return nil;

    NSFileManager *fm = NSFileManager.defaultManager;
    _resumeDir = [directory stringByAppendingPathComponent:@"resume"];
    _stateFile = [directory stringByAppendingPathComponent:@"session.state"];
    if (![fm createDirectoryAtPath:_resumeDir withIntermediateDirectories:YES attributes:nil error:error]) return nil;

    _running = true;
    _outstandingSaves = 0;
    _dhtNodes = 0;
    _hasIncoming = false;
    _recvPayload = 0;
    _sentPayload = 0;
    _idxDht = lt::find_metric_idx("dht.dht_nodes");
    _idxIncoming = lt::find_metric_idx("net.has_incoming_connections");
    _idxRecv = lt::find_metric_idx("net.recv_payload_bytes");
    _idxSent = lt::find_metric_idx("net.sent_payload_bytes");

    try {
        lt::session_params params;
        std::vector<char> buf;
        if (ReadFile(_stateFile, buf)) {
            try {
                params = lt::read_session_params(buf, lt::session_handle::save_dht_state);
            } catch (...) {}
        }
        lt::settings_pack &p = params.settings;
        p.set_str(lt::settings_pack::user_agent, "Swarm/0.1 libtorrent/" LIBTORRENT_VERSION);
        p.set_str(lt::settings_pack::peer_fingerprint, lt::generate_fingerprint("SW", 0, 1, 0, 0));
        p.set_int(lt::settings_pack::alert_mask,
                  lt::alert_category::error | lt::alert_category::status | lt::alert_category::storage
                  | lt::alert_category::dht_operation);
        p.set_int(lt::settings_pack::alert_queue_size, 10000);
        [self fillPack:p fromSettings:settings];
        _ses = std::make_unique<lt::session>(std::move(params));
    } catch (std::exception const &e) {
        if (error) *error = TKError(S(e.what()));
        return nil;
    }

    [self loadResumeFiles];

    __unsafe_unretained TKSession *weakSelf = self;  // the thread is joined in -shutdown/-dealloc
    _alertThread = std::thread([weakSelf] { [weakSelf alertLoop]; });
    return self;
}

- (void)dealloc {
    [self shutdown];
}

- (void)fillPack:(lt::settings_pack &)p fromSettings:(TKSettings *)s {
    std::string const port = std::to_string(s.listenPort);
    std::string const iface = s.networkInterface.UTF8String ?: "";
    if (iface.empty()) {
        p.set_str(lt::settings_pack::listen_interfaces, "0.0.0.0:" + port + ",[::]:" + port);
        p.set_str(lt::settings_pack::outgoing_interfaces, "");
    } else {
        // Bound to one interface (VPN tunnel): if it disappears, nothing can connect.
        p.set_str(lt::settings_pack::listen_interfaces, iface + ":" + port);
        p.set_str(lt::settings_pack::outgoing_interfaces, iface);
    }

    int ptype = lt::settings_pack::none;
    bool const auth = s.proxyUsername.length > 0;
    if (s.proxyType == 1) ptype = auth ? lt::settings_pack::socks5_pw : lt::settings_pack::socks5;
    if (s.proxyType == 2) ptype = auth ? lt::settings_pack::http_pw : lt::settings_pack::http;
    p.set_int(lt::settings_pack::proxy_type, ptype);
    p.set_str(lt::settings_pack::proxy_hostname, s.proxyHost.UTF8String ?: "");
    p.set_int(lt::settings_pack::proxy_port, static_cast<int>(s.proxyPort));
    p.set_str(lt::settings_pack::proxy_username, s.proxyUsername.UTF8String ?: "");
    p.set_str(lt::settings_pack::proxy_password, s.proxyPassword.UTF8String ?: "");
    p.set_bool(lt::settings_pack::proxy_hostnames, true);
    p.set_bool(lt::settings_pack::proxy_peer_connections, true);
    p.set_bool(lt::settings_pack::proxy_tracker_connections, true);
    p.set_bool(lt::settings_pack::anonymous_mode, s.anonymousMode);
    p.set_bool(lt::settings_pack::enable_dht, s.dht);
    p.set_bool(lt::settings_pack::enable_lsd, s.lsd);
    p.set_bool(lt::settings_pack::enable_upnp, s.upnp);
    p.set_bool(lt::settings_pack::enable_natpmp, s.upnp);
    p.set_int(lt::settings_pack::download_rate_limit, static_cast<int>(MAX(0, s.downloadLimit)));
    p.set_int(lt::settings_pack::upload_rate_limit, static_cast<int>(MAX(0, s.uploadLimit)));

    int policy = lt::settings_pack::pe_enabled;
    if (s.encryption == TKEncryptionRequire) policy = lt::settings_pack::pe_forced;
    if (s.encryption == TKEncryptionDisable) policy = lt::settings_pack::pe_disabled;
    p.set_int(lt::settings_pack::out_enc_policy, policy);
    p.set_int(lt::settings_pack::in_enc_policy, policy);
    p.set_int(lt::settings_pack::allowed_enc_level, lt::settings_pack::pe_both);

    p.set_int(lt::settings_pack::active_downloads, s.queueing ? static_cast<int>(s.maxActiveDownloads) : -1);
    p.set_int(lt::settings_pack::active_seeds, s.queueing ? static_cast<int>(s.maxActiveUploads) : -1);
    p.set_int(lt::settings_pack::active_limit, s.queueing ? static_cast<int>(s.maxActiveTorrents) : -1);
    p.set_bool(lt::settings_pack::dont_count_slow_torrents, true);
}

- (void)applySettings:(TKSettings *)settings {
    lt::settings_pack p;
    [self fillPack:p fromSettings:settings];
    _ses->apply_settings(std::move(p));
}

// MARK: Persistence

- (NSString *)resumePathFor:(lt::sha1_hash const &)h {
    return [_resumeDir stringByAppendingPathComponent:[HexOf(h) stringByAppendingPathExtension:@"fastresume"]];
}

- (void)loadResumeFiles {
    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:_resumeDir error:nil] ?: @[];
    for (NSString *name in names) {
        if (![name.pathExtension isEqualToString:@"fastresume"]) continue;
        std::vector<char> buf;
        if (!ReadFile([_resumeDir stringByAppendingPathComponent:name], buf)) continue;
        lt::error_code ec;
        lt::add_torrent_params atp = lt::read_resume_data(buf, ec);
        if (ec) continue;
        _ses->async_add_torrent(std::move(atp));
    }
}

- (void)requestSave:(lt::torrent_handle const &)h {
    if (!h.is_valid()) return;
    _outstandingSaves++;
    h.save_resume_data(lt::torrent_handle::save_info_dict);
}

- (void)saveAllResumeData:(BOOL)onlyModified {
    for (auto const &h : _ses->get_torrents()) {
        if (!h.is_valid()) continue;
        if (onlyModified && !h.need_save_resume_data()) continue;
        [self requestSave:h];
    }
}

// MARK: Alerts

- (void)alertLoop {
    using clock = std::chrono::steady_clock;
    auto lastStats = clock::now() - std::chrono::seconds(10);
    auto lastSave = clock::now();
    while (_running) {
        _ses->wait_for_alert(lt::milliseconds(500));
        std::vector<lt::alert *> alerts;
        _ses->pop_alerts(&alerts);
        for (lt::alert *a : alerts) [self handleAlert:a];

        auto const now = clock::now();
        if (now - lastStats >= std::chrono::seconds(1)) {
            _ses->post_session_stats();
            lastStats = now;
        }
        if (now - lastSave >= std::chrono::minutes(5)) {
            [self saveAllResumeData:YES];
            lastSave = now;
        }
    }
}

- (void)report:(std::string const &)message {
    void (^handler)(NSString *) = self.errorHandler;
    if (handler) handler(S(message));
}

- (void)handleAlert:(lt::alert *)a {
    if (auto *r = lt::alert_cast<lt::save_resume_data_alert>(a)) {
        WriteFile([self resumePathFor:r->params.info_hashes.get_best()], lt::write_resume_data_buf(r->params));
        _outstandingSaves--;
    } else if (lt::alert_cast<lt::save_resume_data_failed_alert>(a)) {
        _outstandingSaves--;
    } else if (auto *r = lt::alert_cast<lt::add_torrent_alert>(a)) {
        if (r->error) [self report:"Could not add torrent: " + r->error.message()];
        else [self requestSave:r->handle];
    } else if (auto *r = lt::alert_cast<lt::metadata_received_alert>(a)) {
        [self requestSave:r->handle];
    } else if (auto *r = lt::alert_cast<lt::torrent_finished_alert>(a)) {
        [self requestSave:r->handle];
    } else if (auto *r = lt::alert_cast<lt::torrent_removed_alert>(a)) {
        [NSFileManager.defaultManager removeItemAtPath:[self resumePathFor:r->info_hashes.get_best()] error:nil];
    } else if (auto *r = lt::alert_cast<lt::dht_get_peers_reply_alert>(a)) {
        std::string const key = HexOf(r->info_hash).UTF8String;
        std::lock_guard<std::mutex> lock(_dhtMutex);
        auto it = _dhtPeers.find(key);
        if (it != _dhtPeers.end()) {
            for (auto const &ep : r->peers()) it->second.insert(ep.address().to_string() + ":" + std::to_string(ep.port()));
        }
    } else if (auto *r = lt::alert_cast<lt::session_stats_alert>(a)) {
        auto const c = r->counters();
        if (_idxDht >= 0) _dhtNodes = static_cast<int>(c[_idxDht]);
        if (_idxIncoming >= 0) _hasIncoming = c[_idxIncoming] != 0;
        if (_idxRecv >= 0) _recvPayload = c[_idxRecv];
        if (_idxSent >= 0) _sentPayload = c[_idxSent];
    } else if (lt::alert_cast<lt::file_error_alert>(a) || lt::alert_cast<lt::torrent_error_alert>(a)) {
        [self report:a->message()];
    }
}

// MARK: Adding & removing

- (nullable NSString *)addParams:(lt::add_torrent_params &)atp options:(TKAddOptions *)options error:(NSError **)error {
    lt::sha1_hash const key = atp.ti ? atp.ti->info_hashes().get_best() : atp.info_hashes.get_best();
    if (_ses->find_torrent(key).is_valid()) {
        if (error) *error = TKError(@"This torrent is already in your list.");
        return nil;
    }
    atp.save_path = options.savePath.UTF8String ?: ".";
    if (options.stopped) {
        atp.flags |= lt::torrent_flags::paused;
        atp.flags &= ~lt::torrent_flags::auto_managed;
    } else {
        atp.flags &= ~lt::torrent_flags::paused;
        atp.flags |= lt::torrent_flags::auto_managed;
    }
    if (options.sequential) atp.flags |= lt::torrent_flags::sequential_download;

    lt::error_code ec;
    lt::torrent_handle h = _ses->add_torrent(std::move(atp), ec);
    if (ec) {
        if (error) *error = TKError(S(ec.message()));
        return nil;
    }
    return HexOf(h.info_hashes().get_best());
}

- (nullable NSString *)addMagnet:(NSString *)uri options:(TKAddOptions *)options error:(NSError **)error {
    lt::error_code ec;
    lt::add_torrent_params atp = lt::parse_magnet_uri(uri.UTF8String ?: "", ec);
    if (ec) {
        if (error) *error = TKError([NSString stringWithFormat:@"Invalid magnet link: %@", S(ec.message())]);
        return nil;
    }
    return [self addParams:atp options:options error:error];
}

- (nullable NSString *)addTorrentData:(NSData *)data options:(TKAddOptions *)options error:(NSError **)error {
    try {
        lt::span<char const> buf(static_cast<char const *>(data.bytes), static_cast<std::ptrdiff_t>(data.length));
        lt::add_torrent_params atp = lt::load_torrent_buffer(buf);
        return [self addParams:atp options:options error:error];
    } catch (std::exception const &e) {
        if (error) *error = TKError([NSString stringWithFormat:@"Invalid torrent file: %@", S(e.what())]);
        return nil;
    }
}

- (void)removeTorrents:(NSArray<NSString *> *)hashes deleteFiles:(BOOL)deleteFiles {
    [self each:hashes do:^(lt::torrent_handle const &h) {
        [NSFileManager.defaultManager removeItemAtPath:[self resumePathFor:h.info_hashes().get_best()] error:nil];
        self->_ses->remove_torrent(h, deleteFiles ? lt::session_handle::delete_files : lt::remove_flags_t{});
    }];
}

// MARK: Queries

- (lt::torrent_handle)handleFor:(NSString *)hash {
    lt::sha1_hash h;
    if (!ParseHex(hash, h)) return {};
    return _ses->find_torrent(h);
}

- (void)each:(NSArray<NSString *> *)hashes do:(void (^)(lt::torrent_handle const &))block {
    for (NSString *hash in hashes) {
        lt::torrent_handle h = [self handleFor:hash];
        if (h.is_valid()) block(h);
    }
}

- (NSArray<TKTorrentStatus *> *)torrents {
    std::vector<lt::torrent_status> list = _ses->get_torrent_status([](lt::torrent_status const &) { return true; },
                             lt::torrent_handle::query_name | lt::torrent_handle::query_save_path | lt::torrent_handle::query_torrent_file
                                 | lt::torrent_handle::query_distributed_copies);
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:list.size()];
    for (auto const &st : list) {
        TKTorrentStatus *t = [TKTorrentStatus new];
        t.infoHash = HexOf(st.info_hashes.get_best());
        t.name = st.name.empty() ? t.infoHash : S(st.name);
        t.state = StateOf(st);
        t.savePath = S(st.save_path);
        t.currentTracker = S(st.current_tracker);
        t.errorMessage = st.errc ? S(st.errc.message()) : @"";
        t.wantedSize = st.total_wanted;
        t.wantedDone = st.total_wanted_done;
        t.allTimeDownload = std::max(st.all_time_download, st.total_payload_download);
        t.allTimeUpload = std::max(st.all_time_upload, st.total_payload_upload);
        t.sessionDownload = st.total_payload_download;
        t.sessionUpload = st.total_payload_upload;
        t.wasted = st.total_failed_bytes + st.total_redundant_bytes;
        bool const isPaused = static_cast<bool>(st.flags & lt::torrent_flags::paused);
        t.downloadRate = isPaused ? 0 : st.download_payload_rate;
        t.uploadRate = isPaused ? 0 : st.upload_payload_rate;
        t.progress = st.has_metadata ? (st.total_wanted > 0 ? double(st.total_wanted_done) / double(st.total_wanted) : 1.0) : 0.0;
        if (st.is_finished || st.is_seeding) t.progress = 1.0;
        int64_t const left = st.total_wanted - st.total_wanted_done;
        t.eta = (t.downloadRate > 0 && left > 0) ? left / t.downloadRate : 8640000;
        int64_t const base = st.all_time_download > 0 ? st.all_time_download : st.total_done;
        t.ratio = base > 0 ? MIN(9999.0, double(st.all_time_upload) / double(base)) : (st.all_time_upload > 0 ? 9999.0 : 0.0);
        t.availability = st.distributed_copies;
        t.numSeeds = st.num_seeds;
        t.numPeers = st.num_peers - st.num_seeds;
        t.numComplete = st.num_complete >= 0 ? st.num_complete : st.list_seeds;
        t.numIncomplete = st.num_incomplete >= 0 ? st.num_incomplete : st.list_peers - st.list_seeds;
        t.numConnections = st.num_connections;
        t.connectionsLimit = st.connections_limit;
        t.queuePosition = static_cast<int>(st.queue_position);
        t.piecesHave = st.num_pieces;
        t.addedTime = st.added_time;
        t.completedTime = st.completed_time;
        t.activeSeconds = st.active_duration.count();
        t.seedingSeconds = st.seeding_duration.count();
        t.sequential = static_cast<bool>(st.flags & lt::torrent_flags::sequential_download);
        bool const paused = static_cast<bool>(st.flags & lt::torrent_flags::paused);
        bool const managed = static_cast<bool>(st.flags & lt::torrent_flags::auto_managed);
        t.stopped = paused && !managed;
        t.forced = !paused && !managed;
        t.hasMetadata = st.has_metadata;

        auto ti = st.torrent_file.lock();
        if (ti) {
            auto const &fs = ti->layout();
            t.totalSize = fs.total_size();
            std::string rel = fs.num_files() == 1 ? fs.file_path(lt::file_index_t{0}) : ti->name();
            t.contentPath = [t.savePath stringByAppendingPathComponent:S(rel)];
        } else {
            t.totalSize = st.total_wanted;
            t.contentPath = [t.savePath stringByAppendingPathComponent:t.name];
        }
        [out addObject:t];
    }
    return out;
}

- (TKSessionStats *)stats {
    TKSessionStats *s = [TKSessionStats new];
    s.dhtNodes = _dhtNodes;
    s.hasIncomingConnections = _hasIncoming;
    s.sessionDownloaded = _recvPayload;
    s.sessionUploaded = _sentPayload;
    return s;
}

- (nullable TKTorrentInfo *)infoForTorrent:(NSString *)hash {
    lt::torrent_handle h = [self handleFor:hash];
    if (!h.is_valid()) return nil;
    TKTorrentInfo *info = [TKTorrentInfo new];
    info.magnetURI = S(lt::make_magnet_uri(h));
    if (auto ti = h.torrent_file()) {
        info.pieceSize = ti->piece_length();
        info.numPieces = ti->num_pieces();
        info.comment = S(ti->comment());
        info.creator = S(ti->creator());
        info.creationDate = ti->creation_date();
    } else {
        info.comment = @"";
        info.creator = @"";
    }
    return info;
}

- (NSArray<TKFile *> *)filesForTorrent:(NSString *)hash {
    lt::torrent_handle h = [self handleFor:hash];
    if (!h.is_valid()) return @[];
    auto ti = h.torrent_file();
    if (!ti) return @[];
    auto const &fs = ti->layout();
    std::vector<std::int64_t> progress = h.file_progress(lt::torrent_handle::piece_granularity);
    std::vector<lt::download_priority_t> prios = h.get_file_priorities();
    NSMutableArray *out = [NSMutableArray array];
    for (lt::file_index_t i : fs.file_range()) {
        if (fs.pad_file_at(i)) continue;
        int const idx = static_cast<int>(i);
        TKFile *f = [TKFile new];
        f.index = idx;
        f.path = S(fs.file_path(i));
        f.size = fs.file_size(i);
        f.progress = f.size > 0 && idx < (int)progress.size() ? double(progress[idx]) / double(f.size) : 1.0;
        f.priority = idx < (int)prios.size() ? static_cast<int>(static_cast<std::uint8_t>(prios[idx])) : 1;
        [out addObject:f];
    }
    return out;
}

- (void)setPriority:(int)priority forFiles:(NSArray<NSNumber *> *)indices inTorrent:(NSString *)hash {
    lt::torrent_handle h = [self handleFor:hash];
    if (!h.is_valid()) return;
    auto const p = lt::download_priority_t{static_cast<std::uint8_t>(MAX(0, MIN(7, priority)))};
    for (NSNumber *n in indices) h.file_priority(lt::file_index_t{n.intValue}, p);
}

- (NSArray<TKTracker *> *)trackersForTorrent:(NSString *)hash {
    lt::torrent_handle h = [self handleFor:hash];
    if (!h.is_valid()) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (auto const &ae : h.trackers()) {
        TKTracker *t = [TKTracker new];
        t.url = S(ae.url);
        t.tier = ae.tier;
        int seeds = -1, leeches = -1, downloaded = -1;
        bool updating = false, working = false, failing = false;
        std::string message;
        for (auto const &ep : ae.endpoints) {
            for (auto const &ih : ep.info_hashes) {
                updating |= ih.updating;
                if (ih.last_error) {
                    failing = true;
                    if (!working) message = ih.last_error.message();
                } else if (ih.start_sent || ih.scrape_complete >= 0) {
                    working = true;
                    message = ih.message;
                }
                seeds = std::max(seeds, ih.scrape_complete);
                leeches = std::max(leeches, ih.scrape_incomplete);
                downloaded = std::max(downloaded, ih.scrape_downloaded);
            }
        }
        t.status = working ? 2 : (updating ? 3 : (failing ? 4 : 1));
        t.seeds = seeds;
        t.leeches = leeches;
        t.downloaded = downloaded;
        t.message = S(message);
        [out addObject:t];
    }
    return out;
}

- (NSArray<TKPeer *> *)peersForTorrent:(NSString *)hash {
    lt::torrent_handle h = [self handleFor:hash];
    if (!h.is_valid()) return @[];
    std::vector<lt::peer_info> peers;
    h.get_peer_info(peers);
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:peers.size()];
    for (auto const &p : peers) {
        TKPeer *peer = [TKPeer new];
        peer.address = S(p.ip.address().to_string());
        peer.port = p.ip.port();
        peer.client = S(p.client);
        peer.progress = p.progress;
        peer.downloadRate = p.payload_down_speed;
        peer.uploadRate = p.payload_up_speed;
        peer.downloaded = p.total_download;
        peer.uploaded = p.total_upload;
        peer.connection = (p.flags & lt::peer_info::utp_socket) ? @"µTP" : @"BT";
        NSMutableString *f = [NSMutableString string];
        if ((p.flags & lt::peer_info::interesting) && !(p.flags & lt::peer_info::remote_choked)) [f appendString:@"D "];
        if ((p.flags & lt::peer_info::remote_interested) && !(p.flags & lt::peer_info::choked)) [f appendString:@"U "];
        if (p.flags & (lt::peer_info::rc4_encrypted | lt::peer_info::plaintext_encrypted)) [f appendString:@"E "];
        if (!(p.flags & lt::peer_info::local_connection)) [f appendString:@"I "];
        if (p.source & lt::peer_info::dht) [f appendString:@"H "];
        if (p.source & lt::peer_info::pex) [f appendString:@"X "];
        if (p.source & lt::peer_info::lsd) [f appendString:@"L "];
        peer.flags = [f stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        [out addObject:peer];
    }
    return out;
}

// MARK: Actions

- (void)startTorrents:(NSArray<NSString *> *)hashes {
    [self each:hashes do:^(lt::torrent_handle const &h) {
        h.clear_error();
        h.set_flags(lt::torrent_flags::auto_managed);
        h.resume();
    }];
}

- (void)stopTorrents:(NSArray<NSString *> *)hashes {
    [self each:hashes do:^(lt::torrent_handle const &h) {
        h.unset_flags(lt::torrent_flags::auto_managed);
        h.pause();
        [self requestSave:h];
    }];
}

- (void)forceStartTorrents:(NSArray<NSString *> *)hashes {
    [self each:hashes do:^(lt::torrent_handle const &h) {
        h.clear_error();
        h.unset_flags(lt::torrent_flags::auto_managed);
        h.resume();
    }];
}

- (void)recheckTorrents:(NSArray<NSString *> *)hashes {
    [self each:hashes do:^(lt::torrent_handle const &h) { h.force_recheck(); }];
}

- (void)reannounceTorrents:(NSArray<NSString *> *)hashes {
    [self each:hashes do:^(lt::torrent_handle const &h) {
        h.force_reannounce();
        h.force_dht_announce();
    }];
}

- (void)setSequential:(BOOL)sequential forTorrents:(NSArray<NSString *> *)hashes {
    [self each:hashes do:^(lt::torrent_handle const &h) {
        if (sequential) h.set_flags(lt::torrent_flags::sequential_download);
        else h.unset_flags(lt::torrent_flags::sequential_download);
    }];
}

- (void)queueTorrents:(NSArray<NSString *> *)hashes action:(TKQueueAction)action {
    [self each:hashes do:^(lt::torrent_handle const &h) {
        switch (action) {
            case TKQueueActionTop: h.queue_position_top(); break;
            case TKQueueActionUp: h.queue_position_up(); break;
            case TKQueueActionDown: h.queue_position_down(); break;
            case TKQueueActionBottom: h.queue_position_bottom(); break;
        }
    }];
}

- (void)moveTorrent:(NSString *)hash toPath:(NSString *)path {
    lt::torrent_handle h = [self handleFor:hash];
    if (h.is_valid()) h.move_storage(path.UTF8String ?: ".");
}

// MARK: DHT lookups

- (void)lookupDHTPeersForInfoHashes:(NSArray<NSString *> *)hashes {
    for (NSString *hash in hashes) {
        lt::sha1_hash h;
        if (!ParseHex(hash, h)) continue;
        {
            std::lock_guard<std::mutex> lock(_dhtMutex);
            if (_dhtPeers.size() > 5000) _dhtPeers.clear();  // bounded cache
            _dhtPeers.try_emplace(HexOf(h).UTF8String);
        }
        _ses->dht_get_peers(h);
    }
}

- (NSDictionary<NSString *, NSNumber *> *)dhtPeerCountsForInfoHashes:(NSArray<NSString *> *)hashes {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    std::lock_guard<std::mutex> lock(_dhtMutex);
    for (NSString *hash in hashes) {
        auto it = _dhtPeers.find(hash.lowercaseString.UTF8String ?: "");
        if (it != _dhtPeers.end() && !it->second.empty()) out[hash] = @(it->second.size());
    }
    return out;
}

+ (nullable NSString *)infoHashOfTorrentData:(NSData *)data {
    try {
        lt::span<char const> buf(static_cast<char const *>(data.bytes), static_cast<std::ptrdiff_t>(data.length));
        lt::add_torrent_params atp = lt::load_torrent_buffer(buf);
        return atp.ti ? HexOf(atp.ti->info_hashes().get_best()) : nil;
    } catch (...) {
        return nil;
    }
}

+ (int64_t)totalSizeOfTorrentData:(NSData *)data {
    try {
        lt::span<char const> buf(static_cast<char const *>(data.bytes), static_cast<std::ptrdiff_t>(data.length));
        lt::add_torrent_params atp = lt::load_torrent_buffer(buf);
        return atp.ti ? atp.ti->total_size() : -1;
    } catch (...) {
        return -1;
    }
}

// MARK: Shutdown

- (void)shutdown {
    std::lock_guard<std::mutex> lock(_shutdownMutex);
    if (!_ses) return;

    _ses->pause();
    [self saveAllResumeData:NO];
    auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
    while (_outstandingSaves > 0 && std::chrono::steady_clock::now() < deadline)
        std::this_thread::sleep_for(std::chrono::milliseconds(20));

    _running = false;
    if (_alertThread.joinable()) _alertThread.join();

    try {
        WriteFile(_stateFile, lt::write_session_params_buf(_ses->session_state(), lt::session_handle::save_dht_state));
    } catch (...) {}
    _ses.reset();  // blocks until the network thread has shut down
}

@end
