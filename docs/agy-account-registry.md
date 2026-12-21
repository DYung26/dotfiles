# AGY account identity and profile storage

## Identity model

An account alias is a human-readable selector, not a storage identity. Aliases may change or multiple aliases may refer to the same account.

`agy-acct` assigns each named account a persistent local UUID (`account_id`). The current Antigravity OAuth token format exposes `id_token_email`, but not a stable Google OIDC `sub`; `writer_id` is profile-specific and is not suitable as the account key. Email is therefore an identity-matching hint, not the canonical ID. Once assigned, the local UUID remains stable when the account email or alias changes.

The default Antigravity profile is intentionally separate and remains at `~/.gemini/antigravity-cli`.

## On-disk layout

```text
~/.agy-accounts/
├── registry.json
├── .registry.lock
├── accounts/
│   └── <account-id>/
│       ├── antigravity-cli/
│       │   ├── brain/
│       │   └── conversation_summaries.db
│       └── config/
└── archive/
```

`registry.json` is versioned JSON with this top-level structure:

```json
{
  "version": 1,
  "aliases": {
    "oyekunle-daniel-oluwaseun": "<account-id>"
  },
  "accounts": {
    "<account-id>": {
      "account_id": "<account-id>",
      "account_id_type": "local_uuid",
      "email": "account@example.com",
      "primary_alias": "oyekunle-daniel-oluwaseun",
      "aliases": ["edu-gmail.com", "oyekunle-daniel-oluwaseun"],
      "created_at": "...",
      "updated_at": "..."
    }
  }
}
```

Additional account metadata records previous emails, quarantined legacy profiles, and retired profile archives when applicable. Registry writes are locked and atomically replaced. The registry and lock are owner-only (`0600`); account directories are owner-only (`0700`). The `AGY_ACCOUNTS_DIR` override is normalized to an absolute path before it is passed to the registry or used for canonical-path validation.

For compatibility with tools that still scan `~/.agy-accounts/<alias>/antigravity-cli`, only the account's `primary_alias` has a symlink to `accounts/<account-id>`. Non-primary aliases remain valid selectors in the registry but do not get additional symlinks. This prevents legacy scanners from discovering the same session more than once.

## CLI and environment contract

- `agy-acct <alias> [agy args...]` resolves the alias to the canonical UUID profile before launching Antigravity.
- `agy-acct --resolve <alias>` prints JSON containing `account_id`, `account_id_type`, `profile_dir`, `cli_dir`, `config_dir`, `primary_alias`, `aliases`, `email`, and `authenticated`. This is the supported machine-readable resolver for other tools.
- `agy-acct --list` lists aliases and their canonical account IDs.
- `agy-acct --migrate` previews migration of eligible legacy alias directories; `--migrate --apply` performs it.
- `agy-acct --rename <old-alias> <new-alias> --quarantine-existing` changes the primary alias and preserves any conflicting destination profile in `archive/` rather than merging it. It also supports an explicit rename from an unregistered legacy alias (including before the first registry exists): the old legacy profile is moved to its UUID path, the destination legacy profile is archived intact, both aliases are mapped to the same UUID, and only the new primary alias receives a compatibility symlink. It refuses to run while any remote-control service for any alias on that account is active; close direct Antigravity CLI sessions too.

Inside the Antigravity process:

- `AGY_ACCOUNT` remains the selected alias for compatibility and session ownership.
- `AGY_ACCOUNT_ID` is the canonical local UUID (`default` for the separate default profile).
- `AGY_ACCOUNT_PROFILE_DIR` is the canonical profile directory (the default account exposes its existing `~/.gemini/antigravity-cli` directory).
- `AGY_ACCOUNTS_DIR` is the registry root.

Systemd instance names such as `agy-remote-control@<alias>.service` remain alias-based. Safe legacy aliases (`[A-Za-z0-9._-]+`) retain their literal unit names for compatibility with already-enabled services; aliases containing other supported characters are escaped with `systemd-escape`. The unit uses `%i` so `agy-acct` receives the escaped instance for special aliases and decodes its `\xNN` sequences, while old hyphenated instances still arrive unchanged. Migration/rename guards check both literal and escaped service names for safe aliases until older instances have been retired. Changing an alias does not change the storage identity. After a primary-alias rename, switch the service instance separately: disable the old alias unit and enable/start the new alias unit once the profile rename is complete.

## Migration and collision safety

Legacy profile directories are renamed into canonical UUID directories; their contents are not copied or merged. This preserves SQLite databases and sidecars, brain/transcript files, cache, annotations, config, timestamps, and other profile state.

The migration command only automatically migrates profiles with a readable authenticated email that is unique among the legacy profiles. It skips profiles with duplicate emails, profiles without identity metadata, and profiles whose alias-specific remote-control service is active. Direct first-use migration through `agy-acct <alias>` also refuses to move a legacy profile while its service is active. If systemd state cannot be determined, it fails closed.

A duplicate email is not proof that two local profile directories contain interchangeable history. Resolve the authoritative profile explicitly and quarantine the other directory. Never merge histories merely because the token email matches. The default profile is never included in named-account migration.
