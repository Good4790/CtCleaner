//
//  Config.h — CtCleaner 配置区（改这里即可，无需动核心逻辑）
//
//  目标 App：中国电信（iOS，bundle id 含 CtClient / ct.client）
//  注入方式：MobileSubstrate / ElleKit dylib，随 App 进程载入（arm64 + arm64e）
//
//  正式版功能（中文简述）：
//  1. 开屏：登录完成后提前进入首页，不再等广告倒计时；隐藏开屏广告的跳过 / 分享 /
//     活动入口附属按钮（广告大图本身保留）。
//  2. 首页：隐藏顶部活动横幅、AI 助理卡与数字人楼层；余额卡、信息流上移补位，消除留白。
//  3. 我的页：隐藏服务足迹行；默认选中「已订业务」；已订按钮左移补到原「精选」位置；
//     隐藏「精选」标签。
//  4. 设置页：从数据源剔除三条合规清单行，不建 cell、不留占位。
//  5. 底栏：隐藏「星播客」Tab，其余四个按钮保持原宽均分重排。
//
//  说明：
//  - 锚点关键词、视图类名、动作开关全部集中在本文件；功能闸与探针闸分列，
//    排查问题时可按开关单独摘除某一条。
//  - 探针 / 诊断 / 落盘日志在正式版一律关闭（见下方 CT_DEBUG_LOG / CT_PROBE_* 开关）。
//

#ifndef Config_h
#define Config_h

// 调试开关：1 = 把命中视图的类名 / 层级 / 文本打到 NSLog（标签 [CtCleaner]）。
#define CT_DEBUG_DUMP 0

// ---- 清理总开关 ----
// CT_EMPTY_SHELL：1 = 空壳对照包：constructor 只打版本日志，不装任何 swizzle、不起心跳 timer。
//   用于排除 dylib 注入/全局 hook/心跳本身；1 时其余分组开关均失效。
#define CT_EMPTY_SHELL 0
// 二分分组（CT_EMPTY_SHELL=0 时生效）：定位崩溃由哪一组 hook/timer 引发。
// CT_GROUP_TIMER：心跳 NSTimer + CTTick 整树遍历。
#define CT_GROUP_TIMER 1
// CT_GROUP_GLOBAL：UIView 全局 addSubview:/setHidden:/setAlpha: swizzle（楼层/开屏/底栏实时上树捕获，功能必需，非纯探针）。
#define CT_GROUP_GLOBAL 1
// CT_GROUP_TAB_VC：底栏控制器 CustomTabBarVCtler 的 appear/init/layout swizzle。
#define CT_GROUP_TAB_VC 0
// CT_GROUP_TAB_BTN：ESTabbarButton 按钮级 setTitle:/layoutSubviews swizzle。
#define CT_GROUP_TAB_BTN 0
// CT_VC_BODY_CLEANUP：1=VC Hook 体内跑 cleanup/dump；0=Hook 只调 orig、不碰视图（对照 swizzle 机制 vs 体内遍历）。
#define CT_VC_BODY_CLEANUP 1
// CT_GROUP_PROBE：已订/开屏/合规探针类 swizzle（含开屏 WebImage/定时器主安装 #28；LaunchVC 受 HOOK_LAUNCH_VC 内部早退保护）。
#define CT_GROUP_PROBE 1
// CT_APPLY_CLEANUP：1 = 命中后执行隐藏/移除；0 = 只记录日志，不改动任何视图。
//   本闸只控制「楼层/其他元素」写动作；底栏写动作由 CT_TAB_APPLY 独立控制，互不牵连。
#define CT_APPLY_CLEANUP 1
// CT_TAB_APPLY：1 = 底栏真正隐藏星播客、压 alpha、setFrame 均分重排 4 按钮；0 = 底栏也只读。
//   独立于 CT_APPLY_CLEANUP，便于在其他楼层仍只读时先单独验证底栏清理。
#define CT_TAB_APPLY 1
// CT_ENABLE_TEXT_RULES：1 = 启用按文本锚点爬祖先隐藏（最容易误伤大容器）。
#define CT_ENABLE_TEXT_RULES 0
// CT_ENABLE_TAB_REBUILD：1 = 改造 UITabBar items；0 = 只隐藏命中按钮视图。
#define CT_ENABLE_TAB_REBUILD 0
// CT_DIAGNOSTIC：1 = 周期性 dump 全量 VC/视图树（诊断用，正式版关闭减小开销）。
// 关闭后不再周期全树递归遍历 + 约束读取 + 同步写日志，避免首页顶部滚动卡顿。
#define CT_DIAGNOSTIC 0

