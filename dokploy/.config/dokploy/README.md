# Dokploy CLI configuration

The Dokploy CLI reads `DOKPLOY_URL` and `DOKPLOY_API_KEY` from the process environment or a `.env` file in its current working directory. The local `.env` is intentionally ignored by Git and Syncthing; `.env.example` is the tracked template.

On a fresh setup, create the local `.env` beside `.env.example` in the dotfiles package, restrict its permissions, replace the placeholders with the Dokploy URL and API key, and stow the package so `~/.config/dokploy/.env` is linked:

```sh
cd ~/Projects/dotfiles
cp dokploy/.config/dokploy/.env.example dokploy/.config/dokploy/.env
chmod 600 dokploy/.config/dokploy/.env
# Edit dokploy/.config/dokploy/.env and replace the placeholders
stow --restow --no-folding --target="$HOME" dokploy
```

Do not commit or sync `.env`.

Run the CLI from `~/.config/dokploy` so it loads the stowed `.env` file:

```sh
cd ~/.config/dokploy
dokploy project all
```

The CLI's generated `config.json` is application-owned state in the CLI installation directory. It is not managed by this package; use the local `.env` as the credential source of truth.
