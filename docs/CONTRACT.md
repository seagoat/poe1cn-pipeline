# PoE1 国服数据流水线 · 接口契约 v2（Lead 维护，已用真实数据校准）

> v2 变更：真实登录态已打通，HTTP 改为 curl.exe；POST + POETOKEN；真实响应结构；itemKey 用实例 id；限流头；仓库页元数据缺失语义。**团队成员请以本文件为准重新阅读。**

## 0. 目标

把 PoE1 腾讯国服（`https://poe.game.qq.com`）的角色全量数据抓下来，落成本地快照 + 历史记录，支持定期更新、查询、HTML 报告，并为二期 PoB 导入提供数据。

- 账号规范名：`YourAccount#0000`（注意不是 `-`；body 里 `#` 编码 `%23`；网页 URL 展示形是 `YourAccount-0000`）
- 角色：`YourCharacter`，S31 赛季，Necromancer，94 级（实测）
- 认证：完整 Cookie 行，含 `POESESSID` + `POETOKEN`（JWT，24h 过期），放 `_bdanalysis/poe1_cn/session.txt`。

## 1. 目录与所有权

根目录：`E:\worksrc\PathOfBuildingCommunity\_bdanalysis\poe1_cn`

| 路径 | 所有者 | 说明 |
|---|---|---|
| `docs/CONTRACT.md`、`docs/research-cn-endpoints.md`、`docs/pob-import-format.md` | Lead / 研究员 | 契约、调研 |
| `PoE1CN.ps1` | Lead | CLI 入口（fetch/watch/report/query/history/list/diff/validate/clean/pob） |
| `config.json` | Lead | 运行配置 |
| `session.txt` | 用户 | 完整 Cookie 行（一行） |
| `lib/Util.ps1` | Lead | 通用工具（日志/JSON/哈希/URL 编码/容错取属性） |
| `lib/Api.ps1` | 抓取开发 | HTTP(curl.exe) + 端点封装 + 会话信息/限流 |
| `lib/Store.ps1` | 抓取开发 | 快照/规范化/索引/历史/保留/比较 |
| `lib/Report.ps1` | 报告开发 | HTML 报告 |
| `lib/Query.ps1` | 报告开发 | 查询/历史检索 |
| `lib/PoB.ps1` | 二期 | PoB 导出 |
| `tests/fetcher/`、`tests/report/`、`tests/pob/` | 各自模块 | 离线自测脚本 |
| `tests/fixtures/` | Lead | 离线样例（真实数据） |
| `data/`、`reports/`、`logs/` | 运行时生成 | 不手工编辑 |

**禁止**修改别人的文件、禁止改 `PathOfBuilding/` 仓库、禁止写 `_bdanalysis/` 之外。需要改契约/Util/fixtures 时给 Lead 发消息，由 Lead 改。

## 2. 硬性编码要求

1. **所有 `.ps1` 必须是纯 ASCII**（中文只允许出现在 JSON / HTML / MD 文件里）。PS 5.1 对无 BOM 的 UTF-8 脚本按 ANSI 读，中文会烂。
2. PowerShell 5.1 与 PowerShell 7 双兼容：禁用 `??`、`?.`、三元 `? :`、`-AsHashtable`、`ConvertFrom-Json -Depth`；不用 `using namespace`。
3. **HTTP 必须用 `curl.exe`**（Windows 自带；实现里用 `Get-Command curl.exe -ErrorAction SilentlyContinue` 检测并给出明确错误）。
   - 已验证：用 `curl.exe` 稳定 200。.NET 默认 cookie 容器（`HttpClientHandler.UseCookies=true` / `Invoke-WebRequest -Headers @{Cookie=...}`）会吞掉或改写原始 Cookie 头，实测导致 401；若一定要用 .NET，必须 `UseCookies=false` 并手工写 Cookie 头。本项目统一用 curl.exe，简单可靠。
   - 实现方式：POST body 先写入 UTF-8 临时文件（无 BOM），`curl.exe` 用 `--data-binary "@bodyfile"`；响应 `-o bodyfile`，响应头 `-D hdrfile`；`-w "%{http_code} %{time_total}"` 取状态/耗时；`-sS --compressed --max-time <TimeoutSec>`；所有参数用 PowerShell 数组 splat（`& curl.exe @args`），不要走 cmd 拼接，避免引号/中文编码问题。
   - 读响应体：`[IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)`。
4. 写 JSON 文件统一 `[IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))`，**无 BOM**；读用 ReadAllText + UTF8。
5. 时间：本地时区 `Asia/Shanghai`；ISO `yyyy-MM-ddTHH:mm:sszzz`；snapshotId `yyyyMMdd-HHmmss`。
6. 不打印/不落盘敏感信息：Cookie 值绝不进日志、报告、异常消息。

## 3. 配置文件 `config.json`

必填只有 `baseUrl` 与 `sessionFile`。

`accountName` / `characterName` **不是输入，是事实**：session.txt 里的 cookie 只属于一个账号，
`GET /api/profile` 会返回它（`{"uuid":…,"name":"布萊恩#5012"}`），`validate`/`fetch` 每次运行
先用 `Resolve-CnAccountFromProfile` 解析并覆盖 config 里的值，所以：

- 不写 `accountName` 也能跑；
- 写了但和 cookie 不一致 → 以 profile 为准（配置项降级为“多账号覆盖”）；
- **不要手打这个名字**。国服账号名可能是繁体（`布萊恩#5012`），角色名却是简体
  （`布莱恩的丝瓜`），错一个字符 `get-characters` 就回 403，而报错文案看起来像会话失效。

```json
{
  "baseUrl": "https://poe.game.qq.com",
  "accountName": "",
  "characterName": "YourCharacter",
  "league": "S31赛季",
  "realm": "pc",
  "sessionFile": "session.txt",
  "requestDelayMs": 800,
  "maxRetries": 3,
  "timeoutSec": 40,
  "maxSnapshots": 60,
  "includeHiddenStashTabs": true,
  "userAgent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36",
  "extraHeaders": {
    "accept": "application/json, text/javascript, */*; q=0.01",
    "accept-language": "zh-CN,zh;q=0.9,en;q=0.8",
    "origin": "https://poe.game.qq.com"
  }
}
```

## 4. 会话 `session.txt`

**只需要 `POESESSID`**。已实测：只带 `POESESSID` 请求 4 个端点全部 200；只带 `POETOKEN` → 401；`POETOKEN` 不是必需凭据。