// ---- 分步安全开关（避免一次性全量清理再次白屏）----
// CT_HOOK_LAUNCH_VC：1 = hook 开屏 VC 并移除控制器（高危，会打断导航/过渡链）。
//   白屏事故：ESUserActivityVCtler 是登录→TabBar 之间的过渡流程 VC，被 removeFromParent 后首页全白。
//   真实开屏广告 VC 尚未定位，本批先整体关闭，不再移除任何控制器。
#define CT_HOOK_LAUNCH_VC 0
// CT_ENABLE_PRIVACY_ROW：1 = 设置页合规清单行隐藏（标题读取待修，先关，避免误隐藏其他设置行）。
#define CT_ENABLE_PRIVACY_ROW 1
// CT_ENABLE_TAB_HIDE：1 = 隐藏底部「星播客」Tab 按钮（标题读取待修，先关）。
#define CT_ENABLE_TAB_HIDE 1
// CT_ENABLE_SPLASH_AD：1 = 隐藏登录页内开屏广告的附属控件（活动入口/跳过/分享），
//   广告大图 ivLaunch/detailImageView 保持显示；只隐藏属性视图，不移除控制器，不打断导航链。
//   0 = 不干预开屏广告，所有视图按 App 原始状态显示。
#define CT_ENABLE_SPLASH_AD 1
// CT_SPLASH_PROBE：1 = 登录页只读探针：记录跳过按钮 target/action、各跳转方法
//   是否存在、登录状态 ivar；不调用任何跳转、不改行为，用于定位安全提前跳转入口。
#define CT_SPLASH_PROBE 0
// 版本标记：载入时写进日志，便于真机一眼判断 dylib 是否为最新包。
// CT_ADJUST_HOME_TOP：1 = 隐藏顶部横幅 TopActivity 后，把余额卡 CoreDataView 的 Top
//   锚点从「横幅.Bottom」改挂「ScrollView.Top」并预留悬浮账号栏 TopView 的高度，
//   同时隐藏锚定横幅.Bottom 的同级白底背景板/分隔兄弟（避免随动上移遮盖余额区）。
//   与旧的压高塌陷方案区分：不压横幅 Height、不把余额卡错挂到账号栏 0 位。
#define CT_ADJUST_HOME_TOP 1
// CT_REMOVE_FLOOR：1 = 首页移除组（数字人楼层/横幅）removeFromSuperview 出树；
//   0 = 移除组也降级为隐藏留树（hidden+alpha+压高度），用于对照「出树是否触发
//   ZFPlayer 野 cell 崩溃」。=0 时 kRemoveFromSuperClasses 清单仍参与命中，只是走隐藏分支。
#define CT_REMOVE_FLOOR 0
// CT_HIDE_CLEAR_HEIGHT：1 = 隐藏留树同时压自身/父级 Height 约束 constant=0 + frame 高 0；
//   0 = 只做 hidden+alpha，不碰任何高度约束与 frame（对照 autolayout 求解是否为顿挫源；
//   关掉后隐藏楼层仍占原高度，会露出空隙，属对照预期）。
#define CT_HIDE_CLEAR_HEIGHT 0
// CT_HOOK_ADDSUBVIEW：1 = swizzle UIView addSubview: 基类方法做实时事件捕获；
//   0 = 不挂 addSubview 转发层（注意：home 后心跳全树兜底关闭，摘掉会导致首页楼层不再被隐藏）。
#define CT_HOOK_ADDSUBVIEW 1
// CT_FRAME_PROBE：1 = 帧级计时探针：swizzle UIView layoutSubviews 与 UIScrollView
//   setContentOffset:，按列表型视图累计调用次数/累计耗时/单次峰值与所属类名，心跳导出；
//   只读统计，不改任何视图。用于客观定位顿挫落在哪个列表、哪个回调、单次是否超帧。
#define CT_FRAME_PROBE 0
// CT_PROBE_FEED：1 = 首页稳定后异步单次只读探针：枚举所有 scrollView/table/collection，
//   记录 zf 播放器挂载属性、可见 cell 类名、目标视图祖先链；不改任何视图。
#define CT_PROBE_FEED 0
// CT_PROBE_FLOOR_CHAIN：只读探针，dump 首页/我的页竖排楼层链（几何/hidden/alpha + 隐藏节点
// 父级垂直约束），定位隐藏楼层占高留白与下一楼 Top 锚点。不改任何视图，正式版置 0。
#define CT_PROBE_FLOOR_CHAIN 0
// CT_DEBUG_LOG：1 = CTLog 走 NSLog + 同步 fopen/fclose 落盘；0 = 静默（对照包，排查心跳
//   高频同步日志 IO 是否为滚动顿挫源）。release 版应置 0。
#define CT_DEBUG_LOG 0
#define CT_VERSION_TAG "v10.0-home-top"

