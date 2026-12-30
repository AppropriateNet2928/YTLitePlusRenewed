#import "YTDMPlayerViewController.h"
#import <MediaPlayer/MediaPlayer.h>
#import <AVKit/AVKit.h>
#import <objc/runtime.h>
#import <math.h>

NSNotificationName const YTDMPlaybackStateChangedNotification = @"YTDMPlaybackStateChangedNotification";
NSNotificationName const YTDMPlaybackDidFinishPlaylistNotification = @"YTDMPlaybackDidFinishPlaylistNotification";

// Borderless button with an enlarged, invisible hit area so flat icons stay
// easy to tap without drawing any plate behind them.
@interface YTDMFlatButton : UIButton
@property (nonatomic, assign) CGFloat hitSlop;
@end

@implementation YTDMFlatButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hitSlop <= 0) return [super pointInside:point withEvent:event];
    return CGRectContainsPoint(CGRectInset(self.bounds, -self.hitSlop, -self.hitSlop), point);
}
@end

// A slightly thicker seek track improves visibility without changing UISlider
// interaction, accessibility, value handling or the existing target actions.
@interface YTDMPlayerSlider : UISlider
@end

@implementation YTDMPlayerSlider
- (CGRect)trackRectForBounds:(CGRect)bounds {
    CGRect track = [super trackRectForBounds:bounds];
    track.size.height = 3.0;
    track.origin.y = CGRectGetMidY(bounds) - 1.5;
    return track;
}
@end


// ============================================================================
// HOSTING HELPERS
//
// Same logic the project already used successfully for presentation:
//
//   [self ytdm_parentViewController] ?: getTopMostController()
//
// ytdm_parentViewController walks the responder chain to the nearest real
// UIViewController; the top-most lookup walks presentedViewController forward
// from the active key window. Kept local to this file so Tweak.xm stays
// untouched.
// ============================================================================

static UIWindow *YTDMGetKeyWindow(void) {
    UIWindow *keyWindow = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive &&
            scene.activationState != UISceneActivationStateForegroundInactive) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) { keyWindow = window; break; }
        }
        if (keyWindow) break;
    }
    return keyWindow;
}

static UIViewController *YTDMGetTopMostController(void) {
    UIWindow *window = YTDMGetKeyWindow();
    if (!window) return nil;
    UIViewController *root = window.rootViewController;
    while (root.presentedViewController) {
        root = root.presentedViewController;
    }
    return root;
}

static UIViewController *YTDMParentViewController(id object) {
    UIResponder *responder = object;
    while ([responder nextResponder]) {
        responder = [responder nextResponder];
        if ([responder isKindOfClass:[UIViewController class]]) {
            return (UIViewController *)responder;
        }
    }
    return nil;
}

@interface YTDMPlaybackSession ()
@property (nonatomic, strong, readwrite) AVPlayer *player;
@property (nonatomic, strong, nullable, readwrite) YTDMDownloadItem *currentItem;
@property (nonatomic, copy, readwrite) NSArray<YTDMDownloadItem *> *playlist;
@property (nonatomic, assign, readwrite) NSInteger currentIndex;
@property (nonatomic, strong) id timeObserver;
@property (nonatomic, assign, readwrite) BOOL isAtEnd;
@end

@implementation YTDMPlaybackSession

+ (instancetype)sharedSession {
    static YTDMPlaybackSession *s;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ s = [YTDMPlaybackSession new]; });
    return s;
}

- (instancetype)init {
    if (self = [super init]) {
        _player = [AVPlayer new];
        _playbackRate = 1.0f;
        _playlist = @[];
        _currentIndex = NSNotFound;
        [self setupAudioSession];
        [self setupRemoteCommands];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(itemDidFinishPlaying:)
                                                     name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
    }
    return self;
}

- (void)setupAudioSession {
    AVAudioSession *audio = [AVAudioSession sharedInstance];
    [audio setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeMoviePlayback options:0 error:NULL];
    [audio setActive:YES error:NULL];
    if (@available(iOS 15.0, *)) {
        self.player.audiovisualBackgroundPlaybackPolicy = AVPlayerAudiovisualBackgroundPlaybackPolicyContinuesIfPossible;
    }
    self.player.allowsExternalPlayback = YES;
}

- (void)setupRemoteCommands {
    MPRemoteCommandCenter *rcc = [MPRemoteCommandCenter sharedCommandCenter];
    [rcc.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [self play]; return MPRemoteCommandHandlerStatusSuccess;
    }];
    [rcc.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [self pause]; return MPRemoteCommandHandlerStatusSuccess;
    }];
    [rcc.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [self togglePlayPause]; return MPRemoteCommandHandlerStatusSuccess;
    }];
    [rcc.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [self playNext]; return MPRemoteCommandHandlerStatusSuccess;
    }];
    [rcc.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [self playPrevious]; return MPRemoteCommandHandlerStatusSuccess;
    }];
    [rcc.changePlaybackPositionCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        MPChangePlaybackPositionCommandEvent *posEvent = (MPChangePlaybackPositionCommandEvent *)e;
        [self seekTo:posEvent.positionTime];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
}

- (void)updateNowPlayingInfo {
    if (!self.currentItem) {
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
        return;
    }
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[MPMediaItemPropertyTitle] = self.currentItem.title;
    info[MPMediaItemPropertyPlaybackDuration] = @(self.currentItem.duration);
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(CMTimeGetSeconds(self.player.currentTime));
    info[MPNowPlayingInfoPropertyPlaybackRate] = @(self.isPlaying ? self.playbackRate : 0.0);

    UIImage *thumb = [self.currentItem thumbnailImage];
    if (thumb) {
        info[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:thumb.size requestHandler:^UIImage *(CGSize size) {
            return thumb;
        }];
    }
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
}

- (void)playItem:(YTDMDownloadItem *)item inPlaylist:(NSArray<YTDMDownloadItem *> *)playlist index:(NSInteger)index {
    if (!item) return;
    self.playlist = playlist ?: @[item];
    self.currentIndex = index;
    self.currentItem = item;
    self.isAtEnd = NO;

    AVPlayerItem *pItem = [AVPlayerItem playerItemWithURL:item.fileURL];
    [self.player replaceCurrentItemWithPlayerItem:pItem];

    NSTimeInterval resume = [[YTDMDownloadsManager sharedManager] resumePositionForURL:item.fileURL];
    if (resume > 0) {
        [self.player seekToTime:CMTimeMakeWithSeconds(resume, NSEC_PER_SEC) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }
    [self play];
    [self updateNowPlayingInfo];
}

- (void)play {
    if (self.isAtEnd) {
        self.isAtEnd = NO;
        [self.player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }
    [self.player play];
    self.player.rate = self.playbackRate;
    self.isPlaying = YES;
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:YTDMPlaybackStateChangedNotification object:nil];
}

- (void)pause {
    [self.player pause];
    self.isPlaying = NO;
    [self saveCurrentProgress];
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:YTDMPlaybackStateChangedNotification object:nil];
}

- (void)togglePlayPause {
    if (self.isPlaying) [self pause]; else [self play];
}

