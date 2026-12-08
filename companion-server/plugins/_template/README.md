# Example (Aonsoku Companion plugin)

A starting point for a provider plugin of the
[Aonsoku Companion Server](https://github.com/realtvop/aonsoku-reborn/tree/main/companion-server).
The full guide — manifest, protocol, settings, publishing and the security
model — is in the bundled yt-dlp plugin's
[README](https://github.com/realtvop/aonsoku-reborn/blob/main/companion-server/plugins/yt-dlp/README.md).

1. Set `id`, `name`, `description` and `repository` in `plugin.json`.
2. Write your handlers in `src/main.ts`. Keep `src/protocol.ts` as it is.
3. Try it: `bun run plugin:run <this folder> search '{"query":"test"}'`
   from the server's `companion-server/` folder, or drop the folder into
   `${DATA_DIR}/plugins/`.
4. Publish: bump `version`, commit, and push the tag `v<version>`. The
   `Release` workflow packs `<id>-<version>.tar.gz` with `SHA256SUMS`, and
   the app can then install and update the plugin from this repository.
