# 国服角色数据 → Path of Building 导入格式研究（二期 task-5 基础）

> 文档版本：v1
> 结论时间：**2026-12-02**，基于本仓库 PoB 源码 + 本机已安装的 PoeCharm（`D:\PoeCharm`）+ 国服实测数据（`_bdanalysis/poe1_cn/data/probe/`）
> 标注：**[已验证]** = 源码/文件/实测直接确认；**[高可信]** = 源码推断或多来源；**[推测]** = 需实验。
> 范围：只研究"把国服 `get-items` / `get-passive-skills` 数据变成 PoB 可计算的 build"；不改任何代码，只给二期实现依据。

---

## 0. 结论摘要

| 方案 | 可行性 | 主要障碍 | 推荐度 |
|---|---|---|---|
| **A. 复用 PoeCharm3 已有导出**（用户/脚本侧手动导入一次，产出 build XML，二期读取 XML） | **现在就能做**（本机已有同角色 `sigua.xml`） | 需要一次人工操作；PoB 数据版本要 ≥3_30 | ⭐⭐⭐⭐⭐（二期 MVP） |
| **B. 生成 PoB build XML**（我们侧从国服 JSON 自己写 XML） | 结构完全可写（格式已摸清） | **中文物品名/词缀/宝石名需要 CN→EN 翻译层**；3_30 树/数据版本 | ⭐⭐⭐（中期，工作量大但可控） |
| **C. 生成 dev-mode JSON**（PoB 的 `importCodeIn` JSON 格式） | 格式极简（一个 JSON 对象） | 与 B 相同：`ImportItem`/`parseMod` **只认英文**；无翻译则物品被整体丢弃 | ⭐⭐⭐（与 B 共享翻译层，工作量更小） |
| **D. 给 ImportTab 加"腾讯国服"realm**（像中文 PoB fork 那样在 PoB 内直接抓） | 抓取部分有现成参考实现 | ①中文数据仍进不了 `itemBases`/`gemForBaseName`/`ModParser`；②PoB lcurl 环境 + 版本升级维护 | ⭐（不建议单独做；只在 B/C 的翻译层完成后才有意义） |
| **E. Headless 自动计算**（LuaJIT 跑 `HeadlessWrapper.lua`，加载 XML/JSON 输出 `mainOutput`） | 官方提供 wrapper | **本机无 LuaJIT**（需单独安装）；无 subscripts 等 API 限制 | ⭐⭐⭐（二期增强，非 MVP 必需） |

**关键事实**：国服 JSON 里 **class / ascendancy 名是英文**（`Necromancer`/`Witch`），**天赋是数字 hash**——这两块**零翻译**；但 **物品 baseType/typeLine/name、宝石 typeLine、词缀文本、properties 名（"能量护盾"/"等级"）全是中文**，而 PoB 的导入代码全部按英文硬编码查表/解析。因此**翻译层是整个二期成败的关键**，不是可选项。

---

## 1. 证据来源（本地可复查）

| 内容 | 路径 / 位置 |
|---|---|
| 上游 PoB 导入逻辑（英文） | `PathOfBuilding/src/Classes/ImportTab.lua`（dev-mode JSON：610–642；`ImportPassiveTreeAndJewels`：1131–1253；`ImportItemsAndSkills`：1381–1491；`ImportItem`：1497–1821；`ImportSocketedItems`：1823+；`Save`：746–773） |
| PoB 存档格式 | `PathOfBuilding/src/Modules/Build.lua`（`buildMode:SaveDB` 2277–2301；`LoadDB` 附近）；`PathOfBuilding/src/HeadlessWrapper.lua`；`PathOfBuilding/src/Classes/CalcsTab.lua:441–460`（`BuildOutput`/`mainOutput`） |
| 真实 PoE1 构建样本（同角色） | `D:\PoeCharm\PathOfBuildingCommunity-Portable\Builds\s31召唤远程幻化武器\sigua.xml`（43 KB，2026-12-01，Necromancer/Witch Lv94，`treeVersion=3_30`） |
| 中文 PoB fork（PoeCharm3）的国服导入参考实现 | `E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\PathOfBuildingCommunity\Classes\ImportTab.lua`（realm 18–31；`SiteRequestParams`/Cookie 795–822；`TencentAccountName` 824–829；CN 分支 750–1010；**POBCHAR1 剪贴板格式 544–620**） |
| 中文翻译数据（英文↔中文） | `E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\Data\Translate\zh-rCN\*.csv`（`Items_*.txt.csv`、`Gems_data.txt.csv`、`Uniques.txt.csv`、`statDescriptions.csv` 4.7MB、`passiveTree.csv` 等）+ `D:\PoeCharm\Data\Translate\zh-rCN` |
| 国服真实响应 | `_bdanalysis/poe1_cn/data/probe/{items,passives}.json`（2026-12-02 实测） |
| 接口事实 | `_bdanalysis/poe1_cn/docs/research-cn-endpoints.md` |

