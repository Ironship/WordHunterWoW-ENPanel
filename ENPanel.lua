local addonName = ...

local frame
local hideWatched = {}
local db
-- Which passage the NPC is showing. The base addon works this out too, and its
-- answer is preferred when it is installed, but this addon has to stand on its
-- own: without it there is nothing to ask.
local lastPassage = "offer"
local lastPlainBody
local lastCaveat
local lastMissingPassage
local lastQuestId
local displayedPassage
local displayedCatalog
local lastAudioPassage
local lastAudioMatchesPassage
local lastAudioTranscript
local lastAudioTitle
local lastAudioGossipText
local lastAudioUnitGUID
local lastAudioNpcName
local enAudioListenerBound
local kitRefreshBound
local renderedHookBase
local padRegistered
local padButtonsDirty = true
local lastHighlightState
local wordBits = {}
local lastLayoutWidth
local resizeTimer
local lastRenderedKey
local lastBuiltKey
local rebuildWordLayout
local recolorWordBits
local clearSpokenHighlight
local refreshSpokenHighlight
local spokenHighlightColors
local spokenSync = {
  scrollFollow = true,
  lastSpeaking = false,
  elapsed = 0,
}
local applyChromeStyle
local layoutChrome
local refreshPadHint
local refreshAudioButton
local function registerPadFrame()
  if frame and not padRegistered and not (InCombatLockdown and InCombatLockdown())
      and ConsolePort and type(ConsolePort.AddInterfaceCursorFrame) == "function" then
    padRegistered = ConsolePort:AddInterfaceCursorFrame(frame)
  end
end

local SPOKEN_PUNCT_MARKS = { "„", "“", "”", "‚", "‘", "’", "«", "»", "…", "–", "—" }

local function applyBodyFont(fs)
  if not fs then return end
  local bodyFont = _G.QuestFont and "QuestFont" or "GameFontHighlight"
  if fs.SetFontObject then fs:SetFontObject(bodyFont) end
  if fs.GetFont and fs.SetFont then
    local path, size, flags = fs:GetFont()
    if path then fs:SetFont(path, math.max(size or 13, 14), flags or "") end
  end
end

local function splitLines(text)
  local body = tostring(text or "")
  if body == "" then return {} end
  if body:sub(-1) ~= "\n" then body = body .. "\n" end
  local lines = {}
  for line in body:gmatch("([^\n]*)\n") do
    local tokens = {}
    for token in line:gmatch("%S+") do
      tokens[#tokens + 1] = token
    end
    lines[#lines + 1] = tokens
  end
  return lines
end

local function spokenWordKey(text)
  if type(text) ~= "string" or text == "" then return "" end
  local cleaned = text:find("|", 1, true)
    and text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    or text
  local Addon = WordHunterWoW_Addon
  local key
  if Addon and type(Addon.wordKey) == "function" then
    key = Addon.wordKey(cleaned)
  else
    key = cleaned:lower()
  end
  if key == "" then return "" end
  key = key:gsub("[%p]+", "")
  if key:find("[\194\226]") then
    for i = 1, #SPOKEN_PUNCT_MARKS do
      key = key:gsub(SPOKEN_PUNCT_MARKS[i], "")
    end
  end
  return key
end

local function layoutContent(immediate)
  if not frame or not frame.content then return end
  local scrollW = frame.scroll and frame.scroll.GetWidth and frame.scroll:GetWidth() or 0
  local contentW = math.max(160, scrollW > 0 and scrollW or (frame:GetWidth() - 52))
  frame.content:SetWidth(contentW)
  if not rebuildWordLayout then return end
  if lastBuiltKey == lastRenderedKey and lastLayoutWidth and math.abs(contentW - lastLayoutWidth) < 1 then
    return
  end
  if immediate or not lastLayoutWidth or not frame:IsShown()
      or not (type(C_Timer) == "table" and type(C_Timer.NewTimer) == "function") then
    if resizeTimer and type(resizeTimer.Cancel) == "function" then
      pcall(resizeTimer.Cancel, resizeTimer)
      resizeTimer = nil
    end
    rebuildWordLayout(frame)
    return
  end
  if resizeTimer and type(resizeTimer.Cancel) == "function" then
    pcall(resizeTimer.Cancel, resizeTimer)
  end
  resizeTimer = C_Timer.NewTimer(0.05, function()
    resizeTimer = nil
    if frame and rebuildWordLayout then rebuildWordLayout(frame) end
  end)
end

-- Not the compatibility layer from the base addon: this addon stands on its own
-- and must not depend on it. All that is needed here is which family of client
-- this is, and whether the required Blizzard UI atlases exist.
local function isClassicClient()
  return type(WOW_PROJECT_ID) == "number" and type(WOW_PROJECT_MAINLINE) == "number"
     and WOW_PROJECT_ID ~= WOW_PROJECT_MAINLINE
end

local function hasAtlas(name)
  return C_Texture and type(C_Texture.GetAtlasInfo) == "function"
    and C_Texture.GetAtlasInfo(name) ~= nil
end

local function usesLightSurface(target)
  if not target then return false end
  local Addon = WordHunterWoW_Addon
  if Addon and type(Addon.UsesLightSurface) == "function" then
    return Addon.UsesLightSurface(target) and true or false
  end
  return rawget(target, "whwNativeStyle") == "reader"
end

local INK_LIGHT = { 0.09, 0.05, 0.02 }
local INK_DARK = { 0.94, 0.95, 0.97 }
local TITLE_INK_LIGHT = { 0.06, 0.03, 0.01 }
local MUTED_INK_LIGHT = { 0.24, 0.17, 0.10 }
local MUTED_INK_DARK = { 0.68, 0.72, 0.80 }

local function readerInk(target)
  -- Standalone EN-Panel has no colored word-status underlines, so on parchment
  -- match Blizzard's deep crisp quest-log ink rather than the lighter brown
  -- ink WordHunterWoW calibrates for status underlines.
  if usesLightSurface(target) then return INK_LIGHT end
  local Addon = WordHunterWoW_Addon
  if Addon and type(Addon.ReaderInk) == "function" then
    local c = Addon.ReaderInk(target)
    if type(c) == "table" then return c end
  end
  return INK_DARK
end

local function titleInk(target)
  if usesLightSurface(target) then return TITLE_INK_LIGHT end
  return readerInk(target)
end

local function mutedInk(target)
  if usesLightSurface(target) then return MUTED_INK_LIGHT end
  local Addon = WordHunterWoW_Addon
  if Addon and type(Addon.PaletteFor) == "function" then
    local palette = Addon.PaletteFor(false)
    if palette and type(palette.muted) == "table" then return palette.muted end
  end
  return MUTED_INK_DARK
end

local function setTextShadow(fontString, light)
  if not (fontString and fontString.SetShadowColor and fontString.SetShadowOffset) then return end
  if light then
    fontString:SetShadowColor(0, 0, 0, 0)
    fontString:SetShadowOffset(0, 0)
  else
    fontString:SetShadowColor(0, 0, 0, 0.9)
    fontString:SetShadowOffset(1, -1)
  end
end

local function setTitleShadow(fontString, light)
  if not (fontString and fontString.SetShadowColor and fontString.SetShadowOffset) then return end
  if light then
    fontString:SetShadowColor(1, 0.88, 0.65, 0.35)
    fontString:SetShadowOffset(0, -1)
  else
    fontString:SetShadowColor(0, 0, 0, 0.9)
    fontString:SetShadowOffset(1, -1)
  end
end

local function gamePadHintsEnabled()
  local Addon = WordHunterWoW_Addon
  if Addon and type(Addon.GamePadHintsEnabled) == "function" then
    return Addon.GamePadHintsEnabled() and true or false
  end
  if Addon and Addon.GetGamePadEnabled and not Addon.GetGamePadEnabled() then return false end
  local style = C_InputInterfaceStyle and C_InputInterfaceStyle.GetCurrentStyle
  local kinds = Enum and Enum.InputDeviceInterfaceType
  if type(style) == "function" and kinds and kinds.Gamepad and style() ~= kinds.Gamepad then
    return false
  end
  if C_GamePad and C_GamePad.IsEnabled then return C_GamePad.IsEnabled() and true or false end
  if GetCVarBool then return GetCVarBool("GamePadEnable") and true or false end
  return false
end

local PAD_FALLBACK_LABELS = {
  PADDUP = "D-Up",
  PADDDOWN = "D-Down",
  PADDLEFT = "D-Left",
  PADDRIGHT = "D-Right",
  PADLSHOULDER = "LB",
  PADRSHOULDER = "RB",
  PADLSTICK = "L3",
  PADRSTICK = "R3",
  PADLTRIGGER = "LT",
  PADRTRIGGER = "RT",
  PAD1 = "A",
  PAD2 = "B",
  PAD3 = "X",
  PAD4 = "Y",
}

local function resolveInputIconAtlas(util, key)
  local labels = {}
  for _, part in ipairs(util.GetInputIconNameFromBindingKey(key)) do
    local textures = util.GetActiveInputIconButtonTextures(part)
    local atlas = textures and util.GetNormalActiveInputIconButtonTexture(part)
    if type(atlas) ~= "string" then return nil end
    labels[#labels + 1] = CreateAtlasMarkup(atlas, 20, 20)
  end
  if #labels > 0 then return table.concat(labels, " + ") end
end

local function formatPadKey(key)
  local Addon = WordHunterWoW_Addon
  if Addon and type(Addon.InputKeyText) == "function" then
    return Addon.InputKeyText(key)
  end
  if ConsolePort and type(ConsolePort.GetFormattedButtonCombination) == "function" then
    local ok, glyph = pcall(ConsolePort.GetFormattedButtonCombination, ConsolePort, key, "")
    if ok and type(glyph) == "string" and glyph ~= "" then return glyph end
  end
  local util = rawget(_G, "InputIconTextureSetUtility")
  if type(util) == "table" and type(CreateAtlasMarkup) == "function"
      and type(util.GetInputIconNameFromBindingKey) == "function"
      and type(util.GetActiveInputIconButtonTextures) == "function"
      and type(util.GetNormalActiveInputIconButtonTexture) == "function" then
    local ok, text = pcall(resolveInputIconAtlas, util, key)
    if ok and type(text) == "string" and text ~= "" then return text end
  end
  local text = GetBindingText and GetBindingText(key, 1)
  if type(text) == "string" and text ~= "" and text ~= key and not text:match("^%d+$") then
    return text
  end
  return PAD_FALLBACK_LABELS[key] or key
end

local function createStyledScrollFrame(parent)
  local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
  local bar = rawget(scroll, "ScrollBar")
  if not bar or not hasAtlas("minimal-scrollbar-track-top") then return scroll end
  bar:SetWidth(8)
  bar:ClearAllPoints()
  bar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 6, 0)
  bar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 6, 0)
  for _, name in ipairs({ "ScrollUpButton", "ScrollDownButton", "Top", "Bottom", "Middle" }) do
    local region = rawget(bar, name)
    if region then
      region:Hide()
      if name:find("Button", 1, true) and region.HookScript then
        region:HookScript("OnShow", function(self) self:Hide() end)
      end
    end
  end
  local function threePieces(anchor, layer, names)
    local top = bar:CreateTexture(nil, layer)
    local mid = bar:CreateTexture(nil, layer)
    local bottom = bar:CreateTexture(nil, layer)
    top:SetAtlas(names[1]); mid:SetAtlas(names[2]); bottom:SetAtlas(names[3])
    top:SetSize(8, 8); bottom:SetSize(8, 8)
    top:SetPoint("TOPLEFT", anchor, "TOPLEFT"); top:SetPoint("TOPRIGHT", anchor, "TOPRIGHT")
    bottom:SetPoint("BOTTOMLEFT", anchor, "BOTTOMLEFT"); bottom:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT")
    mid:SetPoint("TOPLEFT", top, "BOTTOMLEFT"); mid:SetPoint("BOTTOMRIGHT", bottom, "TOPRIGHT")
    return { top, mid, bottom }
  end
  threePieces(bar, "BACKGROUND", { "minimal-scrollbar-track-top", "!minimal-scrollbar-track-middle", "minimal-scrollbar-track-bottom" })
  local thumb = bar:GetThumbTexture()
  if thumb and hasAtlas("minimal-scrollbar-small-thumb-top") then
    thumb:SetTexture("Interface\\Buttons\\WHITE8X8")
    thumb:SetVertexColor(1, 1, 1, 0)
    thumb:SetSize(8, 24)
    threePieces(thumb, "ARTWORK", { "minimal-scrollbar-small-thumb-top", "minimal-scrollbar-small-thumb-middle", "minimal-scrollbar-small-thumb-bottom" })
  end
  return scroll
end

local function applyTheme(target)
  local Addon = WordHunterWoW_Addon
  if Addon and Addon.ApplyBackground then
    Addon.ApplyBackground(target)
  elseif rawget(target, "whwNativeStyle") then
    if target.SetBackdrop then target:SetBackdrop(nil) end
    for _, name in ipairs({ "Bg", "TopTileStreaks" }) do
      local region = rawget(target, name)
      if region then region:Hide() end
    end
    if not rawget(target, "whwReadingBackground") then
      target.whwReadingBackground = target:CreateTexture(nil, "BACKGROUND", nil, 1)
    end
    local bg = target.whwReadingBackground
    bg:ClearAllPoints()
    bg:SetPoint("TOPLEFT", target, "TOPLEFT", 5, -21)
    bg:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", -2, 2)
    if hasAtlas("QuestDetailsBackgrounds") then
      bg:SetAtlas("QuestDetailsBackgrounds")
      bg:SetHorizTile(false)
      bg:SetVertTile(false)
      bg:SetVertexColor(1, 1, 1, 1)
    else
      bg:SetColorTexture(0.90, 0.77, 0.55, 1)
      bg:SetVertexColor(1, 1, 1, 1)
    end
    bg:SetAlpha(1)
    target:SetToplevel(true)
  elseif isClassicClient() then
    -- Classic's own frames are all this tooltip skin, and the panel should look
    -- like it belongs beside them. The base addon defaults to the same thing
    -- there, so a player with both installed sees one style, not two.
    target:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 16,
      tile = true, tileSize = 16, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    target:SetBackdropColor(0.04, 0.06, 0.10, 1)
    target:SetBackdropBorderColor(0.22, 0.24, 0.34, 0.95)
  else
    target:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 } })
    target:SetBackdropColor(0.08, 0.09, 0.13, 1)
    target:SetBackdropBorderColor(0.22, 0.24, 0.34, 0.95)
  end
  if applyChromeStyle then applyChromeStyle(target) end
