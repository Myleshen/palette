import Foundation

/// Built-in template content for every generated target. User copies live in
/// `~/.config/palette/templates/`; these are the seeds and fallback.
enum ThemingBuiltinTemplates {
    static let kitty = #"""
background            {{background}}
foreground            {{foreground}}
cursor                {{cursor}}
cursor_text_color     {{cursor_text}}
selection_background  {{selection_background}}
selection_foreground  {{selection_foreground}}
color0              {{ansi0}}
color1              {{ansi1}}
color2              {{ansi2}}
color3              {{ansi3}}
color4              {{ansi4}}
color5              {{ansi5}}
color6              {{ansi6}}
color7              {{ansi7}}
color8              {{ansi8}}
color9              {{ansi9}}
color10              {{ansi10}}
color11              {{ansi11}}
color12              {{ansi12}}
color13              {{ansi13}}
color14              {{ansi14}}
color15              {{ansi15}}
"""#

    static let ghostty = #"""
background = {{background}}
foreground = {{foreground}}
cursor-color = {{cursor}}
cursor-text = {{cursor_text}}
selection-background = {{selection_background}}
selection-foreground = {{selection_foreground}}
palette = 0={{ansi0}}
palette = 1={{ansi1}}
palette = 2={{ansi2}}
palette = 3={{ansi3}}
palette = 4={{ansi4}}
palette = 5={{ansi5}}
palette = 6={{ansi6}}
palette = 7={{ansi7}}
palette = 8={{ansi8}}
palette = 9={{ansi9}}
palette = 10={{ansi10}}
palette = 11={{ansi11}}
palette = 12={{ansi12}}
palette = 13={{ansi13}}
palette = 14={{ansi14}}
palette = 15={{ansi15}}
"""#

    static let zellij = #"""
themes {
    palette {
        fg "{{foreground}}"
        bg "{{background}}"
        black "{{ansi0}}"
        red "{{ansi1}}"
        green "{{ansi2}}"
        yellow "{{ansi3}}"
        blue "{{ansi4}}"
        magenta "{{ansi5}}"
        cyan "{{ansi6}}"
        white "{{ansi7}}"
        orange "{{ansi3}}"
        gray "{{muted}}"
{{zellij_roles}}
    }
}
"""#

    static let nvim = #"""
local p = {
  bg = "{{background}}", fg = "{{foreground}}",
  surface = "{{surface}}", elevated = "{{elevated}}",
  border = "{{border}}", muted = "{{muted}}",
  cursor = "{{cursor}}", cursorText = "{{cursor_text}}",
  selection = "{{selection_background}}", selectionFg = "{{selection_foreground}}",
  searchFg = "{{chip_text_ansi3}}", searchBg = "{{ansi3}}",
  red = "{{ansi1}}", green = "{{ansi2}}",
  yellow = "{{ansi3}}", blue = "{{ansi4}}",
  magenta = "{{ansi5}}", cyan = "{{ansi6}}",
  ansi = { "{{ansi0}}", "{{ansi1}}", "{{ansi2}}", "{{ansi3}}", "{{ansi4}}", "{{ansi5}}", "{{ansi6}}", "{{ansi7}}", "{{ansi8}}", "{{ansi9}}", "{{ansi10}}", "{{ansi11}}", "{{ansi12}}", "{{ansi13}}", "{{ansi14}}", "{{ansi15}}" },
}

local groups = {
{{nvim_highlights}}
}

-- Groups Palette does not paint would keep the colorscheme it
-- replaced; point them at painted groups instead.
local links = {
{{nvim_links}}
}

-- Global so a reload swaps in the newest palette instead of leaving
-- the previous file's autocmd painting old colours.
_G.palette_theme_token = _G.palette_theme_token or 0

-- The whole table on every pass: a pass is atomic, never a mixed state.
_G.palette_theme_apply = function()
  for group, colors in pairs(groups) do
    vim.api.nvim_set_hl(0, group, colors)
  end
  for _, link in ipairs(links) do
    vim.api.nvim_set_hl(0, link[1], { link = link[2] })
  end
  _G.palette_theme_snap()
end


-- Plugins define their own groups with the previous colorscheme's
-- colours. Snap any group's fg/bg to the nearest palette colour so the
-- editor stays one palette without naming every plugin here.
local function palette_rgb(value)
  return math.floor(value / 65536) % 256, math.floor(value / 256) % 256, value % 256
end
-- Every colour Palette defines counts as a palette colour, not just the
-- sixteen ANSI slots: Normal, Comment and Visual use roles (bg, muted,
-- selection) that must survive the snap untouched.
local palette_colours = {}
for _, hex in pairs(p) do
  if type(hex) == "string" and hex:byte(1) == 35 and hex:sub(2):match("^%x%x%x%x%x%x$") then
    table.insert(palette_colours, hex)
  end
end
for _, hex in ipairs(p.ansi) do
  table.insert(palette_colours, hex)
end
local function palette_nearest(value)
  local r, g, b = palette_rgb(value)
  local best, bestDistance = value, math.huge
  for _, hex in ipairs(palette_colours) do
    local candidate = tonumber(hex:sub(2), 16)
    local pr, pg, pb = palette_rgb(candidate)
    local distance = (r - pr) ^ 2 + (g - pg) ^ 2 + (b - pb) ^ 2
    if distance < bestDistance then
      bestDistance = distance
      best = candidate
    end
  end
  return best
end
_G.palette_theme_snap = function()
  local allowed = {}
  for _, hex in ipairs(palette_colours) do allowed[tonumber(hex:sub(2), 16)] = true end
  for name, hl in pairs(vim.api.nvim_get_hl(0, {})) do
    if not hl.link then
      local update = {}
      for _, key in ipairs({ "fg", "bg" }) do
        local value = hl[key]
        if type(value) == "number" and not allowed[value] then
          update[key] = palette_nearest(value)
        end
      end
      if next(update) then
        update.fg = update.fg or hl.fg
        update.bg = update.bg or hl.bg
        vim.api.nvim_set_hl(0, name, update)
      end
    end
  end
end

-- Apply now, then again next tick: plugins that paint from their own
-- autocmd or vim.schedule() run after us and would otherwise win.
-- A newer trigger bumps the token and cancels the pending pass, so a
-- burst of events settles on exactly one extra apply.
_G.palette_theme_run = function()
  _G.palette_theme_apply()
  _G.palette_theme_token = _G.palette_theme_token + 1
  local token = _G.palette_theme_token
  vim.defer_fn(function()
    if token == _G.palette_theme_token then _G.palette_theme_apply() end
  end, 120)
end

-- A reload re-runs this file for new colours; it must not register
-- a second watcher or autocmd. It runs both passes like a trigger.
local reloading = _G.palette_theme_reloading

_G.palette_theme_run()
vim.g.colors_name = "palette"

if not reloading then
  -- Lazy and plugin colorschemes load after init.lua, so re-apply.
  vim.api.nvim_create_augroup("PaletteTheme", { clear = true })
  vim.api.nvim_create_autocmd({ "VimEnter", "ColorScheme", "UIEnter" }, {
    group = "PaletteTheme",
    callback = function() _G.palette_theme_run() end,
  })

