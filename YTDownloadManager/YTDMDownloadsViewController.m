#import "YTDMDownloadsViewController.h"
#import "YTDMDownloadsManager.h"
#import "YTDMPlayerViewController.h"
#import <Photos/Photos.h>

@interface YTDMDownloadCardCell : UICollectionViewCell
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIImageView *thumbnailView;
@property (nonatomic, strong) UILabel *durationBadge;
@property (nonatomic, strong) UILabel *qualityBadge;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIButton *moreButton;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, assign) CGFloat watchedRatio;
@property (nonatomic, copy, nullable) void (^onMoreTap)(UIView *sourceView);
- (void)configureWithItem:(YTDMDownloadItem *)item;
@end

@implementation YTDMDownloadCardCell

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = [UIColor clearColor];

        _cardView = [UIView new];
        _cardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _cardView.layer.cornerRadius = 16.0;
        _cardView.layer.masksToBounds = NO;
        _cardView.layer.borderWidth = 0.5;
        _cardView.layer.borderColor = [UIColor separatorColor].CGColor;
        _cardView.layer.shadowColor = [UIColor blackColor].CGColor;
        _cardView.layer.shadowOpacity = 0.055;
        _cardView.layer.shadowRadius = 9.0;
        _cardView.layer.shadowOffset = CGSizeMake(0.0, 3.0);
        [self.contentView addSubview:_cardView];

        _thumbnailView = [UIImageView new];
        _thumbnailView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbnailView.clipsToBounds = YES;
        _thumbnailView.layer.cornerRadius = 14.0;
        if (@available(iOS 11.0, *)) {
            _thumbnailView.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner;
        }
        _thumbnailView.backgroundColor = [UIColor tertiarySystemGroupedBackgroundColor];
        [_cardView addSubview:_thumbnailView];

        _qualityBadge = [self makeBadge];
        [_cardView addSubview:_qualityBadge];

        _durationBadge = [self makeBadge];
        [_cardView addSubview:_durationBadge];

        _progressTrack = [UIView new];
        _progressTrack.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.3];
        _progressTrack.hidden = YES;
        [_thumbnailView addSubview:_progressTrack];

        _progressFill = [UIView new];
        _progressFill.backgroundColor = [UIColor systemRedColor];
        [_progressTrack addSubview:_progressFill];

        _titleLabel = [UILabel new];
        _titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 2;
        [_cardView addSubview:_titleLabel];

        _metaLabel = [UILabel new];
        _metaLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        [_cardView addSubview:_metaLabel];

        _moreButton = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration *moreConfig = [UIImageSymbolConfiguration configurationWithPointSize:15.0
                                                                                                   weight:UIImageSymbolWeightSemibold];
        [_moreButton setImage:[UIImage systemImageNamed:@"ellipsis" withConfiguration:moreConfig]
                     forState:UIControlStateNormal];
        _moreButton.tintColor = [UIColor secondaryLabelColor];
        _moreButton.backgroundColor = [UIColor tertiarySystemFillColor];
        _moreButton.layer.cornerRadius = 15.0;
        _moreButton.clipsToBounds = YES;
        [_moreButton addTarget:self action:@selector(moreTapped) forControlEvents:UIControlEventTouchUpInside];
        [_cardView addSubview:_moreButton];
    }
    return self;
}

- (UILabel *)makeBadge {
    UILabel *lbl = [UILabel new];
    lbl.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.75];
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
    lbl.layer.cornerRadius = 4.0;
    lbl.layer.masksToBounds = YES;
    lbl.textAlignment = NSTextAlignmentCenter;
    return lbl;
}

