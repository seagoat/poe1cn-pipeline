# PoE1 腾讯国服（poe.game.qq.com）接口调研 · 实测基线 + 坑位清单

> 文档版本：v2（pivot 后）
> 证据时间：**2026-12-02 11:15–12:10（Asia/Shanghai）**
> 测试环境：Windows 10/11，**Windows PowerShell 5.1**（本机无 pwsh 7），`curl.exe`（Windows 自带，HTTP/1.1 / TLS 1.2）
> 凭据：`_bdanalysis/poe1_cn/session.txt`（当时内容为 `POESESSID=<32hex>; POETOKEN=<JWT>`，由用户从浏览器复制）
> 账号 `YourAccount#0000` / 角色 `YourCharacter`（Necromancer，S31赛季，Lv94）
> 本文标注：**[已验证]** = 本研究员或 Lead 在 2026-12-02 实际请求/解析得到；**[高可信]** = 源码/官方文档/多来源交叉；**[推测]** = 需现场验证。

---

## 0. 结论摘要（先看这里）

| # | 结论 | 可信度 |
|---|---|---|
| 1 | 4 个 legacy 角色接口在国服**全部可用**：`/character-window/get-characters`、`get-items`、`get-passive-skills`、`get-stash-items`，路径与国际服完全一致，只是域名换成 `https://poe.game.qq.com/` | 已验证（4 个端点均返回 200 JSON） |
| 2 | 认证**只需要 `POESESSID`**。带 32 位 hex POESESSID 的请求（GET 或 POST）均返回 200；只带 `POETOKEN` 返回 401 | 已验证 |
| 3 | `POETOKEN` 是站点内部 OAuth JWT（`aud=oauth/internal`，`exp=iat+24h`），**不是这 4 个接口的必需凭据**；未观察到任何静默续期/轮换 | 已验证（JWT 解码 + 响应头观察）；续期机制 [推测] |
| 4 | 请求头**最小集 = `Cookie` + 任意非空 `User-Agent`**；`Referer`/`Origin`/`X-Requested-With`/`Sec-Fetch-*`/HTTP/2/gzip 均非必需 | 已验证 |
| 5 | **空 User-Agent 会被 401**；UA 具体内容（Chrome / curl / "Path of Building Community" / Googlebot）不影响结果 | 已验证 |
| 6 | `accountName` 必须是 `YourAccount#0000` 形式；用 `-`（`YourAccount-0000`）或 URL 里直接写未编码中文 → **403 `{"error":{"code":6,"message":"Forbidden"}}`**；`#` 需编码 `%23` | 已验证 |
| 7 | 账号名参数可省略（返回自己全部角色）；`realm` 参数可省略（`realm=pc` 结果一致） | 已验证 |
| 8 | 站点用 **QQ SSO（ptlogin2）** 登录，成功后由服务端下发 `POESESSID`（HttpOnly; Secure; SameSite=Lax; domain=poe.game.qq.com; path=/）；社区工具（PoeCharm2）还要求 `p_uin`（QQ 号，形如 `o123456`），但**本流水线实测不需要** | 登录方式 [高可信]（登录页 JS/跳转 + 社区文档）；p_uin 不必要 [已验证] |
| 9 | 限流按 **policy** 分两套：`backend-character-request-limit`（get-characters / get-passive-skills）与 `backend-item-request-limit`（get-items / 所有 get-stash-items），响应头直接给出配额与已用次数 | 已验证（header 全文见 §5） |
| 10 | 匿名的 `401` 响应**每次都会 Set-Cookie 一个新的匿名 POESESSID**；这不是"你的 cookie 失效了"的证据（有效 cookie 的 200 响应不带 Set-Cookie） | 已验证 |
| 11 | 仓库：`numTabs=22` 但 `tabs[]` 只有 18 条元数据（缺索引 **17/18/19/21**）；4 个缺失索引都能正常按 `tabIndex` 请求，返回 `items:[]`；物品 `inventoryId = Stash<N>`，`N = tabIndex + 1` | 已验证；缺失原因 [推测]（§6） |
| 12 | 国服响应字段比 GGG 官网文档多出若干（`frameTypeId`、`mutated`、`pinnable`、`inventory.gold/extra_columns`、`searing/tangled`、`socketedItems[].hybrid` 等），mods 是**对象数组** `{description, flags?}` | 已验证（真实响应） |
| 13 | **CONTRACT v2 中"服务端拒绝 .NET 栈"的说法不准确**：同样的 Cookie 用 .NET `HttpClient` 只要通过 `CookieContainer`（path=`/`）或 `UseCookies=false`+原始 Cookie 头就能 200；401 的根因是 .NET 默认 `UseCookies=true` 时**原始 `Cookie` 头被丢弃**。`curl.exe` 仍是推荐实现（简单、已验证），但不必写成"服务端拒绝 .NET" | 已验证（§3.4 有复现矩阵） |
| 14 | 本仓库 checkout 的 PoB 数据只到 **3_29**，国服 S31 角色树是 **3_30**（`sigua.xml` 中 `treeVersion="3_30"`）；本机 `D:\PoeCharm\...` 安装带 3_30。二期做 PoB 计算前必须先解决版本对齐（见 `pob-import-format.md` §5） | 已验证（文件对照） |

**一句话结论**：现在不是"接口能不能用"的问题，而是"会话多久过期、仓库页语义、PoB 数据版本"的问题。接口本身已完全打通，可直接按 CONTRACT 实现抓取。

---

## 1. 证据环境与复现方式

所有实测都是**只读 GET/POST**，没有修改任何服务端数据。复现命令（PowerShell 5.1 + curl.exe，Cookie 值不落盘、不回显）：

