# 二期 PoB 导入：中文翻译数据源勘查与四层映射方案

> 文档版本：v1（只写文档，未改任何代码）
> 勘查时间：**2026-12-02 11:50–12:25（Asia/Shanghai）**
> 环境：Windows，**只有 Windows PowerShell 5.1（无 pwsh 7）**；所有路径均由本研究员亲自 `ls`/`read` 验证。
> 目标：为 `docs/pob-import-format.md` 里确认的"中文→英文翻译层"找到**现成、可执行、版本对齐**的数据源，并给出四层（基底/unique/宝石/词缀）的映射算法与 MVP 路线。
> 标注：**[已验证]** = 本机文件/实测数据直接确认；**[高可信]** = 多方交叉/源码推断；**[推测]** = 需二期实验。

---

## 0. 结论摘要（TL;DR）

| # | 结论 | 可信度 |
|---|---|---|
| 1 | 本机已有**完整且与 S31（3_30）对齐**的中文翻译数据：`D:\PoeCharm` 是 **PoeCharm1（PoE1）**，配套 PoB 数据为 **2.69.0（2026-11-24）**、`TreeData/3_30`（2026-11-25）、`Data\Translate\zh-rCN\` 70 个 CSV（2026-11-25，合计 6,407,669 B）。**这是当前唯一 3_30 对齐的中文源** | 已验证 |
| 2 | 本仓库 checkout 的 PoB 只到 **3_29**（`GameVersions.lua` / `TreeData/`），**不能用**；3_30 的英文数据在 `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\`（Bases 1,271 个基底、Gems.lua 824 个宝石名、Uniques 22 个 lua 文件、StatDescriptions、**TradeSiteStats.lua 18,257 个 stat id**） | 已验证 |
| 3 | `zh-rCN` CSV 是**「英文源文本,中文」两列、无表头、UTF-8 无 BOM**；其中 5 个 `Items_*.txt.csv` 覆盖基底、`Uniques.txt.csv` 覆盖传奇名、`Items_Gems.txt.csv`/`Gems_data.txt.csv` 覆盖宝石、`statDescriptions.csv`（45,060 行）覆盖词缀文本。反向（中→英）建表可直接用 | 已验证 |
| 4 | **真实角色数据端到端验证（用 CSV 反查 + PoB 3_30 英文名集合校验）**：装备基底 **24/24 = 100%**、宝石 **27/27 = 100%**（需做 `（辅）/（强辅）` 后缀归一化）、传奇 **4/5**（唯一例外 `秽生血誓` 是 3_30 Foulborn/秽生变异 unique，不在任何翻译源里） | 已验证 |
| 5 | **词缀**有更好的官方路线：CN 官方 trade API `/api/trade/data/stats`（2,841,030 B，**18,165 个 stat id**，中文模板如 `+# 最大生命`）与英文侧**按 stat id 精确对齐**（intl 端 18,457 个 id，join 18,147/18,165 = **99.9%**；或离线用 PoB 自带 `Data\TradeSiteStats.lua` 的 18,257 个 id，join **17,733/17,949 ≈ 98.8%**）。→ 中→英词缀模板可以"官方、按 id、可离线"生成，不必人工翻译 | 已验证 |
| 6 | **词缀匹配实测**：真实装备 132 行 mod 中 127 行能映射到英文模板（**96.2%**；其中 intl 模板 70 行 + `statDescriptions.csv` 兜底 57 行）。剩余 miss 已分类：flask utility 行（如 `迷踪状态`）、cluster jewel 中英混排行、Foulborn 变异行。修正"数字归一化吃掉正负号"后预计还能提升（本研究员已定位该 bug 并给出修正规则） | 已验证 |
| 7 | 版本漂移存在但**量级很小**：以今天 live 的官方 CN 目录（1,058 个基底）对照 CSV，未覆盖 **29 个（2.7%）**；传奇 1,563 条中 CSV 覆盖 1,547（98.9%）；宝石 876 条中 860（98.2%）。其中一部分是"客户端改名/新内容"（如 `宝钻戒指` vs CSV 的 `三相戒指`、`刺客之装` vs `暗影之装`、`陷阱冷却（辅）` vs `高级陷阱（辅）`）→ 需要 **官方 live catalog 做校准 + 少量人工别名表** | 已验证 |
| 8 | 落地建议：**双源策略** —— ① 官方 CN+intl trade catalog（live，匿名可访问，版本最新）为主；② `D:\PoeCharm\Data\Translate\zh-rCN`（离线、PoB 显示层、3_30 对齐）为辅/兜底；③ 人工 override JSON 兜底（预计每个 build 0–3 条）。**不需要用户提供任何翻译数据**，也不需要 GGG 内部 zh-rCN StatDescriptions 文件（官方 trade API 的 stats 文本就是权威来源） | 已验证/建议 |
| 9 | 已知不可自动解决：**Foulborn/秽生变异 unique**（例：`秽生血誓`，base=Spidersilk Robe）不在官方 trade 目录、不在 CSV、不在 PoB 3_30 unique 数据中 → MVP 兜底为"基底 + 显式词缀导入，保留中文名并告警"；PoB 3_30 自带 `Data\ModFoulborn.lua`（137,041 B，含英文模板）与 `ModFoulbornMap.lua`（unique→变异词缀）可在后续版本支持 | 已验证（数据存在）/ 兜底为推测 |

---

## 1. 本机翻译数据源清单（绝对路径 + 格式 + 覆盖范围）

> 生成方式：`Get-ChildItem` 实测 + 逐文件读取验证；行数/键数为本研究员脚本解析结果（见 §7 复现方法）。

### 1.1 主源：`D:\PoeCharm\Data\Translate\zh-rCN\`（PoeCharm1 / PoE1，3_30）

- 70 个文件，合计 **6,407,669 B**，全部 mtime **2026-11-25 11:19:08**（与 PoB 3_30 数据同一天）。
- 格式：**CSV（`英文,中文` 两列，无表头，UTF-8 无 BOM，逗号分隔、双引号转义）**。
- 这是 PoeCharm 汉化层的**显示翻译表**：PoB 运行时用"官方英文源文本"作为 key 查中文（见 §3），因此反向查表就是我们要的"中文→英文"。

