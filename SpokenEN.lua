-- On-demand English Spoken audio bridge for WordHunterWoW-ENPanel (standalone)
-- and WordHunterWoW (integrated two-column layout).
--
-- Spoken loads every enabled voice pack regardless of client locale, so when
-- both e.g. German and English packs are installed, English recordings are
-- already registered in VoiceOver.DataModules. This module resolves English
-- recordings without mutating Spoken's language settings and plays them
-- through Spoken's normal queue with a distinct key (":enUS") so English and
-- localized quest audio never collide.

local M = {}
_G.WordHunterWoW_ENAudio = M

local STANDARD_EN_PACKS = {
  "SpokenQuestsAudioAll",
  "SpokenQuestsAudioAlliance",
  "SpokenQuestsAudioHorde",
  "SpokenQuestsAudioShared",
  "SpokenQuestsAudioGossip",
}

local SPOKEN_CALLBACKS = {
  "CLIP_STARTED",
  "CLIP_STOPPED",
  "QUEUE_EMPTY",
  "AUDIO_CHANGED",
  "VOICE_PACKS_LOADED",
  "PART_SWITCHED",
}

local listeners = {}
local boundSpoken
local addonWatchFrame
local noticeFrame
local noticeText
local noticeTimer
local noticeAnchor
local noticeToken = 0
local hookedAnchors = setmetatable({}, { __mode = "k" })
local lastChatMessage, lastChatAt

local function safeString(value)
  if type(value) ~= "string" then return nil end
  if canaccessvalue and not canaccessvalue(value) then return nil end
  if issecretvalue and issecretvalue(value) then return nil end
  return value
end

local function safeNumber(value)
  if canaccessvalue and not canaccessvalue(value) then return nil end
  if issecretvalue and issecretvalue(value) then return nil end
  return tonumber(value)
end

local function notifyListeners()
  for i = 1, #listeners do
    local fn = listeners[i]
    if type(fn) == "function" then
      pcall(fn)
    end
  end
end

local function bindCallbacks(Spoken)
  if not Spoken or boundSpoken == Spoken then return end
  if type(Spoken.RegisterCallback) ~= "function" then return end
  boundSpoken = Spoken
  for _, event in ipairs(SPOKEN_CALLBACKS) do
    pcall(Spoken.RegisterCallback, Spoken, event, notifyListeners)
  end
end

local cachedSpoken, cachedSpokenCompatible

function M.GetSpoken()
  local Spoken = rawget(_G, "Spoken")
  local VoiceOver = rawget(_G, "VoiceOver")
  if type(Spoken) ~= "table" or type(Spoken.IsCompatible) ~= "function" then
    cachedSpoken, cachedSpokenCompatible = nil, false
    return nil, nil
  end
  if cachedSpoken ~= Spoken then
    local ok, compatible = pcall(Spoken.IsCompatible, Spoken, 1)
    cachedSpoken = Spoken
    cachedSpokenCompatible = ok and compatible and true or false
  end
  if not cachedSpokenCompatible then
    return nil, nil
  end
  if type(VoiceOver) ~= "table" then return nil, nil end
  if type(VoiceOver.DataModules) ~= "table" then return nil, nil end
  if type(VoiceOver.Player) ~= "table" then return nil, nil end
  if type(VoiceOver.Enums) ~= "table" or type(VoiceOver.Enums.SoundEvent) ~= "table" then
    return nil, nil
  end
  bindCallbacks(Spoken)
  return Spoken, VoiceOver
end

