# QuestWordHunter: English Panel & Spoken Bridge

Play WoW in any non-English language and read the original English whenever a sentence defeats you — in its own resizable side panel, with English tooltips and an optional **Play EN** audio bridge for Spoken.

> **Current release:** `1.7.0` (Retail `12.1.0` / `12.1.5` / `12.1.7`, Classic Era `1.15.9`, WoW: Forever `16001`).

<img width="1044" height="909" alt="English quest panel" src="https://github.com/user-attachments/assets/c41b2c8e-3f8f-4d33-a475-0c7fc2e8ddfe" />

## What you get

- **English quest text** — **49,141** Retail quests, **4,244** Classic Era quests, and **6,334** WoW: Forever quests (offer, progress, and completion passages where available, with clear notes whenever a passage is missing).
- **Live NPC & world-object gossip** — Opens automatically on `GOSSIP_SHOW` and `QUEST_GREETING` with **1,139** NPCs and **19** world objects *(WoW: Forever)*, including multi-variant greeting lines with caveats.
- **English spell, talent & NPC tooltips** — **11,038** spells / **10,220** masked descriptions and **13,500** creatures on Retail; **31,633** spells, **6,797** masked descriptions, **498** per-rank talent entries (showing `"Next rank: ..."` on multi-rank talents), and **14,355** creatures on WoW: Forever.
- **Optional Spoken English audio bridge (`SpokenEN.lua`)** — Adds a **Play EN / Stop EN** button to play English quest & gossip voice lines on demand through **Spoken** / **Spoken_Quests** using separate `:enUS` queue keys so your target-language Spoken setup stays untouched. Shows helpful notices if Spoken or an English voice pack is missing or disabled.
- **Spoken live word-by-word highlighting & auto-scroll** — Highlights each spoken word inside the panel as `Spoken:GetCaption()` advances and smoothly scrolls it into view (controlled by `WordHunterWoWDB.settings.spokenWordHighlight` when QuestWordHunter is loaded).
- **Native parchment UI & smart positioning** — Styled with native `ButtonFrameTemplate` parchment and atlases (tooltip backdrop fallback on Classic), resizable from `300×240` to `760×820`, and remembers separate drag positions for dialogue (`QuestFrame` / `GossipFrame`) vs map/quest log windows.
- **English item names** — Separate optional addon: [English Item Names](https://github.com/Ironship/WordHunterWoW-ENPanel-Items) (registers via the `WordHunterWoW_ENPanelNames.Register("item", ...)` API).

No slash commands and no separate Blizzard Options page — everything attaches automatically to quest/gossip/map frames and tooltips.

## Playing in English (`enUS` / `enGB`)?

Tooltip injection (`Names.lua`) and base-addon catalog entries automatically stay quiet on `enUS`/`enGB`. Note that standalone `showQuest()` / `showGossip()` open on any client locale without a hard locale allowlist, so the addon is designed for non-English WoW clients (not limited to any fixed set of languages).

## Controller support

When WoW Gamepad Mode is enabled (out of combat):
- **D-pad Up / Down:** Scroll vertically (`32 px`)
- **LB / RB:** Page scroll (`80%`)
- **L3 / LT:** Toggle **Play EN / Stop EN** audio
- **B / Circle:** Close panel

Footer hints follow the client's controller glyphs (Xbox/PlayStation). When **ConsolePort** is active, its interface cursor registers and handles the panel instead.

## Integration with QuestWordHunter & Spoken

Works standalone with zero required dependencies.
- **With [QuestWordHunter](https://github.com/Ironship/WordHunterWoW):** Docks in the integrated two-column reader layout, shares text scaling (`enPanelTextScale`) and Spoken word highlighting (`spokenWordHighlight`), follows the addon's theme/palette, and highlights the matching English sentence and word when you point at a target-language word.
- **With Spoken (`Spoken` / `Spoken_Quests`):** Probes `SpokenQuestsAudioAll`, `SpokenQuestsAudioAlliance`, `SpokenQuestsAudioHorde`, `SpokenQuestsAudioShared`, and `SpokenQuestsAudioGossip` without altering Spoken's language configuration.

## Classic Era vs WoW: Forever

- **Classic Era (`11509`):** Ships **4,244** Classic quests (with Retail backfill where matching IDs exist). Spell and NPC tooltips are intentionally omitted on Classic Era because IDs differ from Retail and wrong translations would be worse than none.
- **WoW: Forever (`16001`):** Ships **6,334** quests (Retail-copied descriptions tagged `descriptionSource = "retail"`), **1,139** NPC + **19** world-object gossip entries, **14,355** NPC names, **31,633** spell names, **6,797** descriptions, and **498** per-rank talent entries built from native WDB cache, [Efficient Games](https://efficient.games) (CC BY 4.0), Forever DB2 (`1.60.1.71346`), Classic data, MultiLanguage (Ruben Zantingh, with permission), and Spoken (Rusty Key, MIT). See `NOTICE` for full attributions.

## Install

Extract into `_retail_\Interface\AddOns\`, `_classic_era_\Interface\AddOns\`, or `_forever_\Interface\AddOns\` and restart the game. One matching manifest ships for each flavor:
- Retail: `12.1.0` / `12.1.5` / `12.1.7` (`120100`, `120105`, `120107`)
- Classic Era: `1.15.9` (`11509`)
- WoW: Forever: `16001`

## Good to know

Blizzard's description API calculates numbers for a default character, so scaling Retail/Forever values (damage, healing, absorbs, flat stat bonuses) are masked as **`X`** (e.g. *"causing X Frost damage"*). Read your live amount from the game tooltip above the English block. Percentages, durations, ranges, and counts are kept as base values.

## Rebuild (maintainers)

Keep Blizzard API keys in `Tools/keys.env`, then run:

```
python Tools/fetch_quests.py
python Tools/build_quest_lua.py
python Tools/fetch_names.py --kind spell
python Tools/fetch_names.py --kind creature
python Tools/fetch_descriptions.py --kind spell --retry-empty
python Tools/build_names_lua.py --kind spell --out Data
python Tools/build_names_lua.py --kind creature --out Data
python Tools/build_names_lua.py --kind spell --desc --out Data   # masks scaled values via Tools/scaling.py
```

Commit generated `Data/*.lua`; do not commit `Data/cache/`.
- `fetch_names.py` and `fetch_descriptions.py` accept `--keys-file <path>` and return a non-zero exit status on failed requests or truncated searches. (`fetch_quests.py` reads `Tools/keys.env` directly and stops on unexpected errors without a non-zero exit code.)
- `--retry-empty` retries previously empty descriptions. Retail spell search scans IDs below `2,000,000` (override with `--max-id`).

**WoW: Forever rebuild:** Use the maintainer-only `Tools/QuestSweep` addon (`/qsweep start [force]`, `stop`, `status`, `rate <1-30>`, `add <a> <b>`, `reset`) on an English client to populate `questcache.wdb`, then:

```
python Tools/build_forever_quests.py --fetch --wdb "<game>\_forever_\Cache\WDB\enUS\questcache.wdb"
python Tools/build_quest_lua.py --cache Data/cache/forever/quests_enUS.jsonl --out Data/Forever --chunk 1000 --toc WordHunterWoW-ENPanel_Camelot.toc --flavor forever
python Tools/build_forever_names.py --fetch
```

**Classic Era rebuild:**

```
lua Tools/extract_classic_quests.lua <db.lua> Data/cache/classic/quests_en.jsonl <locale.lua> deDE
python Tools/build_quest_lua.py --cache Data/cache/classic/quests_en.jsonl --out Data/Classic --chunk 1000
```

## Licence

GPL v3 — see `LICENSE` and `NOTICE`.