---

## 2. 方案 C 基础：PoB dev-mode JSON 格式（最省事的输入）

### 2.1 触发方式 [已验证-源码]

`ImportTab.lua:610-642`：

```lua
-- 仅在 dev 模式 + 输入以 { 开头、以 } 结尾时走 JSON 分支
if launch.devMode and urlText:match("^%{.*%}$") ~= nil then
    local jsonData = dkjson.decode(urlText)
    if not jsonData.character then error("character missing") end
    jsonData = jsonData.character                    -- ← 注意：解开一层
    if not jsonData.equipment or not jsonData.passives then error(...) end
    self.importCodeJson = jsonData
```

点 Import 时（同文件 702–706）：

```lua
if self.importCodeJson then
    self:ImportItemsAndSkills(self.importCodeJson, true, true, false)
    self:ImportPassiveTreeAndJewels(self.importCodeJson, true)
```

- **dev 模式如何开启**：`Launch.lua:59-63`：当从源码目录运行（`manifest.xml` 是远程样式、没有 `Version/branch/platform`）→ 自动 `launch.devMode = true`。本仓库 `PathOfBuilding/manifest.xml` 就是这种远程样式，**直接 `Path of Building.exe` 从仓库目录跑就是 dev 模式**。也可在启动/调试时手工置 `launch.devMode=true`。[高可信]
- 入口 UI：Import 页 "Build Sharing → To import a build, enter URL or code here" 输入框粘贴 JSON。
- JSON 必须是**单行或至少整体能匹配 `^{.*}$`**（`.*` 在 Lua 模式里默认不跨行？Lua 的 `.` 匹配任意字符含换行，所以多行 JSON 也可以，最后一个字符必须是 `}`）。

### 2.2 JSON 结构（`character` 里放什么）

```json
{
  "character": {
    "name": "YourCharacter",
    "class": "Necromancer",
    "league": "S31赛季",
    "level": 94,
    "experience": 0,
    "equipment": [ /* get-items 的 items[] 原样，20 件 */ ],
    "guardian": null,
    "passives": { /* get-passive-skills 的整个响应对象 */ },
    "jewels": [ /* = passives.items，7 个树珠宝 */ ]
  }
}
```

映射依据（[已验证-源码]）：

| JSON 路径 | 来源 | 消费函数 |
|---|---|---|
| `character.name` | `get-characters[].name` | 窗口标题/存档 |
| `character.class` | `get-characters[].class`（**英文**，如 `Necromancer`） | `ImportPassiveTreeAndJewels` → `ImportFromNodeList(class,...)` |
| `character.league` | `get-characters[].league`（中文，`S31赛季`） | 只用于 `charData.league:match("Ruthless")`，中文无影响 |
| `character.level` | `get-characters[].level` | `build.characterLevel` |
| `character.equipment` | `get-items.items` | `ImportItemsAndSkills` 遍历 `ImportItem` |
| `character.guardian` | 无（国服不返回）→ `null` | 可选（幻化守卫装备） |
| `character.passives` | `get-passive-skills` 整个对象 | `ImportPassiveTreeAndJewels` |
| `character.jewels` | `get-passive-skills.items` | 树珠宝导入 |

`passives` 对象内部字段（PoB 直接消费，[已验证-源码]）：

| 字段 | 国服实测 | PoB 用途 |
|---|---|---|
| `hashes` | `[1203,1593,...]` 116 个整数 | 天赋节点 id（**零翻译**） |
| `hashes_ex` | `[]` | 额外树/武器组节点 |
| `mastery_effects` | `{"25535":30612,...}` | 专精效果，键/值字符串→`tonumber` |
| `skill_overrides` | `{}`（本账号空） | 符文/纹身等覆盖；**非空时有崩溃风险**（§3.3 坑 6） |
| `jewel_data` | `{"<jewel id>":{...}}` | 星团珠宝数据 |
| `items` | 7 个树珠宝 | 见 `character.jewels` |
| `ascendancy` | `3`（数字） | 升华 class id（与 `alternate_ascendancy` 区分） |
| `alternate_ascendancy` | `0` | 升华替代树（site 响应是数字，OAuth 是字符串） |
| `bandit_choice` / `pantheon_major` / `pantheon_minor` | **国服响应没有** | 缺失 → PoB 会把 bandit/神格设为 `None`（见坑 5） |

