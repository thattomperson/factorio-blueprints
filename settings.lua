data:extend({
  -- Map setting: may players switch on "Unlock all research" while designing? Admins can turn it off in
  -- multiplayer. It never gives research to the real force either way.
  {
    type = "bool-setting",
    name = "bpd-allow-unlock-research",
    setting_type = "runtime-global",
    default_value = true,
    order = "a",
  },
})
