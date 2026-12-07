# PoE1 国服数据流水线（poe1_cn）

把 **流放之路 1 腾讯国服**（`poe.game.qq.com`）账号下的角色数据完整抓取到本地，形成可追溯的**快照 + 历史记录**，并生成离线可看的 HTML 报告。以后换装备/升级后重跑一次即可，不需要再截图。

- 账号：`YourAccount#0000`（网页显示形 `YourAccount-0000`）
- 角色：`YourCharacter`（S31 赛季 / Necromancer）
- 数据来源：国服官网网页端 AJAX 接口（需要登录 Cookie：`POESESSID` + `POETOKEN`）
- 抓取内容：角色列表、装备栏、背包、天赋（节点 hashes + 树上的珠宝）、**全部仓库页**（含特殊页）、金币

> 本项目所有数据只保存在本机 `_bdanalysis/poe1_cn/` 下，不会上传任何地方。

---

## 零、最简单的用法（双击，不用命令行）

| 想做什么 | 双击这个文件 |
|---|---|
| **更新一次数据并看报告**（抓取角色/装备/背包/仓库 → 生成报告 → 自动打开浏览器） | `一键更新并打开报告.bat` |
| 只看最新报告（不重新抓数据） | `打开最新报告.bat` |
| **打开工具窗口**（查看状态、手动同步翻译表、导出 CSV、导入浏览器导出文件、打开 PoB） | `打开工具.bat` |
| **生成 PoB 构建并打开 PoB**（导出 build 文件 → 放进 PoB 的 Builds 目录 → 启动 PoB） | `生成并打开PoB构建.bat` |

- 报告就是一个文件：`reports\latest.html`，单文件离线可看，可以直接拖进浏览器或复制给别人。
- 如果双击更新时提示 `[FAILED]`：说明 `session.txt` 里的 `POESESSID` 过期了，按下面「一、首次使用」第 2 步重新复制一次即可。
- 想定时自动更新（每 30 分钟一次）：见「三、定期自动更新」。

---

## 一、首次使用

### 1. 环境

- Windows + **Windows PowerShell 5.1**（系统自带，本机就是 5.1；装了 PowerShell 7 也兼容）
- 注意：本机没有 `pwsh`（PowerShell 7），下面命令一律用 `PoE1CN.bat` 或 `powershell -File` 运行
- `curl.exe`（Windows 10 1803+ 自带；`Get-Command curl.exe` 能查到即可）

### 2. 更新登录 Cookie（`session.txt`）

国服接口只需要一个凭据：**`POESESSID`**（登录 Cookie）。实测只带 `POESESSID` 就能拉全部角色/装备/仓库数据；`POETOKEN` 等其他 cookie 都不需要（带着也没关系，工具只提取 `POESESSID` 发送）。

`POESESSID` 有效期由服务器决定（社区经验为数周）；失效时工具会报 401，按下面步骤重新复制一次即可。

1. 用 Chrome / Edge 打开并登录 <https://poe.game.qq.com/>
2. 新标签页打开 <https://poe.game.qq.com/account/view-profile/%E5%B8%83%E8%90%8A%E6%81%A9-5012/characters>，确认能看到自己的角色
3. `F12` → **Application / 应用** → **Cookies** → 选 `https://poe.game.qq.com` → 找到 `POESESSID` → 复制它的值（32 位 hex）
4. 把 `POESESSID=<值>` 这一行写进 `session.txt`（覆盖原内容）
5. （备选）也可以把任意返回角色数据的请求 Copy as cURL，把里面整段 cookie 粘进 `session.txt`，工具会自动提取 `POESESSID`

> 安全提醒：`POESESSID` 等价于账号登录态，不要发给别人；只在本地使用。

### 3. 自检

```powershell
cd E:\worksrc\PathOfBuildingCommunity\_bdanalysis\poe1_cn
.\PoE1CN.bat validate
```

（等价写法：`powershell -NoProfile -ExecutionPolicy Bypass -File .\PoE1CN.ps1 validate`）

输出应列出账号下所有角色（`<== target` 标记配置里的目标角色）和 `POETOKEN` 剩余时间。

---

## 二、常用命令