推荐内容（一行）：
`POESESSID=0f81...`
也兼容整条 Cookie 行 / `Copy as cURL` 的 `-b` 值：Api 从中**只提取 `POESESSID`** 发送（避免 POETOKEN 过期后干扰请求）；若内容里没有 POESESSID 才整条原样发送。

- `Get-Poe1CnSessionInfo` 解析出 `{ HasPoesessid; HasPoetoken; CookieCount; ExpiresAt; HoursLeft }`；`ExpiresAt/HoursLeft` 仅基于 POETOKEN 的 JWT exp，属**参考信息**，不要用它判断会话失效。
- 会话是否有效以实际请求为准：401 时提示"更新 session.txt 里的 POESESSID"。
- `POESESSID` 有效期由服务器决定（社区经验数周），失效需用户重新从浏览器复制。
- 异常消息只允许说"Unauthorized (401)，请更新 session.txt 的 POESESSID"，不得回显值。

## 5. 端点（全部 POST，`application/x-www-form-urlencoded; charset=UTF-8`）

公共请求头：
```
accept: application/json, text/javascript, */*; q=0.01
content-type: application/x-www-form-urlencoded; charset=UTF-8
origin: https://poe.game.qq.com
referer: https://poe.game.qq.com/account/view-profile/<urlenc YourAccount-0000>/characters
user-agent: <config.userAgent>   # 不能为空
x-requested-with: XMLHttpRequest
cookie: POESESSID=<session.txt 中提取>
```

| name | path | 表单字段 |
|---|---|---|
| characters | `/character-window/get-characters` | `accountName=<urlenc YourAccount#0000>&realm=pc` |
| items | `/character-window/get-items` | `accountName=<urlenc>&character=<urlenc YourCharacter>&realm=pc` |
| passives | `/character-window/get-passive-skills` | 同上 |
| stash | `/character-window/get-stash-items` | `accountName=<urlenc>&league=<urlenc S31赛季>&tabIndex=<n>&tabs=1&realm=pc` |

`realm` 为空串时不追加该字段。accountName 的 `#` 必须编码成 `%23`。

### 5.1 真实响应结构（已实测）

`get-characters` → 数组：
```json
[{"name":"YourCharacter","realm":"pc","class":"Necromancer","league":"S31赛季","level":94,"lastLoginTime":1796142291,"pinnable":false}]
```

`get-items` → 对象（20 件：17 装备 + 3 背包）：
```json
{"items":[...],
 "character":{"name":"YourCharacter","realm":"pc","class":"Necromancer","league":"S31赛季","level":94,"lastLoginTime":1796142291},
 "inventory":{"gold":646752,"extra_columns":2}}
```

`get-passive-skills` → 对象：
```json
{"character":{...},"ascendancy":...,"alternate_ascendancy":...,
 "hashes":[116 个整数],"hashes_ex":...,"mastery_effects":...,"skill_overrides":...,
 "items":[7 个珠宝],"jewel_data":...}
```

`get-stash-items` → 对象：
```json
{"numTabs":22,
 "tabs":[{"n":"传奇","i":0,"id":"<sha256>","type":"UniqueStash","selected":true,"colour":{"r":255,"g":128,"b":128},"srcL":"...","srcC":"...","srcR":"..."}],
 "uniqueLayout": ...,
 "items":[...]}
```
- **`numTabs` 可能大于 `tabs` 元数据条数**（实测 22 vs 18，缺失索引 17/18/19/21）。缺失索引仍可用 `tabIndex` 请求到（返回 `items:[]`）。必须遍历 `0..numTabs-1` 全部请求；元数据缺失的页在规范化里 tabName = null，报告显示 `(tab #N)`。
- 仓库物品 `inventoryId` = `Stash<N>`，`N = tabIndex + 1`（tab 13 → `Stash14`）。
- `numTabs`/`tabs` 只取 tabIndex=0 的响应即可（每页请求都带 `tabs=1` 也行，解析仍以 tab 0 为准）。

### 5.2 物品对象（get-items / get-stash-items / passives.items 通用）

```json
{
 "id":"<64 位 hex 实例 id>", "verified":false, "w":2,"h":3,
 "icon":"https://poecdn.game.qq.com/...",
 "league":"S31赛季", "mutated":true,
 "name":"秽生血誓", "typeLine":"蛛丝之袍", "baseType":"蛛丝之袍",
 "rarity":"Unique", "frameType":3, "frameTypeId":"Unique",
 "ilvl":84, "identified":true, "corrupted":true,
 "stackSize":24, "maxStackSize":40,
 "inventoryId":"BodyArmour", "x":0,"y":0,
 "properties":[{"name":"能量护盾","values":[["418",1]],"displayMode":0,"type":18}],
 "requirements":[{"name":"等级","values":[["72",0]]}],
 "implicitMods":[{"description":"+22% 混沌抗性"}],
 "explicitMods":[{"description":"+28 智慧"},
                 {"description":"+28 最大能量护盾","flags":{"crafted":true}},
                 {"description":"血魔法","flags":{"mutated":true}}],
 "enchantMods":[...], "fracturedMods":[...], "utilityMods":[...],
 "flavourText":["..."], "descrText":"...", "secDescrText":"...",
 "sockets":[{"group":0,"attr":"G","sColour":"W"}],
 "socketedItems":[{ "id":"...","support":true,"name":"","typeLine":"虚空操纵（辅）",
                    "baseType":"虚空操纵（辅）","frameType":4,"frameTypeId":"Gem",
                    "properties":[{"name":"等级","values":[["20(最高等级)",0]]},
                                  {"name":"品质","values":[["+8%",1]]}],
                    "explicitMods":[{"description":"..."}], "corrupted":true }]
}
```

要点：
- **mods 字段是 `[{description, flags?}]` 或字符串数组**；统一拍平成字符串数组。`flags.crafted=true` → 归入 `craftedMods`；`flags.mutated=true` → 该物品 `mutated=true`（mod 本身仍留在 explicitMods）；`flags.fractured` 同理。
- `rarity` 首字母大写（`Unique/Rare/Magic/Normal/Currency/Gem/...`），规范化统一小写，来源优先 `frameTypeId`。
- 装备栏 `inventoryId` 取值：`Weapon/Offhand/Weapon2/Offhand2/Helm/BodyArmour/Gloves/Boots/Amulet/Ring/Ring2/Belt/Flask`（可能还有 `Flask2..5`、`Trinket`、`Tincture`）。背包 = `MainInventory`。天赋树珠宝（来自 passives.items）= `PassiveJewels`。
- `stackSize` 缺失时视为 1。
- `sockets[]`：`sColour` 为实际颜色（`R/G/B/W/A/D`），`group` 为连接组号。孔色文本 = `sColour` 用 `-` 连接；`links` = 最大 group 内的孔数；保留 `socketGroups` 数组。
- 宝石不单独出现在 `items[]`，在父物品 `socketedItems[]` 里（`support` 布尔；等级/品质从 `properties` 的「等级」「品质」行解析）。

