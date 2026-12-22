## Fixed

| Route       | Was  | Now  |
|-------------|------|------|
| `/umbrella` | 500  | 200  |
| `/next-bus` | 4.2s | 90ms |

- Patched `src/routes/umbrella.ts:42`
- Did **not** touch `legacy/fog.js`