  -- Palette rewrites this file on every theme or wallpaper change.
  -- The writes are atomic (a new inode), so watch the directory.
  if not _G.palette_theme_watching then
    _G.palette_theme_watching = true
    local uv = vim.uv or vim.loop
    local source = debug.getinfo(1, "S").source
    local file = vim.fn.fnamemodify(
      source:sub(1, 1) == "@" and source:sub(2)
        or vim.fn.expand("~/.config/palette/theme/nvim.lua"),
      ":p")
    local dir = vim.fn.fnamemodify(file, ":h")
    local base = vim.fn.fnamemodify(file, ":t")
    local timer, handle = uv.new_timer(), uv.new_fs_event()
    local busy = false
    local function reload()
      if busy then return end
      busy = true
      _G.palette_theme_reloading = true
      local ok, err = pcall(dofile, file)
      _G.palette_theme_reloading = false
      busy = false
      if not ok then
        vim.notify("Palette theme reload failed: " .. tostring(err), vim.log.levels.WARN)
      end
    end
    handle:start(dir, {}, function(err, name)
      if err or name ~= base then return end
      timer:stop()
      timer:start(200, 0, vim.schedule_wrap(reload))
    end)
    vim.api.nvim_create_augroup("PaletteThemeWatch", { clear = true })
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = "PaletteThemeWatch",
      once = true,
      callback = function()
        timer:stop()
        timer:close()
        handle:stop()
        handle:close()
      end,
    })
  end