end

local function expandTokens(text)
  text = tostring(text or "")
  return (text:gsub("{name}", "<name>"):gsub("{class}", "<class>")
    :gsub("{race}", "<race>"):gsub("{sex}", "<sex>"))
end

local function usableValue(value)
  if value == nil then return false end
  if canaccessvalue and not canaccessvalue(value) then return false end
  if issecretvalue and issecretvalue(value) then return false end
  return true
end

local function gossipKeyFromUnit()
  if type(UnitGUID) ~= "function" then return nil end
  local guid = UnitGUID("npc")
  if not usableValue(guid) or type(guid) ~= "string" then
    guid = UnitGUID("questnpc")
  end
  if not usableValue(guid) or type(guid) ~= "string" then return nil end
  local kind, id = guid:match("^([^-]+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-")
  if not id then return nil end
  if kind == "Creature" or kind == "Vehicle" then return tonumber(id) end
  if kind == "GameObject" then return "object:" .. id end
  return nil
end

local function gossipText(key)
  local tableGossip = WordHunterWoW_GossipEN
  if type(tableGossip) ~= "table" or not key then return nil end
  local entry = tableGossip[key]
  if not entry then return nil end
  local title
  if type(key) == "number" and type(WordHunterWoW_ENNames_NPC) == "table" then
    title = WordHunterWoW_ENNames_NPC[key]
  end
  if type(entry) == "string" then
    if entry == "" then return nil end
    return title or "English", expandTokens(entry), nil
  elseif type(entry) == "table" then
    local parts = {}
    for _, line in ipairs(entry) do
      if type(line) == "string" and line ~= "" then
        parts[#parts + 1] = expandTokens(line)
      end
    end
    if #parts == 0 then return nil end
    local caveat = #parts > 1
      and "[This NPC has multiple greeting lines; showing all recorded English variants.]" or nil
    return title or "English", table.concat(parts, "\n\n"), caveat
  end
  return nil
end

local function questText(questId, passage)
  local Addon = WordHunterWoW_Addon
  local entry
  if Addon and Addon.GetEnglishQuestRecord then
    entry = Addon.GetEnglishQuestRecord(questId)
  else
    entry = WordHunterWoW_QuestEN and WordHunterWoW_QuestEN[tonumber(questId)]
  end
  if not entry then return nil end
  local title = expandTokens(entry.title or "")
  local description = expandTokens(entry.description or "")
  local objectives = expandTokens(entry.objectives or "")
  -- The player is reading the progress or hand-in line, and this record has the
  -- English for it. Show that, not the opening text: they are different
  -- passages, and until now the panel could only apologise for the difference.
  if passage == "progress" and (entry.progress or "") ~= "" then
    local text = expandTokens(entry.progress)
    return title, text, true, true, text
  end
  -- "reward" is what both this addon and the base call the hand-in frame.
  if passage == "reward" and (entry.completion or "") ~= "" then
    local text = expandTokens(entry.completion)
    return title, text, true, true, text
  end
  if passage == "sourceObjective" and (entry.sourceObjective or "") ~= "" then
    return title, expandTokens(entry.sourceObjective), true, true, description ~= "" and description or nil
  end
  if passage == "title" and title ~= "" then
    return title, expandTokens(title), true, true, description ~= "" and description or nil
  end
  local body = description
  if objectives ~= "" then body = body .. (body ~= "" and "\n\n" or "") .. objectives end
  -- Whether this record has the quest's opening text at all. Retail records
  -- always do; Classic records never do, because the source has none.
  return title, body, description ~= "", false, description ~= "" and description or nil
end

-- A Blizzard global can be missing entirely on one game and be something other
-- than a frame on another, so nothing here indexes one without checking.
local function isShown(frame)
  return (type(frame) == "table" and type(frame.IsShown) == "function" and frame:IsShown()) and true or false
end

local function catalogReader()
  local Addon = WordHunterWoW_Addon
  if Addon and Addon.lastQuest and Addon.lastQuest.catalog and isShown(Addon.panel) then return Addon end
end

local function questFrameOpen()
  return isShown(QuestFrame)
end

local function gossipFrameOpen()
  return isShown(GossipFrame)
end

local function questLogOpen()
  -- Classic's quest log is a window of its own. Retail's lives inside the world
  -- map, which is why Retail needs both halves checked.
  if isShown(QuestLogFrame) then return true end
  local details = QuestMapFrame and QuestMapFrame.DetailsFrame
  if isShown(details) then return true end
  return isShown(WorldMapFrame) and isShown(QuestMapFrame)
end

-- Classic has no C_QuestLog.GetSelectedQuest. Its quest log knows which row is
-- selected, and GetQuestLogTitle returns the quest id somewhere among its
-- results -- the position has moved between builds, so rather than counting
-- commas, take the number that maps back to the row we started from.
local function classicSelectedQuestId()
  if type(GetQuestLogSelection) ~= "function" or type(GetQuestLogTitle) ~= "function" then return nil end
  if type(GetQuestLogIndexByID) ~= "function" then return nil end
  local index = GetQuestLogSelection()
  if not index or index <= 0 then return nil end
  local function pick(...)
    for i = 1, select("#", ...) do
      local value = select(i, ...)
      if type(value) == "number" and value > 0 and GetQuestLogIndexByID(value) == index then
        return value
      end
    end
    return nil
  end
  return pick(GetQuestLogTitle(index))
end

local function currentQuestId()
  local reader = catalogReader()
  if reader then return reader.lastQuest.id end
  if questFrameOpen() then
    local id = GetQuestID and GetQuestID()
    if id and id > 0 then return id end
  end
  local id = QuestMapFrame_GetDetailQuestID and QuestMapFrame_GetDetailQuestID()
  if id and id > 0 then return id end
  id = C_QuestLog and C_QuestLog.GetSelectedQuest and C_QuestLog.GetSelectedQuest()
  if id and id > 0 then return id end
  id = classicSelectedQuestId()
  if id and id > 0 then return id end
  id = GetQuestID and GetQuestID()
  if id and id > 0 then return id end
  return nil
end

local function hideIfOrphaned()
  if not frame or not frame:IsShown() then return end
  if displayedCatalog then
    if not catalogReader() then frame:Hide() end
    return
  end
  if not questFrameOpen() and not questLogOpen() and not gossipFrameOpen() then
    frame:Hide()
  end
end

local function watchHide(target)
  if not target or hideWatched[target] then return end
  hideWatched[target] = true
  target:HookScript("OnHide", function()
    C_Timer.After(0, hideIfOrphaned)
  end)
end

-- The panel sits beside whichever window it is translating, and those two are
-- nowhere near each other: an NPC's dialogue opens small and to the left, the
-- map fills most of the screen. A single remembered position cannot serve both
-- -- put it where it belongs next to the dialogue and it lands over the middle
-- of the map -- so each window keeps its own.
local function currentHost()
  local reader = catalogReader()
  if reader then return "map", reader.panel end
  if isShown(QuestFrame) then return "quest", QuestFrame end
  if isShown(GossipFrame) then return "quest", GossipFrame end
  -- Classic's quest log window stands in for Retail's map here. It is the same
  -- situation from the panel's point of view -- the player is reading the log
  -- rather than talking to an NPC -- so it shares the remembered position and
  -- an upgrading player keeps the one they already set.
  if isShown(QuestLogFrame) then return "map", QuestLogFrame end
  if isShown(WorldMapFrame) then return "map", WorldMapFrame end
  return nil, nil
end

local context = "quest"

local function savedPositions()
  if not db then return nil end
  db.pos = db.pos or {}
  -- Earlier versions kept one position for both. Seed both contexts with it so
  -- an upgrade does not throw away where the player had put the panel.
  if db.point and db.x and db.y then
    local old = { point = db.point, relativePoint = db.relativePoint, x = db.x, y = db.y }
    db.pos.quest = db.pos.quest or old
    db.pos.map = db.pos.map or old
    db.point, db.relativePoint, db.x, db.y = nil, nil, nil, nil
  end
  return db.pos
end

local function savePosition()
  if not frame then return end
  local positions = savedPositions()
  if not positions then return end
  local x, y = frame:GetLeft(), frame:GetTop()
  if type(x) ~= "number" or type(y) ~= "number" then return end
  -- Pin it to the screen rather than to the window it was sitting beside. Once
  -- it has been moved by hand it should stay put instead of following that
  -- window around, and the stored numbers have to still mean the same thing.
  frame:ClearAllPoints()
  frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
  positions[context] = { point = "TOPLEFT", relativePoint = "BOTTOMLEFT", x = x, y = y }
end

local function anchorFrame()
  if not frame then return end
  local key, host = currentHost()
  context = key or context
  local positions = savedPositions()
  local saved = positions and positions[context]
  frame:ClearAllPoints()
  if saved then
    frame:SetPoint(saved.point, UIParent, saved.relativePoint or saved.point, saved.x, saved.y)
  elseif host then
    frame:SetPoint("TOPLEFT", host, "TOPRIGHT", 4, 0)
  else
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  end
end

local function currentAudioRequest()
  if displayedPassage == "gossip" then
    return {
      questID = 0,
      passage = "gossip",
      title = lastAudioTitle,
      transcript = lastAudioTranscript,
      gossipText = lastAudioGossipText,
      unitGUID = lastAudioUnitGUID,
      npcName = lastAudioNpcName,
    }
  end
  local qid = tonumber(lastQuestId)
  if not qid or qid <= 0 then return nil end
  return {
    questID = qid,
    passage = lastAudioPassage or displayedPassage or "offer",
    matchesPassage = lastAudioMatchesPassage,
    title = lastAudioTitle,
    transcript = lastAudioTranscript,
  }
end

local function applySoftDisabled(btn, dimmed)
  if not btn then return end
  -- Keep the button enabled so clicking it can display the install/missing notice.
  if btn.Enable then btn:Enable() end
  local Addon = WordHunterWoW_Addon
  if rawget(btn, "whwTemplateArt") and Addon and Addon.Kit and Addon.Kit.PaintAction then
    btn.whwSoftDisabled = dimmed or nil
    Addon.Kit.PaintAction(btn)
    return
  end
  if btn.SetAlpha then btn:SetAlpha(dimmed and 0.72 or 1) end
  local art = rawget(btn, "enPanelArt")
  if art then
    for _, region in ipairs(art) do
      if region.SetDesaturated then region:SetDesaturated(dimmed and true or false) end
    end
  end
  local fs = btn.GetFontString and btn:GetFontString()
  if fs and fs.SetTextColor then
    if dimmed then fs:SetTextColor(0.65, 0.65, 0.65)
    else fs:SetTextColor(1, 0.82, 0) end
  end
end

layoutChrome = function()
  if not frame then return end
  local native = rawget(frame, "whwNativeStyle") ~= nil
  local titleTop = native and 36 or 14
  local titleRight = native and -22 or -40
  if frame.title then
    frame.title:ClearAllPoints()
    frame.title:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -titleTop)
    frame.title:SetPoint("TOPRIGHT", frame, "TOPRIGHT", titleRight, -titleTop)
  end
  if frame.headingRule then
    frame.headingRule:ClearAllPoints()
    frame.headingRule:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -(titleTop + 26))
    frame.headingRule:SetPoint("TOPRIGHT", frame, "TOPRIGHT", native and -22 or -18, -(titleTop + 26))
  end
  local scrollTop = titleTop + (native and 42 or 34)
  local hintText = frame.padHint and frame.padHint:GetText() or ""
  local hasHint = hintText ~= ""
  local hintH = 0
  if frame.padHint then
    frame.padHint:ClearAllPoints()
    frame.padHint:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 18, 9)
    frame.padHint:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -22, 9)
    frame.padHint:SetWidth(math.max(1, frame:GetWidth() - 40))
    frame.padHint:SetHeight(0)
    hintH = hasHint and (math.ceil(frame.padHint:GetStringHeight() or 12) + 4) or 0
    frame.padHint:SetHeight(hintH)
  end
  local footPad = 10 + hintH
  local hasBtn = frame.audioButton and frame.audioButton:IsShown() and true or false
  if frame.audioButton then
    frame.audioButton:SetHeight(24)
    frame.audioButton:ClearAllPoints()
    frame.audioButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -22, footPad)
  end
  local footerH = footPad + (hasBtn and 32 or (hasHint and 6 or 8))
  if frame.footerLine then
    if hasBtn or hasHint then
      frame.footerLine:ClearAllPoints()
      frame.footerLine:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 18, footerH - 4)
      frame.footerLine:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", native and -22 or -18, footerH - 4)
      frame.footerLine:Show()
    else
      frame.footerLine:Hide()
    end
  end
  if frame.scroll then
    frame.scroll:ClearAllPoints()
    frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -scrollTop)
    frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", native and -28 or -34, footerH + 4)
  end
  layoutContent()
