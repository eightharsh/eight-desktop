# Host profiles

`./setup` writes this machine's profile here as `<hostname>.toml`, from what
it detects, and asks you to confirm it. The installer's stages read it
(`installer/install.sh --host <hostname>`). Profiles stay on their machine:
git ignores `hosts/*.toml`.

A profile holds only what differs between machines:

```toml
# Must match /etc/hostname; the preflight refuses to run on another machine.
hostname = "<hostname>"

[hardware]
# "auto" detects the hardware; set it explicitly if detection is wrong.
gpu = "auto"     # auto, intel, amd, nvidia, none; a list for hybrid laptops
laptop = "auto"  # auto (a battery present), true or false: power-profiles-daemon
```

Firewall, SSH, DNS and kernel hardening are not here: eight-install sets
them up.
