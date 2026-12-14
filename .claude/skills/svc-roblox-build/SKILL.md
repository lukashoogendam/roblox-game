---
name: svc-roblox-build
description: House rules for building in this Roblox club-map project — rebuilding the map, adding game modes, adding 3D models, Studio etiquette, privacy and commit rules. Use before any change to src/ or to the place in Studio.
---

# Building in this project

## Layout (Rojo 7, `rojo serve` syncs live into Studio)
- `src/build` → ServerStorage.Build: edit-time map builders, orchestrated by `MapBuilder.luau`.
- `src/server` → ServerScriptService.Server, `src/client` → StarterPlayerScripts.Client, `src/shared` → ReplicatedStorage.Shared.
- `src/build/Personal.luau` is gitignored, server-only private data (codes, names, host ids). Never commit it, never replicate it to clients.
- Coordinates: local metres (+x east, +y north). World X = x*3, world Z = -y*3 (3 studs = 1 m).

## Rebuild the map (Studio must be in Edit mode, ~16 s)
Run with `mcp__roblox-studio__run_code`:
```lua
-- Studio caches required modules: clone Build, and swap fresh clones of the Shared modules in for the build
-- (builders require ReplicatedStorage.Shared.*), then put the Rojo-tracked originals back.
local src = game.ServerStorage.Build
local tmp = src:Clone(); tmp.Name = "BuildTmp"; tmp.Parent = game.ServerStorage
local shared = game.ReplicatedStorage.Shared
local park = Instance.new("Folder"); park.Name = "SharedOriginals"; park.Parent = game.ServerStorage
local swapped = {}
for _, m in shared:GetChildren() do
	local copy = m:Clone(); m.Parent = park; copy.Parent = shared
	table.insert(swapped, { m, copy })
end
local ok, res = pcall(function()
	return require(tmp.MapBuilder).Build(require(tmp.ClubData), { bag = require(tmp.BagData), personal = require(tmp.Personal) })
end)
for _, pair in swapped do pair[2]:Destroy(); pair[1].Parent = shared end
park:Destroy(); tmp:Destroy()
print(ok and string.sub(res, 1, 300) or ("ERROR: " .. tostring(res)))
```
The call takes ~20 s and can drop the MCP connection; if it errors, wait and check that `ServerStorage.BuildTmp` and `SharedOriginals` are gone and `Shared` has no duplicates.

## Game modes
Drop a module in `src/server/Modes/`; it auto-registers. Contract and `ctx` API are in the header of `src/server/Modes/init.luau`. Set the player attribute `ModePauseExtras` on participants to pause presents/obby/vehicles. Coins: `Economy.add/get/spend`. All text Dutch and kid-friendly; UI in SVC red #C8102E, white, dark navy, rounded corners, tweens.

## 3D models
Meshes can't live in git. Store them in the place under `ServerStorage.Assets` (props under `Assets.Props`), clone them from builders with a fallback to the blocky procedural version. Strip every script from Creator Store models. Only text prompts to AI generation — never the owner's photos. Save the place (`save_place`) after adding assets.

## Studio etiquette
- Check `mcp__roblox-studio-builtin__get_studio_state` before any Studio action (the old `get_studio_mode` can be wrong).
- Never stop a play session you didn't start; wait and retry. Keep own play tests short.
- Quick checks only — the owner does the real playtesting.

## Before committing
- `export PATH="$HOME/.rokit/bin:$PATH" && selene src && stylua src` → 0 errors.
- The repo is public: no personal names, codes or account details in any committed file. Never stage `assets/` or `Personal.luau`; `git add` your own files by path.
- Never `pkill -f` with a plain pattern.