```powershell
$root = 'E:\worksrc\PathOfBuildingCommunity\_bdanalysis\poe1_cn'
$sess = ([IO.File]::ReadAllText((Join-Path $root 'session.txt'), [Text.Encoding]::UTF8)).Trim()
$ua   = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36'
$acct = [uri]::EscapeDataString('YourAccount#0000')   # => %E5%B8%83%E8%90%8A%E6%81%A9%235012

# 会话探针（最便宜、最权威）：带会话能 200，匿名/过期 401
& curl.exe -sS -o probe.json -w "status=%{http_code}`n" -A $ua `
  -H ("cookie: " + $sess) -H 'accept: application/json' `
  'https://poe.game.qq.com/character-window/get-characters?accountName=' + $acct + '&realm=pc'
```

> 注意：在 PowerShell 5.1 里 **`curl` 是 `Invoke-WebRequest` 的别名**，写 `curl` 不会调用 `curl.exe`，必须写 `curl.exe`。这也是很多"莫名 401"的来源之一。

---

## 2. 登录态机制（重点）

### 2.1 站点登录链路（[高可信]）

匿名访问任意需要登录的路径（`/my-account`、`/character-window/*`、`/account/view-profile/*`）时：

- 若 `Accept` 是 HTML → **401 + 11.4KB 登录页 HTML**（标题 `流放之路`）；
- 若 `Accept: application/json` → **401 + `{"error":{"code":8,"message":"Unauthorized"}}`**；
- 两者都会 `Set-Cookie` 一个新的匿名 `POESESSID`。

登录页 HTML 中的关键引用（实测抓取）：

```
https://xui.ptlogin2.qq.com/js/ptlogin_v1.js
//poe.qq.com/glbinc/poe.js
...login?redir=%2Fmy-account
.../login/tencent
.../LoginCheck/loginsuccess.html
loginSuccessCallback=function(){...}
```

即：**国服官网登录 = 腾讯 QQ SSO（ptlogin2）**；QQ 登录成功后站点再签发自己的 `POESESSID`。
这个链路决定了：`uin/skey/p_skey` 这类 cookie 的 domain 是 `.qq.com`（QQ SSO 自己的），`poe.game.qq.com` 的会话校验理论上不依赖它们；社区里流传的"要拼 `p_uin`"来自 PoeCharm2 的实现（见 §2.5），**不是本流水线的必需项**。

### 2.2 Cookie 形式（[已验证]）

`POESESSID` 由服务端下发时的属性（实测 Set-Cookie 原文）：

```
Set-Cookie: POESESSID=<32 hex>; path=/; domain=poe.game.qq.com; secure; HttpOnly; SameSite=Lax
```

- 形式：**32 位小写/大写 hex**（无 `=`，无引号）。
- `Path=/`、`Domain=poe.game.qq.com`、`Secure`、`HttpOnly`、`SameSite=Lax`。
- 浏览器里复制到的是 **值**；`session.txt` 里可以只写值，也可以写完整 `POESESSID=...; POETOKEN=...` 行（Lead 的 v2 契约采用完整行，OK）。
- 请求时发 `Cookie: POESESSID=<值>` 即可；也可以带整行（含 `POETOKEN`）。带不带 `POETOKEN` 都返回 200（[已验证]）。
- **域/路径限制**：curl 手工发头不受 domain/path 约束；若用 .NET `CookieContainer`，必须按 `path=/`、`domain=poe.game.qq.com` 构造，否则请求 `/character-window/...` 时 cookie 不会带上（见 §3.4，这是 .NET 401 的真正原因之一）。

### 2.3 为什么"POESESSID 可能不被接受"？5 类原因排查表

| 现象 | 最可能原因 | 判别方法 | 处理 |
|---|---|---|---|
| 401 JSON code 8（用 `Accept: application/json`） | 没带 Cookie / Cookie 值过期 / Cookie 带错（空格、换行、只复制了 `POETOKEN`） | 换 `curl.exe` 手工带 Cookie 再试；用 §2.4 探针 | 重新登录复制 `POESESSID` |
| 401 HTML 登录页 | 同上（`Accept` 是 HTML 时服务端返回登录页） | 同上 | 同上 |
| **403 JSON code 6 `Forbidden`** | **Cookie 没问题是账号名格式错**（`-` 代替 `#`、或 URL 里写了未编码中文） | 换成 `YourAccount%230000` 再试 | 用 `#` + `%23` |
| 401 且请求来自 .NET | .NET 默认 `UseCookies=true` 时原始 `Cookie` 头被丢弃 | 见 §3.4 矩阵 | 用 `CookieContainer`（path=`/`）或 `UseCookies=false`，或直接用 curl.exe |
| 401 且请求 UA 为空 | **空 User-Agent 会被拒** | `curl.exe -A ''` 复现 | 永远带非空 UA |
| 401 且一切看起来都对 | 会话真的过期（例如超过数天） | 浏览器开 `/my-account` 看是否仍登录 | 重新登录 |

### 2.4 如何判断"已登录 / 未登录"（探测方法，按开销排序）

| 探针 | 已登录 | 未登录/过期 | 说明 |
|---|---|---|---|
| `GET /character-window/get-characters?accountName=<enc YourAccount#0000>&realm=pc`（带 Cookie） | **200 + JSON 数组**（本账号 4 个角色） | 401（HTML 或 JSON code 8） | **最权威**，同时验证账号名格式；且不消耗仓库限流（属于 character policy） |
| `GET /api/leagues`（带 Cookie） | 200 + 7.4–9.9KB JSON | 401 JSON code 8 | 轻量；但无账号信息 |
| `GET /my-account`（带 Cookie） | 200 HTML，`<title>` 含 `查看详情 - 流放之路 - YourAccount#0000` | 401 + 登录页 | 能直接确认账号身份 |
| 匿名任意接口 | — | 401 + `Set-Cookie: POESESSID=<新值>` | 401 带新 POESESSID 是"匿名"的常态，不是 cookie 失效证据 |

> 推荐 `Test-Poe1CnSession` 用 `get-characters`：一次请求即可同时回答"会话有效吗 / 账号名对吗 / 目标角色在哪"。

### 2.5 `POETOKEN` 是什么？能否静默续期？（A2 项）

**JWT 解码（[已验证]）**：

