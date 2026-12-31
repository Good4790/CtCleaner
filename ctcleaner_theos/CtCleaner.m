//
//  CtCleaner.m — 中国电信 App 去横幅 / 去 AI 助理卡 / 去足迹行 / 去「精选」标签 /
//                  去设置合规三行 / 去「星播客」Tab / 去开屏广告
//
//  注入：/Library/MobileSubstrate/DynamicLibraries/CtCleaner.dylib
//
//  ===== 编译期约定（与既往 tweak 一致，勿违反）=====
//  1) 不定义编译期 ObjC 类：ticker 用 objc_allocateClassPair 运行期创建。
//  2) 不用 block：定时器 target=运行期类实例，selector 回调。
//  3) 交给系统调用的函数指针恒等传递，ptrauth 签名交给编译器，不二次 paciza。
//  4) 所有外部消息发送包 @try/@catch，valueForKey 走兜底，缺方法直接返回。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <unistd.h>
#import <time.h>
#import <mach/mach_time.h>

#import "Config.h"

// 注入旁证：constructor 最早阶段直接写文件（不依赖 NSLog 通道）。
static void CTCleanerMarkFile(const char *stage) {
    const char *home = getenv("HOME") ? getenv("HOME") : "";
    char body[360];
    snprintf(body, sizeof(body), "CtCleaner [%s] loaded at %lld pid %d HOME=%s\n",
             stage, (long long)time(NULL), (int)getpid(), home);
    char p1[512], p2[512];
    snprintf(p1, sizeof(p1), "%s/Documents/ctcleaner.txt", home);
    snprintf(p2, sizeof(p2), "%s/tmp/ctcleaner.txt", home);
    const char *paths[] = { p1, p2, "/tmp/ctcleaner.txt", "/var/jb/ctcleaner.txt" };
    for (int i = 0; i < (int)(sizeof(paths) / sizeof(paths[0])); i++) {
        FILE *f = fopen(paths[i], "w");
        if (f) { fputs(body, f); fclose(f); }
    }
}

#pragma mark - 规则表

typedef struct {
    const char **keywords;
    int          count;
    int          climb;
    int          action;      // 0 移除清高度 / 1 隐藏 cell 清高度 / 2 仅隐藏
    const char  *name;
} CTRule;

#if CT_ENABLE_TEXT_RULES
static CTRule gRules[] = {
    { (const char **)kBannerKeywords,    (int)(sizeof(kBannerKeywords)/sizeof(kBannerKeywords[0])),
      kBannerClimb,    kBannerAction,    "首页活动横幅"   },
    { (const char **)kAssistantKeywords,  (int)(sizeof(kAssistantKeywords)/sizeof(kAssistantKeywords[0])),
      kAssistantClimb,  kAssistantAction,  "AI 助理卡片"   },
    { (const char **)kFootprintKeywords, (int)(sizeof(kFootprintKeywords)/sizeof(kFootprintKeywords[0])),
      kFootprintClimb,  kFootprintAction, "我的页足迹行"  },
#if CT_REMOVE_FEATURED_TAG
    { (const char **)kFeaturedKeywords,  (int)(sizeof(kFeaturedKeywords)/sizeof(kFeaturedKeywords[0])),
      kFeaturedClimb,   kFeaturedAction,  "「精选」标签"  },
#endif
    { (const char **)kPrivacyRowKeywords,(int)(sizeof(kPrivacyRowKeywords)/sizeof(kPrivacyRowKeywords[0])),
      kPrivacyRowClimb, kPrivacyRowAction,"设置合规清单行"},
};
#endif
#if CT_ENABLE_TEXT_RULES
static const int gRuleCount = (int)(sizeof(gRules)/sizeof(gRules[0]));
#endif

static char kCTCleanedKey;
static char kCTProbedKey;
static char kCTPollKey;
static char kCTPollStopKey;
static char kCTReadyKey;
__attribute__((unused)) static char kCTEarlyGoKey;
static char kCTBgProbedKey;
static char kCTWebOrigIMPKey;
static char kCTGcdOrigIMPKey;
static char kCTSplashLockedKey;
static void CTSplashProbe(UIViewController *vc);
static void CTSplashPoll(UIViewController *vc);
static void CTSplashReady(UIViewController *vc);
static void CTSplashEarlyGo(UIViewController *vc);

// 合规行数据源过滤：分组模型 setter 原实现与一次性 hook 标记。
static IMP gOrigSetSecList = NULL;
__attribute__((unused)) static BOOL gPrivacyFilterHooked = NO;
static void CTInstallPrivacyFilter(void);

// 已订业务 tab 只读探针：各方法原实现与一次性 hook 标记。
static IMP gOrigSubTabClick = NULL;
static IMP gOrigOuterSubReq = NULL;
static IMP gOrigInnerSubReq = NULL;
static IMP gOrigInnerLoad = NULL;
static IMP gOrigInnerSetModel = NULL;
static IMP gOrigCellSetModel = NULL;
static IMP gOrigLoadContentView = NULL;
static IMP gOrigReturnInitState = NULL;
static IMP gOrigOuterLayout = NULL;
static IMP gOrigLoadTabView = NULL;
static IMP gOrigReloadFloorLayout = NULL;
static IMP gOrigLoadIPhoneFloor = NULL;
static int gCellProbeCount = 0;
static BOOL gSubProbeHooked = NO;

// 行容器（按钮直接父视图）实例级 hook：isa-swizzle 到专属子类，避免改动 UIView 基类方法。
static NSMutableDictionary *gRowSubclasses = nil;
static NSMutableDictionary *gRowOrigs = nil;
static NSMutableSet *gHookedRows = nil;   // +1 持有已 hook 行容器，防止释放

// 已订按钮实例级 setFrame: 跟随：无论谁/何时摆帧，第一次 setFrame 即同帧校正到精选位。
static NSMutableDictionary *gBtnSubclasses = nil;
static NSMutableDictionary *gBtnOrigs = nil;
static NSMutableDictionary *gBtnCenterOrigs = nil;
static NSMutableSet *gHookedBtns = nil;
static const void *kBtnOrigKey = &kBtnOrigKey;
static const void *kBtnCenterOrigKey = &kBtnCenterOrigKey;
static id gSubOuterContainer = nil;       // +1 持有外层容器，供回调校正
#if CT_PROBE_OUTER_ATTR
static int gCntOuterClick = 0, gCntOuterSubReq = 0, gCntOuterLoadContent = 0,
           gCntOuterReturnInit = 0, gCntOuterMoveWin = 0, gCntOuterLayout = 0,
           gCntOuterLoadTab = 0, gCntOuterReload = 0, gCntOuterIPhone = 0;
static char gOuterProbeClass[128] = {0};
static char gOuterProbeVC[128] = {0};
static char gOuterProbeFrame[64] = {0};
static BOOL gOuterProbeFirst = NO;
#endif
static void CTInstallSubscribedProbe(void);
static void CTDeferRebuild(UIView *container);
static void CTLayoutSubscribedTab(id self, const char *src);
static const char *CTAttrName(NSLayoutAttribute a);

static NSTimeInterval gStartTime = 0;
__attribute__((unused)) static BOOL gLoadingVCHooked = NO;
static BOOL gTargetChecked = NO;
static BOOL gIsTarget = NO;
// 已进入主界面（TabBar 出现）后置 YES：登录页相关探针/广告回调遍历在首页全部早退，
// 避免首页滚动时空转控制器树递归占用主线程。
static BOOL gHomeReached = NO;

// 底栏外层按钮缓存（弱引用），避免每拍递归整棵视图树；位置已正确时幂等跳过 setFrame。
static NSPointerArray *gTabBtnCache = nil;
static IMP gOrigTabBarAppear = NULL;
static IMP gOrigTabBarInit = NULL;
static IMP gOrigTabBarLayout = NULL;
static IMP gOrigBtnSetTitle = NULL;
static IMP gOrigBtnLayout = NULL;
static BOOL gTabBarAppearHooked = NO;
static BOOL gBtnTitleHooked = NO;
static BOOL gTabHiddenDone = NO;
static BOOL gTabInitLogged __attribute__((unused)) = NO;
static BOOL gTabLayoutLogged __attribute__((unused)) = NO;
static BOOL gTabCleanupQueued = NO;
static int gAddSubDiag = 0;

// inspect 内部分段累计（ns）：视图类清理 vs 精选标签扫描，定位心跳全树遍历的大头。
static uint64_t gInsCleanNs = 0;
static uint64_t gInsFeaturedNs = 0;
// 精选标签已在非首页藏掉一次：实例常驻，此后心跳不再全树递归扫描精选（避免首页空转）。
static BOOL gFeaturedDone = NO;
// 心跳拍计数：首页阶段 clean/def 低频兜底，避免每轮递归整棵首页大树占用主线程。
static NSTimeInterval gLastHeavyRun = 0;
static BOOL gHeavyThisTick = NO;
// 兜底拍节点计数（探针）：判断全树扫描规模，定位 clean/def 耗时来自节点多还是单节点慢。
static int gCleanNodes = 0;
static int gDefNodes = 0;
// 基类 swizzle 调用计数（探针）：滚动/复用时 hidden/alpha/addSubview 触发频率。
static int gHookHiddenCnt = 0;
static int gHookAlphaCnt = 0;
static int gHookAddCnt = 0;
// 基类 hook 帧内累计耗时（探针，mach 时长）：区分心跳段之外、原生帧里的转发成本。
static uint64_t gHookHiddenNs = 0;
static uint64_t gHookAlphaNs = 0;
static uint64_t gHookAddNs = 0;

#if CT_FRAME_PROBE
// 帧级计时探针：layoutSubviews / setContentOffset: 两桶，按列表型视图统计。
static int gFrameLayoutCnt = 0;
static uint64_t gFrameLayoutNs = 0;
static double gFrameLayoutPeakMs = 0;
static char gFrameLayoutPeakCls[128] = "";
static int gFrameScrollCnt = 0;
static uint64_t gFrameScrollNs = 0;
static double gFrameScrollPeakMs = 0;
static char gFrameScrollPeakCls[128] = "";
static IMP gOrigLayoutSubviews = NULL;
static IMP gOrigContentOffset = NULL;
static mach_timebase_info_data_t gFrameTb = {0, 0};
#endif

static BOOL CTIsTargetApp(void);

#pragma mark - 日志

static void CTLog(const char *fmt, ...) {
#if CT_DEBUG_LOG
    va_list ap;
    va_start(ap, fmt);
    // 用 ObjC 可变参数格式化，支持 %@（C 的 vsnprintf 不识别 %@，会吞掉 NSString）。
    NSString *msg = [[NSString alloc] initWithFormat:[NSString stringWithUTF8String:fmt] arguments:ap];
    va_end(ap);
    NSLog(@"[CtCleaner] %@", msg);
    // 诊断/命中信息同时落盘（NSLog 通道在本机不可见）
    const char *home = getenv("HOME") ? getenv("HOME") : "";
    char p[512];
    snprintf(p, sizeof(p), "%s/Documents/ctcleaner.log", home);
    const char *c = [msg UTF8String];
    FILE *f = fopen(p, "a");
    if (f) { fprintf(f, "%s\n", c); fclose(f); }
#else
    (void)fmt;
#endif
}

#pragma mark - 基础工具

static id CTTryGet(id obj, NSString *key) {
    if (!obj || !key) return nil;
    @try { return [obj valueForKey:key]; }
    @catch (__unused NSException *e) { return nil; }
}

// 取所有窗口：先取 deprecated 的 windows，再用 connectedScenes 兜底（scene 环境）。
static NSArray *CTAllWindows(void) {
    NSMutableArray *out = [NSMutableArray array];
    @try {
        NSArray *ws = [UIApplication sharedApplication].windows;
        if ([ws isKindOfClass:[NSArray class]]) [out addObjectsFromArray:ws];
    } @catch (__unused NSException *e) {}
    @try {
        id scenes = [UIApplication sharedApplication].connectedScenes;
        if ([scenes isKindOfClass:[NSSet class]]) {
            for (id s in scenes) {
                id delegate = CTTryGet(s, @"delegate");
                id w = CTTryGet(delegate, @"window");
                // 去重：[UIApplication windows] 已含主 window，scene.delegate.window 是同一实例，避免同一棵 VC 树被扫两遍。
                if ([w isKindOfClass:[UIWindow class]] && ![out containsObject:w]) [out addObject:w];
            }
        }
    } @catch (__unused NSException *e) {}
    return out;
}

static BOOL CTIsCell(UIView *v) {
    if (!v) return NO;
    return [v isKindOfClass:[UITableViewCell class]] ||
           [v isKindOfClass:[UICollectionViewCell class]];
}

// 取视图自身能直接读到的文本（不含子视图递归）
static NSString *CTSelfText(UIView *v) {
    if (!v) return nil;
    NSMutableString *s = [NSMutableString string];

    if ([v isKindOfClass:[UILabel class]]) {
        UILabel *lb = (UILabel *)v;
        if (lb.text) [s appendString:lb.text];
        if (!s.length && lb.attributedText.string) [s appendString:lb.attributedText.string];
    } else if ([v isKindOfClass:[UIButton class]]) {
        UIButton *bt = (UIButton *)v;
        NSString *t = bt.currentTitle;
        if (!t) { UILabel *tl = bt.titleLabel; t = tl.text; }
        if (t) [s appendString:t];
    } else if ([v isKindOfClass:[UITextField class]]) {
        UITextField *tf = (UITextField *)v;
        if (tf.text) [s appendString:tf.text];
    } else if ([v isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)v;
        if (tv.text) [s appendString:tv.text];
    }
    // 通用 KVC 兜底：自定义 ES label / button 等私有文本属性
    if (!s.length) {
        const char *keys[] = { "text", "title", "currentTitle", "placeholder", "attributedText" };
        for (int i = 0; i < (int)(sizeof(keys)/sizeof(keys[0])); i++) {
            id x = CTTryGet(v, [NSString stringWithUTF8String:keys[i]]);
            if ([x isKindOfClass:[NSString class]] && [(NSString *)x length]) {
                [s appendString:(NSString *)x]; break;
            }
        }
    }
    return s.length ? s : nil;
}

// 递归收集整棵子树文本（用于祖先/广告判定）
static void CTCollectText(UIView *v, NSMutableString *out) {
    if (!v || !out) return;
    NSString *t = CTSelfText(v);
    if (t) { [out appendString:t]; [out appendString:@" "]; }
    for (UIView *sub in v.subviews) CTCollectText(sub, out);
}

static BOOL CTHaystackContains(NSString *hay, const char **kws, int n) {
    if (!hay) return NO;
    for (int i = 0; i < n; i++) {
        NSString *k = [NSString stringWithUTF8String:kws[i]];
        if (k && [hay containsString:k]) return YES;
    }
    return NO;
}

// 视图类名（运行时类可能尚未加载，用类名字符串比对最稳）
static NSString *CTClassName(UIView *v) {
    if (!v) return nil;
    const char *cn = object_getClassName(v);
    return cn ? [NSString stringWithUTF8String:cn] : nil;
}

// 沿 nextResponder 链找所属 VC，判断是否为「我的」页（ESMine*）。
// 已订容器校正兜底只在我的页需要；首页阶段持有上一页遗留容器时跳过，避免心跳段白跑/偶发重排。
static BOOL CTResponderIsMine(UIResponder *r) {
    if (!r) return NO;
    const char *cn = object_getClassName(r);
    if (!cn) return NO;
    return strncmp(cn, "ESMine", strlen("ESMine")) == 0;
}

static BOOL CTViewInMinePage(id view) {
    if (!view) return NO;
    @try {
        UIResponder *r = [view nextResponder];
        while (r) {
            if ([r isKindOfClass:[UIViewController class]] && CTResponderIsMine(r)) return YES;
            r = [r nextResponder];
        }
    } @catch (__unused NSException *e) {}
    return NO;
}

// 判断选择子是否由 cls 本类定义（不含继承自父类）。class_copyMethodList 只列本类方法；
// 继承自父类的 Method 若被 method_setImplementation 会误改父类方法表，必须跳过。
static BOOL CTMethodDefinedOnClass(Class cls, SEL sel) {
    if (!cls) return NO;
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    BOOL found = NO;
    if (list) {
        for (unsigned int i = 0; i < count; i++) {
            if (method_getName(list[i]) == sel) { found = YES; break; }
        }
        free(list);
    }
    return found;
}

#if CT_PROBE_OUTER_ATTR
// 首触发归属采集：只在第一次进入外层回调时记录类名/所属 VC/frame，回调内不做 IO。
static void CTProbeOuterRecord(id self) {
    @try {
        if (!gOuterProbeFirst) {
            gOuterProbeFirst = YES;
            const char *cn = object_getClassName(self);
            if (cn) strncpy(gOuterProbeClass, cn, sizeof(gOuterProbeClass) - 1);
            UIResponder *r = [self nextResponder];
            while (r) {
                if ([r isKindOfClass:[UIViewController class]]) {
                    const char *vcn = object_getClassName(r);
                    if (vcn) strncpy(gOuterProbeVC, vcn, sizeof(gOuterProbeVC) - 1);
                    break;
                }
                r = [r nextResponder];
            }
            if ([self isKindOfClass:[UIView class]]) {
                CGRect f = ((UIView *)self).frame;
                snprintf(gOuterProbeFrame, sizeof(gOuterProbeFrame), "%.0f,%.0f %.0fx%.0f",
                         f.origin.x, f.origin.y, f.size.width, f.size.height);
            }
        }
    } @catch (__unused NSException *e) {}
}
#endif

static BOOL CTClassNameInArray(UIView *v, const char **arr, int n) {
    const char *cn = object_getClassName(v);
    if (!cn || n <= 0) return NO;
    for (int i = 0; i < n; i++) {
        const char *k = arr[i];
        if (!k) continue;
        // 纯 C 字符串比较：等值或前缀匹配，避免每节点为每条规则创建 NSString（热点路径）。
        size_t kl = strlen(k);
        if (strcmp(cn, k) == 0 || strncmp(cn, k, kl) == 0) return YES;
    }
    return NO;
}

// 读取设置 Cell 的标题：优先 title 属性，其次子 label 文本。
static NSString *CTCellTitle(UIView *cell) {
    if (!cell) return nil;
    id t = CTTryGet(cell, @"title");
    if ([t isKindOfClass:[NSString class]] && [(NSString *)t length]) return t;
    NSMutableString *s = [NSMutableString string];
    for (UIView *sub in cell.subviews) {
        NSString *st = CTSelfText(sub);
        if (st) { [s appendString:st]; [s appendString:@" "]; }
    }
    return s.length ? s : nil;
}

#pragma mark - 容器选择：向上爬到「行 / 卡片 / 横幅」

static UIView *CTSelectAncestor(UIView *hit, int climb) {
    UIView *cur = hit;
    for (int i = 0; i < climb && cur.superview; i++) cur = cur.superview;

    // 兜底：若当前层级子视图过少，且上面还有层级，再往上找一层更像容器的
    int guard = 0;
    while (cur.superview && cur.subviews.count < 2 && !CTIsCell(cur) && guard < 2) {
        cur = cur.superview;
        guard++;
    }
    return cur;
}

// 把视图高度约束置 0（AutoLayout 占位清零）
static void CTClearHeight(UIView *v) {
    if (!v) return;
    @try {
        // 1) 自己身上挂的高度约束
        for (NSLayoutConstraint *c in v.constraints) {
            if (c.firstItem == v &&
                c.firstAttribute == NSLayoutAttributeHeight) {
                c.constant = 0;
            }
        }
        // 2) 父级约束中指向自己的高度约束（autolayout 下高度常挂在父级）；
        //    只清 Height，不动 top/bottom/leading/trailing，避免破坏层级。
        UIView *sup = v.superview;
        if (sup) {
            for (NSLayoutConstraint *c in sup.constraints) {
                BOOL selfIsFirst = (c.firstItem == v);
                BOOL selfIsSecond = (c.secondItem == v);
                if (selfIsFirst && c.firstAttribute == NSLayoutAttributeHeight) {
                    c.constant = 0;
                } else if (selfIsSecond && c.secondAttribute == NSLayoutAttributeHeight) {
                    c.constant = 0;
                }
            }
        }
        // 兜底：直接把 frame 高度压 0
        CGRect f = v.frame;
        if (f.size.height > 0) { f.size.height = 0; v.frame = f; }
    } @catch (__unused NSException *e) {}
}