// 心跳间隔（秒）。页面会重新布局，需要周期性回扫；间隔过大新楼层隐藏会偏慢，
// 1.0s 平衡回扫时效与主线程遍历开销（0.5s 时首页顶部滚动偏卡）。
#define CT_TICK_INTERVAL 1.5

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
// 5.6) 登录页（CTLoginLoadingVCtler）内开屏广告附属控件（反查自 IPA ivar/property）：
//      广告大图 ivLaunch / detailImageView 保持显示，不在此列；
//      detailImageViewBtn  活动入口按钮（detailImageViewBtnAction）
//      skipButton          跳过/倒计时按钮（skip 方法）
//      skipBtnBackV        跳过按钮背景视图
//      shareButton         分享按钮（share 方法）
//      注意：imgV 是默认启动背景图（fetchDefaultImage），保留不动，不在此列。
// ---------------------------------------------------------------------------
static const char *kSplashAdViewKeys[] = {
    "detailImageViewBtn",
    "skipButton",
    "skipBtnBackV",
    "shareButton",
};
// 登录页 VC 类名前缀匹配（真机类名可能带模块后缀）。
static const char *kLoadingVCClassName = "CTLoginLoadingVCtler";

// 探针：候选跳转/跳过方法选择子（只读 respondsToSelector 判断，不调用）。
static const char *kSplashProbeSelectors[] = {
    "skip",
    "startSkipPagebtnEvent",
    "skipButtonTimerEvent",
    "autoJumptoHome:withLoadingWebImg:",
    "gotoHome",
    "showTabBarVCtler",
    "afterGoToHome",
    "autoLogin",
};
// CT_EARLY_GOTO_HOME：1 = 登录完成（isAutoLoginEnd=1 && isHasAutoLogin=1）且
//   delegate.tabBarController 已就绪时，复用 App 自己的 gotoHome 提前进首页，
//   不等广告倒计时走完（大图一闪而过）；0 = 不提前跳转，按原始倒计时展示完。
#define CT_EARLY_GOTO_HOME 1
// 探针：登录状态 ivar / property 名（只读 KVC 取值）。
static const char *kSplashProbeStateKeys[] = {
    "autoLogining",
    "isAutoLoginEnd",
    "isHasAutoLogin",
    "status",
    "isCountdown",
    "reciprocalCount",
    "isShowNewLaunchPic",
    "isGotoHome",
};

