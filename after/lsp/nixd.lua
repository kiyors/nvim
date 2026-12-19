---@brief
---
--- https://github.com/nix-community/nixd
---
--- Nix language server, based on nix libraries.
---
--- If you are using Nix with Flakes support, run `nix profile install github:nix-community/nixd` to install.
--- Check the repository README for more information.
local dotfiles = vim.fs.normalize(vim.env.HOME .. "/dotfiles")
local host = vim.fn.hostname():gsub("%..*$", "")
local user = vim.env.USER or "gaurav"
local is_darwin = vim.uv.os_uname().sysname == "Darwin"

local function nix_string(s)
  return string.format("%q", s)
end

local function flake_uri(root)
  if vim.uv.fs_stat(root .. "/.git") then
    return "git+file://" .. root
  end
  return "path:" .. root
end

local function nixpkgs_expr(root)
  if root and vim.uv.fs_stat(root .. "/flake.nix") then
    return string.format(
      [[let
  flake = builtins.getFlake %s;
  inputs = flake.inputs or { };
  overlays =
    if inputs ? crucible && (inputs.crucible.overlays or { }) ? default
    then [ inputs.crucible.overlays.default ]
    else [ ];
in
if inputs ? nixpkgs
then import inputs.nixpkgs { inherit overlays; }
else import <nixpkgs> { }]],
      nix_string(flake_uri(root))
    )
  end
  return "import <nixpkgs> { }"
end

local function dotfiles_options(root)
  local flake = "(builtins.getFlake " .. nix_string(flake_uri(root)) .. ")"
  local options = {
    ["home-manager"] = {
      expr = string.format('%s.homeConfigurations."%s@%s".options', flake, user, host),
    },
  }
  if is_darwin then
    options.darwin = {
      expr = string.format("%s.darwinConfigurations.%s.options", flake, host),
    }
  else
    options.nixos = {
      expr = string.format("%s.nixosConfigurations.%s.options", flake, host),
    }
  end
  return options
end

local function project_options(root)
  if not root or not vim.uv.fs_stat(root .. "/flake.nix") then
    return nil
  end
  local flake = "(builtins.getFlake " .. nix_string(flake_uri(root)) .. ")"
  return {
    crucible = {
      expr = string.format(
        [[let
  inputs = %s.inputs or { };
  lib = inputs.crucible.lib.${builtins.currentSystem} or { };
in
lib.options or { }]],
        flake
      ),
    },
  }
end

return {
  root_markers = { "flake.nix", "default.nix", "shell.nix", ".git" },
  settings = {
    nixd = {
      formatting = {
        command = { "nixfmt" },
      },
    },
  },
  before_init = function(_, config)
    local root = config.root_dir and vim.fs.normalize(config.root_dir) or nil
    local nixd = {
      formatting = {
        command = { "nixfmt" },
      },
      nixpkgs = {
        expr = nixpkgs_expr(root),
      },
    }

    if root == dotfiles then
      nixd.options = dotfiles_options(root)
    else
      nixd.options = project_options(root)
    end

    config.settings = vim.tbl_deep_extend("force", {}, config.settings or {}, {
      nixd = nixd,
    })
  end,
}