// 递归隐藏整棵子树：容器自身隐藏后，内部背景大图/图标等子视图仍会保留并参与布局，
// 必须级联 hidden+alpha，避免残留半透明背景叠到相邻余额区造成错位。
static void CTHideViewTree(UIView *v) {
    if (!v) return;
    @try {
        v.hidden = YES;
        v.alpha = 0;
        for (UIView *s in v.subviews) CTHideViewTree(s);
    } @catch (__unused NSException *e) {}
}

// 楼层隐藏（v8.41 稳定行为：hidden + alpha + 清高度）。
// 注意：v8.42 曾在此额外补 Required 优先级 Height=0 约束压高度，但横幅塌陷为 0 后，
// 锚定在「横幅.Bottom」的兄弟悬浮图随之向上移位，盖住余额区，引入回归；已回退。
// 消留白（#30）需走断链重挂：把下一楼 Top 改挂上一可见楼层，不可靠压高度约束。
static void CTHideFloor(UIView *v) {
    if (!v) return;
    @try {
        CTHideViewTree(v);
#if CT_HIDE_CLEAR_HEIGHT
        CTClearHeight(v);
#endif
    } @catch (__unused NSException *e) {}
}

#if CT_RECHAIN_FLOOR
// 断链重挂：隐藏竖排楼层 v 后，把下一楼的 Top 锚点从 v.Bottom 改挂 v 的上一楼层，
// 消除竖排留白。纯约束匹配（不按 frame.y 猜前后，避免负 y 悬浮兄弟干扰）：
//   - v 的上锚（v.Top -> prev.attr）提供上一楼 prev；
//   - next.Top -> v.Bottom 这条约束，deactivate 后新建 next.Top -> prev.attr。
static void CTRechainFloor(UIView *v) {
    if (!v) return;
    UIView *sup = v.superview;
    if (!sup) return;
    @try {
        id prevItem = sup;
        NSLayoutAttribute prevAttr = NSLayoutAttributeTop;
        // 1) v 的上锚点约束，确定上一楼
        for (NSLayoutConstraint *c in sup.constraints) {
            if (c.firstItem == v && c.firstAttribute == NSLayoutAttributeTop && c.secondItem != nil) {
                prevItem = c.secondItem;
                prevAttr = c.secondAttribute;
                break;
            }
        }
        // 2) 下一楼挂 v.Bottom 的 Top 约束，改挂 prev（先 copy 快照，遍历中 deactivate 不改数组）
        NSArray *all = [[sup.constraints copy] autorelease];
        BOOL rechained = NO;
        for (NSLayoutConstraint *c in all) {
            if (c.secondItem == v && c.secondAttribute == NSLayoutAttributeBottom &&
                c.firstAttribute == NSLayoutAttributeTop && c.firstItem != v) {
                UIView *next = (UIView *)c.firstItem;
                [c setActive:NO];
                NSLayoutConstraint *nc = [NSLayoutConstraint
                    constraintWithItem:next attribute:NSLayoutAttributeTop
                    relatedBy:NSLayoutRelationEqual
                    toItem:prevItem attribute:prevAttr
                    multiplier:1.0 constant:c.constant];
                nc.active = YES;
                rechained = YES;
                CTLog("  [断链] %s.Top 改挂 %s.%s const=%.1f",
                      object_getClassName(next), object_getClassName(prevItem),
                      CTAttrName(prevAttr), c.constant);
            }
        }
        if (rechained) CTLog("  [断链] 楼层 %s 重挂完成", object_getClassName(v));
    } @catch (__unused NSException *e) {}
}
#endif

#if CT_ADJUST_HOME_TOP
// 顶部横幅 TopActivity 隐藏后，余额卡上移补位（#30）：
//   - CoreDataView.Top：横幅.Bottom -> ScrollView.Top 固定预留（账号栏高 106.8 + 间距 4）；
//   - 锚到横幅.Bottom 的同级白底背景板/分隔兄弟：隐藏，避免随横幅底边上移遮盖余额区。
// 注意：不可把余额卡跨层锚到 ScrollView 外的 TopView.Bottom——那会断开 ScrollView 内部
// Top→Bottom 垂直闭合链，contentSize 算不出来，首页上下滑动被锁死（v8.59 回归）。
static void CTAdjustHomeTop(UIView *topActivity) {
    if (!topActivity) return;
    UIView *sup = topActivity.superview;
    if (!sup) return;
    @try {
        NSArray *all = [[sup.constraints copy] autorelease];
        // 先定位余额卡 CoreDataView 实例
        UIView *core = nil;
        for (NSLayoutConstraint *c in all) {
            if ([CTClassName(c.firstItem) hasPrefix:@"ESHuanHomeCoreDataView"]) {
                core = c.firstItem; break;
            }
        }
        for (NSLayoutConstraint *c in all) {
            if (c.secondItem != topActivity ||
                c.secondAttribute != NSLayoutAttributeBottom ||
                c.firstItem == topActivity) continue;
            if (c.firstAttribute != NSLayoutAttributeTop) continue;
            NSString *fcn = CTClassName(c.firstItem);
            UIView *bro = (UIView *)c.firstItem;
            if ([fcn hasPrefix:@"ESHuanHomeCoreDataView"]) {
                // 余额卡：停用旧「横幅.Bottom」锚点，改挂 ScrollView.Top 预留账号栏高度
                [c setActive:NO];
                @try { [sup removeConstraint:c]; } @catch (__unused NSException *e) {}
                NSLayoutConstraint *nc = [NSLayoutConstraint
                    constraintWithItem:c.firstItem attribute:NSLayoutAttributeTop
                    relatedBy:NSLayoutRelationEqual
                    toItem:sup attribute:NSLayoutAttributeTop
                    multiplier:1.0 constant:132.0];
                nc.active = YES;
                CTLog("  [顶部] CoreDataView.Top 挂 ScrollView.Top const=132.0");
            } else if (bro && core) {
                // 背景板：Bottom 锚 CoreData.Bottom 的兄弟随余额卡一起上移（保持包裹关系），
                // 其余纯装饰（分隔条/广告图）隐藏，避免随横幅底边残留错位。
                BOOL follow = NO;
                for (NSLayoutConstraint *d in all) {
                    if (d.firstItem == bro && d.firstAttribute == NSLayoutAttributeBottom &&
                        d.secondItem == core) { follow = YES; break; }
                }
                if (follow) {
                    [c setActive:NO];
                    @try { [sup removeConstraint:c]; } @catch (__unused NSException *e) {}
                    NSLayoutConstraint *nc = [NSLayoutConstraint
                        constraintWithItem:bro attribute:NSLayoutAttributeTop
                        relatedBy:NSLayoutRelationEqual
                        toItem:sup attribute:NSLayoutAttributeTop
                        multiplier:1.0 constant:132.0];
                    nc.active = YES;
                    CTLog("  [顶部] 背景板 %s 跟随余额卡上移", [fcn UTF8String]);
                } else {
                    bro.hidden = YES;
                    bro.alpha = 0;
                    CTLog("  [顶部] 隐藏横幅装饰兄弟 %s 屏@%.0f,%.0f",
                          [fcn UTF8String], bro.frame.origin.x, bro.frame.origin.y);
                }
            }
        }
    } @catch (__unused NSException *e) {}
}
#endif

// 移除出树：竖排楼层/横幅容器先接链，清掉父级与自身的悬空约束，再 removeFromSuperview，
// 让原生 scrollView 不再遍历/布局该楼层（对比纯 hidden 留树减少滚动拖累）。
// 必须在 superview 还在时完成接链；移除后 v 脱离层级，@try 兜底防复用访问崩。
static void CTRemoveFloor(UIView *v) {
    if (!v) return;
    UIView *sup = v.superview;
    if (!sup) return;
    @try {
        // 1) 竖排楼层先接链：下一楼 Top 从 v.Bottom 改挂上一楼（superview 仍在时做）。
#if CT_RECHAIN_FLOOR
        int nR = (int)(sizeof(kRechainFloorClasses)/sizeof(kRechainFloorClasses[0]));
        if (CTClassNameInArray(v, kRechainFloorClasses, nR)) CTRechainFloor(v);
#endif

        // 2) 清父级指向 v 的悬空约束（Top/Bottom/Left/Right/Width/Height/Center 等）。
        NSArray *all = [[sup.constraints copy] autorelease];
        for (NSLayoutConstraint *c in all) {
            if (c.firstItem == v || c.secondItem == v) {
                [c setActive:NO];
                @try { [sup removeConstraint:c]; } @catch (__unused NSException *e) {}
            }
        }
        // 3) 清 v 自身约束（出树后无意义）。
        NSArray *own = [[v.constraints copy] autorelease];
        for (NSLayoutConstraint *c in own) {
            [c setActive:NO];
            @try { [v removeConstraint:c]; } @catch (__unused NSException *e) {}
        }
        // 4) 出树。
        [v removeFromSuperview];
        CTLog("  [移除] %s 已移出视图树", object_getClassName(v));
    } @catch (NSException *e) {
        CTLog("  [移除] %s 异常: %@", object_getClassName(v), e);
    }
}

static const char *CTAttrName(NSLayoutAttribute a) {
    switch (a) {
        case NSLayoutAttributeLeft: return "Left";
        case NSLayoutAttributeRight: return "Right";
        case NSLayoutAttributeTop: return "Top";
        case NSLayoutAttributeBottom: return "Bottom";
        case NSLayoutAttributeLeading: return "Leading";
        case NSLayoutAttributeTrailing: return "Trailing";
        case NSLayoutAttributeWidth: return "Width";
        case NSLayoutAttributeHeight: return "Height";
        case NSLayoutAttributeCenterX: return "CX";
        case NSLayoutAttributeCenterY: return "CY";
        default: return "?";
    }
}

// 诊断：打印某楼层自身及父级里涉及它的约束，定位隐藏后高度为何没被压 0（留白来源）。
static void CTDumpConstraints(UIView *v, const char *tag) {
#if CT_DIAGNOSTIC
    if (!v) return;
    UIView *sup = v.superview;
    CTLog("  [约束] %s %s 自身约束=%lu 父级约束=%lu", tag,
          object_getClassName(v), (unsigned long)v.constraints.count,
          (unsigned long)(sup ? sup.constraints.count : 0));
    for (NSLayoutConstraint *c in v.constraints) {
        const char *f = c.firstItem ? object_getClassName(c.firstItem) : "nil";
        const char *s = c.secondItem ? object_getClassName(c.secondItem) : "-";
        CTLog("    自身 %s.%s -> %s.%s rel=%ld const=%.1f", f, CTAttrName(c.firstAttribute),
              s, CTAttrName(c.secondAttribute), (long)c.relation, c.constant);
    }
    if (sup) {
        for (NSLayoutConstraint *c in sup.constraints) {
            if (c.firstItem != v && c.secondItem != v) continue;
            const char *f = c.firstItem ? object_getClassName(c.firstItem) : "nil";
            const char *s = c.secondItem ? object_getClassName(c.secondItem) : "-";
            CTLog("    父级 %s.%s -> %s.%s rel=%ld const=%.1f", f, CTAttrName(c.firstAttribute),
                  s, CTAttrName(c.secondAttribute), (long)c.relation, c.constant);
        }
    }
#else
    (void)v; (void)tag;
#endif
}

// 命中后处理：诊断模式（CT_APPLY_CLEANUP=0）只记录，不改动任何视图。
// 移除组（首页楼层/横幅容器）出树；其余兜底隐藏留树。
static void CTHideOrRemove(UIView *v) {
    if (!v) return;
#if CT_APPLY_CLEANUP
#if CT_REMOVE_FLOOR
    int nRm = (int)(sizeof(kRemoveFromSuperClasses)/sizeof(kRemoveFromSuperClasses[0]));
    if (CTClassNameInArray(v, kRemoveFromSuperClasses, nRm)) {
        CTRemoveFloor(v);
    } else {
        CTHideFloor(v);
    }
#else
    // 对照：移除组也降级为隐藏留树，不出视图树，观察 ZFPlayer 野 cell 崩溃是否消失。
    CTHideFloor(v);
#endif
#else
    CTLog("  [诊断-未处理] %s 子视图=%d", object_getClassName(v), (int)v.subviews.count);
#endif
}

// 事件驱动：视图上树时按强删类名 C 比较即藏，替代心跳全树扫的主要捕获职责。
// 未命中立即返回，开销仅为 8 次 strcmp；命中后重挂/补位在下一拍异步执行。
static void CTForceRemoveIfMatch(UIView *sub) {
    if (!sub) return;
    @try {
        if (objc_getAssociatedObject(sub, &kCTCleanedKey)) return;
        int nRm = (int)(sizeof(kRemoveFromSuperClasses)/sizeof(kRemoveFromSuperClasses[0]));
        int nF = (int)(sizeof(kForceRemoveClasses)/sizeof(kForceRemoveClasses[0]));
        BOOL isRm = CTClassNameInArray(sub, kRemoveFromSuperClasses, nRm);
#if CT_REMOVE_FLOOR
        BOOL remove = isRm;
#else
        // 对照：移除组降级隐藏留树，不出树。
        BOOL remove = NO;
#endif
        if (!isRm && !CTClassNameInArray(sub, kForceRemoveClasses, nF)) return;
        const char *clsC = object_getClassName(sub);
        objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (remove) {
            // 移除组：下一拍主线程处理。横幅先把余额卡上移补位（superview 仍在），再出树；
            // 数字人楼层接链在 CTRemoveFloor 内完成。
            dispatch_async(dispatch_get_main_queue(), ^{
#if CT_ADJUST_HOME_TOP
                if (clsC && strncmp(clsC, "ESHuanHomeTopActivityAreaView",
                        strlen("ESHuanHomeTopActivityAreaView")) == 0) {
                    CTAdjustHomeTop(sub);
                }
#endif
                CTRemoveFloor(sub);
            });
            CTLog("事件上树移除：%s", clsC ?: "?");
        } else {
            CTHideOrRemove(sub);
#if CT_ADJUST_HOME_TOP
            // 顶部横幅隐藏：下一拍把余额卡上移补位、背景板跟随、装饰兄弟隐藏（#6）。
            if (clsC && strncmp(clsC, "ESHuanHomeTopActivityAreaView",
                    strlen("ESHuanHomeTopActivityAreaView")) == 0) {
                dispatch_async(dispatch_get_main_queue(), ^{ CTAdjustHomeTop(sub); });
            }
#endif
#if CT_RECHAIN_FLOOR
            int nR = (int)(sizeof(kRechainFloorClasses)/sizeof(kRechainFloorClasses[0]));
            if (CTClassNameInArray(sub, kRechainFloorClasses, nR)) {
                dispatch_async(dispatch_get_main_queue(), ^{ CTRechainFloor(sub); });
            }
#endif
            CTLog("事件上树隐藏：%s", clsC ?: "?");
        }
    } @catch (__unused NSException *e) {}
}

