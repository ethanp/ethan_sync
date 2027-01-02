# ethan_sync

The sync layer my personal Flutter apps share, built on [PowerSync](https://www.powersync.com). Each app keeps its data in a local SQLite database, works offline, and syncs through a home server running Postgres, PowerSync and [PostgREST](https://postgrest.org).

It is written for my own apps and server, so expect the API to change. [Home](https://github.com/ethanp/home) is a small app that uses it.

## What it does

- **Launch.** `SyncedAppLaunch` loads the settings, opens the local database before the first frame, then connects in the background.
- **Find the server.** It checks the home network address first and Tailscale second, and switches between them as the network changes.
- **Upload.** Local changes go to PostgREST. `TieredBatchUploadStrategy` sends parent rows before the rows that refer to them. `CoalescingBatchUploadStrategy` merges repeated edits of a row into one request.
- **Show what is going on.** `ESyncPhaseIcon` and `ESyncConnectionPanel` say whether data is synced, waiting or unreachable, and by which route.
- **Signing in.** `SyncTokenSigner` signs the 24-hour token both PowerSync and PostgREST take, with the app's Postgres role in it. Uploads are signed in already; an app's own requests to PostgREST go through `postgrestClientProvider`, and a Node script's through `scripts/sync_token.mjs`. A refused upload stays queued, and the sync status says "Sign-in refused".
- **Agent API.** `AgentApiServer` serves a token-protected API on the Mac's loopback address. `scripts/agent_api_mcp.mjs` turns it into an MCP server.
- **Extras for my server.** A client for an LLM proxy, and a feedback composer that sends marked-up screenshots.

## Use it

It is a path dependency and needs [`ethan_ui`](https://github.com/ethanp/ethan_ui) and [`ethan_utils`](https://github.com/ethanp/ethan_utils) in folders beside it.

1. Copy `home_server.env.example` to `home_server.env` and fill in your server's address. Git ignores the file, and an app will not build without it.
2. Put `POWERSYNC_JWT_SECRET` in the app's own `.env`, and list `.env` under the app's assets.
3. Launch the app:

```dart
void main() {
  SyncedAppLaunch(
    appName: 'Home',
    syncConfig: (preferences) => DotEnvSyncBootstrap.build(
      preferences: preferences,
      appName: 'home',
      powersyncPort: 8090,
      postgrestPort: 3013,
      schema: homeSchema,
      upload: const UploadSettings(
        strategy: TieredBatchUploadStrategy(dependencies: {'things': {}}),
      ),
    ),
    home: const HomeShell(),
  ).launch();
}
```

## Keep the server on a private network

Every request to PostgREST and PowerSync carries a token signed with the app's `POWERSYNC_JWT_SECRET`. The server need not require one of PostgREST requests, and both `.env` files, secret included, are bundled into the app. This is meant for a server that only your own devices can reach, over a home network or Tailscale. Do not expose it to the internet, and do not hand out builds of an app that uses it.

## Tests

```bash
flutter test
```