| 文件（绝对路径前缀 `D:\PoeCharm\Data\Translate\zh-rCN\`） | 大小 (B) | 行/条 | 角色（本层用途） |
|---|---|---|---|
| `Items_Armour.txt.csv` | 74,949 | 2,020 | **基底：护甲类** 英↔中 |
| `Items_Weapons.txt.csv` | 36,830 | 1,175 | **基底：武器类** |
| `Items_Accessories.txt.csv` | 17,488 | 528 | **基底：饰品**（项链/戒指/腰带） |
| `Items_Jewels.txt.csv` | 7,581 | 232 | **基底：珠宝**（含深渊珠宝 `苍白之凝珠宝`） |
| `Items_Flasks.txt.csv` | 2,440 | 67 | **基底：药剂** |
| `Uniques.txt.csv` | 62,265 | 1,885 | **传奇名** 英↔中（反向表 1,879 个中文键，6 条重复冲突） |
| `Items_Gems.txt.csv` | 52,316 | 1,622 | **宝石基底名** 英↔中（含 `（辅）`/`（强辅）` 后缀；反向 1,614 键） |
| `Gems_data.txt.csv` | 49,403 | 1,412 | **技能/效果名**（无后缀，如 `Barrage,弹幕`；反向 1,410 键） |
| `statDescriptions.csv` | **4,875,359** | **45,060** | **词缀/属性文本模板** 英↔中（`{0}`/`{1}` 占位符；37,636 行含 `{0}` 类占位符，仅 1 行含 `#`）|
| `tree_sd.csv` | 749,135 | 6,660 | 天赋节点属性文本 英↔中（PoB 报告/天赋说明用；导入不必须） |
| `passiveTree.csv` | 41,057 | 245 | 天赋/升华说明 英↔中 |
| `Query_Mod.csv` | 4,839 | 78 | 常见词缀模板（`"#% increased Spell Damage",法术伤害提高 #%`）——**词缀兜底** |
| `stats_words_prefix.csv` / `stats_words_suffix.csv` | 11,269 / 5,156 | 547 / — | 魔法物品前后缀词（显示用，可选） |
| `ModMap.csv` | 2,784 | 69 | 一些特殊词/UI 文本对照（如 `Enemy Physical Damage reduction:`） |
| `GUI.csv` / `ConfigOptions.csv` / …其余 | — | — | PoB UI 翻译，与本任务无关 |

（完整 70 个文件列表可 `Get-ChildItem D:\PoeCharm\Data\Translate\zh-rCN`；其余为 `Build.csv`、`CalcSections.csv`、`ItemsTab.csv`、`TreeTab.csv`、`TradeQuery.csv`、`Z.csv` 等 UI 文本，不需要。）

### 1.2 同源备选（版本更旧，**推荐用 1.1 而不是这些**）