- (void)seekTo:(NSTimeInterval)time {
    [self.player seekToTime:CMTimeMakeWithSeconds(time, NSEC_PER_SEC) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    [self updateNowPlayingInfo];
}

- (void)skipSeconds:(NSTimeInterval)seconds {
    NSTimeInterval cur = CMTimeGetSeconds(self.player.currentTime);
    NSTimeInterval target = MAX(0, MIN(cur + seconds, self.currentItem.duration));
    [self seekTo:target];
}

- (void)playNext {
    if (self.currentIndex == NSNotFound || self.currentIndex + 1 >= (NSInteger)self.playlist.count) return;
    NSInteger next = self.currentIndex + 1;
    [self playItem:self.playlist[next] inPlaylist:self.playlist index:next];
}

- (void)playPrevious {
    if (self.currentIndex == NSNotFound || self.currentIndex <= 0 || self.playlist.count == 0) return;
    NSInteger previous = self.currentIndex - 1;
    [self playItem:self.playlist[previous] inPlaylist:self.playlist index:previous];
}

- (void)replayCurrentItem {
    if (!self.currentItem) return;
    self.isAtEnd = NO;
    [self.player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    [self play];
}

- (void)setPlaylist:(NSArray<YTDMDownloadItem *> *)playlist {
    // CRITICAL: assign the IVAR, never the property.
    // The class extension redeclares `playlist` as readwrite, so writing
    // `self.playlist` inside its own setter re-enters this method forever
    // (infinite recursion -> stack exhaustion -> SIGSEGV on first play).
    if (!playlist) {
        _playlist = @[];
        self.currentIndex = NSNotFound;
        return;
    }

    // Re-anchor currentIndex onto the same item after a reorder, otherwise
    // next/previous would advance from the wrong position.
    YTDMDownloadItem *current = self.currentItem;
    NSInteger newIndex = NSNotFound;
    if (current) {
        NSUInteger found = [playlist indexOfObject:current];
        if (found != NSNotFound) newIndex = (NSInteger)found;
    }

    _playlist = [playlist copy];

    if (newIndex != NSNotFound) {
        self.currentIndex = newIndex;
    } else {
        self.currentIndex = playlist.count > 0 ? 0 : NSNotFound;
    }

    [[NSNotificationCenter defaultCenter] postNotificationName:YTDMPlaybackStateChangedNotification object:nil];
}

- (void)itemDidFinishPlaying:(NSNotification *)note {
    // AVPlayer notifications may arrive away from the main thread. Marshal
    // session/UI state transitions to main and ignore stale item completions.
    if (note.object && note.object != self.player.currentItem) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (note.object && note.object != self.player.currentItem) return;

        if (self.repeatEnabled) {
            [self replayCurrentItem];
            return;
        }

        BOOL hasFollowingItem = (self.currentIndex != NSNotFound &&
                                 self.currentIndex + 1 < (NSInteger)self.playlist.count);
        if (hasFollowingItem) {
            // Stop on the completed item. The user explicitly chooses Replay or Next.
            self.isAtEnd = YES;
            [self.player pause];
            self.isPlaying = NO;
            [self saveCurrentProgress];
            [self updateNowPlayingInfo];
            [[NSNotificationCenter defaultCenter] postNotificationName:YTDMPlaybackStateChangedNotification object:nil];
        } else {
            // A single item, or the final item in a playlist, closes the player.
            [self stop];
            [[NSNotificationCenter defaultCenter] postNotificationName:YTDMPlaybackDidFinishPlaylistNotification object:nil];
        }
    });
}
- (void)saveCurrentProgress {
    if (!self.currentItem) return;
    NSTimeInterval cur = CMTimeGetSeconds(self.player.currentTime);
    [[YTDMDownloadsManager sharedManager] saveResumePosition:cur duration:self.currentItem.duration forURL:self.currentItem.fileURL];
}

- (void)setPlaybackRate:(float)rate {
    _playbackRate = rate;
    if (self.isPlaying) self.player.rate = rate;
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:YTDMPlaybackStateChangedNotification object:nil];
}

- (void)stop {
    [self saveCurrentProgress];
    [self.player pause];
    [self.player replaceCurrentItemWithPlayerItem:nil];
    self.isPlaying = NO;
    self.isAtEnd = NO;
    self.currentItem = nil;
    self.playlist = @[];
    self.currentIndex = NSNotFound;
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
    [[NSNotificationCenter defaultCenter] postNotificationName:YTDMPlaybackStateChangedNotification object:nil];
}

@end

// ============================================================================
// PLAYER SURFACE VIEW (AVPlayerLayer wrapper)
// ============================================================================

@interface YTDMPlayerSurfaceView : UIView
@property (nonatomic, strong, readonly) AVPlayerLayer *playerLayer;
@end

@implementation YTDMPlayerSurfaceView
+ (Class)layerClass { return [AVPlayerLayer class]; }
- (AVPlayerLayer *)playerLayer { return (AVPlayerLayer *)self.layer; }
@end

// ============================================================================
// PLAYER VIEW CONTROLLER
// ============================================================================

@interface YTDMQueueViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) void (^onSelect)(NSInteger index);
@property (nonatomic, copy) void (^onReorder)(NSInteger from, NSInteger to);
@property (nonatomic, assign) NSInteger currentIndex;
@property (nonatomic, copy) NSArray<YTDMDownloadItem *> *items;
- (void)reloadQueue;
@end

@implementation YTDMQueueViewController {
    UITableView *_table;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"Playback Queue";

    _table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStylePlain];
    _table.dataSource = self;
    _table.delegate = self;
    _table.allowsSelectionDuringEditing = NO;
    _table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _table.editing = YES;              // rows show reorder handles
    _table.tableFooterView = [UIView new];
    UILabel *emptyLabel = [UILabel new];
    emptyLabel.text = @"Your playback queue is empty.";
    emptyLabel.textColor = [UIColor secondaryLabelColor];
    emptyLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    emptyLabel.textAlignment = NSTextAlignmentCenter;
    emptyLabel.numberOfLines = 2;
    _table.backgroundView = emptyLabel;
    [self.view addSubview:_table];

    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                      target:self
                                                      action:@selector(closeTapped)];
}

- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)reloadQueue { [_table reloadData]; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *ident = @"qcell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:ident];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:ident];

    YTDMDownloadItem *item = self.items[indexPath.row];
    cell.textLabel.text = item.title ?: @"Untitled";
    cell.textLabel.numberOfLines = 1;

    if (indexPath.row == self.currentIndex) {
        cell.textLabel.text = [@"▶ " stringByAppendingString:cell.textLabel.text];
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.detailTextLabel.text = @"Now playing";
    } else {
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.text = @"Up next";
    }
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.onSelect) self.onSelect(indexPath.row);
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    // The currently playing item keeps its position; upcoming items reorder.
    return indexPath.row != self.currentIndex;
}

- (void)tableView:(UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)sourceIndexPath toIndexPath:(NSIndexPath *)destinationIndexPath {
    if (self.onReorder) self.onReorder(sourceIndexPath.row, destinationIndexPath.row);
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    // Queue editing is for reordering only; no nonfunctional delete affordance.
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath {
    return NO;
}

@end

@interface YTDMPlayerViewController () <UIGestureRecognizerDelegate>
- (instancetype)initForExistingSession;

@property (nonatomic, strong) YTDMPlaybackSession *session;
@property (nonatomic, strong) YTDMPlayerSurfaceView *surfaceView;
@property (nonatomic, strong) UIView *overlayView;
@property (nonatomic, strong) CAGradientLayer *topShadeLayer;
@property (nonatomic, strong) CAGradientLayer *bottomShadeLayer;

// Top controls
@property (nonatomic, strong) YTDMFlatButton *dismissButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) AVRoutePickerView *routePicker;

// Center controls
@property (nonatomic, strong) YTDMFlatButton *playPauseButton;
@property (nonatomic, strong) YTDMFlatButton *skipBackButton;
@property (nonatomic, strong) YTDMFlatButton *skipForwardButton;
@property (nonatomic, strong) YTDMFlatButton *prevButton;
@property (nonatomic, strong) YTDMFlatButton *nextButton;

// Bottom controls
@property (nonatomic, strong) UISlider *timeSlider;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) UILabel *durationLabel;
@property (nonatomic, strong) YTDMFlatButton *settingsButton;
@property (nonatomic, strong) YTDMFlatButton *speedButton;
@property (nonatomic, strong) YTDMFlatButton *repeatButton;
@property (nonatomic, strong) YTDMFlatButton *aspectButton;



