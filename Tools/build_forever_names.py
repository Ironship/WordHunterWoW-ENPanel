#!/usr/bin/env python3
"""Build English gossip, NPC names, spell names/descriptions and talent descriptions for WoW: Forever.

Sources (all Forever-native; Retail data is never copied onto Forever ids):

  * Efficient Games' EG Link output (https://efficient.games, CC BY 4.0,
    JIVESCORP/eg-link-output-wowf) across every beta and live build, newest
    build last:
      - texts.enUS.json            NPC and world-object gossip + quest greeting lines
      - creature_details.enUS.json Forever creature names
      - talent_scan.enUS.json      client-evaluated spell descriptions and per-rank
                                   C_Traits talent descriptions (TraitNodeEntryID)
      - rank_scan.enUS.json        client-evaluated class/rank spell descriptions
  * the MultiLanguage addon's NPC names (Database/Npcs/enUS.lua, used with
    its author's permission -- see NOTICE), but only as a fallback for
    creature ids Efficient Games never recorded: where both have a name,
    Efficient Games' wins, because it was read from the Forever server.
    MultiLanguage's names were checked against Efficient Games' on the ids
    both hold and agree on all but a handful, where the server's name is
    the newer reading of the same creature.
  * wago.tools Forever DB2 tables (wowf build 1.60.1.71346):
      - SpellName.csv              Forever spell names
      - Spell.csv                  static ($-free) spell descriptions
      - TraitNodeEntry.csv         maps TraitNodeEntryID -> TraitDefinitionID
      - TraitDefinition.csv        maps TraitDefinitionID -> SpellID / OverrideName
      - Creature.csv               client-bundled companion/pet creature names

Scaled numbers in client-evaluated spell and talent descriptions (damage,
healing, absorbs, flat stat amounts) are replaced with X via Tools/scaling.py,
matching the Retail description table.

    python Tools/build_forever_names.py --fetch

writes into Data/Forever/:
  GossipEN.lua, NamesNPC.lua, NamesSpell.lua, DescSpell.lua, DescTalent.lua
"""
import argparse
import csv
import io
import json
import pathlib
import re
import sys
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import build_forever_quests as bfq  # noqa: E402
from scaling import mask  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
CACHE = ROOT / "Data" / "cache" / "forever"

EG_REPO = bfq.EG_REPO
EG_REV = bfq.EG_REV
EG_RAW = bfq.EG_RAW
EG_DATASETS = (
    "texts.enUS",
    "creature_details.enUS",
    "talent_scan.enUS",
    "rank_scan.enUS",
)

# The MultiLanguage revision the NPC names were taken from. The quest data
# sits at its own revision in build_forever_quests.py; the two move at
# different speeds, so this one is named here on its own.
ML_NPC_REV = "949eae38ce2764df383a40f272308fb5e2e6ffa8"
ML_NPC_URL = ("https://raw.githubusercontent.com/rubenzantingh/MultiLanguage/"
              "%s/Database/Npcs/enUS.lua" % ML_NPC_REV)
ML_NPC_CACHE = "multilanguage_npcs_enUS.lua"

WAGO_BUILD = "1.60.1.71346"
WAGO_TABLES = ("SpellName", "Spell", "TraitNodeEntry", "TraitDefinition", "Creature")
WAGO_URL = "https://wago.tools/db2/%s/csv?build=%s"

USER_AGENT = "WordHunterWoW-ENPanel/1"

# Obvious developer/test placeholders that should not appear on a player's tooltip.
PLACEHOLDER_SPELL = re.compile(
    r"^(?:Deprecated|DEPRECATED|OLD|zz|ZZ|QA\b|\[?DNT\]?|\[?PH\]?|\[?NYI\]?|<UNUSED|PLACEHOLDER\b|Test\s+Spell\b|TEST\b)"
    r"|\[(?:PH|DNT|NYI|DEPRECATED)\]",
)
PLACEHOLDER_NPC = re.compile(
    r"^(?:Deprecated|DEPRECATED|OLD|zz|ZZ|QA\b|\[?DNT\]?|\[?PH\]?|<UNUSED|PLACEHOLDER\b|Monster\s*-\s*)"
    r"|\[(?:PH|DNT|NYI|DEPRECATED)\]|\bTrigger\s*Bunny\b|\bInvisible\s*Stalker\b",
)
COLOR_ESCAPE = re.compile(r"\|c[0-9a-fA-F]{8}|\|cn[A-Za-z0-9_]+:|\|r", re.I)
TEXTURE_ESCAPE = re.compile(r"\|T[^|]*\|t", re.I)
PLURAL_ESCAPE = re.compile(r"(\d+(?:\.\d+)?)\s+\|4([^:;]+):([^;]+);")
CONTROL_TEXT = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f]")
MULTISPACE_AFTER_NUM = re.compile(r"(\d)\s{2,}([A-Za-z])")