- (void)configureWithItem:(YTDMDownloadItem *)item {
    self.titleLabel.text = item.title;
    self.metaLabel.text = [NSString stringWithFormat:@"%@  ·  %@", [item formattedFileSize], [item formattedDate]];
    self.durationBadge.text = [NSString stringWithFormat:@" %@ ", [item formattedDuration]];
    self.qualityBadge.text = [NSString stringWithFormat:@" %@ ", item.qualityLabel ?: (item.isAudio ? @"AUDIO" : @"VIDEO")];
    self.watchedRatio = item.watchedRatio;

    UIImage *thumb = [item thumbnailImage];
    if (thumb) {
        self.thumbnailView.image = thumb;
        self.thumbnailView.contentMode = UIViewContentModeScaleAspectFill;
        self.thumbnailView.tintColor = nil;
    } else {
        NSString *iconName = item.isAudio ? @"music.note" : @"play.rectangle.fill";
        self.thumbnailView.image = [UIImage systemImageNamed:iconName];
        self.thumbnailView.tintColor = [UIColor tertiaryLabelColor];
        self.thumbnailView.contentMode = UIViewContentModeCenter;
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);
    self.cardView.frame = CGRectMake(14.0, 5.0, w - 28.0, h - 10.0);

    CGFloat cardW = CGRectGetWidth(self.cardView.bounds);
    CGFloat cardH = CGRectGetHeight(self.cardView.bounds);
    CGFloat thumbW = MIN(132.0, MAX(108.0, cardW * 0.32));
    self.thumbnailView.frame = CGRectMake(0.0, 0.0, thumbW, cardH);

    CGFloat badgeY = cardH - 24.0;
    CGFloat qualityW = MAX(46.0, [self.qualityBadge sizeThatFits:CGSizeMake(100.0, 18.0)].width + 8.0);
    CGFloat durationW = MAX(42.0, [self.durationBadge sizeThatFits:CGSizeMake(80.0, 18.0)].width + 8.0);
    self.qualityBadge.frame = CGRectMake(7.0, badgeY, qualityW, 18.0);
    self.durationBadge.frame = CGRectMake(thumbW - durationW - 7.0, badgeY, durationW, 18.0);

    CGFloat infoX = thumbW + 14.0;
    CGFloat moreSize = 30.0;
    CGFloat infoW = MAX(40.0, cardW - infoX - moreSize - 18.0);
    self.titleLabel.frame = CGRectMake(infoX, 13.0, infoW, MAX(38.0, cardH - 43.0));
    self.metaLabel.frame = CGRectMake(infoX, cardH - 27.0, infoW, 16.0);
    self.moreButton.frame = CGRectMake(cardW - moreSize - 8.0, 9.0, moreSize, moreSize);

    if (self.watchedRatio > 0.02 && self.watchedRatio < 0.98) {
        self.progressTrack.hidden = NO;
        self.progressTrack.frame = CGRectMake(0.0, cardH - 3.0, thumbW, 3.0);
        self.progressFill.frame = CGRectMake(0.0, 0.0, thumbW * MIN(1.0, MAX(0.0, self.watchedRatio)), 3.0);
    } else {
        self.progressTrack.hidden = YES;
    }
}

- (void)moreTapped {
    if (self.onMoreTap) self.onMoreTap(self.moreButton);
}

@end

// ============================================================================
// DOWNLOADS VIEW CONTROLLER
// ============================================================================

@interface YTDMDownloadsViewController () <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate>

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UILabel *headerTitleLabel;
@property (nonatomic, strong) UIButton *queueButton;
@property (nonatomic, strong) UIButton *sortButton;
@property (nonatomic, strong) UIButton *reorderButton;
@property (nonatomic, strong) UISegmentedControl *segmentControl;
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UILongPressGestureRecognizer *reorderLongPress;
@property (nonatomic, assign) BOOL isMovingItem;
@property (nonatomic, strong) UIView *emptyView;

@property (nonatomic, copy) NSArray<YTDMDownloadItem *> *items;
@property (nonatomic, assign) NSInteger sortIndex; // 0: Newest, 1: Oldest, 2: Name, 3: Size
@property (nonatomic, assign) BOOL isReordering;