### 5.3 限流（实测响应头，按端点策略不同）

每个端点响应的 `X-Rate-Limit-Policy` 不同，限制也不同（实测）：

| 端点 | Policy | Account 限额 | Ip 限额 |
|---|---|---|---|
| get-characters / get-items / get-passive-skills | `backend-character-request-limit` | `10:60:60,50:1800:600`（**60s 内仅 10 次**） | `30:60:120,120:1800:600` |
| get-stash-items | `backend-item-request-limit` | `30:60:60,100:1800:600` | `45:60:120,180:1800:600` |

响应头示例：
```
X-Rate-Limit-Policy: backend-character-request-limit
X-Rate-Limit-Rules: Account,Ip
X-Rate-Limit-Account: 10:60:60,50:1800:600
X-Rate-Limit-Account-State: 1:60:0,26:1800:0      # 已用次数:窗口秒数:惩罚秒数
X-Rate-Limit-Ip: 30:60:120,120:1800:600
```
- 实现要求：Api 维护本进程请求日志，按 **policy** 分组（路径映射：`/get-stash-items` → item，其余 → character）。发请求前检查：该 policy 60s 窗口已发次数 ≥ 上限-2，或 1800s 窗口已发次数 ≥ 上限-5 → 先 sleep 到该窗口最老请求滑出窗口；再结合 `requestDelayMs`。
- 一次完整 fetch 约 3 个 character 请求 + (numTabs) 个 item 请求（实测 22 页 ≤ 30/60s，安全）。`validate` 只发 1 个 character 请求。
- 响应头里没有 `Set-Cookie`（成功时 cookie 不轮换），session.txt 不需要每次更新。
- 429：优先 `retry-after` 头，否则等 60s，然后重试（消耗一次重试次数）。
- 401/403：立即失败不重试。
- 5xx/超时/网络错误：指数退避 2/4/8s 重试，默认最多 3 次。

## 6. 快照目录布局

```
data/
  snapshots/<snapshotId>/
    raw/
      characters.json          # get-characters 原始响应
      items.json               # get-items 原始响应
      passives.json            # get-passive-skills 原始响应
      stash_tabs.json          # tabIndex=0 的原始响应（含 numTabs/tabs 元数据）
      stash_tab_<index>.json   # 每页原始响应（index 从 0 起，0..numTabs-1 全部）
      manifest.json
    normalized/
      items.json
      summary.json
  index.json
  history/
    character.jsonl
    items.jsonl
  latest.txt
```

raw 文件 = 接口原始响应文本，除 BOM 外不改动，供重放。

### manifest.json

```json
{
  "schema": 2,
  "snapshotId": "20261202-113000",
  "startedAt": "...", "finishedAt": "...",
  "baseUrl": "...", "accountName": "YourAccount#0000",
  "characterName": "YourCharacter", "league": "S31赛季", "realm": "pc",
  "ok": true,
  "requests": [{"name":"characters","url":"https://...","status":200,"bytes":1234,"ms":812,"sha256":"hex","savedAs":"raw/characters.json"}],
  "counts": {"characters":4,"equipment":17,"inventory":3,"treeJewels":7,"stashTabs":22,"stashTabMetadata":18,"stashTabFiles":22,"stashItems":312,"passives":116},
  "errors": []
}
```

## 7. normalized/items.json

```json
{"schema":2,"snapshotId":"...","generatedAt":"...","items":[
  {
    "itemKey":"<item.id 或回退 sha1 hex>",
    "locationKind":"equipment|inventory|stash|tree",
    "inventoryId":"Helm",
    "slot":"Helm", "tabIndex":null, "tabName":null,
    "x":0,"y":0,
    "name":"","typeLine":"灵骨之冠","baseType":"灵骨之冠",
    "rarity":"rare","frameType":2,
    "ilvl":84,"corrupted":false,"identified":true,"mutated":false,
    "sockets":"B-B-W-W","links":3,"socketGroups":[{"group":0,"colours":["B","B","W"],"size":3}],
    "gems":[{"name":"虚空操纵（辅）","typeLine":"虚空操纵（辅）","support":true,"level":20,"quality":8,"corrupted":true,"socket":0,"colour":"I","modsText":["..."]}],
    "implicitMods":[],"enchantMods":[],"explicitMods":[],"craftedMods":[],"fracturedMods":[],"utilityMods":[],"veiledMods":[],"desecratedMods":[],
    "modsText":["+56 最大生命","+43% 冰霜抗性"],
    "properties":[{"name":"能量护盾","value":"418"}],
    "requirements":[{"name":"等级","value":"72"}],
    "stackSize":1,
    "flavourText":null,
    "rawPath":"raw/items.json","rawIndex":3
  }
]}
```

规则：
- `locationKind`：`equipment`（装备栏）/ `inventory`（背包）/ `stash`（仓库，`tabIndex`+`tabName` 由 `inventoryId=Stash<N>` 换算）/ `tree`（天赋树珠宝，来自 passives.items，`inventoryId=PassiveJewels`，`slot=null`）。
- `slot`：`inventoryId` 映射后的规范化槽位名；`tree`/`inventory`/`stash` 为 null。
- `itemKey`：优先 `item.id`（实例 id）；没有则 `sha1hex(typeLine|name|ilvl|排序后 modsText|sockets)`。**不含位置/堆叠数**。
- mods 拍平：`\n` 拆成多行放进 `modsText`，字段数组里保留原文拆行；`modsText` 含 implicit+enchant+explicit+crafted+fractured+utility+veiled+desecrated 全部行（用于全文检索与 itemKey 回退哈希）。
- `properties`：`{name, value}`，value 由 `values[].map(v=>v[0])` 以 `，` 连接；`requirements` 同。
- 缺失字段用 null/[]/false，不 throw。
- `rawPath`/`rawIndex` 指向原始 JSON 中的位置（items 数组索引；stash 页内索引）。
- 去重：同一 `itemKey` 允许出现多次（如两件完全相同的珠宝），用出现次数做 diff。