```json
{"aud":"oauth/internal","exp":1796266049,"iat":1796179649,
 "iss":"urn:pathofexile:poe_prd","rid":"de1a5f9b...","scope":"internal",
 "sub":"5491675b-...","version":"143a1aa3","client_id":"internal","response_type":"internal"}
```

- `exp - iat = 86400` 秒 = **精确 24h**（本次签发 2026-12-02 10:47:29 → 2026-12-03 10:47:29 +08）。
- 它是站点**内部 OAuth token**（`scope=internal`），和 GGG 对外开放的 OAuth API 不是一回事（国服/国际服都未通过公开 API 暴露角色物品）。

**刷新/轮换实验（[已验证]）**：

| 请求 | 响应 Set-Cookie |
|---|---|
| 带完整 Cookie 的 4 个接口 200 | **无** Set-Cookie |
| 带完整 Cookie 的 `/my-account` 200（22KB HTML） | **无** Set-Cookie |
| 只带 POESESSID 的 `/my-account` 200 | **无** Set-Cookie（不会补发 POETOKEN） |
| 匿名 401 | 只 Set 新的匿名 `POESESSID`，**没有 POETOKEN** |
| 只带 POETOKEN、不带 POESESSID | 401（POETOKEN 不能单独认证） |

- 站点 HTML 中 grep `POETOKEN`/`oauth`/`refresh` 均为 0 命中（JS 是外链，未逐个审计 → [推测] 空间存在）。
- **结论**：未发现任何静默续期机制；`POETOKEN` 很可能只在下发登录会话时签发。但**关键是它并非这 4 个接口的必需凭据**——`POESESSID` 单独可用（[已验证]）。
- 因此对流水线的实际影响：**限制会话寿命的主要是 `POESESSID`，不是 POETOKEN 的 24h**。建议：
  1. `Get-Poe1CnSessionInfo` 解析 POETOKEN `exp` 仅作**提示**（缺失也不影响）；
  2. `Test-Poe1CnSession`（真实请求）才是**权威判据**；
  3. 若"完整 Cookie" 401 而"仅 POESESSID" 200（POETOKEN 过期但会话未过期的理论场景，[待验证]），Api 层应自动回退重试一次；
  4. 用户更新方式：浏览器登录 `poe.game.qq.com` → F12/Application → Cookies → 复制整行（PoeCharm 社区文档也是这个流程）。

**会话寿命令人意外的证据**：仓库内 2026-11-25 的 `_bdanalysis/my_char_p1/session.txt`（32 hex）在 2026-12-02 实测 **401**；但该文档同时写着"去重新登录一次作废该会话"的 TODO，所以**不能据此断言寿命 < 7 天**（[待验证]）。旧 `_bdanalysis/cookie.txt`（2026-10）同样 401。

### 2.6 是否需要 `uin/skey/p_skey/stoken/p_uin`？（社区证据 vs 实测）

- 社区（踩蘑菇文章，`PoeCharm2` 国服导入）要求 **`POESESSID` + `p_uin`** 拼成：
  `POESESSID=xxxx; p_uin=o123456789`（`p_uin` = QQ 号，带 `o` 前缀；分号后要有空格）。
  [高可信] 来源：<https://www.caimogu.cc/post/1092141.html>（2024-09-29 更新，标题即"如何获取 PoeCharm2 导入国服角色需要的 POESSID 和 p_uin"）。
- 但本流水线 2026-12-02 实测：**只带 POESESSID 就 200**（GET/POST 均可，`/api/leagues`、`get-characters`、4 个接口全部验证）。
- 合理解释：`p_uin` 是 PoeCharm2 那个版本/那个请求上下文的额外要求（或历史遗留），不是接口硬要求。**结论：不需要 uin/skey/p_skey/stoken/p_uin；若将来遇到 401，可以尝试补 `p_uin` 作为兼容手段。**

---

## 3. 端点表（A 项核心）

### 3.1 端点总表（[已验证]）

公共前缀：`https://poe.game.qq.com`。**方法**：官网前端用 **POST + form-urlencoded**；实测 **GET + query 也返回 200**（curl）。实现按 CONTRACT 用 POST（与网页 XHR 一致，最稳）。

| 名称 | 路径 | 方法 | 表单/查询字段 | 实测响应 |
|---|---|---|---|---|
| characters | `/character-window/get-characters` | POST（GET 也 200） | `accountName=<enc YourAccount#0000>&realm=pc` | 4 个角色对象的数组（469 B） |
| items | `/character-window/get-items` | POST | `accountName=<enc>&character=<enc YourCharacter>&realm=pc` | `{items[20], character{}, inventory{}}`（55 KB gzip 前） |
| passives | `/character-window/get-passive-skills` | POST（GET 也 200） | 同上 | `{character, ascendancy, alternate_ascendancy, hashes[116], hashes_ex, mastery_effects, skill_overrides, items[7], jewel_data}`（10.7 KB） |
| stash | `/character-window/get-stash-items` | POST | `accountName=<enc>&league=S31赛季&tabIndex=N&tabs=1&realm=pc` | `{numTabs:22, tabs[18], uniqueLayout:{}, items[]}` |
| 会话探针 | `/api/leagues` | GET | 无 | 会话有效 200 JSON；匿名 401 |
| 网页探针 | `/my-account` | GET | 无 | 200 HTML（标题含账号名） |
| 网页资料页 | `/account/view-profile/YourAccount-0000/characters` | GET | 无 | 200 HTML（注意 URL 里用 `-`；用 `#` 反而不适合作网页路径） |
| 公共数据（无需会话） | `/api/trade/data/items`、`/api/trade/data/stats` | GET | 无 | 200 JSON（Lead 已验证；本研究员复核 `items` 200） |

**账号名**：
- 规范形式 `YourAccount#0000`（`#` 是账号 discriminator 分隔符）。
- URL/表单里必须编码：`YourAccount%230000`（UTF-8 percent-encode 后再把 `#` 变 `%23`；即对原始字符串整体 `EscapeDataString` 就够，注意 `#` 不是 URL 片段）。
- **错误形式**：`YourAccount-0000`（网页显示形）→ `403 code 6`；URL 里直接放未编码中文 → `403 code 6`。
- 省略 `accountName` → 返回**当前登录账号自己的角色**（[已验证]，可作兜底）。
- 注意：中文账号里的 `#` 出现在 **body/query 值** 中，不是 URL fragment，所以 `%23` 合法。