@property (nonatomic, strong) NSTimer *controlsTimer;
@property (nonatomic, assign) BOOL isScrubbing;
@property (nonatomic, assign) BOOL isAspectFill;
@property (nonatomic, strong) id timeObserver;

@end

// Symbol point sizes. These are the icons' optical sizes, NOT the button sizes
// — UIButton centres the image inside the button's bounds, so the symbol is
// never resampled into a plate.
static const CGFloat YTDMPlaySymbolSize = 34.0;
static const CGFloat YTDMSkipSymbolSize = 30.0;

@interface YTDMPlayerViewController (YTDMExistingSessionInitializer)
- (instancetype)initForExistingSession;
@end

static UIView *YTDMFindPivotBarView(UIView *root) {
    Class pivotClass = NSClassFromString(@"YTPivotBarView");
    if (pivotClass && [root isKindOfClass:pivotClass]) return root;
    for (UIView *child in root.subviews) {
        UIView *found = YTDMFindPivotBarView(child);
        if (found) return found;
    }
    return nil;
}

@interface YTDMMainWindowMiniPlayer : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIImageView *thumbnailView;
@property (nonatomic, strong) YTDMPlayerSurfaceView *videoPreviewView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) id timeObserver;
@property (nonatomic, assign) BOOL playerExpanded;
+ (instancetype)shared;
- (void)attachToMainWindow;
- (void)refresh;
@end

@implementation YTDMMainWindowMiniPlayer
+ (instancetype)shared {
    static YTDMMainWindowMiniPlayer *view;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ view = [[self alloc] initWithFrame:CGRectZero]; });
    return view;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithRed:0.07 green:0.07 blue:0.07 alpha:1.0];
        self.layer.cornerRadius = 0.0;
        self.layer.masksToBounds = YES;
        self.hidden = YES;
        self.thumbnailView = [UIImageView new];
        self.thumbnailView.contentMode = UIViewContentModeScaleAspectFill;
        self.thumbnailView.clipsToBounds = YES;
        [self addSubview:self.thumbnailView];
        self.videoPreviewView = [YTDMPlayerSurfaceView new];
        self.videoPreviewView.playerLayer.player = [YTDMPlaybackSession sharedSession].player;
        self.videoPreviewView.playerLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
        self.videoPreviewView.clipsToBounds = YES;
        [self addSubview:self.videoPreviewView];
        self.titleLabel = [UILabel new];
        self.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        self.titleLabel.textColor = UIColor.whiteColor;
        self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:self.titleLabel];
        self.playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
        self.playPauseButton.tintColor = UIColor.whiteColor;
        self.playPauseButton.accessibilityLabel = @"Pause";
        [self.playPauseButton setImage:[UIImage systemImageNamed:@"pause.fill"] forState:UIControlStateNormal];
        [self.playPauseButton addTarget:self action:@selector(togglePlayback) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:self.playPauseButton];
        self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        self.closeButton.tintColor = UIColor.whiteColor;
        self.closeButton.accessibilityLabel = @"Close mini-player";
        [self.closeButton setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
        [self.closeButton addTarget:self action:@selector(closePlayback) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:self.closeButton];
        self.progressTrack = [UIView new];
        self.progressTrack.backgroundColor = [UIColor colorWithWhite:1 alpha:0.22];
        [self addSubview:self.progressTrack];
        self.progressFill = [UIView new];
        self.progressFill.backgroundColor = [UIColor systemRedColor];
        [self.progressTrack addSubview:self.progressFill];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(expandPlayer)];
        tap.delegate = self;
        [self addGestureRecognizer:tap];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:YTDMPlaybackStateChangedNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:YTDMPlaybackDidFinishPlaylistNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(attachToMainWindow) name:UIApplicationDidBecomeActiveNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(attachToMainWindow) name:UIDeviceOrientationDidChangeNotification object:nil];
        __weak typeof(self) weakSelf = self;
        self.timeObserver = [[YTDMPlaybackSession sharedSession].player addPeriodicTimeObserverForInterval:CMTimeMakeWithSeconds(0.5, NSEC_PER_SEC)
                                                                                                     queue:dispatch_get_main_queue()
                                                                                                usingBlock:^(__unused CMTime time) {
            [weakSelf setNeedsLayout];
            [weakSelf layoutIfNeeded];
        }];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = CGRectGetHeight(self.bounds), w = CGRectGetWidth(self.bounds);
    self.thumbnailView.frame = CGRectMake(0, 0, 104, h - 2);
    self.videoPreviewView.frame = self.thumbnailView.frame;
    self.titleLabel.frame = CGRectMake(116, 0, MAX(30, w - 220), h - 2);
    self.playPauseButton.frame = CGRectMake(w - 104, 3, 44, h - 8);
    self.closeButton.frame = CGRectMake(w - 56, 3, 44, h - 8);
    self.progressTrack.frame = CGRectMake(0, h - 2, w, 2);
    NSTimeInterval duration = [YTDMPlaybackSession sharedSession].currentItem.duration;
    NSTimeInterval current = CMTimeGetSeconds([YTDMPlaybackSession sharedSession].player.currentTime);
    CGFloat fraction = (duration > 0 && isfinite(current)) ? MIN(1.0, MAX(0.0, current / duration)) : 0.0;
    self.progressFill.frame = CGRectMake(0, 0, w * fraction, 2);
}
- (void)attachToMainWindow {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self attachToMainWindow]; });
        return;
    }
    UIWindow *window = YTDMGetKeyWindow();
    if (!window) return;
    if (self.superview != window) [self removeFromSuperview];
    if (!self.superview) [window addSubview:self];
    UIEdgeInsets safe = window.safeAreaInsets;
    CGFloat width = CGRectGetWidth(window.bounds);
    CGFloat x = 0.0;
    UIView *pivotBar = YTDMFindPivotBarView(window);
    CGFloat y;
    if (pivotBar && !pivotBar.hidden && CGRectGetHeight(pivotBar.bounds) > 0.0) {
        CGRect barFrame = [pivotBar convertRect:pivotBar.bounds toView:window];
        y = CGRectGetMinY(barFrame) - 60.0;
    } else {
        y = CGRectGetHeight(window.bounds) - safe.bottom - 49.0 - 60.0;
    }
    self.frame = CGRectMake(x, MAX(safe.top + 8.0, y), width, 60.0);
    self.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin;
    [window bringSubviewToFront:self];
    [self refresh];
}
- (void)refresh {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; });
        return;
    }
    if (self.playerExpanded) { self.hidden = YES; return; }
    YTDMPlaybackSession *session = [YTDMPlaybackSession sharedSession];
    if (!session.currentItem) { self.hidden = YES; return; }
    self.titleLabel.text = session.currentItem.title ?: @"";
    self.thumbnailView.image = [session.currentItem thumbnailImage];
    self.videoPreviewView.playerLayer.player = session.player;
    [self.playPauseButton setImage:[UIImage systemImageNamed:(session.isPlaying ? @"pause.fill" : @"play.fill")] forState:UIControlStateNormal];
    self.playPauseButton.accessibilityLabel = session.isPlaying ? @"Pause" : @"Play";
    self.hidden = NO;
    [self setNeedsLayout];
    [self layoutIfNeeded];
}
- (void)expandPlayer {
    YTDMPlaybackSession *session = [YTDMPlaybackSession sharedSession];
    if (!session.currentItem) return;
    self.playerExpanded = YES;
    self.hidden = YES;
    UIViewController *presenter = YTDMGetTopMostController();
    if (!presenter) { self.playerExpanded = NO; self.hidden = NO; return; }
    YTDMPlayerViewController *player = [[YTDMPlayerViewController alloc] initForExistingSession];
    [presenter presentViewController:player animated:YES completion:nil];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    // The title/thumbnail area expands the player; the two transport buttons
    // must keep their own actions and must not also trigger expansion.
    return (touch.view == self || touch.view == self.thumbnailView ||
            [touch.view isDescendantOfView:self.thumbnailView] || touch.view == self.videoPreviewView ||
            [touch.view isDescendantOfView:self.videoPreviewView] || touch.view == self.titleLabel ||
            [touch.view isDescendantOfView:self.titleLabel] || touch.view == self.progressTrack);
}
- (void)togglePlayback { [[YTDMPlaybackSession sharedSession] togglePlayPause]; [self refresh]; }
- (void)closePlayback { [[YTDMPlaybackSession sharedSession] stop]; self.hidden = YES; }
@end