```powershell
# 一键：抓取新快照 + 生成并打开 HTML 报告（日常最常用）
.\PoE1CN.bat update

# 抓一份完整快照（默认包含全部仓库页）
.\PoE1CN.bat fetch

# 只要角色/装备/天赋，不抓仓库（快，省限流额度）
.\PoE1CN.bat fetch -NoStash

# 多角色：抓小号写入它自己的快照通道；latest.txt 仍指向 config 里的主角，不串台
.\PoE1CN.bat fetch -NoStash -CharacterName "小号名"

# 免 Cookie 浏览器收藏夹导出包（自带 account/character/league，导入到对应角色通道）
.\PoE1CN.bat import -Path "E:\...\poe1cn-browser-export-xxx.json"

# 按角色导出 PoB（latest 解析为该角色最近快照）
.\PoE1CN.bat pob -CharacterName "小号名"

# 生成 HTML 报告并用浏览器打开（默认最新快照）
.\PoE1CN.bat report -Open

# 全仓库/背包/装备里搜物品（子串匹配；-Regex 用正则）
.\PoE1CN.bat query -Text "生命" -Limit 50
.\PoE1CN.bat query -Text "闪电抗性" -Kind stash -Tab 珠宝
.\PoE1CN.bat query -Text "召唤生物" -Rarity unique -Regex
.\PoE1CN.bat query -Text "中毒" -Kind tree        # 天赋树上的珠宝

# 历史：某件物品出现/移动/消失的时间线；或角色等级/装备变化时间线
.\PoE1CN.bat history -Text "恐惧之眼"
.\PoE1CN.bat history -ItemKey <itemKey>
.\PoE1CN.bat history

# 快照列表 / 两个快照对比 / 控制台摘要
.\PoE1CN.bat list
.\PoE1CN.bat diff
.\PoE1CN.bat show

# 清理旧快照（默认保留 config.json 里 maxSnapshots 份）
.\PoE1CN.bat clean -Keep 30 -DryRun

# ---- 二期：翻译表 / 数据仓库 / PoB / 书签 ----
# 同步翻译表（3 个条件请求，服务器没更新时返回 304，几乎不耗流量）
.\PoE1CN.bat sync-translate
.\PoE1CN.bat sync-translate -Force          # 强制刷新
.\PoE1CN.bat translate-status               # 翻译表状态 + 待补条目

# 长期数据仓库：导出 CSV（Excel 可读）/ 重建 SQLite / 查看状态
.\PoE1CN.bat warehouse -ExportCsv
.\PoE1CN.bat warehouse -RebuildDb
.\PoE1CN.bat warehouse

# 压缩老快照的 raw 目录（默认保留最近 30 份原始目录）
.\PoE1CN.bat compress -KeepRecent 30 -DryRun

# 生成 PoB build 文件（默认 xml，用 D:\PoeCharm 里那套 PoB 打开看 DPS）
.\PoE1CN.bat pob -Open
.\PoE1CN.bat pob -Snapshot latest -Format json

# 导入浏览器书签导出的 JSON（没有 cookie 时的兜底）
.\PoE1CN.bat import -Path "C:\Users\Brian\Downloads\poe1cn-browser-export-xxx.json"

# 打开图形工具窗口（等同双击 打开工具.bat）
.\PoE1CN.bat tool
```

---

## 三、定期自动更新

### 方案 A：常驻监听（推荐，简单）

```powershell
# 每 30 分钟抓一次，一直运行（Ctrl+C 停止）
.\PoE1CN.bat watch -IntervalMinutes 30
```

抓完会用 `diff` 显示与上一份快照的差异。**注意**：`POESESSID` 失效后任务会以退出码 2 结束，重新更新 `session.txt` 即可。

### 方案 B：Windows 计划任务

任务计划程序 → 创建任务 → 触发器「每天/每 30 分钟」→ 操作「启动程序」：

```
程序:     powershell.exe
参数:     -NoProfile -ExecutionPolicy Bypass -File "E:\worksrc\PathOfBuildingCommunity\_bdanalysis\poe1_cn\PoE1CN.ps1" fetch
起始于:   E:\worksrc\PathOfBuildingCommunity\_bdanalysis\poe1_cn
```

建议同时开启「不管用户是否登录都要运行」（需要保存密码）以便后台跑；Cookie 过期后任务会以退出码 2 结束，日志里会提示更新 `session.txt`。

---

## 四、目录说明