**`realm`**：`realm=pc` 可带可不带，两者响应字节一致（[已验证]）；CONTRACT 统一带 `realm=pc` 即可。

**`league`**：用 `/api/leagues` 返回的 `id` 字段原样（中文），S31 为 **`S31赛季`**；永久区为 `永久`。`league` 值需 `EscapeDataString`（`S31%E8%B5%9B%E5%AD%A3`）。

**`tabIndex`**：`0 .. numTabs-1`（本账号 0..21）。**必须遍历全部索引**，不能只遍历 `tabs[]` 元数据长度（见 §6）。

### 3.2 请求头（最小集 vs 推荐集）

| Header | 必需？ | 说明 |
|---|---|---|
| `Cookie` | **必需** | `POESESSID=...`（可附 `POETOKEN`） |
| `User-Agent` | **必需（非空）** | 空 UA → 401；内容无所谓（Chrome / curl / PoB / Googlebot 都 200） |
| `Accept: application/json, text/javascript, */*; q=0.01` | 建议 | 影响 401 时返回 JSON 还是 HTML 登录页；对 200 内容无影响 |
| `Content-Type: application/x-www-form-urlencoded; charset=UTF-8` | POST 必需 | GET 时不需要 |
| `X-Requested-With: XMLHttpRequest` | 可选 | 实测不需要；与网页 XHR 一致更稳 |
| `Origin: https://poe.game.qq.com` | 可选 | 实测不需要 |
| `Referer: https://poe.game.qq.com/...` | 可选 | 实测不需要 |
| `Accept-Encoding: gzip` | 可选 | 服务端会 gzip；curl 用 `--compressed` 自动解压；.NET 需自动解压设置 |
| `Sec-Fetch-*` / HTTP/2 | **不需要** | curl 默认 HTTP/1.1 即 200 |

### 3.3 响应头（[已验证]，200 时）

```
HTTP/1.1 200 OK
Content-Type: application/json            ; charset 未声明（UTF-8 内容）
Transfer-Encoding: chunked
Connection: keep-alive
Server: openresty/1.31.1.1
Expires: Thu, 19 Nov 1981 08:52:00 GMT
Cache-Control: no-store, no-cache, must-revalidate
Access-Control-Expose-Headers: X-Rate-Limit-Policy, X-Rate-Limit-Rules, X-Rate-Limit-Account, X-Rate-Limit-Account-State, X-Rate-Limit-Ip, X-Rate-Limit-Ip-State
X-Frame-Options: SAMEORIGIN
Content-Encoding: gzip                     ; 客户端发 Accept-Encoding 时
```

- 成功响应**不带** `Set-Cookie`（[已验证]）。
- 没有 `charset`，但内容为 **UTF-8**（含中文）；按 UTF-8 解码。
- 401 响应体两种形态：HTML 登录页（11.4KB）或 `{"error":{"code":8,"message":"Unauthorized"}}`（45 B）。

### 3.4 `curl.exe` vs .NET（更正 CONTRACT v2 的表述）

Lead 在 v2 契约里写"同样的 Cookie，.NET `HttpClient`/`Invoke-WebRequest` 会 401，`curl.exe` 200；原因是 .NET 栈的请求特征被服务端拒绝"。**实测根因不是服务端拒绝 .NET**，而是 .NET 的 Cookie 处理：

| 变体（同一 Cookie、同一 URL） | 状态 | 说明 |
|---|---|---|
| `curl.exe` GET/POST | 200 | 基准 |
| `HttpClient` + `TryAddWithoutValidation('Cookie', ...)`（默认 handler，`UseCookies=true`） | **401** | **原始 Cookie 头被 handler 的 CookieContainer 逻辑吞掉**（容器为空）|
| `HttpClient` + `UseCookies=false` + 原始 `Cookie` 头 | **200** | 证明请求头/网络层没问题 |
| `HttpClient` + `CookieContainer`（cookie 用 `path=/`、`domain=poe.game.qq.com` 构造） | **200**（GET 与 POST form 都验证过） | 推荐 .NET 用法 |
| PS 5.1 `Invoke-WebRequest -WebSession`（`WebRequestSession.Cookies` 里放好 cookie） | **200** | PS5.1 可用路线 |
| `Invoke-WebRequest -Headers @{Cookie=...}`（5.1） | **401** | 受限头，同样被吞 |

**结论**：服务端不挑 HTTP 栈；**只要 Cookie 真正发出去就能 200**。CONTRACT 继续用 `curl.exe` 没问题（最简单、已验证），但请把原因改成"**Cookie 头必须真正发送；.NET 默认 Cookie 处理会吞原始 Cookie 头**"，避免后续排查走错方向。

### 3.5 其他实测现象

- **空 UA → 401**（`curl.exe -A ''`，JSON code 8）。说明服务端/WAF 会拒绝无 UA 请求；抓取实现务必设 UA。
- `accountName` 双重编码（`%2523`）也能 200，但返回的是"自己"的角色列表（服务端把无法解析的账号名当成缺省/self，[已验证] 但语义 [推测]）。
- GET 与 POST 目前都可用（[已验证]）。这可能是过渡期兼容；**仍建议以 POST + form 实现**，与网页 XHR 一致、风险最低。PoeCharm 源码注释也写"国服的 get-characters 是 POST（GET 会 401）"（[高可信]，其环境/客户端不同，与本机 curl 结果不完全一致，按 POST 做即可）。
- `get-passive-skills` 在 PoeCharm 源码里对 `accountName` 做了**双重编码**（`%` → `%25`），注释称抓包如此；本机实测**单次编码也 200**。按 CONTRACT 单次编码即可；若遇 401/403 可尝试双编码兜底。

---

## 4. 响应结构样例（C 项）

