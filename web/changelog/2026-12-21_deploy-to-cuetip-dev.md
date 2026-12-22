# Deploy the website to cuetip.dev

- Registered `cuetip.dev` through Cloudflare Registrar, with auto-renew on. `cuetip.app` was unavailable.
- Added `cloudflare.config.ts`, `package.json`, `package-lock.json` and `.gitignore`. `npm run deploy` publishes `src/` to the assets-only Worker `cue-tip-web` on the custom domain `cuetip.dev`.
- Chose Workers Static Assets over Pages and Workers Sites. The site has no build step, so `cf deploy src` uploads the folder directly.
- Learned: `cf registrar registrations create` fails with a misleading "could not load the registration schema" error unless `CLOUDFLARE_ACCOUNT_ID` is set.
- Learned: a brand-new domain can look down locally for a while after the deploy, because resolvers cache the earlier "no such address" answer.