```
_bdanalysis/poe1_cn/
  PoE1CN.ps1            命令行入口（fetch/update/watch/report/query/history/... + 二期新 verb）
  PoE1CN.bat            命令行启动器（带参数用）
  PoE1CN-Tool.ps1       图形工具窗口（双击 打开工具.bat）
  config.json           账号/角色/限流/保留/翻译/仓库/PoB 路径等配置
  session.txt           登录 Cookie（只需 POESESSID；过期需更新）
  lib/                  实现模块
    Util.ps1              日志/JSON/哈希/URL 编码等工具
    Api.ps1               HTTP（curl.exe）与接口封装、限流
    Store.ps1             快照/规范化/索引/历史/diff
    Report.ps1            HTML 报告
    Query.ps1             查询/历史检索
    Translate.ps1         二期：翻译表同步/缓存/中英映射
    Warehouse.ps1         二期：长期数据仓库（JSONL/SQLite/CSV）
    PoB.ps1               二期：PoB build 导出
    BrowserImport.ps1     二期：浏览器书签导出/导入
  tools/
    bookmarklet/导出国服数据.html   浏览器书签说明页
    warehouse_db.py       SQLite 增量导入器
    pob-update.ps1        PoB 源码更新/headless 可行性探测
  data/
    snapshots/<id>/raw/         接口原始 JSON（可重放；旧快照会压成 raw.zip）
    snapshots/<id>/normalized/  规范化后的 items.json + summary.json
    index.json                  快照索引
    history/*.jsonl             角色/物品变化历史（diff 事件）
    translate/                  翻译目录缓存 + 合并表缓存 + unknown.jsonl 待补
    warehouse/                  长期数据表 JSONL + poe1cn.db（SQLite）
    exports/                    导出的 CSV（Excel 可读）
    latest.txt                  最新成功快照 id
  pob/<快照ID>/           生成的 PoB build 文件
  reports/                  HTML 报告（latest.html 永远指向最新）
  logs/                     运行日志
  docs/                     契约（CONTRACT.md）、接口调研、PoB 格式/翻译源文档
  tests/                    离线自测 + 真实数据夹具
```

### 数据口径

- `raw/` 是网页接口原样返回，含中文词缀，后续可重新解析，不会丢信息
- `normalized/items.json` 把装备/背包/仓库/天赋珠宝统一成扁平物品列表（含 `itemKey`、位置、词缀、宝石、孔位）
- `itemKey` 用物品实例 id（移动不改变身份）；历史 diff 据此判断「新出现 / 移动 / 消失」
- 仓库页元数据可能少于实际页数（国服接口特性）：实测总页数 22，但只有 18 页有名字/内容，索引 **17/18/19/21** 是「1 代不兼容的仓库」（空页、无元数据，用户已确认 2026-12-02）→ 报告里显示为 `(tab #17)` 属于正常现象，抓取时照抓空页。
- 报告里的「抗性估算」只是把装备词缀简单相加的参考值，不是游戏内实际面板；以游戏内角色面板为准。

---

## 五、已知限制 / 注意

- 登录凭据 `POESESSID` 失效后需要手动从浏览器重新复制（有效期未公开，一般数周）；工具报 401 时会提示
- **抓取失败不会留下空快照**：失败的 `data/snapshots/<id>/` 会被清理，错误清单存到 `data/failed/<id>.json`；日志里的网络错误现在包含 `curl exit N` 与 stderr/响应体摘要（不再只有 `no detail`），可据此判断是 DNS/代理/防火墙还是会话问题。历史遗留的不可用快照用 `.\PoE1CN.bat clean -DryRun` 查看后 `clean` 删除。
- 登录 Cookie 等价于账号登录态，**不要发给别人**；本工具只在本地使用
- 接口限流实测：`30 次/60 秒`、`100 次/1800 秒`（按账号）；工具内置了预判限流与 429 退避，但连续抓 20+ 仓库页仍需要 ~20 秒
- 只支持国服（`poe.game.qq.com`）；国际服/主机服接口不同
- 二期功能（翻译表 / 长期数据仓库 / PoB build 导出 / 浏览器书签兜底 / 图形工具）见「七、二期功能」
- 翻译表里「秽生（Foulborn/变异）」词缀与部分变体传奇没有自动翻译源，会降级导入并在 warning/待补清单中提示
- PoB 导入时星团珠宝的簇点需要手动分配（见 7.4）；自动算 DPS（headless）依赖 LuaJIT，本机没有，当前用 PoB 界面看 DPS

## 七、二期功能