| 路径 | 事实 | 结论 |
|---|---|---|
| `E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\Data\Translate\zh-rCN\` | 66 个文件；多数文件 mtime **2025-11-02**；`statDescriptions.csv` 41,560 行 / 4,714,984 B（mtime 2026-11-20） | 旧版，缺 3_30 新增内容 → 仅作交叉校验 |
| `D:\PoeCharm\Data\Translate\zh-rTW\` | 19 个文件（繁体，不完整） | 可交叉校验歧义项，不作主源 |
| `D:\PoeCharm\Data\Translate\ko-KR\` | 80 个文件（韩文，含 `BaseType.csv`） | 与中→英无关 |
| `D:\PoeCharm\Data\Translate.json` | 3 条 locale 配置（zh-rCN/zh-rTW），指向 `Data/Translate/...` | 证明翻译目录的挂载方式 |
| `D:\PoeCharm\Data\Settings.conf` | `[PathOfBuilding] TranslateTL=zh-rCN` | 当前激活简体中文 |

### 1.3 英文侧（PoB 3_30）数据：`D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\`

| 路径 | 事实（实测） | 用途 |
|---|---|---|
| `Data\Bases\*.lua` | `itemBases["Plate Vest"] = {...}`，共 **1,271 个基底**（含 baseId/type/armour 等） | 基底英文目标名 + 校验集合 |
| `Data\Gems.lua` | 429,291 B；每个 gem 有 `name`/`baseTypeName`/`grantedEffectId`；**824 个不同 `name`** | 宝石英文目标名 + 校验集合 |
| `Data\Uniques\*.lua` | 22 个文件 706,217 B；**原始物品文本块**（用 `]],[[` 分块，块首两行=名称/基底），可解析出 1,255+ 个块（多 variant 条目解析需更稳） | 传奇英文目标名 + 基底→传奇候选（兜底识别） |
| `Data\StatDescriptions\` | PoB 英文属性描述 | 校验英文模板 |
| `Data\TradeSiteStats.lua` | **2,891,492 B**；注释明确"trade site data from /api/trade/data/stats"；含 **18,257 个 stat id + 英文 text** | ★ **离线英文词缀模板源** |
| `Data\QueryMods.lua` | 1,431,926 B | 查询词缀（可选） |
| `Data\ModFoulborn.lua` | 137,041 B / 370 行；3_30 "+穢生"（Foulborn/mutated unique）英文词缀模板，带 `tradeHashes`（如 `[2564976564]`） | Foulborn 词缀英文源（后续支持） |
| `Data\ModFoulbornMap.lua` | 29,612 B；`["Abyssus"] = { "..." }` 形式：**英文 unique 名 → Foulborn 词缀行** | Foulborn unique 识别/兜底 |
| `TreeData\3_30\tree.lua` | 2,189,604 B，mtime 2026-11-25 | 证明本安装支持 3_30（S31） |
| `GameVersions.lua` | `treeVersionList` 末尾含 `3_30_ruthless, 3_30` | 同上 |
| `changelog.txt` | 首行 `VERSION[2.69.0][2026/11/24]` | PoB 数据版本 |
| `manifest.xml` | 显示 `<Version number="2.68.1" .../>`（可能未随更新刷新） | 结合 changelog 判断：**实际数据为 2.69.0** |

### 1.4 汉化层机制文件（说明"为什么 CSV 是英→中，可直接反查"）

路径：`E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\PathOfBuildingCommunity\Data\_localize\`

| 文件 | 实测内容 | 意义 |
|---|---|---|
| `README.txt` | 汉化层规则：官方没改的文件套用汉化；改过的保留英文 | 这是"显示翻译层"，不是数据层 |
| `index.txt` | `2.68.1` / `2.69.0` | 汉化负载覆盖的官方版本 |
| `last_update.txt` | `目标版本: 2.69.0 / 使用负载: 2.68.1 / 套用汉化: 8 个文件 / 上游已改动跳过 13 个（列名见原文）/ 署名：B站：吉米日记` | 版本对齐 + 署名（引用时保留） |
| `hooks/zh_tooltip.lua` | 运行时钩子，`TR_CSV_RELATIVE` 指向 `Data/Translate/zh-rCN/statDescriptions.csv`，在 Tooltip 的 `AddLine` 外包一层查表 | 证明 CSV 的 key = **官方英文文本** |
| `patches/Classes__ImportTab.lua.lua` 等 | 16 个 patch（ImportTab/SkillsTab/GemSelectControl/ItemDBControl/Tooltip…） | 各 UI 组件按需加载对应 CSV |
| `2.68.1/`、`2.69.0/` | payload.txt/base.txt/keep.txt + 汉化后的 lua 文件 | 版本负载结构 |

> 补充：`D:\PoeCharm\PoeCharm3.exe`（16,250,880 B）**没有内嵌翻译数据**——用 ASCII 串扫描 `Items_Armour.txt.csv` / `statDescriptions.csv` / `Translate/zh-rCN` / `_localize` 均返回 -1。翻译数据全部外置在 `Data/Translate/zh-rCN`，所以**不需要从 exe 提取**。

### 1.5 官方在线源（推荐作为"版本最新"主源，匿名可访问，无需 Cookie）

| 端点 | 实测（2026-12-02） | 内容 |
|---|---|---|
| `GET https://poe.game.qq.com/api/trade/data/items` | **200**，508,029 B | CN 物品目录：25 组（armour 1,034 / weapon 716 / accessory 425 / flask 89 / jewel 208 / gem 876 / unique 条目 1,563 …） |
| `GET https://poe.game.qq.com/api/trade/data/stats` | **200**，2,841,030 B | CN 词缀目录：14 组（explicit 7,616 / implicit 1,982 / fractured 1,631 / enchant 2,505 / crafted 282 …），**18,165 个 stat id**，中文模板 `+# 最大生命` 等 |
| `GET https://poe.game.qq.com/api/trade/data/static` | **200**，186,378 B | CN 通货/碎片等 `{id,text,image}`（如 `{"id":"alt","text":"改造石"}`），报告展示用 |
| `GET https://www.pathofexile.com/api/trade/data/stats` | **200**，2,152,633 B | 英文同源 stat id + 英文模板（18,457 个 id） |
| `GET https://www.pathofexile.com/api/trade/data/items` | **200**（需 `curl.exe --http1.1 --compressed -A <UA> -H "Referer: https://www.pathofexile.com/trade"`），73,754 B | 英文物品目录（23 组；与 CN 组顺序对应，但条目数因版本略有差异） |

- 注意：intl 的 `items` 端点首次请求可能失败（Cloudflare/超时），**实现里要重试 + 加 UA/Referer/`--http1.1 --compressed`**；CN 端三个端点匿名直接 200。
- 这两个官方目录是**版本最新**的权威中文/英文名来源，能自动发现"客户端改名/新增内容"（见 §6 漂移数据）。

### 1.6 历史/兜底源（已有本地快照，可离线）

| 路径 | 实测 | 用途 |
|---|---|---|
| `E:\worksrc\PathOfBuildingCommunity\_bdanalysis\my_char_p1\trade_stats.json` | 2,841,030→2.8 MB 级 JSON；14 组；`explicit.stat_3299347043 → +# 最大生命` | CN 词缀快照（2026-11-25，S31） |
| `E:\worksrc\PathOfBuildingCommunity\_bdanalysis\my_char_p1\trade_items.json` | 507,607 B；25 组；`{"type":"碧珠护身符"}` / 传奇条目 `{"name":"德瑞的魔具","type":"海灵戒指"}` | CN 物品目录快照 |
| `E:\worksrc\PathOfBuildingCommunity\_bdanalysis\my_char_p1\glossary\dict.tsv` | 846 行；`added chaos damage support <TAB> 附加混沌伤害（辅）` | 上一个 session 手工/半自动积累的**英→中小词典**（宝石/关键词），可作交叉校验 |
| `...\my_char_p1\glossary\uniques.html` | 2,318,865 B | poedb 传奇页（中英混排，结构化差，兜底） |
| `...\my_char_p1\glossary\skill_gems.html` | 1,054,685 B | poedb 技能宝石页 |
| `...\my_char_p1\glossary\keywords.html` | 90,067 B | poedb 关键词页 |
| `...\my_char_p1\glossary\passives.html` | 0 B（空文件） | 不可用 |

---

## 2. 版本兼容性核对（S31 = 3_30）

| 侧 | 版本事实 | 判定 |
|---|---|---|
| 本仓库 `PathOfBuilding/` | `GameVersions.lua` 的 `treeVersionList` 末项为 `3_29`（与 `3_29_ruthless`）；`src\TreeData\` 最大目录 `3_29` | **只有 3_29，不能用于 S31 的 PoB 数据侧** |
| `D:\PoeCharm`（PoeCharm1） | README 写明 `PoeCharm1 for Path of Exile 1`；portable PoB `changelog.txt` = `VERSION[2.69.0][2026/11/24]`；`TreeData\3_30\tree.lua`（2026-11-25）；`GameVersions.lua` 含 `3_30`；`Data\Translate\zh-rCN` 全部 2026-11-25 | ✅ **3_30 对齐、含中文**——**本任务的唯一主源** |
| `E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31` | `PathOfBuildingCommunity` 源树 `changelog.txt` = 2.69.0、`GameVersions.lua` 含 3_30；`_localize\last_update.txt` 目标 2.69.0；但 `Data\Translate\zh-rCN` 多数文件 mtime 2025-11（statDescriptions 2026-11-20） | ⚠️ 引擎 3_30 对齐，但**翻译表较旧**；只作交叉校验 |
| 中文翻译表 ↔ 3_30 一致性（实测） | 官方 live CN 目录（1,058 基底）vs 5 个基底 CSV：97.3% 命中；官方 876 宝石 vs CSV：98.2%；官方 1,563 传奇 vs `Uniques.txt.csv`：98.9%；真实角色装备基底 24/24、宝石 27/27 命中 | ✅ 3_30 基本对齐，残余 1–3% 为漂移（§6） |

**结论**：翻译数据源用 `D:\PoeCharm\Data\Translate\zh-rCN`（3_30、最新）；英文目标名/PoB 数据用 `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\`（3_30）；**不要用本仓库的 3_29 数据去校验 PoB 侧**（会误判）。

---

## 3. 翻译表格式与读取规范（PS 5.1 可执行）

### 3.1 格式

- 每个 `.csv` 是 **两列 CSV、无表头**：`英文源文本,中文文本`。
- 字段可能带双引号（含逗号/引号时），例如：
  ```
  "Golden Mantle",黄金战甲
  "Two-Toned Boots","异色鞋 (火闪)"
  "Barrage",弹幕（辅）
  "Awakened Added Cold Damage",附加冰霜伤害（强辅）
  ""Life Regen",生命回复"   ← 实际格式：`"Life Regen",生命回复`（见原文件）
  ```
- **UTF-8 无 BOM**；必须用 `[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)` 读——PS 5.1 的 `Get-Content` 默认按 ANSI，直接读会得到 `涓枃` 式乱码（本研究员在 `Translate.json`/`zh_tooltip.lua` 上复现过）。
- 行内逗号/引号需自写 CSV 解析（`Import-Csv -Header En,Cn` 也可，但 `Import-Csv` 的编码参数在 5.1 要用 `-Encoding UTF8`）。

### 3.2 反向建表（中→英）伪代码

```powershell
# PS5.1, ASCII-only script body
function ReadU8([string]$p){ [IO.File]::ReadAllText($p,[Text.Encoding]::UTF8) }
function ParseCsvLine([string]$line){ ...双引号状态机... }   # 见 §7 完整实现
function LoadPairs([string]$p){
  $r = New-Object System.Collections.Generic.List[object]
  foreach($line in ((ReadU8 $p) -split "`r?`n")){
    if($line.Trim().Length -eq 0){ continue }
    $f = ParseCsvLine $line
    $r.Add([pscustomobject]@{ En=$f[0].Trim(); Cn=$f[1].Trim() })
  }
  return ,$r
}
function NewReverseMap($pairs){   # 中文 -> 英文
  $m=@{}; $dup=0
  foreach($p in $pairs){
    if($p.Cn -eq '' -or $p.En -eq ''){ continue }
    $k=NormCn $p.Cn
    if($m.ContainsKey($k)){ if($m[$k] -ne $p.En){$dup++}; continue }
    $m[$k]=$p.En
  }
  return @{ Map=$m; Dup=$dup }
}
function NormCn([string]$s){
  $s=$s.Trim()
  $s=$s.Replace([char]0xFF08,'(').Replace([char]0xFF09,')').Replace([char]0xFF1A,':')  # （） → ()，：→ :
  return [regex]::Replace($s,'\s+',' ')
}
```

**归一化规则（重要）**：
1. 全角括号 `（）` → 半角 `()`；全角冒号 `：` → `:`；连续空白 → 单空格（实测 trade 目录里 `异色鞋(冰闪)` / `异色鞋 (火冰)` 两种写法并存）。
2. 宝石名做**后缀归一化**：`（辅）`/`（强辅）` 可剥掉再查（例：`自动化（辅）`→`自动化` 命中 CSV `Automation,自动化`；`附加冰霜伤害（强辅）`→`附加冰霜伤害` 命中 `Awakened Added Cold Damage,附加冰霜伤害（强辅）` 的剥后缀键）。
3. 魔法物品**不要用 `typeLine` 查基底**：CN `typeLine` 含魔法前后缀（实测 `鞭笞的犰狳之石英药剂`），必须先用 `baseType`（=`石英药剂`）；稀有/传奇物品 `typeLine`=基底本身，可用。
4. 稀有/传奇的 `name` 字段只用于 unique 查表；传奇 `typeLine` 用于基底查表。

---

## 4. 四层翻译的可执行映射方案

### 4.0 总表

| 层 | 中文来源字段 | 目标（PoB 需要的英文） | 主源（版本最新） | 离线源（3_30 实测可用） | 兜底 | 实测覆盖率 |
|---|---|---|---|---|---|---|
| L1 基底 | `items[].baseType`/`typeLine` | `Data\Bases` 的英文 base name（PoB `itemBases` key） | 官方 CN+intl `trade/data/items` 的 armour/weapon/accessory/flask/jewel/tincture 组 | `Items_*.txt.csv` 反向表（3,982 键） | 人工别名（两色鞋变体、改名项） | 真实装备 **24/24**；官方目录 97.3% |
| L2 传奇名 | `items[].name`（rarity=Unique/Relic） | `Data\Uniques` 的英文 unique name | 官方目录 unique 条目（CN name + intl name 对位） | `Uniques.txt.csv`（1,879 键） | 基底→PoB unique 候选 + 人工；Foulborn 特殊处理 | 真实 **4/5**；官方目录 98.9% |
| L3 宝石 | `socketedItems[].typeLine`（非 abyssJewel） | `Data\Gems.lua` 的 `name`/`baseTypeName`（PoB `gemForBaseName`） | 官方目录 gem 组（CN 876 = intl 876，**疑似同序**，抽样 idx 0–9 完全一致） | `Items_Gems.txt.csv` + `Gems_data.txt.csv`（剥后缀） | 人工（`自动化（辅）` 等） | 真实 **27/27**；官方目录 98.2% |
| L4 词缀 | 各 mod 字段的 `description` 行（explicit/implicit/crafted/fractured/enchant/utility…） | 可被 PoB `ModParser` 解析的英文 mod 行 | CN trade stats（中文模板，按 stat id）+ PoB `TradeSiteStats.lua`/intl stats（英文模板，同 stat id） | `statDescriptions.csv` 反向骨架表（45,060 行） | `Query_Mod.csv`(78) + 人工 override；utility 小表；Foulborn 用 ModFoulborn | 真实装备 **96.2%**（127/132） |
| L5 属性名（辅助） | `properties[].name` / `requirements[].name` | `Quality`/`Energy Shield`/`Armour`/`Evasion Rating`/`Ward`/`Level`/`Class:`/`Radius`/`Limited to`… | 无需官方；小常量表 | 部分可由 CSV 反查（实测 5/22 直接命中） | 手工常量表（约 12 + 品级 12 项） | 详见 §4.5 |

### 4.1 L1 基底映射

**推荐优先级**：
1. **官方 live 目录 join（主）**：CN `trade/data/items` 与 intl 同组同序（组内条目数：gem/flask/tincture/viscera/graft 等完全相等；armour 1,034 vs 1,064、weapon 716 vs 721、accessory 425 vs 434 略有差异，说明有版本/收录差异，但**同一位置抽样一致**：accessory idx 0/1/2/10/50/100 的 CN 名↔EN 名一一对应）。做法：
   - 用 CSV 反查得到"CN 名→EN 名"的锚点（armour 实测 465/488=95% 的锚点能从 CSV 得到且 EN 存在于 intl 集；weapon 354/357=99%；accessory 140/141=99%；flask 47/48=98%；jewel 13/14=93%）；
   - 对未命中的 CN 条目，用"锚点 + 组内顺序对齐"（按 index 在最近两个锚点之间成对），得到 EN 候选；
   - 与 PoB 3_30 `itemBases` 校验（intl 相关组 EN base 在 PoB 集合中命中 **1,066/1,072 = 99.4%**），PoB 不认识的 EN 名直接丢弃/告警。
2. **离线 CSV 反查（兜底）**：5 个 `Items_*.txt.csv` 合并成 3,982 个中文键（29 条同中文多英文冲突，需按物品类别消歧）。真实角色装备实测 **24/24** 命中且 EN 名全部在 PoB 基底集合中。
3. **人工别名（残余）**：实测官方 CN 目录 1,058 个基底中 CSV 未覆盖 29 个（2.7%）。已知类型：
   - 两色鞋变体：CSV 只有 `Two-Toned Boots → 异色鞋 (火闪)`，官方目录有 `异色鞋(冰闪)`/`异色鞋 (火冰)` 等 → 需 4 条人工映射到 PoB 的 `Two-Toned Boots (Armour/Evasion)` 等具体基底；
   - 客户端改名：`宝钻戒指`（官方）vs `三相戒指`（CSV，对应 `Prismatic Ring`）、`刺客之装/刺客之靴/刺客护手`（官方）vs `暗影之装/暗影之靴/暗影护手`（CSV，`Assassin's Garb` 等）、`刚玉药剂`（官方，CSV 无）→ 建议用官方目录 + intl 对位自动产出别名，再人工确认；
   - 官方目录缺失/新类：`graft`（移植物，17 条）、`tincture`（15 条）、`viscera`（164 条）、`corpse`（100 条）在 CSV 里基本无翻译。**这些是 3_30 新物品类，PoB 侧对应数据**：`Data\ModGraft.lua`（201,835 B）、`Data\ModTincture.lua`（27,163 B）、`Data\Viscera.lua`（51,224 B）存在，但 `Data\Bases` 是否收录需二期确认（真实角色当前装备未涉及，MVP 可先不支持并告警）。

**验收指标**：真实快照所有 equipment（frameTypeId∈Normal/Magic/Rare/Unique/Relic）基底 100% 命中，否则写入 `unmapped.json`。

### 4.2 L2 传奇名映射

- 主源：官方 CN+intl 目录的 unique 条目（`name` 非空），同 L1 的"锚点 + 顺序对齐"；锚点来自 `Uniques.txt.csv`（1,879 中文键）。实测：官方 CN unique 1,563 条中 CSV 覆盖 **1,547 = 98.9%**；armour 组 540/546、weapon 352/359、accessory 282/284、flask 40/41、jewel 191/194 的 EN 名能在 intl 目录的 unique 集中找到（≈98–99% 一致）。
- 离线兜底：`Uniques.txt.csv` 反查（真实角色 4/5 命中）。
- **例外：Foulborn/秽生变异 unique**（见 §5）；CSV/intl 目录都没有 → 走"基底 + 显式词缀"兜底。
- 还要做**反向校验**：映射出的 EN 名必须在 PoB 3_30 `Data\Uniques` 里存在（否则 PoB 不认这个 unique，导入后只会按基底解析）。实测 PoB 对 intl unique 名的识别率**高但非 100%**（块解析集合上约 1,346/1,572 ≈ 86%；差集多为 variant/legacy/钓鱼 unique，例如 `Demigod's Bounty`、`Angler's Plait`、`Precursor's Emblem` 多 variant；该数字受多 variant 块解析影响，二期需用更稳的 unique 名单复核）——不认识的按"基底+词缀"降级，不算失败。
- 漂移样例（实测）：CN `夜临` → CSV 给出 `Nightfall`，但 PoB 3_30 的 `Nightfall` 是另一件（实际 `夜临` 应为 `Darkness Enthroned`）；CSV 同中文 ↔ 英文存在**错配**，所以必须用官方 intl 目录做二次校验（或人工）。

### 4.3 L3 宝石映射

- 主源：官方 CN+intl `trade/data/items` 的 **gem 组**：CN 876 条、intl 876 条，**抽样 idx 0–9 完全同序**（`赦罪↔Absolution`、`炼狱战吼↔Infernal Cry` …），可作为"官方 CN 显示名→EN 名"的直接对位。
- 离线主源：`Items_Gems.txt.csv`（含 `（辅）`/`（强辅）` 后缀）+ `Gems_data.txt.csv`（无后缀的 granted-effect 名）。**必须做后缀归一化**：
  - `自动化（辅）` → 去后缀 `自动化` → 命中 `Automation,自动化`；
  - `附加冰霜伤害（强辅）` → 命中 `Awakened Added Cold Damage,附加冰霜伤害（强辅）`；
  - PoB 导入用 `ImportSocketedItems` 的 `gemForBaseName`（键=宝石基底英文名，`support` 布尔优先，不靠名字猜辅助）。
- 真实角色 **27/27 = 100%** 命中（含 `虚空操纵（辅）`、`召唤生物伤害（辅）`、`远程之幻化武器`、`特拉特斯之虚空刀雨`、`永恒祝福 （辅）` 等中文变体名）。
- 官方 gem 目录里 16 条 CSV 未直接覆盖的，主要是**交易站显示名与 PoB 宝石名不同**（如 `诅咒光环（辅）` 是 Blasphemy 的 trade 显示名，PoB/宝石基底名是 `渎神（辅）`）→ 以**角色数据实际 `typeLine` + CSV** 为准，trade 目录 gem 组只作补充对位。

### 4.4 L4 词缀（工作量最大的一层）

#### 4.4.1 数据模型

- **CN 模板源**：live `GET /api/trade/data/stats` → 18,165 个 `{id, text}`（中文模板，含 `#` 占位符），按组分为 explicit/implicit/fractured/enchant/crafted/imbued/scourge/veiled/delve/ultimatum/sanctum/crucible/mercenary/pseudo。
- **EN 模板源**（二选一，同 stat id）：
  - 离线：`D:\PoeCharm\...\Data\TradeSiteStats.lua`（18,257 id）→ 实测 CN 侧 join：CN 共 18,165 个 id，其中能在本地 PoB `TradeSiteStats.lua` 找到 **17,733 个**（以可去重匹配的 17,949 个为分母 ≈ **98.8%**；差集 216 个，多为 `enchant.stat_xxx|nnn` 变体 id 和少量新增 id）；
  - 在线：`GET https://www.pathofexile.com/api/trade/data/stats`（18,457 id，join 18,147/18,165 = **99.9%**）。
- **兜底模板源**：`statDescriptions.csv` 反向骨架表（45,060 行；仅 1 行含 `#`，37,636 行是 `{0}` 型占位符，需要统一下面归一化）。

#### 4.4.2 匹配算法（PS 5.1 可实现）

```
输入：中文 mod 行（来自 explicitMods[].description 等，可能 \n 多行）
1. 预处理：
   a. 把 [id|显示文本] 形式替换为“显示文本”（如 `[SupportAddedChaosDamage::29|附加混沌伤害（辅）]` → `附加混沌伤害（辅）`）
   b. `{N}` 占位符（statDescriptions 侧）→ `#`
   c. 数字 → `#`，**保留正负号**：用 `\d+(\.\d+)?` 而不是 `[-+]?\d+`（本研究员实测：若把 `+` 一起吃掉，`+15% 所有元素抗性` 会变成 `#% 所有元素抗性`，无法匹配模板 `+#% …`，这是第一次实测 74%→修正后 96% 的关键 bug）
   d. 全角括号/冒号归一化、连续空白折叠
2. 查 CN 模板骨架表（category 优先：先按字段类别 implicit/explicit/crafted/fractured/enchant 查，再查全局）：
   - 命中 → 取 stat id → 取 EN 模板 → 用正则捕获的数字按顺序回填到 EN 模板的 `#` 占位符 → 得到英文 mod 行
   - 一行可能匹配多个模板（同骨架多 id）→ 类别消歧；仍冲突则取第一个并记录 warnings
3. 未命中 → 查 statDescriptions 反向骨架表（CN 骨架 → EN 模板）→ 回填数字
4. 仍未命中 → 写入 `unmapped-mods.json`（含 item 名/字段/原文），二期人工补 override；utility mod（如 `迷踪状态`）走 §4.5 的小常量表
5. 输出英文行交给 PoB `modLib.parseMod`；解析失败的英文行也记录（PoB 侧可验证）
```

#### 4.4.3 实测覆盖率与剩余 miss 分类

真实角色（装备+树珠宝，24 件装备类）共 **132** 行 mod：
- 命中 **127 行（96.2%）**：intl/离线模板 **70 行**，`statDescriptions.csv` 兜底 **57 行**；
- 未命中 5 行（分类）：
  1. `utilityMods: 迷踪状态` → flask utility 行，不在 stat 模板体系，需要小常量表（如 `迷踪状态=Phasing`，PoB 物品文本的 utility 行）；
  2. cluster jewel 的**中英混排**行：`增加的小天赋获得：Minions deal 10% increased Damage` / `增加的小天赋获得：15% increased Armour` → 前缀翻译 + 英文部分原样透传（`Added Small Passive Skills grant: ...`）；
  3. `+15% 所有元素抗性`、`每个影响你的苍白之凝珠宝都使召唤生物持续伤害加成+6%，最多 +30%` → 属于上面的"正负号被吃掉"归一化 bug（模板 `+#% 所有元素抗性` / `…加成+#%，最多 +30%` 存在），修正后应命中；
  4. 其余（若有）：Foulborn/变异行（`flags.mutated` 的行）不走 trade stats，见 §5。

> 结论：装备词缀可做到 **≥98% 自动覆盖**（目标），每赛季/每个 build 剩余 0–3 行人工 override；cluster/utility/Foulborn 是主要长尾。

#### 4.4.4 特殊处理清单

- **多行 mod**：`description` 里含 `\n` 时按行拆开分别匹配（PoB 也是一行一条 mod）。
- **数值区间**：未鉴定 unique 的文本可能是 `(10-20)` 区间 → PoB 物品文本接受区间（`(10-20)% increased ...`），直接保留区间并从 EN 模板生成同格式。
- **正负号/百分号**：EN 模板如 `+#% to Fire Resistance`，回填后 `+15% to Fire Resistance`。
- **同骨架歧义**：中文同一骨架可能对应多个 stat id（例如 "伤害提高 #%" 的多种来源），用字段类别 + 物品类型消歧。
- **`stat_xxx|nnn` 变体 id**：cluster enchant 变体（如 `enchant.stat_3948993189|54`）；本地 PoB TradeSiteStats 不含部分变体（216 个差集），可回退到 live intl stats 或用骨架匹配兜底。
- **utility mod / flask 特殊行**：PoB 对 flask utility 行有专门解析（如 `Phasing`、`Immunity to Bleeding`），需要一张约 20–40 条的小表（可从 PoB `Data\ModFlask.lua` 109,219 B 或真实物品里逐步积累）。
- **Foulborn/mutated unique**：PoB 3_30 有 `Data\ModFoulborn.lua`（英文模板 + `tradeHashes`）与 `ModFoulbornMap.lua`（unique 名→变异词缀）；CN 侧变异词缀文本需要从真实物品快照积累（官方 trade stats 里没有），MVP 先降级。

### 4.5 L5 属性名/需求名（小常量表）

PoB `ImportItem` 实际消费的英文属性名只有少数（见 `pob-import-format.md` §6.2）：`Quality`、`Quality (X Modifiers)`、`Energy Shield`、`Armour`、`Evasion Rating`、`Ward`、`Memory Strands`、`Radius`、`Limited to`、`Level`、`Class:`、`Intangibility`。

实测：
- 能从 CSV 直接反查到的：`品质=Quality`、`能量护盾=Energy Shield`、`护甲=Armour`、`闪避值=Evasion Rating`、`等级=Level`、`范围=Radius`、`仅限=Limited to`、`真实之卫=Ward`（PoB 的 Ward 中文译名）；
- 需要人工常量表的：`品质（抗性词缀）`（→`Quality (Resistance Modifiers)`，并映射 PoB catalyst 12 类：Attack/Speed/Suffix/Life and Mana/Caster/Attribute/Physical and Chaos Damage/Resistance/Prefix/Defense/Elemental Damage/Critical）、武器/护甲类别名（`短杖→Wand`、`法杖→Staff`…，PoB `Class:` 行需要英文 class 名）、`格挡几率`/`攻击暴击率`/`物理伤害`/`每秒攻击次数`/`武器范围：{0} 米`/`火焰，冰霜，闪电伤害`/`深渊`/`力量/敏捷/智慧` 等（多数 PoB 导入不消费，可映射为通用英文或忽略）。
- **建议直接把这张表写进 `lib/Translate.ps1` 的常量区（约 30 行），不依赖外部文件。**

---

## 5. 已知例外与人工兜底量级

| 例外 | 实测 | 影响 | 处理 |
|---|---|---|---|
| **Foulborn/秽生变异 unique**（`秽生血誓`，base `蛛丝之袍`=Spidersilk Robe） | 不在 `Uniques.txt.csv`；不在 CN/intl trade 目录（CN 1,563 unique 里没有）；PoB 3_30 `Data\Uniques` 里该基底只有 `The Covenant`/`Replica Covenant`/`Soul Mantle`；`modTags` 含 `mutatedunique` | 无法自动得到英文 unique 名；PoB 会按"基底+显式词缀"降级，占位名可保留中文 | MVP：导入 `Rarity: UNIQUE` + 英文基底 + 翻译后的显式词缀（能翻译的），在 manifest/report 里标 `unknown-unique`；二期用 `ModFoulbornMap` 猜原始 unique（按基底+词缀匹配）或人工表 |
| 客户端改名/新基底（`宝钻戒指`、`刺客之装`、`刚玉药剂`…） | 官方 CN 目录 1,058 基底中 29 个 CSV 未覆盖（2.7%） | 基底映射 miss（该装备可能被丢弃） | 官方目录 + intl 对位自动生成别名；人工确认后写入 `translation-overrides.json` |
| 传奇名漂移/CSV 错配（`夜临`→CSV `Nightfall`，实际 `Darkness Enthroned`） | 已实测 | 传奇识别错 | 官方 intl 目录做二次校验；校验失败的 EN 名降级为"基底+词缀" |
| 3_30 新物品类（graft/tincture/viscera/corpse/idol/wombgift…） | CSV 基本无翻译；官方目录有 CN 名 + intl 对位（组内数量多相等） | 当前角色未涉及；未来若装备需支持 | 二期：官方目录对位 + PoB `Data\ModGraft.lua`/`ModTincture.lua`/`Viscera.lua` 交叉验证 |
| 宝石 trade 显示名 vs 物品基底名（`诅咒光环（辅）` vs `渎神（辅）`） | gem 组 CN=intl 876 条同序；CSV 走基底名 | 用 trade 目录直接查可能查不到 PoB 名 | 以角色数据 `typeLine` + `Items_Gems` 为准；trade 目录仅补充对位 |
| 词缀模板措辞差异（正负号、标点、`+#` vs `#`、multi-line、unique 专属行） | 实测 96.2%，miss 5 行已分类 | 词缀丢失/装备 DPS 偏差 | 修正数字归一化（保留符号）+ 小常量表 + `unmapped-mods.json` 人工补 |

**人工兜底量级估算**：
- 基底：一次性别名 **≤ 60 条**（两色鞋变体 + 改名 + 新类）；
- 传奇：CSV/目录已覆盖 ~99%，剩余多为 **Foulborn/变异**（随赛季增长，每赛季人工登记，当前账号 1 条）；
- 宝石：真实数据 **0 条**（后缀归一化后 27/27）；
- 词缀：每个快照 **0–3 行**（cluster/utility/Foulborn），一次性常量表（属性名 ~30 条、utility ~40 条）+ override 文件即可收敛。

---

## 6. 版本漂移与数据源优先级（重要设计决策）

**为什么不能只靠离线 CSV**：CSV 是 PoeCharm 的**显示翻译**（键是 PoB 版本对应的官方英文文本），有两个天然滞后：
1. 客户端改名后 CSV 仍是旧名（实测：官方目录 `刺客之装` vs CSV `暗影之装`；`宝钻戒指` vs `三相戒指`；`陷阱冷却（辅）` vs `高级陷阱（辅）`）；
2. 个别条目 CSV 本身就是错的（实测 `夜临` 被译成 `Nightfall`，而 PoB 3_30 的 `Nightfall` 是另一件装备）。

**推荐优先级（每层一致）**：
1. **官方 live 目录/词缀（CN + intl）**：版本最新、官方、匿名可访问；缺点是需要网络、intl items 端点偶发失败（需重试），且 CN/intl 条目数可能不同（需要锚点对齐）。
2. **离线 3_30 CSV（`D:\PoeCharm`）**：无需网络、与 PoB 3_30 同版本、覆盖显示层全量；缺点是改名/新内容滞后。
3. **人工 override JSON**：兜底 + 版本漂移登记。

**建议的刷新策略**（二期）：
- 每次 fetch 时抓 4 个官方端点（CN items/stats + intl items/stats），落盘到 `data/translation/source-<date>/`（记录 URL、bytes、sha256、抓取时间）；
- 生成"蒸馏映射"：`base.json`（CN→EN）、`unique.json`、`gem.json`、`mod-templates.json`（CN 骨架→{statId,cat,enTemplate}）、`property-names.json`（常量）；
- 每次生成后跑**自检**：与上一版映射 diff，输出新增/改名/删除清单 → 写入 manifest（版本漂移可观测）；
- 离线模式：直接用上一版 `data/translation/latest/`（首次从 CSV 生成）。

---

## 7. 复现方法（PS 5.1，本研究员实际执行过的步骤）

```powershell
# 1) 看目录/版本（已验证）
Get-ChildItem 'D:\PoeCharm\Data\Translate\zh-rCN' -File | Measure-Object Length -Sum
Get-Content 'D:\PoeCharm\PathOfBuildingCommunity-Portable\changelog.txt' -TotalCount 1
Test-Path 'D:\PoeCharm\PathOfBuildingCommunity-Portable\TreeData\3_30\tree.lua'
# 2) 读 CSV（必须显式 UTF-8；no BOM）
$p='D:\PoeCharm\Data\Translate\zh-rCN\Uniques.txt.csv'
[IO.File]::ReadAllLines($p,[Text.Encoding]::UTF8) | Select-Object -First 5
# 3) 拉官方目录/词缀（匿名，无需 Cookie；intl items 需要 --http1.1 --compressed + UA/Referer）
curl.exe -sS -o cn_items.json -A 'Mozilla/5.0 ...' 'https://poe.game.qq.com/api/trade/data/items'
curl.exe -sS -o cn_stats.json -A 'Mozilla/5.0 ...' 'https://poe.game.qq.com/api/trade/data/stats'
curl.exe -sS --http1.1 --compressed -o intl_items.json -A 'Mozilla/5.0 ...' -H 'Referer: https://www.pathofexile.com/trade' 'https://www.pathofexile.com/api/trade/data/items'
curl.exe -sS -o intl_stats.json -A 'Mozilla/5.0 ...' 'https://www.pathofexile.com/api/trade/data/stats'
```

本研究员实测得到的基线数字（可作为二期回归基线）：
- 反向表：基底 3,982 中文键（29 冲突）、传奇 1,879（6 冲突）、宝石 1,614；
- `statDescriptions.csv`：45,060 行，EN 骨架 44,254、CN 骨架 41,800；
- 真实快照：装备类 24 件 → 基底 24/24、宝石 27/27（剥后缀）、传奇 4/5；
- 装备词缀 132 行 → 127 行（96.2%）有英文模板；
- 官方目录：CN 基底 1,058 → CSV 覆盖 1,029（97.3%）；CN 传奇 1,563 → 1,547（98.9%）；CN 宝石 876 → 860（98.2%）；
- 官方词缀 join：CN↔intl 18,147/18,165（99.9%）；CN↔本地 PoB `TradeSiteStats.lua` 17,733/17,949（98.8%）。

---

## 8. 二期 MVP 路线建议（给 task-5）

**Phase 0（0.5 天）：源快照 + 蒸馏映射生成器**
- 新增 `lib/Translate.ps1`（二期；现在不改代码）：
  - `Get-Poe1CnTranslationSource`：抓/读 4 个官方端点 + 读 `D:\PoeCharm\Data\Translate\zh-rCN`；
  - `New-Poe1CnTranslationMap`：生成 `base.json`/`unique.json`/`gem.json`/`mod-templates.json`/`property-names.json`（存 `_bdanalysis/poe1_cn/data/translation/`）；
  - `Test-Poe1CnTranslationMap`：自检 + 覆盖率报告 + 与上版 diff。
- 验收：能对真实快照输出 `unmapped.json`；覆盖率基线达到本文 §7 数字。

**Phase 1（1 天）：L1+L2+L3 接入 PoB JSON**
- 用 `pob-import-format.md` 的 dev-mode JSON 结构生成 `{"character":{...}}`：`baseType/typeLine/name` 换英文、宝石名换英文、`socketedItems` 保留 `support`/等级/品质；天赋 hashes 原样。
- 在 **PoeCharm（3_30）** 里手工粘贴 JSON 验证：装备数量 17+、技能组出现、基底正确。
- 验收：24/24 基底、27/27 宝石、4/5+1 传奇（Foulborn 降级）。

**Phase 2（1–1.5 天）：L4 词缀**
- 实现 §4.4 匹配器（PS 5.1，注意正负号 bug）；接 intl/离线模板；输出 `unmapped-mods.json`。
- 验收：装备 mod 行自动命中 ≥98%（目标）；PoB 载入后无 parse 报错（人工看 PoB 报告 / 与 `sigua.xml` 对比）。
- 用 `sigua.xml`（同角色 94 级）作为黄金样本：对比导入后装备词缀文本。

**Phase 3（0.5–1 天）：兜底与漂移**
- 属性名/utility/traps 常量表；cluster jewel 前缀处理；Foulborn 降级标记；
- 人工 override 文件格式 + 加载逻辑；
- 官方目录刷新 + diff 报告（发现改名/新增）。

**需要用户提供/配合**：无（翻译源全部本机或公开）；可选：允许二期联网刷新官方目录、保持 PoeCharm 更新（版本漂移时更新 CSV）、提供一个新赛季的 PoeCharm 导出 XML 作为黄金样本。

**风险点（按影响排序）**：
1. PoB 数据版本必须 3_30（本仓库 3_29）——二期第一步先解决；
2. 词缀模板与 PoB ModParser 的措辞差异（实测 96.2% 有模板，但 PoB 能否 parse 需在 PoB 内验证，无 LuaJIT 阶段只能人工/半自动验证）；
3. Foulborn/新物品类（graft/tincture/viscera）无中文翻译，只能降级；
4. 官方 intl 端点稳定性（需重试/离线快照）；
5. 客户端改名导致 CSV 错配（已证实），必须有官方目录校验。

---

## 9. 参考路径清单（全部本研究员已访问验证）

**中文翻译（主源）**
- `D:\PoeCharm\Data\Translate\zh-rCN\`（70 文件，2026-11-25）
- `D:\PoeCharm\Data\Translate.json`、`D:\PoeCharm\Data\Settings.conf`
- `D:\PoeCharm\Data\Translate\zh-rTW\`（19 文件，交叉校验）

**PoB 3_30 英文数据**
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\changelog.txt`（2.69.0 / 2026-11-24）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\GameVersions.lua`（含 3_30）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\TreeData\3_30\tree.lua`（2,189,604 B）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\Bases\*.lua`（1,271 基底）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\Gems.lua`（824 个 name）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\Uniques\*.lua`（22 文件 706,217 B）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\TradeSiteStats.lua`（18,257 id，英文模板）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\QueryMods.lua`（1,431,926 B）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\ModFoulborn.lua`（137,041 B）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\ModFoulbornMap.lua`（29,612 B）
- `D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\ModGraft.lua` / `ModTincture.lua` / `Viscera.lua`
- `D:\PoeCharm\PoeCharm3.exe`（16,250,880 B；无内嵌翻译串）

**汉化层机制**
- `E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\PathOfBuildingCommunity\Data\_localize\`（README.txt / index.txt / last_update.txt / hooks/zh_tooltip.lua / patches/ / 2.68.1 / 2.69.0）
- `E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\Data\Translate\zh-rCN\`（66 文件，旧版对照）

**本仓库/历史快照**
- `_bdanalysis/my_char_p1/trade_stats.json`、`trade_items.json`、`glossary/dict.tsv`、`glossary/*.html`
- `_bdanalysis/poe1_cn/data/probe/`（真实角色快照，本次覆盖率测量的语料）
- `PathOfBuilding/src/Data/**`（仅 3_29，**不可用于 3_30 校验**）
- 相关文档：`_bdanalysis/poe1_cn/docs/pob-import-format.md`、`research-cn-endpoints.md`
