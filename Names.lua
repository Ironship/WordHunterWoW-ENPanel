local addonName = ...

-- Blizzard's tooltips speak whatever language the client is set to. Someone
-- playing in German sees "Feuerball" and has no way to find out that the guides
-- and the group they are in call it Fireball. This appends the English name to
-- the tooltip that is already on screen, rather than opening a second window,
-- so it reads the way the rest of the tooltip does.
--
-- Spell and creature names ship with the panel; there are few enough of them to
-- be free. Items are 168k entries and 90% of the payload, so they live in an
-- optional addon that registers itself here when installed.

WordHunterWoW_ENNames_Spell = WordHunterWoW_ENNames_Spell or {}
WordHunterWoW_ENNames_NPC = WordHunterWoW_ENNames_NPC or {}
WordHunterWoW_ENDesc_Spell = WordHunterWoW_ENDesc_Spell or {}
WordHunterWoW_ENDesc_Talent = WordHunterWoW_ENDesc_Talent or {}

local ENPanelNames = {}
_G.WordHunterWoW_ENPanelNames = ENPanelNames

local KINDS = { item = true, spell = true, npc = true }
local tables = {
  spell = WordHunterWoW_ENNames_Spell,
  npc = WordHunterWoW_ENNames_NPC,
}
-- What the thing actually does, in English. A name on its own tells you what to
-- search for; the description tells you what you are looking at. Creatures have
-- none -- the game has no text for them either.
local descriptions = {
  spell = WordHunterWoW_ENDesc_Spell,
}

-- Optional name packs call this. Kept deliberately small: a pack is a kind and
-- a table of id -> English name, nothing more.
function ENPanelNames.Register(kind, entries, texts)
  if not KINDS[kind] or type(entries) ~= "table" then return false end
  tables[kind] = entries
  if type(texts) == "table" then descriptions[kind] = texts end
  return true
end

function ENPanelNames.Get(kind, id)
  local source = tables[kind]
  if not source or not id then return nil end
  return source[tonumber(id)]
end

function ENPanelNames.GetDescription(kind, id)
  local source = descriptions[kind]
  if not source or not id then return nil end
  local text = source[tonumber(id)]
  if text == nil or text == "" then return nil end
  return text
end

-- Per-rank talent descriptions keyed by TraitNodeEntryID (used on Forever's
-- C_Traits talent tree, where all ranks of a multi-rank talent share one SpellID).
function ENPanelNames.GetTalent(entryId, rank)
  local source = WordHunterWoW_ENDesc_Talent
  if type(source) ~= "table" or not entryId then return nil end
  local rec = source[tonumber(entryId)]
  if type(rec) ~= "table" then return nil end
  local english = rec.name
  if (not english or english == "") and rec.spell then
    english = ENPanelNames.Get("spell", rec.spell)
  end
  local desc
  if type(rec.ranks) == "table" and #rec.ranks > 0 then
    local n = #rec.ranks
    local invested = tonumber(rank)
    local idx = invested and math.floor(invested) or 1
    if idx < 1 then idx = 1 elseif idx > n then idx = n end
    local current = rec.ranks[idx]
    if type(current) == "string" and current ~= "" then
      desc = current
      if invested and invested >= 1 and idx < n then
        local nextRank = rec.ranks[idx + 1]
        if type(nextRank) == "string" and nextRank ~= "" then
          desc = desc .. "\nNext rank: " .. nextRank
        end
      end
    end
  end
  if (not english or english == "") and not desc then return nil end
  return english, desc
end

function ENPanelNames.Counts()
  local out = {}
  for kind, source in pairs(tables) do
    local n = 0
    for _ in pairs(source) do n = n + 1 end
    out[kind] = n
  end
  return out
end

local function enabled()
  local db = WordHunterWoWENPanelDB
  if not db or db.showNames == nil then return true end
  return db.showNames and true or false
end
ENPanelNames.Enabled = enabled

function ENPanelNames.SetEnabled(value)
  WordHunterWoWENPanelDB = WordHunterWoWENPanelDB or {}
  WordHunterWoWENPanelDB.showNames = not not value
end

-- The client's own language. When someone plays in English there is nothing to
-- add, so the whole feature stays out of the way.
local function clientIsEnglish()
  local locale = GetLocale and GetLocale() or "enUS"
  return locale == "enUS" or locale == "enGB"
end

local LABEL = "English"