def quote(value):
    return '"' + (str(value or "").replace("\\", "\\\\").replace('"', '\\"')
                  .replace("\r", "").replace("\n", "\\n")) + '"'


def download(url, destination):
    destination = pathlib.Path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    print("downloading", url)
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as resp:
        destination.write_bytes(resp.read())


def fetch_eg(directory):
    print("reading", EG_RAW + "data/index.json")
    req = urllib.request.Request(EG_RAW + "data/index.json", headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as resp:
        products = json.load(resp)["products"]
    for product in ("wow_classic_beta", "wowf"):
        for build, datasets in products.get(product, {}).items():
            for ds in EG_DATASETS:
                if ds not in datasets:
                    continue
                filename = ds + ".json"
                dest = pathlib.Path(directory) / product / build / filename
                if not dest.exists():
                    download(EG_RAW + "data/%s/%s/%s" % (product, build, filename), dest)


def fetch_wago(directory):
    directory = pathlib.Path(directory) / WAGO_BUILD
    for table in WAGO_TABLES:
        dest = directory / (table + ".csv")
        if not dest.exists():
            download(WAGO_URL % (table, WAGO_BUILD), dest)


def eg_files(directory, stem):
    found = []
    for path in pathlib.Path(directory).glob("*/*/%s.enUS.json" % stem):
        found.append((bfq.build_number(path.parent.name), path.parent.parent.name == "wowf", path))
    return [path for _, _, path in sorted(found)]


def read_csv(path):
    with open(path, "r", encoding="utf-8", newline="") as handle:
        return list(csv.DictReader(handle))


def _plural(match):
    num, singular, plural = match.group(1), match.group(2), match.group(3)
    return "%s %s" % (num, singular if num == "1" else plural)


def clean_desc(text, apply_mask=True):
    if not text:
        return ""
    text = text.replace("\r\n", "\n").replace("\r", "\n").replace("|n", "\n")
    text = TEXTURE_ESCAPE.sub("", text)
    text = COLOR_ESCAPE.sub("", text)
    text = PLURAL_ESCAPE.sub(_plural, text)
    text = CONTROL_TEXT.sub("", text)
    text = MULTISPACE_AFTER_NUM.sub(r"\1 \2", text)
    lines = [line.rstrip() for line in text.split("\n")]
    text = "\n".join(lines).strip()
    if not text:
        return ""
    if apply_mask:
        text = mask(text)
    return text


def build_gossip(eg_dir):
    """Collect NPC and GameObject gossip + quest-greeting lines from texts.enUS.json.

    A single line is stored as a plain string; multiple recorded variants for the
    same entity are ordered by descending observation count and stored as a list.
    """
    npc_counts = {}
    obj_counts = {}
    for path in eg_files(eg_dir, "texts"):
        data = json.loads(path.read_text(encoding="utf-8"))
        for bucket in ("gossip", "greeting"):
            for key, items in (data.get(bucket) or {}).items():
                if not isinstance(items, list):
                    continue
                if key.startswith("npc:"):
                    raw_id = key[4:]
                    if not raw_id.isdigit():
                        continue
                    target = npc_counts.setdefault(int(raw_id), {})
                elif key.startswith("object:"):
                    raw_id = key[7:]
                    if not raw_id.isdigit():
                        continue
                    target = obj_counts.setdefault(int(raw_id), {})
                else:
                    continue
                for item in items:
                    raw = item.get("text") if isinstance(item, dict) else item
                    times = int(item.get("times", 1)) if isinstance(item, dict) else 1
                    text = bfq.normalize(raw)
                    if text:
                        target[text] = target.get(text, 0) + times

    def finalize(bucket):
        out = {}
        for entity_id, variants in bucket.items():
            ordered = [t for t, _ in sorted(variants.items(), key=lambda kv: (-kv[1], kv[0]))]
            if ordered:
                out[entity_id] = ordered[0] if len(ordered) == 1 else ordered
        return out

    return finalize(npc_counts), finalize(obj_counts)


def build_npcs(eg_dir, wago_dir, ml_path=None):
    names = {}
    creature_csv = pathlib.Path(wago_dir) / WAGO_BUILD / "Creature.csv"
    if creature_csv.exists():
        for row in read_csv(creature_csv):
            name = (row.get("Name_lang") or "").strip()
            if name and not PLACEHOLDER_NPC.search(name):
                names[int(row["ID"])] = name
    for path in eg_files(eg_dir, "creature_details"):
        data = json.loads(path.read_text(encoding="utf-8"))
        for key, record in (data.get("creatures") or {}).items():
            if not str(key).isdigit() or not isinstance(record, dict):
                continue
            name = (record.get("name") or "").strip()
            if name and not PLACEHOLDER_NPC.search(name):
                names[int(key)] = name
    # Fallback only: a creature nobody running Efficient Games ever met has
    # no server-read name, and MultiLanguage's Forever name for it is better
    # than no English name at all. It never replaces one read from the
    # server above -- on the ids both hold the two disagree a handful of
    # times, and there the server's reading is the creature's current name.
    if ml_path and pathlib.Path(ml_path).exists():
        rows = bfq.parse_rows(pathlib.Path(ml_path).read_text(encoding="utf-8"))
        for creature_id, record in rows.items():
            if creature_id in names:
                continue
            name = (record.get("name") or "").strip()
            if name and not PLACEHOLDER_NPC.search(name):
                names[creature_id] = name
    return names


def build_spells_and_talents(eg_dir, wago_dir):
    wago_build_dir = pathlib.Path(wago_dir) / WAGO_BUILD

    # 1. Spell names from Forever SpellName DB2
    spell_names = {}
    for row in read_csv(wago_build_dir / "SpellName.csv"):
        name = (row.get("Name_lang") or "").strip()
        if name and not PLACEHOLDER_SPELL.search(name):
            spell_names[int(row["ID"])] = name

    # 2. Static ($-free) descriptions from Forever Spell DB2
    db2_static_desc = {}
    for row in read_csv(wago_build_dir / "Spell.csv"):
        sid = int(row["ID"])
        if sid not in spell_names:
            continue
        raw = (row.get("Description_lang") or "").strip()
        if not raw or "$" in raw:
            continue
        cleaned = clean_desc(raw, apply_mask=False)
        if cleaned:
            db2_static_desc[sid] = cleaned

    # 3. TraitNodeEntry -> TraitDefinition -> SpellID / OverrideName
    td_map = {}
    for row in read_csv(wago_build_dir / "TraitDefinition.csv"):
        td_map[int(row["ID"])] = {
            "spell": int(row.get("SpellID") or 0),
            "override_name": (row.get("OverrideName_lang") or "").strip(),
            "visible_spell": int(row.get("VisibleSpellID") or 0),
        }
    tne_map = {}
    for row in read_csv(wago_build_dir / "TraitNodeEntry.csv"):
        tne_map[int(row["ID"])] = {
            "def_id": int(row.get("TraitDefinitionID") or 0),
            "max_ranks": int(row.get("MaxRanks") or 1),
        }

    # 4. Client-evaluated descriptions from rank_scan (oldest -> newest)
    rank_scan_desc = {}
    for path in eg_files(eg_dir, "rank_scan"):
        data = json.loads(path.read_text(encoding="utf-8"))
        # Within a single build, merge readings; newer build overwrites older build.
        build_descs = {}
        for reading in data.get("readings") or []:
            for sid_str, raw in (reading.get("descriptions") or {}).items():
                if not str(sid_str).isdigit():
                    continue
                sid = int(sid_str)
                if sid not in spell_names:
                    continue
                cleaned = clean_desc(raw, apply_mask=True)
                if cleaned and (sid not in build_descs or len(cleaned) > len(build_descs[sid])):
                    build_descs[sid] = cleaned
        rank_scan_desc.update(build_descs)

    # 5. Client-evaluated descriptions from talent_scan (oldest -> newest)
    talent_spell_desc = {}
    talent_entries = {}
    for path in eg_files(eg_dir, "talent_scan"):
        data = json.loads(path.read_text(encoding="utf-8"))
        for sid_str, rec in (data.get("spells") or {}).items():
            if not str(sid_str).isdigit() or not isinstance(rec, dict):
                continue
            sid = int(sid_str)
            if sid not in spell_names:
                continue
            cleaned = clean_desc(rec.get("description"), apply_mask=True)
            if cleaned:
                talent_spell_desc[sid] = cleaned
        for eid_str, rec in (data.get("entries") or {}).items():
            if not str(eid_str).isdigit() or not isinstance(rec, dict):
                continue
            eid = int(eid_str)
            ranks_raw = rec.get("ranks") or {}
            ranks = {}
            for r_str, raw in ranks_raw.items():
                if str(r_str).isdigit():
                    cleaned = clean_desc(raw, apply_mask=True)
                    if cleaned:
                        ranks[int(r_str)] = cleaned
            if ranks:
                talent_entries[eid] = ranks

    # Assemble DescTalent keyed by TraitNodeEntryID
    talents_out = {}
    talent_spell_fallback = {}
    for eid in sorted(set(tne_map) | set(talent_entries)):
        tne = tne_map.get(eid)
        td = td_map.get(tne["def_id"]) if tne else None
        spell_id = 0
        override_name = ""
        if td:
            spell_id = td["spell"] or td["visible_spell"]
            override_name = td["override_name"]
        ranks = talent_entries.get(eid)
        if not ranks:
            # If the talent's spell already has a clean static DB2 description and
            # it is a 1-rank talent, include it too.
            if tne and tne["max_ranks"] == 1 and spell_id in db2_static_desc:
                ranks = {1: db2_static_desc[spell_id]}
            else:
                continue
        max_r = max(ranks)
        rank_list = [ranks.get(i, "") for i in range(1, max_r + 1)]
        if not any(rank_list):
            continue
        rec = {"spell": spell_id, "ranks": rank_list}
        if override_name and override_name != spell_names.get(spell_id, ""):
            rec["name"] = override_name
        talents_out[eid] = rec
        if spell_id and spell_id in spell_names and rank_list[-1]:
            talent_spell_fallback[spell_id] = rank_list[-1]

    # Assemble DescSpell:
    #   1. talent_scan spells (live Forever client, most complete)
    #   2. rank_scan spells (live Forever client across classes/levels)
    #   3. talent entry descriptions mapped to their SpellID
    #   4. clean $-free static DB2 descriptions
    spell_descs = {}
    sources = {"talent_scan": 0, "rank_scan": 0, "talent_entry": 0, "db2_static": 0}
    for sid in sorted(set(talent_spell_desc) | set(rank_scan_desc)
                      | set(talent_spell_fallback) | set(db2_static_desc)):
        if sid in talent_spell_desc:
            spell_descs[sid] = talent_spell_desc[sid]
            sources["talent_scan"] += 1
        elif sid in rank_scan_desc:
            spell_descs[sid] = rank_scan_desc[sid]
            sources["rank_scan"] += 1
        elif sid in talent_spell_fallback:
            spell_descs[sid] = talent_spell_fallback[sid]
            sources["talent_entry"] += 1
        elif sid in db2_static_desc:
            spell_descs[sid] = db2_static_desc[sid]
            sources["db2_static"] += 1

    return spell_names, spell_descs, talents_out, sources


def write_simple_table(path, var, rows):
    lines = ["%s = %s or {}" % (var, var)]
    for key, value in sorted(rows.items()):
        lines.append("%s[%d] = %s" % (var, key, quote(value)))
    path.write_bytes(("\n".join(lines) + "\n").encode("utf-8"))


def write_gossip_table(path, npc_gossip, obj_gossip):
    var = "WordHunterWoW_GossipEN"
    lines = ["%s = %s or {}" % (var, var)]
    for npc_id in sorted(npc_gossip):
        val = npc_gossip[npc_id]
        if isinstance(val, list):
            body = "{ " + ", ".join(quote(v) for v in val) + " }"
            lines.append("%s[%d] = %s" % (var, npc_id, body))
        else:
            lines.append("%s[%d] = %s" % (var, npc_id, quote(val)))
    for obj_id in sorted(obj_gossip):
        val = obj_gossip[obj_id]
        key = '"object:%d"' % obj_id
        if isinstance(val, list):
            body = "{ " + ", ".join(quote(v) for v in val) + " }"
            lines.append("%s[%s] = %s" % (var, key, body))
        else:
            lines.append("%s[%s] = %s" % (var, key, quote(val)))
    path.write_bytes(("\n".join(lines) + "\n").encode("utf-8"))


def write_talent_table(path, talents):
    var = "WordHunterWoW_ENDesc_Talent"
    lines = ["%s = %s or {}" % (var, var)]
    for eid in sorted(talents):
        rec = talents[eid]
        parts = []
        if rec.get("spell"):
            parts.append("spell = %d" % rec["spell"])
        if rec.get("name"):
            parts.append("name = %s" % quote(rec["name"]))
        ranks_lua = "{ " + ", ".join(quote(r) for r in rec["ranks"]) + " }"
        parts.append("ranks = " + ranks_lua)
        lines.append("%s[%d] = { %s }" % (var, eid, ", ".join(parts)))
    path.write_bytes(("\n".join(lines) + "\n").encode("utf-8"))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--eg", default=str(CACHE / "eg"))
    ap.add_argument("--wago", default=str(CACHE / "wago"))
    ap.add_argument("--out", default=str(ROOT / "Data" / "Forever"))
    ap.add_argument("--fetch", action="store_true",
                    help="download missing Efficient Games and wago.tools files")
    args = ap.parse_args()

    if args.fetch:
        fetch_eg(args.eg)
        fetch_wago(args.wago)
        download(ML_NPC_URL, CACHE / ML_NPC_CACHE)

    out_dir = pathlib.Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)

    npc_gossip, obj_gossip = build_gossip(args.eg)
    write_gossip_table(out_dir / "GossipEN.lua", npc_gossip, obj_gossip)

    npc_names = build_npcs(args.eg, args.wago, CACHE / ML_NPC_CACHE)
    write_simple_table(out_dir / "NamesNPC.lua", "WordHunterWoW_ENNames_NPC", npc_names)

    spell_names, spell_descs, talents, desc_sources = build_spells_and_talents(args.eg, args.wago)
    write_simple_table(out_dir / "NamesSpell.lua", "WordHunterWoW_ENNames_Spell", spell_names)
    write_simple_table(out_dir / "DescSpell.lua", "WordHunterWoW_ENDesc_Spell", spell_descs)
    write_talent_table(out_dir / "DescTalent.lua", talents)

    multi_rank = sum(1 for r in talents.values() if len(r["ranks"]) > 1)
    print("\nForever ENPanel data written to %s:" % out_dir)
    print("  GossipEN.lua   : %d NPCs + %d objects (%.1f KB)" % (
        len(npc_gossip), len(obj_gossip), (out_dir / "GossipEN.lua").stat().st_size / 1024))
    print("  NamesNPC.lua   : %d creatures (%.1f KB)" % (
        len(npc_names), (out_dir / "NamesNPC.lua").stat().st_size / 1024))
    print("  NamesSpell.lua : %d spells (%.1f KB)" % (
        len(spell_names), (out_dir / "NamesSpell.lua").stat().st_size / 1024))
    print("  DescSpell.lua  : %d descriptions (%s) (%.1f KB)" % (
        len(spell_descs),
        ", ".join("%s %d" % kv for kv in sorted(desc_sources.items())),
        (out_dir / "DescSpell.lua").stat().st_size / 1024))
    print("  DescTalent.lua : %d talent entries (%d multi-rank) (%.1f KB)" % (
        len(talents), multi_rank, (out_dir / "DescTalent.lua").stat().st_size / 1024))
    return 0


if __name__ == "__main__":
    sys.exit(main())
