# vencord-checks

Typecheck Vencord / Equicord plugins against a real Vencord checkout instead of
hand-made stubs.

A plugin written against stubbed types compiles fine and then misbehaves in the
real client. Both plugins in this tree did exactly that, and this tool is what
found it.

```
.\check.ps1                       # the plugins in this tree
.\check.ps1 -Plugin C:\path\to\myPlugin
.\check.ps1 -Ref 4a96887          # move the pin
.\check.ps1 -Fresh                # wipe the cache and clone again
.\check.ps1 -All                  # also print Vencord's own errors
```

Exit code is `0` when every plugin in the run typechecks, `1` when any does not.
Errors are grouped per plugin and printed as `file(line,col)`; errors outside
your plugin folders are counted and, with `-All`, listed.

## What it actually caught

Three real bugs, all invisible to a stub build:

| Symptom in the client | What the source said | Fix |
| --- | --- | --- |
| Toasts never appeared | `Vencord.Api.Notifications.showToast(...)` is not an API. The call threw, and a surrounding `try/catch` swallowed it. | `showToast` from `@webpack/common` |
| Toasts appeared but empty / wrong colour | `{ message, type }` is not Discord's shape | `{ text, variant: "success" \| "critical" }` |
| Plugin wouldn't build in a strict checkout | `settings.__plugin = this` on a typed settings object | module-level reference set in `start()` |

The first two are the interesting class: code that runs, throws, and gets eaten
by a defensive `catch`. Nothing in the browser console, nothing in the build,
no toast. A typecheck against the real module graph finds it in fourteen
seconds.

## How it works

1. Blobless shallow clone of `Vencord/Vencord` at the pinned commit into
   `%LOCALAPPDATA%\vencord-check\src`.
2. `pnpm install --ignore-scripts --frozen-lockfile` once per checkout.
3. Each plugin folder is copied to `src/plugins/<folder name>/`.
4. A restricted `tsconfig.plugins.json` includes only:

   ```
   src/globals.d.ts
   src/modules.d.ts
   src/nativeModules.d.ts
   src/plugins/<each plugin>/**/*
   ```

   All three of those `.d.ts` files are load-bearing. Without them every build
   flag (`IS_DEV`, `IS_REPORTER`) and module shim (`~plugins`, `*.css`) reads as
   undefined and the run floods with errors that have nothing to do with your
   code.
5. `tsc --noEmit` with `skipLibCheck` on and `types: []` off, so third-party
   `.d.ts` noise and `@types/chrome` stay out of the report.

TypeScript still follows the plugin's imports into the rest of Vencord, which
is the entire point: the API being checked is the real one.

The plugin folder name becomes the plugin's name in `src/plugins/`, so keep it
matching the folder you ship. `index.ts` must be at the root of the folder you
pass to `-Plugin`.

## Cache

| Path | What |
| --- | --- |
| `%LOCALAPPDATA%\vencord-check\src` | the checkout, at the pinned commit |
| `%LOCALAPPDATA%\vencord-check\src\node_modules` | installed once, reused |

`-Fresh` deletes both. `-Ref` moves the pin and reinstalls when the commit
changes. A cold run is about 35 s; a warm run is about 15 s, of which 14 s is
`tsc` itself.

Override the cache with `-Cache D:\somewhere\vencord-check`.

## Pinned commit

```
4a96887e7ce14119a5f48b5cf13819fc1908ba3b   (2026-12-03)
```

Vencord's plugin API moves. When yours stops compiling against a newer Vencord,
bump the pin deliberately:

```
.\check.ps1 -Ref <new-sha> -Fresh
```

TypeScript 6.0.3, pnpm 11.23.0, Node 26.7.0 at the time of writing.

## Tests

```
.\tests\selftest.ps1
.\tests\selftest.ps1 -Fresh        # cold cache
.\tests\selftest.ps1 -SkipGood     # only the failing fixture
```

The self-test builds a fixture with the three bugs above and asserts that
`check.ps1` exits `1`, flags each one by TS code, and refuses to report zero
errors. Then it runs the real plugins and asserts they pass. Nine assertions,
about 31 s warm.

A typechecker that always exits 0 is worse than nothing, so this exists.

## Gotchas

**PowerShell variable names are case-insensitive.** A loop variable called
`$plugin` silently rebinds a `-Plugin` parameter, and `$plugin.name` on a
`string[]` is `$null`. In an earlier revision that collapsed a destination path
to `src/plugins\` and `Remove-Item -Recurse` wiped every plugin in the
checkout. The tool now uses `$pluginSet` / `$entry` for exactly this reason.

**Native stderr is a terminating error under `$ErrorActionPreference = "Stop"`**
on Windows PowerShell 5.1. `git` and `pnpm` both write progress there. Every
call goes through the `Native` wrapper, which drops to `Continue` for the
duration and returns `{ code, text }`.

**Blobless clones and `--no-checkout`.** `git clone --filter=blob:none` followed
by `git checkout <sha>` populates the worktree normally; it is the tree that is
lazily fetched, not the index. If a checkout ever comes up short, check
`git status --short` for ` D ` lines rather than assuming the clone failed.

## Scope

This checks types. It does not run the plugin, does not load it into Discord,
and cannot see runtime-only problems like a webpack lookup that returns nothing
on the current Discord build. It catches the class of bug where the source
disagrees with the API it thinks it is calling, which on this tree was three
for three.