@implementation YTDMPlayerViewController

+ (void)installGlobalMiniPlayer { [[YTDMMainWindowMiniPlayer shared] attachToMainWindow]; }
+ (void)refreshGlobalMiniPlayer { [[YTDMMainWindowMiniPlayer shared] refresh]; }
+ (void)hideGlobalMiniPlayer {
    YTDMMainWindowMiniPlayer *mini = [YTDMMainWindowMiniPlayer shared];
    mini.playerExpanded = YES;
    mini.hidden = YES;
}
+ (void)showGlobalMiniPlayer {
    YTDMMainWindowMiniPlayer *mini = [YTDMMainWindowMiniPlayer shared];
    mini.playerExpanded = NO;
    [mini refresh];
}

- (instancetype)initForExistingSession {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _session = [YTDMPlaybackSession sharedSession];
        self.modalPresentationStyle = UIModalPresentationFullScreen;
        self.definesPresentationContext = YES;
    }
    return self;
}

- (instancetype)initWithItem:(YTDMDownloadItem *)item inPlaylist:(NSArray<YTDMDownloadItem *> *)playlist index:(NSInteger)index {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _session = [YTDMPlaybackSession sharedSession];
        // Must cover the whole screen. UIModalPresentationAutomatic resolves to
        // a page sheet on iOS 14+, which shows rounded corners and a backdrop.
        self.modalPresentationStyle = UIModalPresentationFullScreen;
        self.definesPresentationContext = YES;
        [_session playItem:item inPlaylist:playlist index:index];
        [YTDMPlayerViewController hideGlobalMiniPlayer];
    }
    return self;
}

- (BOOL)prefersStatusBarHidden { return YES; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    [self setupSurface];
    [self setupOverlay];
    [self setupGestures];
    [self setupTimeObserver];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(syncUI)
                                                 name:YTDMPlaybackStateChangedNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(playbackFinishedPlaylist)
                                                 name:YTDMPlaybackDidFinishPlaylistNotification object:nil];
    [self syncUI];
    [self resetControlsTimer];
}

- (void)setupSurface {
    self.surfaceView = [YTDMPlayerSurfaceView new];
    self.surfaceView.frame = self.view.bounds;
    self.surfaceView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.surfaceView.playerLayer.player = self.session.player;
    self.surfaceView.playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    [self.view addSubview:self.surfaceView];
}