### 7.1 翻译表（中文 → 英文）

用途：把国服中文物品名/基底/传奇名/宝石名/词缀行翻译成 PoB 能识别的英文（导入 PoB 的必要前提）。

- 数据来源三层：**官方 trade 目录**（联网，条件请求）→ **PoeCharm 本地 CSV**（`D:\PoeCharm\Data\Translate\zh-rCN`）→ **待补队列**（`data/translate/unknown.jsonl`）。
- 同步策略：默认 24 小时内最多自动同步一次；手动同步用工具窗口按钮或 `.\PoE1CN.bat sync-translate`；官方目录没更新时服务器返回 **304 Not Modified**（每次只发 3 个请求，几乎不耗流量，不会触发封禁风险）。
- 新出现的、翻不出来的名字/词缀会自动登记到待补清单，工具和报告都会显示条数；下次同步后自动重试。
- 缓存文件：`data/translate/catalog/`（官方目录原文 + Last-Modified/SHA256）、`data/translate/cache/`（合并后的翻译表缓存）、`unknown.jsonl`（待补）。
- 覆盖率（2026-12-02 实测）：当前角色装备词缀 ~100%、基底 24/24、宝石 27/27、传奇 4/5；例外是「秽生（Foulborn/变异）」变体 unique（无公开自动翻译源），会降级导入并提示。

### 7.2 长期数据仓库（SQLite + CSV）

- 每次抓取自动追加：`data/warehouse/{snapshots,characters,items,events}.jsonl`，并增量同步到 `data/warehouse/poe1cn.db`（SQLite，含索引）。
- 用途：**不受快照保留期影响**，可长期做历史查询、趋势统计，以后接价格数据做估值（已预留 `prices` 表）。
- 查法：DB Browser for SQLite 打开 `poe1cn.db`；Python `pandas.read_sql_query`；或导出 CSV（`data/exports/`，UTF-8 BOM，Excel 中文正常）。
- 命令：`.\PoE1CN.bat warehouse -ExportCsv` / `-RebuildDb` / 无参数看状态。

### 7.3 快照保留与压缩

- 默认保留 **240 份**快照（约 1.2GB，D 盘余量充足）；超过 `snapshotRetention.compressAfter=30` 的旧快照 `raw/` 目录自动压成 `raw.zip`（`normalized/` 保留，旧报告照样能看）。
- **失败抓取不再留空快照**：网络/会话失败时 `data/snapshots/<id>/` 会被自动删除，manifest 存到 `data/failed/<id>.json`；`.\PoE1CN.bat clean` 也会先清理历史遗留的不可用快照（支持 `-DryRun`）。这样按“最新目录”取数据的工具（如估价 MCP）不会被空目录卡住。
- **多角色通道**：`data/index.json` 维护 `latestByCharacter`；`latest.txt` 只跟随 config `characterName` 指定的主角。抓小号/导入小号不会改变估值/报告默认使用的全局最新快照。MCP 侧用 `characters_list` 查角色，再给 `fetch_snapshot` / `pob_export` / `character` 传 `characterName`。
- 仓库表独立于快照保留，清理旧快照不会丢长期历史。

### 7.4 PoB 导入（看 DPS/防御）