end

refreshAudioButton = function()
  if not frame or not frame.audioButton then return end
  local audio = rawget(_G, "WordHunterWoW_ENAudio")
  if audio and not enAudioListenerBound and type(audio.RegisterListener) == "function" then
    enAudioListenerBound = true
    audio.RegisterListener(refreshAudioButton)
  end
  local btn = frame.audioButton
  local wasShown = btn:IsShown() and true or false
  local req = currentAudioRequest()
  if not req or not audio then
    btn:Hide()
    btn.whwSoftDisabled = nil
    if wasShown then
      if refreshPadHint then refreshPadHint() else layoutChrome() end
    end
    return
  end
  local state = audio.GetState(req)
  btn:SetText(state.status == "playing" and "Stop EN" or "Play EN")
  local fs = btn.GetFontString and btn:GetFontString()
  local textWidth = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
  local btnW = math.max(68, math.ceil(textWidth) + 20)
  btn:SetSize(btnW, 24)
  applySoftDisabled(btn, state.status ~= "ready" and state.status ~= "playing")
  btn:Show()
  if not wasShown then
    if refreshPadHint then refreshPadHint() else layoutChrome() end
  else
    layoutChrome()
  end
end

local function bindKitRefresh()
  local Addon = WordHunterWoW_Addon
  if not kitRefreshBound and Addon and Addon.Kit and type(Addon.Kit.OnRefresh) == "function" then
    kitRefreshBound = true
    Addon.Kit.OnRefresh(function()
      if frame then
        applyChromeStyle(frame)
        if refreshAudioButton then refreshAudioButton() end
      end
    end)
  end
end