end
"""#

    static let fish = #"""
set -g fish_color_normal {{foreground}}
set -g fish_color_command {{ansi4}}
set -g fish_color_param {{ansi6}}
set -g fish_color_string {{ansi2}}
set -g fish_color_variable {{ansi5}}
set -g fish_color_error {{ansi1}}
set -g fish_color_comment {{muted}}
set -g fish_color_keyword {{ansi5}}
set -g fish_color_operator {{ansi4}}
set -g fish_color_escape {{ansi6}}
set -g fish_color_cwd {{ansi4}}
set -g fish_color_git {{ansi2}}
set -g fish_color_selection --background={{selection_background}}
set -g fish_color_search_match {{selection_foreground}} --background={{selection_background}}
set -g fish_color_autosuggestion {{muted}}
"""#

    static let zsh = #"""
export CLICOLOR=1
export LSCOLORS="exgxfxdxbxdxdxfxcxdxcx"
export LS_COLORS="di=01;34:ln=01;36:so=01;35:pi=01;33:ex=01;31"
"""#

    static let bat = #"""
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>name</key>
  <string>Palette</string>
  <key>colors</key>
  <dict>
    <key>background</key>
    <string>{{background}}</string>
    <key>foreground</key>
    <string>{{foreground}}</string>
    <key>cursor</key>
    <string>{{cursor}}</string>
    <key>selectionBackground</key>
    <string>{{selection_background}}</string>
    <key>selectionForeground</key>
    <string>{{selection_foreground}}</string>
  </dict>
  <key>settings</key>
  <array>
    <dict>
      <key>name</key>
      <string>Comment</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{muted}}</string>
      </dict>
    </dict>
    <dict>
      <key>name</key>
      <string>String</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{ansi2}}</string>
      </dict>
    </dict>
    <dict>
      <key>name</key>
      <string>Number</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{ansi3}}</string>
      </dict>
    </dict>
    <dict>
      <key>name</key>
      <string>Built-in constant</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{ansi5}}</string>
      </dict>
    </dict>
    <dict>
      <key>name</key>
      <string>Function</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{ansi4}}</string>
      </dict>
    </dict>
    <dict>
      <key>name</key>
      <string>Keyword</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{ansi5}}</string>
      </dict>
    </dict>
    <dict>
      <key>name</key>
      <string>Type</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{ansi6}}</string>
      </dict>
    </dict>
    <dict>
      <key>name</key>
      <string>Variable</string>
      <key>settings</key>
      <dict>
        <key>foreground</key>
        <string>{{ansi1}}</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
"""#

    static let delta = #"""
