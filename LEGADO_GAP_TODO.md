# Legado 对照清单 / TODO

对照 Legado_Max 真机源码重新审计后的完整功能差距清单（2026-08-22 由 9 个并行调研 agent 生成）。按严重程度分四档，完成一项就把前面的 `[ ]` 改成 `[x]`（具体改动看 git log，每项对应的 commit 里都有详细说明）。

网页版（含更好的排版和筛选）：https://claude.ai/code/artifact/996bf1ea-18a9-4554-8088-eb8e4ce5fdb5

---

## P0 · 安全 / 严重问题（4 项）

- [x] **[局域网 Web 服务] 密码留空时鉴权静默失效** —— UI 显示已开启鉴权，实际因空字符串被当 nil 处理而完全不设防。`LANWebServiceView.swift:87-91`, `LANWebServer.swift:56-58`, `LANWebAuth.swift:15-18`
- [x] **[换源] 换源前不检查书源类型（文本/音频/漫画）** —— 可能让文本阅读器渲染错误内容类型。`ChangeSourceView.swift:189-206`, `ReaderView.swift:1412-1481`, `ShelfView.swift:603-623`, `BookDetailView.swift:551-586`
- [x] **[书架] 批量删除没有二次确认** —— 误触无法挽回。`ShelfView.swift:265`
- [x] **[书源管理] 改书源网址后产生重复条目而不是替换旧的** —— `BookSourceEditView.swift:72-86`, `BookSourceStore.swift:27-46`

---

## P1 · 明确的逻辑 / 交互 Bug（18 项，纯 Swift，Windows 可修可测）

- [x] **[全局搜索] 取消的搜索任务仍会把"搜索中"状态设为 false** —— `GlobalSearchView.swift:314-330`
- [x] **[全局搜索] 默认排序按来源数量而非相关度** —— 不符合 Legado 真实排序语义。`GlobalSearchView.swift:30`, `GroupedSearchResult.swift:46-48`
- [x] **[全局搜索] "书架同名书籍"提示只在首次搜索前出现，之后永久消失** —— `GlobalSearchView.swift:47-49,307`
- [x] **[目录 TOC] 缓存图标逻辑和阅读器内目录抽屉相反，自相矛盾** —— `TocView.swift:84-88`, `ReaderTocDrawer.swift:160-164`
- [x] **[目录 TOC] "倒序"只是界面显示，不持久化** —— `TocView.swift:44,62,110-113`
- [x] **[目录 TOC] 点击"卷"标题会被当成章节直接打开阅读器** —— 真实行为 bug。`TocView.swift`, `ReaderTocDrawer.swift`, `ContentService.swift:34-36`
- [x] **[换源] "完全匹配"用严格字符串相等，会漏掉真正同一本书的源** —— `ChangeSourceView.swift:208-213`
- [x] **[换源] 阅读器内换源固定传空作者，弱化同名书过滤** —— `ReaderView.swift:791,800`
- [x] **[换源] 批量换源不让用户选目标源，可能分散换到不同源** —— `ShelfView.swift:631-668`
- [x] **[书架] "检查更新"扫描后不刷新"最新章节"文字** —— `ShelfView.swift:481-514`, `ShelfStore.swift:78-83`
- [x] **[书籍详情] 换源失败时静默吞错误，界面显示"新源名字+旧书籍信息"错配状态** —— `BookDetailView.swift:551-587`
- [x] **[书籍详情] 上述失败场景下"上次读到"这行显示错误数据** —— `BookDetailView.swift:273-274`
- [x] **[朗读 TTS] 不会跳过纯标点/空白段落** —— `ReadAloudController.swift:94-98`, `HttpReadAloudController.swift:99-103`
- [x] **[阅读器] 目录抽屉里"全文搜索"tab 没有正则开关，和独立搜索页面不一致** —— `ReaderTocDrawer.swift:213-256`, `ChapterContentSearchView.swift:22`
- [x] **[本地书籍] 默认分章正则丢失超过 40 字的副标题章节**（已实测复现）—— `TxtChapterSplitter.swift:22`
- [x] **[书源管理] 词典规则 showRule 留空应合法，却被禁止保存** —— `DictRuleListView.swift:142-143`, `DictLookupService.swift:16-30`
- [x] **[书源管理] 导入书源失败时输入框仍会自动关闭** —— `BookSourceURLImportView.swift:34-41`
- [x] **[备份/WebDAV] 路径含中文或空格导致请求失败**（未做 URL 编码，中文小说文件名几乎必触发）—— `WebDAVClient.swift:103-107`, `WebDAVBookImportView.swift:71-74`, `URLSessionHTTPClient.swift:13`