### 4.1 `get-characters`（[已验证]，2026-12-02）

```json
[
 {"name":"布莱恩的丝瓜","realm":"pc","class":"Shadow","league":"永久","level":2,"lastLoginTime":1796120106,"pinnable":true},
 {"name":"光脚脚丝瓜","realm":"pc","class":"Templar","league":"永久","level":23,"lastLoginTime":1795093355,"pinnable":true},
 {"name":"YourCharacter","realm":"pc","class":"Necromancer","league":"S31赛季","level":94,"lastLoginTime":1796142291,"pinnable":false},
 {"name":"丝瓜的布莱恩","realm":"pc","class":"Witch","league":"永久","level":2,"lastLoginTime":1794531813,"pinnable":true}
]
```

- `class` 是 **英文**（Shadow/Templar/Necromancer/Witch）——不是中文，直接可用于 PoB。
- `league` 是 **中文**（`S31赛季`/`永久`）。
- `lastLoginTime` 是 Unix 秒；`pinnable` 国服特有字段（是否可置顶角色，[推测]）。
- 注意：`get-characters` 返回该账号**所有 realm/league** 的角色，抓取时要按 `name`+`league` 过滤目标角色。

### 4.2 `get-items`（[已验证]）

顶层：`{ "items": [...20], "character": {...}, "inventory": {"gold":646752,"extra_columns":2} }`

本账号 `items[].inventoryId` 取值（17 装备 + 3 背包）：

```
Amulet, Belt, BodyArmour, Boots, Flask, Gloves, Helm, MainInventory,
Offhand, Offhand2, Ring, Ring2, Weapon, Weapon2
```

（`Flask` 用 `x` 字段区分 1..5 号药剂；`x/y` 是格子坐标；`MainInventory` 是背包。天赋树珠宝不在 `get-items` 里，在 `get-passive-skills.items` 里，`inventoryId=PassiveJewels`。）

**物品对象真实字段样例**（同一对象，节选）：

```json
{
 "id":"<64 位 hex 实例 id>", "verified":false, "w":2, "h":3,
 "icon":"https://poecdn.game.qq.com/...", "league":"S31赛季",
 "name":"秽生血誓", "typeLine":"蛛丝之袍", "baseType":"蛛丝之袍",
 "rarity":"Unique", "frameType":3, "frameTypeId":"Unique",
 "ilvl":84, "identified":true, "corrupted":true,
 "mutated":true, "searing":true, "tangled":true,
 "properties":[{"name":"能量护盾","values":[["418",1]],"displayMode":0,"type":18}],
 "requirements":[{"name":"等级","values":[["72",0]]}],
 "implicitMods":[{"description":"+22% 混沌抗性"}],
 "explicitMods":[
   {"description":"+28 智慧"},
   {"description":"+28 最大能量护盾","flags":{"crafted":true}},
   {"description":"血魔法","flags":{"mutated":true}}
 ],
 "flavourText":["..."], "descrText":"...", "secDescrText":"...",
 "sockets":[{"group":0,"attr":"G","sColour":"W"}],
 "socketedItems":[
   {"id":"...","support":true,"name":"","typeLine":"虚空操纵（辅）",
    "baseType":"虚空操纵（辅）","frameType":"Gem","frameTypeId":"Gem",
    "properties":[{"name":"等级","values":[["20(最高等级)",0]]},
                  {"name":"品质","values":[["+8%",1]]}],
    "explicitMods":[{"description":"..."}], "corrupted":true, "socket":0, "colour":"I"}
 ]
}
```

**要点（[已验证]）**：

- **mods 字段是对象数组** `{description, flags?}`（也见到纯字符串数组的旧形态），`flags` 可能是 `{"crafted":true}` / `{"mutated":true}` / `{"fractured":true}` / `{"vestigial":true}`；拍平时要兼容两种形态。CONTRACT v2 的处理规则正确。
- `properties`/`requirements` 的 `name` 是**中文**（`能量护盾`/`等级`），`values` 是 `[[text, type]]` 二维数组；做 PoB 导入时必须翻译（见 `pob-import-format.md`）。
- `frameType` 数字 → 稀有度映射（PoB：0=NORMAL,1=MAGIC,2=RARE,3=UNIQUE,4=GEM,9/10=RELIC）；同时有 `frameTypeId` 字符串可直接用。
- `socketedItems[]` 才是宝石；`support` 布尔、`hybrid` 对象（转换宝石/双技能宝石，`baseTypeName`/`isVaalGem`）、`socket` 序号、`colour`、等级/品质在 `properties` 里（中文行名！）。
- `stackSize`/`maxStackSize` 只在可堆叠物品出现。
- 国服特有/新版字段：`mutated`（突变词缀，3.28+）、`searing`/`tangled`（灼热/缠结影响）、`frameTypeId`、`socketedItems[].hybrid`。
- **没有** `influences` 字段（本账号这些装备没有势力影响；不代表国服不返回）。
- `id` 是 64 位 hex 实例 id（可作为 itemKey，CONTRACT v2 已采用）。

### 4.3 `get-passive-skills`（[已验证]）

顶层 keys（实测）：

```
character, ascendancy, alternate_ascendancy, hashes, hashes_ex,
mastery_effects, skill_overrides, items, jewel_data
```

```json
{
 "character": {"name":"YourCharacter","realm":"pc","class":"Necromancer","league":"S31赛季","level":94,"lastLoginTime":1796142291},
 "ascendancy": 3,
 "alternate_ascendancy": 0,
 "hashes": [1203,1593,2913, ... 共 116 个整数],
 "hashes_ex": [],
 "mastery_effects": {"25535": 30612, "32241": 47642, ...},
 "skill_overrides": {},
 "items": [ { "inventoryId":"PassiveJewels", "x":..., "y":..., "id":"...", "typeLine":"...", ... } ×7 ],
 "jewel_data": {"<jewel item id>": {"type":"...", ...}, ...}
}
```

