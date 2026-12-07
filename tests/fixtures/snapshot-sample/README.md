# tests/fixtures/snapshot-sample

Real data captured from the CN realm on 2026-12-02 (account YourAccount#0000, character YourCharacter, S31赛季).
Used for offline tests only. Files are raw endpoint responses (UTF-8 JSON).

- raw/characters.json   : get-characters (array of 4 characters)
- raw/items.json        : get-items (17 equipment + 3 inventory items, gems inside socketedItems)
- raw/passives.json     : get-passive-skills (116 hashes, 7 tree jewels)
- raw/stash_tabs.json   : get-stash-items tabIndex=0 (numTabs=22, tabs metadata=18, items=0)
- raw/stash_tab_0.json  : same as stash_tabs.json
- raw/stash_tab_1.json  : tab 1 "通货2" (CurrencyStash, 22 items, inventoryId=Stash2)
- raw/stash_tab_13.json : tab 13 "精华" (EssenceStash, 38 items, inventoryId=Stash14)
- raw/stash_tab_16.json : tab 16 "宝石" (GemStash, 284 items, inventoryId=Stash17)
- raw/manifest.json     : example manifest

Expected normalized counts (see CONTRACT.md section 7/8):
- equipment 17, inventory 3, tree jewels 7, passive nodes 116
- stash tabs metadata 18, stash tab files 22, stash items 344 (= 0+22+0+38+284)

NOTE: tab indices 2,3,...,12,14,15,17,18,19,20,21 have no raw files in this fixture on purpose;
the normalizer must tolerate missing tab files and record a warning, and tab names for indices
17/18/19/21 are missing from tabs metadata (see CONTRACT.md 5.1).