// ---------------------------------------------------------------------------
// 5.7) 设置页合规清单行——数据源层过滤（反查自脱壳二进制，CTPocket 13.5.0）：
//      数据流：ESSettingPageAdListModel.setSettingPageAdList:
//              -> ESSettingPageAdList.setSettingPageAdSecList:（行模型数组）
//              -> 渲染 ESMineInfoCenterCell。
//      行模型 ESSettingPageAdSECList 含 title/link/order/type 等属性。
//      在分组模型的 secList  setter 里剔除 title 命中 kPrivacyRowKeywords 的行，
//      使合规三行根本不进数据源、不创建 cell、不留占位（区别于视图层隐藏）。
// ---------------------------------------------------------------------------
#define CT_FILTER_PRIVACY_MODEL 1
static const char *kSecListModelClassName = "ESSettingPageAdList";
static const char *kRowModelClassName = "ESSettingPageAdSECList";

// 开屏等待期背景探针：采集登录页 / 窗口背景色与可用启动图资源名（只读，不改行为），
// 用于决定等待期铺启动图还是品牌底色，消除广告大图隐藏后的白底留白。
#define CT_PROBE_SPLASH_BG 0

// ---------------------------------------------------------------------------
// 5.8) 我的页「已订业务」tab 只读探针（CTPocket 13.5.0 反查）：
//      外层容器 ESSelectedAndSubscribedView：标签行(精选/已订业务) + 两个内容视图
//        selectedView（精选）/ subscribedView（已订业务），按钮 action=tabSelectClick:。
//      内层内容视图 ESMineSubscribedView：subscribedRequest / loadSubscribedView /
//        setModel: / isLoad / viewArray。
//      探针只记录点击链路与视图状态，再交回原实现，不改任何行为；
//      用于真机定位「点已订业务后内容不显示」断在哪一环（未触发 / 未切显隐 /
//      未请求 / 未回填 model）。
// ---------------------------------------------------------------------------
// 注意：本开关是「已订业务」整套 hook 的安装总闸（含默认已订、左移校正、tab 校正），
// 并非纯探针；关掉会导致已订业务功能整体失效，正式版须保持 1。内部附带的状态读取
// 仅用于探针日志，CT_DEBUG_LOG=0 后不输出。
#define CT_PROBE_SUBSCRIBED 1
// CT_DEFAULT_SUBSCRIBED：1 = 进入「我的」页时默认选中「已订业务」（而非默认精选）。
// 外层容器 loadContentView 完成后，模拟点击 subscribedBtn，复用 App 自身 tabSelectClick: 切换。
#define CT_DEFAULT_SUBSCRIBED 1
// CT_SIMULATE_CLICK：1 = 容器停在精选时 sendActions 模拟点击已订按钮切换；0 = 只平移校正、不点。
// 对照用：隔离模拟点击链路 vs 实例 isa-swizzle/平移。
#define CT_SIMULATE_CLICK 1
// CT_INSTANCE_HOOK：1 = 给按钮/行容器换实例 isa（挂 setFrame/setCenter/layoutSubviews 回调）；0 = 只平移、不换 isa。
#define CT_INSTANCE_HOOK 1
// CT_HOOK_OUTER_SUB：1 = hook 外层容器 ESSelectedAndSubscribedView 方法表；0 = 只留内层/cell。
#define CT_HOOK_OUTER_SUB 1
// CT_PROBE_OUTER_ATTR：1 = 外层各回调入口计数 + 首触发归属(类名/VC/frame)记录，心跳末尾汇总落盘。
#define CT_PROBE_OUTER_ATTR 0
static const char *kOuterSubContainerClassName = "ESSelectedAndSubscribedView";
static const char *kInnerSubscribedViewClassName = "ESMineSubscribedView";
static const char *kSubscribedCellClassName = "ESMineSubscribedCell";

// 「精选」按钮精确标题（等于匹配，不 contains，避免误伤「精选套餐」等）。
static const char *kFeaturedExactTitle = "精选";