static void CTApplyRule(UIView *hit, CTRule *rule) {
    if (!hit) return;

    UIView *box = CTSelectAncestor(hit, rule->climb);
    if (!box) return;

    // 已处理过：直接返回
    id done = objc_getAssociatedObject(box, &kCTCleanedKey);
    if (done) return;

#if CT_DEBUG_DUMP
    {
        NSMutableString *tree = [NSMutableString string];
        CTCollectText(box, tree);
        CTLog("命中[%s] 容器=%s 子视图=%d 文本=\"%@\"",
              rule->name, object_getClassName(box), (int)box.subviews.count, tree);
    }
#endif

    objc_setAssociatedObject(box, &kCTCleanedKey, @(YES),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    @try {
        switch (rule->action) {
            case 0: { // 普通容器：按开关移除或仅隐藏
                CTHideOrRemove(box);
                CTLog("已处理：%s", rule->name);
                break;
            }
            case 1: { // cell：隐藏 + 清高度，避免复用错位
#if CT_APPLY_CLEANUP
                box.hidden = YES;
                box.alpha = 0;
                CTClearHeight(box);
#endif
                CTLog("已隐藏：%s", rule->name);
                break;
            }
            default: { // 仅隐藏
#if CT_APPLY_CLEANUP
                box.hidden = YES;
#endif
                CTLog("已隐藏：%s", rule->name);
                break;
            }
        }
    } @catch (NSException *e) {
        CTLog("处理[%s]异常: %@", rule->name, e);
    }
}

// 类名强匹配清理（对照脱壳 IPA 反查的真实类名）。
static void CTClassBasedClean(UIView *root) {
    if (!root) return;
    for (UIView *sub in root.subviews) {
        gCleanNodes++;
        @try {
            // 已处理过的整棵子树不再深入：内部子视图不会再变，避免每轮全树重复递归。
            if (objc_getAssociatedObject(sub, &kCTCleanedKey)) continue;

            const char *clsC = object_getClassName(sub);

            // 1) 类名唯一对应：直接移除整块
            if (CTClassNameInArray(sub, kForceRemoveClasses,
                    (int)(sizeof(kForceRemoveClasses)/sizeof(kForceRemoveClasses[0])))) {
                objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                CTHideOrRemove(sub);
                CTDumpConstraints(sub, "强删");
#if CT_RECHAIN_FLOOR
                // 仅竖排楼层容器做断链重挂；内部子部件不参与。下一拍布局完成后改锚点。
                if (CTClassNameInArray(sub, kRechainFloorClasses,
                        (int)(sizeof(kRechainFloorClasses)/sizeof(kRechainFloorClasses[0])))) {
                    dispatch_async(dispatch_get_main_queue(), ^{ CTRechainFloor(sub); });
                }
#endif
#if CT_ADJUST_HOME_TOP
                // 顶部横幅：下一拍把余额卡上移补位、隐藏随动白底兄弟（#30）。
                if (clsC && strncmp(clsC, "ESHuanHomeTopActivityAreaView",
                        strlen("ESHuanHomeTopActivityAreaView")) == 0) {
                    dispatch_async(dispatch_get_main_queue(), ^{ CTAdjustHomeTop(sub); });
                }
#endif
                CTLog("类名隐藏：%s", clsC ?: "?");
                continue;
            }

            // 2) 广告/活动楼层类：子树文本命中活动锚点才移除，避免误伤普通推荐位
            if (CTClassNameInArray(sub, kAdFloorClasses,
                    (int)(sizeof(kAdFloorClasses)/sizeof(kAdFloorClasses[0])))) {
                NSMutableString *tree = [NSMutableString string];
                CTCollectText(sub, tree);
                if (CTHaystackContains(tree, kBannerKeywords,
                        (int)(sizeof(kBannerKeywords)/sizeof(kBannerKeywords[0])))) {
                    objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    CTHideOrRemove(sub);
                    CTLog("广告楼层隐藏：%s 文本=\"%@\"", clsC ?: "?", tree);
                    continue;
                }
            }

            // 3) 设置主页 Cell：标题命中合规清单则隐藏
#if CT_ENABLE_PRIVACY_ROW
            {
                const char *setCell = kSettingCellClassName;
                BOOL isSetCell = clsC && (strcmp(clsC, setCell) == 0 ||
                                          strncmp(clsC, setCell, strlen(setCell)) == 0);
                if (isSetCell) {
                    NSString *title = CTCellTitle(sub);
                    if (CTHaystackContains(title, kPrivacyRowKeywords,
                            (int)(sizeof(kPrivacyRowKeywords)/sizeof(kPrivacyRowKeywords[0])))) {
                        objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if CT_APPLY_CLEANUP
                        sub.hidden = YES;
                        sub.alpha = 0;
                        CTClearHeight(sub);
#endif
                        CTLog("设置清单行命中：%s 标题=\"%@\"", clsC ?: "?", title);
                        CTClassBasedClean(sub);
                        continue;
                    }
                }
            }
#endif
        } @catch (__unused NSException *e) {}

        CTClassBasedClean(sub);
    }
}

static void CTWalkView(UIView *root, CTRule *rule) {
    if (!root) return;
    for (UIView *sub in root.subviews) {
        @try {
            NSString *selfText = CTSelfText(sub);
            if (CTHaystackContains(selfText, rule->keywords, rule->count)) {
                CTApplyRule(sub, rule);
            }
        } @catch (__unused NSException *e) {}
        CTWalkView(sub, rule);
    }
}

#pragma mark - VC 栈遍历

static void CTHideFeaturedTagInView(UIView *root);

// 判断该 VC 是否存在强删楼层/精选标签等清理目标。
// 真机 TabBar 五页：首页 ESHuanHomeVCtler、我的 ESMineViewController 为目标；
// 查询办理 Inquiry、本地生活 LifeChannel、消息 MsgCenter 无目标，整树跳过清理。
static BOOL CTInspectCleanTarget(UIViewController *vc) {
    const char *cn = object_getClassName(vc);
    if (!cn) return YES;  // 未知页保守不跳过
    if (strstr(cn, "Inquiry") || strstr(cn, "LifeChannel") || strstr(cn, "MsgCenter")) return NO;
    return YES;
}

static void CTInspectVC(UIViewController *vc) {
    if (!vc) return;
    @try {
        static int gVcDumpLeft = 30;
        if (gHomeReached && gVcDumpLeft > 0) {
            const char *vcn = object_getClassName(vc);
            if (vcn && strstr(vcn, "Navigation") == NULL && strstr(vcn, "Loading") == NULL) {
                gVcDumpLeft--;
                CTLog("[VC栈] %s", vcn);
            }
        }
        BOOL targetPage = CTInspectCleanTarget(vc);
        UIView *v = vc.view;
        if (targetPage && [v isKindOfClass:[UIView class]]) {
            // 首页阶段停掉 clean 全树兜底：强删块由 addSubview 事件实时捕获（复用重挂也会重新上树），
            // 合规行由数据源 hook 删除，实测心跳 clean 零命中；全树扫 14ms 纯空转并会在回弹帧截停。
            // 登录阶段仍保留 clean 清理登录页广告。
            if (gHeavyThisTick && !gHomeReached) {
                uint64_t c0 = mach_absolute_time();
                CTClassBasedClean(v);
                gInsCleanNs += mach_absolute_time() - c0;
            }
            uint64_t f0 = mach_absolute_time();
            if (!gFeaturedDone) CTHideFeaturedTagInView(v);
            gInsFeaturedNs += mach_absolute_time() - f0;
#if CT_ENABLE_TEXT_RULES
            for (int i = 0; i < gRuleCount; i++) CTWalkView(v, &gRules[i]);
#endif
        }
    } @catch (__unused NSException *e) {}

    NSArray *kids = CTTryGet(vc, @"childViewControllers");
    if ([kids isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids) CTInspectVC(k);
    }
    id presented = CTTryGet(vc, @"presentedViewController");
    if (presented) CTInspectVC(presented);
}

#pragma mark - 底部 Tab：移除「星播客」

static BOOL CTTabTitleMatch(NSString *title) {
    if (!title) return NO;
    return [title isEqualToString:[NSString stringWithUTF8String:kTabRemoveTitle]];
}

// 从标题 label 向上爬到自定义 Tab 按钮视图；找不到明确按钮类时返回 nil（禁止回退到顶层容器）
static UIView *CTTabButtonAncestor(UIView *hit) {
    UIView *cur = hit;
    int n = (int)(sizeof(kTabButtonClasses)/sizeof(kTabButtonClasses[0]));
    for (int i = 0; i < 4 && cur.superview; i++) {
        cur = cur.superview;
        if (CTClassNameInArray(cur, kTabButtonClasses, n)) return cur;
    }
    return nil;
}

// 自定义 TabBar（CustomTabBarVCtler）内，隐藏标题命中的 Tab 按钮
static void CTHideTabItemInView(UIView *root) {
#if !CT_ENABLE_TAB_HIDE
    return;
#else
    if (!root || gTabHiddenDone) return;
    for (id sub in root.subviews) {
        @try {
            if (![sub isKindOfClass:[UIView class]]) continue;
            UIView *sv = (UIView *)sub;
            NSString *t = CTSelfText(sv);
            if (CTTabTitleMatch(t)) {
                UIView *btn = CTTabButtonAncestor(sv);
                // 白名单二次校验：祖先必须是明确的 Tab 按钮类，否则不隐藏任何容器
                int n = (int)(sizeof(kTabButtonClasses)/sizeof(kTabButtonClasses[0]));
                if (btn && CTClassNameInArray(btn, kTabButtonClasses, n)) {
#if CT_TAB_APPLY
                    btn.hidden = YES;
                    btn.alpha = 0;
#endif
                    gTabHiddenDone = YES;
                    CTLog("自定义 Tab 命中：%@（%s）", t, object_getClassName(btn));
                    return;
                } else {
                    CTLog("Tab 标题命中但祖先非按钮类，跳过：%s", object_getClassName(btn));
                }
            }
            CTHideTabItemInView(sv);
        } @catch (__unused NSException *e) {}
    }
#endif
}

// 判定是否为按钮内部的图标/图片部件（这些跟随外层按钮布局，不能参与重排）。
static BOOL CTIsTabInnerPart(NSString *cn) {
    if (!cn) return NO;
    return [cn hasPrefix:@"ESTabbarGifBtn"] || [cn hasSuffix:@"GifBtn"];
}

// 收集白名单内、当前可见的**外层** Tab 按钮视图；内部图标部件排除，命中外层按钮后不再递归其子树。
static void CTCollectTabBtns(UIView *v, NSMutableArray *out) {
#if CT_ENABLE_TAB_HIDE
    if (![v isKindOfClass:[UIView class]]) return;
    int bn = (int)(sizeof(kTabButtonClasses)/sizeof(kTabButtonClasses[0]));
    for (id sub in v.subviews) {
        @try {
            if (![sub isKindOfClass:[UIView class]]) continue;
            UIView *sv = (UIView *)sub;
            NSString *cn = CTClassName(sv);
            if (!CTIsTabInnerPart(cn) &&
                CTClassNameInArray(sv, kTabButtonClasses, bn) &&
                !sv.hidden && sv.alpha >= 0.5) {
                [out addObject:sv];
                continue; // 外层按钮：内部图标/文字跟随按钮，不再向下收集
            }
            CTCollectTabBtns(sv, out);
        } @catch (__unused NSException *e) {}
    }
#endif
}

// 底栏重排：隐藏「星播客」后，剩余按钮保留原宽，在底栏宽度内均分间隙、左右贴边。
// 外层按钮缓存为弱引用，避免每拍递归整棵视图树；位置已正确时幂等跳过 setFrame，降低主线程开销。
static void CTRebuildTabBar(UIView *root) {
#if CT_ENABLE_TAB_HIDE
    if (!root) return;
    @try {
        // 1) 取缓存弱引用；失效（不足 2 个）才重新整树收集并缓存。
        NSMutableArray *btns = [NSMutableArray array];
        if (gTabBtnCache) {
            for (id p in gTabBtnCache) {
                if ([p isKindOfClass:[UIView class]]) [btns addObject:p];
            }
        }
        if (btns.count < 2) {
            [btns removeAllObjects];
            CTCollectTabBtns(root, btns);
            // MRR（非 ARC）：必须用 alloc/init 取得 +1 持有，autoreleased 的便捷构造
            // 会在池排空后变成野指针，下次心跳枚举/发消息即 SIGSEGV。
            [gTabBtnCache release];
            gTabBtnCache = [[NSPointerArray alloc]
                            initWithOptions:NSPointerFunctionsWeakMemory];
            for (UIView *b in btns) [gTabBtnCache addPointer:(__bridge void *)b];
        }
        if (btns.count < 2) return;

        // 2) 过滤当前不可见（被隐藏/透明）的按钮。
        NSMutableArray *visible = [NSMutableArray array];
        for (UIView *b in btns) {
            if (!b.hidden && b.alpha >= 0.5) [visible addObject:b];
        }
        if (visible.count < 2) return;

        [visible sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
            return a.frame.origin.x < b.frame.origin.x ? NSOrderedAscending : NSOrderedDescending;
        }];
        UIView *parent = [(UIView *)visible.firstObject superview];
        CGFloat W = parent ? parent.bounds.size.width
                           : [UIScreen mainScreen].bounds.size.width;
        CGFloat totalW = 0;
        for (UIView *b in visible) totalW += b.frame.size.width;
        CGFloat gap = (visible.count > 1) ? (W - totalW) / (visible.count - 1) : 0;
        if (gap < 0) gap = 0;

        // 3) 仅在坐标偏离目标时才 setFrame；位置已对则跳过，不触发布局/动画。
        BOOL changed = NO;
        CGFloat x = 0;
        for (UIView *b in visible) {
            CGRect f = b.frame;
            if (fabs(f.origin.x - x) > 0.5) {
                f.origin.x = x;
#if CT_TAB_APPLY
                b.frame = f;
#endif
                changed = YES;
            }
            x += f.size.width + gap;
        }
        if (changed) {
            CTLog("底栏重排：可见按钮 %d，宽 %.0f，间隙 %.1f，底栏宽 %.0f",
                  (int)visible.count, totalW, gap, W);
        }
    } @catch (NSException *e) {
        CTLog("底栏重排异常: %@", e);
    }
#endif
}

// 按钮级命中星播客：隐藏该按钮并在其父容器内幂等重排，调用栈与标题写入/布局同一帧。
static void CTHideMatchedTabButton(UIView *btn, const char *src) {
#if CT_ENABLE_TAB_HIDE
    if (!btn || gTabHiddenDone) return;
#if CT_TAB_APPLY
    btn.hidden = YES;
    btn.alpha = 0;
#endif
    gTabHiddenDone = YES;
    CTLog("[底栏] %s 拦截星播客（%s）", src, object_getClassName(btn));
    UIView *sv = btn.superview;
    if (sv) CTDeferRebuild(sv);
#endif
}

// 标题写入点：标准 UIButton setTitle:forState:，登录后 refresh 在此把标题填为星播客。
static void HookBtnSetTitle(id self, SEL _cmd, NSString *title, UIControlState state) {
    if (gOrigBtnSetTitle)
        ((void (*)(id, SEL, NSString *, UIControlState))gOrigBtnSetTitle)(self, _cmd, title, state);
#if CT_ENABLE_TAB_HIDE
    if (gTabHiddenDone || ![self isKindOfClass:[UIView class]]) return;
    if (CTTabTitleMatch(title)) CTHideMatchedTabButton((UIView *)self, "setTitle");
#endif
}

// 布局兜底：标题/图标后填的按钮，layoutSubviews 是成型后的最近同步点，早于心跳。
static void HookBtnLayout(id self, SEL _cmd) {
    if (gOrigBtnLayout)
        ((void (*)(id, SEL))gOrigBtnLayout)(self, _cmd);
#if CT_ENABLE_TAB_HIDE
    if (gTabHiddenDone || ![self isKindOfClass:[UIView class]]) return;
    NSString *t = CTSelfText((UIView *)self);
    if (CTTabTitleMatch(t)) CTHideMatchedTabButton((UIView *)self, "layoutSubviews");
#endif
}

// 在 ESTabbarButton 类上安装按钮级 swizzle（类懒加载时由心跳兜底补装）。
static void CTInstallTabButtonHook(void) {
#if CT_ENABLE_TAB_HIDE
    if (gBtnTitleHooked) return;
    Class c = objc_getClass("ESTabbarButton");
    if (!c) return;
    @try {
        SEL sTitle = sel_registerName("setTitle:forState:");
        Method mT = class_getInstanceMethod(c, sTitle);
        if (mT) {
            IMP old = method_getImplementation(mT);
            if (class_addMethod(c, sTitle, (IMP)HookBtnSetTitle,
                                method_getTypeEncoding(mT))) {
                // 本类原本未实现：新增槽已指向新实现；orig 必须保留为父类原始实现，
                // 切勿从新增槽再取 imp（那会取到 hook 自己，导致无限递归栈溢出）。
                gOrigBtnSetTitle = old;
            } else {
                gOrigBtnSetTitle = old;
                method_setImplementation(mT, (IMP)HookBtnSetTitle);
            }
        }
        SEL sLayout = sel_registerName("layoutSubviews");
        Method mL = class_getInstanceMethod(c, sLayout);
        if (mL) {
            IMP old = method_getImplementation(mL);
            if (class_addMethod(c, sLayout, (IMP)HookBtnLayout,
                                method_getTypeEncoding(mL))) {
                gOrigBtnLayout = old;
            } else {
                gOrigBtnLayout = old;
                method_setImplementation(mL, (IMP)HookBtnLayout);
            }
        }
        gBtnTitleHooked = YES;
        CTLog("[底栏] 按钮级 hook 已装（ESTabbarButton）");
    } @catch (__unused NSException *e) {}
#endif
}

// 共享：取底栏 view，隐藏星播客并按 4 按钮幂等重排。
static void CTApplyTabBarCleanup(id self) {
#if CT_ENABLE_TAB_HIDE
    id v = CTTryGet(self, @"view");
    if ([v isKindOfClass:[UIView class]]) {
        CTHideTabItemInView(v);
        CTRebuildTabBar(v);
    }
#endif
}

// 把底栏清理推迟到主队列下一拍：Hook 处于布局/滚动同步栈内时递归遍历视图树会重入 App
// 布局流程并触发首页轮播死循环；异步派发避开当前同步栈，排队标志防止高频 layout 堆积 block。
static void CTDeferTabCleanup(id vc) {
#if CT_ENABLE_TAB_HIDE
    if (!vc || gTabCleanupQueued) return;
    gTabCleanupQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        gTabCleanupQueued = NO;
        CTApplyTabBarCleanup(vc);
    });
#endif
}

// 异步重排：只收集按钮并 setFrame 均分，不做整树隐藏；供按钮级命中、单点隐藏完成后下一拍再重排，
// 与 VC 异步 cleanup 共用排队标志，避免高频 layout 往主队列堆 block。
static void CTDeferRebuild(UIView *container) {
#if CT_ENABLE_TAB_HIDE
    if (!container || gTabCleanupQueued) return;
    gTabCleanupQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        gTabCleanupQueued = NO;
        CTRebuildTabBar(container);
    });
#endif
}

// 诊断：早期 hook 触发时，底栏子树里已有几个外层按钮、各是什么标题/位置。
static void __attribute__((unused)) CTDumpTabBarState(UIView *v) {
#if CT_ENABLE_TAB_HIDE
    if (!v) return;
    NSMutableArray *arr = [NSMutableArray array];
    CTCollectTabBtns(v, arr);
    CTLog("[底栏诊断] 早期可见按钮=%d", (int)arr.count);
    for (UIView *b in arr) {
        CTLog("   - %@ 文本=%@ 框=%.0f,%.0f %.0fx%.0f",
              CTClassName(b), CTSelfText(b) ?: @"",
              b.frame.origin.x, b.frame.origin.y, b.frame.size.width, b.frame.size.height);
    }
#endif
}

// 底栏 VC viewDidAppear: 回调：布局完成后同步重排一次，避免等到下一拍心跳才就位。
static void HookTabBarAppear(id self, SEL _cmd, BOOL animated) {
    if (gOrigTabBarAppear) ((void (*)(id, SEL, BOOL))gOrigTabBarAppear)(self, _cmd, animated);
#if CT_ENABLE_TAB_HIDE && CT_VC_BODY_CLEANUP
    CTDeferTabCleanup(self);
#endif
}

// 最早同步点：initTabbarView 内按钮已成型；清理推迟到下一拍主队列，避免在布局栈内同步遍历视图树。
static void HookTabBarInit(id self, SEL _cmd) {
    if (gOrigTabBarInit) ((void (*)(id, SEL))gOrigTabBarInit)(self, _cmd);
#if CT_ENABLE_TAB_HIDE && CT_VC_BODY_CLEANUP
    CTDeferTabCleanup(self);
#endif
}

// viewDidLayoutSubviews：清理推迟到下一拍主队列，避开当前布局/滚动同步栈，防止重入首页轮播联动。
static void HookTabBarLayout(id self, SEL _cmd) {
    if (gOrigTabBarLayout) ((void (*)(id, SEL))gOrigTabBarLayout)(self, _cmd);
#if CT_ENABLE_TAB_HIDE && CT_VC_BODY_CLEANUP
    CTDeferTabCleanup(self);
#endif
}

// 按类一次性 swizzle 底栏控制器的 viewDidAppear: / initTabbarView / viewDidLayoutSubviews。
static void CTSwizzleTabBarClass(Class c) {
#if CT_ENABLE_TAB_HIDE
    if (!c) return;
    Method m = class_getInstanceMethod(c, sel_registerName("viewDidAppear:"));
    if (m && !gOrigTabBarAppear) {
        gOrigTabBarAppear = method_getImplementation(m);
        method_setImplementation(m, (IMP)HookTabBarAppear);
    }
    Method mi = class_getInstanceMethod(c, sel_registerName("initTabbarView"));
    if (mi && !gOrigTabBarInit) {
        gOrigTabBarInit = method_getImplementation(mi);
        method_setImplementation(mi, (IMP)HookTabBarInit);
    }
    Method ml = class_getInstanceMethod(c, sel_registerName("viewDidLayoutSubviews"));
    if (ml && !gOrigTabBarLayout) {
        gOrigTabBarLayout = method_getImplementation(ml);
        method_setImplementation(ml, (IMP)HookTabBarLayout);
    }
#endif
}

// constructor 阶段（类已随主镜像注册）就按类名装好 hook，抢在 initTabbarView 执行之前，
// 避免等心跳探测到实例时按钮早已上屏。
static void CTInstallTabBarClassHook(void) {
#if CT_ENABLE_TAB_HIDE
    if (gTabBarAppearHooked && !CT_GROUP_TAB_BTN) return;
    @try {
#if CT_GROUP_TAB_VC
        Class c = objc_getClass(kTabBarClassName);
        if (c) {
            CTSwizzleTabBarClass(c);
            gTabBarAppearHooked = YES;
            CTLog("[底栏] constructor 类级 hook 已装（%s）", kTabBarClassName);
        }
#endif
#if CT_GROUP_TAB_BTN
        CTInstallTabButtonHook();
#endif
    } @catch (__unused NSException *e) {}
#endif
}

// 心跳兜底：若 constructor 未拿到类（类懒加载），探测到实例后再按实例类安装。
static void CTInstallTabBarAppearHook(id vc) {
#if CT_ENABLE_TAB_HIDE
    if (!vc) return;
#if CT_GROUP_TAB_VC
    if (!gTabBarAppearHooked) {
        @try {
            CTSwizzleTabBarClass(object_getClass(vc));
            gTabBarAppearHooked = YES;
            CTLog("[底栏] 心跳兜底 hook viewDidAppear:/initTabbarView");
        } @catch (__unused NSException *e) {}
    }
#endif
#if CT_GROUP_TAB_BTN
    CTInstallTabButtonHook();
#endif
#endif
}