-- Retail hands back "secret" values from its own frames -- a tooltip's text, a
-- unit's guid. Reading or comparing one raises an error and taints this addon's
-- execution, after which nothing it does works at all. Everything that comes out
-- of the game goes through here first.
local function usable(value)
  if value == nil then return false end
  if canaccessvalue and not canaccessvalue(value) then return false end
  if issecretvalue and issecretvalue(value) then return false end
  return true
end
ENPanelNames.Usable = usable

-- Adding a line and calling Show() can put the tooltip back through the very
-- hook that got us here on the older script-based path, and a tooltip that
-- appends to itself grows without end. One flag stops that for good.
local appending = false
local appended = setmetatable({}, { __mode = "k" })
local firstLineKeys = {}

local function writeEntryLines(tooltip, english, description, repeated)
  -- A blank line first. Without it the English runs straight on from the German
  -- and the tooltip reads as one confused paragraph in two languages.
  tooltip:AddLine(" ")
  if not repeated then
    tooltip:AddDoubleLine(LABEL, english, 0.55, 0.62, 0.78, 1.00, 0.82, 0.30)
  end
  if type(description) == "string" and description ~= "" then
    -- Wrapped, and in the gold the game uses for an ability's effect text, so
    -- it reads as the English half of what is already above it rather than as
    -- a separate addon shouting.
    tooltip:AddLine(description, 1.00, 0.82, 0.30, true)
  end
  tooltip:Show()
end

local function appendEntry(tooltip, english, description)
  if appending then return false end
  if not enabled() or clientIsEnglish() then return false end
  if (not english or english == "") and (not description or description == "") then return false end
  -- Adding the line when the tooltip already shows that exact text would just
  -- repeat the title back at the player. The title is a secret value on some
  -- tooltips, and then there is no way to tell -- so assume it does not match.
  local name = tooltip and tooltip.GetName and tooltip:GetName()
  local firstKey = name and firstLineKeys[name]
  if name and not firstKey then
    firstKey = name .. "TextLeft1"
    firstLineKeys[name] = firstKey
  end
  local first = firstKey and _G[firstKey]
  local current = first and first.GetText and first:GetText()
  local repeated = (not english or english == "") or (usable(current) and current == english)
  if repeated and (not description or description == "") then return false end
  -- The latch is released whatever happens below. Without that, one error in a
  -- single tooltip left it stuck on and every later tooltip in the session
  -- silently skipped its English line.
  appending = true
  local ok = pcall(writeEntryLines, tooltip, english, description, repeated)
  appending = false
  if ok then appended[tooltip] = true end
  return ok
end

local function appendName(tooltip, kind, id)
  local english = ENPanelNames.Get(kind, id)
  if not english or english == "" then return false end
  return appendEntry(tooltip, english, ENPanelNames.GetDescription(kind, id))
end
ENPanelNames.AppendName = appendName

local function appendTalent(tooltip, entryId, rank)
  local english, description = ENPanelNames.GetTalent(entryId, rank)
  if not english and not description then return false end
  return appendEntry(tooltip, english, description)
end
ENPanelNames.AppendTalent = appendTalent

local function npcIdFromGuid(guid)
  if type(guid) ~= "string" then return nil end
  -- Creature-0-4379-0-27-448-000082EF89 : the unit id is the sixth field.
  local kind, id = guid:match("^([^%-]+)%-[^%-]*%-[^%-]*%-[^%-]*%-[^%-]*%-([^%-]+)")
  if kind ~= "Creature" and kind ~= "Vehicle" then return nil end
  return tonumber(id)
end
ENPanelNames.NpcIdFromGuid = npcIdFromGuid

-- Classic has no TooltipDataProcessor: a tooltip announces what it is showing
-- through its own scripts, and what it is showing has to be read back off it
-- rather than handed over. Retail keeps the path above -- this is only reached
-- when the newer API is genuinely absent, so a client that has both is
-- unaffected.
local function hookTooltipsClassic()
  local tooltips = { GameTooltip, ItemRefTooltip }
  local hookedAny = false
  for _, tooltip in ipairs(tooltips) do
    if type(tooltip) == "table" and type(tooltip.HookScript) == "function" then
      hookedAny = true
      tooltip:HookScript("OnTooltipSetItem", function(self)
        local _, link = self:GetItem()
        if not usable(link) or type(link) ~= "string" then return end
        local id = tonumber(link:match("item:(%d+)"))
        if id then appendName(self, "item", id) end
      end)
      tooltip:HookScript("OnTooltipSetSpell", function(self)
        -- Classic returns name, rank, id. Retail's script path (if it ever
        -- lands here) returns name, id. Take the last number.
        local a, b, c = self:GetSpell()
        local id = type(c) == "number" and c or b
        if usable(id) and type(id) == "number" then appendName(self, "spell", id) end
      end)
      tooltip:HookScript("OnTooltipSetUnit", function(self)
        local _, unit = self:GetUnit()
        if not usable(unit) then return end
        local guid = UnitGUID and UnitGUID(unit or "mouseover")
        if usable(guid) then appendName(self, "npc", npcIdFromGuid(guid)) end
      end)
    end
  end
  return hookedAny