@end

@implementation YTDMDownloadsViewController

// ============================================================================
// PLAYER PRESENTATION
//
// Uses the project's own proven presenter, unchanged from the build that
// shipped and worked:
//
//     [self ytdm_parentViewController] ?: getTopMostController()
//
// ytdm_parentViewController walks the responder chain to the nearest real
// UIViewController; getTopMostController walks presentedViewController to the
// front of the active key window, matching the pattern already used by the
// project and by the player itself.
// ============================================================================

- (UIViewController *)ytdm_hostPresenter {
    // Same pattern the project already used successfully:
    //   [self ytdm_parentViewController] ?: getTopMostController()
    UIViewController *parent = nil;
    UIResponder *responder = self;
    while ([responder nextResponder]) {
        responder = [responder nextResponder];
        if ([responder isKindOfClass:[UIViewController class]]) {
            parent = (UIViewController *)responder;
            break;
        }
    }
    if (!parent) {
        UIWindow *window = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            if (scene.activationState != UISceneActivationStateForegroundActive &&
                scene.activationState != UISceneActivationStateForegroundInactive) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { window = w; break; }
            }
            if (window) break;
        }
        UIViewController *top = window.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        parent = top;
    }
    return parent ?: self;
}

- (void)ytdm_presentPlayerForItem:(YTDMDownloadItem *)item
                         playlist:(NSArray<YTDMDownloadItem *> *)playlist
                            index:(NSInteger)index {

    if (!item) return;

    YTDMPlayerViewController *player =
        [[YTDMPlayerViewController alloc] initWithItem:item
                                            inPlaylist:playlist
                                                 index:index];

    __weak typeof(self) weakSelf = self;
    player.onDismiss = ^{
        [weakSelf reloadFiles];
        [weakSelf syncMiniPlayer];
    };

    [[self ytdm_hostPresenter] presentViewController:player animated:YES completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    // Once a manual order has been saved, show it on later visits and launches.
    NSArray *savedOrder = [[NSUserDefaults standardUserDefaults] arrayForKey:@"YTDM_DownloadsOrder"];
    self.sortIndex = savedOrder.count > 0 ? 4 : 0;

    [self setupHeader];
    [self setupCollectionView];
    [self setupEmptyView];
    [YTDMPlayerViewController installGlobalMiniPlayer];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadFiles)
                                                 name:YTDMDownloadsLibraryChangedNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(syncMiniPlayer)
                                                 name:YTDMPlaybackStateChangedNotification object:nil];
    [self reloadFiles];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadFiles];
    [self syncMiniPlayer];
}