## 8. normalized/summary.json

```json
{"schema":2,"snapshotId":"...","generatedAt":"...",
 "accountName":"YourAccount#0000",
 "character":{"name":"YourCharacter","level":94,"class":"Necromancer","league":"S31赛季","lastLoginTime":1796142291},
 "inventory":{"gold":646752,"extraColumns":2},
 "counts":{"characters":4,"equipment":17,"inventory":3,"treeJewels":7,"stashTabs":22,"stashTabMetadata":18,"stashTabFiles":22,"stashItems":312,"totalItems":339,"passiveNodes":116},
 "equipment":[{"slot":"Helm","itemKey":"...","name":"","typeLine":"灵骨之冠","rarity":"rare","ilvl":84,"links":3,"modsText":["..."]}],
 "stashTabs":[{"index":0,"name":"传奇","type":"UniqueStash","hidden":false,"quad":false,"itemCount":0,"colour":"ff8080","hasRawFile":true}],
 "passives":{"nodeCount":116,"hashes":[...],"ascendancy":null,"bandit":null,"pantheonMajor":null,"pantheonMinor":null},
 "warnings":["stash tab metadata missing for index 17","stash raw file missing for index 3"]
}
```

计数定义（最终版；manifest 里也用同一套）：
- `counts.stashTabs` = `numTabs`（账号总页数，实测 22）
- `counts.stashTabMetadata` = `tabs` 元数据条数（实测 18）
- `counts.stashTabFiles` = 实际存在的 `raw/stash_tab_*.json` 文件数（夹具 4，实抓 = numTabs）
- `stashTabs` 数组 = **0..numTabs-1 全部页**；元数据缺失页 `name/type/colour=null`；`itemCount` 从该页 raw 的 `items` 数计算，无 raw 文件则 0 且 `hasRawFile=false`。
- `warnings` 记录 metadata 缺失 / raw 文件缺失两种情况。

## 9. history 文件

- `data/history/character.jsonl`：每次成功快照追加一行：
```json
{"snapshotId":"...","time":"...","characterName":"YourCharacter","level":94,"className":"Necromancer","league":"S31赛季","equipmentKeys":{"Helm":"hex",...},"inventoryCount":3,"stashItemCount":312,"passiveNodeCount":116}
```
- `data/history/items.jsonl`：追加事件（与上一成功快照比较）：
```json
{"snapshotId":"...","time":"...","event":"appeared|disappeared|moved","itemKey":"hex","name":"","typeLine":"恐惧之眼","rarity":"rare","ilvl":83,"from":null,"to":{"kind":"stash","tabIndex":1,"tabName":"珠宝"},"delta":1}
```
- diff 算法：按 `itemKey` 分组比较 `(itemKey, locationKey)` 计数；增加→appeared，减少→disappeared（或 moved 的来源/目标）；同一 key 一减一增且唯一时合并为 moved。首次抓取只写 character 行。
- `Compare-Poe1CnSnapshots` 返回形状（Report/入口会用）：
```json
{"Equipment":[{"slot":"Helm","from":{item...}|null,"to":{item...}|null}],
 "Inventory":[{"inventoryId":"MainInventory","fromCount":3,"toCount":4,"delta":1}],
 "Stash":[{"tabIndex":1,"tabName":"通货2","fromCount":22,"toCount":20,"delta":-2}],
 "Added":[{"itemKey":"..","name":"","typeLine":"..","rarity":"rare","ilvl":83,"locationKind":"stash","location":{"kind":"stash","tabIndex":1,"tabName":"通货2"},"delta":1}],
 "Removed":[同 Added 形状],
 "Changed":[{"itemKey":"..","name":"","typeLine":"..","rarity":"rare","ilvl":83,"from":{...location},"to":{...location}}]}
```
`Added`/`Removed` 的 `delta` 表示数量变化（重复物品可能出现 >1）。

## 10. data/index.json

```json
{"schema":2,"snapshots":[{"snapshotId":"...","startedAt":"...","finishedAt":"...","ok":true,"characterName":"YourCharacter","accountName":"...","league":"S31赛季","counts":{...},"errors":[]}],
 "latestByCharacter":{"YourCharacter":"20261204-130503"}}
```
按时间正序；`latestByCharacter` 保存每个角色最近一次 `ok=true` 的快照。`latest.txt` 写**主角**（config `characterName`）的最近成功快照，而不是全局最新——抓小号不会顶掉主号的全局指针（详见 §24）。

## 11. 函数签名（必须逐字实现）

### lib/Util.ps1（Lead 已提供）

`Write-Poe1CnLog` / `Get-Poe1CnProp` / `Test-Poe1CnProp` / `ConvertTo-Poe1CnUrlEncoded` / `ConvertTo-Poe1CnJsonText` / `ConvertFrom-Poe1CnJsonText` / `Read-Poe1CnJson` / `Write-Poe1CnJson` / `Get-Poe1CnSha256` / `Get-Poe1CnSha256File` / `New-Poe1CnTimestamp` / `Get-Poe1CnNowIso` / `Join-Poe1CnPath`（签名见 Util.ps1 头部注释）。

### lib/Api.ps1

```
Get-Poe1CnSessionInfo -Root -> @{ HasPoesessid; HasPoetoken; CookieCount; ExpiresAt; HoursLeft; Message }
Invoke-Poe1CnApi -BaseUrl -Path -Form <hashtable> -SessionId -Root
    [-Realm "pc"] [-RequestDelayMs 800] [-MaxRetries 3] [-TimeoutSec 40] [-UserAgent <ua>] [-ExtraHeaders <hashtable>] [-NoRateLimit]
  -> [pscustomobject]@{ Ok; Status; Content; Json; Headers; Url; Ms; Error; RetryAfter }
  规则：POST + 表单（Form 里 realm 为空串则省略）；Cookie 用 session.txt 全文（-SessionId 传入）；
        401/403 不重试 Error="Unauthorized (401)"；429 等 retry-after/60s；5xx/网络重试；
        请求间隔 >= RequestDelayMs；按 §5.3 预判限流。
Get-Poe1CnCharacters -BaseUrl -AccountName -SessionId -Root [-Realm] [...通用参数]
Get-Poe1CnItems      -BaseUrl -AccountName -CharacterName -SessionId -Root [-Realm] [...]
Get-Poe1CnPassives   -BaseUrl -AccountName -CharacterName -SessionId -Root [-Realm] [...]
Get-Poe1CnStashTabs  -BaseUrl -AccountName -League -SessionId -Root [-Realm] [...]
Get-Poe1CnStashTab   -BaseUrl -AccountName -League -TabIndex <int> -SessionId -Root [-Realm] [...]
Test-Poe1CnSession   -BaseUrl -AccountName -SessionId -Root [...] -> @{ Ok; Message; Status; CharacterCount; CharacterNames; SessionInfo }
```
所有包装函数返回 Api 结果对象（`Json` 已解析）。