---

## P2 · 缺失功能（45+ 项，工作量中等，纯 Swift/SwiftUI，不依赖 Xcode）

### 书架
- [x] 批量启用/禁用自动更新
- [x] 全选/反选（选择模式下）
- [x] 批量清除已选书籍的缓存
- [x] 多分组归属（之前一本书只能属于一个分组）—— `ShelfBook.swift`（`groups: [String]`，自定义 Codable 兼容旧的单字符串 `group` 字段）、`ShelfStore.swift`（新增 `setGroups(bookUrl:to:)`/批量版/`addGroupToBooks`/`renameGroupEverywhere`/`removeGroupEverywhere`）、`ShelfGroupPickerView.swift`（改成多选勾选框）、`ShelfView.swift`/`BookDetailView.swift`/`ShelfGroupManagementView.swift` 全部改为多分组语义
- [x] 书架显示设置（分组筛选标签页等）—— `ShelfDisplaySettingsView.swift`（分组显示：分区 / 顶部标签页 / 不分组；每行显示封面、未读数、最新章节开关）；`ShelfView` 顶部分组标签栏（全选只选当前标签里的书）；`ShelfGroupTabs`（包里，有单元测试）
- [x] 检查更新时逐本显示进度指示 —— `ShelfView.swift`（检查中的书在书名旁转圈、检查完立即刷新未读数和"最新"，工具栏显示"已完成/总数"）
- [x] 通过粘贴网址直接添加书籍 —— `AddBookByUrlView.swift`（书架工具栏"添加网址"，每行一个网址，逐条显示结果）；`BookUrlSourceMatcher`（包里，有单元测试：先按域名精确匹配书源，再按书源的 `bookUrlPattern` 全匹配，对齐 Legado `addBookByUrl`）；`BookSource` 补上 `bookUrlPattern` 字段
- [x] 书单导入支持本地文件选择 —— `ShelfListImportExportView.swift:42-61`

### 书籍详情
- [x] 可编辑书名/作者/简介覆盖值 —— `ShelfBook.swift`（新增 `customName`/`customAuthor`/`customIntro`，仿 Legado `customIntro`/`customCoverUrl` 的"覆盖值优先，留空则回退真实值"模式，扩展到书名/作者）、`ShelfStore.setCustomInfo`、`BookDetailView.swift`（`name`/`author`/`intro` 计算属性改为先查覆盖值；"..."菜单新增"编辑书名/作者/简介"入口 + `BookInfoEditView` 表单；换源时保留覆盖值）
- [x] 移出书架前二次确认
- [x] 无论是否在架都显示"最新章节"
- [x] 点击来源名跳转编辑该书源
- [x] 点击书名/作者/分类跳转搜索
- [x] 分享/复制书籍链接、目录链接 —— `BookDetailView`"..."菜单顶部新增"分享 / 拷贝书籍网址 / 拷贝目录网址"（对应 Legado `menu_share_it`/`menu_copy_book_url`/`menu_copy_toc_url`），拷贝后底部短暂提示；分享内容是 `BookShareText.make`（"《书名》 作者 + 网址"，不照搬 Legado 的 `bookUrl#Book JSON`，因为本 App 的书籍模型不是 Legado 的 Book JSON，照搬了 Legado 也导不进去）
- [x] 置顶书籍 —— `ShelfBook.pinnedAt` + `ShelfStore.setPinned`；`[ShelfBook].pinnedFirst()`（`ShelfBook+Pinning.swift`，有单元测试）；`ShelfView`（行"…"菜单 + 左滑"置顶/取消置顶"、书名前图钉图标、任何排序/分组下置顶书都排最前）；`BookDetailView`"..."菜单入口。顺带修复书架上换源（行菜单/左滑/批量）会丢失分组、自动更新开关、自定义书名/作者/简介和置顶状态的问题