- (void)setupHeader {
    self.headerView = [UIView new];
    self.headerView.backgroundColor = [UIColor systemBackgroundColor];
    [self.view addSubview:self.headerView];

    self.headerTitleLabel = [UILabel new];
    self.headerTitleLabel.text = @"Downloads";
    self.headerTitleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    self.headerTitleLabel.textColor = [UIColor labelColor];
    [self.headerView addSubview:self.headerTitleLabel];

    // Queue button
    self.queueButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    [self.queueButton setImage:[UIImage systemImageNamed:@"list.bullet.rectangle.portrait" withConfiguration:cfg] forState:UIControlStateNormal];
    self.queueButton.tintColor = [UIColor labelColor];
    self.queueButton.backgroundColor = [UIColor tertiarySystemFillColor];
    self.queueButton.layer.cornerRadius = 12.0;
    [self.queueButton addTarget:self action:@selector(openQueueTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.queueButton];

    // Sort button
    self.sortButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.sortButton setImage:[UIImage systemImageNamed:@"arrow.up.arrow.down" withConfiguration:cfg] forState:UIControlStateNormal];
    self.sortButton.tintColor = [UIColor labelColor];
    self.sortButton.backgroundColor = [UIColor tertiarySystemFillColor];
    self.sortButton.layer.cornerRadius = 12.0;
    [self.sortButton addTarget:self action:@selector(sortTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.sortButton];

    // Reorder button — enables "Order however you want" in the Downloads tab
    self.reorderButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.reorderButton setImage:[UIImage systemImageNamed:@"arrow.up.arrow.down.circle" withConfiguration:cfg] forState:UIControlStateNormal];
    self.reorderButton.tintColor = [UIColor labelColor];
    self.reorderButton.backgroundColor = [UIColor tertiarySystemFillColor];
    self.reorderButton.layer.cornerRadius = 12.0;
    [self.reorderButton addTarget:self action:@selector(reorderTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.reorderButton];

    // Segments
    self.segmentControl = [[UISegmentedControl alloc] initWithItems:@[@"All", @"Videos", @"Audio"]];
    self.segmentControl.selectedSegmentIndex = 0;
    [self.segmentControl addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    [self.headerView addSubview:self.segmentControl];
}

- (void)setupCollectionView {
    UICollectionViewFlowLayout *layout = [UICollectionViewFlowLayout new];
    layout.scrollDirection = UICollectionViewScrollDirectionVertical;
    layout.minimumLineSpacing = 5.0;

    self.collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    self.collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    self.collectionView.alwaysBounceVertical = YES;
    self.collectionView.contentInset = UIEdgeInsetsMake(4.0, 0.0, 12.0, 0.0);
    [self.collectionView registerClass:[YTDMDownloadCardCell class] forCellWithReuseIdentifier:@"CardCell"];
    [self.view addSubview:self.collectionView];

    // A native-feeling long-press reorder gesture is used instead of enabling
    // external drag interaction without implementing drag/drop delegates.
    self.reorderLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                           action:@selector(handleReorderLongPress:)];
    self.reorderLongPress.minimumPressDuration = 0.32;
    self.reorderLongPress.allowableMovement = 12.0;
    self.reorderLongPress.cancelsTouchesInView = YES;
    self.reorderLongPress.delegate = self;
    [self.collectionView addGestureRecognizer:self.reorderLongPress];
}

- (void)setupEmptyView {
    self.emptyView = [UIView new];
    self.emptyView.hidden = YES;
    [self.view addSubview:self.emptyView];

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"tray.and.arrow.down.fill"]];
    icon.tintColor = [UIColor tertiaryLabelColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [self.emptyView addSubview:icon];

    UILabel *title = [UILabel new];
    title.text = @"No Downloads Yet";
    title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
    title.textColor = [UIColor labelColor];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [self.emptyView addSubview:title];

    UILabel *sub = [UILabel new];
    sub.text = @"Videos and audio saved from YTDM will appear here.";
    sub.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    sub.textColor = [UIColor secondaryLabelColor];
    sub.textAlignment = NSTextAlignmentCenter;
    sub.numberOfLines = 2;
    sub.translatesAutoresizingMaskIntoConstraints = NO;
    [self.emptyView addSubview:sub];

    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:self.emptyView.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:self.emptyView.centerYAnchor constant:-40],
        [icon.widthAnchor constraintEqualToConstant:64],
        [icon.heightAnchor constraintEqualToConstant:64],
        [title.topAnchor constraintEqualToAnchor:icon.bottomAnchor constant:14],
        [title.centerXAnchor constraintEqualToAnchor:self.emptyView.centerXAnchor],
        [sub.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:6],
        [sub.centerXAnchor constraintEqualToAnchor:self.emptyView.centerXAnchor],
        [sub.widthAnchor constraintEqualToConstant:260]
    ]];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    CGFloat topSafe = self.view.safeAreaInsets.top;

    CGFloat headerH = 92.0;
    self.headerView.frame = CGRectMake(0.0, topSafe, w, headerH);
    self.headerTitleLabel.frame = CGRectMake(16.0, 7.0, 160.0, 32.0);

    CGFloat buttonSize = 36.0;
    CGFloat buttonGap = 9.0;
    CGFloat right = w - 14.0;
    self.sortButton.frame = CGRectMake(right - buttonSize, 5.0, buttonSize, buttonSize);
    self.queueButton.frame = CGRectMake(right - buttonSize * 2.0 - buttonGap, 5.0, buttonSize, buttonSize);
    self.reorderButton.frame = CGRectMake(right - buttonSize * 3.0 - buttonGap * 2.0, 5.0, buttonSize, buttonSize);
    self.segmentControl.frame = CGRectMake(16.0, 48.0, w - 32.0, 32.0);

    CGFloat collectionY = topSafe + headerH + 5.0;
    self.collectionView.frame = CGRectMake(0.0, collectionY, w, MAX(0.0, h - collectionY));
    self.emptyView.frame = self.collectionView.frame;

}