function M.RegisterListener(fn)
  if type(fn) ~= "function" then return end
  for i = 1, #listeners do
    if listeners[i] == fn then return end
  end
  listeners[#listeners + 1] = fn
  -- Attempt binding immediately if Spoken is already loaded.
  M.GetSpoken()
end

local function getAddOnInfoCompat(name)
  if type(C_AddOns) == "table" and type(C_AddOns.GetAddOnInfo) == "function" then
    local ok, n, title, notes, loadable, reason = pcall(C_AddOns.GetAddOnInfo, name)
    if ok then return n, title, notes, loadable, reason end
  elseif type(GetAddOnInfo) == "function" then
    local ok, n, title, notes, loadable, reason = pcall(GetAddOnInfo, name)
    if ok then return n, title, notes, loadable, reason end
  end
  return nil
end

local function isEnglishMeta(meta)
  return type(meta) == "table" and meta.Language == "enUS"
end

-- Returns: loaded, present, loading, disabledOnDisk
function M.HasEnglishPacks()
  local _, VoiceOver = M.GetSpoken()
  if not VoiceOver then return false, false, false, false end

  local DataModules = VoiceOver.DataModules
  local loaded, present = false, false

  if type(DataModules.GetModules) == "function" then
    local ok, iter, state, init = pcall(DataModules.GetModules, DataModules)
    if ok and type(iter) == "function" then
      for _, module in iter, state, init do
        if type(module) == "table" and isEnglishMeta(module.METADATA) then
          loaded = true
          break
        end
      end
    end
  end

  if type(DataModules.GetPresentModules) == "function" then
    local ok, iter, state, init = pcall(DataModules.GetPresentModules, DataModules)
    if ok and type(iter) == "function" then
      for _, meta in iter, state, init do
        if isEnglishMeta(meta) then
          present = true
          break
        end
      end
    end
  end

  local loading = type(VoiceOver.Addon) == "table" and VoiceOver.Addon.dataModulesPending == true
  local disabledOnDisk = false

  if not loaded and not present then
    for _, folder in ipairs(STANDARD_EN_PACKS) do
      local name, _, _, loadable, reason = getAddOnInfoCompat(folder)
      if name and not loadable and reason == "DISABLED" then
        disabledOnDisk = true
        break
      end
    end
  end

  return loaded, present, loading, disabledOnDisk
end

local function isShownFrame(frame)
  return type(frame) == "table" and type(frame.IsShown) == "function" and frame:IsShown() or false
end

local function questMomentAndEvent(Enums, request)
  local passage = request and request.passage or "offer"
  local matched = not (request and request.matchesPassage == false)
  if passage == "progress" and matched and Enums.SoundEvent.QuestProgress then
    return Enums.SoundEvent.QuestProgress, "progress"
  elseif passage == "reward" and matched and Enums.SoundEvent.QuestComplete then
    return Enums.SoundEvent.QuestComplete, "complete"
  end
  return Enums.SoundEvent.QuestAccept, "accept"
end

local function fillPlayerTokens(VoiceOver, text)
  if type(text) ~= "string" or text == "" then return nil end
  local Utils = VoiceOver.Utils
  if type(Utils) == "table" and type(Utils.FillPlayerTokens) == "function" then
    local ok, filled = pcall(Utils.FillPlayerTokens, Utils, text)
    if ok and type(filled) == "string" and filled ~= "" then
      return filled
    end
  end
  return text
end

local function appendUnique(list, seen, value)
  if type(value) ~= "string" or value == "" or seen[value] then return end
  seen[value] = true
  list[#list + 1] = value
end

local function appendWithAliases(list, seen, VoiceOver, name)
  if type(name) ~= "string" or name == "" then return end
  appendUnique(list, seen, name)
  local aliases = type(VoiceOver.GossipAliases) == "table" and VoiceOver.GossipAliases[name] or nil
  if type(aliases) == "table" then
    for _, alias in ipairs(aliases) do
      appendUnique(list, seen, alias)
    end
  end
end

local function findInEnglishModules(VoiceOver, candidates)
  local DataModules = VoiceOver.DataModules
  if type(DataModules.GetModules) ~= "function" then return nil, nil, nil end

  -- Pass 1: plain enUS voice; Pass 2: any enUS pack (e.g. a custom team pack).
  for pass = 1, 2 do
    for _, wantedFileName in ipairs(candidates) do
      local gendered = wantedFileName
      if type(DataModules.AddPlayerGenderToFilename) == "function" then
        local ok, g = pcall(DataModules.AddPlayerGenderToFilename, DataModules, wantedFileName)
        if ok and type(g) == "string" and g ~= "" then
          gendered = g
        end
      end
      local okIter, iter, state, init = pcall(DataModules.GetModules, DataModules)
      if okIter and type(iter) == "function" then
        for _, module in iter, state, init do
          local meta = type(module) == "table" and module.METADATA or nil
          local data = type(module) == "table" and module.SoundLengthLookupByFileName or nil
          if type(data) == "table" and isEnglishMeta(meta) then
            local matchesPass = (pass == 1 and (meta.Voice or meta.Language) == "enUS")
              or (pass == 2 and (meta.Voice or meta.Language) ~= "enUS")
            if matchesPass then
              local fileName = wantedFileName
              local length = data[gendered]
              if length then
                fileName = gendered
              else
                length = data[wantedFileName]
              end
              if length then
                return module, fileName, length
              end
            end
          end
        end
      end
    end
  end
  return nil, nil, nil
end

local function lookupEnglishTranscript(module, VoiceOver, matchedFile, questID, moment, fallback)
  if type(module.TextByFileName) == "table" then
    local text = module.TextByFileName[matchedFile]
    if type(text) == "string" and text ~= "" then
      return fillPlayerTokens(VoiceOver, text) or text
    end
  end
  if questID and moment then
    local questTexts = rawget(_G, "SpokenQuestsText")
    local entry = type(questTexts) == "table" and questTexts[questID] or nil
    local text = type(entry) == "table" and entry[moment] or nil
    if type(text) == "string" and text ~= "" then
      return fillPlayerTokens(VoiceOver, text) or text
    end
  end
  if type(fallback) == "string" and fallback ~= "" then
    return fallback
  end
  return nil
end

local function reverseLookupGossipText(module, VoiceOver, guid, hash, baseHash)
  if type(guid) ~= "string" then return nil end
  local kind, idStr = guid:match("^([^-]+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-")
  local id = tonumber(idStr)
  if not id then return nil end

  local tableName
  if kind == "Creature" or kind == "Vehicle" then
    tableName = "GossipLookupByNPCID"
  elseif kind == "GameObject" then
    tableName = "GossipLookupByObjectID"
  end
  if not tableName then return nil end

  local byEntity = type(module[tableName]) == "table" and module[tableName][id] or nil
  if type(byEntity) ~= "table" then return nil end

  local baseMatch
  for text, fileHash in pairs(byEntity) do
    if type(text) == "string" and text ~= "" then
      if fileHash == hash then
        return fillPlayerTokens(VoiceOver, text) or text
      elseif baseHash and not baseMatch and fileHash == baseHash then
        baseMatch = text
      end
    end
  end
  if baseMatch then
    return fillPlayerTokens(VoiceOver, baseMatch) or baseMatch
  end
  return nil
end

local function buildSoundPath(module, fileName, event)
  local rel = fileName
  if type(module.GetSoundPath) == "function" then
    local ok, computed = pcall(module.GetSoundPath, module, fileName, event)
    if ok and type(computed) == "string" and computed ~= "" then
      rel = computed
    end
  end
  return string.format([[Interface\AddOns\%s\%s]], module.METADATA.AddonName, rel)
end

local function resolveQuest(VoiceOver, request, probeOnly)
  local questID = tonumber(request.questID)
  if not questID or questID <= 0 then return nil end

  local DataModules = VoiceOver.DataModules
  local Utils = VoiceOver.Utils
  local Enums = VoiceOver.Enums
  local event, moment = questMomentAndEvent(Enums, request)

  local guid = safeString(request.unitGUID)
  local speakerName = safeString(request.npcName)
  local isObj = request.isObjectOrItem

  if not guid and isShownFrame(rawget(_G, "QuestFrame")) and type(GetQuestID) == "function" then
    local okID, liveID = pcall(GetQuestID)
    if okID and safeNumber(liveID) == questID and type(Utils) == "table" then
      if type(Utils.GetNPCGUID) == "function" then
        local ok, g = pcall(Utils.GetNPCGUID, Utils)
        if ok then guid = safeString(g) end
      end
      if not speakerName and type(Utils.GetNPCName) == "function" then
        local ok, n = pcall(Utils.GetNPCName, Utils)
        if ok then speakerName = safeString(n) end
      end
      if isObj == nil and type(Utils.IsNPCObjectOrItem) == "function" then
        local ok, o = pcall(Utils.IsNPCObjectOrItem, Utils)
        if ok then isObj = o and true or false end
      end
    end
  end

  if not guid and type(DataModules.GetQuestLogQuestGiverTypeAndID) == "function" then
    local okG, kind, id = pcall(DataModules.GetQuestLogQuestGiverTypeAndID, DataModules, questID)
    if okG and kind and id then
      if type(Enums.GUID) == "table" and type(Enums.GUID.CanHaveID) == "function"
          and type(Utils) == "table" and type(Utils.MakeGUID) == "function" then
        local okCan, canHave = pcall(Enums.GUID.CanHaveID, Enums.GUID, kind)
        if okCan and canHave then
          local okMake, made = pcall(Utils.MakeGUID, Utils, kind, id)
          if okMake then guid = made end
        end
      end
      if isObj == nil and type(Enums.GUID) == "table" and type(Enums.GUID.IsCreature) == "function" then
        local okC, isCreature = pcall(Enums.GUID.IsCreature, Enums.GUID, kind)
        if okC then isObj = not isCreature end
      end
      if not probeOnly and not speakerName then
        local enNpcNames = rawget(_G, "WordHunterWoW_ENNames_NPC")
        if type(enNpcNames) == "table" and not isObj and enNpcNames[id] then
          speakerName = enNpcNames[id]
        elseif type(DataModules.GetObjectName) == "function" then
          local okN, objName = pcall(DataModules.GetObjectName, DataModules, kind, id)
          if okN and type(objName) == "string" and objName ~= "" then
            speakerName = objName
          end
        end
      end
    end
  end

  local line = string.format("%d-%s", questID, moment)
  local soundData = {
    event = event,
    questID = questID,
    fileName = line,
    lineFile = line,
    unitGUID = guid,
    unitIsObjectOrItem = isObj and true or false,
    name = speakerName or request.title or "",
    title = request.title or "",
    origin = "WordHunterWoW-ENPanel",
  }

  local own
  if type(DataModules.GetFileForBody) == "function" then
    local ok, v = pcall(DataModules.GetFileForBody, DataModules, soundData, line)
    if ok and type(v) == "string" and v ~= "" then own = v end
  end
  if not own and type(DataModules.GetQuestFileForGiver) == "function" then
    local ok, v = pcall(DataModules.GetQuestFileForGiver, DataModules, soundData)
    if ok and type(v) == "string" and v ~= "" then own = v end
  end

  local candidates, seen = {}, {}
  appendUnique(candidates, seen, own)
  appendUnique(candidates, seen, line)

  local module, matchedFile, length = findInEnglishModules(VoiceOver, candidates)
  if not module or not matchedFile or not length then
    return nil
  end
  if probeOnly then return true end

  local packText = lookupEnglishTranscript(module, VoiceOver, matchedFile, questID, moment, request.transcript)
  soundData.fileName = matchedFile
  soundData.filePath = buildSoundPath(module, matchedFile, event)
  soundData.length = length
  soundData.pieces = type(module.SoundPiecesByFileName) == "table" and module.SoundPiecesByFileName[matchedFile] or nil
  soundData.module = module
  soundData.language = "enUS"
  soundData.timings = type(module.WordTimesByFileName) == "table" and module.WordTimesByFileName[matchedFile] or nil
  soundData.packText = packText
  -- Setting text prevents Player:Prepare from pulling the client's localized quest log text.
  soundData.text = packText or request.transcript or ""
  return soundData
end

local function liveGossipText()
  if type(C_GossipInfo) == "table" and type(C_GossipInfo.GetText) == "function" then
    local ok, v = pcall(C_GossipInfo.GetText)
    v = ok and safeString(v) or nil
    if v and v ~= "" then return v end
  end
  if type(GetGossipText) == "function" then
    local ok, v = pcall(GetGossipText)
    v = ok and safeString(v) or nil
    if v and v ~= "" then return v end
  end
  if type(GetGreetingText) == "function" then
    local ok, v = pcall(GetGreetingText)
    v = ok and safeString(v) or nil
    if v and v ~= "" then return v end
  end
  return ""
end

local function currentGossipHash(VoiceOver, request)
  local DataModules = VoiceOver.DataModules
  local Utils = VoiceOver.Utils
  local Enums = VoiceOver.Enums
  if type(DataModules.GetNPCGossipTextHash) ~= "function" then return nil, nil, nil, nil end

  local guid = safeString(request.unitGUID)
  if not guid and type(Utils) == "table" and type(Utils.GetNPCGUID) == "function" then
    local ok, g = pcall(Utils.GetNPCGUID, Utils)
    if ok then guid = safeString(g) end
  end
  local npcName = safeString(request.npcName)
  if not npcName and type(Utils) == "table" and type(Utils.GetNPCName) == "function" then
    local ok, n = pcall(Utils.GetNPCName, Utils)
    if ok then npcName = safeString(n) end
  end
  local clientText = safeString(request.gossipText)
  if not clientText or clientText == "" then
    clientText = liveGossipText()
  end
  if not guid or clientText == "" then
    return nil, guid, npcName, nil
  end

  local isObj = request.isObjectOrItem
  if isObj == nil and type(Utils) == "table" and type(Utils.IsNPCObjectOrItem) == "function" then
    local ok, o = pcall(Utils.IsNPCObjectOrItem, Utils)
    if ok then isObj = o and true or false end
  end

  local probe = {
    event = Enums.SoundEvent.Gossip,
    unitGUID = guid,
    name = npcName,
    text = clientText,
    unitIsObjectOrItem = isObj and true or false,
  }
  local okH, hash = pcall(DataModules.GetNPCGossipTextHash, DataModules, probe)
  if not okH or type(hash) ~= "string" or hash == "" then
    return nil, guid, npcName, isObj
  end
  return hash, guid, npcName, isObj
end

local function resolveGossip(VoiceOver, request, probeOnly)
  local DataModules = VoiceOver.DataModules
  local Enums = VoiceOver.Enums
  local hash, guid, npcName, isObj = currentGossipHash(VoiceOver, request)
  if not hash then return nil end

  local baseHash = hash:match("^(" .. string.rep("%x", 32) .. ")%-")
  local soundData = {
    event = Enums.SoundEvent.Gossip,
    fileName = hash,
    lineFile = hash,
    unitGUID = guid,
    unitIsObjectOrItem = isObj and true or false,
    name = npcName or request.title or "",
    title = request.title or npcName or "",
    origin = "WordHunterWoW-ENPanel",
  }

  local own
  if type(DataModules.GetFileForBody) == "function" then
    local ok, v = pcall(DataModules.GetFileForBody, DataModules, soundData, hash)
    if ok and type(v) == "string" and v ~= "" then own = v end
  end

  local candidates, seen = {}, {}
  appendWithAliases(candidates, seen, VoiceOver, own)
  appendWithAliases(candidates, seen, VoiceOver, hash)
  appendWithAliases(candidates, seen, VoiceOver, baseHash)

  local module, matchedFile, length = findInEnglishModules(VoiceOver, candidates)
  if not module or not matchedFile or not length then
    return nil
  end
  if probeOnly then return true end

  local packText = lookupEnglishTranscript(module, VoiceOver, matchedFile, nil, nil, nil)
  if not packText then
    packText = reverseLookupGossipText(module, VoiceOver, guid, hash, baseHash)
  end
  if not packText and type(request.transcript) == "string" and request.transcript ~= "" then
    packText = request.transcript
  end

  soundData.fileName = matchedFile
  soundData.filePath = buildSoundPath(module, matchedFile, Enums.SoundEvent.Gossip)
  soundData.length = length
  soundData.pieces = type(module.SoundPiecesByFileName) == "table" and module.SoundPiecesByFileName[matchedFile] or nil
  soundData.module = module
  soundData.language = "enUS"
  soundData.timings = type(module.WordTimesByFileName) == "table" and module.WordTimesByFileName[matchedFile] or nil
  soundData.packText = packText
  soundData.text = packText or request.transcript or ""
  soundData.whwGossipHash = hash
  return soundData
end

function M.Resolve(request, probeOnly)
  if type(request) ~= "table" then return nil end
  local _, VoiceOver = M.GetSpoken()
  if not VoiceOver then return nil end
  if request.passage == "book" then return nil end
  if request.passage == "gossip" then
    return resolveGossip(VoiceOver, request, probeOnly)
  end
  return resolveQuest(VoiceOver, request, probeOnly)
end

local function isEnglishClip(clip)
  return type(clip) == "table" and (clip.whwEnglishAudio == true or clip.language == "enUS")
end

local function findPlaying(VoiceOver, request)
  if type(request) ~= "table" then return nil end
  local Player = VoiceOver.Player
  local Enums = VoiceOver.Enums
  if type(Player.Queued) ~= "function" then return nil end
  local ok, queue = pcall(Player.Queued, Player)
  if not ok or type(queue) ~= "table" then return nil end

  if request.passage == "gossip" then
    local hasEnGossip = false
    for _, clip in ipairs(queue) do
      if isEnglishClip(clip)
          and type(Enums.SoundEvent.IsGossipEvent) == "function"
          and Enums.SoundEvent:IsGossipEvent(clip.event) then
        hasEnGossip = true
        break
      end
    end
    if not hasEnGossip then return nil end
    local hash, guid = currentGossipHash(VoiceOver, request)
    for _, clip in ipairs(queue) do
      if isEnglishClip(clip)
          and type(Enums.SoundEvent.IsGossipEvent) == "function"
          and Enums.SoundEvent:IsGossipEvent(clip.event) then
        if (hash and clip.whwGossipHash == hash) or (guid and clip.unitGUID == guid)
            or (not hash and not guid) then
          return clip
        end
      end
    end
    return nil
  end

  local questID = tonumber(request.questID)
  if not questID or questID <= 0 then return nil end
  local expectedEvent = questMomentAndEvent(Enums, request)
  for _, clip in ipairs(queue) do
    if isEnglishClip(clip) and tonumber(clip.questID) == questID and clip.event == expectedEvent then
      return clip
    end
  end
  return nil
end

function M.GetState(request)
  local Spoken, VoiceOver = M.GetSpoken()
  if not Spoken or not VoiceOver then
    return {
      status = "no_spoken",
      notice = "Install the Spoken add-on (with English voice packs) to play English quest audio.",
      tooltipTitle = "Play English audio (requires Spoken)",
      tooltipBody = "Install the Spoken add-on and Spoken English voice packs for this feature.",
    }
  end

  local isGossip = type(request) == "table" and request.passage == "gossip"
  local partKey = isGossip and "gossip" or "quests"
  if type(Spoken.IsPartOn) == "function" then
    local ok, on = pcall(Spoken.IsPartOn, Spoken, partKey)
    if ok and not on then
      local partLabel = isGossip and "Gossip" or "Quests"
      return {
        status = "part_off",
        notice = "Enable " .. partLabel .. " in Spoken settings to play English audio.",
        tooltipTitle = "Spoken " .. partLabel .. " is turned off",
        tooltipBody = "Enable " .. partLabel .. " in Spoken settings to play English audio.",
      }
    end
  end

  local playingClip = findPlaying(VoiceOver, request)
  if playingClip then
    return {
      status = "playing",
      playingClip = playingClip,
      tooltipTitle = "Stop English audio",
      tooltipBody = "Stops the English Spoken voiceover currently playing.",
    }
  end

  local loaded, _, loading, disabledOnDisk = M.HasEnglishPacks()
  if loading and not loaded then
    return {
      status = "loading",
      notice = "Spoken voice packs are still loading...",
      tooltipTitle = "Spoken voice packs loading",
      tooltipBody = "Please wait a moment for Spoken to finish loading its voice packs.",
    }
  end
  if not loaded and disabledOnDisk then
    return {
      status = "en_pack_disabled",
      notice = "Spoken English audio packs are installed but disabled in your AddOns list.",
      tooltipTitle = "English voice packs disabled",
      tooltipBody = "Enable Spoken Audio: Quests packs in your AddOns list to play English audio.",
    }
  end
  if not loaded then
    return {
      status = "no_en_pack",
      notice = "Install Spoken's English audio packs (Spoken Audio: Quests) to play English quest audio.",
      tooltipTitle = "English voice packs missing",
      tooltipBody = "Install Spoken's English audio packs (Spoken Audio: Quests) for this feature.",
    }
  end

  if M.Resolve(request, true) then
    return {
      status = "ready",
      tooltipTitle = "Play English audio (Spoken)",
      tooltipBody = "Reads the English text aloud using Spoken's English voice pack.",
    }
  end

  return {
    status = "no_recording",
    notice = "No English Spoken recording is available for this quest.",
    tooltipTitle = "No English recording",
    tooltipBody = "Spoken's installed English voice packs have no recording for this text.",
  }
end

local function ensureNoticeFrame()
  if noticeFrame then return noticeFrame end
  noticeFrame = CreateFrame("Frame", "WordHunterWoWENAudioNotice", UIParent, "BackdropTemplate")
  noticeFrame:SetFrameStrata("TOOLTIP")
  noticeFrame:SetClampedToScreen(true)
  noticeFrame:SetWidth(290)
  noticeFrame:SetBackdrop({
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    edgeSize = 12,
    tile = true,
    tileSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
  })
  noticeFrame:SetBackdropColor(0.06, 0.08, 0.12, 0.96)
  noticeFrame:SetBackdropBorderColor(0.75, 0.62, 0.30, 0.95)
  noticeFrame:EnableMouse(false)

  local fontObj = _G.GameFontHighlightSmall and "GameFontHighlightSmall" or "GameFontHighlight"
  noticeText = noticeFrame:CreateFontString(nil, "OVERLAY", fontObj)
  noticeText:SetPoint("TOPLEFT", 10, -8)
  noticeText:SetPoint("TOPRIGHT", -10, -8)
  noticeText:SetJustifyH("LEFT")
  noticeText:SetWordWrap(true)
  noticeText:SetTextColor(1, 0.92, 0.72)
  noticeFrame:Hide()
  return noticeFrame
end

local function hideNotice()
  if noticeTimer then
    if type(noticeTimer.Cancel) == "function" then
      pcall(noticeTimer.Cancel, noticeTimer)
    end
    noticeTimer = nil
  end
  noticeAnchor = nil
  if noticeFrame then noticeFrame:Hide() end
end

function M.ShowNotice(anchor, message)
  if type(message) ~= "string" or message == "" then return end

  local now = type(GetTime) == "function" and GetTime() or 0
  if DEFAULT_CHAT_FRAME and type(DEFAULT_CHAT_FRAME.AddMessage) == "function" then
    if message ~= lastChatMessage or (now - (lastChatAt or 0)) >= 1.5 then
      lastChatMessage, lastChatAt = message, now
      DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffWordHunterWoW:|r " .. message)
    end
  end

  local f = ensureNoticeFrame()
  noticeText:SetText(message)
  local height = math.max(30, math.ceil((noticeText:GetStringHeight() or 14)) + 16)
  f:SetHeight(height)
  f:ClearAllPoints()
  if type(anchor) == "table" and isShownFrame(anchor) then
    f:SetPoint("BOTTOMRIGHT", anchor, "TOPRIGHT", 0, 6)
    noticeAnchor = anchor
    if not hookedAnchors[anchor] and type(anchor.HookScript) == "function" then
      hookedAnchors[anchor] = true
      anchor:HookScript("OnHide", function(self)
        if noticeAnchor == self then hideNotice() end
      end)
    end
  else
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
    noticeAnchor = nil
  end
  f:Show()
  if f.Raise then f:Raise() end

  noticeToken = noticeToken + 1
  local token = noticeToken
  if noticeTimer and type(noticeTimer.Cancel) == "function" then
    pcall(noticeTimer.Cancel, noticeTimer)
    noticeTimer = nil
  end
  if type(C_Timer) == "table" then
    if type(C_Timer.NewTimer) == "function" then
      noticeTimer = C_Timer.NewTimer(4.5, function()
        if noticeToken == token then hideNotice() end
      end)
    elseif type(C_Timer.After) == "function" then
      C_Timer.After(4.5, function()
        if noticeToken == token then hideNotice() end
      end)
    end
  end
end

function M.Toggle(request, anchorButton)
  local state = M.GetState(request)
  local Spoken, VoiceOver = M.GetSpoken()

  if state.status == "playing" and state.playingClip and VoiceOver then
    if type(VoiceOver.Player.Remove) == "function" then
      pcall(VoiceOver.Player.Remove, VoiceOver.Player, state.playingClip)
    elseif Spoken and type(Spoken.Remove) == "function" then
      pcall(Spoken.Remove, Spoken, state.playingClip)
    end
    notifyListeners()
    return false, state
  end

  if state.status ~= "ready" or not VoiceOver then
    if state.notice then M.ShowNotice(anchorButton, state.notice) end
    return false, state
  end

  local soundData = M.Resolve(request)
  if not soundData then
    M.ShowNotice(anchorButton, "No English Spoken recording is available for this quest.")
    return false, state
  end

  if type(VoiceOver.Player.Prepare) ~= "function" then
    M.ShowNotice(anchorButton, "Could not play English Spoken audio (incompatible Spoken_Quests version).")
    return false, state
  end

  local okPrep, prepErr = pcall(VoiceOver.Player.Prepare, VoiceOver.Player, soundData)
  if not okPrep then
    M.ShowNotice(anchorButton, "Could not prepare English Spoken audio: " .. tostring(prepErr))
    return false, state
  end

  -- Distinct queue key so English never collides with the localized clip for the same quest.
  soundData.key = tostring(soundData.fileName or "") .. ":enUS"
  soundData.whwEnglishAudio = true

  local okPlay, played
  if type(VoiceOver.Player.PlayPreparedNow) == "function" then
    okPlay, played = pcall(VoiceOver.Player.PlayPreparedNow, VoiceOver.Player, soundData)
  else
    if Spoken and type(Spoken.GetCurrent) == "function" then
      local okCur, cur = pcall(Spoken.GetCurrent, Spoken)
      if okCur and cur then
        if type(VoiceOver.Player.Remove) == "function" then
          pcall(VoiceOver.Player.Remove, VoiceOver.Player, cur)
        elseif type(Spoken.StopAll) == "function" then
          pcall(Spoken.StopAll, Spoken)
        end
      end
    end
    local source
    if type(VoiceOver.Player.SourceOf) == "function" then
      local okSrc, s = pcall(VoiceOver.Player.SourceOf, VoiceOver.Player, soundData)
      if okSrc then source = s end
    end
    source = source or VoiceOver.Player.source
    if type(source) == "table" and type(source.PlayNow) == "function" then
      okPlay, played = pcall(source.PlayNow, source, soundData)
    end
  end

  if not okPlay or not played then
    M.ShowNotice(anchorButton, "Could not play English Spoken audio (check Spoken and game sound settings).")
    notifyListeners()
    return false, state
  end

  notifyListeners()
  return true, state
end

addonWatchFrame = CreateFrame("Frame")
addonWatchFrame:RegisterEvent("ADDON_LOADED")
addonWatchFrame:SetScript("OnEvent", function(_, _, loaded)
  if loaded == "Spoken" or loaded == "Spoken_Quests" then
    M.GetSpoken()
    notifyListeners()
  end
end)