end

local function hookTraitTooltips()
  for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
    if type(tooltip) == "table" then
      if type(tooltip.HookScript) == "function" then
        pcall(tooltip.HookScript, tooltip, "OnTooltipCleared", function(self) appended[self] = nil end)
        pcall(tooltip.HookScript, tooltip, "OnHide", function(self) appended[self] = nil end)
      end
      if type(tooltip.SetTraitEntry) == "function" and type(hooksecurefunc) == "function" then
        hooksecurefunc(tooltip, "SetTraitEntry", function(self, entryId, rank)
          if appended[self] then return end
          if usable(entryId) then
            appendTalent(self, entryId, usable(rank) and rank or nil)
          end
        end)
      end
    end
  end
end

local function shouldProcessTooltip(tooltip, data)
  if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return false end
  if appending or not enabled() or clientIsEnglish() then return false end
  return data ~= nil
end

-- C_TooltipInfo.GetTraitEntry sets getterName/getterArgs with the exact
-- TraitNodeEntryID and rank, so multi-rank Forever talents can show the
-- exact rank instead of a single SpellID fallback.
local function tryAppendTraitGetter(tooltip, data)
  if usable(data.getterName) and data.getterName == "GetTraitEntry" and type(data.getterArgs) == "table" then
    local entryId, rank = data.getterArgs[1], data.getterArgs[2]
    if usable(entryId) and appendTalent(tooltip, entryId, usable(rank) and rank or nil) then
      return true
    end
  end
  return false
end

local function onItemTooltip(tooltip, data)
  if not shouldProcessTooltip(tooltip, data) then return end
  -- Truthiness on a secret id raises and taints the addon. Ask first.
  if usable(data.id) then appendName(tooltip, "item", data.id) end
end

local function onSpellTooltip(tooltip, data)
  if not shouldProcessTooltip(tooltip, data) then return end
  if tryAppendTraitGetter(tooltip, data) then return end
  if usable(data.id) then appendName(tooltip, "spell", data.id) end
end

local function onTraitTooltip(tooltip, data)
  if not shouldProcessTooltip(tooltip, data) then return end
  if tryAppendTraitGetter(tooltip, data) then return end
  if usable(data.id) then appendTalent(tooltip, data.id, nil) end
end

local function onUnitTooltip(tooltip, data)
  if not shouldProcessTooltip(tooltip, data) then return end
  -- data.id is a unit token here, not a creature id; the guid carries it.
  -- Both the token and the guid can be secret.
  if not usable(data.id) then return end
  local guid = UnitGUID and UnitGUID(data.id)
  if usable(guid) then
    appendName(tooltip, "npc", npcIdFromGuid(guid))
  end
end

local function hookTooltips()
  hookTraitTooltips()
  if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    local types = Enum.TooltipDataType
    local hookedAny = false
    if types.Item ~= nil then
      TooltipDataProcessor.AddTooltipPostCall(types.Item, onItemTooltip)
      hookedAny = true
    end
    if types.Spell ~= nil then
      TooltipDataProcessor.AddTooltipPostCall(types.Spell, onSpellTooltip)
      hookedAny = true
    end
    if types.Trait ~= nil then
      TooltipDataProcessor.AddTooltipPostCall(types.Trait, onTraitTooltip)
      hookedAny = true
    end
    if types.Unit ~= nil then
      TooltipDataProcessor.AddTooltipPostCall(types.Unit, onUnitTooltip)
      hookedAny = true
    end
    if hookedAny then return true end
  end
  return hookTooltipsClassic()
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(_, _, loaded)
  if loaded ~= addonName then return end
  WordHunterWoWENPanelDB = WordHunterWoWENPanelDB or {}
  hookTooltips()
end)