// 「我的」页「精选」标签按钮：精确等于「精选」才隐藏按钮自身，不向上爬祖先，
// 避免误伤同排兄弟的「已订业务」等按钮。
static void CTHideFeaturedTagInView(UIView *root) {
    if (!root) return;
    NSString *exact = [NSString stringWithUTF8String:kFeaturedExactTitle];
    for (UIView *sub in root.subviews) {
        @try {
            // 先快筛类型：非 UILabel 直接递归子树，跳过关联对象查询与文本读取（热点路径）。
            if (![sub isKindOfClass:[UILabel class]]) {
                CTHideFeaturedTagInView(sub);
                continue;
            }
            if (objc_getAssociatedObject(sub, &kCTCleanedKey)) continue;
            // 真机结构：「精选」UILabel 与 UIButton 是同层兄弟（按钮内置 titleLabel 为空）。
            // 以 label 中点定位同层覆盖它的按钮，再藏按钮内箭头，不爬更高祖先。
            UILabel *lb = (UILabel *)sub;
            NSString *t = lb.text.length ? lb.text : lb.attributedText.string;
            if (t && [t isEqualToString:exact] && sub.superview) {
                UIView *row = sub.superview;
                const char *rowCls = row ? object_getClassName(row) : NULL;
                // 首页标签行按钮本体 ESFeedNewTabButton：按需求保留精选文字与胶囊按钮，
                // 本组不做任何隐藏（不藏 label、不藏按钮、不设关联对象）。
                BOOL homeTabButton = (rowCls && strcmp(rowCls, "ESFeedNewTabButton") == 0);
                if (!homeTabButton) {
                    CGPoint c = CGPointMake(sub.frame.origin.x + sub.frame.size.width / 2.0,
                                            sub.frame.origin.y + sub.frame.size.height / 2.0);
                    UIView *featuredBtn = nil;
                    for (UIView *peer in row.subviews) {
                        if ([peer isKindOfClass:[UIButton class]] &&
                            CGRectContainsPoint(peer.frame, c)) {
                            featuredBtn = peer;
                            break;
                        }
                    }
                    if (!objc_getAssociatedObject(sub, &kCTCleanedKey)) {
                        objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if CT_APPLY_CLEANUP
                        sub.hidden = YES;
                        sub.alpha = 0;
#endif
                        gFeaturedDone = YES;
                        CTLog("精选 label 隐藏");
                    }
                    if (featuredBtn) {
                        if (!objc_getAssociatedObject(featuredBtn, &kCTCleanedKey)) {
                            objc_setAssociatedObject(featuredBtn, &kCTCleanedKey, @(YES),
                                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if CT_APPLY_CLEANUP
                            featuredBtn.hidden = YES;
                            featuredBtn.alpha = 0;
#endif
                            CTLog("精选按钮隐藏：%s", object_getClassName(featuredBtn));
                        }
                        // 按钮区域内的箭头 UIImageView
                        for (UIView *peer in row.subviews) {
                            if ([peer isKindOfClass:[UIImageView class]] &&
                                CGRectContainsRect(featuredBtn.frame, peer.frame) &&
                                !objc_getAssociatedObject(peer, &kCTCleanedKey)) {
                                objc_setAssociatedObject(peer, &kCTCleanedKey, @(YES),
                                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if CT_APPLY_CLEANUP
                                peer.hidden = YES;
                                peer.alpha = 0;
#endif
                                CTLog("精选箭头隐藏：%s", object_getClassName(peer));
                            }
                        }
                    }
                }
            }
        } @catch (__unused NSException *e) {}
        CTHideFeaturedTagInView(sub);
    }
}

static void CTInspectTabBarController(UIViewController *vc) {
    if (!vc) return;
    // 自定义 TabBar 容器：按标题隐藏对应按钮
    if ([NSStringFromClass([vc class]) isEqualToString:
            [NSString stringWithUTF8String:kTabBarClassName]]) {
        gHomeReached = YES;
        @try { CTHideTabItemInView(vc.view); } @catch (__unused NSException *e) {}
#if CT_GROUP_TAB_VC
        @try { CTInstallTabBarAppearHook(vc); } @catch (__unused NSException *e) {}
#endif
        @try { CTRebuildTabBar(vc.view); } @catch (__unused NSException *e) {}
    }

    UITabBarController *tbc = nil;
    if ([vc isKindOfClass:[UITabBarController class]]) {
        tbc = (UITabBarController *)vc;
    } else {
        id t = CTTryGet(vc, @"tabBarController");
        if ([t isKindOfClass:[UITabBarController class]]) tbc = t;
    }

    if (tbc) {
        @try {
            UITabBar *bar = tbc.tabBar;
            NSArray *items = bar.items;
            if (!items || items.count == 0) return;

#if CT_ENABLE_TAB_REBUILD
            NSMutableArray *keep = [NSMutableArray array];
            for (UITabBarItem *it in items) {
                if (!CTTabTitleMatch(it.title)) [keep addObject:it];
            }
            if (keep.count != items.count) {
                [bar setItems:keep animated:NO];
                CTLog("已移除 Tab：%s（剩余 %d 项）", kTabRemoveTitle, (int)keep.count);
            }
#endif
            // 兜底：隐藏 tabBar 内标题命中的按钮视图（仅按钮白名单类，避免误藏容器）
#if CT_ENABLE_TAB_HIDE
            int bn = (int)(sizeof(kTabButtonClasses)/sizeof(kTabButtonClasses[0]));
            for (UIView *bv in bar.subviews) {
                NSString *bt = CTSelfText(bv);
                if (CTTabTitleMatch(bt) && CTClassNameInArray(bv, kTabButtonClasses, bn)) {
#if CT_APPLY_CLEANUP
                    bv.hidden = YES;
#endif
                    CTLog("Tab 命中：%@", bt);
                }
            }
#endif
        } @catch (NSException *e) {
            CTLog("Tab 处理异常: %@", e);
        }
    }

    NSArray *kids = CTTryGet(vc, @"childViewControllers");
    if ([kids isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids) CTInspectTabBarController(k);
    }
}

#pragma mark - 开屏广告 VC hook（ESLaunchController）

__attribute__((unused)) static IMP gLaunchOrigViewDidLoad = NULL;

static void LaunchViewDidLoadHook(id self, SEL _cmd) {
    if (gLaunchOrigViewDidLoad) {
        ((void (*)(id, SEL))gLaunchOrigViewDidLoad)(self, _cmd);
    }
    @try {
#if CT_APPLY_CLEANUP
        UIView *v = [self view];
        if (v) [v removeFromSuperview];
        [self removeFromParentViewController];
        if ([self presentedViewController]) {
            [self dismissViewControllerAnimated:NO completion:nil];
        }
        if ([self respondsToSelector:@selector(remove)]) {
            [self performSelector:@selector(remove) withObject:nil afterDelay:0.0];
        }
#endif
        CTLog("开屏 VC viewDidLoad：%s", object_getClassName(self));
    } @catch (__unused NSException *e) {}
}

static void CTHookLaunchVC(void) {
#if !CT_HOOK_LAUNCH_VC
    return;
#else
    if (gLoadingVCHooked) return;
    int n = (int)(sizeof(kLaunchVCClasses)/sizeof(kLaunchVCClasses[0]));
    BOOL done = NO;
    for (int i = 0; i < n; i++) {
        Class cls = nil;
        @try { cls = objc_getClass(kLaunchVCClasses[i]); }
        @catch (__unused NSException *e) { continue; }
        if (!cls) continue;
        Method m = class_getInstanceMethod(cls, @selector(viewDidLoad));
        if (m) {
            gLaunchOrigViewDidLoad = method_getImplementation(m);
            method_setImplementation(m, (IMP)LaunchViewDidLoadHook);
            done = YES;
            CTLog("已 hook 开屏 VC：%s", kLaunchVCClasses[i]);
        }
    }
    if (done) gLoadingVCHooked = YES;
#endif
}

#pragma mark - 开屏 VC 兜底关闭（按类名，不按关键词删根视图）

static BOOL CTIsLaunchVC(UIViewController *vc) {
    if (!vc) return NO;
    NSString *cn = [NSString stringWithUTF8String:object_getClassName(vc)];
    int n = (int)(sizeof(kLaunchVCClasses)/sizeof(kLaunchVCClasses[0]));
    for (int i = 0; i < n; i++) {
        if ([cn isEqualToString:[NSString stringWithUTF8String:kLaunchVCClasses[i]]]) return YES;
    }
    return NO;
}

static void CTDismissLaunchVC(UIViewController *vc) {
    if (!vc) return;
    @try {
        if (CTIsLaunchVC(vc)) {
#if CT_APPLY_CLEANUP
            UIView *v = vc.view;
            if (v) [v removeFromSuperview];
            [vc removeFromParentViewController];
            if ([vc presentedViewController]) {
                [vc dismissViewControllerAnimated:NO completion:nil];
            }
#endif
            CTLog("开屏 VC 命中：%s", object_getClassName(vc));
            return;
        }
    } @catch (__unused NSException *e) {}
    id presented = CTTryGet(vc, @"presentedViewController");
    if (presented) CTDismissLaunchVC(presented);
}

static void CTCleanSplash(void) {
#if !CT_HOOK_LAUNCH_VC
    return;
#else
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - gStartTime > CT_SPLASH_WINDOW_SECONDS) return;
    NSArray *windows = CTAllWindows();
    for (UIWindow *w in windows) {
        @try {
            if (w.rootViewController) CTDismissLaunchVC(w.rootViewController);
        } @catch (__unused NSException *e) {}
    }
#endif
}

// 兜底：递归隐藏登录页内全屏的原生 UIImageView（广告大图 ivLaunch）。
// 仅匹配类名恰好为 UIImageView 的视图，ESImageView 子类（默认背景 imgV）保留。
static void CTHideFullscreenAdImage(UIView *root) {
    if (!root) return;
    CGSize b = [UIScreen mainScreen].bounds.size;
    for (UIView *sub in root.subviews) {
        @try {
            NSString *cname = CTClassName(sub);
            CGRect f = sub.frame;
            BOOL fullscreen = f.size.width >= b.width * 0.85 && f.size.height >= b.height * 0.85;
            if ([cname isEqualToString:@"UIImageView"] && fullscreen &&
                !objc_getAssociatedObject(sub, &kCTCleanedKey)) {
                objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if CT_APPLY_CLEANUP
                sub.hidden = YES;
                sub.alpha = 0;
#endif
                CTLog("开屏大图兜底隐藏：%s %.0fx%.0f", [cname UTF8String], f.size.width, f.size.height);
            }
        } @catch (__unused NSException *e) {}
        CTHideFullscreenAdImage(sub);
    }
}

// 藏登录页附属控件（活动入口/跳过/倒计时/分享），广告大图保留。
// 供心跳兜底、launchWebImage / activateGCDTimer 早期 hook 复用。
// 打上专属锁定标记：后续全局 setHidden:/setAlpha: hook 会持续压制 App 的放开操作。
static void HideSplashAttachments(id vc) {
    if (!vc) return;
    int n = (int)(sizeof(kSplashAdViewKeys)/sizeof(kSplashAdViewKeys[0]));
    for (int i = 0; i < n; i++) {
        id v = CTTryGet(vc, [NSString stringWithUTF8String:kSplashAdViewKeys[i]]);
        if ([v isKindOfClass:[UIView class]]) {
            UIView *iv = (UIView *)v;
            BOOL first = !objc_getAssociatedObject(iv, &kCTSplashLockedKey);
            objc_setAssociatedObject(iv, &kCTSplashLockedKey, @(YES),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(iv, &kCTCleanedKey, @(YES),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if CT_APPLY_CLEANUP
            iv.hidden = YES;
            iv.alpha = 0;
#endif
            if (first) {
                CTLog("开屏附属控件隐藏：%s.%s", object_getClassName(vc), kSplashAdViewKeys[i]);
            }
        }
    }
}

// 全局压制：被锁定的开屏附属控件，App 任何 setHidden:/setAlpha: 放开都被压回隐藏。
static IMP gOrigSetHidden = NULL;
static IMP gOrigSetAlpha = NULL;
static Method gMHidden = NULL;
static Method gMAlpha = NULL;
static BOOL gHiddenAlphaRestored = NO;

static void HookSetHidden(id self, SEL _cmd, BOOL hidden) {
    // 首页稳定后不再需要开屏锁定：早退直接放行，跳过探针计数/计时，避免高频
    // setHidden 调用每拍都过计数器与两次 mach 计时。
    if (gHomeReached && gTabHiddenDone) {
        if (gOrigSetHidden) ((void (*)(id, SEL, BOOL))gOrigSetHidden)(self, _cmd, hidden);
        return;
    }
    gHookHiddenCnt++;
    uint64_t h0 = mach_absolute_time();
#if CT_APPLY_CLEANUP
    if (objc_getAssociatedObject(self, &kCTSplashLockedKey)) hidden = YES;
#endif
    if (gOrigSetHidden) ((void (*)(id, SEL, BOOL))gOrigSetHidden)(self, _cmd, hidden);
    gHookHiddenNs += mach_absolute_time() - h0;
}

static void HookSetAlpha(id self, SEL _cmd, CGFloat alpha) {
    if (gHomeReached && gTabHiddenDone) {
        if (gOrigSetAlpha) ((void (*)(id, SEL, CGFloat))gOrigSetAlpha)(self, _cmd, alpha);
        return;
    }
    gHookAlphaCnt++;
    uint64_t h0 = mach_absolute_time();
#if CT_APPLY_CLEANUP
    if (objc_getAssociatedObject(self, &kCTSplashLockedKey)) alpha = 0;
#endif
    if (gOrigSetAlpha) ((void (*)(id, SEL, CGFloat))gOrigSetAlpha)(self, _cmd, alpha);
    gHookAlphaNs += mach_absolute_time() - h0;
}

// 首页稳定后把 setHidden:/setAlpha: 还原为原始实现，彻底去掉这两条基类消息的转发层；
// addSubview: 事件驱动挂钩保留（新楼层上树仍需实时捕获）。开屏锁定在 home 前已完成。
static void CTUninstallHiddenAlphaHook(void) {
    if (gMHidden && gOrigSetHidden) method_setImplementation(gMHidden, gOrigSetHidden);
    if (gMAlpha && gOrigSetAlpha) method_setImplementation(gMAlpha, gOrigSetAlpha);
}

// 最早同步点拦截：登录页内右侧按钮/背景在加入视图树的那一刻即锁定隐藏，
// 赶在本次布局/渲染提交之前，避免首帧闪现（比方法末尾、心跳都早）。
static IMP gOrigAddSubview = NULL;

static BOOL CTResponderIsLogin(UIResponder *r) {
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) {
            const char *cn = object_getClassName(r);
            if (cn && strstr(cn, kLoadingVCClassName)) return YES;
        }
        r = [r nextResponder];
    }
    return NO;
}

static BOOL CTResponderIsTabBar(UIResponder *r) {
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) {
            const char *cn = object_getClassName(r);
            if (cn && strstr(cn, kTabBarClassName)) return YES;
        }
        r = [r nextResponder];
    }
    return NO;
}

