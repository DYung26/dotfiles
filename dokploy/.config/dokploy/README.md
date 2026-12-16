# Dokploy CLI configuration

The Dokploy CLI reads `DOKPLOY_URL` and `DOKPLOY_API_KEY` from the process environment or a `.env` file in its current working directory. The local `.env` is intentionally ignored by Git and Syncthing; `.env.example` is the tracked template.

Run the CLI from this directory so it loads the stowed environment file:

```sh
cd ~/.config/dokploy
dokploy project all
```

Replace the placeholders in `~/.config/dokploy/.env` with the Dokploy URL and API key. Keep the file private (`chmod 600`). Do not commit or sync it.

The CLI's generated `config.json` is application-owned state in the CLI installation directory. It is not managed by this package; use the local `.env` as the credential source of truth.