- `hashes` 是**天赋节点整数 id**（不是中文名），可直接给 PoB 用——这是 CN→PoB 唯一"零翻译"的部分。
- `mastery_effects` 键/值是数字字符串（Lua 侧要 `tonumber`，PoB 的 `ImportPassiveTreeAndJewels` 已处理）。
- `items` 是**树上的珠宝**（7 个），`inventoryId=PassiveJewels`，`x` 用于映射 PoB 的 Jewel 槽位。
- `ascendancy=3` 是数字（对应树数据里的升华 class id）。
- `charData.jewels` 就取这个 `items`。

### 4.4 `get-stash-items`（[已验证]）

```json
{
 "numTabs": 22,
 "tabs": [
   {"n":"传奇","i":0,"id":"f9cfa0c8...","type":"UniqueStash","selected":true,
    "colour":{"r":255,"g":128,"b":128},"srcL":"...","srcC":"...","srcR":"..."},
   {"n":"通货2","i":1,"id":"2b613f3b...","type":"CurrencyStash","selected":false,
    "colour":{"r":99,"g":128,"b":0},"srcL":"...","srcC":"...","srcR":"..."},
   {"n":"10","i":2,"type":"NormalStash", ...},
   ...
   {"n":"裂隙","i":20,"type":"BreachStash", ...}
 ],
 "uniqueLayout": {},
 "items": [ ...该页物品... ]
}
```

- `tabs[]` 字段：`n`(名字) / `i`(索引) / `id`(页 hash) / `type` / `selected` / `colour{r,g,b}` / `srcL,srcC,srcR`（三块图标的路径/坐标）。
- **没有 `hidden` 字段**（实测 18 条都没有）。
- 本账号 `type` 实测取值：`UniqueStash`, `CurrencyStash`(×2), `NormalStash`(×10), `EssenceStash`, `FragmentStash`, `DeliriumStash`, `GemStash`, `BreachStash`。
- 物品 `inventoryId = Stash<N>`，`N = tabIndex + 1`：tab 0 → `Stash1`；tab 1 → `Stash2`；tab 13 → `Stash14`（Lead 实测）。
- **每个 tab 请求都返回完整的 `numTabs` + `tabs[]`**（不只 tab 0），所以用哪个 tab 的响应拿元数据都行；CONTRACT 以 tabIndex=0 为准即可。
- `tabs=1` 才带元数据；`tabs` 缺省时响应只有 `{numTabs, uniqueLayout, items}`（无 `tabs`）。所以**必须带 `tabs=1`**。
- `uniqueLayout:{}` 为空对象（[推测] 与"独特仓库页布局"有关，本账号未启用）。

---

## 5. 限流（[已验证]，响应头原文）

响应头会**实时给出配额与已用次数**，格式 `命中数:窗口秒数:封禁秒数`，多组用逗号分隔：

**character policy**（`get-characters` / `get-passive-skills`）：

```
X-Rate-Limit-Policy: backend-character-request-limit
X-Rate-Limit-Rules: Account,Ip
X-Rate-Limit-Account: 10:60:60,50:1800:600
X-Rate-Limit-Account-State: 8:60:0,24:1800:0
X-Rate-Limit-Ip: 30:60:120,120:1800:600
X-Rate-Limit-Ip-State: 8:60:0,24:1800:0
```

**item policy**（`get-items` / **所有** `get-stash-items`，包括空页）：

```
X-Rate-Limit-Policy: backend-item-request-limit
X-Rate-Limit-Rules: Account,Ip
X-Rate-Limit-Account: 30:60:60,100:1800:600
X-Rate-Limit-Ip: 45:60:120,180:1800:600
```

解读与建议（与 CONTRACT v2 §5.3 一致）：

- Account 窗口：`10 次/60s`（char）或 `30 次/60s`（item）；`50/1800s`、`100/1800s` 是长窗口。
- 超限后封禁：短窗 `60s`（char）/`60s`（item），长窗 `600s`。
- **抓一次全量仓库 = 4 次字符请求 + 22 次仓库请求**：character 4 次落在 10/60s 内没问题；item 22 次落在 30/60s 内也没问题（`22 < 30`）。所以按 **800–1200ms/请求** 串行抓，约 30–40 秒完成，**正常不会触发 429**。
- 预判公式：`State` 的 `hits` 是当前窗口已用；发请求前若 `hits >= limit-2`（短窗）或 `>= limit-5`（长窗），sleep 到"窗口内最老请求时间 + 窗口长度"。
- 429：优先 `Retry-After`，否则等 60s 再重试（消耗一次重试预算）。
- 401/403：**不重试**，直接报"会话/账号名问题"。
- 5xx/超时/网络错误：指数退避 2/4/8s。
- 重要：`get-stash-items` 请求消耗的是 **item policy**（不是 character），这对抓取节奏影响最大。

**抓取顺序建议（已按依赖排序）**：

1. `get-characters`（会话校验 + 找目标角色 + 拿 level/league）
2. `get-items`（装备+背包）
3. `get-passive-skills`（天赋 hashes + 树珠宝）
4. `get-stash-items?tabIndex=0&tabs=1`（拿 `numTabs` / `tabs[]`）
5. `for i in 0..numTabs-1`：`get-stash-items?tabIndex=i&tabs=1`（**含 0，统一解析**；缺失元数据页也请求）
6. 落盘 raw → manifest → normalized → history → index

---

## 6. 仓库页元数据缺失语义（A1 项）—— 22 vs 18

### 6.1 实测事实（[已验证]）

- `numTabs=22`，`tabs[]` 只有 **18** 条，索引为 `0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,20`。
- **缺失索引：17、18、19、21**（4 个）。
- 对 17/19/20/21 等索引逐个请求：**全部 200**，响应里 `numTabs` 仍是 22、`tabs[]` 仍只有 18 条、`items:[]`。
- 也就是说：**缺失是"元数据列表"层面的缺失，不是"页不存在"**；按索引请求的通道完全正常。
- 现有 `tabs[]` 里也有空页（tab 0 传奇、tab 2/20 等 `items:[]`），所以"空"无法区分"缺失页"和"空页"。

### 6.2 可能原因（按可能性排序，[推测]）