### 2.3 PoeCharm fork 的 "POBCHAR1" 剪贴板格式（可直接借用）

中文 PoB fork 定义了一个便于浏览器插件产出的**压缩载体**（`fork ImportTab.lua:544–620`）：

```
POBCHAR1:<base64(Deflate(JSON))>
```

其中 JSON 结构：

```json
{
  "character": { "name": "YourCharacter", "class": "Necromancer", "league": "S31赛季", "level": 94, ... },
  "items":     { "items": [ ... ], "guardian": null },
  "passives":  { ...get-passive-skills 响应... }
}
```

导入时它做的转换（与 §2.2 等价）：

```lua
charData = copyTable(data.character)
charData.equipment = data.items.items
charData.guardian  = data.items.guardian
charData.passives  = data.passives
charData.jewels    = data.passives.items
-- 过滤掉 tree.tattoo.nodes[name] 不存在的 skill_overrides（防止 nil 索引崩溃）
```

**对我们的价值**：这是社区已经验证过的"浏览器侧取数 → 压缩 → PoB 导入"载体格式；如果二期要做浏览器插件/bookmarklet，直接沿用 `POBCHAR1` 约定即可（fork 已能读）。但**它不解决翻译问题**——fork 依赖浏览器插件在网页侧把中文物品翻译成英文（见 §4）。

---

## 3. 方案 B 基础：PoB build XML 结构（`sigua.xml` 实测解剖）

`buildMode:SaveDB`（`Build.lua:2277`）由 `Build` + 各 saver（Items/Skills/Tree/Config/Notes/Party/TreeView/Import/Calcs）拼出 XML；PoE1 根节点是 **`<PathOfBuilding>`**（PoE2 是 `<PathOfBuilding2>`）。真实样本 `sigua.xml` 的顶层：

```
<PathOfBuilding>
  <Build   ascendClassName=... className=... level=... bandit=... pantheonMajorGod=... pantheonMinorGod=...
           mainSocketGroup=... characterLevelAutoMode=... targetVersion="3_0" viewMode="SKILLS">
      <PlayerStat stat="..." value="..."/> ×113      ← 计算结果缓存，可省略
  </Build>
  <Calcs>...</Calcs>                                 ← 缓存，可省略（PoB 重算）
  <Config activeConfigSet="1"><ConfigSet id="1" title="Default"/></Config>
  <Import exportParty="false"/>                      ← ImportTab:Save 写入（lastRealm/lastLeague/lastAccountHash/lastCharacterHash/importLink）
  <Items activeItemSet="1" showStatDifferences="true" useSecondWeaponSet="false">
      <Item id="1">Rarity: UNIQUE
Corpseblood Vow                 ← 物品文本必须是英文（翻译后的结果）
Spider Silk Robe
Unique ID: <64hex id>
Item Level: 84
Quality: 20
LevelReq: 72
Implicits: 1
+22% to Chaos Resistance
...
</Item>
      ...
      <ItemSet id="1" useSecondWeaponSet="false">
          <Weapon 1 itemId="12" itemPbURL="" name="Weapon 1"/>
          ...
      </ItemSet>
      <TradeSearchWeights/>
  </Items>
  <Notes/>
  <Party ShowAdvanceTools="false" append="false" destination="All"/>
  <Skills activeSkillSet="1" defaultGemLevel="normalMaximum" defaultGemQuality="0"
          showLegacyGems="false" showSupportGemTypes="ALL" sortGemsByDPS="true" sortGemsByDPSField="CombinedDPS">
      <SkillSet id="1">
          <Skill enabled="true" mainActiveSkill="1" mainActiveSkillCalcs="1" slot="Body Armour">
              <Gem count="1" enableGlobal1="true" enableGlobal2="false" enabled="true"
                   gemId="Metadata/Items/Gems/SupportGemVoidManipulation"
                   level="20" nameSpec="Void Manipulation" quality="8"
                   skillId="SupportVoidManipulation" variantId="SupportVoidManipulation"/>
          </Skill>
      </SkillSet>
  </Skills>
  <Tree activeSpec="1">
      <Spec title="Default" treeVersion="3_30" classId="3" ascendClassId="3"
            secondaryAscendClassId="0" clusterHashFormatVersion="2"
            nodes="1203,1593,..." masteryEffects="{25535,30612},{32241,47642}">
          <WeaponSet1 nodes="..."/>
          <WeaponSet2 nodes="..."/>
          <Sockets/>
          <Overrides dexNodes="..." intNodes="..." strNodes="..."/>
      </Spec>
  </Tree>
  <TreeView zoomLevel="..." zoomX="..." zoomY="..." searchStr="" showStatDifferences="true"/>
</PathOfBuilding>
```