// ---------------------------------------------------------------------------
// 5.5) 真机采集到的真实视图类名（CTPocket 13.5.0，已对照截图核对）。
//      类名按前缀包含匹配（真机类名可能带 .xx__CN.CHINATELECOMDATA 后缀）。
//      AI 助理整卡：ESDigitalHumanFloorView（楼层容器）/ ESAIAssistantView（主卡）/
//                    ESAIButlerView（附加层）
//      我的页足迹行：ESMineUsageRecordView（主容器）及其 TabCell / NoDataView 子部件
//      首页顶部活动横幅：ESHuanHomeTopActivityAreaView
// ---------------------------------------------------------------------------
// 移除出树清单（首页竖排楼层/横幅容器）：命中后先接链、清父级悬空约束，再
// removeFromSuperview，让原生 scrollView 不再遍历/布局该楼层；子树随容器一并出树。
// 风险：原生 dataSource/复用若仍持有引用可能崩，首版只放首页容器，我的页足迹不进此表。
static const char *kRemoveFromSuperClasses[] = {
    "ESDigitalHumanFloorView",
    "ESHuanHomeTopActivityAreaView",
};

// 兜底隐藏清单（视图留树，hidden+alpha+压高度）：楼层内部子卡片、我的页足迹行。
// 父容器已被移除出树时，这些子视图随容器一起出树，不会单独命中。
static const char *kForceRemoveClasses[] = {
    "ESAIAssistantView",
    "ESAIButlerView",
    "ESMineUsageRecordView",
    "ESMineUsageRecordViewTabCell",
    "ESMineUsageRecordViewServiceCell",
    "ESMineUsageRecordViewNoDataView",
};

// 待第二批确认的候选（横幅边界不清，暂不自动隐藏）：
//   "ESHuanHomeTopActivityAreaView"（顶部活动横幅，实际大图由同级 UIImageView 承载）

// 广告/活动楼层类：类名命中且子树文本含下列锚点之一才移除（避免误伤普通推荐位）。
// 本批先关闭：横幅大图归属边界未切清，SDCycleScrollView 可能是普通轮播，避免误伤。
static const char *kAdFloorClasses[] = {
    // "SDCycleScrollView",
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
    // 已移除：ESActivityVCtler / ESUserActivityVCtler —— 登录→TabBar 间的过渡/活动流程 VC，
    // 不是开屏广告；误移除会打断导航链导致首页全白（clean1 白屏根因）。
};

// ---------------------------------------------------------------------------
// 7) 清理动作开关：
//    1 = 命中后 removeFromSuperview（彻底移除，可能破坏楼层布局）
//    0 = 命中后仅隐藏 + alpha 0（保留父子视图树，避免首页白屏），默认 0
// ---------------------------------------------------------------------------
#define CT_REMOVE_VIEW_FROM_SUPER 0

// CT_RECHAIN_FLOOR：1 = 隐藏竖排楼层后做断链重挂：把下一楼 Top 锚点从隐藏楼层 Bottom
//   改挂上一楼层（按约束匹配，不按 frame 猜前后），消除竖排留白。仅对下列楼层容器生效，
//   内部子部件（AI 卡/Butler/TabCell/NoDataView）不参与重挂。
#define CT_RECHAIN_FLOOR 1

static const char *kRechainFloorClasses[] = {
    // 首页顶部横幅 TopActivityAreaView 暂不参与断链：其上方为悬浮账号栏 TopView，
    // 在 ScrollView 内兄弟重挂会把余额卡 CoreDataView 错挂到 scrollView.Top、与账号栏重叠错位；
    // 横幅锚 Bottom 的还有白底背景板/分隔条等装饰兄弟，通用重挂会一并误伤上移（盖余额），
    // 该楼层走 CTAdjustHomeTop 精修分支单独验证。
    // "ESHuanHomeTopActivityAreaView",
    // 首页 DigitalHumanFloorView：下一楼为信息流容器 UIView（裸类名），锚 DigitalHuman.Bottom
    // 的直接兄弟仅此容器，通用重挂安全；重挂到上一楼 CoreDataView.Bottom（#7 信息流上移）。
    "ESDigitalHumanFloorView",
    "ESMineUsageRecordView",
};

// 开屏广告识别关键词（仅用于兜底；主判定走 kLaunchVCClasses 类名）。
static const char *kAdMarkKeywords[] = {
    "跳过",
};

#endif /* Config_h */