static void HookAddSubview(id self, SEL _cmd, UIView *sub) {
    gHookAddCnt++;
    uint64_t h0 = mach_absolute_time();
    if (gOrigAddSubview) ((void (*)(id, SEL, UIView *))gOrigAddSubview)(self, _cmd, sub);
    // 事件驱动：强删块当场捕获，无条件执行（纯 C 比较，未命中仅 8 次 strcmp 即返回），
    // 不依赖 gHomeReached/gTabHiddenDone——首屏块在这些标志置位前就会上树。
    CTForceRemoveIfMatch(sub);
    // 登录页 CTA/右侧按钮、底栏星播客一次性拦截完成后，其余 addSubview 直接放行，不遍历 responder 链。
    if (gHomeReached && gTabHiddenDone) return;
    @try {
        if (![self isKindOfClass:[UIView class]] || ![sub isKindOfClass:[UIView class]]) return;
        if (CTResponderIsLogin((UIResponder *)self)) {
            CGRect f = sub.frame;
            CGFloat sw = [UIScreen mainScreen].bounds.size.width;
            BOOL rightSide = f.origin.x > sw - 110;  // 右上角分享 / 右下角跳过及其背景
            const char *cn = object_getClassName(sub);
            BOOL ctaBtn = cn && (strstr(cn, "ImageButton") != NULL);  // 中部偏下广告 CTA 大按钮
            if (rightSide || ctaBtn) {
                objc_setAssociatedObject(sub, &kCTSplashLockedKey, @(YES),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if CT_APPLY_CLEANUP
                sub.hidden = YES;
                sub.alpha = 0;
#endif
                CTLog("[开屏] addSubview 拦截(%s)：%@ %.0f,%.0f %.0fx%.0f",
                      ctaBtn ? "CTA" : "右侧", CTClassName(sub),
                      f.origin.x, f.origin.y, f.size.width, f.size.height);
            }
            return;
        }
#if CT_ENABLE_TAB_HIDE
        // 底栏按钮上树即隐藏星播客，零闪现（与 initTabbarView 类级 hook 双保险）。
        if (!gTabHiddenDone) {
            BOOL inTab = CTResponderIsTabBar((UIResponder *)self);
            NSString *t = CTSelfText(sub);
            CGRect f2 = sub.frame;
            if (inTab && gAddSubDiag < 24) {
                gAddSubDiag++;
                CTLog("[底栏-addSub] 父=%@ 子=%@ 文本=%@ 框=%.0f,%.0f %.0fx%.0f",
                      CTClassName(self), CTClassName(sub),
                      t ?: @"", f2.origin.x, f2.origin.y, f2.size.width, f2.size.height);
            }
            if (inTab && CTTabTitleMatch(t)) {
                UIView *btn = CTTabButtonAncestor(sub);
                int n = (int)(sizeof(kTabButtonClasses)/sizeof(kTabButtonClasses[0]));
                if (btn && CTClassNameInArray(btn, kTabButtonClasses, n)) {
#if CT_APPLY_CLEANUP
                    btn.hidden = YES;
                    btn.alpha = 0;
#endif
                    objc_setAssociatedObject(btn, &kCTSplashLockedKey, @(YES),
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    gTabHiddenDone = YES;
                    CTLog("[底栏] addSubview 拦截星播客（%s）", object_getClassName(btn));
                }
            }
        }
#endif
    } @catch (__unused NSException *e) {}
    gHookAddNs += mach_absolute_time() - h0;
}

#if CT_FRAME_PROBE
static double CTFrameMs(uint64_t ns) {
    if (gFrameTb.denom == 0) mach_timebase_info(&gFrameTb);
    return (double)ns * gFrameTb.numer / gFrameTb.denom / 1e6;
}

static void HookFrameLayout(id self, SEL _cmd) {
    // 仅计时列表型视图（主竖排 ScrollView / feed 瀑布流 CollectionView / 内嵌横向列表）；
    // 普通楼层视图直接放行，避免每一次布局都过 isKindOfClass 与累加。
    if (![self isKindOfClass:[UIScrollView class]]) {
        if (gOrigLayoutSubviews) ((void (*)(id, SEL))gOrigLayoutSubviews)(self, _cmd);
        return;
    }
    uint64_t t0 = mach_absolute_time();
    if (gOrigLayoutSubviews) ((void (*)(id, SEL))gOrigLayoutSubviews)(self, _cmd);
    uint64_t dt = mach_absolute_time() - t0;
    gFrameLayoutCnt++;
    gFrameLayoutNs += dt;
    double ms = CTFrameMs(dt);
    if (ms > gFrameLayoutPeakMs) {
        gFrameLayoutPeakMs = ms;
        const char *cn = object_getClassName(self);
        if (cn) {
            strncpy(gFrameLayoutPeakCls, cn, sizeof(gFrameLayoutPeakCls) - 1);
            gFrameLayoutPeakCls[sizeof(gFrameLayoutPeakCls) - 1] = 0;
        }
    }
}

static void HookFrameContentOffset(id self, SEL _cmd, CGPoint off) {
    uint64_t t0 = mach_absolute_time();
    if (gOrigContentOffset) ((void (*)(id, SEL, CGPoint))gOrigContentOffset)(self, _cmd, off);
    uint64_t dt = mach_absolute_time() - t0;
    gFrameScrollCnt++;
    gFrameScrollNs += dt;
    double ms = CTFrameMs(dt);
    if (ms > gFrameScrollPeakMs) {
        gFrameScrollPeakMs = ms;
        const char *cn = object_getClassName(self);
        if (cn) {
            strncpy(gFrameScrollPeakCls, cn, sizeof(gFrameScrollPeakCls) - 1);
            gFrameScrollPeakCls[sizeof(gFrameScrollPeakCls) - 1] = 0;
        }
    }
}

static void CTInstallFrameProbe(void) {
    static BOOL installed = NO;
    if (installed) return;
    @try {
        Class uiv = objc_getClass("UIView");
        if (uiv) {
            Method ml = class_getInstanceMethod(uiv, @selector(layoutSubviews));
            if (ml) {
                gOrigLayoutSubviews = method_getImplementation(ml);
                method_setImplementation(ml, (IMP)HookFrameLayout);
            }
        }
        Class sv = objc_getClass("UIScrollView");
        if (sv) {
            Method mc = class_getInstanceMethod(sv, @selector(setContentOffset:));
            if (mc) {
                gOrigContentOffset = method_getImplementation(mc);
                method_setImplementation(mc, (IMP)HookFrameContentOffset);
            }
        }
        installed = YES;
        CTLog("[帧探针] 已安装 layoutSubviews/setContentOffset 计时");
    } @catch (NSException *e) {
        CTLog("[帧探针] 安装异常: %@", e);
    }
}
#endif

static void CTInstallSplashLockViewHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    @try {
        Class uiv = objc_getClass("UIView");
        if (uiv) {
            Method mh = class_getInstanceMethod(uiv, @selector(setHidden:));
            if (mh) {
                gOrigSetHidden = method_getImplementation(mh);
                gMHidden = mh;
                method_setImplementation(mh, (IMP)HookSetHidden);
            }
            Method ma = class_getInstanceMethod(uiv, @selector(setAlpha:));
            if (ma) {
                gOrigSetAlpha = method_getImplementation(ma);
                gMAlpha = ma;
                method_setImplementation(ma, (IMP)HookSetAlpha);
            }
#if CT_HOOK_ADDSUBVIEW
            Method ms = class_getInstanceMethod(uiv, @selector(addSubview:));
            if (ms) {
                gOrigAddSubview = method_getImplementation(ms);
                method_setImplementation(ms, (IMP)HookAddSubview);
            }
#endif
        }
        installed = YES;
        CTLog("[开屏] 已安装附属控件显隐锁定");
    } @catch (NSException *e) {
        CTLog("[开屏] 显隐锁定 hook 异常: %@", e);
    }
}

// launchWebImage：广告资源回调，跳过/分享按钮在此创建并 addSubview。
// 原实现返回后立即藏附属控件，赶在首帧渲染前，避免倒计时按钮先闪现一帧。
static void HookLaunchWebImage(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    IMP orig = NULL;
    id stored = objc_getAssociatedObject(cls, &kCTWebOrigIMPKey);
    if ([stored isKindOfClass:[NSValue class]]) {
        orig = (IMP)[stored pointerValue];
    }
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
#if CT_ENABLE_SPLASH_AD
    @try {
        HideSplashAttachments(self);
    } @catch (__unused NSException *e) {}
#endif
}

// activateGCDTimer：倒计时启动时会把 skipButton/背景 setHidden:NO 并置顶，
// 覆盖之前的隐藏。原实现跑完后再压回隐藏（显隐锁定 hook 也会兜底压制）。
static void HookActivateGCDTimer(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    IMP orig = NULL;
    id stored = objc_getAssociatedObject(cls, &kCTGcdOrigIMPKey);
    if ([stored isKindOfClass:[NSValue class]]) {
        orig = (IMP)[stored pointerValue];
    }
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
#if CT_ENABLE_SPLASH_AD
    @try {
        HideSplashAttachments(self);
    } @catch (__unused NSException *e) {}
#endif
}

// 心跳里对登录页实例取真实类（真机为 Aspects 子类），一次性 hook 两个广告回调。
static Class gWebHookedClasses[4] = {NULL, NULL, NULL, NULL};

static BOOL CTHookOneSelector(Class cls, SEL sel, IMP newImp, char *origKey, const char *tag) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    objc_setAssociatedObject(cls, origKey, [NSValue valueWithPointer:orig],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    method_setImplementation(m, newImp);
    CTLog("[开屏] 已 hook %s.%s", object_getClassName(cls), tag);
    return YES;
}

static BOOL CTHookWebImageOnClass(Class cls) {
    if (!cls) return NO;
    for (int i = 0; i < 4; i++) {
        if (gWebHookedClasses[i] == cls) return YES;
    }
    @try {
        CTHookOneSelector(cls, sel_registerName("launchWebImage"),
                          (IMP)HookLaunchWebImage, &kCTWebOrigIMPKey, "launchWebImage");
        CTHookOneSelector(cls, sel_registerName("activateGCDTimer"),
                          (IMP)HookActivateGCDTimer, &kCTGcdOrigIMPKey, "activateGCDTimer");
        for (int i = 0; i < 4; i++) {
            if (!gWebHookedClasses[i]) { gWebHookedClasses[i] = cls; break; }
        }
        return YES;
    } @catch (NSException *e) {
        CTLog("[开屏] 广告回调 hook 异常: %@", e);
        return NO;
    }
}

// 心跳早期：按类名直连主二进制父类（静态注册），抢在首个广告回调前装好。
static void CTInstallSplashWebImageHookClass(void) {
#if CT_ENABLE_SPLASH_AD
    @try {
        Class cls = objc_getClass(kLoadingVCClassName);
        CTHookWebImageOnClass(cls);
    } @catch (__unused NSException *e) {}
#endif
}

// 实例兜底：父类未命中（Aspects 动态子类）时，对真实实例类补 hook。
static void CTInstallSplashWebImageHook(id vc) {
#if CT_ENABLE_SPLASH_AD
    if (!vc) return;
    @try { CTHookWebImageOnClass(object_getClass(vc)); }
    @catch (__unused NSException *e) {}
#endif
}

// 登录页（CTLoginLoadingVCtler）内开屏广告附属控件隐藏；
// 不动控制器、不打断导航链；大图 ivLaunch/detailImageView 保留显示。
static void CTCleanSplashAd(UIViewController *vc) {
#if !CT_ENABLE_SPLASH_AD
    return;
#else
    if (!vc) return;
    @try {
        NSString *cn = [NSString stringWithUTF8String:object_getClassName(vc)];
        NSString *loadCls = [NSString stringWithUTF8String:kLoadingVCClassName];
        if ([cn isEqualToString:loadCls] || [cn hasPrefix:loadCls]) {
            CTInstallSplashWebImageHook(vc);
            HideSplashAttachments(vc);
            CTSplashProbe(vc);
        }
    } @catch (__unused NSException *e) {}

    NSArray *kids = CTTryGet(vc, @"childViewControllers");
    if ([kids isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids) CTCleanSplashAd(k);
    }
    id presented = CTTryGet(vc, @"presentedViewController");
    if (presented) CTCleanSplashAd(presented);
#endif
}

// 登录页只读探针：记录跳过按钮 target/action、候选跳转方法是否存在、登录状态 ivar。
// 只读取，不调用任何跳转、不改视图行为。
static void CTSplashProbe(UIViewController *vc) {
#if !CT_SPLASH_PROBE
    return;
#else
    if (!vc) return;
    NSString *cn = nil;
    @try {
        cn = [NSString stringWithUTF8String:object_getClassName(vc)];
    } @catch (__unused NSException *e) {}
    NSString *loadCls = [NSString stringWithUTF8String:kLoadingVCClassName];
    BOOL isLogin = cn && ([cn hasPrefix:loadCls] ||
                          [cn containsString:@"Login"] || [cn containsString:@"Loading"]);
    if (isLogin && !objc_getAssociatedObject(vc, &kCTProbedKey)) {
        objc_setAssociatedObject(vc, &kCTProbedKey, @(YES),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CTLog("[探针] 进入登录页 VC: %@", cn);
        @try {
            int sn = (int)(sizeof(kSplashProbeSelectors)/sizeof(kSplashProbeSelectors[0]));
            for (int i = 0; i < sn; i++) {
                SEL sel = sel_registerName(kSplashProbeSelectors[i]);
                CTLog("[探针] %s responds=%d", kSplashProbeSelectors[i],
                      (int)[vc respondsToSelector:sel]);
            }
            int kn = (int)(sizeof(kSplashProbeStateKeys)/sizeof(kSplashProbeStateKeys[0]));
            for (int i = 0; i < kn; i++) {
                id val = CTTryGet(vc, [NSString stringWithUTF8String:kSplashProbeStateKeys[i]]);
                CTLog("[探针] %s = %@", kSplashProbeStateKeys[i], val ?: @"(nil)");
            }
            id sb = CTTryGet(vc, @"skipButton");
            if ([sb isKindOfClass:[UIControl class]]) {
                UIControl *b = (UIControl *)sb;
                CTLog("[探针] 跳过按钮 targets=%@", [b allTargets]);
                SEL aSel = sel_registerName("actionsForTarget:forControlEvents:");
                for (id t in [b allTargets]) {
                    NSArray *acts = nil;
                    @try {
                        acts = ((NSArray *(*)(id, SEL, id, UIControlEvents))objc_msgSend)
                               (b, aSel, t, UIControlEventTouchUpInside);
                    } @catch (__unused NSException *e) {}
                    CTLog("[探针]   target=%@ action=%@", t, acts);
                }
            } else {
                CTLog("[探针] 跳过按钮非 UIControl: %@", sb ?: @"(nil)");
            }
            const char *adKeys[] = { "ivLaunch", "detailImageView", "detailImageViewBtn",
                                     "imgV", "skipButton", "skipBtnBackV", "shareButton" };
            for (int i = 0; i < (int)(sizeof(adKeys)/sizeof(adKeys[0])); i++) {
                id v = CTTryGet(vc, [NSString stringWithUTF8String:adKeys[i]]);
                if ([v isKindOfClass:[UIView class]]) {
                    UIView *vv = (UIView *)v;
                    CGRect f = vv.frame;
                    CTLog("[探针] %s = %@ frame=(%.0f,%.0f %.0fx%.0f) hidden=%d alpha=%.2f",
                          adKeys[i], vv, f.origin.x, f.origin.y, f.size.width, f.size.height,
                          (int)vv.hidden, vv.alpha);
                } else {
                    CTLog("[探针] %s = %@", adKeys[i], v ?: @"(nil)");
                }
            }
        } @catch (NSException *e) {
            CTLog("[探针] 异常: %@", e);
        }
    }
    NSArray *kids = CTTryGet(vc, @"childViewControllers");
    if ([kids isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids) CTSplashProbe(k);
    }
    id presented = CTTryGet(vc, @"presentedViewController");
    if (presented) CTSplashProbe(presented);
#endif
}

// 登录页存活期间逐心跳采样状态时序：判断等待卡在倒计时(reciprocalCount/isCountdown)
// 还是自动登录完成(isAutoLoginEnd)，只读不改。
static void CTSplashPoll(UIViewController *vc) {
#if !CT_SPLASH_PROBE
    return;
#else
    if (!vc) return;
    @try {
        NSString *cn = [NSString stringWithUTF8String:object_getClassName(vc)];
        NSString *loadCls = [NSString stringWithUTF8String:kLoadingVCClassName];
        BOOL isLogin = cn && ([cn hasPrefix:loadCls] ||
                              [cn containsString:@"Login"] || [cn containsString:@"Loading"]);
        if (isLogin) {
            if (objc_getAssociatedObject(vc, &kCTPollStopKey)) return;
            NSNumber *gotoF   = CTTryGet(vc, @"isGotoHome");
            NSNumber *endF   = CTTryGet(vc, @"isAutoLoginEnd");
            NSNumber *countF = CTTryGet(vc, @"isCountdown");
            NSNumber *status = CTTryGet(vc, @"status");
            NSNumber *hasAuto= CTTryGet(vc, @"isHasAutoLogin");
            NSNumber *logining=CTTryGet(vc, @"autoLogining");
            NSNumber *recip  = CTTryGet(vc, @"reciprocalCount");
            NSNumber *n = objc_getAssociatedObject(vc, &kCTPollKey);
            int idx = n ? [n intValue] : 0;
            CTLog("[采样#%d] end=%@ countdown=%@ goto=%@ status=%@ hasAuto=%@ logining=%@ recip=%@",
                  idx, endF ?: @"?", countF ?: @"?", gotoF ?: @"?", status ?: @"?",
                  hasAuto ?: @"?", logining ?: @"?", recip ?: @"?");
            objc_setAssociatedObject(vc, &kCTPollKey, @(idx + 1),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if ([gotoF boolValue]) {
                objc_setAssociatedObject(vc, &kCTPollStopKey, @(YES),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    } @catch (__unused NSException *e) {}
    NSArray *kids = CTTryGet(vc, @"childViewControllers");
    if ([kids isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids) CTSplashPoll(k);
    }
    id presented = CTTryGet(vc, @"presentedViewController");
    if (presented) CTSplashPoll(presented);
#endif
}

// 递归收集 VC 树中类名含 TabBar 的控制器（判断 sharedTabbar 是否已存在）。
static void CTCollectTabBarVCs(UIViewController *vc, NSMutableArray *out) {
    if (!vc) return;
    @try {
        const char *c = object_getClassName(vc);
        if (c && strstr(c, "TabBar")) {
            [out addObject:[NSString stringWithUTF8String:c]];
        }
        NSArray *kids = CTTryGet(vc, @"childViewControllers");
        if ([kids isKindOfClass:[NSArray class]]) {
            for (UIViewController *k in kids) CTCollectTabBarVCs(k, out);
        }
        id presented = CTTryGet(vc, @"presentedViewController");
        if (presented) CTCollectTabBarVCs(presented, out);
    } @catch (__unused NSException *e) {}
}

// 只读探测 gotoHome 前置就绪度：delegate / delegate.tabBarController /
// 当前窗口是否已存在 TabBar 实例；不调用任何跳转、不改状态。
static void CTSplashReady(UIViewController *vc) {
#if !CT_SPLASH_PROBE
    return;
#else
    if (!vc) return;
    @try {
        NSString *cn = [NSString stringWithUTF8String:object_getClassName(vc)];
        NSString *loadCls = [NSString stringWithUTF8String:kLoadingVCClassName];
        BOOL isLogin = cn && ([cn hasPrefix:loadCls] ||
                              [cn containsString:@"Login"] || [cn containsString:@"Loading"]);
        if (isLogin && !objc_getAssociatedObject(vc, &kCTReadyKey)) {
            objc_setAssociatedObject(vc, &kCTReadyKey, @(YES),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            UIApplication *app = [UIApplication sharedApplication];
            id del = [app delegate];
            CTLog("[就绪] delegate=%@", del ?: @"(nil)");
            id tbc = CTTryGet(del, @"tabBarController");
            CTLog("[就绪] delegate.tabBarController=%@", tbc ?: @"(nil)");

            NSMutableArray *tabs = [NSMutableArray array];
            NSArray *windows = CTAllWindows();
            for (UIWindow *w in windows) {
                CTLog("[就绪] window rootVC=%@", w.rootViewController ?: @"(nil)");
                if (w.rootViewController) CTCollectTabBarVCs(w.rootViewController, tabs);
            }
            CTLog("[就绪] 现存 TabBar 实例: %@", tabs.count ? tabs : @"(无)");

            const char *readyKeys[] = { "actionType", "isShareing", "isOnClickShareBtn",
                                        "isAutoLogined", "isAutoLoginEnd", "isHasAutoLogin" };
            for (int i = 0; i < (int)(sizeof(readyKeys)/sizeof(readyKeys[0])); i++) {
                id val = CTTryGet(vc, [NSString stringWithUTF8String:readyKeys[i]]);
                CTLog("[就绪] %s = %@", readyKeys[i], val ?: @"(nil)");
            }
        }
    } @catch (NSException *e) {
        CTLog("[就绪] 异常: %@", e);
    }
    NSArray *kids = CTTryGet(vc, @"childViewControllers");
    if ([kids isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids) CTSplashReady(k);
    }
    id presented = CTTryGet(vc, @"presentedViewController");
    if (presented) CTSplashReady(presented);
#endif
}

// 登录完成且 TabBar 就绪后，复用 App 自己的 gotoHome 提前进首页（不等倒计时）。
// 全程 @try 兜底，触发只执行一次；不自行 setRootViewController、不移除流程 VC。
static void CTSplashEarlyGo(UIViewController *vc) {
#if !CT_EARLY_GOTO_HOME
    return;
#else
    if (!vc) return;
    @try {
        NSString *cn = [NSString stringWithUTF8String:object_getClassName(vc)];
        NSString *loadCls = [NSString stringWithUTF8String:kLoadingVCClassName];
        BOOL isLogin = cn && ([cn hasPrefix:loadCls] ||
                              [cn containsString:@"Login"] || [cn containsString:@"Loading"]);
        if (isLogin && !objc_getAssociatedObject(vc, &kCTEarlyGoKey)) {
            NSNumber *endF  = CTTryGet(vc, @"isAutoLoginEnd");
            NSNumber *hasA  = CTTryGet(vc, @"isHasAutoLogin");
            NSNumber *gotoF = CTTryGet(vc, @"isGotoHome");
            id del = [[UIApplication sharedApplication] delegate];
            id tbc = CTTryGet(del, @"tabBarController");
            SEL gsel = sel_registerName("gotoHome");

            BOOL ready = [endF boolValue] && [hasA boolValue] &&
                          ![gotoF boolValue] && tbc != nil &&
                          [vc respondsToSelector:gsel];
            if (ready) {
                objc_setAssociatedObject(vc, &kCTEarlyGoKey, @(YES),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                CTLog("[提前跳] 触发 gotoHome（end=%@ hasAuto=%@ tbc=%@）",
                      endF, hasA, tbc);
                ((void (*)(id, SEL))objc_msgSend)(vc, gsel);
                NSMutableString *roots = [NSMutableString string];
                for (UIWindow *w in CTAllWindows()) {
                    if (w.rootViewController) {
                        [roots appendFormat:@"%@ ",
                         [NSString stringWithUTF8String:object_getClassName(w.rootViewController)]];
                    }
                }
                CTLog("[提前跳] 调用后 rootVC=%@ tbc=%@", roots,
                      CTTryGet(del, @"tabBarController"));
            } else {
                CTLog("[提前跳] 暂不满足：end=%@ hasAuto=%@ goto=%@ tbc=%@ responds=%d",
                      endF, hasA, gotoF, tbc ?: @"(nil)", (int)[vc respondsToSelector:gsel]);
            }
        }
    } @catch (NSException *e) {
        CTLog("[提前跳] 异常: %@", e);
    }
    NSArray *kids = CTTryGet(vc, @"childViewControllers");
    if ([kids isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids) CTSplashEarlyGo(k);
    }
    id presented = CTTryGet(vc, @"presentedViewController");
    if (presented) CTSplashEarlyGo(presented);
#endif
}

#pragma mark - 合规行数据源层过滤

// 分组模型 ESSettingPageAdList.setSettingPageAdSecList: 替换实现：
// 入参为行模型数组 ESSettingPageAdSECList*，剔除标题命中合规关键词的行，
// 再把剩余行交回原 setter，使三行根本不进数据源、不渲染 cell。
static void HookSetSecList(id self, SEL _cmd, NSArray *arr) {
#if CT_FILTER_PRIVACY_MODEL
    NSArray *pass = arr;
    int drop = 0;
    if ([arr isKindOfClass:[NSArray class]]) {
        NSMutableArray *keep = [NSMutableArray array];
        int kn = (int)(sizeof(kPrivacyRowKeywords)/sizeof(kPrivacyRowKeywords[0]));
        for (id row in arr) {
            NSString *title = CTTryGet(row, @"title");
            if (CTHaystackContains(title, kPrivacyRowKeywords, kn)) {
                drop++;
                CTLog("[数据源] 剔除合规行：%@", title ?: @"(空标题)");
                continue;
            }
            [keep addObject:row];
        }
        pass = keep;
        if (drop > 0) CTLog("[数据源] 本分组共剔除 %d 条合规行，剩余 %lu 条",
                            drop, (unsigned long)keep.count);
    }
    if (gOrigSetSecList) {
        ((void (*)(id, SEL, NSArray *))gOrigSetSecList)(self, _cmd, pass);
    }
#else
    if (gOrigSetSecList)
        ((void (*)(id, SEL, NSArray *))gOrigSetSecList)(self, _cmd, arr);
#endif
}

// 类在运行时可能尚未加载：心跳里反复检测，存在且未安装时一次性 swizzle。
static void CTInstallPrivacyFilter(void) {
#if CT_FILTER_PRIVACY_MODEL
    if (gPrivacyFilterHooked) return;
    @try {
        Class cls = objc_getClass(kSecListModelClassName);
        if (!cls) return;
        SEL sel = sel_registerName("setSettingPageAdSecList:");
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            gOrigSetSecList = method_getImplementation(m);
            method_setImplementation(m, (IMP)HookSetSecList);
            gPrivacyFilterHooked = YES;
            CTLog("[数据源] 已 hook %s.setSettingPageAdSecList:", kSecListModelClassName);
        }
    } @catch (NSException *e) {
        CTLog("[数据源] hook 异常: %@", e);
    }
#endif
}

#pragma mark - 已订业务 tab 只读探针（不改行为）

// 外层容器 ESSelectedAndSubscribedView.tabSelectClick:：点击切换回调，sender 为被点按钮。
static void HookSubTabClick(id self, SEL _cmd, id sender) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterClick++; CTProbeOuterRecord(self);
#endif
#if CT_PROBE_SUBSCRIBED
    @try {
        id selBtn = CTTryGet(self, @"selectedBtn");
        id subBtn = CTTryGet(self, @"subscribedBtn");
        id selView = CTTryGet(self, @"selectedView");
        id subView = CTTryGet(self, @"subscribedView");
        BOOL selBtnOn = [CTTryGet(selBtn, @"isSelected") boolValue];
        BOOL subBtnOn = [CTTryGet(subBtn, @"isSelected") boolValue];
        BOOL selHide = [selView isKindOfClass:[UIView class]] ? ((UIView *)selView).hidden : YES;
        BOOL subHide = [subView isKindOfClass:[UIView class]] ? ((UIView *)subView).hidden : YES;
        NSUInteger subCnt = [subView isKindOfClass:[UIView class]] ? ((UIView *)subView).subviews.count : 0;
        id isLoad = CTTryGet(subView, @"isLoad");
        const char *senderCls = sender ? object_getClassName(sender) : "(nil)";
        const char *hit = "未知";
        if (sender == selBtn) hit = "精选btn";
        else if (sender == subBtn) hit = "已订btn";
        CTLog("[已订] 切换前 容器=%p sender=%p(%s) 命中=%s 精选btn=%d 已订btn=%d 精选view隐藏=%d 已订view隐藏=%d 已订子视图=%lu isLoad=%@",
              (void *)self, (void *)sender, senderCls, hit, (int)selBtnOn, (int)subBtnOn,
              (int)selHide, (int)subHide, (unsigned long)subCnt, isLoad ?: @"(nil)");
    } @catch (NSException *e) {
        CTLog("[已订] tabClick 探针异常: %@", e);
    }
#endif
    if (gOrigSubTabClick) ((void (*)(id, SEL, id))gOrigSubTabClick)(self, _cmd, sender);
#if CT_PROBE_SUBSCRIBED
    @try {
        id selView = CTTryGet(self, @"selectedView");
        id subView = CTTryGet(self, @"subscribedView");
        BOOL selHide = [selView isKindOfClass:[UIView class]] ? ((UIView *)selView).hidden : YES;
        BOOL subHide = [subView isKindOfClass:[UIView class]] ? ((UIView *)subView).hidden : YES;
        NSUInteger subCnt = [subView isKindOfClass:[UIView class]] ? ((UIView *)subView).subviews.count : 0;
        NSUInteger selCnt = [selView isKindOfClass:[UIView class]] ? ((UIView *)selView).subviews.count : 0;
        CTLog("[已订] 切换后 精选view隐藏=%d 已订view隐藏=%d 精选子视图=%lu 已订子视图=%lu",
              (int)selHide, (int)subHide, (unsigned long)selCnt, (unsigned long)subCnt);
    } @catch (NSException *e) {
        CTLog("[已订] 切换后探针异常: %@", e);
    }
#endif
}

// 公共：容器若仍停在精选（subscribedView 隐藏），同步点已订业务拉回。
// 切到已订后 subscribedView 不再隐藏，再次进入不会重复触发，天然防抖。
static void CTEnsureSubscribed(id self, const char *src) {
#if CT_DEFAULT_SUBSCRIBED
    if (!self) return;
    @try {
        id subView = CTTryGet(self, @"subscribedView");
        id subBtn = CTTryGet(self, @"subscribedBtn");
        BOOL subHide = [subView isKindOfClass:[UIView class]] ? ((UIView *)subView).hidden : YES;
#if CT_SIMULATE_CLICK
        if (subHide && [subBtn isKindOfClass:[UIControl class]]) {
            [((UIControl *)subBtn) sendActionsForControlEvents:UIControlEventTouchUpInside];
            CTLog("[已订] %s 切到已订业务 容器=%p", src ?: "?", (void *)self);
        }
#endif
        CTLayoutSubscribedTab(self, src);
    } @catch (__unused NSException *e) {}
#else
    (void)self; (void)src;
#endif
}

// 行容器 layoutSubviews 回调：先走该行容器原实现，再在 App 摆完按钮的同帧校正位置。
static const void *kRowOrigKey = &kRowOrigKey;
static void RowLayoutSubviews(id row, SEL _cmd) {
    IMP orig = (IMP)[objc_getAssociatedObject(row, kRowOrigKey) pointerValue];
    if (orig) ((void (*)(id, SEL))orig)(row, _cmd);
    @try {
        if (gSubOuterContainer) CTEnsureSubscribed(gSubOuterContainer, "row-layout");
    } @catch (__unused NSException *e) {}
}

// 按真实基类缓存专属子类，只 swizzle 当前这一个实例，不动类方法表。
static Class EnsureRowSubclass(Class base, IMP *outOrig) {
    if (!gRowSubclasses) {
        gRowSubclasses = [[NSMutableDictionary alloc] init];
        gRowOrigs = [[NSMutableDictionary alloc] init];
    }
    Class sub = (Class)[gRowSubclasses objectForKey:(id)base];
    if (sub) {
        *outOrig = (IMP)[[gRowOrigs objectForKey:(id)base] pointerValue];
        return sub;
    }
    Method m = class_getInstanceMethod(base, sel_registerName("layoutSubviews"));
    IMP orig = m ? method_getImplementation(m) : NULL;
    sub = objc_allocateClassPair(base, "CTRowSub", 0);
    class_addMethod(sub, sel_registerName("layoutSubviews"),
                    (IMP)RowLayoutSubviews, "v@:");
    objc_registerClassPair(sub);
    [gRowSubclasses setObject:(id)sub forKey:(id)base];
    if (orig) [gRowOrigs setObject:[NSValue valueWithPointer:orig] forKey:(id)base];
    *outOrig = orig;
    return sub;
}

static void CTHookRowContainer(UIView *row, id outer) {
    if (!row) return;
    if (!gHookedRows) gHookedRows = [[NSMutableSet alloc] init];
    if ([gHookedRows containsObject:row]) return;
    IMP orig = NULL;
    Class sub = EnsureRowSubclass([row class], &orig);
    if (orig) objc_setAssociatedObject(row, kRowOrigKey, [NSValue valueWithPointer:orig],
                                      OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (gSubOuterContainer != outer) {
        if (gSubOuterContainer) [gSubOuterContainer release];
        gSubOuterContainer = [outer retain];
    }
    [gHookedRows addObject:row];
    object_setClass(row, sub);
    CTLog("  [已订tab] hook 行容器 %p 类=%s", (void *)row, object_getClassName(row));
}

// 按钮 setFrame: 回调：先调原实现摆帧，再同帧校正到精选位（幂等，已就位则 dx≈0 跳过）。
static void BtnSetFrame(id self, SEL _cmd, CGRect f) {
    IMP orig = (IMP)[objc_getAssociatedObject(self, kBtnOrigKey) pointerValue];
    if (orig) ((void (*)(id, SEL, CGRect))orig)(self, _cmd, f);
    @try {
        if (gSubOuterContainer) CTLayoutSubscribedTab(gSubOuterContainer, "btn-setFrame");
    } @catch (__unused NSException *e) {}
}

static void BtnSetCenter(id self, SEL _cmd, CGPoint p) {
    IMP orig = (IMP)[objc_getAssociatedObject(self, kBtnCenterOrigKey) pointerValue];
    if (orig) ((void (*)(id, SEL, CGPoint))orig)(self, _cmd, p);
    @try {
        if (gSubOuterContainer) CTLayoutSubscribedTab(gSubOuterContainer, "btn-setCenter");
    } @catch (__unused NSException *e) {}
}

static Class EnsureBtnSubclass(Class base, IMP *outOrig) {
    if (!gBtnSubclasses) {
        gBtnSubclasses = [[NSMutableDictionary alloc] init];
        gBtnOrigs = [[NSMutableDictionary alloc] init];
        gBtnCenterOrigs = [[NSMutableDictionary alloc] init];
    }
    Class sub = (Class)[gBtnSubclasses objectForKey:(id)base];
    if (sub) {
        *outOrig = (IMP)[[gBtnOrigs objectForKey:(id)base] pointerValue];
        return sub;
    }
    Method mf = class_getInstanceMethod(base, sel_registerName("setFrame:"));
    IMP orig = mf ? method_getImplementation(mf) : NULL;
    Method mc = class_getInstanceMethod(base, sel_registerName("setCenter:"));
    IMP origCenter = mc ? method_getImplementation(mc) : NULL;
    sub = objc_allocateClassPair(base, "CTBtnSub", 0);
    class_addMethod(sub, sel_registerName("setFrame:"),
                    (IMP)BtnSetFrame, "v@:{CGRect=ffff}");
    class_addMethod(sub, sel_registerName("setCenter:"),
                    (IMP)BtnSetCenter, "v@:{CGPoint=dd}");
    objc_registerClassPair(sub);
    [gBtnSubclasses setObject:(id)sub forKey:(id)base];
    if (orig) [gBtnOrigs setObject:[NSValue valueWithPointer:orig] forKey:(id)base];
    if (origCenter) [gBtnCenterOrigs setObject:[NSValue valueWithPointer:origCenter] forKey:(id)base];
    *outOrig = orig;
    return sub;
}

static void CTHookButtonSetFrame(UIView *btn, id outer) {
    if (!btn) return;
    if (!gHookedBtns) gHookedBtns = [[NSMutableSet alloc] init];
    if ([gHookedBtns containsObject:btn]) return;
    IMP orig = NULL;
    Class sub = EnsureBtnSubclass([btn class], &orig);
    if (orig) objc_setAssociatedObject(btn, kBtnOrigKey, [NSValue valueWithPointer:orig],
                                       OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    IMP origCenter = (IMP)[[gBtnCenterOrigs objectForKey:(id)[btn class]] pointerValue];
    if (origCenter) objc_setAssociatedObject(btn, kBtnCenterOrigKey, [NSValue valueWithPointer:origCenter],
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (gSubOuterContainer != outer) {
        if (gSubOuterContainer) [gSubOuterContainer release];
        gSubOuterContainer = [outer retain];
    }
    [gHookedBtns addObject:btn];
    object_setClass(btn, sub);
    CTLog("  [已订tab] hook 已订按钮 %p 类=%s", (void *)btn, object_getClassName(btn));
}

// 我的页 tab 按钮水平平移一个视图（手动 frame 下直接改 frame）。
static void CTDriftViewX(UIView *v, CGFloat dx) {
    if (!v) return;
    CGRect f = v.frame;
    f.origin.x += dx;
    v.frame = f;
}

// 已订 label 约束重锚：旧链「已订label.Left -> 精选label.Right+33.2」把已订跟在精选右侧，
// 精选隐藏后该链仍把已订拉回原位（改 frame 会被下一轮 autolayout 覆盖）。停用旧 leading/left
// 与可能的 centerX/trailing 约束，新建「已订label.Left -> row.Left + 16」，让已订整体占精选原位。
// NSLayoutConstraint 的 secondItem/secondAttribute 只读，只能停用旧约束、新建替代。
static void CTReanchorSubscribedLabel(UIView *row, UIView *subLb, BOOL dump) {
    if (!row || !subLb) return;
    BOOL leadToRow = NO;
    NSArray *sets = @[ row.constraints ?: @[], subLb.constraints ?: @[] ];
    for (NSArray *cs in sets) {
        for (NSLayoutConstraint *c in cs) {
            if (c.firstItem != subLb) continue;
            if (c.firstAttribute == NSLayoutAttributeLeft ||
                c.firstAttribute == NSLayoutAttributeLeading) {
                if (c.secondItem == row) { leadToRow = YES; continue; } // 已锚 row 左侧，保留
                if (dump) CTLog("      停用旧leading: %s.%s -> %s.%s const=%.1f",
                      object_getClassName(c.firstItem), CTAttrName(c.firstAttribute),
                      c.secondItem ? object_getClassName(c.secondItem) : "-",
                      CTAttrName(c.secondAttribute), c.constant);
                c.active = NO;
            } else if (c.firstAttribute == NSLayoutAttributeCenterX ||
                       c.firstAttribute == NSLayoutAttributeTrailing ||
                       c.firstAttribute == NSLayoutAttributeRight) {
                if (dump) CTLog("      停用横向约束: %s.%s const=%.1f",
                      object_getClassName(c.firstItem), CTAttrName(c.firstAttribute), c.constant);
                c.active = NO;
            }
        }
    }
    if (leadToRow) return; // 已存在锚 row 左侧的约束，不重复新建
    NSLayoutConstraint *lead = [NSLayoutConstraint constraintWithItem:subLb
        attribute:NSLayoutAttributeLeft relatedBy:NSLayoutRelationEqual
        toItem:row attribute:NSLayoutAttributeLeft multiplier:1.0 constant:16.0];
    lead.active = YES;
    CTLog("  [已订tab] 已订label 重锚 -> row.Left+16");
}

// 探针：dump 某视图（或外层容器）的约束明细，判断水平锚点能否直接改 constant。
static void CTDumpBtnConstraints(id self, UIView *selBtn, UIView *subBtn) {
    @try {
        NSArray *boxes = @[@{@"v": self ?: [NSNull null], @"tag": @"容器"},
                           @{@"v": selBtn ?: [NSNull null], @"tag": @"精选btn"},
                           @{@"v": subBtn ?: [NSNull null], @"tag": @"已订btn"}];
        for (NSDictionary *box in boxes) {
            id v = box[@"v"];
            if (![v isKindOfClass:[UIView class]]) continue;
            UIView *uv = (UIView *)v;
            const char *tag = [box[@"tag"] UTF8String];
            CTLog("    [%s 约束%lu]", tag, (unsigned long)uv.constraints.count);
            for (NSLayoutConstraint *c in uv.constraints) {
                const char *f = c.firstItem ? object_getClassName(c.firstItem) : "nil";
                const char *s = c.secondItem ? object_getClassName(c.secondItem) : "-";
                CTLog("      %s.%s -> %s.%s const=%.1f pri=%.0f active=%d",
                      f, CTAttrName(c.firstAttribute), s, CTAttrName(c.secondAttribute),
                      c.constant, c.priority, (int)c.isActive);
            }
        }
        // 父级（行容器）约束 + 几何：区分摆帧来源是约束锚点 / transform 平移 / center。
        for (int bi = 0; bi < 2; bi++) {
            UIView *b = bi == 0 ? selBtn : subBtn;
            if (![b isKindOfClass:[UIView class]]) continue;
            UIView *sup = b.superview;
            NSMutableString *chain = [NSMutableString string];
            for (UIView *p = b; p; p = p.superview) {
                [chain appendFormat:@"%s>", object_getClassName(p)];
            }
            CTLog("      [几何] center=%.1f,%.1f bounds=%.1f,%.1f transform(tx=%.2f,ty=%.2f) 链=%@",
                  b.center.x, b.center.y, b.bounds.size.width, b.bounds.size.height,
                  b.transform.tx, b.transform.ty, chain);
            if (sup) {
                CTLog("      [行容器] super=%s frame=%.0f,%.0f %.0fx%.0f center=%.1f,%.1f 约束%lu",
                      object_getClassName(sup), sup.frame.origin.x, sup.frame.origin.y,
                      sup.frame.size.width, sup.frame.size.height, sup.center.x, sup.center.y,
                      (unsigned long)sup.constraints.count);
                for (NSLayoutConstraint *c in sup.constraints) {
                    const char *f = c.firstItem ? object_getClassName(c.firstItem) : "nil";
                    const char *s = c.secondItem ? object_getClassName(c.secondItem) : "-";
                    CTLog("        行容器 %s.%s -> %s.%s rel=%ld const=%.1f active=%d",
                          f, CTAttrName(c.firstAttribute), s, CTAttrName(c.secondAttribute),
                          (long)c.relation, c.constant, (int)c.isActive);
                }
            }
        }
        // 外层容器直接子视图：定位两个行容器/内容视图的原始摆帧来源。
        if ([self isKindOfClass:[UIView class]]) {
            UIView *outerV = (UIView *)self;
            for (UIView *ch in outerV.subviews) {
                CTLog("      [outer子视图] %s frame=%.0f,%.0f %.0fx%.0f hidden=%d 约束%lu",
                      object_getClassName(ch), ch.frame.origin.x, ch.frame.origin.y,
                      ch.frame.size.width, ch.frame.size.height, (int)ch.hidden,
                      (unsigned long)ch.constraints.count);
            }
            // outer 自身约束：挂在父级上的 A/B 行容器并排摆帧锚点（leading/centerX/间距）。
            CTLog("      [outer约束%lu]", (unsigned long)outerV.constraints.count);
            for (NSLayoutConstraint *c in outerV.constraints) {
                const char *f = c.firstItem ? object_getClassName(c.firstItem) : "nil";
                const char *s = c.secondItem ? object_getClassName(c.secondItem) : "-";
                CTLog("        outer %s.%s -> %s.%s rel=%ld const=%.1f active=%d",
                      f, CTAttrName(c.firstAttribute), s, CTAttrName(c.secondAttribute),
                      (long)c.relation, c.constant, (int)c.isActive);
            }
        }
    } @catch (__unused NSException *e) {}
}

// 我的页：精选按钮隐藏后，把「已订业务」按钮/文字/箭头整体平移到原精选位置。
// 先 dump 六视图 frame 与自身约束数（探针），判断是手动 frame 还是 Masonry 约束；
// 手动 frame 平移即生效；若受约束，setFrame 会被布局覆盖，需下一轮改锚点。
static void CTLayoutSubscribedTab(id self, const char *src) {
#if CT_DEFAULT_SUBSCRIBED
    if (!self) return;
    @try {
        id sb = CTTryGet(self, @"selectedBtn");
        id tb = CTTryGet(self, @"subscribedBtn");
        id tl = CTTryGet(self, @"subscribedLabel");
        id tt = CTTryGet(self, @"subscribedTagImageView");
        UIView *selBtn = [sb isKindOfClass:[UIView class]] ? (UIView *)sb : nil;
        UIView *subBtn = [tb isKindOfClass:[UIView class]] ? (UIView *)tb : nil;
        UIView *subLb  = [tl isKindOfClass:[UIView class]] ? (UIView *)tl : nil;
        UIView *subTag = [tt isKindOfClass:[UIView class]] ? (UIView *)tt : nil;
        // 两个按钮都挂 setFrame:/setCenter: 跟随：已订先摆、精选后摆，精选就位那次
        // 回调时两按钮都有帧，当场把已订校正到精选位，抢在首帧渲染前。
#if CT_INSTANCE_HOOK
        if (subBtn) CTHookButtonSetFrame(subBtn, self);
        if (selBtn) CTHookButtonSetFrame(selBtn, self);
#endif
        if (!selBtn || !subBtn) return;

        CTLog("  [已订tab %s] 精选btn %dx%d@%d,%d(约束%lu) 已订btn %dx%d@%d,%d(约束%lu) 已订label %@ 已订tag %@",
              src ?: "?",
              (int)selBtn.frame.size.width, (int)selBtn.frame.size.height,
              (int)selBtn.frame.origin.x, (int)selBtn.frame.origin.y,
              (unsigned long)selBtn.constraints.count,
              (int)subBtn.frame.size.width, (int)subBtn.frame.size.height,
              (int)subBtn.frame.origin.x, (int)subBtn.frame.origin.y,
              (unsigned long)subBtn.constraints.count,
              subLb ? @("有") : @("无"), subTag ? @("有") : @("无"));

        // 未完成首次布局（宽/高仍为 0）时不算 dx、不平移，等下一帧布局完成再校正，
        // 避免在 0x0 frame 上平移导致首帧原位上屏后再跳一次。
        if (selBtn.frame.size.width <= 0 || selBtn.frame.size.height <= 0 ||
            subBtn.frame.size.width <= 0 || subBtn.frame.size.height <= 0) {
            CTLog("  [已订tab %s] 按钮未布局，跳过平移", src ?: "?");
            return;
        }

        static BOOL gSubConstraintsDumped = NO;
        if (!gSubConstraintsDumped) {
            gSubConstraintsDumped = YES;
            CTDumpBtnConstraints(self, selBtn, subBtn);
        }

        // 按钮由其直接父视图（行容器）在 layoutSubviews 里摆帧；对该行容器做实例级
        // hook，后续每次 App 重排行容器都在同帧校正，抢在外层异步回调之前完成就位。
#if CT_INSTANCE_HOOK
        CTHookRowContainer(subBtn.superview, self);
#endif

        CGFloat dx = selBtn.frame.origin.x - subBtn.frame.origin.x;

        // 约束层：把已订 label 从「精选label.Right」链重锚到 row.Left+16（精选原位）。
        // 标签行是 Masonry autolayout，只改 frame 会被下一轮布局拉回；必须改锚点。
        // 每次回调都重跑：App reload 重建约束后旧链会重新生成，需再次停用。
        static BOOL gReanchorDumped = NO;
        UIView *rowV = subLb.superview ?: subBtn.superview;
        CTReanchorSubscribedLabel(rowV, subLb, !gReanchorDumped);
        gReanchorDumped = YES;

        if (fabs(dx) < 0.5) return; // 已在精选位，幂等跳过首帧 frame 兜底
        // 首帧兜底：约束解析前，btn/箭头随 label 一并平移一帧（label 由约束管，不再 frame 平移）。
        CTDriftViewX(subBtn, dx);
        CTDriftViewX(subTag, dx);
        CTLog("  [已订tab] 已订整体平移 dx=%.1f，btn@%d,%d", dx,
              (int)subBtn.frame.origin.x, (int)subBtn.frame.origin.y);
    } @catch (__unused NSException *e) {}
#else
    (void)self; (void)src;
#endif
}

// 外层 loadContentView：初始化内容视图完成后，默认切到「已订业务」。
static void HookLoadContentView(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterLoadContent++; CTProbeOuterRecord(self);
#endif
    if (gOrigLoadContentView) ((void (*)(id, SEL))gOrigLoadContentView)(self, _cmd);
#if CT_DEFAULT_SUBSCRIBED
    CTEnsureSubscribed(self, "loadContentView");
#endif
}

// returnInitialState：App 把两个 tab 状态恢复成默认精选（selectedBtn 选中）。
// 原实现跑完后在同一调用栈内立即拉回已订，抢在首帧上屏，避免精选先闪现。
static void HookReturnInitialState(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterReturnInit++; CTProbeOuterRecord(self);
#endif
    if (gOrigReturnInitState) ((void (*)(id, SEL))gOrigReturnInitState)(self, _cmd);
#if CT_DEFAULT_SUBSCRIBED
    CTEnsureSubscribed(self, "returnInitialState");
#endif
}

// 外层容器未重写 didMoveToWindow，运行期注入该方法：视图进入窗口即同步校正，
// 比心跳轮询更早，消除"精选先显示一拍再被拉回"的延迟。
static void HookOuterDidMoveToWindow(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterMoveWin++; CTProbeOuterRecord(self);
#endif
#if CT_DEFAULT_SUBSCRIBED
    @try {
        UIWindow *win = CTTryGet(self, @"window");
        if (win) CTEnsureSubscribed(self, "didMoveToWindow");
    } @catch (__unused NSException *e) {}
#endif
}

// 外层容器 layoutSubviews：App 完成自动布局后在同一帧校正已订按钮位置，
// 避免首帧按原位上屏、下一帧再平移造成的可见跳动。
static void HookOuterLayoutSubviews(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterLayout++; CTProbeOuterRecord(self);
#endif
    if (gOrigOuterLayout) ((void (*)(id, SEL))gOrigOuterLayout)(self, _cmd);
#if CT_DEFAULT_SUBSCRIBED
    @try {
        CTEnsureSubscribed(self, "layoutSubviews");
        // 外层布局时子按钮可能尚未排好（0x0），下一拍主队列再校正一次，
        // 不等 0.5s 心跳，缩短首帧原位停留时间。
        dispatch_async(dispatch_get_main_queue(), ^{
            CTEnsureSubscribed(self, "layoutSubviews-next");
        });
    } @catch (__unused NSException *e) {}
#endif
}

// App 主动搭建/重排楼层的方法：orig 跑完紧跟校正，尽量抢在首帧渲染前把按钮就位。
static void HookLoadTabView(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterLoadTab++; CTProbeOuterRecord(self);
#endif
    if (gOrigLoadTabView) ((void (*)(id, SEL))gOrigLoadTabView)(self, _cmd);
#if CT_DEFAULT_SUBSCRIBED
    @try { CTEnsureSubscribed(self, "loadTabView"); } @catch (__unused NSException *e) {}
#endif
}
static void HookReloadFloorLayout(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterReload++; CTProbeOuterRecord(self);
#endif
    if (gOrigReloadFloorLayout) ((void (*)(id, SEL))gOrigReloadFloorLayout)(self, _cmd);
#if CT_DEFAULT_SUBSCRIBED
    @try { CTEnsureSubscribed(self, "reloadFloorLayout"); } @catch (__unused NSException *e) {}
#endif
}
static void HookLoadIPhoneFloor(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterIPhone++; CTProbeOuterRecord(self);
#endif
    if (gOrigLoadIPhoneFloor) ((void (*)(id, SEL))gOrigLoadIPhoneFloor)(self, _cmd);
#if CT_DEFAULT_SUBSCRIBED
    @try { CTEnsureSubscribed(self, "loadIPhoneFloor"); } @catch (__unused NSException *e) {}
#endif
}

// 心跳兜底：扫描外层容器，若仍停在精选则自动切到已订业务（最后一道防线）。
static void CTDefaultSubscribed(UIView *root) {
#if CT_DEFAULT_SUBSCRIBED
    if (!root) return;
    @try {
        NSString *cn = CTClassName(root);
        NSString *outer = [NSString stringWithUTF8String:kOuterSubContainerClassName];
        if ([cn isEqualToString:outer] || [cn hasPrefix:outer]) {
            CTEnsureSubscribed(root, "heartbeat");
        }
        for (UIView *sub in root.subviews) {
            gDefNodes++;
            if (!objc_getAssociatedObject(sub, &kCTCleanedKey)) CTDefaultSubscribed(sub);
        }
    } @catch (__unused NSException *e) {}
#endif
}

// 外层 subscribedRequest：请求已订业务数据并挂载 subscribedView。
static void HookOuterSubReq(id self, SEL _cmd) {
#if CT_PROBE_OUTER_ATTR
    gCntOuterSubReq++; CTProbeOuterRecord(self);
#endif
#if CT_PROBE_SUBSCRIBED
    CTLog("[已订] 外层 subscribedRequest 调用");
#endif
    if (gOrigOuterSubReq) ((void (*)(id, SEL))gOrigOuterSubReq)(self, _cmd);
}

// 内层 ESMineSubscribedView.subscribedRequest：内部请求/渲染。
static void HookInnerSubReq(id self, SEL _cmd) {
#if CT_PROBE_SUBSCRIBED
    NSUInteger cnt = [self isKindOfClass:[UIView class]] ? ((UIView *)self).subviews.count : 0;
    id isLoad = CTTryGet(self, @"isLoad");
    CTLog("[已订] 内层 subscribedRequest 调用 子视图=%lu isLoad=%@",
          (unsigned long)cnt, isLoad ?: @"(nil)");
#endif
    if (gOrigInnerSubReq) ((void (*)(id, SEL))gOrigInnerSubReq)(self, _cmd);
}

// 内层 loadSubscribedView：渲染已订业务卡片。
static void HookInnerLoad(id self, SEL _cmd) {
#if CT_PROBE_SUBSCRIBED
    CTLog("[已订] 内层 loadSubscribedView 调用");
#endif
    if (gOrigInnerLoad) ((void (*)(id, SEL))gOrigInnerLoad)(self, _cmd);
}

// 内层 setModel:：回填已订业务模型。
static void HookInnerSetModel(id self, SEL _cmd, id model) {
#if CT_PROBE_SUBSCRIBED
    id arr = CTTryGet(self, @"viewArray");
    NSUInteger arrCnt = [arr isKindOfClass:[NSArray class]] ? ((NSArray *)arr).count : 0;
    CTLog("[已订] 内层 setModel: 回填 model=%@ viewArray=%lu", model ?: @"(nil)",
          (unsigned long)arrCnt);
#endif
    if (gOrigInnerSetModel) ((void (*)(id, SEL, id))gOrigInnerSetModel)(self, _cmd, model);
}

// 已订业务卡片 ESMineSubscribedCell.setDataModel:：回填后读业务名/标签，确认卡片非空。
static void HookCellSetModel(id self, SEL _cmd, id model) {
#if CT_PROBE_SUBSCRIBED
    if (gOrigCellSetModel) ((void (*)(id, SEL, id))gOrigCellSetModel)(self, _cmd, model);
    if (gCellProbeCount < 12) {
        gCellProbeCount++;
        NSString *top = CTTryGet(self, @"topLabel.text");
        NSString *tab = CTTryGet(self, @"tabName");
        NSString *mname = CTTryGet(model, @"name");
        CTLog("[已订] cell#%d topLabel=\"%@\" tabName=\"%@\" model.name=\"%@\"",
              gCellProbeCount, top ?: @"(nil)", tab ?: @"(nil)", mname ?: @"(nil)");
    }
#else
    if (gOrigCellSetModel) ((void (*)(id, SEL, id))gOrigCellSetModel)(self, _cmd, model);
#endif
}

// 心跳里反复检测，类存在且未安装时一次性 swizzle（方法实现原样保留并回传）。
static void CTInstallSubscribedProbe(void) {
#if CT_PROBE_SUBSCRIBED
    if (gSubProbeHooked) return;
    @try {
        Class outer = objc_getClass(kOuterSubContainerClassName);
        Class inner = objc_getClass(kInnerSubscribedViewClassName);
        BOOL ok = NO;

#if CT_HOOK_OUTER_SUB
        if (outer) {
            Method m1 = class_getInstanceMethod(outer, sel_registerName("tabSelectClick:"));
            if (m1) {
                gOrigSubTabClick = method_getImplementation(m1);
                method_setImplementation(m1, (IMP)HookSubTabClick);
                ok = YES;
                CTLog("[已订] 已 hook 外层 tabSelectClick:");
            }
            Method m2 = class_getInstanceMethod(outer, sel_registerName("subscribedRequest"));
            if (m2) {
                gOrigOuterSubReq = method_getImplementation(m2);
                method_setImplementation(m2, (IMP)HookOuterSubReq);
                ok = YES;
            }
#if CT_DEFAULT_SUBSCRIBED
            Method m7 = class_getInstanceMethod(outer, sel_registerName("loadContentView"));
            if (m7) {
                gOrigLoadContentView = method_getImplementation(m7);
                method_setImplementation(m7, (IMP)HookLoadContentView);
                CTLog("[已订] 已 hook 外层 loadContentView（默认已订）");
            }
            Method m8 = class_getInstanceMethod(outer, sel_registerName("returnInitialState"));
            if (m8) {
                gOrigReturnInitState = method_getImplementation(m8);
                method_setImplementation(m8, (IMP)HookReturnInitialState);
                CTLog("[已订] 已 hook 外层 returnInitialState");
            }
            // 本类未重写 didMoveToWindow：直接注入实现（UIView 原实现为空，无需调 super）。
            class_addMethod(outer, sel_registerName("didMoveToWindow"),
                            (IMP)HookOuterDidMoveToWindow, "v@:");
            // layoutSubviews：仅当本类自身重写才替换并保留 orig；若是继承自父类(UIView)的
            // 方法，class_getInstanceMethod 会沿继承链返回父类 Method，setImp 会误改父类
            // 方法表（导致全 App 所有视图布局都进本回调，滚动 2 万+次）。此情形改为注入本类。
            SEL selLayout = sel_registerName("layoutSubviews");
            Method m9 = class_getInstanceMethod(outer, selLayout);
            if (m9 && CTMethodDefinedOnClass(outer, selLayout)) {
                gOrigOuterLayout = method_getImplementation(m9);
                method_setImplementation(m9, (IMP)HookOuterLayoutSubviews);
                CTLog("[已订] 已 hook 外层 layoutSubviews");
            } else {
                class_addMethod(outer, selLayout,
                                (IMP)HookOuterLayoutSubviews, "v@:");
                CTLog("[已订] 外层未重写 layoutSubviews，注入本类（未误改父类）");
            }
            // App 主动搭建/重排楼层的方法，orig 后紧跟校正，定位按钮摆帧的最早同步点。
            struct { const char *sel; IMP *orig; IMP imp; const char *src; } relayout[] = {
                { "loadTabView",          &gOrigLoadTabView,          (IMP)HookLoadTabView,        "loadTabView" },
                { "reloadFloorLayout",    &gOrigReloadFloorLayout,    (IMP)HookReloadFloorLayout,  "reloadFloorLayout" },
                { "loadIPhoneFloor",      &gOrigLoadIPhoneFloor,      (IMP)HookLoadIPhoneFloor,    "loadIPhoneFloor" },
            };
            for (size_t i = 0; i < sizeof(relayout)/sizeof(relayout[0]); i++) {
                SEL selRel = sel_registerName(relayout[i].sel);
                Method m = class_getInstanceMethod(outer, selRel);
                // 归属判断：方法必须由 outer 本类定义；继承自父类的跳过，避免 setImp 误改父类方法表。
                if (m && CTMethodDefinedOnClass(outer, selRel)) {
                    *relayout[i].orig = method_getImplementation(m);
                    method_setImplementation(m, relayout[i].imp);
                    CTLog("[已订] 已 hook 外层 %s", relayout[i].src);
                }
            }
#endif
        }
#endif
        if (inner) {
            Method m3 = class_getInstanceMethod(inner, sel_registerName("subscribedRequest"));
            if (m3) {
                gOrigInnerSubReq = method_getImplementation(m3);
                method_setImplementation(m3, (IMP)HookInnerSubReq);
                ok = YES;
                CTLog("[已订] 已 hook 内层 subscribedRequest");
            }
            Method m4 = class_getInstanceMethod(inner, sel_registerName("loadSubscribedView"));
            if (m4) {
                gOrigInnerLoad = method_getImplementation(m4);
                method_setImplementation(m4, (IMP)HookInnerLoad);
            }
            Method m5 = class_getInstanceMethod(inner, sel_registerName("setModel:"));
            if (m5) {
                gOrigInnerSetModel = method_getImplementation(m5);
                method_setImplementation(m5, (IMP)HookInnerSetModel);
            }
        }
        Class cellCls = objc_getClass(kSubscribedCellClassName);
        if (cellCls) {
            Method m6 = class_getInstanceMethod(cellCls, sel_registerName("setDataModel:"));
            if (m6) {
                gOrigCellSetModel = method_getImplementation(m6);
                method_setImplementation(m6, (IMP)HookCellSetModel);
                ok = YES;
                CTLog("[已订] 已 hook 卡片 setDataModel:");
            }
        }
        gSubProbeHooked = ok;
    } @catch (NSException *e) {
        CTLog("[已订] 探针安装异常: %@", e);
    }
#endif
}

#pragma mark - 开屏等待期背景探针（只读）

// 采集登录页 / 窗口背景色与可用启动图资源名，供下一步消除白底留白（不改任何行为）。
static void CTProbeSplashBg(UIViewController *vc) {
#if !CT_PROBE_SPLASH_BG
    return;
#else
    if (!vc) return;
    // 先无条件递归子 VC / presented：rootVC 常是导航控制器，登录页在子级，
    // 若在登录判定处提前 return，就永远到不了子级登录页（v8.8 探针空采的根因）。
    NSArray *kids0 = CTTryGet(vc, @"childViewControllers");
    if ([kids0 isKindOfClass:[NSArray class]]) {
        for (UIViewController *k in kids0) CTProbeSplashBg(k);
    }
    id presented0 = CTTryGet(vc, @"presentedViewController");
    if (presented0) CTProbeSplashBg(presented0);

    @try {
        NSString *cn = [NSString stringWithUTF8String:object_getClassName(vc)];
        NSString *loadCls = [NSString stringWithUTF8String:kLoadingVCClassName];
        BOOL isLogin = cn && ([cn hasPrefix:loadCls] ||
                              [cn containsString:@"Login"] || [cn containsString:@"Loading"]);
        if (!isLogin) return;
        if (objc_getAssociatedObject(vc, &kCTBgProbedKey)) return;
        objc_setAssociatedObject(vc, &kCTBgProbedKey, @(YES),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        UIView *v = vc.view;
        if (v) {
            UIColor *bg = v.backgroundColor;
            if (bg) {
                CGFloat r = 0, g = 0, b = 0, a = 0;
                @try { [bg getRed:&r green:&g blue:&b alpha:&a];
                    CTLog("[背景] view backgroundColor rgba=%.3f,%.3f,%.3f,%.3f", r, g, b, a);
                } @catch (__unused NSException *e) {
                    CTLog("[背景] view backgroundColor 为灰度/特殊色: %@", bg);
                }
            } else {
                CTLog("[背景] view backgroundColor = nil");
            }
            // 背景相关属性视图
            const char *bgKeys[] = { "imgV", "backGroundWindow", "imageViewArc", "ivLaunch" };
            for (int i = 0; i < (int)(sizeof(bgKeys)/sizeof(bgKeys[0])); i++) {
                id x = CTTryGet(vc, [NSString stringWithUTF8String:bgKeys[i]]);
                CTLog("[背景] %s = %@", bgKeys[i], x ?: @"(nil)");
            }
        }
        for (UIWindow *w in CTAllWindows()) {
            UIColor *wbg = w.backgroundColor;
            if (wbg) {
                CGFloat r = 0, g = 0, b = 0, a = 0;
                @try { [wbg getRed:&r green:&g blue:&b alpha:&a];
                    CTLog("[背景] window backgroundColor rgba=%.3f,%.3f,%.3f,%.3f", r, g, b, a);
                } @catch (__unused NSException *e) {
                    CTLog("[背景] window backgroundColor 特殊色: %@", wbg);
                }
            } else {
                CTLog("[背景] window backgroundColor = nil");
            }
        }
        // bundle 内启动/背景相关图片资源名（只读列举，匹配关键词）
        @try {
            NSBundle *bundle = [NSBundle mainBundle];
            NSArray *pngs = [bundle pathsForResourcesOfType:@"png" inDirectory:nil];
            NSArray *jpgs = [bundle pathsForResourcesOfType:@"jpg" inDirectory:nil];
            NSMutableArray *names = [NSMutableArray array];
            NSArray *all = [pngs arrayByAddingObjectsFromArray:jpgs];
            for (NSString *p in all) {
                NSString *n = p.lastPathComponent.lowercaseString;
                if ([n containsString:@"launch"] || [n containsString:@"start"] ||
                    [n containsString:@"splash"] || [n containsString:@"default"] ||
                    [n containsString:@"background"] || [n containsString:@"guide"]) {
                    [names addObject:p.lastPathComponent];
                }
            }
            CTLog("[背景] 启动/背景图资源(%lu): %@", (unsigned long)names.count,
                  names.count ? names : @"(无匹配)");
        } @catch (__unused NSException *e) {}
    } @catch (NSException *e) {
        CTLog("[背景] 探针异常: %@", e);
    }
#endif
}

#pragma mark - 诊断：输出 VC 树 / 全屏视图类名

#if CT_DIAGNOSTIC
static int gDiagCount = 0;
#endif

// 只读探针：dump 首页/我的页竖排楼层链（类名/几何/hidden/alpha + 隐藏节点的父级垂直约束），
// 定位隐藏楼层占高留白、下一楼 Top 锚点，供后续断链重挂。不改任何视图。
#if CT_PROBE_FLOOR_CHAIN
static BOOL gFloorProbedHome = NO;
static BOOL gFloorProbedMine = NO;

static void CTProbeFloorNode(UIView *v, int depth, const char *page) {
    if (!v || depth > 5) return;
    @try {
        CGRect f = v.frame;
        const char *cn = object_getClassName(v);
        NSMutableString *pad = [NSMutableString string];
        for (int i = 0; i < depth; i++) [pad appendString:@"  "];
        CTLog("%s[链-%s] %s @%.0f,%.0f %.0fx%.0f h=%d a=%.2f",
              [pad UTF8String], page, cn ? cn : "?",
              f.origin.x, f.origin.y, f.size.width, f.size.height,
              (int)v.hidden, v.alpha);
        // 直接楼层(depth<=3)无论可见/隐藏都 dump 垂直约束；隐藏节点递归层也 dump，定位占高。
        if (depth <= 3 || v.hidden || v.alpha < 0.05) {
            UIView *sup = v.superview;
            if (sup) {
                for (NSLayoutConstraint *c in sup.constraints) {
                    if (c.firstItem != v && c.secondItem != v) continue;
                    NSLayoutAttribute a = (c.firstItem == v) ? c.firstAttribute : c.secondAttribute;
                    if (a == NSLayoutAttributeTop || a == NSLayoutAttributeBottom ||
                        a == NSLayoutAttributeHeight || a == NSLayoutAttributeCenterY) {
                        const char *f2 = c.firstItem ? object_getClassName(c.firstItem) : "nil";
                        const char *s2 = c.secondItem ? object_getClassName(c.secondItem) : "-";
                        CTLog("%s  约束 %s.%s -> %s.%s const=%.1f active=%d",
                              [pad UTF8String], f2, CTAttrName(c.firstAttribute),
                              s2, CTAttrName(c.secondAttribute), c.constant, (int)c.isActive);
                    }
                }
            }
        }
        for (UIView *sub in v.subviews) CTProbeFloorNode(sub, depth + 1, page);
    } @catch (__unused NSException *e) {}
}

static void CTProbeFloorScan(UIViewController *vc, BOOL *done, const char *tag) {
    if (!vc || *done) return;
    @try {
        const char *cn = object_getClassName(vc);
        if (cn && strstr(cn, tag)) {
            *done = YES;
            CTLog("===== 竖排链探针 [%s] VC=%s =====", tag, cn);
            CTProbeFloorNode(vc.view, 0, tag);
            return;
        }
        NSArray *kids = CTTryGet(vc, @"childViewControllers");
        if ([kids isKindOfClass:[NSArray class]])
            for (UIViewController *k in kids) CTProbeFloorScan(k, done, tag);
        id pre = CTTryGet(vc, @"presentedViewController");
        if (pre) CTProbeFloorScan(pre, done, tag);
        // NavigationVC / TabBarVC 页面 VC 可能挂在 top/visible/selected 而非 child 链。
        id top = CTTryGet(vc, @"topViewController");
        if (top) CTProbeFloorScan(top, done, tag);
        id vis = CTTryGet(vc, @"visibleViewController");
        if (vis) CTProbeFloorScan(vis, done, tag);
        id sel = CTTryGet(vc, @"selectedViewController");
        if (sel) CTProbeFloorScan(sel, done, tag);
    } @catch (__unused NSException *e) {}
}
#endif

#if CT_PROBE_FEED
static BOOL gFeedProbed = NO;

static id CTProbeGetObj(id v, SEL sel) {
    if (![v respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(v, sel);
}

static NSInteger CTProbeGetInt(id v, SEL sel) {
    if (![v respondsToSelector:sel]) return 0;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(v, sel);
}

static BOOL CTProbeIsTarget(NSString *cn) {
    if (!cn) return NO;
    const char *pref[] = {
        "ESDigitalHumanFloorView", "ESHuanHomeTopActivityAreaView",
        "ESAIAssistantView", "ESAIButlerView", "ESFeed",
        "ESLivePlayer", "ESLiveAnchor", "attentionPlayer",
        "ESMineUsageRecord",
    };
    for (int i = 0; i < (int)(sizeof(pref)/sizeof(pref[0])); i++) {
        if ([cn hasPrefix:[NSString stringWithUTF8String:pref[i]]]) return YES;
    }
    return NO;
}

static void CTProbeFeedTree(UIView *v) {
    if (!v) return;
    @try {
        NSString *cn = CTClassName(v);
        if (CTProbeIsTarget(cn)) {
            NSMutableArray *chain = [NSMutableArray array];
            UIView *p = v;
            while (p) { [chain addObject:CTClassName(p) ?: @"?"]; p = p.superview; }
            CGRect f = v.frame;
            CTLog("[探针-目标] %@ %.0fx%.0f@%.0f,%.0f h=%d a=%.2f 链=%@",
                  cn, f.size.width, f.size.height, f.origin.x, f.origin.y,
                  (int)v.hidden, v.alpha, [chain componentsJoinedByString:@" < "]);
        }
        if ([v isKindOfClass:[UIScrollView class]]) {
            UIScrollView *sv = (UIScrollView *)v;
            NSString *kind = [v isKindOfClass:[UITableView class]] ? @"table"
                : ([v isKindOfClass:[UICollectionView class]] ? @"collection" : @"scroll");
            id pip = CTProbeGetObj(v, @selector(zf_playingIndexPath));
            NSInteger tag = CTProbeGetInt(v, @selector(zf_containerViewTag));
            // containerType 是 Tq(枚举长整型)、shouldAutoPlay 是 TB(BOOL)，必须按整型读，
            // 按 id 读会把 YES=1 当对象指针，%@ 打印时 respondsToSelector(0x1) 段错误。
            NSInteger ctype = CTProbeGetInt(v, @selector(zf_containerType));
            NSInteger autoPlay = CTProbeGetInt(v, @selector(zf_shouldAutoPlay));
            NSArray *cells = nil;
            if ([v isKindOfClass:[UITableView class]]) {
                cells = ((UITableView *)v).visibleCells;
            } else if ([v isKindOfClass:[UICollectionView class]]) {
                cells = ((UICollectionView *)v).visibleCells;
            }
            NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSet];
            for (id c in cells) {
                NSString *n = CTClassName((UIView *)c);
                if (n) [names addObject:n];
            }
            // pip 只记是否挂载，不描述 NSIndexPath 内容，避免潜在野对象被格式化触发段错误。
            CTLog("[探针-列表] %@ (%@) off=%.0f,%.0f size=%.0f,%.0f zf pip=%@ tag=%ld type=%ld auto=%ld cells=[%@]",
                  cn, kind, sv.contentOffset.x, sv.contentOffset.y,
                  sv.contentSize.width, sv.contentSize.height,
                  pip ? @"Y" : @"-", (long)tag, (long)ctype, (long)autoPlay,
                  [names.array componentsJoinedByString:@","]);
        }
        for (UIView *sub in v.subviews) CTProbeFeedTree(sub);
    } @catch (__unused NSException *e) {}
}

static void CTProbeFeed(void) {
    CTLog("[探针-feed] 开始采集");
    NSArray *windows = CTAllWindows();
    for (UIWindow *w in windows) {
        if (w.rootViewController.view) CTProbeFeedTree(w.rootViewController.view);
    }
    CTLog("[探针-feed] 采集结束");
}
#endif

static void CTDiagnosticVC(UIViewController *vc, int depth) {
    if (!vc) return;
    @try {
        NSString *cn = [NSString stringWithUTF8String:object_getClassName(vc)];
        UIView *v = vc.view;
        BOOL full = NO;
        if (v) {
            CGRect b = [UIScreen mainScreen].bounds;
            CGRect f = v.frame;
            full = f.size.width >= b.size.width * 0.9 &&
                   f.size.height >= b.size.height * 0.9;
        }
        CTLog("  VC[%d] %s%s", depth, [cn UTF8String], full ? " [全屏]" : "");
        if (full && v) {
            UIColor *bg = v.backgroundColor;
            if (bg) {
                CGFloat r = 0, g = 0, b = 0, a = 0;
                @try { [bg getRed:&r green:&g blue:&b alpha:&a];
                    CTLog("  VC[%d] %s 背景色 rgba=%.3f,%.3f,%.3f,%.3f", depth, [cn UTF8String], r, g, b, a);
                } @catch (__unused NSException *e) {
                    CTLog("  VC[%d] %s 背景色特殊: %@", depth, [cn UTF8String], bg);
                }
            } else {
                CTLog("  VC[%d] %s 背景色=nil", depth, [cn UTF8String]);
            }
        }
        NSArray *kids = CTTryGet(vc, @"childViewControllers");
        if ([kids isKindOfClass:[NSArray class]]) {
            for (UIViewController *k in kids) CTDiagnosticVC(k, depth + 1);
        }
        id presented = CTTryGet(vc, @"presentedViewController");
        if (presented) CTDiagnosticVC(presented, depth + 1);
    } @catch (__unused NSException *e) {}
}

static void CTDiagnosticView(UIView *v, int depth) {
    if (!v || depth > 13) return;
    @try {
        NSString *cn = CTClassName(v);
        NSString *txt = CTSelfText(v);
        CGRect f = v.frame;
        CGRect absR = [v convertRect:v.bounds toView:nil];
        NSUInteger n = v.subviews.count;
        NSString *t = txt.length ? [NSString stringWithFormat:@" 文本=\"%@\"", txt] : @"";
        NSString *bg = @"";
        if (v.backgroundColor) {
            CGFloat r = 0, g = 0, b = 0, a = 0;
            @try { [v.backgroundColor getRed:&r green:&g blue:&b alpha:&a];
                bg = [NSString stringWithFormat:@" bg=%.2f,%.2f,%.2f,%.2f", r, g, b, a];
            } @catch (__unused NSException *e) {}
        }
        CTLog("  V[%d] %s %.0fx%.0f@%.0f,%.0f 屏@%.0f,%.0f sub=%lu h=%d a=%.2f%@%@", depth,
              [cn UTF8String], f.size.width, f.size.height, f.origin.x, f.origin.y,
              absR.origin.x, absR.origin.y,
              (unsigned long)n, v.hidden, v.alpha, t, bg);
        for (UIView *sub in v.subviews) CTDiagnosticView(sub, depth + 1);
    } @catch (__unused NSException *e) {}
}

// 定向 dump 首页头部容器（NormalView / 滚动容器）的约束明细与 contentInset，
// 用于定位隐藏横幅后下方楼层为何没上移、锚点挂在谁身上。
static void CTDumpHomeConstraints(UIView *root) {
    if (!root) return;
    @try {
        NSString *cn = CTClassName(root);
        BOOL isHome = [cn hasPrefix:@"ESHuanHomeNormalView"] ||
                       [cn hasPrefix:@"ESNewHuanHomeContainScrollView"] ||
                       [cn hasPrefix:@"NSKVONotifying_ESNewHuanHomeContainScrollView"];
        if (isHome) {
            if ([root isKindOfClass:[UIScrollView class]]) {
                UIEdgeInsets ins = ((UIScrollView *)root).contentInset;
                CTLog("  [首页约束] %s contentInset=%.0f,%.0f,%.0f,%.0f contentSize=%.0f,%.0f",
                      [cn UTF8String], ins.top, ins.left, ins.bottom, ins.right,
                      ((UIScrollView *)root).contentSize.width,
                      ((UIScrollView *)root).contentSize.height);
            }
            CTLog("  [首页约束] %s 约束数=%lu", [cn UTF8String], (unsigned long)root.constraints.count);
            for (NSLayoutConstraint *c in root.constraints) {
                const char *f = c.firstItem ? object_getClassName(c.firstItem) : "nil";
                const char *s = c.secondItem ? object_getClassName(c.secondItem) : "-";
                CTLog("    %s.%s -> %s.%s const=%.1f pri=%.0f active=%d",
                      f, CTAttrName(c.firstAttribute), s, CTAttrName(c.secondAttribute),
                      c.constant, c.priority, (int)c.isActive);
            }
        }
        for (UIView *sub in root.subviews) CTDumpHomeConstraints(sub);
    } @catch (__unused NSException *e) {}
}

static void CTDiagnostic(void) {
#if CT_DIAGNOSTIC
    gDiagCount++;
    if (gDiagCount % 4 != 1) return;   // 约 2 秒一次，避免刷屏
    NSArray *windows = CTAllWindows();
    for (UIWindow *w in windows) {
        CTLog("== 窗口 VC 树 ==");
        if (w.rootViewController) CTDiagnosticVC(w.rootViewController, 0);
        CTLog("== 窗口视图树 ==");
        if (w.rootViewController.view) {
            CTDiagnosticView(w.rootViewController.view, 0);
            CTDumpHomeConstraints(w.rootViewController.view);
        }
    }
#endif
}

#pragma mark - 心跳

static void CTTick(id self, SEL _cmd, id timer) {
    @try {
        // 目标进程判断延后到心跳（constructor 阶段 mainBundle 可能尚未就绪）。
        if (!gTargetChecked) {
            gIsTarget = CTIsTargetApp();
            gTargetChecked = YES;
            CTLog("目标进程判定：%s", gIsTarget ? "是" : "否（跳过清理）");
        }
        if (!gIsTarget) return;
        // 首页阶段 clean 每 30s 兜底一次；登录页阶段每拍都跑。
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        NSTimeInterval gap = now - gLastHeavyRun;
        if (!gHomeReached) {
            gHeavyThisTick = YES;
        } else {
            gHeavyThisTick = (gap >= 30.0);
            if (gHeavyThisTick) gLastHeavyRun = now;
        }
        CTLog("[心跳兜底] heavy=%d home=%d 距上次=%.1fs", (int)gHeavyThisTick,
              (int)gHomeReached, gap);

#if CT_GROUP_PROBE
        CTHookLaunchVC();
        CTInstallSplashWebImageHookClass();
#endif
        CTInstallPrivacyFilter();
        CTInstallSubscribedProbe();
#if CT_GROUP_GLOBAL
        CTInstallSplashLockViewHook();
#endif
#if CT_FRAME_PROBE
        CTInstallFrameProbe();
#endif

        NSArray *windows = CTAllWindows();

        static mach_timebase_info_data_t tb = {0, 0};
        if (tb.denom == 0) mach_timebase_info(&tb);
        uint64_t tick0 = mach_absolute_time();
        uint64_t tInspect = 0, tDef = 0;
        // 首页稳定后，非兜底拍不再递归 VC/视图树：强删块由 addSubview 事件实时捕获，
        // 合规行由数据源 hook 删除，精选标签由 heavy 兜底扫；树遍历只在 heavy 兜底拍 / 登录阶段跑，
        // 避免回弹动画帧间隙被主线程遍历插入造成顿挫。
        BOOL doTree = gHeavyThisTick || !gHomeReached;
        for (UIWindow *w in windows) {
            if (!w.rootViewController) continue;
            uint64_t s0 = mach_absolute_time();
#if CT_PROBE_FLOOR_CHAIN
            // 只读探针 once 采集，不挂 doTree 节流：切到首页/我的页当拍即可 dump。
            if (!gFloorProbedHome) CTProbeFloorScan(w.rootViewController, &gFloorProbedHome, "ESHuanHomeVCtler");
            if (!gFloorProbedMine) CTProbeFloorScan(w.rootViewController, &gFloorProbedMine, "ESMineViewController");
#endif
            if (doTree) {
                CTInspectVC(w.rootViewController);
                CTInspectTabBarController(w.rootViewController);
                if (!gHomeReached) {
                    // 登录页探针/广告回调：进入主界面后不再递归控制器树，避免首页滚动空转。
                    CTCleanSplashAd(w.rootViewController);
                    CTSplashProbe(w.rootViewController);
                    CTSplashPoll(w.rootViewController);
                    CTSplashReady(w.rootViewController);
                    CTSplashEarlyGo(w.rootViewController);
                    CTProbeSplashBg(w.rootViewController);
                }
            }
            uint64_t s1 = mach_absolute_time();
            tInspect += s1 - s0;
            uint64_t d0 = mach_absolute_time();
            // 已订容器校正：直接用实例 hook retain 的 gSubOuterContainer，不再全树找容器；
            // 作为实例 hook 漏接时的最后兜底（约束布局下原生重排会把按钮摆回原位）。
            // 仅在我的页跑：首页阶段容器是上一页遗留，跳过可省心跳段属性读取/偶发重排。
            if (gSubOuterContainer && CTViewInMinePage(gSubOuterContainer)) {
                CTEnsureSubscribed(gSubOuterContainer, "heartbeat");
            }
            uint64_t d1 = mach_absolute_time();
            tDef += d1 - d0;
        }

        // 首页稳定后一次性还原 setHidden:/setAlpha: 原始实现，去掉这两条基类消息转发层。
        if (!gHiddenAlphaRestored && gHomeReached && gTabHiddenDone) {
            CTUninstallHiddenAlphaHook();
            gHiddenAlphaRestored = YES;
            CTLog("[hook] 首页稳定，还原 setHidden:/setAlpha: 原始实现");
        }

        // 首页稳定后异步单次采集 feed 列表/播放器挂载归属（只读，不改视图）。
#if CT_PROBE_FEED
        if (!gFeedProbed && gHomeReached && gTabHiddenDone) {
            gFeedProbed = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ CTProbeFeed(); });
        }
#endif

        CTCleanSplash();
        CTDiagnostic();

        // 耗时探针：分段统计视图清理(inspect)与已订扫描(def)，超阈值落日志，定位重遍历。
        uint64_t tick1 = mach_absolute_time();
        double tickMs = (double)(tick1 - tick0) * tb.numer / tb.denom / 1e6;
        double insMs = (double)tInspect * tb.numer / tb.denom / 1e6;
        double defMs = (double)tDef * tb.numer / tb.denom / 1e6;
        double cleanMs = (double)gInsCleanNs * tb.numer / tb.denom / 1e6;
        double featMs = (double)gInsFeaturedNs * tb.numer / tb.denom / 1e6;
        gInsCleanNs = 0; gInsFeaturedNs = 0;
        int addD = gHookAddCnt; gHookAddCnt = 0;
        int hidD = gHookHiddenCnt; gHookHiddenCnt = 0;
        int alpD = gHookAlphaCnt; gHookAlphaCnt = 0;
        double addHookMs = (double)gHookAddNs * tb.numer / tb.denom / 1e6;
        double hidHookMs = (double)gHookHiddenNs * tb.numer / tb.denom / 1e6;
        double alpHookMs = (double)gHookAlphaNs * tb.numer / tb.denom / 1e6;
        gHookAddNs = gHookHiddenNs = gHookAlphaNs = 0;
        CTLog("[心跳耗时] heavy=%d 总%.1fms inspect=%.1f(clean=%.1f[%d节点] feat=%.1f) def=%.1f[%d节点] hook=add%d(%.1fms)/hidden%d(%.1fms)/alpha%d(%.1fms) home=%d",
              (int)gHeavyThisTick, tickMs, insMs, cleanMs, gCleanNodes, featMs, defMs, gDefNodes,
              addD, addHookMs, hidD, hidHookMs, alpD, alpHookMs, (int)gHomeReached);
        gCleanNodes = 0; gDefNodes = 0;
#if CT_FRAME_PROBE
        {
            double layCum = CTFrameMs(gFrameLayoutNs);
            double scrCum = CTFrameMs(gFrameScrollNs);
            CTLog("[帧探针] layout %d次 累计%.1fms 峰值%.2fms(%s) | scroll %d次 累计%.1fms 峰值%.2fms(%s)",
                  gFrameLayoutCnt, layCum, gFrameLayoutPeakMs,
                  gFrameLayoutPeakCls[0] ? gFrameLayoutPeakCls : "-",
                  gFrameScrollCnt, scrCum, gFrameScrollPeakMs,
                  gFrameScrollPeakCls[0] ? gFrameScrollPeakCls : "-");
            gFrameLayoutCnt = 0; gFrameLayoutNs = 0;
            gFrameScrollCnt = 0; gFrameScrollNs = 0;
        }
#endif
#if CT_PROBE_OUTER_ATTR
        CTLog("[外层探针] click=%d subReq=%d loadContent=%d returnInit=%d moveWin=%d layout=%d loadTab=%d reload=%d iphone=%d | first cls=%s vc=%s frame=%s",
              gCntOuterClick, gCntOuterSubReq, gCntOuterLoadContent, gCntOuterReturnInit,
              gCntOuterMoveWin, gCntOuterLayout, gCntOuterLoadTab, gCntOuterReload, gCntOuterIPhone,
              gOuterProbeClass[0] ? gOuterProbeClass : "-", gOuterProbeVC[0] ? gOuterProbeVC : "-",
              gOuterProbeFrame[0] ? gOuterProbeFrame : "-");
#endif
    } @catch (NSException *e) {
        CTLog("心跳异常: %@", e);
    }
}

#pragma mark - 目标进程校验

static BOOL CTIsTargetApp(void) {
    @try {
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
        if (!bid) return NO;
        NSString *lower = [bid lowercaseString];
        for (size_t i = 0; i < sizeof(CT_TARGET_BUNDLE_HINTS)/sizeof(CT_TARGET_BUNDLE_HINTS[0]); i++) {
            NSString *h = [NSString stringWithUTF8String:CT_TARGET_BUNDLE_HINTS[i]];
            if (h && [lower containsString:h]) return YES;
        }
    } @catch (__unused NSException *e) {}
    return NO;
}

#pragma mark - 入口

__attribute__((constructor)) static void CtCleanerInit(void) {
#if CT_DEBUG_LOG
    CTCleanerMarkFile("init");
#endif
    @try {
        CTLog("CtCleaner.dylib 已载入，初始化中… 版本=%s", CT_VERSION_TAG);
#if CT_EMPTY_SHELL
        // 空壳对照：不装任何 swizzle、不起心跳 timer，仅确认 dylib 被加载。
        CTLog("[空壳] 未安装任何 hook，不干预 App 行为");
        return;
#endif
        gStartTime = [NSDate timeIntervalSinceReferenceDate];

        // UIView 显隐/addSubview 锁定在 constructor 阶段就装好，不等首拍心跳，
        // 避免首批按钮在 hook 安装前已加入视图树。
#if CT_GROUP_GLOBAL
        CTInstallSplashLockViewHook();
#endif
#if CT_GROUP_TAB_VC || CT_GROUP_TAB_BTN
        CTInstallTabBarClassHook();
#endif

        // 运行期创建 ticker 类（不定义编译期 ObjC 类）
#if CT_GROUP_TIMER
        Class ticker = objc_allocateClassPair([NSObject class], "CtCleanerTicker", 0);
        if (!ticker) {
            ticker = objc_getClass("CtCleanerTicker");
        } else {
            class_addMethod(ticker, @selector(ctTick:), (IMP)CTTick, "v@:@");
            objc_registerClassPair(ticker);
        }
        if (!ticker) { CTLog("ticker 创建失败，放弃"); return; }

        id inst = [[ticker alloc] init];
        NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:CT_TICK_INTERVAL
                                                          target:inst
                                                        selector:@selector(ctTick:)
                                                        userInfo:nil
                                                         repeats:YES];
        objc_setAssociatedObject(inst, &kCTCleanedKey, timer,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CTLog("心跳已启动（%.1fs）", CT_TICK_INTERVAL);
#endif
    } @catch (NSException *e) {
        CTLog("初始化异常: %@", e);
    }
}