- (void)setupOverlay {
    self.overlayView = [UIView new];
    self.overlayView.frame = self.view.bounds;
    self.overlayView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.overlayView.backgroundColor = UIColor.clearColor;
    [self.view addSubview:self.overlayView];

    // Cinematic edge shading keeps the video unobstructed while preserving
    // contrast for the floating controls at the top and bottom.
    self.topShadeLayer = [CAGradientLayer layer];
    self.topShadeLayer.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.72].CGColor,
                                  (id)[UIColor colorWithWhite:0 alpha:0.0].CGColor];
    self.topShadeLayer.locations = @[@0.0, @1.0];
    self.topShadeLayer.startPoint = CGPointMake(0.5, 0.0);
    self.topShadeLayer.endPoint = CGPointMake(0.5, 1.0);
    [self.overlayView.layer addSublayer:self.topShadeLayer];

    self.bottomShadeLayer = [CAGradientLayer layer];
    self.bottomShadeLayer.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.0].CGColor,
                                     (id)[UIColor colorWithWhite:0 alpha:0.84].CGColor];
    self.bottomShadeLayer.locations = @[@0.0, @1.0];
    self.bottomShadeLayer.startPoint = CGPointMake(0.5, 0.0);
    self.bottomShadeLayer.endPoint = CGPointMake(0.5, 1.0);
    [self.overlayView.layer addSublayer:self.bottomShadeLayer];

    // TOP BAR
    self.dismissButton = [YTDMFlatButton new];
    self.dismissButton.hitSlop = 12.0;
    UIImageSymbolConfiguration *topCfg =
        [UIImageSymbolConfiguration configurationWithPointSize:19
                                                         weight:UIImageSymbolWeightSemibold
                                                          scale:UIImageSymbolScaleLarge];
    [self.dismissButton setImage:[UIImage systemImageNamed:@"chevron.down" withConfiguration:topCfg]
                        forState:UIControlStateNormal];
    self.dismissButton.tintColor = [UIColor whiteColor];
    [self.dismissButton addTarget:self action:@selector(buttonPressedFeedback:) forControlEvents:UIControlEventTouchDown];
    [self.dismissButton addTarget:self action:@selector(buttonReleasedFeedback:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.dismissButton addTarget:self action:@selector(dismissTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.overlayView addSubview:self.dismissButton];

    self.titleLabel = [UILabel new];
    self.titleLabel.textColor = [UIColor whiteColor];
    self.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 1;
    [self.overlayView addSubview:self.titleLabel];

    if (@available(iOS 11.0, *)) {
        self.routePicker = [AVRoutePickerView new];
        self.routePicker.tintColor = [UIColor whiteColor];
        [self.overlayView addSubview:self.routePicker];
    }

    // CENTER CONTROLS
    // Play, previous and next use native SF Symbols. Skip Back/Forward use
    // matching custom interval artwork generated below.
    self.playPauseButton  = [self makeTransportIconWithSize:YTDMPlaySymbolSize action:@selector(playPauseTapped)];
    self.skipBackButton   = [self makeSkipIconBack:@selector(skipBackTapped)];
    self.skipForwardButton= [self makeSkipIconForward:@selector(skipFwdTapped)];
    self.prevButton       = [self makeTrackNavigationButtonPrevious:YES action:@selector(prevTapped)];
    self.nextButton       = [self makeTrackNavigationButtonPrevious:NO action:@selector(nextTapped)];

    // Stable per-control identities used for layout persistence keys.
    self.prevButton.tag        = 101;
    self.skipBackButton.tag    = 102;
    self.playPauseButton.tag   = 103;
    self.skipForwardButton.tag = 104;
    self.nextButton.tag        = 105;

    [self.overlayView addSubview:self.prevButton];
    [self.overlayView addSubview:self.skipBackButton];
    [self.overlayView addSubview:self.playPauseButton];
    [self.overlayView addSubview:self.skipForwardButton];
    [self.overlayView addSubview:self.nextButton];

    // BOTTOM CONTROLS
    self.timeSlider = [YTDMPlayerSlider new];
    self.timeSlider.minimumTrackTintColor = [UIColor whiteColor];
    self.timeSlider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.3];
    [self.timeSlider setThumbImage:[self makeThumbImage] forState:UIControlStateNormal];
    [self.timeSlider addTarget:self action:@selector(sliderTouchDown) forControlEvents:UIControlEventTouchDown];
    [self.timeSlider addTarget:self action:@selector(sliderValueChanged) forControlEvents:UIControlEventValueChanged];
    [self.timeSlider addTarget:self action:@selector(sliderTouchUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [self.overlayView addSubview:self.timeSlider];

    self.elapsedLabel = [self makeLabel];
    self.durationLabel = [self makeLabel];
    self.durationLabel.textAlignment = NSTextAlignmentRight;
    [self.overlayView addSubview:self.elapsedLabel];
    [self.overlayView addSubview:self.durationLabel];

    // Settings lives in the TOP bar (see viewDidLayoutSubviews).
    self.settingsButton = [self makeButton:@"gearshape.fill" size:19 action:@selector(settingsTapped)];

    // Speed: flat text button, no plate.
    self.speedButton = [YTDMFlatButton new];
    self.speedButton.hitSlop = 14.0;
    self.speedButton.tintColor = [UIColor whiteColor];
    self.speedButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [self.speedButton setTitle:@"1.0x" forState:UIControlStateNormal];
    [self.speedButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self.speedButton addTarget:self action:@selector(buttonPressedFeedback:) forControlEvents:UIControlEventTouchDown];
    [self.speedButton addTarget:self action:@selector(buttonReleasedFeedback:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.speedButton addTarget:self action:@selector(speedTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.overlayView addSubview:self.speedButton];

    self.repeatButton  = [self makeButton:@"repeat" size:19 action:@selector(repeatTapped)];
    self.aspectButton  = [self makeButton:@"arrow.up.left.and.arrow.down.right" size:19 action:@selector(aspectTapped)];

    [self.overlayView addSubview:self.settingsButton];
    [self.overlayView addSubview:self.repeatButton];
    [self.overlayView addSubview:self.aspectButton];
    // Tags for the bottom controls, assigned once they actually exist.
    self.settingsButton.tag = 109;
    self.speedButton.tag    = 107;
    self.repeatButton.tag   = 106;
    self.aspectButton.tag   = 108;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    BOOL landscape = w > h;
    CGFloat topSafe = MAX(self.view.safeAreaInsets.top, 20.0);
    CGFloat btmSafe = MAX(self.view.safeAreaInsets.bottom, 10.0);

    self.topShadeLayer.frame = CGRectMake(0, 0, w, MAX(150.0, h * 0.30));
    self.bottomShadeLayer.frame = CGRectMake(0, h * (landscape ? 0.53 : 0.58),
                                             w, h * (landscape ? 0.47 : 0.42));

    // Header: the AirPlay route picker remains the original AVRoutePickerView,
    // with its original size, tint, target behaviour and relative placement.
    CGFloat topSize = 40.0;
    self.dismissButton.frame = CGRectMake(12.0, topSafe + 4.0, topSize, topSize);
    self.settingsButton.frame = CGRectMake(w - 12.0 - topSize, topSafe + 4.0, topSize, topSize);
    if (self.routePicker) {
        self.routePicker.frame = CGRectMake(CGRectGetMinX(self.settingsButton.frame) - 40.0,
                                            topSafe + 6.0, 34.0, 34.0);
    }
    CGFloat titleLeft = CGRectGetMaxX(self.dismissButton.frame) + 6.0;
    CGFloat titleRight = self.routePicker ? CGRectGetMinX(self.routePicker.frame) - 6.0
                                          : CGRectGetMinX(self.settingsButton.frame) - 6.0;
    self.titleLabel.frame = CGRectMake(titleLeft, topSafe + 8.0,
                                       MAX(40.0, titleRight - titleLeft), 32.0);

    // Responsive transport row. It remains a clean, floating control cluster
    // without decorative button plates, and scales down on narrow screens.
    CGFloat stepSize = 48.0;
    CGFloat skipSize = 54.0;
    CGFloat playSize = 76.0;
    CGFloat gap = 12.0;
    CGFloat clusterWidth = stepSize * 2.0 + skipSize * 2.0 + playSize + gap * 4.0;
    CGFloat scale = MIN(1.0, MAX(0.78, (w - 28.0) / clusterWidth));
    stepSize *= scale;
    skipSize *= scale;
    playSize *= scale;
    gap *= scale;
    clusterWidth = stepSize * 2.0 + skipSize * 2.0 + playSize + gap * 4.0;

    CGFloat centerY = h * (landscape ? 0.46 : 0.48);
    CGFloat clusterX = (w - clusterWidth) * 0.5;
    self.prevButton.frame = CGRectMake(clusterX, centerY - stepSize * 0.5, stepSize, stepSize);
    self.skipBackButton.frame = CGRectMake(CGRectGetMaxX(self.prevButton.frame) + gap,
                                           centerY - skipSize * 0.5, skipSize, skipSize);
    self.playPauseButton.frame = CGRectMake(CGRectGetMaxX(self.skipBackButton.frame) + gap,
                                            centerY - playSize * 0.5, playSize, playSize);
    self.skipForwardButton.frame = CGRectMake(CGRectGetMaxX(self.playPauseButton.frame) + gap,
                                              centerY - skipSize * 0.5, skipSize, skipSize);
    self.nextButton.frame = CGRectMake(CGRectGetMaxX(self.skipForwardButton.frame) + gap,
                                       centerY - stepSize * 0.5, stepSize, stepSize);

    // Dedicated lower control area: seek bar, timestamps, then the options row.
    // The spacing is calculated from the bottom safe area in both orientations.
    CGFloat sliderY = h - btmSafe - 112.0;
    self.timeSlider.frame = CGRectMake(16.0, sliderY, w - 32.0, 28.0);
    self.elapsedLabel.frame = CGRectMake(16.0, sliderY + 25.0, 76.0, 19.0);
    self.durationLabel.frame = CGRectMake(w - 92.0, sliderY + 25.0, 76.0, 19.0);

    // Keep Loop's existing size, icon, tint logic and behaviour intact.
    CGFloat optSize = 38.0;
    CGFloat optGap = 34.0;
    CGFloat optionsWidth = optSize * 3.0 + optGap * 2.0;
    CGFloat optionsX = (w - optionsWidth) * 0.5;
    CGFloat optionsY = sliderY + 49.0;
    self.repeatButton.frame = CGRectMake(optionsX, optionsY, optSize, optSize);
    self.speedButton.frame = CGRectMake(optionsX + optSize + optGap, optionsY, optSize, optSize);
    self.aspectButton.frame = CGRectMake(optionsX + (optSize + optGap) * 2.0, optionsY, optSize, optSize);
}

- (void)setupGestures {
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(overlayTapped)];
    [self.view addGestureRecognizer:tap];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.view addGestureRecognizer:pan];
}

// The pan (swipe-to-dismiss) and the overlay tap live on self.view, which also
// contains every control. Without this, a tap on a button is stolen by the pan
// recogniser and the control appears to do nothing.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
        shouldReceiveTouch:(UITouch *)touch {
    // While customising, the per-button drag pan MUST receive the touch.
    // Blocking controls here is what previously made dragging do nothing.
    UIView *touched = touch.view;
    while (touched && touched != self.view) {
        if ([touched isKindOfClass:[UIControl class]] ||
            [touched isKindOfClass:[UISlider class]]) {
            return NO;
        }
        touched = touched.superview;
    }
    return YES;
}

- (void)setupTimeObserver {
    __weak typeof(self) weakSelf = self;
    self.timeObserver = [self.session.player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4)
                                                                          queue:dispatch_get_main_queue()
                                                                     usingBlock:^(CMTime time) {
        [weakSelf updatePlaybackProgress];
    }];
}

- (void)updatePlaybackProgress {
    if (self.isScrubbing || !self.session.currentItem) return;
    NSTimeInterval cur = CMTimeGetSeconds(self.session.player.currentTime);
    NSTimeInterval dur = self.session.currentItem.duration;
    if (dur > 0) {
        self.timeSlider.value = cur / dur;
        self.elapsedLabel.text = [self formatTime:cur];
        self.durationLabel.text = [self formatTime:dur];
    }
    [YTDMPlayerViewController refreshGlobalMiniPlayer];
}

- (void)syncUI {
    self.titleLabel.text = self.session.currentItem.title ?: @"";
    if (self.session.isAtEnd) {
        [self.playPauseButton setImage:[UIImage systemImageNamed:@"arrow.counterclockwise.circle.fill"
                                                  withConfiguration:[self ytdm_transportSymbolConfigurationWithSize:YTDMPlaySymbolSize]]
                              forState:UIControlStateNormal];
        self.playPauseButton.accessibilityLabel = @"Replay video";
    } else {
        [self setPlayPauseSymbolPlaying:self.session.isPlaying];
        self.playPauseButton.accessibilityLabel = self.session.isPlaying ? @"Pause" : @"Play";
    }
    [self.speedButton setTitle:[NSString stringWithFormat:@"%.2gx", self.session.playbackRate] forState:UIControlStateNormal];
    [self refreshSkipBadges];
    // Loop ON/OFF must be visually distinct. ON uses repeat.1 (repeat-one)
    // with a blue tint; OFF uses the plain repeat icon in neutral grey.
    // Deliberately NOT the YTKACE red appearance.
    NSString *repeatSymbol = self.session.repeatEnabled ? @"repeat.1" : @"repeat";
    if (![UIImage systemImageNamed:repeatSymbol]) repeatSymbol = @"repeat";
    UIImageSymbolConfiguration *repeatCfg =
        [UIImageSymbolConfiguration configurationWithPointSize:17
                                                          weight:UIImageSymbolWeightSemibold
                                                           scale:UIImageSymbolScaleMedium];
    [self.repeatButton setImage:[UIImage systemImageNamed:repeatSymbol withConfiguration:repeatCfg]
                        forState:UIControlStateNormal];
    self.repeatButton.tintColor = self.session.repeatEnabled
        ? [UIColor colorWithRed:0.3 green:0.55 blue:0.9 alpha:1.0]
        : [UIColor colorWithWhite:0.8 alpha:1.0];
    // Keep prev/next visible and full-white even when disabled; dim via alpha
    // instead, so they never look like an unmodified stock control.
    BOOL hasPrevious = self.session.currentIndex > 0 && self.session.playlist.count > 1;
    BOOL hasNext = self.session.currentIndex != NSNotFound &&
                   self.session.currentIndex + 1 < (NSInteger)self.session.playlist.count;
    self.prevButton.enabled = hasPrevious;
    self.nextButton.enabled = hasNext;
    self.prevButton.alpha = hasPrevious ? 1.0 : 0.45;
    self.nextButton.alpha = hasNext ? 1.0 : 0.45;
    [self.prevButton setImage:[self trackNavigationImagePrevious:YES enabled:self.prevButton.enabled] forState:UIControlStateNormal];
    [self.nextButton setImage:[self trackNavigationImagePrevious:NO enabled:self.nextButton.enabled] forState:UIControlStateNormal];
}

- (void)overlayTapped {
    BOOL hidden = self.overlayView.alpha < 0.1;
    [UIView animateWithDuration:0.25 animations:^{
        self.overlayView.alpha = hidden ? 1.0 : 0.0;
    }];
    if (hidden) [self resetControlsTimer];
}

- (void)resetControlsTimer {
    [self.controlsTimer invalidate];
    if (self.session.isPlaying) {
        self.controlsTimer = [NSTimer scheduledTimerWithTimeInterval:3.5 target:self selector:@selector(hideControls) userInfo:nil repeats:NO];
    }
}

- (void)hideControls {
    if (self.isScrubbing) return;
    [UIView animateWithDuration:0.25 animations:^{
        self.overlayView.alpha = 0.0;
    }];
}

- (void)playbackFinishedPlaylist {
    [self.controlsTimer invalidate];
    if (self.timeObserver) {
        [self.session.player removeTimeObserver:self.timeObserver];
        self.timeObserver = nil;
    }
    if (self.onDismiss) self.onDismiss();
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)dismissTapped {
    [self.controlsTimer invalidate];
    if (self.timeObserver) {
        [self.session.player removeTimeObserver:self.timeObserver];
        self.timeObserver = nil;
    }
    if (self.onDismiss) self.onDismiss();
    [self dismissViewControllerAnimated:YES completion:^{
        [YTDMPlayerViewController showGlobalMiniPlayer];
    }];
}

- (void)playPauseTapped {
    if (self.session.isAtEnd) [self.session replayCurrentItem];
    else [self.session togglePlayPause];
    [self resetControlsTimer];
}

- (void)skipBackTapped {
    NSTimeInterval interval = [[NSUserDefaults standardUserDefaults] integerForKey:@"YTDMRewindInterval"] ?: 10;
    [self.session skipSeconds:-interval];
    [self resetControlsTimer];
}

- (void)skipFwdTapped {
    NSTimeInterval interval = [[NSUserDefaults standardUserDefaults] integerForKey:@"YTDMForwardInterval"] ?: 10;
    [self.session skipSeconds:interval];
    [self resetControlsTimer];
}

- (void)prevTapped {
    [self.session playPrevious];
    [self resetControlsTimer];
}

- (void)nextTapped {
    [self.session playNext];
    [self resetControlsTimer];
}

- (void)repeatTapped {
    self.session.repeatEnabled = !self.session.repeatEnabled;
    if (self.session.repeatEnabled && self.session.isAtEnd) {
        [self.session replayCurrentItem];
    }
    [self syncUI];
    [self resetControlsTimer];
}

- (void)aspectTapped {
    self.isAspectFill = !self.isAspectFill;
    self.surfaceView.playerLayer.videoGravity = self.isAspectFill ? AVLayerVideoGravityResizeAspectFill : AVLayerVideoGravityResizeAspect;
    self.aspectButton.tintColor = self.isAspectFill ? [UIColor systemRedColor] : [UIColor whiteColor];
    [self resetControlsTimer];
}

- (void)speedTapped {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Playback Speed" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSNumber *> *speeds = @[@0.25, @0.5, @0.75, @1.0, @1.25, @1.5, @1.75, @2.0];
    for (NSNumber *s in speeds) {
        NSString *title = [NSString stringWithFormat:@"%.2gx", s.floatValue];
        if (fabs(s.floatValue - self.session.playbackRate) < 0.05) {
            title = [@"✓ " stringByAppendingString:title];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            self.session.playbackRate = s.floatValue;
            [self syncUI];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.speedButton;
        sheet.popoverPresentationController.sourceRect = self.speedButton.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)sliderTouchDown {
    self.isScrubbing = YES;
    [self.controlsTimer invalidate];
}

- (void)sliderValueChanged {
    NSTimeInterval dur = self.session.currentItem.duration;
    NSTimeInterval cur = self.timeSlider.value * dur;
    self.elapsedLabel.text = [self formatTime:cur];
}

- (void)sliderTouchUp {
    NSTimeInterval dur = self.session.currentItem.duration;
    NSTimeInterval target = self.timeSlider.value * dur;
    [self.session seekTo:target];
    self.isScrubbing = NO;
    [self resetControlsTimer];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    CGPoint trans = [pan translationInView:self.view];
    if (trans.y > 80 && pan.state == UIGestureRecognizerStateEnded) {
        [self dismissTapped];
    }
}

// ============================================================================
// CONTROL ARTWORK
//
// Play, previous and next retain native SF Symbols. Skip Back/Forward use a
// custom Retina-rendered circular arrow and interval label so all four values
// have consistent geometry in both directions.
// ============================================================================

- (UIImageSymbolConfiguration *)ytdm_transportSymbolConfigurationWithSize:(CGFloat)size {
    return [UIImageSymbolConfiguration configurationWithPointSize:size
                                                           weight:UIImageSymbolWeightSemibold
                                                            scale:UIImageSymbolScaleLarge];
}

// A borderless control showing one native SF Symbol. No background plate, no
// corner radius, no clipping — the system renders the glyph.
- (YTDMFlatButton *)makeSystemButton:(NSString *)symbol
                                size:(CGFloat)size
                              action:(SEL)action {
    YTDMFlatButton *btn = [YTDMFlatButton new];
    btn.hitSlop = 12.0;
    btn.backgroundColor = [UIColor clearColor];
    btn.tintColor = [UIColor whiteColor];
    btn.layer.cornerRadius = 0;
    btn.layer.borderWidth = 0;
    btn.layer.masksToBounds = NO;
    btn.contentEdgeInsets = UIEdgeInsetsZero;
    btn.imageView.contentMode = UIViewContentModeCenter;

    [btn setImage:[UIImage systemImageNamed:symbol
                        withConfiguration:[self ytdm_transportSymbolConfigurationWithSize:size]]
          forState:UIControlStateNormal];

    [btn addTarget:self action:@selector(buttonPressedFeedback:) forControlEvents:UIControlEventTouchDown];
    [btn addTarget:self action:@selector(buttonReleasedFeedback:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

// The centre transport control. Starts on play.fill; syncUI swaps it for
// pause.fill while the session is playing.
- (YTDMFlatButton *)makeTransportIconWithSize:(CGFloat)size action:(SEL)action {
    YTDMFlatButton *btn = [self makeSystemButton:@"play.fill" size:size action:action];
    btn.hitSlop = 14.0;
    return btn;
}

- (void)setPlayPauseSymbolPlaying:(BOOL)playing {
    NSString *symbol = playing ? @"pause.fill" : @"play.fill";
    [self.playPauseButton setImage:[UIImage systemImageNamed:symbol
                                           withConfiguration:[self ytdm_transportSymbolConfigurationWithSize:YTDMPlaySymbolSize]]
                          forState:UIControlStateNormal];
}

// Skip controls. Each side reads its own persisted interval and draws the
// selected number into its own circular-arrow glyph.
- (YTDMFlatButton *)makeSkipIconBack:(SEL)action  { return [self makeSkipIcon:YES  action:action]; }
- (YTDMFlatButton *)makeSkipIconForward:(SEL)action { return [self makeSkipIcon:NO action:action]; }

- (YTDMFlatButton *)makeSkipIcon:(BOOL)backwards action:(SEL)action {
    YTDMFlatButton *btn = [self makeSystemButton:(backwards ? @"gobackward" : @"goforward")
                                           size:YTDMSkipSymbolSize
                                         action:action];
    // Replace the temporary system glyph with the custom interval artwork.
    [btn setImage:[self ytdm_skipImageBackwards:backwards
                                       seconds:[self currentSkipSecondsBackwards:backwards]]
          forState:UIControlStateNormal];

    // Remember the direction so refreshSkipBadges can rebuild the symbol when
    // the configured interval changes.
    objc_setAssociatedObject(btn, @selector(currentSkipSecondsBackwards:),
                             @(backwards), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return btn;
}

// Draw the skip glyph ourselves so every supported interval (including 15 and
// 20 seconds) has identical geometry. Only the artwork changes; the button,
// hit target, settings keys and seek actions remain the existing ones.
- (UIImage *)ytdm_skipImageBackwards:(BOOL)backwards seconds:(NSInteger)seconds {
    CGSize canvas = CGSizeMake(64.0, 64.0);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = UIScreen.mainScreen.scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:canvas format:format];

    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rendererContext) {
        CGContextRef context = rendererContext.CGContext;
        CGContextSaveGState(context);
        if (backwards) {
            CGContextTranslateCTM(context, canvas.width, 0.0);
            CGContextScaleCTM(context, -1.0, 1.0);
        }

        CGPoint center = CGPointMake(32.0, 32.0);
        CGFloat radius = 19.5;
        CGFloat startAngle = (CGFloat)(135.0 * M_PI / 180.0);
        CGFloat endAngle = (CGFloat)(405.0 * M_PI / 180.0);
        UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:center
                                                          radius:radius
                                                      startAngle:startAngle
                                                        endAngle:endAngle
                                                       clockwise:YES];
        arc.lineWidth = 3.2;
        arc.lineCapStyle = kCGLineCapRound;
        arc.lineJoinStyle = kCGLineJoinRound;
        [[UIColor whiteColor] setStroke];
        [arc stroke];

        // Tangent-aligned arrow head at the end of the circular stroke.
        CGPoint tip = CGPointMake(center.x + radius * cos(endAngle),
                                  center.y + radius * sin(endAngle));
        CGPoint tangent = CGPointMake(-sin(endAngle), cos(endAngle));
        CGPoint normal = CGPointMake(-tangent.y, tangent.x);
        CGPoint base = CGPointMake(tip.x - tangent.x * 8.0, tip.y - tangent.y * 8.0);
        CGPoint wingA = CGPointMake(base.x + normal.x * 4.8, base.y + normal.y * 4.8);
        CGPoint wingB = CGPointMake(base.x - normal.x * 4.8, base.y - normal.y * 4.8);
        UIBezierPath *arrow = [UIBezierPath bezierPath];
        [arrow moveToPoint:wingA];
        [arrow addLineToPoint:tip];
        [arrow addLineToPoint:wingB];
        arrow.lineWidth = 3.2;
        arrow.lineCapStyle = kCGLineCapRound;
        arrow.lineJoinStyle = kCGLineJoinRound;
        [arrow stroke];
        CGContextRestoreGState(context);

        NSString *number = [NSString stringWithFormat:@"%ld", (long)seconds];
        UIFont *font = [UIFont systemFontOfSize:(seconds >= 10 ? 15.0 : 16.0)
                                         weight:UIFontWeightBold];
        NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
        paragraph.alignment = NSTextAlignmentCenter;
        NSDictionary *attributes = @{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: UIColor.whiteColor,
            NSParagraphStyleAttributeName: paragraph
        };
        [number drawInRect:CGRectMake(14.0, 23.0, 36.0, 20.0) withAttributes:attributes];
    }];
}

- (NSInteger)currentSkipSecondsBackwards:(BOOL)backwards {
    NSString *key = backwards ? @"YTDMRewindInterval" : @"YTDMForwardInterval";
    NSInteger stored = [[NSUserDefaults standardUserDefaults] integerForKey:key];
    return stored > 0 ? stored : 10;
}

- (void)refreshSkipBadges {
    for (UIButton *btn in @[self.skipBackButton, self.skipForwardButton]) {
        NSNumber *direction = objc_getAssociatedObject(btn, @selector(currentSkipSecondsBackwards:));
        if (!direction) continue;
        BOOL backwards = direction.boolValue;
        [btn setImage:[self ytdm_skipImageBackwards:backwards
                                           seconds:[self currentSkipSecondsBackwards:backwards]]
              forState:UIControlStateNormal];
    }
}



// Flat, borderless control. No background plate, no corner radius, no inset
// padding — just a crisp SF Symbol. `prominent` controls are larger.
- (YTDMFlatButton *)makeButton:(NSString *)symbol size:(CGFloat)size action:(SEL)action {
    return [self makeButton:symbol size:size prominent:NO action:action];
}

- (YTDMFlatButton *)makeButton:(NSString *)symbol size:(CGFloat)size prominent:(BOOL)prominent action:(SEL)action {
    YTDMFlatButton *btn = [YTDMFlatButton new];
    btn.hitSlop = 12.0;

    CGFloat pointSize = prominent ? MAX(size, 30.0) : MAX(size, 19.0);
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize
                                                         weight:UIImageSymbolWeightSemibold
                                                          scale:UIImageSymbolScaleLarge];

    UIImage *img = [UIImage systemImageNamed:symbol withConfiguration:cfg];
    [btn setImage:img forState:UIControlStateNormal];

    // Pressed look is handled by the transform/opacity animation below, not by
    // a red or dark state image.
    btn.tintColor = [UIColor whiteColor];
    btn.backgroundColor = [UIColor clearColor];
    btn.layer.cornerRadius = 0;
    btn.layer.borderWidth = 0;
    btn.layer.masksToBounds = NO;
    btn.contentEdgeInsets = UIEdgeInsetsZero;

    [btn addTarget:self action:@selector(buttonPressedFeedback:) forControlEvents:UIControlEventTouchDown];
    [btn addTarget:self action:@selector(buttonReleasedFeedback:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)buttonPressedFeedback:(UIButton *)btn {
    btn.layer.masksToBounds = NO;
    // Loop is intentionally exempt: preserve its original press treatment.
    BOOL isLoop = (btn == self.repeatButton);
    NSTimeInterval duration = isLoop ? 0.10 : 0.12;
    CGFloat scale = isLoop ? 0.86 : 0.93;
    CGFloat alpha = isLoop ? 0.55 : 0.76;
    [UIView animateWithDuration:duration delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        btn.transform = CGAffineTransformMakeScale(scale, scale);
        btn.alpha = alpha;
    } completion:nil];
}

- (void)buttonReleasedFeedback:(UIButton *)btn {
    NSTimeInterval duration = (btn == self.repeatButton) ? 0.16 : 0.18;
    [UIView animateWithDuration:duration delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        btn.transform = CGAffineTransformIdentity;
        btn.alpha = 1.0;
    } completion:nil];
}

- (UIImage *)trackNavigationImagePrevious:(BOOL)previous enabled:(BOOL)enabled {
    // A compact, purpose-drawn track-skip glyph; intentionally separate from
    // the circular 5/10/15/20-second seek controls.
    CGSize size = CGSizeMake(34.0, 30.0);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    (void)enabled; // UIButton alpha below supplies the disabled-state dimming.
    UIColor *ink = UIColor.whiteColor;
    CGContextSetStrokeColorWithColor(ctx, ink.CGColor);
    CGContextSetFillColorWithColor(ctx, ink.CGColor);
    CGContextSetLineWidth(ctx, 2.0);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGFloat barX = previous ? 5.0 : 27.0;
    CGContextMoveToPoint(ctx, barX, 5.0);
    CGContextAddLineToPoint(ctx, barX, 25.0);
    CGContextStrokePath(ctx);
    UIBezierPath *triangle = [UIBezierPath bezierPath];
    if (previous) {
        [triangle moveToPoint:CGPointMake(21.0, 5.0)];
        [triangle addLineToPoint:CGPointMake(9.0, 15.0)];
        [triangle addLineToPoint:CGPointMake(21.0, 25.0)];
    } else {
        [triangle moveToPoint:CGPointMake(13.0, 5.0)];
        [triangle addLineToPoint:CGPointMake(25.0, 15.0)];
        [triangle addLineToPoint:CGPointMake(13.0, 25.0)];
    }
    [triangle closePath];
    [ink setFill];
    [triangle fill];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

- (YTDMFlatButton *)makeTrackNavigationButtonPrevious:(BOOL)previous action:(SEL)action {
    YTDMFlatButton *button = [YTDMFlatButton new];
    button.hitSlop = 12.0;
    button.backgroundColor = UIColor.clearColor;
    button.tintColor = UIColor.whiteColor;
    button.accessibilityLabel = previous ? @"Previous video" : @"Next video";
    [button setImage:[self trackNavigationImagePrevious:previous enabled:YES] forState:UIControlStateNormal];
    [button addTarget:self action:@selector(buttonPressedFeedback:) forControlEvents:UIControlEventTouchDown];
    [button addTarget:self action:@selector(buttonReleasedFeedback:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UILabel *)makeLabel {
    UILabel *lbl = [UILabel new];
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    lbl.text = @"0:00";
    return lbl;
}

- (UIImage *)makeThumbImage {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(14, 14), NO, 0);
    UIBezierPath *p = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 14, 14)];
    [[UIColor whiteColor] setFill];
    [p fill];
    [[UIColor colorWithWhite:0 alpha:0.22] setStroke];
    p.lineWidth = 0.8;
    [p stroke];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

- (NSString *)formatTime:(NSTimeInterval)sec {
    if (!isfinite(sec) || sec < 0) return @"0:00";
    NSInteger s = (NSInteger)sec % 60;
    NSInteger m = ((NSInteger)sec / 60) % 60;
    NSInteger h = (NSInteger)sec / 3600;
    return h > 0 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)h, (long)m, (long)s]
                 : [NSString stringWithFormat:@"%ld:%02ld", (long)m, (long)s];
}

- (void)dealloc {
    [self.controlsTimer invalidate];
    if (self.timeObserver) {
        [self.session.player removeTimeObserver:self.timeObserver];
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// ============================================================================
// PLAYER SETTINGS
// ============================================================================

- (void)settingsTapped {
    [self resetControlsTimer];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Player Settings"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Rewind Interval"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *a) {
        [self presentSkipIntervalPickerForward:NO];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Forward Interval"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *a) {
        [self presentSkipIntervalPickerForward:YES];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Playback Queue"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *a) {
        [self showQueue];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.settingsButton;
        sheet.popoverPresentationController.sourceRect = self.settingsButton.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

// Rewind and forward are configured INDEPENDENTLY; each only writes its own key.
- (void)presentSkipIntervalPickerForward:(BOOL)isForward {
    NSArray<NSNumber *> *options = @[@5, @10, @15, @20];
    NSString *title = isForward ? @"Forward Interval" : @"Rewind Interval";
    NSString *key = isForward ? @"YTDMForwardInterval" : @"YTDMRewindInterval";

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSInteger stored = [ud integerForKey:key];
    NSInteger current = (stored > 0) ? stored : 10; // default 10s

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *opt in options) {
        NSString *label = [NSString stringWithFormat:@"%@ seconds", opt];
        if (opt.integerValue == current) label = [@"✓ " stringByAppendingString:label];
        [sheet addAction:[UIAlertAction actionWithTitle:label
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *a) {
            [ud setInteger:opt.integerValue forKey:key];
            // Reflect the new value on the skip buttons straight away.
            [self refreshSkipBadges];
            [self resetControlsTimer];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.settingsButton;
        sheet.popoverPresentationController.sourceRect = self.settingsButton.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

// ============================================================================
// PLAYBACK QUEUE
//
// The queue is a VIEW over the existing YTDMPlaybackSession playlist. It never
// creates a second AVPlayer or a parallel playback state — selecting a row
// calls the session's own playItem:inPlaylist:index:.
// ============================================================================

- (void)showQueue {
    [self resetControlsTimer];
    [YTDMPlayerViewController presentPlaybackQueueFromViewController:self];
}

+ (void)presentPlaybackQueueFromViewController:(UIViewController *)presenter {
    if (!presenter) return;

    YTDMPlaybackSession *session = [YTDMPlaybackSession sharedSession];
    YTDMQueueViewController *queue = [YTDMQueueViewController new];
    queue.items = session.playlist ?: @[];
    queue.currentIndex = session.currentIndex;

    __weak YTDMQueueViewController *weakQueue = queue;
    queue.onSelect = ^(NSInteger index) {
        NSArray<YTDMDownloadItem *> *currentItems = session.playlist ?: @[];
        if (index < 0 || index >= (NSInteger)currentItems.count) return;
        [session playItem:currentItems[index] inPlaylist:currentItems index:index];
        weakQueue.items = session.playlist;
        weakQueue.currentIndex = session.currentIndex;
        [weakQueue reloadQueue];
    };
    queue.onReorder = ^(NSInteger from, NSInteger to) {
        NSMutableArray<YTDMDownloadItem *> *updated = [session.playlist mutableCopy];
        if (from < 0 || to < 0 || from >= (NSInteger)updated.count || to >= (NSInteger)updated.count) return;
        YTDMDownloadItem *moved = updated[from];
        [updated removeObjectAtIndex:from];
        [updated insertObject:moved atIndex:to];
        [session setPlaylist:updated];
        weakQueue.items = session.playlist;
        weakQueue.currentIndex = session.currentIndex;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakQueue reloadQueue];
        });
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:queue];
    [presenter presentViewController:nav animated:YES completion:nil];
}

@end