### 目录 TOC
- [x] 书签 tab（含搜索/筛选/导出）—— `TocView` 新增"目录 | 书签"切换（搜索框作用于当前 tab，点书签直接打开到书签位置，导出本书书签为 Markdown）；阅读器目录抽屉的书签 tab 加搜索框、导出按钮、显示备注；搜索/导出逻辑抽到包里的 `Bookmark.matches(keyword:)`/`BookmarkExporter`（有单元测试），全局书签页也改用它
- [x] 卷/分卷折叠展示，带当前卷高亮 —— `TocView`/`ReaderTocDrawerView`（点卷名折叠/展开，菜单里"折叠/展开全部卷"，当前章所在的卷高亮；跳到当前章时自动展开所在卷）；`TocVolumeGrouping`（包里，有单元测试）
- [x] 拆分长章节开关 —— 导入预览里的"拆分超长章节"（实时预览，记住选择，批量导入也用它）；`LongChapterSplitter`（包里，有单元测试：超过 3 万字的章节在换行处切成约 1 万字一段，标题加 (1)(2)…，对应 Legado `splitLongChapter`）。跟 Legado 不同的是只能在导入时选：本地书库不保存原始文件，导入后没法"取消拆分"
- [x] 章节字数显示 —— `BookChapter.wordCount`，`TocService` 用 Legado 的 `wordCountRegex` 从目录信息里拆出字数（`ChapterWordCount`，有单元测试）；本地书籍按正文长度计算；目录和抽屉里"显示章节字数"开关
- [x] VIP/付费章节锁图标（数据已取未渲染）—— `BookChapter.swift:8-9`, `TocService.swift:100-101`
- [x] 标题净化规则应用开关 —— 目录和抽屉菜单"标题使用净化规则"（Legado `tocUiUseReplace`，仅影响目录显示）；`ReplaceRuleApplier.applyToTitles` 一次编译正则批量处理，后台计算并缓存
- [x] 跳到顶部/底部
- [x] 当前章节位置读数

### 阅读器 / 朗读 / 高亮
- [x] 朗读（TTS）睡眠定时器（有声书已有，可照搬）—— `AudiobookPlayerController.swift:81-103`
- [x] 书签列表搜索
- [x] 高亮规则分组管理 + 作用范围（标题/正文）—— `HighlightRule.swift`, `HighlightRuleApplier.swift`, `HighlightRuleGroupManagementView.swift`, `ReaderView.swift`/`LocalReaderView.swift`（顺带修复本地书籍阅读器此前完全不生效的高亮规则）
- [x] 有声书锁屏控制中心加上一曲/下一曲/拖动进度 —— `AudiobookPlayerController.swift:154-174`
- [x] 有声书跳过片头片尾设置 —— `AudiobookPlayerController.swift`（片头 seek / 片尾轮询阈值检测），`AudiobookPlayerView.swift`（每本书独立设置的 Stepper 面板）
- [x] 有声书循环/随机播放模式 —— `AudioPlayMode`（顺序/单曲循环/随机/列表循环），手动"下一曲"、锁屏下一曲、自然播完/片尾跳过统一走同一个 `advanceToNextByPlayMode` 分发
- [x] 漫画阅读进度恢复（之前总回到第一页）—— `MangaReaderView.swift`（复用 `ShelfBook.lastReadCharacterOffset` 存图片下标，`ScrollViewReader`+`PreferenceKey` 跟踪/恢复滚动位置，跟文字阅读器同一套模式）

### 换源
- [x] 兼容性徽章接入换源界面 —— `ChangeSourceView.swift`（复用已有的 `CapabilityScanner`/`BookResultCard.compatibilityIssueCount`）
- [x] 章节换源展示真实目录、手动选择 —— `ChapterSourcePickerView.swift`（新文件）、`ReaderView.swift`（`switchChapterSource`/`commitChapterSourcePick`）
- [x] 搜索并发限制 —— `MultiSourceSearchService.swift`（`maxConcurrent`，默认 16，对齐 Legado `threadCount` 默认值）

### 书源管理 / 发现
- [x] 书源列表搜索/筛选框 —— `SourceLibraryView.swift`（`.searchable`）
- [x] 排序选项 —— `SourceLibraryView.swift`（`SourceSortOption`：手动/名称/网址/更新时间/响应时间/启用状态 + 升降序）
- [x] 发现页"全部加入书架"和跳页 —— `ExploreView.swift`
- [x] 书源检测补上域名可达性和发现页检测 —— `SourceValidationService.swift`（新增 `.domain`/`.explore` 独立检测项）
- [x] 调试页支持单阶段调试 —— `SourceDebugView.swift`（复用 Legado `Debug.startDebug` 的 `--`/`++`/`::`/URL 前缀语法）
- [x] 清除单个书源的 Cookie —— `SourceVariableAndCookieView.swift`

