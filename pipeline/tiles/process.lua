-- Turns OpenStreetMap into Wayfinder's map tiles. App/Resources/Style/style.json draws these layers.
-- KIND_RULES comes from the app's kinds.json (pipeline/build.py writes it), so that a place on the map
-- is the same kind of place as in search. DOTS has the stations and tram stops that the layer "station" already has,
-- and BOATS the ways of the ferries whose lines the layer "railway" has.
-- MAIN has the main sights and stations and MAIN_NAMES the main neighborhoods and squares, if the build knows them. The files of mains.py have those.
dofile(os.getenv("WAYFINDER_KINDS"))

node_keys = { "amenity", "shop", "tourism", "historic", "leisure", "natural", "place", "railway", "highway",
              "craft", "office", "healthcare", "aeroway", "information", "man_made", "addr:housenumber", "mountain_pass", "sport", "rental" }

local LAND = {
  ["landuse=forest"] = "wood", ["natural=wood"] = "wood", ["natural=scrub"] = "scrub", ["natural=heath"] = "scrub",
  ["landuse=grass"] = "grass", ["landuse=meadow"] = "grass", ["natural=grassland"] = "grass", ["landuse=village_green"] = "grass",
  ["landuse=recreation_ground"] = "grass", ["landuse=vineyard"] = "vineyard", ["landuse=orchard"] = "orchard",
  ["landuse=farmland"] = "farmland", ["natural=bare_rock"] = "rock", ["natural=scree"] = "rock", ["natural=cliff"] = "rock",
  ["natural=sand"] = "sand", ["natural=beach"] = "sand", ["natural=wetland"] = "wetland", ["landuse=allotments"] = "grass",
  ["landuse=residential"] = "town", ["landuse=retail"] = "town", ["landuse=commercial"] = "town",
  ["landuse=industrial"] = "industrial", ["landuse=railway"] = "industrial", ["landuse=quarry"] = "industrial",
}
local AREA = {
  ["leisure=park"] = "park", ["leisure=garden"] = "park", ["leisure=pitch"] = "pitch", ["leisure=golf_course"] = "park",
  ["leisure=playground"] = "park", ["leisure=stadium"] = "pitch", ["leisure=swimming_pool"] = "pool", ["landuse=cemetery"] = "cemetery",
  ["amenity=grave_yard"] = "cemetery", ["amenity=school"] = "campus", ["amenity=university"] = "campus", ["amenity=hospital"] = "campus",
  ["amenity=college"] = "campus", ["highway=pedestrian"] = "square", ["place=square"] = "square", ["amenity=parking"] = "parking",
  ["aeroway=apron"] = "square", ["leisure=nature_reserve"] = "reserve",
}
local ROAD = {
  motorway = { "motorway", 6 }, trunk = { "trunk", 6 }, primary = { "primary", 7 }, secondary = { "secondary", 9 },
  tertiary = { "tertiary", 11 }, unclassified = { "minor", 12 }, residential = { "minor", 12 }, living_street = { "minor", 12 },
  road = { "minor", 12 }, busway = { "service", 13 }, service = { "service", 13 }, pedestrian = { "pedestrian", 12 },
  track = { "track", 12 }, cycleway = { "cycleway", 12 }, path = { "path", 13 }, footway = { "path", 13 }, bridleway = { "path", 13 },
  steps = { "steps", 14 },
}
local PLACE_ZOOM = { city = 6, town = 8, village = 10, suburb = 11, quarter = 13, neighbourhood = 13, hamlet = 12, locality = 14, square = 14, isolated_dwelling = 14 }
local PLACE_RANK = { city = 1, town = 2, village = 3, suburb = 4, hamlet = 5, quarter = 5, neighbourhood = 6, square = 7, locality = 8, isolated_dwelling = 9 }

local function first(table)
  for _, key in ipairs({ "natural", "landuse", "leisure", "amenity", "highway", "place", "aeroway" }) do
    local v = Find(key)
    if v ~= "" then
      local c = table[key .. "=" .. v]
      if c then return c end
    end
  end
end

local function kind_in(keys, rules, any)
  local best
  for _, key in ipairs(keys) do
    local v = Find(key)
    if v ~= "" and v ~= "no" then
      for one in string.gmatch(any and "*" or v, "[^;]+") do
        local k = rules[key .. "=" .. one]
        if k and (not best or k.order < best.order) then best = k end
      end
    end
  end
  return best
end