### lib/Store.ps1

```
New-Poe1CnSnapshot -Root -SnapshotId [-Force] -> @{ Id; Dir; RawDir; NormalizedDir }
Save-Poe1CnRaw -Root -SnapshotDir -Name <"characters"|"items"|...|"stash_tab_3"> -Content <原始响应文本> -> @{ Path; RelativePath; Bytes; Sha256 }
Write-Poe1CnManifest -Root -SnapshotDir -Manifest -> <path>
ConvertTo-Poe1CnNormalized -Root -SnapshotDir -AccountName -CharacterName -League [-Realm] -> <summary 对象>
    # 读 raw/*，写 normalized/items.json + summary.json；缺失 raw 记 warnings，不 throw
Add-Poe1CnHistory -Root -SnapshotDir -> @{ CharacterLine; Events }
Get-Poe1CnSnapshotIndex -Root -> index 对象（含 latestByCharacter）
Add-Poe1CnIndexEntry -Root -Entry [-PrimaryCharacter <name>]
Get-Poe1CnSnapshotList -Root [-Limit 50] -> @()
Get-Poe1CnSnapshotDir -Root -SnapshotId <id|"latest"> -> <path>
Get-Poe1CnLatestSnapshot -Root [-CharacterName <name>] -> index 条目或 $null
Compare-Poe1CnSnapshots -FromDir -ToDir -> @{ Equipment; Inventory; Stash; Added; Removed; Changed }
Remove-Poe1CnOldSnapshots -Root -Keep <int> [-DryRun] -> @()
Get-Poe1CnCharacterHistory -Root [-Limit 200] -> @()
```

### lib/Report.ps1

```
New-Poe1CnReport -Root -SnapshotDir -OutDir [-Open] -> @{ Path; Bytes; SnapshotId }
```
单文件自包含 HTML（中文；无外链）。区块：概览 / 装备 / 背包 / 天赋珠宝 / 仓库（按页分组+搜索+数量，含缺失元数据页）/ 历史变更 / 原始数据。

### lib/Query.ps1

```
Find-Poe1CnItems -Root -SnapshotId <id|"latest"> [-SnapshotDir] -Text [-Regex] [-Rarity] [-Kind equipment|inventory|stash|tree] [-Tab <string|int>] [-MinIlvl] [-MaxIlvl] [-Limit 100] -> @()
Get-Poe1CnItemHistory -Root [-ItemKey] [-Name] [-Limit 200] -> @()
Get-Poe1CnCharacterHistory -Root [-Limit 200] -> @()
Get-Poe1CnSavedQueries -Root / Save-Poe1CnQuery -Root -Name -Filter [-Description] / Remove-Poe1CnSavedQuery -Root -Name / Invoke-Poe1CnSavedQuery -Root -Name
```

## 12. 抓取顺序

1. `Get-Poe1CnSessionInfo`（剩余小时数；<1h 警告）
2. `Test-Poe1CnSession`（get-characters；解析目标角色，校验 league/level；角色名以服务端返回为准）
3. `get-items`（装备+背包）
4. `get-passive-skills`（天赋+树珠宝）
5. `get-stash-items tabIndex=0 tabs=1` → 拿 `numTabs`
6. 对 `0..numTabs-1` 逐页请求（每页 `tabs=1`），日志 `[stash] 3/22 传奇 0 items`
7. 保存 raw → manifest → normalized → history → index → latest → 清理旧快照（`maxSnapshots`）
8. 首次抓取或会话 401：中止并提示更新 `session.txt`；单页失败重试后记 errors 继续

## 13. 测试与验收

- 每个模块 `tests/<area>/run-tests.ps1`：`powershell -NoProfile -ExecutionPolicy Bypass -File ...` 退出码 0 = 全绿；输出 `PASS:` / `FAIL:`。
- **真实夹具**：`tests/fixtures/snapshot-sample/raw/`（characters/items/passives/stash_tabs/stash_tab_0/1/13/16，来自真实账号，含中文与 object 形式 mods；`stash_tabs.json` 与 `stash_tab_0.json` 内容相同）。`normalized/` 由 Store 生成后 Lead 放入。
- 语法自检：**本机只有 Windows PowerShell 5.1，没有 `pwsh` 7**（PATH 里没有）。统一用 `powershell -NoProfile -ExecutionPolicy Bypass -File tests\check-syntax.ps1`（Lead 已提供）；脚本仍要求兼容 PS7（不用 7 专有语法），但本机以 5.1 为测试环境。
- 未验证点代码里注释 `# UNVERIFIED: ...`；不要在测试里联网。

## 14. 已知限制

- POETOKEN 24h 过期，但**本项目只用 POESESSID**，POETOKEN 仅参考；POESESSID 失效需用户手动更新（工具会提示剩余时间）。
- 仓库索引 **17/18/19/21 为 1 代不兼容的仓库**（用户确认 2026-12-02）：`numTabs` 计入但 `tabs` 元数据缺失、内容为空。工具照抓并标 `(tab #N)`，summary.warnings 里会出现对应提示，**属预期现象，不算错误**。
- `data/probe/` 是 Lead 的原始探查数据，只读参考。
- 二期 PoB 导入：本机 PoE1 PoB = `D:\PoeCharm\PathOfBuildingCommunity-Portable`（2.68.1，TreeData 含 3_30，可算 S31），用户导出文件在 `Builds\s31召唤远程幻化武器\sigua.xml`；中文翻译源 = `D:\PoeCharm\Data\Translate\zh-rCN`（PoeCharm 的 70 个 CSV，含 Items_*/Uniques/Gems/statDescriptions）。

---

# 二期契约（v3，2026-12-02 追加）

