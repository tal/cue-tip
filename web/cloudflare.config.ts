import { defineConfig } from 'cf/config';

// Static files only: `cf deploy src` uploads src/ as is, with no Worker code.
export default defineConfig({
  accountId: 'eafe70a612056e3525b78b36a2730635',
  worker: {
    name: 'cue-tip-web',
    compatibilityDate: '2026-12-21',
    domains: ['cuetip.dev'],
  },
});