- (void)reloadFiles {
    NSArray *raw;
    if (self.segmentControl.selectedSegmentIndex == 1) {
        raw = [[YTDMDownloadsManager sharedManager] videoDownloads];
    } else if (self.segmentControl.selectedSegmentIndex == 2) {
        raw = [[YTDMDownloadsManager sharedManager] audioDownloads];
    } else {
        raw = [[YTDMDownloadsManager sharedManager] allDownloads];
    }

    NSMutableArray *sorted = [raw mutableCopy];
    if (self.isReordering) {
        // Manual order already applied by YTDMDownloadsManager.allDownloads.
        // A date/name/size sort would discard it, so skip sorting entirely.
    } else if (self.sortIndex == 0) { // Newest
        [sorted sortUsingComparator:^NSComparisonResult(YTDMDownloadItem *a, YTDMDownloadItem *b) {
            return [b.dateAdded compare:a.dateAdded];
        }];
    } else if (self.sortIndex == 1) { // Oldest
        [sorted sortUsingComparator:^NSComparisonResult(YTDMDownloadItem *a, YTDMDownloadItem *b) {
            return [a.dateAdded compare:b.dateAdded];
        }];
    } else if (self.sortIndex == 2) { // Name A-Z
        [sorted sortUsingComparator:^NSComparisonResult(YTDMDownloadItem *a, YTDMDownloadItem *b) {
            return [a.title localizedCaseInsensitiveCompare:b.title];
        }];
    } else if (self.sortIndex == 3) { // Size largest
        [sorted sortUsingComparator:^NSComparisonResult(YTDMDownloadItem *a, YTDMDownloadItem *b) {
            return [@(b.fileSize) compare:@(a.fileSize)];
        }];
    }

    self.items = sorted;
    self.emptyView.hidden = self.items.count > 0;
    [self.collectionView reloadData];
}

- (void)segmentChanged {
    [self reloadFiles];
}

- (void)openQueueTapped {
    // Queue is a view of the active playback session, not a shortcut that
    // starts the first downloaded file. With no active playlist it opens the
    // same interface in its empty state.
    [YTDMPlayerViewController presentPlaybackQueueFromViewController:self];
}

- (void)sortTapped {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Sort Downloads" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *opts = @[@"Date (Newest First)", @"Date (Oldest First)", @"Title (A - Z)", @"File Size (Largest First)"];
    for (NSInteger i = 0; i < opts.count; i++) {
        NSString *title = (self.sortIndex == i) ? [@"✓ " stringByAppendingString:opts[i]] : opts[i];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            self.sortIndex = i;
            [self reloadFiles];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.sortButton;
        sheet.popoverPresentationController.sourceRect = self.sortButton.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

// The mini-player is hosted by the main YouTube window, not this tab.
- (void)syncMiniPlayer {
    [YTDMPlayerViewController refreshGlobalMiniPlayer];
}

// CollectionView DataSource & Delegate
- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)s {
    return self.items.count;
}

- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)l sizeForItemAtIndexPath:(NSIndexPath *)ip {
    return CGSizeMake(cv.bounds.size.width, 112.0);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
    YTDMDownloadCardCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"CardCell" forIndexPath:ip];
    YTDMDownloadItem *item = self.items[ip.item];
    [cell configureWithItem:item];

    __weak typeof(self) weakSelf = self;
    cell.onMoreTap = ^(UIView *src) {
        [weakSelf showMenuForItem:item fromView:src];
    };
    return cell;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
    if (self.isReordering) {
        [cv deselectItemAtIndexPath:ip animated:NO];
        return;
    }
    YTDMDownloadItem *item = self.items[ip.item];
    [self ytdm_presentPlayerForItem:item playlist:self.items index:ip.item];
}