**加载器行为**（`Build.lua` `LoadDB` 附近）：按元素名查找各 section；`pairs()` 写入顺序不保证，因此**XML 中 section 顺序不重要**（[高可信]）。`Calcs/PlayerStat` 是缓存，PoB 打开时重算，可省略。

**资源/版本事实 [已验证]**：
- 样本 `sigua.xml`：`Build targetVersion="3_0"`（PoE1 的 live 目标版本，见 `GameVersions.lua:liveTargetVersion="3_0"`），`Spec treeVersion="3_30"`，`classId=3`（Witch）、`ascendClassId=3`（Necromancer）。
- 本仓库 checkout：`GameVersions.lua` 的 `treeVersionList` 只到 **3_29**，`TreeData/` 也没有 3_30 → **本仓库 PoB 无法正确加载 S31（3_30）的树**（会提示版本转换/错位）。
- 本机 `D:\PoeCharm\PathOfBuildingCommunity-Portable`：`TreeData/` 含 **3_30**，能打开 `sigua.xml`。二期若要在本仓库 PoB 里做计算，必须先 `git pull` 更新 PoB 到支持 3_30 的版本（或把 `TreeData/3_30`、`Data/` 的 3.30 数据一起更新）。
- 天赋树 `classId` 映射（3_30 树数据顺序）：`0=Scion, 1=Marauder, 2=Ranger, 3=Witch, 4=Duelist, 5=Templar, 6=Shadow`；**升华 id 建议以已生成的 build XML 为准**（本角色 Witch 的 `ascendClassId=3` = Necromancer，与 3_30 `tree.lua` 中 Occultist=0/Elementalist=1/Necromancer=2 的 0 基顺序不一致，PoB 内部另有 1 基映射 → 不要手算，取现成值或从 PoB 导出一次校准）。
- 节点列表 `nodes` 直接来自国服 `hashes`（整数，逗号分隔）；`masteryEffects` 格式 `{nodeId,effectId},...`，来自 `mastery_effects`。

**物品文本块（`<Item>` 内是 PoB 自己的物品文本）**：`Rarity: <rarity>` + 名称/基底 + `Unique ID:` + `Item Level:` + `Quality:` + `LevelReq:` + `Implicits: N` + 词缀行（支持 `{crafted}`、`{fractured}`、`{rune}` 等前缀）。生成 XML 时，这部分是**最容易出错**的地方：必须把国服 JSON 的 `properties`/`requirements`/mods 重新拼成 PoB 英文物品文本（或走 `Item:BuildAndParseRaw()` 的同一格式）。**建议：不要手写 XML 文本，优先走方案 C 的 JSON 路径让 PoB 自己从 JSON 组装 item**——除非 JSON 路径被版本限制卡死。

---

## 4. 核心难点：中文 → 英文翻译层（A/B/C/D 共同障碍）

PoB 的导入代码对以下内容**只认英文**（[已验证-源码]）：

| 数据 | PoB 代码 | 中文数据会怎样 |
|---|---|---|
| 物品基底 `itemData.typeLine/baseType/name` | `ImportItem` 1497+：`self.build.data.itemBases[item.baseName]`（英文 key）；稀有/魔法物品用 `typeLine` 当 baseName | `item.base` 为 nil → **整件物品被 `return` 丢弃**（1567–1569 行 `if not item.base or not item.rarity then return end`） |
| 物品 `properties[].name` | 1590–1638：`"Quality"`, `"Quality (Attack Modifiers)"`, `"Radius"`, `"Limited to"`, `"Energy Shield"`, `"Armour"`… | 中文 `"品质"/"能量护盾"/"护甲"` 全部不匹配 → 品质/护甲/ES/radius/limit 丢失（物品仍在，但数值错） |
| `requirements[].name` | 1661–1671：`"Level"`, `"Class:"` | 中文 `"等级"` 不匹配 → 需求不导入（影响不大） |
| 宝石 `socketedItem.typeLine` | `ImportSocketedItems` 1832+：`self.build.data.gemForBaseName[normalizedBasename:lower()]`（英文 key） | 中文 `虚空操纵（辅）` 查不到 → **宝石被跳过**（技能组为空） |
| 词缀行（implicit/explicit/crafted/fractured/mutated…） | `modLib.parseMod(line)`（`Modules/ModParser.lua`，英文正则/模板） | 中文行全部解析失败 → 词缀不生效（物品只剩基底属性） |
| `class` / 升华 | `ImportFromNodeList(class,...)`（`main.tree[ver].classes` 英文名） | **国服返回英文**（`Necromancer`）→ 不需要翻译 ✅ |
| 天赋节点 | 数字 hash | 不需要翻译 ✅ |
| league | 只用于 `Ruthless` 匹配 | 中文无影响 ✅ |

