//
//  Config.h — CtCleaner 配置区（改这里即可，无需动核心逻辑）
//
//  目标 App：中国电信（iOS，bundle id 含 CtClient / ct.client）
//  注入方式：MobileSubstrate dylib，随 App 进程载入
//
//  说明：
//  - 本插件未脱壳，拿不到内部类名，因此采用「运行时按文本锚点递归扫描隐藏」，
//    锚点关键词全部集中在本文件，后续脱壳后可再补精确 hook。
//  - 每条规则 = 一组锚点关键词 + 向上爬几层到容器 + 命中后动作。
//

#ifndef Config_h
#define Config_h

// 调试开关：1 = 把命中视图的类名 / 层级 / 文本打到 NSLog（标签 [CtCleaner]）。
#define CT_DEBUG_DUMP 1

// ---- 清理总开关（诊断模式优先）----
// CT_APPLY_CLEANUP：1 = 命中后执行隐藏/移除；0 = 只记录日志，不改动任何视图。
//   白屏未定位前保持 0，先保证首页正常，日志带回真实类名后再开启。
#define CT_APPLY_CLEANUP 0
// CT_ENABLE_TEXT_RULES：1 = 启用按文本锚点爬祖先隐藏（最容易误伤大容器）。
#define CT_ENABLE_TEXT_RULES 0
// CT_ENABLE_TAB_REBUILD：1 = 改造 UITabBar items；0 = 只隐藏命中按钮视图。
#define CT_ENABLE_TAB_REBUILD 0
// CT_DIAGNOSTIC：1 = 周期性输出当前 VC 树 / 全屏视图类名，便于定位开屏与首页容器。
#define CT_DIAGNOSTIC 1

// 心跳间隔（秒）。页面会重新布局，需要周期性回扫。
#define CT_TICK_INTERVAL 0.5

// 开屏广告激进清理窗口（启动后多少秒内，对全屏广告做自动关闭）。
#define CT_SPLASH_WINDOW_SECONDS 10.0

// 目标 bundle id 匹配（小写后包含任一即视为目标进程）。
// 真实 id 可能是 CtClient / com.chinatelecom.CtClient 等，做宽松包含匹配。
static const char *CT_TARGET_BUNDLE_HINTS[] = {
    "ctclient",
    "ct.client",
    "chinatelecom",
};

// 规则动作枚举（内部用，这里仅作文档说明）
//  action 0 = 普通容器：移除并清高度约束
//  action 1 = cell：仅隐藏 + 高度置 0（避免 dataSource 复用错位）
//  action 2 = 仅隐藏（不动布局）

// ---------------------------------------------------------------------------
// 1) 首页顶部活动横幅：「权益随心领 月月享好礼 [去参与>]」
// ---------------------------------------------------------------------------
static const char *kBannerKeywords[] = {
    "权益随心领",
    "月月享好礼",
    "去参与",
};
#define kBannerClimb      2
#define kBannerAction     0

// ---------------------------------------------------------------------------
// 2) 首页专属 AI 客户助理卡片：标题「您好，我是您的专属AI客户助理」，
//    含「开发票 / 充值100元 / 视频权益 / AI快速搜」
// ---------------------------------------------------------------------------
static const char *kAssistantKeywords[] = {
    "专属AI客户助理",
    "AI快速搜",
    "AI 客户助理",
};
#define kAssistantClimb   3
#define kAssistantAction  0

// ---------------------------------------------------------------------------
// 3) 「我的」页服务足迹 / 浏览记录横向标签行：
//    「服务足迹」「观看记录&推荐」（同行子标签：AI做图/未登录/个人/政企/关爱版）
// ---------------------------------------------------------------------------
static const char *kFootprintKeywords[] = {
    "服务足迹",
    "观看记录&推荐",
    "观看记录",
};
#define kFootprintClimb   2
#define kFootprintAction  0

// ---------------------------------------------------------------------------
// 4) 「我的」页「精选」标签（位于 全部/套餐/增值/功能/优惠 上方）
//    风险：若 App 别处也出现「精选」，可把 CT_REMOVE_FEATURED_TAG 置 0 关闭。
// ---------------------------------------------------------------------------
#define CT_REMOVE_FEATURED_TAG 1
static const char *kFeaturedKeywords[] = {
    "精选",
};
#define kFeaturedClimb    1
#define kFeaturedAction   2

