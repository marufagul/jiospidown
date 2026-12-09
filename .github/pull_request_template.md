## What and why

<!-- One or two sentences. Link the issue if there is one. -->

## Checklist

- [ ] `dev/test.sh` passes (both test images: OpenWrt 25.12 and 24.10)
- [ ] UI change: screenshots before and after (`dev/mock.py` + `dev/shoot.sh`), light and dark, desktop and phone
- [ ] Packaging change: `dev/build-packages.sh` and `dev/smoke-packages.sh` pass

### Adding or updating a router (from a router report)

- [ ] Fixture added under `tests/fixtures/<id>/` (`lua dev/report-to-fixture.lua report.json tests/fixtures/<id>`), and read: no MAC tails, public addresses, SSIDs, names or tokens
- [ ] Profile `router/lib/jiospidown/profiles/<id>.lua` with `match`, `firmware`, `install`, `features`, `status`, and a `tested` entry (firmware, jiospidown version, date, by, status)
- [ ] Id listed in `M.PROFILES` (`router/lib/jiospidown/config.lua`)
- [ ] `docs/hardware.md` regenerated (`lua dev/gen-hardware.lua`)
- [ ] No vendor-specific strings (interface names, paths, product names) outside the profile and its `vendor/<name>/` folder