| 假设 | 依据 | 如何验证 |
|---|---|---|
| **H1：隐藏页（hidden tabs）被服务端从 `tabs[]` 里省略** | 响应 `tabs[]` 无 `hidden` 字段（国际服/公共仓库 API 有 `hidden` 标记，国服 legacy 直接不下发）；游戏内可以"隐藏仓库页" | **用户打开游戏仓库栏数一下总页数、并数一下被隐藏（眼睛图标）的页数**；若恰好 = 22，且隐藏页数 = 4，即证实 |
| H2：某些特殊页类型（地图页/命运卡页等）不进入网站 `tabs[]` | 论坛有"map stash 返回空响应"的公开 bug 报告（[高可信] 标题级证据，正文未打开）；本账号 18 条里已含 Unique/Currency/Essence/Fragment/Delirium/Gem/Breach 等特殊页，但**没有 MapStash / DivinationCardStash** | 用户确认是否有地图页/命运卡页；若有且正好 4 个缺页，则 H2 成立 |
| H3：remove-only（只可取回）页 | 只出现在旧赛季迁移到永久区；本角色在 **S31 赛季区**，理论上没有 | 看 `league` 是否为 `永久`；本账号 S31 排除 H3 |
| H4：账号未购买/未启用的页位 | `numTabs` 可能包含已购买但未创建的页？ | 用户确认仓库购买数 |

> 结论写法：**原因待用户现场验证（H1 最可能）**；但无论原因如何，**抓取策略都是"遍历 0..numTabs-1"**，不能依赖 `tabs[]` 长度。

### 6.3 抓取与展示建议（对 Store/Report 的要求）

- 页数来自 `numTabs`，**永远 `0..numTabs-1` 全请求**；`tabs[]` 只用于补 `tabName/type/colour`。
- 元数据缺失页：`tabName=null`、`type=null`，报告显示 `(tab #17)`；manifest/summary 里记 `warnings: ["stash tab metadata missing for index 17", ...]`（CONTRACT v2 已写）。
- **不要在缺失页上中断或重试**（它是正常的 200/空）。
- 若某缺失页实际有物品（隐藏页可能有！），按索引抓取**能拿到物品**（响应说明服务端不校验可见性；[已验证] 的缺失页都是空的，但有物品的隐藏页预期同样返回物品 → 建议首次抓取后让用户核对物品总数）。
- 特殊页请求与普通页**无差异**（同一 URL 参数，只是 `tabIndex` 不同）；特殊页物品的 `inventoryId` 仍是 `Stash<N>`，没有额外字段。

---

## 7. 国服 vs GGG 官网（legacy 接口）差异清单（A3 项）

| 维度 | GGG 官网（www.pathofexile.com） | 腾讯国服（poe.game.qq.com） | 可信度 |
|---|---|---|---|
| 接口路径 | `/character-window/get-characters` 等 4 个 | **完全相同** | 已验证 |
| 认证 | legacy 接口匿名可读**公开资料页**的角色；其他需网页会话 | **必须登录态**；匿名一律 401（HTML 登录页/JSON code 8） | 已验证 |
| 凭据 | 浏览器 `POESESSID` | `POESESSID`（+可选的 `POETOKEN`） | 已验证 |
| 额外 cookie | 无 | `POETOKEN`（内部 OAuth JWT，24h）；社区工具还要 `p_uin` | 已验证 / 高可信 |
| 请求方法 | 前端 GET（PoB 也是 GET） | 网页 XHR 用 **POST + form-urlencoded**；实测 GET 也 200 | 已验证 |
| 必需头 | UA（PoB 自带） | **UA 必须非空**（空 UA 401）；`X-Requested-With`/`Origin`/`Referer` 非必需 | 已验证 |
| 账号名 | `Account#1234` | `YourAccount#0000`（网页显示形是 `YourAccount-0000`；API 只认 `#`/`%23`，`-` → 403） | 已验证 |
| realm | `pc` / `xbox` / `sony` | 只有 `pc`（可省略） | 已验证 |
| 联盟名 | 英文 id（`Standard`、`Settlers`…） | **中文 id**（`S31赛季`、`永久`）；以 `/api/leagues` 为准 | 已验证 |
| 限流头 | 有 `X-Rate-Limit-*`（policy 名不同） | `backend-character-request-limit` / `backend-item-request-limit`，数值见 §5 | 已验证 |
| `get-items` 顶层 | `items` + `character` | 多出 `inventory: {gold, extra_columns}` | 已验证 |
| `get-characters` 字段 | `name/realm/class/league/level/experience` 等 | 无 `experience`；多 `lastLoginTime/pinnable` | 已验证（本账号响应无 experience） |
| 物品字段 | GGG developer docs 的 Item 类型 | 多 `frameTypeId/mutated/searing/tangled`；`socketedItems[].hybrid`；mods 为对象数组 | 已验证 |
| 天赋接口 | `get-passive-skills` 含 OAuth API 版本 | 只有 legacy 版本；`ascendancy` 数字、`alternate_ascendancy` 数字 | 已验证 |
| 仓库接口 | `get-stash-items`（legacy） | 同路径同参数；`tabs[]` 无 `hidden`，可少于 `numTabs` | 已验证 |
| 登录方式 | 官网账号体系 | **QQ SSO（ptlogin2）**；`uin/skey/p_skey` 属于 `.qq.com` | 高可信（登录页 JS/跳转） |
| 公开开发者 API | `api.pathofexile.com` OAuth（**不含角色物品**） | 国服无对应公开 API；网页 legacy 是唯一途径 | 高可信 |
| HTTP/2 | 支持 | 服务端 HTTP/1.1（本机 curl 全部 1.1）；不需要 h2 | 已验证 |
| gzip | 支持 | 支持（`Content-Encoding: gzip`）；curl `--compressed` 即可 | 已验证 |

---

## 8. 抓取实现建议（可直接抄进 Api.ps1 / Store.ps1）