-- The same as notable_kind in places.py: what only counts with a name and an article
local function notable()
  if Find("name") == "" or (Find("wikidata") == "" and Find("wikipedia") == "") then return nil end
  if (Find("office") ~= "" or Find("shop") ~= "") and Find("historic") == "" and Find("tourism") == "" then return nil end
  return kind_in(NOTABLE_KEYS, NOTABLE_RULES) or kind_in(NOTABLE_KEYS, NOTABLE_RULES, true)
end

local function kind()
  return kind_in(KIND_KEYS, KIND_RULES) or notable()
end

local function poi(prefix)
  local k = kind()
  if not k then return end
  local name = Find("name")
  if name == "" and not k.nameless then return end
  if Find("access") == "private" or Find("access") == "no" then return end
  -- Bologna's porticoes are protected too, in many small pieces
  if k.id == "reserve" and prefix ~= "n" and Area() < 50000 then return end
  if MAIN and MAIN[prefix .. Id()] then return end
  local rank = k.rank
  if Find("wikidata") ~= "" then rank = rank - 1 end
  LayerAsCentroid("poi")
  Attribute("kind", k.id)
  Attribute("group", k.group)
  if name ~= "" then Attribute("name", name) end
  AttributeNumeric("rank", rank)
  Attribute("osm", prefix .. Id())
  if DOTS[prefix .. Id()] then Attribute("dot", "1") end
  -- When someone zooms out, only the main ones of the stations are on the map
  if MAIN and rank <= 1 then AttributeNumeric("from", 13) end
  if rank <= 1 then MinZoom(10) elseif rank <= 3 then MinZoom(13) else MinZoom(14) end
end

function node_function()
  local place = Find("place")
  local name = Find("name")
  -- A hill or a square that is a main sight has its name at the sign
  local isSight = MAIN and MAIN["n" .. Id()] and (place == "locality" or place == "square")
  if place ~= "" and PLACE_ZOOM[place] and name ~= "" and not isSight and not (MAIN_NAMES and MAIN_NAMES["n" .. Id()]) then
    Layer("place", false)
    Attribute("class", place)
    Attribute("name", name)
    AttributeNumeric("rank", PLACE_RANK[place])
    AttributeNumeric("people", tonumber(Find("population")) or 0)
    MinZoom(PLACE_ZOOM[place])
  end
  if Find("natural") == "peak" and name ~= "" then
    Layer("peak", false)
    Attribute("name", name)
    local ele = tonumber(Find("ele"))
    if ele then AttributeNumeric("ele", math.floor(ele + 0.5)) end
    MinZoom((ele or 0) > 900 and 11 or 13)
    return
  end
  if name ~= "" and (Find("natural") == "saddle" or Find("mountain_pass") == "yes") then
    Layer("hike", false)
    Attribute("class", "pass")
    Attribute("name", name)
    local ele = tonumber(Find("ele"))
    if ele then AttributeNumeric("ele", math.floor(ele + 0.5)) end
    MinZoom(12)
  end
  if Find("railway") == "subway_entrance" and Find("access") ~= "no" and Find("access") ~= "private" then
    Layer("entrance", false)
    if Find("ref") ~= "" then Attribute("ref", Find("ref")) end
  end
  poi("n")
  if Find("addr:housenumber") ~= "" then
    Layer("number", false)
    Attribute("n", Find("addr:housenumber"))
  end
end

-- What the GeoJSON files and shapefiles say. Without this, tilemaker loses text
function attribute_function(attributes, layer) return attributes end

function relation_scan_function()
  if Find("type") ~= "route" then return end
  local r = Find("route")
  if r == "bus" or r == "tram" or r == "train" or r == "subway" or r == "light_rail" or r == "monorail" or r == "trolleybus" or r == "ferry" or r == "bicycle"
    or r == "hiking" or r == "foot" or r == "mtb" then Accept() end
end

-- Hiking routes, from those that cross countries to local ones, and the zoom from which each is on the map
local HIKE = { iwn = 1, nwn = 2, rwn = 3, lwn = 4 }
local HIKE_ZOOM = { 9, 9, 10, 12 }
-- How hard a path is, by the Swiss Alpine Club's scale
local SAC = { strolling = 1, hiking = 1, mountain_hiking = 2, demanding_mountain_hiking = 3, alpine_hiking = 4,
              demanding_alpine_hiking = 5, difficult_alpine_hiking = 6 }
local FAINT = { bad = true, very_bad = true, horrible = true, no = true }

local function yes(v) return v == "yes" or v == "designated" or v == "official" end

