# Show profiles

A show holds everything about one podcast: hosts, look, AI editor guidance and clip defaults (task 13, `docs/tasks/13-shows.md`). Shows live in D1 and are edited in the app (Settings). The files here are starting points that can be loaded into a deployment.

- `p2p.json`: P2P – Performance 2 Platform (Wes left, Tiff right, Anton captions with the P2P purple).

Load one into D1, replacing the show with that id (run in `worker/`, after migration 0011):

```bash
node scripts/import-show.mjs ../shows/p2p.json --id default --remote   # --local for wrangler dev
node scripts/import-show.mjs ../shows/p2p.json --id default --print    # only print the SQL
```

Format: the show JSON from the spec, without `id`, `created_at` and `updated_at`. Fields left out get the app's defaults.

The name glossary (`glossary`, task 22) is edited in the app (Settings → Names & spellings, or "Always write it this way" in the clip editor) and is not part of the profile import; re-importing a profile keeps it.