### RSS
- [x] 模型改进：登录、分类、收藏、已读状态（抓取规则/HTML抓取引擎不做，标准 RSS/Atom 用真正的 XML 解析器不需要）—— `RssSource.swift`（`sortUrl`/`loginUrl`）、新增 `RssFavoriteStore`/`RssReadStore`、`RssArticleListView.swift`（分类 tab、登录、收藏星标、已读加粗区分）、新增 `RssFavoritesView.swift`、备份新增 `rssFavorites` 分类

### 备份 / 恢复
- [x] 补上词典规则、自定义搜索引擎、自定义朗读引擎、封面相册、书架分组这 5 类数据 —— `BackupCategory.swift:8-9`

### 本地书籍导入
- [x] EPUB / PDF 导入 —— 纯 Swift `Inflate`（DEFLATE 解压）+ `ZipReader` + `EpubImporter`（NCX/EPUB3 nav 目录覆盖到 spine 上分章：单文件多锚点会拆分、无目录项的续页并入上一章、纯图片页丢弃、DRM 加密拒绝），`PdfTextChapterizer`（PDFKit 取文字在 app 侧；包里做断行重排、去页码、按分章规则切分，没有章节标题就按每 10 页分段）。`LocalBookListView` 支持选 .epub/.pdf，解析放在后台任务。WebDAV 导入也支持 .txt/.epub/.pdf 了（`HTTPResponse.rawBody` + `WebDAVClient.downloadData` 拿原始字节，跟本地导入共用 `LocalImportParser`；顺带修好 WebDAV 上 GBK 编码 TXT 乱码）
- [x] UTF-16 编码自动检测 —— `CharsetDetector.swift:46-77`
- [x] 重复导入检测 —— `LocalBookListView.swift:186-206`（按标题去重，命中则原地替换内容并保留 id/书签，而不是产生重复条目）
- [x] 多文件批量导入 —— `LocalBookListView.swift:94-96`（`allowsMultipleSelection`，逐文件独立 try/catch，失败互不影响）
- [x] 导入结果预览界面 —— `LocalImportPreviewView.swift`（单个文件导入时先预览：可改书名、格式、同名书会被替换的提示、章节数/总字数/最长一章、分章疑似出错的警告、完整目录；TXT 可当场切换分章规则重新分章）。`ChapterSplitSummary`（包里，有单元测试）。多文件批量导入仍直接导入

---

## P3 · 工作量较大 / 建议先用 CI 验证 / 需要真机（6 项）