- **A 线（用你现成的 PoB，推荐）**：双击 `生成并打开PoB构建.bat`（等价 `.\PoE1CN.bat pob -Open`）：
  1. 从最新快照导出 build XML：`pob\<角色>.xml`（+ 同名 `.export.json` 记录翻译/警告信息）
  2. 自动复制到你的 PoB Builds 目录：`D:\PoeCharm\PathOfBuildingCommunity-Portable\Builds\国服自动导入\`
  3. 自动启动 PoB。在 PoB 里 **File → Open Build**，选 `国服自动导入\YourCharacter.xml` 即可看到 天赋/装备/技能/DPS。
  - 生成的 build 含：3_30 天赋树（116 点 + 7 颗树珠宝）、17 件装备（英文词缀 100% 翻译 + 孔位/链接/镶嵌宝石）、27 颗宝石（gemId/variant/等级/品质已按 portable 2.68.1 的 Gems.lua 校验）、6 连主技能组。
  - **已知限制（重要）**：两颗星团珠宝作为物品已镶入，但它们的 **7 个簇点不会自动分配**，需要在 PoB 天赋树里手动点（notables：屠夫呼唤 / 饕餮群魔 / 魔侍凋零 / 持久冷静）。不点会少约 20% 召唤 DPS。
  - PoB 的命令行不支持直接打开本地 build 文件（只接受 import URL），所以流程是"启动 PoB → File → Open Build"。
- **B 线（源码）**：`PathOfBuilding` 仓库已更新到 upstream **2.69.0（TreeData 3_30）**；`tools\pob-update.ps1` 用于检查/应用更新（`-Apply` 才 merge）；自动算 DPS 的 headless 方案因本机无 LuaJIT 暂不可用（已写结论，不下载不明二进制）。
- 备用 dev-mode JSON：`.\PoE1CN.bat pob -Format json`（需要 dev 版 PoB 才能通过 Import 框导入）。

### 7.5 浏览器书签导出（没 cookie 时的兜底）

1. 打开 `tools\bookmarklet\导出国服数据.html`，把页面里的链接拖到浏览器书签栏；
2. 在已登录的 `poe.game.qq.com` 页面点一下书签 → 选角色 → 自动抓角色/装备/背包/**全部仓库页**并下载 JSON 文件；
3. 把 JSON 拖到工具窗口「导入浏览器导出文件」，或 `.\PoE1CN.bat import -Path <json>`。

这条路径不需要把 `POESESSID` 交给工具，适合换电脑/临时用；日常自动更新仍推荐 `session.txt`。

### 7.6 工具窗口

双击 `打开工具.bat`：

- 状态区：最后抓取时间 / 快照数 / 翻译表状态 / 待补条数 / POESESSID 状态 / 数据仓库行数；
- 按钮：更新数据并打开报告、同步翻译表、打开最新报告、生成浏览器导出书签、导入浏览器导出文件、导出 CSV、重建数据库、打开数据目录、打开 PoB。

### 7.7 MCP 服务器（给 DSH / 其他 Agent 用）

本流水线还有一个本地 **MCP 服务器**，可让任何支持 MCP 的 Agent（DSH、Claude Code/Desktop、Cursor、Codex 等）直接查询/操作这些数据。它是 **PoE1 + PoE2 统一角色数据 MCP**：

- 项目位置：`_bdanalysis\poe-character-mcp`（Node stdio MCP，读取本目录数据 + PoE2 的 WeGame 快照）
- 工具（`mcp__poe_character__*`，共 20 个）：`status` / `snapshots_list` / `character` / `skills` / `items_search` / `item_get` / `stash_tabs` / `stash_tab` / `passives` / `history` / `warehouse_query`（SQLite 只读 SQL）/ `translate_names` / `fetch_snapshot` / `report` / `pob_export` / `import_bundle` / `sync_translate` / `render_stash_html` / `render_character_html`；共享工具接受 `game: "poe1" | "poe2"`（默认 poe1）
- 资源（6）：`poe1cn://status`、`poe1cn://snapshot/latest/summary`、`poe1cn://report/latest`、`poe1cn://schema/warehouse`、`poe2cn://status`、`poe2cn://snapshot/latest/summary`
- PoE2 数据源：WeGame 助手分享链接 API（角色/装备/技能/珠宝/天赋，无需登录）；**PoE2 没有公开仓库 API**，仓库仍只能在游戏内看
- 可视化：MCP 工具 `render_stash_html`（PoE1 仓库/背包/装备格子图）与 `render_character_html`（PoE2 装备/技能/珠宝/天赋）生成 `reports/*.html` 并返回 loopback URL；DSH 侧边栏用 URL 打开可渲染（文件预览会显示源码），也可双击 `_bdanalysis\poe-character-mcp\打开仓库可视化.bat`
- DSH 已装好配置 bundle `@local/poe-character-mcp-bundle`（在「插件」里可见），Agent 侧显示为 `mcp__poe_character__*` 工具
- 其他 Agent 的接入片段见 `_bdanalysis\poe-character-mcp\agents\`，完整说明见 `_bdanalysis\poe-character-mcp\README.md` 与 `docs\TOOL-CONTRACT.md`

## 六、开发/排查

```powershell
# 单个模块的离线自测（本机只有 PowerShell 5.1）
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\fetcher\run-tests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\report\run-tests.ps1

# 全部 .ps1 语法检查
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\check-syntax.ps1
```

接口契约与字段细节见 `docs/CONTRACT.md`；国服接口调研见 `docs/research-cn-endpoints.md`。
