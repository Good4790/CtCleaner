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
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>
#import <math.h>

#import "Config.h"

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

// 已处理过的视图标记，避免心跳重复打日志 / 重复操作
static char kCTCleanedKey;

static NSTimeInterval gStartTime = 0;
static BOOL gLoadingVCHooked = NO;
static BOOL gTargetChecked = NO;
static BOOL gIsTarget = NO;

static BOOL CTIsTargetApp(void);

#pragma mark - 日志

static void CTLog(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    char buf[640];
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    NSLog(@"[CtCleaner] %s", buf);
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
                if ([w isKindOfClass:[UIWindow class]]) [out addObject:w];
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

static BOOL CTClassNameInArray(UIView *v, const char **arr, int n) {
    NSString *cn = CTClassName(v);
    if (!cn) return NO;
    for (int i = 0; i < n; i++) {
        if ([cn isEqualToString:[NSString stringWithUTF8String:arr[i]]]) return YES;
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
        for (NSLayoutConstraint *c in v.constraints) {
            if (c.firstItem == v &&
                c.firstAttribute == NSLayoutAttributeHeight) {
                c.constant = 0;
            }
        }
        // 兜底：直接把 frame 高度压 0
        CGRect f = v.frame;
        if (f.size.height > 0) { f.size.height = 0; v.frame = f; }
    } @catch (__unused NSException *e) {}
}

// 命中后处理：诊断模式（CT_APPLY_CLEANUP=0）只记录，不改动任何视图。
static void CTHideOrRemove(UIView *v) {
    if (!v) return;
#if CT_APPLY_CLEANUP
  #if CT_REMOVE_VIEW_FROM_SUPER
    CTClearHeight(v);
    [v removeFromSuperview];
  #else
    v.hidden = YES;
    v.alpha = 0;
  #endif
#else
    CTLog("  [诊断-未处理] %s 子视图=%d", object_getClassName(v), (int)v.subviews.count);
#endif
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
        @try {
            if (objc_getAssociatedObject(sub, &kCTCleanedKey)) {
                CTClassBasedClean(sub);
                continue;
            }

            NSString *cls = CTClassName(sub);

            // 1) 类名唯一对应：直接移除整块
            if (CTClassNameInArray(sub, kForceRemoveClasses,
                    (int)(sizeof(kForceRemoveClasses)/sizeof(kForceRemoveClasses[0])))) {
                objc_setAssociatedObject(sub, &kCTCleanedKey, @(YES),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                CTHideOrRemove(sub);
                CTLog("类名隐藏：%s", [cls UTF8String]);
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
                    CTLog("广告楼层隐藏：%s 文本=\"%@\"", [cls UTF8String], tree);
                    continue;
                }
            }

            // 3) 设置主页 Cell：标题命中合规清单则隐藏
            if ([cls isEqualToString:[NSString stringWithUTF8String:kSettingCellClassName]]) {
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
                    CTLog("设置清单行命中：%s 标题=\"%@\"", [cls UTF8String], title);
                    CTClassBasedClean(sub);
                    continue;
                }
            }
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

static void CTInspectVC(UIViewController *vc) {
    if (!vc) return;
    @try {
        UIView *v = vc.view;
        if ([v isKindOfClass:[UIView class]]) {
            CTClassBasedClean(v);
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

// 从标题 label 向上爬到自定义 Tab 按钮视图
static UIView *CTTabButtonAncestor(UIView *hit) {
    UIView *cur = hit;
    int n = (int)(sizeof(kTabButtonClasses)/sizeof(kTabButtonClasses[0]));
    for (int i = 0; i < 3 && cur.superview; i++) {
        cur = cur.superview;
        if (CTClassNameInArray(cur, kTabButtonClasses, n)) return cur;
    }
    return cur;
}

// 自定义 TabBar（CustomTabBarVCtler）内，隐藏标题命中的 Tab 按钮
static void CTHideTabItemInView(UIView *root) {
    if (!root) return;
    for (UIView *sub in root.subviews) {
        @try {
            NSString *t = CTSelfText(sub);
            if (CTTabTitleMatch(t)) {
                UIView *btn = CTTabButtonAncestor(sub);
                if (btn) {
#if CT_APPLY_CLEANUP
                    btn.hidden = YES;
                    btn.alpha = 0;
#endif
                    CTLog("自定义 Tab 命中：%@（%s）", t, object_getClassName(btn));
                }
            }
        } @catch (__unused NSException *e) {}
        CTHideTabItemInView(sub);
    }
}

static void CTInspectTabBarController(UIViewController *vc) {
    if (!vc) return;

    // 自定义 TabBar 容器：按标题隐藏对应按钮
    if ([NSStringFromClass([vc class]) isEqualToString:
            [NSString stringWithUTF8String:kTabBarClassName]]) {
        @try { CTHideTabItemInView(vc.view); } @catch (__unused NSException *e) {}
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
            // 兜底：隐藏 tabBar 内标题命中的按钮视图
            for (UIView *bv in bar.subviews) {
                NSString *bt = CTSelfText(bv);
                if (CTTabTitleMatch(bt)) {
#if CT_APPLY_CLEANUP
                    bv.hidden = YES;
#endif
                    CTLog("Tab 命中：%@", bt);
                }
            }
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

static IMP gLaunchOrigViewDidLoad = NULL;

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
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - gStartTime > CT_SPLASH_WINDOW_SECONDS) return;
    NSArray *windows = CTAllWindows();
    for (UIWindow *w in windows) {
        @try {
            if (w.rootViewController) CTDismissLaunchVC(w.rootViewController);
        } @catch (__unused NSException *e) {}
    }
}

#pragma mark - 诊断：输出 VC 树 / 全屏视图类名

static int gDiagCount = 0;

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
        NSArray *kids = CTTryGet(vc, @"childViewControllers");
        if ([kids isKindOfClass:[NSArray class]]) {
            for (UIViewController *k in kids) CTDiagnosticVC(k, depth + 1);
        }
        id presented = CTTryGet(vc, @"presentedViewController");
        if (presented) CTDiagnosticVC(presented, depth + 1);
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

        CTHookLaunchVC();

        NSArray *windows = CTAllWindows();

        for (UIWindow *w in windows) {
            if (!w.rootViewController) continue;
            CTInspectVC(w.rootViewController);
            CTInspectTabBarController(w.rootViewController);
        }

        CTCleanSplash();
        CTDiagnostic();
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
    @try {
        // 先打一条日志，便于真机确认 dylib 是否被 substrate 注入加载。
        CTLog("CtCleaner.dylib 已载入，初始化中…");

        gStartTime = [NSDate timeIntervalSinceReferenceDate];

        // 运行期创建 ticker 类（不定义编译期 ObjC 类）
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
    } @catch (NSException *e) {
        CTLog("初始化异常: %@", e);
    }
}