- [x] **[净化规则] 正则超时保护（ReDoS 防护）** —— `TimedRegexReplace`：用 `NSRegularExpression` 的 `.reportProgress` 回调检查时间，单条规则超过 1 秒就中止并跳过（原文保留，后面的规则照常执行），`ReplaceRuleApplier` 的正文和标题净化都走它；高亮规则、自动分组规则、TXT 分章规则（整本书，上限 5 秒）、全文搜索（一章超时就停止整个搜索，而不是每章都等一次）也都加上了
- [x] **[本地书籍] 本地书库每次翻页都整份重写 JSON** —— `LocalBookStore`：阅读进度改存独立的小文件 `local_books_progress.json`，翻页只写它；`all()` 读取时合并回去（对外接口不变，备份照常带进度），旧版存在书库文件里的进度在写入新进度前继续生效；删除/替换内容时清掉对应进度
- [x] **[应用锁] 切后台生成多任务预览截图的时间窗口疑似有泄露风险** —— `PrivacyCover.swift`：开了应用锁时，在 `.inactive`（早于截图）就用一个层级最高的独立 UIWindow 盖住全部内容（连 `.sheet` 也盖住），`.active` 时移除；上锁时机仍是 `.background`。**还需要真机确认多任务界面里看到的是遮罩**
- [x] **[封面相册] 跟 Legado 真正的封面相册功能差距较大**（多组管理+ZIP导入导出+默认图池）—— `CoverGalleryGroupStore`（包里，有单元测试：图集增删改、单一默认图集、按书稳定挑图且哈希与 Legado 一致、重新随机、ZIP 导入（展平目录、跳过非图片）/导出）；`CoverGalleryGroupViews.swift`（封面相册页顶部的"封面图集"分区、图集详情页从相册添加图片）；书架上没有封面或封面加载失败的书改用默认图集里的图；图集（连同图片，base64 编进 JSON）已加入 WebDAV 和本地文件备份/恢复（`CoverGalleryGroupStore.exportBackup/restore`，按图集 id 更新或新增，处理文件名冲突）
- [x] **[书源管理] 批量导入缺少预览/勾选界面** —— `SourceImportPreviewView.swift`（对齐 Legado `ImportBookSourceDialog`：新增/更新/已有标记、默认勾选新增和更新、全选/全不选/只选新增和更新、保留原名/分组/启用状态、追加分组），书源库的文件导入、网址导入和 `legado://import/bookSource` 链接都走它；`SourceImportPlan`（包里，有单元测试）。订阅源刷新仍直接更新（Legado 也是）
- [x] **[换源] 体验锦上添花项**（进度带书源名/结果缓存/停止按钮/评分排序）—— `ChangeSourceView`：底部进度条"已搜索 x/y · 刚完成的书源"、工具栏停止/重新搜索、30 分钟内重开直接显示上次结果（`ExpiringCache`）、候选源长按/左右滑好评差评（`SourceScoreStore`，同 Legado `SourceConfig` 的书籍评分 + 书源累计分），排序：评分 → 书源分 → 章节数 → 相关度（`ChangeSourceRanking`）。都有单元测试

---

## 参考 App 界面对照（2026-12-20，对照 `D:\nothing\YueDu\UI` 截图 + 用户反馈）

- [x] **[阅读/滚动] 第 1 页和第 2 页之间有一大段空白** —— 每页按实际渲染高度排列（`ScrollPageStack` 测量高度），同段跨页=行距、新段=段距、章节之间留白
- [x] **[阅读/滚动] 第一章前面是空白页** —— 改为书籍信息页（封面/书名/作者/书源/分类/章节数/简介）
- [x] **[阅读] 设置面板打开时点目录，目录叠在设置上** —— 先关菜单和面板再开目录；关菜单后再开回到默认菜单
- [x] **[搜索] 不能指定书源、不能选网页搜索引擎、没有本地书籍联想、搜索框会收起** —— 指定书源（分组/逐个，`SearchScope`）、精准搜索、搜索网页（百度/神马/360/搜狗/必应/谷歌）、本地书籍网格（全部/仅书架/编辑）、常驻搜索框、结果页进度+回顶/暂停继续/到底
- [x] **[书架] 「…」只有 5 项** —— 底部操作面板 12 项：详情/置顶/听书/更新/标记已读/重命名/更换封面/移至分组/缓存/导出/分享书单/删除（+换源/自动更新）；书架行显示重命名、书源标签、多久前读过
- [x] **[阅读设置面板]** —— A-/A+、背景图片（相册）、字体（iOS 免费系统字体，首次下载）、主题+更多主题、4 档间距预设+编辑主题、自动阅读/点击区域/翻页方式/更多
- [x] **[详情页]** —— 字数/来源/类型三栏、搜作者/换源/缓存/导出文件、简介下直接列章节（顶/上次/底/倒序/删缓存）、底部 加入书架/听书/立即阅读
- [x] **[目录抽屉]** —— 共N章+倒序、关键字筛选、底部 顶部/定位当前/底部
- [x] **[发现页]** —— 分类行可展开成全部分类
- [x] **[阅读顶栏/浮动按钮]** —— 打开网页/详情/书签图标；菜单上方 刷新/换源/缓存/听书（原「听」按钮被菜单栏挡住的问题一并修了）
- [x] **[换源列表]** —— 标题带数量，可禁用书源
- [x] **[选中文字]** —— 「选择文字」原生选择任意文字 → 净化/全文搜索/百科/网络搜索/朗读；「根据选中文字创建规则」（完全/模糊匹配、本书/书源/全部）
- [ ] 真机确认：以上全部界面改动

## 第二轮对照：参考 App / Legado / 同类 App 还缺的功能（2026-12-20）