- (void)showMenuForItem:(YTDMDownloadItem *)item fromView:(UIView *)src {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:item.title message:nil preferredStyle:UIAlertControllerStyleActionSheet];

    [sheet addAction:[UIAlertAction actionWithTitle:@"▶ Play" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSUInteger idx = [self.items indexOfObject:item];
        if (idx == NSNotFound) idx = 0;
        [self ytdm_presentPlayerForItem:item playlist:self.items index:idx];
    }]];

    if (!item.isAudio) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"📸 Save to Photos" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [PHPhotoLibrary requestAuthorization:^(PHAuthorizationStatus status) {
                if (status == PHAuthorizationStatusAuthorized) {
                    [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
                        [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:item.fileURL];
                    } completionHandler:^(BOOL success, NSError *error) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UIAlertController *res = [UIAlertController alertControllerWithTitle:success ? @"Saved to Photos!" : @"Error"
                                                                                         message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
                            [res addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                            [self presentViewController:res animated:YES completion:nil];
                        });
                    }];
                }
            }];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"🔗 Share" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIActivityViewController *act = [[UIActivityViewController alloc] initWithActivityItems:@[item.fileURL] applicationActivities:nil];
        if (act.popoverPresentationController) {
            act.popoverPresentationController.sourceView = src;
            act.popoverPresentationController.sourceRect = src.bounds;
        }
        [self presentViewController:act animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"✏️ Rename" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *prompt = [UIAlertController alertControllerWithTitle:@"Rename" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [prompt addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = item.title; }];
        [prompt addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *sa) {
            NSString *newName = prompt.textFields.firstObject.text;
            [[YTDMDownloadsManager sharedManager] renameItem:item toName:newName];
        }]];
        [prompt addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:prompt animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"🗑 Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        UIAlertController *conf = [UIAlertController alertControllerWithTitle:@"Delete Download?"
                                                                      message:[NSString stringWithFormat:@"Are you sure you want to delete \"%@\"?", item.title]
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [conf addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *da) {
            [[YTDMDownloadsManager sharedManager] deleteItem:item];
        }]];
        [conf addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:conf animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = src;
        sheet.popoverPresentationController.sourceRect = src.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)collectionView:(UICollectionView *)collectionView moveItemAtIndexPath:(NSIndexPath *)sourceIndexPath toIndexPath:(NSIndexPath *)destinationIndexPath {
    // The collection view animates the move; update only the in-memory model
    // here. Persistence happens once the gesture finishes, avoiding a library
    // notification/reload in the middle of the interactive movement.
    if (!self.isReordering || sourceIndexPath.item >= self.items.count ||
        destinationIndexPath.item >= self.items.count || sourceIndexPath.item == destinationIndexPath.item) return;

    NSMutableArray *downloads = [self.items mutableCopy];
    YTDMDownloadItem *item = downloads[sourceIndexPath.item];
    [downloads removeObjectAtIndex:sourceIndexPath.item];
    [downloads insertObject:item atIndex:destinationIndexPath.item];
    self.items = downloads;
}

