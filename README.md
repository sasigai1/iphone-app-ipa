# 舆情哨兵 iOS v2.0（无服务器版）

SwiftUI · iOS 16+ · Bundle `com.sasigai1.yuqing`

v2.0 把原 `celebrity-monitor`（Python 采集器）+ `celebrity-monitor-web`（Node server.js）的全部能力搬到了 iPhone 本机：
没有后端、没有服务器地址、没有后端登录。所有采集、情感分析、P0–P3 分级、去重、事件聚合、联想词、基线、预测、预警都在设备上计算。

## 架构

```
Sources/
  Engine/
    Store.swift        本地 JSON 存储（App 沙盒 Application Support/yuqing-data，目录结构镜像 server data/）
    Net.swift          原生 HTTP（显式 Cookie）+ CookieVault（Keychain 按平台保存 Cookie / 在线验证）
    Collectors.swift   12 个平台的原生采集器（移植 collect.py / weibo_api / zhihu_api / xhs_pure_api / toutiao_api）
    WebCapture.swift   隐藏 WKWebView：打开平台搜索页，拦截页面自身的 fetch/XHR（签名由平台 JS 生成），失败则 DOM 解析
    Classify.swift     情感分析（加权词典 + 否定反转 + 反讽 + 程度词 + emoji）/ P0–P3 多维评分 / 类型分类 / 去重流水线
    Analysis*.swift    generateSummary、基线、事件聚合、叙事、洞察、预测、热度、传播、策略、实体发现、历史/规律/里程碑、对比、总览
    Engine.swift       采集任务、自动刷新（自适应调频、失败退避、夜间降频、P0 加速、联想词/别名轮转）、时间线压缩、数据保留
    Services.swift     预警（合并/工作流/学习阈值）、追踪、情感校准学习、评论采集（微博/B站/知乎）、日志
    LocalServer.swift  以原 REST 路径在本机返回同结构 JSON，界面层零改动接入；本地快照/导出/导入
  Core/ API.swift（→LocalServer）、Background.swift（BGAppRefresh + BGProcessing 后台采集与通知）
  Screens/ UI 与 v1.0 一致（去掉登录、用户管理、隐藏云盘，新增本地备份/导出/导入）
```

## 平台采集方式

| 平台 | 方式 |
|---|---|
| 微博 | 原生 API `m.weibo.cn/api/container/getIndex`（综合+实时，3 页），需 SUB/SUBP |
| 知乎 | 原生 API `/api/v4/search_v3`（综合+按时间），失败时 WebView 拦截 |
| B站 | 原生 API（WBI 签名 + buvid3），SESSDATA 可选 |
| 百度贴吧 | 原生搜索页 HTML 解析（GBK），BDUSS 推荐 |
| 今日头条 | API → WebView 页面解析 → Bing site: 降级 |
| 豆瓣 | 原生搜索页解析，dbcl2 可选 |
| 微信公众号 | 搜狗微信解析 |
| 新闻 | Google News RSS + Bing News RSS |
| 快手 | GraphQL `visionSearchPhoto` → WebView 拦截 |
| 小红书 | WebView 拦截 `/api/sns/web/v1/search/notes`（x-s/x-t 由页面生成）→ DOM 降级（仅前台） |
| 抖音 | WebView 拦截 `general/search/single`（a_bogus 由页面生成）→ DOM 降级（仅前台） |
| Twitter/X | WebView 拦截 `SearchTimeline`（默认禁用，仅前台） |

无法获取时返回空结果 + 错误原因，绝不生成演示数据；降级结果在 `search_method` 中标注「降级」。

## 构建

推送到 `yuqing-ios` 分支 → GitHub Actions（XcodeGen + Xcode 26）→ 未签名 IPA 发布为 `yuqing-v2.0-<run>`。