local function ensureFrame()
  if frame then return frame end
  if hasAtlas("QuestDetailsBackgrounds") then
    local ok, nativeFrame = pcall(CreateFrame, "Frame", "WordHunterWoWENPanelFrame", UIParent, "ButtonFrameTemplate,BackdropTemplate")
    if ok and nativeFrame and type(nativeFrame.SetTitle) == "function" then
      frame = nativeFrame
      frame.whwNativeStyle = "reader"
      if type(ButtonFrameTemplate_HidePortrait) == "function" then
        ButtonFrameTemplate_HidePortrait(frame)
      end
      local inset = rawget(frame, "Inset")
      if inset then inset:Hide() end
      frame:SetTitle("English Quest Panel")
    elseif ok and nativeFrame then
      nativeFrame:Hide()
    end
  end
  if not frame then
    frame = CreateFrame("Frame", "WordHunterWoWENPanelFrame", UIParent, "BackdropTemplate")
  end
  frame:SetSize(420, 480)
  frame:SetFrameStrata("FULLSCREEN_DIALOG")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    savePosition()
  end)
  -- A frame with no anchor point has no position, and the game draws nothing --
  -- Show() succeeds and the panel is simply not on screen anywhere. Every child
  -- below is anchored; the window itself never was, so it has never actually
  -- been visible on its own.
  anchorFrame()
  if WordHunterWoW_Addon and WordHunterWoW_Addon.MakeResizable then
    WordHunterWoW_Addon.MakeResizable(frame, "enPanel", 300, 240, 760, 820)
  else
    frame:SetResizable(true)
    if frame.SetResizeBounds then
      frame:SetResizeBounds(300, 240, 760, 820)
    else
      -- Classic has no SetResizeBounds; it is the one call that replaced these
      -- two. Guarding it without a fallback leaves the window with no limits at
      -- all there, so it can be dragged down to nothing or out past the screen
      -- with no way back. The base addon learned this and fixed it in
      -- Core.lua; this branch -- the standalone one, which is the whole point
      -- of shipping a Vanilla manifest -- never got the same treatment.
      if frame.SetMinResize then frame:SetMinResize(300, 240) end
      if frame.SetMaxResize then frame:SetMaxResize(760, 820) end
    end
    local handle = CreateFrame("Button", nil, frame)
    handle:SetSize(16, 16)
    handle:SetPoint("BOTTOMRIGHT", -4, 4)
    handle:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    handle:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    handle:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    local function stopSizing() frame:StopMovingOrSizing() end
    handle:RegisterForDrag("LeftButton")
    handle:SetScript("OnDragStart", function() frame:StartSizing("BOTTOMRIGHT") end)
    handle:SetScript("OnDragStop", stopSizing)
    handle:SetScript("OnMouseUp", stopSizing)
    frame:HookScript("OnHide", stopSizing)
    frame.resizeHandle = handle
  end
  if db and db.w and db.h then frame:SetSize(db.w, db.h) end
  frame:HookScript("OnSizeChanged", function(self)
    if db then
      db.w, db.h = self:GetWidth(), self:GetHeight()
    end
    layoutChrome()
  end)
  local titleFont = (rawget(frame, "whwNativeStyle") and _G.QuestTitleFont) and "QuestTitleFont" or "GameFontNormalLarge"
  frame.title = frame:CreateFontString(nil, "OVERLAY", titleFont)
  if frame.title.GetFont and frame.title.SetFont then
    local path, size, flags = frame.title:GetFont()
    if path then frame.title:SetFont(path, math.max(size or 18, 19), flags or "") end
  end
  frame.title:SetJustifyH("LEFT")
  frame.title:SetMaxLines(1)
  if hasAtlas("spellbook-divider") then
    frame.headingRule = frame:CreateTexture(nil, "ARTWORK")
    frame.headingRule:SetAtlas("spellbook-divider")
    frame.headingRule:SetHeight(11)
    frame.headingRuleAtlas = true
  else
    frame.headingRule = frame:CreateTexture(nil, "ARTWORK")
    frame.headingRule:SetHeight(1)
  end
  frame.footerLine = frame:CreateTexture(nil, "ARTWORK")
  frame.footerLine:SetHeight(1)
  frame.footerLine:Hide()
  -- Keep ButtonFrameTemplate's own CloseButton; replacing it leaves an invisible cross on Forever.
  local close = rawget(frame, "CloseButton")
  if not close then
    close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetSize(24, 24)
    close:SetPoint("TOPRIGHT", -2, -2)
  end
  local Addon = WordHunterWoW_Addon
  local audioButton
  if Addon and type(Addon.createActionButton) == "function" then
    audioButton = Addon.createActionButton(frame, "Play EN")
  else
    local btnTemplate = hasAtlas("128-RedButton-Left") and "SharedButtonTemplate" or "UIPanelButtonTemplate"
    audioButton = CreateFrame("Button", nil, frame, btnTemplate)
    audioButton:SetText("Play EN")
    local art = {}
    for _, region in ipairs({ audioButton:GetRegions() }) do
      if region.GetObjectType and region:GetObjectType() == "Texture" then
        art[#art + 1] = region
      end
    end
    audioButton.enPanelArt = art
  end
  audioButton:SetSize(74, 24)
  audioButton:SetScript("OnClick", function(self)
    local audio = rawget(_G, "WordHunterWoW_ENAudio")
    local req = currentAudioRequest()
    if audio and req then
      audio.Toggle(req, self)
    end
    refreshAudioButton()
    if refreshSpokenHighlight then refreshSpokenHighlight(true) end
  end)
  audioButton:HookScript("OnEnter", function(self)
    if not GameTooltip then return end
    local audio = rawget(_G, "WordHunterWoW_ENAudio")
    local req = currentAudioRequest()
    if not audio or not req then return end
    local state = audio.GetState(req)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(state.tooltipTitle or "Play English audio")
    if state.tooltipBody and state.tooltipBody ~= "" then
      GameTooltip:AddLine(state.tooltipBody, 0.8, 0.82, 0.88, true)
    end
    if gamePadHintsEnabled() then
      GameTooltip:AddLine(formatPadKey("PADLSTICK") .. " / " .. formatPadKey("PADLTRIGGER"), 1, 0.82, 0, true)
    end
    GameTooltip:Show()
  end)
  audioButton:HookScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)
  audioButton:Hide()
  frame.audioButton = audioButton
  frame.scroll = createStyledScrollFrame(frame)
  frame.content = CreateFrame("Frame", nil, frame.scroll)
  frame.content:SetSize(368, 1)
  frame.scroll:SetScrollChild(frame.content)
  local padHint = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  padHint:SetJustifyH("LEFT")
  padHint:SetWordWrap(true)
  frame.padHint = padHint
  local function syncPadButtons()
    registerPadFrame()
    if padButtonsDirty and not (InCombatLockdown and InCombatLockdown())
        and type(frame.EnableGamePadButton) == "function" then
      frame:EnableGamePadButton(true)
      frame:SetPropagateKeyboardInput(true)
      padButtonsDirty = false
    end
  end
  refreshPadHint = function()
    syncPadButtons()
    local enabled = gamePadHintsEnabled()
    local cursor = ConsolePort and ConsolePort.IsCursorActive and ConsolePort:IsCursorActive()
    local text = ""
    if enabled then
      if cursor then
        text = "ConsolePort: use cursor hints to scroll / close"
      else
        local parts = {
          formatPadKey("PADDUP") .. "/" .. formatPadKey("PADDDOWN") .. ": scroll",
        }
        if frame.audioButton and frame.audioButton:IsShown() then
          parts[#parts + 1] = formatPadKey("PADLSTICK") .. ": play EN"
        end
        parts[#parts + 1] = formatPadKey("PAD2") .. ": close"
        text = table.concat(parts, "  ·  ")
      end
    end
    padHint:SetText(text)
    layoutChrome()
  end
  frame:HookScript("OnShow", refreshPadHint)
  frame:HookScript("OnShow", refreshAudioButton)
  frame:HookScript("OnShow", function()
    spokenSync.elapsed = 0
    layoutContent(true)
    if refreshSpokenHighlight then refreshSpokenHighlight(true) end
  end)
  frame:HookScript("OnHide", function()
    spokenSync.elapsed = 0
    if clearSpokenHighlight then clearSpokenHighlight() end
  end)
  local spokenTicker = CreateFrame("Frame", nil, frame)
  spokenTicker:SetScript("OnUpdate", function(_, elapsed)
    local Spoken = rawget(_G, "Spoken")
    if not Spoken and spokenSync.lastClip == nil and not spokenSync.activeWidgets then
      return
    end
    spokenSync.elapsed = spokenSync.elapsed + (elapsed or 0)
    local interval = (not spokenSync.lastSpeaking and spokenSync.callbacksBound == Spoken) and 0.5 or 0.05
    if spokenSync.elapsed < interval then return end
    spokenSync.elapsed = 0
    if refreshSpokenHighlight then refreshSpokenHighlight() end
  end)
  if frame.EnableGamePadButton then
    if not (InCombatLockdown and InCombatLockdown()) then
      frame:EnableGamePadButton(true)
      frame:SetPropagateKeyboardInput(true)
      padButtonsDirty = false
    end
    frame:SetScript("OnGamePadButtonDown", function(self, key)
      if InCombatLockdown and InCombatLockdown() then return end
      local base = WordHunterWoW_Addon
      local handled = false
      local cursor = ConsolePort and ConsolePort.IsCursorActive and ConsolePort:IsCursorActive()
      if not cursor and not (base and base.GetGamePadEnabled and not base.GetGamePadEnabled()) then
        if key == "PAD2" then self:Hide(); handled = true
        elseif (key == "PADLSTICK" or key == "PADLTRIGGER")
            and frame.audioButton and frame.audioButton:IsShown() then
          local handler = frame.audioButton:GetScript("OnClick")
          if handler then handler(frame.audioButton) end
          handled = true
        elseif key == "PADDUP" or key == "PADDDOWN" or key == "PADLSHOULDER" or key == "PADRSHOULDER" then
          local up = key == "PADDUP" or key == "PADLSHOULDER"
          local amount = (key == "PADDUP" or key == "PADDDOWN") and 32 or frame.scroll:GetHeight() * .8
          frame.scroll:SetVerticalScroll(math.max(0, math.min(frame.scroll:GetVerticalScrollRange(),
            frame.scroll:GetVerticalScroll() + (up and -amount or amount))))
          handled = true
        end
      end
      if handled then padButtonsDirty = true end
      self:SetPropagateKeyboardInput(not handled)
    end)
  end
  local padEvents = CreateFrame("Frame", nil, frame)
  for _, event in ipairs({ "ADDON_LOADED", "PLAYER_REGEN_ENABLED", "UPDATE_BINDINGS", "CVAR_UPDATE", "GAME_PAD_ACTIVE_CHANGED", "GAME_PAD_CONFIGS_CHANGED", "GAME_PAD_CONNECTED", "GAME_PAD_DISCONNECTED" }) do
    pcall(padEvents.RegisterEvent, padEvents, event)
  end
  padEvents:SetScript("OnEvent", function(_, event, name)
    if event == "CVAR_UPDATE" and type(name) == "string" and not name:lower():match("^gamepad") then return end
    if event == "ADDON_LOADED" or event == "PLAYER_REGEN_ENABLED" then
      syncPadButtons()
    end
    if not frame:IsShown() then return end
    refreshPadHint()
  end)
  if C_InputInterfaceStyle and type(C_InputInterfaceStyle.GetCurrentStyle) == "function" then
    local wait, last = 0, nil
    padEvents:SetScript("OnUpdate", function(_, elapsed)
      wait = wait + (elapsed or 0)
      if wait < 0.5 then return end
      wait = 0
      local now = gamePadHintsEnabled()
      if last ~= nil and now ~= last then refreshPadHint() end
      last = now
    end)
  end
  local bodyFont = _G.QuestFont and "QuestFont" or "GameFontHighlight"
  frame.text = frame.content:CreateFontString(nil, "OVERLAY", bodyFont)
  applyBodyFont(frame.text)
  frame.text:SetPoint("TOPLEFT", 0, 0)
  frame.text:SetJustifyH("LEFT")
  frame.text:SetJustifyV("TOP")
  frame.text:SetWordWrap(false)
  frame.text:Hide()

  -- Size. The whole window is scaled rather than its font strings one by one:
  -- SetScale takes the title, the text and the scroll bar with it, and nothing
  -- has to know which fields exist.
  --
  -- The base addon keeps every size in one settings page, so this reads its
  -- value when it is there. That is a plain read of a global the other addon
  -- happens to have saved -- no dependency, no load order -- and this addon
  -- still works on its own with its own remembered size.
  function frame.ApplyTextScale()
    local scale
    local base = _G.WordHunterWoWDB
    if type(base) == "table" and type(base.settings) == "table" then
      local v = base.settings.enPanelTextScale
      if type(v) == "number" and v >= 0.8 and v <= 2.0 then scale = v end
    end
    if not scale and type(db) == "table" then
      local v = db.scale
      if type(v) == "number" and v >= 0.8 and v <= 2.0 then scale = v end
    end
    if frame.SetScale then frame:SetScale(scale or 1.0) end
  end
  frame.ApplyTextScale()
  applyTheme(frame)
  layoutChrome()
  bindKitRefresh()
  frame:Hide()
  -- Publish after its children exist. The initial scale is already applied;
  -- rerendering the base here would enter the catalog callback during creation.
  if WordHunterWoW_Addon then WordHunterWoW_Addon.enPanel = frame end
  return frame
end

-- New and older base addons can both host this panel; standalone uses the
-- same readable palette without adding a dependency or changing load order.
local function colorHex(key, fallback)
  local Addon = WordHunterWoW_Addon
  if Addon and Addon.COLORS and Addon.COLORS.text and Addon.ColorHex then
    return Addon.ColorHex(key)
  end
  return fallback
end

-- The same arrangement for the words the panel says in its own voice. The base
-- addon keeps every such string in one table so a translator has one place to
-- work through, and a player who has both addons should read one set of words
-- rather than two; standalone -- the ordinary case -- falls back to the English
-- written here, which is why each caller passes its own fallback rather than
-- leaving the panel with a blank line where a sentence should be.
local function label(key, fallback)
  local Addon = WordHunterWoW_Addon
  local labels = Addon and Addon.LABELS
  local value = labels and labels[key]
  return type(value) == "string" and value or fallback
end

-- --- Spoken live word highlight (standalone yellow box + outline) -----------
-- Mirrors WordHunterWoW's Spoken:GetCaption() tracking so standalone EN-Panel
-- highlights each spoken word and auto-scrolls along without needing the base
-- addon installed.
do
  local SPOKEN_LOOKAHEAD = 6
  local SPOKEN_MIN_SHARE = 0.6
  local SPOKEN_TEXT_LIGHT = { 0.44, 0.05, 0.03 }
  local SPOKEN_GLOW_LIGHT = { 1.00, 0.82, 0.12, 0.36 }
  local SPOKEN_EDGE_LIGHT = { 0.85, 0.58, 0.04, 0.82 }
  local SPOKEN_TEXT_DARK = { 1.00, 0.82, 0.00 }
  local SPOKEN_GLOW_DARK = { 1.00, 0.82, 0.00, 0.24 }
  local SPOKEN_EDGE_DARK = { 1.00, 0.84, 0.15, 0.72 }

  local cachedSpoken, cachedSpokenOk

  local function spokenCaptionProvider()
    local Spoken = rawget(_G, "Spoken")
    if type(Spoken) ~= "table"
        or type(Spoken.IsCompatible) ~= "function"
        or type(Spoken.GetCaption) ~= "function" then
      cachedSpoken, cachedSpokenOk = nil, false
      return nil
    end
    if cachedSpoken ~= Spoken then
      local ok, compatible = pcall(Spoken.IsCompatible, Spoken, 1)
      cachedSpoken = Spoken
      cachedSpokenOk = ok and compatible and true or false
    end
    if not cachedSpokenOk then return nil end
    return Spoken
  end

  local function spokenHighlightEnabled()
    local base = _G.WordHunterWoWDB
    if type(base) == "table" and type(base.settings) == "table"
        and base.settings.spokenWordHighlight == false then
      return false
    end
    return true
  end

  spokenHighlightColors = function(target)
    if usesLightSurface(target) then
      return SPOKEN_TEXT_LIGHT, SPOKEN_GLOW_LIGHT, SPOKEN_EDGE_LIGHT
    end
    return SPOKEN_TEXT_DARK, SPOKEN_GLOW_DARK, SPOKEN_EDGE_DARK
  end

  local function ensureSpokenBox(w)
    if not w.spokenGlow then
      local glow = w:CreateTexture(nil, "BORDER", nil, 0)
      glow:SetPoint("TOPLEFT", w, "TOPLEFT", -3, 2)
      glow:SetPoint("BOTTOMRIGHT", w, "BOTTOMRIGHT", 3, -2)
      w.spokenGlow = glow
    end
    if not w.spokenEdges then
      local glow = w.spokenGlow
      local top = w:CreateTexture(nil, "BORDER", nil, 1)
      top:SetPoint("TOPLEFT", glow, "TOPLEFT")
      top:SetPoint("TOPRIGHT", glow, "TOPRIGHT")
      top:SetHeight(1)
      local bottom = w:CreateTexture(nil, "BORDER", nil, 1)
      bottom:SetPoint("BOTTOMLEFT", glow, "BOTTOMLEFT")
      bottom:SetPoint("BOTTOMRIGHT", glow, "BOTTOMRIGHT")
      bottom:SetHeight(1)
      local left = w:CreateTexture(nil, "BORDER", nil, 1)
      left:SetPoint("TOPLEFT", glow, "TOPLEFT")
      left:SetPoint("BOTTOMLEFT", glow, "BOTTOMLEFT")
      left:SetWidth(1)
      local right = w:CreateTexture(nil, "BORDER", nil, 1)
      right:SetPoint("TOPRIGHT", glow, "TOPRIGHT")
      right:SetPoint("BOTTOMRIGHT", glow, "BOTTOMRIGHT")
      right:SetWidth(1)
      w.spokenEdges = { top, bottom, left, right }
    end
  end

  local function showSpokenBox(w, glowCol, edgeCol)
    ensureSpokenBox(w)
    w.spokenGlow:SetColorTexture(glowCol[1], glowCol[2], glowCol[3], glowCol[4])
    w.spokenGlow:Show()
    for _, edge in ipairs(w.spokenEdges) do
      edge:SetColorTexture(edgeCol[1], edgeCol[2], edgeCol[3], edgeCol[4])
      edge:Show()
    end
  end

  local function hideSpokenBox(w)
    if w.spokenGlow then w.spokenGlow:Hide() end
    if w.spokenEdges then
      for _, edge in ipairs(w.spokenEdges) do edge:Hide() end
    end
  end

  local function widgetTop(widget)
    if type(widget.topY) ~= "number" then return nil end
    return -widget.topY
  end

  local function isWidgetInView(scroll, widget)
    if not (scroll and scroll:IsShown() and widget) then return false end
    local top = widgetTop(widget)
    if not top then return false end
    local view = scroll:GetHeight() or 0
    if view <= 0 then return true end
    local current = scroll:GetVerticalScroll() or 0
    local h = widget:GetHeight() or 16
    return top >= current - 2 and top + h <= current + view + 2
  end

  local function scrollWidgetIntoView(scroll, content, widget)
    if not (scroll and content and scroll:IsShown() and widget) then return end
    local top = widgetTop(widget)
    if not top then return end
    local view = scroll:GetHeight() or 0
    local contentH = content:GetHeight() or 0
    local maxScroll = math.max(0, contentH - view)
    if maxScroll <= 0 or view <= 0 then return end
    local current = scroll:GetVerticalScroll() or 0
    local h = widget:GetHeight() or 16
    if top < current or top + h > current + view then
      scroll:SetVerticalScroll(math.max(0, math.min(maxScroll, top - 8)))
    end
  end

  local activeWidgetsPool = {}

  local function restoreActiveWidgets(silent)
    local widgets = spokenSync.activeWidgets
    spokenSync.activeWidgets = nil
    spokenSync.activeKey = nil
    spokenSync.lastActiveWord = nil
    if not widgets then return end
    for i = 1, #widgets do
      local w = widgets[i]
      widgets[i] = nil
      hideSpokenBox(w)
      if not silent and w.text then
        if w.enR then
          w.text:SetTextColor(w.enR, w.enG, w.enB)
        elseif frame then
          local ink = readerInk(frame)
          w.text:SetTextColor(ink[1], ink[2], ink[3])
        end
      end
    end
  end

  clearSpokenHighlight = function(silent)
    restoreActiveWidgets(silent)
  end

  local function alignFrom(capKeys, capCount, tokKeys, tokCount, firstStart, firstEnd)
    local map, found, counted, nextToken = {}, 0, 0, firstStart
    local i = 1
    while i <= capCount do
      local key = capKeys[i]
      if key ~= "" then
        counted = counted + 1
        local last = math.min(tokCount,
          found == 0 and (firstEnd + SPOKEN_LOOKAHEAD) or (nextToken + SPOKEN_LOOKAHEAD))
        local matched = false
        for t = nextToken, last do
          if tokKeys[t] == key then
            map[i] = { t }
            found = found + 1
            nextToken = t + 1
            matched = true
            break
          end
        end
        if not matched then
          for t = nextToken, last do
            local tk = tokKeys[t]
            if tk ~= "" and #tk < #key and key:sub(1, #tk) == tk then
              for t2 = t + 1, math.min(tokCount, t + 2) do
                if tokKeys[t2] ~= "" then
                  if tk .. tokKeys[t2] == key then
                    map[i] = { t, t2 }
                    found = found + 1
                    nextToken = t2 + 1
                    matched = true
                  end
                  break
                end
              end
              if matched then break end
            end
          end
        end
        if not matched and i < capCount then
          local i2
          for j = i + 1, math.min(capCount, i + 2) do
            if capKeys[j] ~= "" then i2 = j break end
          end
          if i2 then
            local pairKey = key .. capKeys[i2]
            for t = nextToken, last do
              if tokKeys[t] == pairKey then
                map[i] = { t }
                map[i2] = { t }
                found = found + 2
                counted = counted + 1
                nextToken = t + 1
                i = i2
                break
              end
            end
          end
        end
      end
      i = i + 1
    end
    return map, found, counted
  end

  local function alignSpokenWords(captionWords, targets, targetCount, paraStarts)
    if type(captionWords) ~= "table" or type(targets) ~= "table" then return nil end
    local capCount = #captionWords
    local tokCount = targetCount or #targets
    if capCount == 0 or tokCount == 0 then return nil end

    local capKeys = {}
    for i = 1, capCount do
      local entry = captionWords[i]
      capKeys[i] = spokenWordKey(type(entry) == "table" and entry.text or entry)
    end
    local tokKeys = {}
    for t = 1, tokCount do
      local target = targets[t]
      if type(target) == "table" then
        if target.spokenKey ~= nil then
          tokKeys[t] = target.spokenKey
        else
          local raw = (target.text and target.text.GetText and target.text:GetText()) or ""
          tokKeys[t] = spokenWordKey(raw)
        end
      else
        tokKeys[t] = spokenWordKey(target)
      end
    end

    local starts = (type(paraStarts) == "table" and #paraStarts > 0) and paraStarts or { 1 }
    local bestMap, bestFound, bestCounted = nil, 0, 0
    for s = 1, #starts do
      local firstStart = starts[s]
      local firstEnd = (starts[s + 1] and (starts[s + 1] - 1)) or tokCount
      if firstStart >= 1 and firstStart <= tokCount then
        local map, found, counted = alignFrom(capKeys, capCount, tokKeys, tokCount, firstStart, firstEnd)
        if found > bestFound then
          bestMap, bestFound, bestCounted = map, found, counted
        end
      end
    end
    if not bestMap or bestCounted == 0
        or bestFound < math.min(3, bestCounted)
        or bestFound < bestCounted * SPOKEN_MIN_SHARE then
      return nil
    end
    local firstMapped, lastMapped
    for idx in pairs(bestMap) do
      if not firstMapped or idx < firstMapped then firstMapped = idx end
      if not lastMapped or idx > lastMapped then lastMapped = idx end
    end
    return bestMap, firstMapped, lastMapped
  end

  local function resolveActiveTargets(map, firstMapped, lastMapped, activeWord, targets)
    if not map or not firstMapped or not lastMapped then return nil end
    if type(activeWord) ~= "number" or activeWord < firstMapped or activeWord > lastMapped then
      return nil
    end
    if map[activeWord] then return map[activeWord] end
    local prevIdx = activeWord - 1
    while prevIdx >= firstMapped and not map[prevIdx] do prevIdx = prevIdx - 1 end
    local nextIdx = activeWord + 1
    while nextIdx <= lastMapped and not map[nextIdx] do nextIdx = nextIdx + 1 end
    if prevIdx == activeWord - 1 and nextIdx == activeWord + 1 then
      local prevList, nextList = map[prevIdx], map[nextIdx]
      local prevEnd = prevList[#prevList]
      local nextStart = nextList[1]
      local mid = nextStart - prevEnd == 2 and targets[prevEnd + 1] or nil
      if mid and mid.spokenKey ~= "" then
        return { prevEnd + 1 }
      end
    end
    if prevIdx >= firstMapped then return map[prevIdx] end
    return nil
  end

  local function bindSpokenHighlightCallbacks(Spoken)
    if spokenSync.callbacksBound == Spoken then return end
    if type(Spoken.RegisterCallback) ~= "function" then return end
    spokenSync.callbacksBound = Spoken
    local function onSpokenEvent()
      if refreshAudioButton then refreshAudioButton() end
      if refreshSpokenHighlight then refreshSpokenHighlight(true) end
    end
    for _, event in ipairs({ "CLIP_STARTED", "CLIP_STOPPED", "QUEUE_EMPTY", "AUDIO_CHANGED" }) do
      pcall(Spoken.RegisterCallback, Spoken, event, onSpokenEvent)
    end
  end

  refreshSpokenHighlight = function(force)
    if not frame or not frame:IsShown() then
      clearSpokenHighlight()
      return
    end
    local Spoken = spokenCaptionProvider()
    if not Spoken then
      if spokenSync.lastClip ~= nil or spokenSync.lastSpeaking then
        spokenSync.lastClip, spokenSync.lastSpeaking = nil, false
        if refreshAudioButton then refreshAudioButton() end
      end
      clearSpokenHighlight()
      return
    end
    bindSpokenHighlightCallbacks(Spoken)

    local ok, caption = pcall(Spoken.GetCaption, Spoken)
    if not ok or type(caption) ~= "table" then caption = nil end

    local clip = caption and caption.clip or nil
    local speaking = caption ~= nil and caption.speaking == true
    if clip ~= spokenSync.lastClip or speaking ~= spokenSync.lastSpeaking then
      spokenSync.lastClip = clip
      spokenSync.lastSpeaking = speaking
      if refreshAudioButton then refreshAudioButton() end
    end

    if not spokenHighlightEnabled() or not speaking or not clip
        or type(caption.words) ~= "table" or not caption.activeWord then
      clearSpokenHighlight()
      return
    end

    local words = caption.words
    local serial = frame.layoutSerial
    local clipChanged = (spokenSync.clip ~= clip or spokenSync.words ~= words)
    if clipChanged or spokenSync.layoutSerial ~= serial then
      if clipChanged then spokenSync.scrollFollow = true end
      spokenSync.clip = clip
      spokenSync.words = words
      spokenSync.layoutSerial = serial
      spokenSync.lastActiveWord = nil
      spokenSync.map, spokenSync.firstMapped, spokenSync.lastMapped = nil, nil, nil
      if (frame.wordCount or 0) > 0 then
        local map, firstMapped, lastMapped = alignSpokenWords(
          words, wordBits, frame.wordCount, frame.paraStarts)
        if map then
          spokenSync.map, spokenSync.firstMapped, spokenSync.lastMapped = map, firstMapped, lastMapped
        end
      end
    end

    if not spokenSync.map then
      clearSpokenHighlight()
      return
    end

    if not force and not clipChanged and spokenSync.lastActiveWord == caption.activeWord then
      return
    end

    local indices = resolveActiveTargets(
      spokenSync.map, spokenSync.firstMapped, spokenSync.lastMapped, caption.activeWord, wordBits)
    if not indices or #indices == 0 then
      clearSpokenHighlight()
      return
    end

    local key = #indices == 1 and indices[1] or table.concat(indices, ",")
    if not force and not clipChanged and spokenSync.activeKey == key then
      spokenSync.lastActiveWord = caption.activeWord
      return
    end

    local prevFirst = spokenSync.activeWidgets and spokenSync.activeWidgets[1]
    if not clipChanged and prevFirst then
      spokenSync.scrollFollow = isWidgetInView(frame.scroll, prevFirst)
    end

    restoreActiveWidgets()

    local widgets = activeWidgetsPool
    local n = 0
    for i = 1, #indices do
      local w = wordBits[indices[i]]
      if w and w:IsShown() then
        n = n + 1
        widgets[n] = w
      end
    end
    if n == 0 then
      clearSpokenHighlight()
      return
    end

    spokenSync.activeKey = key
    spokenSync.activeWidgets = widgets
    spokenSync.lastActiveWord = caption.activeWord
    local textCol, glowCol, edgeCol = spokenHighlightColors(frame)
    for _, w in ipairs(widgets) do
      showSpokenBox(w, glowCol, edgeCol)
      if w.text then w.text:SetTextColor(textCol[1], textCol[2], textCol[3]) end
    end

    local first = widgets[1]
    if isWidgetInView(frame.scroll, first) then
      spokenSync.scrollFollow = true
    elseif spokenSync.scrollFollow then
      scrollWidgetIntoView(frame.scroll, frame.content, first)
    end
  end
end

local HL_SENT_LIGHT = { 0.37, 0.15, 0.03 }
local HL_WORD_LIGHT = { 0.62, 0.08, 0.03 }
local HL_BG_LIGHT = { 0.55, 0.36, 0.10, 0.16 }
local HL_CAVEAT_LIGHT = { 0.24, 0.17, 0.10 }
local HL_SENT_DARK = { 0.80, 0.91, 1.00 }
local HL_WORD_DARK = { 1.00, 0.66, 0.61 }
local HL_BG_DARK = { 0.18, 0.27, 0.36, 0.55 }
local HL_CAVEAT_DARK = { 0.76, 0.80, 0.86 }

recolorWordBits = function(target)
  local f = target or frame
  if not f or not f.content then return end
  local Addon = WordHunterWoW_Addon
  local light = usesLightSurface(f)
  local ink = readerInk(f)
  local sentenceIndex = lastHighlightState and lastHighlightState[1] or nil
  local word = lastHighlightState and lastHighlightState[2] or nil
  local occurrence = lastHighlightState and lastHighlightState[3] or nil
  local locale = lastHighlightState and lastHighlightState[4] or nil
  local deSentence = lastHighlightState and lastHighlightState[5] or nil
  local wordTokens
  if sentenceIndex and word and lastPlainBody and Addon
      and type(Addon.SplitSentences) == "function"
      and type(Addon.MatchEnglishTokenIndexes) == "function" then
    local sentences = Addon.SplitSentences(lastPlainBody)
    local sentence = sentences and sentences[sentenceIndex]
    if sentence then
      wordTokens = Addon.MatchEnglishTokenIndexes(sentence, word, occurrence, locale, deSentence)
    end
  end
  local sentCol, wordCol, bgCol, caveatCol
  if light then
    sentCol = HL_SENT_LIGHT
    wordCol = HL_WORD_LIGHT
    bgCol = HL_BG_LIGHT
    caveatCol = HL_CAVEAT_LIGHT
  else
    if Addon and type(Addon.EnglishHighlightColors) == "function" then
      sentCol, wordCol, bgCol = Addon.EnglishHighlightColors(f)
    end
    sentCol = sentCol or HL_SENT_DARK
    wordCol = wordCol or HL_WORD_DARK
    bgCol = bgCol or HL_BG_DARK
    caveatCol = HL_CAVEAT_DARK
  end

  local first
  local count = f.wordCount or 0
  for i = 1, count do
    local bit = wordBits[i]
    if bit and bit:IsShown() then
      if bit.caveat then
        bit.enR, bit.enG, bit.enB = caveatCol[1], caveatCol[2], caveatCol[3]
        bit.text:SetTextColor(caveatCol[1], caveatCol[2], caveatCol[3])
        if bit.glow then bit.glow:Hide() end
      elseif sentenceIndex and bit.sentenceIndex == sentenceIndex then
        local isWord = wordTokens and bit.sentenceToken and wordTokens[bit.sentenceToken]
        local c = isWord and wordCol or sentCol
        bit.enR, bit.enG, bit.enB = c[1], c[2], c[3]
        bit.text:SetTextColor(c[1], c[2], c[3])
        if not bit.glow then
          bit.glow = bit:CreateTexture(nil, "BACKGROUND")
          bit.glow:SetPoint("TOPLEFT", bit, "TOPLEFT", -2, 1)
          bit.glow:SetPoint("BOTTOMRIGHT", bit, "BOTTOMRIGHT", 2, -1)
        end
        bit.glow:SetColorTexture(bgCol[1], bgCol[2], bgCol[3], bgCol[4])
        bit.glow:Show()
        if not first then first = bit end
      else
        bit.enR, bit.enG, bit.enB = ink[1], ink[2], ink[3]
        bit.text:SetTextColor(ink[1], ink[2], ink[3])
        if bit.glow then bit.glow:Hide() end
      end
      setTextShadow(bit.text, light)
    end
  end

  if spokenSync.activeWidgets and spokenHighlightColors then
    local textCol = spokenHighlightColors(f)
    for _, bit in ipairs(spokenSync.activeWidgets) do
      if bit and bit:IsShown() and bit.text then
        bit.text:SetTextColor(textCol[1], textCol[2], textCol[3])
      end
    end
  elseif first and sentenceIndex and f.scroll and f.scroll:IsShown() and type(first.topY) == "number" then
    local view = f.scroll:GetHeight() or 0
    local contentH = f.content:GetHeight() or 0
    local maxScroll = math.max(0, contentH - view)
    local current = f.scroll:GetVerticalScroll() or 0
    local top = -first.topY
    local h = first:GetHeight() or 16
    if top < current or top + h > current + view then
      f.scroll:SetVerticalScroll(math.max(0, math.min(maxScroll, top - 8)))
    end
  end
end

rebuildWordLayout = function(target)
  local f = target or frame
  if not f or not f.content or not f.text then return end
  local Addon = WordHunterWoW_Addon
  local scrollW = f.scroll and f.scroll.GetWidth and f.scroll:GetWidth() or 0
  local contentW = math.max(160, scrollW > 0 and scrollW or (f:GetWidth() - 52))
  f.content:SetWidth(contentW)

  applyBodyFont(f.text)
  f.text:SetText("a b")
  local w1 = f.text:GetStringWidth() or 0
  f.text:SetText("ab")
  local w2 = f.text:GetStringWidth() or 0
  local spaceW = w1 > w2 and math.max(3, math.min(8, math.ceil(w1 - w2))) or 4
  f.text:SetText("Ag")
  local h = math.ceil(f.text:GetStringHeight() or 14)
  local tokenH = math.max(16, h + 2)
  local lineStep = tokenH + 2

  clearSpokenHighlight(true)
  for i = 1, #wordBits do
    local bit = wordBits[i]
    if bit then
      if bit.glow then bit.glow:Hide() end
      if bit.spokenGlow then bit.spokenGlow:Hide() end
      if bit.spokenEdges then
        for _, edge in ipairs(bit.spokenEdges) do edge:Hide() end
      end
      bit:Hide()
    end
  end

  local blocks
  if lastPlainBody and lastPlainBody ~= "" then
    blocks = { { text = lastPlainBody, caveat = false } }
    if lastCaveat and lastCaveat ~= "" then
      blocks[#blocks + 1] = { text = lastCaveat, caveat = true }
    end
  else
    blocks = { { text = "English text is not available for this quest.", caveat = true } }
  end

  local x, y, maxX = 3, -2, contentW - 3
  local used = 0
  local paraStarts = {}
  local sentenceOffset = 0
  local tokenize = (Addon and type(Addon.TextLines) == "function") and Addon.TextLines or splitLines
  local hasSentenceIdx = Addon and type(Addon.TokenSentenceIndexes) == "function"
    and type(Addon.SplitSentences) == "function"

  for index, block in ipairs(blocks) do
    local sentenceOfToken = {}
    if not block.caveat and hasSentenceIdx then
      for _, si in ipairs(Addon.TokenSentenceIndexes(block.text)) do
        sentenceOfToken[#sentenceOfToken + 1] = sentenceOffset + si
      end
      sentenceOffset = sentenceOffset + #Addon.SplitSentences(block.text)
    end
    local tokenNum = 0
    local sentenceTokenCounts = {}
    if index > 1 then
      x = 3
      y = y - math.floor(lineStep * 1.5)
    end
    for lineIdx, tokens in ipairs(tokenize(block.text)) do
      if lineIdx > 1 and x > 3 then
        x = 3
        y = y - lineStep
      end
      if #tokens == 0 then
        y = y - math.floor(lineStep * 0.65)
      else
        if not block.caveat then
          paraStarts[#paraStarts + 1] = used + 1
        end
        for _, token in ipairs(tokens) do
          used = used + 1
          tokenNum = tokenNum + 1
          local bit = wordBits[used]
          if not bit then
            bit = CreateFrame("Frame", nil, f.content)
            bit.text = bit:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            bit.text:SetPoint("CENTER")
            bit.text:SetWordWrap(false)
            wordBits[used] = bit
          end
          applyBodyFont(bit.text)
          bit.text:SetText(token)
          bit.caveat = block.caveat and true or false
          bit.spokenKey = (not block.caveat) and spokenWordKey(token) or ""
          if not block.caveat and hasSentenceIdx then
            bit.sentenceIndex = sentenceOfToken[tokenNum]
            local si = bit.sentenceIndex
            if si then
              sentenceTokenCounts[si] = (sentenceTokenCounts[si] or 0) + 1
              bit.sentenceToken = sentenceTokenCounts[si]
            else
              bit.sentenceToken = nil
            end
          else
            bit.sentenceIndex = nil
            bit.sentenceToken = nil
          end
          local rawW = math.min(maxX - 3, math.max(1, math.ceil(bit.text:GetStringWidth() or 0)))
          if x > 3 and x + rawW > maxX then
            x = 3
            y = y - lineStep
          end
          bit.topY = y
          bit:ClearAllPoints()
          bit:SetPoint("TOPLEFT", f.content, "TOPLEFT", x, y)
          bit:SetSize(rawW, tokenH)
          bit:Show()
          x = x + rawW + spaceW
        end
      end
    end
  end

  f.wordCount = used
  f.paraStarts = paraStarts
  f.layoutSerial = (f.layoutSerial or 0) + 1
  lastLayoutWidth = contentW
  lastBuiltKey = lastRenderedKey
  f.content:SetHeight(math.max(24, -y + tokenH + 14))
  if f.scroll and f.scroll.UpdateScrollChildRect then f.scroll:UpdateScrollChildRect() end
  recolorWordBits(f)
  if refreshSpokenHighlight then refreshSpokenHighlight(true) end
end

local function paintEnglishBody(target, highlightSentence, word, occurrence, locale, deSentence)
  local f = target or frame
  if not f or not f.text then return end
  lastHighlightState = highlightSentence and { highlightSentence, word, occurrence, locale, deSentence } or nil
  if lastBuiltKey ~= lastRenderedKey or not f.wordCount then
    rebuildWordLayout(f)
  else
    recolorWordBits(f)
  end
end

applyChromeStyle = function(target)
  if not target then return end
  local light = usesLightSurface(target)
  local ink = readerInk(target)
  local tInk = titleInk(target)
  local muted = mutedInk(target)
  if target.title then
    target.title:SetTextColor(tInk[1], tInk[2], tInk[3])
    setTitleShadow(target.title, light)
  end
  if target.headingRule then
    if rawget(target, "headingRuleAtlas") then
      target.headingRule:SetAlpha(light and 0.90 or 0.45)
    else
      target.headingRule:SetColorTexture(ink[1], ink[2], ink[3], 0.25)
    end
  end
  if target.footerLine then
    target.footerLine:SetColorTexture(ink[1], ink[2], ink[3], light and 0.28 or 0.25)
  end
  if target.padHint then
    target.padHint:SetTextColor(muted[1], muted[2], muted[3])
    setTextShadow(target.padHint, light)
  end
  if target.wordCount and lastBuiltKey == lastRenderedKey then
    recolorWordBits(target)
    if refreshSpokenHighlight then refreshSpokenHighlight(true) end
  end
end

local function showQuest(questId)
  local Addon = WordHunterWoW_Addon
  local reader = catalogReader()
  local quest = reader and reader.lastQuest
  if quest and (quest.readOnly or quest.sourceLocale == "enUS" or quest.sourceLocale == "enGB") then
    if frame then frame:Hide() end
    return
  end
  if Addon and Addon.GetIntegratedLayout and Addon.GetIntegratedLayout() then
    if frame then frame:Hide() end
    return
  end
  questId = quest and quest.id or questId or currentQuestId()
  if not questId or questId == 0 then return end
  local lastQuest = Addon and Addon.lastQuest
  local passage = (lastQuest and lastQuest.passage) or lastPassage
  local title, body, hasOpeningText, matchesPassage, transcript = questText(questId, passage)
  -- Blizzard's quest API publishes only the opening text and objectives, so for
  -- a long time that was all this panel had. Where the English for the progress
  -- or hand-in line is now known, matchesPassage is true and the panel shows the
  -- passage the player is actually reading. Where it is not, say so rather than
  -- passing off the opening text as a translation of something else.
  local caveat
  -- A record that is a title and nothing else: no opening text, no objective,
  -- no progress or hand-in line. 9,770 of the 49,041 shipped Retail records are
  -- exactly that, and 132 of those carry a title that admits it -- <UNUSED 1>,
  -- DEPRECATED. The other nine and a half thousand read as real quests, which
  -- is why this needs an answer of its own. Both branches below would name a
  -- passage that does not exist, and the objective one in particular left the
  -- reader looking down an empty panel for a line that was never there. Tested
  -- first, because whether there is anything at all to show settles the
  -- question before which passage was asked for can matter.
  --
  -- An empty string, not nil: nil is a quest this addon has no record of, and
  -- paintEnglishBody already has its own sentence for that.
  if body == "" then
    caveat = label("enNoText", "[No English text exists for this quest beyond its title.]")
  elseif body and passage and passage ~= "offer" and not matchesPassage then
    -- Addon is nil whenever the base addon is absent or switched off, which is
    -- the normal case now that this works on its own. Until lastPassage existed
    -- this branch could only be reached when the base had supplied the passage,
    -- so it was safe by accident; it is not any more.
    --
    -- Classic records have no opening text, so this branch used to claim it was
    -- showing the opening while actually showing the objective.
    if hasOpeningText == false then
      caveat = label("enNoOffer", "[No English opening text exists for this quest. Showing its objective.]")
    else
      caveat = label("enOfferOnly",
        "[Blizzard publishes no English text for this part of a quest. Showing the quest's opening text instead.]")
    end
  elseif body and hasOpeningText == false then
    -- A Classic record has the title and the objective and nothing else. Left
    -- unexplained, a one-line objective under a paragraph of German reads as if
    -- the translation had been cut short.
    caveat = label("enNoOffer", "[No English opening text exists for this quest. Showing its objective.]")
  end
  lastMissingPassage = caveat ~= nil
  if quest and quest.referenceNote then
    caveat = (caveat and caveat .. "\n" or "") .. "[" .. quest.referenceNote .. "]"
  end
  lastHighlightState = nil
  lastPlainBody = body
  lastCaveat = caveat
  lastQuestId, displayedPassage = tonumber(questId) or questId, passage
  displayedCatalog = quest and quest.id == questId or false
  lastAudioPassage = passage
  lastAudioMatchesPassage = matchesPassage
  lastAudioTranscript = transcript
  lastAudioTitle = title
  lastAudioGossipText = nil
  lastAudioUnitGUID = nil
  lastAudioNpcName = nil
  local f = ensureFrame()
  local renderKey = tostring(lastQuestId) .. ":" .. tostring(displayedPassage) .. ":" .. tostring(lastPlainBody or "") .. ":" .. tostring(lastCaveat or "")
  if renderKey ~= lastRenderedKey then
    lastRenderedKey = renderKey
    lastLayoutWidth = nil
    if f.scroll and f.scroll.SetVerticalScroll then f.scroll:SetVerticalScroll(0) end
  end
  applyTheme(f)
  -- Size before position. SetScale reinterprets the anchor offsets, so scaling
  -- after anchoring moved the window away from where it was just placed.
  if f.ApplyTextScale then f.ApplyTextScale() end
  anchorFrame()
  f.title:SetText(title or ("English quest #" .. questId))
  paintEnglishBody(f, nil)
  refreshAudioButton()
  if refreshSpokenHighlight then refreshSpokenHighlight(true) end
  f:Show()
  f:Raise()
end

local function showGossip()
  local Addon = WordHunterWoW_Addon
  if Addon and Addon.GetIntegratedLayout and Addon.GetIntegratedLayout() then
    if frame then frame:Hide() end
    return
  end
  local key = gossipKeyFromUnit()
  local title, body, caveat = gossipText(key)
  if not body or body == "" then
    if frame then frame:Hide() end
    return
  end
  local liveGossip = ""
  if type(C_GossipInfo) == "table" and type(C_GossipInfo.GetText) == "function" then
    local ok, v = pcall(C_GossipInfo.GetText)
    if ok and usableValue(v) and type(v) == "string" and v ~= "" then liveGossip = v end
  end
  if liveGossip == "" and type(GetGossipText) == "function" then
    local ok, v = pcall(GetGossipText)
    if ok and usableValue(v) and type(v) == "string" and v ~= "" then liveGossip = v end
  end
  if liveGossip == "" and type(GetGreetingText) == "function" then
    local ok, v = pcall(GetGreetingText)
    if ok and usableValue(v) and type(v) == "string" and v ~= "" then liveGossip = v end
  end
  local rawGuid
  if type(UnitGUID) == "function" then
    local ok, g = pcall(UnitGUID, "npc")
    if not ok or not usableValue(g) or type(g) ~= "string" then
      ok, g = pcall(UnitGUID, "questnpc")
    end
    if ok and usableValue(g) and type(g) == "string" then rawGuid = g end
  end
  local rawName
  if type(UnitName) == "function" then
    local ok, n = pcall(UnitName, "npc")
    if not ok or not usableValue(n) or type(n) ~= "string" then
      ok, n = pcall(UnitName, "questnpc")
    end
    if ok and usableValue(n) and type(n) == "string" then rawName = n end
  end
  lastMissingPassage = caveat ~= nil
  lastHighlightState = nil
  lastPlainBody = body
  lastCaveat = caveat
  lastQuestId, displayedPassage = 0, "gossip"
  displayedCatalog = false
  lastAudioPassage = "gossip"
  lastAudioMatchesPassage = nil
  lastAudioTranscript = body
  lastAudioTitle = title
  lastAudioGossipText = liveGossip ~= "" and liveGossip or nil
  lastAudioUnitGUID = rawGuid
  lastAudioNpcName = rawName
  local f = ensureFrame()
  local renderKey = tostring(lastQuestId) .. ":" .. tostring(displayedPassage) .. ":" .. tostring(lastPlainBody or "") .. ":" .. tostring(lastCaveat or "")
  if renderKey ~= lastRenderedKey then
    lastRenderedKey = renderKey
    lastLayoutWidth = nil
    if f.scroll and f.scroll.SetVerticalScroll then f.scroll:SetVerticalScroll(0) end
  end
  applyTheme(f)
  if f.ApplyTextScale then f.ApplyTextScale() end
  anchorFrame()
  f.title:SetText(title)
  paintEnglishBody(f, nil)
  refreshAudioButton()
  if refreshSpokenHighlight then refreshSpokenHighlight(true) end
  f:Show()
  f:Raise()
end

-- Hooking a name that does not exist is an error, and half of these names are
-- absent on any given game, so each one is checked before it is hooked and
-- hooked only once -- hooksecurefunc cannot be undone, and a second hook would
-- show the quest twice.
local hookedNames = {}
local function hookOnce(name, handler)
  if hookedNames[name] or type(_G[name]) ~= "function" then return false end
  hookedNames[name] = true
  hooksecurefunc(name, handler)
  return true
end

local function hookQuestUi()
  hookOnce("QuestInfo_ShowDescriptionText", function()
    C_Timer.After(0, function() showQuest() end)
  end)
  -- Reading a quest in the log always shows its offer text, whatever the last
  -- NPC conversation happened to be.
  hookOnce("QuestMapFrame_ShowQuestDetails", function()
    C_Timer.After(0, function()
      local questId = QuestMapFrame_GetDetailQuestID and QuestMapFrame_GetDetailQuestID()
      if not questId or questId == 0 then
        questId = C_QuestLog and C_QuestLog.GetSelectedQuest and C_QuestLog.GetSelectedQuest()
      end
      lastPassage = "offer"
      showQuest(questId)
    end)
  end)
  local function fromClassicLog()
    C_Timer.After(0, function()
      lastPassage = "offer"
      showQuest(classicSelectedQuestId())
    end)
  end
  hookOnce("QuestLog_SetSelection", fromClassicLog)
  hookOnce("QuestLog_UpdateQuestDetails", fromClassicLog)
  watchHide(QuestFrame)
  watchHide(GossipFrame)
  watchHide(WorldMapFrame)
  watchHide(QuestMapFrame)
  watchHide(QuestLogFrame)
  if QuestMapFrame and QuestMapFrame.DetailsFrame then watchHide(QuestMapFrame.DetailsFrame) end
end

-- Wire up the two-way integration with the base addon, if it is there. Safe to
-- call more than once and safe to call when the base is absent.
local function hookBaseAddon()
  local Addon = WordHunterWoW_Addon
  if not Addon then return end
  if renderedHookBase ~= Addon then
    renderedHookBase = Addon
    local previous = Addon.OnQuestPanelRendered
    Addon.OnQuestPanelRendered = function(quest, panel)
      if previous then previous(quest, panel) end
      watchHide(panel)
      if quest and quest.catalog then showQuest(quest.id) end
    end
    watchHide(Addon.panel)
  end
  if frame then
    Addon.enPanel = frame
    if Addon.ApplyWindowScale then Addon.ApplyWindowScale("enPanelTextScale") end
    bindKitRefresh()
  end
  Addon.OnIntegratedLayoutChanged = function(integrated)
    if integrated then
      if frame then frame:Hide() end
    elseif lastPassage == "gossip" or gossipFrameOpen() then
      showGossip()
    else
      showQuest()
    end
  end
  Addon.OnHighlightEnglishForWord = function(word, quest, deSentenceIndex, wordOccurrence, sentenceOnly)
    if not frame or not frame:IsShown() then return end
    if Addon.GetIntegratedLayout and Addon.GetIntegratedLayout() then return end
    if not Addon.MatchEnglishSentence or not lastPlainBody then return end
    local index
    -- A word, or a sentence number on its own. The second is how the German
    -- voiceover asks: it knows which sentence it is speaking and nobody has
    -- clicked anything, so the English side follows along as the quest is read
    -- aloud. Everything else about the check is unchanged -- the quest shown
    -- still has to be the quest asked about.
    if (word or deSentenceIndex) and quest and not lastMissingPassage
      and (tonumber(quest.id) or quest.id) == lastQuestId
      and (quest.passage or "offer") == (displayedPassage or "offer") then
      index = Addon.MatchEnglishSentence(quest.text, lastPlainBody, word, deSentenceIndex, quest.wordLocale)
    end
    local deSentence = index and deSentenceIndex and quest and quest.text and Addon.SplitSentences
      and Addon.SplitSentences(quest.text)[deSentenceIndex]
    paintEnglishBody(frame, index, not sentenceOnly and word or nil, wordOccurrence, quest and quest.wordLocale, deSentence)
  end
  if Addon.ApplyIntegratedLayout then Addon.ApplyIntegratedLayout() end
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("QUEST_DETAIL")
events:RegisterEvent("QUEST_PROGRESS")
events:RegisterEvent("QUEST_COMPLETE")
events:RegisterEvent("QUEST_FINISHED")
events:RegisterEvent("GOSSIP_SHOW")
events:RegisterEvent("GOSSIP_CLOSED")
pcall(events.RegisterEvent, events, "QUEST_GREETING")
events:SetScript("OnEvent", function(_, event, loaded)
  if event == "ADDON_LOADED" then
    if loaded == addonName then
      WordHunterWoWENPanelDB = WordHunterWoWENPanelDB or {}
      db = WordHunterWoWENPanelDB
      hookQuestUi()
      hookBaseAddon()
    elseif loaded == "WordHunterWoW" then
      -- The base addon may load after this one. Declaring it as an optional
      -- dependency would fix the order, but it also makes WoW file this addon
      -- under it in the AddOns list as though it were a component of it, which
      -- it is not. Reacting to the load instead costs one branch and leaves
      -- this addon standing on its own in the list.
      hookBaseAddon()
    elseif loaded == "Blizzard_WorldMap" or loaded == "Blizzard_UIPanels_Game"
        or loaded == "Blizzard_GossipUI" then
      hookQuestUi()
    end
  elseif event == "GOSSIP_SHOW" or event == "QUEST_GREETING" then
    lastPassage = "gossip"
    hookQuestUi()
    C_Timer.After(0, showGossip)
  elseif event == "GOSSIP_CLOSED" then
    if displayedPassage == "gossip" or lastPassage == "gossip" then
      lastPassage = "offer"
      if catalogReader() then showQuest() elseif frame then frame:Hide() end
    end
  elseif event == "QUEST_FINISHED" then
    lastPassage = "offer"
    if catalogReader() then showQuest() elseif frame then frame:Hide() end
  else
    -- QUEST_DETAIL is the offer, QUEST_PROGRESS the "are you done yet" line,
    -- QUEST_COMPLETE the hand-in. Only the first has English text behind it.
    if event == "QUEST_PROGRESS" then
      lastPassage = "progress"
    elseif event == "QUEST_COMPLETE" then
      lastPassage = "reward"
    else
      lastPassage = "offer"
    end
    hookQuestUi()
    C_Timer.After(0, function() showQuest() end)
  end
end)