- (BOOL)collectionView:(UICollectionView *)collectionView canMoveItemAtIndexPath:(NSIndexPath *)indexPath {
    return self.isReordering;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer != self.reorderLongPress) return YES;
    if (!self.isReordering) return NO;

    UIView *touchedView = touch.view;
    while (touchedView && touchedView != self.collectionView) {
        if ([touchedView isKindOfClass:[UIButton class]]) return NO;
        touchedView = touchedView.superview;
    }
    return YES;
}

- (void)handleReorderLongPress:(UILongPressGestureRecognizer *)gesture {
    if (!self.isReordering) return;
    CGPoint location = [gesture locationInView:self.collectionView];

    switch (gesture.state) {
        case UIGestureRecognizerStateBegan: {
            NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:location];
            if (indexPath && [self collectionView:self.collectionView canMoveItemAtIndexPath:indexPath]) {
                self.isMovingItem = [self.collectionView beginInteractiveMovementForItemAtIndexPath:indexPath];
            }
            break;
        }
        case UIGestureRecognizerStateChanged:
            if (self.isMovingItem) [self.collectionView updateInteractiveMovementTargetPosition:location];
            break;
        case UIGestureRecognizerStateEnded:
            if (self.isMovingItem) {
                [self.collectionView endInteractiveMovement];
                self.isMovingItem = NO;
                [self persistManualOrder];
            }
            break;
        default:
            if (self.isMovingItem) [self.collectionView cancelInteractiveMovement];
            self.isMovingItem = NO;
            break;
    }
}

// Preserve the positions of hidden categories when reordering from Videos or
// Audio. The saved order remains one global Downloads order, not a filter-only
// list and never the playback queue order.
- (void)persistManualOrder {
    YTDMDownloadsManager *manager = [YTDMDownloadsManager sharedManager];
    NSArray<YTDMDownloadItem *> *allItems = [manager allDownloads];
    if (self.segmentControl.selectedSegmentIndex == 0) {
        [manager setDownloadsOrder:self.items];
        return;
    }

    NSMutableArray *merged = [allItems mutableCopy];
    NSMutableArray<NSNumber *> *visiblePositions = [NSMutableArray array];
    for (NSUInteger index = 0; index < allItems.count; index++) {
        YTDMDownloadItem *item = allItems[index];
        BOOL visible = (self.segmentControl.selectedSegmentIndex == 1) ? !item.isAudio : item.isAudio;
        if (visible) [visiblePositions addObject:@(index)];
    }
    NSUInteger count = MIN(visiblePositions.count, self.items.count);
    for (NSUInteger index = 0; index < count; index++) {
        merged[visiblePositions[index].unsignedIntegerValue] = self.items[index];
    }
    [manager setDownloadsOrder:merged];
}

- (void)reorderTapped {
    self.isReordering = !self.isReordering;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:17
                                                                                      weight:UIImageSymbolWeightSemibold];
    NSString *symbol = self.isReordering ? @"checkmark.circle.fill" : @"arrow.up.arrow.down.circle";
    [self.reorderButton setImage:[UIImage systemImageNamed:symbol withConfiguration:cfg] forState:UIControlStateNormal];
    self.reorderButton.tintColor = self.isReordering ? [UIColor systemBlueColor] : [UIColor labelColor];
    self.sortButton.enabled = !self.isReordering;
    self.segmentControl.enabled = !self.isReordering;

    if (self.isReordering) {
        // Sort index 4 means the manager's persisted manual order; the normal
        // four sort modes remain unchanged and can be selected after exit.
        self.sortIndex = 4;
        [self reloadFiles];
        UIAlertController *hint = [UIAlertController alertControllerWithTitle:@"Reorder Mode"
                                                                       message:@"Touch and hold a download, then drag it to the position you want.\n\nYour order is saved for Downloads only; the playback queue remains independent."
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [hint addAction:[UIAlertAction actionWithTitle:@"Got it" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:hint animated:YES completion:nil];
    } else {
        [self persistManualOrder];
    }
    [self.collectionView reloadData];
}

@end