来源有两份：
- **对照**：逐项比对 `D:\nothing\YueDu\UI` 截图、Legado_Max 和 legado-with-MD3 的菜单与设置 xml。
- **调研**：上网查同类 App，包括 LegadoTeam/legado 更新日志、Readest、读不舍手、Readling。

两份已合并去重，P1 = 常用、优先做，P2 = 锦上添花。

### 书架
- [x] **[P1] 启动时自动检查更新；下拉刷新同时更新目录** —— 现在 `ShelfView` 的下拉刷新只重读本地数据（Legado `auto_refresh` 默认开） —— 已做：书架显示设置「打开 App 时自动检查更新」（默认开），下拉也检查，顶部提示结果；检查改为最多同时 8 本（`ShelfUpdateChecker`）；记录 `latestChapterAt`
- [x] **[P1] 网格（封面墙）布局，可选 3–6 列** —— 已做：书架显示设置 → 布局；网格支持分组分区/标签页/选择模式，长按封面出操作菜单（`ShelfLayout`）
- [x] **[P1] 更多排序：按更新时间 / 按作者 / 综合 / 手动拖拽排序** —— 已做：七种排序（`ShelfSort`），手动排序可拖动（分组标签页内拖动只调这一组），换源/重新加入保留位置
- [x] **[P1] 本地书籍也放在书架上**（默认「本地」分组，可以分组、排序、置顶、批量操作）—— 已做：每本本地书一条 `local://<id>` 书架记录（`LocalShelfSync`），启动和导入/删除后同步，进度写回书架，删除时一起删文件和书签
- [x] **[P1] 退出阅读时提示「放入书架」**（没加入书架就读的书）—— Legado `showAddToShelfAlert` —— 已做：返回 / 退出阅读点击区域，书不在书架上时弹出放入书架（保留阅读位置，`ShelfBook.fromReader`），更多设置里可关
- [ ] [P2] 书架显示阅读进度（百分比 / 进度条）
- [ ] [P2] 没有封面时画一张带书名、作者的文字封面；仅 WiFi 加载封面
- [ ] [P2] 批量「选中区间」、导出所有书用到的书源
- [ ] [P2] 全书架缓存 / 导出管理页（缓存进度一览、全部下载、导出格式 / 编码 / 文件名模板 / 章节范围）
- [ ] [P2] 底部 Tab 加文字标签（参考 App 是「书架 / 发现 / 订阅 / 我的」图标加文字）

### 搜索 / 发现 / 书源
- [ ] **[P1] 导入安卓「阅读」的备份 ZIP**（书架带进度、书签、书源、净化规则、订阅、朗读引擎……，本地文件或 WebDAV 上的 backup*.zip）—— 从安卓换到 iPhone 最需要
- [x] **[P1] 发现页书源选择器可以搜索、按分组筛选** —— 现在是几百项的平铺菜单
- [x] **[P1] 书源管理多选批量操作**：启用/禁用、加/移除分组、启用/禁用发现、置顶/置底、导出/分享所选、校验所选 —— 已做：书源库「选择」+ 底部工具栏（`BookSourceGroups`、BookSourceStore 批量方法）
- [x] **[P1] 检测完批量处理失败书源**：只看失败、一键禁用或删除全部失败 —— 已做：检测页结果筛选 + 「处理检测失败的书源」（禁用 / 加入「失效」分组 / 移到回收站，需验证的不算），书源库「只看检测失败的」（`SourceCheckSummary`）
- [ ] [P2] 搜索结果按屏蔽词过滤（书名 / 作者 / 分类）
- [ ] [P2] 发现列表标出「已在书架」「读过」
- [ ] [P2] 书源管理显示每个书源被书架上几本书使用
- [ ] [P2] 书源列表、发现页加「在此书源内搜索」入口
- [ ] [P2] 单个书源：置顶 / 置底 / 启用发现开关 / 菜单里加删除
- [ ] [P2] 分组筛选补全（已启用 / 已禁用 / 需登录 / 未分组 / 发现开关）；「A,B」多分组拆开，和 `SearchScope` 保持一致
- [ ] [P2] 书源表单式编辑（基本 / 搜索 / 发现 / 详情 / 目录 / 正文分栏），拷贝 / 粘贴 / 分享书源
- [ ] [P2] 书源调试能看每一步的网页源码
- [ ] [P2] 换源页：分组筛选、搜索框、校验作者开关；候选源可编辑 / 禁用 / 删除
- [ ] [P2] 发现页书源长按菜单：编辑 / 置顶 / 登录 / 刷新分类缓存 / 删除
- [ ] [P2] `legado://` 链接导入朗读引擎和主题