[delta]
    minus-style = syntax "{{background}}"
    minus-emph-style = normal "{{chip_text_ansi1}}" "{{ansi1}}"
    plus-style = syntax "{{background}}"
    plus-emph-style = normal "{{chip_text_ansi2}}" "{{ansi2}}"
    line-numbers-minus-style = "{{ansi1}}"
    line-numbers-plus-style = "{{ansi2}}"
    line-numbers-zero-style = "{{muted}}"
    file-style = "{{ansi4}}" bold
    file-decoration-style = "{{ansi4}}" ul
    hunk-header-style = file line-number syntax
    hunk-header-decoration-style = "{{border}}" box
    commit-decoration-style = "{{ansi3}}" bold box ul
    commit-style = "{{ansi5}}" bold
    minus-empty-line-marker-style = "{{muted}}"
    plus-empty-line-marker-style = "{{muted}}"
"""#

    static let btop = #"""
theme[main_bg]="{{background}}"
theme[main_fg]="{{foreground}}"
theme[title]="{{foreground}}"
theme[hi_fg]="{{cursor}}"
theme[selected_bg]="{{selection_background}}"
theme[selected_fg]="{{selection_foreground}}"
theme[inactive_fg]="{{muted}}"
theme[proc_misc]="{{ansi6}}"
theme[cpu_box]="{{ansi4}}"
theme[mem_box]="{{ansi2}}"
theme[net_box]="{{ansi5}}"
theme[proc_box]="{{ansi1}}"
theme[div_line]="{{border}}"
theme[temp_start]="{{ansi2}}"
theme[temp_mid]="{{ansi3}}"
theme[temp_end]="{{ansi1}}"
theme[cpu_start]="{{ansi2}}"
theme[cpu_mid]="{{ansi3}}"
theme[cpu_end]="{{ansi1}}"
theme[free_start]="{{ansi4}}"
theme[free_mid]="{{ansi6}}"
theme[free_end]="{{ansi2}}"
theme[cached_start]="{{ansi5}}"
theme[cached_mid]="{{ansi4}}"
theme[cached_end]="{{ansi6}}"
theme[available_start]="{{ansi4}}"
theme[available_mid]="{{ansi6}}"
theme[available_end]="{{ansi2}}"
theme[used_start]="{{ansi1}}"
theme[used_mid]="{{ansi3}}"
theme[used_end]="{{ansi1}}"
theme[download_start]="{{ansi4}}"
theme[download_mid]="{{ansi6}}"
theme[download_end]="{{ansi2}}"
theme[upload_start]="{{ansi5}}"
theme[upload_mid]="{{ansi4}}"
theme[upload_end]="{{ansi1}}"
theme[graph_text]="{{muted}}"
theme[meter_bg]="{{border}}"
"""#

    static let yazi = #"""
[mgr]
cwd = { fg = "{{ansi4}}" }
find_keyword = { fg = "{{ansi3}}", bold = true }
border_style = { fg = "{{border}}" }

[indicator]
current = { fg = "{{selection_foreground}}", bg = "{{selection_background}}" }

[mode]
normal_main = { fg = "{{chip_text_ansi4}}", bg = "{{ansi4}}", bold = true }
select_main = { fg = "{{chip_text_ansi3}}", bg = "{{ansi3}}", bold = true }
unset_main = { fg = "{{chip_text_muted}}", bg = "{{muted}}", bold = true }

[status]
progress_label = { fg = "{{foreground}}" }

[which]
cand = { fg = "{{ansi6}}" }
desc = { fg = "{{muted}}" }

[filetype]
rules = [
  { mime = "**/image/*", fg = "{{ansi5}}" },
  { mime = "**/{audio,video}/*", fg = "{{ansi1}}" },
  { mime = "**/application/{zip,rar,7z*,tar,gzip,xz,zstd}", fg = "{{ansi3}}" },
]
"""#

    static func template(for target: ThemingTarget) -> String? {
        switch target {
        case .kitty: return kitty
        case .ghostty: return ghostty
        case .zellij: return zellij
        case .nvim: return nvim
        case .fish: return fish
        case .zsh: return zsh
        case .bat: return bat
        case .delta: return delta
        case .btop: return btop
        case .yazi: return yazi
        case .starship, .vscode, .zed: return nil
        }
    }
}
