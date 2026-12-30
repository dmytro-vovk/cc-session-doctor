# CC Session Doctor site

The product page: one `index.html`, one `style.css`, the images in `img/`.
No framework, no build step. The only outside script is the Cloudflare Web
Analytics beacon at the end of `index.html`. Open `index.html` in a browser to
preview. Styled after the cc-usage-stats site (`~/Projects/cc-usage-stats/site`).

`img/` is generated, so refresh it when its sources change:

- `icon.svg`, `app-icon.png`, `favicon-32.png`, `apple-touch-icon.png`: from
  `assets/icon-master.svg` by `scripts/make-icon.sh` (which also writes
  `assets/AppIcon.icns`).
- `popover-attention.png`, `window-health.png`, `window-projects.png` and
  `sheet-preview.png`: the app's own snapshots of its built-in sample data, in
  dark; each has a `-light.png` twin that the page serves to light-mode readers
  (`<picture>` with `prefers-color-scheme`). Render both:

  ```bash
  B=dist/CCSessionDoctor.app/Contents/MacOS/CCSessionDoctor
  for a in dark light; do
    s=$([ $a = light ] && echo -light)
    $B --snapshot site/img/popover-attention$s.png --popover attention --appearance $a
    $B --snapshot site/img/window-health$s.png --window health --select s-perf --appearance $a
    $B --snapshot site/img/window-projects$s.png --window projects --project repo:/Users/me/Projects/shop --appearance $a
    $B --snapshot site/img/sheet-preview$s.png --sheet preview --appearance $a
  done
  ```

  Then crop each appearance's shots (sips crops from the centre unless given
  an offset). The phone versions, served under 640px, come from the uncropped
  shots: `window-projects-phone[-light].png` is the middle pane
  (`sips -c 1269 740 --cropOffset 115 862`) and `window-health-phone[-light].png`
  the detail pane (`sips -c 615 600 --cropOffset 115 1600`). Last,
  `window-health[-light].png` keeps its top 760 px (`sips --cropOffset 1 1 -c 760 2200`).

The `ccsd` output on the page is an abridged example written by hand in the
CLI's format; update it when that format changes.

`_headers` sets the security headers and image caching; `.assetsignore`
keeps this README unpublished.

## Deploy

Not deployed yet. Set up like cc-usage-stats: a Cloudflare Worker with static
assets, `cc-session-doctor` (`wrangler.toml` at the repo root), served only
at a custom domain. Choose the domain and add its `[[routes]]` block first.
Once per machine: `npx wrangler login`. Then, from a clean tree on main:

```bash
scripts/deploy-site.sh            # upload
scripts/deploy-site.sh --dry-run  # check only
```