### 书籍详情
- [ ] [P2] 「…」里加 刷新 / 浏览器打开 / 登录 / 源变量 / 书籍变量
- [ ] [P2] 分类拆成多个标签，显示更新时间（`BookInfo.updateTime` 已经解析了）

### 阅读页
- [x] **[P1] 手动划线高亮、写笔记，目录加「标注」页，可以导出** —— Legado 2026/07 新功能，Readest 也有；现在选中文字不能存成高亮
- [ ] **[P2] 本地书（TXT / EPUB）也能划线、写笔记** —— 在线书已支持，本地书阅读页还没有「选择文字」
- [x] **[P1] 页眉页脚可配置**（左 / 中 / 右放 时间、电量、页码、百分比、书名、章节名，可隐藏）—— 参考 App 截图页脚有时间和电量
- [x] **[P1] 排版：字距、加粗 / 字重、两端对齐**
- [ ] **[P2] 正文标题样式**（居中 / 隐藏 / 字号 / 字体）
- [x] **[P1] 正文插图：显示 `<img>`，点开全屏放大** —— 现在插图全部丢掉
- [x] **[P1] 阅读时长统计**（按天、按书，阅读日历）—— `ReadingStatsView` 现在不记时长
- [x] **[P1] 翻页模式下也能自定义点击区域** —— 已做：翻页模式单独一套九宫格（默认两侧翻页、中间菜单），设置页可切换编辑两套；仿真翻页关掉系统自带的边缘点击
- [x] **[P1] 净化规则「作用于标题」真正生效**（正文里的章节标题也净化）—— 已做：阅读页显示的章节名（正文顶部、顶栏、菜单收起时的顶行、朗读锁屏）按标题规则净化，本地书同样；保存的标题不变（`ReplaceRuleApplier.displayTitles`）
- [ ] [P2] 多套阅读样式（每套有自己的排版和背景），日间 / 夜间各用一套
- [ ] [P2] 标点挤压、段首标点悬挂
- [ ] [P2] 下拉添加 / 删除书签
- [ ] [P2] 段落阅读模式 / 阅读尺
- [ ] [P2] 隐藏状态栏；屏幕超时选项（默认 / 1 / 2 / 5 分钟 / 常亮）
- [ ] [P2] 亮度「跟随系统」开关，退出阅读时恢复原亮度
- [ ] [P2] 阅读页书源菜单：登录 / 编辑书源 / 禁用书源
- [ ] [P2] 阅读页「更新目录」；刷新「当前之后 / 全部章节」
- [ ] [P2] 每本书单独的设置：净化开关、翻页动画
- [ ] [P2] 正文处理开关：反转内容、移除重复标题、重新分段、读不到时自动换源
- [ ] [P2] 系统离线词典查词（`UIReferenceLibraryViewController`）、生词本
- [ ] [P2] PDF 按原版页面阅读（扫描版也能看），支持 MOBI / AZW3 / CBZ / Markdown

### 听书
- [x] **[P1] 系统朗读可以选声音（普通话 / 粤语 / 台湾、高质量语音）和音调** —— 现在写死 `zh-CN`，只能调语速 —— 已做：更多设置 → 朗读 → 声音与音调（分组、试听、音调、语速，`ReadAloudVoiceCatalog`）；顺带修了锁屏播放/暂停都切换的问题，加了耳机播放暂停键
- [ ] [P2] 朗读条加 上一章 / 下一章、语速快速调节
- [ ] [P2] 锁屏和耳机：`togglePlayPauseCommand`（AirPods、线控）、锁屏显示封面、来电 / Siri 打断后自动恢复
- [ ] [P2] 定时停止加「读完本章 / 读完 N 章后停」
- [ ] [P2] 有声书：离线缓存音频（按范围）、换源、章节列表

### 订阅 / RSS
- [ ] [P2] 订阅源管理：图标、分组筛选、启用开关、排序、导出 / 分享（字段已有，界面没用上）
- [ ] [P2] 文章页：分享 / 收藏 / 刷新 / 朗读 / 拷贝链接
- [ ] [P2] 文章阅读历史、文章搜索、切换列表布局