> 用户决策：① 翻译表本地缓存 + 手动按钮同步 + 新字段自动登记；② DPS 两条线都做（A 用 PoeCharm/portable 打开生成的 PoB 文件；B 仓库 PoB 源码更新并保持）；③ 第一版先做精确词缀翻译；④ 参考用户浏览器里的「PoE 国服导出工具」书签（已提取解码，见 `docs/session-tools/poe-cn-export-bookmarklet.js`）；⑤ 历史做成长期本地数据表（快照保留期之外的仓库）。

## 15. 二期总览与目录

- **A 线（PoB 导入/计算）**：快照 → 翻译 → PoB build 文件（用用户现成的 `D:\PoeCharm\PathOfBuildingCommunity-Portable` 2.68.1 打开看 DPS）
- **B 线（PoB 源码）**：`E:\worksrc\PathOfBuildingCommunity\PathOfBuilding` 已 fast-forward 到 upstream dev **2.69.0**（含 TreeData 3_30）；保持更新由 `tools/pob-update.ps1`；如需回滚旧版：`git reset --hard 16de4b82d`（旧 2.67.2，已记录）
- **翻译表**：本地缓存 + HTTP 条件请求（`If-Modified-Since`，实测 304）+ PoeCharm CSV 兜底；不做逐物品联网
- **数据仓库**：append-only JSONL 表 + SQLite（`python` 3.11 已装，sqlite 3.38）+ CSV 导出，独立于快照保留期
- **会话兜底**：浏览器书签导出 JSON（不需要用户提供 cookie）+ `import` verb

新增目录（均为 Lead/各开发所有，禁止越权写）：
```
data/translate/catalog/{items,stats,static}.json  catalog-meta.json
data/translate/unknown.jsonl
data/warehouse/{snapshots,characters,items,events}.jsonl  data/warehouse/poe1cn.db
data/exports/*.csv  data/browser-import/*.json
lib/Translate.ps1  lib/Warehouse.ps1  lib/PoB.ps1  lib/BrowserImport.ps1
PoE1CN-Tool.ps1  tools/bookmarklet/导出国服数据.html  tools/pob-update.ps1
tests/translate|warehouse|pob|ux/
```

## 16. lib/Translate.ps1（翻译表）

```
Sync-Poe1CnCatalog -Root -Config [-Force] [-Offline]
  -> @{ Ok; Synced; Updated; NotModified; SkippedReason; Error; Status }
  # 3 个公开 GET（items/stats/static，config.translate.catalogUrls）；
  # 带 If-Modified-Since（若 meta 有 lastModified）、UA；curl.exe --compressed；
  # 200 -> 保存 body + sha256 + lastModified；304 -> 保留本地；失败 -> 用本地缓存并返回 Error；
  # 频率控制：非 -Force 时距 meta.fetchedAt < autoSyncHours 直接跳过；-Offline 不联网
Get-Poe1CnTranslateStatus -Root -> @{ Installed; SyncedAt; StaleHours; ItemsCount; StatsCount; StaticCount; CsvDir; CsvOk; UnknownCount; CatalogHash }
Get-Poe1CnTranslationTable -Root -Config [-Refresh] -> @{ BaseMap; UniqueMap; GemMap; StatIdByCn; StatTemplateByEn; Meta }
  # BaseMap = CN 基底 -> EN 基底；UniqueMap = CN 传奇名 -> EN；GemMap = CN 宝石 -> EN（剥 （辅）/（强辅）后缀再匹配）
  # 优先级：官方 catalog 对位 > PoeCharm CSV > 其余（记录 unmatched）
ConvertTo-Poe1CnEnglishItem -Item <normalized item> -Table [-Root]
  -> @{ BaseType; Name; TypeLine; Rarity; ImplicitMods[]; ExplicitMods[]; CraftedMods[]; FracturedMods[]; UtilityMods[]; Unmatched[]; Warnings[]; TranslatedPct }
  # mod 行：CN 行反查官方 CN stat 模板 -> stat id -> 用 EN 模板渲染（数值代入/正负号/区间/多行/utility 特例按 docs/pob-translation-sources.md）
  # 匹配不了的写入 Unmatched，并 Register-Poe1CnUnknown
Register-Poe1CnUnknown -Root -Kind base|unique|gem|mod -Text -ItemKey -Context
Get-Poe1CnUnknownSummary -Root -> @{ Counts; Recent; Path }
```
- 目录常量：catalog 响应体解压后约 items 508KB / stats 2.84MB / static 186KB（gzip 合计约 625KB）；同步每次最多 3 个请求、支持 304，无封禁风险。
- 不逐物品联网；转换只用本地表。

## 17. lib/Warehouse.ps1（长期数据表）

```
Update-Poe1CnWarehouse -Root -SnapshotDir -> @{ AppendedItems; AppendedEvents; TotalItems; TotalEvents }
Build-Poe1CnWarehouseDb -Root [-PythonExe python] -> @{ Ok; DbPath; Rows; Ms; Error }
Export-Poe1CnTables -Root [-OutDir] [-Format csv] -> @{ Files; Rows }
Get-Poe1CnWarehouseStatus -Root -> @{ Items; Events; Characters; Snapshots; DbPath; DbSize; LastUpdate; Dir }
Compress-Poe1CnOldSnapshots -Root -KeepRecent <n> [-DryRun] -> @(snapshotIds)
```
JSONL 表结构（一行一条；SQLite 同名表 + 索引（itemKey, typeLine, snapshotId, time），`PRAGMA user_version=2`）：
- `snapshots(snapshotId,time,ok,characterName,level,league,equipment,inventory,treeJewels,stashTabs,stashItems,passiveNodes,gold)`
- `characters(snapshotId,time,characterName,level,className,league,gold,equipmentKeysJson)`
- `items(snapshotId,time,itemKey,locationKind,slot,inventoryId,tabIndex,tabName,rarity,typeLine,name,ilvl,corrupted,links,stackSize,modsTextJson,x,y,w,h)`
  - `x`/`y`：物品在网格里的左上角坐标，取 `normalized/items.json` 的 `x`/`y`（装备/背包/仓库/天赋珠宝都有）。
  - `w`/`h`：物品占格尺寸，`normalized` 不带，用 `rawPath` + `rawIndex` 到 raw 响应（`raw/items.json`、`raw/stash_tab_<n>.json`、`raw/passives.json` 的 `items[rawIndex]`）里补；raw 缺失或已被压缩成 `raw.zip` 时为 `NULL`（JSONL 与 SQLite 都不写值）。
  - 定位：`locationKind + tabIndex/tabName + x,y` 即“第几页、第几行第几列、占几格”。普通仓库页 12 列（`x + w <= 12`），四分区页 24 列；货币/精华/碎片/迷雾/宝石/裂隙等特殊页的 `x,y` 是官方布局坐标（可到 x≈165），只做相对定位。