// ---------------------------------------------------------------------------
// 5) 设置页三条合规清单行：
//    用户信息收集清单 / 第三方信息共享清单 / 个人信息权限清单
// ---------------------------------------------------------------------------
static const char *kPrivacyRowKeywords[] = {
    "用户信息收集清单",
    "第三方信息共享清单",
    "个人信息权限清单",
};
#define kPrivacyRowClimb  1
#define kPrivacyRowAction 1

// ---------------------------------------------------------------------------
// 5.5) 脱壳反查得到的真实视图类名（CTPocket 13.5.0）。
//      命中下列类名的视图直接移除（类名唯一对应，无需文本辅助）。
//      AI 助理卡：ESHomeCardAiView / ESHomeCardAiContentView /
//                 ESHomeCardAiContentServiceView / ESAIAssistantView
//      我的页足迹行：ESMineUsageRecordView（含其 Tab/Watch/Service 子 Cell）
// ---------------------------------------------------------------------------
static const char *kForceRemoveClasses[] = {
    "ESHomeCardAiView",
    "ESHomeCardAiContentView",
    "ESHomeCardAiContentServiceView",
    "ESAIAssistantView",
    "ESMineUsageRecordView",
};

// 广告/活动楼层类：类名命中且子树文本含下列锚点之一才移除（避免误伤普通推荐位）。
static const char *kAdFloorClasses[] = {
    "ESHomeCardAdView",
    "ESBannerList",
};

// 设置主页 Cell 类：读取其 title（或子 label 文本），命中 kPrivacyRowKeywords 才隐藏。
static const char *kSettingCellClassName = "ESMineInfoCenterCell";

// ---------------------------------------------------------------------------
// 6) 底部 Tab「星播客」（标题精确匹配，单独处理，不走文本扫描）
// ---------------------------------------------------------------------------
static const char *kTabRemoveTitle = "星播客";
// 自定义 TabBar 容器类（反查自 IPA），供定位 Tab 项使用。
static const char *kTabBarClassName = "CustomTabBarVCtler";
// 自定义 Tab 按钮视图类（命中标题后隐藏该祖先）。
static const char *kTabButtonClasses[] = {
    "DCTabBarButton",
    "DCTabBarItem",
    "ESTabbarButton",
    "ESTabbarGifBtn",
    "DetailTabBtn",
    "TabBtn",
    "TabBtnView",
};

// ---------------------------------------------------------------------------
// 6.5) 冷启动开屏广告 VC（反查自 IPA：ESLaunchController）。
//      它是 UIViewController，含 launchImageView / skipButton / timerAction /
//      remove；hook 其 viewDidLoad，在原实现执行后把自己从窗口移除，
//      冷启动直接进首页，不再展示全屏活动图。
// ---------------------------------------------------------------------------
static const char *kLaunchVCClasses[] = {
    "ESLaunchController",
    "RNESAdvertisementController",
    "ESYxAdVCtler",
    "DCH5ScreenAdvertisingBrowser",
    "ESActivityVCtler",
    "ESUserActivityVCtler",
};

// 旧版加载页 VC（现成 dylib hook 目标）。主插件不再空实现其方法，
// 避免误伤登录/进首页流程；保留类名仅供日志核对。
static const char *kLoadingVCClassName = "CTLoginLoadingVCtler";

// ---------------------------------------------------------------------------
// 7) 清理动作开关：
//    1 = 命中后 removeFromSuperview（彻底移除，可能破坏楼层布局）
//    0 = 命中后仅隐藏 + alpha 0（保留父子视图树，避免首页白屏），默认 0
// ---------------------------------------------------------------------------
#define CT_REMOVE_VIEW_FROM_SUPER 0

// 开屏广告识别关键词（仅用于兜底；主判定走 kLaunchVCClasses 类名）。
static const char *kAdMarkKeywords[] = {
    "跳过",
};

#endif /* Config_h */