**结论**：最少需要 4 张"中文→英文"映射 + 1 个词缀模板反向翻译器：

1. **基底**（`typeLine`/`baseType`）→ 英文 base type（`Data/Bases/*.lua` 的 key）
2. **传奇名**（`name`）→ 英文 unique name（`Data/Uniques/*.lua`）
3. **宝石名**（`socketedItems[].typeLine`，注意国服带 `（辅）` 后缀）→ 英文 gem base（`Data/Skills/*.lua`；`support` 字段已有，不必靠名字判断辅助）
4. **词缀行** → 英文 mod line（`Data/Translate/zh-rCN/statDescriptions.csv` 可作为英中模板对照；数值/范围需要按 `#` 占位符做正则反向匹配）
5. 可选：`properties`/`requirements` 行名（`品质→Quality`、`等级→Level`、`能量护盾→Energy Shield`…）

**现成翻译数据**（本机已安装，只读可复制参考，注意版权/版本）：
- `E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\Data\Translate\zh-rCN\`：
  - `Items_Weapons.txt.csv` / `Items_Armour.txt.csv` / `Items_Accessories.txt.csv` / `Items_Jewels.txt.csv` / `Items_Flasks.txt.csv` / `Items_Gems.txt.csv`（物品文本英中对照）
  - `Uniques.txt.csv`（传奇名）
  - `Gems_data.txt.csv` + `Gems_data.csv`（宝石）
  - `statDescriptions.csv`（4.7MB，属性文本模板英中对照 ← **词缀翻译的关键**）
  - `passiveTree.csv`、`tree_sd.csv`（天赋名/描述）
  - `_skill_list_translate.log` / `_tooltip_translate.log`（翻译过程日志，含未命中项，可评估覆盖率）
- 中文 PoB fork 只在**显示层**用这些 CSV（`Tooltip.lua:156`、`GemSelectControl.lua:79` 等），**导入层没有翻译**——也就是说 fork 的"直接抓国服"路径同样会被中文名卡住；社区实际用的是**浏览器插件在网页侧翻译后产出 POBCHAR1**（见 §5.1 证据）。这反过来说明：翻译必须做，且社区已经证明可行。

---

## 5. HeadlessWrapper：命令行加载 build 并输出计算结果（方案 E）

### 5.1 用法 [已验证-源码]

`PathOfBuilding/src/HeadlessWrapper.lua`（75 行）是官方 headless 入口：

```lua
dofile("_SimpleGraphic.def.lua")   -- 假的 SimpleGraphic API
dofile("Launch.lua")               -- 正常启动
runCallback("OnInit"); runCallback("OnFrame")
build = __mainObject__.main.modes["BUILD"]   -- 全局 build 对象

