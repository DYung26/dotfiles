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

The `bash-droplet` Stow package loads `~/.config/dokploy/.env` and exports its variables in every interactive Bash session. This means `dokploy` commands work from any directory; no `cd` is required. Open a new shell (or run `source ~/.bashrc`) after first setting up the file.

Do not commit or sync `.env`.

The CLI's generated `config.json` is application-owned state in the CLI installation directory. It is not managed by this package; the local `.env` remains the credential source of truth.