local function bike(highway)
  if Find("bicycle") == "no" or Find("bicycle") == "use_sidepath" then return nil end
  if highway == "cycleway" then return "path" end
  if (highway == "path" or highway == "footway" or highway == "track" or highway == "pedestrian") and yes(Find("bicycle")) then return "path" end
  if Find("cyclestreet") == "yes" or Find("bicycle_road") == "yes" then return "path" end
  for _, key in ipairs({ "cycleway", "cycleway:both", "cycleway:right", "cycleway:left" }) do
    local v = Find(key)
    if v == "track" then return "path" end
    if v == "lane" or v == "share_busway" or v == "opposite_lane" then return "lane" end
  end
end

function way_function()
  local highway, waterway, railway = Find("highway"), Find("waterway"), Find("railway")
  local closed = IsClosed()
  local shape = Find("type")
  local prefix = (shape == "multipolygon" or shape == "boundary") and "r" or "w"

  -- Bus, tram, train, boat, cycle, mountain bike and hiking routes that use this way
  local refs, mode, order, cycle, mtb, hike, hikes = { bus = {}, rail = {}, boat = {} }, nil, 9, nil, nil, nil, {}
  local hasBus = false
  local function add(mine, ref)
    if ref == "" or #mine >= 6 then return end
    for _, x in ipairs(mine) do if x == ref then return end end
    mine[#mine + 1] = ref
  end
  local MODES = { subway = 1, monorail = 1, light_rail = 2, tram = 2, train = 3, trolleybus = 4, bus = 5 }
  while true do
    local rel = NextRelation()
    if not rel then break end
    local r = FindInRelation("route")
    if r == "bicycle" then
      cycle = cycle or (FindInRelation("ref") ~= "" and FindInRelation("ref") or FindInRelation("name"))
    elseif r == "mtb" then
      mtb = mtb or (FindInRelation("ref") ~= "" and FindInRelation("ref") or FindInRelation("name"))
    elseif r == "hiking" or r == "foot" then
      local rank = HIKE[FindInRelation("network")] or 4
      hike = math.min(hike or 4, rank)
      local ref = FindInRelation("ref")
      hikes[#hikes + 1] = { rank = rank, name = ref ~= "" and #ref <= 12 and ref or FindInRelation("name") }
    elseif r == "ferry" then
      add(refs.boat, FindInRelation("ref"))
    elseif MODES[r] then
      local isBus = r == "bus" or r == "trolleybus"
      local mine = isBus and refs.bus or refs.rail
      if isBus then hasBus = true elseif MODES[r] < order then order = MODES[r]; mode = r end
      add(mine, FindInRelation("ref"))
    end
  end
  if mode and (highway ~= "" or railway ~= "") then
    Layer("transit", false)
    -- The layer "railway" has all but the buses' lines. Apps from before it draw them from here, and newer ones leave out "rail"
    Attribute("mode", "rail")
    if #refs.rail > 0 then table.sort(refs.rail); Attribute("refs", table.concat(refs.rail, " ")) end
    MinZoom(mode == "train" and 9 or 11)
  end
  -- A bus can share its lane with a tram
  if hasBus and (highway ~= "" or railway ~= "") then
    Layer("transit", false)
    Attribute("mode", "bus")
    if #refs.bus > 0 then table.sort(refs.bus); Attribute("refs", table.concat(refs.bus, " ")) end
    MinZoom(12)
  end
  -- Every ferry, each way once. A relation can have piers too
  if Find("route") == "ferry" then
    add(refs.boat, Find("ref"))
    Layer("transit", false)
    Attribute("mode", "ferry")
    if BOATS[Id()] then Attribute("line", "1") end
    if #refs.boat > 0 then table.sort(refs.boat); Attribute("refs", table.concat(refs.boat, " ")) end
    MinZoom(9)
  end
  if cycle and highway ~= "" then
    Layer("cycle", false)
    Attribute("class", "route")
    if cycle ~= "" then Attribute("ref", cycle) end
    MinZoom(9)
  end
  if mtb and highway ~= "" then
    Layer("cycle", false)
    Attribute("class", "mtb")
    if mtb ~= "" then Attribute("ref", mtb) end
    MinZoom(11)
  end

  if hike and highway ~= "" then
    Layer("hike", false)
    Attribute("class", "route")
    AttributeNumeric("rank", hike)
    -- The names of up to two routes, the longest routes first
    table.sort(hikes, function(a, b) return a.rank < b.rank or (a.rank == b.rank and a.name < b.name) end)
    local names = {}
    for _, h in ipairs(hikes) do
      if h.name ~= "" and #names < 2 and h.name ~= names[1] then names[#names + 1] = h.name end
    end
    if #names > 0 then Attribute("name", table.concat(names, " · ")) end
    MinZoom(HIKE_ZOOM[hike])
  end
  local hard = highway == "via_ferrata" and 6 or SAC[Find("sac_scale")]
  if hard and highway ~= "" and Find("access") ~= "no" and Find("access") ~= "private" then
    Layer("hike", false)
    Attribute("class", "path")
    AttributeNumeric("hard", hard)
    if FAINT[Find("trail_visibility")] then Attribute("faint", "1") end
    MinZoom(12)
  end

  -- Roads and paths
  local road = ROAD[string.gsub(highway, "_link$", "")]
  if road and not (closed and Find("area") == "yes") and Find("access") ~= "no" then
    local class, zoom = road[1], road[2]
    local link = string.sub(highway, -5) == "_link"
    if class == "service" and Find("service") ~= "" and Find("service") ~= "alley" then zoom = 14 end
    if class == "path" and (Find("footway") == "sidewalk" or Find("footway") == "crossing") then zoom = 14 end
    Layer("road", false)
    Attribute("class", class)
    if link then Attribute("link", "1"); if zoom < 10 then zoom = 10 end end
    if Find("bridge") ~= "" and Find("bridge") ~= "no" then Attribute("level", "bridge") elseif Find("tunnel") ~= "" and Find("tunnel") ~= "no" then Attribute("level", "tunnel") end
    if Find("name") ~= "" then Attribute("name", Find("name"), 12) end
    if Find("ref") ~= "" and zoom < 12 then Attribute("ref", Find("ref")) end
    if Find("oneway") == "yes" and zoom <= 12 and class ~= "motorway" then Attribute("oneway", "1", 14) end
    MinZoom(zoom)
    ZOrder(20 - zoom)
    local b = bike(highway)
    if b then
      Layer("cycle", false)
      Attribute("class", b)
      MinZoom(12)
    end
    if Find("indoor") == "yes" then return end
  end
  if railway == "rail" or railway == "tram" or railway == "light_rail" or railway == "subway" or railway == "narrow_gauge" or railway == "monorail" or railway == "funicular" then
    Layer("road", false)
    Attribute("class", railway == "tram" and "tram" or "rail")
    if Find("tunnel") == "yes" then Attribute("level", "tunnel") end
    MinZoom(Find("service") ~= "" and 14 or (railway == "tram" and 13 or 9))
  end

  -- Water
  if (waterway == "river" or waterway == "canal" or waterway == "stream" or waterway == "ditch") and Find("tunnel") == "" then
    Layer("waterway", false)
    Attribute("class", waterway)
    if Find("name") ~= "" then Attribute("name", Find("name"), 11) end
    if Find("intermittent") == "yes" then Attribute("dry", "1") end
    MinZoom(waterway == "river" and 8 or (waterway == "canal" and 11 or 13))
  end
  if Find("natural") == "water" or waterway == "riverbank" or Find("landuse") == "basin" or Find("landuse") == "reservoir" then
    Layer("water", true)
    local a = Area()
    MinZoom(a > 2000000 and 6 or (a > 200000 and 9 or (a > 10000 and 12 or 13)))
    if Find("name") ~= "" and a > 20000 then
      LayerAsCentroid("place"); Attribute("class", "lake"); Attribute("name", Find("name")); AttributeNumeric("rank", 6); AttributeNumeric("people", 0); MinZoom(12)
    end
    -- The basin of a fountain, or a lake to swim in
    if kind_in(KIND_KEYS, KIND_RULES) then poi(prefix) end
    return
  end

  -- Boundaries
  if Find("boundary") == "administrative" then
    local level = tonumber(Find("admin_level")) or 11
    if level <= 6 and not closed then
      Layer("boundary", false)
      AttributeNumeric("level", level)
      MinZoom(level <= 4 and 6 or 8)
    end
  end

  -- Ground
  local building = Find("building")
  if building ~= "" and building ~= "no" then
    Layer("building", true)
    MinZoom(14)
    if Find("addr:housenumber") ~= "" then LayerAsCentroid("number"); Attribute("n", Find("addr:housenumber")) end
  else
    local area = first(AREA)
    local land = first(LAND)
    if area and not (highway == "pedestrian" and Find("area") ~= "yes") then
      if area == "pool" or area == "parking" then
        Layer("area", true); Attribute("class", area); MinZoom(14)
      else
        Layer("area", true); Attribute("class", area); MinZoom(Area() > 100000 and 11 or 13)
      end
    elseif land then
      Layer("land", true)
      Attribute("class", land)
      local a = Area()
      MinZoom(a > 3000000 and 7 or (a > 400000 and 9 or (a > 60000 and 11 or 13)))
    end
  end
  if closed or Find("type") == "multipolygon" then poi(prefix) end
end
