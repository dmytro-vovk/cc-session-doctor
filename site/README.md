# CC Session Doctor site

The product page: one `index.html`, one `style.css`, the images in `img/`.
No framework, no build step, no analytics. Open `index.html` in a browser to
preview. Styled after the cc-usage-stats site (`~/Projects/cc-usage-stats/site`).

`img/` is generated, so refresh it when its sources change:

- `icon.svg`, `app-icon.png`, `favicon-32.png`, `apple-touch-icon.png`: from
  `assets/icon-master.svg` by `scripts/make-icon.sh` (which also writes
  `assets/AppIcon.icns`).
- `popover-attention.png`, `window-sessions.png`, `window-projects.png` and
  `sheet-preview.png`: the app's own snapshots of its built-in sample data,
  rendered in the system appearance (dark here):

  ```bash
  B=dist/CCSessionDoctor.app/Contents/MacOS/CCSessionDoctor
  $B --snapshot site/img/popover-attention.png --popover attention
  $B --snapshot site/img/window-sessions.png --window sessions --select 101
  $B --snapshot site/img/window-projects.png --window projects --project repo:/Users/me/Projects/shop
  $B --snapshot site/img/sheet-preview.png --sheet preview
  ```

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