- `events(snapshotId,time,event,itemKey,typeLine,rarity,ilvl,fromJson,toJson,delta)`
- 预留：`prices(time,league,itemKey,typeLine,source,amount,currency)`
- 幂等：同一 snapshotId 已入库则跳过；SQLite 重建时全量导入，已有 DB 时按 snapshotId 增量。
- 升级/回填（schema 1 → 2）：旧库缺 `x,y,w,h` 列时 `tools/warehouse_db.py` 用 `ALTER TABLE items ADD COLUMN` 原地补列（新建库列序相同，都是追加在 `modsTextJson` 之后），但**已导入行的坐标仍为 NULL**。要回填：删 `data/warehouse/items.jsonl`，再跑 `warehouse -UpdateAll -RebuildDb`（`-UpdateAll` 按 snapshotId 重放 items 行，其余表不动；`-RebuildDb` 丢掉 SQLite 和导入 state 后全量导入）；旧快照的 raw 若仍在，`w,h` 会自动补全。
- `Compress-Poe1CnOldSnapshots`：把 `data/snapshots/<id>/raw` 打包成 `raw.zip` 后删原目录（保留 normalized/summary 供报告）；默认 `snapshotRetention.compressAfter=30`（保留最近 30 份原始目录）。
- 快照保留默认提升到 `maxSnapshots=240`（约 1.2GB，D 盘余量 398GB）。

## 18. lib/PoB.ps1（A 线导出）+ tools/pob-update.ps1（B 线）

```
Export-Poe1CnPoB -Root -SnapshotDir [-OutDir] [-Character] [-Format xml|json] [-Table] [-TreeDataDir] [-NoOpen] [-NoClusterJewels] [-NoTranslate]
  -> @{ Path; Format; Warnings; TranslatedPct; ItemsExported; GemsSkipped }
```
- 默认 `xml`：PoB build 文件（`treeVersion="3_30"`、`Build/Spec/Tree/Items/Skills/Config` 节点参考 `Builds/s31召唤远程幻化武器/sigua.xml`；`Spec.nodes` = `passives.hashes` + 星团珠宝孔位；`Spec.masteryEffects` 来自 API）；装备用英文 Item 文本（Translate 模块，一次建表复用）；宝石 `gemId` 必须是 PoB `Gems.lua` 的 **gameId 字段**（不是记录键名！），`variantId` 为记录变体，`nameSpec` 为显示名；`{mutated}` 是 PoB 支持的 lineFlag。
- 输出：`pob/<角色>.xml` + `<角色>.xml.export.json`（含 warnings/翻译统计）。入口 `pob` 会把 XML 复制到 `config.pobBuildsDir`（默认 `D:\PoeCharm\PathOfBuildingCommunity-Portable\Builds\国服自动导入\`）以便 PoB File→Open Build 选择；`-Open` 启动 `config.pobExe`（PoB CLI 不接受本地文件参数，必须 GUI 打开）。
- 已知限制：Character API 的 `hashes` 不含星团珠宝簇点分配；生成的 build 星团珠宝已镶入但簇点未分配（warning 列出 notables），需在 PoB 树里手动分配（约少 20% 召唤 DPS）。后续可用 `jewel_data` + `hashes_ex` 计算 PoB 合成节点 id（`id = 0x10000 + 位偏移`，见 `PassiveSpec.lua` `BuildSubgraph`）来自动分配。
- `tools/pob-update.ps1`：默认只 `git fetch`/inspect；`-Apply` 才 `--ff-only` merge；`-DryRun`/`-Offline`/`-Json`；报告 manifest 版本 + TreeData 最新版本 + fast-forward 判定；附 headless 可行性探测（本机无 LuaJIT/Lua CLI/lupa → 结论：不可行，不下载二进制）。

## 19. lib/BrowserImport.ps1 + 书签（会话兜底）+ GUI 工具

```
Import-Poe1CnBrowserExport -Root -Path <bundle.json> [-SnapshotId] -> 同 fetch 的 summary 结构
New-Poe1CnBookmarkletPage -Root [-OutPath] -> @{ Path }
```
- 书签在已登录的 `poe.game.qq.com` 页面点一下：`GET /api/profile`、`GET /character-window/get-characters`，弹窗选角色 → `POST get-items`、`POST get-passive-skills`、`get-stash-items tabs=1` 逐页（间隔 0.8s，最多 30 页）→ 下载 bundle：
```json
{ "schema": "poe1cn-browser-export", "capturedAt": "...", "accountName": "YourAccount#0000",
  "character": "YourCharacter", "league": "S31赛季",
  "responses": { "characters": ..., "items": ..., "passives": ..., "stash_tabs": ..., "stash_tab_0": ..., ... } }
```
- `Import-Poe1CnBrowserExport` 把 bundle 还原成标准快照 raw（characters/items/passives/stash_tabs/stash_tab_N）+ normalized + history + index，和 fetch 结果同构。
- `PoE1CN-Tool.ps1`（WinForms，PS5.1，源码纯 ASCII + base64 中文标签）：状态区（最后抓取/快照数/翻译表状态与待补数/POESESSID 状态/数据仓库行数）+ 按钮（更新数据并打开报告 / 同步翻译表 / 打开最新报告 / 生成浏览器导出书签 / 导入浏览器导出文件 / 导出 CSV / 重建数据库 / 打开数据目录 / 打开 PoB）。入口 `PoE1CN.bat tool` 启动。

## 20. 入口新增 verb（Lead 负责集成）

```
sync-translate [-Force] [-Offline]     # Sync + 打印状态
translate-status                        # 打印翻译表状态/待补
pob [-Snapshot latest] [-Open] [-Format xml|json]
import -Path <bundle.json|-Dir>
warehouse [-RebuildDb] [-ExportCsv] [-Status]
compress [-KeepRecent 30] [-DryRun]
tool                                    # 启动 GUI
```
`fetch` 完成后自动（失败不阻塞主流程）：Update-Poe1CnWarehouse →（若 translate 过期且未 -NoSync）Sync-Poe1CnCatalog → Compress-Poe1CnOldSnapshots（按 compressAfter）→ Build DB（若 autoBuildDb）→ Remove 旧快照（maxSnapshots）。

## 21. 二期配置追加（config.json 已更新）

```json
"translate": { "csvDir": "D:\\PoeCharm\\Data\\Translate\\zh-rCN", "autoSyncHours": 24,
  "catalogUrls": { "items": "https://poe.game.qq.com/api/trade/data/items",
                   "stats": "https://poe.game.qq.com/api/trade/data/stats",
                   "static": "https://poe.game.qq.com/api/trade/data/static" } },
