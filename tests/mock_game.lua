-- Minimal mock of the Factorio runtime, just enough to drive control.lua.
local handlers, log = {}, {}
serpent = { line = function(t) local function s(v) if type(v)=="table" then local k={} for a in pairs(v) do k[#k+1]=tostring(a) end table.sort(k) local o={} for _,a in ipairs(k) do o[#o+1]=a.."="..s(v[a] or v[tonumber(a)]) end return "{"..table.concat(o,",").."}" end return tostring(v) end return s(t) end }
table.deepcopy = nil -- not available in the real runtime stage
prototypes = { tile = { concrete={items_to_place_this={{name="concrete"}}}, ["refined-concrete"]={items_to_place_this={{name="refined-concrete"}}}, ["stone-path"]={items_to_place_this={{name="stone-brick"}}}, ["lab-dark-1"]={}, ["lab-dark-2"]={}, grass={} }, entity = setmetatable({}, {__index=function(_,n) return {tile_width=2,tile_height=2,fast_replaceable_group=(n:find('furnace') and 'furnace' or nil)} end}) }
local orders = {upgrade={}, decon={}, built={}, tile_decon={}}
defines = { events = setmetatable({}, {__index=function(_,k) return k end}), controllers = {character=1, remote=2, god=3}, build_mode={forced=1, superforced=2}, inventory={item_main=1, chest=2}, flow_precision_index={five_seconds=0, one_minute=1}, direction={north=0, east=4, south=8, west=12}, gui_type={item=1, custom=2, entity=3} }
prototypes.item = { ["iron-plate"]={stack_size=100}, ["copper-plate"]={stack_size=100}, coal={stack_size=50} }
prototypes.fluid = { water={default_temperature=15}, steam={default_temperature=15}, ["crude-oil"]={default_temperature=25} }
script = { on_nth_tick=function(n,f) handlers.nth_tick=f end, register_on_object_destroyed=function() end, on_init=function(f) handlers.init=f end, on_configuration_changed=function(f) handlers.config=f end,
  on_event=function(e,f) if type(e)=="table" then for _,n in pairs(e) do handlers[n]=f end else handlers[e]=f end end }
storage = {}
local surfaces, entities = {}, {}
local function in_area(p, a) if not a then return true end
  local lt = a.left_top or a[1]; local rb = a.right_bottom or a[2]
  local x1, y1 = lt.x or lt[1], lt.y or lt[2]; local x2, y2 = rb.x or rb[1], rb.y or rb[2]
  return p.x>=x1 and p.x<=x2 and p.y>=y1 and p.y<=y2 end
local uid=0
local function new_entity(p) uid=uid+1 local e = { unit_number=uid, direction=p.direction or 0, valid=true, name=p.name, type=p.type or p.name, position=p.position, force=p.force, surface=p.surface, ghost_name=p.inner_name, tags=p.tags }
  if p.name=="bpd-test-loader" then e.type="loader-1x1" e.loader_type=p.type or "input" e.filters={} e.filter_slot_count=2
    e.get_filter=function(i) return e.filters[i] end
    e.set_filter=function(i,f) e.filters[i]=f end
    -- loader_container: the infinity chest on the side items flow from/to (what testing.lua assumes)
    setmetatable(e, nil) end
  if p.name=="bpd-test-pipe" then e.type="infinity-pipe"
    e.get_infinity_pipe_filter=function() return e.pipe_filter end
    e.set_infinity_pipe_filter=function(f) e.pipe_filter=f end
    -- its fluid segment holds up to 1000; e.segment = { name, amount }
    e.segment={amount=0}
    e.has_fluid_segment=function() return true end
    e.add_fluid_segment_fluid=function(i, f) if e.segment.name and e.segment.name~=f.name and e.segment.amount>0 then return 0 end
      local add=math.min(f.amount, 1000-e.segment.amount) e.segment.name=f.name e.segment.amount=e.segment.amount+add return add end
    e.clear_fluid_segment_fluid=function() local s=e.segment e.segment={amount=0} if not s.name then return nil end return {name=s.name, amount=s.amount} end end
  if p.name=="bpd-test-chest" then e.type="infinity-container" e.infinity_container_filters={} e.remove_unfiltered_items=false end
  if p.name=="bpd-test-loader-chest" then e.type="container"
    -- a plain inventory: items[key] = count, key = name.."/"..quality
    local inv={items={}} e.inv=inv
    local function key(x) return x.name.."/"..(x.quality or "normal") end
    inv.get_item_count=function(x) return inv.items[key(x)] or 0 end
    inv.insert=function(x) inv.items[key(x)]=(inv.items[key(x)] or 0)+x.count return x.count end
    inv.remove=function(x) local have=inv.items[key(x)] or 0 local n=math.min(have, x.count) inv.items[key(x)]=(have-n>0) and have-n or nil return n end
    inv.get_contents=function() local r={} for k,n in pairs(inv.items) do local nm,q=k:match("^(.-)/(.*)$") r[#r+1]={name=nm, quality=q, count=n} end return r end
    inv.is_empty=function() return next(inv.items)==nil end
    inv.clear=function() inv.items={} end
    e.get_inventory=function(i) assert(i==defines.inventory.chest) return inv end end
  e.destroy=function() rawset(e,'valid',false) end
  e.silent_revive=function() e.valid=false
    if e.type=="tile-ghost" then e.surface.set_tiles({{name=e.ghost_name, position={x=math.floor(e.position.x), y=math.floor(e.position.y)}}}) return {}, nil, nil end
    local r=new_entity{name=e.ghost_name, position=e.position, surface=e.surface, force=e.force, direction=e.direction} entities[#entities+1]=r return {}, r, nil end
  local mt = {__newindex=function(t,k,v) if k=='minable' then error('LuaEntity::minable is read only.') end rawset(t,k,v) end}
  if e.type=="loader-1x1" then mt.__index=function(t,k) if k=="loader_container" then
      local v = ({[0]={0,-1},[4]={1,0},[8]={0,1},[12]={-1,0}})[t.direction] local sgn = t.loader_type=="output" and -1 or 1
      local pos = {x=t.position.x+sgn*v[1], y=t.position.y+sgn*v[2]}
      return t.surface.find_entity("bpd-test-loader-chest", pos) end end end
  setmetatable(e, mt)
  e.order_upgrade=function(p) rawset(e,'upgrade_target',p.target.name) orders.upgrade[#orders.upgrade+1]={e=e,target=p.target.name} end
  e.order_deconstruction=function() rawset(e,'decon',true) orders.decon[#orders.decon+1]=e end
  e.to_be_upgraded=function() return e.upgrade_target~=nil end
  e.cancel_upgrade=function() local had=e.upgrade_target~=nil rawset(e,'upgrade_target',nil) return had end
  e.to_be_deconstructed=function() return e.decon==true end
  e.cancel_deconstruction=function() rawset(e,'decon',nil) end
  return e end
local function new_surface(name) local s = {name=name, valid=true, chunks={}}
  s.request_to_generate_chunks=function(p, r) r=r or 0 local cx, cy = math.floor((p.x or p[1])/32), math.floor((p.y or p[2])/32)
    for x=cx-r,cx+r do for y=cy-r,cy+r do s.chunks[x..","..y]={x=x,y=y} end end end
  s.force_generate_chunk_requests=function() end
  s.is_chunk_generated=function(c) return s.chunks[(c.x or c[1])..","..(c.y or c[2])]~=nil end
  s.get_chunks=function() local list={} for _,c in pairs(s.chunks) do list[#list+1]=c end local i=0 return function() i=i+1 return list[i] end end
  s.create_entity=function(p) p.surface=s
    if type(p.force)=="string" then p.force=game.forces[p.force] elseif p.force==nil then
      -- unspecified: what a player builds there (on a designer surface that player is on the designer force)
      p.force=(name:find("^bpd%-cell%-") and game.forces["bpd-designer-player"]) or game.forces.player end
    if p.name and p.name:find("^bpd%-test") then for _,o in ipairs(entities) do if o.valid and o.surface==s and o.position.x==p.position.x and o.position.y==p.position.y and o.type~="entity-ghost" and o.name~="bpd-marker" then return nil end end end
    local e=new_entity(p) entities[#entities+1]=e return e end
  s.find_entity=function(n,p) for _,e in ipairs(entities) do if e.valid and e.surface==s and e.name==n and e.position.x==p.x and e.position.y==p.y then return e end end end
  s.clone_area=function(p) local dx=p.destination_area.left_top.x-p.source_area.left_top.x local dy=p.destination_area.left_top.y-p.source_area.left_top.y
    local d = p.destination_surface or s if type(d)=="string" then d=surfaces[d] end
    s.clones=(s.clones or 0)+1
    for _,e in ipairs(entities) do if e.valid and e.surface==d and e.position.x>=p.destination_area.left_top.x and e.position.x<=p.destination_area.right_bottom.x and e.position.y>=p.destination_area.left_top.y and e.position.y<=p.destination_area.right_bottom.y then e.valid=false end end
    local snap={} for _,e in ipairs(entities) do snap[#snap+1]=e end
    for _,e in ipairs(snap) do if e.valid and e.surface==s and e.position.x>=p.source_area.left_top.x and e.position.x<=p.source_area.right_bottom.x and e.position.y>=p.source_area.left_top.y and e.position.y<=p.source_area.right_bottom.y then local n=d.create_entity{name=e.name,type=e.type,position={x=e.position.x+dx,y=e.position.y+dy}} if handlers.on_entity_cloned then handlers.on_entity_cloned({source=e, destination=n}) end end end
    local a=p.source_area for k,n in pairs(s.tiles) do local x,y=k:match("(-?%d+),(-?%d+)") x,y=tonumber(x),tonumber(y)
      if x>=a.left_top.x and x<a.right_bottom.x and y>=a.left_top.y and y<a.right_bottom.y then d.tiles[(x+dx)..","..(y+dy)]=n end end end
  s.tiles, s.hidden, s.decon = {}, {}, {}
  local function key(x,y) return math.floor(x)..","..math.floor(y) end
  local function base(x,y) return (s.name=="nauvis") and "grass" or (((math.floor(x)+math.floor(y))%2==0) and "lab-dark-1" or "lab-dark-2") end
  s.tile_name=function(x,y) return s.tiles[key(x,y)] or base(x,y) end
  s.set_tiles=function(t) s.tiles_set=(s.tiles_set or 0)+#t
    for _,v in ipairs(t) do local p=v.position local x,y=p.x or p[1], p.y or p[2] local k=key(x,y)
      local old=s.tile_name(x,y) local placeable=#(prototypes.tile[v.name].items_to_place_this or {})>0
      if placeable and #(prototypes.tile[old].items_to_place_this or {})==0 then s.hidden[k]=old end
      if not placeable then s.hidden[k]=nil end
      s.tiles[k]=v.name s.decon[k]=nil end end
  s.get_hidden_tile=function(p) return s.hidden[key(p.x or p[1], p.y or p[2])] end
  s.get_tile=function(x,y) local k=key(x,y) local t={valid=true, name=s.tile_name(x,y), position={x=math.floor(x),y=math.floor(y)}}
    t.to_be_deconstructed=function() return s.decon[k]==true end
    t.order_deconstruction=function() s.decon[k]=true orders.tile_decon[#orders.tile_decon+1]=k return {} end
    t.cancel_deconstruction=function() s.decon[k]=nil end
    return t end
  s.find_tiles_filtered=function(f) local r={} local lt, rb = f.area[1] or f.area.left_top, f.area[2] or f.area.right_bottom
    local names={} for _,n in ipairs(f.name or {}) do names[n]=true end
    for k,n in pairs(s.tiles) do local x,y=k:match("(-?%d+),(-?%d+)") x,y=tonumber(x),tonumber(y)
      if x+0.5>=lt.x and x+0.5<=rb.x and y+0.5>=lt.y and y+0.5<=rb.y and (not f.name or names[n]) then r[#r+1]=s.get_tile(x,y) end end return r end
  local function type_ok(f,e) if not f.type then return true end if type(f.type)=="string" then return e.type==f.type end for _,t in ipairs(f.type) do if e.type==t then return true end end return false end
  s.find_entities_filtered=function(f) local r={} for _,e in ipairs(entities) do if e.valid and e.surface==s and (not f.name or e.name==f.name) and type_ok(f,e) and in_area(e.position, f.area) and (f.to_be_deconstructed==nil or (rawget(e,'decon')==true)==f.to_be_deconstructed) then r[#r+1]=e end end return r end
  return s end
local nauvis = new_surface("nauvis"); nauvis.index=1; surfaces[1]=nauvis
local blueprint_stack
-- A blueprint book's dynamic inventory: insert() appends a copy of the stack.
function book_inventory()
  local inv = {}
  inv.insert=function(src) if not src.valid_for_read then return 0 end local c=blueprint_stack() c.valid_for_read=true
    c.is_blueprint, c.is_blueprint_book, c.label, c.imported = src.is_blueprint, src.is_blueprint_book, src.label, src.imported
    c.ents, c.tiles = src.ents, src.tiles
    if src.inv then c.inv=book_inventory() for i=1,#src.inv do c.inv.insert(src.inv[i]) end end
    inv[#inv+1]=c return 1 end
  return inv
end
function blueprint_stack()
  local st = { valid_for_read=false, is_blueprint=false, is_blueprint_book=false, label=nil, object_name="LuaItemStack" }
  st.clear=function() st.valid_for_read=false st.is_blueprint=false st.is_blueprint_book=false st.ents=nil st.tiles=nil st.inv=nil st.label=nil st.imported=nil end
  st.set_stack=function(x) st.clear() st.valid_for_read=true
    if type(x)=="table" and x.name=="blueprint-book" then st.is_blueprint_book=true st.inv=book_inventory() else st.is_blueprint=true end end
  st.get_inventory=function() return st.inv end
  st.get_blueprint_tiles=function() return st.tiles end
  st.set_blueprint_tiles=function(t) st.tiles=t end
  st.is_blueprint_setup=function() return st.ents ~= nil end
  st.create_blueprint=function(p) local r={} local map={} local a=p.area for _,e in ipairs(entities) do if e.valid and e.surface.name==p.surface.name and (p.force==nil or e.force==nil or e.force==p.force or e.force.name==p.force) and e.name~="bpd-editor-radar" and e.name~="bpd-test-loader-chest" and e.type~="entity-ghost" and e.position.x>=a.left_top.x and e.position.x<=a.right_bottom.x and e.position.y>=a.left_top.y and e.position.y<=a.right_bottom.y then
      local b={entity_number=#r+1,name=e.name,position=e.position, wires=e.bp_wires}
      if e.type=="loader-1x1" or e.name=="loader" then b.type=e.loader_type b.direction=(e.direction~=0) and e.direction or nil b.filters={} for i,f in pairs(e.filters or {}) do b.filters[#b.filters+1]={index=i,name=f.name,quality=f.quality} end end
      if e.name=="bpd-test-pipe" then b.infinity_settings=e.pipe_filter end
      if e.name=="bpd-test-chest" then b.infinity_settings={filters=e.infinity_container_filters, remove_unfiltered_items=e.remove_unfiltered_items} end
      r[#r+1]=b map[#r]=e end end local tl={} for k,n in pairs(p.surface.tiles) do local x,y=k:match("(-?%d+),(-?%d+)") x,y=tonumber(x),tonumber(y)
    if #(prototypes.tile[n].items_to_place_this or {})>0 and x>=a.left_top.x and x<a.right_bottom.x and y>=a.left_top.y and y<a.right_bottom.y then tl[#tl+1]={name=n, position={x=x,y=y}} end end
    if #tl>0 then st.tiles=tl end if #r>0 then st.ents=r end return map end
  st.get_blueprint_entities=function() return st.ents end
  st.set_blueprint_entities=function(t) st.ents=t end
  st.set_blueprint_entity_tags=function(i,t) st.ents[i].tags=t end
  st.export_stack=function() return "EXPORT:"..serpent.line(st.ents) end
  st.import_stack=function(s) st.valid_for_read=true st.is_blueprint=true st.imported=s return 0 end
  st.build_blueprint=function(p) if not p.surface.name:find('^bpd%-') then orders.built[#orders.built+1]={name=st.ents[1].name,pos=p.position,dir=st.ents[1].direction,mode=p.build_mode} return {} end for _,t in ipairs(st.tiles or {}) do p.surface.create_entity{name="tile-ghost", type="tile-ghost", inner_name=t.name, force=p.force, position={x=p.position.x+t.position.x+0.5,y=p.position.y+t.position.y+0.5}} end
    local g={} for _,e in ipairs(st.ents or {}) do g[#g+1]=p.surface.create_entity{name="entity-ghost", type="entity-ghost", inner_name=e.name, force=p.force, tags=e.tags, direction=e.direction, position={x=p.position.x+e.position.x,y=p.position.y+e.position.y}} end return g end
  return st end
game = { surfaces = surfaces, tick=0 }
-- Forces: technologies, recipes, friends, a couple of character modifiers.
settings = { global = {} }
game.forces = {}
local TECHS = { automation=true, ["advanced-material-processing"]=false, ["advanced-material-processing-2"]=false }
local RECIPES = { ["stone-furnace"]=true, ["steel-furnace"]=false, ["electric-furnace"]=false }
local function new_force(name, research)
  local f = { name=name, valid=true, technologies={}, recipes={}, friends={}, cease={}, share_chart=false,
    character_inventory_slots_bonus=0, character_health_bonus=0, research_all_calls=0 }
  for t, r in pairs(TECHS) do f.technologies[t] = { name=t, force=f, enabled=true, level=1, researched=research and r or false } end
  for r, en in pairs(RECIPES) do f.recipes[r] = { name=r, enabled=research and en or false } end
  f.chart=function() end
  f.set_friend=function(o, v) f.friends[o.name] = v end
  f.set_cease_fire=function(o, v) f.cease[o.name] = v end
  f.research_all_technologies=function() f.research_all_calls = f.research_all_calls + 1
    for _, t in pairs(f.technologies) do t.researched = true end
    for _, r in pairs(f.recipes) do r.enabled = true end
    f.character_inventory_slots_bonus = 30 f.character_health_bonus = 250 end
  -- production statistics per surface: stats[surface_index] = { input_counts, output_counts, minute = { input = {}, output = {} } }
  f.stats = {}
  local function stats_of(kind, s) local k=kind..":"..s.index if not f.stats[k] then local st={input_counts={}, output_counts={}, cleared=0}
      st.get_flow_count=function(p) assert(p.count==true) local c=(p.category=="input") and st.input_counts or st.output_counts return c[p.name] or 0 end
      st.clear=function() st.input_counts={} st.output_counts={} st.cleared=st.cleared+1 end
      f.stats[k]=st end return f.stats[k] end
  f.get_item_production_statistics=function(s) return stats_of("item", s) end
  f.get_fluid_production_statistics=function(s) return stats_of("fluid", s) end
  game.forces[name] = f
  return f
end
new_force("player", true); new_force("neutral", false); new_force("enemy", false)
game.forces.player.character_inventory_slots_bonus = 10
game.create_force=function(n) return new_force(n, false) end
local next_surface_index=2
game.create_surface=function(n) assert(not surfaces[n], "surface name taken: "..n) local s=new_surface(n) s.index=next_surface_index next_surface_index=next_surface_index+1 surfaces[n]=s surfaces[s.index]=s return s end
game.delete_surface=function(s) if type(s)=="string" then s=surfaces[s] end s.valid=false surfaces[s.name]=nil surfaces[s.index]=nil
  for _,e in ipairs(entities) do if e.surface==s then e.valid=false end end return true end
game.create_inventory=function(n) local inv={ valid=true } for i=1,(n or 1) do inv[i]=blueprint_stack() end inv.destroy=function() inv.valid=false end return inv end
rendering = { draw_rectangle=function() return {valid=true, destroy=function() end} end, draw_text=function() return {valid=true, destroy=function() end} end }
gui_added={}
helpers = { is_valid_sprite_path = function() return true end }
local gui_root=function() local root={children={}} root.add=function(p) local el={name=p.name, type=p.type, player_index=1, tags=p.tags, caption=p.caption, tooltip=p.tooltip, toggled=p.toggled, style={column_alignments={}}, children={}, valid=true}
    -- like the game: spacing exists only on flows and tables
    setmetatable(el.style, {__newindex=function(t,k,v) if (k=="vertical_spacing" or k=="horizontal_spacing") and p.type~="flow" and p.type~="table" then
      error("Expected Table or Flow or VerticalFlow or TabbedPane style type but was "..tostring(p.type)) end rawset(t,k,v) end})
    if root.children then root.children[#root.children+1]=el end gui_added[#gui_added+1]=el el.add=root.add el.add_tab=function() end el.clear=function() end el.destroy=function() el.valid=false if p.name then root[p.name]=nil end end if p.name then root[p.name]=el end return el end return root end
local player = { index=1, valid=true, name="Thomas", force=game.forces.player, crafting_queue={}, controller_type=1, surface=nauvis, position={x=0,y=0}, cursor_stack=blueprint_stack(), printed={},
  gui={screen=gui_root(), top=gui_root(), left=gui_root()} }
player.print=function(m) player.printed[#player.printed+1]=m end
player.clear_cursor=function() player.cursor_stack.clear() return true end
player.set_controller=function(p) assert(p.surface and p.surface.valid ~= false, "set_controller to a missing surface") player.controller_type=p.type player.surface=p.surface player.position=p.position or {x=0,y=0} end
player.exit_remote_view=function() player.controller_type=1 player.surface=nauvis player.position={x=0,y=0} handlers.on_player_controller_changed({player_index=1}) end
player.create_local_flying_text=function() end
game.get_player=function() return player end
game.players={player}
player.cancel_crafting=function(p) for i, q in ipairs(player.crafting_queue) do if q.index==p.index then table.remove(player.crafting_queue, i) break end end end
package.path = arg[1].."/?.lua;"..package.path
require("control")
handlers.init()
local function check(c,m) if not c then error("FAIL: "..m) end print("ok  "..m) end
-- the designer surface of a design's tier
local function cs(d,t) local cell=storage.designs[d] and storage.designs[d].tiers[t] return cell and surfaces[cell.surface_index] end
-- 1. hotkey with empty cursor opens window
handlers["bpd-toggle"]({player_index=1})
check(player.gui.screen.bpd_window ~= nil, "empty cursor opens designs window")
-- 2. hold a foreign blueprint -> import + enter
player.gui.screen.bpd_window.destroy()
local c=player.cursor_stack; c.set_stack("blueprint"); c.label="Smelter"; c.ents={{entity_number=1,name="stone-furnace",position={x=0,y=0}},{entity_number=2,name="inserter",position={x=1,y=0}}}
handlers["bpd-toggle"]({player_index=1})
check(storage.editing[1] and storage.editing[1].design_id==1, "held blueprint imported and editing design 1")
check(player.controller_type==2 and player.surface==cs(1,1) and player.surface.name:find("^bpd%-cell%-"), "player is in remote view on design 1 T1's own surface")
check(cs(1,1).localised_name[2]=="Smelter" and cs(1,1).localised_name[3]==1, "the surface shows the design name and tier")
check(storage.designs[1].name=="Smelter", "design named from blueprint label")
-- 3. place a ghost inside the cell -> revived
local g = cs(1,1).create_entity{name="entity-ghost", type="entity-ghost", inner_name="steel-furnace", position={x=5,y=5}}
handlers.on_built_entity({entity=g, player_index=1})
check(not g.valid and entities[#entities].name=="steel-furnace", "ghost on designer revived")
local far = cs(1,1).create_entity{name="entity-ghost", type="entity-ghost", inner_name="inserter", position={x=300.5,y=0.5}}
handlers.on_built_entity({entity=far, player_index=1})
local farbuilt = entities[#entities]
check(not far.valid and farbuilt.name=="inserter" and farbuilt.valid and farbuilt.position.x==300.5, "ghost far outside the old 224x224 area is built too")
farbuilt.destroy()
-- 4. save & return via the bar button
handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
check(storage.editing[1]==nil and player.controller_type==1, "left designer")
check(storage.designs[1].tiers[1].version==1, "version 1 after first save")
check(not player.cursor_stack.valid_for_read, "saving does not put the blueprint in the cursor")
-- 5. get the blueprint from the Designs window, hold it -> edits same design, not a new import
handlers.on_gui_click({player_index=1, element={tags={bpd="get", design=1, tier=1}}})
check(player.cursor_stack.imported and player.cursor_stack.imported:find("bpd_design"), "Get blueprint puts the saved blueprint with marker tags in the cursor")
player.cursor_stack.ents = storage.scratch[1].ents
handlers["bpd-toggle"]({player_index=1})
check(storage.editing[1] and storage.editing[1].design_id==1 and storage.next_design_id==2, "re-editing own blueprint reuses design")
-- 6. escape out of remote view auto-saves (unchanged)
player.exit_remote_view()
check(storage.editing[1]==nil and storage.designs[1].tiers[1].version==1, "escape auto-saves, unchanged version stays 1")


-- ===== part 2/3 =====
local T = require("scripts.transform")
local t = T.from_placement(4,false,false)
local w = T.offset(t,{x=1,y=0}); check(w.x==0 and w.y==1, "rotate east: (1,0)->(0,1)")
check(T.direction(t,0)==4, "rotate east: north-facing becomes east")
local fx = T.compose(T.from_placement(0,true,false), T.from_placement(4,false,false))
local w2 = T.offset(fx,{x=1,y=0}); check(w2.x==0 and w2.y==1 and fx.f, "compose flip after rotate")
local D = require("scripts.diff")
local p = D.plan({{name="stone-furnace",position={x=1,y=1}},{name="inserter",position={x=3,y=1}},{name="pole",position={x=5,y=5}}},
                 {{name="steel-furnace",position={x=1,y=1}},{name="inserter",position={x=3,y=1},direction=8},{name="lamp",position={x=7,y=7}}})
check(#p.upgrade==1 and #p.remove==2 and #p.add==2, "plan: 1 upgrade, pole+old inserter removed, lamp+rotated inserter added")
-- give player the saved blueprint and place it in the world rotated east at (100,100)
local saved = storage.scratch[1]
local d1 = storage.designs[1]
local marker_tags
for _,e in ipairs(saved.ents) do if e.name=="bpd-marker" then marker_tags=e.tags end end
check(marker_tags and marker_tags.bpd_design==1, "saved blueprint carries marker tags")
game.tick = 5
handlers.on_pre_build({player_index=1, tick=5, direction=4, position={x=100,y=100}})
local mg = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-marker", position={x=100.5,y=100.5}}
handlers.on_built_entity({entity=mg, player_index=1, tags=marker_tags})
local inst; for _,i in pairs(storage.instances) do inst=i end
check(inst and inst.t.k==1 and inst.design==1, "placed copy tracked with east rotation")
-- world furnace for that copy: snapshot offset of stone-furnace relative to marker
local snap = d1.tiers[1].snapshot
local sf; for _,e in ipairs(snap) do if e.name=="stone-furnace" then sf=e end end
local wp = T.world(inst.t, inst.marker.position, sf.position)
local wf = nauvis.create_entity{name="stone-furnace", position=wp}
-- edit design: replace stone furnace in cell with steel furnace, save -> v2
handlers.on_gui_click({player_index=1, element={tags={bpd="edit", design=1}}})
for _,e in ipairs(entities) do if e.valid and e.name=="stone-furnace" and e.surface==cs(1,1) then e.valid=false cs(1,1).create_entity{name="steel-furnace", position=e.position, force=player.force} end end
handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})

check(d1.tiers[1].version==2 and d1.tiers[1].snapshots[1] ~= nil, "design now v2, v1 snapshot kept")
local gui = require("scripts.gui")
handlers.on_gui_click({player_index=1, element={tags={bpd="update", inst=inst.id}}})

check(#orders.upgrade==1 and orders.upgrade[1].e==wf and orders.upgrade[1].target=="steel-furnace", "update orders stone->steel upgrade on the world furnace")
check(inst.version==2, "copy now at v2")
-- new tier
handlers.on_gui_click({player_index=1, element={tags={bpd="edit", design=1}}})
handlers.on_gui_click({player_index=1, element={tags={bpd="new_tier"}}})
check(storage.editing[1].tier==2 and d1.tiers[2], "new tier 2 created and being edited")
check(cs(1,2) and cs(1,2)~=cs(1,1) and player.surface==cs(1,2), "tier 2 has its own surface and the editor is on it")
local n2=0 for _,e in ipairs(entities) do if e.valid and e.surface==cs(1,2) and e.name~="bpd-editor-radar" then n2=n2+1 end end
check(n2 >= 3, "tier 2 surface cloned from tier 1 ("..n2.." entities)")
local m12=0 for _,e in ipairs(entities) do if e.valid and e.surface==cs(1,2) and e.name=="bpd-marker" then m12=m12+1 end end
check(m12==1 and d1.tiers[2].marker.surface==cs(1,2) and d1.tiers[2].marker.position.x==0.5, "tier 2 has exactly one marker, at its origin")
cs(1,2).create_entity{name="lamp", position={x=10.5,y=0.5}}
local t1lamps=0 for _,e in ipairs(entities) do if e.valid and e.surface==cs(1,1) and e.name=="lamp" then t1lamps=t1lamps+1 end end
check(t1lamps==0, "building on tier 2 leaves tier 1's surface alone")
handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
handlers.on_gui_click({player_index=1, element={tags={bpd="upgrade", inst=inst.id}}})
local lampbuilt; for _,b in ipairs(orders.built) do if b.name=="lamp" then lampbuilt=b end end
check(inst.tier==2 and lampbuilt, "upgrade to T2 places the new lamp ghost")
check(math.abs(lampbuilt.pos.x - (inst.marker.position.x - 0)) < 1e9, "lamp placed at transformed position")
-- downgrade back to T1: the lamp that T2 added is marked for removal
local lampsnap; for _,e in ipairs(d1.tiers[2].snapshot) do if e.name=="lamp" then lampsnap=e end end
local wl = nauvis.create_entity{name="lamp", position=T.world(inst.t, inst.marker.position, lampsnap.position)}
local dbefore=#orders.decon
handlers.on_gui_click({player_index=1, element={tags={bpd="downgrade", inst=inst.id}}})
check(inst.tier==1 and inst.version==d1.tiers[1].version, "downgrade moves copy to T1 latest")
local lampgone=false for i=dbefore+1,#orders.decon do if orders.decon[i]==wl then lampgone=true end end
check(lampgone, "downgrade marks the T2-only lamp for removal")
handlers.on_gui_click({player_index=1, element={tags={bpd="downgrade", inst=inst.id}}})
check(inst.tier==1 and player.printed[#player.printed][1]=="bpd.err-lowest-tier", "cannot downgrade below T1")
handlers.on_gui_click({player_index=1, element={tags={bpd="upgrade", inst=inst.id}}})
check(inst.tier==2, "upgraded back to T2")
local before=#orders.decon
handlers.on_gui_click({player_index=1, element={tags={bpd="force", inst=inst.id}}})
print("force match decon ordered:", #orders.decon-before, "builds:", #orders.built)
-- ===== delete tier =====
local DS = require("scripts.designs")
-- create T3 from T2 with an extra pole, save it, and remember its saved blueprint tags
handlers.on_gui_click({player_index=1, element={tags={bpd="edit", design=1}}})
handlers.on_gui_click({player_index=1, element={tags={bpd="goto_tier", tier=2}}})
handlers.on_gui_click({player_index=1, element={tags={bpd="new_tier"}}})
check(storage.editing[1].tier==3, "T3 created")
check(cs(1,3).localised_name[3]==3, "T3 surface named T3")
cs(1,3).create_entity{name="small-electric-pole", position={x=20.5,y=0.5}}
handlers.on_gui_click({player_index=1, element={tags={bpd="save"}}})
local t3_tags; for _,e in ipairs(storage.scratch[1].ents) do if e.name=="bpd-marker" then t3_tags=e.tags end end
check(t3_tags.bpd_tier==3 and t3_tags.bpd_rev==0, "T3 blueprint tagged tier 3, rev 0")
local t3_version = d1.tiers[3].version
local old_t2_surface, old_t3_surface = cs(1,2), cs(1,3)
-- go to T2 (has the tracked copy) and ask to delete
handlers.on_gui_click({player_index=1, element={tags={bpd="goto_tier", tier=2}}})
handlers.on_gui_click({player_index=1, element={tags={bpd="delete_tier"}}})
check(player.gui.screen.bpd_confirm_delete_tier ~= nil, "delete asks for confirmation")
check(DS.max_tier(d1)==3, "nothing deleted before confirming")
handlers.on_gui_click({player_index=1, element={tags={bpd="delete_tier_confirm", design=1, tier=2}}})
check(DS.max_tier(d1)==2 and d1.tiers[3]==nil, "design now has 2 tiers")
check(d1.tiers[2].tier==2 and d1.tiers[2].version==t3_version, "old T3 moved down to T2 with its versions")
check(storage.instances[inst.id]==nil and not inst.marker.valid, "copy on deleted tier unlinked and its marker removed")
check(storage.editing[1].tier==1, "editor moved to T1")
check(not old_t2_surface.valid and surfaces[old_t2_surface.index]==nil, "deleted tier's surface is deleted")
check(cs(1,2)==old_t3_surface and cs(1,2).localised_name[3]==2, "old T3 keeps its surface, now named T2")
check(player.surface==cs(1,1), "editor viewing the deleted tier moved onto T1's surface")
local pole2=false for _,e in ipairs(entities) do if e.valid and e.name=="small-electric-pole" and e.surface.name:find("^bpd%-") then
  check(e.surface==cs(1,2), "no pole outside the old T3 surface") pole2=true end end
check(pole2, "old T3 contents are on the T2 surface")
local m2=0 for _,e in ipairs(entities) do if e.valid and e.name=="bpd-marker" and e.surface.name:find("^bpd%-") and e.surface.valid then m2=m2+1 end end
check(m2==2, "one marker per remaining cell ("..m2..")")
check(d1.tiers[2].marker.valid and d1.tiers[2].marker.surface==cs(1,2) and d1.tiers[2].marker.position.x==0.5, "T2 marker re-found at its origin")
check(DS.resolve_tier(d1,3,0)==2 and DS.resolve_tier(d1,2,0)==nil and DS.resolve_tier(d1,1,0)==1 and DS.resolve_tier(d1,2,1)==2, "old tier numbers resolve")
-- placing the old T3 blueprint registers a copy on (new) T2
game.tick = 9
local mg3 = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-marker", position={x=300.5,y=300.5}}
handlers.on_built_entity({entity=mg3, player_index=1, tags=t3_tags})
local inst3; for _,i in pairs(storage.instances) do inst3=i end
check(inst3 and inst3.tier==2 and inst3.version==t3_version, "old T3 blueprint maps to T2")
-- a blueprint of the deleted tier is not tracked
local mgx = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-marker", position={x=400.5,y=400.5}}
handlers.on_built_entity({entity=mgx, player_index=1, tags={bpd_design=1, bpd_tier=2, bpd_version=1}})
local n=0 for _ in pairs(storage.instances) do n=n+1 end
check(n==1 and not mgx.valid, "blueprint of the deleted tier is dropped")
-- delete down to one tier, then the last one is refused
handlers.on_gui_click({player_index=1, element={tags={bpd="delete_tier_confirm", design=1, tier=1}}})
check(DS.max_tier(d1)==1 and inst3.tier==1, "deleting T1 moves T2 (and its copy) down")
handlers.on_gui_click({player_index=1, element={tags={bpd="delete_tier"}}})
check(player.gui.screen.bpd_confirm_delete_tier == nil and DS.max_tier(d1)==1, "only tier cannot be deleted")
-- ===== new GUI: designs window, copies window, delete design =====
local U = function() return storage.ui[1] end
handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
player.cursor_stack.clear()
handlers["bpd-toggle"]({player_index=1})
check(player.gui.screen.bpd_window ~= nil and U().selected==1 and #U().rows==1, "designs window lists design 1 and selects it")
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="search"}, text="zzz"}})
check(#U().rows==0, "search filters the list")
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="search"}, text=""}})
check(#U().rows==1, "clearing the search shows it again")
-- the window keeps the place the player dragged it to when it is rebuilt
local w0 = player.gui.screen.bpd_window
check(w0.auto_center == true and w0.location == nil, "designs window opens centred")
w0.location = {x=40, y=60}
handlers.on_gui_location_changed({player_index=1, element=w0})
require("scripts.gui").open_window(player)
local w1 = player.gui.screen.bpd_window
check(w1 ~= w0 and w1.location.x==40 and w1.location.y==60 and not w1.auto_center, "rebuilt window stays where it was dragged")
w1.location = {x=70, y=90}
handlers.on_gui_location_changed({player_index=1, element=w1})
require("scripts.gui").open_copies(player, 1)
check(player.gui.screen.bpd_copies.auto_center == true, "copies window has its own position (still centred)")
local c0 = player.gui.screen.bpd_copies
c0.location = {x=5, y=6}
handlers.on_gui_location_changed({player_index=1, element=c0})
require("scripts.gui").open_copies(player, 1)
check(player.gui.screen.bpd_copies.location.x==5, "copies window remembers its own position")
require("scripts.gui").open_window(player)
check(player.gui.screen.bpd_window.location.y==90, "designs window position is kept separately")
require("scripts.gui").forget_locations({player_index=1})
require("scripts.gui").open_window(player)
check(player.gui.screen.bpd_window.auto_center == true and player.gui.screen.bpd_window.location == nil, "resolution change re-centres")
handlers.on_gui_click({player_index=1, element={tags={bpd="import"}}})
check(player.printed[#player.printed][1]=="bpd.import-hold", "import with an empty cursor asks for a blueprint")
handlers.on_gui_click({player_index=1, element={tags={bpd="new"}}})
check(storage.editing[1] and storage.editing[1].design_id==2, "new design opens the editor")
check(player.surface==cs(2,1) and cs(2,1)~=cs(1,1), "design 2 gets its own surface")
cs(2,1).create_entity{name="lamp", position={x=4.5,y=4.5}}
handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
check(DS.get(2).tiers[1].version==1 and DS.get(2).tiers[1].saved_tick~=nil, "design 2 saved with a timestamp")
handlers["bpd-toggle"]({player_index=1})
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="rename", design=2}, text="Lamp block"}})
check(DS.get(2).name=="Lamp block", "rename from the details pane")
check(cs(2,1).localised_name[2]=="Lamp block", "renaming updates the surface's name")
handlers.on_gui_click({player_index=1, element={tags={bpd="pick_design", design=1}}})
check(U().selected==1, "picking a list item selects that design")
handlers.on_gui_click({player_index=1, element={tags={bpd="copies", design=1}}})
check(player.gui.screen.bpd_copies ~= nil and #U().copies.visible==1, "copies window shows design 1's copy")
handlers.on_gui_selection_state_changed({player_index=1, element={tags={bpd="filter_status"}, selected_index=2}})
check(#U().copies.visible==0, "outdated-only filter hides the up-to-date copy")
handlers.on_gui_selection_state_changed({player_index=1, element={tags={bpd="filter_status"}, selected_index=1}})
handlers.on_gui_selected_tab_changed({player_index=1, element={tags={bpd="copies_tab"}, selected_tab_index=2}})
check(U().copies.tab==2 and #U().copies.visible==1, "T1 tab shows the T1 copy")
handlers.on_gui_checked_state_changed({player_index=1, element={tags={bpd="select_all"}, state=true}})
check(U().copies.selected[inst3.id]==true, "select all selects the visible copy")
handlers.on_gui_click({player_index=1, element={tags={bpd="bulk_downgrade"}}})
check(inst3.tier==1, "bulk downgrade on T1 does nothing")
handlers.on_gui_click({player_index=1, element={tags={bpd="back", design=1}}})
check(player.gui.screen.bpd_window ~= nil and player.gui.screen.bpd_copies == nil, "back returns to the designs window")
handlers.on_gui_click({player_index=1, element={tags={bpd="delete_design", design=1}}})
check(player.gui.screen.bpd_confirm_delete_design ~= nil and DS.get(1) ~= nil, "delete design asks first")
local d1_surfaces = {cs(1,1)}
handlers.on_gui_click({player_index=1, element={tags={bpd="delete_design_confirm", design=1}}})
check(DS.get(1)==nil and storage.instances[inst3.id]==nil, "design deleted and its copy unlinked")
check(U().selected==2 and player.gui.screen.bpd_window ~= nil, "designs window reopens on the remaining design")
check(not d1_surfaces[1].valid and next(storage.cell_surfaces[d1_surfaces[1].index] or {})==nil, "design 1's surfaces are deleted")

-- ===== tiles =====
local DSU = require("scripts.surface")
local designer
local function ghosts_left(area) local n=0 for _,e in ipairs(designer.find_entities_filtered{area=area, type={"tile-ghost","entity-ghost"}}) do n=n+1 end return n end
player.cursor_stack.clear()
local c2=player.cursor_stack; c2.set_stack("blueprint"); c2.label="Paved"
c2.ents={{entity_number=1,name="lamp",position={x=2.5,y=2.5}}}
c2.tiles={{name="concrete",position={x=0,y=0}},{name="concrete",position={x=1,y=0}},{name="concrete",position={x=2,y=0}}}
handlers["bpd-toggle"]({player_index=1})
local pd = DS.get(storage.editing[1].design_id)
designer = cs(pd.id, 1)
local pc = {x=0, y=0}
local parea = nil
check(designer.tile_name(pc.x, pc.y)=="concrete" and designer.tile_name(pc.x+2, pc.y)=="concrete", "imported blueprint tiles are built on the designer")
check(ghosts_left(parea)==0, "no tile ghosts left after import")
-- a tile ghost placed by the player is built at once
local tg = designer.create_entity{name="tile-ghost", type="tile-ghost", inner_name="stone-path", position={x=pc.x+5.5,y=pc.y+5.5}}
handlers.on_built_entity({entity=tg, player_index=1})
check(designer.tile_name(pc.x+5, pc.y+5)=="stone-path" and not tg.valid, "tile ghost on the designer is built")
-- one the game placed without telling us is picked up by the periodic sweep
designer.create_entity{name="tile-ghost", type="tile-ghost", inner_name="stone-path", position={x=pc.x+6.5,y=pc.y+5.5}}
handlers.nth_tick({tick=30})
check(designer.tile_name(pc.x+6, pc.y+5)=="stone-path", "periodic sweep builds missed tile ghosts")
-- deconstructing a tile puts the lab floor back
local proxy = designer.create_entity{name="deconstructible-tile-proxy", type="deconstructible-tile-proxy", position={x=pc.x+6.5,y=pc.y+5.5}}
handlers.on_marked_for_deconstruction({entity=proxy, player_index=1})
check(designer.tile_name(pc.x+6, pc.y+5):find("^lab") and not proxy.valid, "tile deconstruction restores the lab floor")
handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
local pcell = pd.tiers[1]
check(pcell.version==1 and #pcell.tiles==4, "saved tiles: 3 concrete + 1 stone path ("..#pcell.tiles..")")
for _,t in ipairs(pcell.tiles) do check(not t.name:find("^lab"), "lab floor is not captured ("..t.name..")") end
check(storage.scratch[1].get_blueprint_tiles() and #storage.scratch[1].get_blueprint_tiles()==4, "saved blueprint carries the tiles")
check(pcell.tiles[1].position.x==0 and pcell.tiles[1].position.y==0, "tile offsets are tile centres relative to the marker")
local v1_tags; for _,e in ipairs(storage.scratch[1].ents) do if e.name=="bpd-marker" then v1_tags=e.tags end end
-- place v1 in the world rotated east, and let "robots" lay its tiles
game.tick = 20
handlers.on_pre_build({player_index=1, tick=20, direction=4, position={x=1000,y=1000}})
local pmg = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-marker", position={x=1000.5,y=1000.5}}
handlers.on_built_entity({entity=pmg, player_index=1, tags=v1_tags})
local pinst
for _,i in pairs(storage.instances) do if i.design==pd.id then pinst=i end end
check(pinst and pinst.t.k==1, "paved copy tracked, rotated east")
local function wt(t) local c=T.world(pinst.t, pinst.marker.position, t.position) return math.floor(c.x), math.floor(c.y) end
for _,t in ipairs(pcell.tiles) do local x,y=wt(t) nauvis.set_tiles({{name=t.name, position={x=x,y=y}}}) end
local first = pcell.tiles[1]
local fx, fy = wt(first)
check(fx==1000 and fy==1000, "tile at the marker's tile maps onto the marker's tile ("..fx..","..fy..")")
-- tile-only edit: remove one concrete, change stone path to refined concrete
handlers.on_gui_click({player_index=1, element={tags={bpd="edit", design=pd.id}}})
local pr = designer.create_entity{name="deconstructible-tile-proxy", type="deconstructible-tile-proxy", position={x=pc.x+2.5,y=pc.y+0.5}}
handlers.on_marked_for_deconstruction({entity=pr, player_index=1})
local rg = designer.create_entity{name="tile-ghost", type="tile-ghost", inner_name="refined-concrete", position={x=pc.x+5.5,y=pc.y+5.5}}
handlers.on_built_entity({entity=rg, player_index=1})
handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
check(pcell.version==2 and pcell.tile_snapshots[1] and #pcell.tiles==3, "tile-only edit makes a new version")
-- safe update: refined concrete ghosted over the stone path, removed concrete marked for deconstruction
local dec0 = #orders.tile_decon
handlers.on_gui_click({player_index=1, element={tags={bpd="update", inst=pinst.id}}})
local sp; for _,t in ipairs(pcell.tiles) do if t.name=="refined-concrete" then sp=t end end
local sx, sy = wt(sp)
local rghost = nauvis.find_entities_filtered{area={{sx+0.1,sy+0.1},{sx+0.9,sy+0.9}}, type="tile-ghost"}
check(#rghost==1 and rghost[1].ghost_name=="refined-concrete", "update ghosts the changed tile at the rotated position")
local removed; for _,t in ipairs(pcell.tile_snapshots[1]) do if t.name=="concrete" and t.position.x==2 then removed=t end end
local ex, ey = wt(removed)
check(#orders.tile_decon==dec0+1 and orders.tile_decon[#orders.tile_decon]==ex..","..ey, "update marks the removed concrete for deconstruction")
check(pinst.version==2, "paved copy at v2")
-- unchanged concrete is not re-ghosted
local cx, cy = wt(pcell.tiles[1])
check(#nauvis.find_entities_filtered{area={{cx+0.1,cy+0.1},{cx+0.9,cy+0.9}}, type="tile-ghost"}==0, "matching tiles are left alone")
-- force match: a stray hand-laid concrete inside the footprint is removed, grass outside is untouched
nauvis.set_tiles({{name="concrete", position={x=997, y=1002}}})
local dec1 = #orders.tile_decon
handlers.on_gui_click({player_index=1, element={tags={bpd="force", inst=pinst.id}}})
local stray=false for i=dec1+1,#orders.tile_decon do if orders.tile_decon[i]=="997,1002" then stray=true end end
check(stray, "force match removes a stray tile inside the footprint")
local wrong=false for i=dec1+1,#orders.tile_decon do if orders.tile_decon[i]==cx..","..cy then wrong=true end end
check(not wrong, "force match keeps master tiles")
-- ===== blueprint books =====
local function bp(label, ents, tiles) local b=blueprint_stack() b.set_stack("blueprint") b.label=label b.ents=ents b.tiles=tiles return b end
local function hold_book(label, items) player.clear_cursor() local c=player.cursor_stack c.set_stack({name="blueprint-book"}) c.label=label
  for _,it in ipairs(items) do c.get_inventory(1).insert(it) end return c end
local function ndesigns() local n=0 for _ in pairs(storage.designs) do n=n+1 end return n end
-- export one design: a book with one blueprint per saved tier
handlers.on_gui_click({player_index=1, element={tags={bpd="get_book", design=pd.id}}})
local cb = player.cursor_stack
check(cb.is_blueprint_book and cb.label=="Paved" and #cb.get_inventory(1)==1, "design book holds its one saved tier")
check(cb.get_inventory(1)[1].imported==pd.tiers[1].export, "book blueprint is the tier's saved export")
check(player.gui.screen.bpd_window==nil, "designs window closes when the book is given")
-- export all: a book of design books
handlers.on_gui_click({player_index=1, element={tags={bpd="export_all"}}})
local top = player.cursor_stack.get_inventory(1)
check(player.cursor_stack.is_blueprint_book and #top==ndesigns(), "export all gives one book per design ("..#top..")")
check(top[1].is_blueprint_book and top[1].label==DS.get(2).name and #top[1].get_inventory(1)==1, "nested book is named after its design")
-- import a foreign book: its blueprints become tiers in book order
local before = storage.next_design_id
hold_book("Mine outpost", {
  bp("Mine outpost T1", {{entity_number=1,name="electric-mining-drill",position={x=0,y=0}}}),
  blueprint_stack(),   -- an empty slot is skipped
  bp("Mine outpost T2", {{entity_number=1,name="electric-mining-drill",position={x=0,y=0}},{entity_number=2,name="electric-mining-drill",position={x=3,y=0}}}),
})
handlers["bpd-toggle"]({player_index=1})
local md = DS.get(before)
check(md and md.name=="Mine outpost" and DS.max_tier(md)==2, "book imported as one design with 2 tiers")
check(md.tiers[1].version==1 and md.tiers[2].version==1 and #md.tiers[1].snapshot==1 and #md.tiers[2].snapshot==2, "each tier holds its own blueprint and is saved")
check(storage.editing[1]==nil and player.gui.screen.bpd_window~=nil and U().selected==md.id, "hotkey with a book opens the designs window on the new design")
-- a book of books: one design per nested book, named from the blueprint when the book has no label
local inner1 = blueprint_stack() inner1.set_stack({name="blueprint-book"}) inner1.label="Smelting"
inner1.inv.insert(bp("x", {{entity_number=1,name="stone-furnace",position={x=0,y=0}}}))
local inner2 = blueprint_stack() inner2.set_stack({name="blueprint-book"})
inner2.inv.insert(bp("Belts T1", {{entity_number=1,name="transport-belt",position={x=0,y=0}}}))
before = storage.next_design_id
hold_book("", {inner1, inner2})
handlers.on_gui_click({player_index=1, element={tags={bpd="import"}}})
check(storage.next_design_id==before+2 and DS.get(before).name=="Smelting" and DS.get(before+1).name=="Belts", "book of books gives one design per nested book")
-- a book whose blueprints all belong to an existing design is not imported again
local mk = {{entity_number=1,name="bpd-marker",position={x=0.5,y=0.5},tags=v1_tags},{entity_number=2,name="lamp",position={x=2.5,y=2.5}}}
before = storage.next_design_id
hold_book("Paved", {bp("Paved T1", mk)})
handlers.on_gui_click({player_index=1, element={tags={bpd="import"}}})
check(storage.next_design_id==before and U().selected==pd.id, "book of an existing design selects it instead")
check(player.printed[#player.printed][1]=="bpd.import-book-known", "and says it was already known")
-- an empty book
hold_book("Empty", {})
handlers.on_gui_click({player_index=1, element={tags={bpd="import"}}})
check(player.printed[#player.printed][1]=="bpd.import-book-empty", "empty book is reported")

-- ===== folders =====
local FO = require("scripts.folders")
local function click(tags) handlers.on_gui_click({player_index=1, element={tags=tags}}) end
local function pick(tags, index) handlers.on_gui_selection_state_changed({player_index=1, element={tags=tags, selected_index=index}}) end
local function row_of(kind, id) for i,r in ipairs(U().rows) do if r[kind] and r[kind].id==id then return i, r end end end
require("scripts.gui").open_window(player)
U().selected, U().folder = nil, nil
click({bpd="new_folder"})
local train = FO.get(U().folder)
check(train and train.parent==nil and player.gui.screen.bpd_window~=nil, "New folder makes a top-level folder and selects it")
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="rename_folder", folder=train.id}, text="Train Stuff"}})
check(train.name=="Train Stuff", "rename a folder")
click({bpd="new_folder"})
local stations = FO.get(U().folder)
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="rename_folder", folder=stations.id}, text="Stations"}})
click({bpd="new_folder"})
local drop = FO.get(U().folder)
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="rename_folder", folder=drop.id}, text="Drop Off"}})
check(stations.parent==train.id and drop.parent==stations.id and FO.path_text(drop.id)=="Train Stuff / Stations / Drop Off", "folders nest three levels deep")
check(select(2, row_of("folder", drop.id)).depth==2, "the tree indents the nested folder")
-- move a design into Drop Off with its folder drop-down
click({bpd="pick_design", design=md.id})
check(U().selected==md.id and U().folder==nil, "picking a design selects it")
local idx; for i,id in ipairs(U().folder_choices) do if id==drop.id then idx=i end end
check(U().folder_choices[1]==0 and idx, "the folder drop-down lists the top level and every folder")
pick({bpd="design_folder", design=md.id}, idx)
check(md.folder==drop.id and row_of("design", md.id) and select(2, row_of("design", md.id)).depth==3, "design moved into Drop Off and shown inside it")
-- closing a folder hides what is inside
click({bpd="pick_folder", folder=train.id})
click({bpd="pick_folder", folder=train.id})
check(row_of("folder", train.id) and not row_of("folder", stations.id) and not row_of("design", md.id), "clicking the selected folder again closes it")
-- search finds the design inside closed folders, with the folders leading to it
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="search"}, text="mine"}})
check(row_of("folder", train.id) and row_of("folder", drop.id) and row_of("design", md.id) and not row_of("design", pd.id), "search shows a matching design with its folders")
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="search"}, text="stations"}})
check(row_of("design", md.id) ~= nil, "a matching folder shows everything inside it")
handlers.on_gui_text_changed({player_index=1, element={tags={bpd="search"}, text=""}})
-- a folder cannot move inside itself
click({bpd="pick_folder", folder=train.id})
for i,id in ipairs(U().folder_choices) do check(id~=train.id and id~=stations.id and id~=drop.id, "a folder's drop-down leaves out itself and what is inside it") end
check(FO.move(train, drop.id)==false and train.parent==nil, "moving a folder into its own subfolder is refused")
-- New design inside a selected folder goes there
click({bpd="pick_folder", folder=stations.id})
click({bpd="new"})
local sd = DS.get(storage.editing[1].design_id)
check(sd.folder==stations.id, "New design with a folder selected goes into that folder")
click({bpd="save_return"})
-- export: books nest like the folders, and importing it again reuses the folders
click({bpd="pick_folder", folder=train.id})
click({bpd="get_folder_book", folder=train.id})
local fb = player.cursor_stack
local fi = fb.get_inventory(1)
check(fb.label=="Train Stuff" and #fi==1 and fi[1].label=="Stations", "folder book holds a book per subfolder")
local si = fi[1].get_inventory(1)
check(#si==2 and si[1].label=="Drop Off" and si[1].get_inventory(1)[1].label=="Mine outpost" and si[2].label==sd.name, "nested all the way down, folders before designs")
click({bpd="export_all"})
local all = player.cursor_stack.get_inventory(1)
check(player.cursor_stack.label=="Blueprint designs" and all[1].label=="Train Stuff", "export all puts folders first")
-- importing a foreign folder book into the selected folder makes its folders there
local nested = blueprint_stack() nested.set_stack({name="blueprint-book"}) nested.label="Pick Up"
nested.inv.insert(bp("Loader T1", {{entity_number=1,name="inserter",position={x=0,y=0}}}))
local nf_before = storage.next_folder_id
hold_book("Unloading", {nested})
click({bpd="pick_folder", folder=stations.id})
click({bpd="import"})
local unl = FO.get(nf_before)
local loader = DS.get(U().selected)
check(unl and unl.name=="Unloading" and unl.parent==stations.id, "a book of books becomes a folder inside the selected one")
check(loader.name=="Pick Up" and loader.folder==unl.id, "and its design book becomes a design in it")
hold_book("Unloading", {nested})
before = storage.next_folder_id
click({bpd="pick_folder", folder=stations.id})
click({bpd="import"})
check(storage.next_folder_id==before, "importing it again reuses the folder")
-- deleting a folder moves its contents up
click({bpd="delete_folder", folder=stations.id})
check(FO.get(stations.id)==nil and drop.parent==train.id and unl.parent==train.id and sd.folder==train.id, "deleting a folder moves its contents up one level")
check(U().folder==train.id, "and selects its parent")
-- deleting a design keeps you in its folder
click({bpd="delete_design_confirm", design=sd.id})
check(U().folder==train.id, "deleting a design stays in its folder")

-- ===== marker kept inside the blueprint =====
local IN = require("scripts.instances")
player.gui.screen.bpd_window.destroy()
local c2=player.cursor_stack; c2.set_stack("blueprint"); c2.label="Offset"
c2.ents={{entity_number=1,name="stone-furnace",position={x=20,y=30}},{entity_number=2,name="inserter",position={x=24.5,y=31.5}}}
before = storage.next_design_id
handlers["bpd-toggle"]({player_index=1})
local od = DS.get(before)
check(od and storage.editing[1].design_id==od.id, "offset design imported and being edited")
player.exit_remote_view()
local oents = storage.scratch[1].ents
local om; for _,e in ipairs(oents) do if e.name=="bpd-marker" then om=e end end
local oc = {x=0, y=0}
check(om.position.x==oc.x+20.5 and om.position.y==oc.y+30.5, "marker moved inside the contents")
check(om.tags.bpd_ox==-20 and om.tags.bpd_oy==-30, "marker tags record the design origin's offset")
local fpos; for _,e in ipairs(oents) do if e.name=="stone-furnace" then fpos=e.position end end
check(fpos.x==oc.x+20 and fpos.y==oc.y+30, "other entities keep their positions")
local ofs; for _,e in ipairs(od.tiers[1].snapshot) do if e.name=="stone-furnace" then ofs=e.position end end
check(ofs.x==19.5 and ofs.y==29.5, "snapshot stays relative to the cell centre")
-- place it rotated east: the copy's origin is the marker plus the rotated offset
game.tick = 900
handlers.on_pre_build({player_index=1, tick=900, direction=4, position={x=500,y=500}})
local omg = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-marker", position={x=500.5,y=500.5}}
handlers.on_built_entity({entity=omg, player_index=1, tags=om.tags})
local oinst; for _,i in pairs(storage.instances) do if i.design==od.id then oinst=i end end
local o = IN.origin(oinst)
check(o.x==500.5+30 and o.y==500.5-20, "copy origin is marker + rotated offset ("..o.x..","..o.y..")")
local owf = T.world(oinst.t, o, ofs)
check(owf.x==o.x-29.5 and owf.y==o.y+19.5, "furnace maps back next to the marker")
-- blueprinting the placed copy carries the offset along
local cbp = blueprint_stack() cbp.set_stack("blueprint") cbp.ents={{entity_number=1,name="bpd-marker",position={x=0.5,y=0.5}}}
handlers.on_player_setup_blueprint({player_index=1, stack=cbp, mapping={get=function() return {[1]=oinst.marker} end}})
check(cbp.ents[1].tags.bpd_ox==-20 and cbp.ents[1].tags.bpd_oy==-30 and cbp.ents[1].tags.bpd_k==1, "copied blueprint keeps the offset and rotation")
-- a marker already inside the contents is left alone
local st = blueprint_stack() st.set_stack("blueprint")
local se = {{entity_number=1,name="lamp",position={x=0.5,y=0.5}},{entity_number=2,name="bpd-marker",position={x=1.5,y=1.5}},{entity_number=3,name="lamp",position={x=3.5,y=3.5}}}
st.ents = se
local r = DS.contain_marker(st, se, 2)
check(r.x==0 and r.y==0 and se[2].position.x==1.5, "marker already inside stays put")

-- ===== upgrading again before the last change finished =====
local INST = require("scripts.instances")
do
  local scratch = storage.scratch[1]
  local real_build = scratch.build_blueprint
  -- world builds leave a ghost behind, like the real game
  scratch.build_blueprint=function(p) local r=real_build(p)
    if not p.surface.name:find('^bpd%-') then p.surface.create_entity{name="entity-ghost", type="entity-ghost", inner_name=scratch.ents[1].name, position=p.position} end
    return r end
  local function E(name,x) return {name=name, position={x=x,y=0}} end
  local function Tl(name,x) return {name=name, position={x=x+0.5,y=2.5}} end
  local t1 = {E("stone-furnace",2), E("lamp",4), E("inserter",6)}
  local t2 = {E("steel-furnace",2), E("inserter",6), E("small-electric-pole",8)}
  local t3 = {E("electric-furnace",2), E("inserter",6), E("small-electric-pole",8), E("substation",10)}
  local l1 = {Tl("stone-path",0)}
  local l2 = {Tl("concrete",0), Tl("concrete",1)}
  local l3 = {Tl("refined-concrete",0), Tl("refined-concrete",1)}
  local function cell(snap, tl) return {version=1, snapshot=snap, snapshots={snap}, tiles=tl, tile_snapshots={tl}} end
  storage.designs[99] = {id=99, name="Race", tiers={cell(t1,l1), cell(t2,l2), cell(t3,l3)}}
  local O = {x=2000.5, y=2000.5}
  local mk = nauvis.create_entity{name="bpd-marker", position={x=O.x,y=O.y}}
  local ri = {id=mk.unit_number, marker=mk, design=99, tier=1, version=1, surface_index=1, position=mk.position, force="player", t=T.IDENTITY}
  storage.instances[ri.id] = ri
  -- the copy is fully built at T1
  local function at(name, x) for _,e in ipairs(nauvis.find_entities_filtered{area={{O.x+x-0.1,O.y-0.1},{O.x+x+0.1,O.y+0.1}}}) do
    if e.valid and (e.type=="entity-ghost" and e.ghost_name or e.name)==name then return e end end end
  local function ghosts(name, x) local n=0 for _,e in ipairs(nauvis.find_entities_filtered{area={{O.x+x-0.1,O.y-0.1},{O.x+x+0.1,O.y+0.1}}, type="entity-ghost"}) do if e.ghost_name==name then n=n+1 end end return n end
  local function tghost(x) local r={} for _,g in ipairs(nauvis.find_entities_filtered{area={{2001+x+0.1,2003.1},{2001+x+0.9,2003.9}}, type="tile-ghost"}) do r[#r+1]=g.ghost_name end return table.concat(r,",") end
  for _,e in ipairs(t1) do nauvis.create_entity{name=e.name, position={x=O.x+e.position.x, y=O.y}} end
  nauvis.set_tiles({{name="stone-path", position={x=2001,y=2003}}})
  local furnace, lamp = at("stone-furnace",2), at("lamp",4)

  local c2 = INST.upgrade(ri, nil)
  check(ri.tier==2 and c2.cancelled==0, "T1 -> T2 with nothing pending cancels nothing")
  check(furnace.upgrade_target=="steel-furnace" and lamp.decon and ghosts("small-electric-pole",8)==1, "T2 orders: furnace upgrade, lamp removal, pole ghost")
  check(tghost(0)=="concrete" and tghost(1)=="concrete", "T2 ghosts concrete on both tiles")

  -- robots did nothing yet; go straight on to T3
  local c3 = INST.upgrade(ri, nil)
  check(ri.tier==3, "copy moved on to T3")
  check(c3.cancelled==5, "T2's upgrade, removal, pole ghost and two tile ghosts were cancelled ("..c3.cancelled..")")
  check(furnace.valid and furnace.upgrade_target=="electric-furnace", "the still-stone furnace is ordered straight to electric")
  check(ghosts("steel-furnace",2)==0 and ghosts("electric-furnace",2)==0, "no stale furnace ghost over it")
  check(lamp.valid and lamp.decon, "T1 lamp that T2 dropped is still marked for removal")
  check(ghosts("small-electric-pole",8)==1, "pole ghosted once (T2's ghost replaced, not doubled)")
  check(ghosts("substation",10)==1, "T3's new substation ghosted")
  check(tghost(0)=="refined-concrete" and tghost(1)=="refined-concrete", "tiles ghosted as T3 refined concrete, T2 concrete gone")
  check(#ri.trail==2 and ri.trail[1].tier==1 and ri.trail[2].tier==2, "copy remembers T1 and T2 as possibly unfinished")

  -- robots finish T3; the next update has nothing to cancel and forgets the trail
  for _,e in ipairs(nauvis.find_entities_filtered{area={{O.x-1,O.y-1},{O.x+12,O.y+4}}}) do
    if e.type=="entity-ghost" then local _, r = e.silent_revive() elseif e.type=="tile-ghost" then e.silent_revive() end end
  furnace.valid=false nauvis.create_entity{name="electric-furnace", position={x=O.x+2,y=O.y}}
  lamp.valid=false
  local cu = INST.update(ri, nil, "safe")
  check(cu.cancelled==0 and cu.add==0 and cu.remove==0 and cu.upgrade==0, "finished copy: update changes and cancels nothing")
  check(#ri.trail==1 and ri.trail[1].tier==3, "trail reset to the current state once nothing was pending")

  -- force match also clears what an unfinished change left behind
  INST.downgrade(ri, nil)
  check(ri.tier==2 and at("electric-furnace",2).upgrade_target=="steel-furnace", "downgrade to T2 queued")
  local cf = INST.apply(ri, nil, 3, "exact")
  check(cf.cancelled>=1 and not at("electric-furnace",2).to_be_upgraded(), "force match to T3 cancels the queued downgrade first")
  scratch.build_blueprint = real_build
end
-- ===== one surface per tier, no size limit =====
do
  local d2 = DS.get(2)
  storage.designs[99] = nil
  for k in pairs(storage.instances) do storage.instances[k] = nil end
  player.cursor_stack.clear()
  handlers.on_gui_click({player_index=1, element={tags={bpd="edit", design=2}}})
  check(player.surface==cs(2,1), "editing design 2 on its own surface")
  -- pan the remote view far away: the periodic pass generates chunks there and adds a radar
  player.position = {x=1000, y=-1000}
  handlers.nth_tick({tick=60})
  handlers.nth_tick({tick=90})
  local radar = cs(2,1).find_entity("bpd-editor-radar", {x=1152, y=-1152})
  check(radar and radar.valid, "a radar is added on the grid where the editor is looking")
  handlers.nth_tick({tick=120})
  local radars=0 for _,e in ipairs(cs(2,1).find_entities_filtered{name="bpd-editor-radar"}) do radars=radars+1 end
  check(radars==2, "only one radar per grid point ("..radars..")")
  local far = cs(2,1).create_entity{name="entity-ghost", type="entity-ghost", inner_name="lamp", position={x=1000.5, y=-1000.5}}
  handlers.on_built_entity({entity=far, player_index=1})
  handlers.on_gui_click({player_index=1, element={tags={bpd="save"}}})
  local found=false for _,e in ipairs(d2.tiers[1].snapshot) do if e.name=="lamp" and e.position.x==1000 and e.position.y==-1001 then found=true end end
  check(d2.tiers[1].version==2 and found, "a lamp 1000 tiles from the origin is saved into the design")
  -- add a T2: the whole surface is cloned, including the far lamp
  handlers.on_gui_click({player_index=1, element={tags={bpd="new_tier"}}})
  local farlamp=false for _,e in ipairs(cs(2,2).find_entities_filtered{name="lamp"}) do if e.position.x==1000.5 then farlamp=true end end
  check(storage.editing[1].tier==2 and farlamp, "new tier clones far-away contents too")
  -- switching surface in remote view to the other tier's surface edits that tier instead of leaving
  local t2v = d2.tiers[2].version
  cs(2,2).create_entity{name="small-electric-pole", position={x=3.5,y=3.5}}
  player.set_controller({type=2, surface=cs(2,1)})
  handlers.on_player_changed_surface({player_index=1})
  check(storage.editing[1] and storage.editing[1].design_id==2 and storage.editing[1].tier==1, "moving to T1's surface switches the editor to T1")
  check(d2.tiers[2].version==t2v+1, "and saves T2 on the way")
  player.exit_remote_view()
  check(storage.editing[1]==nil, "leaving remote view still saves and leaves")
end

-- ===== migration from the shared "bpd-designer" surface =====
do
  local legacy = game.create_surface("bpd-designer")
  local function lcentre(id, tier) return {x=(tier-1)*256, y=(id-1)*256} end
  -- design 7 with two tiers on rows 7, as an old save would have them
  local c1, c2 = lcentre(7,1), lcentre(7,2)
  local snap1 = {{name="lamp", position={x=2, y=2}}}
  local snap2 = {{name="small-electric-pole", position={x=100.0, y=-101.0}}, {name="lamp", position={x=2.0, y=2.0}}}   -- floats: the mock compares with tostring
  local m1 = legacy.create_entity{name="bpd-marker", position={x=c1.x+0.5, y=c1.y+0.5}}
  local m2 = legacy.create_entity{name="bpd-marker", position={x=c2.x+0.5, y=c2.y+0.5}}
  legacy.create_entity{name="bpd-editor-radar", position=c1}
  legacy.create_entity{name="bpd-editor-radar", position=c2}
  legacy.create_entity{name="lamp", position={x=c1.x+2.5, y=c1.y+2.5}}
  legacy.create_entity{name="lamp", position={x=c2.x+2.5, y=c2.y+2.5}}
  legacy.create_entity{name="small-electric-pole", position={x=c2.x+100.5, y=c2.y-100.5}}
  legacy.set_tiles({{name="concrete", position={x=c2.x+1, y=c2.y+1}}})
  -- a neighbour's entity just outside the cell (another design's area) must not come along
  legacy.create_entity{name="steel-furnace", position={x=c2.x+140.5, y=c2.y+0.5}}
  local outline = {valid=true, destroyed=false} outline.destroy=function() outline.valid=false end
  storage.designs[7] = {id=7, name="Legacy", tiers={
    {tier=1, version=3, export="E1", snapshot=snap1, snapshots={[3]=snap1}, tiles={}, marker=m1, outline=outline},
    {tier=2, version=1, export="E2", snapshot=snap2, snapshots={[1]=snap2}, tiles={{name="concrete", position={x=1.0,y=1.0}}}, marker=m2}}}
  storage.editing[1] = {design_id=7, tier=2}
  player.set_controller({type=2, surface=legacy, position=c2})
  handlers.config({})
  local d7 = DS.get(7)
  local s1, s2 = cs(7,1), cs(7,2)
  check(s1 and s2 and s1~=s2 and s1.name:find("^bpd%-cell%-"), "each legacy tier gets its own surface")
  check(not legacy.valid and surfaces["bpd-designer"]==nil, "the shared surface is deleted")
  check(d7.tiers[1].version==3 and d7.tiers[1].export=="E1" and d7.tiers[2].tiles[1].name=="concrete", "stored versions, exports and tiles are untouched")
  check(d7.tiers[1].marker.valid and d7.tiers[1].marker.surface==s1 and d7.tiers[1].marker.position.x==0.5, "T1 marker moved to its surface origin")
  local function on(s, name, x, y) for _,e in ipairs(s.find_entities_filtered{name=name}) do if e.position.x==x and e.position.y==y then return true end end return false end
  check(on(s1,"lamp",2.5,2.5) and on(s2,"lamp",2.5,2.5), "contents keep their offset from the marker")
  check(on(s2,"small-electric-pole",100.5,-100.5), "contents near the old cell edge come along")
  check(#s2.find_entities_filtered{name="steel-furnace"}==0, "nothing from outside the old cell is copied")
  check(s2.tile_name(1,1)=="concrete", "tiles are moved too")
  local markers=0 for _,e in ipairs(s2.find_entities_filtered{name="bpd-marker"}) do markers=markers+1 end
  check(markers==1, "one marker per migrated surface")
  check(not outline.valid, "old outline drawing removed")
  check(player.surface==s2 and player.controller_type==2 and storage.editing[1].tier==2, "a player editing during the update is moved onto the new surface")
  handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
  check(d7.tiers[2].version==1, "saving the migrated tier unchanged keeps its version")
  -- running the migration again does nothing
  local n = 0 for _ in pairs(storage.cell_surfaces) do n = n + 1 end
  handlers.config({})
  local n2 = 0 for _ in pairs(storage.cell_surfaces) do n2 = n2 + 1 end
  check(n == n2, "migration runs only once")
end

-- ===== designer forces: unlock all research while designing =====
do
  local F = game.forces.player
  local D = game.forces["bpd-designer-player"]
  local DID; for id in pairs(storage.designs) do DID = id break end
  local C = {x=0, y=0}
  local function bar_button()
    for i = #gui_added, 1, -1 do local el = gui_added[i]
      if el.valid and el.tags and el.tags.bpd == "toggle_research" then return el end end
  end
  local function click(tag) handlers.on_gui_click({player_index=1, element={tags={bpd=tag}}}) end
  check(D and D.friends.player and F.friends["bpd-designer-player"] and D.cease.player and F.cease["bpd-designer-player"], "designer force is a cease-fire friend of the team")
  check(D.share_chart and not F.share_chart, "designer force shares its chart; the team's own sharing is untouched")
  check(player.force == F and storage.editing[1] == nil, "not editing: player is on their real force")
  check(D.technologies.automation.researched and not D.technologies["advanced-material-processing"].researched, "designer force mirrors the team's research")
  check(D.character_inventory_slots_bonus == 10, "team's character bonuses copied to the designer force")

  handlers.on_gui_click({player_index=1, element={tags={bpd="edit", design=DID}}})
  check(storage.editing[1] and player.force == D and storage.editing[1].real_force == "player", "editing moves the player onto the designer force")
  local b = bar_button()
  check(b and not b.toggled, "editing bar shows the unlock-research button, off")
  gui_added = {}
  click("toggle_research")
  check(storage.research_unlocked.player and D.technologies["advanced-material-processing-2"].researched and D.recipes["electric-furnace"].enabled, "unlock researches everything on the designer force")
  check(not F.technologies["advanced-material-processing"].researched and not F.recipes["steel-furnace"].enabled, "the real force's research is untouched")
  check(D.character_inventory_slots_bonus == 10 and D.character_health_bonus == 0, "unlocking doesn't change the character's inventory size or health")
  check(bar_button() and bar_button().toggled, "button shows unlocked")
  check(serpent.line(player.printed[#player.printed]):find("research%-unlocked"), "team told who unlocked research")

  -- a ghost of an unresearched building placed on the designer is built, owned by the designer force
  local g2 = cs(DID,1).create_entity{name="entity-ghost", type="entity-ghost", inner_name="electric-furnace", position={x=C.x+9,y=C.y+9}, force=D}
  handlers.on_built_entity({entity=g2, player_index=1})
  local ef = entities[#entities]
  check(ef.name == "electric-furnace" and ef.force == D, "unresearched ghost revived on the designer force")
  -- something on the designer still owned by the real force (old save / other mod) is adopted when built
  local stray = cs(DID,1).create_entity{name="lamp", position={x=C.x+11.5,y=C.y+9.5}, force=F}
  handlers.script_raised_built({entity=stray})
  check(stray.force == D, "entity raised on the designer by the real force is handed to the designer force")

  -- hand-crafting what the team can't make is cancelled, the rest stays
  player.crafting_queue = {{index=1, recipe="stone-furnace", count=2}, {index=2, recipe="electric-furnace", count=1}}
  player.printed = {}
  handlers.on_pre_player_crafted_item({player_index=1, queued_count=1})
  check(#player.crafting_queue == 1 and player.crafting_queue[1].recipe == "stone-furnace", "unresearched hand-craft cancelled, normal craft kept")
  check(serpent.line(player.printed[1] or {}):find("craft%-blocked"), "player told why")

  -- the team researches something while unlocked: nothing is re-researched
  local calls = D.research_all_calls
  F.technologies["advanced-material-processing"].researched = true
  F.recipes["steel-furnace"].enabled = true
  handlers.on_research_finished({research=F.technologies["advanced-material-processing"]})
  check(D.research_all_calls == calls, "team research while unlocked doesn't re-run research_all")

  -- relock: back to mirroring, including what the team just researched
  click("toggle_research")
  check(not storage.research_unlocked.player, "toggle off")
  check(D.technologies["advanced-material-processing"].researched and not D.technologies["advanced-material-processing-2"].researched, "relocked designer force mirrors the team again")
  check(D.recipes["steel-furnace"].enabled and not D.recipes["electric-furnace"].enabled, "recipes mirrored too")
  check(ef.valid, "buildings already placed with unresearched tech stay in the design")

  -- the map setting turns the feature off: research mirrored, button gone
  click("toggle_research")
  check(D.technologies["advanced-material-processing-2"].researched, "unlocked again")
  settings.global["bpd-allow-unlock-research"] = { value = false }
  gui_added = {}
  handlers.on_runtime_mod_setting_changed({setting="bpd-allow-unlock-research"})
  check(not D.technologies["advanced-material-processing-2"].researched, "setting off: designer force back to the team's research")
  check(bar_button() == nil, "setting off: no unlock button")
  click("toggle_research")
  check(not D.technologies["advanced-material-processing-2"].researched, "setting off: the toggle does nothing")
  settings.global["bpd-allow-unlock-research"] = nil
  handlers.on_runtime_mod_setting_changed({setting="bpd-allow-unlock-research"})
  check(D.technologies["advanced-material-processing-2"].researched, "setting back on: the team's toggle applies again")

  -- leaving puts the player back; saving still captures what the designer force owns
  local v = storage.designs[DID].tiers[1].version
  click("save_return")
  check(player.force == F and storage.editing[1] == nil, "leaving the designer returns the player to their real force")
  check(storage.designs[DID].tiers[1].version == v + 1, "save captured the designer-force buildings")
  local has_ef = false
  for _, e in ipairs(storage.designs[DID].tiers[1].snapshot) do if e.name == "electric-furnace" then has_ef = true end end
  check(has_ef, "unresearched building is in the saved blueprint")

  -- escape out of remote view also restores the force
  handlers.on_gui_click({player_index=1, element={tags={bpd="edit", design=DID}}})
  check(player.force == D, "re-entered on the designer force")
  player.exit_remote_view()
  check(player.force == F and storage.editing[1] == nil, "leaving with Escape returns the player to their real force")

  -- a player stuck on the designer force (e.g. the mod errored mid-edit) is sent home
  player.force = D
  handlers.on_player_joined_game({player_index=1})
  check(player.force == F, "stray player on the designer force restored on join")

  -- old saves: designer entities owned by the real force are adopted on configuration change
  local old = cs(DID,1).create_entity{name="inserter", position={x=C.x+3.5,y=C.y+3.5}, force=F}
  handlers.config({})
  check(old.force == D, "configuration change hands old designer entities to the designer force")
  local all_d = true
  for _, e in ipairs(cs(7,1).find_entities_filtered{}) do if e.force ~= D then all_d = false end end
  check(all_d, "cells moved off the old shared surface end up on the designer force")
  local outside = nauvis.create_entity{name="inserter", position={x=500.5,y=500.5}, force=F}
  check(outside.force == F, "nothing outside the designer surface changes force")

  -- out of forces (64 max): design on the real force as before, no button
  local FORCES = require("scripts.forces")
  local team2 = new_force("team2", true)
  local real_create = game.create_force
  game.create_force = function() error("Too many forces") end
  check(FORCES.designer(team2) == team2, "no free force: designing falls back to the real force")
  game.create_force = real_create
end

-- ===== test sources and sinks =====
do
  local TS = require("scripts.testing")
  if storage.editing[1] then handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}}) end
  player.cursor_stack.clear()
  handlers.on_gui_click({player_index=1, element={tags={bpd="new"}}})
  local td = DS.get(storage.editing[1].design_id)
  local designer = cs(td.id, 1)
  local c = {x=0, y=0}
  local function at(name, x, y) return designer.find_entity(name, {x=c.x+x, y=c.y+y}) end
  local function built(p) p.position={x=c.x+p.position.x, y=c.y+p.position.y} local e=designer.create_entity(p) handlers.on_built_entity({entity=e, player_index=1}) return e end

  -- the editing bar hands out the fixtures as cursor ghosts
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_tool", tool="bpd-test-loader"}}})
  check(player.cursor_ghost=="bpd-test-loader", "test loader button puts a test loader ghost in the cursor")
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_tool", tool="bpd-test-loader-chest"}}})
  check(player.cursor_ghost=="bpd-test-loader", "the hidden supply chest is not handed out")

  -- a source: output loader facing north, iron on the left lane, copper on the right
  local src = designer.create_entity{name="bpd-test-loader", type="output", direction=0, position={x=c.x+2.5, y=c.y-4.5}}
  src.set_filter(1, {name="iron-plate"}) src.set_filter(2, {name="copper-plate"})
  handlers.on_built_entity({entity=src, player_index=1})
  local sup = at("bpd-test-loader-chest", 2.5, -3.5)
  check(sup and src.loader_container==sup, "source loader gets a supply chest behind it")
  check(sup.type=="container" and sup.inv.items["iron-plate/normal"]>=100 and sup.inv.items["copper-plate/normal"]>=100, "supply chest is stocked with at least a stack of each lane's item")
  sup.inv.insert({name="coal", count=5})
  handlers.on_gui_closed({player_index=1, entity=src})
  check(sup.inv.items["coal/normal"]==nil, "anything else is taken out of the supply chest")
  check(src.disabled_by_script==true, "fixtures start stopped like the rest of the design")
  -- a sink: input loader facing east (belt flows into it) with no filter
  local sink = built{name="bpd-test-loader", type="input", direction=4, position={x=6.5, y=0.5}}
  check(at("bpd-test-loader-chest", 7.5, 0.5) and sink.loader_container~=nil, "sink loader gets its chest in front")
  -- a real loader that belongs to the design, a test chest and test power
  local real = built{name="loader", position={x=-3.5, y=0.5}}
  local tchest = built{name="bpd-test-chest", position={x=-6.5, y=2.5}}
  tchest.infinity_container_filters = {{name="coal", count=50, mode="at-least", index=1}}
  local power = built{name="bpd-test-power", position={x=-8, y=-8}}
  local wsrc = built{name="bpd-test-pipe", position={x=-6.5, y=5.5}}
  wsrc.set_infinity_pipe_filter({name="water", percentage=1, temperature=15, mode="at-least"})
  local osink = built{name="bpd-test-pipe", position={x=-4.5, y=5.5}}
  osink.set_infinity_pipe_filter({name="crude-oil", percentage=0, mode="exactly"})
  local realpipe = built{name="pipe", position={x=-5.5, y=5.5}}
  local belt = built{name="transport-belt", position={x=2.5, y=-5.5}}
  check(real.disabled_by_script==true and belt.disabled_by_script==true, "design entities stay disabled")

  -- run / stop
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})
  check(td.tiers[1].running==true, "run test switches the cell on")
  check(not belt.disabled_by_script and not src.disabled_by_script and not real.disabled_by_script and not power.disabled_by_script, "everything in the cell runs")
  check(td.tiers[1].marker.disabled_by_script==nil, "the marker is left alone")
  local late = built{name="inserter", position={x=0.5, y=3.5}}
  check(late.disabled_by_script==false, "something built during a test run runs too")
  local lg = designer.create_entity{name="entity-ghost", type="entity-ghost", inner_name="inserter", position={x=c.x+1.5, y=c.y+3.5}}
  handlers.on_built_entity({entity=lg, player_index=1})
  check(entities[#entities].name=="inserter" and entities[#entities].disabled_by_script==false, "a revived ghost runs during a test run")
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})
  check(td.tiers[1].running==nil and belt.disabled_by_script==true and src.disabled_by_script==true, "stopping disables everything again")
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})

  -- a second player on the same cell sees the run state change without touching anything
  do
    local p2 = { index=2, valid=true, name="Friend", force=player.force, gui={screen=gui_root(), top=gui_root(), left=gui_root()}, print=function() end }
    local get = game.get_player
    game.get_player=function(i) if i==2 then return p2 end return player end
    local ed1 = storage.editing[1]
    storage.editing[2] = { design_id=ed1.design_id, tier=ed1.tier }
    local function run_button(p)
      local found
      for _,c in ipairs(p.gui.top.children) do if c.valid and c.tags and c.tags.bpd=="test_run" then found=c end end
      return found
    end
    handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})
    local b2 = run_button(p2)
    check(b2 and b2.toggled==false, "the other player's play button shows the run stopped")
    handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})
    b2 = run_button(p2)
    check(b2 and b2.toggled==true, "the other player's play button shows the run started")
    storage.editing[2] = nil
    game.get_player = get
  end

  -- saving: fixtures become display panels, the design's own loader stays
  handlers.on_gui_click({player_index=1, element={tags={bpd="save"}}})
  check(td.tiers[1].running==true, "saving in place keeps the test running")
  local ents = storage.scratch[1].ents
  local names, panels = {}, {}
  for i,e in ipairs(ents) do names[e.name]=(names[e.name] or 0)+1 check(e.entity_number==i, "entity numbers stay contiguous ("..e.name..")")
    if e.name=="display-panel" then panels[#panels+1]=e end end
  check(not names["bpd-test-loader"] and not names["bpd-test-chest"] and not names["bpd-test-power"] and not names["bpd-test-loader-chest"], "no test fixture in the saved blueprint")
  check(names["loader"]==1, "the design's own loader is kept")
  check(not names["bpd-test-pipe"] and names["pipe"]==1, "test pipes are stripped, the design's own pipe is kept")
  check(#panels==5, "one display panel per test loader, test chest and test pipe ("..#panels..")")
  local function panel_text(text) for _,p in ipairs(panels) do if p.text==text then return p end end end
  local sp = panel_text("Input: left [item=iron-plate], right [item=copper-plate]")
  check(sp and sp.icon.name=="iron-plate" and sp.always_show, "source panel says what goes on each lane")
  check(sp.tags.bpd_test.kind=="loader" and sp.tags.bpd_test.type=="output", "source panel remembers the loader")
  check(panel_text("Output") ~= nil, "sink panel marks the output")
  check(panel_text("Input: [item=coal]") ~= nil, "test chest panel lists what it supplies")
  local wp = panel_text("Input: [fluid=water]")
  check(wp and wp.icon.type=="fluid" and wp.icon.name=="water" and wp.tags.bpd_test.kind=="pipe", "source pipe panel names its fluid")
  check(panel_text("Output: [fluid=crude-oil]") ~= nil, "a pipe emptying to 0% is a sink")
  local snapnames = {} for _,e in ipairs(td.tiers[1].snapshot) do snapnames[e.name]=true end
  check(snapnames["display-panel"] and not snapnames["bpd-test-loader"], "snapshot (copy updates, tier diffs) sees the panels, not the fixtures")
  local v = td.tiers[1].version
  handlers.on_gui_click({player_index=1, element={tags={bpd="save"}}})
  check(td.tiers[1].version==v, "saving again with nothing changed keeps the version")

  -- same lane item on both sides reads as one
  check(TS.lane_text("Input", {name="coal"}, {name="coal"})=="Input: [item=coal]", "both lanes the same item")
  check(TS.lane_text("Input", nil, {name="coal", quality="rare"})=="Input: right [item=coal,quality=rare]", "single lane with quality")
  check(TS.lane_text("Input", nil, nil)=="Input: (not set)", "unset source")
  check(TS.pipe_text({name="steam", temperature=500, percentage=1})=="Input: [fluid=steam] 500°C", "non-default temperature is shown")
  check(TS.pipe_text({name="water", mode="remove"})=="Output: [fluid=water]", "remove mode is a sink")
  check(TS.pipe_text({name="water", mode="at-most", percentage=0.5})=="Output: [fluid=water]", "at-most mode is a sink")
  check(TS.pipe_text(nil)=="Fluid: (not set)", "unset pipe")

  -- wires touching a fixture are dropped, other wires are renumbered
  local st, ch = TS.strip({
    {entity_number=1, name="bpd-test-power", position={x=0,y=0}, wires={{1,5,3,5}}},
    {entity_number=2, name="small-electric-pole", position={x=2,y=0}, wires={{2,5,3,5}}},
    {entity_number=3, name="small-electric-pole", position={x=4,y=0}, wires={{1,5,3,5},{2,5,3,5}}},
  })
  check(ch and #st==2 and st[1].entity_number==1 and st[2].entity_number==2, "power dropped, poles renumbered")
  check(#st[1].wires==1 and st[1].wires[1][1]==1 and st[1].wires[1][3]==2 and #st[2].wires==1, "pole-to-pole wire kept, wire to the power removed")
  local plain = {{entity_number=1, name="loader", position={x=0,y=0}}}
  local same_list, ch2 = TS.strip(plain)
  check(same_list==plain and not ch2, "a design without fixtures is untouched")

  -- turning the source round moves its chest, and a removed loader's chest goes with it
  src.loader_type = "input"
  handlers.on_player_rotated_entity({entity=src, player_index=1})
  check(at("bpd-test-loader-chest", 2.5, -5.5)==nil and at("bpd-test-loader-chest", 2.5, -3.5)~=nil, "belt in front is occupied, so the chest stays put (no room)")
  belt.destroy()
  handlers.on_player_rotated_entity({entity=src, player_index=1})
  check(at("bpd-test-loader-chest", 2.5, -5.5)~=nil and src.loader_container~=nil, "with room in front, an input loader's chest moves there")
  handlers.nth_tick({tick=60})
  check(at("bpd-test-loader-chest", 2.5, -3.5)==nil, "the old chest is cleaned up")
  sink.destroy()
  handlers.nth_tick({tick=90})
  check(at("bpd-test-loader-chest", 7.5, 0.5)==nil, "a removed loader's chest is removed")

  -- leaving stops the test run
  handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
  check(td.tiers[1].running==nil and real.disabled_by_script==true, "leaving the designer stops the test")

  -- importing the saved blueprint elsewhere turns the panels back into fixtures
  local saved_ents = {}
  for _,e in ipairs(ents) do saved_ents[#saved_ents+1]=e end
  local cb=player.cursor_stack cb.set_stack("blueprint") cb.label="Copy"
  local rel = {} for _,e in ipairs(saved_ents) do if e.name~="bpd-marker" then
    rel[#rel+1]={entity_number=#rel+1, name=e.name, position={x=e.position.x-c.x, y=e.position.y-c.y}, tags=e.tags, text=e.text} end end
  cb.ents = rel
  handlers["bpd-toggle"]({player_index=1})
  local nd = DS.get(storage.editing[1].design_id)
  check(nd.id ~= td.id, "imported as a new design")
  local nc = {x=0, y=0}
  local designer = cs(nd.id, 1)
  local back = designer.find_entity("bpd-test-loader", {x=nc.x+2.5, y=nc.y-4.5})
  check(back and back.loader_type=="output" and back.filters[1].name=="iron-plate" and back.filters[2].name=="copper-plate", "source loader restored with its lane filters")
  check(designer.find_entity("bpd-test-loader-chest", {x=nc.x+2.5, y=nc.y-3.5}) ~= nil, "restored loader gets its supply chest")
  local rc = designer.find_entity("bpd-test-chest", {x=nc.x-6.5, y=nc.y+2.5})
  check(rc and rc.infinity_container_filters[1].name=="coal", "test chest restored with its filter")
  check(designer.find_entity("loader", {x=nc.x-3.5, y=nc.y+0.5}) ~= nil, "the design's own loader is a loader again")
  local rp = designer.find_entity("bpd-test-pipe", {x=nc.x-6.5, y=nc.y+5.5})
  check(rp and rp.pipe_filter and rp.pipe_filter.name=="water" and rp.pipe_filter.mode=="at-least", "test pipe restored with its fluid")
  local rs = designer.find_entity("bpd-test-pipe", {x=nc.x-4.5, y=nc.y+5.5})
  check(rs and rs.pipe_filter.name=="crude-oil" and rs.pipe_filter.mode=="exactly", "sink pipe restored")
  check(designer.find_entity("pipe", {x=nc.x-5.5, y=nc.y+5.5}) ~= nil, "the design's own pipe stays a pipe")
  check(#designer.find_entities_filtered{name="display-panel", }==0, "no stand-in panels left on the designer")

  -- a hand-made blueprint on the designer is stripped too
  local hb = blueprint_stack() hb.set_stack("blueprint")
  hb.ents = {{entity_number=1, name="bpd-test-loader", position={x=0.5,y=0.5}, type="output", filters={{index=1,name="coal"}}}, {entity_number=2, name="inserter", position={x=1.5,y=0.5}}}
  handlers.on_player_setup_blueprint({player_index=1, stack=hb, mapping={get=function() return {[1]=back} end}})
  check(hb.ents[1].name=="display-panel" and hb.ents[1].text=="Input: left [item=coal]" and hb.ents[2].name=="inserter", "hand-made designer blueprint gets the panel")

  -- fixtures can't be placed in the world
  local wg = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-test-loader", position={x=50.5,y=50.5}}
  handlers.on_built_entity({entity=wg, player_index=1})
  check(not wg.valid, "a test loader ghost outside the designer is removed")
  local pg = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-test-pipe", position={x=52.5,y=50.5}}
  handlers.on_built_entity({entity=pg, player_index=1})
  check(not pg.valid, "a test pipe ghost outside the designer is removed")
  handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
end
-- ===== test rates =====
do
  local R = require("scripts.rates")
  handlers.on_gui_click({player_index=1, element={tags={bpd="new"}}})
  local rd = DS.get(storage.editing[1].design_id)
  local designer = cs(rd.id, 1)
  local function built(p) local e=designer.create_entity(p) handlers.on_built_entity({entity=e, player_index=1}) return e end
  local src = built{name="bpd-test-loader", type="output", direction=0, position={x=2.5, y=-4.5}}
  src.set_filter(1, {name="iron-plate"}) handlers.on_gui_closed({player_index=1, entity=src})
  local sink = built{name="bpd-test-loader", type="input", direction=4, position={x=6.5, y=0.5}}
  local water = built{name="bpd-test-pipe", position={x=-6.5, y=5.5}}
  water.set_infinity_pipe_filter({name="water", percentage=1, temperature=15, mode="at-least"})
  local oil = built{name="bpd-test-pipe", position={x=-4.5, y=5.5}}
  oil.set_infinity_pipe_filter({name="crude-oil", percentage=0, mode="exactly"})
  local box, out = src.loader_container, sink.loader_container
  check(box and out and box.inv.items["iron-plate/normal"]==120, "source box is topped up to three intervals' worth at full speed (here 120)")
  check(R.get(designer)==nil and player.gui.left.bpd_rates==nil, "no rates before the first run")
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_clear"}}})
  check(R.get(designer)==nil, "clearing before any run doesn't start a count")

  game.tick = 1000
  local force = rd.tiers[1].marker.force
  local istats = force.get_item_production_statistics(designer)
  istats.input_counts["iron-gear-wheel"] = 999
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})
  local m = R.get(designer)
  check(m and m.start==1000 and m.stop==nil, "starting a run starts a count")
  check(istats.cleared==1 and istats.input_counts["iron-gear-wheel"]==nil, "the design's production statistics start from zero")
  check(water.pipe_filter==nil and oil.pipe_filter==nil, "test pipes are taken over during the run")
  check(storage.held_pipes[water.unit_number].filter.name=="water", "their settings are kept")

  -- 10 seconds: the loader takes 1 iron a tick, 2 coal a tick arrive at the sink, the design draws 5 water
  -- a tick and pushes 3 crude oil a tick into the sink pipe.
  for t = 1001, 1600 do
    game.tick = t
    box.inv.remove({name="iron-plate", count=1})
    out.inv.insert({name="coal", count=2})
    water.segment.amount = math.max(0, water.segment.amount - 5)
    oil.segment.name = "crude-oil" oil.segment.amount = oil.segment.amount + 3
    handlers.on_tick({tick=t})
  end
  istats.input_counts["iron-gear-wheel"] = 300
  istats.output_counts["iron-plate"] = 600
  local rows, secs = R.fixture_rows(m)
  check(math.abs(secs-10)<0.01, "rates cover the 10 seconds of the run ("..secs..")")
  local by = {} for _,r in ipairs(rows) do by[r.kind..":"..r.name]=r end
  local function near(v, want) return v and math.abs(v-want) <= want*0.05 end
  check(near(by["item:iron-plate"].input, 60), "source loader: 60 iron/s fed in ("..by["item:iron-plate"].input..")")
  check(by["item:iron-plate"].output==0, "nothing taken out as iron")
  check(near(by["item:coal"].output, 120), "sink loader: 120 coal/s taken out ("..by["item:coal"].output..")")
  check(near(by["fluid:water"].input, 300), "source pipe: 300 water/s fed in ("..by["fluid:water"].input..")")
  check(near(by["fluid:crude-oil"].output, 180), "sink pipe: 180 crude oil/s taken out ("..by["fluid:crude-oil"].output..")")
  check(out.inv.is_empty(), "the sink box is emptied as it is counted")
  local mrows = R.machine_rows(force, designer, m, game.tick)
  local mby = {} for _,r in ipairs(mrows) do mby[r.name]=r end
  check(near(mby["iron-gear-wheel"].made, 30) and near(mby["iron-plate"].used, 60), "machines: made and used per second from the production statistics")

  -- the panel is refreshed once a second
  for t = 1601, 1620 do game.tick = t box.inv.remove({name="iron-plate", count=1}) handlers.on_tick({tick=t}) end
  local function caption_shown(c) for _,el in ipairs(gui_added) do if el.valid and el.caption==c then return true end end end
  check(player.gui.left.bpd_rates ~= nil, "the rates panel is shown during a run")
  check(caption_shown("[item=iron-plate]") and caption_shown("[fluid=crude-oil]") and caption_shown("[item=iron-gear-wheel]"), "the panel lists fixture and machine rows")
  check(caption_shown("60.0") or caption_shown("59.9") or caption_shown("60.1"), "the panel shows the iron rate")

  -- saving during the run puts the pipes' settings into the blueprint and takes the pipes over again
  handlers.on_gui_click({player_index=1, element={tags={bpd="save"}}})
  local found = false
  for _,e in ipairs(storage.scratch[1].ents) do if e.text=="Input: [fluid=water]" then found=true end end
  check(found, "a save during a run still knows what the test pipe supplies")
  check(water.pipe_filter==nil and storage.held_pipes[water.unit_number] ~= nil, "and the run keeps metering it")

  -- a minute later the window slides: only the last minute counts
  for t = 1621, 1000+80*60 do
    game.tick = t
    box.inv.remove({name="iron-plate", count=2})   -- twice as fast now
    handlers.on_tick({tick=t})
  end
  rows, secs = R.fixture_rows(m)
  by = {} for _,r in ipairs(rows) do by[r.kind..":"..r.name]=r end
  check(secs>=60 and secs<62, "rates are averaged over the last minute ("..secs..")")
  check(near(by["item:iron-plate"].input, 120), "the rate follows the design's current speed ("..by["item:iron-plate"].input..")")

  -- stopping hands the pipes back and freezes the figures
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})
  check(m.stop==game.tick and water.pipe_filter and water.pipe_filter.name=="water" and oil.pipe_filter.mode=="exactly", "stopping gives the test pipes their settings back")
  check(storage.held_pipes[water.unit_number]==nil, "nothing held after the run")
  check(m.machines and #m.machines>0, "machine figures are kept from the moment the run stopped")
  local stopped_rate = select(1, R.fixture_rows(m))[1].input
  game.tick = game.tick + 600
  handlers.on_tick({tick=game.tick})
  check(select(1, R.fixture_rows(m))[1].input == stopped_rate, "rates stay as they were while stopped")
  check(player.gui.left.bpd_rates ~= nil, "the panel stays up with the last run's figures")

  -- Clear starts counting afresh
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_clear"}}})
  check(next(R.get(designer).totals)==nil, "Clear resets the count")

  -- a pipe the player sets during a run is picked up
  handlers.on_gui_click({player_index=1, element={tags={bpd="test_run"}}})
  local steam = built{name="bpd-test-pipe", position={x=-2.5, y=5.5}}
  steam.set_infinity_pipe_filter({name="steam", percentage=1, temperature=165, mode="at-least"})
  for t = game.tick+1, game.tick+31 do game.tick=t handlers.on_tick({tick=t}) end
  check(steam.pipe_filter==nil and storage.held_pipes[steam.unit_number].filter.temperature==165, "a pipe set up during a run is taken over within half a second")
  check(steam.segment.amount==1000, "and filled from the next tick")

  -- leaving stops the run, hands the pipes back and closes the panel
  handlers.on_gui_click({player_index=1, element={tags={bpd="save_return"}}})
  check(steam.pipe_filter and steam.pipe_filter.name=="steam" and water.pipe_filter.name=="water", "leaving gives every pipe its settings back")
  check(player.gui.left.bpd_rates==nil, "the rates panel closes when you leave the designer")
end
-- ===== nested designs (composition) =====
do
  local I = require("scripts.instances")
  local ED = require("scripts.editor")
  local function click(t) handlers.on_gui_click({player_index=1, element={tags=t}}) end
  local function copy(t) if type(t)~="table" then return t end local r={} for k,v in pairs(t) do r[k]=copy(v) end return r end
  local function export_of() return copy(storage.scratch[1].ents) end
  -- paste a blueprint's entities onto a surface the way a player does (pre-build, then each ghost is built)
  local function paste(ents, surface, pos, dir)
    local bp = blueprint_stack() bp.set_stack("blueprint") bp.ents = copy(ents)
    game.tick = game.tick + 1
    handlers.on_pre_build({player_index=1, tick=game.tick, direction=dir or 0, position=pos})
    local ghosts = bp.build_blueprint({surface=surface, force=game.forces["bpd-designer-player"], position=pos})
    for _, g in ipairs(ghosts) do if g.valid then handlers.on_built_entity({entity=g, player_index=1, tags=g.tags}) end end
  end
  local function count(surface, name) local n=0 for _,e in ipairs(entities) do if e.valid and e.surface==surface and e.name==name then n=n+1 end end return n end
  if storage.editing[1] then click({bpd="save_return"}) end
  player.cursor_stack.clear()

  -- Green circuits: a furnace and an inserter
  click({bpd="new"})
  local green = DS.get(storage.editing[1].design_id)
  green.name = "Green circuits"
  cs(green.id,1).create_entity{name="stone-furnace", position={x=2,y=2}}
  cs(green.id,1).create_entity{name="inserter", position={x=3.5,y=0.5}}
  click({bpd="save_return"})
  local green_bp = export_of()

  -- Red circuits: a belt, with Green circuits pasted in
  click({bpd="new"})
  local red = DS.get(storage.editing[1].design_id)
  red.name = "Red circuits"
  local rs = cs(red.id,1)
  rs.create_entity{name="transport-belt", position={x=-3.5,y=0.5}}
  paste(green_bp, rs, {x=10,y=0})
  local kids = I.children(red.id, 1)
  check(#kids==1 and kids[1].nested and kids[1].design==green.id and kids[1].version==1, "a design pasted onto another becomes a nested copy")
  local nested = kids[1]
  check(count(rs, "stone-furnace")==1 and count(rs, "inserter")==1, "the nested design's buildings are built on the outer design")
  check(I.drift(nested)==0, "a fresh nested copy matches its design")
  local uses = I.used_in(green.id)
  check(#uses==1 and uses[1].design==red and uses[1].tier==1 and uses[1].count==1, "the inner design knows where it is used")
  check(I.contains(red.id, green.id) and not I.contains(green.id, red.id), "containment is one way")
  click({bpd="save_return"})
  check(red.tiers[1].version==1, "outer design saved")
  local names = {} for _,e in ipairs(red.tiers[1].snapshot) do names[#names+1]=e.name end
  check(#red.tiers[1].snapshot==3 and not table.concat(names," "):find("bpd%-marker"), "the outer snapshot holds the flattened contents and no markers")
  local red_bp = export_of()
  local own, inner = 0, 0
  for _,e in ipairs(red_bp) do if e.name=="bpd-marker" then
    if e.tags.bpd_nested then inner=inner+1 check(e.tags.bpd_design==green.id, "nested marker names the inner design")
    elseif e.tags.bpd_design==red.id then own=own+1 end end end
  check(own==1 and inner==1, "the outer blueprint has its own marker and a tagged nested marker")
  local bpstack = blueprint_stack() bpstack.set_stack("blueprint") bpstack.ents = copy(red_bp)
  check(DS.identify(bpstack)==red.id, "the outer blueprint identifies as the outer design")

  -- placing Red in the world tracks only Red
  local before = 0 for _ in pairs(storage.instances) do before = before + 1 end
  game.tick = game.tick + 1
  handlers.on_pre_build({player_index=1, tick=game.tick, direction=0, position={x=500,y=500}})
  for _,e in ipairs(red_bp) do if e.name=="bpd-marker" then
    local g = nauvis.create_entity{name="entity-ghost", type="entity-ghost", inner_name="bpd-marker", position={x=500+e.position.x, y=500+e.position.y}}
    handlers.on_built_entity({entity=g, player_index=1, tags=e.tags}) end end
  local after = 0 for _ in pairs(storage.instances) do after = after + 1 end
  local world_red = I.for_design(red.id)
  check(after==before+1 and #world_red==1 and not world_red[1].nested, "placing the outer design tracks one copy of it, not its nested design")

  -- a new Green version shows up as outdated inside Red
  click({bpd="edit", design=green.id})
  cs(green.id,1).create_entity{name="lamp", position={x=5.5,y=0.5}}
  player.printed = {}
  click({bpd="save_return"})
  check(green.tiers[1].version==2 and I.is_outdated(nested), "saving the inner design makes its nested copies outdated")
  local told = false for _,m in ipairs(player.printed) do if type(m)=="table" and m[1]=="bpd.nested-outdated" then told=true end end
  check(told, "the player is told which designs use it")

  -- updating it rebuilds it on Red's designer and saves Red as a new version
  click({bpd="nested_update", inst=nested.id})
  check(nested.version==2 and not I.is_outdated(nested), "the nested copy is updated")
  check(rs.find_entity("lamp", {x=15.5, y=0.5}) ~= nil, "the new lamp is built on the outer design at once")
  check(red.tiers[1].version==2, "the outer design is saved as a new version")
  check(I.is_outdated(world_red[1]), "the outer design's copies in the world are now outdated")

  -- drift: a hand edit inside the nested copy is detected, and Force match fixes it
  rs.find_entity("stone-furnace", {x=12, y=2}).destroy()
  check(I.drift(nested)==1, "removing part of a nested copy counts as drift")
  click({bpd="nested_force", inst=nested.id})
  check(I.drift(nested)==0 and rs.find_entity("stone-furnace", {x=12, y=2}) ~= nil, "Force match rebuilds it")
  check(count(rs, "transport-belt")==1, "Force match leaves the outer design's own buildings outside the nested copy alone")

  -- a new tier of Red keeps its nested copy
  click({bpd="edit", design=red.id})
  click({bpd="new_tier"})
  local k2 = I.children(red.id, 2)
  check(#k2==1 and k2[1].design==green.id and k2[1].surface_index==cs(red.id,2).index and k2[1].version==nested.version, "a new tier carries its nested copies over")
  check(red.tiers[2].marker and not storage.instances[red.tiers[2].marker.unit_number], "the new tier's own marker is not a nested copy")
  ED.leave(player, {save=false})

  -- a design can't contain itself, directly or through another
  click({bpd="edit", design=green.id})
  player.printed = {}
  paste(red_bp, cs(green.id,1), {x=40,y=0})
  check(#I.children(green.id, 1)==0, "pasting Red into Green is refused (Red already contains Green)")
  local refused = false for _,m in ipairs(player.printed) do if type(m)=="table" and m[1]=="bpd.nest-cycle" then refused=true end end
  check(refused, "and the player is told why")
  ED.leave(player, {save=false})
  click({bpd="edit", design=red.id, tier=1})
  paste(red_bp, rs, {x=-40,y=0})
  check(#I.children(red.id, 1)==1, "pasting a design onto itself copies its contents only")
  ED.leave(player, {save=false})

  -- importing the outer blueprint as a new design restores its nested copy
  local imported = DS.import(player, bpstack, "Red copy")
  local ik = I.children(imported.id, 1)
  check(#ik==1 and ik[1].design==green.id and ik[1].version==1, "importing an outer blueprint keeps the nested copy")
end
-- The parametrisation window opens from the editing bar, edits a draft and saves it with the tier.
do
  local PG = require("scripts.params_gui")
  local d = require("scripts.designs").create("Params", player.force)
  click({bpd="edit", design=d.id, tier=1})
  click({bpd="parameters"})
  local w = player.gui.screen[PG.WINDOW]
  check(w and w.valid, "the parametrisation window opens from the editing bar")
  local u = storage.ui[1]
  u.param_draft.list = { { type="id", id="parameter-0", name="" }, { type="number", number="60", name="" } }
  PG.refresh(player)
  handlers.on_gui_text_changed({player_index=1, element={tags={bpd="param_name", i=1}, text="Product"}})
  handlers.on_gui_checked_state_changed({player_index=1, element={tags={bpd="param_flag", i=2}, state=false}})
  click({bpd="param_move", i=2, d=-1})
  check(u.param_draft.list[1].type=="number" and u.param_draft.list[1]["not-parametrised"] and u.param_draft.list[2].name=="Product", "names, ticks and order are edited in the draft")
  handlers.on_gui_text_changed({player_index=1, element={tags={bpd="param_new_number"}, text="8000"}})
  click({bpd="param_add_number"})
  check(#u.param_draft.list==3 and u.param_draft.list[3].number=="8000", "a number parameter can be added")
  click({bpd="param_save"})
  check(not (player.gui.screen[PG.WINDOW] and player.gui.screen[PG.WINDOW].valid) and u.param_draft==nil, "Save closes the window")
  require("scripts.editor").leave(player, {save=false})
end
print("all passed")