-- 现成 helper：
loadBuildFromXML(xmlText, name)     -- 等价 main:SetMode("BUILD", false, name, xmlText)
loadBuildFromJSON(characterJSON)    -- 解码 JSON → importTab:ImportItemsAndSkills(input) + ImportPassiveTreeAndJewels(input)
```

- 运行前提：**CWD 必须是 `PathOfBuilding/src/`**（wrapper 用相对路径 `dofile`）；需要 **LuaJIT**（或兼容 Lua 5.1）可执行文件。
- 本机现状：**PATH 里没有 luajit/lua/busted**（`Get-Command` 全 NOT FOUND），`runtime-win32.zip` 里只有 SimpleGraphic 宿主和 lua 模块，**没有 luajit.exe** → 要用方案 E 必须先装 LuaJIT（或复用 CI 的 `busted --lua=luajit` 环境）。
- 官方 CI：`.github/workflows/test.yml` 用 `busted --lua=luajit` 跑 `spec/`；`spec/GenerateBuilds.lua` 演示了完整的"加载 XML → 输出结果"用法：

```lua
loadBuildFromXML(testBuild)
local out = build.calcsTab.mainOutput   -- 结果表（BuildOutput 已由 OnFrame/导入触发）
-- 序列化 out（示例里有 buildTable 递归写 Lua 表）
```

- 计算结果的获取：`build.calcsTab:BuildOutput()`（`CalcsTab.lua:441`）→ `build.calcsTab.mainOutput`（`:460`）。常用字段：`Life`、`EnergyShield`、`Armour`、`TotalDPS`、`CombinedDPS`、`TotalDot`、`Str/Dex/Int`、抗性 `FireResist/…`、`PhysicalMaximumHitTaken` 等。
- 限制（CONTRIBUTING.md:143–145）：`_SimpleGraphic.def.lua` 只实现部分 API，**subscripts（联网下载）不可用**；headless 里不能做 ImportTab 的网络导入，但**加载本地 XML/JSON、算 DPS 是设计用途**。
- 注意：`loadBuildFromJSON(characterJSON)` 传入的是**已解码的 charData 对象本身**（含 `equipment/passives/jewels/class/league/level`），**不是** dev-mode 文件那种 `{"character":{...}}` 外壳；两者差一层，别混。

### 5.2 Headless 的替代/补充

- 本机已装 `D:\PoeCharm\...\Path of Building.exe`（SimpleGraphic 宿主，带 3_30 数据）：可手动打开 XML 验证/截图，但**不是 headless**。
- 若只要"能算"，二期可以先：生成 XML → 用户手动用已装 PoeCharm 打开 → 人读结果；自动化 headless 后置。

---

## 6. 三种主方案的实施建议（给 task-5）

### 6.1 推荐路线（分期）

**Phase 2 MVP（低风险，1 天内可交付报告链路）**
1. 新增 `lib/PoB.ps1` 的"读取现有 build"能力：从配置的 `pobBuildFile`（如 `D:\PoeCharm\...\Builds\s31召唤远程幻化武器\sigua.xml`）读取 XML 并校验 `treeVersion`/角色名。
2. 报告页的"PoB 计算结果"区显示：**来源=手工/外部导入**，列出 build 里的 class/level/nodes 数/物品数，并附"如何更新 build"的操作指引（用 PoeCharm3 导入一次 → 另存 XML）。
3. 二期不承诺"从我们抓的 JSON 自动生成 build"，先打通"读取+展示+版本校验"。

**Phase 2 v2（自研生成，3–5 天，按可行性递增）**
1. 先做**翻译层最小闭环**：基底 + 传奇名 + 宝石名（3 张表，用 zh-rCN CSV 反查）+ properties/requirements 行名映射；词缀先**不翻译**（先让装备基底/技能组进 PoB，DPS 会偏低但结构正确）。
2. 生成 **dev-mode JSON**（比 XML 简单：不用拼物品文本、不用管 section 顺序；PoB 自己 `ImportItem`）；验证方式：在 dev 模式 PoB 里粘贴 JSON → Save 成 XML → 用 HeadlessWrapper/人工对比。
3. 词缀翻译（大头）：用 `statDescriptions.csv` 做"中文模板 → 英文模板"反向匹配，先覆盖高频词缀（生命/抗性/伤害/属性/攻速/暴击…），统计未命中率；必要时先只支持"装备栏 + 天赋 + 技能"（PoB 计算最关心这些；背包/仓库物品不参与计算）。
4. 自动计算出结果（可选）：装 LuaJIT → `luajit HeadlessWrapper.lua` + 自定义脚本 `loadBuildFromJSON` → 输出 `mainOutput` JSON。

**不建议**：方案 D（在 PoB 内加国服 realm 直抓）作为二期主线——抓取部分我们能做，但翻译层在 PoB 里同样缺，且要维护 PoB 源码分叉/升级。

### 6.2 字段映射表（国服 JSON → PoB 导入）

**装备槽位**（`ImportItem` 的 `slotMap`，`ImportTab.lua:1494`）：

| 国服 `inventoryId` | PoB 槽位名 | 备注 |
|---|---|---|
| `Weapon` / `Offhand` | `Weapon 1` / `Weapon 2` | 主手/副手 |
| `Weapon2` / `Offhand2` | `Weapon 1 Swap` / `Weapon 2 Swap` | 换武器组（`ignoreWeaponSwap` 时跳过） |
| `Helm` / `BodyArmour` / `Gloves` / `Boots` | `Helmet` / `Body Armour` / `Gloves` / `Boots` | — |
| `Amulet` / `Ring` / `Ring2` / `Ring3` / `Belt` | `Amulet` / `Ring 1` / `Ring 2` / `Ring 3` / `Belt` | — |
| `Flask` | `Flask <x+1>` | `x=0..4` |
| `PassiveJewels` | `Jewel <tree.jewelSlots[x+1]>` | 依赖 `TreeData/<ver>/tree.lua` 的 jewelSlots，**必须版本匹配** |
| `MainInventory` 等 | 无映射 | 被静默忽略（PoB 构建不需要背包） |

**物品字段**（[已验证-源码]）：

| 国服字段 | PoB `ImportItem` 用法 |
|---|---|
| `frameType` | `rarityMap[frameType]` → `NORMAL/MAGIC/RARE/UNIQUE/RELIC`（0/1/2/3/9/10） |
| `name` + `typeLine` | `item.title`/`item.baseName`/`item.name`；baseName 需英文（`itemBases` 查表） |
| `id` | `item.uniqueID`（写入 XML 的 `Unique ID:`） |
| `ilvl` | `item.itemLevel` |
| `corrupted` / `identified` / `fractured` / `synthesised` / `split` / `duplicated`(mirrored) | 对应 item 标志 |
| `searing` / `tangled` | `cleansing` / `tangle` 影响标记 |
| `sockets[].{group,sColour}` | `item.sockets[i]={group,color}`；`sColour` R/G/B/W/A/D |
| `socketedItems[]` | 宝石：`support`、`hybrid`（`baseTypeName`/`isVaalGem`）、`socket` 序号、`properties` 里 Level/Quality |
| `properties` | Quality/catalyst/Radius/Limited to/护甲/ES/闪避（**名字要英文**） |
| `requirements` | Level/Class:（**名字要英文**） |
| `implicitMods` / `explicitMods` / `craftedMods` / `fracturedMods` / `mutatedMods` / `enchantMods` / `utilityMods` | `{description,flags}` 或字符串 → `modLib.parseMod`（**行文本要英文**） |
| `flavourText` | 可能含 "This item can be anointed by Cassia" 等需要导入的行 |
| `stackSize`/`maxStackSize` | 叠放（PoB 内多为 1） |

**天赋映射**：`hashes`→`nodes`；`mastery_effects`→`masteryEffects`；`hashes_ex`→扩展树；`jewel_data`→`spec.jewel_data`；`skill_overrides`→`spec.skill_overrides`（先过滤不存在的 tattoo 名）；`ascendancy`/`alternate_ascendancy`→升华 id；`class`→`ImportFromNodeList` 的 class 名（英文）。

### 6.3 坑位清单（按严重度）

1. **PoB 数据版本（3_29 vs 3_30）**：本仓库 checkout 不认 `treeVersion="3_30"`。二期必须先更新 PoB 数据，或全程使用已装 PoeCharm 的 3_30 数据。**否则 XML/JSON 导入必然错位或失败。**
2. **物品基底/传奇/宝石名未翻译 → 物品/宝石被整件丢弃**（不是"部分错"，是"消失"）。MVP 至少要有 3 张基础映射表。
3. **词缀未翻译 → 词缀全不生效**，DPS 严重偏低；需要 `statDescriptions.csv` 反向模板匹配（工作量最大的部分）。
4. **`properties`/`requirements` 行名中文**：品质、护甲、ES、闪避、Radius、Limited to、Level 都会丢；影响物品数值与需求。
5. **bandit/pantheon 缺失**：国服响应没有 `bandit_choice/pantheon_major/pantheon_minor`；dev-mode JSON 路径不会像"按账号名导入"那样预填当前 build 值，会直接置 `None`。建议生成 JSON/XML 时**显式写 `bandit="None"`**（本角色无 bandit 加成，影响小）或让用户 PoB 里手选；神格同理。
6. **`skill_overrides` 崩溃**：上游 `ImportPassiveTreeAndJewels:1144-1150` 直接 `self.build.spec.tree.tattoo.nodes[override.name]`，name 不存在 → nil 索引崩溃。国服 S31 有符文/纹身机制，`skill_overrides` 可能非空 → 生成数据前必须过滤（参考 fork 544–620 的做法：`if not (override.name and tattooNodes[override.name]) then 丢弃`）。
7. **编码**：一律 UTF-8 无 BOM；不要用 GBK 解码（`sigua.xml` 里就有一行 `浣跨敤鏃跺槻璁?` 的 UTF-8→GBK 乱码，来自某次翻译/复制链路；乱码行 PoB 解析失败但不崩溃，会丢词缀）。
8. **mutated mod**：国服 `flags.mutated` 需要映射到 PoB 的 `mutated` 标记（上游 `ImportItem` 已接收 `flags.mutated`，1714–1725 行）；若走 XML 手写物品文本，要确认 `{mutated}` 前缀的写法（[待验证]，先按 upstream parse 逻辑对照 `Item:BuildAndParseRaw` 的 `{crafted}/{fractured}` 等前缀实现）。
9. **`（辅）` 后缀**：国服辅助宝石名尾缀 `（辅）`；不要用名字判断辅助，`socketedItems[].support` 已给出。
10. **`alternate_ascendancy` 类型差异**：国服 site 响应是数字 `0`；PoB 同时兼容数字与字符串（OAuth 用 bloodline 名），按数字传入即可。
11. **`mastery_effects`/`jewel_data` 键是字符串**：PoB 已 `tonumber` 处理；自己写 XML 时 `masteryEffects` 是 `{nodeId,effectId}` 成对字符串。
12. **`Import` section 的 hash 属性**：`lastAccountHash/lastCharacterHash` 是 sha1，可省略；`importLink` 若写了必须 `<100` 字符（`ImportTab:Save` 746–773 有截断逻辑）。
13. **物品 `id` 是实例 id**：XML 的 `Unique ID:` 用它；重复导入用 `uniqueID` 做替换判定（`ImportItem:1800-1814`）。同一件装备重复出现在背包/仓库时注意去重。
14. **Headless 无 subscripts**：网络导入在 headless 下不可用；只能加载本地 XML/JSON 后计算。

---

## 7. 二期 task-5 验收建议（可直接用）

1. **格式正确性**：用真实国服 JSON 构造 dev-mode JSON（可先手工翻译 3–5 件装备验证），在 dev 模式 PoB 粘贴 → 能导入出"装备数量正确、职业/等级/116 天赋点、7 珠宝、技能组"；Save 成 XML 后与 `sigua.xml` 结构对比（section/attr 集合一致）。
2. **数值一致性（黄金样本）**：以 `sigua.xml` 为基准，手工打开 PoB 记录 `mainOutput` 的 Life/ES/Armour/TotalDPS 等；自研生成的 build 计算后对比（先允许词缀未翻译导致的偏差，逐步收敛）。
3. **翻译覆盖率报告**：对全量装备/宝石/词缀跑翻译，输出命中率（基底/传奇/宝石/词缀行四类）；≥95% 词缀行命中才可宣称"可计算"。
4. **headless（可选）**：装 LuaJIT 后 `luajit HeadlessWrapper.lua` 加载 `sigua.xml` 成功输出 `mainOutput`，作为自动回归基线。
5. **不做的事**：不在 PoB 源码里加国服 realm（方案 D）；不依赖浏览器插件（方案 5.1 仅作参考）。

---

## 8. 参考链接 / 路径

- 上游 PoB：`PathOfBuilding/src/Classes/ImportTab.lua`、`PathOfBuilding/src/Modules/Build.lua`、`PathOfBuilding/src/HeadlessWrapper.lua`、`PathOfBuilding/src/Classes/CalcsTab.lua`、`PathOfBuilding/src/GameVersions.lua`、`PathOfBuilding/spec/GenerateBuilds.lua`、`PathOfBuilding/CONTRIBUTING.md`
- 中文 PoB fork（PoeCharm3）源码：`E:\BaiduNetdiskDownload\POB汉化版_S31\POB汉化版_S31\PathOfBuildingCommunity\`（`Classes/ImportTab.lua` 国服分支 18–31/750–1010、POBCHAR1 544–620；`Data/Translate/zh-rCN/*.csv`）
- 已安装 PoeCharm：`D:\PoeCharm\PoeCharm3.exe`、`D:\PoeCharm\Data\Translate\zh-rCN\`、`D:\PoeCharm\PathOfBuildingCommunity-Portable\TreeData\3_30\`、`D:\PoeCharm\PathOfBuildingCommunity-Portable\Builds\s31召唤远程幻化武器\{sigua,sleepycat}.xml`
- GGG 开发者文档（Character/Item/PassiveSkills 类型）：<https://www.pathofexile.com/developer/docs/reference>
- GGG 文档 changelog（对象化 mods / 新字段）：<https://www.pathofexile.com/developer/docs/changelog#3-29-0>
- 国服接口事实（本团队实测）：`_bdanalysis/poe1_cn/docs/research-cn-endpoints.md`
- 踩蘑菇（PoeCharm2 国服导入所需 Cookie）：<https://www.caimogu.cc/post/1092141.html>
- NGA 国服市集/装备导出到 PoB 插件（浏览器插件思路 + 编码坑）：
  - <https://ngabbs.com/read.php?tid=47307685>
  - <https://bbs.nga.cn/read.php?tid=44613092>