"warehouse": { "pythonExe": "python", "autoUpdate": true, "autoBuildDb": true, "autoExportCsv": false },
"snapshotRetention": { "maxSnapshots": 240, "compressAfter": 30 },
"pobExe": "D:\\PoeCharm\\PathOfBuildingCommunity-Portable\\Path of Building.exe"
```

## 22. 二期硬性要求（同前）

- `.ps1` 纯 ASCII（中文标签用 base64 字面量 + `ConvertFrom-Poe1CnBase64Utf8`，参考 lib/Report.ps1）；PS 5.1 兼容；本机无 pwsh 7。
- 离线测试优先；允许的联网仅限：catalog 3 个公开 GET、`git fetch`（pob-update.ps1）、本地 127.0.0.1 测试服务。
- 不写别人文件；数据文件写 UTF-8 无 BOM；日志不含 cookie。

## 23. 失败快照清理与 curl 错误诊断（2026-12-04 追加）

### 23.1 失败抓取不再留下空快照

- `Invoke-CnFetch` 的 catch 在写完 `raw/manifest.json`（`ok=false`）后调用
  `Complete-Poe1CnFailedSnapshot`：把 manifest 复制到 `data/failed/<snapshotId>.json`
  （追加 `failedFetchRecord=true`、`removedAt`），然后删除 `data/snapshots/<snapshotId>/`。
- 这样 `data/snapshots/` 里只保留可用快照；按目录名取最新快照的消费方（例如
  poe_appraisal MCP 的 `latestSnapshot`）不会被空目录卡住。
- 抓取中途被强杀（未进 catch）留下的空目录：`.\PoE1CN.bat clean` 现在会先扫描并删除
  「没有 normalized/items.json 且没有 normalized/summary.json」或「manifest ok=false 且
  normalized/items.json 缺失」的快照，再执行原有保留期清理；支持 `-DryRun`。
- 有完整 `normalized/items.json` 的部分快照（manifest ok=false，例如个别仓库页失败）
  **不会被删除**，仍可作为数据源。
- 失败记录目录：`data/failed/<snapshotId>.json`；成功快照目录布局不变。

### 23.2 curl 失败不再只有 "no detail"

- `lib/Api.ps1` 新增纯函数 `Format-Poe1CnCurlFailure -OutputLines -ExitCode -Status -Content -Caught`
  → "curl exit N: <stderr/body 摘要>"；`LASTEXITCODE` 为空时输出
  `curl exit unknown (LASTEXITCODE empty): ...`，全部为空时补
  `no output from curl; check network / proxy / DNS / firewall`。响应体摘要截断到 240 字符。
- `Send-Poe1CnCurlRequest` 在调用 curl 时临时把 `$ErrorActionPreference` 设为 `Continue`
  （避免调用方为 `Stop` 时 stderr 变成终止异常、吞掉真实退出码），捕获异常文本并恢复原设置；
  退出码在 `finally` 前立即读取，空值/非数字/异常均走上述格式化器。
- 超时仍保留 `Timeout after Ns (curl exit 28)`。

### 23.3 新增/变更函数签名

```
Complete-Poe1CnFailedSnapshot -Root -SnapshotDir -Manifest
  -> @{ Removed; FailureRecord; SnapshotDir; Error }   # 不抛；拒绝 data/snapshots 之外的路径
Remove-Poe1CnIncompleteSnapshots -Root [-DryRun]
  -> @(snapshotId)                                     # 清理无可用数据的快照
Format-Poe1CnCurlFailure -OutputLines -ExitCode -Status -Content -Caught
  -> <string>
```

测试：`tests/fetcher/run-tests.ps1` 新增 store.cleanup* 与 api.failure* 断言
（2026-12-04：413 passed / 0 failed；UX 60 passed）。

## 24. 多角色通道（C-11，2026-12-04 追加）

- **目的**：一个账号多角色时，抓小号/导入小号不能把主号（config `characterName`）的全局 `latest.txt` 顶掉，避免向下游（报告、估价 MCP、诊断）串台。
- **索引**：`data/index.json` 顶层新增 `latestByCharacter: { "<characterName>": "<snapshotId>" }`；每个成功快照条目新增 `characterName / accountName / league`（旧条目无这些字段时通过 `raw/manifest.json` 回填）。
- **latest.txt 语义**：始终指向**主角**（`config.characterName`）的最近 `ok=true` 快照；尚未有主角快照时保留已有指针，不因小号抓取而移动。旧数据无角色信息时退回「全局最新」以保持兼容。
- **CLI**：
  - `.\PoE1CN.bat fetch [-NoStash] [-Snapshot <id>] [-CharacterName <name>]`：指定 `-CharacterName` 抓小号；索引写入对应角色通道，`latest.txt` 不动。
  - `.\PoE1CN.bat pob [-Snapshot latest] [-Format xml] [-CharacterName <name>]`：`-CharacterName` + `latest` 时按该角色通道解析快照。
  - `.\PoE1CN.bat import -Path <bundle.json>`：bundle 自带 `accountName / character / league`，写入对应角色通道（`Import-Poe1CnBrowserExport -PrimaryCharacter` 由 CLI 从 config 传入；不传时沿用当前 latest 的角色）。
- **函数**：`Add-Poe1CnIndexEntry -PrimaryCharacter`、`Get-Poe1CnLatestSnapshot -CharacterName`、`Write-Poe1CnIndexDocument`（内部）；retention 清理 index 时同步重算 `latestByCharacter` 并保持 `latest.txt` 的主角色语义。
- **消费方**：`poe-character-mcp` 新增 `characters_list` + `characterName` 参数（`fetch_snapshot` / `pob_export` / `character`），按 `latestByCharacter` 解析 `latest`；详见该项目的 `docs/TOOL-CONTRACT.md`。
- **测试**：`tests/fetcher/run-tests.ps1` 的 `store-multi-character-latest`（主/小号通道、latest.txt 不被小号移动、retention 保留通道）；`tests/ux` 的 import 通道断言。

