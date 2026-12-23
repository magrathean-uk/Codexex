# MatrixQuota prototype

A React sketch of the Matrix theme that runs in a browser inside a drawn phone. It shows a fixed percentage and reads no account. Nothing in this folder ships. The theme that people use is native Swift in `Sources/CodexMeteriOS/CodexiOSMatrixQuotaView.swift`, `CodexiOSMatrixGeometry.swift` and `CodexiOSMatrixPresentation.swift`. Those files decide how it looks and moves, so where this sketch differs from them, the app is right.

## Commands

Run these from `Prototypes/MatrixQuota`.

```sh
npm ci
npm run dev             # local preview
npm run build           # runtime check, type check, build and Sites bundle
npm run check:runtime   # compares the locked runtime files with their recorded hashes
npm run test:sites      # the worker that serves the bundle; run the build first
npm run test:runtime    # Playwright, needs its browser
```

## Where to edit

- `src/Prototype.tsx` and `src/prototype.css` hold the sketch. Edit these.
- The rest is a locked phone runtime: `src/App.tsx`, `src/main.tsx`, `src/styles.css`, `src/mobile/`, `public/assets/`, `vite.config.ts`, `worker/index.js` and `scripts/`. `mobile-runtime.lock.json` records its hashes, and `dev` and `build` stop when a file no longer matches, so that work on the sketch cannot change the frame by accident. When the runtime itself has to change, read `RUNTIME-CONTRACT.md` and `src/mobile/COMPONENTS.md` first, then run `npm run update:runtime-lock`.
- `npm run build` also prepares a bundle for a preview host. Publishing it needs separate approval.