### 净化规则 / 各类规则
- [ ] [P2] 净化规则 导入 / 导出 / 拖动排序 / 多选批量
- [ ] [P2] 词典规则、TXT 分章规则「导入默认规则」

### 同步与备份
- [ ] **[P1] WebDAV 同步阅读进度**（打开书时拉取较新的进度，读完上传）—— Legado `syncBookProgress` 默认开
- [ ] **[P1] 自动备份（按天间隔）+ 保留多份历史备份，从中选一份恢复**；子文件夹、设备名
- [ ] [P2] 备份补全：阅读设置 / 主题、书源订阅、导入的字体和背景图、搜索历史
- [ ] [P2] iCloud 同步（进度、书签、书架）—— 需要付费开发者账号

### 设置 / 其他
- [ ] [P2] 常用全局开关：User-Agent、搜索 / 更新并发数、默认启用净化、启动时打开最近在读的书、默认主页、隐藏发现 / 订阅 Tab、清除网页数据
- [ ] [P2] 设置项搜索
- [ ] [P2] 关于页：更新日志、应用日志（查看 / 导出）、免责声明、开源许可
- [ ] [P2] 局域网 Web 服务：在电脑浏览器里编辑 / 导入书源和规则
- [ ] [P2] URL 访问记录、下载管理

### iOS 系统集成
- [x] **[P1] 从「文件」/ 微信 / 邮件「用拾光打开」.txt / .epub / .pdf / .json**（`CFBundleDocumentTypes`）—— 已做：`OpenedFileClassifier`（包里有测试）按扩展名和内容判断，小说走导入预览，书源走勾选预览，其他规则确认后导入，书单进导入书单页；应用锁开着时解锁后再处理
- [ ] [P2] 主屏幕小组件「继续阅读 / 最近在读」
- [ ] [P2] 分享扩展：Safari 分享网页 → 加入书架 / 网页转书
- [ ] [P2] 主屏图标长按快捷菜单、快捷指令 / Siri（继续阅读、开始听书）、Spotlight 搜书
- [ ] [P2] 听书灵动岛 / Live Activity
- [ ] [P2] iPad 支持（分屏、外接键盘翻页）
- [ ] [P2] VoiceOver 标签补全、跟随系统动态字体

两份报告认为不适合做的：
- CarPlay：需要 Apple 审批。
- 段评、Cron、MCP：依赖私有接口或 iOS 后台限制。
- OPDS、Calibre、Readwise：英文电子书生态。
- 视频源、悬浮窗、Cronet：只有 Android 有。
- 收费云同步、账号体系。
- AI 翻译 / 双语对照：以后可以复用 AIService。

---

## 等用户有空再做

- [ ] **[官方书源] 手机上检测候选书源，再决定要不要补进官方书源** —— 功能已做好（订阅 → 检测候选书源，v0.1.224）。用户说先不要合并，等他自己在手机上测完、看过结果再决定；**在那之前不要往 OfficialBookSources.json 里加候选书源**。用户发回「复制检测报告」后再用 `Tools/SourceSurvey/merge_phone.py` 合并。
- [ ] **[官方书源] 候选列表是否保留公开** —— CandidateBookSources.json 在公开的 release 里，含用户自己书源文件里的部分书源，等用户确认

---

## 明确不在范围内（从会话开始就排除，Windows 无 Xcode/真机无法验证）

- JS 规则引擎（`@js:`/`<js>`）执行
- 非文本类书源（音频以外的）
- ~~RSS 规则抓取~~ —— 已做（2026-12-20）：`RssRuleService` 用书源规则引擎执行 Legado 订阅源规则（ruleArticles/标题/链接/时间/描述/图片/下一页/正文），列表缩略图、加载更多、正文规则阅读页，订阅源可网络/剪贴板/文件导入，编辑页可改规则
- ~~真正的文本框选~~ —— 已用「选择文字」页实现（原生选择任意文字 + 净化/全文搜索/百科/网络搜索/朗读）；阅读页上原地拖选仍没做（和滚动手势冲突）
- 惯性滑动物理重写
- ~~自定义字体导入~~ —— 已做（2026-12-20）：阅读设置「字体」→「导入字体…」，ttf/otf/ttc，启动时自动注册，可删除
- 对用户 463 个书源文件的全量联网体检