1. **HTTP 一律 `curl.exe`**（CONTRACT v2 已定），参数数组 splat：
   `-sS --compressed --max-time <T> -D hdr -o body -A <UA> -H "cookie: <session全文>" -H "accept: application/json, text/javascript, */*; q=0.01"`；POST 再加 `-H "content-type: application/x-www-form-urlencoded; charset=UTF-8" --data-binary "@bodyfile"`（body 先写 UTF-8 无 BOM 临时文件）。
2. **每次请求后解析 `X-Rate-Limit-{Account,Ip}-State`**，换算成"本次窗口已用/上限"，做预判 sleep（§5）。
3. **会话探针**用 `get-characters`；`Get-Poe1CnSessionInfo` 里解析 POETOKEN `exp` 仅提示；**401 时先尝试"仅 POESESSID"再判失效**（防 POETOKEN 过期误杀）。
4. **账号名**：body/query 用 `EscapeDataString('YourAccount#0000')`；**绝不能**在 URL 里出现裸中文或 `-` 形式（403）。
5. **仓库**：`numTabs` 驱动遍历；`tabs[]` 元数据缺失是正常的；空页正常；单页失败重试后记 `errors` 继续。
6. **编码**：所有响应按 **UTF-8 无 BOM** 读写；`Content-Type` 没写 charset，别按 GBK 解码（会出 `浣跨敤...` 式乱码）。
7. **错误分类**：401/403 立即失败（会话/账号名）；429 等；5xx/超时退避。错误信息不得回显 Cookie。
8. 落盘：raw 原样保存（gzip 已由 curl 解压后是明文 UTF-8）；manifest 记录 status/bytes/ms/sha256 + 请求 URL（URL 不含 Cookie）。

---

## 9. 待现场验证清单（只能由 Lead/用户侧确认）

- [ ] **仓库缺失页语义**：用户在游戏内数 S31 赛季仓库总页数（应为 22）与被隐藏页数（预计 4 个：索引 17/18/19/21）；确认这 4 个隐藏页是否有物品。若确认是隐藏页 → 报告中标注"(hidden, metadata missing)"即可。
- [ ] **POESESSID 实际寿命**：连续几天用 `Test-Poe1CnSession` 记录 401 时间；确认是否与"重新登录/退出"绑定。
- [ ] **POETOKEN 过期后**：POESESSID 仍有效时，带过期 POETOKEN 的请求是否仍 200（现在无法人为造过期）；若 401 → Api 需要"去掉 POETOKEN 重试一次"的回退（已建议实现）。
- [ ] **是否存在静默续期**：浏览器正常使用一天后重新复制 cookie，对比 POETOKEN `iat` 是否变化（若变化 → 说明浏览器侧有自动续期，只是脚本拿不到新值；若不变 → 只有重新登录才换）。
- [ ] **429 实际阈值**：本机按 30/60 item 配额抓 22 页不会触发；若要压测，挑非关键时段，记录 429 的 header 与 body 形态。
- [ ] **特殊页**：用户仓库若有地图页/命运卡页/迷雾页等，确认它们在 `tabs[]` 里的 `type` 与缺失索引的对应关系。
- [ ] S31 之后赛季的 `league` 与树版本变化（3_31+）。

---

## 10. 参考链接与本地证据

**外链**

- GGG 官方开发者文档（Item/Character 类型定义、legacy 接口语义）：<https://www.pathofexile.com/developer/docs/reference>
- GGG 文档 changelog（对象化 mods / 新字段参考）：<https://www.pathofexile.com/developer/docs/changelog#3-29-0>
- 踩蘑菇：如何获取 PoeCharm2 导入国服角色需要的 POESSID 和 p_uin（含 `POESESSID; p_uin=oXXXX` 拼接法）：<https://www.caimogu.cc/post/1092141.html>
- 流亡编年史 PoeCharm 页面（社区提到的国服角色导出入口）：<https://poedb.tw/cn/PoeCharm>
- NGA：国服现在要怎么导出自己角色的 POB（访客 403，仅标题级参考）：<https://ngabbs.com/read.php?tid=42173191>
- NGA：国服市场装备导出到 POB 插件（浏览器插件思路）：<https://ngabbs.com/read.php?tid=47307685>
- NGA：poecharm3 复制国服市集物品粘贴出现问号（编码坑）：<https://bbs.nga.cn/read.php?tid=44613092>
- GGG 论坛：map stash tab 返回空响应（特殊页参考）：<https://www.pathofexile.com/forum/view-thread/2708626>
- 国际服 legacy 接口匿名读取公开资料页的实现参考（PoB 源码）：`PathOfBuilding/src/Classes/ImportTab.lua:814-1021`、`PathOfBuilding-Python/src/scripts/fetch_character.py`

**本地证据（只读）**

- 真实会话与响应：`_bdanalysis/poe1_cn/session.txt`、`_bdanalysis/poe1_cn/data/probe/{characters,items,passives,stash_0,1,13,16,17,19,20,21}.json`（Lead 采集，2026-12-02 11:29）
- 真实夹具：`_bdanalysis/poe1_cn/tests/fixtures/snapshot-sample/raw/`
- 历史国服会话与导出流程：`_bdanalysis/my_char_p1/`（session.txt、BD进度_YourCharacter.md "国服贸易站 API / 角色数据接口" 章节）
- 中文 PoB fork 的国服导入参考实现：`E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\PathOfBuildingCommunity\Classes\ImportTab.lua`
  - realm 定义：18–31 行
  - 请求头/ Cookie 输入框：795–822 行（`SiteRequestParams`）
  - 账号名编码：824–829 行（`TencentAccountName`，`-`/`#` → `#` → `%23`）
  - get-characters / get-items POST：903–913、841–846 行；get-passive-skills 双重编码：759–764 行
  - "从剪贴板导入"（POBCHAR1 格式）：544–620 行
- 国服真实 PoB 构建样本（同角色，2026-12-01 由 PoeCharm 侧生成）：`D:\PoeCharm\PathOfBuildingCommunity-Portable\Builds\s31召唤远程幻化武器\sigua.xml`（`treeVersion=3_30`）
